import QtQuick
import Quickshell
import "style"

// For tests/test_quick_reply_ui.py (goose-notify's quick reply files are copied beside it, their
// layer-shell windows swapped for plain ones): QuickReply.qml driven the way a person would, offscreen,
// against a fake Messenger API (QR_TEST_ADDR, GOOSE_GAGGLE_API_FILE), with real key events. The order
// of the list, the first key reaching the field, the arrows, Tab, Enter, drafts, the error line, the
// empty and not-running states, presenting, Reply from a card, a refetch on a notification, and the
// overlay as a toggleable chat: a send leaves it open with the words as the last bubble (shown once after
// the core's copy arrives), Super+. toggles, Esc closes in one tap, the poll adds lines unnoticed. Logs PASS
// and FAIL lines, then ALL PASSED or FAILED n. With QR_SHOTS set it saves a picture at each state.
// It never logs a name, a message or a draft: a check names what it looked at, not its text.
ShellRoot {
    id: shell

    property var modes: []

    QuickReply {
        id: qr
        modes: shell.modes
    }
    FlowRunner { id: flow; qr: qr }

    // ---- Helpers (FlowRunner.qml)
    function check(name, actual, expected) { flow.check(name, actual, expected) }
    function ok(name, value) { flow.ok(name, value) }
    function st() { return flow.st() }
    function step(name, act, until, verify) { flow.step(name, act, until, verify) }
    function shot(name) { flow.shot(name) }
    function shotToast(name) { flow.shotToast(name) }
    function pause(ms) { flow.pause(ms) }
    function key(code, modifiers) { flow.key(code, modifiers) }
    function keyDown(code) { flow.keyDown(code) }
    function keyUp(code) { flow.keyUp(code) }
    function typeText(text) { flow.typeText(text) }
    function control(path, then) { flow.control(path, then) }
    function one(name) { return flow.one(name) }
    function smalls() { return flow.smalls() }
    function click(item, x, y) { flow.click(item, x, y) }
    // The small cards above (nearest first) and below (nearest first) the focused one.
    function above(n) { return flow.find(qr.surface, "quickReplySmall").filter(item => item.visible && item.y < one("quickReplyCard").y).reverse()[n] }
    // The bubbles of the focused card, oldest first (by where they are: the thread lists the newest first); checks
    // name what they looked at, never the text.
    function lines() {
        return flow.find(qr.surface, "quickReplyLine")
            .map(item => ({own: item.modelData.fromMe, text: item.modelData.text, y: item.mapToItem(qr.surface, 0, 0).y}))
            .sort((a, b) => a.y - b.y)
    }
    function countOf(text) { return lines().filter(line => line.text === text).length }
    // The same by words: the core keeps a message as one line, whatever blanks and line breaks it was typed with.
    function wordsOf(text) { return text.split(/\s+/).filter(word => word.length).join(" ") }
    function countWords(text) { return lines().filter(line => wordsOf(line.text) === text).length }
    function lastWords(text) {
        const all = lines()
        return all.length > 0 && all[all.length - 1].own && wordsOf(all[all.length - 1].text) === text
    }
    function lastIs(text, own) {
        const all = lines()
        return all.length > 0 && all[all.length - 1].own === (own === undefined ? true : own) && all[all.length - 1].text === text
    }
    property int fetchesBefore: 0
    property real openedAt: 0
    function below(n) { return flow.find(qr.surface, "quickReplySmall").filter(item => item.visible && item.y > one("quickReplyCard").y)[n] }

    // ---- The scenarios
    Component.onCompleted: {
        const stepControl = (name, path) => step(name, () => shell.control(path), () => true)

        // 1. Opening: the newest incoming conversation first, the keyboard already in its field.
        step("api.json is read", () => {}, () => st().api)
        step("open on the newest", () => { shell.openedAt = Date.now(); qr.open("") }, () => st().phase === "ready", () => {
            const s = st()
            check("opens with the list", [s.count, s.index, s.key], [5, 0, "person:12"])
            check("the keyboard is held and the field has it", [s.keyboard, s.field], [true, true])
            check("it replies on the network the person last wrote on", s.network, "whatsapp")
            check("it says where it is in the list", s.position, "1 of 5")
            ok("the three last messages show", s.messages)
        })
        step("the poll is on while it is up", () => {}, () => true, () => {
            check("it looks at the list every 4 s while shown", [st().polling, st().pollMs], [true, 4000])
            check("the focused conversation is the one named for the notification cards", [st().focusedConversation, st().key], ["person:12", "person:12"])
        })
        step("the list is asked for again", () => {}, () => st().fetches >= 2, () => {
            const waited = Date.now() - shell.openedAt
            ok("the first poll came about 4 s after opening (not 10)", waited >= 3500 && waited <= 5500)
        })
        step("polls are quick from here on", () => { qr.pollInterval = 1000 }, () => st().pollMs === 1000)
        step("the photo loads", () => {}, () => st().photo, () => ok("the photo is on the card", st().photo))
        step("layout of the first person", () => {}, () => true, () => {
            const card = one("quickReplyCard"), field = one("quickReplyField"), box = one("quickReplyFieldBox")
            const bubbles = one("quickReplyBubbles"), avatar = one("quickReplyAvatar")
            const small = smalls()
            check("the focused card is 600 wide", Math.round(card.width), 600)
            check("the avatar is 64", Math.round(avatar.width), 64)
            check("the reply field is 44 high", Math.round(box.height), 44)
            ok("the field is strictly below the messages",
               box.mapToItem(card, 0, 0).y >= bubbles.mapToItem(card, 0, 0).y + bubbles.height)
            check("two small cards below, none above", small.map(s => s.fade), [0.72, 0.42])
            check("small cards are 520x52", [small[0].w, small[0].h], [520, 52])
            ok("the nearer small card is below the focused card", small[0].y > card.y + card.height)
            ok("the card sits near the top third", card.y > 250 && card.y < 400)
            shell.firstCardY = st().cardY
        })
        shot("01-first-person")

        // 2. The first key goes to the field; arrows move; drafts stay with their conversation.
        step("typing", () => shell.typeText("Hey"), () => st().length === 3, () => {
            check("the first keys land in the field", st().length, 3)
            check("the draft is kept for that conversation", st().drafts, ["person:12"])
        })
        step("down to the group", () => shell.key(Qt.Key_Down), () => st().index === 1, () => {
            const s = st()
            check("down moves to the group", [s.key, s.length, s.networks], ["chat:5", 0, 1])
            check("the field is empty for it, and still has the keyboard", s.field, true)
        })
        step("type in the group", () => shell.typeText("Count me in too"), () => st().length === 15)
        // The small card above is Mina, who has a photo: where it is, for the picture check (its corner must be round).
        step("the small photo has loaded", () => {}, () => {
            const face = flow.find(above(0), "quickReplySmallAvatar")[0]
            return face && face.photoShown
        }, () => {
            const small = above(0)
            const face = flow.find(small, "quickReplySmallAvatar")[0]
            const at = face.mapToItem(qr.surface, 0, 0)
            console.log("GEOM small-face " + Math.round(at.x) + " " + Math.round(at.y) + " " + Math.round(face.width) + " " + Math.round(small.fade * 100))
        })
        shot("02-moved-to-a-group")
        step("up again", () => shell.key(Qt.Key_Up), () => st().index === 0, () => {
            check("Mina's draft came back", [st().key, st().length], ["person:12", 3])
        })
        step("down again", () => shell.key(Qt.Key_Down), () => st().index === 1, () => {
            check("the group's draft came back", [st().key, st().length], ["chat:5", 15])
        })
        step("card position holds while moving", () => {}, () => true, () => {
            check("the focused card keeps its place", st().cardY, shell.firstCardY)
        })
        step("up past the top", () => { shell.key(Qt.Key_Up); shell.key(Qt.Key_Up); shell.key(Qt.Key_Up) },
             () => st().index === 0, () => check("the list does not wrap at the top", st().index, 0))
        step("down past the bottom", () => { for (let i = 0; i < 9; ++i) shell.key(Qt.Key_Down) },
             () => st().index === 4, () => {
            check("the list does not wrap at the bottom", st().index, 4)
            check("a small card above, none below", smalls().length, 2)
        })
        step("back to the top", () => { for (let i = 0; i < 6; ++i) shell.key(Qt.Key_Up) }, () => st().index === 0)

        // 2b. The pointer: a small card takes the focus, the card's own surface is no click-away, the chip changes network.
        step("click the card below", () => shell.click(shell.below(0), 20, 20), () => st().index === 1, () => {
            check("a click on a small card focuses it", [st().key, st().field], ["chat:5", true])
        })
        step("click the card above", () => shell.click(shell.above(0), 20, 20), () => st().index === 0,
             () => check("and one above too", st().key, "person:12"))
        step("click on the card itself", () => shell.click(shell.one("quickReplyCard"), 300, 8), () => true, () => {
            check("the card's surface keeps it open and gives the keys back to the field", [st().shown, st().field], [true, true])
        })
        step("click the network chip", () => shell.click(shell.one("quickReplyNetworkChip"), 6, 6), () => st().network === "telegram",
             () => check("the chip switches network", st().network, "telegram"))
        step("click the chip again", () => shell.click(shell.one("quickReplyNetworkChip"), 6, 6), () => st().network === "whatsapp",
             () => check("and round again", [st().network, st().field], ["whatsapp", true]))

        // 3. Tab changes the network of a person who has several.
        step("Tab to Telegram", () => shell.key(Qt.Key_Tab), () => st().network === "telegram",
             () => check("Tab picks the next network", st().network, "telegram"))
        step("Tab round to WhatsApp", () => shell.key(Qt.Key_Tab), () => st().network === "whatsapp")
        step("Shift+Tab back", () => shell.key(Qt.Key_Backtab, Qt.ShiftModifier), () => st().network === "telegram",
             () => check("Shift+Tab goes the other way", st().network, "telegram"))
        step("Tab in a group", () => { shell.key(Qt.Key_Down); shell.key(Qt.Key_Tab) }, () => st().index === 1, () => {
            check("a group has no other network", st().network, "whatsapp")
            check("and Tab put no tab in the draft", st().length, 15)
        })
        step("up to Mina", () => shell.key(Qt.Key_Up), () => st().index === 0, () => check("the network pick stays with her", st().network, "telegram"))

        // 4. Shift+Enter breaks the line; the field grows to four lines.
        step("lines", () => {
            shell.typeText(" there")
            shell.key(Qt.Key_Return, Qt.ShiftModifier)
            shell.typeText("second line")
            shell.key(Qt.Key_Return, Qt.ShiftModifier)
            shell.typeText("third")
        }, () => st().length === 3 + 6 + 1 + 11 + 1 + 5, () => {
            check("Shift+Enter sends nothing", [st().shown, st().sending], [true, false])
            const box = one("quickReplyFieldBox")
            ok("the field grew past one line", box.height > 44)
        })
        step("a fourth and fifth line", () => {
            shell.key(Qt.Key_Return, Qt.ShiftModifier); shell.typeText("fourth")
            shell.key(Qt.Key_Return, Qt.ShiftModifier); shell.typeText("fifth")
        }, () => true, () => {
            const box = one("quickReplyFieldBox")
            check("the field stops growing at four lines", Math.round(box.height), Math.round(box.maxHeight))
        })
        shot("03-typing")
        step("Up inside a draft moves the cursor first", () => shell.key(Qt.Key_Up), () => true, () => {
            check("Up in the fifth line stays on this person", st().index, 0)
        })
        step("clear the draft", () => { shell.key(Qt.Key_End, Qt.ControlModifier); for (let i = 0; i < 60; ++i) shell.key(Qt.Key_Backspace) }, () => st().length === 0)

        // 5. Enter on an empty field does nothing.
        step("Enter on empty", () => shell.key(Qt.Key_Return), () => true)
        pause(250)
        step("Enter on spaces", () => { shell.typeText("   "); shell.key(Qt.Key_Return) }, () => true)
        pause(250)
        step("nothing was sent", () => {}, () => true, () => {
            check("an empty or blank Enter keeps the overlay and sends nothing", [st().shown, st().sending, st().length], [true, false, 3])
        })
        step("clear spaces", () => { for (let i = 0; i < 3; ++i) shell.key(Qt.Key_Backspace) }, () => st().length === 0)

        // 6. A failed send keeps the text and says why; a retry repeats its request id.
        stepControl("the core refuses the next send", "send?mode=fail")
        step("type and send", () => { shell.typeText("Are you free?"); shell.key(Qt.Key_Return) },
             () => st().error, () => {
            const s = st()
            check("the overlay stays and keeps the words", [s.shown, s.length, s.sending], [true, 13, false])
        })
        shot("04-send-error")
        step("editing clears the line", () => shell.typeText("!"), () => !st().error, () => check("the error line goes on the next edit", st().error, false))
        step("remove the edit", () => shell.key(Qt.Key_Backspace), () => st().length === 13)
        stepControl("the core takes sends again", "send?mode=ok")
        // Only a send makes the list be read from here to the end of section 7 (so the refetches can be counted).
        step("a quiet poll", () => { qr.pollInterval = 600000 }, () => st().pollMs === 600000)
        step("send again", () => { shell.fetchesBefore = st().fetches; shell.key(Qt.Key_Return) }, () => st().length === 0 && !st().sending, () => {
            const s = st()
            check("a send leaves the overlay up and the keyboard in the field", [s.shown, s.closing, s.keyboard, s.field], [true, false, true, true])
            check("the same conversation stays focused", [s.key, s.index], ["person:12", 0])
            check("the words show at once, once, as the last bubble", [shell.countOf("Are you free?"), shell.lastIs("Are you free?")], [1, true])
            check("there is no toast: the bubble is the confirmation", s.toast, false)
            check("the list was read again at once", s.fetches, shell.fetchesBefore + 1)
            check("only the group's draft remains", s.drafts, ["chat:5"])
        })
        shot("05-sent-stays-open")
        pause(1900)
        step("the second look at the list", () => {}, () => true, () => {
            check("the list was read once more about 1.5 s later", st().fetches, shell.fetchesBefore + 2)
            check("a core that has not stored the line yet does not make the bubble vanish", [shell.countOf("Are you free?"), shell.lastIs("Are you free?")], [1, true])
        })
        // The core stores the line a moment late: its copy replaces the one shown.
        stepControl("the core stores the line late", "stored?key=person:12&text=Are%20you%20free%3F")
        step("a notification makes the list be read", () => qr.notificationArrived("person:12"), () => st().waiting === 0, () => {
            check("the core's copy replaced the line shown, which shows once, last", [shell.countOf("Are you free?"), shell.lastIs("Are you free?")], [1, true])
        })
        stepControl("the core keeps what is sent", "store?on=1")

        // 7. A send goes out with the right request; the overlay stays, the core's copy replaces the line shown.
        step("type the reply", () => shell.typeText("On my way"), () => st().length === 9)
        step("the network pick stays with the open conversation", () => {}, () => true,
             () => check("she is still on Telegram, as chosen", st().network, "telegram"))
        step("Tab to WhatsApp", () => shell.key(Qt.Key_Tab), () => st().network === "whatsapp")
        step("Enter sends", () => { shell.fetchesBefore = st().fetches; shell.key(Qt.Key_Return) }, () => st().length === 0 && !st().sending, () => {
            check("it stays open with the line shown once, last", [st().shown, shell.countOf("On my way"), shell.lastIs("On my way")], [true, 1, true])
        })
        step("the core's copy replaces it", () => {}, () => st().waiting === 0, () => {
            check("the line shows once, last, after the list brought its own", [shell.countOf("On my way"), shell.lastIs("On my way")], [1, true])
            check("the list was read at once", st().fetches, shell.fetchesBefore + 1)
        })
        pause(1900)
        step("and after the second look", () => {}, () => true, () => {
            check("still once, last: no duplicate bubble", [shell.countOf("On my way"), shell.lastIs("On my way")], [1, true])
            check("the second look came", st().fetches, shell.fetchesBefore + 2)
            check("Mina is still the focused conversation", st().key, "person:12")
        })

        // 7b. Replying moves a conversation to the top of the core's list; the focus follows its key.
        step("down to the group", () => shell.key(Qt.Key_Down), () => st().key === "chat:5" && st().length === 15)
        step("send the group's draft", () => shell.key(Qt.Key_Return), () => st().length === 0 && !st().sending, () => {
            check("the group's words show once, last", [shell.countOf("Count me in too"), shell.lastIs("Count me in too")], [1, true])
        })
        step("the list reorders", () => {}, () => st().waiting === 0 && st().index === 0, () => {
            check("the same conversation stays focused after the core moved it to the top", [st().key, st().index, st().shown], ["chat:5", 0, true])
            check("its line shows once, last", [shell.countOf("Count me in too"), shell.lastIs("Count me in too")], [1, true])
            check("the field has the keyboard", [st().field, st().length], [true, 0])
        })
        pause(1900)
        step("and stays so", () => {}, () => true, () => check("no duplicate after the second look", [st().key, shell.countOf("Count me in too")], ["chat:5", 1]))
        stepControl("the core stops keeping sends", "store?on=0")
        stepControl("the list is as it was", "items?set=all")
        step("polls are quick again", () => { qr.pollInterval = 1000 }, () => st().pollMs === 1000)
        step("the group is back in second place, still focused", () => {}, () => st().index === 1, () => check("focus follows the key", st().key, "chat:5"))
        step("type the group's reply again", () => shell.typeText("Count me in too"), () => st().length === 15)

        // 7c. New lines arrive by the poll without touching the field.
        step("put the cursor in the middle", () => { shell.one("quickReplyField").cursorPosition = 5 }, () => shell.one("quickReplyField").cursorPosition === 5)
        stepControl("Jonas writes in the group", "say?key=chat:5&text=Anyone%20bringing%20snacks&sender=Jonas")
        step("the poll shows it", () => {}, () => shell.countOf("Anyone bringing snacks") === 1, () => {
            const field = shell.one("quickReplyField")
            check("the new line joins the focused conversation, last", shell.lastIs("Anyone bringing snacks", false), true)
            check("focus did not move", [st().key, st().index], ["chat:5", 0])
            check("the field's text and cursor are untouched", [st().length, field.cursorPosition, field.activeFocus], [15, 5, true])
        })
        stepControl("someone else writes", "say?key=person:3&text=Are%20you%20there")
        step("the list reorders around the focus", () => {}, () => st().key === "chat:5" && st().index === 1, () => {
            const field = shell.one("quickReplyField")
            check("another conversation on top does not take the focus", [st().key, st().index], ["chat:5", 1])
            check("the field is untouched", [st().length, field.cursorPosition, field.activeFocus], [15, 5, true])
        })
        stepControl("the list is as it was", "items?set=all")
        step("back in second place", () => {}, () => st().index === 1 && shell.countOf("Anyone bringing snacks") === 0)

        // 7d. Esc closes with one tap, with a draft of several lines.
        step("a second line", () => { shell.key(Qt.Key_End, Qt.ControlModifier); shell.key(Qt.Key_Return, Qt.ShiftModifier); shell.typeText("second") },
             () => st().length === 15 + 1 + 6)
        // Esc closes on its release: while it is held the overlay keeps the keyboard, so neither the
        // key nor its release reaches the window below.
        step("Esc held", () => shell.keyDown(Qt.Key_Escape), () => true)
        pause(400)
        step("still held", () => {}, () => true, () =>
            check("a held Esc keeps the overlay and the keyboard", [st().shown, st().keyboard], [true, true]))
        step("Esc released", () => shell.keyUp(Qt.Key_Escape), () => !st().shown, () => {
            check("one tap closed it, the keyboard is given back", [st().shown, st().keyboard], [false, false])
            check("the draft stays in memory", st().drafts, ["chat:5"])
            check("no conversation is named for the notification cards any more", st().focusedConversation, "")
        })
        step("open again", () => qr.open("chat:5"), () => st().phase === "ready" && st().length === 22, () => check("the several-line draft is back", st().length, 22))
        step("cut the second line", () => { for (let i = 0; i < 7; ++i) shell.key(Qt.Key_Backspace) }, () => st().length === 15)

        // 7e. Esc closes in one tap while a send is out; the words stay, and the answer shows as a toast.
        stepControl("the core hangs on sends", "send?mode=hang")
        step("up to Mina and write", () => { shell.key(Qt.Key_Up); shell.typeText("hold on") }, () => st().key === "person:12" && st().length === 7)
        step("Enter starts a send that gets no answer", () => shell.key(Qt.Key_Return), () => st().sending)
        step("Enter again changes nothing", () => shell.key(Qt.Key_Return), () => true, () => {
            check("the send is still out and the words are there", [st().sending, st().length, st().shown], [true, 7, true])
        })
        step("Esc once, with the send out", () => shell.key(Qt.Key_Escape), () => !st().shown, () => {
            check("one tap closed it", [st().shown, st().keyboard], [false, false])
            check("both drafts stay", st().drafts.slice().sort(), ["chat:5", "person:12"])
        })
        stepControl("the core answers (the held send drops), slowly from now on", "send?mode=ok&delay=1.2")
        step("a send that ended after closing says so as a toast", () => {}, () => st().toast, () => {
            check("the failure toast names who", qr.toastText(), "Couldn't send to Mina")
        })
        step("the toast goes", () => {}, () => !st().toast)

        // 7f. A send that ends after the overlay was closed is confirmed by the toast.
        step("open again for the words", () => qr.open(""), () => st().phase === "ready" && st().length === 7)
        step("send, slowly", () => shell.key(Qt.Key_Return), () => st().sending)
        step("Esc before the answer", () => shell.key(Qt.Key_Escape), () => !st().shown)
        step("the answer comes after", () => {}, () => st().toast, () => {
            check("the toast names who and where", qr.toastText(), "Sent to Mina · WhatsApp")
            check("it did not open the overlay again", st().shown, false)
            check("the sent draft is gone", st().drafts, ["chat:5"])
        })
        shotToast("05b-sent-after-close")
        step("the confirmation goes", () => {}, () => !st().toast)
        stepControl("the core is quick again", "send?mode=ok&delay=0")

        // 7g. Super+. toggles; a Reply (open on a key) never closes it.
        step("Super+. opens it", () => qr.shortcut(), () => st().phase === "ready", () => check("opened by the shortcut", [st().shown, st().key], [true, "person:12"]))
        step("open() while it is up", () => { qr.open(""); qr.open("chat:5") }, () => st().key === "chat:5", () => {
            check("Reply and open(key) move there and never close it", [st().shown, st().closing, st().key], [true, false, "chat:5"])
            check("the conversation is named for the notification cards", st().focusedConversation, "chat:5")
        })
        step("Super+. closes it", () => qr.shortcut(), () => !st().shown, () => {
            check("the same shortcut closes it", [st().shown, st().keyboard, st().focusedConversation], [false, false, ""])
        })
        step("Super+. opens it again", () => qr.shortcut(), () => st().phase === "ready", () => check("and opens it again", [st().shown, st().key], [true, "person:12"]))
        step("Esc to leave", () => shell.key(Qt.Key_Escape), () => !st().shown)

        // 7h. Words with line breaks and repeated blanks: the core keeps a message as one line, and its copy
        // replaces the bubble shown (one bubble, not the typed one and the core's).
        stepControl("the list is as it was", "items?set=all")
        stepControl("the core keeps what is sent", "store?on=1")
        step("open on Alex", () => qr.open("person:3"), () => st().phase === "ready" && st().key === "person:3" && st().field)
        step("write two lines with two blanks", () => {
            shell.typeText("see you"); shell.key(Qt.Key_Return, Qt.ShiftModifier); shell.typeText("at  6")
        }, () => st().length === 7 + 1 + 5)
        step("Enter sends it", () => shell.key(Qt.Key_Return), () => st().length === 0 && !st().sending, () => {
            check("it shows at once, last", shell.countWords("see you at 6"), 1)
        })
        step("the core's one-line copy takes the place of the bubble", () => {}, () => st().waiting === 0, () => {
            check("it shows once, last", [shell.countWords("see you at 6"), shell.lastWords("see you at 6")], [1, true])
        })
        pause(1900)
        step("and stays once after the second look", () => {}, () => true, () => {
            check("no second bubble with the line breaks the core dropped", [shell.countWords("see you at 6"), st().waiting], [1, 0])
        })

        // 7i. A retry the core answers with the message it already stored (its first time): one bubble.
        stepControl("the core stores at once, answers late, and stamped the message a while ago", "send?mode=ok&delay=1.5&backdate=30")
        step("a short timeout", () => { qr.requestTimeout = 600 }, () => true)
        step("write and send", () => { shell.typeText("ok"); shell.key(Qt.Key_Return) }, () => st().error, () => {
            check("the send timed out and kept the words", [st().sending, st().length, qr.sendError], [false, 2, "Couldn't send: Gaggle didn't answer"])
        })
        step("the list holds the stored line", () => {}, () => shell.countOf("ok") === 1)
        stepControl("the core answers at once now", "send?mode=ok&delay=0")
        step("send again", () => shell.key(Qt.Key_Return), () => st().length === 0 && !st().sending, () => {
            // (the core stamped the message 30 s back, so the thread puts it where its time is, as the app does: not last)
            check("the retry's answer is the stored message: one bubble, not that and a second", shell.countOf("ok"), 1)
        })
        pause(1900)
        step("and still one", () => {}, () => true, () => check("no second bubble after the next looks", [shell.countOf("ok"), st().waiting], [1, 0]))
        step("a normal timeout again", () => { qr.requestTimeout = 5000 }, () => true)

        // 7j. The late answer of a send made before a close must not stop the clock of the send out now.
        stepControl("a slow core", "send?mode=ok&delay=1.2")
        step("a longer timeout", () => { qr.requestTimeout = 3000 }, () => true)
        step("send A", () => { shell.typeText("first"); shell.key(Qt.Key_Return) }, () => st().sending)
        step("Esc before the answer", () => shell.key(Qt.Key_Escape), () => !st().shown)
        pause(300)
        stepControl("the core hangs on the next send", "send?mode=hang")
        step("open again and write another", () => qr.open("person:3"), () => st().phase === "ready" && st().length === 5)
        step("replace the words", () => { for (let i = 0; i < 5; ++i) shell.key(Qt.Key_Backspace); shell.typeText("second") }, () => st().length === 6)
        step("send B", () => shell.key(Qt.Key_Return), () => st().sending)
        step("A's answer comes (its toast)", () => {}, () => st().toast, () => {
            check("the earlier send ended after the close: a toast, and B is still out", [qr.toastText(), st().sending, st().shown], ["Sent to Alex · WhatsApp", true, true])
            check("what is being written is not taken away by it", st().drafts.indexOf("person:3") >= 0, true)
        })
        step("B's own clock still runs out", () => {}, () => !st().sending && st().error, () => {
            check("B ended as a send that was not heard", [qr.sendError, st().length], ["Couldn't send: Gaggle didn't answer", 6])
        })
        stepControl("the core is quick again", "send?mode=ok&delay=0")
        step("a normal timeout again", () => { qr.requestTimeout = 5000 }, () => !st().toast)
        // (the toast's plain window takes the offscreen keyboard for good; a fresh opening gives it back)
        step("close", () => qr.close(), () => !st().shown)
        step("open and clear B", () => qr.open("person:3"), () => st().phase === "ready" && st().length === 6)
        step("clear B's words", () => { for (let i = 0; i < 6; ++i) shell.key(Qt.Key_Backspace) }, () => st().length === 0)
        step("close again", () => shell.key(Qt.Key_Escape), () => !st().shown)

        // 7k. A retry after a 401 stays the send of the opening it was made in.
        stepControl("the core refuses the token on sends", "send?mode=unauth")
        step("open on Alex", () => qr.open("person:3"), () => st().phase === "ready" && st().key === "person:3" && st().field)
        step("write", () => shell.typeText("again"), () => st().length === 5)
        step("Enter, Esc and open again at once", () => {
            shell.key(Qt.Key_Return); shell.key(Qt.Key_Escape); qr.open("person:3")
        }, () => st().toast, () => {
            check("the old send ended as a toast, not in the overlay that is up now", [qr.toastText(), st().error, st().sending], ["Couldn't send to Alex", false, false])
        })
        stepControl("the core takes sends again", "send?mode=ok&delay=0")
        step("close", () => qr.close(), () => !st().shown)
        step("open and clear the draft", () => qr.open("person:3"), () => st().phase === "ready" && st().length === 5)
        step("clear the words", () => { for (let i = 0; i < 5; ++i) shell.key(Qt.Key_Backspace) }, () => st().length === 0)
        step("Esc to leave", () => shell.key(Qt.Key_Escape), () => !st().shown)
        stepControl("the core stops keeping sends", "store?on=0")
        stepControl("the list is as it was", "items?set=all")

        // 8. Esc closes and keeps the draft; Reply from a card opens on that conversation.
        step("open on a group (Reply)", () => qr.open("gaggle:chat:5"), () => st().phase === "ready", () => {
            check("Reply opens on that key", [st().key, st().index], ["chat:5", 1])
            check("its draft is back", st().length, 15)
        })
        step("Esc", () => shell.key(Qt.Key_Escape), () => !st().shown, () => {
            check("Esc closed it, the keyboard is given back", st().keyboard, false)
            check("the draft is kept", st().drafts, ["chat:5"])
        })
        step("open on a person (Reply)", () => qr.open("person:3"), () => st().phase === "ready",
             () => check("Reply on another conversation", [st().key, st().index], ["person:3", 2]))
        step("Reply while open moves there", () => qr.open("chat:5"), () => st().key === "chat:5",
             () => check("a second open retargets", st().index, 1))
        step("close", () => qr.close(), () => !st().shown)
        step("open unknown", () => qr.open("person:404"), () => st().phase === "ready",
             () => check("the newest takes it", st().key, "person:12"))
        step("the dismiss shortcut closes", () => qr.clickedAway(), () => !st().shown, () => check("a click on another monitor closes it", st().shown, false))

        // 9. A notification refetches; the focused conversation stays.
        step("open on a group", () => qr.open("chat:5"), () => st().phase === "ready")
        stepControl("someone new writes", "items?set=new")
        step("notification arrives", () => qr.notificationArrived("person:99"), () => st().count === 6, () => {
            check("the list grew and the focus stayed", [st().key, st().index], ["chat:5", 2])
        })
        step("close", () => qr.close(), () => !st().shown)
        stepControl("all again", "items?set=all")
        step("open on a person", () => qr.open("person:3"), () => st().phase === "ready", () => check("on the third", st().index, 2))
        step("write a few words", () => shell.typeText("keep"), () => st().length === 4)
        step("note the lists asked for", () => { shell.fetchesBefore = st().fetches }, () => true)
        stepControl("only two remain", "items?set=two")
        step("the poll looks again", () => {}, () => st().fetches >= shell.fetchesBefore + 2, () => {
            const field = shell.one("quickReplyField")
            check("a conversation that fell out of the list while it is written to keeps the focus and the field",
                  [st().count, st().key, st().index, st().length, field.activeFocus], [3, "person:3", 2, 4, true])
        })
        step("clear the words", () => { for (let i = 0; i < 4; ++i) shell.key(Qt.Key_Backspace) }, () => st().length === 0)
        step("move up to a neighbour", () => shell.key(Qt.Key_Up), () => st().key === "chat:5")
        step("the poll drops the one left behind", () => {}, () => st().count === 2, () => {
            check("once the person has moved away it is gone", [st().count, st().key, st().index], [2, "chat:5", 1])
        })
        step("close", () => qr.close(), () => !st().shown)
        stepControl("all again", "items?set=all")

        // 10. Typing before the list arrives is not lost.
        stepControl("a slow list", "quick?mode=ok&delay=0.6")
        step("open at once", () => qr.open(""), () => st().field && st().phase === "loading")
        step("type before the list", () => shell.typeText("hey"), () => st().length === 3, () => {
            check("the field takes the keys before the list is there", [st().phase, st().loading, st().pending], ["loading", true, 3])
        })
        shot("06-loading")
        step("the list arrives", () => {}, () => st().phase === "ready", () => {
            check("the words went to the newest conversation", [st().key, st().length, st().pending], ["person:12", 3, 0])
            check("as its draft", st().drafts.indexOf("person:12") >= 0, true)
        })
        step("clear", () => { for (let i = 0; i < 3; ++i) shell.key(Qt.Key_Backspace) }, () => st().length === 0)
        stepControl("the list is quick again", "quick?mode=ok&delay=0")

        // 11. Presenting hides the messages (names and field work).
        step("presenting", () => { shell.modes = ["xhr1s-presentation"] }, () => st().hidden, () => {
            check("the messages are hidden while presenting", st().messages, false)
            check("the field still takes the keyboard", st().field, true)
        })
        shot("07-presenting")
        step("not presenting", () => { shell.modes = [] }, () => !st().hidden, () => ok("the messages are back", st().messages))
        step("close", () => shell.key(Qt.Key_Escape), () => !st().shown)

        // 12. Empty, error, not running.
        stepControl("nothing lately", "items?set=none")
        step("open empty", () => qr.open(""), () => st().phase === "empty", () => check("the empty state", [st().phase, st().count], ["empty", 0]))
        shot("08-empty")
        step("Esc in the empty state", () => shell.key(Qt.Key_Escape), () => !st().shown, () => check("Esc closes it", st().shown, false))
        stepControl("conversations are back", "items?set=all")
        stepControl("the core errs", "quick?mode=error&delay=0")
        step("open on an error", () => qr.open(""), () => st().phase === "failed", () => ok("it says it could not load", st().failure))
        step("close the error", () => shell.key(Qt.Key_Escape), () => !st().shown)
        stepControl("the core is fine", "quick?mode=ok&delay=0")
        stepControl("api.json points at a closed port", "api?mode=closed")
        step("the file watcher sees it", () => {}, () => st().port === "1")
        step("open without a core", () => qr.open(""), () => st().phase === "down",
             () => check("Gaggle isn't running", st().phase, "down"))
        shot("09-not-running")
        step("Esc when down", () => shell.key(Qt.Key_Escape), () => !st().shown)
        stepControl("api.json is gone", "api?mode=missing")
        step("the missing file is seen", () => {}, () => !st().api, () => check("no api file means no connection", st().api, false))
        step("open without api.json", () => qr.open(""), () => st().phase === "down", () => check("down without a file", st().phase, "down"))
        stepControl("the core is back", "api?mode=ok")
        step("the open overlay finds it", () => {}, () => st().phase === "ready", () => check("it recovers by itself", [st().phase, st().count], ["ready", 5]))
        step("close", () => shell.key(Qt.Key_Escape), () => !st().shown)

        // 13. A new token (the core restarted) is picked up.
        stepControl("the core's token changes without the file", "token?value=tok-new&write=0")
        step("open with an old token", () => qr.open(""), () => st().phase === "failed" || st().phase === "ready")
        step("the old token is refused", () => {}, () => true, () => check("a refused token is an error, not a crash", st().phase, "failed"))
        stepControl("api.json is written with the new token", "api?mode=ok")
        step("the poll recovers", () => {}, () => st().phase === "ready", () => check("a new token is read again", st().phase, "ready"))
        step("final close", () => shell.key(Qt.Key_Escape), () => !st().shown,
             () => check("the poll stops with the overlay", st().polling, false))

        // 14. A click outside the cards closes it, like the palette.
        step("open to click away", () => qr.open(""), () => st().phase === "ready")
        step("click outside", () => shell.click(qr.surface, 10, 10), () => !st().shown,
             () => check("a click outside the cards closes it", [st().shown, st().keyboard], [false, false]))
        flow.start()
    }

    property real firstCardY: 0
}
