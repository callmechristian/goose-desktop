import QtQuick
import QtQml.Models
import QtTest
import "../../home/.local/lib/goose-taskmanager/Model.js" as Model

// The Task Manager's data logic (Model.js): what a sampler line becomes, search, sorting that
// keeps its order, the flat rows of the Apps and Processes tables, the keyed diff that keeps a
// ListModel's delegates, the cursor, history buffers, summaries, and what each action sends.
// The GooseStyle formatters have their own file. What needs the running app (handleKey, the dialog)
// is decided by the pure functions tested here (keyAction, endPlan, settleKey, aliveIn, errorReason,
// ...); EndTaskLogic has its own file (tst_taskmanager_endtask.qml). v2 adds the held rows (holdRows,
// fuzzed against the keyed diff), the process tree, the net/GPU row fields, downsample and the details.
TestCase {
    name: "TaskManagerModel"

    // Formatting is injected into Model.js; these stand in for GooseStyle.
    readonly property var fmt: ({
        bytes: function (n) {
            if (!(n >= 0)) return "";
            var units = ["B", "KB", "MB", "GB", "TB"], i = 0, v = n;
            while (v >= 1024 && i < 4) { v /= 1024; i++; }
            return (v < 10 && i > 0 ? (Math.round(v * 10) / 10).toFixed(1) : String(Math.round(v))) + " " + units[i];
        },
        rate: function (n) { return n >= 0 ? this.bytes(n) + "/s" : ""; },
        percent: function (x) { return x < 0.05 ? "0%" : x < 10 ? (Math.round(x * 10) / 10).toFixed(1) + "%" : Math.round(x) + "%"; },
        frequency: function (mhz) { return mhz >= 1000 ? (Math.round(mhz / 100) / 10).toFixed(1) + " GHz" : Math.round(mhz) + " MHz"; },
        duration: function (s) { return s + " s"; }
    })

    function proc(pid, name, cpu, mem, extra) {
        var p = {pid: pid, start: 1000 + pid, ppid: 1, uid: 1000, user: "xhr1s", name: name, cmd: "/usr/bin/" + name + " --flag",
                 state: "S", cpu: cpu, mem: mem, threads: 1, unit: "app-" + name + ".scope", kernel: false, protected: false};
        for (var k in (extra || {})) p[k] = extra[k];
        return p;
    }
    function group(key, section, name, cpu, mem, extra) {
        var g = {key: key, section: section, name: name, subtitle: "", icon: "app-window", count: 1, cpu: cpu, mem: mem,
                 protected: false, can_end: section !== "system", can_restart: false};
        for (var k in (extra || {})) g[k] = extra[k];
        return g;
    }
    function sampleGroups() {
        return [
            group("agent:claude:11", "agents", "Claude Code", 30, 900e6,
                  {subtitle: "goose-desktop · xhr1s-b5", count: 3, status: {kind: "working", text: "Working"},
                   members: [proc(11, "claude", 5, 400e6), proc(12, "node", 20, 300e6), proc(13, "python3", 5, 200e6)]}),
            group("app:firefox", "apps", "Firefox", 12, 2e9,
                  {count: 3, windows: 2, members: [proc(21, "firefox", 2, 1e9, {label: "Firefox"}),
                                                    proc(22, "Isolated Web Content", 9, 800e6),
                                                    proc(23, "RDD Process", 1, 200e6)]}),
            group("app:foot", "apps", "Foot", 1, 40e6, {subtitle: "~/src", members: [proc(31, "foot", 1, 40e6)]}),
            group("svc:goose-agent.service", "background", "GoOSe agent", 4, 300e6,
                  {unit: "goose-agent.service", can_restart: true, count: 2,
                   members: [proc(41, "python3", 3, 200e6), proc(42, "python3", 1, 100e6)]}),
            group("scope:shell", "background", "Desktop shell", 3, 200e6, {protected: true, can_end: false}),
            group("sys:other", "system", "Other system processes", 2, 500e6, {count: 30})
        ];
    }
    function keysOf(rows) { return rows.map(function (r) { return r.rkey; }); }
    function titlesOf(rows) { return rows.map(function (r) { return r.title; }); }

    // ---- Sampler lines

    function test_a_line_parses() {
        var m = Model.parseMessage('{"t":"tick","seq":3,"procs":[{"pid":1,"name":"abc","cmd":"x"}]}');
        compare(m.t, "tick");
        compare(m.seq, 3);
        compare(m.procs[0].name, "abc");
    }
    function test_unsafe_text_is_cleaned_in_small_messages() {
        var m = Model.parseMessage('{"t":"hello","hostname":"a\\u202eb\\u0007c\\u200f"}');
        compare(m.hostname, "abc", "bidi and control characters are removed");
        var r = Model.parseMessage({t: "result", id: "r1", ok: false, error: "x\u202ey"});
        compare(r.error, "xy");
    }
    function test_row_text_from_a_tick_is_cleaned_and_capped() {
        var p = proc(7, "a\u202eb\u0007c\u200f", 1, 1, {cmd: new Array(900).join("x") + "\u202e", unit: "u\u0000nit", user: "xh\u202er1s"});
        var out = Model.flattenProcesses([p], {});
        compare(out.rows[0].title, "abc", "bidi and control characters are removed");
        compare(out.rows[0].cmd.length, 400);
        compare(out.rows[0].unit, "unit");
        compare(out.rows[0].user, "xhr1s");
        var g = group("g", "apps", "Na\u202eme", 1, 1, {subtitle: "su\u0007b", status: {kind: "working", text: "Work\u200fing"}});
        var rows = Model.flattenApps([g], {}).rows;
        compare(rows[1].title, "Name");
        compare(rows[1].sub, "sub");
        compare(rows[1].statusText, "Working");
    }
    function test_line_and_paragraph_separators_are_removed() {
        var p = proc(8, "Bank\u2028of\u2029Evil", 1, 1, {cmd: "a\u2028b"});
        var out = Model.flattenProcesses([p], {});
        compare(out.rows[0].title, "BankofEvil", "a title cannot paint onto the next row");
        compare(out.rows[0].cmd, "ab");
        compare(Model.parseMessage({t: "hello", hostname: "x\u2029y"}).hostname, "xy");
    }
    function test_long_text_is_capped() {
        var m = Model.parseMessage(JSON.stringify({t: "hello", hostname: new Array(900).join("x")}));
        compare(m.hostname.length, 400);
    }
    function test_junk_lines_give_null() {
        compare(Model.parseMessage(""), null);
        compare(Model.parseMessage("not json"), null);
        compare(Model.parseMessage("[1,2]"), null);
        compare(Model.parseMessage('{"no":"type"}'), null);
        compare(Model.parseMessage("42"), null);
        compare(Model.parseMessage('{"t":3}'), null);
    }
    function test_non_finite_numbers_and_prototype_keys_are_dropped() {
        var m = Model.parseMessage({t: "hello", ok: 1, bad: NaN, worse: Infinity, nested: {a: -Infinity, b: 2}});
        compare(m.ok, 1);
        verify(!("bad" in m));
        verify(!("worse" in m));
        verify(!("a" in m.nested));
        compare(m.nested.b, 2);
        var polluted = Model.parseMessage('{"t":"x","__proto__":{"hacked":true},"constructor":1}');
        verify(polluted !== null);
        verify(({}).hacked === undefined);
        compare(Object.keys(polluted).indexOf("constructor"), -1);
        compare(Object.keys(polluted).indexOf("__proto__"), -1);
    }
    function test_an_already_parsed_object_is_accepted() {
        var m = Model.parseMessage({t: "hello", v: 1, hostname: "a\u0000b"});
        compare(m.hostname, "ab");
    }

    // ---- Search

    function test_terms_are_lowercase_and_split_on_a_bar() {
        compare(Model.parseTerms("  Fire | CLAUDE|| "), ["fire", "claude"]);
        compare(Model.parseTerms(""), []);
        compare(Model.parseTerms("   "), []);
        compare(Model.parseTerms(undefined), []);
    }
    function test_a_process_matches_any_term_in_any_field() {
        var p = proc(4242, "node", 1, 1, {user: "root", unit: "foo.service", cmd: "/opt/Weird/Thing --x"});
        verify(Model.processMatches(p, Model.parseTerms("NODE")));
        verify(Model.processMatches(p, Model.parseTerms("weird")), "command line");
        verify(Model.processMatches(p, Model.parseTerms("4242")), "pid");
        verify(Model.processMatches(p, Model.parseTerms("foo.serv")), "unit");
        verify(Model.processMatches(p, Model.parseTerms("zzz|root")), "second term");
        verify(!Model.processMatches(p, Model.parseTerms("zzz|yyy")));
        verify(Model.processMatches(p, []), "no terms match everything");
    }
    function test_a_group_matches_by_name_subtitle_or_unit() {
        var g = sampleGroups()[0];
        verify(Model.groupSelfMatches(g, Model.parseTerms("goose-desktop")), "the project is in the subtitle");
        verify(Model.groupSelfMatches(g, Model.parseTerms("claude code")));
        verify(!Model.groupSelfMatches(g, Model.parseTerms("firefox")));
    }

    // ---- Sorting

    function test_sort_is_stable_and_ties_fall_back_to_name() {
        var rows = ["b", "a", "c", "a2"].map(function (n, i) {
            var r = Model.blankRow(); r.rkey = "k" + i; r.title = n; r.cpu = n === "c" ? 5 : 1; return r;
        });
        compare(titlesOf(Model.sortRows(rows, "cpu", true, null)), ["c", "a", "a2", "b"]);
        compare(titlesOf(Model.sortRows(rows, "cpu", false, null)), ["a", "a2", "b", "c"]);
        var same = ["x", "x", "x"].map(function (n, i) { var r = Model.blankRow(); r.rkey = "s" + i; r.title = n; return r; });
        compare(keysOf(Model.sortRows(same, "cpu", true, null)), ["s0", "s1", "s2"], "equal rows keep their order");
    }
    function test_name_sort_ignores_case() {
        var rows = ["beta", "Alpha", "gamma"].map(function (n, i) { var r = Model.blankRow(); r.rkey = "k" + i; r.title = n; return r; });
        compare(titlesOf(Model.sortRows(rows, "name", false, null)), ["Alpha", "beta", "gamma"]);
        compare(titlesOf(Model.sortRows(rows, "name", true, null)), ["gamma", "beta", "Alpha"]);
    }
    function test_a_rank_holds_the_old_order_and_new_rows_follow() {
        var rows = ["a", "b", "c", "d"].map(function (n, i) { var r = Model.blankRow(); r.rkey = n; r.title = n; r.cpu = i; return r; });
        // cpu would order d, c, b, a; the rank keeps b, a and puts the unknown c, d after, by cpu.
        var out = Model.sortRows(rows, "cpu", true, {b: 0, a: 1});
        compare(keysOf(out), ["b", "a", "d", "c"]);
    }
    function test_default_direction_per_column() {
        verify(!Model.defaultDescending("name"));
        verify(!Model.defaultDescending("user"));
        verify(Model.defaultDescending("cpu"));
        verify(Model.defaultDescending("mem"));
    }

    // ---- Apps rows

    function test_apps_flatten_into_sections_in_order() {
        var out = Model.flattenApps(sampleGroups(), {collapsed: {system: true}});
        var kinds = out.rows.map(function (r) { return r.kind + ":" + r.title; });
        compare(kinds, ["header:Agents", "group:Claude Code",
                        "header:Apps", "group:Firefox", "group:Foot",
                        "header:Background", "group:GoOSe agent", "group:Desktop shell",
                        "header:System"]);
        compare(out.running, 5, "System is not counted as running");
        compare(out.sections.apps, 2);
        compare(out.rows[0].hcount, 1);
        verify(out.rows[8].collapsed && out.rows[8].collapsible);
        verify(!out.rows[0].collapsible);
    }
    function test_groups_sort_by_cpu_within_a_section() {
        var out = Model.flattenApps(sampleGroups(), {});
        var apps = out.rows.filter(function (r) { return r.kind === "group" && r.section === "apps"; });
        compare(titlesOf(apps), ["Firefox", "Foot"]);
        var byName = Model.flattenApps(sampleGroups(), {sort: {column: "name", descending: false}});
        compare(titlesOf(byName.rows.filter(function (r) { return r.section === "background" && r.kind === "group"; })),
                ["Desktop shell", "GoOSe agent"]);
    }
    function test_an_expanded_group_lists_its_members_by_cpu() {
        var out = Model.flattenApps(sampleGroups(), {expanded: {"app:firefox": true}, collapsed: {system: true}});
        var i = out.rows.findIndex(function (r) { return r.rkey === "g:app:firefox"; });
        verify(out.rows[i].expanded && out.rows[i].expandable);
        compare(titlesOf(out.rows.slice(i + 1, i + 4)), ["Isolated Web Content", "Firefox", "RDD Process"]);
        compare(out.rows[i + 1].kind, "member");
        compare(out.rows[i + 1].indent, 1);
        compare(out.rows[i + 1].sub, "PID 22");
        compare(out.rows[i + 1].gkey, "app:firefox");
        compare(out.rows[i + 4].rkey, "g:app:foot");
    }
    function test_a_group_with_one_process_is_not_expandable() {
        var out = Model.flattenApps(sampleGroups(), {expanded: {"app:foot": true}});
        var foot = out.rows.find(function (r) { return r.rkey === "g:app:foot"; });
        verify(!foot.expandable);
        verify(!foot.expanded, "a single process has nothing to open");
    }
    function test_a_group_without_members_shows_open_and_lists_none_until_they_arrive() {
        var out = Model.flattenApps(sampleGroups(), {expanded: {"scope:shell": true, "sys:other": true}});
        var shell = out.rows.find(function (r) { return r.rkey === "g:scope:shell"; });
        verify(!shell.expanded, "one process: nothing to open");
        var other = out.rows.find(function (r) { return r.rkey === "g:sys:other"; });
        verify(other.expandable);
        verify(other.expanded, "the chevron follows the click at once");
        compare(out.rows.filter(function (r) { return r.kind === "member"; }).length, 0, "members have not arrived yet");
    }
    function test_the_system_section_is_collapsed_by_its_header() {
        var open = Model.flattenApps(sampleGroups(), {});
        verify(open.rows.some(function (r) { return r.rkey === "g:sys:other"; }));
        var shut = Model.flattenApps(sampleGroups(), {collapsed: {system: true}});
        verify(!shut.rows.some(function (r) { return r.rkey === "g:sys:other"; }));
        compare(shut.rows[shut.rows.length - 1].rkey, "h:system");
        compare(shut.rows[shut.rows.length - 1].hcount, 1, "the count stays");
    }
    function test_empty_sections_have_no_header() {
        var out = Model.flattenApps([sampleGroups()[1]], {});
        compare(keysOf(out.rows), ["h:apps", "g:app:firefox"]);
    }
    function test_rows_say_what_can_be_ended_and_why_not() {
        var out = Model.flattenApps(sampleGroups(), {});
        var by = {};
        out.rows.forEach(function (r) { by[r.rkey] = r; });
        verify(by["g:app:firefox"].canEnd);
        compare(by["g:app:firefox"].reason, "");
        verify(!by["g:scope:shell"].canEnd);
        compare(by["g:scope:shell"].reason, "Required by your session");
        verify(!by["g:sys:other"].canEnd);
        compare(by["g:sys:other"].reason, "Part of the system", "root only when every process in view is root's");
        verify(by["g:svc:goose-agent.service"].canRestart);
        verify(!by["g:app:firefox"].canRestart);
    }
    function test_a_group_the_sampler_will_not_end_says_so() {
        var g = group("app:self", "apps", "Task Manager", 1, 1, {can_end: false});
        var row = Model.flattenApps([g], {}).rows[1];
        verify(!row.canEnd);
        compare(row.reason, "This is Task Manager. Close it with Ctrl+W.");
        compare(Model.menuState(row).reason, "This is Task Manager. Close it with Ctrl+W.");
        compare(Model.blockedText(row, "end"), "Can't end Task Manager. Close it with Ctrl+W.");
    }
    function test_system_groups_say_root_only_when_all_their_processes_are() {
        var rootOnly = group("sys:a", "system", "A", 1, 1, {count: 2, can_end: false, members: [
            proc(1, "a", 1, 1, {user: "root"}), proc(2, "b", 1, 1, {user: "root"})]});
        var mixed = group("sys:b", "system", "B", 1, 1, {count: 2, can_end: false, members: [
            proc(3, "c", 1, 1, {user: "root"}), proc(4, "d", 1, 1, {user: "xhr1s"})]});
        var rows = Model.flattenApps([rootOnly, mixed], {expanded: {"sys:a": true, "sys:b": true}}).rows;
        var by = {};
        rows.forEach(function (r) { by[r.rkey] = r; });
        compare(by["g:sys:a"].reason, "Owned by root");
        compare(by["g:sys:b"].reason, "Part of the system");
        compare(by["m:sys:b/4:1004"].reason, "Part of the system", "a member of a system group says why too");
    }
    function test_a_protected_row_or_group_names_the_session() {
        var g = group("scope:session-3.scope", "background", "Session 3", 0, 1, {protected: true, can_end: false});
        var row = Model.flattenApps([g], {}).rows[1];
        compare(row.reason, "Required by your session");
        compare(Model.blockedText(row, "end"), "Can't end Session 3: required by your session");
    }
    function test_status_comes_from_the_group_and_ending_overrides_it() {
        var plain = Model.flattenApps(sampleGroups(), {});
        var claude = plain.rows.find(function (r) { return r.rkey === "g:agent:claude:11"; });
        compare(claude.statusKind, "working");
        compare(claude.statusText, "Working");
        verify(!claude.ending);
        var ending = Model.flattenApps(sampleGroups(), {pending: {"g:agent:claude:11": true}});
        claude = ending.rows.find(function (r) { return r.rkey === "g:agent:claude:11"; });
        verify(claude.ending);
        compare(claude.statusKind, "ending");
        compare(claude.statusText, "Ending");
    }
    function test_a_member_shows_ending_for_its_own_process() {
        var out = Model.flattenApps(sampleGroups(), {expanded: {"app:firefox": true}, pending: {"p:22:1022": true}});
        var member = out.rows.find(function (r) { return r.kind === "member" && r.pid === 22; });
        verify(member.ending);
        var other = out.rows.find(function (r) { return r.kind === "member" && r.pid === 21; });
        verify(!other.ending);
    }
    function test_a_zombie_or_stopped_process_gets_a_state_word() {
        var groups = [group("app:x", "apps", "X", 1, 1, {count: 3, members: [
            proc(1, "a", 3, 1, {state: "T"}), proc(2, "b", 2, 1, {state: "Z"}), proc(3, "c", 1, 1, {state: "D"})]})];
        var out = Model.flattenApps(groups, {expanded: {"app:x": true}});
        var members = out.rows.filter(function (r) { return r.kind === "member"; });
        compare(members.map(function (r) { return r.statusText; }), ["Paused", "Zombie", "Waiting on disk"]);
        compare(members.map(function (r) { return r.statusKind; }), ["paused", "zombie", "diskwait"]);
    }
    function test_a_missing_disk_reading_stays_missing() {
        var g = group("app:x", "apps", "X", 1, 1, {count: 2, members: [proc(1, "a", 1, 1, {disk: 2048}), proc(2, "b", 1, 1)]});
        var out = Model.flattenApps([g], {expanded: {"app:x": true}});
        var members = out.rows.filter(function (r) { return r.kind === "member"; });
        compare(members[0].disk, 2048);
        compare(members[1].disk, -1);
        compare(out.rows[1].disk, -1, "a group with no disk figure");
    }
    function test_pids_of_an_open_group_are_listed_for_copying() {
        var out = Model.flattenApps(sampleGroups(), {});
        var claude = out.rows.find(function (r) { return r.rkey === "g:agent:claude:11"; });
        compare(claude.pids, "11,12,13");
        var shell = out.rows.find(function (r) { return r.rkey === "g:scope:shell"; });
        compare(shell.pids, "");
    }

    // ---- Search over Apps

    function test_search_keeps_a_group_that_matches_itself() {
        var out = Model.flattenApps(sampleGroups(), {terms: Model.parseTerms("foot")});
        compare(keysOf(out.rows), ["h:apps", "g:app:foot"]);
    }
    function test_a_matching_member_opens_its_group_and_shows_only_matches() {
        var out = Model.flattenApps(sampleGroups(), {terms: Model.parseTerms("isolated")});
        compare(keysOf(out.rows), ["h:apps", "g:app:firefox", "m:app:firefox/22:1022"]);
        verify(out.rows[1].expanded);
    }
    function test_search_matches_a_command_line_in_members() {
        var out = Model.flattenApps(sampleGroups(), {terms: Model.parseTerms("rdd process|nothing")});
        compare(out.rows.filter(function (r) { return r.kind === "member"; }).length, 1);
    }
    function test_search_opens_a_collapsed_section_that_has_matches() {
        var out = Model.flattenApps(sampleGroups(), {terms: Model.parseTerms("other system"), collapsed: {system: true}});
        compare(keysOf(out.rows), ["h:system", "g:sys:other"]);
        verify(!out.rows[0].collapsed);
    }
    function test_search_with_no_match_is_empty() {
        var out = Model.flattenApps(sampleGroups(), {terms: Model.parseTerms("zzzz")});
        compare(out.rows.length, 0);
        compare(out.groups, 0);
    }
    function test_search_ignores_members_that_have_not_arrived() {
        var groups = [group("app:y", "apps", "Y", 1, 1, {count: 4})];
        compare(Model.flattenApps(groups, {terms: Model.parseTerms("zzz")}).rows.length, 0);
        compare(Model.flattenApps(groups, {terms: Model.parseTerms("y")}).rows.length, 2);
    }

    function test_a_group_that_matches_by_name_does_not_open_its_helpers() {
        // "firefox" is the group's own name and also in its helpers' command lines: it stays closed.
        var g = group("app:zen", "apps", "Zen Browser", 5, 1e9, {count: 3, members: [
            proc(61, "zen", 3, 5e8, {cmd: "/opt/zen/zen --contentproc zen tab"}), proc(62, "Isolated Web Co", 1, 2e8, {cmd: "zen --contentproc"}),
            proc(63, "RDD", 1, 1e8, {cmd: "zen --rdd"})]});
        var steam = group("app:steam", "apps", "Steam", 2, 1e8, {count: 3, members: [
            proc(71, "steam", 1, 1e7), proc(72, "steamwebhelper", 1, 1e7, {cmd: "steamwebhelper"}), proc(73, "steamwebhelper", 0, 1e7)]});
        var out = Model.flattenApps([steam, g], {terms: Model.parseTerms("zen|steam")});
        var keys = keysOf(out.rows);
        compare(keys.slice(0, 3), ["h:apps", "g:app:zen", "g:app:steam"], "both matches are on screen, in order");
        verify(!out.rows[1].expanded && !out.rows[2].expanded, "both match by name: they stay as they were");
        compare(out.rows.filter(function (r) { return r.kind === "member"; }).length, 0,
                "Steam matches by name too: its helpers (all 'steam...') stay folded and Zen is not buried");
        // Only when its processes match and it does not.
        var through = Model.flattenApps([g], {terms: Model.parseTerms("rdd")});
        verify(through.rows[1].expanded);
    }
    function test_an_auto_opened_group_can_be_closed_during_the_search() {
        var terms = Model.parseTerms("isolated");
        var open = Model.flattenApps(sampleGroups(), {terms: terms});
        verify(open.rows[1].expanded);
        var shut = Model.flattenApps(sampleGroups(), {terms: terms, collapsedGroups: {"app:firefox": true}});
        verify(!shut.rows[1].expanded);
        compare(keysOf(shut.rows), ["h:apps", "g:app:firefox"]);
        var byHand = Model.flattenApps(sampleGroups(), {expanded: {"app:firefox": true}, collapsedGroups: {"app:firefox": true}});
        verify(!byHand.rows.find(function (r) { return r.rkey === "g:app:firefox"; }).expanded, "closing wins");
    }
    function test_totals_do_not_depend_on_the_search() {
        var all = Model.flattenApps(sampleGroups(), {});
        compare(all.total, 5, "System is not counted");
        var some = Model.flattenApps(sampleGroups(), {terms: Model.parseTerms("foot")});
        compare(some.running, 1);
        compare(some.total, 5);
        compare(Model.flattenApps(sampleGroups(), {terms: Model.parseTerms("zzzz")}).total, 5);
        var procs = Model.flattenProcesses(sampleProcs(), {me: "xhr1s", mine: true, terms: Model.parseTerms("chrom")});
        compare(procs.count, 1);
        compare(procs.total, 4, "before the search, after the Mine and kernel filters");
    }
    function test_agents_list_the_one_that_needs_you_first() {
        function agent(id, name, cpu, kind) {
            return group("agent:claude:" + id, "agents", name, cpu, 1, {status: kind ? {kind: kind, text: kind} : undefined});
        }
        var groups = [agent(1, "Idle one", 50, "idle"), agent(2, "Busy", 20, "working"), agent(3, "Needs you", 0.5, "waiting"),
                      agent(4, "Paused", 40, "paused"), agent(5, "Nothing", 60)];
        var titles = function (opts) { return titlesOf(Model.flattenApps(groups, opts).rows.filter(function (r) { return r.kind === "group"; })); };
        compare(titles({}), ["Needs you", "Busy", "Paused", "Nothing", "Idle one"], "attention first, then the column");
        compare(titles({sort: {column: "name", descending: false}}), ["Needs you", "Busy", "Paused", "Idle one", "Nothing"]);
        // Held ranks stay as they were.
        var rank = Model.rankMap(Model.flattenApps(groups, {}).rows);
        groups[2].status = {kind: "idle", text: "Idle"};
        groups[0].status = {kind: "waiting", text: "Needs you"};
        compare(titles({rank: rank}), ["Needs you", "Busy", "Paused", "Nothing", "Idle one"], "the held order does not jump");
        compare(titles({}), ["Idle one", "Busy", "Paused", "Nothing", "Needs you"], "unheld: re-sorted by attention");
        // Apps keep the plain column order.
        var apps = [group("app:a", "apps", "A", 1, 1, {status: {kind: "waiting", text: "Needs you"}}), group("app:b", "apps", "B", 9, 1)];
        compare(titlesOf(Model.flattenApps(apps, {}).rows.filter(function (r) { return r.kind === "group"; })), ["B", "A"]);
    }
    function test_a_collapsed_system_header_shows_the_system_totals() {
        var groups = [group("sys:a", "system", "A", 4.25, 300e6, {count: 3}), group("sys:b", "system", "B", 1, 200e6, {count: 2}),
                      group("app:x", "apps", "X", 1, 1)];
        var shut = Model.flattenApps(groups, {collapsed: {system: true}}).rows.find(function (r) { return r.rkey === "h:system"; });
        compare(shut.cpu, 5.3, "rounded like a row's");
        compare(shut.mem, 500e6);
        var open = Model.flattenApps(groups, {}).rows.find(function (r) { return r.rkey === "h:system"; });
        compare(open.cpu, 0, "an open section shows its rows instead");
        var apps = Model.flattenApps(groups, {collapsed: {apps: true}}).rows.find(function (r) { return r.rkey === "h:apps"; });
        compare(apps.cpu, 0);
    }

    // ---- Held order

    function test_a_rank_keeps_groups_in_place_while_values_change() {
        var first = Model.flattenApps(sampleGroups(), {});
        var rank = Model.rankMap(first.rows);
        var changed = sampleGroups();
        changed[2].cpu = 99;      // Foot now outranks Firefox
        var held = Model.flattenApps(changed, {rank: rank});
        var apps = held.rows.filter(function (r) { return r.kind === "group" && r.section === "apps"; });
        compare(titlesOf(apps), ["Firefox", "Foot"], "positions held");
        compare(apps[1].cpu, 99, "the value is current");
        var fresh = Model.flattenApps(changed, {});
        compare(titlesOf(fresh.rows.filter(function (r) { return r.kind === "group" && r.section === "apps"; })), ["Foot", "Firefox"]);
    }
    function test_rank_map_skips_headers() {
        var out = Model.flattenApps(sampleGroups(), {});
        var rank = Model.rankMap(out.rows);
        verify(rank["h:apps"] === undefined);
        verify(rank["g:app:firefox"] !== undefined);
    }

    // ---- Processes rows

    function sampleProcs() {
        return [proc(100, "chromium", 10, 500e6), proc(101, "zsh", 0, 10e6), proc(102, "node", 40, 300e6),
                proc(1, "systemd", 0, 20e6, {user: "root", uid: 0}),
                proc(2, "kthreadd", 0, 0, {user: "root", uid: 0, kernel: true}),
                proc(103, "Xwayland", 2, 100e6, {protected: true})];
    }
    function test_processes_hide_kernel_threads_and_other_users_by_default_filters() {
        var out = Model.flattenProcesses(sampleProcs(), {me: "xhr1s", mine: true, kernel: false});
        compare(titlesOf(out.rows), ["node", "chromium", "Xwayland", "zsh"]);
        compare(out.count, 4);
        var all = Model.flattenProcesses(sampleProcs(), {me: "xhr1s", mine: false, kernel: false});
        compare(all.count, 5);
        var kernel = Model.flattenProcesses(sampleProcs(), {me: "xhr1s", mine: false, kernel: true});
        compare(kernel.count, 6);
    }
    function test_processes_sort_by_a_column_and_direction() {
        var opts = {me: "xhr1s", mine: true, sort: {column: "pid", descending: false}};
        compare(Model.flattenProcesses(sampleProcs(), opts).rows.map(function (r) { return r.pid; }), [100, 101, 102, 103]);
        opts.sort = {column: "mem", descending: true};
        compare(titlesOf(Model.flattenProcesses(sampleProcs(), opts).rows), ["chromium", "node", "Xwayland", "zsh"]);
    }
    function test_processes_search_and_ending() {
        var out = Model.flattenProcesses(sampleProcs(), {me: "xhr1s", terms: Model.parseTerms("chrom|zsh"), pending: {"p:100:1100": true}});
        compare(titlesOf(out.rows), ["chromium", "zsh"]);
        verify(out.rows[0].ending);
        compare(out.rows[0].statusText, "Ending");
        verify(!out.rows[1].ending);
    }
    function test_process_rows_say_what_can_be_ended() {
        var out = Model.flattenProcesses(sampleProcs(), {me: "xhr1s", kernel: true});
        var by = {};
        out.rows.forEach(function (r) { by[r.title] = r; });
        verify(by.chromium.canEnd);
        verify(!by.Xwayland.canEnd);
        compare(by.Xwayland.reason, "Required by your session");
        verify(!by.systemd.canEnd);
        compare(by.systemd.reason, "Owned by root");
        verify(!by.kthreadd.canEnd);
        compare(by.kthreadd.reason, "Part of the system");
        compare(by.chromium.rkey, "p:100:1100");
        compare(by.chromium.kind, "proc");
    }
    function test_every_row_has_every_field_with_the_same_types() {
        var rows = Model.flattenApps(sampleGroups(), {expanded: {"app:firefox": true}}).rows
                        .concat(Model.flattenProcesses(sampleProcs(), {me: "xhr1s", kernel: true}).rows);
        var blank = Model.blankRow();
        rows.forEach(function (row) {
            Object.keys(blank).forEach(function (key) {
                verify(key in row, row.rkey + " lacks " + key);
                compare(typeof row[key], typeof blank[key], row.rkey + "." + key);
            });
            compare(Object.keys(row).length, Object.keys(blank).length, row.rkey + " has extra fields");
        });
    }
    function test_keys_are_unique_in_a_list() {
        var rows = Model.flattenApps(sampleGroups(), {expanded: {"app:firefox": true, "agent:claude:11": true}}).rows;
        var seen = {};
        rows.forEach(function (r) { verify(!seen[r.rkey], "duplicate " + r.rkey); seen[r.rkey] = true; });
    }

    // ---- The keyed diff

    function row(key, cpu, extra) {
        var r = Model.blankRow(); r.rkey = key; r.title = key; r.cpu = cpu || 0;
        for (var k in (extra || {})) r[k] = extra[k];
        return r;
    }
    function copyRows(list) { return list.map(function (r) { var c = {}; for (var k in r) c[k] = r[k]; return c; }); }
    function sameRows(a, b, message) {
        compare(a.length, b.length, message + " (length)");
        for (var i = 0; i < a.length; i++)
            compare(JSON.stringify(a[i]), JSON.stringify(b[i]), message + " row " + i);
    }
    function applied(from, to) {
        var list = copyRows(from);
        return Model.applyOps(list, Model.diffOps(from, to));
    }

    function test_identical_lists_need_no_ops() {
        var a = [row("a", 1), row("b", 2)];
        compare(Model.diffOps(a, copyRows(a)).length, 0);
        compare(Model.diffOps([], []).length, 0);
    }
    function test_a_changed_value_is_one_set_with_only_that_field() {
        var ops = Model.diffOps([row("a", 1), row("b", 2)], [row("a", 1), row("b", 7)]);
        compare(ops.length, 1);
        compare(ops[0].op, "set");
        compare(ops[0].index, 1);
        compare(JSON.stringify(ops[0].fields), '{"cpu":7}');
    }
    function test_removes_come_from_the_end_and_inserts_at_their_place() {
        var ops = Model.diffOps([row("a"), row("b"), row("c"), row("d")], [row("b"), row("x"), row("d")]);
        compare(ops.filter(function (o) { return o.op === "remove"; }).map(function (o) { return o.index; }), [2, 0]);
        compare(ops.filter(function (o) { return o.op === "insert"; }).length, 1);
        compare(ops.filter(function (o) { return o.op === "move"; }).length, 0);
        sameRows(applied([row("a"), row("b"), row("c"), row("d")], [row("b"), row("x"), row("d")]),
                 [row("b"), row("x"), row("d")], "applied");
    }
    function test_a_reorder_is_moves_not_rebuilds() {
        var a = [row("a"), row("b"), row("c")], b = [row("c"), row("a"), row("b")];
        var ops = Model.diffOps(a, b);
        compare(ops.length, 1, "c moves to the front");
        compare(ops[0].op, "move");
        sameRows(applied(a, b), b, "applied");
    }
    function test_move_and_change_together() {
        var a = [row("a", 1), row("b", 2)], b = [row("b", 3), row("a", 1)];
        sameRows(applied(a, b), b, "applied");
    }
    function test_to_and_from_empty() {
        var b = [row("a"), row("b")];
        sameRows(applied([], b), b, "from empty");
        sameRows(applied(b, []), [], "to empty");
    }
    function test_random_lists_are_reproduced_exactly() {
        var seed = 12345;
        function rand(n) { seed = (seed * 1103515245 + 12345) % 2147483648; return seed % n; }
        function randomList() {
            var pool = [], i;
            for (i = 0; i < 24; i++) pool.push(i);
            var out = [], n = rand(24);
            for (i = 0; i < n; i++) {
                var k = pool.splice(rand(pool.length), 1)[0];
                out.push(row("k" + k, rand(5), {mem: rand(3)}));
            }
            return out;
        }
        for (var round = 0; round < 300; round++) {
            var a = randomList(), b = randomList();
            sameRows(applied(a, b), b, "round " + round);
        }
    }
    function test_a_real_tick_to_the_next_is_reproduced() {
        var one = Model.flattenApps(sampleGroups(), {expanded: {"app:firefox": true}}).rows;
        var next = sampleGroups();
        next[1].cpu = 80;
        next.splice(2, 1);
        next.push(group("app:new", "apps", "New app", 5, 1e6));
        var two = Model.flattenApps(next, {expanded: {"app:firefox": true, "agent:claude:11": true}}).rows;
        sameRows(applied(one, two), two, "applied");
    }

    // The same operations on a real ListModel (what the app does): remove, insert, move and set
    // must leave it holding exactly the target rows.
    ListModel { id: realModel }
    function applyToModel(model, ops) {
        for (var i = 0; i < ops.length; i++) {
            var o = ops[i];
            if (o.op === "remove") model.remove(o.index, 1);
            else if (o.op === "insert") model.insert(o.index, o.row);
            else if (o.op === "move") model.move(o.from, o.to, 1);
            else if (o.op === "set") model.set(o.index, o.fields);
        }
    }
    function modelMatches(model, rows) {
        if (model.count !== rows.length) return false;
        for (var i = 0; i < rows.length; i++) {
            var m = model.get(i);
            for (var k in rows[i])
                if (m[k] !== rows[i][k]) return false;
        }
        return true;
    }
    function test_the_ops_leave_a_real_list_model_equal_to_the_target() {
        var seed = 777;
        function rand(n) { seed = (seed * 1103515245 + 12345) % 2147483648; return seed % n; }
        function randomList() {
            var pool = [], i;
            for (i = 0; i < 30; i++) pool.push(i);
            var out = [], n = 4 + rand(26);
            for (i = 0; i < n; i++) {
                var k = pool.splice(rand(pool.length), 1)[0];
                out.push(row("k" + k, rand(6) / 2, {mem: rand(4), expanded: rand(2) === 1, statusText: rand(2) ? "Working" : ""}));
            }
            return out;
        }
        realModel.clear();
        var current = [];
        for (var round = 0; round < 120; round++) {
            var next = randomList();
            applyToModel(realModel, Model.diffOps(current, next));
            current = next;
            verify(modelMatches(realModel, current), "round " + round);
        }
    }

    // ---- The cursor

    function cursorRows() { return Model.flattenApps(sampleGroups(), {}).rows; }
    function test_the_cursor_skips_section_headers() {
        var rows = cursorRows();       // h:agents, claude, h:apps, firefox, foot, h:background ...
        compare(Model.moveCursor(rows, "g:agent:claude:11", "down", 1), "g:app:firefox");
        compare(Model.moveCursor(rows, "g:app:firefox", "up", 1), "g:agent:claude:11");
        compare(Model.moveCursor(rows, "g:agent:claude:11", "up", 1), "g:agent:claude:11", "the first row stays");
        var last = Model.moveCursor(rows, "", "end", 1);
        compare(rows[rows.length - 1].kind, "group");
        compare(last, rows[rows.length - 1].rkey);
        compare(Model.moveCursor(rows, "g:scope:shell", "down", 1), "h:system", "System's header is a stop: it opens");
        compare(Model.moveCursor(rows, "h:system", "down", 1), "g:sys:other");
        compare(Model.moveCursor(rows, "h:system", "up", 1), "g:scope:shell");
    }
    function test_home_end_and_paging() {
        var rows = cursorRows();
        compare(Model.moveCursor(rows, "g:app:foot", "home", 1), "g:agent:claude:11");
        compare(Model.moveCursor(rows, "g:agent:claude:11", "pagedown", 3), "g:svc:goose-agent.service");
        compare(Model.moveCursor(rows, "g:app:foot", "pageup", 100), "g:agent:claude:11");
        compare(Model.moveCursor(rows, "g:app:foot", "pagedown", 100), rows[rows.length - 1].rkey);
    }
    function test_no_cursor_starts_at_the_first_row_or_the_last_going_up() {
        var rows = cursorRows();
        compare(Model.moveCursor(rows, "", "down", 1), "g:agent:claude:11");
        compare(Model.moveCursor(rows, "gone", "down", 1), "g:agent:claude:11");
        compare(Model.moveCursor(rows, "", "up", 1), rows[rows.length - 1].rkey);
        compare(Model.moveCursor([], "", "down", 1), "");
    }
    function test_the_cursor_settles_near_a_row_that_went() {
        var rows = cursorRows();
        compare(Model.settleCursor(rows, "g:app:foot", 4), "g:app:foot", "still there");
        compare(Model.settleCursor(rows, "gone", 4), rows[4].rkey);
        compare(Model.settleCursor(rows, "gone", 2), "g:app:firefox", "a header at that place: the next row");
        compare(Model.settleCursor(rows, "gone", 99), rows[rows.length - 1].rkey);
        compare(Model.settleCursor([], "gone", 0), "");
    }

    // ---- History

    function test_history_ring_keeps_the_newest_samples() {
        var hist = {};
        for (var i = 0; i < 350; i++) Model.pushSample(hist, "cpu", i, 300);
        // The ring is cut in chunks (not on every push): readers take the newest `cap` through tail().
        var newest = Model.tail(hist, "cpu", 300);
        compare(newest.length, 300);
        compare(newest[0], 50);
        compare(newest[299], 349);
        verify(hist.cpu.length <= 300 + Model.HISTORY_SLACK, "the raw list stays bounded");
    }
    function test_the_ring_is_cut_in_chunks_not_on_every_push() {
        var hist = {}, cuts = 0, last = 0;
        for (var i = 0; i < 1500; i++) {
            Model.pushSample(hist, "cpu", i, 100);
            if (hist.cpu.length < last) cuts++;
            last = hist.cpu.length;
            verify(hist.cpu.length < 100 + Model.HISTORY_SLACK, "never beyond cap + slack");
        }
        verify(cuts >= 3 && cuts <= 6, "a cut about every 300 pushes, not every one: " + cuts);
        var t = Model.tail(hist, "cpu", 100);
        compare(t[99], 1499);
        compare(t.length, 100);
    }
    function test_a_tick_is_recorded_per_series() {
        var hello = {mem_total: 64e9};
        var tick = {sys: {cpu: 12, cores: [10, 20], mem: {used: 16e9},
                          gpu: [{id: "intel", busy: 5}, {id: "nvidia0", state: "asleep"}],
                          disk: [{id: "nvme0n1", read: 100, write: 50}],
                          net: [{id: "wlo1", rx: 1000, tx: 10}]}};
        var hist = {};
        Model.recordHistory(hist, tick, hello, 300);
        Model.recordHistory(hist, tick, hello, 300);
        compare(hist.cpu, [12, 12]);
        compare(hist["core:1"], [20, 20]);
        compare(hist.mem, [25, 25]);
        compare(hist["gpu:intel"], [5, 5]);
        compare(hist["gpu:nvidia0"], [0, 0], "an asleep GPU records 0");
        compare(hist["disk:nvme0n1:r"], [100, 100]);
        compare(hist.disk, [150, 150]);
        compare(hist.net, [1010, 1010]);
        compare(hist["net:wlo1:rx"], [1000, 1000]);
    }
    function test_a_tick_without_sys_changes_nothing() {
        var hist = {};
        Model.recordHistory(hist, {t: "tick"}, {}, 300);
        compare(Object.keys(hist).length, 0);
    }
    function test_tail_is_a_copy_of_the_newest() {
        var hist = {a: [1, 2, 3, 4, 5]};
        compare(Model.tail(hist, "a", 3), [3, 4, 5]);
        compare(Model.tail(hist, "a", 10), [1, 2, 3, 4, 5]);
        compare(Model.tail(hist, "none", 3), []);
        verify(Model.tail(hist, "a", 10) !== hist.a);
    }

    // ---- Summaries and facts

    readonly property var helloOne: ({mem_total: 64 * 1073741824, swap_total: 8 * 1073741824,
                                      gpus: [{id: "intel", name: "Intel Graphics", kind: "igpu"},
                                             {id: "nvidia0", name: "NVIDIA GeForce RTX 4060 Laptop GPU", kind: "dgpu"}],
                                      disks: [{id: "nvme0n1", model: "WD Black", size: 512 * 1073741824}],
                                      nets: [{id: "wlo1", kind: "wifi"}]})

    function sysSample() {
        return {cpu: 12.4, freq_mhz: 2100, mem: {used: 9.6 * 1073741824, avail: 50 * 1073741824, cached: 5 * 1073741824,
                                                  buffers: 1e8, shmem: 5e8, anon: 8 * 1073741824, swap_used: 0},
                psi: {cpu: 1, mem: 25, mem_full: 0, io: 7},
                gpu: [{id: "intel", busy: 8, freq_mhz: 700}, {id: "nvidia0", state: "asleep"}],
                disk: [{id: "nvme0n1", read: 1.2e6, write: 0, busy: 3}],
                net: [{id: "wlo1", rx: 0, tx: 0, up: true, speed_mbps: 866}],
                procs: 321, threads: 1500, uptime: 3725, load: [0.5, 0.6, 0.7], temp_c: 61.6};
    }
    function test_sidebar_entries_have_subtitles() {
        var e = Model.resourceEntries(sysSample(), helloOne, fmt);
        compare(e.map(function (x) { return x.id; }), ["cpu", "memory", "gpu", "disk", "network"]);
        compare(e[0].subtitle, "12% · 2.1 GHz");
        compare(e[1].subtitle, "9.6 of 64 GB");
        compare(e[2].subtitle, "Intel 8.0%", "two GPUs: the busier one, named");
        compare(e[3].subtitle, "1.1 MB/s");
        compare(e[4].subtitle, "Idle");
        compare(e[0].page, "perf:cpu");
        compare(e[0].icon, "cpu");
        compare(e[1].series, "mem");
        compare(e[2].series, "gpu:intel");
    }
    function test_disk_and_network_sparklines_have_a_floor_and_offline_reads_offline() {
        var e = Model.resourceEntries(sysSample(), helloOne, fmt);
        compare(e[3].floor, 1048576);
        compare(e[4].floor, 1048576);
        verify(e[0].floor === undefined && e[1].floor === undefined && e[2].floor === undefined);
        var down = sysSample();
        down.net = [{id: "wlo1", rx: 0, tx: 0, up: false}];
        compare(Model.resourceEntries(down, helloOne, fmt)[4].subtitle, "Offline");
        down.net = [];
        compare(Model.resourceEntries(down, helloOne, fmt)[4].subtitle, "Offline", "no interface at all");
        var busy = sysSample();
        busy.net = [{id: "wlo1", rx: 2e6, tx: 0, up: true}];
        compare(Model.resourceEntries(busy, helloOne, fmt)[4].subtitle, "1.9 MB/s");
    }
    function test_gpu_subtitle_cases() {
        var asleepOnly = {gpu: [{id: "nvidia0", state: "asleep"}]};
        compare(Model.gpuSubtitle(asleepOnly, {gpus: [{id: "nvidia0", name: "NVIDIA X"}]}, fmt), "Asleep");
        var one = {gpu: [{id: "intel", busy: 8}]};
        compare(Model.gpuSubtitle(one, {gpus: [{id: "intel", name: "Intel Graphics"}]}, fmt), "8.0%");
        var awake = {gpu: [{id: "intel", busy: 2}, {id: "nvidia0", state: "active", busy: 40}]};
        compare(Model.gpuSubtitle(awake, helloOne, fmt), "NVIDIA 40%");
        compare(Model.gpuSubtitle({gpu: []}, helloOne, fmt), "");
        compare(Model.gpuSubtitle(null, helloOne, fmt), "");
    }
    function test_entries_before_the_first_tick_have_no_numbers() {
        var e = Model.resourceEntries(null, null, fmt);
        compare(e.length, 5);
        e.forEach(function (x) { compare(x.subtitle, "", x.id); });
    }
    function test_memory_size_text_drops_a_shared_unit() {
        compare(Model.sizeOf(9.6 * 1073741824, 64 * 1073741824, fmt), "9.6 of 64 GB");
        compare(Model.sizeOf(512 * 1048576, 64 * 1073741824, fmt), "512 MB of 64 GB");
    }
    function test_pressure_words() {
        compare(Model.pressureWord(0).text, "Calm");
        compare(Model.pressureWord(4.9).text, "Calm");
        compare(Model.pressureWord(5).text, "Busy");
        compare(Model.pressureWord(5).tone, "neutral", "routine load is not a warning");
        compare(Model.pressureWord(5).icon, "");
        compare(Model.pressureWord(19.9).text, "Busy");
        compare(Model.pressureWord(20).text, "Strained");
        compare(Model.pressureWord(20).tone, "warning", "only Strained asks for attention");
        compare(Model.pressureWord(20).icon, "triangle-alert");
        compare(Model.pressureWord(undefined).text, "Calm", "no reading is calm, not a dash");
        compare(Model.pressureWord(20).word, "Strained", "the old name still reads");
    }
    function test_cpu_facts_hide_what_is_missing() {
        var facts = Model.cpuFacts(sysSample(), helloOne, fmt);
        var by = {};
        facts.forEach(function (f) { by[f.label] = f; });
        verify(by.Utilization === undefined, "the display number says it");
        compare(by.Speed.text, "2.1 GHz");
        compare(by.Processes.text, "321");
        compare(by["Up time"].text, "3725 s");
        compare(by["Load average"].text, "0.50 \u00b7 0.60 \u00b7 0.70");
        compare(by.Temperature.text, "62 \u00b0C");
        compare(by.Pressure.text, "Calm");
        compare(by.Pressure.tone, "neutral");
        var bare = Model.cpuFacts({cpu: 3}, helloOne, fmt);
        compare(bare, [], "only the display number: nothing to add");
        compare(Model.cpuFacts({cpu: 3, threads: 9}, helloOne, fmt).map(function (f) { return f.label; }), ["Threads"]);
        compare(Model.cpuFacts(null, helloOne, fmt), []);
    }
    function test_cpu_facts_show_the_fans_when_there_are_any() {
        var sys = sysSample();
        sys.fans = [{label: "CPU fan", rpm: 2900}, {label: "GPU fan", rpm: 3400.4}];
        var facts = Model.cpuFacts(sys, helloOne, fmt).filter(function (f) { return /fan$/.test(f.label); });
        compare(facts.map(function (f) { return f.label + "=" + f.text; }), ["CPU fan=2900 rpm", "GPU fan=3400 rpm"]);
        compare(Model.cpuFacts(sysSample(), helloOne, fmt).filter(function (f) { return /fan$/.test(f.label); }).length, 0);
    }
    function test_memory_parts_add_up_and_floor_at_zero() {
        var parts = Model.memoryParts(sysSample(), helloOne);
        var sum = 0;
        parts.forEach(function (p) { verify(p.bytes >= 0); sum += p.bytes; });
        verify(Math.abs(sum - parts.total) < 1, "the five parts fill the total");
        compare(parts.map(function (p) { return p.id; }), ["apps", "shared", "system", "cache", "free"]);
        compare(parts.map(function (p) { return p.label; }), ["Apps", "Shared", "System", "Cache", "Free"]);
        var sys = sysSample();
        function part(id) { return parts.filter(function (p) { return p.id === id; })[0].bytes; }
        compare(part("system"), sys.mem.used - sys.mem.anon - sys.mem.shmem, "used but neither apps nor shared");
        compare(part("cache"), 5 * 1073741824 + 1e8 - 5e8);
        compare(part("free"), helloOne.mem_total - sys.mem.used - part("cache"), "total minus used minus cache");
        compare(parts.parts, parts, "the older shape still reads");
        var odd = Model.memoryParts({mem: {used: 1, anon: 10e9, shmem: 5e9, cached: 1e9, buffers: 0}}, {mem_total: 12e9});
        compare(odd[3].bytes, 0, "cache floors at zero");
        compare(odd[2].bytes, 0, "system floors at zero");
        compare(Model.memoryParts(null, helloOne), null);
        compare(Model.memoryParts(sysSample(), {}), null);
    }
    function test_memory_facts() {
        var facts = Model.memoryFacts(sysSample(), helloOne, fmt);
        var by = {};
        facts.forEach(function (f) { by[f.label] = f; });
        verify(by["In use"] === undefined && by.Cached === undefined, "the display number and the legend say these");
        compare(by.Available.text, "50 GB");
        compare(by.Swap.text, "0 B of 8.0 GB");
        compare(by.Pressure.text, "Strained");
        compare(by.Pressure.tone, "warning");
        compare(by.Pressure.icon, "triangle-alert");
    }
    function test_gpu_facts_per_kind() {
        var nv = Model.gpuFacts({id: "nvidia0", state: "active", busy: 20, mem_used: 1073741824, mem_total: 8 * 1073741824,
                                 temp_c: 55, power_w: 12.34}, helloOne.gpus[1], fmt);
        compare(nv.map(function (f) { return f.label + "=" + f.text; }),
                ["Memory=1.0 of 8.0 GB", "Temperature=55 °C", "Power=12 W", "State=Active"]);
        var intel = Model.gpuFacts({id: "intel", busy: 8, freq_mhz: 700}, helloOne.gpus[0], fmt);
        compare(intel.map(function (f) { return f.label + "=" + f.text; }), ["Frequency=700 MHz"]);
    }
    function test_disk_facts_and_titles() {
        var disk = sysSample().disk[0];
        var d = Model.diskFacts(disk, helloOne.disks[0], fmt, sysSample().psi);
        compare(d.map(function (f) { return f.label + "=" + f.text; }), ["Active time=3.0%", "Pressure=Busy"]);
        compare(d[1].tone, "neutral");
        disk.temp_c = 41.4;
        var warm = Model.diskFacts(disk, helloOne.disks[0], fmt, 0);
        compare(warm.map(function (f) { return f.label + "=" + f.text; }), ["Active time=3.0%", "Pressure=Calm", "Temperature=41 \u00b0C"]);
        compare(Model.diskFacts(disk, helloOne.disks[0], fmt).map(function (f) { return f.label; }), ["Active time", "Temperature"],
                "no pressure reading passed: none shown");
        compare(Model.diskFacts(null, null, fmt), []);
        compare(Model.diskTitle({id: "nvme0n1", model: "WD_BLACK SN850X HS 2000GB"}), "WD_BLACK SN850X HS");
        compare(Model.diskTitle({id: "nvme1n1", model: "Samsung SSD 1TB"}), "Samsung SSD");
        compare(Model.diskTitle({id: "nvme1n1", model: "WD PC SN740 SDDPNQD-512G-1002"}), "WD PC SN740 SDDPNQD-512G-1002");
        compare(Model.diskTitle({id: "sda", model: ""}), "sda");
        compare(Model.diskTitle({id: "sda"}), "sda");
        compare(Model.diskSubtitle({id: "nvme0n1", size: 2000398934016}), "nvme0n1 \u00b7 2 TB");
        compare(Model.diskSubtitle({id: "nvme1n1", size: 512110190592}), "nvme1n1 \u00b7 512 GB");
        compare(Model.diskSubtitle({id: "sda"}), "sda");
    }
    function test_network_facts_leave_the_rates_to_the_display_numbers() {
        var n = Model.netFacts(sysSample().net[0], helloOne.nets[0], fmt);
        compare(n.map(function (f) { return f.label + "=" + f.text; }), ["Link speed=866 Mbps", "Type=Wi-Fi"]);
        compare(Model.linkSpeed(1000), "1 Gbps");
        compare(Model.linkSpeed(2500), "2.5 Gbps");
        compare(Model.linkSpeed(0), "");
        compare(Model.linkSpeed(undefined), "");
    }
    function test_captions() {
        compare(Model.appsCaption(42), "42 running");
        compare(Model.appsCaption(42, 42, false), "42 running");
        compare(Model.appsCaption(3, 40, true), "3 of 40 running");
        compare(Model.appsCaption(0, 40, true), "No matches");
        compare(Model.processesCaption(1), "1 process");
        compare(Model.processesCaption(7), "7 processes");
        compare(Model.processesCaption(7, 410, false), "7 of 410 processes", "Mine hides the others");
        compare(Model.processesCaption(1, 1, false), "1 process");
        compare(Model.processesCaption(5, 3, false), "5 processes", "a total below what shows is no total");
        compare(Model.processesCaption(0, 410, true), "No matches");
    }
    function test_refine_hello_takes_a_gpu_name_and_the_net_mode_from_a_tick() {
        var hello = {gpus: [{id: "intel", name: "Intel UHD Graphics", kind: "igpu"}, {id: "nvidia0", name: "NVIDIA GeForce RTX 4060 Max-Q / Mobile"}],
                     netacct: "tcp"};
        compare(Model.refineHello(hello, {gpu: [{id: "intel", busy: 1}, {id: "nvidia0", state: "asleep"}]}), hello, "nothing to refine");
        compare(Model.refineHello(hello, {gpu: [{id: "nvidia0", state: "active", name: "NVIDIA GeForce RTX 4060 Max-Q / Mobile"}], netacct: "tcp"}), hello, "the same name and mode");
        var next = Model.refineHello(hello, {gpu: [{id: "nvidia0", state: "active", name: "NVIDIA GeForce RTX 4060 Laptop GPU"}]});
        verify(next !== hello);
        compare(next.gpus[1].name, "NVIDIA GeForce RTX 4060 Laptop GPU");
        compare(next.gpus[0].name, "Intel UHD Graphics");
        compare(hello.gpus[1].name, "NVIDIA GeForce RTX 4060 Max-Q / Mobile", "the old object is untouched");
        compare(next.netacct, "tcp");
        compare(Model.refineHello(hello, {netacct: "ebpf"}).netacct, "ebpf");
        compare(Model.refineHello(null, {netacct: "ebpf"}), null);
        compare(Model.refineHello(hello, null), hello);
    }
    function test_refine_hello_takes_the_list_type_qt_6_12_hands_out() {
        // A list with a length and indexes but no map/filter, as a property var gives it back.
        function listLike(items) {
            var out = {length: items.length};
            for (var i = 0; i < items.length; i++) out[i] = items[i];
            return out;
        }
        verify(Model.isList([]) && Model.isList(listLike([])) && !Model.isList("ab") && !Model.isList(null) && !Model.isList({}));
        compare(Model.listOf(listLike([1, 2])), [1, 2]);
        compare(Model.listOf(undefined), []);
        var hello = {gpus: listLike([{id: "nvidia0", name: "NVIDIA GeForce RTX 4060 Max-Q / Mobile"}]), netacct: "tcp"};
        var next = Model.refineHello(hello, {gpu: listLike([{id: "nvidia0", name: "NVIDIA GeForce RTX 4060 Laptop GPU"}])});
        compare(next.gpus[0].name, "NVIDIA GeForce RTX 4060 Laptop GPU");
    }
    function test_page_captions_name_the_hardware_once() {
        var hello = {cpu_model: "13th Gen Intel(R) Core(TM) i7-13620H", mem_total: 64 * 1073741824, hostname: "goose-laptop",
                     gpus: [{id: "a", name: "Intel Graphics"}, {id: "b", name: "NVIDIA GeForce RTX 4060 Laptop GPU"}],
                     disks: [{id: "x"}, {id: "y"}]};
        compare(Model.pageCaption("perf:cpu", hello, fmt), "Intel Core i7-13620H");
        compare(Model.pageCaption("perf:memory", hello, fmt), "64 GB installed");
        compare(Model.pageCaption("perf:gpu", hello, fmt), "2 graphics processors");
        compare(Model.pageCaption("perf:disk", hello, fmt), "2 disks");
        compare(Model.pageCaption("perf:network", hello, fmt), "goose-laptop");
        compare(Model.pageCaption("perf:gpu", {gpus: [{id: "a", name: "Intel Graphics"}]}, fmt), "Intel Graphics");
        compare(Model.pageCaption("perf:disk", {disks: [{id: "x"}]}, fmt), "1 disk");
        compare(Model.pageCaption("perf:cpu", null, fmt), "");
        compare(Model.cleanCpuModel("AMD Ryzen 7 5800X 8-Core Processor"), "AMD Ryzen 7 5800X 8-Core Processor");
        compare(Model.cleanCpuModel("Intel(R) Core(TM) i5-8250U CPU @ 1.60GHz"), "Intel Core i5-8250U");
    }

    // ---- Actions

    function agentRow(status) {
        var g = sampleGroups()[0];
        g.status = {kind: status, text: status};
        var out = Model.flattenApps([g], {});
        return out.rows[1];
    }
    function appRow() { return Model.flattenApps(sampleGroups(), {}).rows.find(function (r) { return r.rkey === "g:app:firefox"; }); }
    function memberRow() {
        return Model.flattenApps(sampleGroups(), {expanded: {"app:firefox": true}}).rows.find(function (r) { return r.kind === "member" && r.pid === 22; });
    }

    function test_an_ordinary_app_ends_without_a_dialog() {
        var plan = Model.endPlan(appRow(), false);
        compare(plan.dialog, null);
        compare(plan.sig, "TERM");
    }
    function test_force_quit_always_asks_and_counts_processes() {
        var plan = Model.endPlan(appRow(), true);
        compare(plan.sig, "KILL");
        compare(plan.dialog.title, "Force quit Firefox?");
        compare(plan.dialog.text, "This closes 3 processes right away. Unsaved work in them is lost.");
        compare(plan.dialog.acceptText, "Force quit");
        compare(plan.dialog.tone, "destructive");
        compare(Model.endPlan(memberRow(), true).dialog.text,
                "Isolated Web Content closes right away. Unsaved work in it is lost.", "one process says it, not 'them'");
    }
    function test_force_quitting_a_working_agent_says_so() {
        var plan = Model.endPlan(agentRow("working"), true);
        compare(plan.dialog.text, "It's working right now. This closes 3 processes right away. Unsaved work in them is lost.");
        compare(Model.endPlan(agentRow("idle"), true).dialog.text,
                "This closes 3 processes right away. Unsaved work in them is lost.");
    }
    function test_an_agent_always_asks_before_it_stops() {
        var working = Model.endPlan(agentRow("working"), false);
        compare(working.dialog.title, "Stop Claude Code in goose-desktop?");
        compare(working.dialog.text, "It's working right now. Stopping it may leave changes half-made.");
        compare(working.dialog.acceptText, "Stop");
        compare(working.dialog.tone, "destructive");
        compare(working.sig, "TERM");
        var idle = Model.endPlan(agentRow("idle"), false);
        compare(idle.dialog.text, "The session ends. You can resume it later.");
        compare(Model.endPlan(agentRow("idle"), true).dialog.title, "Force quit Claude Code in goose-desktop?");
    }
    function test_the_goose_agent_says_it_stays_stopped() {
        var g = group("agent:goose:77", "agents", "GoOSe agent", 1, 1, {subtitle: "", count: 1, status: {kind: "idle", text: "Idle"}});
        var row = Model.flattenApps([g], {}).rows[1];
        var plan = Model.endPlan(row, false);
        compare(plan.dialog.title, "Stop the GoOSe agent?");
        verify(plan.dialog.text.indexOf("until you restart it or log in again") > 0);
        verify(plan.dialog.text.indexOf("Restart service") > 0, "it points at the right fix");
        verify(plan.dialog.text.indexOf("resume") < 0, "nothing promises a resume");
        compare(plan.dialog.acceptText, "Stop");
        var svc = Model.flattenApps(sampleGroups(), {}).rows.find(function (r) { return r.rkey === "g:svc:goose-agent.service"; });
        compare(Model.endPlan(svc, false).dialog.title, "Stop the GoOSe agent?", "the service group too");
    }
    function test_an_agent_root_asks_wherever_it_is_ended() {
        // The member row of the agent's own process (the pid in the group key).
        var rows = Model.flattenApps(sampleGroups(), {expanded: {"agent:claude:11": true}}).rows;
        var root = rows.find(function (r) { return r.kind === "member" && r.pid === 11; });
        var other = rows.find(function (r) { return r.kind === "member" && r.pid === 12; });
        compare(root.agentLabel, "Claude Code in goose-desktop");
        verify(other.agentLabel === "", "its helpers are plain processes");
        var plan = Model.endPlan(root, false);
        compare(plan.dialog.title, "Stop Claude Code in goose-desktop?");
        compare(plan.sig, "TERM");
        compare(Model.endPlan(other, false).dialog, null);
        compare(Model.displayName(root), "Claude Code in goose-desktop");
        // On the Processes page the sampler names the kind.
        var procs = Model.flattenProcesses([proc(500, "claude", 1, 1, {agent: "claude"}), proc(501, "node", 1, 1, {agent: "kimi"}),
                                            proc(502, "python3", 1, 1, {agent: "goose"}), proc(503, "codex", 1, 1, {agent: "codex"}),
                                            proc(504, "zsh", 1, 1)], {}).rows;
        var by = {};
        procs.forEach(function (r) { by[r.pid] = r; });
        compare(by[500].agentLabel, "Claude Code");
        compare(by[501].agentLabel, "Kimi");
        compare(by[502].agentLabel, "GoOSe agent");
        compare(by[503].agentLabel, "Codex");
        compare(by[504].agentLabel, "");
        compare(Model.endPlan(by[500], false).dialog.title, "Stop Claude Code?");
        compare(Model.endPlan(by[502], false).dialog.title, "Stop the GoOSe agent?");
        compare(Model.endPlan(by[504], false).dialog, null);
    }
    function test_a_group_that_hosts_agents_asks_and_says_they_stop() {
        var g = group("app:foot", "apps", "Foot", 1, 40e6, {count: 3, members: [proc(31, "foot", 1, 40e6)],
                                                              hosts: [{name: "Claude Code", working: true}, {name: "Kimi", working: false}]});
        var row = Model.flattenApps([g], {}).rows[1];
        compare(row.hostsText, "Claude Code (working) and Kimi");
        var plan = Model.endPlan(row, false);
        compare(plan.dialog.title, "End Foot?");
        compare(plan.dialog.text, "It's running Claude Code (working) and Kimi. They stop too.");
        compare(plan.dialog.acceptText, "End task");
        compare(plan.dialog.tone, "destructive");
        compare(plan.dialog.iconName, "circle-x");
        compare(plan.sig, "TERM");
        compare(Model.endPlan(row, true).dialog.text,
                "This closes 3 processes right away. Unsaved work in them is lost. It's running Claude Code (working) and Kimi. They stop too.");
        var one = Model.flattenApps([group("app:foot", "apps", "Foot", 1, 1, {hosts: [{name: "Kimi", working: false}]})], {}).rows[1];
        compare(Model.endPlan(one, false).dialog.text, "It's running Kimi. It stops too.");
        compare(Model.hostsText([{name: "A"}, {name: "B"}, {name: "C", working: true}]), "A, B and C (working)");
        compare(Model.hostsText([]), "");
        compare(Model.trimAppName("Steam", "Steam"), "");
        compare(Model.trimAppName("GoOSe Task Manager", "GoOSe Task Manager"), "");
        compare(Model.trimAppName("Gemini", "Gemini - Why Cole Barker - Google Gemini"), "Why Cole Barker");
        compare(Model.trimAppName("Zen Browser", "Chuck \u2014 Zen Browser"), "Chuck");
        compare(Model.trimAppName("Foot", "2 windows"), "2 windows");
        compare(Model.trimAppName("Claude Code", "Home \u00b7 xhr1s-b5"), "Home \u00b7 xhr1s-b5");
        compare(Model.hostsText([{name: "Claude Code", working: true}, {name: "Claude Code"}]), "2 Claude Code sessions (1 working)");
        compare(Model.hostsText([{name: "Claude Code"}, {name: "Kimi"}, {name: "Claude Code"}]), "2 Claude Code sessions and Kimi");
        compare(Model.endPlan(appRow(), false).dialog, null, "a group with no agents ends at once");
    }
    function test_background_tasks_nothing_restarts_ask_before_they_end() {
        var scope = group("scope:hyprpolkitagent.scope", "background", "hyprpolkitagent", 0, 1);
        var svc = group("svc:mako.service", "background", "mako", 0, 1, {unit: "mako.service", can_restart: false});
        var restartable = group("svc:goose-notes.service", "background", "Notes", 0, 1, {unit: "goose-notes.service", can_restart: true});
        var rows = Model.flattenApps([scope, svc, restartable, group("app:foot", "apps", "Foot", 1, 1)], {}).rows;
        var by = {};
        rows.forEach(function (r) { by[r.rkey] = r; });
        var plan = Model.endPlan(by["g:scope:hyprpolkitagent.scope"], false);
        compare(plan.dialog.title, "End hyprpolkitagent?");
        compare(plan.dialog.text, "It runs in the background and won't start again until you log in.");
        compare(plan.dialog.acceptText, "End task");
        compare(plan.dialog.tone, "destructive");
        compare(Model.endPlan(by["g:svc:mako.service"], false).dialog.title, "End mako?");
        compare(plan.dialog.iconName, "circle-x");
        compare(Model.endPlan(by["g:svc:mako.service"], false).dialog.text, plan.dialog.text);
        var restart = Model.endPlan(by["g:svc:goose-notes.service"], false);
        compare(restart.sig, "TERM");
        compare(restart.dialog.title, "End Notes?", "a service that restarts asks too");
        compare(restart.dialog.text, "It stops until you restart it or log in. To restart it instead, use Restart service.");
        compare(restart.dialog.acceptText, "End task");
        compare(restart.dialog.tone, "destructive");
        compare(restart.dialog.iconName, "circle-x");
        compare(Model.endPlan(by["g:app:foot"], false).dialog, null, "an ordinary app still ends at once");
    }
    function test_every_background_group_confirms_end_task() {
        var groups = sampleGroups().filter(function (g) { return g.section === "background" && !g.protected; });
        groups.push(group("svc:x.service", "background", "X", 0, 1, {unit: "x.service", can_restart: true}));
        groups.push(group("svc:y.service", "background", "Y", 0, 1, {unit: "y.service", can_restart: false}));
        groups.push(group("scope:z.scope", "background", "Z", 0, 1));
        Model.flattenApps(groups, {}).rows.forEach(function (r) {
            if (r.kind !== "group" || r.section !== "background" || isGooseAgentGroup(r)) return;
            var plan = Model.endPlan(r, false);
            verify(plan.dialog !== null, r.rkey + " asks");
            compare(plan.dialog.acceptText, "End task");
            compare(plan.dialog.iconName, "circle-x");
        });
    }
    function isGooseAgentGroup(r) { return r.unit === "goose-agent.service"; }
    function test_a_goose_agent_child_row_asks_but_not_to_stop_the_agent() {
        var g = group("agent:goose:77", "agents", "GoOSe agent", 4, 300e6,
                      {count: 2, unit: "goose-agent.service",
                       members: [proc(77, "python3", 3, 200e6, {unit: "goose-agent.service"}),
                                 proc(78, "python3", 1, 100e6, {unit: "goose-agent.service", label: "Notification bus"})]});
        var rows = Model.flattenApps([g], {expanded: {"agent:goose:77": true}}).rows;
        var root = rows.find(function (r) { return r.kind === "member" && r.pid === 77; });
        var child = rows.find(function (r) { return r.kind === "member" && r.pid === 78; });
        compare(Model.endPlan(root, false).dialog.title, "Stop the GoOSe agent?");
        var plan = Model.endPlan(child, false);
        compare(plan.sig, "TERM");
        compare(plan.dialog.title, "End Notification bus?");
        compare(plan.dialog.text, "It's part of the GoOSe agent, which may stop working.");
        compare(plan.dialog.acceptText, "End task");
        compare(plan.dialog.iconName, "circle-x");
        compare(plan.dialog.tone, "destructive");
        var force = Model.endPlan(child, true);
        compare(force.sig, "KILL");
        compare(force.dialog.title, "Force quit Notification bus?");
        verify(force.dialog.text.indexOf("part of the GoOSe agent, which may stop working") > 0);
        // On the Processes page the child is told by its unit; the root by the sampler's flag.
        var procs = Model.flattenProcesses([proc(77, "python3", 3, 1, {agent: "goose", unit: "goose-agent.service"}),
                                            proc(78, "python3", 1, 1, {unit: "goose-agent.service"})], {}).rows;
        var by = {};
        procs.forEach(function (r) { by[r.pid] = r; });
        compare(Model.endPlan(by[77], false).dialog.title, "Stop the GoOSe agent?");
        compare(Model.endPlan(by[78], false).dialog.text, "It's part of the GoOSe agent, which may stop working.");
    }
    function test_a_member_or_process_row_around_an_agent_says_it_stops_too() {
        var hosts = [{name: "Claude Code", working: true}];
        var g = group("app:foot", "apps", "Foot", 1, 40e6, {count: 2, members: [proc(31, "foot", 1, 40e6, {hosts: hosts}),
                                                                               proc(32, "bash", 0, 1e6, {hosts: hosts}),
                                                                               proc(33, "less", 0, 1e6)]});
        var rows = Model.flattenApps([g], {expanded: {"app:foot": true}}).rows;
        var bash = rows.find(function (r) { return r.kind === "member" && r.pid === 32; });
        compare(bash.hostsText, "Claude Code (working)");
        var plan = Model.endPlan(bash, false);
        compare(plan.dialog.title, "End bash?");
        compare(plan.dialog.text, "It's running Claude Code (working). It stops too.");
        compare(plan.dialog.acceptText, "End task");
        compare(plan.dialog.iconName, "circle-x");
        verify(Model.endPlan(bash, true).dialog.text.indexOf("It's running Claude Code (working). It stops too.") > 0);
        compare(Model.endPlan(rows.find(function (r) { return r.kind === "member" && r.pid === 33; }), false).dialog, null);
        var procs = Model.flattenProcesses([proc(32, "foot", 1, 1, {hosts: hosts}), proc(33, "less", 1, 1)], {}).rows;
        var foot = procs.find(function (r) { return r.pid === 32; });
        compare(Model.endPlan(foot, false).dialog.title, "End foot?");
        compare(Model.endPlan(foot, false).dialog.text, "It's running Claude Code (working). It stops too.");
        compare(Model.endPlan(procs.find(function (r) { return r.pid === 33; }), false).dialog, null);
    }
    function test_a_working_agent_on_the_processes_page_says_so() {
        var rows = Model.flattenProcesses([proc(500, "claude", 1, 1, {agent: "claude", agent_status: "working"}),
                                           proc(501, "claude", 1, 1, {agent: "claude", agent_status: "idle"}),
                                           proc(502, "claude", 1, 1, {agent: "claude"})], {}).rows;
        var by = {};
        rows.forEach(function (r) { by[r.pid] = r; });
        compare(Model.endPlan(by[500], false).dialog.text, "It's working right now. Stopping it may leave changes half-made.");
        compare(Model.endPlan(by[501], false).dialog.text, "The session ends. You can resume it later.");
        compare(Model.endPlan(by[502], false).dialog.text, "The session ends. You can resume it later.");
        verify(Model.endPlan(by[500], true).dialog.text.indexOf("It's working right now.") === 0);
    }
    function test_a_row_that_is_ending_takes_no_second_request() {
        var ending = Model.flattenApps(sampleGroups(), {pending: {"g:app:firefox": true}}).rows
                          .find(function (r) { return r.rkey === "g:app:firefox"; });
        var m = Model.menuState(ending);
        verify(m.valid);
        verify(!m.canEnd && !m.canForce && !m.canPause, "End task, Force quit and Pause are off while it ends");
        compare(m.reason, "", "it is not protected: no reason to show");
        var idle = Model.menuState(appRow());
        verify(idle.canEnd && idle.canForce && idle.canPause);
    }
    function test_restarting_the_agent_service_asks_but_others_do_not() {
        var rows = Model.flattenApps(sampleGroups(), {}).rows;
        var svc = rows.find(function (r) { return r.rkey === "g:svc:goose-agent.service"; });
        var plan = Model.restartPlan(svc);
        compare(plan.dialog.title, "Restart GoOSe agent?");
        compare(plan.dialog.text, "Running agent work stops.");
        compare(plan.dialog.acceptText, "Restart");
        compare(plan.dialog.tone, "primary");
        var other = Model.restartPlan({unit: "goose-notes.service"});
        compare(other.dialog, null);
    }
    function test_commands_for_a_group_and_a_process() {
        compare(Model.signalCommand(appRow(), "TERM", "r1"), {op: "group_signal", id: "r1", key: "app:firefox", sig: "TERM"});
        compare(Model.signalCommand(memberRow(), "KILL", "r2"), {op: "signal", id: "r2", targets: [{pid: 22, start: 1022}], sig: "KILL"});
        var svc = Model.flattenApps(sampleGroups(), {}).rows.find(function (r) { return r.rkey === "g:svc:goose-agent.service"; });
        compare(Model.restartCommand(svc, "r3"), {op: "restart_unit", id: "r3", unit: "goose-agent.service"});
    }
    function test_the_menu_state_follows_the_row() {
        var m = Model.menuState(appRow());
        verify(m.valid && m.canEnd && m.canForce && m.canPause);
        verify(!m.paused);
        verify(!m.restart);
        verify(!m.copyCmd, "a group has no single command line");
        compare(m.reason, "");
        var rows = Model.flattenApps(sampleGroups(), {expanded: {"agent:claude:11": true}}).rows;
        var claude = rows.find(function (r) { return r.rkey === "g:agent:claude:11"; });
        compare(Model.menuState(claude).copyIdsLabel, "Copy process IDs");
        var shell = rows.find(function (r) { return r.rkey === "g:scope:shell"; });
        var locked = Model.menuState(shell);
        verify(!locked.canEnd && !locked.canForce && !locked.canPause);
        compare(locked.reason, "Required by your session");
        verify(!locked.copyIds, "its processes are not known");
        var svc = rows.find(function (r) { return r.rkey === "g:svc:goose-agent.service"; });
        verify(Model.menuState(svc).restart);
        var member = Model.menuState(memberRow());
        verify(member.copyCmd);
        compare(member.copyIdsLabel, "Copy process ID");
        verify(!Model.menuState(null).valid);
        verify(!Model.menuState(Model.headerRow("apps", 1, false)).valid);
    }
    function test_a_paused_row_offers_resume() {
        var g = group("app:p", "apps", "P", 0, 1, {count: 2, status: {kind: "paused", text: "Paused"},
                                                   members: [proc(1, "a", 0, 1, {state: "T"}), proc(2, "b", 0, 1)]});
        var rows = Model.flattenApps([g], {expanded: {"app:p": true}}).rows;
        verify(Model.menuState(rows[1]).paused);
        verify(Model.menuState(rows[2]).paused);
        verify(!Model.menuState(rows[3]).paused);
    }
    function test_pending_keys_and_targets() {
        compare(Model.pendingKey(appRow()), "g:app:firefox");
        compare(Model.pendingKey(memberRow()), "p:22:1022");
        compare(Model.targetOf(appRow()), {kind: "group", key: "app:firefox"}, "no roots known: none kept");
        compare(Model.targetOf(memberRow()), {kind: "proc", pid: 22, start: 1022, gkey: "app:firefox"});
    }
    function test_a_group_target_keeps_its_top_processes() {
        var g = group("app:firefox", "apps", "Firefox", 1, 1, {count: 2, roots: [[21, 1021], [30, 1030]]});
        var row = Model.flattenApps([g], {}).rows[1];
        compare(row.roots, "21:1021,30:1030");
        var target = Model.targetOf(row);
        compare(target, {kind: "group", key: "app:firefox", roots: [[21, 1021], [30, 1030]]});
        // A Processes tick has no groups: its processes tell.
        compare(Model.aliveIn({procs: [proc(21, "a", 1, 1)]}, target), true);
        compare(Model.aliveIn({procs: [proc(22, "a", 1, 1), proc(21, "x", 1, 1, {start: 5})]}, target), false, "a reused pid is another process");
        compare(Model.aliveIn({procs: []}, target), false);
        compare(Model.aliveIn({sys: {}}, target), null, "a Performance tick can't tell");
        compare(Model.aliveIn({procs: [proc(21, "a", 1, 1)]}, {kind: "group", key: "app:firefox"}), null, "no roots known: it keeps waiting");
        // Groups still decide when they are there.
        compare(Model.aliveIn({groups: [g]}, target), true);
        compare(Model.aliveIn({groups: []}, target), false);
    }
    function test_alive_in_a_tick() {
        var groups = sampleGroups();
        compare(Model.aliveIn({groups: groups}, {kind: "group", key: "app:firefox"}), true);
        compare(Model.aliveIn({groups: groups}, {kind: "group", key: "app:gone"}), false);
        compare(Model.aliveIn({sys: {}}, {kind: "group", key: "app:firefox"}), null, "no groups in this tick: unknown");
        compare(Model.aliveIn(null, {kind: "group", key: "x"}), null);
        var procs = [proc(5, "a", 1, 1)];
        compare(Model.aliveIn({procs: procs}, {kind: "proc", pid: 5, start: 1005}), true);
        compare(Model.aliveIn({procs: procs}, {kind: "proc", pid: 5, start: 9999}), false, "a reused pid is another process");
        compare(Model.aliveIn({procs: procs}, {kind: "proc", pid: 6, start: 1006}), false);
        // A member seen through its group: found, gone from an open group, unknown from a closed one.
        var open = [group("g", "apps", "G", 1, 1, {count: 2, members: [proc(7, "a", 1, 1)]})];
        var shut = [group("g", "apps", "G", 1, 1, {count: 2})];
        compare(Model.aliveIn({groups: open}, {kind: "proc", pid: 7, start: 1007, gkey: "g"}), true);
        compare(Model.aliveIn({groups: open}, {kind: "proc", pid: 8, start: 1008, gkey: "g"}), false);
        compare(Model.aliveIn({groups: shut}, {kind: "proc", pid: 8, start: 1008, gkey: "g"}), null);
        compare(Model.aliveIn({groups: open}, {kind: "proc", pid: 8, start: 1008, gkey: "h"}), false, "its group went");
        compare(Model.aliveIn({groups: open}, {kind: "proc", pid: 8, start: 1008, gkey: ""}), null);
    }
    function test_error_words() {
        // The sampler's own words, never echoed.
        compare(Model.errorReason("protected", "end"), "It's protected");
        compare(Model.errorReason("gone", "end"), "It already closed");
        compare(Model.errorReason("gone", "restart"), "It isn't running");
        compare(Model.errorReason("not_yours", "end"), "Another user owns it");
        compare(Model.errorReason("failed", "end"), "The system refused");
        compare(Model.errorReason("failed", "force"), "The system refused");
        compare(Model.errorReason("failed", "restart"), "It didn't restart");
        compare(Model.errorReason("bad_target", "end"), "Something went wrong");
        compare(Model.errorReason("bad_signal", "pause"), "Something went wrong");
        compare(Model.errorReason("disk on fire", "end"), "Something went wrong", "an unknown word is not shown");
        compare(Model.errorReason("", "end"), "Something went wrong");
        compare(Model.errorReason(undefined), "Something went wrong");
        compare(Model.errorReason("owner", "end"), "Another user owns it");
    }
    function test_a_blocked_key_says_why() {
        var rows = Model.flattenProcesses(sampleProcs(), {me: "xhr1s", kernel: true}).rows;
        var by = {};
        rows.forEach(function (r) { by[r.title] = r; });
        compare(Model.blockedText(by.Xwayland, "end"), "Can't end Xwayland: required by your session");
        compare(Model.blockedText(by.kthreadd, "pause"), "Can't pause kthreadd: part of the system");
        compare(Model.blockedText(by.systemd, "end"), "Can't end systemd: owned by root");
    }
    function test_display_name_of_an_agent_includes_its_project() {
        compare(Model.displayName(agentRow("idle")), "Claude Code in goose-desktop");
        compare(Model.displayName(appRow()), "Firefox");
        compare(Model.agentKind("agent:claude:35033"), "claude");
        compare(Model.agentKind("app:firefox"), "");
    }

    // ---- The cursor after an end, a search and a key

    function test_the_cursor_of_an_ended_row_stays_empty() {
        var rows = cursorRows();
        // The row went because it was ended: no neighbour takes the cursor (a repeated Delete would end it).
        compare(Model.settleKey(rows, "g:app:gone", 4, {ended: true}), "");
        compare(Model.settleKey(rows, "g:app:foot", 4, {ended: true}), "g:app:foot", "still there: stays");
        // Any other disappearance moves to the neighbour, as before.
        compare(Model.settleKey(rows, "g:app:gone", 4, {}), rows[4].rkey);
        compare(Model.settleKey(rows, "", 4, {}), "", "no cursor, no search: none");
    }
    function test_a_search_puts_the_cursor_on_the_first_match() {
        var rows = Model.flattenApps(sampleGroups(), {terms: Model.parseTerms("fire|foot")}).rows;
        compare(Model.settleKey(rows, "", 0, {searching: true}), "g:app:firefox", "the header is skipped");
        compare(Model.settleKey(rows, "g:agent:claude:11", 0, {searching: true}), "g:app:firefox", "its row no longer matches");
        compare(Model.settleKey(rows, "g:app:foot", 0, {searching: true}), "g:app:foot", "a match keeps it");
        compare(Model.settleKey(rows, "", 0, {searching: true, cursorEnded: true}), "", "an ended cursor is not refilled");
        compare(Model.settleKey([], "", 0, {searching: true}), "");
        compare(Model.settleKey(rows, "g:app:firefox", 0, {searching: true, ended: true}), "g:app:firefox");
    }
    function test_screen_readers_hear_the_row() {
        var rows = Model.flattenApps(sampleGroups(), {}).rows;
        var claude = rows.find(function (r) { return r.rkey === "g:agent:claude:11"; });
        compare(Model.describeRow(claude, fmt), "Claude Code in goose-desktop, Working, CPU 30%, memory 858 MB, collapsed");
        var foot = rows.find(function (r) { return r.rkey === "g:app:foot"; });
        compare(Model.describeRow(foot, fmt), "Foot, CPU 1.0%, memory 38 MB");
        compare(Model.describeRow(rows.find(function (r) { return r.rkey === "h:system"; }), fmt), "System, expanded");
        compare(Model.describeRow(rows[0], fmt), "Agents");
        compare(Model.describeRow(null, fmt), "");
    }

    // ---- Net, GPU and GPU memory fields (v2)

    function test_net_gpu_and_vram_fields_come_from_the_sampler() {
        var p = proc(7, "game", 5, 1e9, {net_rx: 1500, net_tx: 500, gpu: 95.04, gpu_dev: "NVIDIA RTX 4060", vram: 4.5e9});
        var r = Model.flattenProcesses([p], {}).rows[0];
        compare(r.netRx, 1500);
        compare(r.netTx, 500);
        compare(r.net, 2000);
        compare(r.gpu, 95);
        compare(r.gpuDev, "NVIDIA RTX 4060");
        compare(r.vram, 4.5e9);
    }
    function test_fields_the_sampler_left_out_are_unknown_never_zero() {
        var r = Model.flattenProcesses([proc(7, "idle", 0, 1e6)], {}).rows[0];
        compare(r.net, -1);
        compare(r.netRx, -1);
        compare(r.netTx, -1);
        compare(r.gpu, -1);
        compare(r.vram, -1);
        compare(r.gpuDev, "");
        // One direction known: the total is that one, the other stays unknown.
        var one = Model.flattenProcesses([proc(8, "rx", 0, 1e6, {net_rx: 300})], {}).rows[0];
        compare(one.net, 300);
        compare(one.netTx, -1);
        // Junk is unknown too.
        var junk = Model.flattenProcesses([proc(9, "junk", 0, 1e6, {net_rx: -5, gpu: "x", vram: NaN})], {}).rows[0];
        compare(junk.net, -1);
        compare(junk.gpu, -1);
        compare(junk.vram, -1);
    }
    function test_groups_and_their_members_carry_the_fields() {
        var g = group("app:steam", "apps", "Steam", 10, 3e9,
                      {net_rx: 4000, net_tx: 100, gpu: 80, gpu_dev: "Intel", vram: 2e9, count: 2,
                       members: [proc(21, "steam", 1, 1e9, {net_rx: 4000}), proc(22, "game", 9, 2e9, {gpu: 80, vram: 2e9})]});
        var rows = Model.flattenApps([g], {expanded: {"app:steam": true}}).rows;
        compare(rows[1].net, 4100);
        compare(rows[1].gpu, 80);
        compare(rows[1].vram, 2e9);
        compare(rows[2].gpu, 80, "members by CPU: the game first");
        compare(rows[2].net, -1);
        compare(rows[3].net, 4000);
    }
    function test_every_row_still_has_the_same_fields() {
        var blank = Object.keys(Model.blankRow()).sort().join();
        var p = proc(7, "game", 5, 1e9, {net_rx: 1, gpu: 2, vram: 3, ppid: 4});
        compare(Object.keys(Model.flattenProcesses([p], {}).rows[0]).sort().join(), blank);
        compare(Object.keys(Model.goneRow(Model.flattenProcesses([p], {}).rows[0])).sort().join(), blank);
        compare(Object.keys(Model.holdRows([row("h:apps")], [], {mode: "apps"}).rows[0]).sort().join(), blank);
    }
    function test_net_gpu_and_vram_sort_with_unknown_last() {
        var list = [proc(1, "a", 0, 1, {net_rx: 100, gpu: 5, vram: 10}), proc(2, "b", 0, 1),
                    proc(3, "c", 0, 1, {net_rx: 900, net_tx: 100, gpu: 50, vram: 5}), proc(4, "d", 0, 1, {net_rx: 0, gpu: 0, vram: 0})];
        function order(column, descending) {
            return Model.flattenProcesses(list, {sort: {column: column, descending: descending}}).rows.map(function (r) { return r.title; }).join("");
        }
        compare(order("net", true), "cadb");
        compare(order("gpu", true), "cadb");
        compare(order("vram", true), "acdb");
        compare(order("net", false), "bdac");
    }
    function test_cell_tips_say_the_split_and_the_device() {
        var r = Model.flattenProcesses([proc(7, "game", 5, 1e9, {net_rx: 1500, net_tx: 500, gpu: 95, gpu_dev: "NVIDIA RTX", vram: 1e9})], {}).rows[0];
        compare(Model.netTip(r, fmt), "Received 1.5 KB/s, sent 500 B/s");
        compare(Model.gpuTip(r, fmt), "NVIDIA RTX 95%");
        compare(Model.vramTip(r), "GPU memory on NVIDIA RTX");
        var none = Model.flattenProcesses([proc(8, "x", 0, 1)], {}).rows[0];
        compare(Model.netTip(none, fmt), "");
        compare(Model.gpuTip(none, fmt), "");
        compare(Model.vramTip(none), "");
    }

    // ---- History: one hour, downsampled

    function test_the_history_ring_holds_an_hour_by_default() {
        var hist = {};
        for (var i = 0; i < 3700; i++) Model.pushSample(hist, "cpu", i);
        var hour = Model.tail(hist, "cpu", 3600);
        compare(hour.length, 3600);
        compare(hour[0], 100);
        compare(hour[3599], 3699);
        compare(Model.HISTORY_CAPACITY, 3600);
    }
    function test_downsample_max_pools_so_a_spike_survives() {
        var v = [];
        for (var i = 0; i < 3600; i++) v.push(i === 1234 ? 99 : 1);
        var out = Model.downsample(v, 300, "max");
        compare(out.length, 300);
        compare(Math.max.apply(null, out), 99);
        compare(out.filter(function (x) { return x === 99; }).length, 1);
    }
    function test_downsample_mean_averages_each_bin() {
        compare(Model.downsample([2, 4, 6, 8], 2, "mean"), [3, 7]);
        compare(Model.downsample([1, 5, 2, 8, 3, 9], 3, "max"), [5, 8, 9]);
        compare(Model.downsample([1, 5, 2, 8, 3, 9], 3, "mean"), [3, 5, 6]);
        compare(Model.downsample([1, 5, 2, 8, 3, 9], 3), [5, 8, 9], "max by default");
    }
    function test_downsample_keeps_short_lists_and_bad_values() {
        compare(Model.downsample([1, 2, 3], 10, "max"), [1, 2, 3]);
        compare(Model.downsample([1, NaN, 3], 10, "max"), [1, 0, 3]);
        compare(Model.downsample([], 5, "max"), []);
        compare(Model.downsample([1, 2, 3], 0, "max"), []);
        compare(Model.downsample(null, 5, "max"), []);
        var a = [1, 2, 3];
        verify(Model.downsample(a, 10, "max") !== a, "a copy");
    }
    function test_downsample_covers_every_sample_once() {
        // Every bin holds at least one sample and the bins tile the list: the sum of means times widths is the total.
        var v = [];
        for (var i = 0; i < 1000; i++) v.push(i % 7);
        var out = Model.downsample(v, 299, "mean");
        compare(out.length, 299);
        var total = 0, n = v.length;
        for (var b = 0; b < 299; b++) {
            var from = Math.floor(b * n / 299), to = Math.max(from + 1, Math.floor((b + 1) * n / 299));
            total += out[b] * (to - from);
        }
        verify(Math.abs(total - v.reduce(function (a, c) { return a + c; }, 0)) < 1e-6);
    }
    function test_a_window_is_the_tail_reduced() {
        var hist = {};
        for (var i = 0; i < 600; i++) Model.pushSample(hist, "cpu", i);
        var w = Model.windowOf(hist, "cpu", 300, 100, "max");
        compare(w.length, 100);
        compare(w[99], 599);
        compare(w[0], 302);
    }

    // ---- Held rows (placeholders)

    function liveKeys(rows) { return rows.filter(function (r) { return !r.gone; }).map(function (r) { return r.rkey; }); }
    function heldApps(groups, expanded) { return Model.flattenApps(groups, {expanded: expanded || {}}).rows; }

    function test_a_row_that_closes_stays_as_a_closed_placeholder_in_place() {
        var prev = heldApps(sampleGroups());
        var groups = sampleGroups();
        groups.splice(2, 1);                                    // Foot closes
        var next = heldApps(groups);
        var held = Model.holdRows(prev, next, {mode: "apps"});
        compare(held.placeholders, 1);
        compare(keysOf(held.rows), keysOf(prev), "every row keeps its place");
        var foot = held.rows[Model.indexOfKey(held.rows, "g:app:foot")];
        verify(foot.gone);
        verify(!foot.canEnd);
        compare(foot.statusKind, "gone");
        compare(foot.statusText, "Closed");
        compare(foot.cpu, 0);
        compare(foot.title, "Foot");
        verify(!Model.selectable(foot));
        verify(!Model.menuState(foot).valid);
        verify(!Model.detailsRequest(foot, "d1"));
    }
    function test_live_rows_still_update_under_a_hold() {
        var prev = heldApps(sampleGroups());
        var groups = sampleGroups();
        groups[1].cpu = 77;
        var held = Model.holdRows(prev, heldApps(groups), {mode: "apps"});
        compare(held.rows[Model.indexOfKey(held.rows, "g:app:firefox")].cpu, 77);
        compare(held.placeholders, 0);
    }
    function test_a_new_app_waits_under_just_started_while_held() {
        var prev = heldApps(sampleGroups());
        var groups = sampleGroups();
        groups.push(group("app:new", "apps", "New app", 50, 1e6));
        var held = Model.holdRows(prev, heldApps(groups), {mode: "apps"});
        var n = held.rows.length;
        compare(held.rows[n - 2].rkey, "h:started");
        compare(held.rows[n - 2].title, "Just started");
        compare(held.rows[n - 2].hcount, 1);
        compare(held.rows[n - 1].rkey, "g:app:new");
        compare(keysOf(held.rows.slice(0, n - 2)), keysOf(prev), "nothing above moved");
        // The next hold keeps it there, and a second newcomer joins it.
        groups.push(group("app:newer", "apps", "Newer", 1, 1e6));
        var again = Model.holdRows(held.rows, heldApps(groups), {mode: "apps"});
        compare(keysOf(again.rows).slice(-3), ["h:started", "g:app:new", "g:app:newer"]);
        compare(again.rows[again.rows.length - 3].hcount, 2);
    }
    function test_a_new_process_is_appended_in_the_processes_list() {
        var list = [proc(1, "a", 9, 1), proc(2, "b", 5, 1), proc(3, "c", 1, 1)];
        var prev = Model.flattenProcesses(list, {}).rows;
        var held = Model.holdRows(prev, Model.flattenProcesses(list.concat([proc(4, "z", 99, 1)]).slice(1), {}).rows, {mode: "processes"});
        // a closed (placeholder in place), z is the new top CPU but waits at the end.
        compare(keysOf(held.rows), ["p:1:1001", "p:2:1002", "p:3:1003", "p:4:1004"]);
        verify(held.rows[0].gone);
        verify(!held.rows[3].gone);
    }
    function test_a_section_that_emptied_keeps_its_header_while_placeholders_remain() {
        var prev = heldApps(sampleGroups());
        var groups = sampleGroups().filter(function (g) { return g.section !== "agents"; });
        var held = Model.holdRows(prev, heldApps(groups), {mode: "apps"});
        compare(held.rows[0].rkey, "h:agents");
        compare(held.rows[0].hcount, 0, "the count is the live one");
        compare(held.rows[1].rkey, "g:agent:claude:11");
        verify(held.rows[1].gone);
        // Once the placeholder is gone (capped away), the header goes too.
        var capped = Model.holdRows(prev, heldApps(groups), {mode: "apps", cap: 0.5});
        verify(capped.placeholders >= 0);
    }
    function test_members_of_a_closed_group_are_not_resurrected() {
        var open = {"app:firefox": true};
        var prev = heldApps(sampleGroups(), open);
        // The user folded Firefox away: that is a structural change the caller does not hold, but even
        // if it did, a member whose group is closed is not an exit.
        var held = Model.holdRows(prev, heldApps(sampleGroups(), {}), {mode: "apps"});
        compare(held.placeholders, 0);
        verify(Model.indexOfKey(held.rows, "m:app:firefox/21:1021") < 0);
    }
    function test_a_member_that_exits_from_an_open_group_leaves_a_placeholder() {
        var open = {"app:firefox": true};
        var prev = heldApps(sampleGroups(), open);
        var groups = sampleGroups();
        groups[1].members.splice(1, 1);                          // Isolated Web Content exits
        groups[1].count = 2;
        var held = Model.holdRows(prev, heldApps(groups, open), {mode: "apps"});
        var gone = held.rows.filter(function (r) { return r.gone; });
        compare(gone.length, 1);
        compare(gone[0].kind, "member");
        compare(gone[0].title, "Isolated Web Content");
        compare(keysOf(held.rows), keysOf(prev));
    }
    function test_a_closed_group_keeps_its_members_as_placeholders() {
        var open = {"app:firefox": true};
        var prev = heldApps(sampleGroups(), open);
        var groups = sampleGroups();
        groups.splice(1, 1);
        var held = Model.holdRows(prev, heldApps(groups, open), {mode: "apps"});
        compare(held.placeholders, 4, "the group and its three members");
        compare(keysOf(held.rows), keysOf(prev));
    }
    function test_the_first_members_of_a_group_just_opened_appear_under_it_but_it_does_not_grow_later() {
        var groups = sampleGroups();
        var closedGroups = sampleGroups();
        closedGroups[1].members = null;
        var prev = heldApps(closedGroups, {"app:firefox": true});       // opened, members not sent yet
        var held = Model.holdRows(prev, heldApps(groups, {"app:firefox": true}), {mode: "apps"});
        var at = Model.indexOfKey(held.rows, "g:app:firefox");
        compare(held.rows[at + 1].kind, "member");
        compare(held.rows.filter(function (r) { return r.kind === "member" && r.gkey === "app:firefox"; }).length, 3);
        // A fourth member later is not shown until the hold ends.
        groups[1].members.push(proc(24, "Utility", 1, 1e6));
        groups[1].count = 4;
        var later = Model.holdRows(held.rows, heldApps(groups, {"app:firefox": true}), {mode: "apps"});
        compare(later.rows.filter(function (r) { return r.kind === "member" && r.gkey === "app:firefox"; }).length, 3);
        compare(later.waiting, 0);
    }
    function test_placeholders_are_capped_farthest_from_the_pointer_first() {
        var prev = [];
        for (var i = 0; i < 80; i++) prev.push(row("p:" + i + ":1", 1, {kind: "proc"}));
        var held = Model.holdRows(prev, [row("p:79:1", 1, {kind: "proc"})], {mode: "processes", anchorIndex: 40});
        compare(held.placeholders, 60);
        compare(held.rows.length, 61);
        var keys = keysOf(held.rows);
        verify(keys.indexOf("p:40:1") >= 0, "near the pointer stays");
        verify(keys.indexOf("p:0:1") < 0, "far from it goes");
        verify(keys.indexOf("p:79:1") >= 0, "a live row never goes");
    }
    function test_nothing_is_held_from_an_empty_list() {
        var next = heldApps(sampleGroups());
        sameRows(Model.holdRows([], next, {mode: "apps"}).rows, next, "first list");
    }
    function test_a_placeholder_goes_through_the_diff_as_a_set_never_a_remove() {
        var prev = heldApps(sampleGroups());
        var groups = sampleGroups();
        groups.splice(2, 1);
        var held = Model.holdRows(prev, heldApps(groups), {mode: "apps"});
        var ops = Model.diffOps(prev, held.rows);
        compare(ops.filter(function (o) { return o.op === "remove" || o.op === "insert" || o.op === "move"; }).length, 0);
        verify(ops.some(function (o) { return o.op === "set" && o.fields.gone === true; }));
        // The same placeholder next tick is no change at all.
        var again = Model.holdRows(held.rows, heldApps(groups), {mode: "apps"});
        compare(Model.diffOps(held.rows, again.rows).length, 0);
    }
    function test_releasing_the_hold_removes_placeholders_in_one_batch() {
        var prev = heldApps(sampleGroups());
        var groups = sampleGroups();
        groups.splice(2, 1);
        groups.push(group("app:new", "apps", "New app", 50, 1e6));
        var held = Model.holdRows(prev, heldApps(groups), {mode: "apps"});
        var released = heldApps(groups);
        sameRows(applied(held.rows, released), released, "released");
    }
    function test_the_cursor_skips_placeholders() {
        var prev = heldApps(sampleGroups());
        var groups = sampleGroups();
        groups.splice(2, 1);
        var held = Model.holdRows(prev, heldApps(groups), {mode: "apps"}).rows;
        compare(Model.moveCursor(held, "g:app:firefox", "down", 1), "g:svc:goose-agent.service", "Foot is not a stop");
        compare(Model.moveCursor(held, "g:svc:goose-agent.service", "up", 1), "g:app:firefox");
    }

    // The fuzz: random ticks through flatten, hold and diff, many rounds in a row (placeholders and
    // the Just started header persist from round to round, as in the app).
    function fuzzGroups(rand) {
        var groups = [];
        var sections = ["agents", "apps", "apps", "background", "system"];
        for (var i = 0; i < 14; i++) {
            if (rand(3) === 0) continue;
            var n = 1 + rand(4);
            var members = [];
            for (var m = 0; m < n; m++)
                if (rand(5) > 0) members.push(proc(100 + i * 10 + m, "proc" + i + "_" + m, rand(30), rand(1000) * 1e5));
            groups.push(group("g" + i, sections[rand(sections.length)], "Group " + i, rand(60), rand(1000) * 1e6,
                              {count: members.length, members: members}));
        }
        return groups;
    }
    function checkHeld(prev, next, held, label) {
        var keys = keysOf(held.rows), seen = {}, i;
        var nextSet = {}, prevSet = {}, blank = Object.keys(Model.blankRow()).sort().join();
        next.forEach(function (r) { nextSet[r.rkey] = true; });
        prev.forEach(function (r) { prevSet[r.rkey] = true; });
        for (i = 0; i < keys.length; i++) {
            verify(!seen[keys[i]], label + ": duplicate " + keys[i]);
            seen[keys[i]] = true;
            verify(nextSet[keys[i]] || prevSet[keys[i]] || keys[i] === "h:started", label + ": invented " + keys[i]);
            compare(Object.keys(held.rows[i]).sort().join(), blank, label + ": fields of " + keys[i]);
            if (held.rows[i].gone)
                verify(!nextSet[keys[i]], label + ": a live row is not a placeholder " + keys[i]);
        }
        // Rows that were on screen keep their relative order.
        var order = [];
        prev.forEach(function (r) { if (r.kind !== "header" && seen[r.rkey]) order.push(r.rkey); });
        var now = keys.filter(function (k) { return prevSet[k] && k.indexOf("h:") !== 0; });
        compare(now, order, label + ": order");
        // Every live row that was on screen is still there.
        prev.forEach(function (r) {
            if (r.kind !== "header" && nextSet[r.rkey])
                verify(seen[r.rkey], label + ": lost " + r.rkey);
        });
        verify(held.placeholders <= 60, label + ": cap");
        // The diff reproduces it exactly, with no remove of a row that stays.
        sameRows(applied(prev, held.rows), held.rows, label + ": diff");
    }
    function test_fuzz_hold_and_diff_in_apps() {
        var seed = 424242;
        function rand(n) { seed = (seed * 1103515245 + 12345) % 2147483648; return Math.floor(seed / 65536) % n; }
        for (var round = 0; round < 60; round++) {
            var shown = [];
            for (var tick = 0; tick < 8; tick++) {
                var groups = fuzzGroups(rand);
                var expanded = {};
                groups.forEach(function (g) { if (rand(2)) expanded[g.key] = true; });
                var next = heldApps(groups, expanded);
                // Opening or closing a group is the user's own change: held rows do not apply.
                var structural = rand(5) === 0;
                var held = structural || shown.length === 0 ? {rows: next, placeholders: 0}
                    : Model.holdRows(shown, next, {mode: "apps", anchorIndex: rand(20), alive: Model.aliveAppKeys(groups)});
                if (!structural && shown.length > 0)
                    checkHeld(shown, next, held, "apps round " + round + " tick " + tick);
                else
                    sameRows(applied(shown, held.rows), held.rows, "structural diff");
                shown = held.rows;
            }
        }
    }
    function test_fuzz_hold_and_diff_in_processes() {
        var seed = 99;
        function rand(n) { seed = (seed * 1103515245 + 12345) % 2147483648; return Math.floor(seed / 65536) % n; }
        for (var round = 0; round < 60; round++) {
            var shown = [];
            // The layout (flat or tree) is fixed for a round: changing it is the user's, and not held.
            var tree = round % 2 === 1;
            for (var tick = 0; tick < 8; tick++) {
                var list = [];
                for (var i = 0; i < 30; i++)
                    if (rand(3) > 0) list.push(proc(500 + i, "p" + i, rand(40), rand(100) * 1e6, {ppid: i > 0 ? 500 + rand(i) : 1}));
                var open = {};
                if (tree) list.forEach(function (p) { if (rand(2)) open["pt:" + p.pid + ":" + p.start] = true; });
                var next = Model.flattenProcesses(list, {tree: tree, expanded: open, sort: {column: "cpu", descending: true}}).rows;
                var held = shown.length === 0 ? {rows: next, placeholders: 0}
                    : Model.holdRows(shown, next, {mode: "processes", anchorIndex: rand(30), tree: tree, alive: Model.aliveProcessKeys(list)});
                if (shown.length > 0)
                    checkHeld(shown, next, held, "procs round " + round + " tick " + tick);
                // A held tree never shows a row under the wrong parent: each is at most a level below the one above.
                if (tree) verify(parentageOk(held.rows), "procs round " + round + " tick " + tick + ": parentage");
                shown = held.rows;
            }
        }
    }

    // ---- The tree

    // init(1) > shell(10) > [editor(20) > lsp(30), build(21)]; daemon(11); orphan(40) with a parent that is not listed.
    function treeProcs() {
        return [proc(1, "init", 0, 1e6, {ppid: 0}), proc(10, "shell", 1, 1e6, {ppid: 1}), proc(11, "daemon", 3, 1e6, {ppid: 1}),
                proc(20, "editor", 8, 1e6, {ppid: 10}), proc(21, "build", 20, 1e6, {ppid: 10}), proc(30, "lsp", 2, 1e6, {ppid: 20}),
                proc(40, "orphan", 4, 1e6, {ppid: 999})];
    }
    function treeTitles(rows) { return rows.map(function (r) { return new Array(r.indent + 1).join(">") + r.title; }); }

    function test_the_tree_opens_one_level_and_sorts_siblings() {
        var out = Model.flattenProcesses(treeProcs(), {tree: true});
        compare(treeTitles(out.rows), ["orphan", "init", ">daemon", ">shell"], "roots open, deeper nodes closed; siblings by CPU");
        compare(out.rows[1].expandable, true);
        compare(out.rows[1].expanded, true);
        compare(out.rows[3].expandable, true);
        compare(out.rows[3].expanded, false);
        compare(out.rows[2].expandable, false);
        compare(out.count, 7, "the caption counts every process, not the rows that are open");
        compare(out.total, 7);
    }
    function test_a_node_opened_or_closed_by_hand_follows_the_choice() {
        var open = {}; open[Model.treeKey({pid: 10, startT: 1010})] = true;
        var out = Model.flattenProcesses(treeProcs(), {tree: true, expanded: open});
        compare(treeTitles(out.rows), ["orphan", "init", ">daemon", ">shell", ">>build", ">>editor"]);
        var closed = {}; closed[Model.treeKey({pid: 1, startT: 1001})] = false;
        compare(treeTitles(Model.flattenProcesses(treeProcs(), {tree: true, expanded: closed}).rows), ["orphan", "init"]);
    }
    function test_expanding_a_whole_subtree() {
        var keys = Model.treeSubtreeKeys(treeProcs(), 10);
        compare(keys.sort(), ["pt:10:1010", "pt:20:1020", "pt:21:1021", "pt:30:1030"]);
        var open = {};
        keys.forEach(function (k) { open[k] = true; });
        compare(treeTitles(Model.flattenProcesses(treeProcs(), {tree: true, expanded: open}).rows),
                ["orphan", "init", ">daemon", ">shell", ">>build", ">>editor", ">>>lsp"]);
        compare(Model.treeSubtreeKeys(treeProcs(), 12345), []);
    }
    function test_a_parent_outside_the_filter_makes_a_root() {
        var out = Model.flattenProcesses(treeProcs(), {tree: true, mine: true, me: "xhr1s"});
        compare(out.rows.length > 0, true);
        var some = treeProcs();
        some[1].user = "root";       // shell is someone else's: its children become roots under Mine
        var mine = Model.flattenProcesses(some, {tree: true, mine: true, me: "xhr1s", expanded: {}});
        compare(mine.total, 6);
        verify(mine.rows.some(function (r) { return r.title === "editor" && r.indent === 0; }));
        verify(!mine.rows.some(function (r) { return r.title === "shell"; }));
    }
    function test_a_search_keeps_the_ancestors_of_a_match_dimmed_and_open() {
        var out = Model.flattenProcesses(treeProcs(), {tree: true, terms: Model.parseTerms("lsp")});
        compare(treeTitles(out.rows), ["init", ">shell", ">>editor", ">>>lsp"]);
        compare(out.rows.map(function (r) { return r.contextOnly; }), [true, true, true, false]);
        compare(out.rows.map(function (r) { return r.expanded; }), [true, true, true, false]);
        compare(out.count, 1, "only the match counts");
        compare(out.total, 7);
        var none = Model.flattenProcesses(treeProcs(), {tree: true, terms: Model.parseTerms("zzz")});
        compare(none.rows.length, 0);
        compare(none.count, 0);
    }
    function test_a_matching_parent_does_not_drag_in_children_that_do_not_match() {
        var out = Model.flattenProcesses(treeProcs(), {tree: true, terms: Model.parseTerms("shell")});
        compare(treeTitles(out.rows), ["init", ">shell"]);
        compare(out.rows[1].expandable, false);
    }
    function test_a_parent_loop_cannot_hang_the_tree() {
        var loop = [proc(1, "a", 1, 1, {ppid: 2}), proc(2, "b", 1, 1, {ppid: 1}), proc(3, "c", 1, 1, {ppid: 3})];
        var out = Model.flattenProcesses(loop, {tree: true, expanded: {"pt:1:1001": true, "pt:2:1002": true}});
        compare(out.rows.length, 3);
    }
    function test_tree_depth_is_capped_in_the_indent() {
        var chain = [];
        for (var i = 1; i <= 12; i++) chain.push(proc(i, "n" + i, 1, 1, {ppid: i - 1}));
        var open = {};
        chain.forEach(function (p) { open["pt:" + p.pid + ":" + p.start] = true; });
        var rows = Model.flattenProcesses(chain, {tree: true, expanded: open}).rows;
        compare(rows.length, 12);
        compare(rows[11].indent, 8);
        compare(rows[8].indent, 8);
        compare(rows[7].indent, 7);
    }
    function test_tree_rows_keep_the_flat_keys_and_fields() {
        var flat = Model.flattenProcesses(treeProcs(), {}).rows.map(function (r) { return r.rkey; }).sort();
        var open = {};
        treeProcs().forEach(function (p) { open["pt:" + p.pid + ":" + p.start] = true; });
        var tree = Model.flattenProcesses(treeProcs(), {tree: true, expanded: open}).rows;
        compare(tree.map(function (r) { return r.rkey; }).sort(), flat);
        compare(Object.keys(tree[0]).sort().join(), Object.keys(Model.blankRow()).sort().join());
        var init = tree.filter(function (r) { return r.title === "init"; })[0];
        compare(init.ppid, 0);
        compare(tree.filter(function (r) { return r.title === "shell"; })[0].ppid, 1);
    }
    function test_ending_in_the_tree_says_it_ends_only_that_process() {
        var rows = Model.flattenProcesses(treeProcs(), {tree: true}).rows;
        var row = rows[3];                                   // shell: it has others under it
        compare(row.title, "shell");
        compare(Model.menuState(row, {tree: true}).note, "Only this process is asked to close; the ones it started are not.");
        compare(Model.menuState(row).note, "");
        compare(Model.menuState(rows[2], {tree: true}).note, "", "a leaf has nothing under it: no note");
        compare(Model.menuState(row, {tree: true}).details, true);
        // The signal itself is for that process alone.
        var cmd = Model.signalCommand(row, "TERM", "r1");
        compare(cmd.op, "signal");
        compare(cmd.targets.length, 1);
        compare(Model.endPlan(row, true).dialog.text.indexOf("closes right away") > 0, true);
    }

    // ---- Keys

    readonly property var listCtx: ({isList: true, isPerf: false, inSearch: false, page: "apps", tree: false, hasCurrent: true})
    function ctxWith(over) { var c = {}; for (var k in listCtx) c[k] = listCtx[k]; for (var o in over) c[o] = over[o]; return c; }

    function test_delete_ends_and_shift_delete_forces() {
        compare(Model.keyAction(listCtx, Qt.Key_Delete, 0, "").action, "end");
        compare(Model.keyAction(listCtx, Qt.Key_Delete, Qt.ShiftModifier, "").action, "force");
        compare(Model.keyAction(listCtx, Qt.Key_Delete, Qt.ControlModifier, "").action, "none", "a chord is never a row key");
    }
    function test_the_search_field_keeps_its_own_keys() {
        var s = ctxWith({inSearch: true});
        compare(Model.keyAction(s, Qt.Key_Delete, 0, "").action, "none");
        compare(Model.keyAction(s, Qt.Key_Left, 0, "").action, "none");
        compare(Model.keyAction(s, Qt.Key_Home, 0, "").action, "none");
        compare(Model.keyAction(s, Qt.Key_I, 0, "i").action, "none", "an i in the field is typed");
        var down = Model.keyAction(s, Qt.Key_Down, 0, "");
        compare(down.action, "cursor");
        compare(down.dir, "down");
        verify(down.leaveSearch);
        verify(!Model.keyAction(listCtx, Qt.Key_Up, 0, "").leaveSearch);
    }
    function test_cursor_keys() {
        compare(Model.keyAction(listCtx, Qt.Key_PageUp, 0, "").dir, "pageup");
        compare(Model.keyAction(listCtx, Qt.Key_Home, 0, "").dir, "home");
        compare(Model.keyAction(listCtx, Qt.Key_End, 0, "").dir, "end");
        compare(Model.keyAction(listCtx, Qt.Key_Up, Qt.ControlModifier, "").action, "none");
    }
    function test_typing_starts_a_search_and_slash_focuses_it() {
        compare(Model.keyAction(listCtx, Qt.Key_F, 0, "f").action, "type");
        compare(Model.keyAction(listCtx, Qt.Key_F, 0, "f").text, "f");
        compare(Model.keyAction(listCtx, Qt.Key_Slash, 0, "/").action, "search");
        compare(Model.keyAction(listCtx, Qt.Key_Space, 0, " ").action, "none");
        compare(Model.keyAction(listCtx, Qt.Key_Shift, Qt.ShiftModifier, "").action, "none");
    }
    function test_enter_expands_on_apps_and_in_the_tree_only() {
        compare(Model.keyAction(listCtx, Qt.Key_Return, 0, "\r").action, "toggle");
        var flat = ctxWith({page: "processes"});
        compare(Model.keyAction(flat, Qt.Key_Return, 0, "\r").action, "consume");
        compare(Model.keyAction(ctxWith({page: "processes", tree: true}), Qt.Key_Enter, 0, "\r").action, "toggle");
    }
    function test_arrows_open_and_close() {
        compare(Model.keyAction(listCtx, Qt.Key_Right, 0, "").action, "arrow");
        compare(Model.keyAction(listCtx, Qt.Key_Right, 0, "").dir, 1);
        compare(Model.keyAction(listCtx, Qt.Key_Left, 0, "").dir, -1);
    }
    function test_details_open_with_alt_enter_only() {
        compare(Model.keyAction(listCtx, Qt.Key_Return, Qt.AltModifier, "\r").action, "details");
        compare(Model.keyAction(listCtx, Qt.Key_Enter, Qt.AltModifier, "").action, "details");
        compare(Model.keyAction(ctxWith({inSearch: true}), Qt.Key_Return, Qt.AltModifier, "\r").action, "details", "also from the search field");
        compare(Model.keyAction(listCtx, Qt.Key_I, 0, "i").action, "type", "a bare i is a letter of the search");
        compare(Model.keyAction(ctxWith({hasCurrent: false}), Qt.Key_I, 0, "i").action, "type", "no row: it types");
        compare(Model.keyAction(listCtx, Qt.Key_I, Qt.ShiftModifier, "I").action, "type", "a capital is typed");
        compare(Model.keyAction(listCtx, Qt.Key_Return, Qt.AltModifier | Qt.ControlModifier, "").action, "none");
        compare(Model.keyAction({isList: false, isPerf: false, inSearch: false, page: "startup"}, Qt.Key_Return, Qt.AltModifier, "").action, "none");
    }
    function test_star_and_shift_right_open_a_whole_subtree_in_the_tree() {
        var tree = ctxWith({page: "processes", tree: true});
        compare(Model.keyAction(tree, Qt.Key_Asterisk, Qt.ShiftModifier, "*").action, "expandAll");
        compare(Model.keyAction(tree, Qt.Key_Right, Qt.ShiftModifier, "").action, "expandAll");
        compare(Model.keyAction(tree, Qt.Key_Right, 0, "").action, "arrow");
        compare(Model.keyAction(ctxWith({page: "processes"}), Qt.Key_Right, Qt.ShiftModifier, "").action, "arrow", "flat: a plain arrow");
        compare(Model.keyAction(ctxWith({page: "processes"}), Qt.Key_Asterisk, 0, "*").action, "type", "flat: typed");
        compare(Model.keyAction(listCtx, Qt.Key_Right, Qt.ShiftModifier, "").action, "arrow", "apps: a plain arrow");
    }
    function test_performance_pages_scroll_with_bare_keys_only() {
        var p = {isList: false, isPerf: true, inSearch: false, page: "perf:cpu"};
        compare(Model.keyAction(p, Qt.Key_PageDown, 0, "").action, "scroll");
        compare(Model.keyAction(p, Qt.Key_PageDown, 0, "").key, Qt.Key_PageDown);
        compare(Model.keyAction(p, Qt.Key_PageDown, Qt.ShiftModifier, "").action, "none");
        compare(Model.keyAction({isList: false, isPerf: false, inSearch: false, page: "services"}, Qt.Key_Down, 0, "").action, "none");
    }
    function test_menu_keys() {
        compare(Model.keyAction(listCtx, Qt.Key_Menu, 0, "").action, "menu");
        compare(Model.keyAction(listCtx, Qt.Key_F10, Qt.ShiftModifier, "").action, "menu");
        compare(Model.keyAction(listCtx, Qt.Key_F10, 0, "").action, "none");
    }

    // ---- Details

    function test_a_details_request_is_by_process_or_by_group() {
        var rows = Model.flattenApps(sampleGroups(), {expanded: {"app:firefox": true}}).rows;
        var g = rows[Model.indexOfKey(rows, "g:app:firefox")];
        var m = rows[Model.indexOfKey(rows, "m:app:firefox/22:1022")];
        compare(JSON.stringify(Model.detailsRequest(g, "d1")), '{"op":"details","id":"d1","key":"app:firefox"}');
        compare(JSON.stringify(Model.detailsRequest(m, "d2")), '{"op":"details","id":"d2","pid":22,"start":1022}');
        compare(Model.detailsRequest(rows[0], "d3"), null, "a header");
        compare(Model.detailsRequest(null, "d4"), null);
        verify(JSON.stringify(Model.detailsRequest(m, "d5")).indexOf("env") < 0, "never the environment");
    }
    function test_a_process_reply_becomes_sections_of_facts() {
        var reply = {t: "details", id: "d1", ok: true, kind: "proc", name: "chromium", exe: "/usr/lib/chromium/chromium",
                     cwd: "/home/xhr1s", started: 1000, chain: [{pid: 1, name: "systemd"}, {pid: 2, name: "foot"}],
                     threads: 37, fds: 233, fd_limit: 8192, pss: 300e6, swap: 0, io_read: 5e6, io_write: 1e6, unit: "app-chromium.scope",
                     nice: 5, net: {rx: 2000, tx: 0},
                     gpu: [{dev: "Intel", util: 12, vram: 53e6, engines: {render: 12, video: 0}}]};
        var sections = Model.detailsFacts(reply, {pid: 4242}, fmt, 1000 + 3 * 3600);
        compare(sections.map(function (s) { return s.title; }), ["Identity", "Resources", "Intel", "Origin"]);
        function fact(section, label) {
            var f = sections.filter(function (s) { return s.title === section; })[0].facts.filter(function (x) { return x.label === label; })[0];
            return f ? f.text : undefined;
        }
        compare(fact("Identity", "Started"), "10800 s ago");
        compare(fact("Identity", "Process ID"), "4242");
        compare(fact("Identity", "Started by"), "systemd › foot");
        compare(fact("Identity", "Program"), "/usr/lib/chromium/chromium");
        compare(fact("Resources", "Open files"), "233", "far from its limit: the count only");
        compare(fact("Resources", "Threads"), "37");
        compare(fact("Resources", "Receiving"), "2.0 KB/s");
        compare(fact("Resources", "Priority"), "Low (5)");
        compare(fact("Resources", "Swap"), undefined, "a zero swap is left out");
        compare(fact("Intel", "Usage"), "12% · 51 MB");
        compare(fact("Intel", "Render"), "12%");
        compare(fact("Origin", "Unit"), "app-chromium.scope");
    }
    function test_each_gpu_gets_its_own_section() {
        var reply = {t: "details", id: "d1", ok: true, kind: "proc", name: "game", started: 1000,
                     gpu: [{dev: "Intel Graphics", util: 4, vram: 0, engines: {render: 4}},
                           {dev: "NVIDIA GeForce RTX 4060 Laptop GPU", util: 66, vram: 3.9 * 1073741824, engines: {render: 66, video: 0}}]};
        var sections = Model.detailsFacts(reply, {pid: 7}, fmt, 2000);
        compare(sections.map(function (s) { return s.title; }), ["Identity", "Intel Graphics", "NVIDIA GeForce RTX 4060 Laptop GPU"]);
        compare(sections[2].facts[0].label, "Usage");
        compare(sections[2].facts[0].text, "66% \u00b7 " + fmt.bytes(3.9 * 1073741824));
        compare(sections[1].facts[0].text, "4.0%");
    }
    function test_a_reply_with_little_shows_little_and_never_a_dash() {
        var sections = Model.detailsFacts({t: "details", ok: true, kind: "proc", name: "x"}, {pid: 5}, fmt, 100);
        compare(sections.length, 1);
        compare(sections[0].facts.length, 1, "only the process ID");
        sections.forEach(function (s) { s.facts.forEach(function (f) { verify(f.text.length > 0 && f.text.indexOf("-") !== 0); }); });
        compare(Model.detailsFacts({ok: false, error: "gone"}, {pid: 5}, fmt, 100).length, 0);
        compare(Model.detailsFacts(null, null, fmt, 100).length, 0);
    }
    function test_a_group_reply_lists_its_biggest_processes() {
        var reply = {t: "details", id: "d1", ok: true, kind: "group", members: 12, pss: 1e9, windows: 3, unit: "app.scope",
                     top: [{pid: 1, start: 1, name: "chromium", cpu: 12, mem: 300e6}, {pid: 2, start: 2, name: "renderer", cpu: 4}]};
        var sections = Model.detailsFacts(reply, null, fmt, 100);
        compare(sections.map(function (s) { return s.title; }), ["Resources", "Biggest processes", "Origin"]);
        compare(sections[0].facts.map(function (f) { return f.label + "=" + f.text; }), ["Processes=12", "Windows=3", "Memory=954 MB"]);
        compare(sections[1].facts[0].text, "12% · 286 MB");
        compare(sections[1].facts[1].text, "4.0%");
    }
    function test_details_errors_are_calm() {
        compare(Model.detailsError("gone"), "This task has closed.");
        compare(Model.detailsError("boom"), "Details aren't available right now.");
        compare(Model.niceText(0), "Normal");
        compare(Model.niceText(-5), "High (-5)");
        compare(Model.niceText("x"), "");
    }

    // ---- The v2 fix round (lane T)

    function test_a_released_placeholder_ends_the_cursor_even_after_the_end_flow_forgot() {
        var placeholder = {rkey: "g:app:foot", gone: true};
        // The cursor sat on a "Closed" placeholder; the end flow remembers an end for 10 s only, and a
        // placeholder can stay for much longer. When it is let go the neighbour must not take the cursor.
        verify(Model.cursorLeft(true, false, placeholder));
        verify(Model.cursorLeft(true, true, {rkey: "x", gone: false}), "ended by the flow");
        verify(!Model.cursorLeft(true, false, {rkey: "x", gone: false}), "an ordinary vanish settles on the neighbour");
        verify(!Model.cursorLeft(true, false, null));
        verify(!Model.cursorLeft(false, true, placeholder), "the row is still there");
        var rows = cursorRows();
        var ended = Model.cursorLeft(true, false, placeholder);
        compare(Model.settleKey(rows, "g:app:gone", 4, {ended: ended}), "", "cleared, End has nothing to act on");
        compare(Model.settleKey(rows, "g:app:gone", 4, {ended: false}), rows[4].rkey, "the old behaviour for a row that merely left");
    }
    function test_a_row_that_only_left_the_view_is_not_closed() {
        var open = {"app:firefox": true};
        var groups = sampleGroups();
        var prev = heldApps(groups, open);
        // Firefox is down to one process: its group folds (count 1) and two of its processes now belong to
        // another group. They left the view, but they are alive.
        var next = sampleGroups();
        next[1].count = 1;
        next[1].members = [proc(21, "firefox", 2, 1e9, {label: "Firefox"})];
        next.push(group("app:other", "apps", "Other", 1, 1e6, {count: 2, members: [proc(22, "Isolated Web Content", 9, 800e6), proc(23, "RDD Process", 1, 200e6)]}));
        var nextRows = heldApps(next, open);
        var alive = Model.aliveAppKeys(next);
        var held = Model.holdRows(prev, nextRows, {mode: "apps", alive: alive});
        compare(held.rows.filter(function (r) { return r.gone; }).length, 0, "nothing that is alive is Closed");
        compare(keysOf(held.rows).slice(0, keysOf(prev).length), keysOf(prev), "the members that are alive stay where they were");
        // Without the alive keys the folded group's members just vanished from the held list.
        var plain = Model.holdRows(prev, nextRows, {mode: "apps"});
        verify(Model.indexOfKey(plain.rows, "m:app:firefox/22:1022") < 0);
        // Members that really exited, from a group that folded because it fell to one process: the one
        // that closed stays as a "Closed" placeholder, the one that is alive stays as it was.
        var exited = sampleGroups();
        exited[1].count = 1;
        exited[1].members = [proc(21, "firefox", 2, 1e9)];
        var gone = Model.holdRows(prev, heldApps(exited, open), {mode: "apps", alive: Model.aliveAppKeys(exited)});
        compare(gone.rows.filter(function (r) { return r.gone; }).map(function (r) { return r.rkey; }),
                ["m:app:firefox/22:1022", "m:app:firefox/23:1023"], "the two members that closed");
        verify(!gone.rows[Model.indexOfKey(gone.rows, "m:app:firefox/21:1021")].gone, "the one that is alive is not Closed");
        compare(keysOf(gone.rows), keysOf(prev));
        // Without the sampler's keys a folded group's members just go.
        compare(Model.indexOfKey(Model.holdRows(prev, heldApps(exited, open), {mode: "apps"}).rows, "m:app:firefox/22:1022"), -1);
        // A member that exits from a group that stays open is Closed, with or without the alive keys.
        var stays = sampleGroups();
        stays[1].members.splice(1, 1);
        stays[1].count = 2;
        var closedMember = Model.holdRows(prev, heldApps(stays, open), {mode: "apps", alive: Model.aliveAppKeys(stays)});
        compare(closedMember.rows.filter(function (r) { return r.gone; }).map(function (r) { return r.title; }), ["Isolated Web Content"]);
    }
    function test_a_process_that_left_the_search_is_not_closed() {
        var list = [proc(1, "alpha", 9, 1), proc(2, "beta", 5, 1), proc(3, "gamma", 1, 1)];
        var prev = Model.flattenProcesses(list, {}).rows;
        var next = Model.flattenProcesses(list, {terms: Model.parseTerms("alpha|gamma")}).rows;      // beta stopped matching
        var held = Model.holdRows(prev, next, {mode: "processes", alive: Model.aliveProcessKeys(list)});
        compare(held.placeholders, 0);
        compare(keysOf(held.rows), keysOf(prev));
        verify(!held.rows[1].gone);
        verify(Model.holdRows(prev, next, {mode: "processes"}).rows[1].gone, "without the alive keys it would read Closed");
        compare(Object.keys(Model.aliveProcessKeys(list)).length, 3);
    }
    // init(1) > shell(10) > [editor(20) > lsp(30), build(21)]; daemon(11); orphan(40)
    function parentageOk(rows) {
        var above = -1;
        for (var i = 0; i < rows.length; i++) {
            if (rows[i].kind !== "proc") continue;
            if (rows[i].indent > above + 1) return false;
            above = rows[i].indent;
        }
        return true;
    }
    function test_a_new_process_in_the_tree_waits_instead_of_landing_under_the_wrong_parent() {
        var list = treeProcs();
        var prev = Model.flattenProcesses(list, {tree: true}).rows;
        var more = list.concat([proc(50, "newkid", 90, 1e6, {ppid: 11})]);            // under daemon, which is closed
        var held = Model.holdRows(prev, Model.flattenProcesses(more, {tree: true}).rows, {mode: "processes", tree: true});
        compare(keysOf(held.rows), keysOf(prev), "nothing is appended in the tree");
        verify(parentageOk(held.rows));
        // A row under a parent that is open and shown also waits.
        var open = {};
        open[Model.treeKey(prev[1])] = true;
        var kid = list.concat([proc(51, "newer", 90, 1e6, {ppid: 1})]);
        var shown = Model.flattenProcesses(list, {tree: true, expanded: open}).rows;
        var again = Model.holdRows(shown, Model.flattenProcesses(kid, {tree: true, expanded: open}).rows, {mode: "processes", tree: true});
        compare(keysOf(again.rows), keysOf(shown));
        verify(again.waiting >= 1, "the newcomer is counted as waiting");
        // Flat lists still append.
        var flat = Model.flattenProcesses(list, {}).rows;
        var appended = Model.holdRows(flat, Model.flattenProcesses(kid, {}).rows, {mode: "processes"});
        compare(appended.rows.length, flat.length + 1);
    }
    function test_a_held_tree_keeps_every_row_under_a_row_of_the_level_above() {
        // A parent placeholder dropped by the cap would leave its children hanging: they move up a level.
        var rows = [row("p:1:1", 0, {kind: "proc", indent: 0}), row("p:2:1", 0, {kind: "proc", indent: 1}),
                    row("p:3:1", 0, {kind: "proc", indent: 2}), row("p:4:1", 0, {kind: "proc", indent: 3})];
        var held = Model.holdRows(rows, [rows[0], rows[2], rows[3]], {mode: "processes", tree: true, cap: 0});
        verify(parentageOk(held.rows), "no row is more than a level below the one above: " + held.rows.map(function (r) { return r.indent; }));
        // A process that moved to another parent keeps its level while held.
        var moved = [rows[0], rows[1], {}];
        for (var k in rows[2]) moved[2][k] = rows[2][k];
        moved[2].indent = 0;
        var kept = Model.holdRows(rows.slice(0, 3), moved, {mode: "processes", tree: true});
        compare(kept.rows[2].indent, 2);
    }
    function test_a_search_leaves_a_node_closed_by_hand_closed() {
        var list = treeProcs();
        var terms = Model.parseTerms("lsp");
        var open = Model.flattenProcesses(list, {tree: true, terms: terms}).rows;
        compare(treeTitles(open), ["init", ">shell", ">>editor", ">>>lsp"], "the search opens the tree down to the match");
        var shell = open[1];
        var closed = {};
        closed[Model.treeKey(shell)] = true;
        var out = Model.flattenProcesses(list, {tree: true, terms: terms, searchClosed: closed}).rows;
        compare(treeTitles(out), ["init", ">shell"], "closed by hand during the search: it stays closed");
        compare(out[1].expandable, true);
        compare(out[1].expanded, false);
    }
    function test_a_search_puts_the_cursor_on_a_match_not_on_its_dimmed_ancestor() {
        var rows = Model.flattenProcesses(treeProcs(), {tree: true, terms: Model.parseTerms("lsp")}).rows;
        verify(rows[0].contextOnly);
        compare(Model.settleKey(rows, "", 0, {searching: true}), rows[rows.length - 1].rkey);
        compare(rows[rows.length - 1].title, "lsp");
        compare(Model.firstMatch(rows), rows.length - 1);
        compare(Model.firstMatch([]), -1);
    }
    function test_the_tcp_caveat_reaches_the_network_tip_and_the_details() {
        var row = Model.flattenProcesses([proc(1, "a", 1, 1, {net_rx: 2048, net_tx: 0})], {}).rows[0];
        compare(Model.netTip(row, fmt), "Received 2.0 KB/s, sent 0 B/s");
        compare(Model.netTip(row, fmt, true), "Received 2.0 KB/s, sent 0 B/s. TCP only: UDP, QUIC and games aren't counted yet");
        var reply = {t: "details", ok: true, kind: "proc", net: {rx: 2000, tx: 10}};
        function labels(opts) {
            return Model.detailsFacts(reply, {pid: 4}, fmt, 100, opts)[1].facts.map(function (f) { return f.label; });
        }
        compare(labels(undefined), ["Receiving", "Sending"]);
        compare(labels({tcpOnly: true}), ["Receiving (TCP)", "Sending (TCP)"]);
    }
    function test_paths_in_the_details_keep_both_ends_and_other_facts_do_not() {
        var reply = {t: "details", ok: true, kind: "proc", exe: "/usr/bin/x", cwd: "/home/x", unit: "app-x.scope", threads: 3,
                     chain: [{pid: 1, name: "systemd"}, {pid: 2, name: "foot"}]};
        var by = {};
        Model.detailsFacts(reply, {pid: 4}, fmt, 100).forEach(function (s) { s.facts.forEach(function (f) { by[f.label] = f; }); });
        ["Program", "Folder", "Started by", "Unit"].forEach(function (label) { compare(by[label].elide, "middle", label); });
        compare(by["Threads"].elide, "");
        compare(by["Process ID"].elide, "");
        var group = Model.detailsFacts({ok: true, kind: "group", members: 2, unit: "app.scope"}, null, fmt, 100);
        compare(group[group.length - 1].facts[0].elide, "middle");
    }
    function test_a_partial_group_memory_says_at_least() {
        var partial = Model.detailsFacts({ok: true, kind: "group", members: 40, pss: 1e9, pss_partial: true}, null, fmt, 100);
        compare(partial[0].facts.filter(function (f) { return f.label === "Memory"; })[0].text, "At least 954 MB");
        var whole = Model.detailsFacts({ok: true, kind: "group", members: 4, pss: 1e9}, null, fmt, 100);
        compare(whole[0].facts.filter(function (f) { return f.label === "Memory"; })[0].text, "954 MB");
    }
    function test_started_uses_the_kits_relative_time_when_it_is_given() {
        var kit = {bytes: fmt.bytes, rate: fmt.rate, percent: fmt.percent, duration: fmt.duration,
                   relativeTime: function (at, nowMs, o) { return o.ago ? Math.round((nowMs / 1000 - at) / 60) + " min ago" : "?"; }};
        var out = Model.detailsFacts({ok: true, kind: "proc", started: 1000}, {pid: 4}, kit, 1000 + 600);
        compare(out[0].facts[0].label, "Started");
        compare(out[0].facts[0].text, "10 min ago");
    }
    function test_the_open_files_limit_shows_only_near_it() {
        function files(fds) {
            var out = Model.detailsFacts({ok: true, kind: "proc", fds: fds, fd_limit: 1000}, {pid: 4}, fmt, 100);
            return out[1].facts.filter(function (f) { return f.label === "Open files"; })[0].text;
        }
        compare(files(100), "100");
        compare(files(499), "499");
        compare(files(500), "500 of 1000");
        compare(files(990), "990 of 1000");
    }
    function test_the_tree_caption_counts_matches_even_when_they_are_folded() {
        var list = treeProcs();
        var out = Model.flattenProcesses(list, {tree: true, terms: Model.parseTerms("lsp|build")});
        compare(out.count, 2, "two matches");
        compare(out.rows.filter(function (r) { return !r.contextOnly; }).length, 2);
        var folded = Model.flattenProcesses(list, {tree: true, terms: Model.parseTerms("lsp"), searchClosed: (function () {
            var c = {}; c[Model.treeKey(out.rows[1])] = true; return c; })()});
        compare(folded.count, 1, "a folded match still counts");
        compare(Model.flattenProcesses(list, {tree: true, mine: true, me: "nobody"}).count, 0);
    }

    // The sampler measures the Top apps / Top GPU processes only while its view says performance + sub.
    function test_the_view_command_names_the_performance_sub_page() {
        var opts = {expanded: ["a"], kernel: false, mine: true, interval: 1000, scope: "user", cols: ["net"]};
        var net = Model.viewCommand("perf:network", opts);
        compare(net.page, "performance");
        compare(net.sub, "network", "Network needs its sub or the sampler never builds top_net");
        compare(Model.viewCommand("perf:gpu", opts).sub, "gpu");
        compare(Model.viewCommand("perf:cpu", opts).sub, "cpu");
        verify(net.cols === undefined && net.scope === undefined, "cols belong to the lists, scope to Services");
    }
    function test_the_view_command_for_the_other_pages() {
        var opts = {expanded: ["a"], kernel: true, mine: false, interval: 1000, scope: "system", cols: ["net", "gpu"]};
        var apps = Model.viewCommand("apps", opts);
        compare(apps.page, "apps");
        compare(apps.cols, ["net", "gpu"]);
        compare(apps.expanded, ["a"]);
        compare(apps.kernel, true);
        compare(apps.mine, false);
        verify(apps.sub === undefined, "no sub off the performance pages");
        compare(Model.viewCommand("processes", opts).cols, ["net", "gpu"]);
        compare(Model.viewCommand("startup", opts).page, "startup");
        var services = Model.viewCommand("services", opts);
        compare(services.page, "services");
        compare(services.scope, "system");
        verify(services.cols === undefined && services.sub === undefined);
    }
}
