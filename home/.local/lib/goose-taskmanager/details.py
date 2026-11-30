"""The Task Manager `details` op (stdlib only).

Imported by path from sampler.py.  One object answers {op:"details", id, pid,
start} for a process and {op:"details", id, key} for a group, on demand: it is
never part of the 1 Hz tick, it only reads /proc and sysfs and never signals
anything.

Privacy: the process env is never opened, read or sent.  In this reply, values
of obvious secret options in the command line are replaced; the Processes
table's tooltip and Copy command line use the sampler's tick, which carries the
command line unredacted (as v1 does).  Another user's process only gets what /proc shows without
privilege (name, command line, parents, state, threads, unit, nice); a pid that
exits between the click and the read is answered calmly with ok:false,
error:"gone".

Every root and effect is injectable (proc, the clock, the user-name lookup),
so the tests run against fake trees.
"""
import os
import re
import time

_CTRL_RE = re.compile("[\x00-\x1f\x7f-\x9f\u061c\u200b-\u200f\u2028-\u202e\u2060-\u2069\ufeff]")
_SECRET_OPT_RE = re.compile(
    r"(?i)(--?[a-z0-9_-]*(?:password|passwd|secret|token|api[-_]?key|credential|authorization)[a-z0-9_-]*)=(\S+)"
)
_SECRET_SPACE_RE = re.compile(
    r"(?i)(--?(?:password|passwd|secret|token|api[-_]?key|access[-_]token)) (?!-)(\S+)"
)
_SECRET_ENV_RE = re.compile(r"(?i)\b([A-Z0-9_]*(?:PASSWORD|SECRET|TOKEN|API_?KEY)[A-Z0-9_]*)=(\S+)")
CHAIN_MAX = 8
TOP_MAX = 8
GROUP_PSS_MEMBERS = 128
GROUP_PSS_BUDGET_S = 0.25


def clean_text(text, limit=None):
    text = _CTRL_RE.sub(" ", text or "").strip()
    if limit is not None and len(text) > limit:
        text = text[:limit]
    return text


def redact(cmd):
    """Hide the value of options that look like secrets in a command line."""
    cmd = _SECRET_OPT_RE.sub(lambda m: m.group(1) + "=***", cmd)
    cmd = _SECRET_SPACE_RE.sub(lambda m: m.group(1) + " ***", cmd)
    return _SECRET_ENV_RE.sub(lambda m: m.group(1) + "=***", cmd)


def _read(path, limit=262144):
    try:
        fd = os.open(path, os.O_RDONLY)
    except OSError:
        return None
    try:
        chunks = []
        got = 0
        while got < limit:
            chunk = os.read(fd, min(65536, limit - got))
            if not chunk:
                break
            chunks.append(chunk)
            got += len(chunk)
        return b"".join(chunks)
    except OSError:
        return None
    finally:
        os.close(fd)


def parse_stat(raw):
    """(comm, fields after the name) of a /proc/<pid>/stat body, or None.
    fields[0] is the state, [1] ppid, [16] nice, [17] threads, [19] start."""
    if not raw:
        return None
    lp = raw.find(b"(")
    r = raw.rfind(b")")
    if lp < 0 or r < 0:
        return None
    f = raw[r + 2:].split()
    if len(f) < 22:
        return None
    return raw[lp + 1:r].decode("utf-8", "replace"), f


def parse_cgroup_unit(text, uid):
    """The service or scope a /proc/<pid>/cgroup body belongs to ('' when none),
    with systemd's \\xNN escapes decoded."""
    path = ""
    for line in (text or "").splitlines():
        if line.startswith("0::"):
            path = line[3:]
            break
    comps = [c for c in path.split("/") if c]
    own = "user@%d.service" % uid
    rest = comps[comps.index(own) + 1:] if own in comps else comps
    unit = ""
    for c in rest:
        if c.endswith(".service") or c.endswith(".scope"):
            unit = c
            break

    def run(m):
        data = bytes(int(h, 16) for h in re.findall(r"\\x([0-9a-fA-F]{2})", m.group(0)))
        return data.decode("utf-8", "replace")

    return clean_text(re.sub(r"(?:\\x[0-9a-fA-F]{2})+", run, unit), 120)


def _kb(text, key):
    m = re.search(r"^%s:\s+(\d+)\s*kB" % key, text, re.M)
    return int(m.group(1)) * 1024 if m else None


class Details:
    def __init__(self, proc="/proc", uid=None, clock=time.monotonic, clk_tck=None, btime=None,
                 user_name=None, pss_budget_s=GROUP_PSS_BUDGET_S):
        self.proc = proc
        self.uid = os.getuid() if uid is None else uid
        self.clock = clock
        self.clk = float(clk_tck or os.sysconf("SC_CLK_TCK"))
        self._btime = btime
        self.user_name = user_name or _default_user_name
        self.pss_budget_s = pss_budget_s

    # -- helpers -----------------------------------------------------------

    def _boot_time(self):
        if self._btime is None:
            text = (_read(os.path.join(self.proc, "stat"), 65536) or b"").decode("utf-8", "replace")
            m = re.search(r"^btime\s+(\d+)", text, re.M)
            self._btime = int(m.group(1)) if m else 0
        return self._btime

    def _stat(self, pid):
        return parse_stat(_read("%s/%d/stat" % (self.proc, pid), 4096))

    def _status_uid(self, pid):
        text = (_read("%s/%d/status" % (self.proc, pid), 8192) or b"").decode("utf-8", "replace")
        m = re.search(r"^Uid:\s+(\d+)", text, re.M)
        return int(m.group(1)) if m else None

    def _pss_swap(self, pid):
        text = (_read("%s/%d/smaps_rollup" % (self.proc, pid), 4096) or b"").decode("utf-8", "replace")
        return _kb(text, "Pss"), _kb(text, "Swap")

    def _chain(self, ppid):
        out = []
        seen = set()
        pid = ppid
        while pid > 0 and pid not in seen and len(out) < CHAIN_MAX:
            seen.add(pid)
            st = self._stat(pid)
            if st is None:
                break
            out.append({"pid": pid, "name": clean_text(st[0], 60)})
            try:
                pid = int(st[1][1])
            except (ValueError, IndexError):
                break
        return out

    # -- one process -------------------------------------------------------

    def process(self, rid, pid, start, gpu=None, net=None, unit=None):
        """The reply for one process.  gpu and net are what the sampler last
        measured for it (GpuProcs devs list, and {rx, tx}); unit overrides the
        cgroup lookup."""
        base = {"t": "details", "id": rid, "kind": "proc"}
        try:
            pid = int(pid)
        except (TypeError, ValueError):
            return dict(base, ok=False, error="bad_target")
        st = self._stat(pid)
        if st is None:
            return dict(base, ok=False, error="gone")
        comm, f = st
        try:
            started_ticks = int(f[19])
        except ValueError:
            return dict(base, ok=False, error="gone")
        if start is not None and started_ticks != start:
            return dict(base, ok=False, error="gone")  # the pid was reused
        uid = self._status_uid(pid)
        own = uid == self.uid
        out = dict(base, ok=True, error="", pid=pid, start=started_ticks, own=own)
        out["name"] = clean_text(comm, 80)
        out["state"] = f[0][:1].decode("ascii", "replace")
        if uid is not None:
            out["user"] = clean_text(self.user_name(uid), 40)
        btime = self._boot_time()
        if btime:
            out["started"] = int(btime + started_ticks / self.clk)
        try:
            ppid = int(f[1])
            out["ppid"] = ppid
            out["chain"] = self._chain(ppid)
        except ValueError:
            out["chain"] = []
        try:
            out["nice"] = int(f[16])
            out["threads"] = int(f[17])
        except ValueError:
            pass
        raw = _read("%s/%d/cmdline" % (self.proc, pid), 8192)
        if raw:
            parts = raw.split(b"\0")
            out["cmd"] = redact(clean_text(" ".join(p.decode("utf-8", "replace") for p in parts if p), 400))
        cg = _read("%s/%d/cgroup" % (self.proc, pid), 4096)
        if unit:
            out["unit"] = clean_text(unit, 120)
        elif cg:
            u = parse_cgroup_unit(cg.decode("utf-8", "replace"), self.uid)
            if u:
                out["unit"] = u
        if own:
            self._own_fields(out, pid)
        if gpu:
            out["gpu"] = [_gpu_entry(d) for d in gpu][:6]
        if net and ("rx" in net or "tx" in net):
            out["net"] = {"rx": _nonneg(net.get("rx")), "tx": _nonneg(net.get("tx"))}
        return out

    def _own_fields(self, out, pid):
        base = "%s/%d" % (self.proc, pid)
        for key, link in (("exe", "exe"), ("cwd", "cwd")):
            try:
                out[key] = clean_text(os.readlink("%s/%s" % (base, link)), 400)
            except OSError:
                pass
        try:
            out["fds"] = len(os.listdir(base + "/fd"))
        except OSError:
            pass
        limits = (_read(base + "/limits", 4096) or b"").decode("utf-8", "replace")
        m = re.search(r"^Max open files\s+(\d+)", limits, re.M)
        if m:
            out["fd_limit"] = int(m.group(1))
        pss, swap = self._pss_swap(pid)
        if pss is not None:
            out["pss"] = pss
        if swap is not None:
            out["swap"] = swap
        io = (_read(base + "/io", 4096) or b"").decode("utf-8", "replace")
        for key, field in (("io_read", "read_bytes"), ("io_write", "write_bytes")):
            m = re.search(r"^%s:\s+(\d+)" % field, io, re.M)
            if m:
                out[key] = int(m.group(1))

    # -- one group ---------------------------------------------------------

    def group(self, rid, key, members, windows=0, unit=""):
        """The reply for an app group.  members: the group's members as the
        sampler holds them, [{pid, start, name, cpu, mem}] (cpu in percent, mem
        in bytes)."""
        base = {"t": "details", "id": rid, "kind": "group", "key": clean_text(str(key), 200)}
        members = [m for m in members or [] if isinstance(m, dict) and isinstance(m.get("pid"), int)]
        if not members:
            return dict(base, ok=False, error="gone")
        order = sorted(members, key=lambda m: (-_num(m.get("cpu")), -_num(m.get("mem")), m["pid"]))
        top = []
        for m in order[:TOP_MAX]:
            top.append({"pid": m["pid"], "start": m.get("start", 0), "name": clean_text(str(m.get("name", "")), 60),
                        "cpu": _num(m.get("cpu")), "mem": int(_num(m.get("mem")))})
        out = dict(base, ok=True, error="", members=len(members), top=top, windows=int(_num(windows)),
                   unit=clean_text(str(unit or ""), 120))
        total = 0
        got = False
        started = self.clock()
        partial = False
        for i, m in enumerate(order):
            if i >= GROUP_PSS_MEMBERS or self.clock() - started > self.pss_budget_s:
                partial = True
                break
            if self._status_uid(m["pid"]) != self.uid:
                continue
            st = self._stat(m["pid"])
            if st is None or (m.get("start") not in (None, 0) and int(st[1][19]) != m["start"]):
                continue
            pss, _swap = self._pss_swap(m["pid"])
            if pss is not None:
                total += pss
                got = True
        if got:
            out["pss"] = total
            if partial:
                out["pss_partial"] = True
        return out


def _num(v):
    try:
        v = float(v)
    except (TypeError, ValueError):
        return 0.0
    return v if v == v and abs(v) != float("inf") else 0.0


def _nonneg(v):
    return max(0, int(_num(v)))


def _gpu_entry(d):
    """A device entry of GpuProcs, cut to the fields the panel shows."""
    out = {"dev": clean_text(str(d.get("dev", "")), 96), "util": round(_num(d.get("util")), 1)}
    if "vram" in d:
        out["vram"] = _nonneg(d["vram"])
    out["engines"] = {clean_text(str(k), 24): round(_num(v), 1) for k, v in sorted((d.get("engines") or {}).items())[:8]}
    return out


def _default_user_name(uid):
    try:
        import pwd

        return pwd.getpwuid(uid).pw_name
    except (ImportError, KeyError):
        return str(uid)
