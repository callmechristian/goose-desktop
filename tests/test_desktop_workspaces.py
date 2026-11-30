"""desktop-workspaces: durable names (the original suite) and swapping workspace numbers.

No compositor is contacted. The manager runs against a fake IPC; the Lua that renumbers workspaces
runs in the standalone interpreter against tests/fake_hyprland.lua and the real desktop-docking.lua."""
import contextlib
import importlib.machinery
import importlib.util
import io
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "home/.local/bin/desktop-workspaces"
DOCKING = ROOT / "home/.config/hypr/desktop-docking.lua"
FAKE = ROOT / "tests/fake_hyprland.lua"
loader = importlib.machinery.SourceFileLoader("desktop_workspaces", str(SCRIPT))
spec = importlib.util.spec_from_loader(loader.name, loader)
module = importlib.util.module_from_spec(spec)
loader.exec_module(module)

# Hyprland 0.56.2 links Lua 5.5; the repo's other checks use 5.4. Run every Lua check under both.
LUAS = list(dict.fromkeys(os.path.realpath(path) for path in (shutil.which("lua5.4"), shutil.which("lua")) if path))


def run_lua(source, directory):
    """Run Lua source in every available interpreter; returns the stdout of the last one."""
    script = Path(directory) / "check.lua"
    script.write_text(source, encoding="utf-8")
    output = ""
    for lua in LUAS:
        result = subprocess.run([lua, str(script)], capture_output=True, text=True, timeout=60, stdin=subprocess.DEVNULL)
        if result.returncode:
            raise AssertionError(f"{Path(lua).name}: {(result.stdout + result.stderr)[-3000:]}")
        output = result.stdout
    return output


class FakeIPC:
    def __init__(self):
        self.focused = []
        self.applied = []
        self.failure = False
        self.active = 3
        self.live = {1, 3, 42}
        self.swaps = []
        self.answers = []

    def active_id(self):
        if isinstance(self.active, Exception):
            raise self.active
        return self.active

    def live_ids(self):
        return set(self.live)

    def focus(self, number):
        self.focused.append(number)

    def sync(self, config):
        if self.failure:
            raise module.WorkspaceError("fake compositor unavailable")
        self.applied.append(config.read_text())

    def swap(self, first, second, names, config, apply=True):
        # Without a queued answer, the read-only question and then the swap both succeed.
        self.swaps.append((first, second, dict(names), config, apply))
        if self.answers:
            answer = self.answers.pop(0)
        elif not apply:
            answer = ("dry", f"workspace {first}: 2 windows on HDMI-A-1; workspace {second}: not open")
        else:
            answer = ("swapped", None)
        if isinstance(answer, Exception):
            raise answer
        return answer


class WorkspaceTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.ipc = FakeIPC()
        self.manager = module.WorkspaceManager(self.root / "state", self.root / "config/names.lua", self.ipc)

    def test_names_survive_process_restart_and_recreate_lua(self):
        self.manager.rename(3, "Study")
        self.manager.rename(12, "Construcción")
        fresh = module.WorkspaceManager(self.manager.state_dir, self.manager.config_file, self.ipc)
        self.assertEqual(fresh.load(), {3: "Study", 12: "Construcción"})
        fresh.config_file.write_text("stale derived file")
        fresh.sync(offline=True)
        self.assertIn('workspace = "3", monitor = locations[3].name, persistent = true', fresh.config_file.read_text())
        self.assertEqual(fresh.resolve("construcción"), 12)
        self.assertEqual(fresh.resolve("3"), 3)
        self.assertEqual(fresh.state_file.stat().st_mode & 0o777, 0o600)

    def test_clear_is_durable_without_in_memory_history(self):
        self.manager.rename(3, "Study", offline=True)
        self.manager.rename(3, None, offline=True)
        self.assertEqual(self.manager.load(), {3: None})
        self.assertIn('workspace = "3", persistent = false', self.manager.config_file.read_text())
        self.assertEqual(module.read_state(self.manager.state_file), {3: None})

    def test_invalid_or_duplicate_names_cannot_overwrite_state(self):
        self.manager.rename(3, "Study", offline=True)
        before = self.manager.state_file.read_bytes()
        for invalid in ("study", "\nStudy", "a\tb", "a\x00b", "x‮b", "x b", "", " " * 3, "x" * 81, "123"):
            with self.subTest(invalid=repr(invalid)), self.assertRaises(module.WorkspaceError):
                self.manager.rename(4, invalid, offline=True)
            self.assertEqual(self.manager.state_file.read_bytes(), before)

    def test_numeric_ids_are_bounded_and_not_special_selectors(self):
        for invalid in (0, -1, 1000, True, "03", "special:scratchpad", "name:work", "3; print(1)"):
            with self.subTest(invalid=invalid), self.assertRaises(module.WorkspaceError):
                module.workspace_id(invalid)

    def test_corrupt_state_is_retained(self):
        self.manager.state_dir.mkdir()
        for content in ('not json', '{"version":1,"workspaces":{"3":"a","3":"b"}}', '{"version":true,"workspaces":{}}'):
            self.manager.state_file.write_text(content)
            with self.assertRaises(module.WorkspaceError):
                self.manager.rename(4, "Music", offline=True)
            self.assertEqual(self.manager.state_file.read_text(), content)

    def test_failed_ipc_keeps_durable_names_and_sync_recovers(self):
        self.ipc.failure = True
        with self.assertRaisesRegex(module.WorkspaceError, "saved for the next session"):
            self.manager.rename(3, "Study")
        self.assertEqual(self.manager.load(), {3: "Study"})
        self.ipc.failure = False
        self.manager.sync()
        self.assertEqual(len(self.ipc.applied), 1)

    def test_failed_derived_write_can_recover_from_committed_json(self):
        original = module.atomic_write

        def fail_config(path, content):
            if path == self.manager.config_file:
                raise OSError("simulated full config filesystem")
            original(path, content)
        with patch.object(module, "atomic_write", side_effect=fail_config):
            with self.assertRaisesRegex(module.WorkspaceError, "Names were saved"):
                self.manager.rename(3, "Study", offline=True)
        self.manager.sync(offline=True)
        self.assertIn("persistent = true", self.manager.config_file.read_text())

    def test_concurrent_update_does_not_lose_names(self):
        with module.state_lock(self.manager.state_dir / "workspaces.lock"):
            with self.assertRaisesRegex(module.WorkspaceError, "in progress"):
                self.manager.rename(3, "Study", offline=True)
        self.assertFalse(self.manager.state_file.exists())

    def test_chooser_resolves_numeric_and_named_targets_and_cancel(self):
        self.manager.rename(3, "Study", offline=True)
        for choice, expected in (("3 — Study", 3), ("Study", 3), ("42", 42), ("99", 99)):
            with patch.object(module, "menu", return_value=choice):
                self.manager.choose()
            self.assertEqual(self.ipc.focused[-1], expected)
        before = list(self.ipc.focused)
        with patch.object(module, "menu", return_value=None):
            self.manager.choose()
        self.assertEqual(self.ipc.focused, before)

    def test_chooser_never_treats_input_as_code(self):
        with patch.object(module, "menu", return_value="3; os.execute('false')"):
            with self.assertRaises(module.WorkspaceError):
                self.manager.choose()
        self.assertEqual(self.ipc.focused, [])

    def test_focus_uses_numeric_id_and_does_not_move_workspace(self):
        ipc = module.IPC()
        with patch.object(ipc, "evaluate") as evaluate:
            ipc.focus(3)
        self.assertEqual(evaluate.call_args.args[0], "hl.dispatch(hl.dsp.focus({ workspace = 3, on_current_monitor = false }))")

    def test_transport_rejects_lua_errors_even_with_exit_zero(self):
        with patch.object(module.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, "Lua error: bad workspace", "")):
            with self.assertRaisesRegex(module.WorkspaceError, "rejected"):
                module.IPC().evaluate("irrelevant")

    def test_read_queries_never_request_windows_or_titles(self):
        ipc = module.IPC()
        with patch.object(ipc, "command", side_effect=["3", "1\n3\n42"]) as command:
            self.assertEqual(ipc.active_id(), 3)
            self.assertEqual(ipc.live_ids(), {1, 3, 42})
        for call in command.call_args_list:
            self.assertEqual(call.args[0], "repl")
            self.assertNotIn("window", call.args[1])
            self.assertNotIn("name", call.args[1])

    def test_help_has_no_runtime_files_or_compositor_calls(self):
        result = subprocess.run([str(SCRIPT), "--state-dir", str(self.root / "unused"), "--help"], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0)
        self.assertIn("rename", result.stdout)
        self.assertIn("swap", result.stdout)
        self.assertFalse((self.root / "unused").exists())

    @unittest.skipUnless(LUAS, "needs lua")
    def test_lua_executes_with_mocked_hyprland_and_hostile_labels(self):
        hostile = '\\"; os.execute("touch SHOULD_NOT_EXIST"); -- español 🙂'
        self.manager.rename(3, hostile, offline=True)
        first = self.manager.config_file.read_text()
        second = module.render_lua({3: None, 12: "Music"})
        # Simulate existing workspaces on separate monitors; forbid external
        # commands. Lua string correctness and rule/rename behavior are tested
        # by the actual installed Lua interpreter, with no compositor access.
        run_lua("""
local internal = {name='eDP-1'}
local external = {name='HDMI-A-1'}
local workspaces = {[1]={id=1, monitor=internal}, [3]={id=3, monitor=external}}
local all_rules = {}
os.execute = function() error('unexpected execution') end
hl = {dsp={workspace={}}}
function hl.workspace_rule(spec)
  local rule = {spec=spec, enabled=true}
  function rule:set_enabled(value) self.enabled=value end
  all_rules[#all_rules+1] = rule
  if spec.persistent then
    local id = tonumber(spec.workspace)
    workspaces[id] = workspaces[id] or {id=id, monitor=internal, name=spec.default_name}
    assert(spec.monitor == workspaces[id].monitor.name, 'workspace would move monitors')
  end
  return rule
end
function hl.get_workspace(id) return workspaces[id] end
function hl.get_active_monitor() return internal end
function hl.dsp.workspace.rename(spec) return spec end
function hl.dispatch(spec) workspaces[spec.workspace].name=spec.name; return true end
""" + first + "\nassert(workspaces[3].id == 3 and workspaces[3].monitor == external)\n" +
                "assert(workspaces[3].name == " + module.lua_string(hostile) + ")\n" +
                second + "\nassert(not all_rules[1].enabled)\nassert(workspaces[3].name == '3')\nassert(workspaces[12].name == 'Music')\nassert(all_rules[2].spec.persistent == false)\nassert(all_rules[2].spec.monitor == nil)\nassert(all_rules[3].spec.persistent == true)\n",
                self.root)

    @unittest.skipUnless(LUAS, "needs lua")
    def test_lua_waits_for_boot_monitors_and_snapshots_before_disabling(self):
        run_lua("""
local internal = {name='eDP-1'}
local external = {name='HDMI-A-1'}
local active = nil
local workspace = {monitor=external, id=3}
local startup = nil
local created = 0
hl = {dsp={workspace={}}}
function hl.get_active_monitor() return active end
function hl.get_workspace(id) if id == 3 then return workspace end end
function hl.on(event, callback) assert(event == 'hyprland.start'); startup=callback end
function hl.workspace_rule(spec)
  assert(spec.workspace == '3')
  assert(spec.monitor == 'HDMI-A-1', 'affinity must be captured before disabling old rules')
  created = created + 1
  return {set_enabled=function() end}
end
function hl.dsp.workspace.rename(spec) return spec end
function hl.dispatch(spec) workspace.name=spec.name end
_G.__desktop_workspace_rules = {{set_enabled=function(_, enabled)
  assert(enabled == false)
  workspace.monitor=internal -- simulate an eager refresh changing placement
end}}
""" + module.render_lua({3: "Study"}) + """
assert(created == 0 and startup ~= nil)
active=internal
startup()
assert(created == 1 and workspace.name == 'Study')
""", self.root)


class SwapManagerTests(unittest.TestCase):
    """Saved names, the order of the questions and what a failure leaves behind."""

    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.ipc = FakeIPC()
        self.notices = []
        self.manager = module.WorkspaceManager(self.root / "state", self.root / "config/names.lua", self.ipc, self.notices.append)

    def files(self):
        return tuple(path.read_bytes() if path.exists() else None for path in (self.manager.state_file, self.manager.config_file))

    def test_swap_state_moves_each_entry_with_its_workspace(self):
        self.assertEqual(module.swap_state({7: "Study"}, 7, 2), {2: "Study"})
        self.assertEqual(module.swap_state({7: "Study", 2: "Mail"}, 7, 2), {2: "Study", 7: "Mail"})
        self.assertEqual(module.swap_state({2: "Mail"}, 7, 2), {7: "Mail"})
        self.assertEqual(module.swap_state({7: None, 3: "Other"}, 7, 2), {2: None, 3: "Other"})
        self.assertEqual(module.swap_state({3: "Other"}, 7, 2), {3: "Other"})

    def test_names_travel_and_the_compositor_is_asked_before_anything_is_saved(self):
        self.manager.rename(7, "Study", offline=True)
        message = self.manager.swap(7, 2)
        self.assertEqual(message, "Swapped workspaces 7 and 2.")
        self.assertEqual(self.manager.load(), {2: "Study"})
        self.assertIn('workspace = "2", monitor = locations[2].name, persistent = true', self.manager.config_file.read_text())
        self.assertEqual([call[4] for call in self.ipc.swaps], [False, True])
        self.assertIsNone(self.ipc.swaps[0][3])
        self.assertEqual(self.ipc.swaps[1][2], {7: None, 2: "Study"})
        self.assertEqual(self.ipc.swaps[1][3], self.manager.config_file)

    def test_two_names_exchange_and_a_cleared_entry_moves_too(self):
        self.manager.rename(7, "Study", offline=True)
        self.manager.rename(2, "Mail", offline=True)
        self.manager.swap(7, 2)
        self.assertEqual(self.manager.load(), {2: "Study", 7: "Mail"})
        self.manager.rename(2, None, offline=True)
        self.manager.swap(2, 5)
        self.assertEqual(self.manager.load(), {5: None, 7: "Mail"})

    def test_a_swap_without_names_does_not_touch_the_saved_files(self):
        self.manager.rename(3, "Other", offline=True)
        before = self.files()
        self.manager.swap(7, 2)
        self.assertEqual(self.files(), before)
        self.assertIsNone(self.ipc.swaps[1][3])
        self.assertEqual(self.ipc.swaps[1][2], {7: None, 2: None})

    def test_free_number_says_which_workspace_took_it(self):
        self.ipc.answers = [("dry", "x"), ("moved", (7, 2))]
        self.assertEqual(self.manager.swap(7, 2), "Workspace 7 is now workspace 2.")

    def test_dry_run_reports_and_changes_nothing(self):
        self.manager.rename(7, "Study", offline=True)
        before = self.files()
        message = self.manager.swap(7, 2, dry_run=True)
        self.assertEqual(message, "Dry run, nothing changed: workspace 7: 2 windows on HDMI-A-1; workspace 2: not open.")
        self.assertEqual([call[4] for call in self.ipc.swaps], [False])
        self.assertEqual(self.files(), before)

    def test_a_refusal_leaves_the_saved_names_alone(self):
        self.manager.rename(7, "Study", offline=True)
        before = self.files()
        self.ipc.answers = [module.WorkspaceError("Neither workspace is open, so there is nothing to swap.")]
        with self.assertRaisesRegex(module.WorkspaceError, "nothing to swap"):
            self.manager.swap(7, 2)
        self.assertEqual(self.files(), before)
        self.assertEqual(len(self.ipc.swaps), 1)

    def test_no_compositor_changes_nothing(self):
        self.manager.rename(7, "Study", offline=True)
        before = self.files()
        self.ipc.answers = [module.WorkspaceError("Cannot contact Hyprland: no instance")]
        with self.assertRaisesRegex(module.WorkspaceError, "Cannot contact"):
            self.manager.swap(7, 2)
        self.assertEqual(self.files(), before)

    def test_a_refusal_after_saving_restores_the_previous_names(self):
        self.manager.rename(7, "Study", offline=True)
        before = self.files()
        self.ipc.answers = [("dry", "x"), module.WorkspaceError("Hyprland would not renumber workspace 2.")]
        with self.assertRaisesRegex(module.WorkspaceError, "would not renumber"):
            self.manager.swap(7, 2)
        self.assertEqual(self.files(), before)
        self.assertEqual(self.manager.load(), {7: "Study"})

    def test_a_failure_after_renumbering_keeps_the_new_names_and_says_how_to_finish(self):
        self.manager.rename(7, "Study", offline=True)
        self.ipc.answers = [("dry", "x"), module.SwapPartial("names.lua:3: boom.")]
        with self.assertRaisesRegex(module.WorkspaceError, r"renumbered, but finishing the update failed: names\.lua:3: boom\. Run desktop-workspaces sync to retry"):
            self.manager.swap(7, 2)
        self.assertEqual(self.manager.load(), {2: "Study"})

    def test_the_busy_lock_is_reported_before_the_compositor_is_asked(self):
        with module.state_lock(self.manager.state_dir / "workspaces.lock"):
            with self.assertRaisesRegex(module.WorkspaceError, "in progress"):
                self.manager.swap(7, 2)
        self.assertEqual(self.ipc.swaps, [])

    def test_workspaces_that_cannot_be_swapped_are_refused_in_plain_words(self):
        cases = (("7", "7", "different workspaces"), ("0", "2", "from 1 to 999"), ("2", "1000", "from 1 to 999"),
                 ("special:scratchpad", "2", "Special workspaces"), ("2", "name:special:x", "Special workspaces"),
                 ("mouse-free-HDMI-A-1-1", "2", "Show Desktop workspaces"), ("2", "name:mouse-free-eDP-1-2", "Show Desktop workspaces"),
                 ("Nowhere", "2", "Unknown workspace name"), ("-3", "2", "Unknown workspace name"))
        for first, second, words in cases:
            with self.subTest(first=first, second=second), self.assertRaisesRegex(module.WorkspaceError, words):
                self.manager.swap_targets([first, second])
        self.assertEqual(self.ipc.swaps, [])
        with self.assertRaisesRegex(module.WorkspaceError, "two workspaces at most"):
            self.manager.swap_targets(["1", "2", "3"])

    def test_a_saved_name_that_merely_starts_like_a_selector_is_still_a_name(self):
        self.manager.rename(4, "Specials", offline=True)
        self.manager.swap_targets(["specials", "9"])
        self.assertEqual(self.ipc.swaps[0][:2], (4, 9))

    def test_saved_names_are_accepted_for_both_workspaces(self):
        self.manager.rename(3, "Study", offline=True)
        self.manager.rename(9, "Mail", offline=True)
        self.manager.swap_targets(["study", "Mail"])
        self.assertEqual(self.manager.load(), {3: "Mail", 9: "Study"})

    def test_one_target_is_swapped_with_the_current_workspace(self):
        self.ipc.active = 5
        self.manager.swap_targets(["2"])
        self.assertEqual(self.ipc.swaps[0][:2], (5, 2))
        self.assertEqual(self.notices, [])

    def test_no_target_asks_in_a_menu_and_says_when_it_is_done(self):
        calls = []

        def menu(prompt, entries="", current=None):
            calls.append((prompt, entries.splitlines()))
            return "2"
        with patch.object(module, "menu", menu):
            message = self.manager.swap_targets([])
        self.assertEqual(self.ipc.swaps[0][:2], (3, 2))
        self.assertEqual(self.notices, [message])
        prompt, entries = calls[0]
        self.assertEqual(prompt, "Swap workspace 3 with… ")
        self.assertIn("2", entries)
        self.assertNotIn("3", entries)
        self.assertNotIn(module.SWAP_ENTRY, entries)

    def test_the_menu_accepts_a_free_number_and_refuses_special_names(self):
        with patch.object(module, "menu", return_value="12"):
            self.manager.swap_with(None)
        self.assertEqual(self.ipc.swaps[0][:2], (3, 12))
        with patch.object(module, "menu", return_value="special:scratchpad"):
            with self.assertRaisesRegex(module.WorkspaceError, "Special workspaces"):
                self.manager.swap_with(None)

    def test_cancelling_the_menu_swaps_nothing(self):
        with patch.object(module, "menu", return_value=None):
            self.assertIsNone(self.manager.swap_with(None))
        self.assertEqual((self.ipc.swaps, self.notices), ([], []))

    def test_the_chooser_offers_the_swap_after_the_workspaces_and_runs_it(self):
        menus = []

        def menu(prompt, entries="", current=None):
            menus.append((prompt, entries.splitlines()))
            return module.SWAP_ENTRY if len(menus) == 1 else "7"
        with patch.object(module, "menu", menu):
            message = self.manager.choose()
        self.assertEqual(message, "Swapped workspaces 3 and 7.")
        self.assertEqual(self.ipc.focused, [])
        self.assertEqual(self.ipc.swaps[1][:2], (3, 7))
        prompt, entries = menus[0]
        self.assertEqual((prompt, entries[-1]), ("Workspace: ", module.SWAP_ENTRY))
        self.assertEqual(entries[:3], ["1", "2", "3"])
        self.assertEqual(self.notices, [message])

    def test_a_workspace_without_a_number_explains_itself(self):
        self.ipc.active = module.WorkspaceError(module.ID_ERROR)
        with self.assertRaisesRegex(module.WorkspaceError, "Switch to a numbered workspace"):
            self.manager.swap_with(None)
        self.ipc.active = module.WorkspaceError("Cannot contact Hyprland: gone")
        with self.assertRaisesRegex(module.WorkspaceError, "Cannot contact Hyprland: gone"):
            self.manager.swap_with("2")

    def test_the_command_line(self):
        def run(*arguments):
            out, err = io.StringIO(), io.StringIO()
            with patch.object(module, "IPC", lambda: self.ipc), contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                code = module.main(["--state-dir", str(self.manager.state_dir), "--config-file", str(self.manager.config_file), *arguments])
            return code, out.getvalue(), err.getvalue()
        self.assertEqual(run("swap", "7", "2"), (0, "Swapped workspaces 7 and 2.\n", ""))
        self.assertEqual(self.ipc.swaps[-1][:2], (7, 2))
        code, out, _ = run("swap", "--dry-run", "7", "2")
        self.assertEqual((code, out.startswith("Dry run, nothing changed:")), (0, True))
        code, out, err = run("swap", "7", "7")
        self.assertEqual((code, out), (1, ""))
        self.assertIn("desktop-workspaces: Choose two different workspaces", err)
        with patch.object(module, "notify_desktop") as notify:
            run("--notify-errors", "swap", "7", "7")
        self.assertEqual(notify.call_args.args[0], "Workspace action failed")


class SwapTransportTests(unittest.TestCase):
    def request(self, labels=None, config=Path("/tmp/names.lua"), answer="ok swapped", apply=True):
        ipc = module.IPC()
        with patch.object(ipc, "command", return_value=answer) as command:
            result = ipc.swap(7, 2, labels or {7: None, 2: None}, config, apply)
        return command.call_args.args, result

    def test_the_request_is_one_line_of_data_with_no_slash(self):
        hostile = '\\"]]; os.execute("touch SHOULD_NOT_EXIST") -- /etc'
        (verb, code), _ = self.request({7: hostile, 2: None}, Path("/home/x/.config/hypr/it's.lua"))
        self.assertEqual(verb, "repl")
        # hyprctl reads a slash as the end of its flags, and a comment would swallow the rest of the line.
        for forbidden in ("\n", "/", "--", "os.execute", "SHOULD_NOT_EXIST", "etc", "hypr"):
            self.assertNotIn(forbidden, code.replace(module.SWAP_LUA, ""))
        self.assertNotIn("\n", module.SWAP_LUA)
        self.assertNotIn("/", module.SWAP_LUA)
        self.assertNotIn("--", module.SWAP_LUA)

    def test_answers(self):
        self.assertEqual(self.request(answer="ok swapped")[1], ("swapped", None))
        self.assertEqual(self.request(answer="ok moved 7 2")[1], ("moved", (7, 2)))
        self.assertEqual(self.request(answer="dry workspace 7: 3 windows on eDP-1; workspace 2: not open", apply=False)[1],
                         ("dry", "workspace 7: 3 windows on eDP-1; workspace 2: not open"))
        with self.assertRaisesRegex(module.WorkspaceError, "^Leave Show Desktop"):
            self.request(answer="refused Leave Show Desktop before swapping workspaces.")
        with self.assertRaises(module.SwapPartial) as caught:
            self.request(answer="partial config.lua:3: boom")
        self.assertEqual(str(caught.exception), "config.lua:3: boom")
        for odd in ("", "ok moved 7", "ok moved x y", "ok swapped soon", "error: [string]:1: boom", "ok"):
            with self.subTest(odd=odd), self.assertRaisesRegex(module.WorkspaceError, "rejected the workspace swap"):
                self.request(answer=odd)

    def test_the_numbers_are_validated_even_when_the_caller_did_not(self):
        ipc = module.IPC()
        with patch.object(ipc, "command") as command:
            for first, second, names in (("7; os.execute('x')", 2, {}), (7, "2) or (1", {}), (7, 2, {"9)": "x"}), (0, 2, {}), (7, 1000, {})):
                with self.subTest(first=first, second=second, names=names), self.assertRaises(module.WorkspaceError):
                    ipc.swap(first, second, names, None)
        command.assert_not_called()

    def test_no_config_means_no_dofile(self):
        (_, code), _ = self.request(config=None)
        self.assertNotIn("config =", code)


# window-minimize.lua's global as a swap meets it: renumber(a, b) exchanges the workspace numbers its
# minimized windows remember. This stand-in records each call with what both numbers hold by then.
MINIMIZE = """local renumbered = {}
desktop_minimize = {renumber = function(a, b)
    local function holds(id) local ws = world:find(id) return id .. ":" .. tostring(ws and ws.tag) end
    renumbered[#renumbered + 1] = holds(a) .. " " .. holds(b)
    return true
end}"""


@unittest.skipUnless(LUAS, "needs lua")
class SwapInTheCompositorTests(unittest.TestCase):
    """SWAP_LUA exactly as hyprctl sends it, against the scripted compositor and the real docking module.
    Every scenario starts settled, like a running session: docking learned the placements, the saved
    names were applied and Hyprland ran its refresh."""

    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)

    def swap(self, world, checks="", before=None, first=7, second=2, monitors='{"HDMI-A-1", "eDP-1"}', saved="{}",
             docking=True, apply=True, before_swap="", config=True):
        before = before or {}
        after = module.swap_state(before, first, second)
        (self.root / "before.lua").write_text(module.render_lua(before))
        (self.root / "after.lua").write_text(module.render_lua(after))
        use_config = self.root / "after.lua" if config and after != before else None
        request = module.swap_arguments(first, second, {first: after.get(first), second: after.get(second)}, use_config, apply)
        start = f"""desktop_docking = Docking.start({{hl = hl, state_path = "t", read = function() return {saved} end,
            write = function(_, values) writes[#writes + 1] = Docking.encode(values) return true end}})""" if docking else ""
        source = f"""
local Fake = dofile("{FAKE}")
local Docking = dofile("{DOCKING}")
local world = Fake.new({monitors})
local writes = {{}}
os.execute = function() error("unexpected execution") end
{world}
{start}
dofile("{self.root / 'before.lua'}")
world:flush() world:tick()
world.log, world.moves = {{}}, {{}}
{before_swap}
local reply = ({module.SWAP_LUA})({request})
world:flush() world:tick()
local function summary() return world:summary() .. "\\n" .. table.concat(world.log, "\\n") end
local function content(id) local ws = world:find(id) return ws and ws.tag end
local function logged(text) for _, line in ipairs(world.log) do if line == text then return true end end return false end
local function check(condition, what) assert(condition, what .. "\\n" .. summary()) end
{checks}
print(reply)
"""
        return run_lua(source, self.root).strip()

    def test_same_screen_swap_renumbers_in_place(self):
        reply = self.swap('world:open(7, "HDMI-A-1", 3, "X", true) world:open(2, "HDMI-A-1", 1, "Y")', """
check(content(2) == "X" and content(7) == "Y", "content follows its workspace")
check(world:find(2).windows == 3 and world:find(7).windows == 1, "windows stay on their workspace")
check(world:monitor("HDMI-A-1").active_workspace.tag == "X", "the screen still shows the same content")
check(#world.moves == 0, "nothing moved between screens")
check(world:find(2).name == "2" and world:find(7).name == "7", "unnamed workspaces show their new numbers")
check(not logged("createworkspacev2 2,2") and #world.log == 5, "no workspace was created or destroyed: " .. #world.log)
""")
        self.assertEqual(reply, "ok swapped")

    def test_swapping_across_screens_keeps_each_screen_showing_what_it_showed(self):
        reply = self.swap('world:open(7, "HDMI-A-1", 3, "X", true) world:open(2, "eDP-1", 1, "Y", true)', """
check(world:find(2).tag == "X" and world:find(2).monitor.name == "HDMI-A-1", "content of 7 is still on the Dell")
check(world:find(7).tag == "Y" and world:find(7).monitor.name == "eDP-1", "content of 2 is still on the laptop")
check(world:monitor("HDMI-A-1").active_workspace.tag == "X" and world:monitor("eDP-1").active_workspace.tag == "Y", "shown")
check(#world.moves == 0, "no workspace changed screen")
check(desktop_docking.affinities[2] == "HDMI-A-1" and desktop_docking.affinities[7] == "eDP-1", "preferences follow the content")
check(world:rule_for(2).monitor == "HDMI-A-1" and world:rule_for(7).monitor == "eDP-1", "and so do the rules Hyprland keeps for them")
""")
        self.assertEqual(reply, "ok swapped")

    def test_names_and_persistence_follow_their_workspace_across_screens(self):
        reply = self.swap('world:open(7, "HDMI-A-1", 3, "X", true) world:open(2, "eDP-1", 1, "Y", true)', """
check(world:find(2).name == "Study" and world:find(2).persistent and world:find(2).monitor.name == "HDMI-A-1", "Study moved with its windows")
check(world:find(7).name == "7" and not world:find(7).persistent, "the unnamed one is plain again")
check(#world.moves == 0, "the compositor's refresh pulled nothing across: " .. #world.moves)
check(world:rule_for(2).monitor == "HDMI-A-1" and world:rule_for(7).monitor == "eDP-1", "rules follow the numbers")
""", before={7: "Study"})
        self.assertEqual(reply, "ok swapped")

    def test_two_named_workspaces_exchange_names_and_stay_persistent(self):
        self.swap('world:open(7, "HDMI-A-1", 3, "X", true) world:open(2, "eDP-1", 1, "Y", true)', """
check(world:find(2).name == "Study" and world:find(2).tag == "X" and world:find(2).persistent, "2")
check(world:find(7).name == "Mail" and world:find(7).tag == "Y" and world:find(7).persistent, "7")
check(#world.moves == 0, "no moves")
""", before={7: "Study", 2: "Mail"})

    def test_a_cleared_name_moves_with_its_workspace(self):
        self.swap('world:open(7, "HDMI-A-1", 3, "X", true) world:open(2, "HDMI-A-1", 1, "Y")', """
check(world:find(2).name == "2" and world:find(7).name == "7", "labels are the new numbers")
check(world:find(2).tag == "X" and not world:find(2).persistent, "cleared stays cleared")
""", before={7: None})

    def test_without_docking_the_names_still_agree_with_the_screens(self):
        self.swap('world:open(7, "HDMI-A-1", 3, "X", true) world:open(2, "eDP-1", 1, "Y", true)', """
check(desktop_docking == nil, "no docking in this session")
check(world:find(2).name == "Study" and world:find(2).monitor.name == "HDMI-A-1" and #world.moves == 0, "ok")
""", before={7: "Study"}, docking=False)

    def test_the_screens_preferences_matter_when_a_screen_is_unplugged(self):
        # The Dell is away: both workspaces sit on the laptop, but 7 still belongs to the Dell.
        self.swap('world:open(7, "eDP-1", 3, "X", true) world:open(2, "eDP-1", 1, "Y")', """
check(desktop_docking.affinities[2] == "HDMI-A-1" and desktop_docking.affinities[7] == "eDP-1", "the content keeps its screen")
check(content(2) == "X" and #world.moves == 0, "ok")
""", before={7: "Study"}, monitors='{"eDP-1"}', saved='{[7] = "HDMI-A-1", [2] = "eDP-1"}')

    def test_moving_to_a_free_number_creates_and_retires_workspaces_like_any_other(self):
        reply = self.swap('world:open(7, "HDMI-A-1", 3, "X", true) world:open(1, "eDP-1", 1, "G", true)', """
check(content(2) == "X" and world:find(2).monitor.name == "HDMI-A-1" and world:find(2).windows == 3, "the content now is 2")
check(world:find(7) == nil, "7 is gone")
check(world:monitor("HDMI-A-1").active_workspace.tag == "X", "the screen still shows it")
check(logged("createworkspacev2 2,2") and logged("destroyworkspacev2 7,7"), "shells see a create and a destroy")
check(not world:find(2).persistent and world:rule_for(2).persistent == false, "the temporary persistence is gone")
check(world:find(1).tag == "G" and #world.moves == 0, "the other screen was not touched")
check(desktop_docking.affinities[2] == "HDMI-A-1", "the preference followed")
""")
        self.assertEqual(reply, "ok moved 7 2")

    def test_the_free_number_may_be_either_argument(self):
        reply = self.swap('world:open(2, "HDMI-A-1", 3, "X", true)', """
check(content(7) == "X" and world:find(2) == nil, "2 became 7")
""", first=7, second=2)
        self.assertEqual(reply, "ok moved 2 7")

    def test_moving_a_named_workspace_to_a_free_number_keeps_it_named_and_persistent(self):
        self.swap('world:open(7, "HDMI-A-1", 3, "X", true) world:open(1, "eDP-1", 1, "G", true)', """
check(world:find(2).name == "Study" and world:find(2).persistent and world:find(2).tag == "X", "named 2")
check(world:find(7) == nil, "no stray 7")
for _, rule in ipairs(world.rules) do check(not (rule.enabled and rule.persistent and tonumber(rule.workspace) == 7), "no persistent rule for 7") end
""", before={7: "Study"})

    def test_a_free_number_still_works_when_the_compositor_cannot_open_it_first(self):
        reply = self.swap('world:open(7, "HDMI-A-1", 3, "X", true)', """
check(content(2) == "X" and world:find(7) == nil, "plain renumbering")
""", before_swap="hl.exec_scheduled_prop_refresh_immediately = nil")
        self.assertEqual(reply, "ok moved 7 2")

    def test_a_spare_number_that_is_taken_is_skipped(self):
        reply = self.swap('world:open(7, "HDMI-A-1", 3, "X", true) world:open(2, "HDMI-A-1", 1, "Y") world:open(1000, "eDP-1", 0, "Z", true)', """
check(content(2) == "X" and content(7) == "Y" and content(1000) == "Z", "spare id 1001 was used")
""")
        self.assertEqual(reply, "ok swapped")

    def test_a_dry_run_describes_and_changes_nothing(self):
        reply = self.swap('world:open(7, "HDMI-A-1", 3, "X", true) world:open(1, "eDP-1", 1, "G", true)', """
check(#world.log == 0 and content(7) == "X", "nothing happened")
""", apply=False)
        self.assertEqual(reply, "dry workspace 7: 3 windows on HDMI-A-1; workspace 2: not open")

    def test_nothing_to_swap(self):
        reply = self.swap('world:open(1, "eDP-1", 1, "G", true)', 'check(#world.log == 0, "nothing happened")')
        self.assertEqual(reply, "refused Neither workspace is open, so there is nothing to swap.")

    def test_a_show_desktop_screen_must_be_left_first(self):
        reply = self.swap('world:open(7, "HDMI-A-1", 3, "X", true) world:open(2, "HDMI-A-1", 1, "Y") world:open(-1337, "eDP-1", 0, "free", true)'
                          ' world:find(-1337).name = "mouse-free-eDP-1-1"', 'check(#world.log == 0 and content(7) == "X", "unchanged")')
        self.assertEqual(reply, "refused Leave Show Desktop before swapping workspaces.")

    def test_a_workspace_that_is_not_numbered_is_refused(self):
        reply = self.swap('world:open(7, "HDMI-A-1", 3, "X", true) world:open(2, "HDMI-A-1", 1, "Y") world:find(7).special = true',
                          'check(#world.log == 0, "unchanged")')
        self.assertEqual(reply, "refused Only numbered workspaces from 1 to 999 can be swapped.")

    def test_a_refused_renumbering_is_undone(self):
        reply = self.swap('world:open(7, "HDMI-A-1", 3, "X", true) world:open(2, "eDP-1", 1, "Y", true)', """
check(content(7) == "X" and content(2) == "Y" and world:find(1000) == nil, "numbers are back")
check(world:find(7).monitor.name == "HDMI-A-1" and #world.moves == 0, "nothing moved")
check(desktop_docking.affinities[7] == "HDMI-A-1" and desktop_docking.affinities[2] == "eDP-1", "preferences untouched")
""", before_swap="world:refuse_change(2)", before={7: "Study"})
        self.assertEqual(reply, "refused Hyprland would not renumber workspace 2.")

    def test_a_refused_move_to_a_free_number_does_not_leave_the_new_workspace_behind(self):
        reply = self.swap('world:open(7, "HDMI-A-1", 3, "X", true) world:open(1, "eDP-1", 1, "G", true)', """
check(content(7) == "X" and world:find(2) == nil, "the empty workspace that was opened first is gone again")
""", before_swap="world:refuse_change(7)")
        self.assertEqual(reply, "refused Hyprland would not renumber workspace 7.")

    def test_a_failure_while_applying_the_names_is_reported_as_partial(self):
        reply = self.swap('world:open(7, "HDMI-A-1", 3, "X", true) world:open(2, "eDP-1", 1, "Y", true)', """
check(content(2) == "X" and content(7) == "Y", "the numbers did change")
check(desktop_docking.affinities[2] == "HDMI-A-1", "so did the preferences")
""", before={7: "Study"}, before_swap=f'os.remove("{self.root / "after.lua"}")')
        self.assertTrue(reply.startswith("partial "), reply)

    def test_hostile_labels_stay_data(self):
        hostile = '\\"]]; os.execute("touch SHOULD_NOT_EXIST"); -- español 🙂'
        self.swap('world:open(7, "HDMI-A-1", 3, "X", true) world:open(2, "eDP-1", 1, "Y", true)',
                  f'check(world:find(2).name == {module.lua_string(hostile)}, "label")', before={7: hostile})

    def test_without_the_preference_swap_the_refresh_would_pull_a_named_workspace_across(self):
        """The reason ids, preferences, names and rules are changed in one go. Neutralising the
        preference swap must make this scenario's refresh drag Study to the laptop."""
        self.swap('world:open(7, "HDMI-A-1", 3, "X", true) world:open(2, "eDP-1", 1, "Y", true)', """
check(#world.moves == 1, "the refresh moved a workspace")
check(world.moves[1].tag == "X" and world.moves[1].to == "eDP-1", "Study was pulled to the laptop")
""", before={7: "Study"}, before_swap="""local real = desktop_docking.affinities
desktop_docking.affinities = setmetatable({}, {__index = real, __newindex = function() end, __pairs = function() return pairs(real) end})""")

    def test_minimized_windows_keep_their_workspace_when_its_number_changes(self):
        """window-minimize.lua remembers a minimized window's workspace by number. Once the numbers have
        changed, the same evaluation has it exchange them: once, also when one of the two is not open
        (all its windows minimized), and also when applying the names fails afterwards."""
        both = 'world:open(7, "HDMI-A-1", 3, "X", true) world:open(2, "eDP-1", 1, "Y", true)'
        seven, two = 'world:open(7, "HDMI-A-1", 3, "X", true)', 'world:open(2, "HDMI-A-1", 3, "X", true)'
        unopened = "hl.exec_scheduled_prop_refresh_immediately = nil"
        unnamed = f'os.remove("{self.root / "after.lua"}")'
        for scene, extra, options, answer, seen in (
                (both, "", {}, "ok swapped", "7:Y 2:X"),
                (both, "", {"docking": False}, "ok swapped", "7:Y 2:X"),
                (seven, "", {}, "ok moved 7 2", "7:nil 2:X"),
                (two, "", {}, "ok moved 2 7", "7:X 2:nil"),
                (seven, unopened, {}, "ok moved 7 2", "7:nil 2:X"),
                (both, unnamed, {"before": {7: "Study"}}, "partial ", "7:Y 2:X")):
            with self.subTest(scene=scene, extra=extra, options=options):
                reply = self.swap(scene, f'check(table.concat(renumbered, ";") == "{seen}", "renumbered: " .. table.concat(renumbered, ";"))',
                                  before_swap=MINIMIZE + "\n" + extra, **options)
                self.assertTrue(reply.startswith(answer), reply)

    def test_minimized_windows_are_left_alone_when_no_number_changed(self):
        both = 'world:open(7, "HDMI-A-1", 3, "X", true) world:open(2, "eDP-1", 1, "Y", true)'
        seven = 'world:open(7, "HDMI-A-1", 3, "X", true) world:open(1, "eDP-1", 1, "G", true)'
        show_desktop = ('world:open(7, "HDMI-A-1", 3, "X", true) world:open(2, "HDMI-A-1", 1, "Y")'
                        ' world:open(-1337, "eDP-1", 0, "free", true) world:find(-1337).name = "mouse-free-eDP-1-1"')
        for scene, extra, options, answer in (
                (seven, "", {"apply": False}, "dry "),
                ('world:open(1, "eDP-1", 1, "G", true)', "", {}, "refused Neither workspace is open"),
                (both, "world:refuse_change(2)", {}, "refused Hyprland would not renumber"),
                (seven, "world:refuse_change(7)", {}, "refused Hyprland would not renumber"),
                (show_desktop, "", {}, "refused Leave Show Desktop")):
            with self.subTest(scene=scene, extra=extra, options=options):
                reply = self.swap(scene, 'check(#renumbered == 0, "renumbered: " .. table.concat(renumbered, ";"))',
                                  before_swap=MINIMIZE + "\n" + extra, **options)
                self.assertTrue(reply.startswith(answer), reply)

    def test_a_minimize_module_that_fails_or_is_older_does_not_spoil_the_swap(self):
        for module_code in ('desktop_minimize = {renumber = function() error("boom") end}',
                            'desktop_minimize = {minimize = function() return true end}',
                            'desktop_minimize = "unexpected"'):
            with self.subTest(module=module_code):
                reply = self.swap('world:open(7, "HDMI-A-1", 3, "X", true) world:open(2, "eDP-1", 1, "Y", true)', """
check(world:find(2).name == "Study" and world:find(2).tag == "X" and world:find(2).persistent, "the names were applied")
check(desktop_docking.affinities[2] == "HDMI-A-1" and #world.moves == 0, "the preferences swapped and nothing moved")
""", before={7: "Study"}, before_swap=module_code)
                self.assertEqual(reply, "ok swapped")

    def test_the_arguments_the_manager_builds_are_the_shape_the_program_reads(self):
        text = module.swap_arguments(7, 2, {7: None, 2: 'Mail "2"'}, Path("/tmp/n.lua"), False)
        out = run_lua(f"""
local request = load("return " .. {module.lua_string(text)})()
assert(request.a == 7 and request.b == 2 and request.apply == false)
assert(request.names[2] == 'Mail "2"' and request.names[7] == nil)
assert(request.config == "/tmp/n.lua")
local bare = load("return " .. {module.lua_string(module.swap_arguments(7, 2, {}, None, True))})()
assert(bare.apply == true and bare.config == nil and next(bare.names) == nil)
print("shape ok")
""", self.root)
        self.assertEqual(out.strip(), "shape ok")


class LuaCompositor:
    """tests/fake_hyprland.lua run as a process that answers `hyprctl repl`, so the whole tool talks to it."""

    def __init__(self, monitors=("HDMI-A-1", "eDP-1")):
        self.process = subprocess.Popen([LUAS[0], str(FAKE), *monitors], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                        stderr=subprocess.PIPE)

    def run(self, code):
        data = code.encode()
        self.process.stdin.write(f"{len(data)}\n".encode() + data)
        self.process.stdin.flush()
        size = int(self.process.stdout.readline())
        return self.process.stdout.read(size).decode()

    def command(self, *arguments):
        if arguments[:2] == ("-r", "eval"):  # `eval` answers "ok", or what went wrong; `repl` answers with the value
            answer = self.run(arguments[2])
            return "ok" if not answer.startswith("error:") else answer
        assert arguments[0] == "repl", arguments
        return self.run(arguments[1]).strip()

    def close(self):
        self.process.kill()
        self.process.wait()
        for stream in (self.process.stdin, self.process.stdout, self.process.stderr):
            stream.close()


@unittest.skipUnless(LUAS, "needs lua")
class WholeToolTests(unittest.TestCase):
    """The tool as the desktop runs it: manager, saved files and the real IPC class, with `hyprctl repl`
    answered by the scripted compositor (and the real docking module) instead of a compositor."""

    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.compositor = LuaCompositor()
        self.addCleanup(self.compositor.close)
        self.ipc = module.IPC()
        self.ipc.command = self.compositor.command
        self.notices = []
        self.manager = module.WorkspaceManager(self.root / "state", self.root / "names.lua", self.ipc, self.notices.append)

    def settle(self, scene, names=None):
        """Open the scene, start docking, apply the saved names and let the session settle."""
        for number, label in (names or {}).items():
            self.manager.rename(number, label, offline=True)
        self.compositor.run(f"""local Docking = dofile("{DOCKING}")
{scene}
desktop_docking = Docking.start({{hl = hl, state_path = "t", read = function() return {{}} end, write = function() return true end}})
if io.open("{self.manager.config_file}") then dofile("{self.manager.config_file}") end
world:flush() world:tick()
world.log, world.moves = {{}}, {{}}""")

    def ask(self, code):
        return self.compositor.run(code)

    def test_swapping_named_workspaces_across_screens(self):
        self.settle('world:open(7, "HDMI-A-1", 3, "X", true) world:open(2, "eDP-1", 1, "Y", true)', {7: "Study"})
        self.assertEqual(self.manager.swap(7, 2), "Swapped workspaces 7 and 2.")
        self.assertEqual(self.manager.load(), {2: "Study"})
        self.assertEqual(self.ask('return world:find(2).tag .. " " .. world:find(2).name .. " " .. world:find(2).monitor.name'), "X Study HDMI-A-1")
        self.assertEqual(self.ask('return world:find(7).tag .. " " .. world:find(7).name .. " " .. world:find(7).monitor.name'), "Y 7 eDP-1")
        self.assertEqual(self.ask("return #world.moves"), "0")
        self.manager.sync()  # the saved names still describe the screens the workspaces are on
        self.assertEqual(self.ask("world:flush() world:tick() return #world.moves"), "0")
        self.assertEqual(self.ask("return desktop_docking.affinities[2] .. desktop_docking.affinities[7]"), "HDMI-A-1eDP-1")

    def test_moving_to_a_free_number(self):
        self.settle('world:open(7, "HDMI-A-1", 3, "X", true) world:open(1, "eDP-1", 1, "G", true)')
        self.assertEqual(self.manager.swap(7, 2), "Workspace 7 is now workspace 2.")
        self.assertEqual(self.ask('return world:find(2).tag .. " " .. tostring(world:find(7)) .. " " .. tostring(world:find(2).persistent)'), "X nil false")
        self.assertEqual(self.ask("return #world.moves"), "0")

    def test_a_refusal_changes_neither_the_compositor_nor_the_saved_names(self):
        self.settle('world:open(7, "HDMI-A-1", 3, "X", true) world:open(2, "HDMI-A-1", 1, "Y")'
                    ' world:open(-1337, "eDP-1", 0, "free", true) world:find(-1337).name = "mouse-free-eDP-1-1"', {7: "Study"})
        before = (self.manager.state_file.read_bytes(), self.manager.config_file.read_bytes())
        with self.assertRaisesRegex(module.WorkspaceError, "^Leave Show Desktop"):
            self.manager.swap(7, 2)
        self.assertEqual((self.manager.state_file.read_bytes(), self.manager.config_file.read_bytes()), before)
        self.assertEqual(self.ask("return #world.log"), "0")

    def test_the_dry_run_on_the_command_line(self):
        self.settle('world:open(7, "HDMI-A-1", 3, "X", true)')
        out = io.StringIO()
        with patch.object(module, "IPC", lambda: self.ipc), contextlib.redirect_stdout(out):
            code = module.main(["--state-dir", str(self.manager.state_dir), "--config-file", str(self.manager.config_file),
                                "swap", "--dry-run", "7", "2"])
        self.assertEqual((code, out.getvalue()),
                         (0, "Dry run, nothing changed: workspace 7: 3 windows on HDMI-A-1; workspace 2: not open.\n"))
        self.assertEqual(self.ask("return #world.log"), "0")

    def test_the_menu_swaps_the_workspace_you_are_on(self):
        self.settle('world:open(7, "HDMI-A-1", 3, "X", true) world:open(2, "HDMI-A-1", 1, "Y")')
        seen = []

        def menu(prompt, entries="", current=None):
            seen.append((prompt, entries.splitlines()))
            return module.SWAP_ENTRY if len(seen) == 1 else "2"
        with patch.object(module, "menu", menu):
            message = self.manager.choose()
        self.assertEqual(message, "Swapped workspaces 7 and 2.")
        self.assertEqual(self.notices, [message])
        self.assertEqual(seen[1][0], "Swap workspace 7 with… ")
        self.assertNotIn("7", seen[1][1])
        self.assertEqual(self.ask("return world:find(2).tag .. world:find(7).tag"), "XY")
        self.assertEqual(self.ask("return world:monitor('HDMI-A-1').active_workspace.tag"), "X")


if __name__ == "__main__":
    unittest.main()
