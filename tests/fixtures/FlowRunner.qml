import QtQuick
import QtTest
import Quickshell
import "style"

// The driver of tests/fixtures/quick_reply_*.qml: checks that log PASS and FAIL lines, calls to the fake
// Messenger API's control endpoint, real key events, a way to find the overlay's items, pictures of the
// overlay, and a step runner (act once, wait for a condition, then verify, each step with a time limit).
// `qr` is the QuickReply under test. The run ends with ALL PASSED or FAILED n and quits. It never logs
// a name, a message or a draft: a check names what it looked at, not its text.
Scope {
    id: shell

    property var qr: null
    property int failures: 0
    property int checks: 0
    readonly property string addr: Quickshell.env("QR_TEST_ADDR") || ""
    readonly property string shots: Quickshell.env("QR_SHOTS") || ""
    property bool motionOn: false          // checks that need the animations read it

    TestEvent { id: events }

    function check(name, actual, expected) {
        shell.checks++
        if (JSON.stringify(actual) === JSON.stringify(expected)) {
            console.log("PASS " + name)
        } else {
            shell.failures++
            console.log("FAIL " + name + ": got " + JSON.stringify(actual) + ", wanted " + JSON.stringify(expected))
        }
    }
    function ok(name, value) { check(name, !!value, true) }
    function st() { return JSON.parse(qr.status()) }

    function control(path, then) {
        const xhr = new XMLHttpRequest()
        xhr.onreadystatechange = function () {
            if (xhr.readyState === XMLHttpRequest.DONE && then) then()
        }
        xhr.open("GET", "http://" + shell.addr + "/__test/" + path)
        xhr.send()
    }
    function key(code, modifiers) { events.keyClick(code, modifiers === undefined ? Qt.NoModifier : modifiers, -1) }
    function keyDown(code) { events.keyPress(code, Qt.NoModifier, -1) }
    function keyUp(code) { events.keyRelease(code, Qt.NoModifier, -1) }
    function typeText(text) { for (const ch of text) events.keyClickChar(ch, Qt.NoModifier, -1) }

    // The overlay's items by objectName, in order of appearance.
    function find(item, name, out) {
        out = out || []
        if (!item) return out
        if (item.objectName === name) out.push(item)
        const kids = item.children || []
        for (let i = 0; i < kids.length; ++i) find(kids[i], name, out)
        return out
    }
    function one(name) { return find(qr.surface, name)[0] || null }
    function smalls() {
        return find(qr.surface, "quickReplySmall").filter(item => item.visible)
            .map(item => ({y: Math.round(item.y), w: Math.round(item.width), h: Math.round(item.height), fade: item.fade}))
    }

    // ---- The step runner: act once, wait for `until`, then verify, each step with a time limit.
    property var steps: []
    property int at: -1
    property bool acted: false
    property double begun: 0
    property bool finished: false
    function step(name, act, until, verify) {
        steps.push({name: name, act: act, until: until || (() => true), verify: verify || (() => {})})
    }
    function advance() {
        if (finished) return
        if (at < 0 || at >= steps.length) {
            if (at < 0) at = 0
            else return
        }
        const current = steps[at]
        if (!acted) {
            acted = true
            begun = Date.now()
            try {
                current.act()
            } catch (error) {
                shell.failures++
                console.log("FAIL " + current.name + ": " + error)
            }
            return
        }
        let ready = false
        try {
            ready = current.until()
        } catch (error) {
            ready = false
        }
        if (!ready && Date.now() - begun < 8000) return
        if (!ready) {
            shell.failures++
            console.log("FAIL " + current.name + ": timed out; state " + qr.status())
        } else {
            try {
                current.verify()
            } catch (error) {
                shell.failures++
                console.log("FAIL " + current.name + ": " + error)
            }
        }
        acted = false
        at++
        if (at >= steps.length) {
            finished = true
            console.log(shell.failures === 0 ? "ALL PASSED (" + shell.checks + " checks)" : "FAILED " + shell.failures)
            Qt.quit()
        }
    }
    Timer { id: runner; interval: 20; repeat: true; running: false; onTriggered: shell.advance() }
    function start() { runner.start() }
    function click(item, x, y) { events.mouseClick(item, x, y, Qt.LeftButton, Qt.NoModifier, -1) }
    // One notch of the wheel over `item` (dy 120: one notch up, towards older lines). QtTest's order here is
    // (buttons, modifiers, xDelta, yDelta, delay).
    function wheel(item, x, y, dy) { events.mouseWheel(item, x, y, Qt.NoButton, Qt.NoModifier, 0, dy, 10) }

    // A picture of the overlay (its window), once the photo has loaded.
    property bool shotDone: false
    function shot(name) {
        if (!shell.shots.length) return
        step("picture " + name, () => { shotDone = false; settle.restart() }, () => shotDone)
        shotsQueue.push(name)
    }
    property var shotsQueue: []
    Timer {
        id: settle
        interval: 160
        onTriggered: {
            const name = shell.shotsQueue.shift()
            qr.capture(shell.shots + "/" + name + ".png", () => shell.shotDone = true)
        }
    }
    function shotToast(name) {
        if (!shell.shots.length) return
        step("picture " + name, () => { shotDone = false; toastSettle.restart() }, () => shotDone)
        shotsQueue.push(name)
    }
    Timer {
        id: toastSettle
        interval: 120
        onTriggered: {
            const name = shell.shotsQueue.shift()
            qr.captureToast(shell.shots + "/" + name + ".png", () => shell.shotDone = true)
        }
    }

    function pause(ms) {
        let until = 0
        step("wait " + ms + " ms", () => { until = Date.now() + ms }, () => Date.now() >= until)
    }
    function reset(then) {
        control("items?set=all", () => control("send?mode=ok", () => control("quick?mode=ok&delay=0", then)))
    }

}
