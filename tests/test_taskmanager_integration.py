"""The seams between the Task Manager's lanes: the held file Startup writes and deploy.py reads,
the fingerprints both compute, and the shapes the sampler's modules hand to each other.

    python3 -m unittest tests.test_taskmanager_integration -v
"""
import importlib.util
import json
import os
from pathlib import Path
import shutil
import stat
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "home/.local/lib/goose-taskmanager"


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, str(path))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


startup = load("tm_int_startup", LIB / "startup.py")
gpuprocs = load("tm_int_gpuprocs", LIB / "gpuprocs.py")
details = load("tm_int_details", LIB / "details.py")
sockdiag = load("tm_int_sockdiag", LIB / "sockdiag.py")
sys.path.insert(0, str(ROOT))
deploy = load("tm_int_deploy", ROOT / "deploy.py")


class HeldContract(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp(prefix="tm-int-"))
        self.addCleanup(shutil.rmtree, str(self.dir), True)
        self.manifest = self.dir / "state/manifest.json"
        self.manifest.parent.mkdir(parents=True)
        self.held = startup.HeldFile(str(self.manifest.parent / "startup-held.json"))

    def test_deploy_reads_what_startup_writes(self):
        rel = ".config/systemd/user/graphical-session.target.wants/goose-notes.service"
        self.held.update(add={rel: {"key": "unit:goose-notes.service", "reason": "Turned off in Startup"}})
        with mock.patch.object(deploy, "MANIFEST", self.manifest):
            self.assertEqual(deploy.held_file(), Path(self.held.path))
            held = deploy.load_held()
        self.assertEqual(set(held), {Path(rel)})
        self.assertEqual(held[Path(rel)]["key"], "unit:goose-notes.service")
        self.assertEqual(held[Path(rel)]["reason"], "Turned off in Startup")
        self.assertEqual(stat.S_IMODE(os.stat(self.held.path).st_mode), 0o600)
        self.assertEqual(json.loads(Path(self.held.path).read_text())["version"], 1)

    def test_a_cleared_entry_is_no_longer_held(self):
        rel = ".config/autostart/x.desktop"
        self.held.update(add={rel: {"key": "xdg:x.desktop"}})
        self.held.update(remove=[rel])
        with mock.patch.object(deploy, "MANIFEST", self.manifest):
            self.assertEqual(deploy.load_held(), {})

    def test_both_sides_fingerprint_files_links_and_nothing_alike(self):
        f = self.dir / "a.txt"
        f.write_text("hello")
        link = self.dir / "l"
        os.symlink("somewhere", link)
        gone = self.dir / "gone"
        for p in (f, link, gone):
            self.assertEqual(startup.fingerprint(str(p)), deploy.fingerprint(p), p.name)
        self.assertEqual(deploy.fingerprint(link), "link:somewhere")
        self.assertIsNone(deploy.fingerprint(gone))


class ModuleShapes(unittest.TestCase):
    def test_gpu_group_fields_feed_the_sampler_rows(self):
        entries = [{"gpu": 10.0, "gpu_dev": "A", "vram": 5}, {"gpu": 40.5, "gpu_dev": "B", "vram": 7}, {}]
        self.assertEqual(gpuprocs.group_fields(entries), {"gpu": 40.5, "gpu_dev": "B", "vram": 12})
        self.assertEqual(gpuprocs.group_fields([{}]), {})

    def test_details_replies_carry_what_the_panel_reads(self):
        d = details.Details()
        pid = os.getpid()
        stat_fields = Path("/proc/%d/stat" % pid).read_text().rsplit(")", 1)[1].split()
        reply = d.process("x", pid, int(stat_fields[19]), gpu=[{"dev": "G", "util": 1.0, "vram": 2, "engines": {"render": 1.0}}],
                          net={"rx": 3, "tx": 4})
        self.assertTrue(reply["ok"])
        for key in ("t", "id", "kind", "name", "started", "chain", "threads", "fds", "fd_limit", "pss", "swap",
                    "io_read", "io_write", "unit", "nice", "gpu", "net", "exe", "cwd"):
            self.assertIn(key, reply, key)
        json.dumps(reply, allow_nan=False)
        group = d.group("g", "app:x", [{"pid": pid, "start": int(stat_fields[19]), "name": "n", "cpu": 1.0, "mem": 2}])
        for key in ("members", "pss", "top", "windows", "unit"):
            self.assertIn(key, group, key)

    def test_net_results_have_the_keys_the_sampler_copies(self):
        net = sockdiag.NetProc(mock.Mock(proc="/proc", sys="/sys"), diag_fn=lambda *a, **k: [],
                               helper_fn=lambda: None, udp_fn=lambda: False, opens_fn=lambda: 0,
                               exact_fn=lambda items: [])
        res = net.sample({}, os.getuid(), 100.0, True, phys=(0, 0))
        for key in ("netacct", "per_pid", "attr", "fresh", "ms", "udp"):
            self.assertIn(key, res, key)
        self.assertEqual(net.probe(), "tcp")


if __name__ == "__main__":
    unittest.main()
