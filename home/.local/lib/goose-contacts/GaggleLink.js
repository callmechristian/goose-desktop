.pragma library

// The Message button's link (phase 11, docs/phase11-contract.md in the gaggle repo): the people a contact's card names as
// `gaggle:<person id>` origins, and the gaggle://contact/<uid>?person=<id> address that opens that person's conversation.
// Pure: no state, no QML, nothing is opened here. ContactsStore.openGaggle opens only what url() built.

var ORIGIN = /^gaggle:([0-9]{1,18})$/                      // one origin value; ids are decimal, 1 to 18 digits
var UID = /^[A-Za-z0-9][A-Za-z0-9._@+=-]{0,199}$/           // what Gaggle accepts as a contact uid (vCard uids)
var ID = /^[0-9]{1,18}$/

// A list as the callers hand it: a JS array, or the array-like a QML signal or property delivers (Array.isArray is false for
// that one). Anything else is an empty list.
function listOf(value) {
    var out = []
    if (value === null || value === undefined || typeof value === "string" || typeof value.length !== "number")
        return out
    for (var i = 0; i < value.length; i++)
        out.push(value[i])
    return out
}

// The person ids of a card's origins, in order, without repeats. Anything that is not exactly `gaggle:<digits>` is ignored
// (other networks, other schemes, an id of 19 digits, spaces, a sign, a second colon).
function personIds(origins) {
    var out = []
    var list = listOf(origins)
    for (var i = 0; i < list.length; i++) {
        var match = typeof list[i] === "string" ? ORIGIN.exec(list[i]) : null
        if (match && out.indexOf(match[1]) < 0)
            out.push(match[1])
    }
    return out
}

function hasPerson(origins) {
    return personIds(origins).length > 0
}

// gaggle://contact/<encodeURIComponent(uid)>?person=<id>&person=<id>, or "" when there is nothing to open: a uid Messenger would
// refuse, or no valid person id. The ids are re-checked here (digits only), so nothing but digits ever reaches the query.
function url(uid, ids) {
    var text = typeof uid === "string" ? uid : ""
    if (!UID.test(text))
        return ""
    var query = []
    var list = listOf(ids)
    for (var i = 0; i < list.length; i++) {
        var id = String(list[i])
        if (ID.test(id) && query.indexOf("person=" + id) < 0)
            query.push("person=" + id)
    }
    if (query.length === 0)
        return ""
    return "gaggle://contact/" + encodeURIComponent(text) + "?" + query.join("&")
}
