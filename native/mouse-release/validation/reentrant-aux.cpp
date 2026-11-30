#include <hyprland/src/plugins/PluginAPI.hpp>
#include <hyprland/src/plugins/PluginSystem.hpp>
#include <hyprland/src/desktop/state/WindowState.hpp>
#include <hyprland/src/desktop/view/window/Window.hpp>
#include <hyprland/src/desktop/rule/windowRule/WindowRuleApplicator.hpp>
#include <hyprland/src/managers/input/InputManager.hpp>
extern "C" {
#include <lua.h>
}
#include <cstdlib>
#include <cstring>
#include <format>
#include <stdexcept>
#include <string>
static HANDLE auxHandle;
static bool fired=false,loaded=false;
static std::string error;
static int swapLua(lua_State *L) {
    if(fired || lua_type(L,1)!=LUA_TSTRING) {lua_pushboolean(L,false);return 1;}
    const std::string path=lua_tostring(L,1);
    if(!path.starts_with("/fixture/plugin-final-") || !path.ends_with(".so")) {lua_pushboolean(L,false);return 1;}
    auto *target=g_pPluginSystem->getPluginByPath(path);
    if(!target || target->m_handle==auxHandle) {lua_pushboolean(L,false);return 1;}
    fired=true; // Set before unload, because cleanup may emit the guarded event.
    g_pPluginSystem->unloadPlugin(target,false);
    g_pPluginSystem->loadPlugin(path,SPECIAL_PID_TYPE_CONFIG)->then([](SP<CPromiseResult<CPlugin*>> result) {
        if(result->hasError())error=result->error();else loaded=result->result()!=nullptr;
    });
    lua_pushboolean(L,loaded);return 1;
}
static int stateLua(lua_State *L) {
    lua_newtable(L);
    lua_pushboolean(L,fired);lua_setfield(L,-2,"fired");
    lua_pushboolean(L,loaded);lua_setfield(L,-2,"loaded");
    lua_pushstring(L,error.c_str());lua_setfield(L,-2,"error");
    lua_pushboolean(L,g_pInputManager->hasHeldButtons());lua_setfield(L,-2,"held_buttons");
    if(lua_type(L,1)==LUA_TSTRING) {
        const std::string requested=lua_tostring(L,1);
        for(const auto &window:Desktop::windowState()->windows()) {
            if(std::format("0x{:x}",reinterpret_cast<uintptr_t>(window.get()))==requested) {
                lua_pushboolean(L,window->m_ruleApplicator->noFocus().valueOrDefault());lua_setfield(L,-2,"no_focus");break;
            }
        }
    }
    return 1;
}
APICALL EXPORT std::string PLUGIN_API_VERSION() {return HYPRLAND_API_VERSION;}
APICALL EXPORT PLUGIN_DESCRIPTION_INFO PLUGIN_INIT(HANDLE handle) {
    const char *runtime=std::getenv("XDG_RUNTIME_DIR"),*marker=std::getenv("MOUSE_RELEASE_PRIVATE_FIXTURE");
    if(!marker || std::strcmp(marker,"1") || !runtime || (std::strncmp(runtime,"/fixture/runtime-",17) && std::strncmp(runtime,"/fixture/r-",11)))
        throw std::runtime_error("Fixture auxiliary plugin refuses non-private compositor");
    if(std::strcmp(__hyprland_api_get_hash(),__hyprland_api_get_client_hash()))throw std::runtime_error("Fixture ABI mismatch");
    auxHandle=handle;fired=false;loaded=false;error.clear();
    if(!HyprlandAPI::addLuaFunction(handle,"fixture_reentry","swap",swapLua) || !HyprlandAPI::addLuaFunction(handle,"fixture_reentry","state",stateLua))
        throw std::runtime_error("Fixture Lua registration failed");
    return {"fixture-reentry","Isolated synchronous native unload/reload receipt","fixture","1"};
}
APICALL EXPORT void PLUGIN_EXIT() {
    HyprlandAPI::removeLuaFunction(auxHandle,"fixture_reentry","swap");
    HyprlandAPI::removeLuaFunction(auxHandle,"fixture_reentry","state");
}
