"""Per-process network usage for the Task Manager sampler (pure module, stdlib only).

The sampler loads this file by path, the same way it loads lucide.py:

    spec = importlib.util.spec_from_file_location("goose_sockdiag", path)

and then, once per tick that wants network numbers:

    net = sockdiag.NetProc(cfg)                       # cfg: the sampler Config (proc, sys, uid are read)
    res = net.sample(procs_by_pid, own_uid, now, want, phys=(rx_Bps, tx_Bps))

Arguments
  procs_by_pid  {pid: Proc}.  Only the keys matter; `.info.uid` and `.info.comm` are used when present.
  own_uid       the sampler's uid; sockets and fds of other users are never attributed.
  now           monotonic seconds (the sampler's clock).
  want          False while no network column and no Network page is visible: sampling then runs
                at most every IDLE_INTERVAL (2 s) and the previous result is returned in between.
  phys          (rx, tx) in B/s over the physical interfaces v1 already sums (/proc/net/dev, no lo,
                veth, docker, br-).  Used for the unattributed remainder.  Optional.

Result (a plain dict, fresh object each call, never contains NaN or None values)

  "netacct"  "tcp" | "ebpf".  "ebpf" while an optional eBPF counter helper answers on its socket, else "tcp"
             (that helper is not part of this repository).
  "per_pid"  {pid: {"net_rx": int, "net_tx": int}} in B/s, for own processes that hold at least one
             counted (non-loopback, live) socket; 0 means known idle.  Pids not listed have no known network use (emit no field, not 0).
             Groups sum their members' values (each socket is attributed to exactly one pid).
  "attr"     {"rx", "tx", "unattr_rx", "unattr_tx"} in B/s: attributed total and the remainder
             against `phys` (clamped at 0).  None until the second sample (no rate yet) and when
             `phys` was not given the two unattr_ keys are absent.  This is sys.net_attr.
  "cgrp"     (ebpf only, and only when NetProc(want_cgrp=True)) {"rx", "tx"} total B/s over all
             cgroups.  Off by default: nothing reads it, so the per-cgroup table of every dump is
             not even parsed.
  "udp"      True when UDP sockets can be joined to processes (ebpf mode and udp_diag present).
  "fresh"    False when the previous result was returned because the idle interval had not elapsed.
  "ms"       CPU milliseconds this call spent (for the sampler's own cost log).
  "error"    present only when the socket dump itself failed.

Other API
  net.netacct       current mode, for the hello message (call net.probe() once at start to find
                    out whether the helper answers; sample() keeps the mode up to date).
  net.probe()       one helper dump, sets the mode, returns it.
  parse_diag(data), build_request(...), diag_dump(...)   the netlink pieces (tested on their own).

TCP mode (no helper)
  Per-socket counters come from the kernel's sock_diag: tcp_info bytes_received and bytes_sent
  plus segs*52 header bytes so totals are comparable with /proc/net/dev.  Loopback sockets are
  dropped.  Closed sockets vanish from the dump, so a short connection that opens and closes
  inside one interval is missed (the Unattributed remainder shows it).  UDP has no counters.
eBPF mode (helper at /run/goose-netacct/netacct.sock)
  The helper returns exact IP-level byte counters per socket cookie (TCP and UDP, loopback
  excluded in the kernel).  sock_diag is then only used to join cookie -> inode, and the inode
  -> pid map comes from the same cached fd scan.  A cookie's owner is remembered for minutes, so a
  socket that closes between ticks still attributes its last bytes.

Cost control
  The kernel's socket table walk is the expensive part of a dump (about 2 ms per address family
  here), so while the TCP "opens" counter in /proc/net/snmp stands still (no new connection can
  exist) known sockets are read by exact lookup instead (under 1 ms for dozens), with a full dump
  at most every FULL_EVERY seconds.  The fd scan (inode -> pid) is the second cost: a full scan
  every RESCAN_INTERVAL (10 s), and between those only a scan of the processes that already hold
  sockets, when a socket that moved bytes has an inode nobody is known to hold (at most once a
  second, never again for the same inode within MISS_TTL).  It uses one directory fd per pid
  and readlink(dir_fd=...) so the kernel does not re-resolve /proc/<pid>/fd/<n> for every fd.
"""
import json
import os
import socket
import struct
import time

NETLINK_SOCK_DIAG = 4
SOCK_DIAG_BY_FAMILY = 20
NLM_F_REQUEST = 1
NLM_F_DUMP = 0x300
NLMSG_ERROR = 2
NLMSG_DONE = 3
INET_DIAG_INFO = 2

# TCP states: ESTABLISHED 1, SYN_SENT 2, SYN_RECV 3, FIN_WAIT1 4, FIN_WAIT2 5, TIME_WAIT 6,
# CLOSE 7, CLOSE_WAIT 8, LAST_ACK 9, LISTEN 10, CLOSING 11
STATES_COUNTING = sum(1 << s for s in (1, 2, 4, 5, 7, 8, 9, 11))
STATES_ALL = 0xFFF

HELPER_SOCKET = "/run/goose-netacct/netacct.sock"
IDLE_INTERVAL = 2.0
RESCAN_INTERVAL = 10.0
FULL_EVERY = 10.0
RESCAN_MIN_GAP = 0.9
MISS_TTL = 10.0
COOKIE_TTL = 300.0
HEADER_BYTES = 52  # IPv4 20 + TCP 20 + timestamps 12, per segment, both directions
NO_COOKIE = 0xFFFFFFFFFFFFFFFF
HELPER_RETRY = 5.0
HELPER_DEADLINE = 0.4
HELPER_MAX_BYTES = 4 << 20
WINE_HELPERS = ("wineserver",)

_NLHDR = struct.Struct("=IHHII")
# inet_diag_msg: family state timer retrans | sockid (ports, src[16], dst[16], if, cookie[2]) | expires rqueue wqueue uid inode
_DIAG = struct.Struct("=BBBB4x16s16sIIIIIIII")
_ATTR = struct.Struct("=HH")
_Q = struct.Struct("=Q")
_I = struct.Struct("=I")
_ZERO15 = b"\0" * 15
_V4MAP = b"\0" * 10 + b"\xff\xff"


# ---------------------------------------------------------------------------
# netlink sock_diag
# ---------------------------------------------------------------------------


def build_request(family, proto, ext=0, states=STATES_ALL, seq=1):
    """A SOCK_DIAG_BY_FAMILY dump request (inet_diag_req_v2 with an all-zero sockid)."""
    ext_mask = (1 << (INET_DIAG_INFO - 1)) if ext else 0
    body = struct.pack("=BBBBI", family, proto, ext_mask, 0, states) + b"\0" * 48
    return _NLHDR.pack(16 + len(body), SOCK_DIAG_BY_FAMILY, NLM_F_REQUEST | NLM_F_DUMP, seq, 0) + body


def _is_loopback(family, src, dst):
    if family == socket.AF_INET:
        if src[0] == 127 or dst[0] == 127:
            return True
        return src[:4] == dst[:4] and src[:4] != b"\0\0\0\0"
    for a in (src, dst):
        if a[:15] == _ZERO15 and a[15] == 1:
            return True
        if a[:12] == _V4MAP and a[12] == 127:
            return True
    return src == dst and src != b"\0" * 16


def parse_diag(data, errors=None):
    """Parse one or more netlink messages.  Returns (records, done).

    A record is a dict: fam, state, cookie, uid, inode, loop, sid (the 48-byte inet_diag_sockid,
    which identifies the socket for an exact lookup), plus (TCP with INET_DIAG_INFO) recv, sent,
    segs_in, segs_out.  An NLMSG_ERROR message raises OSError, or, when `errors` is a list,
    appends (seq, errno) to it (exact lookups answer -ENOENT for a socket that has closed)."""
    out = []
    off = 0
    n = len(data)
    while off + 16 <= n:
        ln, typ, _flg, seq, _pid = _NLHDR.unpack_from(data, off)
        if ln < 16 or off + ln > n:
            break
        if typ == NLMSG_DONE:
            return out, True
        if typ == NLMSG_ERROR:
            err = struct.unpack_from("=i", data, off + 16)[0] if ln >= 20 else -22
            if err == 0:
                off += (ln + 3) & ~3
                continue
            if errors is not None:
                errors.append((seq, -err))
                off += (ln + 3) & ~3
                continue
            raise OSError(-err, os.strerror(-err))
        end = off + ln
        base = off + 16
        if end - base >= _DIAG.size:
            (fam, state, _timer, _retr, src, dst, _ifx, ck0, ck1, _exp, _rq, _wq, uid, inode) = _DIAG.unpack_from(data, base)
            rec = {
                "fam": fam,
                "state": state,
                "cookie": (ck1 << 32) | ck0,
                "uid": uid,
                "inode": inode,
                "loop": _is_loopback(fam, src, dst),
                "sid": data[base + 4 : base + 52],
            }
            a = base + _DIAG.size
            while a + 4 <= end:
                alen, atyp = _ATTR.unpack_from(data, a)
                if alen < 4:
                    break
                if atyp == INET_DIAG_INFO:
                    vlen = alen - 4
                    v = a + 4
                    if vlen >= 136:
                        rec["recv"] = _Q.unpack_from(data, v + 128)[0]
                        rec["sent"] = _Q.unpack_from(data, v + 200)[0] if vlen >= 208 else _Q.unpack_from(data, v + 120)[0]
                        if vlen >= 144:
                            rec["segs_out"] = _I.unpack_from(data, v + 136)[0]
                            rec["segs_in"] = _I.unpack_from(data, v + 140)[0]
                a += (alen + 3) & ~3
            out.append(rec)
        off += (ln + 3) & ~3
    return out, False


def diag_dump(family, proto, ext=0, states=STATES_ALL, sock_factory=None):
    """Dump the sockets of one family and protocol.  Raises OSError."""
    if sock_factory is None:
        def sock_factory():
            return socket.socket(socket.AF_NETLINK, socket.SOCK_RAW, NETLINK_SOCK_DIAG)
    s = sock_factory()
    try:
        s.settimeout(2.0)
        s.bind((0, 0))
        s.send(build_request(family, proto, ext, states))
        out = []
        for _ in range(4096):
            data = s.recv(1 << 18)
            recs, done = parse_diag(data)
            out += recs
            if done:
                return out
            if not data:
                break
        return out
    finally:
        s.close()


def diag_exact(items, sock, batch=96):
    """Look up known sockets one by one (no hash-table walk, about 20x cheaper than a dump when
    there are few sockets).  `items` is a list of (family, sid) from earlier records; `sock` a
    bound NETLINK_SOCK_DIAG socket kept open between calls.  Returns the records of the sockets
    that still exist (a closed socket answers -ENOENT).  Raises OSError if a reply is missing."""
    out = []
    for i in range(0, len(items), batch):
        chunk = items[i : i + batch]
        msgs = []
        for n, (fam, sid) in enumerate(chunk):
            body = struct.pack("=BBBBI", fam, socket.IPPROTO_TCP, 1 << (INET_DIAG_INFO - 1), 0, 0) + sid
            msgs.append(_NLHDR.pack(16 + len(body), SOCK_DIAG_BY_FAMILY, NLM_F_REQUEST, n + 1, 0) + body)
        sock.send(b"".join(msgs))
        want = len(chunk)
        got = 0
        while got < want:
            data = sock.recv(1 << 18)
            if not data:
                raise OSError(5, "netlink closed")
            errs = []
            recs, _done = parse_diag(data, errs)
            for _seq, err in errs:
                if err != 2:  # ENOENT: closed since the last dump
                    raise OSError(err, os.strerror(err))
            got += len(recs) + len(errs)
            out += recs
    return out


def tcp_opens(proc="/proc"):
    """ActiveOpens + PassiveOpens from /proc/net/snmp: it moves whenever any TCP connection is
    created (loopback too), so while it stands still no new socket can exist.  None if unreadable."""
    try:
        with open(os.path.join(proc, "net/snmp"), "r", errors="replace") as fh:
            lines = [ln for ln in fh.read().splitlines() if ln.startswith("Tcp:")]
    except OSError:
        return None
    if len(lines) < 2:
        return None
    names = lines[0].split()
    vals = lines[1].split()
    try:
        return int(vals[names.index("ActiveOpens")]) + int(vals[names.index("PassiveOpens")])
    except (ValueError, IndexError):
        return None


def udp_diag_present(proc="/proc", sys="/sys"):
    """True when the udp_diag module is loaded or built in.  Never loads it: asking the
    kernel for a UDP dump while it is absent would autoload the module as a side effect."""
    try:
        with open(os.path.join(proc, "modules"), "r", errors="replace") as fh:
            for line in fh:
                if line.startswith("udp_diag "):
                    return True
    except OSError:
        pass
    return os.path.isdir(os.path.join(sys, "module", "udp_diag"))


# ---------------------------------------------------------------------------
# the helper client
# ---------------------------------------------------------------------------


def _refuse_constant(name):
    """json.loads parse_constant: Infinity, -Infinity and NaN are not counters."""
    raise ValueError("not a number: %s" % name)


def query_helper(path=HELPER_SOCKET, deadline=HELPER_DEADLINE, limit=HELPER_MAX_BYTES, clock=time.monotonic):
    """One {"op":"dump"} round trip.  Returns the parsed reply dict or None."""
    end = clock() + deadline
    s = None
    try:
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.settimeout(deadline)
        s.connect(path)
        s.sendall(b'{"op":"dump"}\n')
        chunks = []
        total = 0
        while True:
            left = end - clock()
            if left <= 0:
                return None
            s.settimeout(left)
            data = s.recv(1 << 20)
            if not data:
                break
            chunks.append(data)
            total += len(data)
            if total > limit:
                return None
            if data.endswith(b"\n"):
                break
        obj = json.loads(b"".join(chunks).decode("utf-8", "replace"), parse_constant=_refuse_constant)
    except (OSError, ValueError):
        return None
    finally:
        if s is not None:
            try:
                s.close()
            except OSError:
                pass
    if not isinstance(obj, dict) or not isinstance(obj.get("sk"), dict):
        return None
    return obj


def _counters(table):
    """{"123": [rx, tx, ...]} -> {123: (rx, tx)}, skipping anything malformed."""
    out = {}
    if not isinstance(table, dict):
        return out
    for key, val in table.items():
        try:
            if isinstance(val, list) and len(val) >= 2:
                out[int(key)] = (int(val[0]), int(val[1]))
        except (TypeError, ValueError, OverflowError):
            continue
    return out


# ---------------------------------------------------------------------------
# the sampler
# ---------------------------------------------------------------------------


def _delta(prev, rx, tx):
    """Bytes since `prev` (an (rx, tx) pair or None).  A counter that went backwards was recreated."""
    if prev is None or rx < prev[0] or tx < prev[1]:
        return rx, tx
    return rx - prev[0], tx - prev[1]


def _proc_uid(value):
    info = getattr(value, "info", None)
    uid = getattr(info, "uid", None)
    if uid is None and isinstance(value, dict):
        uid = value.get("uid")
    return uid


def _proc_comm(value):
    info = getattr(value, "info", None)
    comm = getattr(info, "comm", None)
    if comm is None and isinstance(value, dict):
        comm = value.get("comm")
    return comm


class NetProc:
    def __init__(self, cfg=None, **kw):
        self.proc = kw.get("proc") or getattr(cfg, "proc", "/proc")
        self.sys = kw.get("sys") or getattr(cfg, "sys", "/sys")
        self.helper_path = kw.get("helper_path") or HELPER_SOCKET
        self.diag_fn = kw.get("diag_fn") or diag_dump
        self.helper_fn = kw.get("helper_fn") or (lambda: query_helper(self.helper_path))
        self.want_cgrp = bool(kw.get("want_cgrp", False))
        self.udp_fn = kw.get("udp_fn") or (lambda: udp_diag_present(self.proc, self.sys))
        self.perf = kw.get("perf") or time.perf_counter
        self._nl = None
        self.exact_fn = kw.get("exact_fn") or self._exact
        self.opens_fn = kw.get("opens_fn") or (lambda: tcp_opens(self.proc))
        self._uid = os.getuid()
        self.idle_interval = kw.get("idle_interval", IDLE_INTERVAL)
        self.rescan_interval = kw.get("rescan_interval", RESCAN_INTERVAL)
        self.netacct = "tcp"
        self._helper_retry_at = 0.0
        self._last_t = None
        self._last_result = None
        self._prev_tcp = {}  # cookie -> (recv, sent, segs_in, segs_out)
        self._prev_sk = {}  # cookie -> (rx, tx)
        self._prev_cg = {}  # cgroup id -> (rx, tx)
        self._prev_helper_t = None
        self._base_tcp = False
        self._base_ebpf = False
        self._fd_map = {}  # inode -> [pids]
        self._fd_time = None
        self._scan_time = -1e9
        self._holders = set()
        self._scanned = set()
        self._miss = {}  # inode -> time a scan last failed to find it
        self._comm = {}  # pid -> comm, only for pids that share a socket
        self._cookie_owner = {}  # cookie -> (pid, last used)
        self._cookie_inode = {}  # cookie -> (inode, learned) for the user's sockets, ebpf mode
        self._ck_miss = {}
        self._ck_time = 0.0
        self._known = None  # cookie -> record of the counted TCP sockets, for exact lookups
        self._opens = None
        self._full_t = -1e9
        self._udp_ok = None
        self._udp_checked = -1e9

    # -- mode ------------------------------------------------------------
    def probe(self):
        dump = self.helper_fn()
        self.netacct = "ebpf" if dump is not None else "tcp"
        return self.netacct

    def _helper(self, now):
        """The helper's dump, or None (and TCP mode) when it is absent, with a retry backoff."""
        if self.netacct != "ebpf" and now < self._helper_retry_at:
            return None
        dump = self.helper_fn()
        if dump is None:
            if self.netacct == "ebpf":
                self._base_ebpf = False
                self._prev_sk = {}
                self._prev_cg = {}
                self._prev_helper_t = None
                self._base_tcp = False
                self._prev_tcp = {}
            self.netacct = "tcp"
            self._helper_retry_at = now + HELPER_RETRY
            return None
        if self.netacct != "ebpf":
            self.netacct = "ebpf"
            self._base_tcp = False
            self._prev_tcp = {}
            self._base_ebpf = False
            self._prev_sk = {}
            self._prev_cg = {}
            self._prev_helper_t = None
        return dump

    # -- fd scan ---------------------------------------------------------
    def _scan_fds(self, procs, own_uid, only=None):
        m = {}
        proc = self.proc
        for pid, value in procs.items():
            if only is not None and pid not in only:
                continue
            uid = _proc_uid(value)
            if uid is not None and uid != own_uid:
                continue
            try:
                dfd = os.open("%s/%d/fd" % (proc, pid), os.O_RDONLY | os.O_DIRECTORY)
            except OSError:
                continue
            try:
                for name in os.listdir(dfd):
                    try:
                        target = os.readlink(name, dir_fd=dfd)
                    except OSError:
                        continue
                    if target.startswith("socket:["):
                        try:
                            m.setdefault(int(target[8:-1]), []).append(pid)
                        except ValueError:
                            continue
            except OSError:
                pass
            finally:
                os.close(dfd)
        return m

    def _full_scan(self, procs, own_uid, now):
        self._fd_map = self._scan_fds(procs, own_uid)
        self._fd_time = now
        self._holders = {pid for pids in self._fd_map.values() for pid in pids}
        self._scanned = set(procs)

    def _ensure_fds(self, procs, own_uid, now, moving):
        """Keep inode -> pid current.  A full scan every RESCAN_INTERVAL; in between, a socket that
        moved bytes but belongs to no known process triggers a scan of just the processes that
        already hold sockets plus the ones that appeared since (at most once a second), and only
        if that still misses it, a full scan.  An inode that stays unfound is retried after MISS_TTL."""
        if self._fd_time is None or now - self._fd_time >= self.rescan_interval:
            self._full_scan(procs, own_uid, now)
            missing = [i for i in moving if i not in self._fd_map]
        else:
            missing = [i for i in moving if i not in self._fd_map and now - self._miss.get(i, -1e9) > MISS_TTL]
            if not missing or now - self._scan_time < RESCAN_MIN_GAP:
                return
            only = self._holders | (set(procs) - self._scanned)
            found = self._scan_fds(procs, own_uid, only)
            self._scan_time = now
            for ino, pids in found.items():
                self._fd_map[ino] = pids
            self._holders |= {pid for pids in found.values() for pid in pids}
            missing = [i for i in missing if i not in self._fd_map]
            if missing:
                self._full_scan(procs, own_uid, now)
                missing = [i for i in missing if i not in self._fd_map]
        self._scan_time = now
        for ino in missing:
            self._miss[ino] = now
        if len(self._miss) > 256:
            self._miss = {k: v for k, v in self._miss.items() if now - v <= MISS_TTL}

    def _is_helper(self, pid, procs):
        comm = _proc_comm(procs.get(pid))
        if comm is None:
            comm = self._comm.get(pid)
            if comm is None:
                try:
                    with open("%s/%d/comm" % (self.proc, pid), "r", errors="replace") as fh:
                        comm = fh.read().strip()
                except OSError:
                    comm = ""
                self._comm[pid] = comm
        return comm.startswith(WINE_HELPERS)

    def _owner(self, inode, procs):
        """One pid per inode: wine's wineserver shares every socket with the game; prefer the game."""
        holders = self._fd_map.get(inode)
        if not holders:
            return None
        cands = [p for p in holders if p in procs]
        if not cands:
            return None
        if len(cands) == 1:
            return cands[0]
        return min(cands, key=lambda p: (self._is_helper(p, procs), p))

    # -- diag ------------------------------------------------------------
    def _exact(self, items):
        if self._nl is None:
            nl = socket.socket(socket.AF_NETLINK, socket.SOCK_RAW, NETLINK_SOCK_DIAG)
            nl.settimeout(2.0)
            nl.bind((0, 0))
            self._nl = nl
        try:
            return diag_exact(items, self._nl)
        except OSError:
            try:
                self._nl.close()
            except OSError:
                pass
            self._nl = None
            raise

    def _dump(self, proto, ext, states, families=(socket.AF_INET, socket.AF_INET6)):
        out = []
        for fam in families:
            try:
                out += self.diag_fn(fam, proto, ext, states)
            except OSError:
                if fam == socket.AF_INET:
                    raise
        return out

    def _udp_enabled(self, now):
        if now - self._udp_checked >= 30.0:
            self._udp_checked = now
            try:
                self._udp_ok = bool(self.udp_fn())
            except Exception:
                self._udp_ok = False
        return bool(self._udp_ok)

    # -- the tick --------------------------------------------------------
    def sample(self, procs_by_pid, own_uid=None, now=None, want=True, phys=None):
        t0 = self.perf()
        if own_uid is None:
            own_uid = os.getuid()
        if now is None:
            now = time.monotonic()
        procs = procs_by_pid or {}
        last = self._last_result
        if not want and last is not None and self._last_t is not None and now - self._last_t < self.idle_interval:
            res = dict(last)
            res["fresh"] = False
            res["ms"] = 0.0
            if phys is not None and res.get("attr"):
                res["attr"] = self._with_phys(res["attr"], phys)
            return res
        dt = None if self._last_t is None else now - self._last_t
        helper = self._helper(now)
        try:
            if helper is not None:
                res = self._ebpf_tick(helper, procs, own_uid, now, dt)
            else:
                res = self._tcp_tick(procs, own_uid, now, dt)
        except OSError as exc:
            res = {"per_pid": {}, "attr": None, "error": str(exc) or exc.__class__.__name__}
            self._base_tcp = False
            self._prev_tcp = {}
        self._last_t = now
        res["netacct"] = self.netacct
        res["fresh"] = True
        res.setdefault("udp", False)
        if res.get("attr") and phys is not None:
            res["attr"] = self._with_phys(res["attr"], phys)
        self._last_result = res
        res["ms"] = round((self.perf() - t0) * 1000.0, 3)
        return res

    @staticmethod
    def _with_phys(attr, phys):
        out = {"rx": attr["rx"], "tx": attr["tx"]}
        out["unattr_rx"] = max(0, int(phys[0]) - attr["rx"])
        out["unattr_tx"] = max(0, int(phys[1]) - attr["tx"])
        return out

    @staticmethod
    def _finish(acc, dt):
        per = {}
        rx = tx = 0
        for pid, (b_rx, b_tx) in acc.items():
            r = int(round(b_rx / dt))
            t = int(round(b_tx / dt))
            per[pid] = {"net_rx": r, "net_tx": t}
            rx += r
            tx += t
        return per, {"rx": rx, "tx": tx}

    def _tcp_records(self, now):
        """Counted TCP sockets of the sampler's user: a full dump when something may have been
        created (opens counter moved) or every FULL_EVERY seconds, else exact lookups of the
        sockets already known."""
        opens = self.opens_fn()
        full = self._known is None or opens is None or opens != self._opens or now - self._full_t >= FULL_EVERY
        recs = None
        if not full:
            items = [(r["fam"], r["sid"]) for r in self._known.values()]
            try:
                recs = self.exact_fn(items) if items else []
            except OSError:
                recs = None
        if recs is None:
            recs = self._dump(socket.IPPROTO_TCP, 1, STATES_COUNTING)
            self._full_t = now
        self._opens = opens
        self._known = {}
        out = []
        for r in recs:
            if r["uid"] != self._uid or not r["inode"] or r["loop"] or "recv" not in r or r["cookie"] == NO_COOKIE:
                continue
            self._known[r["cookie"]] = r
            out.append(r)
        return out

    def _tcp_tick(self, procs, own_uid, now, dt):
        self._uid = own_uid
        socks = self._tcp_records(now)
        prev = self._prev_tcp
        cur = {}
        moved = []  # (inode, rx, tx)
        baseline = self._base_tcp
        for r in socks:
            c = (r["recv"], r["sent"], r.get("segs_in", 0), r.get("segs_out", 0))
            cookie = r["cookie"]
            cur[cookie] = c
            if not baseline:
                continue
            p = prev.get(cookie)
            if p is None:
                p = (0, 0, 0, 0)
            d_rx = c[0] - p[0]
            d_tx = c[1] - p[1]
            if d_rx < 0 or d_tx < 0:  # counters never go backwards; a reused cookie restarts
                d_rx, d_tx, d_si, d_so = c[0], c[1], c[2], c[3]
            else:
                d_si = max(0, c[2] - p[2])
                d_so = max(0, c[3] - p[3])
            rx = d_rx + d_si * HEADER_BYTES
            tx = d_tx + d_so * HEADER_BYTES
            if rx or tx:
                moved.append((r["inode"], rx, tx))
        self._prev_tcp = cur
        self._base_tcp = True
        if not baseline or not dt or dt <= 0:
            return {"per_pid": {}, "attr": None}
        self._ensure_fds(procs, own_uid, now, [m[0] for m in moved])
        acc = {}
        for r in socks:  # a process that holds a live socket is known to use 0 B/s, not unknown
            pid = self._owner(r["inode"], procs)
            if pid is not None:
                acc[pid] = (0, 0)
        for inode, rx, tx in moved:
            pid = self._owner(inode, procs)
            if pid is None:
                continue
            a = acc.get(pid, (0, 0))
            acc[pid] = (a[0] + rx, a[1] + tx)
        per, attr = self._finish(acc, dt)
        return {"per_pid": per, "attr": attr}

    def _learn_cookies(self, own_uid, now, udp):
        """Full sock_diag dump (no byte counters needed): cookie -> inode for the user's sockets."""
        recs = self._dump(socket.IPPROTO_TCP, 0, STATES_ALL)
        if udp:
            try:
                recs += self._dump(socket.IPPROTO_UDP, 0, STATES_ALL)
            except OSError:
                pass
        ci = self._cookie_inode
        for r in recs:
            if r["uid"] == own_uid and r["inode"] and r["cookie"] != NO_COOKIE:
                ci[r["cookie"]] = (r["inode"], now)
        self._ck_time = now

    def _ebpf_tick(self, dump, procs, own_uid, now, dt):
        udp = self._udp_enabled(now)
        sk = _counters(dump.get("sk"))
        cg = _counters(dump.get("cgrp")) if self.want_cgrp else {}
        # time base: the helper's own clock when sane, else the sampler's
        ht = dump.get("t")
        span = dt
        if isinstance(ht, (int, float)) and self._prev_helper_t is not None:
            h = (ht - self._prev_helper_t) / 1000.0
            if 0.05 < h < 30.0:
                span = h
        self._prev_helper_t = ht if isinstance(ht, (int, float)) else None
        baseline = self._base_ebpf
        moved = []
        prev = self._prev_sk
        for cookie, (rx, tx) in sk.items():
            if not baseline:
                break
            d_rx, d_tx = _delta(prev.get(cookie), rx, tx)
            if d_rx or d_tx:
                moved.append((cookie, d_rx, d_tx))
        self._prev_sk = sk
        total_rx = total_tx = 0
        if baseline and self.want_cgrp:
            if cg:
                for key, (rx, tx) in cg.items():
                    d_rx, d_tx = _delta(self._prev_cg.get(key), rx, tx)
                    total_rx += d_rx
                    total_tx += d_tx
            else:  # cookie-only helper: the per-socket sum stands in for the cgroup total
                total_rx = sum(m[1] for m in moved)
                total_tx = sum(m[2] for m in moved)
        self._prev_cg = cg
        self._base_ebpf = True
        if not baseline or not span or span <= 0:
            return {"per_pid": {}, "attr": None, "udp": udp}
        # cookie -> inode: learned from a full dump, only when a socket that moved bytes is new to us
        ci = self._cookie_inode
        miss = self._ck_miss
        unknown = [c for c, _r, _t in moved if c not in ci and now - miss.get(c, -1e9) > MISS_TTL]
        if (unknown or not self._ck_time) and now - self._ck_time >= RESCAN_MIN_GAP:
            self._learn_cookies(own_uid, now, udp)
            for c in unknown:
                if c not in ci:
                    miss[c] = now
            if len(miss) > 512:
                self._ck_miss = {k: v for k, v in miss.items() if now - v <= MISS_TTL}
        need = [ci[c][0] for c, _r, _t in moved if c in ci]
        self._ensure_fds(procs, own_uid, now, need)
        acc = {}
        owners = self._cookie_owner
        for cookie in sk:
            hit = ci.get(cookie)
            if hit is not None:
                pid = self._owner(hit[0], procs)
                if pid is not None:
                    acc[pid] = (0, 0)
        for cookie, rx, tx in moved:
            pid = None
            hit = ci.get(cookie)
            if hit is not None:
                pid = self._owner(hit[0], procs)
            if pid is not None:
                owners[cookie] = (pid, now)
            else:
                old = owners.get(cookie)
                if old is not None and old[0] in procs and now - old[1] <= COOKIE_TTL:
                    pid = old[0]
                    owners[cookie] = (pid, now)
            if pid is None:
                continue
            a = acc.get(pid, (0, 0))
            acc[pid] = (a[0] + rx, a[1] + tx)
        if len(ci) > 8192 or len(owners) > 4096:
            live = sk
            self._cookie_inode = {k: v for k, v in ci.items() if k in live or now - v[1] <= COOKIE_TTL}
            self._cookie_owner = {k: v for k, v in owners.items() if now - v[1] <= COOKIE_TTL}
        per, attr = self._finish(acc, span)
        res = {"per_pid": per, "attr": attr, "udp": udp}
        if self.want_cgrp:
            res["cgrp"] = {"rx": int(round(total_rx / span)), "tx": int(round(total_tx / span))}
        return res
