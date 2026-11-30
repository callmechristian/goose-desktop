#include <hyprland/src/plugins/PluginAPI.hpp>
#include <hyprland/src/desktop/rule/windowRule/WindowRuleApplicator.hpp>
#include <hyprland/src/desktop/state/FocusState.hpp>
#include <hyprland/src/desktop/state/ViewState.hpp>
#include <hyprland/src/desktop/view/LayerSurface.hpp>
#include <hyprland/src/desktop/view/Popup.hpp>
#include <hyprland/src/desktop/view/window/Window.hpp>
#include <hyprland/src/ipc/s2/S2.hpp>
#include <hyprland/src/managers/SeatManager.hpp>
#include <hyprland/src/managers/SessionLockManager.hpp>
#include <hyprland/src/managers/eventLoop/EventLoopManager.hpp>
#include <hyprland/src/managers/fullscreen/FullscreenController.hpp>
#include <hyprland/src/managers/input/InputManager.hpp>
#include <hyprland/src/output/Monitor.hpp>
#include <hyprland/src/pointer/PointerManager.hpp>
#include <hyprland/src/pointer/cursor/CursorShapeOverrideController.hpp>
#include <hyprland/src/protocols/LayerShell.hpp>
#include <hyprland/src/protocols/PointerConstraints.hpp>
#include <hyprland/src/protocols/core/Compositor.hpp>
#include <hyprland/src/protocols/core/DataDevice.hpp>
#include <hyprland/src/state/MonitorState.hpp>
#include <hyprland/src/xwayland/XWayland.hpp>

extern "C" {
#include <lua.h>
}

#include <chrono>
#include <cstring>
#include <format>
#include <memory>
#include <optional>
#include <stdexcept>
#include <string_view>

// Hyprland's C++ plugin ABI is specific to its headers and dependency versions.
// build.py passes the pin from PIN.json as string literals.
#if !defined(MOUSE_RELEASE_PIN_COMMIT) || !defined(MOUSE_RELEASE_PIN_TAG)
#error "build with native/mouse-release/build.py: it passes the PIN.json commit and tag"
#endif
static_assert(std::string_view{GIT_COMMIT_HASH} == MOUSE_RELEASE_PIN_COMMIT);
#ifndef MOUSE_RELEASE_ABI_MARKER
#error "build with native/mouse-release/build.py: it passes the ABI marker computed from version.h"
#endif
// Lets a plain byte search of the binary tell which Hyprland build and library minors it was compiled for (the same string
// __hyprland_api_get_client_hash builds at runtime, prefixed), without loading it.
[[gnu::used]] static const char ABI_MARKER[] = MOUSE_RELEASE_ABI_MARKER;
static_assert(std::string_view{GIT_TAG} == MOUSE_RELEASE_PIN_TAG);
static_assert(LUA_VERSION_NUM == 505);

namespace {
constexpr auto PLUGIN_NAMESPACE = "goose_mouse";
constexpr auto CONTROLLER_NAMESPACE = "desktop-mouse-release";
constexpr auto CONTROLLER_TIMEOUT = std::chrono::seconds{3};
constexpr auto NO_FOCUS_PRIORITY = Desktop::Types::PRIORITY_SET_PROP;
constexpr auto ARROW_PRIORITY = Pointer::Cursor::CURSOR_OVERRIDE_UNKNOWN;

// The exact installed GCC ABI passes this nonvirtual member function as
// (this, indirect nontrivial shared-pointer value, bool). Resolve its original
// address through the official API; no hook or compositor code is modified.
using XWMActivateSurface = void (*)(CXWM*, SP<CXWaylandSurface>, bool);

XWMActivateSurface resolveXWMActivateSurface(HANDLE handle) {
    constexpr auto SIGNATURE = "_ZN4CXWM15activateSurfaceEN9Hyprutils6Memory14CSharedPointerI16CXWaylandSurfaceEEb";
    constexpr auto DEMANGLED = "CXWM::activateSurface(Hyprutils::Memory::CSharedPointer<CXWaylandSurface>, bool)";
    XWMActivateSurface function = nullptr;
    // This API searches the raw mangled names, so a qualified demangled name
    // would find nothing. Validate both forms instead of taking a first hit.
    for (const auto& match : HyprlandAPI::findFunctionsByName(handle, "activateSurface")) {
        if (match.signature != SIGNATURE && match.demangled != DEMANGLED)
            continue;
        if (function || match.signature != SIGNATURE || match.demangled != DEMANGLED || !match.address)
            throw std::runtime_error("goose-mouse-release: Xwayland focus function has an unexpected ABI");
        function = reinterpret_cast<XWMActivateSurface>(match.address);
    }
    if (!function)
        throw std::runtime_error("goose-mouse-release: exact Xwayland focus function is unavailable");
    return function;
}

void postCustomEvent(const char* data) {
    if (const auto& socket = IPC::Socket2::sock())
        socket->postEvent({.event = "custom", .data = data});
}

template <typename T>
std::string address(const SP<T>& object) {
    return object ? std::format("0x{:x}", reinterpret_cast<uintptr_t>(object.get())) : "";
}

struct SCapture {
    PHLWINDOW window;
    SP<CPointerConstraint> constraint;
};

SCapture currentCapture() {
    if (!g_pInputManager || !g_pInputManager->isConstrained())
        return {};

    const auto focused = Desktop::View::CWLSurface::fromResource(Desktop::focusState()->surface());
    if (!focused)
        return {};

    const auto constraint = focused->constraint();
    const auto owner = constraint ? constraint->owner() : nullptr;
    const auto window = owner ? Desktop::View::CWindow::fromView(owner->view()) : nullptr;
    if (!constraint || !constraint->isActive() || !window || !window->mapped() || owner->resource() != focused->resource())
        return {};

    return {.window = window, .constraint = constraint};
}

bool surfaceTreeContains(const SP<CWLSurfaceResource>& root, const SP<CWLSurfaceResource>& surface) {
    return root && root->findFirstPreorder([&surface](const auto& node) { return node == surface; });
}

bool belongsToWindow(const PHLWINDOW& window, const SP<CWLSurfaceResource>& surface) {
    if (!window || !surface)
        return false;

    if (surfaceTreeContains(window->wlSurface()->resource(), surface))
        return true;

    bool found = false;
    if (window->popupHead()) {
        window->popupHead()->breadthfirst([&](const auto& popup, void*) {
            if (!found && popup->wlSurface())
                found = surfaceTreeContains(popup->wlSurface()->resource(), surface);
        }, nullptr);
    }
    return found;
}

bool belongsToLayer(const PHLLS& layer, const SP<CWLSurfaceResource>& surface) {
    if (!layer || !surface)
        return false;
    if (surfaceTreeContains(layer->wlSurface()->resource(), surface))
        return true;

    bool found = false;
    if (layer->popupHead()) {
        layer->popupHead()->breadthfirst([&](const auto& popup, void*) {
            if (!found && popup->wlSurface())
                found = surfaceTreeContains(popup->wlSurface()->resource(), surface);
        }, nullptr);
    }
    return found;
}

class CMouseRelease {
  public:
    explicit CMouseRelease(XWMActivateSurface activateXWM) : m_activateXWM(activateXWM) {
        const std::weak_ptr<void> lifetime = m_lifetime;
        m_pointerFocus = g_pSeatManager->m_events.pointerFocusChange.listen([this, lifetime] {
            if (!lifetime.expired())
                pointerFocusChanged();
        });
        m_motion = Event::bus()->m_events.input.mouse.move.listen([this, lifetime] {
            if (!lifetime.expired())
                deactivateSourceCapture();
        });
        m_button = Event::bus()->m_events.input.mouse.button.listen([this, lifetime](const IPointer::SButtonEvent& event, Event::SCallbackInfo& info) {
            if (lifetime.expired())
                return;
            // This runs before Hyprland's normal refocus and button delivery.
            if (!info.cancelled && m_released && event.state == WL_POINTER_BUTTON_STATE_PRESSED && clickedSource())
                finish(true, Desktop::FOCUS_REASON_CLICK);
        });
        m_sourceClose = Event::bus()->m_events.window.close.listen([this, lifetime](const PHLWINDOW& window) {
            if (lifetime.expired())
                return;
            if (m_released && m_source == window)
                finish(false);
            if (lifetime.expired())
                return;
            if (m_pendingResumeSource == window)
                clearPendingResume();
        });
        m_layerOpen = Event::bus()->m_events.layer.opened.listen([this, lifetime](const PHLLS& layer) {
            if (!lifetime.expired())
                attachController(layer);
        });
        m_layerClose = Event::bus()->m_events.layer.closed.listen([this, lifetime](const PHLLS& layer) {
            if (lifetime.expired())
                return;
            // layer.closed is emitted before m_mapped is cleared.
            if (m_released && m_controller == layer)
                finish(false);
            if (lifetime.expired())
                return;
            if (m_resumePending && m_pendingResumeController == layer && !m_deferredResume) {
                stopTimer(m_resumeControllerTimeout);
                // Unmap removes the exclusive layer after emitting closed.
                // An owned idle callback runs after that removal completes.
                const auto generation = m_resumeGeneration;
                m_deferredResume = g_pEventLoopManager->doLaterLock([this, lifetime, generation] {
                    if (!lifetime.expired())
                        focusPendingSource(generation);
                });
            }
        });
    }

    ~CMouseRelease() {
        m_lifetime.reset();
        finish(false);
    }

    bool begin(std::string_view requestedAddress) {
        const std::weak_ptr<void> lifetime = m_lifetime;
        if (m_released || m_resumePending || g_pSessionLockManager->isSessionLocked() || !g_pInputManager->m_exclusiveKeyboardLSes.empty() ||
            g_pSeatManager->m_seatGrab || PROTO::data->dndActive())
            return false;

        const auto capture = currentCapture();
        if (!capture.window || address(capture.window) != requestedAddress || Desktop::focusState()->window() != capture.window ||
            !belongsToWindow(capture.window, g_pSeatManager->m_state.keyboardFocus.lock()))
            return false;
        CXWM* const sourceWM = capture.window->backend().isX11() && g_pXWayland && g_pXWayland->enabled() ? g_pXWayland->m_wm.get() : nullptr;
        if (capture.window->backend().isX11() && (!sourceWM || !capture.window->backend().valid()))
            return false;
        for (const auto& layer : Desktop::viewState()->layers()) {
            // The previous helper may still be releasing its singleton lock.
            // Only a fresh opened layer may own a newly started release.
            if (layer->mapped() && layer->m_namespace == CONTROLLER_NAMESPACE)
                return false;
        }

        // Finish implicit button grabs while the source still owns pointer
        // focus. A held game button must receive its release before leaving.
        if (g_pInputManager->hasHeldButtons()) {
            g_pInputManager->releaseAllMouseButtons();
            g_pSeatManager->sendPointerFrame();
        }

        auto& noFocus = capture.window->m_ruleApplicator->noFocus();
        m_savedNoFocus = noFocus.hasValue() && noFocus.getPriority() == NO_FOCUS_PRIORITY ? std::optional<bool>{noFocus.value()} : std::nullopt;
        m_source = capture.window;
        m_sourceMonitor = capture.window->m_monitor;
        m_released = true;
        noFocus.set(true, NO_FOCUS_PRIORITY);

        // Relative motion is delivered before the next motion's hit test, so
        // clear the existing seat pointer focus synchronously during begin.
        blockSourcePointer();
        if (lifetime.expired() || !m_released || m_source != capture.window)
            return false;
        capture.constraint->deactivate();
        if (lifetime.expired() || !m_released || m_source != capture.window)
            return false;
        Desktop::focusState()->rawWindowFocus(nullptr, Desktop::FOCUS_REASON_DESKTOP_STATE_CHANGE);
        if (lifetime.expired() || !m_released || m_source != capture.window)
            return false;
        if (belongsToWindow(capture.window, Desktop::focusState()->surface())) {
            Desktop::focusState()->rawSurfaceFocus(nullptr);
            if (lifetime.expired() || !m_released || m_source != capture.window)
                return false;
        }

        if (sourceWM) {
            // rawWindowFocus(nullptr) deactivates the old X window with an
            // already-empty native focus state. This Hyprland build then
            // reselects it in XWM, retaining real X focus and its focus cache.
            // Clear both through XWM's own original function after the normal
            // native clear. Reentrant focus callbacks must never let this
            // overwrite another application's keyboard focus.
            if (m_source != capture.window || !capture.window->mapped() || !g_pXWayland || g_pXWayland->m_wm.get() != sourceWM ||
                Desktop::focusState()->window() || Desktop::focusState()->surface() || g_pSeatManager->m_state.keyboardFocus ||
                g_pSessionLockManager->isSessionLocked() || !g_pInputManager->m_exclusiveKeyboardLSes.empty() || g_pSeatManager->m_seatGrab) {
                finish(false);
                return false;
            }
            m_activateXWM(sourceWM, nullptr, false);
        }

        m_acquireController = makeShared<CEventLoopTimer>(CONTROLLER_TIMEOUT, [this, lifetime](SP<CEventLoopTimer>, void*) {
            if (!lifetime.expired())
                finish(false);
        }, nullptr);
        g_pEventLoopManager->addTimer(m_acquireController);
        return true;
    }

    bool finish(bool resume, Desktop::eFocusReason reason = Desktop::FOCUS_REASON_KEYBIND) {
        const std::weak_ptr<void> lifetime = m_lifetime;
        // Destruction deliberately invalidates callbacks before cleanup;
        // ordinary calls must also stop if an override callback unloads us.
        const bool lifetimeWasLive = !lifetime.expired();
        const bool cancelledPending = !resume && m_resumePending;
        if (!resume)
            clearPendingResume();
        if (!m_released) {
            if (cancelledPending)
                postCustomEvent("goose-mouse-release-cancelled");
            return cancelledPending;
        }

        const auto source = m_source.lock();
        const auto controller = m_controller.lock();
        const bool controllerIsExclusive = controller && std::ranges::any_of(g_pInputManager->m_exclusiveKeyboardLSes, [&](const auto& layer) { return layer == controller; });
        if (resume && source && source->mapped() && controllerIsExclusive) {
            m_resumePending = true;
            m_pendingResumeSource = source;
            m_pendingResumeController = controller;
            m_pendingResumeReason = reason;
            const auto generation = m_resumeGeneration;
            const std::weak_ptr<void> lifetime = m_lifetime;
            m_resumeControllerTimeout = makeShared<CEventLoopTimer>(CONTROLLER_TIMEOUT, [this, lifetime, generation](SP<CEventLoopTimer>, void*) {
                if (!lifetime.expired() && m_resumePending && m_resumeGeneration == generation)
                    clearPendingResume();
            }, nullptr);
            g_pEventLoopManager->addTimer(m_resumeControllerTimeout);
        }

        m_released = false;
        m_blocked = false;
        stopControllerTimeout();
        m_controller.reset();
        m_source.reset();
        m_sourceMonitor.reset();

        if (source) {
            auto& noFocus = source->m_ruleApplicator->noFocus();
            // Restore exactly our slot, preserving freshly reloaded window
            // rules and any different explicit setprop applied meanwhile.
            if (noFocus.hasValue() && noFocus.getPriority() == NO_FOCUS_PRIORITY && noFocus.value())
                noFocus.matchOptional(m_savedNoFocus, NO_FOCUS_PRIORITY);
        }
        m_savedNoFocus.reset();
        clearArrow();
        if (lifetimeWasLive && lifetime.expired())
            return true;

        if (resume && !m_resumePending && source && source->mapped())
            focusSource(source, reason);
        if (lifetimeWasLive && lifetime.expired())
            return true;

        postCustomEvent(resume ? "goose-mouse-release-resumed" : "goose-mouse-release-cancelled");
        return true;
    }

    bool released() const { return m_released; }
    bool blocked() const { return m_blocked; }
    std::string sourceAddress() const { return address(m_source.lock()); }
    std::string controllerAddress() const { return address(m_controller.lock()); }
    bool controllerFocused() const {
        const auto controller = m_controller.lock();
        return m_released && controller && controller->mapped() && belongsToLayer(controller, g_pSeatManager->m_state.keyboardFocus.lock());
    }

    bool acquire() {
        const std::weak_ptr<void> lifetime = m_lifetime;
        const auto controller = m_controller.lock();
        if (!controller || !controllerFocused() || g_pSessionLockManager->isSessionLocked() || g_pSeatManager->m_seatGrab || PROTO::data->dndActive() ||
            std::ranges::any_of(g_pInputManager->m_exclusiveKeyboardLSes, [&](const auto& layer) { return layer != controller; }))
            return false;

        // A fresh controller can open at the previous controller's position.
        // Force the normal motion path even when its floored cursor cache is
        // unchanged, so Qt receives pointer enter and can commit its cursor.
        Pointer::mgr()->warpTo(controller->m_geometry.middle());
        if (lifetime.expired() || !m_released || m_controller != controller)
            return false;
        g_pInputManager->simulateMouseMovement();
        if (lifetime.expired() || !m_released || m_controller != controller)
            return false;
        g_pSeatManager->sendPointerFrame();
        return !lifetime.expired() && m_released && m_controller == controller && belongsToLayer(controller, g_pSeatManager->m_state.pointerFocus.lock());
    }

  private:
    void clearPendingResume() {
        m_resumePending = false;
        ++m_resumeGeneration;
        m_deferredResume.reset();
        stopTimer(m_resumeControllerTimeout);
        m_pendingResumeSource.reset();
        m_pendingResumeController.reset();
        m_pendingResumeReason = Desktop::FOCUS_REASON_KEYBIND;
    }

    void focusPendingSource(uint64_t generation) {
        // Idle callbacks can already be in the event loop's copied batch when
        // their owned lock is cancelled. Reject work from an earlier resume.
        if (!m_resumePending || m_resumeGeneration != generation)
            return;
        const auto source = m_pendingResumeSource.lock();
        const auto reason = m_pendingResumeReason;
        clearPendingResume();
        if (m_released || !source || !source->mapped() || g_pSessionLockManager->isSessionLocked() || !g_pInputManager->m_exclusiveKeyboardLSes.empty() || g_pSeatManager->m_seatGrab)
            return;
        focusSource(source, reason);
    }

    void focusSource(const PHLWINDOW& source, Desktop::eFocusReason reason) {
        const std::weak_ptr<void> lifetime = m_lifetime;
        // The source has had no pointer focus since begin(). fullWindowFocus sends its X client FocusIn at once, while
        // wl_pointer.enter waits for the next client flush, so a game re-grabbing on FocusIn can reach Xwayland first. With no
        // pointer focus Xwayland only confines, drops that on enter and never locks: capture never comes back (10 of 24 runs
        // of x11-final). Deliver and flush the enter first. The constraint stays off until keyboard focus follows below.
        g_pInputManager->refocusPointer();
        if (lifetime.expired())
            return;
        // Only this client's buffered events are written; wl_display_flush_clients can destroy a client mid-dispatch.
        if (const auto surface = source->wlSurface(); surface && surface->resource() && surface->resource()->client())
            wl_client_flush(surface->resource()->client());
        Desktop::focusState()->fullWindowFocus(source, reason);
    }

    void stopTimer(SP<CEventLoopTimer>& timer) {
        if (!timer)
            return;
        timer->cancel();
        if (g_pEventLoopManager)
            g_pEventLoopManager->removeTimer(timer);
        timer.reset();
    }

    void deactivateSourceCapture() {
        const std::weak_ptr<void> lifetime = m_lifetime;
        if (!m_released)
            return;
        const auto source = m_source.lock();
        if (!source) {
            finish(false);
            return;
        }

        // CPointerConstraintController only rearms a constraint whose owner has
        // both pointer and keyboard focus, which no_focus and the focus clear in
        // begin() rule out. This stays as the backstop: the public move event
        // runs before the controller's apply(), so a constraint that did come
        // back can't warp the cursor. Deactivate strong refs directly.
        const auto mainConstraint = source->wlSurface()->constraint();
        if (mainConstraint && mainConstraint->isActive())
            mainConstraint->deactivate();
        if (lifetime.expired() || !m_released || m_source != source)
            return;
        const auto focused = Desktop::View::CWLSurface::fromResource(Desktop::focusState()->surface());
        const auto focusedConstraint = focused ? focused->constraint() : nullptr;
        if (focusedConstraint && focusedConstraint != mainConstraint && focusedConstraint->isActive() && belongsToWindow(source, focused->resource()))
            focusedConstraint->deactivate();
        if (lifetime.expired() || !m_released || m_source != source)
            return;
        if (belongsToWindow(source, g_pSeatManager->m_state.pointerFocus.lock()))
            blockSourcePointer();
    }

    bool clickedSource() const {
        const auto source = m_source.lock();
        if (!source || !source->mapped() || g_pSessionLockManager->isSessionLocked() || !g_pInputManager->m_exclusiveKeyboardLSes.empty() ||
            g_pInputManager->getClickMode() != CLICKMODE_DEFAULT || g_pInputManager->hasHeldButtons())
            return false;

        const auto position = g_pInputManager->getMouseCoordsInternal();
        if (g_pInputManager->m_relay.popupFromCoords(position))
            return false;
        const auto monitor = State::monitorState()->query().vec(position).run();
        if (!monitor)
            return false;

        // Match the compositor's layer input hit tests before considering a
        // window. Transparent masks and popup/subsurface input regions count.
        const auto hitTest = Desktop::viewState()->hitTest();
        Vector2D local;
        PHLLS layer;
        // Same test as CInputManager::mouseMoveUnified's HAS_EXCLUSIVE_FULLSCREEN.
        const auto workspace = monitor->m_activeSpecialWorkspace ? monitor->m_activeSpecialWorkspace : monitor->m_activeWorkspace;
        const bool fullscreen =
            (Fullscreen::controller()->hasFullscreen(workspace) && Fullscreen::controller()->getFullscreenModes(workspace).internal == Fullscreen::FSMODE_FULLSCREEN) ||
            (Fullscreen::controller()->hasFullscreen(monitor) && Fullscreen::controller()->getFullscreenModes(monitor).internal == Fullscreen::FSMODE_FULLSCREEN);
        const auto layerTakesInput = [&](const PHLLS& hit) {
            return hit && hit->m_layer >= ZWLR_LAYER_SHELL_V1_LAYER_TOP &&
                (!fullscreen || hit->m_layer == ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY || (hit->m_flags & Desktop::View::LAYER_FLAG_ABOVE_FULLSCREEN));
        };
        if (hitTest.layerPopupSurfaceAt(position, monitor, &local, &layer) && layerTakesInput(layer))
            return false;
        for (const auto index : {ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY, ZWLR_LAYER_SHELL_V1_LAYER_TOP}) {
            layer.reset();
            if (hitTest.layerSurfaceAt(position, &monitor->m_layerSurfaceLayers[index], &local, &layer) && layerTakesInput(layer))
                return false;
        }

        auto& noFocus = source->m_ruleApplicator->noFocus();
        const bool owned = noFocus.hasValue() && noFocus.getPriority() == NO_FOCUS_PRIORITY && noFocus.value();
        struct SRestoreEligibility {
            Desktop::Types::COverridableVar<bool>& property;
            bool owned;
            ~SRestoreEligibility() { if (owned) property.set(true, NO_FOCUS_PRIORITY); }
        } restore{noFocus, owned};
        if (owned)
            noFocus.set(false, NO_FOCUS_PRIORITY);

        // windowAt is a pure query. The release override is restored by the
        // scope guard before finish can focus or dispatch anything.
        const auto priorityWindow = hitTest.windowAt(position, Desktop::View::FOCUS_PRIORITY);
        if (priorityWindow && priorityWindow != source)
            return false;
        return hitTest.windowAt(position, Desktop::View::ALLOW_FLOATING | Desktop::View::RESERVED_EXTENTS | Desktop::View::INPUT_EXTENTS) == source;
    }

    void pointerFocusChanged() {
        if (!m_released || m_clearingPointer)
            return;

        const auto source = m_source.lock();
        if (!source) {
            finish(false);
            return;
        }
        const auto surface = g_pSeatManager->m_state.pointerFocus.lock();
        if (belongsToWindow(source, surface)) {
            blockSourcePointer();
            return;
        }

        m_blocked = false;
        if (surface)
            clearArrow(); // Other applications keep their own pointer shapes.
    }

    void blockSourcePointer() {
        const std::weak_ptr<void> lifetime = m_lifetime;
        m_blocked = true;
        if (!m_arrowOwned) {
            m_arrowOwned = true;
            Pointer::Cursor::overrideController->setOverride("left_ptr", ARROW_PRIORITY);
            if (lifetime.expired() || !m_released)
                return;
        }
        m_clearingPointer = true;
        g_pSeatManager->setPointerFocus(nullptr, {});
        if (!lifetime.expired())
            m_clearingPointer = false;
    }

    void clearArrow() {
        if (!m_arrowOwned)
            return;
        m_arrowOwned = false;
        Pointer::Cursor::overrideController->unsetOverride(ARROW_PRIORITY);
    }

    bool attachController(const PHLLS& layer) {
        if (!m_released || m_controller || !layer || !layer->mapped() || layer->m_namespace != CONTROLLER_NAMESPACE || layer->m_monitor != m_sourceMonitor)
            return false;
        m_controller = layer;
        stopControllerTimeout();
        return true;
    }

    void stopControllerTimeout() {
        stopTimer(m_acquireController);
    }

    bool m_released = false;
    bool m_blocked = false;
    bool m_clearingPointer = false;
    bool m_arrowOwned = false;
    const XWMActivateSurface m_activateXWM;
    PHLWINDOWREF m_source;
    PHLMONITORREF m_sourceMonitor;
    PHLLSREF m_controller;
    std::optional<bool> m_savedNoFocus;
    SP<CEventLoopTimer> m_acquireController;
    bool m_resumePending = false;
    uint64_t m_resumeGeneration = 0;
    PHLWINDOWREF m_pendingResumeSource;
    PHLLSREF m_pendingResumeController;
    Desktop::eFocusReason m_pendingResumeReason = Desktop::FOCUS_REASON_KEYBIND;
    SP<CEventLoopTimer> m_resumeControllerTimeout;
    UP<SEventLoopDoLaterLock> m_deferredResume;
    std::shared_ptr<void> m_lifetime = std::make_shared<int>();
    CHyprSignalListener m_pointerFocus, m_motion, m_button, m_sourceClose, m_layerOpen, m_layerClose;
};

std::unique_ptr<CMouseRelease> releaseState;
HANDLE pluginHandle = nullptr;

void pushBooleanField(lua_State* state, const char* key, bool value) {
    lua_pushboolean(state, value);
    lua_setfield(state, -2, key);
}

void pushStringField(lua_State* state, const char* key, const std::string& value) {
    lua_pushlstring(state, value.data(), value.size());
    lua_setfield(state, -2, key);
}

int captureLua(lua_State* state) {
    const auto capture = currentCapture();
    lua_createtable(state, 0, 3);
    pushBooleanField(state, "constrained", capture.window != nullptr);
    pushBooleanField(state, "locked", capture.constraint && capture.constraint->isLocked());
    pushStringField(state, "window", address(capture.window));
    return 1;
}

int stateLua(lua_State* state) {
    lua_createtable(state, 0, 5);
    pushBooleanField(state, "released", releaseState && releaseState->released());
    pushStringField(state, "source", releaseState ? releaseState->sourceAddress() : "");
    pushBooleanField(state, "blocked", releaseState && releaseState->blocked());
    pushStringField(state, "controller", releaseState ? releaseState->controllerAddress() : "");
    pushBooleanField(state, "controller_focused", releaseState && releaseState->controllerFocused());
    return 1;
}

int beginLua(lua_State* state) {
    bool started = false;
    if (releaseState && lua_type(state, 1) == LUA_TSTRING) {
        size_t size = 0;
        const char* requestedAddress = lua_tolstring(state, 1, &size);
        try {
            started = releaseState->begin(std::string_view{requestedAddress, size});
        } catch (...) {
            if (releaseState)
                releaseState->finish(false);
        }
    }
    lua_pushboolean(state, started);
    return 1;
}

int resumeLua(lua_State* state) {
    lua_pushboolean(state, releaseState && releaseState->finish(true));
    return 1;
}

int acquireLua(lua_State* state) {
    lua_pushboolean(state, releaseState && releaseState->acquire());
    return 1;
}

int cancelLua(lua_State* state) {
    lua_pushboolean(state, releaseState && releaseState->finish(false));
    return 1;
}

constexpr std::pair<const char*, PLUGIN_LUA_FN> LUA_FUNCTIONS[] = {
    {"capture", captureLua}, {"state", stateLua}, {"begin", beginLua}, {"acquire", acquireLua}, {"resume", resumeLua}, {"cancel", cancelLua},
};
}

APICALL EXPORT std::string PLUGIN_API_VERSION() {
    return HYPRLAND_API_VERSION;
}

APICALL EXPORT PLUGIN_DESCRIPTION_INFO PLUGIN_INIT(HANDLE handle) {
    if (std::strcmp(__hyprland_api_get_hash(), __hyprland_api_get_client_hash()) != 0)
        throw std::runtime_error("goose-mouse-release: Hyprland build does not match the compiled plugin headers");

    pluginHandle = handle;
    try {
        releaseState = std::make_unique<CMouseRelease>(resolveXWMActivateSurface(handle));
        for (const auto& [name, function] : LUA_FUNCTIONS) {
            if (!HyprlandAPI::addLuaFunction(handle, PLUGIN_NAMESPACE, name, function))
                throw std::runtime_error("goose-mouse-release: could not register Lua functions");
        }
    } catch (...) {
        for (const auto& [name, _] : LUA_FUNCTIONS)
            HyprlandAPI::removeLuaFunction(handle, PLUGIN_NAMESPACE, name);
        releaseState.reset();
        pluginHandle = nullptr;
        throw;
    }
    return {"goose-mouse-release", "Release an actively constrained application's mouse until explicit return", "xhr1s", "0.1.0"};
}

APICALL EXPORT void PLUGIN_EXIT() {
    releaseState.reset();
    for (const auto& [name, _] : LUA_FUNCTIONS)
        HyprlandAPI::removeLuaFunction(pluginHandle, PLUGIN_NAMESPACE, name);
    pluginHandle = nullptr;
}
