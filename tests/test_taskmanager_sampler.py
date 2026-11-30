"""The Task Manager sampler (home/.local/lib/goose-taskmanager/sampler.py).

Everything runs against fake /proc and /sys trees in a temporary folder.  The
signal function, the systemctl runner, the Hyprland client list and NVML are
injected, so no real process is ever signalled and no real GPU is touched.

    python3 -m unittest tests.test_taskmanager_sampler -v
"""
import importlib.util
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
SAMPLER = ROOT / "home/.local/lib/goose-taskmanager/sampler.py"
_spec = importlib.util.spec_from_file_location("goose_taskmanager_sampler", SAMPLER)
sm = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(sm)

_real_stderr = None


def setUpModule():
    """The sampler logs one stderr line per action; keep the test output quiet."""
    import io

    global _real_stderr
    _real_stderr = sys.stderr
    sys.stderr = io.StringIO()


def tearDownModule():
    sys.stderr = _real_stderr


UID = 1000
SELF_PID = 9000  # the sampler
PARENT_PID = 8000  # the Quickshell app that started it

USER_CG = "0::/user.slice/user-1000.slice/user@1000.service/"


def cg_app(unit):
    return USER_CG + "app.slice/app-graphical.slice/" + unit


def cg_service(unit):
    return USER_CG + "app.slice/" + unit


def cg_session(unit):
    return USER_CG + "session.slice/" + unit


def cg_system(unit):
    return "0::/system.slice/" + unit


class FakeClock:
    def __init__(self):
        self.t = 5000.0

    def __call__(self):
        return self.t

    def advance(self, seconds):
        self.t += seconds


class FakeNvml:
    created = 0
    calls = 0

    def __init__(self):
        FakeNvml.created += 1

    def name(self, addr):
        FakeNvml.calls += 1
        return "NVIDIA GeForce Test"

    def query(self, addr):
        FakeNvml.calls += 1
        return {"busy": 33, "mem_used": 100, "mem_total": 1000, "temp_c": 50, "power_w": 7.5}


class Machine:
    """Builds fake /proc, /sys, home and run trees."""

    def __init__(self, base):
        self.base = Path(base)
        self.proc = self.base / "proc"
        self.sys = self.base / "sys"
        self.home = self.base / "home"
        self.run = self.base / "run"
        for d in (self.proc, self.sys, self.home, self.run):
            d.mkdir(parents=True, exist_ok=True)
        (self.home / ".local/share/applications").mkdir(parents=True)
        self.ncpu = 4
        self.cpu = [[100, 0, 100, 800, 0, 0, 0, 0] for _ in range(self.ncpu)]
        self.write_global()
        self.pids = {}

    # -- global files ----------------------------------------------------

    def write(self, path, text):
        path = Path(path)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)

    def write_global(self):
        rows = ["cpu  " + " ".join(str(sum(c[i] for c in self.cpu)) for i in range(8))]
        for i, c in enumerate(self.cpu):
            rows.append("cpu%d " % i + " ".join(str(x) for x in c))
        rows.append("btime 1700000000")
        self.write(self.proc / "stat", "\n".join(rows) + "\n")
        self.write(self.proc / "loadavg", "0.50 0.40 0.30 2/777 4321\n")
        self.write(self.proc / "uptime", "1234.56 4000.00\n")
        self.write(
            self.proc / "meminfo",
            "MemTotal: 1000000 kB\nMemFree: 100000 kB\nMemAvailable: 600000 kB\nBuffers: 20000 kB\n"
            "Cached: 300000 kB\nShmem: 50000 kB\nAnonPages: 250000 kB\nSwapTotal: 500000 kB\nSwapFree: 400000 kB\n",
        )
        self.write(self.proc / "cpuinfo", "processor\t: 0\nmodel name\t: Fake CPU 9000\n")
        self.write(self.proc / "sys/kernel/hostname", "fakehost\n")
        self.write(self.proc / "pressure/cpu", "some avg10=1.50 avg60=0.00 avg300=0.00 total=1\n")
        self.write(
            self.proc / "pressure/memory",
            "some avg10=2.25 avg60=0.00 avg300=0.00 total=1\nfull avg10=0.75 avg60=0.00 avg300=0.00 total=1\n",
        )
        self.write(self.proc / "pressure/io", "some avg10=30.00 avg60=0.00 avg300=0.00 total=1\n")
        self.write(
            self.proc / "mounts",
            "/dev/mapper/root / btrfs rw 0 0\n/dev/nvme0n1p1 /boot vfat rw 0 0\ntmpfs /run tmpfs rw 0 0\n",
        )
        self.set_diskstats(0, 0)
        self.set_net(0, 0)

    def set_cpu(self, core, busy, idle):
        c = self.cpu[core]
        c[0] += busy
        c[3] += idle
        self.write_global()

    def set_diskstats(self, rsectors, wsectors, ticks=0):
        self.write(
            self.proc / "diskstats",
            "259 0 nvme0n1 1 0 %d 0 1 0 %d 0 0 %d 0\n259 1 nvme0n1p1 1 0 99999 0 1 0 99999 0 0 99999 0\n"
            " 253 0 dm-0 1 0 5 0 1 0 5 0 0 5 0\n" % (rsectors, wsectors, ticks),
        )
        self.write(self.sys / "block/nvme0n1/device/model", "FAKE NVME 1TB   \n")
        self.write(self.sys / "block/nvme0n1/size", "2000000\n")
        (self.sys / "block/dm-0").mkdir(parents=True, exist_ok=True)

    def set_net(self, rx, tx, wifi_up=False):
        self.write(
            self.proc / "net/dev",
            "Inter-|   Receive\n face |bytes\n"
            "    lo: 9 0 0 0 0 0 0 0 9 0 0 0 0 0 0 0\n"
            "  eth0: %d 0 0 0 0 0 0 0 %d 0 0 0 0 0 0 0\n"
            "  wlan0: 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0\n" % (rx, tx),
        )
        for name, state, speed in (("eth0", "up", "1000"), ("wlan0", "up" if wifi_up else "down", "-1")):
            d = self.sys / "class/net" / name
            self.write(d / "operstate", state + "\n")
            self.write(d / "carrier", "1\n" if state == "up" else "0\n")
            self.write(d / "speed", speed + "\n")
            self.write(d / "type", "1\n")
        (self.sys / "class/net/wlan0/wireless").mkdir(parents=True, exist_ok=True)
        (self.sys / "class/net/lo").mkdir(parents=True, exist_ok=True)

    def add_gpus(self, nvidia_status="active"):
        d = self.sys / "bus/pci/devices/0000:00:02.0"
        self.write(d / "class", "0x030000\n")
        self.write(d / "vendor", "0x8086\n")
        self.write(d / "drm/card1/gt/gt0/rc6_residency_ms", "1000\n")
        self.write(d / "drm/card1/gt/gt0/rps_act_freq_mhz", "600\n")
        d = self.sys / "bus/pci/devices/0000:01:00.0"
        self.write(d / "class", "0x030200\n")
        self.write(d / "vendor", "0x10de\n")
        self.write(d / "power/runtime_status", nvidia_status + "\n")
        self.write(self.sys / "devices/cpu_core/cpus", "0-2\n")
        self.write(self.sys / "devices/cpu_atom/cpus", "3\n")

    def set_rc6(self, ms):
        self.write(self.sys / "bus/pci/devices/0000:00:02.0/drm/card1/gt/gt0/rc6_residency_ms", "%d\n" % ms)

    # -- processes -------------------------------------------------------

    def add(self, pid, comm, ppid=1, uid=UID, cgroup="", cmd=None, start=None, utime=0, stime=0, state="S",
            rss=1000, shared=100, flags=0, threads=1, io=None, exe=None, cwd=None):
        d = self.proc / str(pid)
        d.mkdir(parents=True, exist_ok=True)
        start = start if start is not None else 10000 + pid
        self.pids[pid] = {"comm": comm, "ppid": ppid, "state": state, "utime": utime, "stime": stime,
                          "start": start, "rss": rss, "flags": flags, "threads": threads}
        self.rewrite(pid)
        self.write(d / "statm", "%d %d %d 0 0 0 0\n" % (rss + 50, rss, shared))
        self.write(d / "status", "Name:\t%s\nUid:\t%d\t%d\t%d\t%d\n" % (comm, uid, uid, uid, uid))
        argv = cmd if cmd is not None else [comm]
        (d / "cmdline").write_bytes(b"\0".join(a.encode() for a in argv) + (b"\0" if flags & 0x200000 == 0 else b""))
        if flags & 0x200000:
            (d / "cmdline").write_bytes(b"")
        self.write(d / "cgroup", (cgroup or "0::/") + "\n")
        if io is not None:
            self.write(d / "io", "rchar: 1\nwchar: 1\nread_bytes: %d\nwrite_bytes: %d\n" % io)
        if exe:
            try:
                (d / "exe").unlink()
            except FileNotFoundError:
                pass
            (d / "exe").symlink_to(exe)
        if cwd:
            try:
                (d / "cwd").unlink()
            except FileNotFoundError:
                pass
            (d / "cwd").symlink_to(cwd)
        return pid

    def rewrite(self, pid):
        p = self.pids[pid]
        fields = [p["state"], p["ppid"], 0, 0, 0, 0, p["flags"], 0, 0, 0, 0, p["utime"], p["stime"], 0, 0, 20, 0,
                  p["threads"], 0, p["start"], 0, p["rss"]]
        text = "%d (%s) %s\n" % (pid, p["comm"], " ".join(str(x) for x in fields))
        self.write(self.proc / str(pid) / "stat", text)

    def set_cpu_ticks(self, pid, utime, stime=0):
        self.pids[pid]["utime"] = utime
        self.pids[pid]["stime"] = stime
        self.rewrite(pid)

    def set_state(self, pid, state):
        self.pids[pid]["state"] = state
        self.rewrite(pid)

    def remove(self, pid):
        shutil.rmtree(self.proc / str(pid), ignore_errors=True)

    def base_system(self):
        """pid 1, the sampler, its parent."""
        self.add(1, "systemd", ppid=0, uid=0, cgroup="0::/init.scope")
        self.add(PARENT_PID, "quickshell", ppid=1, cgroup=cg_app("app-Hyprland-quickshell-aaaa1111.scope"),
                 cmd=["/usr/bin/quickshell", "--path", "/h/.local/lib/goose-taskmanager/main.qml"])
        self.add(SELF_PID, "python3", ppid=PARENT_PID, cgroup=cg_app("app-Hyprland-quickshell-aaaa1111.scope"),
                 cmd=["/usr/bin/python3", "-I", "sampler.py", "--stream"], io=(0, 0))

    def desktop(self, name, text):
        self.write(self.home / ".local/share/applications" / name, text)


UNITS_USER = [
    {"unit": "goose-agent.service", "active": "active", "sub": "running", "description": "GoOSe full Codex session runtime"},
    {"unit": "goose-notes.service", "active": "active", "sub": "running", "description": "GoOSe Notes"},
    {"unit": "hypridle.service", "active": "active", "sub": "running", "description": "Hyprland's idle daemon"},
    {"unit": "wayland-wm@hyprland.desktop.service", "active": "active", "sub": "running", "description": "Hyprland"},
    {"unit": "pipewire.service", "active": "active", "sub": "running", "description": "PipeWire"},
    {"unit": "app-Hyprland-foot-aaaa1111.scope", "active": "active", "sub": "running", "description": "foot"},
]
UNITS_SYSTEM = [
    {"unit": "sshd.service", "active": "active", "sub": "running", "description": "OpenSSH Daemon"},
]


class Env:
    """A sampler bound to a fake machine, with every effect recorded."""

    def __init__(self, test, machine=None, clients=None, nvidia="active", **cfg_extra):
        self.m = machine or Machine(tempfile.mkdtemp(prefix="tm-sampler-"))
        test.addCleanup(shutil.rmtree, str(self.m.base), True)
        self.clock = FakeClock()
        self.kills = []
        self.systemctl_calls = []
        self.clients = clients if clients is not None else []
        self.units_user = list(UNITS_USER)
        self.units_system = list(UNITS_SYSTEM)
        self.restart_rc = 0
        FakeNvml.created = FakeNvml.calls = 0
        self.m.add_gpus(nvidia)
        self.m.base_system()
        self.cfg = sm.Config(
            proc=str(self.m.proc), sys=str(self.m.sys), home=str(self.m.home), run=str(self.m.run),
            uid=UID, pid=SELF_PID, ppid=PARENT_PID, clk_tck=100, page=4096,
            kill_fn=self.kill, systemctl=self.systemctl, clients_fn=lambda: list(self.clients),
            nvml_factory=FakeNvml, clock=self.clock, wall=lambda: 1700000000.0 + self.clock.t,
            sleep=lambda s: None, settle=0, env={}, app_dirs=[str(self.m.home / ".local/share/applications")],
            **cfg_extra,
        )
        self.s = None

    def kill(self, pid, sig):
        self.kills.append((pid, sig))

    def systemctl(self, args):
        self.systemctl_calls.append(list(args))
        if "list-units" in args:
            data = self.units_user if "--user" in args else self.units_system
            return 0, json.dumps(data), ""
        if "restart" in args:
            return self.restart_rc, "", "boom" if self.restart_rc else ""
        return 1, "", "unsupported"

    def sampler(self):
        if self.s is None:
            self.s = sm.Sampler(self.cfg)
        return self.s

    def tick(self, page="apps", expanded=(), advance=1.0, **view):
        s = self.sampler()
        v = {"op": "view", "page": page, "expanded": list(expanded)}
        v.update(view)
        s.handle(v)
        self.clock.advance(advance)
        return s.tick()


def groups_of(tick):
    return {g["key"]: g for g in tick["groups"]}


def member_pids(group):
    return sorted(m["pid"] for m in group["members"])


class SysSampling(unittest.TestCase):
    def test_hello_describes_the_machine(self):
        env = Env(self)
        hello = env.sampler().hello()
        self.assertEqual(hello["t"], "hello")
        self.assertEqual(hello["v"], 1)
        self.assertEqual(hello["ncpu"], 4)
        self.assertEqual(hello["cores"], {"p": [0, 1, 2], "e": [3]})
        self.assertEqual(hello["cpu_model"], "Fake CPU 9000")
        self.assertEqual(hello["mem_total"], 1000000 * 1024)
        self.assertEqual(hello["swap_total"], 500000 * 1024)
        self.assertEqual(hello["hostname"], "fakehost")
        self.assertEqual(hello["boot"], 1700000000)
        self.assertEqual([g["id"] for g in hello["gpus"]], ["intel", "nvidia0"])
        self.assertEqual(hello["gpus"][1]["name"], "NVIDIA GeForce Test")
        self.assertEqual(hello["gpus"][1]["kind"], "dgpu")
        self.assertEqual(hello["disks"], [{"id": "nvme0n1", "model": "FAKE NVME 1TB", "size": 2000000 * 512}])
        self.assertEqual(hello["nets"], [{"id": "eth0", "kind": "ethernet"}, {"id": "wlan0", "kind": "wifi"}])

    def test_hello_leaves_cores_out_without_hybrid_cpu(self):
        env = Env(self)
        shutil.rmtree(env.m.sys / "devices/cpu_core")
        shutil.rmtree(env.m.sys / "devices/cpu_atom")
        self.assertNotIn("cores", env.sampler().hello())

    def test_cpu_percent_total_and_per_core(self):
        env = Env(self)
        s = env.sampler()
        env.tick("performance")
        env.m.set_cpu(0, busy=50, idle=50)  # core 0: 50% busy
        env.m.set_cpu(1, busy=0, idle=100)
        t = env.tick("performance")
        self.assertAlmostEqual(t["sys"]["cores"][0], 50.0, places=1)
        self.assertAlmostEqual(t["sys"]["cores"][1], 0.0, places=1)
        self.assertEqual(len(t["sys"]["cores"]), 4)
        # total: core 0 added 50 busy of 100 jiffies, core 1 none: (50 / 100) / 4 cores of delta = 12.5%
        self.assertAlmostEqual(t["sys"]["cpu"], 100.0 * 50 / 200, places=1)
        self.assertEqual(s.ncpu, 4)

    def test_memory_load_psi_and_counts(self):
        env = Env(self)
        t = env.tick("performance")
        sysd = t["sys"]
        self.assertEqual(sysd["mem"]["used"], (1000000 - 600000) * 1024)
        self.assertEqual(sysd["mem"]["avail"], 600000 * 1024)
        self.assertEqual(sysd["mem"]["cached"], 300000 * 1024)
        self.assertEqual(sysd["mem"]["buffers"], 20000 * 1024)
        self.assertEqual(sysd["mem"]["shmem"], 50000 * 1024)
        self.assertEqual(sysd["mem"]["anon"], 250000 * 1024)
        self.assertEqual(sysd["mem"]["swap_used"], 100000 * 1024)
        self.assertEqual(sysd["load"], [0.5, 0.4, 0.3])
        self.assertEqual(sysd["threads"], 777)
        self.assertEqual(sysd["uptime"], 1234)
        self.assertEqual(sysd["psi"], {"cpu": 1.5, "mem": 2.25, "mem_full": 0.75, "io": 30.0})
        self.assertEqual(sysd["procs"], 3)  # pid 1, the sampler and its parent
        env.m.add(2, "kthreadd", ppid=0, uid=0, flags=0x200000)
        env.m.add(407, "kworker/0:1", ppid=2, uid=0, flags=0x200000)
        self.assertEqual(env.tick("apps")["sys"]["procs"], 5)  # kernel threads count too
        self.assertEqual(env.tick("apps")["sys"]["procs"], 5)  # also when their stat files are cached

    def test_disk_and_network_rates(self):
        env = Env(self)
        env.tick("performance")
        env.m.set_diskstats(2000, 1000, ticks=500)  # sectors over 2 s
        env.m.set_net(4000, 2000, wifi_up=False)
        t = env.tick("performance", advance=2.0)
        disks = {d["id"]: d for d in t["sys"]["disk"]}
        self.assertEqual(list(disks), ["nvme0n1"])  # partitions and dm devices are not listed
        self.assertEqual(disks["nvme0n1"]["read"], 2000 * 512 // 2)
        self.assertEqual(disks["nvme0n1"]["write"], 1000 * 512 // 2)
        self.assertAlmostEqual(disks["nvme0n1"]["busy"], 25.0, places=1)
        nets = {n["id"]: n for n in t["sys"]["net"]}
        self.assertEqual(nets["eth0"]["rx"], 2000)
        self.assertEqual(nets["eth0"]["tx"], 1000)
        self.assertTrue(nets["eth0"]["up"])
        self.assertEqual(nets["eth0"]["speed_mbps"], 1000)
        self.assertFalse(nets["wlan0"]["up"])
        self.assertNotIn("speed_mbps", nets["wlan0"])
        self.assertNotIn("lo", nets)

    def test_filesystems_use_injected_statvfs(self):
        env = Env(self)

        class VFS:
            f_frsize = 4096
            f_blocks = 1000
            f_bfree = 400

        env.cfg.statvfs = lambda mount: VFS()
        t = env.tick("performance")
        mounts = {f["mount"]: f for f in t["sys"]["fs"]}
        self.assertEqual(set(mounts), {"/", "/boot"})  # tmpfs is not a real filesystem
        self.assertEqual(mounts["/"], {"mount": "/", "used": 600 * 4096, "size": 1000 * 4096})

    def test_intel_busy_from_rc6_residency(self):
        env = Env(self)
        env.tick("performance")
        env.m.set_rc6(1000 + 250)  # 250 ms idle in 1 s: 75% busy
        t = env.tick("performance")
        intel = [g for g in t["sys"]["gpu"] if g["id"] == "intel"][0]
        self.assertAlmostEqual(intel["busy"], 75.0, places=1)
        self.assertEqual(intel["freq_mhz"], 600)

    def test_hwmon_is_resolved_by_name(self):
        env = Env(self)
        hw = env.m.sys / "class/hwmon"
        env.m.write(hw / "hwmon7/name", "coretemp\n")
        env.m.write(hw / "hwmon7/temp1_label", "Package id 0\n")
        env.m.write(hw / "hwmon7/temp1_input", "61000\n")
        env.m.write(hw / "hwmon2/name", "asus\n")
        env.m.write(hw / "hwmon2/fan1_input", "2900\n")
        env.m.write(hw / "hwmon2/fan1_label", "cpu_fan\n")
        env.m.write(hw / "hwmon3/name", "acpitz\n")
        env.m.write(hw / "hwmon3/temp1_input", "28000\n")
        env.m.write(env.m.sys / "devices/system/cpu/cpu0/cpufreq/scaling_cur_freq", "1000000\n")
        env.m.write(env.m.sys / "devices/system/cpu/cpu1/cpufreq/scaling_cur_freq", "3000000\n")
        t = env.tick("performance")
        self.assertEqual(t["sys"]["temp_c"], 61)
        self.assertEqual(t["sys"]["freq_mhz"], 2000)
        self.assertEqual(t["sys"]["fans"], [{"label": "CPU fan", "rpm": 2900}])
        self.assertIn({"label": "System", "c": 28}, t["sys"]["temps"])

    def test_expensive_sensors_only_while_performance_is_showing(self):
        env = Env(self)
        hw = env.m.sys / "class/hwmon"
        env.m.write(hw / "hwmon2/name", "asus\n")
        env.m.write(hw / "hwmon2/fan1_input", "2900\n")
        t = env.tick("apps")
        self.assertNotIn("fans", t["sys"])
        env.clock.advance(6)
        t = env.tick("performance")
        self.assertEqual(t["sys"]["fans"][0]["rpm"], 2900)
        env.clock.advance(6)
        t = env.tick("apps")  # cached values are resent between refreshes
        self.assertEqual(t["sys"]["fans"][0]["rpm"], 2900)

    def test_nothing_is_nan_or_null(self):
        env = Env(self)
        env.tick("performance")
        t = env.tick("performance")
        text = json.dumps(t, allow_nan=False)
        self.assertNotIn("null", text)
        self.assertEqual(sm._scrub({"a": float("nan"), "b": [float("inf"), 1]}), {"a": 0, "b": [0, 1]})
        self.assertEqual(sm.num(float("nan")), 0)
        self.assertEqual(sm.num("junk"), 0)


class NvidiaState(unittest.TestCase):
    def test_asleep_means_no_nvml_call(self):
        env = Env(self, nvidia="suspended")
        hello = env.sampler().hello()
        self.assertEqual(hello["gpus"][1]["name"], "NVIDIA GPU")
        for _ in range(3):
            t = env.tick("performance")
        nv = [g for g in t["sys"]["gpu"] if g["id"] == "nvidia0"][0]
        self.assertEqual(nv, {"id": "nvidia0", "state": "asleep"})
        self.assertEqual(FakeNvml.created, 0)
        self.assertEqual(FakeNvml.calls, 0)

    def test_active_queries_nvml(self):
        env = Env(self, nvidia="active")
        env.sampler().hello()
        t = env.tick("performance")
        nv = [g for g in t["sys"]["gpu"] if g["id"] == "nvidia0"][0]
        self.assertEqual(nv["state"], "active")
        self.assertEqual(nv["busy"], 33)
        self.assertEqual(nv["mem_used"], 100)
        self.assertEqual(nv["mem_total"], 1000)
        self.assertEqual(nv["power_w"], 7.5)
        self.assertEqual(FakeNvml.created, 1)  # initialised once
        env.tick("performance")
        self.assertEqual(FakeNvml.created, 1)

    def test_waking_up_later_initialises_nvml_then(self):
        env = Env(self, nvidia="suspended")
        env.tick("performance")
        self.assertEqual(FakeNvml.created, 0)
        env.m.write(env.m.sys / "bus/pci/devices/0000:01:00.0/power/runtime_status", "active\n")
        t = env.tick("performance")
        nv = [g for g in t["sys"]["gpu"] if g["id"] == "nvidia0"][0]
        self.assertEqual(nv["state"], "active")
        self.assertEqual(FakeNvml.created, 1)

    def test_missing_nvml_is_unavailable_and_reported_once(self):
        env = Env(self, nvidia="active")

        def broken():
            raise OSError("no libnvidia-ml")

        env.cfg.nvml_factory = broken
        s = env.sampler()
        errors = []
        s.emit = errors.append
        t = env.tick("performance")
        t = env.tick("performance")
        nv = [g for g in t["sys"]["gpu"] if g["id"] == "nvidia0"][0]
        self.assertEqual(nv["state"], "unavailable")
        self.assertEqual([e["where"] for e in errors], ["nvidia"])  # once a minute


class CpuPercent(unittest.TestCase):
    def test_share_of_the_whole_machine_over_two_ticks(self):
        env = Env(self)
        env.m.add(400, "worker", cgroup=cg_service("worker.service"), utime=1000, stime=0)
        t1 = env.tick("processes", mine=False)
        row = [r for r in t1["procs"] if r["pid"] == 400][0]
        self.assertEqual(row["cpu"], 0)  # a first sample counts as 0
        # 100 jiffies in 2 s on 4 CPUs: 1 s of CPU / (2 s * 4) = 12.5%
        env.m.set_cpu_ticks(400, 1060, 40)
        t2 = env.tick("processes", advance=2.0, mine=False)
        row = [r for r in t2["procs"] if r["pid"] == 400][0]
        self.assertAlmostEqual(row["cpu"], 12.5, places=1)

    def test_clamped_to_the_machine(self):
        env = Env(self)
        env.m.add(401, "hog", cgroup=cg_service("hog.service"), utime=0)
        env.tick("processes")
        env.m.set_cpu_ticks(401, 100000)
        t = env.tick("processes")
        self.assertEqual([r for r in t["procs"] if r["pid"] == 401][0]["cpu"], 100.0)

    def test_pid_reuse_does_not_inherit_the_old_counters(self):
        env = Env(self)
        env.m.add(402, "old", cgroup=cg_service("a.service"), utime=5000, start=111)
        env.tick("processes")
        env.m.add(402, "new", cgroup=cg_service("a.service"), utime=10, start=222)
        t = env.tick("processes")
        self.assertEqual([r for r in t["procs"] if r["pid"] == 402][0]["cpu"], 0)

    def test_memory_is_private_memory_and_disk_is_a_delta(self):
        env = Env(self)
        env.m.add(403, "own", cgroup=cg_service("own.service"), rss=1000, shared=300, io=(1000, 0))
        env.m.add(404, "other", uid=0, cgroup=cg_system("x.service"), rss=500, shared=100)
        env.tick("processes", mine=False)
        env.m.write(env.m.proc / "403/io", "rchar: 1\nwchar: 1\nread_bytes: 5000\nwrite_bytes: 3000\n")
        t = env.tick("processes", mine=False, advance=2.0)
        rows = {r["pid"]: r for r in t["procs"]}
        self.assertEqual(rows[403]["mem"], (1000 - 300) * 4096)
        self.assertEqual(rows[403]["disk"], (4000 + 3000) // 2)
        self.assertEqual(rows[404]["mem"], (500 - 100) * 4096)
        self.assertNotIn("disk", rows[404])  # io is not readable for other users

    def test_processes_page_filters(self):
        env = Env(self)
        env.m.add(405, "mine", cgroup=cg_service("m.service"))
        env.m.add(406, "root", uid=0, cgroup=cg_system("r.service"))
        env.m.add(2, "kthreadd", ppid=0, uid=0, flags=0x200000)
        env.m.add(407, "kworker/0:1", ppid=2, uid=0, flags=0x200000)
        t = env.tick("processes")
        pids = {r["pid"] for r in t["procs"]}
        self.assertIn(405, pids)
        self.assertNotIn(406, pids)  # mine
        t = env.tick("processes", mine=False)
        pids = {r["pid"] for r in t["procs"]}
        self.assertIn(406, pids)
        self.assertNotIn(407, pids)  # kernel threads are off
        self.assertNotIn(2, pids)
        env.clock.advance(1)
        t = env.tick("processes", mine=False, kernel=True)
        pids = {r["pid"] for r in t["procs"]}
        self.assertIn(407, pids)
        self.assertTrue([r for r in t["procs"] if r["pid"] == 407][0]["kernel"])
        self.assertNotIn("groups", t)

    def test_page_selects_what_a_tick_carries(self):
        env = Env(self)
        t = env.tick("apps")
        self.assertIn("groups", t)
        self.assertNotIn("procs", t)
        t = env.tick("processes")
        self.assertIn("procs", t)
        self.assertNotIn("groups", t)
        t = env.tick("performance")
        self.assertNotIn("groups", t)
        self.assertNotIn("procs", t["sys"] and t or {})
        self.assertIn("sys", t)
        self.assertEqual(t["seq"], 2)

    def test_performance_page_does_not_scan_processes(self):
        env = Env(self)
        s = env.sampler()
        env.tick("performance")
        self.assertIsNone(s._proc_scan_time)


class Grouping(unittest.TestCase):
    def setUp(self):
        self.env = Env(self)
        self.m = self.env.m

    def test_agent_subtree_steals_window_owner_descendants(self):
        m = self.m
        foot = "app-Hyprland-foot-aaaa1111.scope"
        m.add(100, "foot", cgroup=cg_app(foot), cmd=["/usr/bin/foot"])
        m.add(101, "bash", ppid=100, cgroup=cg_app(foot))
        m.add(102, "claude", ppid=101, cgroup=cg_app(foot), cwd=str(m.home / "proj/goose-desktop"))
        m.add(103, "python3", ppid=102, cgroup=cg_app(foot), cmd=["python3", "/x/agent_os.py", "mcp"])
        m.add(104, "node", ppid=103, cgroup=cg_app(foot))
        self.env.clients = [{"pid": 100, "cls": "foot", "title": "claude code", "address": "0x1"}]
        t = self.env.tick("apps", expanded=["agent:claude:102", "app:foot"])
        g = groups_of(t)
        self.assertEqual(member_pids(g["agent:claude:102"]), [102, 103, 104])
        self.assertEqual(member_pids(g["app:foot"]), [100, 101])
        self.assertEqual(g["agent:claude:102"]["section"], "agents")
        self.assertEqual(g["agent:claude:102"]["name"], "Claude Code")
        self.assertEqual(g["agent:claude:102"]["subtitle"], "goose-desktop")

    def test_outermost_agent_wins(self):
        m = self.m
        m.add(110, "claude", cgroup=cg_app("a.scope"))
        m.add(111, "kimi", ppid=110, cgroup=cg_app("a.scope"))
        m.add(112, "helper", ppid=111, cgroup=cg_app("a.scope"))
        t = self.env.tick("apps", expanded=["agent:claude:110"])
        g = groups_of(t)
        self.assertNotIn("agent:kimi:111", g)
        self.assertEqual(member_pids(g["agent:claude:110"]), [110, 111, 112])

    def test_claude_found_by_exe_under_versions(self):
        m = self.m
        exe = str(m.home / ".local/share/claude/versions/2.1.289")
        m.add(115, "2.1.289", cgroup=cg_app("a.scope"), exe=exe)
        t = self.env.tick("apps")
        self.assertIn("agent:claude:115", groups_of(t))

    def test_goose_agent_unit_is_one_agent_and_claude_inside_it_is_absorbed(self):
        m = self.m
        unit = "goose-agent.service"
        m.add(120, "python3", cgroup=cg_service(unit), cmd=["/x/.venv/bin/python3", "-B", "service.py"])
        m.add(121, "claude", ppid=120, cgroup=cg_service(unit))
        m.add(122, "python3", ppid=120, cgroup=cg_service(unit), cmd=["python3", "notification_bus.py"])
        t = self.env.tick("apps", expanded=["agent:goose:120"])
        g = groups_of(t)
        self.assertEqual(list(k for k in g if k.startswith("agent:")), ["agent:goose:120"])
        grp = g["agent:goose:120"]
        self.assertEqual(grp["name"], "GoOSe agent")
        self.assertEqual(member_pids(grp), [120, 121, 122])
        self.assertEqual(grp["unit"], unit)
        self.assertTrue(grp["can_restart"])
        by_pid = {x["pid"]: x for x in grp["members"]}
        self.assertEqual(by_pid[120]["label"], "GoOSe full Codex session runtime")  # a service's top script
        self.assertEqual(by_pid[122]["label"], "notification_bus.py")

    def test_other_agent_kinds(self):
        m = self.m
        m.add(125, "codex", cgroup=cg_app("a.scope"))
        m.add(126, "kimi", cgroup=cg_app("b.scope"), cwd=str(m.home))
        g = groups_of(self.env.tick("apps"))
        self.assertEqual(g["agent:codex:125"]["name"], "Codex")
        self.assertEqual(g["agent:kimi:126"]["name"], "Kimi")
        self.assertEqual(g["agent:kimi:126"]["subtitle"], "Home")  # the home dir reads as Home

    def test_window_owner_with_descendants_and_nested_owner(self):
        m = self.m
        scope = "app-Hyprland-zen-bbbb2222.scope"
        m.add(130, "zen", cgroup=cg_app(scope))
        m.add(131, "forkserver", ppid=130, cgroup=cg_app(scope))
        m.add(132, "Web Content", ppid=131, cgroup=cg_app(scope))
        m.add(133, "dialog", ppid=130, cgroup=cg_app(scope))  # another window owner inside
        m.desktop("zen.desktop", "[Desktop Entry]\nName=Zen Browser\nIcon=globe\nExec=/x/zen %u\nStartupWMClass=zen\n")
        m.desktop("dlg.desktop", "[Desktop Entry]\nName=Dialog App\nExec=dlg\nStartupWMClass=dialog\n")
        self.env.clients = [
            {"pid": 130, "cls": "zen", "title": "Chuck", "address": "1"},
            {"pid": 133, "cls": "dialog", "title": "Pick a file", "address": "2"},
        ]
        t = self.env.tick("apps", expanded=["app:zen", "app:dlg"])
        g = groups_of(t)
        self.assertEqual(member_pids(g["app:zen"]), [130, 131, 132])  # stops at the other window owner
        self.assertEqual(member_pids(g["app:dlg"]), [133])
        self.assertEqual(g["app:zen"]["name"], "Zen Browser")
        self.assertEqual(g["app:zen"]["subtitle"], "Chuck")  # one window: its title
        self.assertEqual(g["app:zen"]["windows"], 1)

    def test_unclaimed_ancestor_with_one_identity_joins(self):
        m = self.m
        scope = "app-Hyprland-desktop\\x2dcommands-cccc3333.scope"
        m.add(200, "bash", cgroup=cg_app(scope))
        m.add(201, "steam", ppid=200, cgroup=cg_app(scope))
        m.add(202, "steamwebhelper", ppid=201, cgroup=cg_app(scope))  # the window owner
        m.add(203, "srt-logger", ppid=201, cgroup=cg_app(scope))  # sibling branch
        self.env.clients = [{"pid": 202, "cls": "steam", "title": "Steam", "address": "1"}]
        t = self.env.tick("apps", expanded=["app:steam"])
        g = groups_of(t)
        self.assertEqual(member_pids(g["app:steam"]), [200, 201, 202, 203])
        self.assertNotIn("scope:" + scope, g)
        self.assertIn(200, g["app:steam"] and [200])  # sanity

    def test_ancestor_with_two_identities_stays_in_background(self):
        m = self.m
        scope = "app-Hyprland-launcher-dddd4444.scope"
        m.add(210, "wrapper", cgroup=cg_app(scope))
        m.add(211, "foot", ppid=210, cgroup=cg_app(scope))
        m.add(212, "zen", ppid=210, cgroup=cg_app(scope))
        self.env.clients = [
            {"pid": 211, "cls": "foot", "title": "a", "address": "1"},
            {"pid": 212, "cls": "zen", "title": "b", "address": "2"},
        ]
        g = groups_of(self.env.tick("apps", expanded=["scope:" + scope]))
        self.assertEqual(member_pids(g["scope:" + scope]), [210])
        self.assertEqual(member_pids({"members": [{"pid": 211}]}), [211])
        self.assertIn("app:foot", g)
        self.assertIn("app:zen", g)

    def test_ancestor_does_not_cross_into_another_unit(self):
        m = self.m
        m.add(220, "bash", ppid=1, cgroup=cg_app("other.scope"))
        m.add(221, "foot", ppid=220, cgroup=cg_app("app-Hyprland-foot-eeee5555.scope"))
        self.env.clients = [{"pid": 221, "cls": "foot", "title": "t", "address": "1"}]
        g = groups_of(self.env.tick("apps", expanded=["app:foot"]))
        self.assertEqual(member_pids(g["app:foot"]), [221])

    def test_same_identity_windows_merge(self):
        m = self.m
        m.add(230, "foot", cgroup=cg_app("app-Hyprland-foot-1.scope"))
        m.add(231, "foot", cgroup=cg_app("app-Hyprland-foot-2.scope"))
        self.env.clients = [
            {"pid": 230, "cls": "foot", "title": "one", "address": "1"},
            {"pid": 231, "cls": "foot", "title": "two", "address": "2"},
            {"pid": 231, "cls": "foot", "title": "three", "address": "3"},
        ]
        g = groups_of(self.env.tick("apps", expanded=["app:foot"]))
        self.assertEqual(member_pids(g["app:foot"]), [230, 231])
        self.assertEqual(g["app:foot"]["windows"], 3)
        self.assertEqual(g["app:foot"]["subtitle"], "3 windows")
        self.assertEqual(g["app:foot"]["count"], 2)

    def test_steam_game_takes_its_name_from_the_manifest(self):
        m = self.m
        scope = "app-Hyprland-desktop\\x2dcommands-cccc3333.scope"
        m.add(240, "steam", cgroup=cg_app(scope))
        m.add(241, "reaper", ppid=240, cgroup=cg_app(scope),
              cmd=["reaper", "SteamLaunch", "AppId=230410", "--", "game"])
        m.add(242, "game.exe", ppid=241, cgroup=cg_app(scope))
        m.write(m.home / ".local/share/Steam/steamapps/appmanifest_230410.acf", '"AppState"\n{\n\t"appid"\t\t"230410"\n\t"name"\t\t"Warframe"\n}\n')
        self.env.clients = [
            {"pid": 240, "cls": "steam", "title": "Steam", "address": "1"},
            {"pid": 242, "cls": "steam_app_230410", "title": "Warframe", "address": "2"},
        ]
        g = groups_of(self.env.tick("apps", expanded=["app:steam_app_230410", "app:steam"]))
        self.assertEqual(g["app:steam_app_230410"]["name"], "Warframe")
        self.assertEqual(member_pids(g["app:steam_app_230410"]), [241, 242])
        self.assertEqual(member_pids(g["app:steam"]), [240])
        self.assertEqual(g["app:steam_app_230410"]["windows"], 1)

    def test_service_group_uses_the_unit_description(self):
        m = self.m
        m.add(250, "python3", cgroup=cg_service("goose-notes.service"), cmd=["python3", "/x/app.py", "restore"])
        m.add(251, "hypridle", cgroup=cg_service("hypridle.service"))
        m.add(252, "child", ppid=251, cgroup=cg_service("hypridle.service"))
        g = groups_of(self.env.tick("apps", expanded=["svc:hypridle.service"]))
        self.assertEqual(g["svc:goose-notes.service"]["name"], "GoOSe Notes")
        self.assertEqual(g["svc:goose-notes.service"]["subtitle"], "goose-notes")  # '.service' is noise
        self.assertEqual(g["svc:goose-notes.service"]["section"], "background")
        self.assertTrue(g["svc:goose-notes.service"]["can_restart"])
        self.assertTrue(g["svc:goose-notes.service"]["can_end"])
        self.assertEqual(member_pids(g["svc:hypridle.service"]), [251, 252])
        self.assertEqual(g["svc:hypridle.service"]["unit"], "hypridle.service")

    def test_scope_without_windows_is_named_by_its_top_process(self):
        m = self.m
        scope = "app-Hyprland-desktop\\x2dcommands-ffff6666.scope"
        m.add(260, "quickshell", cgroup=cg_app(scope),
              cmd=["/usr/bin/quickshell", "-p", "/h/.config/xhr1s-backgrounds/qml/shell.qml"])
        m.add(261, "python3", ppid=260, cgroup=cg_app(scope))
        m.add(262, "mako", cgroup=cg_app("app-Hyprland-mako-aaaa.scope"))
        g = groups_of(self.env.tick("apps"))
        self.assertEqual(g["scope:" + scope]["name"], "Wallpaper")  # never "desktop-commands"
        self.assertEqual(g["scope:app-Hyprland-mako-aaaa.scope"]["name"], "mako")
        self.assertTrue(g["scope:" + scope]["protected"])
        self.assertFalse(g["scope:" + scope]["can_end"])

    def test_session_slice_and_login_units_are_protected(self):
        m = self.m
        m.add(270, "pipewire", cgroup=cg_session("pipewire.service"))
        m.add(271, "Hyprland", cgroup=cg_session("wayland-wm@hyprland.desktop.service"))
        m.add(272, "dbus-broker", cgroup=cg_session("dbus-broker.service"))
        m.add(273, "systemd", cgroup=USER_CG + "init.scope")
        m.add(274, "gnome-keyring-d", cgroup=cg_service("gnome-keyring-daemon.service"),
              cmd=["/usr/bin/gnome-keyring-daemon", "--foreground"])
        # the login session's scope and uwsm's session binders (F01): a TERM to
        # either one ends the whole graphical session
        m.add(1841, "sh", ppid=1741, cgroup="0::/user.slice/user-1000.slice/session-3.scope",
              cmd=["/usr/bin/sh", "/usr/lib/uwsm/signal-handler.sh", "wayland-session-envelope@hyprland.desktop.target"])
        m.add(1864, "waitpid", cgroup=USER_CG + "background.slice/wayland-session-bindpid@1841.service")
        m.add(1865, "systemctl", ppid=1864, cgroup=USER_CG + "background.slice/wayland-session-bindpid@1841.service",
              cmd=["systemctl", "--user", "start", "--wait", "wayland-session-envelope@hyprland.desktop.target"])
        m.add(1866, "uwsm-app", cgroup=USER_CG + "app.slice/wayland-wm-app-daemon.service")
        m.add(1867, "sleep", cgroup=USER_CG + "app.slice/wayland-session-waitenv.service")
        m.add(1868, "dbus-update-act", cgroup=USER_CG + "app.slice/graphical-session-pre.target.service")
        g = groups_of(self.env.tick("apps"))
        for key in ("svc:pipewire.service", "svc:wayland-wm@hyprland.desktop.service", "svc:dbus-broker.service",
                    "scope:init.scope", "svc:gnome-keyring-daemon.service", "scope:session-3.scope",
                    "svc:wayland-session-bindpid@1841.service", "svc:wayland-wm-app-daemon.service",
                    "svc:wayland-session-waitenv.service", "svc:graphical-session-pre.target.service"):
            self.assertTrue(g[key]["protected"], key)
            self.assertFalse(g[key]["can_end"], key)
            self.assertFalse(g[key]["can_restart"], key)
        # another user's login-scope process is theirs, not this session's
        m.add(1900, "greetd", uid=0, cgroup="0::/user.slice/user-120.slice/session-c1.scope")
        self.assertFalse(groups_of(self.env.tick("apps"))["sys:other"]["protected"])
        # the processes page agrees, row by row
        rows = {r["pid"]: r for r in self.env.tick("processes")["procs"]}
        for pid in (1841, 1864, 1865, 1866, 1867):
            self.assertTrue(rows[pid]["protected"], pid)
        # and no signal reaches any of them, by pid or by group
        s = self.env.sampler()
        for pid in (1841, 1864, 1865):
            start = self.m.pids[pid]["start"]
            for sig in ("TERM", "KILL", "STOP"):
                (res,) = s.handle({"op": "signal", "id": "x", "targets": [{"pid": pid, "start": start}], "sig": sig})
                self.assertEqual((res["ok"], res["error"]), (False, "protected"), (pid, sig))
        for key in ("scope:session-3.scope", "svc:wayland-session-bindpid@1841.service"):
            for sig in ("TERM", "KILL", "STOP"):
                (res,) = s.handle({"op": "group_signal", "id": "x", "key": key, "sig": sig})
                self.assertEqual((res["ok"], res["error"]), (False, "protected"), (key, sig))
        self.assertEqual(self.env.kills, [])

    def test_our_own_processes_in_system_units_are_protected(self):
        # TM-10: the eBPF network helper runs as this user inside a unit of the SYSTEM manager.
        # End task, Force quit and Pause must not be offered for it, and no signal may reach it.
        m = self.m
        m.add(260, "python3", cgroup=cg_system("goose-netacct.service"),
              cmd=["/usr/bin/python3", "/usr/lib/goose-netacct/netacct.py"])
        m.add(261, "sshd", uid=0, cgroup=cg_system("sshd.service"))
        m.add(262, "mine", cgroup="0::/")  # no unit at all: not a system unit, nothing to protect
        t = self.env.tick("apps")
        g = groups_of(t)
        helper = g["svc:goose-netacct.service"]
        self.assertTrue(helper["protected"])
        self.assertFalse(helper["can_end"])
        self.assertFalse(helper["can_restart"])
        rows = {r["pid"]: r for r in self.env.tick("processes")["procs"]}
        self.assertTrue(rows[260]["protected"])
        self.assertFalse(rows[262]["protected"])
        s = self.env.sampler()
        start = self.m.pids[260]["start"]
        for sig in ("TERM", "KILL", "STOP"):
            (res,) = s.handle({"op": "signal", "id": "x", "targets": [{"pid": 260, "start": start}], "sig": sig})
            self.assertEqual((res["ok"], res["error"]), (False, "protected"), sig)
            (res,) = s.handle({"op": "group_signal", "id": "y", "key": "svc:goose-netacct.service", "sig": sig})
            self.assertEqual((res["ok"], res["error"]), (False, "protected"), sig)
        self.assertEqual(self.env.kills, [])

    def test_system_processes_group_by_system_unit(self):
        m = self.m
        m.add(280, "sshd", uid=0, cgroup=cg_system("sshd.service"))
        m.add(281, "sshd-session", uid=0, ppid=280, cgroup=cg_system("sshd.service"))
        m.add(282, "weird", uid=0, cgroup="0::/")
        m.add(283, "other-user", uid=1500, cgroup=cg_system("sshd.service"))
        g = groups_of(self.env.tick("apps"))
        self.assertEqual(g["sys:sshd.service"]["name"], "OpenSSH Daemon")
        self.assertEqual(g["sys:sshd.service"]["count"], 3)
        self.assertEqual(g["sys:other"]["name"], "Other system processes")
        for key in ("sys:sshd.service", "sys:other"):
            self.assertEqual(g[key]["section"], "system")
            self.assertFalse(g[key]["can_end"])
            self.assertFalse(g[key]["can_restart"])
            self.assertNotIn("disk", g[key])

    def test_kernel_threads_are_excluded_unless_asked_for(self):
        m = self.m
        m.add(2, "kthreadd", ppid=0, uid=0, flags=0x200000)
        m.add(290, "kworker/0:1", ppid=2, uid=0, flags=0x200000)
        t = self.env.tick("apps")
        self.assertNotIn("sys:kernel", groups_of(t))
        total = sum(g["count"] for g in t["groups"])
        t = self.env.tick("apps", kernel=True, expanded=["sys:kernel"])
        g = groups_of(t)
        self.assertEqual(g["sys:kernel"]["name"], "Kernel threads")
        self.assertEqual(g["sys:kernel"]["section"], "system")
        self.assertEqual(member_pids(g["sys:kernel"]), [2, 290])
        self.assertEqual(sum(x["count"] for x in t["groups"]), total + 2)

    def test_every_process_belongs_to_exactly_one_group(self):
        m = self.m
        m.add(300, "foot", cgroup=cg_app("app-Hyprland-foot-1.scope"))
        m.add(301, "claude", ppid=300, cgroup=cg_app("app-Hyprland-foot-1.scope"))
        m.add(302, "bash", cgroup=cg_service("x.service"))
        m.add(303, "daemon", uid=0, cgroup=cg_system("d.service"))
        self.env.clients = [{"pid": 300, "cls": "foot", "title": "x", "address": "1"}]
        t = self.env.tick("apps", expanded=[g_key for g_key in ("agent:claude:301", "app:foot", "svc:x.service", "sys:d.service")])
        seen = []
        for g in t["groups"]:
            seen.extend(g.get("members", []) and [x["pid"] for x in g["members"]])
        self.assertEqual(len(seen), len(set(seen)))
        for pid in (300, 301, 302, 303):
            self.assertEqual(seen.count(pid), 1)

    def test_group_totals_are_sums_even_when_collapsed(self):
        m = self.m
        m.add(310, "a", cgroup=cg_service("s.service"), utime=0, rss=1000, shared=0, io=(0, 0))
        m.add(311, "b", ppid=310, cgroup=cg_service("s.service"), utime=0, rss=2000, shared=0, io=(0, 0))
        self.env.tick("apps")
        m.set_cpu_ticks(310, 100)
        m.set_cpu_ticks(311, 100)
        m.write(m.proc / "310/io", "read_bytes: 1000\nwrite_bytes: 0\n")
        m.write(m.proc / "311/io", "read_bytes: 3000\nwrite_bytes: 0\n")
        t = self.env.tick("apps", advance=1.0)
        g = groups_of(t)["svc:s.service"]
        self.assertNotIn("members", g)
        self.assertEqual(g["count"], 2)
        self.assertEqual(g["mem"], 3000 * 4096)
        self.assertEqual(g["disk"], 4000)
        self.assertAlmostEqual(g["cpu"], 50.0, places=1)  # 2 x 100 jiffies / (1 s * 4 CPUs)

    def test_members_only_for_expanded_keys_and_sorted_by_cpu(self):
        m = self.m
        m.add(320, "a", cgroup=cg_service("t.service"), utime=0)
        m.add(321, "b", ppid=320, cgroup=cg_service("t.service"), utime=0)
        self.env.tick("apps")
        m.set_cpu_ticks(321, 80)
        t = self.env.tick("apps", expanded=["svc:t.service"])
        g = groups_of(t)["svc:t.service"]
        self.assertEqual([x["pid"] for x in g["members"]], [321, 320])

    def test_own_group_cannot_be_ended(self):
        g = groups_of(self.env.tick("apps"))
        own = [x for x in g.values() if x["key"].startswith("scope:app-Hyprland-quickshell")][0]
        self.assertFalse(own["can_end"])

    def test_paused_status_when_a_member_is_stopped(self):
        m = self.m
        m.add(330, "foot", cgroup=cg_app("app-Hyprland-foot-1.scope"))
        m.add(331, "bash", ppid=330, cgroup=cg_app("app-Hyprland-foot-1.scope"), state="T")
        self.env.clients = [{"pid": 330, "cls": "foot", "title": "x", "address": "1"}]
        g = groups_of(self.env.tick("apps"))
        self.assertEqual(g["app:foot"]["status"], {"kind": "paused", "text": "Paused"})

    def test_row_fields_labels_and_untrusted_text(self):
        m = self.m
        m.add(340, "chromium", cgroup=cg_service("c.service"),
              cmd=["/usr/lib/chromium/chromium", "--type=renderer", "--x"])
        m.add(341, "python3", cgroup=cg_service("c.service"), cmd=["/usr/bin/python3", "-I", "-B", "/a/b/tool.py"])
        m.add(342, "evil", cgroup=cg_service("e.service"), cmd=["/bin/evil", "a\x1b[31mred‮b", "tail"])
        m.add(343, "quickshell", cgroup=cg_service("q.service"),
              cmd=["/usr/bin/quickshell", "--path", "/h/.local/lib/goose-settings/main.qml"])
        m.add(344, "quickshell", cgroup=cg_service("q2.service"), cmd=["/usr/bin/quickshell", "--no-duplicate"])
        t = self.env.tick("processes")
        rows = {r["pid"]: r for r in t["procs"]}
        self.assertEqual(rows[340]["label"], "Chromium renderer")
        self.assertEqual(rows[341]["label"], "tool.py")
        self.assertEqual(rows[343]["label"], "GoOSe Settings")
        self.assertEqual(rows[344]["label"], "Desktop shell")
        self.assertTrue(rows[344]["protected"])
        self.assertFalse(rows[343]["protected"])
        cmd = rows[342]["cmd"]
        for ch in ("\x1b", "‮", "\0"):
            self.assertNotIn(ch, cmd)
        self.assertIn("red", cmd)
        for key in ("pid", "start", "ppid", "uid", "user", "name", "cmd", "state", "cpu", "mem", "threads", "unit",
                    "kernel", "protected", "icon", "label"):
            self.assertIn(key, rows[340])
        self.assertLessEqual(len(rows[340]["cmd"]), 400)

    def test_quickshell_labels_by_config(self):
        home = "/home/x"
        cases = [
            (["quickshell"], ("Desktop shell", True)),
            (["quickshell", "--no-duplicate"], ("Desktop shell", True)),
            (["quickshell", "-p", "/h/.config/xhr1s-backgrounds/qml/shell.qml"], ("Wallpaper", True)),
            (["quickshell", "--no-duplicate", "--path", "/h/.local/lib/goose-launcher/resident.qml"], ("App launcher", True)),
            (["quickshell", "--path", "/h/.local/lib/goose-launcher/other.qml"], ("App launcher", False)),
            (["quickshell", "--no-duplicate", "--path", "/h/.local/lib/goose-notify/notify.qml"], ("Notifications", True)),
            (["quickshell", "--path", "/h/.local/lib/goose-settings/main.qml"], ("GoOSe Settings", False)),
            (["quickshell", "--path", "/h/.local/lib/goose-taskmanager/main.qml"], ("Task Manager", False)),
            (["quickshell", "--no-duplicate", "--path", "/h/.local/lib/goose-camera-bubble/shell.qml"], ("Camera bubble", False)),
            (["quickshell", "--path", "/h/.local/lib/goose-present-overlay/shell.qml"], ("Presenting overlay", False)),
            (["quickshell", "--path", "/h/.local/lib/ember-calendar/main.qml"], ("ember-calendar", False)),
            (["quickshell", "--path=/h/.local/lib/goose-notes/shell.qml"], ("goose-notes", False)),
        ]
        for argv, want in cases:
            self.assertEqual(sm.quickshell_kind(argv, home), want, argv)

    def test_cgroup_parsing(self):
        p = sm.parse_cgroup
        self.assertEqual(p(cg_app("app-Hyprland-foot-2dbc12ec.scope") + "\n", 1000),
                         ("user", "app-Hyprland-foot-2dbc12ec.scope", False))
        self.assertEqual(p(cg_service("goose-notes.service"), 1000), ("user", "goose-notes.service", False))
        self.assertEqual(p(cg_session("pipewire.service"), 1000), ("user", "pipewire.service", True))
        self.assertEqual(p(USER_CG + "init.scope", 1000), ("user", "init.scope", False))
        self.assertEqual(p("0::/system.slice/sshd.service", 1000), ("system", "sshd.service", False))
        self.assertEqual(p("0::/user.slice/user-1000.slice/session-3.scope", 1000), ("login", "session-3.scope", False))
        self.assertEqual(p("0::/", 1000), ("system", "", False))
        self.assertEqual(p("0::/user.slice/user-120.slice/user@120.service/app.slice/x.service", 1000), ("login", "", False))
        self.assertEqual(sm.scope_display("app-Hyprland-desktop\\x2dcommands-13863e01.scope"), "Desktop commands")


class ClaudeSessions(unittest.TestCase):
    def setUp(self):
        self.env = Env(self)
        self.m = self.env.m
        self.m.add(500, "claude", cgroup=cg_app("app-Hyprland-foot-1.scope"), start=913016,
                   cwd=str(self.m.home / "work/goose-desktop"))

    def session(self, **kw):
        data = {"pid": 500, "cwd": "/x", "startedAt": 1700000000000 + 5000, "procStart": "913016", "kind": "interactive",
                "entrypoint": "cli", "name": "xhr1s-b5", "status": "busy", "version": "2.1", "messagingSocketPath": "/s",
                "sessionId": "SECRET-ID"}
        data.update(kw)
        d = self.m.home / ".claude/sessions"
        d.mkdir(parents=True, exist_ok=True)
        (d / "500.json").write_text(json.dumps(data))

    def group(self):
        self.env.s = None
        t = self.env.tick("apps")
        return groups_of(t)["agent:claude:500"]

    def test_name_and_working_status(self):
        self.session()
        g = self.group()
        self.assertEqual(g["subtitle"], "goose-desktop · xhr1s-b5")
        self.assertEqual(g["status"], {"kind": "working", "text": "Working"})

    def test_status_mapping(self):
        for fields, want in (
            ({"status": "waiting"}, ("waiting", "Needs you")),
            ({"status": "idle", "waitingFor": "input needed"}, ("waiting", "Needs you")),
            ({"status": "waiting", "waitingFor": "dialog open"}, ("waiting", "Needs you")),
            ({"status": "busy", "waitingFor": "dialog open"}, ("working", "Working")),  # busy is checked first
            ({"status": "idle"}, ("idle", "Idle")),
        ):
            self.session(**fields)
            g = self.group()
            self.assertEqual((g["status"]["kind"], g["status"]["text"]), want, fields)
        self.session(status="mystery")
        self.assertNotIn("status", self.group())

    def test_procstart_must_match(self):
        self.session(procStart="111")
        g = self.group()
        self.assertEqual(g["subtitle"], "goose-desktop")  # not mapped
        self.assertNotIn("status", g)

    def test_pid_mismatch_in_file_is_rejected(self):
        self.session(pid=501)
        self.assertNotIn("status", self.group())

    def test_started_at_fallback_within_120_seconds(self):
        # process start = btime + 913016 / 100 s
        started = (1700000000 + 913016 / 100.0) * 1000
        self.session(procStart=None, startedAt=started + 60000)
        self.assertEqual(self.group()["status"]["kind"], "working")
        self.session(procStart=None, startedAt=started + 300000)
        self.assertNotIn("status", self.group())

    def test_paused_overrides_idle_but_not_working(self):
        self.m.add(501, "child", ppid=500, cgroup=cg_app("app-Hyprland-foot-1.scope"), state="T")
        self.session(status="idle")
        self.assertEqual(self.group()["status"]["kind"], "paused")
        self.session(status="busy")
        self.assertEqual(self.group()["status"]["kind"], "working")

    def test_only_metadata_fields_are_read(self):
        self.session()
        s = self.env.sampler()
        s.tick()
        cached = s._claude_cache[(500, 913016)][1]
        self.assertNotIn("sessionId", cached)
        self.assertNotIn("messagingSocketPath", cached)
        self.assertEqual(sorted(cached), sorted(["pid", "cwd", "name", "status", "waitingFor", "procStart", "startedAt", "kind", "entrypoint"]))

    def test_broken_file_is_ignored(self):
        d = self.m.home / ".claude/sessions"
        d.mkdir(parents=True, exist_ok=True)
        (d / "500.json").write_text("{not json")
        g = self.group()
        self.assertNotIn("status", g)


class Actions(unittest.TestCase):
    def setUp(self):
        self.env = Env(self)
        self.m = self.env.m
        m = self.m
        m.add(600, "foot", cgroup=cg_app("app-Hyprland-foot-1.scope"), start=777)
        m.add(601, "bash", ppid=600, cgroup=cg_app("app-Hyprland-foot-1.scope"), start=778)
        m.add(602, "hog", cgroup=cg_service("hog.service"), start=779)
        m.add(603, "rootproc", uid=0, cgroup=cg_system("sshd.service"), start=780)
        m.add(604, "pipewire", cgroup=cg_session("pipewire.service"), start=781)
        m.add(605, "Hyprland", cgroup=cg_session("wayland-wm@hyprland.desktop.service"), start=782)
        m.add(606, "kthr", ppid=2, uid=0, flags=0x200000, start=783)
        m.add(607, "quickshell", cgroup=cg_app("app-Hyprland-quickshell-1.scope"), start=784,
              cmd=["/usr/bin/quickshell"])
        m.add(608, "quickshell", cgroup=cg_app("app-Hyprland-quickshell-2.scope"), start=785,
              cmd=["/usr/bin/quickshell", "-p", "/h/.config/xhr1s-backgrounds/qml/shell.qml"])
        m.add(609, "quickshell", cgroup=cg_app("app-Hyprland-quickshell-3.scope"), start=786,
              cmd=["/usr/bin/quickshell", "--path", "/h/.local/lib/goose-launcher/resident.qml"])
        m.add(610, "gnome-keyring-d", cgroup=cg_service("gnome-keyring-daemon.service"), start=787,
              cmd=["/usr/bin/gnome-keyring-daemon"])
        m.add(611, "systemd", cgroup=USER_CG + "init.scope", start=788)
        m.add(612, "quickshell", cgroup=cg_app("app-Hyprland-quickshell-4.scope"), start=789,
              cmd=["/usr/bin/quickshell", "--path", "/h/.local/lib/goose-settings/main.qml"])
        self.env.clients = [{"pid": 600, "cls": "foot", "title": "t", "address": "1"}]
        self.env.tick("apps")

    def signal(self, pid, start, sig="TERM", rid="r1"):
        return self.env.sampler().handle({"op": "signal", "id": rid, "targets": [{"pid": pid, "start": start}], "sig": sig})

    def test_ordinary_own_process_is_signalled(self):
        (res,) = self.signal(602, 779, "TERM")
        self.assertEqual(self.env.kills, [(602, signal.SIGTERM)])
        self.assertEqual(res["t"], "result")
        self.assertEqual(res["id"], "r1")
        self.assertTrue(res["ok"])
        self.assertEqual(res["alive"], [602])  # it did not die in the fake machine

    def test_alive_is_empty_once_the_process_is_gone(self):
        def kill(pid, sig):
            self.env.kills.append((pid, sig))
            self.m.remove(pid)

        self.env.cfg.kill_fn = kill
        (res,) = self.signal(602, 779, "KILL")
        self.assertTrue(res["ok"])
        self.assertEqual(res["alive"], [])
        self.assertEqual(self.env.kills, [(602, signal.SIGKILL)])

    def test_all_four_allowed_signals(self):
        for name, sig in (("TERM", signal.SIGTERM), ("KILL", signal.SIGKILL), ("STOP", signal.SIGSTOP), ("CONT", signal.SIGCONT)):
            self.env.kills.clear()
            (res,) = self.signal(602, 779, name)
            self.assertTrue(res["ok"], name)
            self.assertEqual(self.env.kills, [(602, sig)])

    def test_signal_allowlist(self):
        for name in ("HUP", "USR1", "INT", "SEGV", "", "9", "term "):
            (res,) = self.signal(602, 779, name)
            self.assertFalse(res["ok"], name)
        self.assertEqual(self.env.kills, [])
        (res,) = self.signal(602, 779, "kill")  # case does not matter
        self.assertTrue(res["ok"])

    def test_start_mismatch_means_gone(self):
        (res,) = self.signal(602, 12345, "KILL")
        self.assertEqual((res["ok"], res["error"]), (False, "gone"))
        (res,) = self.signal(99999, 1, "KILL")
        self.assertEqual(res["error"], "gone")
        self.assertEqual(self.env.kills, [])

    def test_other_users_processes_are_refused(self):
        (res,) = self.signal(603, 780, "TERM")
        self.assertEqual((res["ok"], res["error"]), (False, "not_yours"))
        self.assertEqual(self.env.kills, [])

    def test_never_targets(self):
        for pid, start in ((1, 10001), (SELF_PID, 10000 + SELF_PID), (PARENT_PID, 10000 + PARENT_PID), (606, 783)):
            (res,) = self.signal(pid, start, "KILL")
            self.assertEqual((res["ok"], res["error"]), (False, "protected"), pid)
            (res,) = self.signal(pid, start, "CONT")
            self.assertFalse(res["ok"], pid)
        self.assertEqual(self.env.kills, [])

    def test_protected_processes_refuse_term_kill_and_stop(self):
        for pid, start in ((604, 781), (605, 782), (607, 784), (608, 785), (609, 786), (610, 787), (611, 788)):
            for sig in ("TERM", "KILL", "STOP"):
                (res,) = self.signal(pid, start, sig)
                self.assertEqual((res["ok"], res["error"]), (False, "protected"), (pid, sig))
        self.assertEqual(self.env.kills, [])

    def test_continue_is_allowed_on_protected_processes_but_not_never_ones(self):
        (res,) = self.signal(604, 781, "CONT")
        self.assertTrue(res["ok"])
        self.assertEqual(self.env.kills, [(604, signal.SIGCONT)])

    def test_settings_quickshell_is_not_protected(self):
        (res,) = self.signal(612, 789, "TERM")
        self.assertTrue(res["ok"])

    def test_one_bad_target_refuses_the_whole_request(self):
        res = self.env.sampler().handle({"op": "signal", "id": "x", "sig": "KILL",
                                         "targets": [{"pid": 602, "start": 779}, {"pid": 604, "start": 781}]})[0]
        self.assertFalse(res["ok"])
        self.assertEqual(self.env.kills, [])

    def test_malformed_signal_commands(self):
        s = self.env.sampler()
        (ok,) = s.handle({"op": "signal", "id": "f", "sig": "TERM", "targets": [{"pid": 602.0, "start": 779.0}]})
        self.assertTrue(ok["ok"])  # integral floats are fine
        self.env.kills.clear()
        for cmd in ({"op": "signal", "id": "a", "sig": "TERM"},
                    {"op": "signal", "id": "a", "sig": "TERM", "targets": []},
                    {"op": "signal", "id": "a", "sig": "TERM", "targets": [{"pid": "602", "start": 779}]},
                    {"op": "signal", "id": "a", "sig": "TERM", "targets": [{"pid": -1, "start": 1}]}):
            (res,) = s.handle(cmd)
            self.assertFalse(res["ok"])
        self.assertEqual(self.env.kills, [])

    def test_group_term_goes_to_roots_only_kill_to_everyone(self):
        s = self.env.sampler()
        (res,) = s.handle({"op": "group_signal", "id": "g1", "key": "app:foot", "sig": "TERM"})
        self.assertTrue(res["ok"])
        self.assertEqual(sorted(p for p, _s in self.env.kills), [600])
        self.env.kills.clear()
        (res,) = s.handle({"op": "group_signal", "id": "g2", "key": "app:foot", "sig": "KILL"})
        self.assertTrue(res["ok"])
        self.assertEqual(sorted(p for p, _s in self.env.kills), [600, 601])
        self.assertEqual({s_ for _p, s_ in self.env.kills}, {signal.SIGKILL})
        self.env.kills.clear()
        s.handle({"op": "group_signal", "id": "g3", "key": "app:foot", "sig": "STOP"})
        self.assertEqual(sorted(p for p, _s in self.env.kills), [600, 601])
        self.env.kills.clear()
        s.handle({"op": "group_signal", "id": "g4", "key": "app:foot", "sig": "CONT"})
        self.assertEqual(sorted(p for p, _s in self.env.kills), [600, 601])

    def test_group_signal_resolves_against_the_current_grouping(self):
        (res,) = self.env.sampler().handle({"op": "group_signal", "id": "g", "key": "app:nonexistent", "sig": "TERM"})
        self.assertEqual((res["ok"], res["error"]), (False, "gone"))

    def test_protected_and_own_and_system_groups_are_refused(self):
        s = self.env.sampler()
        keys = [g.key for g in s._groups_by_key.values()]
        for key in ("svc:pipewire.service", "svc:wayland-wm@hyprland.desktop.service", "scope:init.scope",
                    "scope:app-Hyprland-quickshell-1.scope", "scope:app-Hyprland-quickshell-2.scope",
                    "scope:app-Hyprland-quickshell-3.scope", "svc:gnome-keyring-daemon.service"):
            self.assertIn(key, keys)
            for sig in ("TERM", "KILL", "STOP"):
                (res,) = s.handle({"op": "group_signal", "id": "g", "key": key, "sig": sig})
                self.assertEqual((res["ok"], res["error"]), (False, "protected"), (key, sig))
        # the group holding the sampler and its parent (the Task Manager itself)
        own = [g.key for g in s._groups_by_key.values() if g.own][0]
        (res,) = s.handle({"op": "group_signal", "id": "g", "key": own, "sig": "KILL"})
        self.assertEqual((res["ok"], res["error"]), (False, "protected"))
        (res,) = s.handle({"op": "group_signal", "id": "g", "key": "sys:sshd.service", "sig": "KILL"})
        self.assertFalse(res["ok"])
        self.assertEqual(self.env.kills, [])

    def test_pid_reuse_between_scan_and_signal_is_caught(self):
        s = self.env.sampler()
        self.m.add(601, "different", ppid=1, cgroup=cg_service("new.service"), start=99999)  # reused pid
        (res,) = s.handle({"op": "group_signal", "id": "g", "key": "app:foot", "sig": "KILL"})
        self.assertEqual(sorted(p for p, _s in self.env.kills), [600])  # the stale member is skipped
        self.assertTrue(res["ok"])

    def test_kill_errors_are_reported(self):
        def kill(pid, sig):
            raise PermissionError()

        self.env.cfg.kill_fn = kill
        (res,) = self.signal(602, 779, "TERM")
        self.assertEqual((res["ok"], res["error"]), (False, "not_yours"))

        def gone(pid, sig):
            raise ProcessLookupError()

        self.env.cfg.kill_fn = gone
        (res,) = self.signal(602, 779, "TERM")
        self.assertEqual((res["ok"], res["error"]), (False, "gone"))

    def ledger(self):
        rows = []
        self.env.cfg.ledger_fn = lambda path, entry: rows.append((path, entry))
        return rows

    def test_end_task_records_the_ended_by_user_ledger(self):
        rows = self.ledger()
        want_path = str(self.m.home / ".local/state/goose-desktop/ended-by-user.jsonl")
        for sig in ("TERM", "KILL"):
            rows.clear()

            def kill(pid, signum):
                self.env.kills.append((pid, signum))
                self.m.remove(pid)  # gone after the signal: the snapshot was taken before it

            self.env.cfg.kill_fn = kill
            self.m.add(602, "hog", ppid=1, cgroup=cg_service("hog.service"), start=779)
            (res,) = self.signal(602, 779, sig)
            self.assertTrue(res["ok"])
            ((path, entry),) = rows
            self.assertEqual(path, want_path)
            self.assertEqual(entry.pop("ts"), 1700000000.0 + self.env.clock.t)
            self.assertEqual(entry, {"pid": 602, "ppid": 1, "start": 779, "comm": "hog", "unit": "hog.service",
                                     "sig": sig, "via": "taskmanager"})

    def test_stop_and_cont_are_not_recorded(self):
        rows = self.ledger()
        for sig in ("STOP", "CONT"):
            (res,) = self.signal(602, 779, sig)
            self.assertTrue(res["ok"])
        self.assertEqual(rows, [])

    def test_a_ledger_failure_never_changes_the_result(self):
        def boom(path, entry):
            raise OSError("disk full")

        self.env.cfg.ledger_fn = boom
        (res,) = self.signal(602, 779, "KILL")
        self.assertEqual((res["ok"], res["alive"]), (True, [602]))
        self.assertEqual(self.env.kills, [(602, signal.SIGKILL)])
        # a snapshot that cannot be taken costs only the entry
        rows = self.ledger()
        with mock.patch.object(sm.Sampler, "_ledger_snapshot", side_effect=ValueError("x")):
            (res,) = self.signal(602, 779, "TERM")
        self.assertTrue(res["ok"])
        self.assertEqual(rows, [])

    def test_the_ledger_is_private_and_capped(self):
        path = os.path.join(tempfile.mkdtemp(prefix="tm-ledger-"), "state/goose-desktop/ended-by-user.jsonl")
        self.addCleanup(shutil.rmtree, os.path.dirname(os.path.dirname(os.path.dirname(path))), True)
        now = time.time()
        sm.write_ledger(path, {"ts": now, "pid": 1})
        self.assertEqual(os.stat(path).st_mode & 0o777, 0o600)
        self.assertEqual(os.stat(os.path.dirname(path)).st_mode & 0o777, 0o700)
        # old and fresh lines past 128 KiB: the next write keeps the last 7 days, at most 500 lines
        with open(path, "w") as fh:
            for i in range(1000):
                fh.write(json.dumps({"ts": now - 9 * 86400, "pid": i, "pad": "x" * 100}) + "\n")
            for i in range(700):
                fh.write(json.dumps({"ts": now - 60, "pid": 10000 + i, "pad": "x" * 100}) + "\n")
        self.assertGreater(os.path.getsize(path), 128 * 1024)
        sm.write_ledger(path, {"ts": now, "pid": 99999})
        lines = [json.loads(ln) for ln in open(path).read().splitlines()]
        self.assertEqual(len(lines), 501)
        self.assertEqual(lines[0]["pid"], 10200)
        self.assertEqual(lines[-1]["pid"], 99999)
        self.assertEqual(os.stat(path).st_mode & 0o777, 0o600)
        # a symlink at the path is refused
        link = path + ".link"
        os.symlink(path, link)
        with self.assertRaises(OSError):
            sm.write_ledger(link, {"ts": now})

    def test_one_stderr_line_per_action(self):
        import io
        import contextlib

        buf = io.StringIO()
        with contextlib.redirect_stderr(buf):
            self.signal(602, 779, "TERM")
            self.signal(604, 781, "TERM")
        lines = [ln for ln in buf.getvalue().splitlines() if ln.strip()]
        self.assertEqual(len(lines), 2)
        self.assertIn("602", lines[0])
        self.assertIn("refused", lines[1])

    def test_restart_unit_runs_systemctl_for_running_user_services(self):
        s = self.env.sampler()
        (res,) = s.handle({"op": "restart_unit", "id": "u1", "unit": "goose-notes.service"})
        self.assertEqual(res, {"t": "result", "id": "u1", "ok": True, "alive": []})
        self.assertIn(["--user", "restart", "goose-notes.service"], self.env.systemctl_calls)

    def test_restart_unit_failure(self):
        self.env.restart_rc = 1
        (res,) = self.env.sampler().handle({"op": "restart_unit", "id": "u1", "unit": "hypridle.service"})
        self.assertEqual((res["ok"], res["error"]), (False, "failed"))

    def test_restart_unit_refusals(self):
        s = self.env.sampler()
        for unit in ("wayland-wm@hyprland.desktop.service", "dbus-broker.service", "pipewire.service",
                     "pipewire-pulse.service", "wireplumber.service", "dbus.service",
                     "app-Hyprland-foot-aaaa1111.scope",  # scopes
                     "not-running.service",  # not in the unit list
                     "--now.service", "a b.service", "../x.service", "", "foo"):
            (res,) = s.handle({"op": "restart_unit", "id": "u", "unit": unit})
            self.assertFalse(res["ok"], unit)
        self.assertFalse([c for c in self.env.systemctl_calls if "restart" in c])

    def test_restart_unit_refuses_protected_session_units(self):
        self.env.units_user.append({"unit": "pipewire-x.service", "active": "active", "sub": "running", "description": "x"})
        self.m.add(620, "x", cgroup=cg_session("some-session-thing.service"), start=5)
        self.env.units_user.append({"unit": "some-session-thing.service", "active": "active", "sub": "running", "description": "s"})
        self.env.tick("apps")
        (res,) = self.env.sampler().handle({"op": "restart_unit", "id": "u", "unit": "some-session-thing.service"})
        self.assertEqual((res["ok"], res["error"]), (False, "protected"))

    def test_unknown_ops_and_pause_resume(self):
        s = self.env.sampler()
        (err,) = s.handle({"op": "format-disk"})
        self.assertEqual(err["t"], "error")
        self.assertEqual(s.handle({"op": "pause"}), [])
        self.assertTrue(s.paused)
        s.handle({"op": "resume"})
        self.assertFalse(s.paused)
        self.assertEqual(self.env.kills, [])


class DesktopEntries(unittest.TestCase):
    def test_parse_desktop_file(self):
        entry = sm.parse_desktop_file(
            "# comment\n[Desktop Entry]\nName=Zen Browser\nName[de]=Zen\nIcon=globe\nExec=/home/x/.local/bin/zen %u\n"
            "StartupWMClass=zen\nCategories=Network;WebBrowser;\nNoDisplay=true\n\n[Desktop Action new]\nName=New Window\nExec=zen --new\n"
        )
        self.assertEqual(entry["Name"], "Zen Browser")
        self.assertEqual(entry["Icon"], "globe")
        self.assertEqual(entry["StartupWMClass"], "zen")
        self.assertEqual(entry["Categories"], "Network;WebBrowser;")
        self.assertEqual(entry["NoDisplay"], "true")
        self.assertIsNone(sm.parse_desktop_file("[Desktop Entry]\nType=Application\n"))  # no Name

    def test_exec_basename(self):
        self.assertEqual(sm.exec_basename("/usr/bin/foot %u"), "foot")
        self.assertEqual(sm.exec_basename("env FOO=1 /opt/App/App --flag %U"), "app")
        self.assertEqual(sm.exec_basename("uwsm-app -- firefox %u"), "firefox")
        self.assertEqual(sm.exec_basename("\"/opt/My App/run\" %f"), "run")
        self.assertEqual(sm.exec_basename(""), "")

    def test_index_lookup_order_and_precedence(self):
        base = Path(tempfile.mkdtemp(prefix="tm-desktop-"))
        self.addCleanup(shutil.rmtree, str(base), True)
        local, system = base / "local", base / "system"
        local.mkdir()
        system.mkdir()
        (local / "foot.desktop").write_text("[Desktop Entry]\nName=Foot Local\nExec=foot\n")
        (system / "foot.desktop").write_text("[Desktop Entry]\nName=Foot System\nExec=foot\n")
        (system / "chrome-abc-Default.desktop").write_text("[Desktop Entry]\nName=Gemini\nStartupWMClass=crx_abc\nExec=chromium --app-id=abc\n")
        (system / "tool.desktop").write_text("[Desktop Entry]\nName=Tool\nExec=/opt/tool/bin/toolrun %u\nStartupWMClass=ToolWM\n")
        idx = sm.DesktopIndex([str(local), str(system)])
        self.assertEqual(idx.lookup("foot")["Name"], "Foot Local")  # earlier dirs win
        self.assertEqual(idx.lookup("Foot")["Name"], "Foot Local")  # by desktop id, case-insensitive
        self.assertEqual(idx.lookup("chrome-abc-Default")["Name"], "Gemini")  # by id
        self.assertEqual(idx.lookup("crx_abc")["Name"], "Gemini")  # by StartupWMClass
        self.assertEqual(idx.lookup("toolwm")["Name"], "Tool")  # StartupWMClass lowercased
        self.assertEqual(idx.lookup("toolrun")["Name"], "Tool")  # by exec basename
        self.assertIsNone(idx.lookup("nope"))
        self.assertIsNone(idx.lookup(""))

    def test_index_rebuilds_when_a_directory_changes(self):
        base = Path(tempfile.mkdtemp(prefix="tm-desktop-"))
        self.addCleanup(shutil.rmtree, str(base), True)
        clock = FakeClock()
        idx = sm.DesktopIndex([str(base)], clock=clock)
        self.assertIsNone(idx.lookup("late"))
        (base / "late.desktop").write_text("[Desktop Entry]\nName=Late\nExec=late\n")
        os.utime(base, (clock.t + 100, clock.t + 100))
        self.assertFalse(idx.refresh())  # checked less than 30 s ago
        clock.advance(31)
        self.assertTrue(idx.refresh())
        self.assertEqual(idx.lookup("late")["Name"], "Late")
        clock.advance(31)
        self.assertFalse(idx.refresh())  # unchanged

    def test_app_name_and_icon_come_from_the_entry(self):
        env = Env(self)
        env.m.desktop("foot.desktop", "[Desktop Entry]\nName=Foot Terminal\nIcon=foot\nExec=foot\nCategories=System;TerminalEmulator;\n")
        env.m.add(700, "foot", cgroup=cg_app("app-Hyprland-foot-1.scope"))
        env.m.add(701, "mystery", cgroup=cg_app("app-Hyprland-mystery-1.scope"))
        env.clients = [{"pid": 700, "cls": "foot", "title": "t", "address": "1"},
                       {"pid": 701, "cls": "some-unknown_app", "title": "t", "address": "2"}]
        g = groups_of(env.tick("apps"))
        self.assertEqual(g["app:foot"]["name"], "Foot Terminal")
        self.assertEqual(g["app:foot"]["icon"], "terminal")
        self.assertEqual(g["app:some-unknown_app"]["name"], "Some unknown app")


class HyprlandClients(unittest.TestCase):
    def test_parse_clients(self):
        text = json.dumps([
            {"address": "0x1", "mapped": True, "pid": 11, "class": "foot", "initialClass": "foot", "title": "a"},
            {"address": "0x2", "mapped": True, "pid": 12, "class": "Renamed", "initialClass": "", "title": "b"},
            {"address": "0x3", "mapped": False, "pid": 13, "class": "gone", "initialClass": "gone", "title": "c"},
            {"address": "0x4", "mapped": True, "pid": -1, "class": "x", "initialClass": "x", "title": "d"},
            {"address": "0x5", "mapped": True, "pid": 15, "class": "chrome-abc-Default", "initialClass": "chrome-abc-Default", "title": "e"},
            "junk",
        ])
        got = sm.parse_clients(text)
        self.assertEqual([(c["pid"], c["cls"]) for c in got], [(11, "foot"), (12, "Renamed"), (15, "chrome-abc-Default")])
        self.assertEqual(got[0]["title"], "a")
        self.assertIsNone(sm.parse_clients("not json"))
        self.assertIsNone(sm.parse_clients('{"a": 1}'))
        self.assertEqual(sm.parse_clients("[]"), [])

    def test_socket_directory_resolution(self):
        base = Path(tempfile.mkdtemp(prefix="tm-hypr-"))
        self.addCleanup(shutil.rmtree, str(base), True)
        (base / "hypr/sig_one").mkdir(parents=True)
        cfg = sm.Config(run=str(base), env={"HYPRLAND_INSTANCE_SIGNATURE": "sig_one"})
        self.assertEqual(sm.Hypr(cfg).sock_dir(), str(base / "hypr/sig_one"))
        cfg = sm.Config(run=str(base), env={})  # the only directory is used
        self.assertEqual(sm.Hypr(cfg).sock_dir(), str(base / "hypr/sig_one"))
        (base / "hypr/sig_two").mkdir()
        self.assertIsNone(sm.Hypr(cfg).sock_dir())  # ambiguous
        cfg = sm.Config(run=str(base), env={"HYPRLAND_INSTANCE_SIGNATURE": "sig_two"})
        self.assertEqual(sm.Hypr(cfg).sock_dir(), str(base / "hypr/sig_two"))

    def test_fetch_reads_the_socket(self):
        import socket as socketlib

        base = Path(tempfile.mkdtemp(prefix="tm-hs-"))
        self.addCleanup(shutil.rmtree, str(base), True)
        d = base / "hypr/s"
        d.mkdir(parents=True)
        srv = socketlib.socket(socketlib.AF_UNIX)
        srv.bind(str(d / ".socket.sock"))
        srv.listen(1)
        seen = []

        def serve():
            conn, _ = srv.accept()
            seen.append(conn.recv(100))
            conn.sendall(json.dumps([{"pid": 5, "class": "foot", "initialClass": "foot", "title": "x", "mapped": True, "address": "a"}]).encode())
            conn.close()

        th = threading.Thread(target=serve)
        th.start()
        self.addCleanup(srv.close)
        cfg = sm.Config(run=str(base), env={"HYPRLAND_INSTANCE_SIGNATURE": "s"})
        clients = sm.Hypr(cfg).fetch()
        th.join(5)
        self.assertEqual(seen, [b"j/clients"])
        self.assertEqual(clients[0]["pid"], 5)

    def test_open_and_close_events_mark_the_clients_dirty(self):
        import socket as socketlib

        a, b = socketlib.socketpair()
        a.setblocking(False)
        self.addCleanup(a.close)
        self.addCleanup(b.close)
        hypr = sm.Hypr(sm.Config(env={}))
        hypr.events = a
        self.assertFalse(hypr.drain_events())
        b.sendall(b"windowtitle>>0x1\nactivewindow>>foot,x\n")
        self.assertFalse(hypr.drain_events())
        b.sendall(b"openwindow>>0x1,1,foot,x\n")
        self.assertTrue(hypr.drain_events())
        b.sendall(b"closewindow>>0x1\n")
        self.assertTrue(hypr.drain_events())
        b.close()
        self.assertFalse(hypr.drain_events())
        self.assertIsNone(hypr.events)  # Hyprland went away: reconnect later

    def test_clients_refresh_every_two_seconds_or_on_event(self):
        env = Env(self)
        calls = []

        def fetch():
            calls.append(1)
            return []

        env.cfg.clients_fn = fetch
        s = env.sampler()
        env.tick("apps", advance=0.5)
        env.tick("apps", advance=0.5)
        self.assertEqual(len(calls), 1)
        env.tick("apps", advance=1.5)
        self.assertEqual(len(calls), 2)
        s._clients_dirty = True  # an openwindow event arrived
        env.tick("apps", advance=0.5)
        self.assertEqual(len(calls), 3)

    def test_unreadable_hyprland_is_reported_not_fatal(self):
        env = Env(self)
        env.cfg.clients_fn = lambda: None
        s = env.sampler()
        errors = []
        s.emit = errors.append
        t = env.tick("apps")
        env.tick("apps", advance=3)
        self.assertIn("groups", t)
        self.assertEqual([e["where"] for e in errors], ["hyprland"])


class WireProtocol(unittest.TestCase):
    def test_once_is_valid_json_without_nan(self):
        env = Env(self)
        env.m.add(800, "foot", cgroup=cg_app("app-Hyprland-foot-1.scope"))
        env.m.add(801, "claude", ppid=800, cgroup=cg_app("app-Hyprland-foot-1.scope"))
        env.m.add(2, "kthreadd", ppid=0, uid=0, flags=0x200000)
        env.m.add(802, "kworker", ppid=2, uid=0, flags=0x200000)
        env.m.add(803, "daemon", uid=0, cgroup=cg_system("sshd.service"))
        env.clients = [{"pid": 800, "cls": "foot", "title": "t", "address": "1"}]
        s = env.sampler()
        lines = []
        sm.run_once(s, lines.append)
        self.assertEqual(len(lines), 2)
        for line in lines:
            self.assertTrue(line.endswith("\n"))
            self.assertNotIn("NaN", line)
            self.assertNotIn("Infinity", line)
        hello, tick = [json.loads(x) for x in lines]
        self.assertEqual(hello["t"], "hello")
        self.assertEqual(tick["t"], "tick")
        self.assertIn("groups", tick)
        self.assertIn("procs", tick)
        self.assertTrue(all("members" in g for g in tick["groups"]))  # every group expanded
        self.assertNotIn("sys:kernel", [g["key"] for g in tick["groups"]])  # kernel threads off
        self.assertIn(803, [r["pid"] for r in tick["procs"]])  # all users
        self.assertNotIn(802, [r["pid"] for r in tick["procs"]])
        sections = {g["section"] for g in tick["groups"]}
        self.assertEqual(sections, {"agents", "apps", "background", "system"})

    def test_cli_once_against_fake_roots(self):
        # The subprocess cannot take the fake NVML, so the fake GPU is asleep (it
        # never initialises the real one and wakes the dGPU), and PATH is an
        # empty folder: no real systemctl or hyprctl is reachable either.
        env = Env(self, nvidia="suspended")
        env.m.add(810, "worker", cgroup=cg_service("w.service"))
        empty_bin = tempfile.mkdtemp(prefix="tm-sampler-path-")
        self.addCleanup(shutil.rmtree, empty_bin, True)
        clean_env = {k: v for k, v in os.environ.items() if k not in ("XDG_RUNTIME_DIR", "HYPRLAND_INSTANCE_SIGNATURE")}
        clean_env["PATH"] = empty_bin
        res = subprocess.run(
            [sys.executable, "-I", str(SAMPLER), "--once", "--proc", str(env.m.proc), "--sys", str(env.m.sys),
             "--home", str(env.m.home), "--run", str(env.m.run)],
            capture_output=True, text=True, timeout=60, env=clean_env,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        lines = res.stdout.splitlines()
        self.assertEqual(len(lines), 2)
        hello, tick = [json.loads(x, parse_constant=lambda c: self.fail("non-finite " + c)) for x in lines]
        self.assertEqual(hello["t"], "hello")
        self.assertEqual(hello["hostname"], "fakehost")
        self.assertEqual(tick["t"], "tick")
        self.assertIn(810, [r["pid"] for r in tick["procs"]])
        self.assertEqual(tick["total"], len([r for r in tick["procs"]]))  # all users, no kernel threads here
        self.assertEqual([g["state"] for g in tick["sys"]["gpu"] if g["id"].startswith("nvidia")], ["asleep"])

    def run_stream(self, env, commands, wait):
        s = env.sampler()
        r_in, w_in = os.pipe()
        out = []
        env.cfg.clock = time.monotonic  # a real clock: the loop sleeps in select
        env.cfg.sleep = time.sleep
        env.cfg.clients_fn = lambda: []
        th = threading.Thread(target=s.serve, args=(r_in, out.append))
        th.start()
        try:
            for cmd, pause in commands:
                os.write(w_in, (json.dumps(cmd) + "\n").encode())
                time.sleep(pause)
            time.sleep(wait)
        finally:
            os.close(w_in)
            th.join(10)
            os.close(r_in)
        self.assertFalse(th.is_alive(), "EOF on stdin must end the sampler")
        return [json.loads(x) for x in out]

    def test_stream_protocol(self):
        env = Env(self)
        msgs = self.run_stream(env, [
            ({"op": "view", "page": "apps", "expanded": [], "kernel": False, "mine": True, "interval": 250}, 0.9),
            ({"op": "view", "page": "processes", "interval": 250}, 0.7),
            ({"op": "view", "page": "performance", "interval": 250}, 0.7),
            ({"op": "pause"}, 0.3),
        ], 0.6)
        self.assertEqual(msgs[0]["t"], "hello")
        ticks = [m for m in msgs if m["t"] == "tick"]
        self.assertGreaterEqual(len(ticks), 6)
        seqs = [t["seq"] for t in ticks]
        self.assertEqual(seqs, sorted(set(seqs)))
        self.assertIn("groups", ticks[0])
        self.assertTrue(any("procs" in t for t in ticks))
        self.assertTrue(any("groups" not in t and "procs" not in t for t in ticks))
        # the page switch is answered at once (a tick that carries the new page)
        pages = [("groups" in t, "procs" in t) for t in ticks]
        self.assertEqual(pages[0], (True, False))
        self.assertIn((False, True), pages)

    def test_pause_stops_ticks_until_resume(self):
        env = Env(self)
        msgs = self.run_stream(env, [
            ({"op": "view", "page": "performance", "interval": 250}, 0.6),
            ({"op": "pause"}, 0.2),
        ], 0.0)
        n_before = len([m for m in msgs if m["t"] == "tick"])
        env2 = Env(self)
        msgs2 = self.run_stream(env2, [
            ({"op": "view", "page": "performance", "interval": 250}, 0.6),
            ({"op": "pause"}, 0.2),
        ], 1.0)
        n_after = len([m for m in msgs2 if m["t"] == "tick"])
        self.assertLessEqual(n_after, n_before + 1)

    def test_signal_over_the_stream(self):
        env = Env(self)
        env.m.add(820, "hog", cgroup=cg_service("hog.service"), start=4242)
        msgs = self.run_stream(env, [
            ({"op": "view", "page": "processes", "interval": 250}, 0.5),
            ({"op": "signal", "id": "k1", "targets": [{"pid": 820, "start": 4242}], "sig": "TERM"}, 0.4),
            ({"op": "signal", "id": "k2", "targets": [{"pid": 820, "start": 1}], "sig": "TERM"}, 0.4),
        ], 0.0)
        results = {m["id"]: m for m in msgs if m["t"] == "result"}
        self.assertTrue(results["k1"]["ok"])
        self.assertEqual(results["k2"]["error"], "gone")
        self.assertEqual(env.kills, [(820, signal.SIGTERM)])

    def test_malformed_input_is_ignored(self):
        env = Env(self)
        s = env.sampler()
        r_in, w_in = os.pipe()
        out = []
        env.cfg.clock = time.monotonic
        env.cfg.clients_fn = lambda: []
        th = threading.Thread(target=s.serve, args=(r_in, out.append))
        th.start()
        os.write(w_in, b"not json\n{}\n[1,2]\n\n")
        time.sleep(0.8)
        os.close(w_in)
        th.join(10)
        os.close(r_in)
        self.assertFalse(th.is_alive())
        self.assertEqual(json.loads(out[0])["t"], "hello")

    def test_set_view_validates(self):
        env = Env(self)
        s = env.sampler()
        s.set_view({"page": "bogus", "interval": 1})
        self.assertEqual(s.view["page"], "apps")
        self.assertEqual(s.view["interval"], 250)
        s.set_view({"page": "processes", "interval": 10 ** 9, "expanded": ["a", "b"], "kernel": True, "mine": False})
        self.assertEqual((s.view["page"], s.view["interval"], s.view["kernel"], s.view["mine"]), ("processes", 10000, True, False))
        self.assertEqual(s.view["expanded"], {"a", "b"})


class ExecAndFreshChecks(unittest.TestCase):
    """F10: the process cache follows exec, and an action never trusts it."""

    def setUp(self):
        self.env = Env(self)
        self.m = self.env.m

    def test_exec_changes_label_unit_and_protection_on_the_next_scan(self):
        m = self.m
        m.add(700, "uwsm-app", cgroup=cg_app("app-Hyprland-uwsm\\x2dapp-1.scope"), start=4242,
              cmd=["/usr/bin/uwsm-app", "--", "quickshell"])
        row = {r["pid"]: r for r in self.env.tick("processes")["procs"]}[700]
        self.assertEqual((row["label"], row["protected"]), ("uwsm-app", False))
        # same pid, same start time: the exec of the desktop shell itself
        m.add(700, "quickshell", cgroup=cg_app("app-Hyprland-quickshell-1.scope"), start=4242,
              cmd=["/usr/bin/quickshell", "--no-duplicate"])
        row = {r["pid"]: r for r in self.env.tick("processes")["procs"]}[700]
        self.assertEqual((row["label"], row["protected"], row["unit"]), ("Desktop shell", True, "app-Hyprland-quickshell-1.scope"))

    def test_exec_into_an_ordinary_app_loses_the_protection(self):
        m = self.m
        m.add(701, "quickshell", cgroup=cg_app("app-Hyprland-quickshell-1.scope"), start=4243,
              cmd=["/usr/bin/quickshell", "--no-duplicate"])
        row = {r["pid"]: r for r in self.env.tick("processes")["procs"]}[701]
        self.assertTrue(row["protected"])
        m.add(701, "foot", cgroup=cg_app("app-Hyprland-foot-2.scope"), start=4243, cmd=["/usr/bin/foot"])
        row = {r["pid"]: r for r in self.env.tick("processes")["procs"]}[701]
        self.assertEqual((row["label"], row["protected"]), ("foot", False))

    def test_the_action_check_reads_the_process_afresh(self):
        m = self.m
        m.add(702, "uwsm-app", cgroup=cg_app("app-Hyprland-uwsm\\x2dapp-1.scope"), start=4244,
              cmd=["/usr/bin/uwsm-app", "--", "quickshell"])
        self.env.tick("processes")  # the cache now says 'ordinary'
        s = self.env.sampler()
        # an exec that lands between two scans: the cache is stale, /proc is not
        m.add(702, "quickshell", cgroup=cg_app("app-Hyprland-quickshell-1.scope"), start=4244,
              cmd=["/usr/bin/quickshell", "--no-duplicate"])
        for sig in ("KILL", "TERM", "STOP"):
            (res,) = s.handle({"op": "signal", "id": "k", "targets": [{"pid": 702, "start": 4244}], "sig": sig})
            self.assertEqual((res["ok"], res["error"]), (False, "protected"), sig)
        self.assertEqual(self.env.kills, [])

    def test_a_pid_whose_start_changed_is_gone(self):
        m = self.m
        m.add(703, "hog", cgroup=cg_service("hog.service"), start=5000)
        (res,) = self.env.sampler().handle({"op": "signal", "id": "k", "targets": [{"pid": 703, "start": 1}], "sig": "KILL"})
        self.assertEqual((res["ok"], res["error"]), (False, "gone"))
        self.assertEqual(self.env.kills, [])


class GroupSignals(unittest.TestCase):
    """F29 (a foreign member does not block a group) and F30 (stale starts)."""

    def setUp(self):
        self.env = Env(self)
        self.m = self.env.m
        m = self.m
        scope = cg_app("app-Hyprland-foot-1.scope")
        m.add(600, "foot", cgroup=scope, start=777)
        m.add(601, "bash", ppid=600, cgroup=scope, start=778)
        m.add(602, "sudo", ppid=601, uid=0, cgroup=scope, start=779)
        m.add(603, "pacman", ppid=602, uid=0, cgroup=scope, start=780)
        self.env.clients = [{"pid": 600, "cls": "foot", "title": "t", "address": "1"}]
        self.env.tick("apps", expanded=["app:foot"])

    def group_signal(self, sig):
        self.env.kills.clear()
        (res,) = self.env.sampler().handle({"op": "group_signal", "id": "g", "key": "app:foot", "sig": sig})
        return res

    def test_force_quit_skips_members_of_another_user(self):
        for sig in ("KILL", "STOP", "CONT"):
            res = self.group_signal(sig)
            self.assertTrue(res["ok"], sig)
            self.assertEqual(res["skipped"], 2, sig)
            self.assertEqual(sorted(p for p, _s in self.env.kills), [600, 601], sig)

    def test_a_group_of_only_foreign_members_is_not_yours(self):
        m = self.m
        m.add(700, "foot", uid=0, cgroup=cg_app("app-Hyprland-foot-2.scope"), start=9000)
        m.add(701, "bash", uid=0, ppid=700, cgroup=cg_app("app-Hyprland-foot-2.scope"), start=9001)
        self.env.clients = [{"pid": 700, "cls": "other", "title": "t", "address": "2"}]
        self.env.tick("apps", advance=3)  # the client list refreshes every two seconds
        self.env.kills.clear()
        (res,) = self.env.sampler().handle({"op": "group_signal", "id": "g", "key": "app:other", "sig": "KILL"})
        self.assertEqual((res["ok"], res["error"], res["skipped"]), (False, "not_yours", 2))
        self.assertEqual(self.env.kills, [])

    def test_an_explicit_signal_stays_all_or_nothing(self):
        s = self.env.sampler()
        targets = [{"pid": 601, "start": 778}, {"pid": 602, "start": 779}]
        (res,) = s.handle({"op": "signal", "id": "x", "targets": targets, "sig": "KILL"})
        self.assertEqual((res["ok"], res["error"]), (False, "not_yours"))
        self.assertEqual(self.env.kills, [])

    def test_a_reused_pid_is_not_signalled_by_a_stale_group(self):
        m = self.m
        m.remove(600)
        m.add(600, "important-build", cgroup=cg_service("ci-runner.service"), start=99999)  # the root's pid, reused
        self.env.tick("processes")  # the latest scan now holds the newcomer; the grouping still lists the old foot
        res = self.group_signal("KILL")
        self.assertNotIn(600, [p for p, _s in self.env.kills])
        self.assertEqual(sorted(p for p, _s in self.env.kills), [601])
        self.assertTrue(res["ok"])

    def test_term_to_a_reused_root_is_gone(self):
        m = self.m
        m.remove(600)
        m.add(600, "important-build", cgroup=cg_service("ci-runner.service"), start=99999)
        self.env.tick("processes")
        res = self.group_signal("TERM")
        self.assertEqual((res["ok"], res["error"]), (False, "gone"))
        self.assertEqual(self.env.kills, [])


class RobustServe(unittest.TestCase):
    """F24: a bad command or a failing tick must not end the sampler."""

    def stream(self, env, chunks, wait=1.2, patch=None):
        s = env.sampler()
        if patch:
            patch(s)
        r_in, w_in = os.pipe()
        out = []
        env.cfg.clock = time.monotonic
        env.cfg.sleep = time.sleep
        env.cfg.clients_fn = lambda: []
        th = threading.Thread(target=s.serve, args=(r_in, out.append))
        th.start()
        try:
            os.write(w_in, b'{"op":"view","page":"performance","interval":250}\n')
            time.sleep(0.4)
            for chunk, pause in chunks:
                os.write(w_in, chunk)
                time.sleep(pause)
            time.sleep(wait)
        finally:
            os.close(w_in)
            th.join(10)
            os.close(r_in)
        self.assertFalse(th.is_alive())
        return [json.loads(x) for x in out]

    def test_targets_of_the_wrong_type_and_deep_nesting_are_survived(self):
        env = Env(self)
        msgs = self.stream(env, [
            (b'{"op":"signal","id":"a","sig":"TERM","targets":1}\n', 0.2),
            (b'{"op":"signal","id":"b","sig":"TERM","targets":"x"}\n', 0.2),
            (b"[" * 200000 + b"\n", 0.3),
            (b'{"op":"signal","id":"c","sig":"TERM","targets":{"pid":1}}\n', 0.2),
        ])
        results = {m["id"]: m for m in msgs if m["t"] == "result"}
        for rid in ("a", "b", "c"):
            self.assertEqual((results[rid]["ok"], results[rid]["error"]), (False, "bad_target"), rid)
        self.assertEqual(env.kills, [])
        ticks = [m for m in msgs if m["t"] == "tick"]
        self.assertGreaterEqual(len(ticks), 4)  # ticks kept arriving through the bad lines
        self.assertEqual(msgs[-1]["t"], "tick")

    def test_an_exception_in_a_command_is_reported_and_ignored(self):
        env = Env(self)

        def patch(s):
            real = s.handle

            def handle(cmd):
                if isinstance(cmd, dict) and cmd.get("op") == "boom":
                    raise RuntimeError("boom")
                return real(cmd)

            s.handle = handle

        msgs = self.stream(env, [(b'{"op":"boom"}\n', 0.2), (b'{"op":"nothing"}\n', 0.2)], patch=patch)
        errors = [m for m in msgs if m["t"] == "error" and m.get("where") == "sampler"]
        self.assertEqual(len(errors), 1)
        self.assertGreaterEqual(len([m for m in msgs if m["t"] == "tick"]), 3)

    def test_an_exception_in_a_tick_does_not_stop_the_next_one(self):
        env = Env(self)

        def patch(s):
            real = s.tick
            calls = {"n": 0}

            def tick(*a, **kw):
                calls["n"] += 1
                if calls["n"] == 2:
                    raise RuntimeError("tick failed")
                return real(*a, **kw)

            s.tick = tick

        msgs = self.stream(env, [], wait=1.2, patch=patch)
        self.assertTrue(any(m["t"] == "error" and m.get("where") == "sampler" for m in msgs))
        self.assertGreaterEqual(len([m for m in msgs if m["t"] == "tick"]), 3)

    def test_handle_ignores_a_targets_value_that_is_not_a_list(self):
        env = Env(self)
        s = env.sampler()
        for bad in (1, True, "x", {"pid": 1}, 1.5):
            (res,) = s.handle({"op": "signal", "id": "t", "targets": bad, "sig": "TERM"})
            self.assertEqual(res["error"], "bad_target")


class ViewChangeTicks(unittest.TestCase):
    def test_a_tick_without_a_resample_carries_no_sys(self):
        env = Env(self)
        s = env.sampler()
        s.handle({"op": "view", "page": "apps"})
        first = s.tick(resample=False)  # nothing sampled yet: the first tick still needs numbers
        self.assertIn("sys", first)
        env.clock.advance(1)
        again = s.tick(resample=False)
        self.assertNotIn("sys", again)
        self.assertIn("groups", again)
        s.handle({"op": "view", "page": "processes"})
        again = s.tick(resample=False)
        self.assertNotIn("sys", again)
        self.assertIn("procs", again)
        env.clock.advance(1)
        self.assertIn("sys", s.tick(resample=True))

    def test_the_stream_sends_sys_once_per_sample(self):
        env = Env(self)
        helper = WireProtocol("test_stream_protocol")
        msgs = helper.run_stream(env, [
            ({"op": "view", "page": "apps", "interval": 1000}, 0.3),
            ({"op": "view", "page": "apps", "expanded": ["app:foot"]}, 0.3),
            ({"op": "view", "page": "processes"}, 0.3),
            ({"op": "view", "page": "apps", "mine": False}, 0.3),
        ], 0.1)
        ticks = [m for m in msgs if m["t"] == "tick"]
        self.assertGreaterEqual(len(ticks), 4)
        samples = [t for t in ticks if "sys" in t]
        self.assertLess(len(samples), len(ticks))  # the view changes carried none


class AgentsAndHosts(unittest.TestCase):
    """F03 (agent flags, hosting groups) and F14 (group roots)."""

    def setUp(self):
        self.env = Env(self)
        self.m = self.env.m
        m = self.m
        foot = cg_app("app-Hyprland-foot-aaaa1111.scope")
        m.add(100, "foot", cgroup=foot, cmd=["/usr/bin/foot"])
        m.add(101, "bash", ppid=100, cgroup=foot)
        m.add(102, "claude", ppid=101, cgroup=foot, start=913016, cwd=str(m.home / "proj/goose-desktop"))
        m.add(103, "python3", ppid=102, cgroup=foot, cmd=["python3", "/x/agent_os.py", "mcp"])
        m.add(110, "bash", ppid=100, cgroup=foot)
        m.add(111, "kimi", ppid=110, cgroup=foot)
        self.env.clients = [{"pid": 100, "cls": "foot", "title": "t", "address": "1"}]

    def test_processes_rows_flag_agent_roots_only(self):
        rows = {r["pid"]: r for r in self.env.tick("processes")["procs"]}
        self.assertEqual(rows[102]["agent"], "claude")
        self.assertEqual(rows[111]["agent"], "kimi")
        for pid in (100, 101, 103, 110):
            self.assertNotIn("agent", rows[pid], pid)

    def test_goose_agent_root_is_flagged(self):
        unit = "goose-agent.service"
        self.m.add(120, "python3", cgroup=cg_service(unit), cmd=["/x/.venv/bin/python3", "-B", "service.py"])
        self.m.add(122, "python3", ppid=120, cgroup=cg_service(unit), cmd=["python3", "notification_bus.py"])
        rows = {r["pid"]: r for r in self.env.tick("processes")["procs"]}
        self.assertEqual(rows[120]["agent"], "goose")
        self.assertNotIn("agent", rows[122])

    def test_member_rows_of_a_group_carry_the_flag_too(self):
        t = self.env.tick("apps", expanded=["agent:claude:102"])
        members = {r["pid"]: r for r in groups_of(t)["agent:claude:102"]["members"]}
        self.assertEqual(members[102]["agent"], "claude")
        self.assertNotIn("agent", members[103])

    def test_the_terminal_lists_the_agents_it_hosts(self):
        t = self.env.tick("apps")
        g = groups_of(t)
        self.assertEqual(g["app:foot"]["hosts"], [{"name": "Claude Code", "working": False}, {"name": "Kimi", "working": False}])
        self.assertNotIn("hosts", g["agent:claude:102"])
        self.assertNotIn("hosts", g["agent:kimi:111"])

    def test_the_processes_around_an_agent_carry_the_hosts_too(self):
        # the terminal's own process and the shell between it and the agent: ending either ends the agent
        gs = groups_of(self.env.tick("apps", expanded=["app:foot", "agent:claude:102"]))
        members = {r["pid"]: r for r in gs["app:foot"]["members"] + gs["agent:claude:102"]["members"]}
        claude = {"name": "Claude Code", "working": False}
        kimi = {"name": "Kimi", "working": False}
        self.assertEqual(members[101]["hosts"], [claude])
        self.assertEqual(members[110]["hosts"], [kimi])
        self.assertEqual(members[100]["hosts"], [claude, kimi])
        self.assertNotIn("hosts", members[102])  # the agent itself is not its own host
        self.assertNotIn("hosts", members[103])

    def test_processes_rows_carry_the_hosts_too(self):
        rows = {r["pid"]: r for r in self.env.tick("processes")["procs"]}
        self.assertEqual(rows[101]["hosts"], [{"name": "Claude Code", "working": False}])
        self.assertEqual(rows[110]["hosts"], [{"name": "Kimi", "working": False}])
        self.assertEqual(rows[100]["hosts"], [{"name": "Claude Code", "working": False}, {"name": "Kimi", "working": False}])
        for pid in (102, 103, 111):
            self.assertNotIn("hosts", rows[pid], pid)

    def test_a_working_agent_marks_the_hosts_on_processes_rows(self):
        d = self.m.home / ".claude/sessions"
        d.mkdir(parents=True, exist_ok=True)
        (d / "102.json").write_text(json.dumps({"pid": 102, "procStart": "913016", "status": "busy"}))
        rows = {r["pid"]: r for r in self.env.tick("processes")["procs"]}
        self.assertEqual(rows[101]["hosts"], [{"name": "Claude Code", "working": True}])

    def test_the_walk_up_stops_at_a_process_outside_the_scope(self):
        # a parent in another unit (the launcher that started the terminal) is not a host
        self.m.add(99, "launcher", cgroup=cg_app("app-launcher-1.scope"))
        self.m.pids[100]["ppid"] = 99
        rows = {r["pid"]: r for r in self.env.tick("processes")["procs"]}
        self.assertNotIn("hosts", rows[99])
        self.assertIn("hosts", rows[100])

    def test_agent_roots_carry_their_status_on_processes_rows(self):
        rows = {r["pid"]: r for r in self.env.tick("processes")["procs"]}
        self.assertNotIn("agent_status", rows[102])  # no session metadata: unknown
        d = self.m.home / ".claude/sessions"
        d.mkdir(parents=True, exist_ok=True)
        for n, (status, expect) in enumerate((("busy", "working"), ("idle", "idle"), ("waiting", "waiting"))):
            (d / "102.json").write_text(json.dumps({"pid": 102, "procStart": "913016", "status": status}))
            os.utime(d / "102.json", (1e9 + n, 1e9 + n))
            rows = {r["pid"]: r for r in self.env.tick("processes")["procs"]}
            self.assertEqual(rows[102]["agent_status"], expect)
        (d / "102.json").write_text(json.dumps({"pid": 102, "procStart": "913016", "status": "idle", "waitingFor": "dialog open"}))
        os.utime(d / "102.json", (1e9 + 99, 1e9 + 99))
        rows = {r["pid"]: r for r in self.env.tick("processes")["procs"]}
        self.assertEqual(rows[102]["agent_status"], "waiting")
        self.assertNotIn("agent_status", rows[111])  # Kimi has no session file
        self.assertNotIn("agent_status", rows[101])

    def test_a_working_agent_is_marked(self):
        d = self.m.home / ".claude/sessions"
        d.mkdir(parents=True, exist_ok=True)
        (d / "102.json").write_text(json.dumps({"pid": 102, "procStart": "913016", "status": "busy"}))
        g = groups_of(self.env.tick("apps"))["app:foot"]
        self.assertEqual(g["hosts"][0], {"name": "Claude Code", "working": True})

    def test_a_protected_host_is_not_listed(self):
        # an agent started under a protected process has no host the user could end
        self.m.add(130, "claude", cgroup="0::/user.slice/user-1000.slice/session-3.scope", ppid=1)
        g = groups_of(self.env.tick("apps"))
        for grp in g.values():
            if grp["protected"]:
                self.assertNotIn("hosts", grp, grp["key"])

    def test_groups_list_their_roots_with_start_times(self):
        g = groups_of(self.env.tick("apps"))
        self.assertEqual(g["agent:claude:102"]["roots"], [[102, 913016]])
        self.assertEqual(g["app:foot"]["roots"], [[100, self.m.pids[100]["start"]]])

    def test_agent_roots_helper(self):
        s = self.env.sampler()
        s._scan(self.env.clock())
        self.assertEqual(s._agent_roots(s._procs), {102: "claude", 111: "kimi"})


class ProcessLabels(unittest.TestCase):
    """F22: names that say what runs."""

    def setUp(self):
        self.env = Env(self)
        self.m = self.env.m
        self.scope = cg_app("app-Hyprland-x-1.scope")

    def rows(self):
        return {r["pid"]: r for r in self.env.tick("processes")["procs"]}

    def test_node_and_friends_are_named_by_their_script(self):
        m = self.m
        m.add(300, "node-MainThread", cgroup=self.scope, cmd=["node", "/usr/bin/pyright-langserver", "--stdio"])
        m.add(301, "node-MainThread", cgroup=self.scope,
              cmd=["/usr/bin/node", "/usr/lib/node_modules/typescript/lib/tsserver.js", "--serverMode", "partialSemantic"])
        m.add(302, "node-MainThread", cgroup=self.scope,
              cmd=["/usr/bin/node", "--max-old-space-size=512", "-r", "ts-node/register", "/x/typingsInstaller.js"])
        m.add(303, "bun", cgroup=self.scope, cmd=["bun", "run", "/x/dev.ts"])
        m.add(304, "deno", cgroup=self.scope, cmd=["/usr/bin/deno", "run", "-A", "main.ts"])
        m.add(305, "node-MainThread", cgroup=self.scope, cmd=["node"])
        m.add(306, "node-MainThread", cgroup=self.scope, cmd=["node", "-e", "setInterval(()=>0,1e9)"])
        m.add(307, "nodejs", cgroup=self.scope, cmd=["nodejs", "server.js"])
        rows = self.rows()
        self.assertEqual(
            [rows[p]["label"] for p in range(300, 308)],
            ["pyright-langserver", "tsserver.js", "typingsInstaller.js", "dev.ts", "main.ts", "node", "node", "server.js"],
        )

    def test_truncated_comms_are_completed_or_marked(self):
        m = self.m
        m.add(310, "at-spi-bus-laun", cgroup=self.scope, cmd=["/usr/lib/at-spi-bus-launcher", "--launch-immediately"])
        m.add(311, "Isolated Web Co", cgroup=self.scope,
              cmd=["/opt/zen/zen", "-contentproc", "-isForBrowser", "-prefsHandle", "0:32806", "tab"])
        m.add(312, "Utility Process", cgroup=self.scope, cmd=["/opt/zen/zen", "-contentproc", "-parentBuildID", "1", "utility"])
        m.add(313, "abcdefghijklmno", cgroup=self.scope, cmd=["something-else"])
        m.add(314, "Web Content", cgroup=self.scope, cmd=["/opt/zen/zen", "-contentproc", "tab"])  # not truncated
        m.add(315, "exactly15chars!", cgroup=self.scope, cmd=["exactly15chars!"])
        m.add(316, "Warframe.x64.ex", cgroup=self.scope, cmd=["S:\\steamapps\\common\\Warframe\\Warframe.x64.exe", "-windowMode:2"])
        rows = self.rows()
        self.assertEqual(rows[310]["label"], "at-spi-bus-launcher")
        self.assertEqual(rows[311]["label"], "Zen tab")
        self.assertEqual(rows[312]["label"], "Zen utility")
        self.assertEqual(rows[313]["label"], "abcdefghijklmno…")
        self.assertEqual(rows[314]["label"], "Web Content")
        self.assertEqual(rows[315]["label"], "exactly15chars!")
        self.assertEqual(rows[316]["label"], "Warframe.x64.exe")  # a Windows path from Wine
        self.assertEqual(rows[311]["name"], "Isolated Web Co")  # the raw name stays available

    def test_chromium_prefix_only_for_chromium(self):
        m = self.m
        m.add(320, "chromium", cgroup=self.scope, cmd=["/usr/lib/chromium/chromium", "--type=renderer"])
        m.add(321, "chrome", cgroup=self.scope, cmd=["/opt/google/chrome/chrome", "--type=gpu-process"])
        m.add(322, "steamwebhelper", cgroup=self.scope, cmd=["/home/x/.local/share/Steam/ubuntu12_64/steamwebhelper", "--type=zygote"])
        m.add(323, "steamwebhelper", cgroup=self.scope, cmd=["/proc/self/exe", "--type=utility"], exe="/home/x/steamwebhelper")
        m.add(324, "electron", cgroup=self.scope, cmd=["./electron", "--type=renderer"])
        m.add(325, "app", cgroup=self.scope, cmd=["/proc/self/exe", "--type=utility"], exe="/opt/chromium/chromium")
        rows = self.rows()
        self.assertEqual(
            [rows[p]["label"] for p in range(320, 326)],
            ["Chromium renderer", "Chromium GPU", "steamwebhelper zygote", "steamwebhelper utility", "electron renderer",
             "Chromium utility"],
        )

    def test_agent_subtitle_drops_a_repeat_of_the_name(self):
        m = self.m
        unit = "goose-agent.service"
        m.add(330, "python3", cgroup=cg_service(unit), cmd=["python3", "service.py"], cwd=str(m.home / "goose-agent"))
        m.add(331, "claude", cgroup=self.scope, cwd=str(m.home / "goose-desktop"))
        m.add(332, "codex", cgroup=cg_app("app-Hyprland-y-1.scope"), cwd=str(m.home / "Codex"))
        g = groups_of(self.env.tick("apps"))
        self.assertNotIn("subtitle", g["agent:goose:330"])
        self.assertEqual(g["agent:claude:331"]["subtitle"], "goose-desktop")
        self.assertNotIn("subtitle", g["agent:codex:332"])  # 'Codex' is the agent's own name

    def test_unit_subtitles(self):
        m = self.m
        m.add(340, "portal", cgroup=cg_service("xdg-desktop-portal.service"))
        m.add(341, "registryd", cgroup=cg_service("dbus-:1.24-org.a11y.atspi.Registry@0.service"))
        m.add(342, "python3", cgroup=cg_service("goose-notes.service"), cmd=["python3", "/x/app.py"])
        m.add(343, "applet", cgroup=cg_service("app-nm\\x2dapplet@autostart.service"))
        # systemd's Description= of a unit without one is the unit's own name
        self.env.units_user.append({"unit": "dbus-:1.24-org.a11y.atspi.Registry@0.service", "active": "active",
                                    "sub": "running", "description": "dbus-:1.24-org.a11y.atspi.Registry@0.service"})
        g = groups_of(self.env.tick("apps"))
        portal = g["svc:xdg-desktop-portal.service"]
        self.assertEqual(portal["name"], "xdg-desktop-portal")
        self.assertNotIn("subtitle", portal)  # the same words twice
        registry = g["svc:dbus-:1.24-org.a11y.atspi.Registry@0.service"]
        self.assertEqual(registry["name"], "org.a11y.atspi.Registry")
        self.assertNotIn("subtitle", registry)
        self.assertEqual(g["svc:goose-notes.service"]["subtitle"], "goose-notes")
        applet = g["svc:app-nm\\x2dapplet@autostart.service"]
        self.assertEqual(applet["name"], "app-nm-applet@autostart")
        self.assertEqual(sm.unit_stem("dbus-:1.9-org.freedesktop.Foo@12.service"), "org.freedesktop.Foo")

    def test_system_subtitles_drop_the_suffix_too(self):
        self.m.add(350, "sshd", uid=0, cgroup=cg_system("sshd.service"))
        g = groups_of(self.env.tick("apps"))["sys:sshd.service"]
        self.assertEqual(g["subtitle"], "sshd")
        self.assertEqual(g["unit"], "sshd.service")


class ShellScriptGroups(unittest.TestCase):
    """A windowless scope whose root is a shell running a script is named after what the script starts
    (steam.sh -> Steam), not 'bash'; a plain interactive shell keeps its name."""

    SCOPE = "app-Hyprland-desktop\\x2dcommands-cccc3333.scope"
    STEAM = "[Desktop Entry]\nName=Steam\nIcon=steam\nExec=/usr/bin/steam %U\nType=Application\nCategories=Network;Game;\n"
    STEAM_BIN = "/home/x/.local/share/Steam/ubuntu12_32/steam"

    def setUp(self):
        self.env = Env(self)
        self.m = self.env.m
        self.m.desktop("steam.desktop", self.STEAM)

    def steam_scope(self, scope=None):
        m, cg = self.m, cg_app(scope or self.SCOPE)
        m.add(500, "bash", cgroup=cg, cmd=["bash", "/home/x/.local/share/Steam/steam.sh", "-srt-logger-opened", "steam://rungameid/230410"])
        m.add(501, "srt-logger", ppid=500, cgroup=cg, cmd=["/home/x/.local/share/Steam/srt-logger", "--sh-syntax"])
        m.add(502, "steam", ppid=500, cgroup=cg, cmd=[self.STEAM_BIN, "-srt-logger-opened"], exe=self.STEAM_BIN)
        m.add(503, "steamwebhelper", ppid=502, cgroup=cg, cmd=["./steamwebhelper", "-nocrashdialog"])

    def group(self, key=None, **view):
        return groups_of(self.env.tick("apps", **view))[key or "scope:" + self.SCOPE]

    def test_the_steam_scope_is_named_from_its_script_not_bash(self):
        self.steam_scope()
        g = self.group()
        self.assertEqual(g["name"], "Steam")
        self.assertEqual(g["icon"], "steam")
        self.assertEqual(g["section"], "background")
        self.assertEqual(g["count"], 4)
        self.assertEqual(g["roots"], [[500, 10500]])
        self.assertTrue(g["can_end"])  # naming changes nothing about what may be ended

    def test_a_script_without_an_entry_takes_the_entry_of_the_first_member_that_has_one(self):
        self.m.desktop("steam.desktop", self.STEAM)
        m, cg = self.m, cg_app("app-Hyprland-launcher-aaaa1111.scope")
        m.add(510, "bash", cgroup=cg, cmd=["/bin/bash", "/opt/bin/run-it.sh"])
        m.add(511, "tee", ppid=510, cgroup=cg, cmd=["tee", "log"])
        m.add(512, "steam", ppid=510, cgroup=cg, exe=self.STEAM_BIN)
        g = self.group("scope:app-Hyprland-launcher-aaaa1111.scope")
        self.assertEqual((g["name"], g["icon"]), ("Steam", "steam"))

    def test_a_script_nobody_has_an_entry_for_is_named_by_the_script(self):
        m, cg = self.m, cg_app("app-Hyprland-cron-bbbb2222.scope")
        m.add(520, "bash", cgroup=cg, cmd=["bash", "/home/x/bin/nightly-sync.sh", "--all"])
        m.add(521, "rsync", ppid=520, cgroup=cg)
        g = self.group("scope:app-Hyprland-cron-bbbb2222.scope")
        self.assertEqual(g["name"], "nightly-sync.sh")
        self.assertEqual(g["icon"], "box")

    def test_a_plain_interactive_shell_keeps_its_name(self):
        m = self.m
        for pid, argv in ((530, ["bash"]), (531, ["-bash"]), (532, ["bash", "-c", "sleep 100"]), (533, ["bash", "-lc", "steam"])):
            m.add(pid, "bash", cgroup=cg_app("app-Hyprland-term-%d.scope" % pid), cmd=argv)
        groups = groups_of(self.env.tick("apps"))
        for pid in (530, 531, 532, 533):
            g = groups["scope:app-Hyprland-term-%d.scope" % pid]
            self.assertEqual((g["name"], g["icon"]), ("bash", "box"), pid)

    def test_a_shell_in_a_terminal_stays_in_the_terminals_group(self):
        m, cg = self.m, cg_app("app-Hyprland-foot-dddd4444.scope")
        m.add(540, "foot", cgroup=cg, cmd=["/usr/bin/foot"])
        m.add(541, "bash", ppid=540, cgroup=cg, cmd=["bash"])
        m.add(542, "bash", ppid=540, cgroup=cg, cmd=["bash", "/home/x/steam.sh"])
        m.desktop("foot.desktop", "[Desktop Entry]\nName=Foot\nIcon=foot\nExec=foot\nType=Application\n")
        self.env.clients = [{"pid": 540, "cls": "foot", "title": "t", "address": "1"}]
        g = groups_of(self.env.tick("apps", expanded=["app:foot"]))
        self.assertEqual(member_pids(g["app:foot"]), [540, 541, 542])
        self.assertEqual(g["app:foot"]["name"], "Foot")
        self.assertNotIn("scope:" + cg.rsplit("/", 1)[1], g)

    def test_the_steam_scope_with_a_window_is_still_the_steam_app(self):
        self.steam_scope()
        self.env.clients = [{"pid": 503, "cls": "steam", "title": "Steam", "address": "1"}]
        g = groups_of(self.env.tick("apps", expanded=["app:steam"]))
        self.assertEqual(member_pids(g["app:steam"]), [500, 501, 502, 503])
        self.assertEqual(g["app:steam"]["name"], "Steam")
        self.assertNotIn("scope:" + self.SCOPE, g)

    def test_a_service_keeps_the_name_of_its_unit(self):
        self.m.add(550, "bash", cgroup=cg_service("goose-notes.service"), cmd=["bash", "/x/steam.sh"])
        g = groups_of(self.env.tick("apps"))
        self.assertEqual(g["svc:goose-notes.service"]["name"], "GoOSe Notes")  # the unit's description, as before
        self.assertEqual(g["svc:goose-notes.service"]["icon"], "box")

    def test_a_login_session_scope_keeps_its_name(self):
        self.m.add(551, "bash", cgroup="0::/user.slice/user-1000.slice/session-3.scope", cmd=["bash", "/x/steam.sh"])
        g = groups_of(self.env.tick("apps"))
        self.assertEqual(g["scope:session-3.scope"]["name"], "Session 3")

    def test_the_processes_page_labels_are_unchanged(self):
        self.steam_scope()
        rows = {r["pid"]: r for r in self.env.tick("processes")["procs"]}
        self.assertEqual(rows[500]["label"], "bash")
        self.assertEqual(rows[502]["label"], "steam")

    def test_interpreters_and_shells_never_find_an_entry_by_their_own_name(self):
        m, cg = self.m, cg_app("app-Hyprland-multi-ffff6666.scope")
        m.desktop("pyapp.desktop", "[Desktop Entry]\nName=Py App\nExec=python3 /opt/pyapp/app.py\nType=Application\n")
        m.desktop("nodeapp.desktop", "[Desktop Entry]\nName=Node App\nExec=node /opt/nodeapp/index.js\nType=Application\n")
        m.add(560, "bash", cgroup=cg, cmd=["bash", "/opt/run-things.sh"])
        m.add(561, "python3", ppid=560, cgroup=cg, cmd=["python3", "/opt/other/job.py"], exe="/usr/bin/python3.14")
        m.add(562, "node", ppid=560, cgroup=cg, cmd=["node", "/opt/other/serve.js"], exe="/usr/bin/node")
        g = self.group("scope:app-Hyprland-multi-ffff6666.scope")
        self.assertEqual(g["name"], "run-things.sh")  # not "Py App" or "Node App"
        self.assertEqual(sm.Sampler.desktop_names(self.env.sampler()._static[561]), ["job"])

    def test_the_hidden_key_of_a_desktop_entry_is_read(self):
        idx = sm.DesktopIndex([str(self.m.home / ".local/share/applications")])
        self.m.desktop("h.desktop", "[Desktop Entry]\nName=H\nExec=h\nHidden=true\n")
        self.m.desktop("v.desktop", "[Desktop Entry]\nName=V\nExec=v\n")
        idx.refresh(force=True)
        self.assertTrue(idx.lookup("h")["Hidden"])
        self.assertFalse(idx.lookup("v")["Hidden"])
        self.assertFalse(idx.lookup("v")["NoDisplay"])

    def test_shell_script_detection(self):
        script = sm.shell_script
        self.assertEqual(script(["bash", "/h/Steam/steam.sh", "-x", "arg"]), "steam.sh")
        self.assertEqual(script(["/usr/bin/bash", "--norc", "-e", "run.sh"]), "run.sh")
        self.assertEqual(script(["sh", "--", "-odd.sh"]), "-odd.sh")
        self.assertEqual(script(["bash", "-o", "pipefail", "x.sh"]), "x.sh")
        self.assertEqual(script(["bash", "--rcfile", "rc", "x.sh"]), "x.sh")
        self.assertEqual(script(["fish", "-C", "echo hi", "x.fish"]), "x.fish")
        self.assertEqual(script(["zsh", "script"]), "script")
        for argv in (["bash"], ["-bash"], ["bash", "-i"], ["bash", "-c", "x"], ["bash", "-lc", "x"], ["sh", "-s"],
                     ["bash", "-"], ["bash", "--"], ["env", "bash", "x.sh"], ["python3", "x.sh"], [], ["bash", "-o"]):
            self.assertEqual(script(argv), "", argv)
        self.assertTrue(sm.is_shell(["-bash"]))
        self.assertFalse(sm.is_shell(["bashful"]))


class TextSanitising(unittest.TestCase):
    """F28: separators and escapes in untrusted names."""

    def test_line_and_paragraph_separators_are_dropped(self):
        self.assertEqual(sm.clean_text("a b c"), "a b c")
        self.assertEqual(sm.clean_text("x‮y​z﻿"), "x y z")

    def test_unit_escapes_decode_as_utf8(self):
        self.assertEqual(sm.unescape_unit("caf\\xc3\\xa9.service"), "café.service")
        self.assertEqual(sm.unescape_unit("app\\x2dfoo\\x2dbar.scope"), "app-foo-bar.scope")
        self.assertEqual(sm.unescape_unit("bad\\xff.scope"), "bad�.scope")
        self.assertEqual(sm.unescape_unit("a\\x0ab.scope"), "a b.scope")  # a newline is cleaned
        self.assertEqual(sm.scope_display("app-Hyprland-caf\\xc3\\xa9-13863e01.scope"), "Café")

    def test_window_class_and_quickshell_names_are_cleaned(self):
        env = Env(self)
        m = env.m
        m.add(650, "evil", cgroup=cg_app("app-Hyprland-evil-1.scope"))
        m.add(651, "quickshell", cgroup=cg_app("app-Hyprland-q-1.scope"),
              cmd=["/usr/bin/quickshell", "-c", "x y\x1b[31m"])
        env.clients = [{"pid": 650, "cls": "ev il\x07", "title": "t", "address": "1"}]
        t = env.tick("apps")
        for g in t["groups"]:
            for ch in "  \x1b\x07":
                self.assertNotIn(ch, g["name"], g["key"])
        label, _protected = sm.quickshell_kind(["quickshell", "-c", "a b"], "/h")
        self.assertEqual(label, "A b")
        label, _protected = sm.quickshell_kind(["quickshell", "--path", "/h/lib/we ird/main.qml"], "/h")
        self.assertNotIn(" ", label)

    def test_scope_names_from_untrusted_units_are_cleaned(self):
        env = Env(self)
        env.m.add(660, "thing", cgroup=cg_app("app-Hyprland-we\\xe2\\x80\\xa8ird-1.scope"))
        for grp in env.tick("apps")["groups"]:
            self.assertNotIn(" ", grp["name"])
            self.assertNotIn(" ", grp.get("subtitle", ""))


class GlyphsAndTotals(unittest.TestCase):
    """F33 and design calls 8, 9, 11 and 12."""

    def setUp(self):
        self.env = Env(self)
        self.m = self.env.m

    def test_system_groups_use_the_box_glyph(self):
        self.m.add(280, "sshd", uid=0, cgroup=cg_system("sshd.service"))
        self.m.add(282, "weird", uid=0, cgroup="0::/")
        g = groups_of(self.env.tick("apps"))
        self.assertEqual(g["sys:sshd.service"]["icon"], "box")
        self.assertEqual(g["sys:other"]["icon"], "box")

    def test_quickshell_instances_have_entity_glyphs(self):
        m = self.m
        cases = [
            (["quickshell"], "goose"),
            (["quickshell", "--path", "/h/.local/lib/goose-launcher/resident.qml"], "goose"),
            (["quickshell", "--path", "/h/.local/lib/goose-taskmanager/main.qml"], "activity"),
            (["quickshell", "--path", "/h/.local/lib/goose-settings/main.qml"], "settings-2"),
            (["quickshell", "-p", "/h/.config/xhr1s-backgrounds/qml/shell.qml"], "image"),
            (["quickshell", "--no-duplicate", "--path", "/h/.local/lib/goose-camera-bubble/shell.qml"], "webcam"),
            (["quickshell", "--path", "/h/.local/lib/goose-present-overlay/shell.qml"], "presentation"),
            (["quickshell", "--no-duplicate", "--path", "/h/.local/lib/goose-notify/notify.qml"], "bell"),
        ]
        for i, (argv, icon) in enumerate(cases):
            m.add(270 + i, "quickshell", cgroup=cg_app("app-Hyprland-quickshell-%d.scope" % i), cmd=argv)
        t = self.env.tick("apps")
        icons = {g["key"]: g["icon"] for g in t["groups"] if g["key"].startswith("scope:app-Hyprland-quickshell-")}
        self.assertEqual([icons["scope:app-Hyprland-quickshell-%d.scope" % i] for i in range(len(cases))], [c[1] for c in cases])
        rows = {r["pid"]: r for r in self.env.tick("processes")["procs"]}
        self.assertEqual(rows[272]["icon"], "activity")

    def test_windowless_background_scopes_use_the_box_glyph(self):
        m = self.m
        m.add(262, "mako", cgroup=cg_app("app-Hyprland-mako-aaaa.scope"))
        m.add(263, "systemd", cgroup=USER_CG + "init.scope")
        g = groups_of(self.env.tick("apps"))
        self.assertEqual(g["scope:app-Hyprland-mako-aaaa.scope"]["icon"], "box")
        self.assertEqual(g["scope:init.scope"]["icon"], "box")
        rows = {r["pid"]: r for r in self.env.tick("processes")["procs"]}
        self.assertEqual(rows[262]["icon"], "app-window")  # a process stays a window-shaped process

    def test_agent_glyphs(self):
        m = self.m
        m.add(120, "python3", cgroup=cg_service("goose-agent.service"), cmd=["python3", "service.py"])
        m.add(122, "python3", ppid=120, cgroup=cg_service("goose-agent.service"), cmd=["python3", "notification_bus.py"])
        m.add(125, "claude", cgroup=cg_app("a.scope"))
        m.add(126, "bash", ppid=125, cgroup=cg_app("a.scope"))
        m.add(127, "kimi", cgroup=cg_app("b.scope"))
        t = self.env.tick("apps", expanded=["agent:goose:120", "agent:claude:125"])
        g = groups_of(t)
        self.assertEqual(g["agent:goose:120"]["icon"], "message-square")
        self.assertEqual(g["agent:claude:125"]["icon"], "bot")
        self.assertEqual(g["agent:kimi:127"]["icon"], "bot")
        goose = {r["pid"]: r["icon"] for r in g["agent:goose:120"]["members"]}
        self.assertEqual(goose, {120: "message-square", 122: "message-square"})
        claude = {r["pid"]: r["icon"] for r in g["agent:claude:125"]["members"]}
        self.assertEqual(claude, {125: "bot", 126: "bot"})  # claude itself resolves to message-square: not the agent's glyph
        rows = {r["pid"]: r for r in self.env.tick("processes")["procs"]}
        self.assertEqual(rows[125]["icon"], "bot")
        self.assertEqual(rows[126]["icon"], "app-window")  # no group on this page

    def test_processes_ticks_carry_the_total_of_ordinary_processes(self):
        m = self.m
        m.add(2, "kthreadd", ppid=0, uid=0, flags=0x200000)
        m.add(802, "kworker", ppid=2, uid=0, flags=0x200000)
        m.add(803, "daemon", uid=0, cgroup=cg_system("sshd.service"))
        m.add(804, "mine", cgroup=cg_service("w.service"))
        t = self.env.tick("processes")
        shown = [r["pid"] for r in t["procs"]]
        self.assertNotIn(803, shown)  # Mine is on: the list hides other users
        self.assertIn(804, shown)
        self.assertEqual(t["total"], len(self.m.pids) - 2)  # every user's, minus the two kernel threads
        self.assertEqual(self.env.tick("processes", mine=False)["total"], t["total"])
        self.assertNotIn("total", self.env.tick("apps"))
        self.assertNotIn("total", self.env.tick("performance"))

    def test_nvme_temperatures_map_to_their_disks_on_the_performance_page_only(self):
        env = self.env
        m = self.m
        # the hwmon device link points at the controller directory, which lists its namespaces
        ctrl = m.sys / "devices/pci0000:00/0000:03:00.0/nvme/nvme0"
        (ctrl / "nvme0n1").mkdir(parents=True)
        hw = m.sys / "class/hwmon/hwmon4"
        m.write(hw / "name", "nvme\n")
        m.write(hw / "temp1_input", "41850\n")
        os.symlink(str(ctrl), str(hw / "device"))
        # a second drive, whose temperature is not known
        m.write(m.proc / "diskstats", "259 0 nvme0n1 1 0 0 0 1 0 0 0 0 0 0\n259 2 nvme1n1 1 0 0 0 1 0 0 0 0 0 0\n")
        m.write(m.sys / "block/nvme1n1/size", "1000\n")
        t = env.tick("apps")
        self.assertNotIn("temp_c", {d["id"]: d for d in t["sys"]["disk"]}["nvme0n1"])  # not sampled off the page
        env.clock.advance(6)
        t = env.tick("performance")
        disks = {d["id"]: d for d in t["sys"]["disk"]}
        self.assertEqual(disks["nvme0n1"]["temp_c"], 42)
        self.assertNotIn("temp_c", disks["nvme1n1"])
        self.assertIn({"label": "NVMe", "c": 42}, t["sys"]["temps"])
        env.clock.advance(6)
        t = env.tick("apps")  # the cached value is resent between refreshes
        self.assertEqual({d["id"]: d for d in t["sys"]["disk"]}["nvme0n1"]["temp_c"], 42)

    def test_nvme_namespaces_fall_back_to_the_disk_list(self):
        env = self.env
        m = self.m
        ctrl = m.sys / "devices/nvme/nvme0"
        ctrl.mkdir(parents=True)  # no namespace directory inside
        hw = m.sys / "class/hwmon/hwmon4"
        m.write(hw / "name", "nvme\n")
        m.write(hw / "temp1_input", "30000\n")
        os.symlink(str(ctrl), str(hw / "device"))
        t = env.tick("performance")
        self.assertEqual({d["id"]: d for d in t["sys"]["disk"]}["nvme0n1"]["temp_c"], 30)


class FakeNet:
    """sockdiag.NetProc as the sampler uses it."""

    def __init__(self, mode="tcp"):
        self.mode = mode
        self.calls = []
        self.per_pid = {}
        self.attr = {"rx": 300, "tx": 40}
        self.fail = None

    def probe(self):
        return self.mode

    def sample(self, procs, own_uid, now, want=True, phys=None):
        self.calls.append({"pids": sorted(procs), "now": now, "want": want, "phys": phys})
        if self.fail:
            raise OSError(self.fail)
        attr = dict(self.attr)
        if phys is not None:
            attr["unattr_rx"] = max(0, phys[0] - attr["rx"])
            attr["unattr_tx"] = max(0, phys[1] - attr["tx"])
        return {"netacct": self.mode, "per_pid": {k: dict(v) for k, v in self.per_pid.items()}, "attr": attr,
                "fresh": True, "ms": 0.1, "udp": False}


class FakeGpu:
    """gpuprocs.GpuProcs as the sampler uses it."""

    def __init__(self):
        self.calls = []
        self.entries = {}
        self.errors = []

    def sample(self, pids, nvidia=True, fdinfo=True, nvidia_query=True):
        self.calls.append({"pids": dict(pids), "nvidia": nvidia, "fdinfo": fdinfo, "query": nvidia_query})
        return {k: dict(v) for k, v in self.entries.items()}

    def take_errors(self):
        out, self.errors = self.errors, []
        return out


class FakeDetails:
    def __init__(self):
        self.calls = []

    def process(self, rid, pid, start, gpu=None, net=None, unit=None):
        self.calls.append(("process", rid, pid, start, gpu, net, unit))
        return {"t": "details", "id": rid, "kind": "proc", "ok": True, "pid": pid}

    def group(self, rid, key, members, windows=0, unit=""):
        self.calls.append(("group", rid, key, members, windows, unit))
        return {"t": "details", "id": rid, "kind": "group", "ok": True, "members": len(members)}


class FakeStartup:
    def __init__(self):
        self.calls = []
        self.action_lock = threading.Lock()
        self.protected = []
        self.fail = False

    def _res(self, rid):
        if self.fail:
            raise RuntimeError("boom")
        return {"t": "result", "id": rid, "ok": True, "alive": []}

    def invalidate(self):
        self.calls.append(("invalidate",))

    def startup_message(self, seq=0):
        self.calls.append(("startup", seq))
        return {"t": "startup", "seq": seq, "boot": {}, "items": []}

    def services_message(self, scope="user", force=False):
        self.calls.append(("services", scope))
        return {"t": "services", "scope": scope, "units": []}

    def unit_action(self, rid, unit, action, now=False, scope="user"):
        self.calls.append(("unit_action", rid, unit, action, now, scope))
        return self._res(rid)

    def autostart_set(self, rid, key, enabled, now=False):
        self.calls.append(("autostart_set", rid, key, enabled, now))
        return self._res(rid)

    def autostart_repair(self, rid, key):
        self.calls.append(("autostart_repair", rid, key))
        return self._res(rid)

    def stop_scope(self, rid, key):
        self.calls.append(("stop_scope", rid, key))
        return self._res(rid)

    def journal(self, rid, unit, scope="user"):
        self.calls.append(("journal", rid, unit, scope))
        return {"t": "journal", "id": rid, "ok": True, "lines": ["a"], "unit": unit}


class V2Env(Env):
    """An Env whose net, GPU, details and Startup backends are fakes."""

    def __init__(self, test, **kw):
        self.net, self.gpu, self.det, self.st = FakeNet(), FakeGpu(), FakeDetails(), FakeStartup()
        super().__init__(test, net_factory=lambda s: self.net, gpu_factory=lambda s: self.gpu,
                         details_factory=lambda s: self.det, startup_factory=lambda s: self.st, **kw)

    def view_tick(self, page="apps", cols=(), expanded=(), advance=1.0, **view):
        return self.tick(page, expanded=expanded, cols=list(cols), advance=advance, **view)


class V2Views(unittest.TestCase):
    def test_view_accepts_the_new_pages_and_clean_fields(self):
        s = V2Env(self).sampler()
        s.handle({"op": "view", "page": "startup"})
        self.assertEqual(s.view["page"], "startup")
        s.handle({"op": "view", "page": "services", "scope": "system"})
        self.assertEqual((s.view["page"], s.view["scope"]), ("services", "system"))
        s.handle({"op": "view", "page": "services", "scope": "root"})
        self.assertEqual(s.view["scope"], "user")
        s.handle({"op": "view", "page": "performance", "sub": "network"})
        self.assertEqual(s.view["sub"], "network")
        s.handle({"op": "view", "page": "performance", "sub": "../x"})
        self.assertEqual(s.view["sub"], "")
        s.handle({"op": "view", "page": "apps", "cols": ["net", "gpu", "junk", 5, "vram"]})
        self.assertEqual(s.view["cols"], frozenset({"net", "gpu", "vram"}))
        s.handle({"op": "view", "page": "apps"})
        self.assertEqual(s.view["cols"], frozenset({"net", "gpu", "vram"}))  # a view without cols keeps them
        s.handle({"op": "view", "page": "processes", "cols": "net"})
        self.assertEqual(s.view["cols"], frozenset())
        s.handle({"op": "view", "page": "nowhere"})
        self.assertEqual(s.view["page"], "apps")
        s.handle({"op": "view", "page": "startup", "cols": ["net"]})
        self.assertEqual(s.view["cols"], frozenset())  # only the lists show device columns

    def test_hello_lists_the_features_and_the_net_mode(self):
        env = V2Env(self)
        env.net.mode = "ebpf"
        hello = env.sampler().hello()
        self.assertEqual(hello["features"], ["netproc", "gpuproc", "details", "startup", "services", "tree"])
        self.assertEqual(hello["netacct"], "ebpf")

    def test_the_real_backends_are_found_beside_the_sampler(self):
        env = Env(self)
        s = env.sampler()
        hello = s.hello()
        self.assertEqual(hello["features"], ["netproc", "gpuproc", "details", "startup", "services", "tree"])
        self.assertIn(hello["netacct"], ("tcp", "ebpf"))
        for name, attr in (("sockdiag", "NetProc"), ("gpuprocs", "GpuProcs"), ("details", "Details"), ("startup", "Startup")):
            self.assertTrue(hasattr(s._backend(name), attr), name)

    def test_a_missing_backend_is_left_out_of_the_features(self):
        env = Env(self, here=str(env_empty_dir(self)))
        hello = env.sampler().hello()
        self.assertEqual(hello["features"], ["tree"])
        self.assertNotIn("netacct", hello)


def env_empty_dir(test):
    d = tempfile.mkdtemp(prefix="tm-sampler-here-")
    test.addCleanup(shutil.rmtree, d, True)
    return d


class NetColumns(unittest.TestCase):
    def setUp(self):
        self.env = V2Env(self)
        m = self.env.m
        foot = "app-Hyprland-foot-aaaa1111.scope"
        m.add(100, "foot", cgroup=cg_app(foot), cmd=["/usr/bin/foot"])
        m.add(101, "curl", ppid=100, cgroup=cg_app(foot))
        m.add(102, "bash", ppid=100, cgroup=cg_app(foot))
        self.env.clients = [{"pid": 100, "cls": "foot", "title": "t", "address": "1"}]
        self.env.net.per_pid = {100: {"net_rx": 10, "net_tx": 5}, 101: {"net_rx": 1000, "net_tx": 200}}

    def test_nothing_is_sampled_when_no_net_column_is_on_screen(self):
        env = self.env
        for page in ("apps", "processes"):
            t = env.view_tick(page)
            self.assertEqual(env.net.calls, [])
            self.assertNotIn("netacct", t["sys"])
        for sub in ("cpu", "memory", "gpu", "disk"):
            env.tick("performance", sub=sub)
        env.tick("startup")
        self.assertEqual(env.net.calls, [])

    def test_the_first_sample_is_a_baseline_then_rows_carry_the_rates(self):
        env = self.env
        t = env.view_tick("apps", cols=["net"], expanded=["app:foot"])
        self.assertEqual(len(env.net.calls), 1)
        g = groups_of(t)["app:foot"]
        self.assertNotIn("net_rx", g)  # a baseline: its rates would span the gap
        self.assertNotIn("net_rx", g["members"][0])
        self.assertNotIn("net_attr", t["sys"])
        t = env.view_tick("apps", cols=["net"], expanded=["app:foot"])
        self.assertEqual(len(env.net.calls), 2)
        g = groups_of(t)["app:foot"]
        self.assertEqual((g["net_rx"], g["net_tx"]), (1010, 205))  # members sum
        by_pid = {m["pid"]: m for m in g["members"]}
        self.assertEqual((by_pid[101]["net_rx"], by_pid[101]["net_tx"]), (1000, 200))
        self.assertNotIn("net_rx", by_pid[102])  # no socket: absent, not zero
        self.assertEqual(t["sys"]["netacct"], "tcp")
        self.assertEqual(set(t["sys"]["net_attr"]), {"rx", "tx", "unattr_rx", "unattr_tx"})

    def test_phys_is_the_sum_of_the_physical_interface_rates(self):
        env = self.env
        env.m.set_net(0, 0)
        env.view_tick("apps", cols=["net"])
        env.m.set_net(5000, 700)
        env.view_tick("apps", cols=["net"])
        self.assertEqual(env.net.calls[-1]["phys"], (5000, 700))
        self.assertEqual(env.net.calls[-1]["pids"], sorted(env.net.calls[-1]["pids"]))
        self.assertIn(100, env.net.calls[-1]["pids"])

    def test_processes_page_rows_carry_the_fields(self):
        env = self.env
        env.view_tick("processes", cols=["net"])
        t = env.view_tick("processes", cols=["net"])
        rows = {r["pid"]: r for r in t["procs"]}
        self.assertEqual((rows[101]["net_rx"], rows[101]["net_tx"]), (1000, 200))
        self.assertNotIn("net_rx", rows[102])

    def test_a_gap_makes_the_next_sample_a_baseline_again(self):
        env = self.env
        env.view_tick("apps", cols=["net"])
        env.view_tick("apps", cols=["net"])
        env.view_tick("apps", cols=[])  # the column went away
        t = env.view_tick("apps", cols=["net"], advance=30.0)
        self.assertNotIn("net_rx", groups_of(t)["app:foot"])
        t = env.view_tick("apps", cols=["net"])
        self.assertIn("net_rx", groups_of(t)["app:foot"])

    def test_readings_do_not_outlive_the_column(self):
        env = self.env
        env.view_tick("apps", cols=["net"])
        t = env.view_tick("apps", cols=["net"])
        self.assertIn("net_rx", groups_of(t)["app:foot"])
        t = env.view_tick("apps", cols=[], advance=4.0)
        self.assertNotIn("net_rx", groups_of(t)["app:foot"])
        self.assertNotIn("net_attr", t["sys"])

    def test_the_network_page_lists_the_top_apps_and_sends_no_rows(self):
        env = self.env
        m = env.m
        for i in range(10):
            m.add(300 + i, "worker%d" % i, cgroup=cg_service("w%d.service" % i))
            env.net.per_pid[300 + i] = {"net_rx": 100 * (i + 1), "net_tx": 0}
        env.net.per_pid[301] = {"net_rx": 0, "net_tx": 0}
        env.tick("performance", sub="network")
        t = env.tick("performance", sub="network")
        self.assertNotIn("groups", t)
        self.assertNotIn("procs", t)
        top = t["sys"]["top_net"]
        self.assertEqual(len(top), 8)
        self.assertEqual(top[0]["key"], "app:foot")
        self.assertEqual((top[0]["rx"], top[0]["tx"]), (1010, 205))
        totals = [x["rx"] + x["tx"] for x in top]
        self.assertEqual(totals, sorted(totals, reverse=True))
        self.assertTrue(all(x["rx"] + x["tx"] > 0 for x in top))  # idle apps are not listed
        self.assertEqual(set(top[0]), {"key", "name", "icon", "rx", "tx"})
        self.assertEqual(t["sys"]["net_attr"]["rx"], 300)
        self.assertIn("unattr_rx", t["sys"]["net_attr"])
        self.assertEqual(t["sys"]["netacct"], "tcp")

    def test_ebpf_mode_is_reported_on_the_tick(self):
        env = self.env
        env.net.mode = "ebpf"
        env.view_tick("apps", cols=["net"])
        t = env.view_tick("apps", cols=["net"])
        self.assertEqual(t["sys"]["netacct"], "ebpf")

    def test_a_failing_backend_is_reported_once_and_ticks_go_on(self):
        env = self.env
        s = env.sampler()
        errors = []
        s.emit = errors.append
        env.net.fail = "netlink gone"
        env.view_tick("apps", cols=["net"])
        t = env.view_tick("apps", cols=["net"])
        self.assertIn("groups", t)
        self.assertEqual([e["where"] for e in errors], ["network"])

    def test_no_netproc_means_no_fields_and_no_error(self):
        env = Env(self, here=str(env_empty_dir(self)))
        env.m.add(100, "foot", cgroup=cg_app("app-Hyprland-foot-aaaa1111.scope"))
        env.clients = [{"pid": 100, "cls": "foot", "title": "t", "address": "1"}]
        env.tick("apps", cols=["net"])
        t = env.tick("apps", cols=["net"])
        self.assertNotIn("net_rx", groups_of(t)["app:foot"])
        self.assertNotIn("netacct", t["sys"])


class GpuColumns(unittest.TestCase):
    def setUp(self):
        self.env = V2Env(self)
        m = self.env.m
        game = "app-Hyprland-game-aaaa1111.scope"
        m.add(200, "game", cgroup=cg_app(game), cmd=["/usr/bin/game"])
        m.add(201, "helper", ppid=200, cgroup=cg_app(game))
        m.add(202, "idle", ppid=200, cgroup=cg_app(game))
        m.add(203, "stranger", uid=0, cgroup=cg_system("x.service"))
        self.env.clients = [{"pid": 200, "cls": "game", "title": "t", "address": "1"}]
        self.env.gpu.entries = {
            200: {"gpu": 12.5, "gpu_dev": "Intel UHD", "vram": 100, "devs": [{"dev": "Intel UHD", "util": 12.5}]},
            201: {"gpu": 80.0, "gpu_dev": "NVIDIA Test", "vram": 400, "devs": []},
            203: {"gpu": 5.0, "gpu_dev": "NVIDIA Test", "devs": []},
        }

    def test_nothing_is_sampled_without_a_gpu_column(self):
        env = self.env
        for page, cols in (("apps", []), ("apps", ["net"]), ("processes", []), ("startup", [])):
            env.view_tick(page, cols=cols)
        for sub in ("cpu", "network", "disk"):
            env.tick("performance", sub=sub)
        self.assertEqual(env.gpu.calls, [])

    def test_nvml_is_asked_every_other_tick_the_rows_keep_their_values(self):
        env = self.env
        for _ in range(4):
            t = env.view_tick("apps", cols=["gpu"])
            self.assertEqual(groups_of(t)["app:game"]["gpu"], 80.0)
        self.assertEqual([c["query"] for c in env.gpu.calls], [True, False, True, False])

    def test_a_details_request_always_asks_nvml(self):
        env = self.env
        env.view_tick("apps", cols=["gpu"])
        env.view_tick("apps", cols=["gpu"])  # a skipped query
        env.clock.advance(3)
        env.sampler().handle({"op": "details", "id": "a", "pid": 200, "start": 10200})
        self.assertTrue(env.gpu.calls[-1]["query"])

    def test_either_gpu_column_turns_it_on(self):
        for col in ("gpu", "vram"):
            env = V2Env(self)
            env.view_tick("apps", cols=[col])
            self.assertEqual(len(env.gpu.calls), 1, col)

    def test_groups_take_the_max_gpu_and_the_summed_memory(self):
        env = self.env
        t = env.view_tick("apps", cols=["gpu", "vram"], expanded=["app:game"])
        g = groups_of(t)["app:game"]
        self.assertEqual(g["gpu"], 80.0)
        self.assertEqual(g["gpu_dev"], "NVIDIA Test")
        self.assertEqual(g["vram"], 500)
        by_pid = {m["pid"]: m for m in g["members"]}
        self.assertEqual((by_pid[200]["gpu"], by_pid[200]["vram"], by_pid[200]["gpu_dev"]), (12.5, 100, "Intel UHD"))
        self.assertNotIn("gpu", by_pid[202])  # unknown stays absent
        self.assertNotIn("vram", by_pid[202])
        self.assertNotIn("devs", by_pid[200])  # the per-device list is for Details only

    def test_only_own_pids_are_handed_to_the_backend_with_their_start(self):
        env = self.env
        env.view_tick("apps", cols=["gpu"])
        pids = env.gpu.calls[-1]["pids"]
        self.assertEqual(pids[200], 10200)
        self.assertNotIn(203, pids)
        self.assertNotIn(1, pids)  # pid 1 is root's

    def test_processes_page_rows_carry_the_fields_for_every_user(self):
        env = self.env
        t = env.view_tick("processes", cols=["gpu"], mine=False)
        rows = {r["pid"]: r for r in t["procs"]}
        self.assertEqual(rows[201]["gpu"], 80.0)
        self.assertEqual(rows[203]["gpu"], 5.0)
        self.assertNotIn("vram", rows[203])

    def test_the_gpu_page_lists_the_top_processes(self):
        env = self.env
        m = env.m
        for i in range(10):
            m.add(400 + i, "w%d" % i, cgroup=cg_service("g%d.service" % i))
            env.gpu.entries[400 + i] = {"gpu": float(i), "gpu_dev": "Intel UHD", "vram": 10 * i, "devs": []}
        t = env.tick("performance", sub="gpu")
        self.assertNotIn("groups", t)
        top = t["sys"]["top_gpu"]
        self.assertEqual(len(top), 8)
        self.assertEqual(top[0]["key"], "app:game")
        self.assertEqual(top[0]["gpu"], 80.0)
        self.assertEqual(top[0]["vram"], 500)
        self.assertEqual(top[0]["dev"], "NVIDIA Test")
        self.assertEqual(set(top[0]), {"key", "name", "icon", "gpu", "vram", "dev"})
        gpus = [x["gpu"] for x in top]
        self.assertEqual(gpus, sorted(gpus, reverse=True))
        self.assertNotIn("top_net", t["sys"])

    def test_backend_errors_surface_through_the_error_channel(self):
        env = self.env
        s = env.sampler()
        out = []
        s.emit = out.append
        env.gpu.errors = [("nvidia", "per-process NVML failed: x")]
        env.view_tick("apps", cols=["gpu"])
        self.assertEqual([(e["where"], e["message"]) for e in out], [("nvidia", "per-process NVML failed: x")])

    def test_readings_expire_when_the_column_goes(self):
        env = self.env
        t = env.view_tick("apps", cols=["gpu"])
        self.assertIn("gpu", groups_of(t)["app:game"])
        t = env.view_tick("apps", cols=[], advance=4.0)
        self.assertNotIn("gpu", groups_of(t)["app:game"])


class GpuNames(unittest.TestCase):
    PCI = "# pci ids\n10de  NVIDIA Corporation\n\t28e0  AD107M [GeForce RTX 4060 Max-Q / Mobile]\n8086  Intel Corporation\n\t46a6  Alder Lake-P GT2 [Iris Xe Graphics]\n"

    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="tm-pci-")
        self.addCleanup(shutil.rmtree, self.dir, True)
        self.pci = os.path.join(self.dir, "pci.ids")
        with open(self.pci, "w") as f:
            f.write(self.PCI)

    def env(self, status):
        env = Env(self, nvidia=status, pci_ids=self.pci)
        env.m.write(env.m.sys / "bus/pci/devices/0000:01:00.0/device", "0x28e0\n")
        env.m.write(env.m.sys / "bus/pci/devices/0000:00:02.0/device", "0x46a6\n")
        return env

    def test_a_sleeping_card_is_named_from_pci_ids(self):
        env = self.env("suspended")
        hello = env.sampler().hello()
        self.assertEqual([g["name"] for g in hello["gpus"]], ["Intel Iris Xe Graphics", "NVIDIA GeForce RTX 4060 Max-Q / Mobile"])
        self.assertEqual(FakeNvml.created, 0)

    def test_nvml_refines_the_name_once_on_the_first_awake_tick(self):
        env = self.env("suspended")
        env.sampler().hello()
        t = env.tick("performance")
        self.assertNotIn("name", [g for g in t["sys"]["gpu"] if g["id"] == "nvidia0"][0])
        env.m.write(env.m.sys / "bus/pci/devices/0000:01:00.0/power/runtime_status", "active\n")
        t = env.tick("performance")
        nv = [g for g in t["sys"]["gpu"] if g["id"] == "nvidia0"][0]
        self.assertEqual(nv["name"], "NVIDIA GeForce Test")
        t = env.tick("performance")
        self.assertNotIn("name", [g for g in t["sys"]["gpu"] if g["id"] == "nvidia0"][0])  # sent once
        self.assertEqual(env.sampler().hello()["gpus"][1]["name"], "NVIDIA GeForce Test")

    def test_an_awake_card_at_hello_needs_no_refinement(self):
        env = self.env("active")
        hello = env.sampler().hello()
        self.assertEqual(hello["gpus"][1]["name"], "NVIDIA GeForce Test")
        t = env.tick("performance")
        self.assertNotIn("name", [g for g in t["sys"]["gpu"] if g["id"] == "nvidia0"][0])


class DetailsOp(unittest.TestCase):
    def setUp(self):
        self.env = V2Env(self)
        m = self.env.m
        grp = "app-Hyprland-foot-aaaa1111.scope"
        m.add(100, "foot", cgroup=cg_app(grp), cmd=["/usr/bin/foot"])
        m.add(101, "bash", ppid=100, cgroup=cg_app(grp))
        self.env.clients = [{"pid": 100, "cls": "foot", "title": "t", "address": "1"}]
        self.env.gpu.entries = {100: {"gpu": 3.0, "gpu_dev": "Intel UHD", "vram": 5, "devs": [{"dev": "Intel UHD", "util": 3.0}]}}
        self.env.net.per_pid = {100: {"net_rx": 7, "net_tx": 8}}
        self.env.view_tick("apps")

    def test_a_process_is_answered_with_its_gpu_net_and_unit(self):
        env = self.env
        s = env.sampler()
        env.clock.advance(3)
        s.handle({"op": "details", "id": "d0", "pid": 100, "start": 10100})  # the net baseline
        env.clock.advance(3)
        (reply,) = s.handle({"op": "details", "id": "d1", "pid": 100, "start": 10100})
        self.assertEqual(reply, {"t": "details", "id": "d1", "kind": "proc", "ok": True, "pid": 100})
        kind, rid, pid, start, gpu, net, unit = env.det.calls[-1]
        self.assertEqual((kind, rid, pid, start), ("process", "d1", 100, 10100))
        self.assertEqual(gpu, [{"dev": "Intel UHD", "util": 3.0}])
        self.assertEqual(net, {"rx": 7, "tx": 8})
        self.assertEqual(unit, "app-Hyprland-foot-aaaa1111.scope")

    def test_a_details_request_samples_the_devices_without_a_column(self):
        env = self.env
        s = env.sampler()
        env.clock.advance(3)
        s.handle({"op": "details", "id": "d1", "pid": 100, "start": 10100})
        self.assertEqual(len(env.gpu.calls), 1)
        self.assertEqual(len(env.net.calls), 1)  # one baseline; the next poll has rates
        s.handle({"op": "details", "id": "d2", "pid": 100, "start": 10100})  # inside a tick's time: reused
        self.assertEqual(len(env.gpu.calls), 1)
        env.clock.advance(3)
        s.handle({"op": "details", "id": "d3", "pid": 100, "start": 10100})
        self.assertEqual(len(env.gpu.calls), 2)

    def test_a_details_request_does_not_touch_the_tick(self):
        env = self.env
        s = env.sampler()
        seq, scans = s.seq, s._scan_n
        s.handle({"op": "details", "id": "d1", "pid": 100, "start": 10100})
        self.assertEqual((s.seq, s._scan_n), (seq, scans))

    def test_a_group_is_answered_from_the_grouping_on_screen(self):
        env = self.env
        s = env.sampler()
        (reply,) = s.handle({"op": "details", "id": "d2", "key": "app:foot"})
        self.assertEqual((reply["kind"], reply["ok"], reply["members"]), ("group", True, 2))
        kind, rid, key, members, windows, unit = env.det.calls[-1]
        self.assertEqual((kind, key, windows, unit), ("group", "app:foot", 1, "app-Hyprland-foot-aaaa1111.scope"))
        self.assertEqual(sorted(m["pid"] for m in members), [100, 101])
        self.assertEqual(set(members[0]), {"pid", "start", "name", "cpu", "mem"})

    def test_unknown_groups_and_bad_targets_are_refused(self):
        s = self.env.sampler()
        (r,) = s.handle({"op": "details", "id": "a", "key": "app:nothing"})
        self.assertEqual((r["ok"], r["error"], r["kind"]), (False, "gone", "group"))
        for bad in ({"pid": "x", "start": 1}, {"pid": 100}, {"start": 5}, {"pid": -1, "start": 1}, {"pid": True, "start": 1}, {}):
            cmd = {"op": "details", "id": "b"}
            cmd.update(bad)
            (r,) = s.handle(cmd)
            self.assertEqual((r["ok"], r["error"]), (False, "bad_target"), bad)
        self.assertEqual(self.env.det.calls, [])

    def test_a_failing_gatherer_replies_failed(self):
        env = self.env
        s = env.sampler()

        def boom(*a, **kw):
            raise RuntimeError("x")

        env.det.process = boom
        (r,) = s.handle({"op": "details", "id": "a", "pid": 100, "start": 10100})
        self.assertEqual((r["t"], r["ok"], r["error"]), ("details", False, "failed"))

    def test_the_real_details_module_answers_for_a_fake_process(self):
        env = Env(self)
        env.m.add(100, "foot", cgroup=cg_app("app-Hyprland-foot-aaaa1111.scope"), cmd=["/usr/bin/foot"])
        env.clients = [{"pid": 100, "cls": "foot", "title": "t", "address": "1"}]
        env.tick("apps")
        s = env.sampler()
        (r,) = s.handle({"op": "details", "id": "d", "pid": 100, "start": 10100})
        self.assertEqual((r["t"], r["id"], r["kind"], r["ok"]), ("details", "d", "proc", True))
        self.assertEqual(r["name"], "foot")
        (r,) = s.handle({"op": "details", "id": "d", "pid": 100, "start": 5})
        self.assertEqual((r["ok"], r["error"]), (False, "gone"))
        (r,) = s.handle({"op": "details", "id": "e", "key": "app:foot"})
        self.assertEqual((r["kind"], r["ok"]), ("group", True))


class StartupOps(unittest.TestCase):
    def setUp(self):
        self.env = V2Env(self)
        self.s = self.env.sampler()
        self.st = self.env.st

    def test_each_op_maps_to_its_startup_call(self):
        s, st = self.s, self.st
        self.assertEqual(s.handle({"op": "unit_action", "id": "1", "unit": "goose-notes.service", "action": "stop", "now": True}),
                         [{"t": "result", "id": "1", "ok": True, "alive": []}])
        s.handle({"op": "unit_action", "id": "2", "unit": "x.timer", "action": "enable"})
        s.handle({"op": "unit_action", "id": "3", "unit": "sshd.service", "action": "start", "scope": "system"})
        s.handle({"op": "autostart_set", "id": "4", "key": "xdg:a.desktop", "enabled": False})
        s.handle({"op": "autostart_repair", "id": "5", "key": "xdg:bitwarden.desktop"})
        s.handle({"op": "stop_scope", "id": "6", "key": "hypr:wallpaper"})
        (j,) = s.handle({"op": "journal", "id": "7", "unit": "goose-notes.service"})
        self.assertEqual((j["t"], j["id"], j["lines"]), ("journal", "7", ["a"]))
        self.assertEqual(st.calls, [
            ("unit_action", "1", "goose-notes.service", "stop", True, "user"),
            ("unit_action", "2", "x.timer", "enable", False, "user"),
            ("unit_action", "3", "sshd.service", "start", False, "system"),
            ("autostart_set", "4", "xdg:a.desktop", False, False),
            ("autostart_repair", "5", "xdg:bitwarden.desktop"),
            ("stop_scope", "6", "hypr:wallpaper"),
            ("journal", "7", "goose-notes.service", "user"),
        ])

    def test_arguments_of_the_wrong_type_never_reach_startup(self):
        s, st = self.s, self.st
        bad = [
            {"op": "unit_action", "id": "a", "unit": 5, "action": "stop"},
            {"op": "unit_action", "id": "a", "unit": "x.service", "action": ["stop"]},
            {"op": "unit_action", "id": "a", "unit": "x.service", "action": "stop", "scope": "root"},
            {"op": "autostart_set", "id": "a", "key": "xdg:a.desktop", "enabled": "yes"},
            {"op": "autostart_set", "id": "a", "key": ["x"], "enabled": True},
            {"op": "autostart_repair", "id": "a"},
            {"op": "stop_scope", "id": "a", "key": 7},
        ]
        for cmd in bad:
            (r,) = s.handle(cmd)
            self.assertEqual((r["t"], r["ok"], r["error"]), ("result", False, "bad_target"), cmd)
        (r,) = s.handle({"op": "journal", "id": "a", "unit": None})
        self.assertEqual((r["t"], r["ok"], r["error"]), ("journal", False, "bad_target"))
        self.assertEqual(st.calls, [])

    def test_a_crashing_startup_replies_failed_and_the_sampler_lives(self):
        self.st.fail = True
        (r,) = self.s.handle({"op": "autostart_set", "id": "a", "key": "xdg:a.desktop", "enabled": True})
        self.assertEqual((r["t"], r["id"], r["ok"], r["error"]), ("result", "a", False, "failed"))

    def test_a_missing_startup_module_replies_failed(self):
        env = Env(self, here=str(env_empty_dir(self)))
        (r,) = env.sampler().handle({"op": "unit_action", "id": "a", "unit": "x.service", "action": "stop"})
        self.assertEqual((r["ok"], r["error"]), (False, "failed"))
        (r,) = env.sampler().handle({"op": "journal", "id": "b", "unit": "x.service"})
        self.assertEqual((r["t"], r["ok"]), ("journal", False))

    def test_a_write_asks_for_a_fresh_listing(self):
        s = self.s
        s.handle({"op": "view", "page": "startup"})
        s.side_messages()
        self.assertEqual(s.side_messages(), [])  # nothing due yet
        s.handle({"op": "autostart_set", "id": "a", "key": "xdg:a.desktop", "enabled": True})
        self.assertEqual([m["t"] for m in s.side_messages()], ["startup"])

    def test_the_guards_see_the_protected_units_of_a_fresh_scan(self):
        env = self.env
        env.m.add(500, "Hyprland", cgroup=cg_service("wayland-wm@hyprland.desktop.service"))
        s = self.s
        self.assertIsNone(s._proc_scan_time)  # the Startup pages do not scan on their own
        s.handle({"op": "unit_action", "id": "a", "unit": "x.service", "action": "stop"})
        units, own = s._prot_cache
        self.assertIn("wayland-wm@hyprland.desktop.service", units)
        self.assertEqual(own, cg_app("app-Hyprland-quickshell-aaaa1111.scope").split("/")[-1])

    def test_the_real_startup_module_is_built_with_the_samplers_hooks(self):
        env = Env(self)
        s = env.sampler()
        st = s._startup_obj()
        self.assertEqual(type(st).__name__, "Startup")
        self.assertIs(st.action_lock, s._restart_lock)
        env.m.add(500, "Hyprland", cgroup=cg_service("wayland-wm@hyprland.desktop.service"))
        s._refresh_protected()
        self.assertIn("wayland-wm@hyprland.desktop.service", st.protected_fn())

    def test_a_system_scope_unit_action_is_refused_by_the_real_module(self):
        env = Env(self)
        (r,) = env.sampler().handle({"op": "unit_action", "id": "a", "unit": "sshd.service", "action": "stop", "scope": "system"})
        self.assertEqual((r["ok"], r["error"]), (False, "needs_admin"))
        self.assertFalse([c for c in env.systemctl_calls if "stop" in c])


class SideMessages(unittest.TestCase):
    def setUp(self):
        self.env = V2Env(self)
        self.s = self.env.sampler()

    def test_only_the_startup_and_services_pages_get_them(self):
        s = self.s
        for page in ("apps", "processes", "performance"):
            s.handle({"op": "view", "page": page})
            self.assertEqual(s.side_messages(), [])
        self.assertEqual(self.env.st.calls, [])

    def test_entering_the_page_then_every_ten_seconds(self):
        env, s = self.env, self.s
        s.handle({"op": "view", "page": "startup"})
        (m,) = s.side_messages()
        self.assertEqual((m["t"], m["seq"]), ("startup", 1))
        self.assertEqual(s.side_messages(), [])
        env.clock.advance(9.0)
        self.assertEqual(s.side_messages(), [])
        env.clock.advance(1.5)
        (m,) = s.side_messages()
        self.assertEqual(m["seq"], 2)

    def test_a_busy_action_lock_does_not_hold_up_the_listing(self):
        # TM-29: a listing only reads; the lock serialises writes (a hung systemctl must not freeze the page)
        env, s = self.env, self.s
        s.handle({"op": "view", "page": "startup"})
        got = []
        with env.st.action_lock:
            th = threading.Thread(target=lambda: got.extend(s.side_messages()), daemon=True)
            th.start()
            th.join(5)
            self.assertFalse(th.is_alive(), "the listing waited for the action lock")
        self.assertEqual([m["t"] for m in got], ["startup"])

    def test_the_slow_inventory_is_refreshed_on_entry_and_after_a_write_only(self):
        # TM-34: the 10 s refresh keeps the backend's cached inventory
        env, s = self.env, self.s
        s.handle({"op": "view", "page": "startup"})
        s.side_messages()
        self.assertEqual(env.st.calls[:2], [("invalidate",), ("startup", 1)])
        env.st.calls.clear()
        env.clock.advance(11)
        s.side_messages()
        self.assertEqual(env.st.calls, [("startup", 2)], "a plain refresh invalidates nothing")
        env.st.calls.clear()
        s.handle({"op": "autostart_set", "id": "a", "key": "xdg:a.desktop", "enabled": True})
        env.st.calls.clear()
        s.side_messages()
        self.assertEqual(env.st.calls, [("invalidate",), ("startup", 3)])
        env.st.calls.clear()
        s.handle({"op": "view", "page": "services", "scope": "user"})
        s.side_messages()
        self.assertEqual(env.st.calls[0], ("invalidate",))

    def test_services_follow_the_scope(self):
        env, s = self.env, self.s
        s.handle({"op": "view", "page": "services", "scope": "user"})
        (m,) = s.side_messages()
        self.assertEqual((m["t"], m["scope"]), ("services", "user"))
        s.handle({"op": "view", "page": "services", "scope": "system"})
        (m,) = s.side_messages()  # a scope change is due at once
        self.assertEqual(m["scope"], "system")
        s.handle({"op": "view", "page": "startup"})
        (m,) = s.side_messages()
        self.assertEqual(m["t"], "startup")

    def test_leaving_and_coming_back_sends_at_once(self):
        env, s = self.env, self.s
        s.handle({"op": "view", "page": "startup"})
        s.side_messages()
        s.handle({"op": "view", "page": "apps"})
        s.side_messages()
        s.handle({"op": "view", "page": "startup"})
        self.assertEqual(len(s.side_messages()), 1)

    def test_a_failing_listing_does_not_wedge_the_page(self):
        env, s = self.env, self.s
        s.handle({"op": "view", "page": "startup"})

        def boom(seq=0):
            raise RuntimeError("systemctl hung")

        env.st.startup_message = boom
        self.assertEqual(s.side_messages(), [])
        self.assertFalse(s._side_busy)
        env.clock.advance(11)
        env.st.startup_message = lambda seq=0: {"t": "startup", "seq": seq, "boot": {}, "items": []}
        self.assertEqual(len(s.side_messages()), 1)

    def test_in_the_app_the_listing_is_built_on_a_worker_thread(self):
        env, s = self.env, self.s
        env.cfg.async_restart = True
        got = []
        s.emit = got.append
        s.handle({"op": "view", "page": "startup"})
        gate = threading.Event()
        real = env.st.startup_message

        def slow(seq=0):
            gate.wait(5)
            return real(seq)

        env.st.startup_message = slow
        self.assertEqual(s.side_messages(), [])  # returned at once: the tick is not held up
        self.assertTrue(s._side_busy)
        env.clock.advance(11)
        self.assertEqual(s.side_messages(), [])  # one listing at a time
        gate.set()
        for _ in range(100):
            if got:
                break
            time.sleep(0.02)
        self.assertEqual([m["t"] for m in got], ["startup"])
        self.assertFalse(s._side_busy)

    def test_in_the_app_a_write_is_answered_from_a_worker_thread(self):
        env, s = self.env, self.s
        env.cfg.async_restart = True
        got = []
        s.emit = got.append
        gate = threading.Event()
        real = env.st.unit_action

        def slow(rid, unit, action, now=False, scope="user"):
            gate.wait(5)
            return real(rid, unit, action, now, scope)

        env.st.unit_action = slow
        self.assertEqual(s.handle({"op": "unit_action", "id": "a", "unit": "x.service", "action": "stop"}), [])
        gate.set()
        for _ in range(100):
            if got:
                break
            time.sleep(0.02)
        self.assertEqual([(m["t"], m["id"], m["ok"]) for m in got], [("result", "a", True)])

    def test_the_serve_loop_streams_the_startup_page(self):
        env = self.env
        env.cfg.async_restart = True
        env.cfg.clock = time.monotonic
        env.cfg.sleep = time.sleep
        s = env.sampler()
        r_in, w_in = os.pipe()
        out = []
        th = threading.Thread(target=s.serve, args=(r_in, out.append))
        th.start()
        try:
            os.write(w_in, b'{"op":"view","page":"startup","interval":250}\n')
            time.sleep(0.9)
            os.write(w_in, b'{"op":"view","page":"services","scope":"system"}\n')
            time.sleep(0.9)
        finally:
            os.close(w_in)
            th.join(10)
            os.close(r_in)
        msgs = [json.loads(x) for x in out]
        kinds = [m["t"] for m in msgs]
        self.assertEqual(kinds[0], "hello")
        self.assertIn("startup", kinds)
        self.assertIn("services", kinds)
        self.assertEqual([m["scope"] for m in msgs if m["t"] == "services"][0], "system")
        self.assertEqual(kinds.count("startup"), 1)  # not every tick
        self.assertGreaterEqual(kinds.count("tick"), 3)
        self.assertEqual(env.net.calls, [])  # a Startup page samples no devices


class Helpers(unittest.TestCase):
    def test_clean_text_removes_control_and_bidi(self):
        self.assertEqual(sm.clean_text("a\x00b\x1b[0mc‮d⁦e\x7ff"), "a b [0mc d e f")
        self.assertEqual(sm.clean_text("x" * 500, 10), "x" * 10)
        self.assertEqual(sm.clean_text(None), "")

    def test_range_lists(self):
        self.assertEqual(sm.parse_range_list("0-3,8,10-11\n"), [0, 1, 2, 3, 8, 10, 11])
        self.assertEqual(sm.parse_range_list("junk"), [])
        self.assertEqual(sm.parse_range_list(""), [])

    def test_python_script_detection(self):
        self.assertEqual(sm.python_script(["/usr/bin/python3", "-I", "-B", "/a/b/x.py", "arg"]), "x.py")
        self.assertEqual(sm.python_script(["python", "-m", "http.server"]), "http.server")
        self.assertEqual(sm.python_script(["python3", "-c", "print(1)"]), "")
        self.assertEqual(sm.python_script(["python3", "-W", "ignore", "t.py"]), "t.py")
        self.assertEqual(sm.python_script(["bash", "x.sh"]), "")

    def test_the_sampler_is_stdlib_only(self):
        text = SAMPLER.read_text()
        imported = set()
        for line in text.splitlines():
            line = line.strip()
            if line.startswith("import "):
                imported.update(x.strip().split(" ")[0].split(".")[0] for x in line[7:].split(","))
            elif line.startswith("from ") and " import " in line:
                imported.add(line.split()[1].split(".")[0])
        self.assertLessEqual(imported, set(sys.stdlib_module_names))
        self.assertTrue(text.startswith("#!/usr/bin/python3 -I\n"))

    def test_runs_as_a_normal_module_without_side_effects(self):
        # importing the module must not start threads or touch stdout
        self.assertTrue(hasattr(sm, "Sampler"))
        self.assertEqual(sm.SIGNALS["TERM"], signal.SIGTERM)


if __name__ == "__main__":
    unittest.main()
