.pragma library

// The Startup and Services pages' data logic, pure JS (no Qt types), so qmltestrunner can test all
// of it: what a sampler `startup` or `services` message becomes as GooseTableRow-ready rows, the
// status words and badge tones, the "Idle cost" tier, the start and schedule wording, sorting that
// keeps its order, search and filters, the boot-timing chips, and what a toggle sends.
//
// The sampler (startup.py) decides everything that matters (what can be toggled, why a row is locked,
// whether a toggle needs a confirm); this file only words and arranges it. Every message string has
// already been through Model.parseMessage's sanitiser, and the UI draws it as plain text.
//
// A flat row always has every field of blankRow(), with one type per field, because a ListModel
// fixes its roles and their types from the rows it sees (the pages keep the list by a keyed diff).
//
// Display formatting (bytes, percent) is injected as `fmt`, so this file needs no kit import:
// opts.fmt = {bytes, percent}. Times are epoch seconds; opts.now (epoch seconds) is "now". opts.ncpu is
// the machine's logical CPU count: a CPU figure is shown as a share of the whole machine, like every
// other CPU column in the Task Manager.

var SECTIONS = [
    {id: "session", source: "hyprland", title: "Desktop session"},
    {id: "apps", source: "xdg", title: "Apps and helpers"},
    {id: "services", source: "systemd", title: "Background services"},
    {id: "scheduled", source: "timer", title: "Scheduled"}
];

// Services (the user scope) are grouped by name prefix: GoOSe's own, the desktop session's, the rest.
// The System scope is grouped by state instead (SYSTEM_GROUPS), because those names say nothing.
var SERVICE_GROUPS = [
    {id: "goose", title: "GoOSe", prefixes: ["goose-", "xhr1s-"]},
    {id: "session", title: "Desktop session", prefixes: ["wayland-", "graphical-session", "dbus", "pipewire", "wireplumber",
                                                         "xdg-", "gnome-keyring", "p11-kit", "at-spi", "dconf", "hypr"]},
    {id: "other", title: "Other", prefixes: []}
];

var SYSTEM_GROUPS = [
    {id: "sys-failed", title: "Failed"},
    {id: "sys-running", title: "Running"},
    {id: "sys-other", title: "Not running"}
];

// The wording of a confirm whose reason the sampler could not name.
var DEFAULT_CONFIRM = "GoOSe doesn't know what relies on this.";

// "Idle cost": our own rating of what an item has used since it started (never "Startup impact",
// which would claim a boot-time measurement nobody records). Thresholds are on the average share of
// one core and on resident memory.
var COST_HIGH_CPU = 2, COST_HIGH_MEM = 400e6;
var COST_MED_CPU = 0.5, COST_MED_MEM = 100e6;
// A start this long after login is a restart (a deploy, a crash), not a login item: say the clock time.
var LATE_START_MS = 300000;

function num(value) {
    return typeof value === "number" && isFinite(value) ? value : NaN;
}
function str(value) {
    return typeof value === "string" ? value : "";
}
function flag(value) {
    return value === true;
}

var plainFmt = {
    bytes: function (n) { return n >= 0 ? Math.round(n / 1048576) + " MB" : ""; },
    percent: function (x) { return x >= 0 ? (Math.round(x * 10) / 10) + "%" : ""; }
};

function blankRow() {
    return {
        rkey: "", kind: "item", section: "", key: "", unit: "", source: "",
        title: "", sub: "", iconName: "", tip: "",
        state: "", statusText: "", statusTone: "neutral", statusIcon: "", statusDot: false, statusBadge: false,
        enabled: false, canToggle: false, locked: false, lockReason: "",
        needsConfirm: false, confirmText: "", takesEffect: "", switchLabel: "",
        canStart: false, canStop: false, canRestart: false, canRepair: false,
        canEnable: false, hasJournal: false, onDemand: false, skipReason: "",
        startText: "", cpuText: "", cpuHeat: 0, memText: "", memHeat: 0, pidText: "",
        costText: "", atBootText: "",
        busy: false, held: false, failed: false, repoManaged: false, sourcePath: "", sourceAbs: "", onLoginPath: false,
        hcount: 0,
        sortName: "", sortStatus: 0, sortStart: -1, sortCpu: -1, sortMem: -1, sortCost: -1
    };
}

function headerRow(section, title, count) {
    var row = blankRow();
    row.rkey = "h:" + section;
    row.kind = "header";
    row.section = section;
    row.title = title;
    row.hcount = count;
    return row;
}

// ---- Wording

// "+8 s", "+1 min 4 s" after login: a start offset in milliseconds.
function offsetText(ms) {
    var v = num(ms);
    if (!(v >= 0))
        return "";
    if (v < 10000)
        return "+" + (Math.round(v / 100) / 10).toFixed(1).replace(/\.0$/, "") + " s";
    var s = Math.round(v / 1000);
    if (s < 60)
        return "+" + s + " s";
    var m = Math.floor(s / 60);
    if (m < 10)
        return "+" + m + " min" + (s % 60 ? " " + (s % 60) + " s" : "");
    if (m < 120)
        return "+" + m + " min";
    return "+" + (Math.round(s / 360) / 10) + " h";
}

function pad2(n) { return n < 10 ? "0" + n : String(n); }

// A clock time, in the viewer's time zone: "14:02".
function clockText(epochSeconds) {
    var v = num(epochSeconds);
    if (!(v > 0))
        return "";
    var d = new Date(v * 1000);
    return pad2(d.getHours()) + ":" + pad2(d.getMinutes());
}

function clockSecondsText(epochSeconds) {
    var v = num(epochSeconds);
    if (!(v > 0))
        return "";
    var d = new Date(v * 1000);
    return pad2(d.getHours()) + ":" + pad2(d.getMinutes()) + ":" + pad2(d.getSeconds());
}

function span(seconds) {
    var s = Math.round(seconds);
    if (s < 60) return s + " s";
    if (s < 3600) return Math.round(s / 60) + " min";
    if (s < 86400) return Math.round(s / 3600) + " h";
    return Math.round(s / 86400) + " d";
}

// "in 4 h" for a time ahead, "5 h ago" for one behind; "" when unknown.
function relativeText(epochSeconds, now) {
    var v = num(epochSeconds), n = num(now);
    if (!(v > 0) || !(n > 0))
        return "";
    var diff = v - n;
    if (Math.abs(diff) < 45)
        return diff >= 0 ? "in under a minute" : "just now";
    return diff > 0 ? "in " + span(diff) : span(-diff) + " ago";
}

// A boot phase in seconds: "8.1 s", "1 min 19 s".
function bootText(seconds) {
    var v = num(seconds);
    if (!(v > 0))
        return "";
    if (v < 10)
        return (Math.round(v * 10) / 10).toFixed(1).replace(/\.0$/, "") + " s";
    var s = Math.round(v);
    if (s < 60)
        return s + " s";
    var m = Math.floor(s / 60);
    return m + " min" + (s % 60 ? " " + (s % 60) + " s" : "");
}

// The header strip: the total (systemd's, which includes the boot menu's wait and the disk password),
// what it includes, and each phase that took time. Seconds in, words out. The sampler adds
// `grub_timeout` (seconds the boot menu waits, from /etc/default/grub) and `disk_unlock` (the kernel
// command line asks for a disk password; `luks` is accepted too); a phase or an inclusion is only named
// when it is known.
function bootSummary(boot) {
    if (!boot || typeof boot !== "object")
        return {total: "", headline: "", includes: [], phases: [], login: [], hasData: false};
    var unlock = boot.disk_unlock === true || boot.luks === true;
    var names = [["firmware", "Firmware"], ["loader", "Boot menu"], ["kernel", "Kernel"],
                 ["initrd", unlock ? "Disk unlock and early boot" : "Early boot"], ["userspace", "System services"]];
    var phases = [];
    for (var i = 0; i < names.length; i++) {
        var text = bootText(boot[names[i][0]]);
        if (text !== "")
            phases.push({id: names[i][0], label: names[i][1], text: text});
    }
    var total = bootText(boot.total);
    // After login: when the desktop and the autostart apps were reached (epoch seconds in, seconds out).
    var start = num(boot.session_start);
    var login = [];
    var marks = [["graphical_at", "Login to desktop"], ["autostart_at", "Login to apps"]];
    for (var j = 0; j < marks.length; j++) {
        var at = num(boot[marks[j][0]]);
        var text = start > 0 && at >= start ? bootText(Math.max(0.1, at - start)) : "";
        if (text !== "")
            login.push({id: marks[j][0], label: marks[j][1], text: text});
    }
    // Both marks usually land in the same second: say it once.
    if (login.length === 2 && login[0].text === login[1].text)
        login = [{id: "graphical_at", label: "Login to desktop", text: login[0].text}];
    var includes = [];
    var known = {boot_menu: "the boot menu", disk_unlock: "your disk password"};
    if (Array.isArray(boot.includes)) {
        // The sampler's own list wins (it also counts a long loader phase as the boot menu).
        for (var k = 0; k < boot.includes.length; k++)
            if (known[boot.includes[k]])
                includes.push(known[boot.includes[k]]);
    } else {
        if (num(boot.grub_timeout) > 0)
            includes.push("the boot menu");
        if (unlock)
            includes.push("your disk password");
    }
    var headline = total === "" ? "" : "Last startup " + total + (includes.length > 0 ? ", including " + includes.join(" and ") : "");
    return {total: total, headline: headline, includes: includes, phases: phases, login: login,
            hasData: total !== "" || phases.length > 0};
}

// Status words, and whether the state is an exception worth a badge. Routine states (Running, Stopped,
// Finished, Skipped, Scheduled, Listening) are plain muted text: a badge on every row would shout. Failed
// (danger, circle-alert), Broken (warning, triangle-alert) and Restarting (warning, refresh-cw) are
// badges, each with a mark (a status is never only a colour). A timer that is running is "Scheduled":
// it is waiting for its time, not working.
function statusFor(state, source, subState) {
    var s = String(state || ""), sub = String(subState || "");
    if (s === "failed")
        return {text: "Failed", tone: "danger", icon: "circle-alert", dot: false, badge: true, rank: 0};
    if (s === "broken")
        return {text: "Broken", tone: "warning", icon: "triangle-alert", dot: false, badge: true, rank: 1};
    if (sub === "auto-restart")
        return {text: "Restarting", tone: "warning", icon: "refresh-cw", dot: false, badge: true, rank: 1};
    if (s === "running") {
        if (source === "timer")
            return {text: "Scheduled", tone: "neutral", icon: "", dot: false, badge: false, rank: 3};
        if (sub === "listening")
            return {text: "Listening", tone: "neutral", icon: "", dot: false, badge: false, rank: 2};
        return {text: "Running", tone: "neutral", icon: "", dot: false, badge: false, rank: 2};
    }
    if (s === "exited")
        return {text: "Finished", tone: "neutral", icon: "", dot: false, badge: false, rank: 4};
    if (s === "skipped")
        return {text: "Skipped", tone: "neutral", icon: "", dot: false, badge: false, rank: 5};
    if (s === "stopped")
        return {text: "Stopped", tone: "neutral", icon: "", dot: false, badge: false, rank: 5};
    return {text: "", tone: "neutral", icon: "", dot: false, badge: false, rank: 6};
}

// The tier from the average CPU share of one core and the resident memory; "" when neither is known.
function costTier(cpuPct, mem) {
    var c = num(cpuPct), m = num(mem);
    if (!(c >= 0) && !(m >= 0))
        return "";
    if (c >= COST_HIGH_CPU || m >= COST_HIGH_MEM)
        return "High";
    if (c >= COST_MED_CPU || m >= COST_MED_MEM)
        return "Medium";
    return "Low";
}

function costRank(tier) {
    return tier === "High" ? 3 : tier === "Medium" ? 2 : tier === "Low" ? 1 : 0;
}

function homeShort(path, home) {
    var p = str(path);
    if (home && p.indexOf(home + "/") === 0)
        return "~" + p.slice(home.length);
    return p;
}

var SOURCE_LABELS = {hyprland: "Starts with the desktop session", xdg: "Autostart entry",
                     systemd: "User service", timer: "Timer"};

// ---- One item

function itemRow(item, opts) {
    var o = opts || {};
    var fmt = o.fmt || plainFmt;
    var memTotal = num(o.memTotal);
    var now = num(o.now);
    var row = blankRow();
    var source = str(item.source);
    var key = str(item.key);
    var state = str(item.state);
    var status = statusFor(state, source, item.sub_state);

    row.key = key;
    row.unit = str(item.unit);
    row.rkey = (o.prefix || "i:") + key;
    row.source = source;
    row.section = sectionForSource(source);
    row.title = str(item.name) || str(item.unit) || key;
    var description = str(item.description);
    row.iconName = str(item.icon) || (source === "timer" ? "timer" : source === "hyprland" ? "layers" : "app-window");
    row.state = state;
    row.statusText = status.text;
    row.statusTone = status.tone;
    row.statusIcon = status.icon;
    row.statusDot = status.dot;
    row.statusBadge = status.badge;
    row.sortStatus = status.rank;
    row.failed = state === "failed" || state === "broken";

    // The switch: what the sampler says, overridden by a toggle in flight.
    var enabled = flag(item.enabled);
    var pending = o.pending && o.pending[key];
    if (o.optimistic && typeof o.optimistic[key] === "boolean")
        enabled = o.optimistic[key];
    row.enabled = enabled;
    row.busy = !!pending;
    row.canToggle = typeof item.can_toggle === "boolean" ? item.can_toggle : flag(item.can_enable);
    row.lockReason = str(item.lock_reason);
    row.skipReason = str(item.skip_reason);
    var controls = item.controls && typeof item.controls === "object" ? item.controls : {};
    row.canRepair = flag(controls.repair);
    // A row with a reason to be locked never gets a live switch, whatever can_toggle says (the sampler
    // says both; this is the mirror). A repairable row shows Repair instead of a lock.
    row.locked = (!row.canToggle || row.lockReason !== "") && !row.canRepair;
    if (row.locked && row.lockReason === "")
        row.lockReason = "Can't be changed here";
    // A disabled unit that something else starts when needed (a socket, a timer) says so, not "locked".
    row.onDemand = str(item.starts) === "on_demand";
    row.needsConfirm = flag(item.needs_confirm);
    row.confirmText = str(item.confirm_text);
    row.takesEffect = str(item.takes_effect);
    row.switchLabel = "Start " + row.title + " at login";
    // No Start for a unit that is already active (exited: it ran and finished). The sampler also sends
    // no Start for a policy-locked unit; a unit that is only "started by something else" may be started.
    row.canStart = (flag(controls.start) || flag(item.can_start)) && state !== "exited";
    row.canStop = flag(controls.stop) || flag(item.can_stop);
    row.canRestart = flag(controls.restart) || flag(item.can_restart);
    row.canEnable = flag(item.can_enable);
    row.hasJournal = (source === "systemd" || source === "timer") && key.indexOf("unit:") === 0 && str(item.unit) !== "";
    row.held = flag(item.held);
    row.repoManaged = flag(item.repo_managed);
    row.sourcePath = homeShort(item.source_path, o.home);     // shown
    row.sourceAbs = str(item.source_path);                     // copied: the real path, not the ~ form
    row.onLoginPath = flag(item.on_login_path);

    // The subtitle: the description; a skipped or broken item says why; a timer says when.
    var why = str(item.skip_reason);
    var sub = description;
    if ((state === "skipped" || state === "broken") && why !== "")
        sub = why;
    if (source === "timer") {
        var bits = [];
        var nextTs = num(item.next_ts);
        var overdue = nextTs > 0 && num(now) > 0 && nextTs <= num(now);
        var next = overdue ? "soon" : relativeText(item.next_ts, now);
        var last = relativeText(item.last_ts, now);
        if (next !== "") bits.push("Runs " + next);
        // The Started column of a timer is its next run (a timer is not started; it is scheduled).
        if (next !== "") {
            row.startText = next;
            row.sortStart = overdue ? num(now) : nextTs;
        }
        if (last !== "") bits.push("last ran " + last);
        if (bits.length > 0)
            sub = bits.join(", ");
    }
    row.sub = sub;

    // Cost columns: only what is known (never a dash).
    // The sampler's cpu_avg_pct is one core averaged since the item started; every other CPU column is
    // a share of the whole machine, so the shown figure divides by the core count. The tier keeps the
    // one-core value its thresholds were written for.
    var cpu = num(item.cpu_avg_pct), mem = num(item.mem);
    var ncpu = num(o.ncpu) >= 1 ? num(o.ncpu) : 1;
    var running = state === "running" || state === "exited";
    if (cpu >= 0 && (state === "running" || source === "timer")) {
        var share = cpu / ncpu;
        row.cpuText = fmt.percent(share);
        row.cpuHeat = Math.max(0, Math.min(1, share / 100));
        row.sortCpu = share;
    }
    if (mem > 0 && state === "running") {
        row.memText = fmt.bytes(mem);
        row.memHeat = memTotal > 0 ? Math.max(0, Math.min(1, mem / memTotal)) : 0;
        row.sortMem = mem;
    }
    var offset = num(item.start_offset_ms);
    var startedTs = num(item.started_ts);
    // Started: seconds after login while that is the story; a restart long after login says the clock
    // time instead ("+7.7 h" would read as a delay). A timer is not "started": the cell is its next run.
    if (source !== "timer" && (state === "running" || state === "exited" || state === "failed")) {
        row.startText = offset >= 0 && offset < LATE_START_MS ? offsetText(offset) : clockText(startedTs);
        row.sortStart = startedTs > 0 ? startedTs : -1;
    }
    // The sampler rates it (cost_tier); the same rule here is the fallback.
    var given = str(item.cost_tier);
    var tier = state === "running" && source !== "timer"
        ? (given !== "" ? given.charAt(0).toUpperCase() + given.slice(1).toLowerCase() : costTier(cpu, mem)) : "";
    if (tier !== "High" && tier !== "Medium" && tier !== "Low")
        tier = "";
    row.costText = tier;
    row.sortCost = costRank(tier);
    var pid = num(item.pid);
    row.pidText = pid > 0 ? String(Math.round(pid)) : "";
    // Read-only rows (the System scope) say when they start at boot: only "On" is a fact (a unit that
    // is "off" may be started by a socket or another unit, so it says nothing).
    row.atBootText = !row.locked || source !== "systemd" || !enabled ? "" : "On";

    row.tip = tipFor(item, row, o, description, running, cpu, mem, tier);
    row.sortName = row.title.toLowerCase();
    return row;
}

function tipFor(item, row, o, description, running, cpu, mem, tier) {
    var lines = [];
    if (description !== "" && description !== row.sub)
        lines.push(description);
    if (row.source === "timer" && row.sub !== "")
        lines.push(row.sub);
    var label = SOURCE_LABELS[row.source];
    if (label)
        lines.push(row.sourcePath !== "" ? label + ": " + row.sourcePath : label);
    var offset = num(item.start_offset_ms);
    var started = clockSecondsText(item.started_ts);
    if (started !== "" && running)
        lines.push("Started at " + started + (offset >= 0 ? ", " + offsetText(offset).slice(1) + " after login" : ""));
    var disk = num(item.disk_read);
    if (disk > 0 && o.fmt && running)
        lines.push("Read " + o.fmt.bytes(disk) + " from disk since it started");
    if (num(item.restarts) > 0)
        lines.push("Restarted " + Math.round(item.restarts) + (item.restarts === 1 ? " time" : " times"));
    if (row.state === "failed" && str(item.result) !== "")
        lines.push("It stopped with: " + str(item.result));
    if (row.state === "failed" && num(item.main_status) > 0)
        lines.push("Exit code " + Math.round(item.main_status));
    if (tier !== "")
        lines.push("Idle cost " + tier.toLowerCase() + ": our own rating from its average CPU and memory since it started, not a measure of startup time");
    if (row.onLoginPath)
        lines.push("It is part of getting to the desktop, so it can delay login");
    if (row.held)
        lines.push("Kept off when GoOSe is updated");
    if (row.takesEffect === "next_login" && row.canToggle)
        lines.push("A change takes effect at the next login");
    if (row.locked && row.lockReason !== "")
        lines.push(row.lockReason);
    return lines.join("\n");
}

function sectionForSource(source) {
    for (var i = 0; i < SECTIONS.length; i++)
        if (SECTIONS[i].source === source)
            return SECTIONS[i].id;
    return "services";
}

// The System scope's groups: by state (a failed service first, then what runs, then the rest).
function groupForState(state) {
    return state === "failed" ? "sys-failed" : state === "running" ? "sys-running" : "sys-other";
}

function groupForUnit(name) {
    var n = String(name || "");
    if (n.indexOf("unit:") === 0)
        n = n.slice(5);
    for (var i = 0; i < SERVICE_GROUPS.length; i++)
        for (var j = 0; j < SERVICE_GROUPS[i].prefixes.length; j++)
            if (n.indexOf(SERVICE_GROUPS[i].prefixes[j]) === 0)
                return SERVICE_GROUPS[i].id;
    return "other";
}

// ---- Sorting

// Missing figures (a stopped item has no CPU) sort last whichever way the column goes; a failed or
// broken item stays on top whatever the sort, because that is what a person came to see.
function compareBy(column, descending) {
    var numeric = column === "started" || column === "cpu" || column === "mem" || column === "cost";
    var field = {status: "sortStatus", started: "sortStart", cpu: "sortCpu", mem: "sortMem", cost: "sortCost"}[column] || "sortName";
    var sign = descending ? -1 : 1;
    return function (a, b) {
        if (a.failed !== b.failed)
            return a.failed ? -1 : 1;
        var x = a[field], y = b[field];
        if (numeric && (x < 0) !== (y < 0))
            return x < 0 ? 1 : -1;
        if (x !== y)
            return (x < y ? -1 : 1) * sign;
        return a.sortName < b.sortName ? -1 : a.sortName > b.sortName ? 1 : a.rkey < b.rkey ? -1 : 1;
    };
}

function defaultDescending(column) {
    return column === "cpu" || column === "mem" || column === "cost";
}

// Orders one section's rows: by the previous order (opts.rank: rkey -> index) while positions are
// held, else by the chosen column.
function arrange(rows, o) {
    var list = rows.slice();
    if (o.rank) {
        var rank = o.rank;
        list.sort(function (a, b) {
            var x = rank[a.rkey], y = rank[b.rkey];
            var xs = x === undefined, ys = y === undefined;
            if (xs !== ys)
                return xs ? 1 : -1;
            if (!xs && x !== y)
                return x - y;
            return a.sortName < b.sortName ? -1 : a.sortName > b.sortName ? 1 : 0;
        });
        return list;
    }
    var sort = o.sort || {column: "name", descending: false};
    list.sort(compareBy(sort.column, !!sort.descending));
    return list;
}

function rankMap(rows) {
    var rank = {};
    for (var i = 0; i < rows.length; i++)
        if (rows[i].kind !== "header")
            rank[rows[i].rkey] = i;
    return rank;
}

// ---- Search and filters

// What the Services header offers: the scope and the filter (TaskManager's header binds both).
var SCOPE_OPTIONS = [{id: "user", label: "Mine"}, {id: "system", label: "System"}];
var FILTER_OPTIONS = [{id: "all", label: "All"}, {id: "running", label: "Running"},
                      {id: "failed", label: "Failed"}, {id: "enabled", label: "Starts automatically"}];

function matches(row, terms) {
    if (!terms || terms.length === 0)
        return true;
    var hay = (row.title + "\n" + row.unit + "\n" + row.sub + "\n" + row.key).toLowerCase();
    for (var i = 0; i < terms.length; i++)
        if (hay.indexOf(terms[i]) >= 0)
            return true;
    return false;
}

function parseTerms(text) {
    return String(text === undefined || text === null ? "" : text).split("|")
        .map(function (part) { return part.trim().toLowerCase(); })
        .filter(function (part) { return part.length > 0; });
}

function passesFilter(row, filter) {
    if (filter === "running") return row.state === "running";
    if (filter === "failed") return row.failed;
    if (filter === "enabled") return row.enabled;
    return true;
}

// ---- The two pages' rows

function pushSection(out, id, title, rows, o) {
    if (rows.length === 0)
        return;
    out.push(headerRow(id, title, rows.length));
    var ordered = arrange(rows, o);
    for (var i = 0; i < ordered.length; i++)
        out.push(ordered[i]);
}

// The Startup page: a header per section that has items, then its rows.
function startupRows(msg, opts) {
    var o = opts || {};
    var items = msg && Array.isArray(msg.items) ? msg.items : [];
    var terms = o.terms || [];
    var bySection = {};
    for (var i = 0; i < items.length; i++) {
        var item = items[i];
        if (!item || typeof item !== "object" || str(item.key) === "")
            continue;
        var row = itemRow(item, o);
        if (!matches(row, terms))
            continue;
        (bySection[row.section] = bySection[row.section] || []).push(row);
    }
    var out = [];
    for (var s = 0; s < SECTIONS.length; s++)
        pushSection(out, SECTIONS[s].id, SECTIONS[s].title, bySection[SECTIONS[s].id] || [], o);
    return out;
}

// The Services page: the user scope groups by name prefix, the System scope by state (no prefix table:
// those names are the distribution's). opts.filter: all | running | failed | enabled.
function servicesRows(msg, opts) {
    var o = opts || {};
    var units = msg && Array.isArray(msg.units) ? msg.units : [];
    var terms = o.terms || [];
    var filter = o.filter || "all";
    var byGroup = {};
    for (var i = 0; i < units.length; i++) {
        var unit = units[i];
        if (!unit || typeof unit !== "object" || (str(unit.key) === "" && str(unit.unit) === ""))
            continue;
        var withKey = unit;
        if (str(unit.key) === "") {
            withKey = {};
            for (var k in unit) withKey[k] = unit[k];
            withKey.key = "unit:" + unit.unit;
        }
        if (str(withKey.source) === "")
            withKey.source = "systemd";
        var po = {};
        for (var p in o) po[p] = o[p];
        po.prefix = "s:";
        var row = itemRow(withKey, po);
        row.section = o.scope === "system" ? groupForState(row.state) : groupForUnit(str(unit.unit) || str(withKey.key));
        if (!passesFilter(row, filter) || !matches(row, terms))
            continue;
        // A user unit has a journal; the system scope is read-only.
        row.hasJournal = o.scope !== "system" && str(unit.unit) !== "";
        (byGroup[row.section] = byGroup[row.section] || []).push(row);
    }
    var out = [];
    var groups = o.scope === "system" ? SYSTEM_GROUPS : SERVICE_GROUPS;
    for (var g = 0; g < groups.length; g++)
        pushSection(out, groups[g].id, groups[g].title, byGroup[groups[g].id] || [], o);
    return out;
}

// ---- Summaries

function countItems(list) {
    var total = 0, enabled = 0, attention = 0, running = 0, failed = 0;
    for (var i = 0; i < list.length; i++) {
        var item = list[i];
        if (!item || typeof item !== "object")
            continue;
        total++;
        if (flag(item.enabled)) enabled++;
        if (item.state === "running") running++;
        if (item.state === "failed") { failed++; attention++; }
        else if (item.state === "broken") attention++;
    }
    return {total: total, enabled: enabled, running: running, failed: failed, attention: attention};
}

function plural(n, one, many) { return n + " " + (n === 1 ? one : many); }

function startupCaption(msg) {
    var c = countItems(msg && Array.isArray(msg.items) ? msg.items : []);
    if (c.total === 0)
        return "";
    var text = plural(c.total, "item", "items") + ", " + c.running + " running";
    if (c.attention > 0)
        text += ", " + c.attention + (c.attention === 1 ? " needs attention" : " need attention");
    return text;
}

// `shown` is how many rows a search or filter leaves (omit it, or pass a negative number, when nothing
// narrows the list): "12 of 43 services", or "No matches".
function servicesCaption(msg, scope, shown) {
    var c = countItems(msg && Array.isArray(msg.units) ? msg.units : []);
    if (c.total === 0)
        return "";
    if (typeof shown === "number" && shown >= 0)
        return shown === 0 ? "No matches" : shown + " of " + plural(c.total, "service", "services");
    var text = plural(c.total, "service", "services") + ", " + c.running + " running";
    if (c.failed > 0)
        text += ", " + c.failed + " failed";
    return text;
}

// ---- Rows to commands

// What flipping a row's switch asks. A locked row never sends; a turn-off that the sampler marked
// needs_confirm asks first (the page shows confirmText). `units` is true on the Services page.
// Returns {send, ask, command, reason}.
function toggleRequest(row, on, id, units) {
    // `id` is optional: the host (TaskManager.request) adds the request's own.
    if (!row || row.kind === "header")
        return {send: false, ask: false, command: null, reason: ""};
    if (!row.canToggle || row.locked)
        return {send: false, ask: false, command: null, reason: row.lockReason || "Can't be changed here"};
    var command = {op: "autostart_set", key: row.key, enabled: !!on};
    // The Services page's rows are units: its switch is the unit's own enable and disable.
    if (units && row.unit !== "")
        command = {op: "unit_action", unit: row.unit, action: on ? "enable" : "disable", now: false};
    if (id)
        command.id = id;
    return {send: !row.needsConfirm || on, ask: row.needsConfirm && !on, command: command, reason: ""};
}

// The words after a toggle (there is no Undo: the switch is its own). `on` is the new state.
function toggledText(row, on) {
    var name = row.title;
    var verb = on ? "Turned on" : "Turned off";
    if (row.takesEffect === "next_login")
        return verb + " " + name + ". It takes effect at next login.";
    return verb + " " + name + ".";
}

var VERBS = {start: "start", stop: "stop", restart: "restart", enable: "turn on", disable: "turn off",
             toggle: "change", repair: "fix", stop_scope: "stop"};

// A result's error code in words (codes: static, broken, needs_admin, global, held_failed, no_repair,
// locked, protected, gone, bad_target, failed). What `gone` and `failed` mean depends on the action:
// a Stop of something not running says so; a Start of something that has vanished says that.
function errorReason(error, action) {
    var e = String(error || "").toLowerCase();
    var act = String(action || "");
    if (e === "protected" || e === "locked") return "It is part of your desktop session";
    if (e === "static") return "It is started by something else";
    if (e === "broken") return "Its program is missing";
    if (e === "needs_admin") return "It needs administrator access";
    if (e === "global") return "It is turned on for every user; changing it needs administrator access";
    if (e === "held_failed") return "GoOSe couldn't keep the change through updates";
    if (e === "no_repair") return "There is no known fix for this one";
    if (e === "gone") return act === "stop" || act === "stop_scope" ? "It isn't running" : "It no longer exists";
    if (e === "bad_target") return "That isn't a service you can change";
    if (e === "failed") return "It didn't " + (VERBS[act] || "change") + "; Show log has the reason";
    return "Something went wrong";
}

// A unit action's verb for the toast ("Restarted", "Stopped", ...).
function actionDone(action, name) {
    var verbs = {start: "Started", stop: "Stopped", restart: "Restarted", enable: "Turned on", disable: "Turned off"};
    return (verbs[action] || "Done") + " " + name;
}

// "Couldn't stop Notes: It isn't running". A refusal the system gave without a reason points at the log
// instead of repeating the verb. `detail` (the system's own words, when it sent any) goes last.
function actionFailed(action, name, error, detail) {
    var verb = VERBS[action] || "change";
    var text = String(error || "").toLowerCase() === "failed"
        ? "Couldn't " + verb + " " + name + ". Show log has the reason."
        : "Couldn't " + verb + " " + name + ": " + errorReason(error, action);
    var d = str(detail).trim();
    if (d !== "" && d.length <= 120)
        text += " (" + d + ")";
    return text;
}

// ---- The questions

function lowerFirst(text, name) {
    // "Every running container stops" reads after a comma as "every ..."; a name or code such as
    // "Super+A" or "GoOSe" keeps its capital.
    var m = /^([A-Z][a-z]+) /.exec(text);
    if (!m || (name && String(name).indexOf(m[1]) === 0))
        return text;
    return text.charAt(0).toLowerCase() + text.slice(1);
}

// The words of a confirm for one action: {title, text, acceptText, tone, iconName}. The sampler's
// confirm_text is only the consequence ("Super+A, notifications and scheduled work don't run"); the
// action's own wording is here, so Stop and Restart never read like "turn off".
function confirmCopy(row, action) {
    var name = row && row.title ? row.title : "this item";
    var raw = row && row.confirmText ? String(row.confirmText).trim() : "";
    var known = raw !== "" && raw !== DEFAULT_CONFIRM;
    var clause = raw.replace(/[.\s]+$/, "");
    if (action === "restart") {
        var again = "It stops for a moment and starts again.";
        if (row && row.unit === "goose-agent.service")
            again += " Running agent work stops.";
        return {title: "Restart " + name + "?", text: again, acceptText: "Restart", tone: "primary", iconName: "refresh-cw"};
    }
    if (action === "stop") {
        var stops = known ? clause + " until you start it again or log in."
                          : DEFAULT_CONFIRM + " It stays stopped until you start it again or log in.";
        return {title: "Stop " + name + "?", text: stops, acceptText: "Stop", tone: "destructive", iconName: "triangle-alert"};
    }
    var off = name + " keeps running now. " + (known ? "From your next login, " + lowerFirst(clause, name) + "."
                                                      : DEFAULT_CONFIRM + " It won't start at your next login.");
    return {title: "Don't start " + name + " at login?", text: off, acceptText: "Turn off", tone: "destructive", iconName: "triangle-alert"};
}

// A journal line list as one block of text for the dialog (lines are already sanitised).
// `Oct 05 17:29:01 ident[1234]: message` (journalctl --no-hostname) becomes `Oct 05 17:29:01 message`: the
// dialog is already about one service, so its name and pid on every line are noise.
// `journalctl -o short-iso` (what startup.py asks for) gives `2026-10-04T23:12:21+03:00 ident[pid]: message`
// (older systemd writes the zone as +0300): the same strip applies.
var JOURNAL_PREFIX = /^([A-Z][a-z]{2} [ \d]\d \d\d:\d\d:\d\d|\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:[+-]\d\d:?\d\d|Z)) [^\s:\[]+(?:\[\d+\])?: /;
function journalLine(line) {
    return line.replace(JOURNAL_PREFIX, "$1 ");
}

function journalText(lines) {
    var list = Array.isArray(lines) ? lines : [];
    var out = [];
    for (var i = 0; i < list.length; i++)
        if (typeof list[i] === "string")
            out.push(journalLine(list[i]));
    return out.join("\n");
}

// ---- The cursor

function indexOfKey(rows, key) {
    for (var i = 0; i < rows.length; i++)
        if (rows[i].rkey === key)
            return i;
    return -1;
}

// The cursor moves over item rows only (a section header is a label, not a stop).
function moveCursor(rows, current, move, page) {
    var stops = [];
    for (var i = 0; i < rows.length; i++)
        if (rows[i].kind !== "header")
            stops.push(rows[i].rkey);
    if (stops.length === 0)
        return "";
    var at = stops.indexOf(current);
    var step = Math.max(1, page || 8);
    var next;
    if (move === "home") next = 0;
    else if (move === "end") next = stops.length - 1;
    else if (at < 0) next = move === "up" || move === "pageup" ? stops.length - 1 : 0;
    else if (move === "up") next = at - 1;
    else if (move === "down") next = at + 1;
    else if (move === "pageup") next = at - step;
    else next = at + step;
    return stops[Math.max(0, Math.min(stops.length - 1, next))];
}

// How many cursor stops (rows that are not section headers) come before the row with this key; -1 when
// the key is not there. (A row index counts the headers too, which settleKey must not.)
function stopIndexOfKey(rows, key) {
    var at = 0;
    for (var i = 0; i < rows.length; i++) {
        if (rows[i].kind === "header")
            continue;
        if (rows[i].rkey === key)
            return at;
        at++;
    }
    return -1;
}

// The cursor stays on its row; when that row is gone the nearest one takes it. `oldIndex` is the row's
// place among the old cursor stops (stopIndexOfKey), not its row index.
function settleKey(rows, current, oldIndex) {
    if (current === "" || indexOfKey(rows, current) >= 0)
        return current;
    var stops = [];
    for (var i = 0; i < rows.length; i++)
        if (rows[i].kind !== "header")
            stops.push(rows[i].rkey);
    if (stops.length === 0)
        return "";
    var index = Math.max(0, Math.min(stops.length - 1, oldIndex >= 0 ? oldIndex : 0));
    return stops[index];
}

// A row in words for a screen reader announcing the cursor.
function describeRow(row) {
    if (!row)
        return "";
    var parts = [row.title, row.statusText];
    if (!row.locked && row.canToggle)
        parts.push(row.enabled ? "starts at login" : "does not start at login");
    else if (row.lockReason !== "")
        parts.push(row.lockReason);
    return parts.filter(function (p) { return p && p.length > 0; }).join(", ");
}

// ---- Deep links

// A page name from outside (desktop-taskmanager --page, the palette, IPC) to a TaskManager page id, or
// "" when it names nothing: "startup" and "services" are pages of their own, a resource is a Performance
// page ("cpu" or "perf:cpu"), and "performance" opens CPU.
var DEEP_PAGES = {apps: "apps", processes: "processes", startup: "startup", services: "services",
                  performance: "perf:cpu", cpu: "perf:cpu", memory: "perf:memory", gpu: "perf:gpu",
                  disk: "perf:disk", network: "perf:network"};

function pageId(name) {
    var n = String(name === undefined || name === null ? "" : name).trim().toLowerCase();
    if (n.indexOf("perf:") === 0)
        n = n.slice(5);
    return Object.prototype.hasOwnProperty.call(DEEP_PAGES, n) ? DEEP_PAGES[n] : "";
}
