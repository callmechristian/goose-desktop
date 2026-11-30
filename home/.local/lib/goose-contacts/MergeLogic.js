.pragma library
.import "Titles.js" as Titles

// The words and arithmetic of the merge sheet and the editor's name fields (CONTACTS-HUB.md 9.9), in plain JS.
// compose() is the same rule as backend.compose_fn: [prefix] given [middle] family [suffix], single spaces,
// no empty parts. The backend decides what is written; this only draws the preview.

function squash(text) {
    return String(text === undefined || text === null ? "" : text).replace(/\s+/g, " ").trim();
}

// parts: {prefix, given, middle, family, suffix}
function compose(parts) {
    var found = [];
    var order = ["prefix", "given", "middle", "family", "suffix"];
    for (var at = 0; at < order.length; at++) {
        var text = squash(parts ? parts[order[at]] : "");
        if (text.length)
            found.push(text);
    }
    return found.join(" ");
}

var PARTICLES = ["de", "da", "di", "do", "dos", "das", "del", "della", "dei", "degli", "den", "der", "des", "du", "la",
                 "le", "les", "van", "von", "ten", "ter", "el", "al", "bin", "ibn", "af", "av"];

// backend.split_name: titles go to the prefix and post-nominals to the suffix, then given = first word, family = last word with
// the particles before it, middle = the rest.
function split(fn) {
    var honorifics = Titles.splitHonorifics(fn);
    var words = squash(honorifics.core).length ? squash(honorifics.core).split(" ") : [];
    var parts = {prefix: honorifics.prefix, given: "", middle: "", family: "", suffix: honorifics.suffix};
    if (!words.length)
        return parts;
    parts.given = words[0];
    if (words.length > 1) {
        var start = words.length - 1;
        while (start - 1 >= 1 && PARTICLES.indexOf(words[start - 1].toLowerCase()) >= 0)
            start--;
        parts.family = words.slice(start).join(" ");
        parts.middle = words.slice(1, start).join(" ");
    }
    return parts;
}

function digits(value) {
    var text = String(value || "").replace(/[^0-9]/g, "");
    return text.length > 9 ? text.slice(-9) : text;
}

function lower(text) {
    return String(text || "").toLowerCase();
}

// The member shape the sheet draws, from a `get` reply (backend card_model).
function member(contact) {
    var parts = contact.name_parts || {};
    var business = contact.kind === "business";
    return {
        uid: contact.uid,
        fn: contact.fn || "",
        kind: contact.kind || "person",
        tier: contact.tier || "",
        photo: contact.photo || "",
        name: {prefix: parts.prefix || "", given: parts.given || "", middle: parts.middle || "", family: parts.family || "",
               suffix: parts.suffix || ""},
        label: business ? (contact.fn || "") : (parts.full || contact.fn || ""),
        phones: (contact.phones || []).map(function (entry) { return entry.value; }),
        emails: (contact.emails || []).map(function (entry) { return entry.value; }),
        nicknames: contact.nicknames || [],
        sources: contact.sources || [],
        org: contact.org || "",
        note: contact.note || ""
    };
}

// How full a name is: letters in words longer than one letter, then the number of words.
function nameWeight(entry) {
    var words = squash(entry.label).split(" ");
    var letters = 0;
    for (var at = 0; at < words.length; at++)
        letters += words[at].length > 1 ? words[at].length : 0;
    return letters * 10 + words.length;
}

// The index of the member whose name reads fullest (the sheet's preselected radio).
function fullestName(members) {
    var best = 0;
    for (var at = 1; at < members.length; at++) {
        if (nameWeight(members[at]) > nameWeight(members[best]))
            best = at;
    }
    return best;
}

// Radio choices: each distinct name once, in member order. [{label, name, memberIndex}]
function nameChoices(members) {
    var seen = {};
    var found = [];
    for (var at = 0; at < members.length; at++) {
        var key = lower(squash(members[at].label));
        if (!key.length || seen[key] !== undefined)
            continue;
        seen[key] = true;
        found.push({label: members[at].label, name: members[at].name, memberIndex: at});
    }
    return found;
}

// The closest tier slug among the members' tiers ("" when none has one). tiers: [{slug}] closest first.
function closestTier(tiers, members) {
    var best = -1;
    var slug = "";
    for (var at = 0; at < members.length; at++) {
        if (members[at].kind === "business" || !members[at].tier)
            continue;
        for (var each = 0; each < tiers.length; each++) {
            if (tiers[each].slug === members[at].tier && (best < 0 || each < best)) {
                best = each;
                slug = members[at].tier;
            }
        }
    }
    return slug;
}

function allBusiness(members) {
    if (!members.length)
        return false;
    for (var at = 0; at < members.length; at++) {
        if (members[at].kind !== "business")
            return false;
    }
    return true;
}

// The merged card as far as the sheet shows it: phones and e-mails once each, the names that become nicknames, notes.
function preview(members, chosenFn) {
    var phones = [];
    var emails = [];
    var seenPhone = {};
    var seenMail = {};
    var nicknames = [];
    var seenNick = {};
    var notes = 0;
    var chosen = lower(squash(chosenFn));
    for (var at = 0; at < members.length; at++) {
        var each = members[at];
        for (var p = 0; p < each.phones.length; p++) {
            var key = digits(each.phones[p]);
            if (key.length && !seenPhone[key]) {
                seenPhone[key] = true;
                phones.push(each.phones[p]);
            }
        }
        for (var m = 0; m < each.emails.length; m++) {
            var mail = lower(each.emails[m]);
            if (mail.length && !seenMail[mail]) {
                seenMail[mail] = true;
                emails.push(each.emails[m]);
            }
        }
        var name = squash(each.fn);
        if (name.length && lower(name) !== chosen && !/^[\d\s+().-]+$/.test(name) && !seenNick[lower(name)]) {
            seenNick[lower(name)] = true;
            nicknames.push(name);
        }
        if (squash(each.note).length)
            notes++;
    }
    return {phones: phones, emails: emails, nicknames: nicknames, notes: notes};
}

// "Merged 3 into Dariana K." (the toast line after a merge).
function mergedLine(count, name) {
    return "Merged " + count + " into " + name + ".";
}
