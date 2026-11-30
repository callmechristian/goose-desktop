.pragma library

// The Task Manager's data logic, pure JS (no Qt types), so qmltestrunner can test all of it.
//   - parsing and sanitising the sampler's JSON lines (names, titles and command lines are
//     untrusted text: control and bidi characters go, lengths are capped)
//   - search (case-insensitive terms joined by "|")
//   - turning a tick into flat display rows: section headers, group rows, member rows, process
//     rows, with sorting, expansion, search, held positions and "Ending" marks
//   - a keyed diff of two row lists (remove, move, insert, set) so a ListModel keeps its delegates
//   - held rows (holdRows: a row that closed under a resting pointer stays as a "Closed" placeholder,
//     newcomers wait at the end) and the process tree (flattenTree)
//   - history ring buffers (an hour), downsample for a long graph window, resource summaries and fact
//     lists, row actions and their dialogs, the details panel's facts, and keyAction (what a key means)
// Display formatting (bytes, rates, percent) is injected as `fmt`, so this file needs no kit import.
//
// A flat row always has every field of blankRow(), with one type per field, because a ListModel
// fixes its roles and their types from the rows it sees.

var SECTIONS = ["agents", "apps", "background", "system"];
var SECTION_TITLES = {agents: "Agents", apps: "Apps", background: "Background", system: "System"};
// One hour of 1 Hz samples. The graphs draw a window of it (Model.downsample keeps a long window
// to a few hundred points); the sidebar's sparklines read the last 60.
var HISTORY_CAPACITY = 3600;
var HISTORY_SLACK = 300;       // samples a ring may hold beyond its capacity before the head is cut
// Placeholders a held list keeps at most (rows that closed under a resting pointer).
var PLACEHOLDER_CAP = 60;
var JUST_STARTED_KEY = "h:started";
var TEXT_LIMIT = 400;
// Control characters, bidi overrides and isolates, zero-width and byte-order marks, and the line and
// paragraph separators (a title with one would paint text over the next row).
var UNSAFE = /[\u0000-\u001f\u007f-\u009f\u061c\u200b-\u200f\u2028-\u202e\u2060-\u2069\ufeff]/g;
var UNSAFE_TEST = /[\u0000-\u001f\u007f-\u009f\u061c\u200b-\u200f\u2028-\u202e\u2060-\u2069\ufeff]/;

// ---- Parsing and sanitising

function clean(value, limit) {
    var text = value === undefined || value === null ? "" : String(value);
    if (UNSAFE_TEST.test(text))
        text = text.replace(UNSAFE, "");
    var cap = limit > 0 ? limit : TEXT_LIMIT;
    return text.length > cap ? text.slice(0, cap) : text;
}

// A copy with every string cleaned and capped, and every non-finite number left out
// (the UI hides what is missing, it never prints a placeholder).
function sanitizeDeep(value, depth) {
    if (typeof value === "string")
        return clean(value, TEXT_LIMIT);
    if (typeof value === "number")
        return isFinite(value) ? value : undefined;
    if (typeof value === "boolean" || value === null || value === undefined)
        return value;
    if (depth > 8)
        return undefined;
    var out, i;
    if (Array.isArray(value)) {
        out = [];
        for (i = 0; i < value.length; i++) {
            var item = sanitizeDeep(value[i], depth + 1);
            if (item !== undefined)
                out.push(item);
        }
        return out;
    }
    if (typeof value === "object") {
        out = {};
        var keys = Object.keys(value);
        for (i = 0; i < keys.length; i++) {
            var key = keys[i];
            if (key === "__proto__" || key === "constructor" || key === "prototype")
                continue;
            var v = sanitizeDeep(value[key], depth + 1);
            if (v !== undefined)
                out[key] = v;
        }
        return out;
    }
    return undefined;
}

// A line (or an already parsed object) to a message, or null. The small messages (hello, result,
// error) are sanitised whole. A tick is big and sent every second, so its text is cleaned where it
// is used: processRow and groupRow clean every string they show (title, subtitle, command, unit).
function parseMessage(line) {
    var value = line;
    if (typeof line === "string") {
        if (line.length === 0 || line.length > 4000000)
            return null;
        try { value = JSON.parse(line); } catch (e) { return null; }
    }
    if (!value || typeof value !== "object" || Array.isArray(value) || typeof value.t !== "string")
        return null;
    if (value.t === "tick")
        return value;
    return sanitizeDeep(value, 0);
}

// ---- Search

function parseTerms(text) {
    return String(text === undefined || text === null ? "" : text).split("|")
        .map(function (part) { return part.trim().toLowerCase(); })
        .filter(function (part) { return part.length > 0; });
}

function haystack(parts) {
    var out = [];
    for (var i = 0; i < parts.length; i++) {
        var part = parts[i];
        if (part !== undefined && part !== null && part !== "")
            out.push(String(part));
    }
    return out.join("\n").toLowerCase();
}

function textMatches(text, terms) {
    if (!terms || terms.length === 0)
        return true;
    for (var i = 0; i < terms.length; i++)
        if (text.indexOf(terms[i]) >= 0)
            return true;
    return false;
}

function processMatches(p, terms) {
    return textMatches(haystack([p.name, p.label, p.cmd, p.pid, p.unit, p.user]), terms);
}

function groupSelfMatches(g, terms) {
    return textMatches(haystack([g.name, g.label, g.subtitle, g.unit]), terms);
}

// ---- Rows

function blankRow() {
    return {
        rkey: "", kind: "proc", section: "", gkey: "", indent: 0,
        title: "", sub: "", iconName: "app-window",
        cpu: 0, mem: 0, disk: -1,
        pid: 0, startT: 0, ppid: 0, user: "", pstate: "", threads: 0, cmd: "", unit: "",
        // Network (B/s), GPU (%) and GPU memory (bytes): -1 is "not known" and shows as nothing.
        // gpuDev is the device the GPU figure came from (its tooltip names it).
        net: -1, netRx: -1, netTx: -1, gpu: -1, gpuDev: "", vram: -1,
        windows: 0, count: 0, pids: "",
        statusKind: "", statusText: "",
        isProtected: false, isKernel: false, canEnd: false, canRestart: false, ending: false,
        // gone: a placeholder for a row that closed while the list was held (holdRows). contextOnly: a
        // tree row kept only because a process under it matches the search.
        gone: false, contextOnly: false,
        expandable: false, expanded: false,
        hcount: 0, collapsible: false, collapsed: false,
        reason: "",
        // An agent's root row (a group, a member, or a Processes row) carries the name its dialogs
        // use; a group that hosts agents lists them; roots are "pid:start,pid:start" of a group.
        agentLabel: "", agentWorking: false, hostsText: "", roots: ""
    };
}

function round1(n) { return Math.round((Number(n) || 0) * 10) / 10; }
function whole(n) { return Math.max(0, Math.round(Number(n) || 0)); }

function stateStatus(state) {
    if (state === "T") return {kind: "paused", text: "Paused"};
    if (state === "Z") return {kind: "zombie", text: "Zombie"};
    if (state === "D") return {kind: "diskwait", text: "Waiting on disk"};
    return {kind: "", text: ""};
}

function procKey(p) { return "p:" + p.pid + ":" + p.start; }

// Network, GPU and GPU memory from a process or group of the sampler. Each is -1 unless the sampler
// said it (a field it does not know it leaves out), so the table shows nothing, never a dash.
function rateOrUnknown(v) { return typeof v === "number" && v >= 0 ? whole(v) : -1; }
function applyDeviceFields(row, src) {
    var rx = rateOrUnknown(src.net_rx), tx = rateOrUnknown(src.net_tx);
    row.netRx = rx;
    row.netTx = tx;
    row.net = rx < 0 && tx < 0 ? -1 : Math.max(rx, 0) + Math.max(tx, 0);
    row.gpu = typeof src.gpu === "number" && src.gpu >= 0 ? round1(src.gpu) : -1;
    row.gpuDev = clean(src.gpu_dev || "", 60);
    row.vram = rateOrUnknown(src.vram);
}

function pendingFor(ctx, key) { return !!(ctx.pending && ctx.pending[key]); }

function processRow(p, ctx, group) {
    var row = blankRow();
    var member = !!group;
    row.kind = member ? "member" : "proc";
    row.rkey = member ? "m:" + group.key + "/" + p.pid + ":" + p.start : procKey(p);
    row.gkey = member ? group.key : "";
    row.section = member ? (group.section || "apps") : "proc";
    row.indent = member ? 1 : 0;
    row.title = clean(p.label || p.name || "", 120);
    row.sub = member ? "PID " + p.pid : "";
    row.iconName = clean(p.icon || "app-window", 40);
    row.cpu = round1(p.cpu);
    row.mem = whole(p.mem);
    row.disk = typeof p.disk === "number" && p.disk >= 0 ? whole(p.disk) : -1;
    row.pid = p.pid || 0;
    row.startT = p.start || 0;
    row.ppid = p.ppid || 0;
    applyDeviceFields(row, p);
    row.user = clean(p.user || "", 40);
    row.pstate = clean(p.state || "", 2);
    row.threads = p.threads || 0;
    row.cmd = clean(p.cmd || "", TEXT_LIMIT);
    row.unit = clean(p.unit || "", 160);
    row.isKernel = !!p.kernel;
    row.isProtected = !!p.protected || (member && !!group.protected);
    var mine = !ctx.me || p.user === ctx.me;
    var groupAllows = member ? group.can_end !== false && group.section !== "system" : true;
    row.canEnd = !row.isProtected && !row.isKernel && mine && groupAllows;
    row.ending = pendingFor(ctx, procKey(p));
    row.count = 1;
    var st = stateStatus(p.state);
    row.statusKind = row.ending ? "ending" : st.kind;
    row.statusText = row.ending ? "Ending" : st.text;
    if (!row.canEnd) {
        if (member && mine && !row.isProtected && !row.isKernel && !groupAllows)
            row.reason = groupReason(group, sectionOf(group), false);
        else
            row.reason = reasonFor(row.isProtected, row.isKernel, mine, p.user);
    }
    // The root of an agent: stopping it asks first, from wherever it is ended.
    var kind = member ? agentKind(group.key) : (typeof p.agent === "string" ? p.agent : "");
    if (member) {
        var root = agentRootPid(group.key);
        if (kind && root === p.pid) {
            row.agentLabel = agentName(clean(group.name || "", 120), clean(group.subtitle || "", 160));
            row.agentWorking = !!(group.status && group.status.kind === "working");
        }
    } else if (kind) {
        row.agentLabel = AGENT_NAMES[kind] || "";
        row.agentWorking = p.agent_status === "working";
    }
    // The processes that host an agent (a terminal and its shell around Claude Code) end it too.
    row.hostsText = hostsText(p.hosts);
    return row;
}

var AGENT_NAMES = {claude: "Claude Code", codex: "Codex", kimi: "Kimi", goose: "GoOSe agent"};

function sectionOf(g) { return SECTIONS.indexOf(g.section) >= 0 ? g.section : "apps"; }

function reasonFor(isProtected, isKernel, mine, user) {
    if (isProtected) return "Required by your session";
    if (isKernel) return "Part of the system";
    if (!mine) return user === "root" || !user ? "Owned by root" : "Owned by " + user;
    return "";
}

// Why a group can't be ended. System groups are "Part of the system" ("Owned by root" only when
// every process in view is root's); Task Manager's own group says how to close it.
function groupReason(g, sec, isProtected) {
    if (isProtected) return "Required by your session";
    if (sec === "system") {
        var members = g.members || [];
        var allRoot = members.length > 0 && members.every(function (m) { return m.user === "root"; });
        return allRoot ? "Owned by root" : "Part of the system";
    }
    if (g.can_end === false) return OWN_REASON;
    return "Can't be ended here";
}

var OWN_REASON = "This is Task Manager. Close it with Ctrl+W.";

// The name an agent row goes by in dialogs: "Claude Code in goose-desktop".
function agentName(name, subtitle) {
    var project = (subtitle || "").split(" \u00b7 ")[0];
    return project ? name + " in " + project : name;
}

function agentRootPid(key) {
    var m = /^agent:[a-z0-9_-]+:(\d+)/.exec(key || "");
    return m ? Number(m[1]) : 0;
}

// "Claude Code (working) and Kimi" from a group's hosts. Repeated names count up:
// "2 Claude Code sessions (1 working)".
function hostsText(hosts) {
    if (!hosts || !hosts.length) return "";
    var order = [], by = {};
    hosts.forEach(function (h) {
        var n = clean(h && h.name || "", 60);
        if (!n) return;
        if (!by[n]) { by[n] = {count: 0, working: 0}; order.push(n); }
        by[n].count += 1;
        if (h.working) by[n].working += 1;
    });
    var names = order.map(function (n) {
        var e = by[n];
        if (e.count === 1) return e.working ? n + " (working)" : n;
        return e.count + " " + n + " sessions" + (e.working ? " (" + e.working + " working)" : "");
    });
    if (names.length <= 1) return names.join("");
    return names.slice(0, -1).join(", ") + " and " + names[names.length - 1];
}

// A window title that only repeats the app's name says nothing: "Steam" under Steam, or the name
// around the real title ("Gemini - Plan - Google Gemini", "Chuck — Zen Browser"). Keep what is left.
function trimAppName(title, sub) {
    var t = String(title || "").trim(), s = String(sub || "").trim();
    if (!t || !s) return s;
    var lt = t.toLowerCase();
    var seps = [" - ", " \u2014 ", " \u2013 ", " | ", ": "];
    for (var i = 0; i < seps.length; i++) {
        var head = lt + seps[i], tail = seps[i] + lt;
        if (s.toLowerCase().indexOf(head) === 0) s = s.slice(head.length);
        if (s.length > tail.length && s.toLowerCase().slice(-tail.length) === tail) s = s.slice(0, s.length - tail.length);
    }
    var m = /\s[-\u2014\u2013|]\s([^-\u2014\u2013|]{1,40})$/.exec(s);
    if (m && m[1].toLowerCase().slice(-lt.length) === lt) s = s.slice(0, m.index);
    s = s.trim();
    return s.toLowerCase() === lt ? "" : s;
}

function groupRow(g, ctx, members, expanded) {
    var row = blankRow();
    var section = SECTIONS.indexOf(g.section) >= 0 ? g.section : "apps";
    row.kind = "group";
    row.rkey = "g:" + g.key;
    row.gkey = g.key;
    row.section = section;
    row.title = clean(g.name || "", 120);
    row.sub = trimAppName(row.title, clean(g.subtitle || "", 160));
    row.iconName = clean(g.icon || "app-window", 40);
    row.cpu = round1(g.cpu);
    row.mem = whole(g.mem);
    row.disk = typeof g.disk === "number" && g.disk >= 0 ? whole(g.disk) : -1;
    applyDeviceFields(row, g);
    row.unit = clean(g.unit || "", 160);
    row.windows = g.windows || 0;
    row.count = g.count || (g.members ? g.members.length : 0);
    row.isProtected = !!g.protected;
    row.canEnd = g.can_end !== false && !row.isProtected && section !== "system";
    row.canRestart = !!g.can_restart && !row.isProtected;
    row.expandable = row.count > 1;
    row.expanded = !!expanded;
    row.ending = pendingFor(ctx, "g:" + g.key);
    var st = g.status || {};
    row.statusKind = row.ending ? "ending" : (typeof st.kind === "string" ? clean(st.kind, 20) : "");
    row.statusText = row.ending ? "Ending" : (typeof st.text === "string" ? clean(st.text, 40) : "");
    row.reason = row.canEnd ? "" : groupReason(g, section, row.isProtected);
    if (g.members && g.members.length)
        row.pids = g.members.map(function (m) { return m.pid; }).join(",");
    if (section === "agents" || agentKind(g.key)) {
        row.agentLabel = agentName(row.title, row.sub);
        row.agentWorking = st.kind === "working";
    }
    row.hostsText = hostsText(g.hosts);
    if (Array.isArray(g.roots))
        row.roots = g.roots.filter(function (r) { return Array.isArray(r) && r.length === 2; })
                           .map(function (r) { return r[0] + ":" + r[1]; }).join(",");
    return row;
}

function agentKind(key) {
    var m = /^agent:([a-z0-9_-]+):/.exec(key || "");
    return m ? m[1] : "";
}

// ---- Sorting

// Default direction for a first click on a column: names ascending, numbers descending.
function defaultDescending(column) {
    return column !== "name" && column !== "user";
}

function sortValue(row, column) {
    switch (column) {
    case "name": return row.title.toLowerCase();
    case "cpu": return row.cpu;
    case "mem": return row.mem;
    case "disk": return row.disk;
    case "net": return row.net;
    case "gpu": return row.gpu;
    case "vram": return row.vram;
    case "pid": return row.pid;
    case "user": return row.user.toLowerCase();
    default: return 0;
    }
}

// Stable sort. With `rank` (key to earlier position) the previous order is kept, and rows with
// no rank (new ones) follow it in sort order. `first` (optional, row to a small number) puts rows
// with a lower number ahead of the column's order, as far as no rank holds them.
function sortRows(rows, column, descending, rank, first) {
    var items = rows.map(function (row, i) {
        return {row: row, i: i, v: sortValue(row, column), n: row.title.toLowerCase(),
                r: rank && rank[row.rkey] !== undefined ? rank[row.rkey] : -1,
                f: first ? first(row) : 0};
    });
    var dir = descending ? -1 : 1;
    items.sort(function (a, b) {
        if (rank) {
            if (a.r >= 0 && b.r >= 0) return a.r - b.r;
            if (a.r >= 0) return -1;
            if (b.r >= 0) return 1;
        }
        if (a.f !== b.f) return a.f - b.f;
        if (a.v < b.v) return -dir;
        if (a.v > b.v) return dir;
        if (a.n < b.n) return -1;
        if (a.n > b.n) return 1;
        return a.i - b.i;
    });
    return items.map(function (item) { return item.row; });
}

// ---- Flattening

// Agents: the one that needs you first, then the working ones, then paused, then the rest.
function attention(row) {
    return row.statusKind === "waiting" ? 0 : row.statusKind === "working" ? 1 : row.statusKind === "paused" ? 2 : 3;
}

function headerRow(section, count, collapsed) {
    var row = blankRow();
    row.kind = "header";
    row.rkey = "h:" + section;
    row.section = section;
    row.title = SECTION_TITLES[section] || section;
    row.hcount = count;
    row.collapsible = section === "system";
    row.collapsed = !!collapsed;
    return row;
}

// options: {expanded: {key: true}, terms: [], sort: {column, descending}, rank: null | {rkey: n},
//           collapsed: {section: true}, collapsedGroups: {key: true} (groups closed during a search),
//           pending: {rkey-ish: true}, me: "xhr1s"}
// Returns {rows, groups (shown, all sections), running (shown, excluding System),
//          total (all running, excluding System, whatever the search), sections: {name: n}}.
// A collapsed System header carries the System totals in cpu and mem.
function flattenApps(groups, options) {
    var opts = options || {};
    var terms = opts.terms || [];
    var searching = terms.length > 0;
    var sort = opts.sort || {column: "cpu", descending: true};
    var expandedSet = opts.expanded || {};
    var collapsedSet = opts.collapsed || {};
    var closedSet = opts.collapsedGroups || {};
    var ctx = {pending: opts.pending || {}, me: opts.me || ""};
    var bySection = {agents: [], apps: [], background: [], system: []};
    var total = 0;

    for (var i = 0; i < (groups || []).length; i++) {
        var g = groups[i];
        var section = SECTIONS.indexOf(g.section) >= 0 ? g.section : "apps";
        if (section !== "system")
            total++;
        var members = g.members || null;
        var matched = null;
        var selfMatch = true;
        if (searching) {
            selfMatch = groupSelfMatches(g, terms);
            matched = members ? members.filter(function (m) { return processMatches(m, terms); }) : [];
            if (!selfMatch && matched.length === 0)
                continue;
        }
        // A group that matches by itself stays as it is; one that matches only through its
        // processes opens on them (and can be closed again).
        var auto = searching && !selfMatch && matched && matched.length > 0;
        var count = g.count || (members ? members.length : 0);
        // The chevron follows the request at once; the members follow when the sampler sends them.
        var open = count > 1 && !closedSet[g.key] && (!!expandedSet[g.key] || auto);
        var shownMembers = open && members ? (auto ? matched : members) : [];
        bySection[section].push({row: groupRow(g, ctx, members, open), group: g, members: shownMembers});
    }

    var rows = [];
    var counts = {};
    var shown = 0, running = 0;
    for (var s = 0; s < SECTIONS.length; s++) {
        var name = SECTIONS[s];
        var list = bySection[name];
        if (list.length === 0)
            continue;
        counts[name] = list.length;
        // Searching opens a collapsed section that has matches.
        var collapsed = !!collapsedSet[name] && !searching;
        var head = headerRow(name, list.length, collapsed);
        if (collapsed && name === "system") {
            var cpuSum = 0, memSum = 0;
            for (var t = 0; t < list.length; t++) {
                cpuSum += list[t].group.cpu || 0;
                memSum += list[t].group.mem || 0;
            }
            head.cpu = round1(cpuSum);
            head.mem = whole(memSum);
        }
        rows.push(head);
        if (collapsed)
            continue;
        var order = sortRows(list.map(function (entry) { return entry.row; }), sort.column, sort.descending, opts.rank,
                             name === "agents" ? attention : null);
        var byKey = {};
        list.forEach(function (entry) { byKey[entry.row.rkey] = entry; });
        for (var k = 0; k < order.length; k++) {
            var entry = byKey[order[k].rkey];
            rows.push(entry.row);
            shown++;
            if (name !== "system")
                running++;
            if (entry.members.length > 0) {
                var memberRows = entry.members.map(function (m) { return processRow(m, ctx, entry.group); });
                memberRows = sortRows(memberRows, "cpu", true, opts.rank);
                for (var m = 0; m < memberRows.length; m++)
                    rows.push(memberRows[m]);
            }
        }
    }
    return {rows: rows, groups: shown, running: running, total: total, sections: counts};
}

// options: {terms, sort, rank, pending, me, mine, kernel, tree, expanded, searchClosed (tree nodes
// closed by hand during a search: {treeKey: true})}
// Returns {rows, count (shown), total (before the search, after the Mine and kernel filters)}.
// With `tree` the rows are the process tree (see flattenTree); otherwise one flat sorted list.
function flattenProcesses(procs, options) {
    var opts = options || {};
    if (opts.tree)
        return flattenTree(procs, opts);
    var terms = opts.terms || [];
    var ctx = {pending: opts.pending || {}, me: opts.me || ""};
    var list = [];
    var total = 0;
    for (var i = 0; i < (procs || []).length; i++) {
        var p = procs[i];
        if (p.kernel && !opts.kernel)
            continue;
        if (opts.mine && opts.me && p.user !== opts.me)
            continue;
        total++;
        if (terms.length > 0 && !processMatches(p, terms))
            continue;
        list.push(processRow(p, ctx, null));
    }
    var sort = opts.sort || {column: "cpu", descending: true};
    return {rows: sortRows(list, sort.column, sort.descending, opts.rank), count: list.length, total: total};
}

// ---- Tree view (Processes: Flat | Tree)

// The key a tree node's open state is kept under: expanded[treeKey(row)] is true (open) or false
// (closed by hand); a node never touched is open when it is a root (the tree opens one level).
function treeKey(row) { return "pt:" + row.pid + ":" + row.startT; }

// The processes of the filtered list as a tree by ppid. A process whose parent is not in the list
// (the Mine filter or the kernel threads being hidden cut chains) is a root. Siblings follow the
// chosen sort (and `rank`, which holds their order). Roots are open, deeper nodes closed, unless
// `expanded` says otherwise. A search keeps the matches and every ancestor of one (the ancestors are
// `contextOnly`, drawn dimmed) and opens the tree down to them; `count` is the matches.
// Row indent is the depth, capped at 8; `expandable` and `expanded` are the chevron.
function flattenTree(procs, opts) {
    var terms = opts.terms || [];
    var searching = terms.length > 0;
    var ctx = {pending: opts.pending || {}, me: opts.me || ""};
    var open = opts.expanded || {};
    var closedInSearch = opts.searchClosed || {};
    var sort = opts.sort || {column: "cpu", descending: true};
    var items = [], byPid = {}, total = 0, i;
    for (i = 0; i < (procs || []).length; i++) {
        var p = procs[i];
        if (p.kernel && !opts.kernel)
            continue;
        if (opts.mine && opts.me && p.user !== opts.me)
            continue;
        total++;
        var item = {p: p, row: processRow(p, ctx, null), kids: [], parent: null,
                    match: !searching || processMatches(p, terms), show: false};
        items.push(item);
        byPid[p.pid] = item;
    }
    var n = items.length;
    for (i = 0; i < n; i++) {
        var it = items[i];
        var parent = it.p.ppid > 0 && it.p.ppid !== it.p.pid ? byPid[it.p.ppid] : null;
        // A ppid loop cannot happen in /proc, but a list must never loop the walk below.
        for (var cur = parent, steps = 0; cur && steps <= n; cur = cur.parent, steps++)
            if (cur === it) { parent = null; break; }
        it.parent = parent || null;
    }
    for (i = 0; i < n; i++)
        if (items[i].parent)
            items[i].parent.kids.push(items[i]);
    // show: matches and their ancestors.
    for (i = 0; i < n; i++)
        if (items[i].match)
            for (var up = items[i]; up && !up.show; up = up.parent)
                up.show = true;
    var rows = [], count = 0;
    // The caption counts the processes that match (all of them when not searching), not the rows
    // that happen to be open on screen.
    for (i = 0; i < n; i++)
        if (items[i].match)
            count++;
    var column = sort.column, descending = sort.descending;
    function ordered(list) {
        var byKey = {};
        var rowsOf = list.map(function (entry) { byKey[entry.row.rkey] = entry; return entry.row; });
        return sortRows(rowsOf, column, descending, opts.rank).map(function (row) { return byKey[row.rkey]; });
    }
    function emit(entry, depth) {
        var kids = searching ? entry.kids.filter(function (k) { return k.show; }) : entry.kids;
        var key = treeKey(entry.row);
        // A search opens the tree down to the matches; a node closed by hand during it stays closed.
        var isOpen = kids.length > 0 && (searching ? !closedInSearch[key]
                                                   : (open[key] !== undefined ? !!open[key] : depth === 0));
        entry.row.indent = Math.min(depth, 8);
        entry.row.expandable = kids.length > 0;
        entry.row.expanded = isOpen;
        entry.row.contextOnly = searching && !entry.match;
        rows.push(entry.row);
        if (isOpen) {
            var sorted = ordered(kids);
            for (var k = 0; k < sorted.length; k++)
                emit(sorted[k], depth + 1);
        }
    }
    var roots = ordered(items.filter(function (entry) { return !entry.parent && (!searching || entry.show); }));
    for (i = 0; i < roots.length; i++)
        emit(roots[i], 0);
    return {rows: rows, count: count, total: total};
}

// Every tree key under (and including) a process, for "expand the whole subtree". Uses the sampler's
// process list, so it also reaches nodes that are closed and not in the rows yet.
function treeSubtreeKeys(procs, pid) {
    var kids = {}, byPid = {}, i;
    for (i = 0; i < (procs || []).length; i++) {
        var p = procs[i];
        byPid[p.pid] = p;
        if (p.ppid > 0 && p.ppid !== p.pid) {
            if (!kids[p.ppid]) kids[p.ppid] = [];
            kids[p.ppid].push(p);
        }
    }
    var out = [], seen = {}, stack = byPid[pid] ? [byPid[pid]] : [];
    while (stack.length > 0) {
        var cur = stack.pop();
        if (seen[cur.pid]) continue;
        seen[cur.pid] = true;
        out.push("pt:" + cur.pid + ":" + cur.start);
        var list = kids[cur.pid] || [];
        for (i = 0; i < list.length; i++)
            stack.push(list[i]);
    }
    return out;
}

// ---- Held rows (row stability under a resting pointer)

// What a row that closed under a held list becomes: the same row in the same place, drained of its
// numbers, not actionable. It keeps every field a delegate reads (a ListModel fixes its roles), and the
// same height as a live row, so no height depends on it (the ghost-row rule).
function goneRow(row) {
    var out = {};
    for (var k in row)
        out[k] = row[k];
    out.gone = true;
    out.canEnd = false;
    out.canRestart = false;
    out.ending = false;
    out.expandable = false;
    out.expanded = false;
    out.cpu = 0;
    out.mem = 0;
    out.disk = -1;
    out.net = -1; out.netRx = -1; out.netTx = -1;
    out.gpu = -1; out.gpuDev = ""; out.vram = -1;
    out.pstate = "";
    out.hostsText = "";
    out.agentWorking = false;
    out.statusKind = "gone";
    out.statusText = "Closed";
    out.reason = "Closed";
    return out;
}

// The rows a held list shows: `prevRows` (what is on screen) updated in place from `nextRows` (what the
// sampler says now), so nothing under the pointer moves.
//   - A row still there takes its new values and keeps its place.
//   - A row that went stays as a placeholder (goneRow). A group that went keeps its members the same way.
//     A member that merely folded away (its group is closed) just goes, unless `alive` shows it exited:
//     then it is a placeholder too (the group fell from 2 members to 1: the one that closed says so).
//   - A header whose section emptied stays while placeholders remain under it; hcount is the live count.
//   - Newcomers wait at the end. Apps: under a trailing "Just started" header (a header row, constant
//     height), apart from a group's first members, which open under it when it is expanded. Processes:
//     appended. A group whose members are already shown does not grow until the hold ends.
//   - At most `cap` placeholders (default 60): the ones farthest from `anchorIndex` go first.
// The caller holds only for a list update (never for a sort, a search, an expansion or a page change)
// and drops the hold, so the next flatten has no placeholders and one batch of keyed diffOps applies.
//   - A row that only left the view (a search miss, a group that regrouped, the members of a group
//     that folded because its count fell to 1) is not "Closed": `alive` (the keys the sampler still
//     reports, see aliveAppKeys and aliveProcessKeys) keeps it as it was until the hold ends.
//   - In the tree (`tree`) a newcomer waits until the hold ends (appended at the end it would sit under
//     the wrong parent), and a row keeps its indent, so every row still sits under a row of the level above.
// options: {mode: "apps" | "processes", cap, anchorIndex, alive: {rkey: true}, tree}
// Returns {rows, placeholders, waiting (newcomers not in place)}.
function holdRows(prevRows, nextRows, options) {
    var opts = options || {};
    var apps = opts.mode === "apps";
    var alive = opts.alive || null;
    var tree = !!opts.tree && !apps;
    var cap = opts.cap > 0 ? opts.cap : PLACEHOLDER_CAP;
    var prev = prevRows || [], next = nextRows || [];
    var i;
    if (prev.length === 0)
        return {rows: next.slice(), placeholders: 0, waiting: 0};
    var nextBy = {}, prevBy = {};
    for (i = 0; i < next.length; i++)
        nextBy[next[i].rkey] = next[i];
    for (i = 0; i < prev.length; i++)
        prevBy[prev[i].rkey] = true;
    // Which groups had their members on screen already.
    var groupHadMembers = {};
    for (i = 0; i < prev.length; i++)
        if (prev[i].kind === "member")
            groupHadMembers[prev[i].gkey] = true;

    var main = [], tail = [];
    var inTail = false;
    for (i = 0; i < prev.length; i++) {
        var old = prev[i];
        if (old.rkey === JUST_STARTED_KEY) {
            inTail = true;
            continue;
        }
        var target = inTail ? tail : main;
        var current = nextBy[old.rkey];
        if (current) {
            // The tree's structure is held with its order: a process that moved to another parent
            // keeps the level it is shown at until the hold ends.
            if (tree && current.indent !== old.indent) {
                var level = {};
                for (var lk in current)
                    level[lk] = current[lk];
                level.indent = old.indent;
                current = level;
            }
            target.push(current);
        } else if (old.kind === "header") {
            var stale = headerRow(old.section, 0, old.collapsed);
            stale.stale = true;
            target.push(stale);
        } else if (!old.gone && alive && (alive[old.rkey] || (old.kind === "member" && alive["p:" + old.pid + ":" + old.startT]))) {
            // Still running, only out of the view: it stays as it was.
            target.push(old);
        } else if (old.kind === "member") {
            var parent = nextBy["g:" + old.gkey];
            // With the sampler's keys (`alive`) a member that is not in them really exited: it stays as a
            // "Closed" placeholder even when its group folded (count fell to 1). Without them a folded
            // group's member is taken to have merely folded away.
            if (!parent || parent.expanded || alive)
                target.push(old.gone ? old : goneRow(old));
        } else {
            target.push(old.gone ? old : goneRow(old));
        }
    }

    var started = [];
    var waiting = 0;
    for (i = 0; i < next.length; i++) {
        var row = next[i];
        if (prevBy[row.rkey] || row.kind === "header")
            continue;
        if (row.kind === "member") {
            if (!apps || groupHadMembers[row.gkey])
                continue;
            // The first members of a group that was just opened: right below it.
            var where = main, at = indexOfKey(main, "g:" + row.gkey);
            if (at < 0) {
                where = tail;
                at = indexOfKey(tail, "g:" + row.gkey);
            }
            if (at < 0)
                continue;
            var end = at + 1;
            while (end < where.length && where[end].kind === "member" && where[end].gkey === row.gkey)
                end++;
            where.splice(end, 0, row);
        } else if (apps) {
            started.push(row);
        } else if (tree) {
            waiting++;
        } else {
            main.push(row);
        }
    }

    var rows = main;
    waiting += started.length;
    if (apps && (tail.length > 0 || started.length > 0)) {
        var shown = 0;
        var all = tail.concat(started);
        for (i = 0; i < all.length; i++)
            if (!all[i].gone)
                shown++;
        var head = headerRow("started", shown, false);
        head.rkey = JUST_STARTED_KEY;
        head.title = "Just started";
        rows = rows.concat([head], all);
    }

    // The cap: farthest from the anchor first.
    var spots = [];
    for (i = 0; i < rows.length; i++)
        if (rows[i].gone)
            spots.push(i);
    var placeholders = spots.length;
    if (placeholders > cap) {
        var anchor = opts.anchorIndex >= 0 ? opts.anchorIndex : 0;
        spots.sort(function (a, b) { return Math.abs(b - anchor) - Math.abs(a - anchor) || b - a; });
        var drop = {};
        for (i = 0; i < placeholders - cap; i++)
            drop[spots[i]] = true;
        rows = rows.filter(function (r, index) { return !drop[index]; });
        placeholders = cap;
    }
    // A stale header with nothing under it goes.
    var kept = [];
    for (i = 0; i < rows.length; i++) {
        if (rows[i].stale) {
            var j = i + 1;
            if (!(j < rows.length && rows[j].kind !== "header"))
                continue;
            var plain = {};
            for (var f in rows[i])
                if (f !== "stale") plain[f] = rows[i][f];
            kept.push(plain);
            continue;
        }
        kept.push(rows[i]);
    }
    if (tree)
        kept = levelTree(kept);
    return {rows: kept, placeholders: placeholders, waiting: waiting};
}

// A held tree never shows a row more than one level below the row above it (a placeholder dropped by
// the cap could leave a child without its parent): such a row moves up to the level under that row.
function levelTree(rows) {
    var out = [], above = -1;
    for (var i = 0; i < rows.length; i++) {
        var row = rows[i];
        var level = row.kind === "proc" ? Math.min(row.indent, above + 1) : row.indent;
        if (level !== row.indent) {
            var moved = {};
            for (var k in row)
                moved[k] = row[k];
            moved.indent = level;
            row = moved;
        }
        out.push(row);
        if (row.kind === "proc")
            above = row.indent;
    }
    return out;
}

// The keys the sampler still reports in an Apps tick: every group ("g:key"), and every member process it
// sent as its process key ("p:pid:start", whatever group it is in now: a member row's own key names its
// group, which may have changed).
function aliveAppKeys(groups) {
    var alive = {};
    for (var i = 0; i < (groups || []).length; i++) {
        var g = groups[i];
        alive["g:" + g.key] = true;
        var members = g.members || [];
        for (var m = 0; m < members.length; m++)
            alive["p:" + members[m].pid + ":" + members[m].start] = true;
    }
    return alive;
}

// The same for a Processes tick: every process, whatever the filters.
function aliveProcessKeys(procs) {
    var alive = {};
    for (var i = 0; i < (procs || []).length; i++)
        alive[procKey(procs[i])] = true;
    return alive;
}

// Key to position, for held ordering.
function rankMap(rows) {
    var rank = {};
    for (var i = 0; i < rows.length; i++)
        if (rows[i].kind !== "header")
            rank[rows[i].rkey] = i;
    return rank;
}

// ---- Keyed diff for a ListModel

function changedFields(oldRow, newRow) {
    var changed = null;
    for (var key in newRow) {
        if (oldRow[key] !== newRow[key]) {
            if (!changed) changed = {};
            changed[key] = newRow[key];
        }
    }
    return changed;
}

// Operations that turn `oldRows` into `newRows` when applied in order. Both lists carry unique
// `rkey`s. Ops: {op: "remove", index}, {op: "move", from, to}, {op: "insert", index, row},
// {op: "set", index, fields} (only the fields that changed).
function diffOps(oldRows, newRows) {
    var ops = [];
    var want = {};
    var i;
    for (i = 0; i < newRows.length; i++)
        want[newRows[i].rkey] = true;
    var work = [];
    for (i = oldRows.length - 1; i >= 0; i--)
        if (!want[oldRows[i].rkey])
            ops.push({op: "remove", index: i});
    for (i = 0; i < oldRows.length; i++)
        if (want[oldRows[i].rkey])
            work.push(oldRows[i]);
    for (i = 0; i < newRows.length; i++) {
        var target = newRows[i];
        if (i < work.length && work[i].rkey === target.rkey) {
            // already in place
        } else {
            var from = -1;
            for (var j = i + 1; j < work.length; j++)
                if (work[j].rkey === target.rkey) { from = j; break; }
            if (from >= 0) {
                ops.push({op: "move", from: from, to: i});
                work.splice(i, 0, work.splice(from, 1)[0]);
            } else {
                ops.push({op: "insert", index: i, row: target});
                work.splice(i, 0, target);
                continue;
            }
        }
        var fields = changedFields(work[i], target);
        if (fields) {
            ops.push({op: "set", index: i, fields: fields});
            work[i] = target;
        }
    }
    return ops;
}

// Applies ops to a plain array (the same operations a ListModel gets). Used by the tests and
// to keep the app's own mirror of the model.
function applyOps(list, ops) {
    for (var i = 0; i < ops.length; i++) {
        var o = ops[i];
        if (o.op === "remove") list.splice(o.index, 1);
        else if (o.op === "insert") list.splice(o.index, 0, o.row);
        else if (o.op === "move") list.splice(o.to, 0, list.splice(o.from, 1)[0]);
        else if (o.op === "set") {
            var merged = {};
            var old = list[o.index];
            for (var k in old) merged[k] = old[k];
            for (var f in o.fields) merged[f] = o.fields[f];
            list[o.index] = merged;
        }
    }
    return list;
}

// ---- Cursor helpers

function indexOfKey(rows, key) {
    for (var i = 0; i < rows.length; i++)
        if (rows[i].rkey === key) return i;
    return -1;
}

// The cursor stops on every row except a plain section header. A collapsible header (System) is a
// stop, so the keyboard can open it.
// A placeholder (a row that closed under a held list) is not a stop.
function selectable(row) { return !row.gone && (row.kind !== "header" || row.collapsible); }

// The next selectable row from `from` by `step` (+1 / -1), or -1.
function stepIndex(rows, from, step) {
    var i = from + step;
    while (i >= 0 && i < rows.length) {
        if (selectable(rows[i])) return i;
        i += step;
    }
    return -1;
}

function firstSelectable(rows) { return stepIndex(rows, -1, 1); }
function lastSelectable(rows) { return stepIndex(rows, rows.length, -1); }

// Where the cursor goes after a keypress. `page` is how many rows PageUp/PageDown move.
function moveCursor(rows, currentKey, move, page) {
    if (rows.length === 0) return "";
    var cur = indexOfKey(rows, currentKey);
    var next = cur;
    if (move === "home") next = firstSelectable(rows);
    else if (move === "end") next = lastSelectable(rows);
    else if (cur < 0) next = move === "up" || move === "pageup" ? lastSelectable(rows) : firstSelectable(rows);
    else {
        var steps = move === "pageup" || move === "pagedown" ? Math.max(1, page || 1) : 1;
        var step = move === "up" || move === "pageup" ? -1 : 1;
        next = cur;
        for (var i = 0; i < steps; i++) {
            var n = stepIndex(rows, next, step);
            if (n < 0) break;
            next = n;
        }
    }
    return next >= 0 ? rows[next].rkey : currentKey;
}

// When the cursor's row has gone, the nearest selectable row at the old position.
function settleCursor(rows, currentKey, oldIndex) {
    if (currentKey && indexOfKey(rows, currentKey) >= 0) return currentKey;
    if (rows.length === 0) return "";
    var at = Math.max(0, Math.min(oldIndex, rows.length - 1));
    if (selectable(rows[at])) return rows[at].rkey;
    var down = stepIndex(rows, at, 1);
    if (down >= 0) return rows[down].rkey;
    var up = stepIndex(rows, at, -1);
    return up >= 0 ? rows[up].rkey : "";
}

// Did the cursor's row go because it was ended? `gone`: its key is no longer in the rows; `endedNow`:
// the end flow says it was ended (being ended, or a moment ago); `row`: the row the cursor was on. A
// "Closed" placeholder counts too: it stays on screen longer than the flow remembers an end, so a
// cursor on one that is released clears, and the neighbour that takes its place is never asked next.
function cursorLeft(gone, endedNow, row) {
    return !!gone && (!!endedNow || (!!row && row.gone === true));
}

// The first row a search matched: a context row (an ancestor kept only for its match) is not one.
function firstMatch(rows) {
    for (var i = stepIndex(rows, -1, 1); i >= 0 && i < rows.length; i = stepIndex(rows, i, 1))
        if (!rows[i].contextOnly)
            return i;
    return -1;
}

// Where the cursor goes after the rows changed. `opts`: {ended} the cursor's row was ended (no
// neighbour takes its place, so a repeated Delete cannot end the next row unasked), {searching}
// (a search puts the cursor on the first match when it has none), {cursorEnded} the cursor was
// emptied by an ended row (leave it empty).
function settleKey(rows, currentKey, oldIndex, opts) {
    var o = opts || {};
    if (currentKey && indexOfKey(rows, currentKey) >= 0) return currentKey;
    if (currentKey && o.ended) return "";
    if (o.searching && !(currentKey === "" && o.cursorEnded)) {
        var first = firstMatch(rows);
        return first >= 0 ? rows[first].rkey : "";
    }
    return currentKey ? settleCursor(rows, currentKey, oldIndex) : "";
}

// ---- History

function pushSample(hist, name, value, capacity) {
    var list = hist[name];
    if (!list) list = hist[name] = [];
    list.push(isFinite(value) ? value : 0);
    var cap = capacity || HISTORY_CAPACITY;
    // Trimmed in chunks (every 300 pushes once full), not on every push: a splice of a 3600-sample
    // head costs about 2 ms a tick. Readers go through tail() and windowOf(), which take a count, so
    // the list may hold up to cap + 299 samples between trims.
    if (list.length >= cap + HISTORY_SLACK) list.splice(0, list.length - cap);
}

function pct(part, total) { return total > 0 ? Math.max(0, Math.min(100, part * 100 / total)) : 0; }

// Appends one tick's numbers to the ring buffers (300 samples per series).
function recordHistory(hist, tick, hello, capacity) {
    var sys = tick && tick.sys;
    if (!sys) return hist;
    var cap = capacity || HISTORY_CAPACITY;
    var memTotal = hello && hello.mem_total > 0 ? hello.mem_total : 0;
    if (typeof sys.cpu === "number") pushSample(hist, "cpu", sys.cpu, cap);
    var i;
    if (sys.cores)
        for (i = 0; i < sys.cores.length; i++) pushSample(hist, "core:" + i, sys.cores[i], cap);
    if (sys.mem && memTotal) pushSample(hist, "mem", pct(sys.mem.used, memTotal), cap);
    var gpus = sys.gpu || [];
    for (i = 0; i < gpus.length; i++) {
        var g = gpus[i];
        pushSample(hist, "gpu:" + g.id, typeof g.busy === "number" ? g.busy : 0, cap);
    }
    var disks = sys.disk || [];
    var diskTotal = 0;
    for (i = 0; i < disks.length; i++) {
        var d = disks[i];
        pushSample(hist, "disk:" + d.id + ":r", d.read || 0, cap);
        pushSample(hist, "disk:" + d.id + ":w", d.write || 0, cap);
        diskTotal += (d.read || 0) + (d.write || 0);
    }
    pushSample(hist, "disk", diskTotal, cap);
    var nets = sys.net || [];
    var netTotal = 0;
    for (i = 0; i < nets.length; i++) {
        var n = nets[i];
        pushSample(hist, "net:" + n.id + ":rx", n.rx || 0, cap);
        pushSample(hist, "net:" + n.id + ":tx", n.tx || 0, cap);
        netTotal += (n.rx || 0) + (n.tx || 0);
    }
    pushSample(hist, "net", netTotal, cap);
    return hist;
}

// The last `count` samples of a series (a copy, so a binding sees a new array).
function tail(hist, name, count) {
    var list = hist && hist[name] ? hist[name] : [];
    return count > 0 && list.length > count ? list.slice(list.length - count) : list.slice();
}

// `values` reduced to `bins` points, for a long window (an hour is 3600 samples; a graph needs a few
// hundred). Each bin covers a contiguous run of samples: mode "max" keeps the highest (spikes of cpu,
// gpu, disk and network must not vanish), "mean" averages (memory). A list already short enough comes
// back as a copy; the order is kept; a non-finite sample counts as 0.
function downsample(values, bins, mode) {
    var list = values || [];
    var n = list.length;
    var count = Math.floor(Number(bins));
    if (!(count > 0))
        return [];
    var i;
    if (n <= count) {
        var same = [];
        for (i = 0; i < n; i++)
            same.push(isFinite(list[i]) ? Number(list[i]) : 0);
        return same;
    }
    var out = [];
    for (var b = 0; b < count; b++) {
        var from = Math.floor(b * n / count);
        var to = Math.max(from + 1, Math.floor((b + 1) * n / count));
        var best = -Infinity, sum = 0;
        for (i = from; i < to; i++) {
            var v = isFinite(list[i]) ? Number(list[i]) : 0;
            if (v > best) best = v;
            sum += v;
        }
        out.push(mode === "mean" ? sum / (to - from) : best);
    }
    return out;
}

// The window a graph draws: the last `seconds` samples of a series reduced to `bins` points.
function windowOf(hist, name, seconds, bins, mode) {
    return downsample(tail(hist, name, seconds), bins, mode);
}

// ---- Resource summaries (the sidebar's subtitles) and facts

function findById(list, id) {
    for (var i = 0; i < (list || []).length; i++)
        if (list[i].id === id) return list[i];
    return null;
}

// "9.6 of 64 GB": the used amount drops its unit when it is the total's.
function sizeOf(used, total, fmt) {
    var u = fmt.bytes(used), t = fmt.bytes(total);
    if (!u || !t) return u || "";
    var ua = u.split(" "), ta = t.split(" ");
    return (ua[1] === ta[1] ? ua[0] : u) + " of " + t;
}

function vendorName(info) {
    if (!info || !info.name) return "";
    var first = String(info.name).split(" ")[0];
    return first;
}

function gpuBusy(g) {
    return g && g.state !== "asleep" && g.state !== "unavailable" && typeof g.busy === "number" ? g.busy : -1;
}

// The GPU the sidebar shows: the busiest awake one, else the first listed.
function busiestGpu(sys, hello) {
    var list = (sys && sys.gpu) || [];
    var best = null, bestBusy = -2;
    for (var i = 0; i < list.length; i++) {
        var b = gpuBusy(list[i]);
        if (b > bestBusy) { best = list[i]; bestBusy = b; }
    }
    return best;
}

function gpuSubtitle(sys, hello, fmt) {
    var list = (sys && sys.gpu) || [];
    if (list.length === 0) return "";
    var best = busiestGpu(sys, hello);
    if (!best || gpuBusy(best) < 0) return "Asleep";
    var text = fmt.percent(best.busy);
    if (list.length < 2) return text;
    var name = vendorName(findById(hello && hello.gpus, best.id));
    return name ? name + " " + text : text;
}

function ioSubtitle(total, fmt) {
    return total >= 1024 ? fmt.rate(total) : "Idle";
}

function sumRates(list, a, b) {
    var total = 0;
    for (var i = 0; i < (list || []).length; i++)
        total += (list[i][a] || 0) + (list[i][b] || 0);
    return total;
}

// The five sidebar entries: id, title, icon, subtitle and which history series feeds the sparkline.
// Disk and network carry `floor` (1 MB/s): a sparkline never stretches idle noise past it.
function resourceEntries(sys, hello, fmt) {
    var cpu = sys && typeof sys.cpu === "number" ? fmt.percent(sys.cpu) : "";
    var freq = sys && sys.freq_mhz ? fmt.frequency(sys.freq_mhz) : "";
    var gpu = busiestGpu(sys, hello);
    var mem = sys && sys.mem && hello && hello.mem_total ? sizeOf(sys.mem.used, hello.mem_total, fmt) : "";
    var online = false;
    ((sys && sys.net) || []).forEach(function (n) { if (n.up) online = true; });
    var netText = !sys ? "" : online ? ioSubtitle(sumRates(sys.net, "rx", "tx"), fmt) : "Offline";
    return [
        {id: "cpu", page: "perf:cpu", title: "CPU", icon: "cpu",
         subtitle: freq ? cpu + " · " + freq : cpu, series: "cpu", max: 100},
        {id: "memory", page: "perf:memory", title: "Memory", icon: "memory-stick",
         subtitle: mem, series: "mem", max: 100},
        {id: "gpu", page: "perf:gpu", title: "GPU", icon: "gpu",
         subtitle: gpuSubtitle(sys, hello, fmt), series: gpu ? "gpu:" + gpu.id : "", max: 100},
        {id: "disk", page: "perf:disk", title: "Disk", icon: "hard-drive",
         subtitle: sys ? ioSubtitle(sumRates(sys.disk, "read", "write"), fmt) : "", series: "disk", max: 0,
         floor: 1048576},
        {id: "network", page: "perf:network", title: "Network", icon: "network",
         subtitle: netText, series: "net", max: 0, floor: 1048576}
    ];
}

// Pressure from PSI avg10: Calm under 5, Busy under 20, else Strained. Routine load is neutral;
// only Strained asks for attention. `word` is the same text as `text`.
function pressureWord(avg) {
    var v = Number(avg);
    if (!isFinite(v) || v < 5) return {text: "Calm", word: "Calm", tone: "neutral", icon: ""};
    if (v < 20) return {text: "Busy", word: "Busy", tone: "neutral", icon: ""};
    return {text: "Strained", word: "Strained", tone: "warning", icon: "triangle-alert"};
}

// A fact: label, text, and optionally a tone and icon (a badge) or `elide: "middle"` (a path or a
// name that keeps both its ends when it is too long; FactsGrid shows the whole value in a tooltip).
function fact(label, text, extra) {
    var f = {label: label, text: text, tone: "", icon: "", elide: ""};
    if (extra) { f.tone = extra.tone || ""; f.icon = extra.icon || ""; f.elide = extra.elide || ""; }
    return f;
}

function addFact(list, label, text, extra) {
    if (text !== undefined && text !== null && text !== "")
        list.push(fact(label, String(text), extra));
}

function loadText(load) {
    if (!load || load.length < 3) return "";
    return load.slice(0, 3).map(function (v) { return (Number(v) || 0).toFixed(2); }).join(" · ");
}

function cpuFacts(sys, hello, fmt) {
    var out = [];
    if (!sys) return out;
    if (sys.freq_mhz) addFact(out, "Speed", fmt.frequency(sys.freq_mhz));
    if (sys.procs > 0) addFact(out, "Processes", String(sys.procs));
    if (sys.threads > 0) addFact(out, "Threads", String(sys.threads));
    if (typeof sys.uptime === "number") addFact(out, "Up time", fmt.duration(sys.uptime));
    addFact(out, "Load average", loadText(sys.load));
    if (typeof sys.temp_c === "number") addFact(out, "Temperature", Math.round(sys.temp_c) + " °C");
    if (sys.psi && typeof sys.psi.cpu === "number") {
        var p = pressureWord(sys.psi.cpu);
        addFact(out, "Pressure", p.text, {tone: p.tone, icon: p.icon});
    }
    var fans = sys.fans || [];
    for (var f = 0; f < fans.length; f++)
        if (fans[f] && typeof fans[f].rpm === "number" && fans[f].label)
            addFact(out, clean(fans[f].label, 40), Math.round(fans[f].rpm) + " rpm");
    return out;
}

// The five parts of memory, in bar order: Apps (anonymous), Shared, System (used but neither: the
// kernel, drivers), Cache (page cache and buffers without shared memory, floored at 0) and Free.
// They add up to the total (each floored at 0). Returns an array of {id, label, bytes}, null
// without a reading; the array also carries `total` and `parts` (itself).
function memoryParts(sys, hello) {
    var total = hello && hello.mem_total > 0 ? hello.mem_total : 0;
    var m = sys && sys.mem ? sys.mem : null;
    if (!total || !m) return null;
    var used = Math.max(0, m.used || 0);
    var apps = Math.max(0, m.anon || 0);
    var shared = Math.max(0, m.shmem || 0);
    var cache = Math.max(0, (m.cached || 0) + (m.buffers || 0) - shared);
    var system = Math.max(0, used - apps - shared);
    var free = Math.max(0, total - used - cache);
    var parts = [{id: "apps", label: "Apps", bytes: apps}, {id: "shared", label: "Shared", bytes: shared},
                 {id: "system", label: "System", bytes: system}, {id: "cache", label: "Cache", bytes: cache},
                 {id: "free", label: "Free", bytes: free}];
    parts.total = total;
    parts.parts = parts;
    return parts;
}

// "In use" and "Cached" are not here: the display number and the legend say them.
function memoryFacts(sys, hello, fmt) {
    var out = [];
    var m = sys && sys.mem ? sys.mem : null;
    if (!m) return out;
    addFact(out, "Available", fmt.bytes(m.avail));
    if (hello && hello.swap_total > 0)
        addFact(out, "Swap", sizeOf(m.swap_used || 0, hello.swap_total, fmt));
    if (sys.psi && typeof sys.psi.mem === "number") {
        var p = pressureWord(sys.psi.mem);
        addFact(out, "Pressure", p.text, {tone: p.tone, icon: p.icon});
    }
    return out;
}

function gpuFacts(g, info, fmt) {
    var out = [];
    if (!g) return out;
    var nvidia = (info && info.kind === "dgpu") || g.mem_total !== undefined || g.state !== undefined;
    if (nvidia) {
        if (g.mem_total > 0) addFact(out, "Memory", sizeOf(g.mem_used || 0, g.mem_total, fmt));
        if (typeof g.temp_c === "number") addFact(out, "Temperature", Math.round(g.temp_c) + " °C");
        if (typeof g.power_w === "number") addFact(out, "Power", g.power_w.toFixed(g.power_w < 10 ? 1 : 0) + " W");
        if (g.state) addFact(out, "State", g.state.charAt(0).toUpperCase() + g.state.slice(1));
    }
    if (g.freq_mhz) addFact(out, "Frequency", fmt.frequency(g.freq_mhz));
    return out;
}

// Trailing capacity in a drive's model name ("WD_BLACK SN850X HS 2000GB"): the size has its own line.
function diskTitle(info) {
    if (!info) return "";
    var model = clean(info.model || "", 120).replace(/\s+\d+(\.\d+)?\s?[KMGT]B$/i, "").replace(/\s+/g, " ").trim();
    return model || clean(info.id || "", 40);
}

// Decimal, like the drive's label: "2 TB", "512 GB".
function diskSize(bytes) {
    if (!(bytes > 0)) return "";
    if (bytes >= 1e12) return (Math.round(bytes / 1e11) / 10) + " TB";
    return Math.round(bytes / 1e9) + " GB";
}

// "nvme0n1 \u00b7 2 TB"
function diskSubtitle(info) {
    if (!info) return "";
    var id = clean(info.id || "", 40);
    var size = diskSize(info.size);
    return id && size ? id + " \u00b7 " + size : id || size;
}

// Active time, Pressure (psi.io: pass `sys.psi`, or the avg10 number, as `psi`) and Temperature.
// Read and Write are the graph's two values; the model and capacity are the card's title.
function diskFacts(d, info, fmt, psi) {
    var out = [];
    if (!d) return out;
    if (typeof d.busy === "number") addFact(out, "Active time", fmt.percent(d.busy));
    var io = psi && typeof psi === "object" ? psi.io : psi;
    if (typeof io === "number") {
        var p = pressureWord(io);
        addFact(out, "Pressure", p.text, {tone: p.tone, icon: p.icon});
    }
    if (typeof d.temp_c === "number") addFact(out, "Temperature", Math.round(d.temp_c) + " \u00b0C");
    return out;
}

function linkSpeed(mbps) {
    if (!(mbps > 0)) return "";
    return mbps >= 1000 ? (Math.round(mbps / 100) / 10) + " Gbps" : Math.round(mbps) + " Mbps";
}

function netKindName(kind) {
    return kind === "wifi" ? "Wi-Fi" : kind === "ethernet" ? "Ethernet" : kind ? kind.charAt(0).toUpperCase() + kind.slice(1) : "";
}

function netFacts(n, info, fmt) {
    var out = [];
    if (!n) return out;
    addFact(out, "Link speed", linkSpeed(n.speed_mbps));
    addFact(out, "Type", netKindName(info && info.kind));
    return out;
}

// ---- Page captions

// "40 running"; while searching "3 of 40 running", or "No matches". `total` is the unfiltered count.
function appsCaption(shown, total, searching) {
    if (searching && shown === 0) return "No matches";
    return total > shown ? shown + " of " + total + " running" : shown + " running";
}

// "7 processes", "1 process"; "3 of 410 processes" when something is filtered out (the Mine filter,
// a search), "No matches" for a search with no result.
function processesCaption(shown, total, searching) {
    if (searching && shown === 0) return "No matches";
    var noun = (total > shown ? total : shown) === 1 ? " process" : " processes";
    return total > shown ? shown + " of " + total + noun : shown + noun;
}

// "13th Gen Intel(R) Core(TM) i7-13620H" to "Intel Core i7-13620H".
function cleanCpuModel(text) {
    return clean(text || "", 120).replace(/\((R|TM)\)/gi, "").replace(/\b\d+(st|nd|rd|th) Gen\b/i, "")
                                 .replace(/\s+CPU\b.*$/i, "").replace(/\s+/g, " ").trim();
}

// Whether a value is a list: a JS array or, under Qt 6.12, the list type a property var hands back.
function isList(value) {
    return Array.isArray(value) || (!!value && typeof value === "object" && typeof value.length === "number");
}

// A list as a real array: Qt 6.12 hands QML's JS a list type (a sequence wrapper, or a value that went through a
// property) that has a length and indexes but no Array.prototype methods such as map and filter.
function listOf(value) {
    if (Array.isArray(value)) return value;
    if (value && typeof value === "object" && typeof value.length === "number") {
        var out = [];
        for (var i = 0; i < value.length; i++) out.push(value[i]);
        return out;
    }
    return [];
}

// hello with what a tick refined: a GPU's real name (the sampler sends `name` on a sys.gpu entry once,
// when NVML first gives it) and the network accounting mode (`netacct`, which changes when the helper
// is installed or stops). Returns the same object when nothing changed.
function refineHello(hello, sys) {
    if (!hello || !sys) return hello;
    var gpus = listOf(hello.gpus);
    var names = listOf(sys.gpu).filter(function (g) { return g && typeof g.name === "string" && g.name; });
    var changed = false;
    var next = gpus.map(function (g) {
        for (var i = 0; i < names.length; i++) {
            if (names[i].id === g.id && clean(names[i].name, 96) !== g.name) {
                changed = true;
                return Object.assign({}, g, {name: clean(names[i].name, 96)});
            }
        }
        return g;
    });
    var mode = typeof sys.netacct === "string" && sys.netacct ? sys.netacct : "";
    if (!changed && (!mode || mode === hello.netacct)) return hello;
    var out = Object.assign({}, hello);
    if (changed) out.gpus = next;
    if (mode) out.netacct = mode;
    return out;
}

// The caption under a Performance page's title.
function pageCaption(page, hello, fmt) {
    if (!hello) return "";
    if (page === "perf:cpu") return cleanCpuModel(hello.cpu_model);
    if (page === "perf:memory") return hello.mem_total ? fmt.bytes(hello.mem_total) + " installed" : "";
    if (page === "perf:gpu") {
        var gpus = hello.gpus || [];
        return gpus.length === 1 ? clean(gpus[0].name || "", 80) : gpus.length > 1 ? gpus.length + " graphics processors" : "";
    }
    if (page === "perf:disk") {
        var n = (hello.disks || []).length;
        return n > 0 ? plural(n, "disk", "disks") : "";
    }
    return clean(hello.hostname || "", 80);
}

// ---- Actions

function pidList(row) {
    return row.pids ? row.pids.split(",") : (row.pid ? [String(row.pid)] : []);
}

var TREE_END_NOTE = "Only this process is asked to close; the ones it started are not.";

// opts: {tree} (Processes as a tree: ending a row that has others under it ends that process only,
// and the menu says so).
function menuState(row, opts) {
    var none = {valid: false, canEnd: false, canForce: false, canPause: false, paused: false, restart: false,
                copyIds: false, copyIdsLabel: "Copy process ID", copyCmd: false, reason: "", details: false, note: ""};
    // A placeholder (the row closed while the list was held) has no menu.
    if (!row || row.kind === "header" || row.gone) return none;
    var group = row.kind === "group";
    var paused = group ? row.statusKind === "paused" : row.pstate === "T";
    var ids = pidList(row);
    // A row that is being ended takes no second request (it is not stuck: a stuck one is not "ending").
    var act = row.canEnd && !row.ending;
    var tree = !!(opts && opts.tree) && row.kind === "proc";
    return {
        valid: true, canEnd: act, canForce: act, canPause: act, paused: paused,
        restart: group && row.canRestart,
        copyIds: ids.length > 0, copyIdsLabel: ids.length > 1 ? "Copy process IDs" : "Copy process ID",
        copyCmd: !group && row.cmd.length > 0,
        reason: row.canEnd ? "" : row.reason,
        details: true,
        note: tree && row.canEnd && row.expandable ? TREE_END_NOTE : ""
    };
}

// An agent's root row (the dialog asks before it stops).
function isAgent(row) { return !!(row && row.agentLabel); }

function projectOf(row) { return (row.sub || "").split(" \u00b7 ")[0]; }

// "Claude Code in goose-desktop" for an agent group; kept for callers of the old name.
function agentLabel(row) {
    if (row.agentLabel) return row.agentLabel;
    return agentName(row.title, row.sub);
}

function plural(n, one, many) { return n + " " + (n === 1 ? one : many); }

// The GoOSe agent itself: its group (or its service group) and its root process. Its other
// processes are children (see isGooseChild).
function isGooseAgent(row) {
    if (row.kind === "group")
        return agentKind(row.gkey) === "goose" || row.unit === "goose-agent.service";
    return /^GoOSe agent\b/.test(row.agentLabel || "");
}

// A process inside the GoOSe agent that is not its root: ending it can leave the agent half-working.
function isGooseChild(row) {
    if (row.kind === "group" || isGooseAgent(row)) return false;
    return agentKind(row.gkey) === "goose" || row.unit === "goose-agent.service";
}

// Every Background group asks before it ends.
function isBackgroundGroup(row) {
    return row.kind === "group" && row.section === "background";
}

// "It's running Claude Code (working) and Kimi. They stop too."
function hostsSentence(row) {
    if (!row.hostsText) return "";
    var several = / and |, /.test(row.hostsText);
    return "It's running " + row.hostsText + ". " + (several ? "They stop too." : "It stops too.");
}

var GOOSE_CHILD_TEXT = "It's part of the GoOSe agent, which may stop working.";

function backgroundText(row) {
    if (row.canRestart)
        return "It stops until you restart it or log in. To restart it instead, use Restart service.";
    return "It runs in the background and won't start again until you log in.";
}

// What a request to end a row needs: a confirmation dialog (or none), and the signal.
// `force` is Force quit. Returns {sig, dialog: null | {title, text, acceptText, tone, iconName?}}.
function endPlan(row, force) {
    var name = displayName(row);
    var hosts = hostsSentence(row);
    if (force) {
        var count = Math.max(1, row.count || 1);
        var text = count === 1 ? name + " closes right away. Unsaved work in it is lost."
                               : "This closes " + count + " processes right away. Unsaved work in them is lost.";
        if (row.agentWorking || (isAgent(row) && row.statusKind === "working"))
            text = "It's working right now. " + text;
        if (isGooseChild(row)) text += " " + GOOSE_CHILD_TEXT;
        if (hosts) text += " " + hosts;
        return {sig: "KILL", dialog: {title: "Force quit " + name + "?", text: text,
                                      acceptText: "Force quit", tone: "destructive"}};
    }
    if (isGooseAgent(row)) {
        return {sig: "TERM", dialog: {
            title: "Stop the GoOSe agent?",
            text: "GoOSe stops answering (Super+A, notifications and scheduled work) until you restart it or log in again."
                  + " To fix a stuck agent, use Restart service instead.",
            acceptText: "Stop", tone: "destructive"}};
    }
    if (isAgent(row)) {
        return {sig: "TERM", dialog: {
            title: "Stop " + row.agentLabel + "?",
            text: row.agentWorking || row.statusKind === "working"
                  ? "It's working right now. Stopping it may leave changes half-made."
                  : "The session ends. You can resume it later.",
            acceptText: "Stop", tone: "destructive"}};
    }
    var base = "";
    if (isGooseChild(row)) base = GOOSE_CHILD_TEXT;
    else if (isBackgroundGroup(row)) base = backgroundText(row);
    if (base || hosts) {
        return {sig: "TERM", dialog: {
            title: "End " + name + "?",
            text: base && hosts ? base + " " + hosts : base || hosts,
            acceptText: "End task", tone: "destructive", iconName: "circle-x"}};
    }
    return {sig: "TERM", dialog: null};
}

function restartPlan(row) {
    if (row.unit === "goose-agent.service")
        return {dialog: {title: "Restart GoOSe agent?", text: "Running agent work stops.",
                         acceptText: "Restart", tone: "primary"}};
    return {dialog: null};
}

// The sampler command for a row and a signal.
function signalCommand(row, sig, id) {
    if (row.kind === "group")
        return {op: "group_signal", id: id, key: row.gkey, sig: sig};
    return {op: "signal", id: id, targets: [{pid: row.pid, start: row.startT}], sig: sig};
}

function restartCommand(row, id) {
    return {op: "restart_unit", id: id, unit: row.unit};
}

// What a pending end tracks, to tell later whether it is gone.
// A group keeps the pids and start times of its top processes (when the sampler said), so a
// Processes or Performance tick can still tell whether it is gone.
function targetOf(row) {
    if (row.kind !== "group")
        return {kind: "proc", pid: row.pid, start: row.startT, gkey: row.gkey};
    var target = {kind: "group", key: row.gkey};
    var roots = [];
    (row.roots ? row.roots.split(",") : []).forEach(function (r) {
        var at = r.split(":");
        if (at.length === 2 && isFinite(Number(at[0])) && isFinite(Number(at[1])))
            roots.push([Number(at[0]), Number(at[1])]);
    });
    if (roots.length > 0)
        target.roots = roots;
    return target;
}

function pendingKey(row) {
    return row.kind === "group" ? "g:" + row.gkey : "p:" + row.pid + ":" + row.startT;
}

// Is the target still there in this tick? true / false, or null when the tick can't tell.
function aliveIn(tick, target) {
    if (!tick) return null;
    var i;
    if (target.kind === "group") {
        if (tick.groups) {
            for (i = 0; i < tick.groups.length; i++)
                if (tick.groups[i].key === target.key) return true;
            return false;
        }
        // No groups in this tick: its top processes tell, when it has the process list.
        if (tick.procs && target.roots && target.roots.length > 0) {
            for (i = 0; i < tick.procs.length; i++)
                for (var r = 0; r < target.roots.length; r++)
                    if (tick.procs[i].pid === target.roots[r][0] && tick.procs[i].start === target.roots[r][1]) return true;
            return false;
        }
        return null;
    }
    if (tick.procs) {
        for (i = 0; i < tick.procs.length; i++)
            if (tick.procs[i].pid === target.pid && tick.procs[i].start === target.start) return true;
        return false;
    }
    if (tick.groups) {
        for (i = 0; i < tick.groups.length; i++) {
            var g = tick.groups[i];
            if (g.members) {
                for (var j = 0; j < g.members.length; j++)
                    if (g.members[j].pid === target.pid && g.members[j].start === target.start) return true;
            }
        }
        // Not among any shown members: gone only when its group is in view with its members.
        for (i = 0; i < tick.groups.length; i++)
            if (tick.groups[i].key === target.gkey)
                return tick.groups[i].members ? false : null;
        return target.gkey ? false : null;
    }
    return null;
}

// A sampler error word to words for a person; `kind` is the request's (end, force, pause, resume,
// restart). Never the raw word.
function errorReason(error, kind) {
    var e = String(error || "").toLowerCase();
    if (e === "protected") return "It's protected";
    if (e === "gone") return kind === "restart" ? "It isn't running" : "It already closed";
    if (e === "not_yours" || e === "not yours" || e === "uid" || e === "owner" || e === "denied" || e === "permission")
        return "Another user owns it";
    if (e === "failed") return kind === "restart" ? "It didn't restart" : "The system refused";
    return "Something went wrong";
}

function displayName(row) { return row.agentLabel ? row.agentLabel : row.title; }

// The toast for a request that cannot start: "Can't end Foot: required by your session".
function blockedText(row, verb) {
    var name = displayName(row);
    var reason = row.reason || "";
    if (reason === OWN_REASON)
        return "Can't " + verb + " " + name + ". Close it with Ctrl+W.";
    return reason ? "Can't " + verb + " " + name + ": " + reason.charAt(0).toLowerCase() + reason.slice(1)
                  : "Can't " + verb + " " + name;
}

// ---- Keys

// What a key means at the window level, with no side effects. ctx: {isList, isPerf, inSearch, page,
// tree (Processes as a tree), hasCurrent (the cursor is on a row)}. Returns {action, ...}:
// none (not used) | scroll | menu | details | cursor {dir, leaveSearch} | arrow {dir} | expandAll |
// toggle | consume | force | end | search | type {text}. TaskManager.handleKey keeps the Ctrl-freeze
// bookkeeping and does what the action says.
//   Alt+Enter opens the details (a bare i is a letter of the search, as every other).
//   * and Shift+Right open the whole subtree of a tree row.
function keyAction(ctx, key, modifiers, text) {
    var chord = Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier;
    var enter = key === Qt.Key_Return || key === Qt.Key_Enter;
    var typed = text === undefined || text === null ? "" : String(text);
    if (ctx.isPerf && !(modifiers & (chord | Qt.ShiftModifier)))
        return {action: "scroll", key: key};
    if (!ctx.isList)
        return {action: "none"};
    if (key === Qt.Key_Menu || (key === Qt.Key_F10 && (modifiers & Qt.ShiftModifier)))
        return {action: "menu"};
    if (enter && (modifiers & Qt.AltModifier) && !(modifiers & (Qt.ControlModifier | Qt.MetaModifier)))
        return {action: "details"};
    if (modifiers & chord)
        return {action: "none"};
    var rows = {};
    rows[Qt.Key_Up] = "up";
    rows[Qt.Key_Down] = "down";
    rows[Qt.Key_PageUp] = "pageup";
    rows[Qt.Key_PageDown] = "pagedown";
    if (rows[key])
        return {action: "cursor", dir: rows[key], leaveSearch: !!ctx.inSearch};
    if (ctx.inSearch)
        return {action: "none"};
    var treeList = !!ctx.tree && ctx.page === "processes";
    if (key === Qt.Key_Home) return {action: "cursor", dir: "home"};
    if (key === Qt.Key_End) return {action: "cursor", dir: "end"};
    if (treeList && typed === "*") return {action: "expandAll"};
    if (key === Qt.Key_Right)
        return treeList && (modifiers & Qt.ShiftModifier) ? {action: "expandAll"} : {action: "arrow", dir: 1};
    if (key === Qt.Key_Left) return {action: "arrow", dir: -1};
    if (enter) return {action: ctx.page === "apps" || treeList ? "toggle" : "consume"};
    if (key === Qt.Key_Delete) return {action: (modifiers & Qt.ShiftModifier) ? "force" : "end"};
    if (typed === "/") return {action: "search"};
    if (typed.length === 1 && typed > " ") return {action: "type", text: typed};
    return {action: "none"};
}

// ---- Cell tooltips (Network, GPU, GPU memory)

var TCP_ONLY_TEXT = "TCP only: UDP, QUIC and games aren't counted yet";

// A row's Network tooltip; `tcpOnly` (the helper is not counting everything yet) adds the caveat.
function netTip(row, fmt, tcpOnly) {
    if (!row || (row.netRx < 0 && row.netTx < 0)) return "";
    return "Received " + fmt.rate(Math.max(0, row.netRx)) + ", sent " + fmt.rate(Math.max(0, row.netTx))
           + (tcpOnly ? ". " + TCP_ONLY_TEXT : "");
}

function gpuTip(row, fmt) {
    if (!row || row.gpu < 0) return "";
    var on = row.gpuDev ? row.gpuDev + " " : "";
    return on + fmt.percent(row.gpu);
}

function vramTip(row) {
    if (!row || row.vram < 0) return "";
    return row.gpuDev ? "GPU memory on " + row.gpuDev : "GPU memory";
}

// ---- Details panel

// The request for a row's details, or null for a row with none (a header, a placeholder).
function detailsRequest(row, id) {
    if (!row || row.kind === "header" || row.gone || !row.rkey) return null;
    if (row.kind === "group") return {op: "details", id: id, key: row.gkey};
    return {op: "details", id: id, pid: row.pid, start: row.startT};
}

// "Normal", "Low (19)", "High (-5)": a nice value in words.
function niceText(nice) {
    var n = Number(nice);
    if (!isFinite(n)) return "";
    var v = Math.round(n);
    return v === 0 ? "Normal" : v > 0 ? "Low (" + v + ")" : "High (" + v + ")";
}

// The view command the sampler is sent for a page (apps, processes, startup, services, perf:<sub>).
// It reads `page` and nothing else about it: sendView() runs from onPageChanged, where the page's
// derived properties (isPerf, isList) have not been re-evaluated yet, so a view built from them still
// described the page just left (Apps -> Network sent {page: performance} with no `sub`, and the
// sampler never measured the Top apps).
//   opts: expanded (array), kernel, mine, interval, scope (Services), cols (the table's device columns)
function viewCommand(page, opts) {
    var view = {op: "view", page: "performance", expanded: opts.expanded, kernel: opts.kernel,
                mine: opts.mine, interval: opts.interval};
    if (page === "apps" || page === "processes" || page === "startup" || page === "services")
        view.page = page;
    if (typeof page === "string" && page.indexOf("perf:") === 0)
        view.sub = page.slice(5);
    if (page === "services")
        view.scope = opts.scope;
    if (page === "apps" || page === "processes")
        view.cols = opts.cols;
    return view;
}

// "Render", "Video"... an engine's name for a label.
function engineLabel(name) {
    var n = clean(name || "", 30);
    return n.length > 0 ? n.charAt(0).toUpperCase() + n.slice(1) : "";
}

// Words for a details error: calm, never the raw word. "gone" is the usual one.
function detailsError(error) {
    var e = String(error || "").toLowerCase();
    if (e === "gone") return "This task has closed.";
    return "Details aren't available right now.";
}

// "At least 1.2 GB" when the sampler stopped counting a group's members (pss_partial), else "1.2 GB".
function pssText(d, fmt) {
    return (d.pss_partial ? "At least " : "") + fmt.bytes(d.pss);
}

// A details reply as sections of facts: [{title, facts: [{label, text, tone, icon, elide}]}]. Nothing the
// sampler left out is shown (no dashes). `row` is the row it was asked for (its pid), `nowSec` the
// clock in epoch seconds, `fmt` the formatters (relativeTime from GooseStyle words "Started"). `opts`:
// {tcpOnly} (the network figures count TCP only: the labels say so).
function detailsFacts(d, row, fmt, nowSec, opts) {
    var out = [];
    if (!d || d.ok === false) return out;
    var tcp = !!(opts && opts.tcpOnly) ? " (TCP)" : "";
    var middle = {elide: "middle"};
    var identity = [], resources = [], origin = [];
    var i;
    if (d.kind === "group") {
        if (d.members > 0) addFact(resources, "Processes", String(d.members));
        if (d.windows > 0) addFact(resources, "Windows", String(d.windows));
        if (d.pss >= 0) addFact(resources, "Memory", pssText(d, fmt));
        var top = d.top || [];
        for (i = 0; i < top.length && i < 8; i++) {
            var t = top[i];
            var cpu = typeof t.cpu === "number" ? fmt.percent(t.cpu) : "";
            var mem = typeof t.mem === "number" ? fmt.bytes(t.mem) : "";
            addFact(origin, clean(t.name || "", 60), [cpu, mem].filter(function (x) { return x; }).join(" \u00b7 "));
        }
        var unitText = clean(d.unit || "", 160);
        if (resources.length) out.push({title: "Resources", facts: resources});
        if (origin.length) out.push({title: "Biggest processes", facts: origin});
        if (unitText) out.push({title: "Origin", facts: [fact("Unit", unitText, middle)]});
        return out;
    }
    if (typeof d.started === "number" && d.started > 0 && nowSec > 0) {
        var since = typeof fmt.relativeTime === "function"
            ? fmt.relativeTime(d.started, nowSec * 1000, {ago: true})
            : (fmt.duration(Math.max(0, nowSec - d.started)) || "") + " ago";
        if (since && since !== " ago") addFact(identity, "Started", since);
    }
    if (row && row.pid > 0) addFact(identity, "Process ID", String(row.pid));
    var chain = d.chain || [];
    if (chain.length > 0)
        addFact(identity, "Started by", chain.map(function (c) { return clean(c && c.name || "", 40); })
                                           .filter(function (x) { return x; }).join(" \u203a "), middle);
    addFact(identity, "Program", clean(d.exe || "", 300), middle);
    addFact(identity, "Folder", clean(d.cwd || "", 300), middle);
    if (d.pss >= 0) addFact(resources, "Memory", pssText(d, fmt));
    if (d.swap > 0) addFact(resources, "Swap", fmt.bytes(d.swap));
    if (d.threads > 0) addFact(resources, "Threads", String(d.threads));
    // The limit says something only when the process is getting near it.
    if (d.fds >= 0 && d.fd_limit > 0 && d.fds * 2 >= d.fd_limit) addFact(resources, "Open files", d.fds + " of " + d.fd_limit);
    else if (d.fds >= 0) addFact(resources, "Open files", String(d.fds));
    if (d.io_read >= 0) addFact(resources, "Read from disk", fmt.bytes(d.io_read));
    if (d.io_write >= 0) addFact(resources, "Written to disk", fmt.bytes(d.io_write));
    if (d.net && typeof d.net === "object") {
        if (d.net.rx >= 0) addFact(resources, "Receiving" + tcp, fmt.rate(d.net.rx));
        if (d.net.tx >= 0) addFact(resources, "Sending" + tcp, fmt.rate(d.net.tx));
    }
    if (typeof d.nice === "number") addFact(resources, "Priority", niceText(d.nice));
    addFact(origin, "Unit", clean(d.unit || "", 160), middle);
    // Each graphics processor has a section of its own, titled by its cleaned name (a long name gets the
    // full width of a header, not the 104 px label column): its use and memory, then its engines.
    var devices = d.gpu || [];
    var gpuSections = [];
    for (i = 0; i < devices.length && i < 4; i++) {
        var g = devices[i];
        var util = typeof g.util === "number" ? fmt.percent(g.util) : "";
        var vram = g.vram > 0 ? fmt.bytes(g.vram) : "";
        var gpuFacts = [];
        addFact(gpuFacts, "Usage", [util, vram].filter(function (x) { return x; }).join(" \u00b7 "));
        var engines = g.engines || {};
        var names = Object.keys(engines).sort();
        for (var e = 0; e < names.length && e < 8; e++)
            if (typeof engines[names[e]] === "number")
                addFact(gpuFacts, engineLabel(names[e]), fmt.percent(engines[names[e]]));
        if (gpuFacts.length) gpuSections.push({title: clean(g.dev || "GPU", 60), facts: gpuFacts});
    }
    if (identity.length) out.push({title: "Identity", facts: identity});
    if (resources.length) out.push({title: "Resources", facts: resources});
    for (i = 0; i < gpuSections.length; i++) out.push(gpuSections[i]);
    if (origin.length) out.push({title: "Origin", facts: origin});
    return out;
}

// What a screen reader hears as the cursor lands on a row: "Firefox, Working, CPU 12%, memory 2 GB, collapsed".
function describeRow(row, fmt) {
    if (!row) return "";
    if (row.kind === "header")
        return row.title + (row.collapsible ? ", " + (row.collapsed ? "collapsed" : "expanded") : "");
    var parts = [displayName(row)];
    if (row.statusText) parts.push(row.statusText);
    parts.push("CPU " + fmt.percent(row.cpu));
    parts.push("memory " + fmt.bytes(row.mem));
    if (row.expandable) parts.push(row.expanded ? "expanded" : "collapsed");
    return parts.join(", ");
}
