"""The Task Manager details op (home/.local/lib/goose-taskmanager/details.py).

Runs against fake /proc trees in a temporary folder.  The process env must
never be opened: a fake environ file holds a sentinel and every open is
watched.

    python3 -m unittest tests.test_taskmanager_details -v
"""
import importlib.util
import os
from pathlib import Path
import re
import shutil
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
MODULE = ROOT / "home/.local/lib/goose-taskmanager/details.py"
_spec = importlib.util.spec_from_file_location("goose_taskmanager_details", MODULE)
dt = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(dt)

ME = os.getuid()
CLK = 100
BTIME = 1_700_000_000
SECRET = "SUPERSECRET_ENV_SENTINEL"
USER_CG = "0::/user.slice/user-%d.slice/user@%d.service/app.slice/app-graphical.slice/" % (ME, ME)


class FakeClock:
    def __init__(self):
        self.t = 0.0
        self.step = 0.0

    def __call__(self):
        self.t += self.step
        return self.t


class World:
    def __init__(self, base):
        self.proc = Path(base) / "proc"
        self.proc.mkdir()
        (self.proc / "stat").write_text("cpu  1 2 3\nbtime %d\n" % BTIME)

    def add(self, pid, comm="chromium", ppid=1, start=5000, uid=None, nice=0, threads=3, cmd=None, cg=None,
            pss=2048, swap=64, fds=4, own_files=True, state="S"):
        uid = ME if uid is None else uid
        d = self.proc / str(pid)
        (d / "fd").mkdir(parents=True)
        f = [state, ppid] + [0] * 9 + [10, 5, 0, 0, 20, nice, threads, 0, start, 1000, 20]
        (d / "stat").write_text("%d (%s) %s\n" % (pid, comm, " ".join(str(x) for x in f)))
        (d / "status").write_text("Name:\t%s\nUid:\t%d\t%d\t%d\t%d\n" % (comm, uid, uid, uid, uid))
        argv = cmd if cmd is not None else ["/usr/lib/chromium/chromium", "--type=renderer"]
        (d / "cmdline").write_bytes(b"\0".join(a.encode() for a in argv) + b"\0")
        (d / "cgroup").write_text(cg if cg is not None else USER_CG + "app-chromium-1.scope\n")
        (d / "environ").write_text("TOKEN=%s\0" % SECRET)
        (d / "limits").write_text("Limit  Soft Limit  Hard Limit  Units\nMax open files            8192                 524288               files\n")
        (d / "io").write_text("rchar: 1\nwchar: 2\nread_bytes: 4096\nwrite_bytes: 8192\ncancelled_write_bytes: 0\n")
        (d / "smaps_rollup").write_text("Rss: 5000 kB\nPss: %d kB\nSwap: %d kB\nSwapPss: 1 kB\n" % (pss, swap))
        for i in range(fds):
            os.symlink("/dev/null", d / "fd" / str(i))
        if own_files:
            os.symlink("/usr/lib/chromium/chromium", d / "exe")
            os.symlink("/home/user", d / "cwd")
        return d


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="tm-details-")
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.w = World(self.tmp)
        self.clock = FakeClock()
        self.d = dt.Details(proc=str(self.w.proc), uid=ME, clock=self.clock, clk_tck=CLK, user_name=lambda uid: "user%d" % uid)


class TestProcess(Base):
    def test_every_field_of_an_own_process(self):
        self.w.add(1, "systemd", ppid=0, start=1)
        self.w.add(10, "chromium", ppid=1, start=100)
        self.w.add(20, "chromium", ppid=10, start=5000, nice=-2, threads=37, fds=233, pss=2048, swap=64)
        out = self.d.process("r1", 20, 5000, gpu=[{"dev": "NVIDIA", "util": 95.04, "vram": 100, "engines": {"render": 95.04, "video": 0}}],
                             net={"rx": 1000, "tx": 20})
        self.assertTrue(out["ok"])
        self.assertEqual(out["t"], "details")
        self.assertEqual(out["id"], "r1")
        self.assertEqual(out["kind"], "proc")
        self.assertEqual(out["error"], "")
        self.assertEqual(out["name"], "chromium")
        self.assertEqual(out["exe"], "/usr/lib/chromium/chromium")
        self.assertEqual(out["cwd"], "/home/user")
        self.assertEqual(out["cmd"], "/usr/lib/chromium/chromium --type=renderer")
        self.assertEqual(out["started"], BTIME + 5000 // CLK)
        self.assertEqual(out["chain"], [{"pid": 10, "name": "chromium"}, {"pid": 1, "name": "systemd"}])
        self.assertEqual(out["threads"], 37)
        self.assertEqual(out["fds"], 233)
        self.assertEqual(out["fd_limit"], 8192)
        self.assertEqual(out["pss"], 2048 * 1024)
        self.assertEqual(out["swap"], 64 * 1024)
        self.assertEqual(out["io_read"], 4096)
        self.assertEqual(out["io_write"], 8192)
        self.assertEqual(out["unit"], "app-chromium-1.scope")
        self.assertEqual(out["nice"], -2)
        self.assertEqual(out["gpu"], [{"dev": "NVIDIA", "util": 95.0, "vram": 100, "engines": {"render": 95.0, "video": 0.0}}])
        self.assertEqual(out["net"], {"rx": 1000, "tx": 20})
        self.assertEqual(out["user"], "user%d" % ME)
        self.assertTrue(out["own"])

    def test_chain_is_capped_at_eight_and_survives_loops(self):
        for i in range(1, 15):
            self.w.add(i, "p%d" % i, ppid=i - 1 if i > 1 else 14, start=i)  # 1's parent is 14: a loop
        out = self.d.process("r", 14, 14)
        self.assertLessEqual(len(out["chain"]), 8)
        pids = [c["pid"] for c in out["chain"]]
        self.assertEqual(len(pids), len(set(pids)))

    def test_chain_stops_at_a_vanished_parent(self):
        self.w.add(20, ppid=77)
        self.assertEqual(self.d.process("r", 20, 5000)["chain"], [])

    def test_gone_process_is_calm(self):
        out = self.d.process("r", 999, 1)
        self.assertEqual(out, {"t": "details", "id": "r", "kind": "proc", "ok": False, "error": "gone"})

    def test_pid_reuse_is_gone_not_the_new_process(self):
        self.w.add(20, start=6000)
        out = self.d.process("r", 20, 5000)
        self.assertFalse(out["ok"])
        self.assertEqual(out["error"], "gone")

    def test_a_process_may_vanish_halfway(self):
        d = self.w.add(20)
        for name in ("exe", "cwd"):
            os.unlink(d / name)
        shutil.rmtree(d / "fd")
        (d / "smaps_rollup").unlink()
        (d / "io").unlink()
        (d / "limits").unlink()
        out = self.d.process("r", 20, 5000)
        self.assertTrue(out["ok"])
        for key in ("exe", "cwd", "fds", "fd_limit", "pss", "swap", "io_read", "io_write"):
            self.assertNotIn(key, out)
        self.assertEqual(out["threads"], 3)

    def test_unlimited_open_files_is_left_out(self):
        d = self.w.add(20)
        (d / "limits").write_text("Max open files            unlimited            unlimited            files\n")
        self.assertNotIn("fd_limit", self.d.process("r", 20, 5000))

    def test_other_users_process_only_gets_unprivileged_fields(self):
        self.w.add(1, "systemd", ppid=0, start=1, uid=0)
        self.w.add(30, "sshd", ppid=1, start=40, uid=0, cg="0::/system.slice/sshd.service\n", pss=999)
        out = self.d.process("r", 30, 40)
        self.assertTrue(out["ok"])
        self.assertFalse(out["own"])
        for key in ("exe", "cwd", "fds", "fd_limit", "pss", "swap", "io_read", "io_write"):
            self.assertNotIn(key, out)
        self.assertEqual(out["name"], "sshd")
        self.assertEqual(out["unit"], "sshd.service")
        self.assertEqual(out["chain"], [{"pid": 1, "name": "systemd"}])
        self.assertIn("cmd", out)
        self.assertIn("nice", out)

    def test_unit_is_decoded_and_can_be_overridden(self):
        self.w.add(20, cg=USER_CG + "app-Hyprland-desktop\\x2dcommands-13863e01.scope\n")
        self.assertEqual(self.d.process("r", 20, 5000)["unit"], "app-Hyprland-desktop-commands-13863e01.scope")
        self.assertEqual(self.d.process("r", 20, 5000, unit="steam.service")["unit"], "steam.service")

    def test_untrusted_text_is_cleaned_and_secrets_redacted(self):
        self.w.add(20, comm="evil‮name", cmd=["/bin/tool", "--token=abc123", "--password", "hunter2", "line\nbreak‮"])
        out = self.d.process("r", 20, 5000)
        self.assertNotIn("‮", out["name"])
        self.assertNotIn("abc123", out["cmd"])
        self.assertNotIn("hunter2", out["cmd"])
        self.assertNotIn("\n", out["cmd"])
        self.assertNotIn("‮", out["cmd"])

    def test_cmd_is_capped(self):
        self.w.add(20, cmd=["/bin/x"] + ["a" * 100] * 20)
        self.assertLessEqual(len(self.d.process("r", 20, 5000)["cmd"]), 400)

    def test_bad_pid_argument(self):
        self.assertEqual(self.d.process("r", "x", 1)["error"], "bad_target")
        self.assertEqual(self.d.process("r", None, 1)["error"], "bad_target")

    def test_gpu_and_net_are_optional_and_sanitised(self):
        self.w.add(20)
        out = self.d.process("r", 20, 5000, gpu=[{"dev": "X", "util": float("nan"), "engines": {"render": float("inf")}}], net={"rx": -5, "tx": "x"})
        self.assertEqual(out["gpu"][0]["util"], 0.0)
        self.assertEqual(out["gpu"][0]["engines"], {"render": 0.0})
        self.assertEqual(out["net"], {"rx": 0, "tx": 0})
        plain = self.d.process("r", 20, 5000)
        self.assertNotIn("gpu", plain)
        self.assertNotIn("net", plain)

    def test_start_none_skips_the_identity_check(self):
        self.w.add(20)
        self.assertTrue(self.d.process("r", 20, None)["ok"])


class TestGroup(Base):
    def members(self, n, **kw):
        out = []
        for i in range(n):
            pid = 100 + i
            self.w.add(pid, "chromium", start=1000 + i, pss=1000, **kw)
            out.append({"pid": pid, "start": 1000 + i, "name": "chromium", "cpu": float(i), "mem": 100 * i})
        return out

    def test_group_fields(self):
        ms = self.members(12)
        out = self.d.group("g1", "app:chromium", ms, windows=3, unit="app-chromium-1.scope")
        self.assertTrue(out["ok"])
        self.assertEqual((out["t"], out["id"], out["kind"], out["key"]), ("details", "g1", "group", "app:chromium"))
        self.assertEqual(out["members"], 12)
        self.assertEqual(out["windows"], 3)
        self.assertEqual(out["unit"], "app-chromium-1.scope")
        self.assertEqual(out["pss"], 12 * 1000 * 1024)
        self.assertEqual(len(out["top"]), 8)
        self.assertEqual([t["pid"] for t in out["top"]][:2], [111, 110])  # busiest first
        self.assertEqual(set(out["top"][0]), {"pid", "start", "name", "cpu", "mem"})
        self.assertNotIn("pss_partial", out)

    def test_empty_group_is_gone(self):
        out = self.d.group("g", "app:x", [])
        self.assertEqual((out["ok"], out["error"]), (False, "gone"))

    def test_other_users_members_and_exited_members_add_no_pss(self):
        ms = self.members(2)
        self.w.add(200, "sudo", start=7, uid=0, pss=5000)
        ms.append({"pid": 200, "start": 7, "name": "sudo", "cpu": 0, "mem": 0})
        ms.append({"pid": 300, "start": 8, "name": "gone", "cpu": 0, "mem": 0})
        ms.append({"pid": 100, "start": 9999, "name": "reused", "cpu": 0, "mem": 0})  # wrong start for pid 100
        out = self.d.group("g", "k", ms)
        self.assertEqual(out["pss"], 2 * 1000 * 1024)
        self.assertEqual(out["members"], 5)

    def test_group_without_readable_pss_omits_it(self):
        self.w.add(200, "sudo", start=7, uid=0)
        out = self.d.group("g", "k", [{"pid": 200, "start": 7, "name": "sudo", "cpu": 1, "mem": 1}])
        self.assertTrue(out["ok"])
        self.assertNotIn("pss", out)

    def test_pss_budget_marks_the_sum_partial(self):
        ms = self.members(10)
        self.clock.step = 0.1
        d = dt.Details(proc=str(self.w.proc), uid=ME, clock=self.clock, clk_tck=CLK, pss_budget_s=0.25)
        out = d.group("g", "k", ms)
        self.assertTrue(out["pss_partial"])
        self.assertLess(out["pss"], 10 * 1000 * 1024)

    def test_bad_member_entries_are_ignored(self):
        out = self.d.group("g", "k", [None, {"pid": "x"}, {"pid": 5, "name": "a‮b", "cpu": float("nan"), "mem": None}])
        self.assertTrue(out["ok"])
        self.assertEqual(out["members"], 1)
        self.assertEqual(out["top"][0]["cpu"], 0.0)
        self.assertNotIn("‮", out["top"][0]["name"])


class TestNeverReadsTheEnvironment(Base):
    def test_no_environ_file_is_ever_opened(self):
        self.w.add(20)
        self.w.add(21)
        opened = []
        real_os_open, real_open = os.open, open

        def spy_os_open(path, *a, **k):
            opened.append(str(path))
            return real_os_open(path, *a, **k)

        def spy_open(path, *a, **k):
            opened.append(str(path))
            return real_open(path, *a, **k)

        import builtins

        os.open, builtins.open = spy_os_open, spy_open
        try:
            out = self.d.process("r", 20, 5000)
            grp = self.d.group("g", "k", [{"pid": 20, "start": 5000, "name": "a", "cpu": 0, "mem": 0}, {"pid": 21, "start": 5000, "name": "b", "cpu": 0, "mem": 0}])
        finally:
            os.open, builtins.open = real_os_open, real_open
        self.assertTrue(out["ok"] and grp["ok"])
        self.assertTrue(any("/cmdline" in p for p in opened))  # the spy sees reads
        self.assertFalse([p for p in opened if p.endswith("environ")])
        self.assertNotIn(SECRET, repr(out) + repr(grp))

    def test_the_source_never_names_the_file(self):
        text = MODULE.read_text()
        self.assertIsNone(re.search(r"environ[\"'/]", text))
        self.assertIsNone(re.search(r"[\"'/]environ", text))


if __name__ == "__main__":
    unittest.main()
