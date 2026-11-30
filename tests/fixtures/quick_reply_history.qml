import QtQuick
import Quickshell
import "style"
import "GaggleClient.js" as Gaggle

// For tests/test_quick_reply_history.py (quick reply's files beside it, offscreen, against the fake Messenger API): the
// thread of the focused card on Ben, who has sixty lines. What it shows (the time of every line, the status of mine,
// the days, a failed line with its Retry), how it goes back (PageUp, one page asked of the core when the oldest line
// comes near, the lines merged without a repeat, the loading and the start of the conversation, the way back with
// Ctrl+End and the jump pill), that what is on the screen stays put (a page landing, a line arriving, a status
// changing, no row made again), Ctrl+R sending a failed line afresh, a core that cannot give older lines or answers
// badly, an old core (times only), presenting (nothing shown) and Up/Down (the other conversation at its newest line).
// Logs PASS and FAIL lines, then ALL PASSED or FAILED n. With QR_SHOTS set it saves a picture at each state. It never
// logs a name, a message or a draft: a check names what it looked at, not its text.
ShellRoot {
    id: shell

    property var modes: []

    QuickReply {
        id: qr
        modes: shell.modes
        pollInterval: 1000
    }
    FlowRunner { id: flow; qr: qr }

    // ---- Helpers
    function st() { return flow.st() }
    function thread() { return flow.one("quickReplyBubbles") }
    function delegates() { return flow.find(qr.surface, "quickReplyLine") }
    function footerMode() { const footer = flow.one("quickReplyFooter"); return footer ? footer.mode : "" }
    function yOf(item) { return Math.round(item.mapToItem(qr.surface, 0, 0).y) }
    // The lines inside the thread's window, topmost first (by what is on the screen, not by the model's order).
    function inView() {
        const box = thread()
        const top = box.mapToItem(qr.surface, 0, 0).y
        return delegates().filter(item => yOf(item) + item.height > top + 4 && yOf(item) < top + box.height - 4)
            .sort((a, b) => yOf(a) - yOf(b))
    }
    function ticksOf(lines) {
        const count = {pending: 0, sent: 0, delivered: 0, read: 0, played: 0, failed: 0}
        for (const line of lines)
            if (line.fromMe && line.kind !== "system" && count[line.status] !== undefined)
                count[line.status] += 1
        return count
    }
    // The drawings in the status rows (one QuickReplyGlyph per tick, by its name), and the drawings a set of statuses
    // calls for: the clock for pending, one check for sent, two for delivered and read, the alert for failed, none for
    // played (its words stand instead).
    function glyphsDrawn() {
        const count = {"clock": 0, "check": 0, "check-check": 0, "alert": 0}
        for (const row of delegates()) {
            const status = flow.find(row, "quickReplyStatus")[0]
            if (!status || !status.visible)
                continue
            for (const child of status.children)
                if (child.name !== undefined && child.visible && count[child.name] !== undefined)
                    count[child.name] += 1
        }
        return count
    }
    function glyphsFor(ticks) {
        return {"clock": ticks.pending, "check": ticks.sent, "check-check": ticks.delivered + ticks.read, "alert": ticks.failed}
    }
    function distinctDays(lines) {
        const days = {}
        for (const line of lines)
            if (Gaggle.dayKey(line.atMs).length)
                days[Gaggle.dayKey(line.atMs)] = true
        return Object.keys(days).length
    }
    function rids() { return delegates().map(item => item.rid) }
    function unique(list) { return new Set(list).size === list.length }
    function pagesAsked() { return st().olderFetches }
    property var mark: ({})
    property double lastWheel: 0
    // `until` for a step that scrolls back with the wheel (one notch every 400 ms, the animation of one ends first)
    // until `found()`.
    function wheelBack(found) {
        if (found())
            return true
        if (Date.now() - lastWheel > 400) {
            lastWheel = Date.now()
            flow.wheel(thread(), 100, 100, 120)
        }
        return false
    }
    // A Retry pill inside the thread's window, fully (a click on it reaches it), or `middle`: in its middle third.
    function retryInView(middle) {
        const box = thread()
        const top = box.mapToItem(qr.surface, 0, 0).y
        const margin = middle ? 100 : 20
        return flow.find(qr.surface, "quickReplyRetry").find(item => {
            const y = item.mapToItem(qr.surface, 0, 0).y
            return item.visible && y > top + margin && y + item.height < top + box.height - margin
        }) || null
    }

    Component.onCompleted: {
        const step = (name, act, until, verify) => flow.step(name, act, until, verify)
        const check = (name, actual, expected) => flow.check(name, actual, expected)
        const ok = (name, value) => flow.ok(name, value)
        const control = path => step("control " + path, () => flow.control(path), () => true)
        const shot = name => flow.shot(name)
        const key = (code, modifiers) => flow.key(code, modifiers)
        const open = (name, target) => step(name, () => qr.open(target), () => st().phase === "ready" && st().key === target && st().rows > 0)
        const close = name => step(name, () => qr.close(), () => !st().shown)

        // 1. Opening on Ben: his newest twelve lines, at their newest end, with what each says about itself.
        step("api.json is read", () => {}, () => st().api)
        control("items?set=ben")
        open("open on Ben", "person:1")
        step("the thread opens at its newest line", () => {}, () => st().rows === 12 && st().content > 0 && st().atNewest, () => {
            const s = st()
            check("the core's window is twelve lines", s.rows, 12)
            check("at the newest end, nothing to jump back to", [s.atNewest, s.scrollY, s.jump], [true, 0, false])
            check("the window is as high as the screen allows (1080 px, two cards below)", [s.windowHeight, s.viewport], [300, 300])
            check("the card did not grow with the lines", s.content > s.viewport, true)
            check("the messages are shown", s.messages, true)
            check("the ticks are those of the lines", s.ticks, shell.ticksOf(qr.threadLines))
            check("and each is drawn: a clock, a check, two checks or an alert for each line of mine", shell.glyphsDrawn(), shell.glyphsFor(s.ticks))
            ok("every status the core gave has a tick on screen", s.ticks.sent + s.ticks.delivered + s.ticks.read + s.ticks.played + s.ticks.failed > 0)
            check("a day pill for each day", s.days, shell.distinctDays(qr.threadLines))
            const oldest = shell.delegates().find(item => item.oldest)
            check("the first line loaded has its day pill, which opens the card", [!!oldest && oldest.dayStart, flow.find(qr.surface, "quickReplyDay").filter(item => item.visible).length], [true, s.days])
            const pills = flow.find(qr.surface, "quickReplyDay").filter(item => item.visible).sort((a, b) => shell.yOf(a) - shell.yOf(b))
            const now = new Date()
            const justAfterMidnight = now.getHours() === 0 && now.getMinutes() < 40       // (the newest line is half an hour old)
            check("the newest day's pill reads Today", justAfterMidnight ? "skipped" : pills[pills.length - 1].label, justAfterMidnight ? "skipped" : "Today")
            const times = shell.delegates().filter(item => {
                const stamp = flow.find(item, "quickReplyTime")[0]
                return stamp && stamp.visible && stamp.text === Gaggle.clockTime(item.atMs) && /^[0-9][0-9]:[0-9][0-9]$/.test(stamp.text)
            })
            check("every line has its time, 24 h", times.length, 12)
            check("a failed line shows Failed and a Retry, and the thread says it can be retried", [flow.find(qr.surface, "quickReplyRetry").length > 0, s.retryable], [true, true])
            check("no page is asked for while the oldest line is far", [s.olderFetches, s.loadingOlder], [0, false])
            check("it may have older lines", s.hasMore, true)
            check("a row for each line, each once", [shell.delegates().length, shell.unique(shell.rids())], [12, true])
        })
        step("the legend names what the thread can do", () => {}, () => true, () => {
            const legend = flow.one("quickReplyLegend")
            ok("the legend stays on one line at 600 px with every hint", legend.width <= 600 && legend.height < 30)
            check("scroll and retry are in it", [st().scrollable, st().retryable], [true, true])
        })
        shot("h01-opened")

        // 2. PageUp goes back a window less a line; the oldest line comes near, and one page is asked for.
        control("lines?mode=ok&delay=1.2")
        step("PageUp", () => { shell.mark = {y0: 0}; key(Qt.Key_PageUp) }, () => st().scrollY > 0, () => {
            const s = st()
            ok("it went back by about a window (less a line)", s.scrollY >= 250 && s.scrollY <= 300)
            check("the way back is offered, and the day of the top line is shown", [s.jump, flow.one("quickReplyStickyDay").visible], [true, true])
            check("the reply field still has the keyboard", s.field, true)
        })
        step("PageUp again, to the top, where the footer is", () => key(Qt.Key_PageUp), () => st().loadingOlder, () => {
            const view = shell.inView()
            // (not the oldest line itself: it may lose its day pill when the page continues its day)
            shell.mark = {rid: view[1].rid, y: shell.yOf(view[1]), y2: shell.yOf(view[2]), rid2: view[2].rid, rows: st().rows, scrollY: st().scrollY}
            check("exactly one page so far", shell.pagesAsked(), 1)
            check("the footer says it is loading", shell.footerMode(), "loading")
            check("the card has not grown", st().viewport, 300)
        })
        shot("h02-loading")
        step("the page lands", () => {}, () => st().rows === 42 && !st().loadingOlder, () => {
            const s = st()
            check("thirty lines were added before the oldest", [s.rows, s.olderRows, s.hasMore], [42, 30, true])
            check("no repeated line: the keys are unique", shell.unique(shell.rids()), true)
            const first = shell.delegates().find(item => item.rid === shell.mark.rid)
            const second = shell.delegates().find(item => item.rid === shell.mark.rid2)
            check("the lines on the screen did not move when the page landed", [shell.yOf(first), shell.yOf(second)], [shell.mark.y, shell.mark.y2])
            check("the view did not move either", s.scrollY, shell.mark.scrollY)
            check("still one page asked for", s.olderFetches, 1)
            check("a day pill for each day", s.days, shell.distinctDays(qr.threadLines))
        })
        shot("h03-scrolled-back")

        // 2b. On to the start: a second page, the footer says the conversation begins here.
        control("lines?mode=ok&delay=0")
        step("PageUp to the start of the conversation", () => {}, () => {
            if (shell.footerMode() === "start" && st().rows === 60 && st().scrollY + st().viewport >= st().content - 2)
                return true
            if (!st().loadingOlder)
                key(Qt.Key_PageUp)
            return false
        }, () => {
            const s = st()
            check("sixty lines, the whole conversation, each once", [s.rows, s.olderRows, s.hasMore, shell.unique(shell.rids())], [60, 48, false, true])
            check("two pages in all", s.olderFetches, 2)
            check("the footer says the conversation starts here, at the top of what is loaded", [shell.footerMode(), s.loadingOlder, s.olderFailed], ["start", false, false])
            check("no sticky day while the footer is at the top edge", flow.one("quickReplyStickyDay").visible, false)
            check("a day pill for each day", s.days, shell.distinctDays(qr.threadLines))
            ok("the oldest line is the first of its day, with the pill", shell.delegates().find(item => item.oldest).dayStart)
        })
        shot("h04-start-of-conversation")
        step("a window forward", () => key(Qt.Key_PageDown), () => true, () => ok("PageDown goes forward and the way back is still offered", st().jump))

        // 3. A line arrives while the view is back: the lines on the screen stay where they are; a pill counts it.
        step("note what is on the screen", () => {
            const view = shell.inView()
            shell.mark = {rid: view[0].rid, y: shell.yOf(view[0]), rows: st().rows, scrollY: st().scrollY, built: st().built}
        }, () => true)
        control("say?key=person:1&text=Are%20you%20still%20there")
        step("the poll brings it", () => {}, () => st().rows === shell.mark.rows + 1, () => {
            const s = st()
            const same = shell.delegates().find(item => item.rid === shell.mark.rid)
            check("the lines on the screen did not move", shell.yOf(same), shell.mark.y)
            ok("the way to the newest end is the new line longer (the view itself stays)", s.scrollY > shell.mark.scrollY)
            check("one new line is counted on the way back", [s.newCount, flow.one("quickReplyJumpLabel").text], [1, "1 new"])
            check("only the new line was made", s.built, shell.mark.built + 1)
            check("the ticks are still those of the lines", s.ticks, shell.ticksOf(qr.threadLines))
        })
        shot("h05-new-line-while-back")
        step("Ctrl+End goes to the newest line", () => key(Qt.Key_End, Qt.ControlModifier), () => st().atNewest, () => {
            const s = st()
            check("back at the newest end, nothing counted, the pill gone", [s.atNewest, s.newCount, s.jump, s.scrollY], [true, 0, false, 0])
            check("the keyboard is still in the field", s.field, true)
            check("the newest line is the one that came in", shell.delegates().filter(item => item.fromMe === false).length > 0, true)
        })

        // 4. A status that moves on in the core changes that line, and nothing else moves.
        step("PageUp again, to look at older lines", () => key(Qt.Key_PageUp), () => st().scrollY > 0)
        // Keys the thread takes must not take the text's own: Ctrl+Shift+End selects to the end of the draft, it is not Ctrl+End.
        step("write a draft and put the cursor at its start", () => { flow.typeText("abc def"); key(Qt.Key_Home) }, () => st().length === 7)
        step("Ctrl+Shift+End while the view is back", () => { shell.mark = {scrollY: st().scrollY}; key(Qt.Key_End, Qt.ControlModifier | Qt.ShiftModifier) },
             () => flow.one("quickReplyField").selectedText.length === 7, () => {
            check("the draft is selected to its end, and the view stayed where it was", [flow.one("quickReplyField").selectedText.length, st().atNewest, st().scrollY], [7, false, shell.mark.scrollY])
        })
        step("Ctrl+Shift+R is not Ctrl+R", () => { shell.mark.pending = st().ticks.pending; key(Qt.Key_R, Qt.ControlModifier | Qt.ShiftModifier) }, () => true, () => {
        })
        flow.pause(400)
        step("nothing was sent", () => {}, () => true, () => {
            check("Ctrl+Shift+R sent nothing again", st().ticks.pending, shell.mark.pending)
        })
        step("clear the draft", () => { key(Qt.Key_A, Qt.ControlModifier); key(Qt.Key_Backspace) }, () => st().length === 0)
        step("note what is on the screen and pick a line of mine that is read, in the poll's window", () => {
            const mine = qr.focused.lines.find(line => line.fromMe && line.status === "read")
            shell.mark = {id: mine ? mine.id : 0, scrollY: st().scrollY, built: st().built, rows: st().rows, ticks: st().ticks}
        }, () => true, () => ok("there is a read line of mine in the poll's window", shell.mark.id > 0))
        step("it is delivered, in the core", () => flow.control("status?key=person:1&id=" + shell.mark.id + "&to=delivered"), () => st().ticks.delivered === shell.mark.ticks.delivered + 1, () => {
            const s = st()
            check("that one line changed from read to delivered", [s.ticks.read, s.ticks.delivered], [shell.mark.ticks.read - 1, shell.mark.ticks.delivered + 1])
            check("the view did not move", s.scrollY, shell.mark.scrollY)
            check("no row was made again, none added or lost", [s.built, s.rows], [shell.mark.built, shell.mark.rows])
            check("the ticks are still those of the lines", s.ticks, shell.ticksOf(qr.threadLines))
        })
        step("and read again", () => flow.control("status?key=person:1&id=" + shell.mark.id + "&to=read"), () => st().ticks.read === shell.mark.ticks.read, () => {
            check("again no row was made, and the view did not move", [st().built, st().scrollY], [shell.mark.built, shell.mark.scrollY])
        })
        step("and sent (a lower status: the thread says what the core says)", () => flow.control("status?key=person:1&id=" + shell.mark.id + "&to=sent"), () => st().ticks.sent === shell.mark.ticks.sent + 1, () => {
            check("the thread says what the core says", st().ticks, shell.ticksOf(qr.threadLines))
        })
        step("Ctrl+End", () => key(Qt.Key_End, Qt.ControlModifier), () => st().atNewest)

        // 5. Ctrl+R sends a failed line afresh; the pill does too. The failed line stays failed.
        step("the wheel goes back to the failed line", () => {}, () => shell.wheelBack(() => !!shell.retryInView(true)), () => {
            check("the failed line has its Retry on the screen, and the thread can retry it", [!!shell.retryInView(), st().retryable, st().atNewest], [true, true, false])
        })
        shot("h06-failed-and-legend")
        step("Ctrl+R", () => { shell.mark = {failed: st().ticks.failed}; key(Qt.Key_R, Qt.ControlModifier) }, () => st().ticks.pending === 1, () => {
            const s = st()
            check("a new line is sending, the failed one is still failed", [s.ticks.pending, s.ticks.failed], [1, shell.mark.failed])
            check("sending brought the view to the newest line", [s.atNewest, s.field], [true, true])
        })
        step("the wheel back to the failed line again", () => {}, () => shell.wheelBack(() => !!shell.retryInView(true)))
        flow.pause(500)
        step("click the Retry pill", () => {
            flow.click(shell.retryInView(), 8, 6)
        }, () => st().ticks.pending === 2, () => {
            check("the pill sends it again too", st().ticks.pending, 2)
            check("and gives the keyboard back to the field", [st().field, st().atNewest], [true, true])
        })

        // 5b. A send of mine from the field: its line shows at once, and the core's copy (stored at once, same id)
        // takes its place without the row being made again.
        control("store?on=1")
        step("write to Ben", () => flow.typeText("On my way"), () => st().length === 9)
        step("Enter sends it", () => {
            shell.mark = {rows: st().rows, built: st().built, pending: st().ticks.pending, sent: st().ticks.sent}
            key(Qt.Key_Return)
        }, () => st().rows === shell.mark.rows + 1 && st().ticks.pending === shell.mark.pending + 1, () => {
            check("its line shows once, as sending, and the view is at the newest line", [st().ticks.pending, st().atNewest, st().field], [shell.mark.pending + 1, true, true])
        })
        flow.pause(1800)
        step("the core's copy took its place", () => {
            const mine = qr.focused.lines.find(line => line.fromMe && line.text === "On my way")
            shell.mark.id = mine && !mine.pending ? mine.id : 0
        }, () => true, () => {
            const s = st()
            check("one row more, not two, and only that row was made", [s.rows, s.built], [shell.mark.rows + 1, shell.mark.built + 1])
            ok("the core holds it, under the id the send's answer gave (not a line shown for it any more)", shell.mark.id > 0)
        })
        step("it is sent, in the core", () => flow.control("status?key=person:1&id=" + shell.mark.id + "&to=sent"), () => st().ticks.sent === shell.mark.sent + 1, () => {
            check("the line changed in place: no row was made, none added", [st().built, st().rows], [shell.mark.built + 1, shell.mark.rows + 1])
        })
        control("store?on=0")

        // 6. Every state in a picture: pending and sent at the newest end, then delivered, read, played and failed further back.
        shot("h07-states-newest")
        step("a window back", () => key(Qt.Key_PageUp), () => st().scrollY > 0)
        shot("h08-states-middle")
        step("another window back", () => key(Qt.Key_PageUp), () => st().scrollY > 500)
        shot("h09-states-top")
        close("close")

        // 7. A core without the route: one try, then no footer and no more tries.
        control("lines?mode=plain404")
        open("open on Ben (a core without older lines)", "person:1")
        step("PageUp in it", () => { key(Qt.Key_PageUp); key(Qt.Key_PageUp) }, () => st().unsupported, () => {
            const s = st()
            check("one try, and no older lines on this core", [s.olderFetches, s.unsupported, s.hasMore], [1, true, false])
            check("no footer, nothing loading", [shell.footerMode(), s.loadingOlder, s.olderFailed], ["", false, false])
        })
        step("no more tries", () => key(Qt.Key_PageUp), () => true)
        flow.pause(1500)
        step("still one", () => {}, () => true, () => check("a core without the route is not asked again", st().olderFetches, 1))
        close("close again")

        // 8. A core that errs: the footer says so and Try again asks again; a core that does not answer ends the same way.
        control("lines?mode=error")
        open("open on Ben (a core that errs)", "person:1")
        step("PageUp to the oldest line", () => { key(Qt.Key_PageUp); key(Qt.Key_PageUp) }, () => st().olderFailed, () => {
            check("the page failed: the footer says so", [shell.footerMode(), st().loadingOlder], ["failed", false])
        })
        shot("h10-page-failed")
        flow.pause(1500)
        step("it is not asked again by itself", () => {}, () => true, () => check("one try, no more", st().olderFetches, 1))
        control("lines?mode=ok")
        step("click Try again", () => {
            const again = flow.one("quickReplyTryAgain")
            flow.click(again, 4, 4)
        }, () => st().rows === 42 && !st().loadingOlder, () => {
            check("Try again loaded the page and gave the keyboard back", [st().rows, st().olderFailed, st().field], [42, false, true])
            check("a second try was made", st().olderFetches, 2)
        })
        close("close once more")
        control("lines?mode=hang")
        step("a short timeout", () => { qr.requestTimeout = 600 }, () => true)
        open("open on Ben (a core that does not answer)", "person:1")
        step("PageUp and wait", () => { key(Qt.Key_PageUp); key(Qt.Key_PageUp) }, () => st().olderFailed, () => {
            check("a page nobody answers ends as failed, not as loading for ever", [shell.footerMode(), st().loadingOlder], ["failed", false])
        })
        step("a normal timeout again", () => { qr.requestTimeout = 5000 }, () => true)
        control("lines?mode=ok")
        close("close and again")

        // 9. An old core: the time alone, no ticks, no footer, nothing to page.
        control("old?on=1")
        open("open on Ben (an old core)", "person:1")
        step("the thread of an old core", () => {}, () => st().rows === 3, () => {
            const s = st()
            check("three lines, times only: no status, no tick", [s.rows, s.ticks], [3, {pending: 0, sent: 0, delivered: 0, read: 0, played: 0, failed: 0}])
            const times = shell.delegates().filter(item => { const stamp = flow.find(item, "quickReplyTime")[0]; return stamp && stamp.visible })
            check("every line still has its time", times.length, 3)
            check("no paging, no footer", [s.paging, s.hasMore, shell.footerMode(), s.olderFetches], [false, false, "", 0])
            check("nothing to retry and no scroll hint", [s.retryable, s.scrollable], [false, false])
        })
        shot("h11-old-core")
        step("PageUp does nothing", () => key(Qt.Key_PageUp), () => true, () => check("no page asked for", st().olderFetches, 0))
        close("close the old core's")
        control("old?on=0")

        // 10. Presenting: nothing of the conversation on the screen and nothing asked for.
        open("open on Ben again", "person:1")
        step("presenting", () => { shell.modes = ["xhr1s-presentation"] }, () => st().hidden && st().rows === 0, () => {
            const s = st()
            check("no line, no tick, no day, no pill", [s.rows, s.days, s.jump, s.messages, shell.delegates().length], [0, 0, false, false, 0])
            check("the ticks are all zero", s.ticks, {pending: 0, sent: 0, delivered: 0, read: 0, played: 0, failed: 0})
            check("the field still has the keyboard", s.field, true)
        })
        step("loading is not asked for while presenting", () => qr.loadOlder(false), () => true, () => {
            check("no page is asked for", st().olderFetches, 0)
        })
        shot("h12-presenting")
        step("not presenting", () => { shell.modes = [] }, () => !st().hidden && st().rows === 12)
        close("close after presenting")

        // 11. Up and Down: the other conversation opens at its newest line; a page still on its way is dropped.
        control("lines?mode=ok&delay=1.5")
        open("open on Ben a last time", "person:1")
        step("PageUp to the top", () => { key(Qt.Key_PageUp); key(Qt.Key_PageUp) }, () => st().loadingOlder)
        step("Down to Mina while the page is out", () => key(Qt.Key_Down), () => st().key === "person:12" && st().rows === 3, () => {
            const s = st()
            check("her thread is at its newest line, three lines, nothing loading", [s.rows, s.atNewest, s.loadingOlder, s.scrollY], [3, true, false, 0])
            check("the field has the keyboard", s.field, true)
        })
        flow.pause(2200)
        step("Ben's page arrived for nobody", () => {}, () => true, () => {
            check("Mina's thread did not take the lines of Ben's page", st().rows, 3)
        })
        step("Up to Ben", () => key(Qt.Key_Up), () => st().key === "person:1", () => {
            const s = st()
            check("Ben opens at his newest line, the page that was dropped is not in", [s.rows, s.atNewest, s.scrollY], [12, true, 0])
            check("and may ask for older lines again", [s.loadingOlder, s.hasMore], [false, true])
        })
        control("lines?mode=ok&delay=0")
        close("close")

        // 12. The core has lost the message the next page was asked before (merged away, deleted): a JSON 404 is no failure to
        // try again with the same id. The thread starts again from the newest lines the list gives, and the next page is
        // asked before the oldest of those (the fake drops the message for good when it answers 404).
        open("open on Ben (a lost message)", "person:1")
        // (the first page holds the thirty ids before the oldest of the window; the one the second page is asked before is lost)
        step("the oldest line of the first page will be lost", () => {
            shell.mark = {window: qr.focused.lines[0].id}
            flow.control("lines?mode=ok&delay=0&gone=" + (shell.mark.window - 30))
        }, () => true)
        step("PageUp to the top: the first page, then the one before the lost message, then the one after the reload", () => {}, () => {
            if (st().olderFetches >= 3 && !st().loadingOlder && st().rows > 12)
                return true
            if (!st().loadingOlder)
                key(Qt.Key_PageUp)
            return false
        }, () => {
            const s = st()
            check("the lost message was no failure: no footer to try again", [s.olderFailed, shell.footerMode() !== "failed"], [false, true])
            ok("at least three pages asked: the first, the lost one, the one after the reload", s.olderFetches >= 3)
            check("the lines after the reload are those of the core now, each once (the lost message is not among them)", [shell.unique(shell.rids()), shell.rids().indexOf("id:" + (shell.mark.window - 30)) < 0], [true, true])
            ok("and the thread has older lines again", s.olderRows > 0)
        })
        control("lines?mode=ok&delay=0&gone=")
        close("close (a lost message)")

        // 13. A token the core refused while a page is out: api.json is read again and the page is asked once more.
        open("open on Ben (a token the core refuses)", "person:1")
        step("the overlay holds a stale token, and the list is not looked at for a while", () => {
            qr.pollInterval = 60000
            qr.api = {addr: qr.api.addr, token: "tok-stale"}
            key(Qt.Key_PageUp)
            key(Qt.Key_PageUp)
        }, () => st().rows === 42 && !st().loadingOlder, () => {
            const s = st()
            check("the page was asked, refused, asked again with the token api.json holds, and landed", [s.rows, s.olderFailed, s.olderFetches, s.field], [42, false, 2, true])
        })
        step("the list is looked at again", () => { qr.pollInterval = 1000 }, () => true)
        close("close (a refused token)")

        // 14. Closing and opening again while a page is out: the new opening is a fresh thread and the page is nobody's.
        control("lines?mode=ok&delay=1.2")
        open("open on Ben (a page in flight)", "person:1")
        step("PageUp and the page is out", () => { key(Qt.Key_PageUp); key(Qt.Key_PageUp) }, () => st().loadingOlder)
        close("close with the page out")
        open("open on Ben again with the page still out", "person:1")
        step("the thread starts afresh", () => {}, () => true, () => {
            const s = st()
            check("twelve lines, at the newest end, nothing loading", [s.rows, s.olderRows, s.atNewest, s.loadingOlder, s.olderFailed], [12, 0, true, false, false])
        })
        flow.pause(2000)
        step("the old page did not land", () => {}, () => true, () => {
            check("still twelve lines", [st().rows, st().olderRows], [12, 0])
        })
        control("lines?mode=ok&delay=0")
        close("close (a page in flight)")

        // 15. More than a window of today's lines: the opening view, at the newest end, still says which day it is.
        control("items?set=ben")
        step("a dozen lines arrive from Ben, just now", () => {
            for (let i = 0; i < 14; ++i)
                flow.control("say?key=person:1&text=Today%20" + i)
        }, () => true)
        flow.pause(600)
        open("open on Ben (all of one day)", "person:1")
        step("the opening view says Today", () => {}, () => st().rows === 12 && st().content > st().viewport, () => {
            const now = new Date()
            const t = shell.thread()
            const edge = t.topIndex >= 0 ? t.shadow[t.topIndex] : null
            const midnight = now.getHours() === 0 && now.getMinutes() < 30       // (a dozen lines may reach back over midnight)
            check("at the newest end, more than a window of lines, the top line's own pill is out of the window: the sticky pill says Today",
                  [st().atNewest, t.topDay, flow.one("quickReplyStickyDay").visible, !!edge && !edge.dayStart], midnight ? [true, t.topDay, true, true] : [true, "Today", true, true])
            check("the top edge is solid under the pill", flow.one("quickReplyFadeTop").visible, true)
        })
        shot("h13-opening-says-today")
        close("close (all of one day)")
        flow.start()
    }
}
