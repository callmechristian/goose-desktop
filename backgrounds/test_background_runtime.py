import fcntl
import importlib.util
import io
import json
import os
from pathlib import Path
import selectors
import socket
import struct
import signal
import subprocess
import sys
import tempfile
import threading
import time
import types
import unittest
from unittest.mock import patch

SOURCE = Path(__file__).with_name("background_runtime.py")
CURSOR = Path(__file__).with_name("cursor_runtime.py")
spec = importlib.util.spec_from_file_location("background_runtime", SOURCE)
runtime = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runtime)


def running(pid):
    """Is `pid` a live (not zombie) process?"""
    try:
        state = Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()[0]
    except (OSError, IndexError):
        return False
    return state != "Z"


def orphan_exit_seconds(child_code, env=None):
    """Start a parent that starts `child_code`, SIGKILL the parent, and return how long the
    child lived on (None if it was still running after 3 s). Only the processes this starts
    (one session) are ever signalled."""
    parent_code = ("import subprocess,sys,time; "
                   "p=subprocess.Popen([sys.executable,'-c',sys.argv[1]],stdout=subprocess.DEVNULL); "
                   "print(p.pid,flush=True); time.sleep(60)")
    parent = subprocess.Popen([sys.executable, "-c", parent_code, child_code], stdout=subprocess.PIPE,
                              env=env, start_new_session=True)
    try:
        child = int(parent.stdout.readline())
        time.sleep(0.6)  # the child is set up and sleeping
        if not running(child):
            raise AssertionError("helper exited before its parent did")
        parent.kill()
        parent.wait()
        killed = time.monotonic()
        while time.monotonic() - killed < 3:
            if not running(child):
                return time.monotonic() - killed
            time.sleep(0.02)
        return None
    finally:
        if parent.poll() is None:
            parent.kill()
            parent.wait()
        try:
            os.killpg(parent.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        parent.stdout.close()

STATUS = {"configProvider": "lua", "backend": "drm"}
MONITORS = [{"name": "eDP-1", "dpmsStatus": True, "disabled": False},
            {"name": "HDMI-A-1", "dpmsStatus": False, "disabled": False}]


class FakeIPC:
    def __init__(self):
        self.status = STATUS.copy()
        self.monitors = [dict(item) for item in MONITORS]
        self.failure = None
        self.requests = []

    def query(self, command):
        self.requests.append(command)
        if self.failure:
            raise self.failure
        return self.status if command == "status" else self.monitors


class FakeSocket:
    def __init__(self, payload, uid=None):
        self.payload = payload
        self.uid = os.getuid() if uid is None else uid
        self.sent = []
        self.timeouts = []
        self.path = None
        self.closed = False

    def __enter__(self):
        return self

    def __exit__(self, *_args):
        self.closed = True

    def settimeout(self, timeout):
        self.timeouts.append(timeout)

    def connect(self, path):
        self.path = path

    def getsockopt(self, *_args):
        return struct.pack("3i", 123, self.uid, 123)

    def sendall(self, data):
        self.sent.append(data)

    def recv(self, size):
        value, self.payload = self.payload[:size], self.payload[size:]
        return value


class RuntimeTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.power = self.root / "power"
        self.proc = self.root / "proc"
        self.power.mkdir()
        self.proc.mkdir()
        self.lock_file = self.root / "goose-lock" / "lock"
        self.process(100, "python3")

    def supply(self, name, **fields):
        path = self.power / name
        path.mkdir(exist_ok=True)
        for key, value in fields.items():
            (path / key).write_text(value + "\n")
        return path

    def process(self, pid, comm):
        path = self.proc / str(pid)
        path.mkdir(exist_ok=True)
        (path / "comm").write_text(comm + "\n")
        return path

    def monitor(self, ipc=None):
        return runtime.RuntimeMonitor(ipc=FakeIPC() if ipc is None else ipc, power_root=self.power, proc_root=self.proc,
                                      lock_file=self.lock_file)

    def hold_goose_lock(self):
        """desktop-lock's flock on the lock file; closing the returned descriptor ends the lock."""
        self.lock_file.parent.mkdir(exist_ok=True)
        fd = os.open(self.lock_file, os.O_CREAT | os.O_RDWR, 0o600)
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)

        def close():
            try:
                os.close(fd)
            except OSError:
                pass     # the test ended the lock itself
        self.addCleanup(close)
        return fd

    def test_external_supply_transitions_and_usb_charger(self):
        ac = self.supply("AC0", type="Mains", online="1")
        self.supply("BAT0", type="Battery", scope="System", status="Charging")
        self.assertEqual(runtime.external_power(self.power), (True, ""))
        (ac / "online").write_text("0\n")
        (self.power / "BAT0/status").write_text("Discharging\n")
        self.assertEqual(runtime.external_power(self.power), (False, "battery-discharging"))
        self.supply("ucsi-source-psy", type="USB_PD", online="1", scope="System")
        (self.power / "BAT0/status").write_text("Full\n")
        self.assertEqual(runtime.external_power(self.power), (True, ""))

    def test_mouse_batteries_and_usb_peripherals_never_imply_ac(self):
        self.supply("hid-mouse", type="Battery", scope="Device", status="Charging", online="1")
        self.supply("hid-other", type="Battery", status="Full", online="1")
        self.supply("usb-accessory", type="USB", scope="Device", online="1")
        self.assertFalse(runtime.external_power(self.power)[0])
        self.supply("AC0", type="Mains", online="1")
        self.assertTrue(runtime.external_power(self.power)[0])

    def test_unknown_or_conflicting_power_pauses_motion(self):
        ac = self.supply("AC0", type="Mains", online="1")
        self.supply("BAT0", type="Battery", status="Discharging")
        self.assertEqual(runtime.external_power(self.power), (False, "power-conflict"))
        (self.power / "BAT0/status").write_text("Full\n")
        (ac / "online").write_text("unexpected\n")
        self.assertFalse(runtime.external_power(self.power)[0])
        (ac / "online").unlink()
        self.assertFalse(runtime.external_power(self.power)[0])
        self.assertFalse(runtime.external_power(self.root / "missing")[0])

    def test_goose_lock_is_held_exactly_while_desktop_lock_holds_the_file(self):
        self.assertFalse(runtime.goose_lock_held(self.lock_file))
        fd = self.hold_goose_lock()
        self.assertTrue(runtime.goose_lock_held(self.lock_file))
        os.close(fd)
        self.assertFalse(runtime.goose_lock_held(self.lock_file))
        self.assertTrue(self.lock_file.exists(), "the file stays; only the lock comes and goes")
        self.assertFalse(runtime.goose_lock_held(self.root / "missing" / "lock"))
        with patch.dict(os.environ, {"XDG_RUNTIME_DIR": str(self.root)}):
            self.assertFalse(runtime.goose_lock_held())
            fd = os.open(self.lock_file, os.O_RDWR)
            fcntl.flock(fd, fcntl.LOCK_EX)
            try:
                self.assertTrue(runtime.goose_lock_held(), "the default path is $XDG_RUNTIME_DIR/goose-lock/lock")
            finally:
                os.close(fd)

    def test_goose_lock_pauses_and_resumes_the_wallpaper(self):
        self.supply("AC0", type="Mains", online="1")
        monitor = self.monitor()
        self.assertEqual(monitor.sample()["locked"], False)
        fd = self.hold_goose_lock()
        result = monitor.sample()
        self.assertEqual((result["locked"], result["lockSource"], result["reason"]), (True, "goose-lock", ""))
        os.close(fd)
        self.assertEqual(monitor.sample()["locked"], False)

    def test_goose_lock_beside_a_native_unlocked_field(self):
        self.hold_goose_lock()
        ipc = FakeIPC()
        ipc.status = {"sessionLocked": False}
        self.assertEqual(self.monitor(ipc).sample()["lockSource"], "hyprland+goose-lock")
        ipc.status = {"sessionLocked": True}
        self.assertEqual(self.monitor(ipc).sample()["lockSource"], "hyprland")

    def test_actual_status_shape_reads_the_goose_lock(self):
        self.supply("AC0", type="Mains", online="1")
        ipc = FakeIPC()
        result = self.monitor(ipc).sample()
        self.assertTrue(result["ac"])
        self.assertFalse(result["locked"])
        self.assertEqual(result["lockSource"], "goose-lock")
        self.assertEqual(result["monitors"], {"eDP-1": True, "HDMI-A-1": False})
        self.assertEqual(ipc.requests, ["status", "monitors"])

    def test_ipc_failure_turns_off_previously_known_outputs_and_recovers(self):
        ipc = FakeIPC()
        monitor = self.monitor(ipc)
        monitor.sample()
        ipc.failure = TimeoutError("transport blocked")
        failure = monitor.sample()
        self.assertTrue(failure["locked"])
        self.assertEqual(failure["monitors"], {"eDP-1": False, "HDMI-A-1": False})
        self.assertIn("compositor-unavailable", failure["reason"])
        ipc.failure = None
        self.assertFalse(monitor.sample()["locked"])

    def test_malformed_lock_and_monitor_values_do_not_become_truthy_booleans(self):
        for field, invalid in (("status", {"sessionLocked": "false"}), ("status", {}),
                               ("monitors", [{"name": "eDP-1", "dpmsStatus": 1}]),
                               ("monitors", [{"name": "eDP-1", "dpmsStatus": True}] * 2)):
            with self.subTest(field=field, invalid=invalid):
                ipc = FakeIPC()
                monitor = self.monitor(ipc)
                monitor.sample()
                setattr(ipc, field, invalid)
                result = monitor.sample()
                self.assertTrue(result["locked"])
                self.assertFalse(any(result["monitors"].values()))
        self.assertEqual(runtime.parse_monitors([{"name": "eDP-1", "dpmsStatus": True, "disabled": True}]), {"eDP-1": False})

    def lid(self, state):
        path = self.root / "lid" / "LID0"
        path.mkdir(parents=True, exist_ok=True)
        (path / "state").write_text(f"state:      {state}\n")
        return path.parent

    def test_closed_lid_turns_only_the_laptop_panel_off(self):
        ipc = FakeIPC()
        ipc.monitors = [{"name": "eDP-1", "dpmsStatus": True, "disabled": False},
                        {"name": "HDMI-A-1", "dpmsStatus": True, "disabled": False}]
        lid = self.lid("open")
        monitor = runtime.RuntimeMonitor(ipc=ipc, power_root=self.power, proc_root=self.proc, lid_root=lid)
        self.assertEqual(monitor.sample()["monitors"], {"eDP-1": True, "HDMI-A-1": True})
        self.lid("closed")
        closed = monitor.sample()
        self.assertEqual(closed["monitors"], {"eDP-1": False, "HDMI-A-1": True})
        self.assertIn("lid-closed", closed["reason"])
        self.assertFalse(closed["locked"])
        for name in ("LVDS-1", "DSI-1"):
            ipc.monitors = [{"name": name, "dpmsStatus": True, "disabled": False}]
            self.assertEqual(monitor.sample()["monitors"], {name: False})
        ipc.monitors = [{"name": "DP-1", "dpmsStatus": True, "disabled": False}]
        self.assertEqual(monitor.sample()["monitors"], {"DP-1": True})
        self.lid("open")
        self.assertEqual(monitor.sample()["monitors"], {"DP-1": True})

    def test_missing_or_unreadable_lid_reads_open(self):
        self.assertFalse(runtime.lid_closed(self.root / "no-lid"))
        broken = self.root / "lid-broken" / "LID0"
        broken.mkdir(parents=True)
        self.assertFalse(runtime.lid_closed(broken.parent))
        (broken / "state").write_text("x" * 400)
        self.assertFalse(runtime.lid_closed(broken.parent))
        self.assertFalse(runtime.lid_closed(self.lid("open")))
        self.assertTrue(runtime.lid_closed(self.lid("closed")))

    def test_loop_stops_once_the_parent_is_gone(self):
        monitor = types.SimpleNamespace(sample=lambda: self.fail("sampled after the parent left"))
        emitted = []
        runtime.run(monitor, threading.Event(), emitted.append, alive=lambda: False)
        self.assertEqual(emitted, [])
        alive = runtime.exit_with_parent(signal.SIGCONT)
        self.assertTrue(alive())

    def test_helper_exits_when_the_wallpaper_is_killed(self):
        code = ("import importlib.util,types; spec=importlib.util.spec_from_file_location('runtime',%r); "
                "m=importlib.util.module_from_spec(spec); spec.loader.exec_module(m); "
                "m.RuntimeMonitor=lambda:types.SimpleNamespace(sample=lambda:{'ac':True,'locked':False,'monitors':{}}); "
                "raise SystemExit(m.main([]))") % str(SOURCE)
        seconds = orphan_exit_seconds(code)
        self.assertIsNotNone(seconds, "the runtime helper outlived the wallpaper")
        self.assertLess(seconds, 1.0)

    def test_cursor_helper_exits_when_the_wallpaper_is_killed(self):
        env = dict(os.environ, XDG_RUNTIME_DIR=str(self.root), HYPRLAND_INSTANCE_SIGNATURE="missing")
        code = ("import runpy,sys; sys.argv=[%r]; runpy.run_path(%r, run_name='__main__')"
                % (str(CURSOR), str(CURSOR)))
        seconds = orphan_exit_seconds(code, env)
        self.assertIsNotNone(seconds, "the cursor helper outlived the wallpaper")
        self.assertLess(seconds, 1.0)

    def test_native_lock_and_goose_lock_both_pause(self):
        ipc = FakeIPC()
        ipc.status = {"sessionLocked": True}
        self.assertTrue(self.monitor(ipc).sample()["locked"])
        ipc.status = {"sessionLocked": False}
        self.assertFalse(self.monitor(ipc).sample()["locked"])
        self.hold_goose_lock()
        self.assertTrue(self.monitor(ipc).sample()["locked"])

    def test_direct_ipc_uses_exact_read_only_protocol_and_same_uid(self):
        connection = FakeSocket(json.dumps(STATUS).encode())
        with patch.object(runtime.socket, "socket", return_value=connection):
            result = runtime.HyprIPC(Path("/test/socket")).query("status")
        self.assertEqual(result, STATUS)
        self.assertEqual(connection.sent, [b"j/status"])
        self.assertTrue(connection.closed)
        self.assertTrue(all(0 < timeout <= runtime.IPC_TIMEOUT for timeout in connection.timeouts))
        foreign = FakeSocket(b"{}", uid=os.getuid() + 1)
        with patch.object(runtime.socket, "socket", return_value=foreign):
            with self.assertRaises(runtime.Unavailable):
                runtime.HyprIPC(Path("/test/socket")).query("status")
        self.assertEqual(foreign.sent, [])
        with self.assertRaises(runtime.Unavailable):
            runtime.HyprIPC(Path("/test/socket")).query("dispatch")

    def test_ipc_rejects_oversize_malformed_duplicate_and_expired_response(self):
        for payload in (b"not JSON", b'{"backend":"a","backend":"b"}', b"NaN", b"\xff"):
            with self.subTest(payload=payload), patch.object(runtime.socket, "socket", return_value=FakeSocket(payload)):
                with self.assertRaises((ValueError, UnicodeError)):
                    runtime.HyprIPC(Path("/test/socket")).query("status")
        with patch.object(runtime, "MAX_RESPONSE", 16), patch.object(runtime.socket, "socket", return_value=FakeSocket(b"x" * 40)):
            with self.assertRaisesRegex(runtime.Unavailable, "limit"):
                runtime.HyprIPC(Path("/test/socket")).query("status")
        with patch.object(runtime.time, "monotonic", side_effect=[0, 1]), patch.object(runtime.socket, "socket", return_value=FakeSocket(b"{}")):
            with self.assertRaisesRegex(runtime.Unavailable, "timed out"):
                runtime.HyprIPC(Path("/test/socket")).query("status")

    def test_socket_path_requires_known_instance_without_path_traversal(self):
        env = {"XDG_RUNTIME_DIR": "/run/user/1000", "HYPRLAND_INSTANCE_SIGNATURE": "abc_123_456"}
        self.assertEqual(str(runtime.socket_path(env)), "/run/user/1000/hypr/abc_123_456/.socket.sock")
        for signature in ("", "../other", "a/b", "x" * 101):
            with self.assertRaises(runtime.Unavailable):
                runtime.socket_path({**env, "HYPRLAND_INSTANCE_SIGNATURE": signature})

    def test_loop_emits_initial_and_changes_only_without_busy_polling(self):
        states = [{"ac": True}, {"ac": True}, {"ac": False}, {"ac": False}]
        emitted, waits = [], []
        class Stop:
            def is_set(self):
                return len(waits) >= len(states)
            def wait(self, seconds):
                waits.append(seconds)
        monitor = types.SimpleNamespace(sample=lambda: states[len(waits)])
        runtime.run(monitor, Stop(), emitted.append, clock=lambda: 0)
        self.assertEqual(emitted, [{"ac": True}, {"ac": False}])
        self.assertEqual(waits, [3.0] * 4)
        with patch.object(monitor, "sample", return_value={"ac": False}) as sample:
            runtime.run(monitor, threading.Event(), emitted.append, once=True)
            sample.assert_called_once()

    def test_broken_pipe_exits_loop_immediately(self):
        monitor = types.SimpleNamespace(sample=lambda: {"locked": True})
        stop = threading.Event()
        with patch.object(stop, "wait") as wait:
            def emit(_state):
                raise BrokenPipeError()
            runtime.run(monitor, stop, emit)
            wait.assert_not_called()

    def test_sigterm_exits_sleep_promptly_without_polling_host(self):
        code = "import importlib.util,types; spec=importlib.util.spec_from_file_location('runtime',%r); m=importlib.util.module_from_spec(spec); spec.loader.exec_module(m); m.RuntimeMonitor=lambda:types.SimpleNamespace(sample=lambda:{'ac':False,'locked':True,'monitors':{}}); raise SystemExit(m.main([]))" % str(SOURCE)
        process = subprocess.Popen([sys.executable, "-c", code], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        try:
            with selectors.DefaultSelector() as selector:
                selector.register(process.stdout, selectors.EVENT_READ)
                self.assertTrue(selector.select(3), "helper did not emit initial state")
            self.assertEqual(json.loads(process.stdout.readline())["locked"], True)
            process.terminate()
            _stdout, stderr = process.communicate(timeout=2)
            self.assertEqual(process.returncode, 0, stderr.decode())
        finally:
            if process.poll() is None:
                process.kill()
                process.wait()

    def test_burst_of_sigterms_never_deadlocks(self):
        # Shutdown delivers systemd's SIGTERM and the parent-death SIGTERM together.
        code = "import importlib.util,types; spec=importlib.util.spec_from_file_location('runtime',%r); m=importlib.util.module_from_spec(spec); spec.loader.exec_module(m); m.RuntimeMonitor=lambda:types.SimpleNamespace(sample=lambda:{'ac':False,'locked':True,'monitors':{}}); raise SystemExit(m.main([]))" % str(SOURCE)
        for _ in range(40):
            process = subprocess.Popen([sys.executable, "-c", code], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
            try:
                process.stdout.readline()
                for _ in range(30):
                    process.send_signal(signal.SIGTERM)
                self.assertEqual(process.wait(timeout=2), 0)
            finally:
                if process.poll() is None:
                    process.kill()
                    process.wait()
                process.stdout.close()


if __name__ == "__main__":
    unittest.main()
