import QtQuick
import QtTest
import "../../home/.local/lib/goose-taskmanager/StartupModel.js" as SM
import "../../home/.local/lib/goose-taskmanager" as TM

// The Startup and Services pages' data logic (StartupModel.js): a sampler `startup` or `services`
// message becomes GooseTableRow-ready rows (sections, status words, the Idle cost tier, start and
// schedule wording, held positions, filters, search), and a switch becomes the right command.
TestCase {
    id: tc
    name: "TaskManagerStartup"

    readonly property var fmt: ({
        bytes: function (n) { return Math.round(n / 1048576) + " MB"; },
        percent: function (x) { return (Math.round(x * 10) / 10) + "%"; }
    })
    readonly property double now: 1790000000

    function item(key, source, name, extra) {
        var o = {key: key, source: source, name: name, description: name + " description", icon: "app-window",
                 state: "running", skip_reason: "", enabled: true, can_toggle: true, lock_reason: "",
                 needs_confirm: false, confirm_text: "", controls: {start: false, stop: true, restart: true, repair: false},
                 takes_effect: "now", started_ts: now - 3600, start_offset_ms: 8000, cpu_avg_pct: 0.2, cpu_s: 10, mem: 30e6,
                 disk_read: 0, restarts: 0, result: "", next_ts: 0, last_ts: 0, source_path: "/home/xhr1s/.config/x",
                 repo_managed: true, held: false, on_login_path: false};
        for (var k in (extra || {})) o[k] = extra[k];
        return o;
    }

    function sampleMessage() {
        return {t: "startup", seq: 3, boot: {firmware: 8.1, loader: 5.9, kernel: 0.7, initrd: 56.3, userspace: 8.4, total: 79.4,
                                              session_start: now - 7200, graphical_at: now - 7198, autostart_at: now - 7198},
                items: [
            item("hypr:notify", "hyprland", "Notifications", {enabled: true, can_toggle: false, lock_reason: "Needed for notifications",
                 takes_effect: "next_login", controls: {start: false, stop: false, restart: false, repair: false}, mem: 7e6, cpu_avg_pct: 0}),
            item("hypr:wallpaper", "hyprland", "Wallpaper", {mem: 360e6, cpu_avg_pct: 4.6, can_toggle: true, takes_effect: "next_login",
                 controls: {start: false, stop: true, restart: false, repair: false}}),
            item("xdg:nm-applet.desktop", "xdg", "Network applet", {mem: 28e6, cpu_avg_pct: 0.1, unit: "app-nm-applet@autostart.service"}),
            item("xdg:bitwarden.desktop", "xdg", "Bitwarden", {state: "broken", skip_reason: "Its program is missing",
                 controls: {start: false, stop: false, restart: false, repair: true}, started_ts: 0, start_offset_ms: -1, mem: 0, cpu_avg_pct: -1}),
            item("xdg:gnome-keyring-secrets.desktop", "xdg", "Keyring", {state: "skipped", skip_reason: "Not used on this desktop",
                 enabled: false, can_toggle: false, lock_reason: "Not used on this desktop", started_ts: 0, start_offset_ms: -1}),
            item("unit:goose-agent.service", "systemd", "GoOSe agent", {unit: "goose-agent.service", needs_confirm: true,
                 confirm_text: "Super+A and notifications stop.", mem: 528e6, cpu_avg_pct: 1.6}),
            item("unit:goose-notes.service", "systemd", "Notes", {unit: "goose-notes.service", mem: 90e6, cpu_avg_pct: 0.3}),
            item("unit:xhr1s-system-backup.service", "systemd", "System backup", {unit: "xhr1s-system-backup.service", state: "failed",
                 result: "exit-code", main_status: 1, mem: 0, cpu_avg_pct: -1, enabled: false}),
            item("unit:xhr1s-system-backup.timer", "timer", "Backup timer", {unit: "xhr1s-system-backup.timer", state: "running",
                 next_ts: now + 4 * 3600, last_ts: now - 5 * 3600, mem: 0, cpu_avg_pct: -1, start_offset_ms: 2000})
        ]};
    }

    function keys(rows) { return rows.map(function (r) { return r.rkey; }); }
    function byKey(rows, key) {
        for (var i = 0; i < rows.length; i++) if (rows[i].rkey === key) return rows[i];
        return null;
    }
    function opts(extra) {
        var o = {fmt: fmt, now: now, memTotal: 32e9, home: "/home/xhr1s"};
        for (var k in (extra || {})) o[k] = extra[k];
        return o;
    }

    // ---- Sections and rows

    function test_sections_in_order_with_counts() {
        var rows = SM.startupRows(sampleMessage(), opts());
        var headers = rows.filter(function (r) { return r.kind === "header"; });
        compare(headers.map(function (h) { return h.title; }),
                ["Desktop session", "Apps and helpers", "Background services", "Scheduled"]);
        compare(headers.map(function (h) { return h.hcount; }), [2, 3, 3, 1]);
        compare(rows[0].rkey, "h:session");
        compare(rows.length, 4 + 9);
    }

    function test_empty_sections_have_no_header() {
        var msg = sampleMessage();
        msg.items = msg.items.filter(function (i) { return i.source !== "timer"; });
        var rows = SM.startupRows(msg, opts());
        verify(byKey(rows, "h:scheduled") === null);
    }

    function test_no_message_no_rows() {
        compare(SM.startupRows(null, opts()).length, 0);
        compare(SM.startupRows({t: "startup", items: []}, opts()).length, 0);
        compare(SM.servicesRows(undefined, opts()).length, 0);
    }

    function test_junk_items_are_skipped() {
        var rows = SM.startupRows({items: [null, 4, "x", {name: "no key"}, item("xdg:a.desktop", "xdg", "A")]}, opts());
        compare(keys(rows), ["h:apps", "i:xdg:a.desktop"]);
    }

    function test_every_row_has_every_field_with_one_type() {
        var rows = SM.startupRows(sampleMessage(), opts());
        var blank = SM.blankRow();
        for (var i = 0; i < rows.length; i++)
            for (var k in blank) {
                verify(k in rows[i], "missing " + k + " in " + rows[i].rkey);
                compare(typeof rows[i][k], typeof blank[k], k + " in " + rows[i].rkey);
            }
    }

    // ---- Status

    function test_routine_states_are_plain_text_and_exceptions_are_badges() {
        var rows = SM.startupRows(sampleMessage(), opts());
        var running = byKey(rows, "i:unit:goose-notes.service");
        compare(running.statusText, "Running");
        compare(running.statusBadge, false);
        compare(running.statusTone, "neutral");
        compare(running.statusDot, false);
        compare(running.statusIcon, "");
        var failed = byKey(rows, "i:unit:xhr1s-system-backup.service");
        compare(failed.statusText, "Failed");
        compare(failed.statusBadge, true);
        compare(failed.statusTone, "danger");
        compare(failed.statusIcon, "circle-alert");
        var broken = byKey(rows, "i:xdg:bitwarden.desktop");
        compare(broken.statusText, "Broken");
        compare(broken.statusBadge, true);
        compare(broken.statusTone, "warning");
        compare(broken.statusIcon, "triangle-alert");
        var skipped = byKey(rows, "i:xdg:gnome-keyring-secrets.desktop");
        compare(skipped.statusText, "Skipped");
        compare(skipped.statusBadge, false);
        var timer = byKey(rows, "i:unit:xhr1s-system-backup.timer");
        compare(timer.statusText, "Scheduled");
        compare(timer.statusBadge, false);
        compare(SM.statusFor("exited", "systemd", "exited").badge, false);
        compare(SM.statusFor("stopped", "systemd", "dead").badge, false);
        compare(SM.statusFor("running", "systemd", "listening").badge, false);
        var restarting = SM.statusFor("running", "systemd", "auto-restart");
        compare(restarting.badge, true);
        compare(restarting.tone, "warning");
        compare(restarting.icon, "refresh-cw");
    }

    function test_failed_and_broken_do_not_share_an_icon() {
        verify(SM.statusFor("failed", "systemd", "").icon !== SM.statusFor("broken", "xdg", "").icon);
    }

    function test_a_status_is_never_only_a_colour() {
        var rows = SM.startupRows(sampleMessage(), opts());
        for (var i = 0; i < rows.length; i++) {
            var r = rows[i];
            if (r.kind === "header") continue;
            verify(r.statusText.length > 0, r.rkey);
            if (r.statusTone !== "neutral")
                verify(r.statusIcon !== "" || r.statusDot, r.rkey + " tone without a mark");
            if (r.statusBadge)
                verify(r.statusIcon !== "" && r.statusTone !== "neutral", r.rkey + " badge without its mark and tone");
        }
    }

    function test_service_substates() {
        compare(SM.statusFor("running", "systemd", "auto-restart").text, "Restarting");
        compare(SM.statusFor("running", "systemd", "listening").text, "Listening");
        compare(SM.statusFor("exited", "systemd", "exited").text, "Finished");
        compare(SM.statusFor("weird", "systemd", "").text, "");
    }

    // ---- Subtitles, tips and cost

    function test_subtitle_says_why_when_skipped_or_broken() {
        var rows = SM.startupRows(sampleMessage(), opts());
        compare(byKey(rows, "i:xdg:bitwarden.desktop").sub, "Its program is missing");
        compare(byKey(rows, "i:xdg:gnome-keyring-secrets.desktop").sub, "Not used on this desktop");
        compare(byKey(rows, "i:unit:goose-notes.service").sub, "Notes description");
    }

    function test_timer_subtitle_says_when() {
        var rows = SM.startupRows(sampleMessage(), opts());
        compare(byKey(rows, "i:unit:xhr1s-system-backup.timer").sub, "Runs in 4 h, last ran 5 h ago");
    }

    function test_relative_time_wording() {
        compare(SM.relativeText(now + 30, now), "in under a minute");
        compare(SM.relativeText(now - 20, now), "just now");
        compare(SM.relativeText(now + 600, now), "in 10 min");
        compare(SM.relativeText(now - 2 * 86400, now), "2 d ago");
        compare(SM.relativeText(0, now), "");
        compare(SM.relativeText(now, 0), "");
    }

    function test_start_offsets() {
        compare(SM.offsetText(400), "+0.4 s");
        compare(SM.offsetText(2000), "+2 s");
        compare(SM.offsetText(8400), "+8.4 s");
        compare(SM.offsetText(12000), "+12 s");
        compare(SM.offsetText(64000), "+1 min 4 s");
        compare(SM.offsetText(180000), "+3 min");
        compare(SM.offsetText(-1), "");
        compare(SM.offsetText(NaN), "");
        compare(SM.offsetText(undefined), "");
    }

    function test_started_cell_prefers_the_offset_then_the_clock() {
        var rows = SM.startupRows(sampleMessage(), opts());
        compare(byKey(rows, "i:unit:goose-notes.service").startText, "+8 s");
        var late = SM.startupRows({items: [item("unit:x.service", "systemd", "X", {unit: "x.service", start_offset_ms: -1})]}, opts());
        verify(/^\d\d:\d\d$/.test(late[1].startText), late[1].startText);
        var stopped = SM.startupRows({items: [item("unit:x.service", "systemd", "X", {unit: "x.service", state: "stopped", start_offset_ms: -1, started_ts: 0})]}, opts());
        compare(stopped[1].startText, "");
    }

    function test_a_late_start_says_the_clock_time_not_hours() {
        var late = SM.startupRows({items: [item("hypr:quickshell-shell", "hyprland", "Shell", {start_offset_ms: 27820705, started_ts: now - 3000})]}, opts());
        verify(/^\d\d:\d\d$/.test(late[1].startText), late[1].startText);
        var soon = SM.startupRows({items: [item("hypr:quickshell-shell", "hyprland", "Shell", {start_offset_ms: 299000})]}, opts());
        compare(soon[1].startText, "+4 min 59 s");
    }

    function test_a_timer_started_cell_is_its_next_run() {
        var rows = SM.startupRows(sampleMessage(), opts());
        var t = byKey(rows, "i:unit:xhr1s-system-backup.timer");
        compare(t.startText, "in 4 h");
        compare(t.sortStart, now + 4 * 3600);
        verify(t.tip.indexOf("Runs in 4 h, last ran 5 h ago") >= 0, t.tip);
    }

    function test_a_timer_that_is_due_says_soon() {
        var msg = {items: [item("unit:t.timer", "timer", "T", {unit: "t.timer", state: "running", next_ts: now - 600, last_ts: now - 3600 * 12, mem: 0, cpu_avg_pct: -1})]};
        var t = SM.startupRows(msg, opts())[1];
        compare(t.startText, "soon");
        compare(t.sub, "Runs soon, last ran 12 h ago");
    }

    function test_the_samplers_cost_tier_wins_over_the_local_rule() {
        var rows = SM.startupRows({items: [item("unit:a.service", "systemd", "A", {unit: "a.service", cpu_avg_pct: 0.1, mem: 1e6, cost_tier: "high"}),
                                           item("unit:b.service", "systemd", "B", {unit: "b.service", cpu_avg_pct: 9, mem: 1e9, cost_tier: "low"}),
                                           item("unit:c.service", "systemd", "C", {unit: "c.service", cost_tier: "bogus", cpu_avg_pct: 0.1, mem: 1e6})]}, opts());
        compare(byKey(rows, "i:unit:a.service").costText, "High");
        compare(byKey(rows, "i:unit:b.service").costText, "Low");
        compare(byKey(rows, "i:unit:c.service").costText, "");
    }

    function test_the_tip_says_disk_reads() {
        var rows = SM.startupRows({items: [item("unit:a.service", "systemd", "A", {unit: "a.service", disk_read: 329056256})]}, opts());
        verify(rows[1].tip.indexOf("Read 314 MB from disk since it started") >= 0, rows[1].tip);
    }

    function test_cost_tier_thresholds() {
        compare(SM.costTier(2, 0), "High");
        compare(SM.costTier(0, 400e6), "High");
        compare(SM.costTier(0.5, 0), "Medium");
        compare(SM.costTier(0, 100e6), "Medium");
        compare(SM.costTier(0.4, 99e6), "Low");
        compare(SM.costTier(NaN, NaN), "");
        compare(SM.costTier(undefined, undefined), "");
    }

    function test_cost_cells_are_text_steps_not_heat() {
        var rows = SM.startupRows(sampleMessage(), opts());
        var wallpaper = byKey(rows, "i:hypr:wallpaper");
        compare(wallpaper.costText, "High");
        verify(!("costHeat" in wallpaper), "no heat block for the Idle cost");
        compare(wallpaper.cpuText, "4.6%");
        compare(wallpaper.memText, "343 MB");
        verify(Math.abs(wallpaper.memHeat - 360e6 / 32e9) < 1e-9);
        var agent = byKey(rows, "i:unit:goose-agent.service");
        compare(agent.costText, "High");
        compare(byKey(rows, "i:unit:goose-notes.service").costText, "Low");
    }

    function test_cpu_is_a_share_of_the_whole_machine() {
        // 6.4% of one core on a 16-core machine is 0.4% of the machine; the tier still rates the one-core figure.
        var msg = {items: [item("unit:a.service", "systemd", "A", {unit: "a.service", cpu_avg_pct: 6.4, mem: 1e6})]};
        var one = SM.startupRows(msg, opts())[1];
        compare(one.cpuText, "6.4%");
        var row = SM.startupRows(msg, opts({ncpu: 16}))[1];
        compare(row.cpuText, "0.4%");
        verify(Math.abs(row.cpuHeat - 0.004) < 1e-9);
        compare(row.sortCpu, 0.4);
        compare(row.costText, "High");
        compare(SM.startupRows(msg, opts({ncpu: 0}))[1].cpuText, "6.4%");
        compare(SM.startupRows(msg, opts({ncpu: "x"}))[1].cpuText, "6.4%");
    }

    function test_unknown_figures_are_empty_never_a_dash() {
        var rows = SM.startupRows(sampleMessage(), opts());
        var broken = byKey(rows, "i:xdg:bitwarden.desktop");
        compare(broken.cpuText, "");
        compare(broken.memText, "");
        compare(broken.costText, "");
        compare(broken.startText, "");
        var failed = byKey(rows, "i:unit:xhr1s-system-backup.service");
        compare(failed.costText, "");
        for (var i = 0; i < rows.length; i++) {
            var r = rows[i];
            verify(r.cpuText.indexOf("NaN") < 0 && r.cpuText !== "-" && r.cpuText !== "\u2014", r.rkey);
            verify(r.memText.indexOf("NaN") < 0 && r.memText !== "-", r.rkey);
        }
    }

    function test_timers_have_no_idle_cost() {
        var rows = SM.startupRows(sampleMessage(), opts());
        compare(byKey(rows, "i:unit:xhr1s-system-backup.timer").costText, "");
    }

    function test_tip_explains_cost_and_never_says_startup_impact() {
        var rows = SM.startupRows(sampleMessage(), opts());
        for (var i = 0; i < rows.length; i++) {
            verify(rows[i].tip.toLowerCase().indexOf("startup impact") < 0);
            verify(rows[i].title.toLowerCase().indexOf("startup impact") < 0);
        }
        var tip = byKey(rows, "i:hypr:wallpaper").tip;
        verify(tip.indexOf("Idle cost high") >= 0, tip);
        verify(tip.indexOf("not a measure of startup time") >= 0, tip);
    }

    function test_tip_shortens_the_home_path_and_says_held_and_failure() {
        var msg = {items: [item("unit:a.service", "systemd", "A", {unit: "a.service", held: true, state: "failed", result: "exit-code",
                                 main_status: 3, source_path: "/home/xhr1s/.config/systemd/user/a.service"})]};
        var tip = SM.startupRows(msg, opts())[1].tip;
        verify(tip.indexOf("~/.config/systemd/user/a.service") >= 0, tip);
        verify(tip.indexOf("/home/xhr1s") < 0, tip);
        verify(tip.indexOf("Kept off when GoOSe is updated") >= 0, tip);
        verify(tip.indexOf("It stopped with: exit-code") >= 0, tip);
        verify(tip.indexOf("Exit code 3") >= 0, tip);
    }

    // ---- The switch

    function test_locked_rows_keep_the_samplers_reason() {
        var rows = SM.startupRows(sampleMessage(), opts());
        var notify = byKey(rows, "i:hypr:notify");
        compare(notify.canToggle, false);
        compare(notify.locked, true);
        compare(notify.lockReason, "Needed for notifications");
        var bare = SM.startupRows({items: [item("unit:z.service", "systemd", "Z", {unit: "z.service", can_toggle: false, lock_reason: ""})]}, opts())[1];
        compare(bare.lockReason, "Can't be changed here");
    }

    function test_a_reason_to_be_locked_never_gets_a_switch() {
        // The sampler's captured shape: a session unit with a lock_reason that still says can_toggle.
        var msg = {t: "services", scope: "user", units: [
            item("unit:dbus-broker.service", "systemd", "D-Bus", {unit: "dbus-broker.service", can_toggle: true, lock_reason: "Needed to start apps"}),
            item("unit:pipewire.service", "systemd", "PipeWire", {unit: "pipewire.service", can_toggle: true, lock_reason: "Needed for sound"}),
            item("unit:goose-notes.service", "systemd", "Notes", {unit: "goose-notes.service"})]};
        var rows = SM.servicesRows(msg, opts({scope: "user"}));
        for (var i = 0; i < rows.length; i++) {
            if (rows[i].kind === "header") continue;
            if (rows[i].lockReason !== "")
                compare(rows[i].locked, true, rows[i].rkey + " has a reason to be locked and so no switch");
        }
        compare(byKey(rows, "s:unit:dbus-broker.service").locked, true);
        compare(byKey(rows, "s:unit:goose-notes.service").locked, false);
        var req = SM.toggleRequest(byKey(rows, "s:unit:dbus-broker.service"), true, "x", true);
        compare(req.send, false);
        compare(req.command, null);
        compare(req.reason, "Needed to start apps");
    }

    function test_a_repairable_row_is_not_locked_and_a_broken_one_says_why() {
        var rows = SM.startupRows(sampleMessage(), opts());
        var broken = byKey(rows, "i:xdg:bitwarden.desktop");
        compare(broken.canRepair, true);
        compare(broken.locked, false);
        compare(broken.skipReason, "Its program is missing");
        // Even a repairable row the sampler also gave a reason keeps Repair, not a lock.
        var both = SM.startupRows({items: [item("xdg:b.desktop", "xdg", "B", {state: "broken", can_toggle: false, lock_reason: "x",
                                      controls: {start: false, stop: false, restart: false, repair: true}})]}, opts())[1];
        compare(both.locked, false);
    }

    function test_on_demand_units_say_so() {
        var rows = SM.servicesRows({scope: "user", units: [item("unit:pipewire.service", "systemd", "PipeWire",
            {unit: "pipewire.service", enabled: false, can_toggle: false, starts: "on_demand", lock_reason: "Starts when needed, through pipewire.socket"})]}, opts());
        compare(rows[1].onDemand, true);
        compare(rows[1].locked, true);
        compare(rows[1].lockReason, "Starts when needed, through pipewire.socket");
        compare(SM.blankRow().onDemand, false);
    }

    function test_start_is_not_offered_for_a_unit_that_already_finished() {
        var msg = {items: [item("unit:utility.service", "systemd", "Utility", {unit: "utility.service", state: "exited",
                                 controls: {start: true, stop: false, restart: false, repair: false}}),
                           item("unit:other.service", "systemd", "Other", {unit: "other.service", state: "stopped",
                                 controls: {start: true, stop: false, restart: false, repair: false}})]};
        var rows = SM.startupRows(msg, opts());
        compare(byKey(rows, "i:unit:utility.service").canStart, false);
        compare(byKey(rows, "i:unit:other.service").canStart, true);
    }

    function test_the_copied_path_is_absolute_and_the_shown_one_short() {
        var row = SM.startupRows({items: [item("unit:a.service", "systemd", "A", {unit: "a.service",
                                     source_path: "/home/xhr1s/.config/systemd/user/a.service"})]}, opts())[1];
        compare(row.sourcePath, "~/.config/systemd/user/a.service");
        compare(row.sourceAbs, "/home/xhr1s/.config/systemd/user/a.service");
    }

    function test_switch_label_names_the_item() {
        var rows = SM.startupRows(sampleMessage(), opts());
        compare(byKey(rows, "i:unit:goose-notes.service").switchLabel, "Start Notes at login");
    }

    function test_optimistic_state_overrides_and_marks_busy() {
        var rows = SM.startupRows(sampleMessage(), opts({optimistic: {"unit:goose-notes.service": false}, pending: {"unit:goose-notes.service": true}}));
        var row = byKey(rows, "i:unit:goose-notes.service");
        compare(row.enabled, false);
        compare(row.busy, true);
        compare(byKey(rows, "i:unit:goose-agent.service").busy, false);
    }

    function test_toggle_request_plain() {
        var row = byKey(SM.startupRows(sampleMessage(), opts()), "i:unit:goose-notes.service");
        var req = SM.toggleRequest(row, false, "st-1");
        compare(req.send, true);
        compare(req.ask, false);
        compare(req.command, {op: "autostart_set", id: "st-1", key: "unit:goose-notes.service", enabled: false});
    }

    function test_toggle_request_asks_before_turning_off_a_confirm_item() {
        var row = byKey(SM.startupRows(sampleMessage(), opts()), "i:unit:goose-agent.service");
        var off = SM.toggleRequest(row, false, "st-2");
        compare(off.ask, true);
        compare(off.send, false);
        compare(off.command.enabled, false);
        // Turning it on needs no question.
        var on = SM.toggleRequest(row, true, "st-3");
        compare(on.ask, false);
        compare(on.send, true);
    }

    function test_toggle_request_of_a_locked_row_sends_nothing() {
        var row = byKey(SM.startupRows(sampleMessage(), opts()), "i:hypr:notify");
        var req = SM.toggleRequest(row, false, "st-4");
        compare(req.send, false);
        compare(req.ask, false);
        compare(req.command, null);
        compare(req.reason, "Needed for notifications");
        compare(SM.toggleRequest(null, true, "x").send, false);
        compare(SM.toggleRequest(SM.headerRow("a", "A", 1), true, "x").send, false);
    }

    function test_services_switch_uses_the_unit_ops() {
        var msg = {t: "services", scope: "user", units: [item("unit:goose-notes.service", "systemd", "Notes", {unit: "goose-notes.service"})]};
        var row = SM.servicesRows(msg, opts({scope: "user"}))[1];
        var req = SM.toggleRequest(row, false, "sv-1", true);
        compare(req.command, {op: "unit_action", id: "sv-1", unit: "goose-notes.service", action: "disable", now: false});
        compare(SM.toggleRequest(row, true, "sv-2", true).command.action, "enable");
    }

    function test_toggle_words() {
        var rows = SM.startupRows(sampleMessage(), opts());
        compare(SM.toggledText(byKey(rows, "i:hypr:wallpaper"), false), "Turned off Wallpaper. It takes effect at next login.");
        compare(SM.toggledText(byKey(rows, "i:unit:goose-notes.service"), true), "Turned on Notes.");
    }

    function test_error_wording_covers_the_codes() {
        var codes = ["static", "broken", "needs_admin", "global", "held_failed", "no_repair", "locked", "protected", "gone", "failed", "bad_target"];
        for (var i = 0; i < codes.length; i++)
            verify(SM.errorReason(codes[i]) !== "Something went wrong", codes[i]);
        compare(SM.errorReason("whatever"), "Something went wrong");
        compare(SM.errorReason(undefined), "Something went wrong");
        compare(SM.actionFailed("stop", "Notes", "locked"), "Couldn't stop Notes: It is part of your desktop session");
        compare(SM.actionDone("restart", "Notes"), "Restarted Notes");
        compare(SM.errorReason("global"), "It is turned on for every user; changing it needs administrator access");
    }

    function test_gone_depends_on_the_action() {
        compare(SM.errorReason("gone", "stop"), "It isn't running");
        compare(SM.errorReason("gone", "stop_scope"), "It isn't running");
        compare(SM.errorReason("gone", "start"), "It no longer exists");
        compare(SM.errorReason("gone", "enable"), "It no longer exists");
        compare(SM.errorReason("gone", "disable"), "It no longer exists");
        compare(SM.errorReason("gone", "repair"), "It no longer exists");
        compare(SM.actionFailed("start", "Notes", "gone"), "Couldn't start Notes: It no longer exists");
    }

    function test_a_refusal_points_at_the_log_and_shows_the_systems_words() {
        compare(SM.errorReason("failed", "restart"), "It didn't restart; Show log has the reason");
        compare(SM.actionFailed("restart", "Notes", "failed"), "Couldn't restart Notes. Show log has the reason.");
        compare(SM.actionFailed("restart", "Notes", "failed", "Job timed out"), "Couldn't restart Notes. Show log has the reason. (Job timed out)");
        compare(SM.actionFailed("disable", "Notes", "global"),
                "Couldn't turn off Notes: It is turned on for every user; changing it needs administrator access");
        verify(SM.actionFailed("stop", "N", "failed", new Array(200).join("x")).length < 100, "a long detail is left out");
    }

    // ---- The questions

    function test_turning_off_says_it_keeps_running_and_when_it_stops_applying() {
        var row = byKey(SM.startupRows(sampleMessage(), opts()), "i:unit:goose-agent.service");
        row.confirmText = "Super+A, notifications and scheduled work don't run";
        var words = SM.confirmCopy(row, "disable");
        compare(words.title, "Don't start GoOSe agent at login?");
        compare(words.text, "GoOSe agent keeps running now. From your next login, Super+A, notifications and scheduled work don't run.");
        compare(words.acceptText, "Turn off");
        compare(words.tone, "destructive");
        // A consequence that is a plain sentence goes after a comma in lower case.
        row.confirmText = "Every running container stops.";
        compare(SM.confirmCopy(row, "disable").text, "GoOSe agent keeps running now. From your next login, every running container stops.");
    }

    function test_stop_and_restart_have_their_own_words() {
        var row = byKey(SM.startupRows(sampleMessage(), opts()), "i:unit:goose-agent.service");
        row.confirmText = "Every running container stops.";
        var stop = SM.confirmCopy(row, "stop");
        compare(stop.title, "Stop GoOSe agent?");
        compare(stop.text, "Every running container stops until you start it again or log in.");
        compare(stop.acceptText, "Stop");
        row.unit = "other.service";
        var restart = SM.confirmCopy(row, "restart");
        compare(restart.title, "Restart GoOSe agent?");
        compare(restart.text, "It stops for a moment and starts again.");
        compare(restart.tone, "primary");
        compare(restart.iconName, "refresh-cw");
        row.unit = "goose-agent.service";
        compare(SM.confirmCopy(row, "restart").text, "It stops for a moment and starts again. Running agent work stops.");
    }

    function test_an_unknown_reason_never_says_turn_it_off_anyway() {
        var row = byKey(SM.startupRows(sampleMessage(), opts()), "i:unit:goose-notes.service");
        row.confirmText = "";
        for (var action of ["disable", "stop", "restart"]) {
            var words = SM.confirmCopy(row, action);
            verify(words.text.indexOf("Turn it off anyway") < 0, words.text);
            verify(words.title.indexOf("this item") < 0, words.title);
            verify(words.title.indexOf("Notes") >= 0, words.title);
        }
        verify(SM.confirmCopy(row, "stop").text.indexOf("GoOSe doesn't know what relies on this.") === 0);
    }

    // ---- The flow: requests in flight

    Component { id: flowComponent; TM.StartupLogic { testMode: true } }

    property var sent: []
    property var toasts: []
    function makeFlow() {
        sent = []; toasts = [];
        var f = createTemporaryObject(flowComponent, tc);
        f.sender = function (command) { tc.sent.push(command); return "id-" + tc.sent.length; };
        f.toast.connect(function (text, tone) { tc.toasts.push([text, tone]); });
        return f;
    }


    function test_a_row_with_a_request_out_takes_no_second_one() {
        var f = makeFlow();
        var row = byKey(SM.startupRows(sampleMessage(), opts()), "i:unit:goose-notes.service");
        f.toggle(row, false);
        compare(sent.length, 1);
        // Space again (or its auto-repeat) would send the opposite toggle: nothing is sent.
        f.toggle(row, true);
        f.unitAction(row, "restart");
        compare(sent.length, 1);
        compare(sent[0].enabled, false);
        // The answer frees the row.
        f.handleResult({id: "id-1", ok: true});
        f.toggle(row, true);
        compare(sent.length, 2);
    }

    function test_a_slow_action_says_still_working_and_keeps_its_result() {
        var f = makeFlow();
        var row = byKey(SM.startupRows(sampleMessage(), opts()), "i:unit:goose-notes.service");
        f.unitAction(row, "restart");
        var at = f.requests["id-1"].at;
        f.expire(at + 20000);
        compare(toasts.length, 0);
        verify(f.answerMs >= 45000, "above the sampler's 40 s timeout");
        f.expire(at + f.answerMs + 1000);
        compare(toasts.length, 1);
        compare(toasts[0], ["Still working on Notes", "neutral"]);
        verify(!!f.requests["id-1"], "the request is kept");
        verify(!!f.pending["unit:goose-notes.service"], "the row stays busy");
        f.expire(at + f.answerMs + 2000);
        compare(toasts.length, 1, "said once");
        // The late result toasts normally.
        verify(f.handleResult({id: "id-1", ok: true}));
        compare(toasts[1], ["Restarted Notes", "success"]);
        verify(!f.pending["unit:goose-notes.service"]);
    }

    function test_no_answer_at_all_gives_up_with_a_danger_toast() {
        var f = makeFlow();
        var row = byKey(SM.startupRows(sampleMessage(), opts()), "i:unit:goose-notes.service");
        f.toggle(row, false);
        var at = f.requests["id-1"].at;
        f.expire(at + f.giveUpMs + 1);
        compare(toasts[toasts.length - 1][1], "danger");
        verify(toasts[toasts.length - 1][0].indexOf("no answer from the activity helper") >= 0);
        verify(!f.requests["id-1"]);
        verify(f.optimistic["unit:goose-notes.service"] === undefined, "the switch went back");
    }

    function test_a_toggle_the_system_never_agrees_with_says_it_didnt_change() {
        var f = makeFlow();
        var row = byKey(SM.startupRows(sampleMessage(), opts()), "i:unit:goose-notes.service");
        f.toggle(row, false);
        f.handleResult({id: "id-1", ok: true});
        var list = [{key: "unit:goose-notes.service", name: "Notes", enabled: true}];
        f.shownAt["unit:goose-notes.service"] = Date.now() - f.holdMs - 1000;
        f.reconcile(list);
        verify(f.optimistic["unit:goose-notes.service"] === undefined, "back to what the system says");
        compare(toasts[toasts.length - 1], ["Notes didn't change", "danger"]);
    }

    function test_a_failed_result_names_the_action_in_its_reason() {
        var f = makeFlow();
        var row = byKey(SM.startupRows(sampleMessage(), opts()), "i:unit:goose-notes.service");
        f.unitAction(row, "start");
        f.handleResult({id: "id-1", ok: false, error: "gone"});
        compare(toasts[0], ["Couldn't start Notes: It no longer exists", "danger"]);
        f.unitAction(row, "stop");
        f.handleResult({id: "id-2", ok: false, error: "gone"});
        compare(toasts[1], ["Couldn't stop Notes: It isn't running", "danger"]);
    }

    // ---- Sorting, held positions

    function test_default_order_is_by_name_with_failures_first() {
        var rows = SM.startupRows(sampleMessage(), opts());
        var apps = keys(rows).slice(keys(rows).indexOf("h:apps") + 1, keys(rows).indexOf("h:services"));
        // Bitwarden is broken, so it leads; then by name.
        compare(apps, ["i:xdg:bitwarden.desktop", "i:xdg:gnome-keyring-secrets.desktop", "i:xdg:nm-applet.desktop"]);
        var services = keys(rows).slice(keys(rows).indexOf("h:services") + 1, keys(rows).indexOf("h:scheduled"));
        compare(services[0], "i:unit:xhr1s-system-backup.service");
    }

    function test_sort_by_cpu_descending_puts_missing_last() {
        var rows = SM.startupRows(sampleMessage(), opts({sort: {column: "cpu", descending: true}}));
        var session = rows.slice(1, 3).map(function (r) { return r.rkey; });
        compare(session, ["i:hypr:wallpaper", "i:hypr:notify"]);
        var apps = keys(rows).slice(keys(rows).indexOf("h:apps") + 1, keys(rows).indexOf("h:services"));
        // The broken one stays first, then 0.1%, then the skipped one without a figure.
        compare(apps[0], "i:xdg:bitwarden.desktop");
        compare(apps[apps.length - 1], "i:xdg:gnome-keyring-secrets.desktop");
    }

    function test_sort_ascending_also_puts_missing_last() {
        var rows = SM.startupRows(sampleMessage(), opts({sort: {column: "mem", descending: false}}));
        var apps = keys(rows).slice(keys(rows).indexOf("h:apps") + 1, keys(rows).indexOf("h:services"));
        compare(apps[apps.length - 1], "i:xdg:gnome-keyring-secrets.desktop");
    }

    function test_sort_by_cost_orders_the_tiers() {
        var rows = SM.startupRows(sampleMessage(), opts({sort: {column: "cost", descending: true}}));
        var services = keys(rows).slice(keys(rows).indexOf("h:services") + 1, keys(rows).indexOf("h:scheduled"));
        compare(services, ["i:unit:xhr1s-system-backup.service", "i:unit:goose-agent.service", "i:unit:goose-notes.service"]);
    }

    function test_default_directions() {
        compare(SM.defaultDescending("cpu"), true);
        compare(SM.defaultDescending("mem"), true);
        compare(SM.defaultDescending("cost"), true);
        compare(SM.defaultDescending("name"), false);
        compare(SM.defaultDescending("started"), false);
    }

    function test_held_positions_keep_the_old_order_and_append_newcomers() {
        var first = SM.startupRows(sampleMessage(), opts({sort: {column: "cpu", descending: true}}));
        var rank = SM.rankMap(first);
        var msg = sampleMessage();
        // CPU changes would re-sort, a newcomer would land by its figure: held, it goes to the end of its section.
        for (var i = 0; i < msg.items.length; i++)
            if (msg.items[i].key === "hypr:notify") msg.items[i].cpu_avg_pct = 50;
        msg.items.push(item("unit:newbie.service", "systemd", "Newbie", {unit: "newbie.service", cpu_avg_pct: 90}));
        var held = SM.startupRows(msg, opts({sort: {column: "cpu", descending: true}, rank: rank}));
        compare(held.slice(1, 3).map(function (r) { return r.rkey; }), ["i:hypr:wallpaper", "i:hypr:notify"]);
        var k = keys(held);
        var services = k.slice(k.indexOf("h:services") + 1, k.indexOf("h:scheduled"));
        compare(services[services.length - 1], "i:unit:newbie.service");
        // Without the hold the same data re-sorts.
        var free = SM.startupRows(msg, opts({sort: {column: "cpu", descending: true}}));
        compare(free.slice(1, 3).map(function (r) { return r.rkey; }), ["i:hypr:notify", "i:hypr:wallpaper"]);
    }

    // ---- Search

    function test_search_filters_and_drops_empty_sections() {
        var rows = SM.startupRows(sampleMessage(), opts({terms: SM.parseTerms("bitwarden")}));
        compare(keys(rows), ["h:apps", "i:xdg:bitwarden.desktop"]);
        compare(rows[0].hcount, 1);
        compare(SM.startupRows(sampleMessage(), opts({terms: SM.parseTerms("nothing like this")})).length, 0);
    }

    function test_search_matches_the_unit_name_and_alternatives() {
        var rows = SM.startupRows(sampleMessage(), opts({terms: SM.parseTerms("goose-agent.service | notifications")}));
        compare(keys(rows).filter(function (k) { return k.indexOf("i:") === 0; }), ["i:hypr:notify", "i:unit:goose-agent.service"]);
    }

    // ---- Summaries and boot timing

    function test_captions() {
        compare(SM.startupCaption(sampleMessage()), "9 items, 6 running, 2 need attention");
        compare(SM.startupCaption({items: []}), "");
        compare(SM.startupCaption(null), "");
        var one = {items: [item("xdg:a.desktop", "xdg", "A", {state: "broken"})]};
        compare(SM.startupCaption(one), "1 item, 0 running, 1 needs attention");
    }

    function test_boot_summary() {
        var s = SM.bootSummary(sampleMessage().boot);
        compare(s.hasData, true);
        compare(s.total, "1 min 19 s");
        compare(s.phases.map(function (p) { return p.label + " " + p.text; }),
                ["Firmware 8.1 s", "Boot menu 5.9 s", "Kernel 0.7 s", "Early boot 56 s", "System services 8.4 s"]);
        // The desktop and the autostart apps landed in the same second: said once.
        compare(s.login.map(function (p) { return p.label + " " + p.text; }), ["Login to desktop 2 s"]);
        var b = sampleMessage().boot;
        b.autostart_at = b.session_start + 5;
        compare(SM.bootSummary(b).login.map(function (p) { return p.label + " " + p.text; }), ["Login to desktop 2 s", "Login to apps 5 s"]);
        compare(SM.bootSummary({total: 3, graphical_at: 5}).login.length, 0);
        compare(SM.bootSummary(null).hasData, false);
        compare(SM.bootSummary({}).hasData, false);
        compare(SM.bootSummary({total: 12}).total, "12 s");
        compare(SM.bootSummary({kernel: NaN, userspace: -3}).phases.length, 0);
    }

    function test_the_boot_headline_says_what_it_includes() {
        var b = sampleMessage().boot;
        // Without what the sampler reads (the menu's timeout, the disk password) it claims nothing extra.
        compare(SM.bootSummary(b).headline, "Last startup 1 min 19 s");
        b.grub_timeout = 5;
        b.luks = true;
        var s = SM.bootSummary(b);
        compare(s.headline, "Last startup 1 min 19 s, including the boot menu and your disk password");
        compare(s.includes, ["the boot menu", "your disk password"]);
        compare(s.phases.map(function (p) { return p.label; }),
                ["Firmware", "Boot menu", "Kernel", "Disk unlock and early boot", "System services"]);
        b.luks = false;
        compare(SM.bootSummary(b).headline, "Last startup 1 min 19 s, including the boot menu");
        b.grub_timeout = 0;
        compare(SM.bootSummary(b).headline, "Last startup 1 min 19 s");
        compare(SM.bootSummary({kernel: 2}).headline, "");
    }

    // ---- Services

    function servicesMessage(scope) {
        return {t: "services", scope: scope || "user", units: [
            item("unit:goose-agent.service", "systemd", "GoOSe agent", {unit: "goose-agent.service", sub_state: "running", pid: 1234, can_start: false, can_stop: true, can_restart: true, can_enable: true}),
            item("unit:pipewire.service", "systemd", "PipeWire", {unit: "pipewire.service", sub_state: "running", pid: 800, can_toggle: false, lock_reason: "Part of your desktop session"}),
            item("unit:docker.service", "systemd", "Docker", {unit: "docker.service", state: "stopped", sub_state: "dead", enabled: false, can_toggle: false, lock_reason: "Started by something else", can_start: true, can_stop: false, can_restart: false, mem: 0, cpu_avg_pct: -1, started_ts: 0, start_offset_ms: -1}),
            item("unit:xhr1s-system-backup.service", "systemd", "System backup", {unit: "xhr1s-system-backup.service", state: "failed", sub_state: "failed", enabled: false, mem: 0, cpu_avg_pct: -1, main_status: 1})
        ]};
    }

    function test_services_group_by_name_prefix() {
        var rows = SM.servicesRows(servicesMessage(), opts({scope: "user"}));
        compare(keys(rows), ["h:goose", "s:unit:xhr1s-system-backup.service", "s:unit:goose-agent.service",
                             "h:session", "s:unit:pipewire.service", "h:other", "s:unit:docker.service"]);
        compare(rows.filter(function (r) { return r.kind === "header"; }).map(function (r) { return r.title; }),
                ["GoOSe", "Desktop session", "Other"]);
    }

    function test_the_system_scope_groups_by_state_not_by_name() {
        var msg = servicesMessage("system");
        var rows = SM.servicesRows(msg, opts({scope: "system"}));
        compare(rows.filter(function (r) { return r.kind === "header"; }).map(function (r) { return r.title; }),
                ["Failed", "Running", "Not running"]);
        compare(keys(rows), ["h:sys-failed", "s:unit:xhr1s-system-backup.service", "h:sys-running", "s:unit:goose-agent.service",
                             "s:unit:pipewire.service", "h:sys-other", "s:unit:docker.service"]);
        // A system D-Bus is not under "Desktop session" (a user-scope group).
        verify(keys(rows).indexOf("h:session") < 0);
    }

    function test_filter_and_scope_options_for_the_header() {
        compare(SM.SCOPE_OPTIONS.map(function (o) { return o.id; }), ["user", "system"]);
        compare(SM.FILTER_OPTIONS.map(function (o) { return o.id; }), ["all", "running", "failed", "enabled"]);
        compare(SM.FILTER_OPTIONS[3].label, "Starts automatically");
    }

    function test_service_group_ids() {
        compare(SM.groupForUnit("goose-notes.service"), "goose");
        compare(SM.groupForUnit("xhr1s-clipboard.service"), "goose");
        compare(SM.groupForUnit("unit:wayland-wm@hyprland.service"), "session");
        compare(SM.groupForUnit("dbus-broker.service"), "session");
        compare(SM.groupForUnit("docker.service"), "other");
        compare(SM.groupForUnit(""), "other");
    }

    function test_services_filters() {
        var running = SM.servicesRows(servicesMessage(), opts({filter: "running"}));
        compare(keys(running).filter(function (k) { return k.indexOf("s:") === 0; }), ["s:unit:goose-agent.service", "s:unit:pipewire.service"]);
        var failed = SM.servicesRows(servicesMessage(), opts({filter: "failed"}));
        compare(keys(failed), ["h:goose", "s:unit:xhr1s-system-backup.service"]);
        var enabled = SM.servicesRows(servicesMessage(), opts({filter: "enabled"}));
        compare(keys(enabled).filter(function (k) { return k.indexOf("s:") === 0; }), ["s:unit:goose-agent.service", "s:unit:pipewire.service"]);
        compare(SM.servicesRows(servicesMessage(), opts({filter: "all"})).length, 7);
    }

    function test_services_search_and_filter_together() {
        var rows = SM.servicesRows(servicesMessage(), opts({filter: "running", terms: SM.parseTerms("pipe")}));
        compare(keys(rows), ["h:session", "s:unit:pipewire.service"]);
    }

    function test_services_rows_carry_pid_controls_and_journal() {
        var rows = SM.servicesRows(servicesMessage(), opts({scope: "user"}));
        var agent = byKey(rows, "s:unit:goose-agent.service");
        compare(agent.pidText, "1234");
        compare(agent.canStop, true);
        compare(agent.canRestart, true);
        compare(agent.canStart, false);
        compare(agent.canToggle, true);
        compare(agent.hasJournal, true);
        compare(byKey(rows, "s:unit:docker.service").canStart, true);
        compare(byKey(rows, "s:unit:docker.service").lockReason, "Started by something else");
        compare(byKey(rows, "s:unit:docker.service").statusText, "Stopped");
    }

    function test_system_services_are_read_only() {
        var rows = SM.servicesRows(servicesMessage("system"), opts({scope: "system"}));
        for (var i = 0; i < rows.length; i++) {
            if (rows[i].kind === "header") continue;
            compare(rows[i].hasJournal, false, rows[i].rkey);
        }
        // A locked system row says it starts at boot, since there is no switch to show it; "off" says nothing.
        compare(byKey(rows, "s:unit:docker.service").atBootText, "");
        compare(byKey(rows, "s:unit:pipewire.service").atBootText, "On");
        // A user row with a switch has no such text.
        var user = SM.servicesRows(servicesMessage("user"), opts({scope: "user"}));
        compare(byKey(user, "s:unit:goose-agent.service").atBootText, "");
    }

    function test_services_caption() {
        compare(SM.servicesCaption(servicesMessage(), "user"), "4 services, 2 running, 1 failed");
        compare(SM.servicesCaption({units: []}, "user"), "");
    }

    function test_the_caption_counts_what_a_search_or_filter_leaves() {
        compare(SM.servicesCaption(servicesMessage(), "user", 2), "2 of 4 services");
        compare(SM.servicesCaption(servicesMessage(), "user", 0), "No matches");
        compare(SM.servicesCaption(servicesMessage(), "user", -1), "4 services, 2 running, 1 failed");
        compare(SM.servicesCaption({units: [item("unit:a.service", "systemd", "A")]}, "user", 1), "1 of 1 service");
    }

    function test_unit_without_a_key_gets_one_from_its_name() {
        var u = item("", "systemd", "Bare", {unit: "bare.service"});
        delete u.key;
        var rows = SM.servicesRows({units: [u]}, opts());
        compare(rows[1].rkey, "s:unit:bare.service");
        compare(rows[1].key, "unit:bare.service");
    }

    // ---- Untrusted text, journal

    function test_text_stays_text() {
        var rows = SM.startupRows({items: [item("xdg:a.desktop", "xdg", "<b>Bold</b> & \"quotes\"", {description: "<script>x</script>"})]}, opts());
        compare(rows[1].title, "<b>Bold</b> & \"quotes\"");
        compare(rows[1].sub, "<script>x</script>");
    }

    function test_title_falls_back_to_unit_then_key() {
        var rows = SM.startupRows({items: [{key: "unit:q.service", source: "systemd", unit: "q.service", state: "running"},
                                           {key: "xdg:r.desktop", source: "xdg", state: "stopped"}]}, opts());
        compare(byKey(rows, "i:unit:q.service").title, "q.service");
        compare(byKey(rows, "i:xdg:r.desktop").title, "xdg:r.desktop");
    }

    function test_journal_text() {
        compare(SM.journalText(["a", "b", 3, null, "c"]), "a\nb\nc");
        compare(SM.journalText(null), "");
    }

    function test_journal_lines_lose_the_ident_and_pid() {
        compare(SM.journalText(["Oct 05 17:29:01 goose-agent[1234]: started the thing"]), "Oct 05 17:29:01 started the thing");
        compare(SM.journalText(["Oct 05 17:29:01 kernel: oops"]), "Oct 05 17:29:01 oops");
        compare(SM.journalText(["Oct  5 07:09:01 systemd[1]: Starting x..."]), "Oct  5 07:09:01 Starting x...");
        // A line that still has its host name, or is not a journal line at all, is left alone.
        compare(SM.journalText(["Oct 05 17:29:01 host goose[1]: x"]), "Oct 05 17:29:01 host goose[1]: x");
        compare(SM.journalText(["-- No entries --"]), "-- No entries --");
        // journalctl -o short-iso (what startup.py runs): ISO stamp, then ident[pid]:
        compare(SM.journalText(["2026-10-04T23:12:21+03:00 goose-agent[1234]: started the thing"]), "2026-10-04T23:12:21+03:00 started the thing");
        compare(SM.journalText(["2026-10-04T23:12:21+0300 kernel: oops"]), "2026-10-04T23:12:21+0300 oops");
        compare(SM.journalText(["2026-10-04T23:12:21+03:00 host goose[1]: x"]), "2026-10-04T23:12:21+03:00 host goose[1]: x");
        compare(SM.journalText(["Oct 05 17:29:01 goose[1]: a: b"]), "Oct 05 17:29:01 a: b");
    }

    // ---- The cursor

    function test_cursor_skips_headers() {
        var rows = SM.startupRows(sampleMessage(), opts());
        var first = SM.moveCursor(rows, "", "down", 8);
        compare(first, rows[1].rkey);
        compare(SM.moveCursor(rows, "", "up", 8), rows[rows.length - 1].rkey);
        compare(SM.moveCursor(rows, "i:hypr:wallpaper", "up", 8), rows[1].rkey);
        compare(SM.moveCursor(rows, rows[1].rkey, "up", 8), rows[1].rkey);
        compare(SM.moveCursor(rows, rows[rows.length - 1].rkey, "down", 8), rows[rows.length - 1].rkey);
        compare(SM.moveCursor(rows, "", "home", 8), rows[1].rkey);
        compare(SM.moveCursor(rows, "", "end", 8), rows[rows.length - 1].rkey);
        compare(SM.moveCursor([], "", "down", 8), "");
        // Down from the last row of a section lands on the next section's first row, not its header.
        var k = keys(rows);
        var lastSession = k[k.indexOf("h:apps") - 1];
        var next = SM.moveCursor(rows, lastSession, "down", 8);
        verify(next.indexOf("h:") !== 0);
        compare(next, k[k.indexOf("h:apps") + 1]);
    }

    function test_cursor_settles_on_the_nearest_row() {
        var rows = SM.startupRows(sampleMessage(), opts());
        compare(SM.settleKey(rows, "", -1), "");
        compare(SM.settleKey(rows, rows[1].rkey, 0), rows[1].rkey);
        verify(SM.settleKey(rows, "i:gone", 2).length > 0);
        compare(SM.settleKey([], "i:gone", 2), "");
    }

    function test_a_vanished_cursor_row_settles_by_its_place_among_the_stops_not_the_row_index() {
        var rows = SM.startupRows(sampleMessage(), opts());
        // The cursor was on the third item row; its row index counted the section headers before it.
        var third = rows.filter(function (r) { return r.kind !== "header"; })[2];
        var rowIndex = SM.indexOfKey(rows, third.rkey);
        verify(rowIndex > 2, "headers shift the row index");
        compare(SM.stopIndexOfKey(rows, third.rkey), 2);
        compare(SM.stopIndexOfKey(rows, "h:session"), -1);
        compare(SM.stopIndexOfKey(rows, "i:gone"), -1);
        var after = rows.filter(function (r) { return r.rkey !== third.rkey; });
        var stops = after.filter(function (r) { return r.kind !== "header"; });
        compare(SM.settleKey(after, third.rkey, SM.stopIndexOfKey(rows, third.rkey)), stops[2].rkey);
        // Past the end: the last stop.
        compare(SM.settleKey(after, third.rkey, 99), stops[stops.length - 1].rkey);
    }

    function test_describe_a_locked_row_by_its_reason_even_when_it_said_it_could_toggle() {
        var row = SM.servicesRows({scope: "user", units: [item("unit:dbus-broker.service", "systemd", "D-Bus",
            {unit: "dbus-broker.service", can_toggle: true, lock_reason: "Needed to start apps"})]}, opts())[1];
        compare(SM.describeRow(row), "D-Bus, Running, Needed to start apps");
    }

    function test_describe_row_for_a_screen_reader() {
        var rows = SM.startupRows(sampleMessage(), opts());
        compare(SM.describeRow(byKey(rows, "i:unit:goose-notes.service")), "Notes, Running, starts at login");
        compare(SM.describeRow(byKey(rows, "i:hypr:notify")), "Notifications, Running, Needed for notifications");
        compare(SM.describeRow(null), "");
    }

    // ---- Deep links

    function test_page_ids_for_deep_links() {
        compare(SM.pageId("startup"), "startup");
        compare(SM.pageId("services"), "services");
        compare(SM.pageId("apps"), "apps");
        compare(SM.pageId("processes"), "processes");
        compare(SM.pageId("cpu"), "perf:cpu");
        compare(SM.pageId("perf:gpu"), "perf:gpu");
        compare(SM.pageId("performance"), "perf:cpu");
        compare(SM.pageId(" Network "), "perf:network");
        compare(SM.pageId("bogus"), "");
        compare(SM.pageId(""), "");
        compare(SM.pageId(undefined), "");
        compare(SM.pageId("__proto__"), "");
        compare(SM.pageId("constructor"), "");
        compare(SM.pageId("hasOwnProperty"), "");
    }
}
