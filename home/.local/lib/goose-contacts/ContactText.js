.pragma library

// Words for the enrichment features of GoOSe Contacts (CONTACTS-HUB.md §8): when a channel was last
// used, a one-line activity summary, and the NOTE's "Facts:" block. Plain JS, no kit imports.
// Contacts spells durations out ("3 days ago", "2 months ago") because the activity line reads
// as a sentence; the kit's relativeTime is shorter ("3 d") and turns to dates after a week.

var CHANNEL_NAMES = {whatsapp: "WhatsApp", telegram: "Telegram", mail: "Mail", call: "Call", sms: "SMS"};

function channelName(channel) {
    return CHANNEL_NAMES[channel] || String(channel || "");
}

function plural(count, one, many) {
    return count + " " + (count === 1 ? one : many);
}

// "today", "yesterday", "3 days ago", "2 weeks ago", "2 months ago", "1 year ago"; "" for nothing.
function ago(epochSeconds, nowMs) {
    var at = Number(epochSeconds);
    if (!isFinite(at) || at <= 0)
        return "";
    var now = nowMs === undefined || nowMs === null ? Date.now() : Number(nowMs);
    var days = Math.floor((now - at * 1000) / 86400000);
    if (days < 1)
        return "today";
    if (days === 1)
        return "yesterday";
    if (days < 14)
        return days + " days ago";
    if (days < 60)
        return Math.floor(days / 7) + " weeks ago";
    if (days < 730)
        return Math.floor(days / 30) + " months ago";
    return Math.floor(days / 365) + " years ago";
}

function latest(rows) {
    var last = 0;
    for (var at = 0; at < rows.length; at++)
        last = Math.max(last, Number(rows[at].last_at) || 0);
    return last;
}

// For an unsaved number or an enrichment card: "12 calls · 4 SMS · last 3 days ago".
function summary(rows, nowMs) {
    rows = rows || [];
    if (!rows.length)
        return "";
    var parts = [];
    for (var at = 0; at < rows.length; at++) {
        var row = rows[at];
        var count = Number(row.count_total) || 0;
        if (!count)
            continue;
        if (row.channel === "call")
            parts.push(plural(count, "call", "calls"));
        else if (row.channel === "sms")
            parts.push(count + " SMS");
        else if (row.channel === "mail")
            parts.push(plural(count, "mail", "mails"));
        else
            parts.push(count + " " + channelName(row.channel));
    }
    var last = ago(latest(rows), nowMs);
    if (last.length)
        parts.push("last " + last);
    return parts.join(" · ");
}

// For the detail pane: "WhatsApp 3 days ago · Mail 2 months ago · 12 calls".
function detailLine(rows, nowMs) {
    rows = rows || [];
    var parts = [];
    var counted = [];
    for (var at = 0; at < rows.length; at++) {
        var row = rows[at];
        if (row.channel === "call" || row.channel === "sms") {
            if (Number(row.count_total) > 0)
                counted.push(row.channel === "call" ? plural(row.count_total, "call", "calls") : row.count_total + " SMS");
            continue;
        }
        var when = ago(row.last_at, nowMs);
        parts.push(channelName(row.channel) + (when.length ? " " + when : ""));
    }
    return parts.concat(counted).join(" · ");
}

// Splits a NOTE into the text before its trailing "Facts:" block and the block's lines:
// "- Daughter Ana (born 2019) [WhatsApp 2026-10-21]" -> {text: "Daughter Ana (born 2019)", meta: "WhatsApp 2026-10-21"}.
function splitNote(note) {
    var lines = String(note || "").split("\n");
    var mark = -1;
    for (var at = 0; at < lines.length; at++) {
        if (lines[at].trim() === "Facts:")
            mark = at;
    }
    if (mark < 0)
        return {body: String(note || ""), facts: []};
    var facts = [];
    for (var next = mark + 1; next < lines.length; next++) {
        var line = lines[next];
        if (!line.trim().length)
            continue;
        if (line.indexOf("- ") !== 0)
            return {body: String(note || ""), facts: []};  // not our block: show the note as written
        var text = line.slice(2).trim();
        var meta = "";
        var open = text.lastIndexOf(" [");
        if (open > 0 && text.charAt(text.length - 1) === "]") {
            meta = text.slice(open + 2, text.length - 1);
            text = text.slice(0, open);
        }
        facts.push({text: text, meta: meta});
    }
    return {body: lines.slice(0, mark).join("\n").replace(/\s+$/, ""), facts: facts};
}

// "WhatsApp · 2026-10-20" for a fact.
function factSource(fact) {
    var network = String(fact.network || fact.source || "");
    var label = CHANNEL_NAMES[network.toLowerCase()] || (network.length ? network.charAt(0).toUpperCase() + network.slice(1) : "");
    return [label, fact.date || ""].filter(function (part) { return part.length > 0; }).join(" · ");
}

var DAY_NAMES = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];

function clock(date) {
    return (date.getHours() < 10 ? "0" : "") + date.getHours() + ":" + (date.getMinutes() < 10 ? "0" : "") + date.getMinutes();
}

// When a call happened, as people say it: "today 09:10", "yesterday 14:32", "Mon 09:10", "Oct 3".
function callWhen(epochSeconds, nowMs) {
    var at = new Date(Number(epochSeconds) * 1000);
    var now = new Date(nowMs === undefined || nowMs === null ? Date.now() : Number(nowMs));
    var startOf = function (date) { return new Date(date.getFullYear(), date.getMonth(), date.getDate()).getTime(); };
    var days = Math.round((startOf(now) - startOf(at)) / 86400000);
    if (days <= 0)
        return "today " + clock(at);
    if (days === 1)
        return "yesterday " + clock(at);
    if (days < 7)
        return DAY_NAMES[at.getDay()] + " " + clock(at);
    return at.getDate() + "/" + (at.getMonth() + 1);
}

// "3 d" style distance for an SMS: "today", "1 d", "3 d", "2 w".
function smsWhen(epochSeconds, nowMs) {
    var now = nowMs === undefined || nowMs === null ? Date.now() : Number(nowMs);
    var days = Math.max(0, Math.floor((now - Number(epochSeconds) * 1000) / 86400000));
    return days < 1 ? "today" : days < 14 ? days + " d" : Math.floor(days / 7) + " w";
}

// One recent event of an unsaved number (CONTACTS-HUB.md 9.4): "Missed call yesterday 14:32",
// "2 min call Mon 09:10", "SMS in 3 d".
function recentLine(event, nowMs) {
    if (!event)
        return "";
    if (event.channel === "sms")
        return "SMS " + (event.direction === "out" ? "out" : "in") + " " + smsWhen(event.at, nowMs);
    var when = callWhen(event.at, nowMs);
    if (event.direction === "missed")
        return "Missed call " + when;
    var seconds = Number(event.duration) || 0;
    var length = seconds <= 0 ? "" : seconds < 60 ? seconds + " s " : Math.round(seconds / 60) + " min ";
    return (event.direction === "out" ? (length.length ? length + "call" : "Outgoing call") : (length.length ? length + "call" : "Call")) + " " + when;
}
