pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import "goose-style"
import "Present.js" as Present
import "Capture.js" as Capture

// Live activity chips (recording, instant replay, microphone, speech, presenting, presentation) and the
// desktop tools popover: tool tiles (Keep awake, Instant replay and Present toggle in place; the others
// open their tool's menu), plus quick switches for Do not disturb and muting speech.
RowLayout {
    id: control
    required property var utilities
    property var notifications: null
    property var powerState: null
    property var workspace: null
    property string wallpaperConfigPath: "/home/xhr1s/.config/xhr1s-backgrounds/config.json"
    property var pausedWallpaperWorkspaces: []
    property bool wallpaperConfigAvailable: false
    readonly property int workspaceId: {
        const id = workspace ? workspace.id : 0;
        if (workspace && String(workspace.name || "").startsWith("mouse-free-")) return 0;
        return Number.isSafeInteger(id) && id >= 1 && id <= 999 ? id : 0;
    }
    readonly property bool wallpaperAllowed: wallpaperConfigAvailable
        && pausedWallpaperWorkspaces.indexOf(workspaceId) < 0
    property bool panelVisible: true
    // The island the popover lines up with (its right edge); the button otherwise.
    property Item popupAnchor: null
    readonly property bool popupVisible: popup.visible
    signal launch(list<string> command)
    spacing: Theme.s1
    onPanelVisibleChanged: if (!panelVisible) closePopover(false)

    readonly property bool keepAwake: powerState !== null && powerState.available === true && powerState.keepAwake === true
    readonly property bool powerKnown: powerState !== null && powerState.available === true
    // Each live activity is one split pill; activities sit s3 apart.
    readonly property int activityGap: Theme.s3 - spacing
    readonly property int stopWidth: Theme.controlSm
    readonly property int splitGap: GooseMetrics.px(2)
    // The three dock popovers share GoosePopup's width.
    readonly property int popoverWidth: GooseMetrics.px(400)
    readonly property string captureTone: utilities.capture.available === true ? "danger" : "warning"
    // A presentation whose status can't be read stays as last known, in the warning tone (unknown is warning).
    readonly property string presentTone: utilities.presentation.available === true ? "accent" : "warning"
    // The replay pill's look and words (Capture.js): danger like every capture of the screen.
    readonly property var replayChip: Capture.replayChip(utilities.replay, GooseStyle.duration)
    readonly property string dictationTone: utilities.microphoneActive ? "danger" : "accent"

    function receiveWallpaperConfig(raw): void {
        try {
            const config = JSON.parse(raw);
            const paused = config && config.paused_workspaces !== undefined ? config.paused_workspaces : [];
            // Version 3 (per-workspace sources and Flow groups) keeps version 2's paused_workspaces.
            if (!config || (config.version !== 2 && config.version !== 3) || !Array.isArray(paused) || paused.length > 128
                || !paused.every(id => Number.isSafeInteger(id) && id >= 1 && id <= 999)
                || new Set(paused).size !== paused.length)
                throw new Error("Invalid wallpaper configuration");
            pausedWallpaperWorkspaces = paused;
            wallpaperConfigAvailable = true;
        } catch (_) {
            pausedWallpaperWorkspaces = [];
            wallpaperConfigAvailable = false;
        }
    }

    function toggleWallpaperMotion(): void {
        if (workspaceId > 0 && wallpaperConfigAvailable)
            launch(["/home/xhr1s/.local/bin/desktop-background",
                "--workspace", String(workspaceId), "motion", "toggle"]);
    }

    FileView {
        path: control.wallpaperConfigPath
        watchChanges: control.wallpaperConfigPath.length > 0
        printErrors: false
        onFileChanged: reload()
        onLoaded: control.receiveWallpaperConfig(text())
        onLoadFailed: {
            control.pausedWallpaperWorkspaces = [];
            control.wallpaperConfigAvailable = false;
        }
    }

    function openPopover(): void {
        if (popup.visible) frame.enter();
        else popup.visible = true;
    }
    // Animated closes fade out; a close that hands over to another surface is immediate.
    function closePopover(animated): void {
        if (!popup.visible) return;
        if (animated) frame.leave();
        else popup.visible = false;
    }
    function togglePopover(): void {
        if (popup.visible && !frame.leaving) closePopover(true);
        else openPopover();
    }
    function openPowerMenu(): void {
        closePopover(false);
        launch(["/home/xhr1s/.local/bin/desktop-power", "--notify-errors", "menu"]);
    }

    // Live activity: the chip opens the tool's menu, the square stops it.
    RowLayout {
        visible: control.utilities.recording
        Layout.rightMargin: control.activityGap
        spacing: control.splitGap
        PanelButton {
            objectName: "captureButton"
            segment: "start"
            liveDot: true
            label: control.utilities.elapsedText
            monospaced: true
            tone: control.captureTone
            enabled: control.utilities.enabled
            hint: (control.utilities.capture.available ? "Recording · " : "Recording, status unavailable · ")
                + control.utilities.audioLabel + " · " + control.utilities.elapsedText + " · Capture controls"
            onClicked: control.utilities.openCaptureMenu()
        }
        // The camera bubble (desktop-webcam), shown or hidden mid-recording. While it shows, a dot sits on the
        // camera's corner: the icon stays centred, and the chip's leading dot stays the one mark of a live recording.
        PanelButton {
            id: webcamSegment
            objectName: "captureWebcamButton"
            visible: control.utilities.webcamAvailable
            segment: "middle"
            iconName: "webcam"
            toggles: true
            selected: control.utilities.webcamVisible
            tone: control.captureTone
            enabled: control.utilities.enabled
            hint: Capture.webcamHint(control.utilities.webcamVisible)
            onClicked: control.utilities.toggleWebcam()
            Rectangle {
                objectName: "captureWebcamMark"
                readonly property int size: GooseMetrics.px(6)
                visible: control.utilities.webcamVisible
                // Centred on the icon's top-right corner, clear of the camera's ring.
                x: Math.round((webcamSegment.width + webcamSegment.iconSize - size) / 2)
                y: Math.round((webcamSegment.height - webcamSegment.iconSize - size) / 2)
                width: size
                height: size
                radius: size / 2
                color: webcamSegment.foreground
            }
        }
        PanelButton {
            objectName: "captureStopButton"
            segment: "end"
            stopMark: true
            implicitWidth: control.stopWidth
            tone: control.captureTone
            enabled: control.utilities.enabled
            hint: "Stop screen recording"
            onClicked: control.utilities.stopRecording()
        }
    }
    // Instant replay while its buffer runs: the chip saves (as Alt+F10 does; right-click for its
    // menu), the square turns it off.
    RowLayout {
        visible: control.utilities.replayActive
        Layout.rightMargin: control.activityGap
        spacing: control.splitGap
        PanelButton {
            objectName: "replayButton"
            segment: "start"
            iconName: control.replayChip.icon
            label: control.replayChip.label
            tone: control.replayChip.tone
            enabled: control.utilities.enabled
            hint: control.replayChip.hint
            onClicked: control.utilities.saveReplay()
            TapHandler {
                acceptedButtons: Qt.RightButton
                onTapped: control.utilities.openReplayMenu()
            }
        }
        PanelButton {
            objectName: "replayStopButton"
            segment: "end"
            stopMark: true
            implicitWidth: control.stopWidth
            tone: control.replayChip.tone
            enabled: control.utilities.enabled
            hint: "Turn instant replay off · Super+Alt+R"
            onClicked: control.utilities.stopReplay()
        }
    }
    // Voice: the dictation and speech pills carry a mini VoiceOrb (the "you" palette
    // while you speak, the character's skin once the turn is its own).
    DictationBadge {
        utilities: control.utilities
        Layout.rightMargin: control.activityGap
    }
    // Speech: a live pill (Mute, Stop) while it plays.
    SpeechBadge {
        utilities: control.utilities
        Layout.rightMargin: control.activityGap
    }
    // Muted speech: a quiet chip that stays until unmuted (from its menu, the
    // tools switch or Super+Ctrl+M). Muting stops speech, so it replaces the pill.
    PanelButton {
        objectName: "speechMutedButton"
        visible: control.utilities.speech.muted === true
        Layout.rightMargin: control.activityGap
        iconName: "volume-x"
        label: "Muted"
        enabled: control.utilities.enabled
        hint: "Speech muted · Super+Ctrl+M to unmute · Speech controls"
        onClicked: control.utilities.openSpeechMenu()
    }
    // Presenting: the chip (the presenter's clock) opens the presenting options, the square ends it.
    RowLayout {
        visible: control.utilities.presenting
        Layout.rightMargin: control.activityGap
        spacing: control.splitGap
        PanelButton {
            objectName: "presentChip"
            segment: "start"
            iconName: "presentation"
            label: control.utilities.presentElapsedText
            monospaced: true
            tone: control.presentTone
            enabled: control.utilities.enabled
            hint: Present.chipHint(control.utilities.present, control.utilities.presentElapsedText,
                                   control.utilities.presentation.available === true)
            onClicked: control.utilities.openPresentMenu()
        }
        PanelButton {
            objectName: "presentStopButton"
            segment: "end"
            stopMark: true
            implicitWidth: control.stopWidth
            tone: control.presentTone
            enabled: control.utilities.enabled
            hint: "Stop presenting · Super+Shift+P"
            onClicked: control.utilities.stopPresenting()
        }
    }
    // Presentation mode on its own (a recording, a screen share, or switched on); while presenting, the pill says it.
    PanelButton {
        objectName: "presentationChip"
        visible: control.utilities.presentationActive && !control.utilities.presenting
        Layout.rightMargin: control.activityGap
        iconName: "presentation"
        selected: true
        enabled: control.utilities.enabled
        hint: "Presentation mode on · " + control.utilities.presentation.reason + " · Presentation controls"
        onClicked: control.utilities.openPresentationMenu()
    }
    PanelButton {
        id: toolsButton
        objectName: "toolsButton"
        iconName: "layout-grid"
        held: popup.visible && !frame.leaving
        showIndicator: false
        hint: "Desktop tools · Wallpaper animation, capture, instant replay, dictation, speech, clipboard and presentation"
        onClicked: control.togglePopover()
    }

    // A switch whose state lives in a model: it flips at once and settles on
    // the model's value when that changes (or after a few seconds if it never does).
    component ModelSwitch: GooseSwitch {
        id: modelSwitch
        property bool modelChecked: false
        property bool pending: false
        property bool pendingChecked: false
        signal requested()
        Layout.fillWidth: true
        Layout.preferredHeight: Theme.controlMd
        checkable: false
        checked: pending ? pendingChecked : modelChecked
        onModelCheckedChanged: pending = false
        onClicked: {
            pendingChecked = !checked;
            pending = true;
            settle.restart();
            requested();
        }
        Accessible.checkable: true
        Accessible.checked: checked
        Timer { id: settle; interval: 4000; onTriggered: modelSwitch.pending = false }
    }

    PopupWindow {
        id: popup
        visible: false
        grabFocus: true
        anchor.item: control.popupAnchor || toolsButton
        // The anchor rect stays inside the panel window: its right edge is the
        // island's right edge plus the shadow room (the screen edge at most).
        anchor.rect.x: control.popupAnchor ? control.popupAnchor.width + frame.sideRoom - 1 : 0
        anchor.rect.y: frame.bottomRoom - (control.popupAnchor ? Theme.s2 : Theme.s3)
        anchor.rect.width: 1
        anchor.rect.height: 1
        anchor.edges: control.popupAnchor ? Edges.Top | Edges.Right : Edges.Top | Edges.Left
        anchor.gravity: control.popupAnchor ? Edges.Top | Edges.Left : Edges.Top | Edges.Right
        anchor.adjustment: PopupAdjustment.SlideX | PopupAdjustment.FlipY
        implicitWidth: frame.implicitWidth
        implicitHeight: frame.implicitHeight
        color: "transparent"
        // Input only where the card rests, never following the entrance transform.
        mask: Region { item: frame.restItem }
        onVisibleChanged: {
            if (visible) {
                frame.enter();
                Qt.callLater(() => menu.forceActiveFocus());
            }
        }
        // Enter: a fade, a 6px rise and 0.98 -> 1 over durBase; leave: a fade over durFast.
        GoosePopoverFrame {
            id: frame
            anchors.fill: parent
            onLeaveFinished: popup.visible = false
            FocusScope {
                id: menu
                x: frame.sideRoom
                y: frame.topRoom
                width: card.width
                height: card.height
                focus: true
                Keys.onEscapePressed: control.closePopover(true)
                GooseCard {
                    id: card
                    objectName: "toolsCard"
                    width: Math.min(control.popoverWidth, popup.screen ? popup.screen.width - 2 * GooseMetrics.gap : control.popoverWidth)
                    height: implicitHeight
                    fill: Theme.overlay
                    elevation: 2
                    padding: Theme.s4
                    spacing: 0
                    // Header (GoosePopup anatomy): the title, the close X on its first line.
                    RowLayout {
                        Layout.fillWidth: true
                        Layout.bottomMargin: Theme.s3
                        spacing: Theme.s2
                        Text {
                            id: toolsTitle
                            Layout.fillWidth: true
                            text: "Desktop tools"
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            color: Theme.text
                            font.family: Theme.font
                            font.pixelSize: Theme.fontTitle
                            font.weight: Theme.weightSemibold
                            font.letterSpacing: Theme.trackingTight
                        }
                        Item {
                            Layout.preferredWidth: Theme.controlSm
                            Layout.preferredHeight: toolsTitle.implicitHeight
                            Layout.rightMargin: -Theme.space(1.5)
                            GooseIconButton {
                                anchors.centerIn: parent
                                size: "sm"
                                iconName: "x"
                                hint: "Close"
                                onClicked: control.closePopover(true)
                            }
                        }
                    }
                    GridLayout {
                        id: toolsGrid
                        Layout.fillWidth: true
                        columns: 2
                        rowSpacing: Theme.s2
                        columnSpacing: Theme.s2
                        ToolTile {
                            objectName: "captureTile"
                            text: "Capture"
                            iconName: "camera"
                            tone: control.utilities.recording ? control.captureTone : ""
                            status: control.utilities.recording ? "Recording " + control.utilities.elapsedText : "Screenshot, video"
                            hintText: "Screenshots and screen recording · Print for a region · Ctrl+Print records"
                            enabled: control.utilities.enabled
                            onClicked: { control.closePopover(false); control.utilities.openCaptureMenu(); }
                        }
                        // Instant replay turns on and off in place; its chevron opens the replay menu.
                        RowLayout {
                            id: replayCell
                            objectName: "replayCell"
                            property bool pending: false
                            property bool pendingOn: false
                            readonly property bool shownOn: pending ? pendingOn : control.utilities.replayActive
                            readonly property var view: Capture.replayTile(control.utilities.replay, GooseStyle.duration,
                                                                           pending, pendingOn)
                            Layout.fillWidth: true
                            Layout.preferredWidth: 1
                            spacing: control.splitGap
                            Connections {
                                target: control.utilities
                                function onReplayActiveChanged() { replayCell.pending = false; }
                            }
                            // Turning on waits for the recorder's first answer: give it longer than a switch.
                            Timer { id: replaySettle; interval: 8000; onTriggered: replayCell.pending = false }
                            ToolTile {
                                objectName: "replayTile"
                                Layout.fillWidth: true
                                segment: "start"
                                chevron: false
                                toggles: true
                                text: "Instant replay"
                                iconName: "rotate-ccw-clock"
                                on: replayCell.shownOn
                                tone: replayCell.view.tone
                                status: replayCell.view.status
                                hintText: replayCell.view.hint
                                enabled: control.utilities.enabled
                                onClicked: {
                                    replayCell.pendingOn = !replayCell.shownOn;
                                    replayCell.pending = true;
                                    replaySettle.restart();
                                    control.utilities.toggleReplay();
                                }
                            }
                            TileMenuButton {
                                objectName: "replayMenuButton"
                                on: replayCell.shownOn
                                tone: replayCell.view.tone
                                enabled: control.utilities.enabled
                                hint: "Instant replay options · Save, length, sound and screen"
                                onClicked: { control.closePopover(false); control.utilities.openReplayMenu(); }
                            }
                        }
                        ToolTile {
                            objectName: "dictationTile"
                            text: "Dictation"
                            iconName: control.utilities.microphoneActive ? "mic" : control.utilities.dictationBusy ? "audio-lines" : "mic"
                            tone: control.utilities.dictationBusy ? control.dictationTone : ""
                            status: control.utilities.microphoneActive ? "Listening " + control.utilities.dictationElapsed
                                : control.utilities.dictation.phase === "transcribing" ? "Transcribing"
                                : control.utilities.dictation.phase === "sending" ? "Sending to GoOSe"
                                : control.utilities.dictation.phase === "ready" ? "Review voice"
                                : control.utilities.dictation.phase === "error" ? "Failed, retry"
                                : "Speak to type"
                            hintText: "Local dictation · Super+Ctrl+Space · Voice to agent: Super+Shift+A"
                            enabled: control.utilities.enabled
                            onClicked: { control.closePopover(false); control.utilities.openDictationMenu(); }
                        }
                        ToolTile {
                            objectName: "speechTile"
                            text: "Speech"
                            iconName: "speech"
                            tone: control.utilities.speechBusy && !control.utilities.speech.muted ? "accent" : ""
                            status: control.utilities.speech.muted ? "Muted"
                                : control.utilities.speech.phase === "speaking" ? "Speaking"
                                : control.utilities.speechBusy ? "Preparing"
                                : control.utilities.speech.phase === "error" ? "Failed, retry"
                                : "Read aloud"
                            // Super+Ctrl+Esc stops every voice, GoOSe's own included (as the
                            // dock's Stop and the speech menu's do), so the hint names it for both.
                            hintText: control.utilities.speech.phase === "error" ? "Speech failed · Open controls to retry"
                                : (control.utilities.speechBusy ? control.utilities.speechLabel + " · " : "")
                                  + "Read selection: Super+Ctrl+S · Stop: Super+Ctrl+Esc · Mute: Super+Ctrl+M"
                            enabled: control.utilities.enabled
                            onClicked: { control.closePopover(false); control.utilities.openSpeechMenu(); }
                        }
                        ToolTile {
                            objectName: "clipboardButton"
                            text: "Clipboard"
                            iconName: "clipboard"
                            status: !control.utilities.clipboard.available ? "Unavailable"
                                : control.utilities.clipboardPaused ? "Paused"
                                : control.utilities.clipboard.count === 1 ? "1 item" : control.utilities.clipboard.count + " items"
                            hintText: control.utilities.presentationActive ? "Clipboard history hidden during presentation"
                                : !control.utilities.presentation.available ? "Clipboard hidden while presentation status is unavailable"
                                : !control.utilities.clipboard.available ? "Clipboard history unavailable"
                                : control.utilities.clipboard.count + " items · " + control.utilities.clipboard.pinned + " pinned"
                            enabled: control.utilities.canOpenClipboard
                            onClicked: { control.closePopover(false); control.utilities.openClipboardMenu(); }
                        }
                        // Present toggles in place (presentation mode on, the screen kept awake, the panel mirrored
                        // to a projector); its chevron opens the presenting options,
                        // presentation mode's automatic, on and off among them.
                        RowLayout {
                            id: presentCell
                            property bool pending: false
                            property bool pendingOn: false
                            readonly property bool known: control.utilities.presentation.available === true
                            readonly property bool shownOn: pending ? pendingOn : control.utilities.presenting
                            Layout.fillWidth: true
                            Layout.preferredWidth: 1
                            spacing: control.splitGap
                            Connections {
                                target: control.utilities
                                function onPresentingChanged() { presentCell.pending = false; }
                            }
                            Timer { id: presentSettle; interval: 4000; onTriggered: presentCell.pending = false }
                            ToolTile {
                                objectName: "presentationButton"
                                Layout.fillWidth: true
                                segment: "start"
                                chevron: false
                                toggles: presentCell.known
                                text: "Present"
                                iconName: "presentation"
                                on: presentCell.shownOn
                                status: presentCell.pending ? (presentCell.pendingOn ? "Starting" : "Stopping")
                                    : Present.tileStatus(control.utilities.present, presentCell.known)
                                hintText: Present.tileHint(control.utilities.present, presentCell.known)
                                enabled: control.utilities.enabled
                                onClicked: {
                                    if (!presentCell.known) {
                                        control.closePopover(false);
                                        control.utilities.openPresentMenu();
                                        return;
                                    }
                                    presentCell.pendingOn = !presentCell.shownOn;
                                    presentCell.pending = true;
                                    presentSettle.restart();
                                    control.utilities.togglePresent();
                                }
                            }
                            TileMenuButton {
                                objectName: "presentMenuButton"
                                on: presentCell.shownOn
                                enabled: control.utilities.enabled
                                hint: "Presenting options · Mirror, draw, zoom, a PDF, presentation mode"
                                onClicked: { control.closePopover(false); control.utilities.openPresentMenu(); }
                            }
                        }
                        // Keep awake toggles in place; its chevron opens the power controls.
                        RowLayout {
                            id: keepAwakeCell
                            property bool pending: false
                            property bool pendingOn: false
                            readonly property bool shownOn: pending ? pendingOn : control.keepAwake
                            Layout.fillWidth: true
                            Layout.preferredWidth: 1
                            spacing: control.splitGap
                            Connections {
                                target: control
                                function onKeepAwakeChanged() { keepAwakeCell.pending = false; }
                            }
                            Timer { id: keepAwakeSettle; interval: 4000; onTriggered: keepAwakeCell.pending = false }
                            ToolTile {
                                objectName: "keepAwakeTile"
                                Layout.fillWidth: true
                                segment: "start"
                                chevron: false
                                toggles: control.powerKnown
                                text: "Keep awake"
                                iconName: "coffee"
                                on: keepAwakeCell.shownOn
                                status: !control.powerKnown ? "Unavailable" : keepAwakeCell.shownOn ? "On" : "Off"
                                hintText: control.powerKnown
                                    ? (keepAwakeCell.shownOn ? "Turn keep awake off" : "Keep awake until you turn it off or log out")
                                      + " · Prevents idle and lid sleep"
                                    : "Power status unavailable · Open power controls"
                                onClicked: {
                                    if (!control.powerKnown) {
                                        control.openPowerMenu();
                                        return;
                                    }
                                    keepAwakeCell.pendingOn = !keepAwakeCell.shownOn;
                                    keepAwakeCell.pending = true;
                                    keepAwakeSettle.restart();
                                    control.launch(["/home/xhr1s/.local/bin/desktop-power", "--notify-errors", "keep-awake-toggle"]);
                                }
                            }
                            TileMenuButton {
                                objectName: "powerMenuButton"
                                on: keepAwakeCell.shownOn
                                hint: "Power controls · Lock, sleep, restart"
                                onClicked: control.openPowerMenu()
                            }
                        }
                        // The Task Manager spans the row after an even number of tiles and takes the free
                        // half after an odd one, so the grid keeps its pairs. It opens the app, or brings an
                        // open one forward.
                        ToolTile {
                            objectName: "taskManagerTile"
                            Layout.columnSpan: (toolsGrid.visibleChildren.length - 1) % 2 === 0 ? 2 : 1
                            text: "Task manager"
                            iconName: "activity"
                            status: "See what's running"
                            hintText: "Task manager · End a stuck app, check startup and services · Ctrl+Shift+Esc"
                            onClicked: {
                                control.closePopover(false);
                                control.launch(["/home/xhr1s/.local/bin/desktop-taskmanager"]);
                            }
                        }
                    }
                    GooseDivider {
                        Layout.topMargin: Theme.s4
                        Layout.bottomMargin: Theme.s2
                    }
                    // Quick switches. The models own the state: a click asks them to toggle.
                    ModelSwitch {
                        id: wallpaperMotionSwitch
                        objectName: "toolsWallpaperMotionSwitch"
                        text: control.workspaceId > 0
                            ? "Wallpaper animation · Workspace " + control.workspaceId : "Wallpaper animation"
                        description: control.workspaceId < 1 ? "No regular workspace on this monitor"
                            : !control.wallpaperConfigAvailable ? "Background settings unavailable"
                            : modelChecked ? "Enabled here · Other pause rules still apply"
                            : "Paused on this workspace"
                        modelChecked: control.wallpaperAllowed
                        enabled: control.workspaceId > 0 && control.wallpaperConfigAvailable
                        onRequested: control.toggleWallpaperMotion()
                        Connections {
                            target: control
                            function onWorkspaceIdChanged() { wallpaperMotionSwitch.pending = false; }
                        }
                    }
                    ModelSwitch {
                        objectName: "toolsQuietSwitch"
                        visible: control.notifications !== null
                        text: "Do not disturb"
                        modelChecked: control.notifications !== null && control.notifications.manualQuiet === true
                        onRequested: control.notifications.toggle()
                    }
                    ModelSwitch {
                        objectName: "toolsMuteSpeechSwitch"
                        text: "Mute speech"
                        modelChecked: control.utilities.speech.muted === true
                        enabled: control.utilities.enabled
                        onRequested: control.utilities.muteSpeech()
                    }
                }
            }
        }
    }
}
