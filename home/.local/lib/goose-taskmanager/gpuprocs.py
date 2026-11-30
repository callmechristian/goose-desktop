"""Per-process GPU numbers for the Task Manager sampler (stdlib plus ctypes).

Imported by path from sampler.py (the same way lucide.py is).  Three parts:

* NVIDIA, through NVML: nvmlDeviceGetProcessUtilization (the six-field sample
  struct and a persisted lastSeenTimeStamp) for the percentage, and the _v3
  Graphics and Compute running-process lists (the 24-byte info struct) for the
  memory.  NVML is queried ONLY while the card's power/runtime_status reads
  'active', so a sleeping card is never woken by this module.
* Intel (i915 and xe) and any other DRM driver that publishes fdinfo: a cache
  of pid -> drm fd numbers for the user's own processes (a new pid is scanned
  once, the known ones are rescanned a slice at a time), then only the cached
  /proc/<pid>/fdinfo/<fd> files are read each sample.  Clients are deduplicated
  by (drm-pdev, drm-client-id) because inherited fds repeat one client in
  several processes.
* GPU names from /usr/share/hwdata/pci.ids, so the page can name the cards
  while the discrete one is asleep (NVML's own name upgrades it later, once).

Everything that touches the machine is injectable (proc, sys, the pci.ids path,
the clock, the NVML api), so the tests run against fake trees.

Rows: `GpuProcs.sample(pids)` returns {pid: entry}; an entry carries only what
is known:  gpu (percent, the max across engines and devices), gpu_dev (device
name of that max), vram (bytes) and devs (per device: dev, util, vram,
engines), the last one for the Details panel.
"""
import ctypes
import os
import re
import time

NVML_SUCCESS = 0
NVML_ERROR_INSUFFICIENT_SIZE = 7
NVML_ERROR_NOT_FOUND = 6
NVML_VALUE_NOT_AVAILABLE = 0xFFFFFFFFFFFFFFFF

_CTRL_RE = re.compile("[\x00-\x1f\x7f-\x9f؜​-‏ -‮⁠-⁩﻿]")
VENDOR_SHORT = {"0x10de": "NVIDIA", "0x8086": "Intel", "0x1002": "AMD"}
DRIVER_DEVICE_NAME = {"i915": "Intel Graphics", "xe": "Intel Graphics", "amdgpu": "AMD Radeon Graphics"}
# xe publishes cycles per engine class, i915 and amdgpu publish time per engine
ENGINE_ALIASES = {"rcs": "render", "bcs": "copy", "vcs": "video", "vecs": "video-enhance", "ccs": "compute",
                  "gfx": "render", "enc": "video", "dec": "video"}
RESIDENT_REGIONS = ("system", "local", "vram")  # drm-resident-<region>; stolen/gtt are left out (double counts)
_UNITS = {"": 1, "b": 1, "kib": 1024, "mib": 1024 ** 2, "gib": 1024 ** 3}


def clean_text(text, limit=None):
    text = _CTRL_RE.sub(" ", text or "").strip()
    if limit is not None and len(text) > limit:
        text = text[:limit]
    return text


def _read(path, limit=65536):
    try:
        fd = os.open(path, os.O_RDONLY)
    except OSError:
        return None
    try:
        return os.read(fd, limit)
    except OSError:
        return None
    finally:
        os.close(fd)


def _read_text(path, limit=65536):
    data = _read(path, limit)
    return None if data is None else data.decode("utf-8", "replace")


# ---------------------------------------------------------------------------
# pci.ids names
# ---------------------------------------------------------------------------

PCI_IDS_PATH = "/usr/share/hwdata/pci.ids"
_VENDOR_LINE_RE = re.compile(rb"\n[0-9a-f]{4}  ")


def pretty_pci_name(vendor_id, raw):
    """'AD107M [GeForce RTX 4060 Max-Q / Mobile]' -> 'NVIDIA GeForce RTX 4060 Max-Q / Mobile'."""
    raw = clean_text(raw, 160)
    if not raw:
        return ""
    m = re.search(r"\[([^\]]+)\]\s*$", raw)
    core = m.group(1) if m else raw
    vendor = VENDOR_SHORT.get(vendor_id, "")
    if vendor and not core.lower().startswith(vendor.lower()):
        core = vendor + " " + core
    return core


def pci_lookup(vendor_id, device_id, path=PCI_IDS_PATH):
    """The device name for two hex ids ('0x10de', '0x28e0'), or ''.  Only the
    vendor block is scanned (about 2 ms); the caller caches the answer."""
    try:
        vid = "%04x" % int(vendor_id, 16)
        did = "%04x" % int(device_id, 16)
    except (TypeError, ValueError):
        return ""
    data = _read(path, 8 * 1024 * 1024)
    if not data:
        return ""
    start = data.find(b"\n" + vid.encode() + b"  ")
    if start < 0:
        return ""
    nxt = _VENDOR_LINE_RE.search(data, start + 1)
    block = data[start + 1 : nxt.start() if nxt else len(data)]
    want = b"\n\t" + did.encode() + b"  "
    at = block.find(want)
    if at < 0:
        return ""
    end = block.find(b"\n", at + 1)
    line = block[at + len(want) : end if end >= 0 else len(block)]
    return pretty_pci_name("0x" + vid, line.decode("utf-8", "replace"))


class GpuNames:
    """Static names from pci.ids, upgraded once from NVML.

    names.name(gpu_id) is what hello() sends; names.upgrade(gpu_id, nvml_name)
    returns the new name the first time NVML gives one that differs (put it on
    that tick's sys.gpu[i].name), else None."""

    def __init__(self, gpus, sys_root="/sys", pci_ids=PCI_IDS_PATH):
        self.sys = sys_root
        self.pci_ids = pci_ids
        self._names = {}
        self._upgraded = set()
        for g in gpus:
            self._names[g["id"]] = self._static(g)

    def _static(self, g):
        d = g.get("dir") or os.path.join(self.sys, "bus/pci/devices", g.get("addr", ""))
        vendor = (_read_text(os.path.join(d, "vendor"), 32) or "").strip().lower()
        device = (_read_text(os.path.join(d, "device"), 32) or "").strip().lower()
        name = pci_lookup(vendor, device, self.pci_ids) if vendor and device else ""
        return name or g.get("name") or "GPU"

    def name(self, gpu_id, default=""):
        return self._names.get(gpu_id) or default

    def upgrade(self, gpu_id, nvml_name):
        nvml_name = clean_text(nvml_name, 96)
        if not nvml_name or gpu_id in self._upgraded:
            return None
        self._upgraded.add(gpu_id)
        if self._names.get(gpu_id) == nvml_name:
            return None
        self._names[gpu_id] = nvml_name
        return nvml_name


# ---------------------------------------------------------------------------
# NVML structs and the api wrapper
# ---------------------------------------------------------------------------


class _ProcInfo(ctypes.Structure):
    """nvmlProcessInfo_t as the _v3 list calls fill it: 24 bytes."""

    _fields_ = [("pid", ctypes.c_uint), ("usedGpuMemory", ctypes.c_ulonglong),
                ("gpuInstanceId", ctypes.c_uint), ("computeInstanceId", ctypes.c_uint)]


class _ProcUtil(ctypes.Structure):
    """nvmlProcessUtilizationSample_t: six fields, 32 bytes."""

    _fields_ = [("pid", ctypes.c_uint), ("timeStamp", ctypes.c_ulonglong), ("smUtil", ctypes.c_uint),
                ("memUtil", ctypes.c_uint), ("encUtil", ctypes.c_uint), ("decUtil", ctypes.c_uint)]


class NvmlProcApi:
    """The three NVML calls on an already-initialised library.

    lib is the ctypes CDLL; handle_for(addr) returns the device handle (the
    sampler's Nvml._handle).  Build one from the sampler's client with
    NvmlProcApi.from_nvml(nv)."""

    def __init__(self, lib, handle_for):
        self.lib = lib
        self.handle_for = handle_for
        self._util_cap = 64
        self._info_cap = 32

    @classmethod
    def from_nvml(cls, nv):
        return cls(nv.lib, nv._handle)

    def utilization(self, addr, last_ts):
        """(samples, newest timestamp).  samples: (pid, ts, sm, mem, enc, dec),
        only those newer than last_ts."""
        h = self.handle_for(addr)
        fn = self.lib.nvmlDeviceGetProcessUtilization
        for _attempt in range(3):
            arr = (_ProcUtil * self._util_cap)()
            n = ctypes.c_uint(self._util_cap)
            rc = fn(h, arr, ctypes.byref(n), ctypes.c_ulonglong(last_ts))
            if rc == NVML_ERROR_INSUFFICIENT_SIZE:
                self._util_cap = max(self._util_cap * 2, int(n.value) + 16)
                continue
            if rc == NVML_ERROR_NOT_FOUND:
                return [], last_ts
            if rc != NVML_SUCCESS:
                raise OSError("nvmlDeviceGetProcessUtilization: %d" % rc)
            out = []
            newest = last_ts
            for i in range(min(int(n.value), self._util_cap)):
                s = arr[i]
                out.append((int(s.pid), int(s.timeStamp), int(s.smUtil), int(s.memUtil), int(s.encUtil), int(s.decUtil)))
                newest = max(newest, int(s.timeStamp))
            return out, newest
        raise OSError("nvmlDeviceGetProcessUtilization: buffer kept growing")

    def _list(self, fn, h):
        for _attempt in range(3):
            arr = (_ProcInfo * self._info_cap)()
            n = ctypes.c_uint(self._info_cap)
            rc = fn(h, ctypes.byref(n), arr)
            if rc == NVML_ERROR_INSUFFICIENT_SIZE:
                self._info_cap = max(self._info_cap * 2, int(n.value) + 8)
                continue
            if rc != NVML_SUCCESS:
                raise OSError("nvml process list: %d" % rc)
            return [(int(arr[i].pid), int(arr[i].usedGpuMemory)) for i in range(min(int(n.value), self._info_cap))]
        raise OSError("nvml process list: buffer kept growing")

    def running(self, addr):
        """{pid: used bytes}: the Graphics and Compute lists united by pid with
        max.  Only the _v3 symbols are used (the unsuffixed name returns a
        different struct and garbage pids)."""
        h = self.handle_for(addr)
        out = {}
        found = False
        for name in ("nvmlDeviceGetGraphicsRunningProcesses_v3", "nvmlDeviceGetComputeRunningProcesses_v3"):
            fn = getattr(self.lib, name, None)
            if fn is None:
                continue
            found = True
            for pid, used in self._list(fn, h):
                if used == NVML_VALUE_NOT_AVAILABLE:
                    out.setdefault(pid, 0)
                else:
                    out[pid] = max(out.get(pid, 0), used)
        if not found:
            raise OSError("nvml _v3 process lists unavailable")
        return out


# ---------------------------------------------------------------------------
# fdinfo parsing
# ---------------------------------------------------------------------------


def parse_size(value):
    """'8896 KiB' -> bytes; a bare number is bytes."""
    parts = (value or "").split()
    if not parts:
        return None
    try:
        n = int(parts[0])
    except ValueError:
        return None
    unit = parts[1].lower() if len(parts) > 1 else ""
    mult = _UNITS.get(unit)
    return n * mult if mult else None


_DRM_LINE_RE = re.compile(r"^(drm-[^:\n]+):[ \t]*(.*)$", re.M)


def parse_fdinfo(text):
    """The drm-* lines of a /proc/<pid>/fdinfo/<fd> body as {key: value}, or
    None when the file is not a DRM client."""
    kv = dict(_DRM_LINE_RE.findall(text or ""))
    if "drm-client-id" not in kv:
        return None
    return kv


def fdinfo_engines(kv):
    """{engine: (kind, value, total or capacity)} where kind is 'ns' or 'cycles'."""
    out = {}
    for k, v in kv.items():
        if k.startswith("drm-engine-capacity-"):
            continue
        if k.startswith("drm-engine-"):
            name = k[len("drm-engine-"):]
            parts = v.split()
            try:
                value = int(parts[0])
            except (ValueError, IndexError):
                continue
            try:
                cap = max(1, int(kv.get("drm-engine-capacity-" + name, "1").split()[0]))
            except ValueError:
                cap = 1
            out[name] = ("ns", value, cap)
        elif k.startswith("drm-cycles-"):
            name = k[len("drm-cycles-"):]
            try:
                value = int(v.split()[0])
                total = int(kv.get("drm-total-cycles-" + name, "0").split()[0])
            except (ValueError, IndexError):
                continue
            out[ENGINE_ALIASES.get(name, name)] = ("cycles", value, total)
    return out


def fdinfo_resident(kv):
    total = 0
    seen = False
    for k, v in kv.items():
        if k.startswith("drm-resident-") and k[len("drm-resident-"):].startswith(RESIDENT_REGIONS):
            n = parse_size(v)
            if n is not None:
                total += n
                seen = True
    if not seen:  # amdgpu publishes drm-memory-<region>
        for k, v in kv.items():
            if k.startswith("drm-memory-"):
                n = parse_size(v)
                if n is not None:
                    total += n
                    seen = True
    return total if seen else None


# ---------------------------------------------------------------------------
# the sampler part
# ---------------------------------------------------------------------------


class GpuProcs:
    """Per-process GPU sampling.

    gpus      the sampler's GPU dicts (id, name, vendor, addr, dir); the dicts are
              read live so a name upgraded later shows up.
    nvml_api  callable returning an NvmlProcApi (or a test fake with the same
              utilization/running methods), or None.  Only called while an
              NVIDIA card reports runtime_status 'active'.
    """

    def __init__(self, gpus, proc="/proc", sys_root="/sys", uid=None, clock=time.monotonic,
                 nvml_api=None, rescan_slices=20, vram_period=1, hold_s=2.0, nvml_gate_unknown=False):
        self.gpus = gpus
        self.proc = proc
        self.sys = sys_root
        self.uid = os.getuid() if uid is None else uid
        self.clock = clock
        self.nvml_api = nvml_api or (lambda: None)
        self.rescan_slices = max(1, rescan_slices)
        self.vram_period = max(1, vram_period)
        self.hold_s = hold_s
        self.nvml_gate_unknown = nvml_gate_unknown
        self.errors = []
        self._tick = 0
        # i915 / xe
        self._fds = {}  # pid -> {"start", "fds": {fd: pdev or None}}
        self._foreign = {}  # pid -> start of processes that are not ours (never scanned again)
        self._prev = {}  # (pdev, client) -> (time, {engine: (kind, value, cap)})
        # nvidia
        self._nv = {}  # gpu id -> state dict
        self._nv_failed = {}  # gpu id -> clock time of the last failure
        self.stats = {"scans": 0, "fdinfo_reads": 0, "nvml_calls": 0}

    # -- helpers -----------------------------------------------------------

    def _error(self, where, msg):
        self.errors.append((where, msg))
        del self.errors[:-8]

    def take_errors(self):
        out, self.errors = self.errors, []
        return out

    def _runtime_status(self, addr_or_dir):
        d = addr_or_dir if os.path.isabs(addr_or_dir) else os.path.join(self.sys, "bus/pci/devices", addr_or_dir)
        return (_read_text(os.path.join(d, "power/runtime_status"), 32) or "").strip()

    def _dev_name(self, pdev, driver):
        for g in self.gpus:
            if g.get("addr") == pdev and g.get("name"):
                return g["name"]
        return DRIVER_DEVICE_NAME.get(driver, "GPU")

    # -- NVIDIA ------------------------------------------------------------

    def _nvidia_ok(self, g):
        status = self._runtime_status(g.get("dir") or g["addr"])
        return status == "active" or (self.nvml_gate_unknown and status == "")

    def _sample_nvidia(self, g, now, query=True):
        """{pid: entry} for one NVIDIA card; {} when asleep or NVML is out.  With query=False
        the entries come from the state the last query left (no NVML call): NVML keeps the
        samples between two queries, so a query every other tick loses nothing."""
        gid = g["id"]
        if not self._nvidia_ok(g):
            self._nv.pop(gid, None)  # the next wake starts a fresh timestamp
            return {}
        failed = self._nv_failed.get(gid)
        if failed is not None and now - failed < 60.0:
            return {}
        api = self.nvml_api()
        if api is None:
            return {}
        st = self._nv.setdefault(gid, {"last_ts": 0, "latest": {}, "vram": {}, "n": 0, "util_ok": False})
        if not query and st["util_ok"]:
            return self._nvidia_entries(g, st, now)
        try:
            samples, newest = api.utilization(g["addr"], st["last_ts"])
            self.stats["nvml_calls"] += 1
            st["last_ts"] = newest
            st["util_ok"] = True
            fresh = {}
            for pid, ts, sm, mem, enc, dec in samples:
                if pid not in fresh or ts >= fresh[pid][0]:
                    fresh[pid] = (ts, sm, mem, enc, dec)
            for pid, vals in fresh.items():
                st["latest"][pid] = (now,) + vals
            if st["n"] % self.vram_period == 0:
                st["vram"] = api.running(g["addr"])
                self.stats["nvml_calls"] += 1
            st["n"] += 1
        except Exception as exc:
            self._nv_failed[gid] = now
            self._nv.pop(gid, None)
            self._error("nvidia", "per-process NVML failed: %s" % exc)
            return {}
        return self._nvidia_entries(g, st, now)

    def _nvidia_entries(self, g, st, now):
        dev = g.get("name") or "NVIDIA GPU"
        out = {}
        for pid in list(st["latest"]):
            if now - st["latest"][pid][0] > self.hold_s:
                del st["latest"][pid]
        for pid in set(st["latest"]) | set(st["vram"]):
            entry = {"dev": dev}
            lat = st["latest"].get(pid)
            if lat is not None:
                _seen, _ts, sm, mem, enc, dec = lat
                entry["util"] = float(max(sm, enc, dec))
                entry["engines"] = {"render": float(sm), "encode": float(enc), "decode": float(dec)}
                entry["mem_util"] = float(mem)
            elif st["util_ok"]:
                entry["util"] = 0.0
                entry["engines"] = {"render": 0.0, "encode": 0.0, "decode": 0.0}
            if pid in st["vram"]:
                entry["vram"] = int(st["vram"][pid])
            out[pid] = entry
        return out

    # -- DRM fdinfo (i915, xe, amdgpu) -------------------------------------

    def _scan_pid(self, pid, start):
        """The drm fd numbers of one own-uid pid; None when it is not ours or gone."""
        base = "%s/%d" % (self.proc, pid)
        try:
            if os.stat(base).st_uid != self.uid:
                return None
            names = os.listdir(base + "/fd")
        except OSError:
            return None
        fds = {}
        for fd in names:
            try:
                target = os.readlink("%s/fd/%s" % (base, fd))
            except OSError:
                continue
            if target.startswith("/dev/dri/"):
                fds[fd] = [None, None]  # [pdev, client key] once an fdinfo read told us
        return {"start": start, "fds": fds}

    def _refresh_cache(self, pids):
        """New pids are scanned at once, known ones a slice per sample."""
        live = set(pids)
        for pid in list(self._fds):
            if pid not in live:
                del self._fds[pid]
        for pid in list(self._foreign):
            if pid not in live:
                del self._foreign[pid]
        slice_no = self._tick % self.rescan_slices
        known = sorted(self._fds)
        stale = {pid for i, pid in enumerate(known) if i % self.rescan_slices == slice_no}
        for pid, start in pids.items():
            cur = self._fds.get(pid)
            if cur is not None and cur["start"] == start and pid not in stale:
                continue
            if pid in self._foreign and self._foreign[pid] == start:
                continue
            self.stats["scans"] += 1
            scanned = self._scan_pid(pid, start)
            if scanned is None:
                self._fds.pop(pid, None)
                self._foreign[pid] = start
                continue
            self._foreign.pop(pid, None)
            if cur is not None and cur["start"] == start:
                for fd, known in cur["fds"].items():  # keep the device; the client key is read again
                    if fd in scanned["fds"]:
                        scanned["fds"][fd][0] = known[0]
            self._fds[pid] = scanned

    def _sample_fdinfo(self, pids, now):
        """{pid: [device entries]} from DRM client fdinfo."""
        self._refresh_cache(pids)
        status_cache = {}
        clients = {}  # (pdev, cid) -> (pid, kv)
        for pid in sorted(self._fds):
            ent = self._fds[pid]
            for fd in list(ent["fds"]):
                pdev, ckey = ent["fds"][fd]
                if pdev is not None:
                    ok = status_cache.get(pdev)
                    if ok is None:
                        ok = status_cache[pdev] = self._runtime_status(pdev) not in ("suspended", "suspending")
                    if not ok:
                        continue  # a sleeping device is not read (it could wake it)
                if ckey is not None and ckey in clients:
                    continue  # an inherited copy of a client already read this sample
                text = _read_text("%s/%d/fdinfo/%s" % (self.proc, pid, fd), 8192)
                self.stats["fdinfo_reads"] += 1
                if text is None:
                    del ent["fds"][fd]
                    continue
                kv = parse_fdinfo(text)
                if kv is None or kv.get("drm-driver") == "nvidia-drm":
                    del ent["fds"][fd]  # a reused fd number, or a driver without per-client numbers
                    continue
                key = (kv.get("drm-pdev", ""), kv["drm-client-id"])
                ent["fds"][fd] = [key[0], key]
                if key not in clients:  # the first (lowest) pid owns an inherited client
                    clients[key] = (pid, kv)
        out = {}
        seen_keys = set()
        for key, (pid, kv) in clients.items():
            seen_keys.add(key)
            pdev = key[0]
            engines = fdinfo_engines(kv)
            prev = self._prev.get(key)
            self._prev[key] = (now, engines)
            util = {}
            if prev is not None and now > prev[0]:
                wall_ns = (now - prev[0]) * 1e9
                for name, (kind, value, cap) in engines.items():
                    p = prev[1].get(name)
                    if p is None or p[0] != kind:
                        continue
                    if kind == "ns":
                        pct = 100.0 * (value - p[1]) / wall_ns / cap
                    else:
                        dt_total = cap - p[2]
                        pct = 100.0 * (value - p[1]) / dt_total if dt_total > 0 else 0.0
                    util[name] = round(min(100.0, max(0.0, pct)), 1)
            entry = {"dev": self._dev_name(pdev, kv.get("drm-driver", ""))}
            if util:
                entry["util"] = max(util.values())
                entry["engines"] = util
            res = fdinfo_resident(kv)
            if res is not None:
                entry["vram"] = res
            out.setdefault(pid, {}).setdefault(pdev, []).append(entry)
        for key in list(self._prev):
            if key not in seen_keys:
                del self._prev[key]
        # one entry per (pid, device): clients of one process on one device merge
        merged = {}
        for pid, devs in out.items():
            rows = []
            for pdev, entries in devs.items():
                m = {"dev": entries[0]["dev"]}
                utils = [e["util"] for e in entries if "util" in e]
                if utils:
                    m["util"] = max(utils)
                    eng = {}
                    for e in entries:
                        for name, v in e.get("engines", {}).items():
                            eng[name] = max(eng.get(name, 0.0), v)
                    m["engines"] = eng
                vr = [e["vram"] for e in entries if "vram" in e]
                if vr:
                    m["vram"] = sum(vr)
                rows.append(m)
            merged[pid] = rows
        return merged

    # -- public ------------------------------------------------------------

    def sample(self, pids, nvidia=True, fdinfo=True, nvidia_query=True):
        """pids: {pid: start} of the processes to look at (own-uid ones are used
        for fdinfo; NVML answers for every pid it knows).  Returns {pid: entry}.
        nvidia_query=False answers the NVIDIA part from the last query (see _sample_nvidia)."""
        now = self.clock()
        self._tick += 1
        if not isinstance(pids, dict):
            pids = {int(p): None for p in pids}
        per_pid = {}  # pid -> [device entries]
        if nvidia:
            for g in self.gpus:
                if g.get("vendor") != "nvidia":
                    continue
                for pid, entry in self._sample_nvidia(g, now, nvidia_query).items():
                    per_pid.setdefault(pid, []).append(entry)
        if fdinfo:
            try:
                for pid, devs in self._sample_fdinfo(pids, now).items():
                    per_pid.setdefault(pid, []).extend(devs)
            except Exception as exc:  # pragma: no cover - defensive
                self._error("gpufdinfo", "fdinfo sampling failed: %s" % exc)
        return {pid: combine_devices(devs) for pid, devs in per_pid.items()}


def combine_devices(devs):
    """One process on one or more devices -> the row fields plus the detail list."""
    out = {"devs": [dict(d) for d in devs]}
    best = None
    vram = 0
    has_vram = False
    for d in devs:
        if "util" in d and (best is None or d["util"] > best["util"]):
            best = d
        if "vram" in d:
            vram += d["vram"]
            has_vram = True
    if best is not None:
        out["gpu"] = round(best["util"], 1)
        out["gpu_dev"] = best["dev"]
    if has_vram:
        out["vram"] = int(vram)
    return out


def group_fields(entries):
    """Fold member entries (as sample() returns them) into a group's row fields:
    the max gpu (with its device) and the summed vram; only what is known."""
    out = {}
    vram = 0
    has_vram = False
    for e in entries:
        if "gpu" in e and ("gpu" not in out or e["gpu"] > out["gpu"]):
            out["gpu"] = e["gpu"]
            out["gpu_dev"] = e.get("gpu_dev", "")
        if "vram" in e:
            vram += e["vram"]
            has_vram = True
    if has_vram:
        out["vram"] = vram
    return out
