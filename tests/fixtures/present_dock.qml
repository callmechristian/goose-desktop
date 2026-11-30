import QtQuick
import QtQuick.Layouts
import Quickshell
import "goose-style"

// For tests/test_present_dock.py (the shell's own files are copied beside it): the dock's DesktopUtilities on the real
// DesktopUtilitiesModel (no files watched; the statuses are fed by hand) in a FloatingWindow of a real Quickshell,
// offscreen. The presenting pill (its clock, its stop), the privacy chip it replaces, the Present split tile in the
// tools popover (toggle, pending, chevron), and what each click launches. Logs PASS and FAIL lines, then ALL PASSED or
// FAILED n.
FloatingWindow {
    id: win
    visible: true
    implicitWidth: 900
    implicitHeight: 640
    color: Theme.bg

    property int failures: 0
    property var launched: []
    readonly property string helper: "/home/xhr1s/.local/bin/desktop-presentation"
    readonly property string present: helper + " --notify-errors present"

    function check(name, actual, expected) {
        if (JSON.stringify(actual) === JSON.stringify(expected))
            console.log("PASS " + name);
        else {
            failures++;
            console.log("FAIL " + name + ": got " + JSON.stringify(actual) + ", wanted " + JSON.stringify(expected));
        }
    }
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
    function presenting(over) {
        return Object.assign({active: true, since: Math.floor(Date.now() / 1000) - 64,
                              mirror: {from: "eDP-1", to: "HDMI-A-1"}, clicker: true, pdf: false, frozen: false}, over || {});
    }
    function last() { return launched.length ? launched[launched.length - 1] : ""; }
    function chip() { return find(tools, "presentChip"); }
    function stopButton() { return find(tools, "presentStopButton"); }
    function privacy() { return find(tools, "presentationChip"); }
    function tile() { return find(tools, "presentationButton"); }
    function chevron() { return find(tools, "presentMenuButton"); }

    DesktopUtilitiesModel {
        id: model
        watchEnabled: false
        onLaunch: command => win.launched.push(command.join(" "))
    }
    Rectangle {
        id: island
        x: 40
        y: win.height - height - 24
        width: row.implicitWidth + 2 * Theme.s2
        height: Theme.controlLg + 2 * Theme.s2
        radius: Theme.radiusLg
        color: Theme.surface
        RowLayout {
            id: row
            anchors.centerIn: parent
            DesktopUtilities {
                id: tools
                utilities: model
                popupAnchor: island
            }
        }
    }

    // Steps run one after the other; each waits for its condition (at most 6 s) before the next.
    property var steps: []
    property int at: 0
    function next() {
        if (at >= steps.length) {
            console.log(failures === 0 ? "ALL PASSED" : "FAILED " + failures);
            Qt.exit(failures === 0 ? 0 : 1);
            return;
        }
        const s = steps[at++];
        try { s.run(); } catch (e) { failures++; console.log("FAIL " + s.name + ": " + e); }
        poll.condition = s.until || function () { return true; };
        poll.verify = s.verify;
        poll.name = s.name;
        poll.left = 6000;
        poll.start();
    }
    Timer {
        id: poll
        interval: 25
        repeat: true
        property var condition: null
        property var verify: null
        property string name: ""
        property int left: 0
        onTriggered: {
            left -= interval;
            let ok = false;
            try { ok = condition(); } catch (e) { ok = false; }
            if (ok || left <= 0) {
                stop();
                if (!ok) { win.failures++; console.log("FAIL " + name + ": timed out waiting"); }
                else if (verify) {
                    try { verify(); } catch (e) { win.failures++; console.log("FAIL " + name + ": " + e); }
                }
                win.next();
            }
        }
    }

    Component.onCompleted: {
        steps = [
            {name: "idle: no pill and no privacy chip", run: function () {
                 model.receivePresentation(win.status(null, {active: false, mode: "auto", reason: "Ready for recording / sharing"}));
             },
             verify: function () {
                 check("nothing presents", [model.presenting, win.chip().visible, win.privacy().visible], [false, false, false]);
             }},
            {name: "presenting with a mirror shows the pill", run: function () {
                 model.receivePresentation(win.status(win.presenting()));
             },
             until: function () { return win.chip().visible; },
             verify: function () {
                 check("the clock", /^1:0[4-9]$/.test(win.chip().label), true);
                 check("the pill's tone and stop", [win.chip().tone, win.stopButton().visible, win.stopButton().tone], ["accent", true, "accent"]);
                 check("its hint", win.chip().hint.replace(/^Presenting [0-9:]+/, "Presenting T"),
                       "Presenting T · Mirroring to HDMI-A-1 · Presenting options");
                 check("the privacy chip gives way", win.privacy().visible, false);
             }},
            {name: "the stop ends the presentation", run: function () { win.stopButton().clicked(); },
             verify: function () { check("present off", win.last(), win.present + " off"); }},
            {name: "the chip opens the presenting options", run: function () { win.chip().clicked(); },
             verify: function () { check("present menu", win.last(), win.present + " menu"); }},
            {name: "the tools popover opens", run: function () { tools.openPopover(); },
             until: function () { return tools.popupVisible && win.tile() !== null; },
             verify: function () {
                 check("the Present tile", [win.tile().text, win.tile().status, win.tile().on, win.tile().toggles],
                       ["Present", "Mirroring", true, true]);
                 check("its chevron", [win.chevron().on, win.chevron().hint],
                       [true, "Presenting options · Mirror, draw, zoom, a PDF, presentation mode"]);
             }},
            {name: "a click on the tile asks to stop and says so at once", run: function () { win.tile().clicked(); },
             verify: function () {
                 check("present toggle", win.last(), win.present + " toggle");
                 check("pending", [win.tile().on, win.tile().status], [false, "Stopping"]);
                 check("the popover stays", tools.popupVisible, true);
             }},
            {name: "the status settles it", run: function () {
                 model.receivePresentation(win.status(null, {active: false, mode: "auto", reason: "Ready for recording / sharing"}));
             },
             until: function () { return !win.chip().visible; },
             verify: function () {
                 check("off", [win.tile().on, win.tile().status], [false, "Off"]);
                 check("its hint", win.tile().hintText,
                       "Start presenting · Super+Shift+P · Hides notifications, keeps the screen awake and mirrors to a projector");
             }},
            {name: "a start is pending as Starting", run: function () { win.tile().clicked(); },
             verify: function () { check("starting", [win.tile().on, win.tile().status, win.last()], [true, "Starting", win.present + " toggle"]); }},
            {name: "a start that never lands settles back", run: function () {},
             until: function () { return win.tile().status === "Off"; }, verify: function () { check("back off", win.tile().on, false); }},
            {name: "the chevron opens the options and closes the popover", run: function () { win.chevron().clicked(); },
             until: function () { return !tools.popupVisible; },
             verify: function () { check("present menu", win.last(), win.present + " menu"); }},
            {name: "privacy on its own keeps its chip", run: function () {
                 model.receivePresentation(win.status(undefined, {active: true, mode: "auto", reason: "Recording"}));
             },
             verify: function () {
                 check("chips", [win.privacy().visible, win.chip().visible], [true, false]);
                 win.privacy().clicked();
                 check("the privacy menu", win.last(), win.helper + " menu");
             }},
            {name: "an unreadable status keeps the last presentation", run: function () {
                 model.receivePresentation(win.status(win.presenting({pdf: true, mirror: null})));
                 model.receivePresentation("{not json");
             },
             verify: function () {
                 check("still presenting", [model.presenting, model.presentation.available, win.chip().visible], [true, false, true]);
                 // Unknown is warning (DESIGN.md), the reason first in the tooltip; the stop still ends it.
                 check("the warning tone", [win.chip().tone, win.stopButton().tone, win.stopButton().visible],
                       ["warning", "warning", true]);
                 check("the reason first", win.chip().hint.replace(/ [0-9]+:[0-9:]+ /, " T "),
                       "Presenting, status unavailable · T · PDF open · Presenting options");
                 tools.openPopover();
             }},
            {name: "the tile says unavailable and opens the options", run: function () {},
             until: function () { return tools.popupVisible && win.tile() !== null; },
             verify: function () {
                 check("unavailable", [win.tile().status, win.tile().toggles], ["Unavailable", false]);
                 win.tile().clicked();
                 check("present menu", win.last(), win.present + " menu");
             }},
            {name: "a PDF shows on the tile", run: function () {
                 model.receivePresentation(win.status(win.presenting({pdf: true, mirror: null})));
                 tools.openPopover();
             },
             until: function () { return tools.popupVisible && win.tile() !== null && win.tile().status === "Showing a PDF"; },
             verify: function () {
                 check("a readable status brings the accent back", [win.chip().tone, win.stopButton().tone],
                       ["accent", "accent"]);
             }},
        ];
        next();
    }
}
