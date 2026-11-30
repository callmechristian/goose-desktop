import QtQuick
import QtTest
import "../../home/.local/lib/goose-login"
import "../../home/.local/lib/goose-login/MonumentLayout.js" as L

// One screen of the login and lock surfaces (LoginScreen.qml) at work:
// - the first appearance: nothing but the backdrop until the shell is ready, then the screen takes
//   its role at once (no hand-off) and only fades in, whenever its role arrives;
// - a later pointer move: the mark condenses and the card comes in 150 ms into it (FINAL.md C);
// - keys always end up in the password: typing while the power menu is open or after Tab moved the
//   focus to the power button; Return, Enter and Space run a menu row only when Up or Down chose it;
//   an untouched menu closes;
// - after leave(), stay() brings the card back (the session could not be started).
// LoginScreen uses the kit, whose Theme and GooseMetrics read their files through Quickshell, which
// plain qmltestrunner cannot load: tests/test_goose_login.py runs this file with small stand-ins for
// those two Quickshell modules (-import). Without them (tests/test_qml_checks.py) every test skips.
Item {
    id: root
    width: 1920
    height: 1080

    property Component screenComponent: null
    property var kit: null                      // sets the kit's motion setting
    property string unavailable: ""
    property var view: null
    property var actions: []
    property int exits: 0

    AuthModel {
        id: auth
    }

    TestCase {
        id: test
        name: "GooseLoginScreen"
        when: windowShown

        function initTestCase() {
            const component = Qt.createComponent("../../home/.local/lib/goose-login/LoginScreen.qml")
            if (component.status !== Component.Ready) {
                root.unavailable = component.errorString()
                return
            }
            root.screenComponent = component
            // The kit as LoginScreen imports it (the same folder, so the same Theme singleton).
            root.kit = Qt.createQmlObject('import QtQuick\nimport "../../home/.local/lib/goose-login/goose-style"\n'
                                          + 'QtObject { function motion(mode) { Theme.motionMode = mode } }', root, "kit")
        }

        function init() {
            if (!root.screenComponent)
                skip("LoginScreen needs the Quickshell stand-ins of tests/test_goose_login.py: " + root.unavailable)
            root.kit.motion("subtle")
            auth.clearLockout()
            auth.busy = false
            auth.failed = false
            auth.errorText = ""
            auth.capsLock = false
            auth.text = ""
            root.actions = []
            root.exits = 0
            mouseMove(root, 960, 300)
        }

        function cleanup() {
            if (root.view) {
                root.view.destroy()
                root.view = null
            }
            wait(30)
        }

        function make(properties) {
            const view = root.screenComponent.createObject(root, Object.assign({
                auth: auth, width: 1920, height: 1080, userName: "xhr1s",
                now: new Date(2026, 9, 9, 9, 41)}, properties || {}))
            verify(view !== null)
            view.powerAction.connect(action => root.actions.push(action))
            view.exitFinished.connect(() => root.exits++)
            root.view = view
            return view
        }

        function menuRow(view, text) {
            for (let i = 0; i < view.powerMenu.count; ++i) {
                const row = view.powerMenu.itemAt(i)
                if (row && row.text === text)
                    return row
            }
            return null
        }

        function openMenuWithThePointer(view) {
            view.focusField()
            mouseClick(view.powerButton)
            tryVerify(() => view.powerMenu.opened, 1000)
        }

        function hover(item) {
            const point = item.mapToItem(root, item.width / 2, item.height / 2)
            mouseMove(root, point.x, point.y)
            wait(30)
        }

        // ---- the first appearance

        function test_nothing_moves_before_the_shell_is_ready_and_then_only_the_intro_plays() {
            const view = make({ready: false, intro: true, primary: false})
            const marks = []
            view.markProgressChanged.connect(() => marks.push(view.markProgress))
            wait(50)
            verify(!view.begun)
            compare(view.sceneShown, 0, "only the backdrop")
            view.primary = true                 // the shell chose this screen before it was ready
            compare(view.markProgress, 0, "the monument at once")
            compare(view.cardShown, 1, "the card at once")
            const scenes = []
            view.sceneShownChanged.connect(() => scenes.push(view.sceneShown))
            view.ready = true
            tryVerify(() => view.begun, 500)
            tryCompare(view, "sceneShown", 1, 2000)
            verify(scenes.some(value => value > 0 && value < 1), "the intro fades in: " + JSON.stringify(scenes))
            verify(marks.every(value => value === 0), "never the giant on its way in: " + JSON.stringify(marks))
            compare(view.cardShown, 1)
        }

        // A lock surface learns its screen (and so its role) only just after it is made.
        function test_a_role_that_comes_with_the_start_is_taken_at_once() {
            const view = make({ready: true, intro: true, primary: false})
            const marks = []
            view.markProgressChanged.connect(() => marks.push(view.markProgress))
            view.primary = true
            tryVerify(() => view.begun, 500)
            compare(view.markProgress, 0)
            compare(view.cardShown, 1)
            wait(60)
            view.primary = false                // and a quick move during the intro: no hand-off either
            compare(view.markProgress, 1, "the faint giant at once")
            compare(view.cardShown, 0)
            view.primary = true
            compare(view.markProgress, 0)
            verify(marks.every(value => value === 0 || value === 1), "no half-way marks: " + JSON.stringify(marks))
        }

        // ---- a later move of the pointer

        function test_a_later_move_condenses_the_mark_and_brings_the_card_150_ms_in() {
            const view = make({ready: true, intro: false, primary: false})
            verify(view.begun)
            compare(view.markProgress, 1)
            const begun = Date.now()
            view.primary = true
            wait(90)
            // Checked only when the event loop kept time (a stalled machine moves the animation on).
            if (Date.now() - begun < 140) {
                verify(view.markProgress > 0 && view.markProgress < 1, "the mark condenses: " + view.markProgress)
                compare(view.cardShown, 0, "the card waits while the legs cross the name")
            }
            tryVerify(() => view.cardShown > 0, 2000)
            const cardStart = Date.now() - begun
            verify(cardStart >= 140, "the card starts about 150 ms in, not " + cardStart)
            tryCompare(view, "cardShown", 1, 2000)
            tryCompare(view, "markProgress", 0, 2000)
            const took = Date.now() - begun
            verify(took >= 240 && took < 3000, "condense 240 ms, card 150 + 110 ms: " + took)
            compare(L.motion.cardInDelayMs, 150)
        }

        function test_the_leaving_screen_lets_the_card_go_and_the_mark_grow() {
            const view = make({ready: true, intro: false, primary: true})
            view.primary = false
            tryCompare(view, "cardShown", 0, 1000)
            tryCompare(view, "markProgress", 1, 1000)
        }

        function test_motion_off_moves_the_card_at_once() {
            root.kit.motion("off")
            const view = make({ready: true, intro: true, primary: false})
            tryVerify(() => view.begun, 500)
            compare(view.sceneShown, 1, "no intro without motion")
            view.primary = true
            compare(view.markProgress, 0)
            compare(view.cardShown, 1)
        }

        // ---- the card comes back when the exit did not happen

        function test_after_leave_stay_brings_the_card_and_the_power_corner_back() {
            const view = make({ready: true, intro: false, primary: true, mode: "login"})
            view.leave()
            verify(view.leaving)
            tryCompare(root, "exits", 1, 1000)
            compare(view.cardShown, 0)
            view.stay()
            verify(!view.leaving)
            tryCompare(view, "cardShown", 1, 1000)
            verify(view.passwordField.interactive, "the field takes clicks again")
            verify(view.powerButton.visible && view.powerButton.parent.visible, "the power corner is back")
            view.stay()                         // a second call changes nothing
            compare(view.cardShown, 1)
        }

        // ---- keys always end up in the password

        function test_typing_while_the_menu_is_open_goes_into_the_password() {
            const view = make({ready: true, intro: false, primary: true, mode: "lock"})
            openMenuWithThePointer(view)
            const restart = menuRow(view, "Restart")
            hover(restart)
            verify(restart.highlighted, "the pointer lit Restart")
            mouseMove(root, 960, 300)           // and left it lit
            wait(30)
            for (const key of [Qt.Key_H, Qt.Key_U, Qt.Key_N, Qt.Key_T, Qt.Key_E, Qt.Key_R, Qt.Key_Space, Qt.Key_2])
                keyClick(key)
            compare(auth.text, "hunter 2", "every key, the Space too")
            verify(!view.powerMenu.opened, "the first key closed the menu")
            verify(view.passwordField.input.activeFocus)
            keyClick(Qt.Key_Return)
            verify(auth.busy, "Return sends the password")
            compare(root.actions, [], "and runs no power action")
        }

        function test_return_on_a_row_the_pointer_lit_runs_nothing() {
            const view = make({ready: true, intro: false, primary: true, mode: "lock"})
            openMenuWithThePointer(view)
            hover(menuRow(view, "Shut down"))
            keyClick(Qt.Key_Return)
            verify(!view.powerMenu.opened)
            compare(root.actions, [])
            tryVerify(() => view.passwordField.input.activeFocus, 500)
            openMenuWithThePointer(view)
            hover(menuRow(view, "Restart"))
            keyClick(Qt.Key_Space)              // not chosen with the keys: a Space for the password
            compare(root.actions, [])
            compare(auth.text, " ")
        }

        function test_up_and_down_choose_the_row_that_return_or_space_runs() {
            const view = make({ready: true, intro: false, primary: true, mode: "lock"})
            openMenuWithThePointer(view)
            keyClick(Qt.Key_Down)
            compare(view.powerMenu.itemAt(view.powerMenu.currentIndex).text, "Sleep", "the note row is skipped")
            keyClick(Qt.Key_Down)
            compare(view.powerMenu.itemAt(view.powerMenu.currentIndex).text, "Restart")
            keyClick(Qt.Key_Return)
            compare(root.actions, ["restart"])
            verify(!view.powerMenu.opened)
            openMenuWithThePointer(view)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Space)
            compare(root.actions, ["restart", "sleep"])
        }

        function test_an_arrow_key_during_the_menus_entrance_counts() {
            const view = make({ready: true, intro: false, primary: true, mode: "login"})
            view.focusField()
            mouseClick(view.powerButton)
            keyClick(Qt.Key_Down)               // before the entrance has finished
            tryVerify(() => view.powerMenu.opened, 1000)
            keyClick(Qt.Key_Return)
            compare(root.actions, ["sleep"])
        }

        function test_the_pointer_takes_back_a_choice_the_keys_made() {
            const view = make({ready: true, intro: false, primary: true, mode: "lock"})
            openMenuWithThePointer(view)
            keyClick(Qt.Key_Down)
            hover(menuRow(view, "Shut down"))
            keyClick(Qt.Key_Return)
            compare(root.actions, [])
            verify(!view.powerMenu.opened)
        }

        function test_typing_after_tab_goes_on_into_the_password() {
            const view = make({ready: true, intro: false, primary: true, mode: "lock"})
            view.focusField()
            tryVerify(() => view.passwordField.input.activeFocus, 500)
            keyClick(Qt.Key_A)
            keyClick(Qt.Key_Tab)
            verify(view.powerButton.activeFocus, "Tab still reaches the power button")
            keyClick(Qt.Key_B)
            keyClick(Qt.Key_C)
            compare(auth.text, "abc")
            verify(view.passwordField.input.activeFocus, "the field took the focus back")
            keyClick(Qt.Key_Tab)
            keyClick(Qt.Key_Backspace)
            compare(auth.text, "ab")
            keyClick(Qt.Key_Return)
            verify(auth.busy, "Return sends the password")
            verify(!view.powerMenu.opened)
            compare(root.actions, [])
        }

        function test_return_on_the_power_button_opens_the_menu_and_escape_closes_it() {
            const view = make({ready: true, intro: false, primary: true, mode: "login"})
            view.focusField()
            tryVerify(() => view.passwordField.input.activeFocus, 500)
            keyClick(Qt.Key_Tab)
            verify(view.powerButton.activeFocus)
            keyClick(Qt.Key_Return)
            tryVerify(() => view.powerMenu.opened, 1000)
            keyClick(Qt.Key_Return)             // nothing chosen yet: the menu just closes
            verify(!view.powerMenu.opened)
            compare(root.actions, [])
            keyClick(Qt.Key_Tab)
            keyClick(Qt.Key_Return)
            tryVerify(() => view.powerMenu.opened, 1000)
            keyClick(Qt.Key_Escape)
            verify(!view.powerMenu.opened)
            tryVerify(() => view.passwordField.input.activeFocus, 500)
        }

        function test_an_untouched_menu_closes_by_itself() {
            const view = make({ready: true, intro: false, primary: true, mode: "lock", menuIdleMs: 300})
            openMenuWithThePointer(view)
            hover(menuRow(view, "Restart"))
            const opened = Date.now()
            tryVerify(() => !view.powerMenu.opened, 2000)
            verify(Date.now() - opened >= 250, "not before the idle time")
            tryVerify(() => view.passwordField.input.activeFocus, 500)
            compare(root.actions, [])
        }
    }
}
