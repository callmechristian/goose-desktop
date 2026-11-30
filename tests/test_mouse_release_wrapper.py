"""Controller locks and source binding; subprocesses are never executed."""
import fcntl
import importlib.machinery
import importlib.util
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

source = Path(__file__).resolve().parents[1] / "home/.local/bin/desktop-mouse-release"
loader = importlib.machinery.SourceFileLoader("mouse_release", str(source))
spec = importlib.util.spec_from_loader(loader.name, loader)
module = importlib.util.module_from_spec(spec)
loader.exec_module(module)


class ControllerTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.environment = patch.dict(os.environ, {"XDG_RUNTIME_DIR": self.temp.name})
        self.environment.start()
        self.addCleanup(self.environment.stop)

    def test_output_and_source_are_environment_data(self):
        monitor = "eDP-1; $(false)"
        with patch.object(module.subprocess, "run", return_value=subprocess.CompletedProcess([], 0)) as run:
            self.assertEqual(module.popup(monitor, "0x123"), 0)
        args, kwargs = run.call_args
        self.assertEqual(kwargs["env"]["MOUSE_RELEASE_OUTPUT"], monitor)
        self.assertEqual(kwargs["env"]["MOUSE_RELEASE_SOURCE"], "0x123")
        self.assertNotIn(monitor, args[0])
        self.assertIs(kwargs["stdin"], subprocess.DEVNULL)
        self.assertNotIn("input", kwargs)
        self.assertNotIn("shell", kwargs)

    def test_invalid_source_cannot_reach_qml_lua_evaluation(self):
        with patch.object(module.subprocess, "run") as run:
            with self.assertRaises(RuntimeError):
                module.popup("eDP-1", '0x123"); unexpected()')
            run.assert_not_called()

    def test_existing_controller_prevents_another(self):
        lock = Path(self.temp.name) / "desktop-mouse-release.lock"
        with lock.open("wb") as handle:
            fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
            with patch.object(module.subprocess, "run") as run:
                self.assertEqual(module.popup("eDP-1", "0x123"), 0)
                run.assert_not_called()

    def test_symlink_lock_rejected(self):
        target = Path(self.temp.name) / "target"
        target.write_text("unchanged")
        (Path(self.temp.name) / "desktop-mouse-release.lock").symlink_to(target)
        with patch.object(module.subprocess, "run") as run:
            with self.assertRaises(OSError):
                module.popup("eDP-1", "0x123")
            run.assert_not_called()
        self.assertEqual(target.read_text(), "unchanged")

    def test_dismissal_and_failure_release_lock(self):
        with patch.object(module.subprocess, "run", side_effect=FileNotFoundError):
            with self.assertRaises(FileNotFoundError):
                module.popup("eDP-1", "0x123")
        with patch.object(module.subprocess, "run", return_value=subprocess.CompletedProcess([], 0)) as run:
            self.assertEqual(module.popup("eDP-1", "0x123"), 0)
            self.assertEqual(module.popup("eDP-1", "0x123"), 0)
            self.assertEqual(run.call_count, 2)

    def test_shared_runtime_directory_rejected(self):
        Path(self.temp.name).chmod(0o755)
        with patch.object(module.subprocess, "run") as run:
            with self.assertRaises(RuntimeError):
                module.popup("eDP-1", "0x123")
            run.assert_not_called()


if __name__ == "__main__":
    unittest.main()
