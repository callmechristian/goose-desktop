"""Per-process GPU numbers (home/.local/lib/goose-taskmanager/gpuprocs.py).

Everything runs against fake /proc and /sys trees in a temporary folder and a
fake NVML api, so no GPU is ever touched.

    python3 -m unittest tests.test_taskmanager_gpuprocs -v
"""
import ctypes
import importlib.util
import os
from pathlib import Path
import shutil
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
MODULE = ROOT / "home/.local/lib/goose-taskmanager/gpuprocs.py"
_spec = importlib.util.spec_from_file_location("goose_taskmanager_gpuprocs", MODULE)
gp = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(gp)

ME = os.getuid()
IGPU = "0000:00:02.0"
DGPU = "0000:01:00.0"

PCI_IDS = """\
# fake pci.ids
1002  Advanced Micro Devices, Inc. [AMD/ATI]
\t73bf  Navi 21 [Radeon RX 6800/6800 XT / 6900 XT]
10de  NVIDIA Corporation
\t28e0  AD107M [GeForce RTX 4060 Max-Q / Mobile]
\t\t1043 1234  Some subsystem
\t28e1  AD107M [GeForce RTX 4050 Max-Q / Mobile]
8086  Intel Corporation
\ta7a8  Raptor Lake-UP3 [UHD Graphics]
\ta780  Raptor Lake-S GT1 [UHD Graphics 770]
C 03  Display controller
"""


class FakeClock:
    def __init__(self):
        self.t = 1000.0

    def __call__(self):
        return self.t

    def advance(self, s):
        self.t += s


def fdinfo(client, ns, pdev=IGPU, driver="i915", resident_kib=0, extra=""):
    return (
        "pos:\t0\nflags:\t02100002\nmnt_id:\t39\nino:\t902\n"
        "drm-driver:\t%s\ndrm-client-id:\t%d\ndrm-pdev:\t%s\n"
        "drm-total-system0:\t%d KiB\ndrm-resident-system0:\t%d KiB\n"
        "drm-resident-stolen-system0:\t99 KiB\n"
        "drm-engine-render:\t%d ns\ndrm-engine-copy:\t0 ns\ndrm-engine-video:\t%d ns\n"
        "drm-engine-capacity-video:\t2\ndrm-engine-video-enhance:\t0 ns\n%s"
        % (driver, client, pdev, resident_kib, resident_kib, ns[0], ns[1] if len(ns) > 1 else 0, extra)
    )


class Machine:
    def __init__(self, base):
        self.base = Path(base)
        self.proc = self.base / "proc"
        self.sys = self.base / "sys"
        self.proc.mkdir()
        self.add_pci(IGPU, "0x8086", "0xa7a8", "active")
        self.add_pci(DGPU, "0x10de", "0x28e0", "active")
        (self.base / "pci.ids").write_text(PCI_IDS)

    def add_pci(self, addr, vendor, device, status):
        d = self.sys / "bus/pci/devices" / addr
        (d / "power").mkdir(parents=True, exist_ok=True)
        (d / "vendor").write_text(vendor + "\n")
        (d / "device").write_text(device + "\n")
        (d / "power/runtime_status").write_text(status + "\n")

    def status(self, addr, status):
        (self.sys / "bus/pci/devices" / addr / "power/runtime_status").write_text(status + "\n")

    def gpus(self):
        return [
            {"id": "intel", "name": "Intel Graphics", "kind": "igpu", "addr": IGPU, "vendor": "intel", "dir": str(self.sys / "bus/pci/devices" / IGPU)},
            {"id": "nvidia0", "name": "NVIDIA GPU", "kind": "dgpu", "addr": DGPU, "vendor": "nvidia", "dir": str(self.sys / "bus/pci/devices" / DGPU)},
        ]

    def add_proc(self, pid, drm_fds=None, other_fds=0):
        """drm_fds: {fd: fdinfo text}."""
        d = self.proc / str(pid)
        (d / "fd").mkdir(parents=True)
        (d / "fdinfo").mkdir()
        for fd, text in (drm_fds or {}).items():
            os.symlink("/dev/dri/renderD128", d / "fd" / str(fd))
            (d / "fdinfo" / str(fd)).write_text(text)
        for i in range(other_fds):
            os.symlink("/dev/null", d / "fd" / str(100 + i))
            (d / "fdinfo" / str(100 + i)).write_text("pos:\t0\nflags:\t0\n")

    def set_fdinfo(self, pid, fd, text):
        (self.proc / str(pid) / "fdinfo" / str(fd)).write_text(text)

    def add_drm_fd(self, pid, fd, text):
        os.symlink("/dev/dri/renderD129", self.proc / str(pid) / "fd" / str(fd))
        self.set_fdinfo(pid, fd, text)

    def remove_proc(self, pid):
        shutil.rmtree(self.proc / str(pid))


class FakeApi:
    """Stands in for NvmlProcApi."""

    def __init__(self):
        self.util_calls = []
        self.running_calls = 0
        self.samples = []  # next utilization samples
        self.vram = {}
        self.fail = None

    def utilization(self, addr, last_ts):
        self.util_calls.append((addr, last_ts))
        if self.fail:
            raise OSError(self.fail)
        s, self.samples = self.samples, []
        return s, max([last_ts] + [x[1] for x in s])

    def running(self, addr):
        self.running_calls += 1
        return dict(self.vram)


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="tm-gpuprocs-")
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.m = Machine(self.tmp)
        self.clock = FakeClock()

    def make(self, api=None, **kw):
        self.api = api or FakeApi()
        kw.setdefault("vram_period", 1)
        return gp.GpuProcs(self.m.gpus(), proc=str(self.m.proc), sys_root=str(self.m.sys), uid=ME,
                           clock=self.clock, nvml_api=lambda: self.api, **kw)


class TestStructs(unittest.TestCase):
    def test_sizes(self):
        self.assertEqual(ctypes.sizeof(gp._ProcInfo), 24)  # pid, usedGpuMemory, two instance ids
        self.assertEqual(ctypes.sizeof(gp._ProcUtil), 32)  # pid, timeStamp, sm, mem, enc, dec
        self.assertEqual([f for f, _t in gp._ProcUtil._fields_], ["pid", "timeStamp", "smUtil", "memUtil", "encUtil", "decUtil"])


class FakeLib:
    """A fake libnvidia-ml: fills the caller's ctypes arrays like NVML does."""

    def __init__(self):
        self.calls = []
        self.util_rows = []
        self.graphics = []
        self.compute = []
        self.util_rc = 0

    def nvmlDeviceGetProcessUtilization(self, h, arr, n, last):
        self.calls.append(("util", n._obj.value, last.value))
        if self.util_rc:
            return self.util_rc
        if n._obj.value < len(self.util_rows):
            n._obj.value = len(self.util_rows)
            return gp.NVML_ERROR_INSUFFICIENT_SIZE
        out = [r for r in self.util_rows if r[1] > last.value]
        for i, (pid, ts, sm, mem, enc, dec) in enumerate(out):
            arr[i].pid, arr[i].timeStamp, arr[i].smUtil, arr[i].memUtil, arr[i].encUtil, arr[i].decUtil = pid, ts, sm, mem, enc, dec
        n._obj.value = len(out)
        return 0

    def _fill(self, name, rows, n, arr):
        self.calls.append((name, n._obj.value))
        if n._obj.value < len(rows):
            n._obj.value = len(rows)
            return gp.NVML_ERROR_INSUFFICIENT_SIZE
        for i, (pid, used) in enumerate(rows):
            arr[i].pid, arr[i].usedGpuMemory = pid, used
        n._obj.value = len(rows)
        return 0

    def nvmlDeviceGetGraphicsRunningProcesses_v3(self, h, n, arr):
        return self._fill("graphics", self.graphics, n, arr)

    def nvmlDeviceGetComputeRunningProcesses_v3(self, h, n, arr):
        return self._fill("compute", self.compute, n, arr)


class TestNvmlApi(unittest.TestCase):
    def setUp(self):
        self.lib = FakeLib()
        self.api = gp.NvmlProcApi(self.lib, lambda addr: ctypes.c_void_p(1))

    def test_utilization_is_one_call_and_passes_a_64_bit_timestamp(self):
        big = 2 ** 40 + 5  # would be truncated by a c_int
        self.lib.util_rows = [(10, big, 78, 17, 0, 0), (11, big + 1, 1, 0, 5, 2)]
        samples, newest = self.api.utilization("x", 0)
        self.assertEqual(len(self.lib.calls), 1)
        self.assertEqual(samples[0], (10, big, 78, 17, 0, 0))
        self.assertEqual(newest, big + 1)
        samples, newest2 = self.api.utilization("x", newest)
        self.assertEqual((samples, newest2), ([], newest))
        self.assertEqual(self.lib.calls[-1][2], newest)  # lastSeenTimeStamp reached the library intact

    def test_utilization_grows_its_buffer_on_insufficient_size(self):
        self.lib.util_rows = [(i, 5, 1, 1, 1, 1) for i in range(100)]
        samples, _n = self.api.utilization("x", 0)
        self.assertEqual(len(samples), 100)
        self.assertEqual([c[0] for c in self.lib.calls], ["util", "util"])

    def test_not_found_means_no_new_samples_and_other_errors_raise(self):
        self.lib.util_rc = gp.NVML_ERROR_NOT_FOUND
        self.assertEqual(self.api.utilization("x", 7), ([], 7))
        self.lib.util_rc = 3
        with self.assertRaises(OSError):
            self.api.utilization("x", 7)

    def test_running_unites_graphics_and_compute_with_max_and_only_uses_v3(self):
        self.lib.graphics = [(4562, 4562 << 20), (1909, 2 << 20)]
        self.lib.compute = [(4562, 4000 << 20), (77, 5 << 20)]
        out = self.api.running("x")
        self.assertEqual(out, {4562: 4562 << 20, 1909: 2 << 20, 77: 5 << 20})
        self.assertEqual({c[0] for c in self.lib.calls}, {"graphics", "compute"})

    def test_running_not_available_value_is_zero_not_garbage(self):
        self.lib.graphics = [(5, gp.NVML_VALUE_NOT_AVAILABLE)]
        self.assertEqual(self.api.running("x"), {5: 0})

    def test_running_without_v3_symbols_raises(self):
        class Old:
            pass

        api = gp.NvmlProcApi(Old(), lambda a: None)
        with self.assertRaises(OSError):
            api.running("x")


class TestNames(Base):
    def test_lookup_and_pretty(self):
        ids = str(self.m.base / "pci.ids")
        self.assertEqual(gp.pci_lookup("0x10de", "0x28e0", ids), "NVIDIA GeForce RTX 4060 Max-Q / Mobile")
        self.assertEqual(gp.pci_lookup("0x8086", "0xa7a8", ids), "Intel UHD Graphics")
        self.assertEqual(gp.pci_lookup("0x1002", "0x73bf", ids), "AMD Radeon RX 6800/6800 XT / 6900 XT")
        self.assertEqual(gp.pci_lookup("0x10de", "0xffff", ids), "")  # not in this vendor block
        self.assertEqual(gp.pci_lookup("0x10de", "0xa7a8", ids), "")  # another vendor's id
        self.assertEqual(gp.pci_lookup("0x1234", "0x28e0", ids), "")
        self.assertEqual(gp.pci_lookup("0x10de", "0x28e0", str(self.m.base / "missing")), "")
        self.assertEqual(gp.pci_lookup("zz", "0x28e0", ids), "")

    def test_names_while_asleep_then_one_upgrade_from_nvml(self):
        self.m.status(DGPU, "suspended")
        names = gp.GpuNames(self.m.gpus(), sys_root=str(self.m.sys), pci_ids=str(self.m.base / "pci.ids"))
        self.assertEqual(names.name("nvidia0"), "NVIDIA GeForce RTX 4060 Max-Q / Mobile")
        self.assertEqual(names.name("intel"), "Intel UHD Graphics")
        self.assertIsNone(names.upgrade("nvidia0", ""))
        self.assertEqual(names.upgrade("nvidia0", "NVIDIA GeForce RTX 4060 Laptop GPU"), "NVIDIA GeForce RTX 4060 Laptop GPU")
        self.assertEqual(names.name("nvidia0"), "NVIDIA GeForce RTX 4060 Laptop GPU")
        self.assertIsNone(names.upgrade("nvidia0", "NVIDIA GeForce RTX 4060 Laptop GPU"))  # only once
        self.assertIsNone(names.upgrade("nvidia0", "something else"))

    def test_upgrade_with_the_same_name_is_not_news(self):
        names = gp.GpuNames(self.m.gpus(), sys_root=str(self.m.sys), pci_ids=str(self.m.base / "pci.ids"))
        self.assertIsNone(names.upgrade("intel", "Intel UHD Graphics"))

    def test_unknown_device_keeps_the_generic_name(self):
        names = gp.GpuNames(self.m.gpus(), sys_root=str(self.m.sys), pci_ids=str(self.m.base / "missing"))
        self.assertEqual(names.name("nvidia0"), "NVIDIA GPU")


class TestFdinfoParsing(unittest.TestCase):
    def test_i915_text(self):
        kv = gp.parse_fdinfo(fdinfo(33, (1500, 0), resident_kib=8896))
        self.assertEqual(kv["drm-client-id"], "33")
        eng = gp.fdinfo_engines(kv)
        self.assertEqual(eng["render"], ("ns", 1500, 1))
        self.assertEqual(eng["video"], ("ns", 0, 2))  # capacity 2
        self.assertNotIn("capacity-video", eng)
        self.assertEqual(gp.fdinfo_resident(kv), 8896 * 1024)  # system0 only, not stolen

    def test_not_a_drm_client(self):
        self.assertIsNone(gp.parse_fdinfo("pos:\t0\nflags:\t02\n"))

    def test_xe_cycles_and_vram(self):
        text = ("drm-driver:\txe\ndrm-client-id:\t5\ndrm-pdev:\t0000:03:00.0\n"
                "drm-resident-vram0:\t2 MiB\ndrm-resident-gtt:\t999 MiB\n"
                "drm-cycles-rcs:\t300\ndrm-total-cycles-rcs:\t1000\n")
        kv = gp.parse_fdinfo(text)
        self.assertEqual(gp.fdinfo_engines(kv), {"render": ("cycles", 300, 1000)})
        self.assertEqual(gp.fdinfo_resident(kv), 2 * 1024 * 1024)

    def test_amdgpu_memory_fallback(self):
        kv = gp.parse_fdinfo("drm-driver:\tamdgpu\ndrm-client-id:\t1\ndrm-memory-vram:\t10 KiB\ndrm-engine-gfx:\t5 ns\n")
        self.assertEqual(gp.fdinfo_resident(kv), 10240)
        self.assertIn("gfx", gp.fdinfo_engines(kv))

    def test_sizes(self):
        self.assertEqual(gp.parse_size("4 KiB"), 4096)
        self.assertEqual(gp.parse_size("7"), 7)
        self.assertIsNone(gp.parse_size("7 furlongs"))
        self.assertIsNone(gp.parse_size(""))


class TestFdinfoSampling(Base):
    def sample(self, gp_, pids, **kw):
        return gp_.sample(pids, nvidia=False, **kw)

    def test_percent_from_the_delta_and_vram_from_resident(self):
        self.m.add_proc(100, {5: fdinfo(33, (0,), resident_kib=1000)})
        g = self.make()
        out = self.sample(g, {100: 1})
        self.assertNotIn("gpu", out[100])  # no previous reading: unknown, never a guess
        self.assertEqual(out[100]["vram"], 1000 * 1024)
        self.clock.advance(2.0)
        self.m.set_fdinfo(100, 5, fdinfo(33, (400_000_000,), resident_kib=1000))  # 0.4 s of render in 2 s
        out = self.sample(g, {100: 1})
        self.assertEqual(out[100]["gpu"], 20.0)
        self.assertEqual(out[100]["gpu_dev"], "Intel Graphics")
        self.assertEqual(out[100]["devs"][0]["engines"]["render"], 20.0)

    def test_max_across_engines_and_capacity(self):
        self.m.add_proc(100, {5: fdinfo(33, (0, 0))})
        g = self.make()
        self.sample(g, {100: 1})
        self.clock.advance(1.0)
        # video has two units: 1 s of busy time is 50%
        self.m.set_fdinfo(100, 5, fdinfo(33, (100_000_000, 1_000_000_000)))
        out = self.sample(g, {100: 1})
        self.assertEqual(out[100]["devs"][0]["engines"]["video"], 50.0)
        self.assertEqual(out[100]["gpu"], 50.0)

    def test_percent_is_clamped(self):
        self.m.add_proc(100, {5: fdinfo(33, (0,))})
        g = self.make()
        self.sample(g, {100: 1})
        self.clock.advance(1.0)
        self.m.set_fdinfo(100, 5, fdinfo(33, (9_000_000_000,)))
        self.assertEqual(self.sample(g, {100: 1})[100]["gpu"], 100.0)

    def test_inherited_client_counts_once_for_the_lowest_pid(self):
        text = fdinfo(33, (0,), resident_kib=64)
        self.m.add_proc(200, {7: text})  # a forked child that kept the fd
        self.m.add_proc(100, {5: text})
        g = self.make()
        out = self.sample(g, {200: 1, 100: 1})
        self.assertIn(100, out)
        self.assertNotIn(200, out)
        self.assertEqual(out[100]["vram"], 64 * 1024)

    def test_an_inherited_copy_is_not_read_again_and_takes_over_when_the_owner_exits(self):
        text = fdinfo(33, (0,), resident_kib=64)
        self.m.add_proc(100, {5: text})
        self.m.add_proc(200, {7: text})
        g = self.make(rescan_slices=1000)
        self.sample(g, {100: 1, 200: 1})
        reads = g.stats["fdinfo_reads"]
        self.sample(g, {100: 1, 200: 1})
        self.assertEqual(g.stats["fdinfo_reads"] - reads, 1)  # one read for the two holders
        self.m.remove_proc(100)
        out = self.sample(g, {100: 1, 200: 1})
        self.assertEqual(set(out), {200})  # the copy is the owner now
        self.assertEqual(out[200]["vram"], 64 * 1024)

    def test_same_client_id_on_two_devices_is_two_clients(self):
        self.m.add_proc(100, {5: fdinfo(33, (0,), pdev=IGPU), 6: fdinfo(33, (0,), pdev="0000:03:00.0")})
        g = self.make()
        out = self.sample(g, {100: 1})
        self.assertEqual(len(out[100]["devs"]), 2)

    def test_two_clients_of_one_process_on_one_device_merge(self):
        self.m.add_proc(100, {5: fdinfo(33, (0,), resident_kib=10), 6: fdinfo(34, (0,), resident_kib=20)})
        g = self.make()
        out = self.sample(g, {100: 1})
        self.assertEqual(len(out[100]["devs"]), 1)
        self.assertEqual(out[100]["vram"], 30 * 1024)

    def test_other_users_processes_are_never_scanned(self):
        self.m.add_proc(100, {5: fdinfo(33, (0,))})
        g = gp.GpuProcs(self.m.gpus(), proc=str(self.m.proc), sys_root=str(self.m.sys), uid=ME + 1, clock=self.clock)
        self.assertEqual(g.sample({100: 1}, nvidia=False), {})
        self.assertEqual(g.stats["fdinfo_reads"], 0)
        scans = g.stats["scans"]
        g.sample({100: 1}, nvidia=False)
        self.assertEqual(g.stats["scans"], scans)  # remembered, not stat'ed again

    def test_new_pid_scanned_once_known_pids_in_slices(self):
        for pid in range(100, 140):
            self.m.add_proc(pid, {5: fdinfo(pid, (0,))}, other_fds=3)
        g = self.make(rescan_slices=20)
        pids = {p: 1 for p in range(100, 140)}
        self.sample(g, pids)
        self.assertEqual(g.stats["scans"], 40)
        before = g.stats["scans"]
        self.sample(g, pids)
        self.assertEqual(g.stats["scans"] - before, 2)  # 40 known pids / 20 slices
        for _ in range(19):
            self.sample(g, pids)
        total = g.stats["scans"] - 40
        self.assertEqual(total, 40)  # every pid rescanned once in 20 samples, nothing twice

    def test_a_late_opened_render_node_is_found_within_a_cycle(self):
        self.m.add_proc(100, {}, other_fds=2)
        g = self.make(rescan_slices=4)
        out = self.sample(g, {100: 1})
        self.assertEqual(out, {})
        self.m.add_drm_fd(100, 9, fdinfo(50, (0,), resident_kib=5))
        found = None
        for i in range(4):
            out = self.sample(g, {100: 1})
            if 100 in out:
                found = i
                break
        self.assertIsNotNone(found)
        self.assertEqual(out[100]["vram"], 5 * 1024)

    def test_reused_pid_with_a_new_start_is_rescanned_at_once(self):
        self.m.add_proc(100, {5: fdinfo(33, (0,), resident_kib=1)})
        g = self.make(rescan_slices=1000)
        self.sample(g, {100: 1})
        self.m.set_fdinfo(100, 5, fdinfo(77, (0,), resident_kib=2))
        out = self.sample(g, {100: 2})  # same pid, other start
        self.assertEqual(out[100]["vram"], 2 * 1024)

    def test_exited_pid_and_closed_fd_drop_out(self):
        self.m.add_proc(100, {5: fdinfo(33, (0,))})
        self.m.add_proc(101, {5: fdinfo(34, (0,))})
        g = self.make()
        self.assertEqual(set(self.sample(g, {100: 1, 101: 1})), {100, 101})
        self.m.remove_proc(101)
        self.assertEqual(set(self.sample(g, {100: 1, 101: 1})), {100})  # still listed but unreadable
        self.assertEqual(set(self.sample(g, {100: 1})), {100})
        self.assertNotIn(101, g._fds)

    def test_fd_number_reused_for_a_plain_file_is_dropped(self):
        self.m.add_proc(100, {5: fdinfo(33, (0,))})
        g = self.make()
        self.sample(g, {100: 1})
        self.m.set_fdinfo(100, 5, "pos:\t0\nflags:\t0\n")
        self.assertEqual(self.sample(g, {100: 1}), {})
        self.assertEqual(g._fds[100]["fds"], {})

    def test_a_suspended_device_is_not_read(self):
        self.m.add_proc(100, {5: fdinfo(33, (0,))})
        g = self.make()
        self.sample(g, {100: 1})
        reads = g.stats["fdinfo_reads"]
        self.m.status(IGPU, "suspended")
        self.clock.advance(1)
        self.assertEqual(self.sample(g, {100: 1}), {})
        self.assertEqual(g.stats["fdinfo_reads"], reads)  # never touched
        self.m.status(IGPU, "active")
        self.clock.advance(1)
        out = self.sample(g, {100: 1})
        self.assertNotIn("gpu", out[100])  # the gap is not a delta
        self.clock.advance(1)
        self.assertIn("gpu", self.sample(g, {100: 1})[100])

    def test_cost_per_sample_reads_only_cached_fds(self):
        for pid in range(100, 120):
            self.m.add_proc(pid, {5: fdinfo(pid, (0,))}, other_fds=30)
        g = self.make(rescan_slices=1000)
        pids = {p: 1 for p in range(100, 120)}
        self.sample(g, pids)
        reads = g.stats["fdinfo_reads"]
        self.sample(g, pids)
        self.assertEqual(g.stats["fdinfo_reads"] - reads, 20)  # one per drm fd, none of the 600 others

    def test_xe_cycles_percent(self):
        def xe(c, total):
            return ("drm-driver:\txe\ndrm-client-id:\t5\ndrm-pdev:\t%s\ndrm-cycles-rcs:\t%d\ndrm-total-cycles-rcs:\t%d\n" % (IGPU, c, total))

        self.m.add_proc(100, {5: xe(0, 0)})
        g = self.make()
        self.sample(g, {100: 1})
        self.clock.advance(1)
        self.m.set_fdinfo(100, 5, xe(250, 1000))
        self.assertEqual(self.sample(g, {100: 1})[100]["gpu"], 25.0)


class TestNvidiaSampling(Base):
    def test_never_queried_unless_active(self):
        for status in ("suspended", "suspending", "resuming", ""):
            if status:
                self.m.status(DGPU, status)
            else:
                (self.m.sys / "bus/pci/devices" / DGPU / "power/runtime_status").unlink()
            g = self.make()
            self.api.samples = [(10, 5, 90, 1, 0, 0)]
            self.assertEqual(g.sample({10: 1}, fdinfo=False), {}, status)
            self.assertEqual(self.api.util_calls, [])
            self.assertEqual(self.api.running_calls, 0)

    def test_unknown_state_can_be_allowed_for_cards_without_runtime_pm(self):
        (self.m.sys / "bus/pci/devices" / DGPU / "power/runtime_status").unlink()
        g = self.make(nvml_gate_unknown=True)
        self.api.samples = [(10, 5, 90, 1, 0, 0)]
        self.assertEqual(g.sample({10: 1}, fdinfo=False)[10]["gpu"], 90.0)

    def test_active_gives_gpu_vram_and_device(self):
        g = self.make()
        self.api.samples = [(140814, 100, 78, 17, 0, 0), (140814, 90, 50, 10, 0, 0), (1909, 100, 1, 0, 0, 0)]
        self.api.vram = {140814: 4562 << 20, 1909: 2 << 20}
        out = g.sample({}, fdinfo=False)
        self.assertEqual(out[140814]["gpu"], 78.0)  # the newest sample of the pid
        self.assertEqual(out[140814]["gpu_dev"], "NVIDIA GPU")
        self.assertEqual(out[140814]["vram"], 4562 << 20)
        self.assertEqual(out[140814]["devs"][0]["engines"], {"render": 78.0, "encode": 0.0, "decode": 0.0})
        self.assertEqual(out[140814]["devs"][0]["mem_util"], 17.0)
        self.assertEqual(out[1909]["gpu"], 1.0)

    def test_gpu_is_max_of_sm_enc_dec(self):
        g = self.make()
        self.api.samples = [(7, 5, 10, 90, 40, 60)]
        self.assertEqual(g.sample({}, fdinfo=False)[7]["gpu"], 60.0)

    def test_last_seen_timestamp_is_persisted_and_reset_on_sleep(self):
        g = self.make()
        self.api.samples = [(7, 500, 10, 0, 0, 0)]
        g.sample({}, fdinfo=False)
        self.clock.advance(1)
        g.sample({}, fdinfo=False)
        self.assertEqual([c[1] for c in self.api.util_calls], [0, 500])
        self.m.status(DGPU, "suspended")
        g.sample({}, fdinfo=False)
        self.m.status(DGPU, "active")
        g.sample({}, fdinfo=False)
        self.assertEqual(self.api.util_calls[-1][1], 0)  # fresh after a wake

    def test_a_pid_without_a_new_sample_holds_then_goes_to_zero_if_it_still_holds_vram(self):
        g = self.make(hold_s=2.0)
        self.api.vram = {7: 100}
        self.api.samples = [(7, 5, 80, 0, 0, 0)]
        self.assertEqual(g.sample({}, fdinfo=False)[7]["gpu"], 80.0)
        self.clock.advance(1.0)
        self.assertEqual(g.sample({}, fdinfo=False)[7]["gpu"], 80.0)  # a missed window, last value kept
        self.clock.advance(1.5)
        out = g.sample({}, fdinfo=False)
        self.assertEqual(out[7]["gpu"], 0.0)
        self.assertEqual(out[7]["vram"], 100)

    def test_a_tick_without_a_query_answers_from_the_last_one(self):
        g = self.make(hold_s=3.0)
        self.api.vram = {7: 100}
        self.api.samples = [(7, 5, 80, 0, 0, 0)]
        first = g.sample({}, fdinfo=False)
        self.clock.advance(1.0)
        again = g.sample({}, fdinfo=False, nvidia_query=False)
        self.assertEqual(again[7]["gpu"], 80.0)
        self.assertEqual(again[7]["vram"], 100)
        self.assertEqual(len(self.api.util_calls), 1)  # no NVML call
        self.assertEqual(self.api.running_calls, 1)
        self.clock.advance(1.0)
        self.api.samples = [(7, 9, 20, 0, 0, 0)]
        self.assertEqual(g.sample({}, fdinfo=False)[7]["gpu"], 20.0)
        self.assertEqual([c[1] for c in self.api.util_calls], [0, 5])  # the timestamp carried over
        self.assertEqual(first[7]["gpu"], 80.0)

    def test_without_a_first_query_the_flag_still_queries(self):
        g = self.make()
        self.api.samples = [(7, 5, 80, 0, 0, 0)]
        self.assertEqual(g.sample({}, fdinfo=False, nvidia_query=False)[7]["gpu"], 80.0)
        self.assertEqual(len(self.api.util_calls), 1)

    def test_a_pid_with_no_gpu_activity_at_all_is_absent(self):
        g = self.make()
        self.api.samples = [(7, 5, 80, 0, 0, 0)]
        g.sample({}, fdinfo=False)
        self.clock.advance(5)
        self.assertEqual(g.sample({}, fdinfo=False), {})

    def test_vram_without_utilisation_samples_is_idle_not_unknown(self):
        g = self.make()
        self.api.vram = {9: 1 << 20}
        out = g.sample({}, fdinfo=False)
        self.assertEqual(out[9]["gpu"], 0.0)

    def test_vram_list_is_queried_every_vram_period_samples(self):
        g = self.make(vram_period=2)
        self.api.vram = {9: 1}
        for _ in range(4):
            self.clock.advance(1)
            g.sample({}, fdinfo=False)
        self.assertEqual(self.api.running_calls, 2)
        self.assertEqual(len(self.api.util_calls), 4)

    def test_failure_backs_off_for_a_minute_and_reports_once(self):
        g = self.make()
        self.api.fail = "boom"
        self.assertEqual(g.sample({}, fdinfo=False), {})
        self.assertEqual(len(g.take_errors()), 1)
        self.clock.advance(30)
        g.sample({}, fdinfo=False)
        self.assertEqual(len(self.api.util_calls), 1)
        self.clock.advance(31)
        self.api.fail = None
        self.api.samples = [(7, 5, 3, 0, 0, 0)]
        self.assertEqual(g.sample({}, fdinfo=False)[7]["gpu"], 3.0)

    def test_no_api_is_not_an_error(self):
        g = gp.GpuProcs(self.m.gpus(), proc=str(self.m.proc), sys_root=str(self.m.sys), uid=ME, clock=self.clock)
        self.assertEqual(g.sample({}), {})
        self.assertEqual(g.take_errors(), [])

    def test_device_name_follows_a_later_upgrade(self):
        gpus = self.m.gpus()
        g = gp.GpuProcs(gpus, proc=str(self.m.proc), sys_root=str(self.m.sys), uid=ME, clock=self.clock, nvml_api=lambda: self.api)
        self.api = FakeApi()
        self.api.samples = [(7, 5, 3, 0, 0, 0)]
        self.assertEqual(g.sample({}, fdinfo=False)[7]["gpu_dev"], "NVIDIA GPU")
        gpus[1]["name"] = "NVIDIA GeForce RTX 4060 Laptop GPU"
        self.clock.advance(1)
        self.api.samples = [(7, 6, 4, 0, 0, 0)]
        self.assertEqual(g.sample({}, fdinfo=False)[7]["gpu_dev"], "NVIDIA GeForce RTX 4060 Laptop GPU")


class TestCombine(Base):
    def test_nvidia_and_intel_for_one_process(self):
        self.m.add_proc(7, {5: fdinfo(33, (0,), resident_kib=1024)})
        g = self.make()
        self.api.samples = [(7, 5, 95, 0, 0, 0)]
        self.api.vram = {7: 4 << 30}
        g.sample({7: 1})
        self.clock.advance(1)
        self.m.set_fdinfo(7, 5, fdinfo(33, (120_000_000,), resident_kib=1024))
        self.api.samples = [(7, 6, 95, 0, 0, 0)]
        out = g.sample({7: 1})[7]
        self.assertEqual(out["gpu"], 95.0)  # the max, and the device that produced it
        self.assertEqual(out["gpu_dev"], "NVIDIA GPU")
        self.assertEqual(out["vram"], (4 << 30) + 1024 * 1024)  # NVML plus i915 resident
        self.assertEqual({d["dev"] for d in out["devs"]}, {"NVIDIA GPU", "Intel Graphics"})

    def test_group_fields_max_gpu_sum_vram_only_when_known(self):
        a = {"gpu": 10.0, "gpu_dev": "A", "vram": 5}
        b = {"gpu": 40.0, "gpu_dev": "B", "vram": 7}
        c = {"vram": 1}
        self.assertEqual(gp.group_fields([a, b, c]), {"gpu": 40.0, "gpu_dev": "B", "vram": 13})
        self.assertEqual(gp.group_fields([c]), {"vram": 1})
        self.assertEqual(gp.group_fields([]), {})

    def test_no_nan_or_none_values(self):
        self.m.add_proc(7, {5: fdinfo(33, (0,))})
        g = self.make()
        self.api.samples = [(7, 5, 1, 2, 3, 4)]
        g.sample({7: 1})
        self.clock.advance(0)  # a zero interval must not divide by zero
        out = g.sample({7: 1})

        def walk(v):
            if isinstance(v, dict):
                for x in v.values():
                    walk(x)
            elif isinstance(v, list):
                for x in v:
                    walk(x)
            else:
                self.assertIsNotNone(v)
                if isinstance(v, float):
                    self.assertEqual(v, v)

        walk(out)


if __name__ == "__main__":
    unittest.main()
