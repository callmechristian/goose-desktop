import QtQuick
import Quickshell
import "style"

// For tests/test_quick_reply_ui.py: quick reply with its animations on (the flow runs without) and on a
// small screen (1280x640): the entrance reaches full opacity, Esc gives the keyboard back at once while it
// fades, a press of the hotkey during the fade opens it afresh, and everything fits the screen: with two cards
// above and below the thread's window would be under four lines, so one stays on each side and the window gets
// their room. Logs PASS and FAIL lines, then ALL PASSED or FAILED n.
ShellRoot {
    id: shell

    property var modes: []
    property real high: 0

    QuickReply {
        id: qr
        modes: shell.modes
        pollInterval: 1000
    }
    FlowRunner { id: flow; qr: qr }

    function st() { return flow.st() }

    Component.onCompleted: {
        const step = (name, act, until, verify) => flow.step(name, act, until, verify)
        const check = (name, actual, expected) => flow.check(name, actual, expected)

        step("api.json is read", () => {}, () => st().api)
        step("open", () => qr.open(""), () => st().phase === "ready" && st().veil === 1, () => {
            check("the entrance completes", [st().shown, st().veil], [true, 1])
            check("it holds the keyboard", [st().keyboard, st().field], [true, true])
        })
        step("down twice, to the middle of five", () => { flow.key(Qt.Key_Down); flow.key(Qt.Key_Down) }, () => st().index === 2, () => {
            const card = flow.one("quickReplyCard")
            const smalls = flow.find(qr.surface, "quickReplySmall").filter(item => item.visible)
            check("one card above and one below on a low screen", [smalls.filter(item => item.y < card.y).length, smalls.filter(item => item.y > card.y).length], [1, 1])
            check("the thread's window got the room of the other two (about five lines)", [st().windowHeight >= 220, st().viewport >= 200], [true, true])
            shell.high = st().windowHeight
        })
        step("everything is on the screen", () => {}, () => true, () => {
            const card = flow.one("quickReplyCard"), legend = flow.one("quickReplyLegend")
            const smalls = flow.find(qr.surface, "quickReplySmall").filter(item => item.visible)
            const top = Math.min.apply(null, smalls.map(item => item.y))
            const bottom = legend.y + legend.height
            flow.ok("the top small card is on the screen", top >= 0)
            flow.ok("the legend is on the screen", bottom <= qr.surface.height)
            flow.ok("the focused card sits between its neighbours", card.y > top && card.y + card.height < bottom)
        })
        flow.shot("10-small-screen")
        step("up to the first of five", () => { flow.key(Qt.Key_Up); flow.key(Qt.Key_Up) }, () => st().index === 0, () => {
            check("Up and Down never change the thread's window (the card is as high as the lines, up to it)", st().windowHeight, shell.high)
        })
        step("and back to the middle", () => { flow.key(Qt.Key_Down); flow.key(Qt.Key_Down) }, () => st().index === 2)
        step("Esc starts the fade", () => {
            flow.key(Qt.Key_Escape)
            check("the keyboard is given back at once", [st().closing, st().keyboard, st().shown], [true, false, true])
        }, () => !st().shown, () => check("it is gone after the fade", [st().shown, st().closing], [false, false]))
        step("open and Esc and open again", () => { qr.open(""); }, () => st().phase === "ready")
        step("Esc then the hotkey during the fade", () => { flow.key(Qt.Key_Escape); qr.shortcut() }, () => st().phase === "ready" && st().veil === 1, () => {
            check("a press during the fade opens it afresh", [st().shown, st().closing, st().keyboard], [true, false, true])
            check("on the newest", st().key, "person:12")
        })
        step("close", () => flow.key(Qt.Key_Escape), () => !st().shown)
        flow.start()
    }
}
