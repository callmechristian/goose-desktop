import QtQuick
import Quickshell
import "style"

// For tests/test_quick_reply_ui.py: what happens when the core misbehaves, against the fake Messenger API.
//   - a photo that answers 404 (not downloaded yet): the overlay still works, and the URL Qt logs for the
//     failed load holds no token (the test greps the console and the log files for it afterwards);
//   - a core that accepts the connection and never answers: the list falls to "Messenger isn't running",
//     a slow poll of a list already shown leaves it alone, and a send that gets no answer ends with a
//     line under the field, the words kept, the keys working again. (QML's XMLHttpRequest has no
//     timeout: QuickReply.qml keeps the clock, shortened here.)
// Logs PASS and FAIL lines, then ALL PASSED or FAILED n. It never logs a name, a message or a draft.
ShellRoot {
    id: shell

    QuickReply {
        id: qr
        modes: []
        pollInterval: 700
        requestTimeout: 1200
    }
    FlowRunner { id: flow; qr: qr }

    function check(name, actual, expected) { flow.check(name, actual, expected) }
    function ok(name, value) { flow.ok(name, value) }
    function st() { return flow.st() }
    function step(name, act, until, verify) { flow.step(name, act, until, verify) }
    function shot(name) { flow.shot(name) }
    function pause(ms) { flow.pause(ms) }
    function key(code, modifiers) { flow.key(code, modifiers) }
    function typeText(text) { flow.typeText(text) }
    function control(path, then) { flow.control(path, then) }

    Component.onCompleted: {
        const stepControl = (name, path) => step(name, () => shell.control(path), () => true)

        // 1. A photo that is not there.
        stepControl("photos answer 404", "photo?mode=404")
        step("api.json is read", () => {}, () => st().api)
        step("open", () => qr.open(""), () => st().phase === "ready", () => check("the list shows without the photo", [st().count, st().key], [5, "person:12"]))
        pause(900)
        step("the photo failed quietly", () => {}, () => true, () => {
            check("no photo on the card, initials instead", st().photo, false)
            check("the overlay is still usable", [st().shown, st().field], [true, true])
        })
        shot("r1-no-photo")
        step("close", () => key(Qt.Key_Escape), () => !st().shown)
        stepControl("photos are fine again", "photo?mode=ok")

        // 2. A core that never answers, at open.
        stepControl("the list hangs", "quick?mode=hang")
        step("open on a hung core", () => qr.open(""), () => st().fetching, () => check("it is asking", st().phase, "loading"))
        step("it gives up", () => {}, () => st().phase === "down", () => {
            check("the list falls to Gaggle isn't running", [st().phase, st().count], ["down", 0])
        })
        shot("r2-hung-core")
        stepControl("the core wakes", "quick?mode=ok")
        step("the hotkey again", () => qr.open(""), () => st().phase === "ready", () => check("it recovers", [st().phase, st().count], ["ready", 5]))

        // 3. One slow poll of a list that is on screen.
        stepControl("the next list hangs", "quick?mode=hang")
        pause(2800)     // two polls time out (1.2 s each)
        step("the polls gave up", () => {}, () => true, () => {
            check("the list stays (a slow answer is not an outage)", [st().phase, st().count, st().key], ["ready", 5, "person:12"])
        })
        stepControl("the core is fine", "quick?mode=ok")

        // 4. A send that gets no answer.
        stepControl("sends hang", "send?mode=hang")
        step("type and send", () => { typeText("Hello there"); key(Qt.Key_Return) }, () => st().sending, () => check("it is sending", st().sending, true))
        step("it gives up", () => {}, () => !st().sending && st().error, () => {
            const s = st()
            check("the overlay stays with the words kept", [s.shown, s.length], [true, 11])
            check("the line says why", qr.sendError, "Couldn't send: Gaggle didn't answer")
            check("the field has the keyboard back", s.field, true)
        })
        shot("r3-send-timeout")
        step("the arrows work", () => key(Qt.Key_Down), () => st().index === 1, () => check("moving is possible again", st().index, 1))
        step("back up", () => key(Qt.Key_Up), () => st().index === 0)
        stepControl("sends work", "send?mode=ok")
        step("retry", () => key(Qt.Key_Return), () => !st().sending && st().length === 0, () => {
            check("the retry went out and the overlay stays, with no toast", [st().shown, st().toast], [true, false])
        })
        step("Esc closes it", () => key(Qt.Key_Escape), () => !st().shown)
        flow.start()
    }
}
