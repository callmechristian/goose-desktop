import QtQuick
import QtTest
import "../../home/.local/lib/goose-login"

// The pointer hand-off between screens (Handoff.qml): the first report of the pointer's screen is
// taken at once (and with none within 150 ms the fallback screen gets the card); after that the card
// moves to the pointer's screen only once the pointer has stayed there for the dwell (120 ms), so
// crossing a corner moves nothing.
TestCase {
    id: test
    name: "GooseLoginHandoff"

    property var changes: []

    Handoff {
        id: handoff
        onPrimaryChanged: test.changes.push(primary)
    }

    function init() {
        handoff.dwell.stop()
        handoff.firstWait.stop()
        handoff._waited = false
        handoff.fallback = ""
        handoff.primary = ""
        handoff.candidate = ""
        handoff.dwellMs = 120
        handoff.firstWaitMs = 150
        changes = []
    }

    // ---- the first choice: no dwell, and a fallback when nothing reports in time
    function test_begin_waits_for_a_report_then_takes_the_fallback() {
        handoff.fallback = "eDP-1"
        const begun = Date.now()
        handoff.begin()
        verify(!handoff.chosen)
        wait(80)
        compare(handoff.primary, "", "nothing before the wait ends")
        tryCompare(handoff, "primary", "eDP-1", 1000)
        verify(Date.now() - begun >= 140, "after about 150 ms")
        compare(changes, ["eDP-1"])
    }

    function test_a_report_during_the_wait_is_taken_at_once() {
        handoff.fallback = "eDP-1"
        handoff.begin()
        wait(40)
        handoff.propose("HDMI-A-1")
        compare(handoff.primary, "HDMI-A-1", "no dwell for the first report")
        verify(!handoff.pending)
        wait(250)
        compare(changes, ["HDMI-A-1"], "the fallback never comes")
    }

    function test_a_report_before_begin_is_taken_too() {
        handoff.propose("HDMI-A-1")
        handoff.fallback = "eDP-1"
        handoff.begin()
        wait(250)
        compare(changes, ["HDMI-A-1"])
    }

    function test_with_no_screen_yet_the_first_one_that_appears_takes_the_card() {
        handoff.begin()
        wait(250)
        verify(!handoff.chosen)
        handoff.fallback = "DP-3"
        compare(handoff.primary, "DP-3")
    }

    function test_the_first_screen_is_taken_at_once() {
        handoff.propose("eDP-1")
        compare(handoff.primary, "eDP-1")
        verify(!handoff.pending)
    }

    function test_the_card_moves_after_the_dwell() {
        handoff.propose("eDP-1")
        changes = []
        const begun = Date.now()
        handoff.propose("HDMI-A-1")
        compare(handoff.primary, "eDP-1", "not at once")
        verify(handoff.pending)
        compare(handoff.candidate, "HDMI-A-1")
        tryCompare(handoff, "primary", "HDMI-A-1", 1000)
        verify(Date.now() - begun >= 110, "after about 120 ms")
        compare(changes, ["HDMI-A-1"])
        verify(!handoff.pending)
    }

    function test_crossing_a_corner_moves_nothing() {
        handoff.propose("eDP-1")
        changes = []
        handoff.propose("HDMI-A-1")
        wait(40)
        handoff.propose("eDP-1")
        verify(!handoff.pending, "back before the dwell ended")
        wait(250)
        compare(handoff.primary, "eDP-1")
        compare(changes, [])
    }

    function test_only_the_screen_the_pointer_settles_on_wins() {
        handoff.propose("eDP-1")
        changes = []
        handoff.propose("HDMI-A-1")
        wait(60)
        handoff.propose("DP-2")
        wait(80)
        compare(handoff.primary, "eDP-1", "the dwell starts again on every move")
        tryCompare(handoff, "primary", "DP-2", 1000)
        compare(changes, ["DP-2"])
    }

    function test_the_same_screen_again_changes_nothing() {
        handoff.propose("eDP-1")
        changes = []
        handoff.propose("eDP-1")
        verify(!handoff.pending)
        wait(200)
        compare(changes, [])
    }

    function test_empty_names_are_ignored() {
        handoff.propose("eDP-1")
        handoff.propose("")
        handoff.propose(undefined)
        compare(handoff.primary, "eDP-1")
        verify(!handoff.pending)
    }

    function test_a_screen_that_goes_away_hands_the_card_on_at_once() {
        handoff.propose("HDMI-A-1")
        handoff.forget("HDMI-A-1", "eDP-1")
        compare(handoff.primary, "eDP-1")
        handoff.forget("DP-9", "HDMI-A-1")
        compare(handoff.primary, "eDP-1", "another screen going away changes nothing")
    }

    function test_a_pending_move_is_dropped_when_its_screen_goes_away() {
        handoff.propose("eDP-1")
        handoff.propose("HDMI-A-1")
        handoff.forget("eDP-1", "HDMI-A-1")
        compare(handoff.primary, "HDMI-A-1")
        verify(!handoff.pending)
    }
}
