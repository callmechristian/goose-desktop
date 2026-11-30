"""Per-process network accounting for the Task Manager (sockdiag.py).

Netlink payloads are built by hand and fed through fake sockets, /proc is a temporary
folder of symlinks, and the eBPF helper is a callable or a throwaway AF_UNIX server.  Nothing here
touches the real network tables, loads a kernel module or needs root.

    python3 -m unittest tests.test_taskmanager_netproc -v
"""
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import socket
import struct
import tempfile
import threading
import types
import unittest

ROOT = Path(__file__).resolve().parents[1]
SOCKDIAG = ROOT / "home/.local/lib/goose-taskmanager/sockdiag.py"
_spec = importlib.util.spec_from_file_location("goose_sockdiag", SOCKDIAG)
sd = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(sd)

UID = 1000
AF4, AF6 = socket.AF_INET, socket.AF_INET6


# ---------------------------------------------------------------------------
# netlink payload builders
# ---------------------------------------------------------------------------


def ip4(text):
    return socket.inet_aton(text) + b"\0" * 12


def ip6(text):
    return socket.inet_pton(AF6, text)


def tcp_info(recv, sent, segs_in, segs_out, acked=0, size=232):
    buf = bytearray(size)
    struct.pack_into("=Q", buf, 120, acked)
    struct.pack_into("=Q", buf, 128, recv)
    struct.pack_into("=I", buf, 136, segs_out)
    struct.pack_into("=I", buf, 140, segs_in)
    if size >= 208:
        struct.pack_into("=Q", buf, 200, sent)
    return bytes(buf)


def diag_msg(fam=AF4, state=1, src=None, dst=None, cookie=1, uid=UID, inode=100, info=None, seq=0, typ=20):
    src = src if src is not None else (ip4("192.168.1.5") if fam == AF4 else ip6("2001:db8::5"))
    dst = dst if dst is not None else (ip4("93.184.216.34") if fam == AF4 else ip6("2001:db8::9"))
    body = struct.pack("=BBBB", fam, state, 0, 0) + struct.pack("!HH", 40000, 443) + src + dst
    body += struct.pack("=I", 0)  # idiag_if
    body += struct.pack("=II", cookie & 0xFFFFFFFF, cookie >> 32)
    body += struct.pack("=IIIII", 0, 0, 0, uid, inode)
    assert len(body) == 72
    if info is not None:
        body += struct.pack("=HH", 4 + len(info), sd.INET_DIAG_INFO) + info
        body += b"\0" * (-len(body) % 4)
    return struct.pack("=IHHII", 16 + len(body), typ, 2, seq, 0) + body


def nl_done():
    return struct.pack("=IHHIII", 20, sd.NLMSG_DONE, 2, 0, 0, 0)


def nl_error(errno, seq=0):
    return struct.pack("=IHHIIi", 36, sd.NLMSG_ERROR, 0, seq, 0, -errno) + b"\0" * 16


class FakeNetlink:
    """Stands in for a NETLINK_SOCK_DIAG socket: replies are queued by send()."""

    def __init__(self, replies=None, on_send=None):
        self.sent = []
        self.replies = list(replies or [])
        self.on_send = on_send
        self.closed = False
        self.bound = None

    def settimeout(self, _t):
        pass

    def bind(self, addr):
        self.bound = addr

    def send(self, data):
        self.sent.append(data)
        if self.on_send:
            self.replies += self.on_send(data)

    def recv(self, _n):
        if not self.replies:
            return b""
        return self.replies.pop(0)

    def close(self):
        self.closed = True


# ---------------------------------------------------------------------------
# parsing and requests
# ---------------------------------------------------------------------------


class ParseTests(unittest.TestCase):
    def test_ipv4_record_with_tcp_info(self):
        data = diag_msg(cookie=0x1_0000_0002, inode=777, info=tcp_info(5000, 900, 40, 30)) + nl_done()
        recs, done = sd.parse_diag(data)
        self.assertTrue(done)
        self.assertEqual(len(recs), 1)
        r = recs[0]
        self.assertEqual((r["fam"], r["state"], r["uid"], r["inode"]), (AF4, 1, UID, 777))
        self.assertEqual(r["cookie"], 0x1_0000_0002)
        self.assertEqual((r["recv"], r["sent"], r["segs_in"], r["segs_out"]), (5000, 900, 40, 30))
        self.assertFalse(r["loop"])
        self.assertEqual(len(r["sid"]), 48)

    def test_short_tcp_info_falls_back_to_acked_for_sent(self):
        info = tcp_info(10, 0, 0, 0, acked=77, size=144)
        recs, _ = sd.parse_diag(diag_msg(info=info))
        self.assertEqual(recs[0]["recv"], 10)
        self.assertEqual(recs[0]["sent"], 77)
        self.assertEqual(recs[0]["segs_in"], 0)

    def test_too_short_tcp_info_is_ignored(self):
        recs, _ = sd.parse_diag(diag_msg(info=b"\0" * 64))
        self.assertNotIn("recv", recs[0])

    def test_no_attribute_no_counters(self):
        recs, done = sd.parse_diag(diag_msg())
        self.assertFalse(done)
        self.assertNotIn("recv", recs[0])

    def test_loopback_detection(self):
        cases = [
            (AF4, ip4("127.0.0.1"), ip4("127.0.0.1"), True),
            (AF4, ip4("192.168.1.5"), ip4("127.0.0.53"), True),
            (AF4, ip4("192.168.1.5"), ip4("192.168.1.5"), True),  # own address: the kernel routes it over lo
            (AF4, ip4("192.168.1.5"), ip4("192.168.1.9"), False),
            (AF4, ip4("0.0.0.0"), ip4("0.0.0.0"), False),  # unbound is not loopback
            (AF6, ip6("::1"), ip6("::1"), True),
            (AF6, ip6("::ffff:127.0.0.1"), ip6("2001:db8::1"), True),
            (AF6, ip6("2001:db8::5"), ip6("2001:db8::9"), False),
            (AF6, ip6("::"), ip6("::"), False),
        ]
        for fam, src, dst, loop in cases:
            recs, _ = sd.parse_diag(diag_msg(fam=fam, src=src, dst=dst))
            self.assertEqual(recs[0]["loop"], loop, (fam, src, dst))

    def test_error_message_raises_or_collects(self):
        with self.assertRaises(OSError) as cm:
            sd.parse_diag(nl_error(2))
        self.assertEqual(cm.exception.errno, 2)
        errs = []
        recs, _ = sd.parse_diag(nl_error(2, seq=5) + diag_msg(seq=6), errs)
        self.assertEqual(errs, [(5, 2)])
        self.assertEqual(len(recs), 1)

    def test_ack_with_errno_zero_is_not_an_error(self):
        recs, _ = sd.parse_diag(nl_error(0) + diag_msg())
        self.assertEqual(len(recs), 1)

    def test_truncated_data_is_not_fatal(self):
        data = diag_msg(info=tcp_info(1, 2, 3, 4))
        recs, done = sd.parse_diag(data[:-10])
        self.assertEqual(recs, [])
        self.assertFalse(done)

    def test_request_layout(self):
        req = sd.build_request(AF4, socket.IPPROTO_TCP, ext=1, states=0x2, seq=9)
        ln, typ, flags, seq, _pid = struct.unpack_from("=IHHII", req, 0)
        self.assertEqual((ln, typ, seq), (len(req), sd.SOCK_DIAG_BY_FAMILY, 9))
        self.assertEqual(flags, sd.NLM_F_REQUEST | sd.NLM_F_DUMP)
        fam, proto, ext, _pad, states = struct.unpack_from("=BBBBI", req, 16)
        self.assertEqual((fam, proto, ext, states), (AF4, socket.IPPROTO_TCP, 1 << 1, 2))
        self.assertEqual(len(req), 16 + 8 + 48)
        self.assertEqual(struct.unpack_from("=B", sd.build_request(AF4, 17, ext=0), 18)[0], 0)

    def test_dump_reads_until_done_and_closes(self):
        a = diag_msg(cookie=1, info=tcp_info(1, 1, 1, 1))
        b = diag_msg(cookie=2, info=tcp_info(2, 2, 2, 2))
        fake = FakeNetlink([a, b + nl_done()])
        recs = sd.diag_dump(AF4, socket.IPPROTO_TCP, 1, 0xFFF, sock_factory=lambda: fake)
        self.assertEqual([r["cookie"] for r in recs], [1, 2])
        self.assertTrue(fake.closed)
        self.assertEqual(fake.bound, (0, 0))
        self.assertEqual(len(fake.sent), 1)

    def test_dump_error_propagates_and_closes(self):
        fake = FakeNetlink([nl_error(13)])
        with self.assertRaises(OSError):
            sd.diag_dump(AF4, 6, 0, 0xFFF, sock_factory=lambda: fake)
        self.assertTrue(fake.closed)

    def test_exact_lookup_skips_closed_sockets(self):
        recs = [sd.parse_diag(diag_msg(cookie=c, inode=c))[0][0] for c in (1, 2, 3)]
        items = [(r["fam"], r["sid"]) for r in recs]

        def on_send(data):
            out = []
            off = 0
            while off < len(data):
                ln, typ, flags, seq, _ = struct.unpack_from("=IHHII", data, off)
                self.assertEqual((typ, flags), (sd.SOCK_DIAG_BY_FAMILY, sd.NLM_F_REQUEST))
                if seq == 2:
                    out.append(nl_error(2, seq))
                else:
                    out.append(diag_msg(cookie=seq, info=tcp_info(seq, seq, 1, 1), seq=seq))
                off += ln
            return [b"".join(out)]

        fake = FakeNetlink(on_send=on_send)
        got = sd.diag_exact(items, fake)
        self.assertEqual(sorted(r["cookie"] for r in got), [1, 3])
        # the request echoes the sockid of the earlier record
        body = fake.sent[0][16:]
        self.assertEqual(body[8:56], items[0][1])

    def test_exact_lookup_missing_reply_raises(self):
        r = sd.parse_diag(diag_msg())[0][0]
        fake = FakeNetlink()
        with self.assertRaises(OSError):
            sd.diag_exact([(r["fam"], r["sid"])], fake)

    def test_exact_lookup_other_error_raises(self):
        r = sd.parse_diag(diag_msg())[0][0]
        fake = FakeNetlink(on_send=lambda d: [nl_error(1, 1)])
        with self.assertRaises(OSError):
            sd.diag_exact([(r["fam"], r["sid"])], fake)

    def test_exact_lookup_batches(self):
        r = sd.parse_diag(diag_msg())[0][0]
        fake = FakeNetlink(on_send=lambda d: [nl_error(2, i + 1) for i in range(len(d) // 72)])
        self.assertEqual(sd.diag_exact([(r["fam"], r["sid"])] * 200, fake, batch=96), [])
        self.assertEqual(len(fake.sent), 3)


class ProcFilesTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="netproc-")
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.proc = os.path.join(self.tmp, "proc")
        self.sys = os.path.join(self.tmp, "sys")
        os.makedirs(os.path.join(self.proc, "net"))
        os.makedirs(self.sys)

    def test_tcp_opens(self):
        text = (
            "Ip: Forwarding DefaultTTL\nIp: 1 64\n"
            "Tcp: RtoAlgorithm RtoMin RtoMax MaxConn ActiveOpens PassiveOpens AttemptFails\n"
            "Tcp: 1 200 120000 -1 1788 213 7\n"
        )
        Path(self.proc, "net/snmp").write_text(text)
        self.assertEqual(sd.tcp_opens(self.proc), 2001)

    def test_tcp_opens_unreadable_or_odd(self):
        self.assertIsNone(sd.tcp_opens(self.proc))
        Path(self.proc, "net/snmp").write_text("Tcp: A B\nTcp: 1 2\n")
        self.assertIsNone(sd.tcp_opens(self.proc))

    def test_udp_diag_present(self):
        self.assertFalse(sd.udp_diag_present(self.proc, self.sys))
        Path(self.proc, "modules").write_text("tcp_diag 20480 0 - Live 0x0\ninet_diag 20480 1 tcp_diag, Live 0x0\n")
        self.assertFalse(sd.udp_diag_present(self.proc, self.sys))
        Path(self.proc, "modules").write_text("udp_diag 12288 0 - Live 0x0\n")
        self.assertTrue(sd.udp_diag_present(self.proc, self.sys))

    def test_udp_diag_builtin(self):
        os.makedirs(os.path.join(self.sys, "module/udp_diag"))
        self.assertTrue(sd.udp_diag_present(self.proc, self.sys))


# ---------------------------------------------------------------------------
# the sampler class
# ---------------------------------------------------------------------------


def rec(cookie, inode, recv=0, sent=0, segs_in=0, segs_out=0, uid=UID, loop=False, fam=AF4, tcp=True):
    r = {
        "fam": fam,
        "state": 1,
        "cookie": cookie,
        "uid": uid,
        "inode": inode,
        "loop": loop,
        "sid": struct.pack("=Q", cookie).ljust(48, b"\0"),
    }
    if tcp:
        r.update(recv=recv, sent=sent, segs_in=segs_in, segs_out=segs_out)
    return r


class Env:
    """A fake /proc of symlinks, scripted diag results and a scripted helper."""

    def __init__(self, test):
        self.tmp = tempfile.mkdtemp(prefix="netproc-")
        test.addCleanup(shutil.rmtree, self.tmp, True)
        self.proc = os.path.join(self.tmp, "proc")
        self.sys = os.path.join(self.tmp, "sys")
        os.makedirs(os.path.join(self.proc, "net"))
        os.makedirs(self.sys)
        self.procs = {}
        self.tcp = []  # records the next full TCP dump returns
        self.udp = []
        self.opens = 1
        self.helper = None  # dict reply, or None = absent
        self.calls = {"dump_tcp": 0, "dump_udp": 0, "exact": 0, "scans": 0}
        self.dump_args = []
        self.udp_on = True

    def add_proc(self, pid, comm="app", uid=UID, sockets=(), fd_dir=True):
        d = os.path.join(self.proc, str(pid), "fd")
        os.makedirs(d, exist_ok=True)
        Path(self.proc, str(pid), "comm").write_text(comm + "\n")
        for n, inode in enumerate(sockets):
            os.symlink("socket:[%d]" % inode, os.path.join(d, str(10 + n)))
        os.symlink("/dev/null", os.path.join(d, "0")) if not os.path.lexists(os.path.join(d, "0")) else None
        self.procs[pid] = types.SimpleNamespace(info=types.SimpleNamespace(uid=uid, comm=comm))

    def hold(self, pid, inode):
        d = os.path.join(self.proc, str(pid), "fd")
        os.symlink("socket:[%d]" % inode, os.path.join(d, str(100 + inode)))

    def diag(self, fam, proto, ext, states):
        self.dump_args.append((fam, proto, ext, states))
        if proto == socket.IPPROTO_TCP:
            self.calls["dump_tcp"] += 1
            return list(self.tcp) if fam == AF4 else []
        if proto == socket.IPPROTO_UDP:
            self.calls["dump_udp"] += 1
            return list(self.udp) if fam == AF4 else []
        raise AssertionError("unexpected protocol %r" % proto)

    def exact(self, items):
        self.calls["exact"] += 1
        wanted = {sid for _fam, sid in items}
        return [r for r in self.tcp if r["sid"] in wanted]

    def make(self, **kw):
        kw.setdefault("diag_fn", self.diag)
        kw.setdefault("exact_fn", self.exact)
        kw.setdefault("opens_fn", lambda: self.opens)
        kw.setdefault("helper_fn", lambda: self.helper)
        kw.setdefault("udp_fn", lambda: self.udp_on)
        net = sd.NetProc(types.SimpleNamespace(proc=self.proc, sys=self.sys, uid=UID), **kw)
        orig = net._scan_fds

        def counting(*a, **k):
            self.calls["scans"] += 1
            return orig(*a, **k)

        net._scan_fds = counting
        return net


class TcpModeTests(unittest.TestCase):
    def setUp(self):
        self.env = Env(self)
        self.env.add_proc(100, "chromium", sockets=[5001])
        self.env.add_proc(200, "curl", sockets=[5002])
        self.env.tcp = [rec(1, 5001, recv=1000, sent=100), rec(2, 5002, recv=0, sent=0)]
        self.net = self.env.make()

    def sample(self, now, want=True, phys=None):
        return self.net.sample(self.env.procs, UID, now, want, phys)

    def test_first_sample_is_baseline_only(self):
        res = self.sample(0.0)
        self.assertEqual(res["per_pid"], {})
        self.assertIsNone(res["attr"])
        self.assertEqual(res["netacct"], "tcp")
        self.assertTrue(res["fresh"])
        self.assertFalse(res["udp"])

    def test_rates_owner_and_header_estimate(self):
        self.sample(0.0)
        self.env.tcp = [
            rec(1, 5001, recv=1000 + 20000, sent=100 + 500, segs_in=15, segs_out=10),
            rec(2, 5002, recv=0, sent=0),
        ]
        res = self.sample(2.0)
        # (20000 + 15*52) / 2 s and (500 + 10*52) / 2 s
        self.assertEqual(res["per_pid"][100], {"net_rx": 10390, "net_tx": 510})
        self.assertEqual(res["per_pid"][200], {"net_rx": 0, "net_tx": 0})  # holds a socket: known idle, not unknown
        self.assertEqual(res["attr"], {"rx": 10390, "tx": 510})

    def test_unattributed_remainder_against_physical(self):
        self.sample(0.0)
        self.env.tcp = [rec(1, 5001, recv=10000, sent=100, segs_in=0, segs_out=0), rec(2, 5002)]
        res = self.sample(1.0, phys=(25000, 150))
        self.assertEqual(res["attr"], {"rx": 9000, "tx": 0, "unattr_rx": 16000, "unattr_tx": 150})
        # attributed above the interface total (clock skew): clamped, never negative
        res = self.sample(2.0, phys=(0, 0))
        self.assertEqual(res["attr"]["unattr_rx"], 0)
        self.assertEqual(res["attr"]["unattr_tx"], 0)

    def test_loopback_other_user_and_inode_zero_are_dropped(self):
        self.sample(0.0)
        self.env.add_proc(300, "steam", sockets=[5003])
        self.env.tcp = [
            rec(1, 5001, recv=1000, sent=100),
            rec(2, 5002),
            rec(3, 5003, recv=10**6, sent=10**6, loop=True),
            rec(4, 5004, recv=10**6, sent=10**6, uid=0),
            rec(5, 0, recv=10**6, sent=10**6),
        ]
        res = self.sample(1.0)
        self.assertEqual(res["attr"], {"rx": 0, "tx": 0})
        self.assertNotIn(300, res["per_pid"])

    def test_socket_first_seen_after_baseline_counts_from_creation_totals(self):
        self.sample(0.0)
        self.env.tcp.append(rec(9, 5001, recv=4000, sent=0))
        self.env.opens += 1
        res = self.sample(1.0)
        self.assertEqual(res["per_pid"][100]["net_rx"], 4000)

    def test_counter_going_backwards_restarts_without_negative(self):
        self.env.tcp = [rec(1, 5001, recv=9000, sent=9000, segs_in=50, segs_out=50)]
        self.sample(0.0)
        self.env.tcp = [rec(1, 5001, recv=100, sent=100, segs_in=1, segs_out=1)]
        res = self.sample(1.0)
        self.assertEqual(res["per_pid"][100], {"net_rx": 152, "net_tx": 152})

    def test_values_are_ints_never_negative_or_nan(self):
        self.sample(0.0)
        self.env.tcp = [rec(1, 5001, recv=3333, sent=777, segs_in=3, segs_out=2), rec(2, 5002, recv=5, sent=5)]
        res = self.sample(3.0, phys=(1, 1))
        for v in res["per_pid"].values():
            for k in ("net_rx", "net_tx"):
                self.assertIs(type(v[k]), int)
                self.assertGreaterEqual(v[k], 0)
        json.dumps(res, allow_nan=False)

    def test_wineserver_never_owns_a_shared_socket(self):
        env = Env(self)
        env.add_proc(10, "wineserver", sockets=[7001])
        env.add_proc(50, "Warframe.x64.ex", sockets=[7001])
        env.tcp = [rec(1, 7001, recv=0, sent=0)]
        net = env.make()
        net.sample(env.procs, UID, 0.0, True)
        env.tcp = [rec(1, 7001, recv=5000, sent=0)]
        res = net.sample(env.procs, UID, 1.0, True)
        self.assertEqual(res["per_pid"], {50: {"net_rx": 5000, "net_tx": 0}})
        self.assertEqual(res["attr"]["rx"], 5000)  # counted once

    def test_process_outside_the_sampler_view_is_not_an_owner(self):
        self.sample(0.0)
        self.env.tcp = [rec(1, 5001, recv=1000, sent=0), rec(2, 5002)]
        del self.env.procs[100]
        res = self.sample(1.0)
        self.assertNotIn(100, res["per_pid"])
        self.assertEqual(res["attr"]["rx"], 0)

    def test_other_users_processes_are_never_scanned(self):
        self.env.add_proc(400, "root-thing", uid=0, sockets=[5009])
        self.sample(0.0)
        self.env.tcp = [rec(1, 5009, recv=1000, sent=0)]
        res = self.sample(1.0)
        self.assertNotIn(400, res["per_pid"])

    def test_idle_sampling_when_nothing_is_visible(self):
        self.sample(0.0, want=False)
        self.env.tcp = [rec(1, 5001, recv=2000, sent=0), rec(2, 5002)]
        before = dict(self.env.calls)
        res = self.sample(1.0, want=False)  # inside the 2 s idle interval: previous result
        self.assertFalse(res["fresh"])
        self.assertEqual(self.env.calls, before)
        res = self.sample(2.0, want=False)
        self.assertTrue(res["fresh"])
        self.assertEqual(res["per_pid"][100]["net_rx"], 1000)  # 2000 B over 2 s
        # asking with want=True is never throttled
        res = self.sample(2.5, want=True)
        self.assertTrue(res["fresh"])

    def test_cached_result_gets_the_new_physical_numbers(self):
        self.sample(0.0)
        self.env.tcp = [rec(1, 5001, recv=1000, sent=0), rec(2, 5002)]
        self.sample(1.0, want=True, phys=(1500, 0))
        res = self.sample(1.5, want=False, phys=(5000, 0))
        self.assertFalse(res["fresh"])
        self.assertEqual(res["attr"]["unattr_rx"], 4000)

    def test_diag_failure_is_reported_not_raised(self):
        net = self.env.make(diag_fn=lambda *a: (_ for _ in ()).throw(OSError(13, "denied")))
        res = net.sample(self.env.procs, UID, 0.0, True)
        self.assertEqual(res["per_pid"], {})
        self.assertIn("denied", res["error"])
        self.assertIsNone(res["attr"])

    def test_ipv6_failure_is_ignored(self):
        calls = []

        def diag(fam, proto, ext, states):
            calls.append(fam)
            if fam == AF6:
                raise OSError(97, "no ipv6")
            return list(self.env.tcp)

        net = self.env.make(diag_fn=diag)
        res = net.sample(self.env.procs, UID, 0.0, True)
        self.assertNotIn("error", res)
        self.assertEqual(calls, [AF4, AF6])


class DumpGatingTests(unittest.TestCase):
    """The expensive full dump only runs when a new connection may exist."""

    def setUp(self):
        self.env = Env(self)
        self.env.add_proc(100, "chromium", sockets=[5001])
        self.env.tcp = [rec(1, 5001, recv=0, sent=0)]
        self.net = self.env.make()

    def tick(self, now):
        return self.net.sample(self.env.procs, UID, now, True)

    def test_exact_lookups_while_no_connection_was_opened(self):
        self.tick(0.0)
        self.assertEqual((self.env.calls["dump_tcp"], self.env.calls["exact"]), (2, 0))  # both families
        for i in range(1, 6):
            self.env.tcp = [rec(1, 5001, recv=i * 100, sent=0)]
            res = self.tick(float(i))
        self.assertEqual((self.env.calls["dump_tcp"], self.env.calls["exact"]), (2, 5))
        self.assertEqual(res["per_pid"][100]["net_rx"], 100)

    def test_new_connection_triggers_a_full_dump(self):
        self.tick(0.0)
        self.tick(1.0)
        self.env.opens += 1
        self.env.add_proc(200, "curl", sockets=[5002])
        self.env.tcp.append(rec(2, 5002, recv=800, sent=0))
        res = self.tick(2.0)
        self.assertEqual(self.env.calls["dump_tcp"], 4)
        self.assertEqual(res["per_pid"][200]["net_rx"], 800)
        self.assertEqual(self.env.calls["exact"], 1)

    def test_periodic_full_dump_even_without_opens_change(self):
        self.tick(0.0)
        for t in range(1, 12):
            self.tick(float(t))
        self.assertGreaterEqual(self.env.calls["dump_tcp"], 4)  # t=0 and t>=10

    def test_unreadable_opens_counter_means_always_full(self):
        net = self.env.make(opens_fn=lambda: None)
        net.sample(self.env.procs, UID, 0.0, True)
        net.sample(self.env.procs, UID, 1.0, True)
        self.assertEqual(self.env.calls["exact"], 0)

    def test_exact_failure_falls_back_to_a_full_dump(self):
        calls = []

        def exact(items):
            calls.append(1)
            raise OSError(5, "closed")

        net = self.env.make(exact_fn=exact)
        net.sample(self.env.procs, UID, 0.0, True)
        before = self.env.calls["dump_tcp"]
        self.env.tcp = [rec(1, 5001, recv=500, sent=0)]
        res = net.sample(self.env.procs, UID, 1.0, True)
        self.assertEqual(calls, [1])
        self.assertEqual(self.env.calls["dump_tcp"], before + 2)
        self.assertEqual(res["per_pid"][100]["net_rx"], 500)

    def test_closed_socket_leaves_the_known_set(self):
        self.tick(0.0)
        self.env.tcp = []
        res = self.tick(1.0)
        self.assertEqual(res["per_pid"], {})
        self.assertEqual(self.net._known, {})


class FdScanTests(unittest.TestCase):
    def setUp(self):
        self.env = Env(self)
        self.env.add_proc(100, "chromium", sockets=[5001])
        self.env.add_proc(101, "idle", sockets=[])
        self.env.tcp = [rec(1, 5001)]
        self.net = self.env.make()

    def tick(self, now, **kw):
        return self.net.sample(self.env.procs, UID, now, True, **kw)

    def test_full_scan_is_rare_and_targeted_scan_finds_new_holders(self):
        self.tick(0.0)
        self.tick(1.0)
        self.assertEqual(self.env.calls["scans"], 1)  # the second sample did the full scan
        # a new connection held by a process that held no socket before
        self.env.hold(101, 5002)
        self.env.opens += 1
        self.env.tcp.append(rec(2, 5002, recv=3000))
        res = self.tick(2.0)
        # targeted scan covers known holders only (100) -> miss -> full scan finds 101
        self.assertEqual(res["per_pid"][101]["net_rx"], 3000)
        self.assertEqual(self.env.calls["scans"], 3)

    def test_targeted_scan_is_enough_for_a_known_holder(self):
        self.tick(0.0)
        self.tick(1.0)
        scans = self.env.calls["scans"]
        self.env.hold(100, 5003)
        self.env.opens += 1
        self.env.tcp.append(rec(3, 5003, recv=700))
        res = self.tick(2.0)
        self.assertEqual(res["per_pid"][100]["net_rx"], 700)
        self.assertEqual(self.env.calls["scans"], scans + 1)

    def test_new_process_is_included_in_the_targeted_scan(self):
        self.tick(0.0)
        self.tick(1.0)
        scans = self.env.calls["scans"]
        self.env.add_proc(500, "newapp", sockets=[5005])
        self.env.opens += 1
        self.env.tcp.append(rec(5, 5005, recv=900))
        res = self.tick(2.0)
        self.assertEqual(res["per_pid"][500]["net_rx"], 900)
        self.assertEqual(self.env.calls["scans"], scans + 1)

    def test_unresolvable_inode_is_not_rescanned_every_tick(self):
        self.tick(0.0)
        self.tick(1.0)
        self.env.opens += 1
        self.env.tcp.append(rec(7, 5999, recv=100))
        self.tick(2.0)
        scans = self.env.calls["scans"]
        for i, t in enumerate((3.0, 4.0, 5.0, 6.0)):
            self.env.tcp = [rec(1, 5001), rec(7, 5999, recv=100 * (i + 2))]
            self.tick(t)
        self.assertEqual(self.env.calls["scans"], scans)  # inside MISS_TTL
        self.tick(14.0)  # a full scan is due anyway
        self.assertGreater(self.env.calls["scans"], scans)

    def test_unreadable_fd_directory_is_skipped(self):
        self.env.add_proc(600, "locked", sockets=[5006])
        os.chmod(os.path.join(self.env.proc, "600", "fd"), 0)
        self.addCleanup(os.chmod, os.path.join(self.env.proc, "600", "fd"), 0o755)
        self.tick(0.0)
        res = self.tick(1.0)  # must not raise even though one pid's fd dir is unreadable
        self.assertEqual(res["netacct"], "tcp")


class EbpfModeTests(unittest.TestCase):
    def setUp(self):
        self.env = Env(self)
        self.env.add_proc(100, "chromium", sockets=[5001, 5003])
        self.env.add_proc(200, "game", sockets=[5002])
        self.env.tcp = [rec(1, 5001, tcp=False), rec(2, 5002, tcp=False)]
        self.env.udp = [rec(3, 5003, tcp=False)]
        self.t = 1_000_000

        self.env.helper = self.dump(sk={1: (0, 0), 2: (0, 0), 3: (0, 0)})
        self.net = self.env.make()

    def dump(self, sk, cgrp=None, step=1000):
        self.t += step
        return {
            "t": self.t,
            "mode": "full",
            "cgrp": {str(k): list(v) for k, v in (cgrp or {}).items()},
            "sk": {str(k): [v[0], v[1], 0, 0] for k, v in sk.items()},
        }

    def tick(self, now, **kw):
        return self.net.sample(self.env.procs, UID, now, True, **kw)

    def test_probe_sets_the_mode(self):
        self.assertEqual(self.net.probe(), "ebpf")
        self.assertEqual(self.net.netacct, "ebpf")
        self.env.helper = None
        self.assertEqual(self.net.probe(), "tcp")

    def test_udp_and_tcp_join_through_cookie_inode_pid(self):
        self.net = self.env.make(want_cgrp=True)
        self.tick(0.0)
        self.env.helper = self.dump(
            sk={1: (30000, 600), 2: (0, 90000), 3: (7000, 1000)}, cgrp={77: (50000, 95000)}
        )
        res = self.tick(1.0, phys=(60000, 100000))
        self.assertEqual(res["netacct"], "ebpf")
        self.assertTrue(res["udp"])
        # pid 100 owns cookie 1 (tcp) and cookie 3 (udp)
        self.assertEqual(res["per_pid"][100], {"net_rx": 37000, "net_tx": 1600})
        self.assertEqual(res["per_pid"][200], {"net_rx": 0, "net_tx": 90000})
        self.assertEqual(res["attr"], {"rx": 37000, "tx": 91600, "unattr_rx": 23000, "unattr_tx": 8400})
        self.assertEqual(res["cgrp"], {"rx": 50000, "tx": 95000})
        # no segs*52 estimate in this mode and a byte-exact copy of the helper's numbers
        udp_dumps = [a for a in self.env.dump_args if a[1] == socket.IPPROTO_UDP]
        self.assertTrue(udp_dumps)
        self.assertTrue(all(a[2] == 0 for a in self.env.dump_args))  # no tcp_info requested

    def test_helper_clock_is_the_time_base(self):
        self.tick(0.0)
        self.env.helper = self.dump(sk={1: (10000, 0), 2: (0, 0), 3: (0, 0)}, step=2000)
        res = self.tick(1.0)  # the sampler thinks 1 s passed, the helper says 2 s
        self.assertEqual(res["per_pid"][100]["net_rx"], 5000)

    def test_insane_helper_clock_falls_back_to_sampler_time(self):
        self.tick(0.0)
        self.env.helper = self.dump(sk={1: (10000, 0), 2: (0, 0), 3: (0, 0)}, step=-5000)
        res = self.tick(2.0)
        self.assertEqual(res["per_pid"][100]["net_rx"], 5000)

    def test_closed_socket_still_attributes_its_last_bytes(self):
        self.tick(0.0)
        self.env.helper = self.dump(sk={1: (1000, 0), 2: (0, 0), 3: (0, 0)})
        self.tick(1.0)
        # the socket closes: gone from sock_diag and from /proc fd, but the helper still has its counters
        self.env.tcp = [rec(2, 5002, tcp=False)]
        os.unlink(os.path.join(self.env.proc, "100", "fd", "10"))
        self.env.opens += 1
        self.env.helper = self.dump(sk={1: (9000, 0), 2: (0, 0), 3: (0, 0)})
        res = self.tick(2.0)
        self.assertEqual(res["per_pid"][100]["net_rx"], 8000)

    def test_unknown_cookie_is_unattributed(self):
        self.tick(0.0)
        self.env.helper = self.dump(sk={1: (0, 0), 2: (0, 0), 3: (0, 0), 99: (5000, 5000)})
        res = self.tick(1.0, phys=(5000, 5000))
        self.assertEqual(res["attr"]["rx"], 0)
        self.assertEqual(res["attr"]["unattr_rx"], 5000)

    def test_other_users_cookie_is_unattributed(self):
        self.env.tcp.append(rec(50, 6001, uid=0, tcp=False))
        self.tick(0.0)
        self.env.helper = self.dump(sk={1: (0, 0), 2: (0, 0), 3: (0, 0), 50: (4000, 0)})
        res = self.tick(1.0)
        self.assertEqual(res["attr"]["rx"], 0)

    def test_without_udp_diag_udp_cookies_stay_unattributed_but_mode_is_ebpf(self):
        self.env.udp_on = False
        self.tick(0.0)
        self.env.helper = self.dump(sk={1: (1000, 0), 2: (0, 0), 3: (7000, 0)})
        res = self.tick(1.0)
        self.assertEqual(res["netacct"], "ebpf")
        self.assertFalse(res["udp"])
        self.assertEqual(res["per_pid"][100]["net_rx"], 1000)
        self.assertEqual(self.env.calls["dump_udp"], 0)

    def test_cgroup_table_is_not_parsed_or_reported_unless_asked_for(self):
        self.tick(0.0)
        self.env.helper = self.dump(sk={1: (1000, 0), 2: (0, 500), 3: (0, 0)}, cgrp={77: (5, 5)})
        orig = sd._counters
        seen = []
        sd._counters = lambda table: seen.append(table) or orig(table)
        self.addCleanup(setattr, sd, "_counters", orig)
        res = self.tick(1.0)
        self.assertNotIn("cgrp", res)
        self.assertEqual([t for t in seen if t and "77" in t], [])
        self.assertEqual(res["per_pid"][100]["net_rx"], 1000)

    def test_cookie_only_helper_estimates_the_cgroup_total_from_sockets(self):
        self.net = self.env.make(want_cgrp=True)
        self.tick(0.0)
        self.env.helper = self.dump(sk={1: (1000, 0), 2: (0, 500), 3: (0, 0)})
        res = self.tick(1.0)
        self.assertEqual(res["cgrp"], {"rx": 1000, "tx": 500})

    def test_recreated_map_entry_restarts_the_counter(self):
        self.tick(0.0)
        self.env.helper = self.dump(sk={1: (9000, 0), 2: (0, 0), 3: (0, 0)})
        self.tick(1.0)
        self.env.helper = self.dump(sk={1: (300, 0), 2: (0, 0), 3: (0, 0)})
        res = self.tick(2.0)
        self.assertEqual(res["per_pid"][100]["net_rx"], 300)

    def test_dumps_only_when_a_moved_cookie_is_unknown(self):
        self.tick(0.0)
        self.env.helper = self.dump(sk={1: (100, 0), 2: (0, 0), 3: (0, 0)})
        self.tick(1.0)
        n = self.env.calls["dump_tcp"]
        for i in range(2, 6):
            self.env.helper = self.dump(sk={1: (100 * i, 0), 2: (0, 0), 3: (0, 0)})
            self.tick(float(i))
        self.assertEqual(self.env.calls["dump_tcp"], n)  # cookie 1 stays known: no more sock_diag walks
        self.env.add_proc(300, "new", sockets=[5300])
        self.env.tcp.append(rec(40, 5300, tcp=False))
        self.env.helper = self.dump(sk={1: (900, 0), 2: (0, 0), 3: (0, 0), 40: (2000, 0)})
        res = self.tick(6.0)
        self.assertEqual(self.env.calls["dump_tcp"], n + 2)
        self.assertEqual(res["per_pid"][300]["net_rx"], 2000)

    def test_helper_going_away_falls_back_to_tcp_with_backoff(self):
        calls = []

        def helper():
            calls.append(1)
            return self.env.helper

        net = self.env.make(helper_fn=helper)
        net.sample(self.env.procs, UID, 0.0, True)
        self.assertEqual(net.netacct, "ebpf")
        self.env.helper = None
        res = net.sample(self.env.procs, UID, 1.0, True)
        self.assertEqual(res["netacct"], "tcp")
        n = len(calls)
        net.sample(self.env.procs, UID, 2.0, True)
        net.sample(self.env.procs, UID, 3.0, True)
        self.assertEqual(len(calls), n)  # no connect attempts inside the retry backoff
        net.sample(self.env.procs, UID, 7.0, True)
        self.assertEqual(len(calls), n + 1)
        self.env.helper = self.dump(sk={})
        net.sample(self.env.procs, UID, 13.0, True)
        self.assertEqual(net.netacct, "ebpf")

    def test_switching_modes_never_mixes_counters(self):
        net = self.env.make()
        net.sample(self.env.procs, UID, 0.0, True)
        self.env.helper = None
        self.env.tcp = [rec(1, 5001, recv=10**9, sent=0), rec(2, 5002, recv=0, sent=0)]
        net.sample(self.env.procs, UID, 1.0, True)  # tcp baseline
        self.env.tcp = [rec(1, 5001, recv=10**9 + 500, sent=0), rec(2, 5002)]
        res = net.sample(self.env.procs, UID, 6.0, True)
        self.assertEqual(res["netacct"], "tcp")
        self.assertEqual(res["per_pid"][100]["net_rx"], 100)  # 500 B over 5 s, not a lifetime total


class HelperClientTests(unittest.TestCase):
    """query_helper against a throwaway AF_UNIX server in a temp folder."""

    def serve(self, reply, expect=b'{"op":"dump"}\n'):
        d = tempfile.mkdtemp(prefix="netproc-sock-")
        self.addCleanup(shutil.rmtree, d, True)
        path = os.path.join(d, "s")
        srv = socket.socket(socket.AF_UNIX)
        srv.bind(path)
        srv.listen(1)
        seen = []

        def run():
            conn, _ = srv.accept()
            seen.append(conn.recv(256))
            if reply is not None:
                conn.sendall(reply)
            conn.close()
            srv.close()

        th = threading.Thread(target=run, daemon=True)
        th.start()
        self.addCleanup(th.join, 2)
        return path, seen

    def test_round_trip(self):
        body = {"t": 1, "cgrp": {"5": [1, 2]}, "sk": {"9": [3, 4, 5, 6]}}
        path, seen = self.serve(json.dumps(body).encode() + b"\n")
        got = sd.query_helper(path)
        self.assertEqual(got, body)
        self.assertEqual(seen, [b'{"op":"dump"}\n'])

    def test_missing_socket(self):
        self.assertIsNone(sd.query_helper("/nonexistent/netacct.sock"))

    def test_garbage_and_wrong_shape(self):
        path, _ = self.serve(b"not json\n")
        self.assertIsNone(sd.query_helper(path))
        path, _ = self.serve(b'{"error":"unsupported"}\n')
        self.assertIsNone(sd.query_helper(path))
        path, _ = self.serve(b"[1,2,3]\n")
        self.assertIsNone(sd.query_helper(path))

    def test_oversize_reply_is_refused(self):
        path, _ = self.serve(b'{"sk":{' + b'"1":[1,1,1,1],' * 1000 + b'"2":[1,1,1,1]}}\n')
        self.assertIsNone(sd.query_helper(path, limit=1000))

    def test_infinity_and_nan_are_refused(self):
        for body in (b'{"sk":{"1":[Infinity,1,1,1]}}\n', b'{"sk":{"1":[1,NaN,1,1]}}\n', b'{"sk":{},"t":-Infinity}\n'):
            path, _ = self.serve(body)
            self.assertIsNone(sd.query_helper(path), body)

    def test_reply_cap_is_four_mebibytes(self):
        self.assertEqual(sd.HELPER_MAX_BYTES, 4 << 20)

    def test_silent_server_times_out(self):
        path, _ = self.serve(None)
        self.assertIsNone(sd.query_helper(path, deadline=0.2))

    def test_counters_parser_skips_malformed_entries(self):
        got = sd._counters({"1": [5, 6, 7, 8], "x": [1, 2], "2": [1], "3": "no", "4": [None, 1]})
        self.assertEqual(got, {1: (5, 6)})
        self.assertEqual(sd._counters(None), {})
        # a float too large for int() must not raise (json also yields 1e999 as inf)
        self.assertEqual(sd._counters({"1": [float("inf"), 1], "2": [float("nan"), 1], "3": [4, 5]}), {3: (4, 5)})


class SafetyTests(unittest.TestCase):
    def test_module_is_stdlib_only_and_never_loads_modules(self):
        src = SOCKDIAG.read_text()
        imports = set(re.findall(r"^(?:import|from)\s+([a-zA-Z_][\w.]*)", src, re.M))
        self.assertEqual(imports, {"json", "os", "socket", "struct", "time"})
        for needle in ("subprocess", "modprobe", "sudo", "setcap", "/environ", "ptrace"):
            self.assertNotIn(needle, src)

    def test_udp_is_only_requested_when_the_module_is_present(self):
        env = Env(self)
        env.add_proc(100, "app", sockets=[5001])
        env.tcp = [rec(1, 5001, tcp=False)]
        env.helper = {"t": 1, "cgrp": {}, "sk": {"1": [0, 0, 0, 0]}}
        env.udp_on = False
        net = env.make()
        net.sample(env.procs, UID, 0.0, True)
        env.helper = {"t": 1001, "cgrp": {}, "sk": {"1": [10, 0, 0, 0]}}
        net.sample(env.procs, UID, 1.0, True)
        self.assertTrue(all(a[1] == socket.IPPROTO_TCP for a in env.dump_args))

    def test_never_reads_process_environments(self):
        env = Env(self)
        env.add_proc(100, "app", sockets=[5001])
        Path(env.proc, "100", "environ").write_text("SECRET=1")
        os.chmod(os.path.join(env.proc, "100", "environ"), 0)
        env.tcp = [rec(1, 5001, recv=1)]
        net = env.make()
        net.sample(env.procs, UID, 0.0, True)
        env.tcp = [rec(1, 5001, recv=2000)]
        res = net.sample(env.procs, UID, 1.0, True)
        self.assertEqual(res["per_pid"][100]["net_rx"], 1999)


if __name__ == "__main__":
    unittest.main()
