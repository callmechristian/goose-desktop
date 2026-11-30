.pragma library

// The pure half of goose-notify: what a notification becomes (a history row, a card's data), when
// the modes keep it off the screen, how long it stays, and the files the dock reads. No state, no
// QML, no logging: notify.qml hands it plain objects, so qmltestrunner checks it directly
// (tests/qml/tst_notify_history.qml). Notification text is never written anywhere from here.

var MAX_HISTORY = 100          // rows kept for the session (mako's max-history)
var MAX_CARDS = 3              // cards on screen at once (mako's max-visible)
var MAX_ACTIONS = 8
var MODES = ["goose-game", "goose-dnd", "xhr1s-presentation"]
var DEFAULT_MS = 6000          // normal urgency (mako's default-timeout)
var LOW_MS = 4000
var MAX_MS = 600000            // an app's own timeout is honoured up to ten minutes
// An action key the bridge may pass on: never an option, never a shell word.
var ACTION = /^[A-Za-z0-9_][A-Za-z0-9_.:@+-]{0,127}$/
var CONVERSATION = /^[A-Za-z0-9_.:@+-]{1,128}$/
var REPLY_KEY = /^(person|chat):[0-9]{1,18}$/
// The action an app lists to offer a reply typed in the notification (the KDE `inline-reply` convention). It is
// never a button of its own: the card's Reply stands for it.
var INLINE_REPLY = "inline-reply"
// What a Reply on an app's own notification (no Messenger key) sends to the card's signal: "n:<notification id>".
var INLINE_KEY = /^n:[0-9]{1,10}$/

var ENTITIES = {amp: "&", lt: "<", gt: ">", quot: "\"", apos: "'", nbsp: " "}

function str(value, limit) {
    return typeof value === "string" ? value.slice(0, limit) : ""
}

function unescapeText(text) {
    return text.replace(/&(#x[0-9a-fA-F]{1,6}|#[0-9]{1,7}|[a-zA-Z]{2,6});/g, function (all, name) {
        if (name[0] === "#") {
            var code = name[1] === "x" || name[1] === "X" ? parseInt(name.slice(2), 16) : parseInt(name.slice(1), 10)
            if (code > 0 && code < 0x110000 && !(code >= 0xd800 && code < 0xe000))
                return String.fromCodePoint(code)
            return all
        }
        var known = ENTITIES[name.toLowerCase()]
        return known === undefined ? all : known
    })
}

// A notification body as plain text: tags gone (<br> a new line), entities read. For the history
// rows, accessible names and anything shown with Text.PlainText.
function plain(markup, limit) {
    var text = String(markup === undefined || markup === null ? "" : markup).slice(0, (limit || 4000) * 2)
    text = text.replace(/<\s*br\s*\/?\s*>/gi, "\n").replace(/<[^>]*>/g, "")
    return unescapeText(text).replace(/\u0000/g, "").slice(0, limit || 4000)
}

function escapeText(text) {
    return text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
}

// A body for Text.StyledText: only b, i, u and br survive; a link shows as its text; everything
// else is text (escaped), never markup, so a body cannot inject an image, a font or a link.
function styled(markup, limit) {
    var text = String(markup === undefined || markup === null ? "" : markup).slice(0, (limit || 4000) * 2)
    var out = ""
    var last = 0
    var tag = /<\s*(\/?)\s*([a-zA-Z0-9]+)[^>]*>/g
    var match
    while ((match = tag.exec(text)) !== null) {
        out += escapeText(unescapeText(text.slice(last, match.index)))
        last = tag.lastIndex
        var name = match[2].toLowerCase()
        if (name === "br")
            out += "<br>"
        else if (name === "b" || name === "i" || name === "u")
            out += "<" + match[1] + name + ">"
    }
    out += escapeText(unescapeText(text.slice(last)))
    return out.replace(/\u0000/g, "").replace(/\n/g, "<br>").slice(0, (limit || 4000) * 2)
}

// Whether a lead image source may load: a file, or an image the server itself decoded. Never a
// URL (a notification must not make the shell fetch anything) and never a bare icon name.
function imageSource(value) {
    var source = typeof value === "string" ? value.trim() : ""
    if (source.length === 0 || source.length > 1024)
        return ""
    if (source.indexOf("image://qsimage/") === 0)
        return source
    // Quickshell turns an image-path that is a bare absolute path (what Messenger sends) into an icon
    // lookup, "image://icon//home/...png", which finds nothing: it is the file itself.
    if (source.indexOf("image://icon//") === 0)
        source = source.slice("image://icon/".length)
    if (source.indexOf("file:///") === 0)
        return source
    if (source[0] === "/")
        return "file://" + source
    return ""
}

// The lead image: the server's own (image-data or image-path) first, then the raw image-path hint, then an
// `image` or `image_path` hint.
function leadImage(image, hints) {
    var found = imageSource(image)
    if (found.length > 0)
        return found
    var map = hints && typeof hints === "object" ? hints : {}
    return imageSource(map["image-path"]) || imageSource(map["image"]) || imageSource(map["image_path"])
}

function lines(value) {
    var out = []
    if (value && typeof value.length === "number" && typeof value !== "string") {
        for (var i = 0; i < value.length && out.length < 3; ++i)
            if (typeof value[i] === "string" && value[i].length > 0)
                out.push(value[i].replace(/\u0000/g, "").slice(0, 300))
    }
    return out
}

// The marks (x-goose-line-marks) for the lines `lines()` keeps: "", "deleted" or "edited" each. Ignored (all "")
// unless the hint is as long as the raw x-goose-lines and holds only those three values.
function lineMarks(rawLines, rawMarks) {
    var kept = []
    var hasList = rawLines && typeof rawLines.length === "number" && typeof rawLines !== "string"
    var marksList = rawMarks && typeof rawMarks.length === "number" && typeof rawMarks !== "string"
    var valid = hasList && marksList && rawMarks.length === rawLines.length
    for (var i = 0; valid && i < rawMarks.length; ++i)
        if (rawMarks[i] !== "" && rawMarks[i] !== "deleted" && rawMarks[i] !== "edited")
            valid = false
    for (var j = 0; hasList && j < rawLines.length && kept.length < 3; ++j)
        if (typeof rawLines[j] === "string" && rawLines[j].length > 0)
            kept.push(valid ? rawMarks[j] : "")
    return kept
}

function thumbs(value) {
    var out = []
    if (value && typeof value.length === "number" && typeof value !== "string") {
        for (var i = 0; i < value.length && out.length < 3; ++i) {
            var source = imageSource(value[i])
            if (source.length > 0)
                out.push(source)
        }
    }
    return out
}

function whole(value, max) {
    return typeof value === "number" && isFinite(value) ? Math.max(0, Math.min(max, Math.floor(value))) : 0
}

// [{id, label}] from the server's actions ([{identifier, text}]), in the app's order. Keys that
// are not safe to pass on are dropped, and so are unlabelled actions other than the default. The
// `inline-reply` action is dropped too, whether or not the server lists it among the actions: it is the Reply
// the shell draws itself (row.inlineReply), never a plain button the bridge or the center could invoke.
function actions(list) {
    var out = []
    var count = list && typeof list.length === "number" ? list.length : 0
    for (var i = 0; i < count && out.length < MAX_ACTIONS; ++i) {
        var item = list[i]
        if (!item || typeof item.identifier !== "string" || !ACTION.test(item.identifier) || item.identifier === INLINE_REPLY)
            continue
        var label = typeof item.text === "string" ? plain(item.text, 64).split(/\s+/).filter(function (w) { return w.length }).join(" ") : ""
        if (label.length > 0 || item.identifier === "default")
            out.push({id: item.identifier, label: label.slice(0, 64)})
    }
    return out
}

function hasAction(row, id) {
    for (var i = 0; i < row.actions.length; ++i)
        if (row.actions[i].id === id)
            return true
    return false
}

// "gaggle:person:12" -> "person:12": the key quick reply opens on. "" for any other conversation.
function replyKey(conversation) {
    if (typeof conversation !== "string" || conversation.indexOf("gaggle:") !== 0)
        return ""
    var key = conversation.slice(7)
    return REPLY_KEY.test(key) ? key : ""
}

// "n:42" -> 42: the notification a Reply on an app's own card means. 0 for any other key.
function inlineId(key) {
    if (typeof key !== "string" || !INLINE_KEY.test(key))
        return 0
    return parseInt(key.slice(2), 10)
}

// The Presenting notices (desktop-presentation, the present overlay, the camera bubble and the
// phone) are the only ones that show while presenting. Both the app name and the category must
// match, as the mako section had it.
function isPresentingNotice(app, category) {
    return app === "Presenting" && category === "goose.presenting"
}

// A history row from the raw notification: {id, appName, appIcon, desktopEntry, summary, body,
// urgency, expireTimeout, image, hints, actions:[{identifier, text}]}; `nowMs` is the arrival.
function describe(raw, nowMs) {
    var hints = raw.hints && typeof raw.hints === "object" ? raw.hints : {}
    var category = str(hints["category"], 64)
    var conversation = str(hints["x-goose-conversation"], 128)
    if (!CONVERSATION.test(conversation))
        conversation = ""
    var app = plain(raw.appName || "Application", 100) || "Application"
    var urgency = raw.urgency === 2 || raw.urgency === 0 ? raw.urgency : 1
    var image = leadImage(raw.image, hints)
    var count = whole(hints["x-goose-count"], 9999)
    return {
        id: raw.id,
        active: true,
        app: app,
        summary: plain(raw.summary, 300),
        body: plain(raw.body, 4000),
        bodyStyled: styled(raw.body, 4000),
        icon: str(raw.desktopEntry, 256) || str(raw.appIcon, 256),
        // Who sent it, kept after the notification is gone: a click in the center focuses or launches this app.
        entry: str(raw.desktopEntry, 256),
        opens: str(raw.desktopEntry, 256).length > 0 || plain(raw.appName || "", 100).length > 0,
        critical: urgency === 2,
        low: urgency === 0,
        time: Math.floor(nowMs / 1000),
        timeMs: nowMs,
        actions: actions(raw.actions),
        image: image,
        category: category,
        conversation: conversation,
        label: plain(str(hints["x-goose-label"], 64), 32),
        count: count,
        lines: lines(hints["x-goose-lines"]),
        lineMarks: lineMarks(hints["x-goose-lines"], hints["x-goose-line-marks"]),
        thumbs: thumbs(hints["x-goose-thumbs"]),
        more: whole(hints["x-goose-more"], 9999),
        round: category.indexOf("im.") === 0 || conversation.length > 0,
        replyKey: replyKey(conversation),
        // The app takes a reply typed here (Quickshell: hasInlineReply, from the `inline-reply` action) and what
        // the field should say ("Reply to Dariana K."): the x-kde-reply-placeholder-text hint, else Quickshell's own
        // inlineReplyPlaceholder (that action's label). Messenger's own Reply (replyKey) wins over it.
        inlineReply: raw.hasInlineReply === true,
        replyPlaceholder: plain(str(hints["x-kde-reply-placeholder-text"], 200) || str(raw.inlineReplyPlaceholder, 200), 120),
        exception: isPresentingNotice(app, category),
        expire: typeof raw.expireTimeout === "number" ? raw.expireTimeout : -1,
        suppressed: false,
        // suppress-sound: Messenger's in-place update (a voice note's words arrived), never a new arrival
        quiet: hints["suppress-sound"] === true,
        gen: 0
    }
}

// How long a card stays, in ms; 0 is never. -1 asks for the default (6 s, 4 s for low urgency,
// never for critical); 0 is the app asking for never; a positive value is the app's own.
// "n:42" -> 42: the notification a Reply on an app's own card means. 0 for any other key.
function inlineId(key) {
    if (typeof key !== "string" || !INLINE_KEY.test(key))
        return 0
    return parseInt(key.slice(2), 10)
}

// The Presenting notices get the 6 s default whatever their urgency.
function timeoutMs(row) {
    var raw = row.expire
    if (raw > 0)
        return Math.min(raw, MAX_MS)
    if (raw === 0)
        return 0
    if (row.exception)
        return DEFAULT_MS
    return row.critical ? 0 : row.low ? LOW_MS : DEFAULT_MS
}

function has(modes, name) {
    return modes.indexOf(name) >= 0
}

// Whether the active modes keep this notification off the screen (it still goes to the history).
// Game and Do not disturb let critical ones through; presentation hides everything, critical
// included, except the Presenting notices. `gameBanners` (the setting "Show banners while gaming")
// lets routine ones through under game mode only: Do not disturb and presentation still win.
function suppressedBy(modes, row, gameBanners) {
    if (has(modes, "xhr1s-presentation"))
        return !row.exception
    if (has(modes, "goose-dnd"))
        return !row.critical
    if (has(modes, "goose-game"))
        return gameBanners !== true && !row.critical
    return false
}

// Which layer-shell layer the card stack draws on: Hyprland draws Top under a fullscreen window, so
// while a game is fullscreen (goose-game) the cards go on Overlay, above it. Otherwise Top, below the
// presenter's drawing overlay.
function cardsLayer(modes) {
    return has(modes, "goose-game") ? "overlay" : "top"
}

// The settings goose-notify keeps across restarts and reboots ($XDG_STATE_HOME/goose-notify/settings.json)
// from anything: unknown keys dropped, anything but `true` is false.
function cleanSettings(value) {
    return {gameBanners: !!value && typeof value === "object" && value.gameBanners === true}
}

function settingsText(settings) {
    return JSON.stringify(cleanSettings(settings))
}

function validMode(name) {
    return typeof name === "string" && MODES.indexOf(name) >= 0
}

// The modes as a clean list (known names, once each, in the fixed order) from anything.
function cleanModes(value) {
    var out = []
    if (value && typeof value.length === "number")
        for (var i = 0; i < MODES.length; ++i)
            for (var j = 0; j < value.length; ++j)
                if (value[j] === MODES[i] && out.indexOf(MODES[i]) < 0)
                    out.push(MODES[i])
    return out
}

// The snapshot row desktop-notifications prints, from a history row.
function snapshotRow(row) {
    var out = {
        id: row.id, active: row.active, app: row.app, summary: row.summary, body: row.body, icon: row.icon,
        critical: row.critical, time: row.time, actions: row.actions
    }
    if (row.image.length > 0)
        out.image = row.image
    if (row.conversation.length > 0)
        out.conversation = row.conversation
    if (row.count > 0)
        out.count = row.count
    if (row.inlineReply && row.active)
        out.inlineReply = true
    if (row.suppressed)
        out.suppressed = true
    if (row.opens)
        out.opens = true
    return out
}

// What a card draws, from a history row. No Notification object is kept: a card outlives it.
function cardData(row, timeout) {
    var buttons = []
    var gaggle = row.replyKey.length > 0
    var inline = !gaggle && row.inlineReply === true
    if (row.active && (gaggle || inline))
        buttons.push({id: "", label: "Reply", reply: true, hint: gaggle})
    if (row.active) {
        for (var i = 0; i < row.actions.length && buttons.length < 3; ++i)
            if (row.actions[i].id !== "default" && row.actions[i].label.length > 0)
                buttons.push({id: row.actions[i].id, label: row.actions[i].label, reply: false})
    }
    return {
        id: row.id, app: row.app, icon: row.icon, summary: row.summary, body: row.body, bodyStyled: row.bodyStyled,
        label: row.label, count: row.count, lines: row.lines, lineMarks: row.lineMarks, thumbs: row.thumbs, more: row.more,
        image: row.image, round: row.round, critical: row.critical, timeMs: row.timeMs,
        timeout: timeout, gen: row.gen, replyKey: row.active ? (gaggle ? row.replyKey : inline ? "n:" + row.id : "") : "",
        hasDefault: row.active && hasAction(row, "default"), buttons: buttons,
        message: row.category.indexOf("im.") === 0 || row.conversation.length > 0
    }
}

// What the Reply overlay (NotificationReply.qml) shows for an app's own notification, from its history row: the
// name (the summary), where it came from, the card's lines (the `x-goose-lines`, else the first lines of the body),
// what the field says, the lead image and when it arrived. Plain text only.
function replyData(row) {
    var shown = row.lines.slice(0, 3)
    if (shown.length === 0)
        shown = row.body.split(/\n+/).map(function (line) { return line.trim() })
            .filter(function (line) { return line.length > 0 }).slice(0, 3)
            .map(function (line) { return line.slice(0, 300) })
    return {id: row.id, name: row.summary.length > 0 ? row.summary : row.app, where: row.label.length > 0 ? row.label : row.app,
            lines: shown, placeholder: row.replyPlaceholder.length > 0 ? row.replyPlaceholder : "Reply",
            image: row.image, timeMs: row.timeMs}
}

// The file the dock watches: no text, only counters, the modes and the game-banners setting.
function changedText(seq, pid, modes, unseen, owner, gameBanners) {
    return JSON.stringify({seq: seq, pid: pid, modes: cleanModes(modes), unseen: unseen, owner: owner === true,
                           gameBanners: gameBanners === true})
}

// The takeover helper's answer ("owner <pid> <exe> <killed|kept>[ peer]", or "none") as {pid, exe, killed,
// peer}. `peer` says the owner is another goose-notify (its command line names notify.qml).
function parseOwner(output) {
    var match = /^owner ([0-9]+) (\S*) (killed|kept)( peer)?\s*$/m.exec(String(output))
    if (!match)
        return {pid: 0, exe: "", killed: false, peer: false}
    return {pid: parseInt(match[1], 10), exe: match[2], killed: match[3] === "killed", peer: match[4] === " peer"}
}
