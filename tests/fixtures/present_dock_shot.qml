import QtQuick
import QtQuick.Layouts
import Quickshell
import "goose-style"

// A render of the dock's presenting pill and the Present tile, for uishot (`uishot.py fixture`, or uishot.shoot from a
// script): the real DesktopUtilities on the real model, statuses fed by hand. STATE is one of idle, presenting,
// recording (presenting while a recording runs), pdf, privacy (privacy mode alone), unavailable (presenting, then a
// status that can't be read: the warning tone); SCALE the interface size. The
// tools popover is its own window, so it is grabbed on its own and composited above the island (uishot's LAYER lines;
// its rounded corners, black in a software grab, become transparent there).
FloatingWindow {
    id: win
    visible: true
    implicitWidth: Math.round(760 * shotScale)
    implicitHeight: Math.round(640 * shotScale)
    color: Theme.bg

    readonly property string dest: DEST
    readonly property string shotState: "STATE"
    readonly property real shotScale: SCALE
    readonly property bool withPopover: shotState !== "privacy"

    function find(item, name) {
        if (!item) return null;
        if (item.objectName === name) return item;
        const kids = item.data || item.children || [];
        for (let i = 0; i < kids.length; ++i) {
            const hit = find(kids[i], name);
            if (hit) return hit;
        }
        return null;
    }
    function status(present, over) {
        return JSON.stringify(Object.assign({active: true, mode: "on", reason: "Presenting", sharing_count: 0,
            recording: false, detection_available: true, notifications_suppressed: true, notification_error: false,
            preview_error: false, present: present}, over || {}));
    }
    function apply() {
        const now = Math.floor(Date.now() / 1000);
        const mirrored = {active: true, since: now - 754, mirror: {from: "eDP-1", to: "HDMI-A-1"}, clicker: true,
                          pdf: false, frozen: false};
        if (shotState === "idle")
            model.receivePresentation(status(null, {active: false, mode: "auto", reason: "Ready for recording / sharing"}));
        else if (shotState === "privacy")
            model.receivePresentation(status(null, {active: true, mode: "auto", reason: "Recording"}));
        else if (shotState === "pdf")
            model.receivePresentation(status(Object.assign({}, mirrored, {mirror: null, pdf: true, since: now - 1325})));
        else
            model.receivePresentation(status(mirrored));
        if (shotState === "unavailable")
            model.receivePresentation("{not json");
        if (shotState === "recording" || shotState === "privacy")
            model.receiveCapture(JSON.stringify({recording: true, started_at: now - 95, audio: "system"}));
    }

    DesktopUtilitiesModel {
        id: model
        watchEnabled: false
    }
    Rectangle {
        id: stage
        anchors.fill: parent
        color: Theme.bg
        Rectangle {
            id: island
            x: stage.width - width - 24
            y: stage.height - height - 16
            width: row.implicitWidth + 2 * Theme.s2
            height: Theme.controlLg + 2 * Theme.s2
            radius: Theme.radiusLg
            color: Theme.surface
            RowLayout {
                id: row
                anchors.centerIn: parent
                spacing: Theme.s1
                DesktopUtilities {
                    id: tools
                    utilities: model
                    popupAnchor: island
                }
            }
        }
    }

    // The kit reads the interface size file after start-up: set the scale again once it has.
    Timer {
        interval: 200
        running: true
        onTriggered: {
            GooseMetrics.scale = win.shotScale;
            win.apply();
            if (win.withPopover)
                tools.openPopover();
            shot.start();
        }
    }
    Timer {
        id: shot
        interval: 2600
        onTriggered: win.capture()
    }
    function capture() {
        stage.grabToImage(base => {
            base.saveToFile(dest + ".base.png");
            console.log("LAYER base " + dest + ".base.png 0 0");
            const card = withPopover ? find(tools, "toolsCard") : null;
            if (!card || !tools.popupVisible) {
                console.log("SHOT_DONE " + dest);
                Qt.quit();
                return;
            }
            card.grabToImage(layer => {
                layer.saveToFile(dest + ".pop0b.png");
                const x = Math.round(island.x + island.width - card.width);
                const y = Math.round(island.y - card.height - Theme.s2);
                console.log("LAYER content " + dest + ".pop0b.png " + x + " " + y);
                console.log("SHOT_DONE " + dest);
                Qt.quit();
            });
        });
    }
}
