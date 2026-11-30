import QtQuick
import QtTest
import "../../home/.config/quickshell/Present.js" as Present

// The dock's view of a presentation (Present.js): what desktop-presentation's status.json "present" object becomes
// (optional, bounded, never an error), the presenter's clock, and the words of the Present tile and the presenting
// pill. The QML around it (DesktopUtilitiesModel, DesktopUtilities) needs Quickshell; its render is
// tests/test_present_dock.py's.
TestCase {
    name: "Present"

    function presenting(over) {
        return Object.assign({active: true, since: 1760000000, mirror: {from: "eDP-1", to: "HDMI-A-1"},
                              clicker: true, pdf: false, frozen: false}, over || {});
    }

    function test_missing_or_malformed_is_no_presentation() {
        const idle = Present.idle();
        for (const value of [undefined, null, 0, "on", [], {}, {active: "true"}, {active: 1}, {active: false, since: 5}])
            compare(Present.parse(value), idle, JSON.stringify(value));
    }

    function test_a_presentation_with_its_mirror() {
        compare(Present.parse(presenting()), {active: true, since: 1760000000, mirrorFrom: "eDP-1", mirrorTo: "HDMI-A-1",
                                               clicker: true, pdf: false, frozen: false});
    }

    function test_values_are_checked() {
        const odd = Present.parse(presenting({since: "today", mirror: {from: "eDP-1", to: "HDMI A 1"}, clicker: "yes",
                                               pdf: 1, frozen: true}));
        compare(odd, {active: true, since: 0, mirrorFrom: "", mirrorTo: "", clicker: false, pdf: false, frozen: false});
        compare(Present.parse(presenting({mirror: null})).mirrorTo, "");
        compare(Present.parse(presenting({mirror: ["eDP-1", "HDMI-A-1"]})).mirrorTo, "");
        compare(Present.parse(presenting({since: -3})).since, 0);
        compare(Present.parse(presenting({since: Infinity})).since, 0);
        compare(Present.parse(presenting({since: 1760000000.9})).since, 1760000000);
        compare(Present.parse(presenting({mirror: {from: "eDP-1", to: "x".repeat(65)}})).mirrorTo, "");
        compare(Present.parse(presenting({frozen: true})).frozen, true);
        compare(Present.outputName("DP-3"), "DP-3");
        compare(Present.outputName("DP-3\n"), "");
    }

    function test_same() {
        const a = Present.parse(presenting());
        verify(Present.same(a, Present.parse(presenting())));
        verify(!Present.same(a, Present.parse(presenting({clicker: false}))));
        verify(!Present.same(a, Present.idle()));
        verify(Present.same(Present.idle(), Present.parse(null)));
    }

    function test_the_presenters_clock() {
        compare(Present.elapsed(1000, 1000), "0:00");
        compare(Present.elapsed(1000, 1059), "0:59");
        compare(Present.elapsed(1000, 1000 + 12 * 60 + 4), "12:04");
        compare(Present.elapsed(1000, 1000 + 3600 + 5 * 60 + 9), "1:05:09");
        compare(Present.elapsed(1000, 900), "0:00", "a clock set back never counts down");
        compare(Present.elapsed(0, 5000), "0:00", "no start: no time");
    }

    function test_the_tile() {
        const idle = Present.idle();
        compare(Present.tileStatus(idle, false), "Unavailable");
        compare(Present.tileStatus(idle, true), "Off");
        compare(Present.tileStatus(Present.parse(presenting({mirror: null})), true), "On");
        compare(Present.tileStatus(Present.parse(presenting()), true), "Mirroring");
        compare(Present.tileStatus(Present.parse(presenting({frozen: true})), true), "Mirror frozen");
        compare(Present.tileStatus(Present.parse(presenting({pdf: true, mirror: null})), true), "Showing a PDF");
        compare(Present.tileHint(idle, true),
                "Start presenting · Super+Shift+P · Hides notifications, keeps the screen awake and mirrors to a projector");
        compare(Present.tileHint(Present.parse(presenting()), true), "Stop presenting · Super+Shift+P · Mirroring to HDMI-A-1");
        compare(Present.tileHint(Present.parse(presenting({frozen: true})), true),
                "Stop presenting · Super+Shift+P · Mirror frozen on HDMI-A-1");
        compare(Present.tileHint(Present.parse(presenting({mirror: null})), true), "Stop presenting · Super+Shift+P");
        compare(Present.tileHint(idle, false), "Presentation status unavailable · Open presenting options");
    }

    function test_the_pill() {
        // The phone's own slot says whether it is there to click: the pill never claims a clicker.
        compare(Present.chipHint(Present.parse(presenting()), "12:04", true),
                "Presenting 12:04 · Mirroring to HDMI-A-1 · Presenting options");
        compare(Present.chipHint(Present.parse(presenting({pdf: true, mirror: null, clicker: false})), "0:30", true),
                "Presenting 0:30 · PDF open · Presenting options");
        compare(Present.chipHint(Present.parse(presenting({frozen: true, clicker: false})), "1:00", true),
                "Presenting 1:00 · Mirror frozen on HDMI-A-1 · Presenting options");
        compare(Present.chipHint(Present.parse(presenting()), "12:04"),
                "Presenting 12:04 · Mirroring to HDMI-A-1 · Presenting options", "known unless told otherwise");
    }

    function test_the_pill_when_its_status_cannot_be_read() {
        // DESIGN.md: unknown is warning, with the reason first; the last known presentation stays.
        compare(Present.chipHint(Present.parse(presenting()), "12:04", false),
                "Presenting, status unavailable · 12:04 · Mirroring to HDMI-A-1 · Presenting options");
    }

    function test_no_placeholder_dashes() {
        const words = [Present.tileStatus(Present.idle(), true), Present.tileHint(Present.idle(), true),
                       Present.chipHint(Present.parse(presenting()), "1:00")].join(" ");
        verify(words.indexOf("—") < 0 && words.indexOf("--") < 0);
    }
}
