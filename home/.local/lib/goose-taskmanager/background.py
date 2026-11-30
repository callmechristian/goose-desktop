"""The background-apps helper of the dock (sampler.py --background, started as desktop-background-apps).

It lists what runs without a window and that the user would recognise (Steam after its window was
closed, Docker Engine, an autostarted tray app) so the dock can show them and quit them, instead of the
Task Manager.  It is the Task Manager's sampler used as a library: the same grouping, desktop entries,
window attribution, protection rules and guarded signalling.  What it adds is the classification, the
quit recipes and a very cheap way of noticing that anything changed.  Never sampled here: CPU, disk,
network and GPU figures, NVML, hwmon, `systemctl list-units`.

Protocol, JSON lines (commands on stdin, messages on stdout, diagnostics on stderr)
    <- {"type":"hello","version":1}
    <- {"type":"apps","seq":N,"apps":[APP, ...]}     the first time, then only when the list changed
    -> {"op":"refresh"}                              rebuild now (the popover opened), counting containers afresh
    -> {"op":"quit","key":K}  {"op":"force","key":K}
    <- {"type":"result","op":"quit"|"force","key":K,"ok":bool,"error":str,"code":str}
    -> {"op":"docker_status"}
    <- {"type":"docker","containers":N|null}        a fresh count of the running containers
    <- {"type":"error","where":"command","message":str}
  APP  {"key","name","icon","desktop","kind":"app"|"service","unit","procs","mem","since","subtitle",
        "quit":"steam"|"unit"|"terminate","open":"desktop"|null,"tray_hint":[...],"containers":N,"games":[...]}
  `icon` is a glyph of the kit's pinned set, `desktop` a desktop file id ("" for a service without one),
  `since` an epoch in seconds, `mem` bytes, `containers` only for Docker and only when it is known, `games`
  only for Steam and only while a game runs (their names: quitting Steam may end them).
  `error` is words for a person (empty when ok), `code` the word the sampler uses: gone, protected,
  not_yours, failed.

What is listed: an own-uid group of the sampler that has no mapped window, is not
protected and not a part of the desktop itself (PLUMBING_*), and is either an app with a real desktop
entry or one of KNOWN_SERVICES.  An app that has a window somewhere is not in the background, whatever
of it runs on outside the window's process tree (a crash handler that detached).  A newly windowless
app is listed only after SETTLE_S, and one that started less than STARTUP_S ago only after that:
launching an app or closing one must not flash the slot.

What it costs: nothing is scanned on a timer.  Every WATCH_S the unit directories under
the user manager's app.slice are listed, and Hyprland's socket2 says when a window opened or closed; the
list is rebuilt only when one of those moved, when asked (`refresh`), when a pending app is due, and at
least every FULL_S for the memory figures.  Docker's container count is read from its API socket at most
every DOCKER_EVERY_S, and only while docker.service has processes.  The process ends when stdin closes and
when its parent dies.

Every effect is injectable (the Config of the sampler, plus `spawn`, `docker`, `is_exe` and `getppid`
here), so the tests never signal, stop or start anything real.
"""
import ctypes
import json
import math
import os
import select
import signal
import socket
import subprocess
import threading
import time

PROTOCOL = 1

WATCH_S = 2.0           # how often the unit directories (and, without socket2, the window list) are looked at
BLIND_S = 5.0           # how often everything is rebuilt when the cgroup tree or the window list can't be read
FULL_S = 30.0           # the list is rebuilt at least this often, for the memory figures
MIN_GAP_S = 0.25        # between two rebuilds: a burst of window events costs one
EVENTS_EVERY_S = 0.25   # socket2 is read at most this often: a pointer sweeping over windows is hundreds of events
FOLLOW_S = 15.0         # after a quit the list is rebuilt every FOLLOW_EVERY_S, so the row goes when the app does
FOLLOW_EVERY_S = 1.0
SETTLE_S = 4.0          # a windowless app is listed after it has been one this long: its window may be about to open
STARTUP_S = 20.0        # ... and after it has run this long: an app that is still starting has no window yet either
DOCKER_EVERY_S = 10.0   # the container count is read at most this often ...
DOCKER_FRESH_S = 1.0    # ... or this often when a person asked (the popover opened, or a quit is being weighed)
DOCKER_TIMEOUT_S = 1.0
DOCKER_MAX_BYTES = 4 << 20
MEM_JITTER = 0.05       # a memory figure that moved less than this is not news
MAX_APPS = 24
TRAY_HINTS = 8
GAME_NAME_CUT = 40      # a game's name is cut here in the subtitle, which has room for little besides it

# User units that are apps without a desktop entry: what to call them, their glyph (the kit resolves it, so a
# glyph it does not have yet shows as a box) and what a tray item of theirs may call itself.
KNOWN_SERVICES = {
    "docker.service": {"name": "Docker Engine", "icon": "container", "tray": ("docker", "dockerd"), "containers": True},
    "podman.service": {"name": "Podman", "icon": "container", "tray": ("podman",)},
    "ollama.service": {"name": "Ollama", "icon": "brain", "tray": ("ollama",)},
    "syncthing.service": {"name": "Syncthing", "icon": "refresh-cw", "tray": ("syncthing",)},
}
# Parts of the desktop itself, by unit, program or desktop id: never listed, whatever else matches them.
PLUMBING_PREFIXES = ("goose-", "xhr1s-", "desktop-", "wayland-", "uwsm")
PLUMBING_NAMES = frozenset(("quickshell", "qs"))
# Apps that quit themselves cleanly (cloud sync, no crash dialogs), by desktop id: the programs that can ask the
# running instance to exit (the first that exists; ~ is the home folder) and the arguments that do.
APP_QUIT = {"steam": {"programs": ("/usr/bin/steam", "~/.local/share/Steam/steam.sh"), "args": ("-shutdown",)}}

ERROR_TEXT = {
    "gone": "It already closed",
    "protected": "It's part of the desktop",
    "not_yours": "Another user owns it",
    "failed": "The system refused",
}
_BYTE_UNITS = ("B", "KB", "MB", "GB", "TB")


def games_text(names):
    """The running games in a few words: the name of one (cut when it is long), the number of more."""
    if len(names) != 1:
        return "%d games" % len(names)
    name = names[0]
    return name if len(name) <= GAME_NAME_CUT else name[:GAME_NAME_CUT - 1].rstrip() + "\u2026"


def fmt_bytes(n):
    """Sizes as the kit writes them (GooseStyle.bytes): steps of 1024, one decimal under 10."""
    value = float(max(0, n))
    unit = 0
    while unit < len(_BYTE_UNITS) - 1 and math.floor(value + 0.5) >= 1024:
        value /= 1024
        unit += 1
    if unit and value < 10:
        tenth = math.floor(value * 10 + 0.5) / 10
        if tenth < 10:
            return "%.1f %s" % (tenth, _BYTE_UNITS[unit])
    return "%d %s" % (math.floor(value + 0.5), _BYTE_UNITS[unit])


# ---------------------------------------------------------------------------
# the Docker API (running containers), the process, the parent
# ---------------------------------------------------------------------------


def _unchunk(body):
    """The payload of a chunked HTTP body, or None while it is incomplete."""
    out = []
    while True:
        size_line, sep, rest = body.partition(b"\r\n")
        if not sep:
            return None
        try:
            size = int(size_line.split(b";")[0], 16)
        except ValueError:
            return None
        if size == 0:
            return b"".join(out)
        if len(rest) < size:
            return None
        out.append(rest[:size])
        body = rest[size + 2:]


def http_reply(data, eof):
    """(status, body) of an HTTP/1.x response once all of it is in `data` (`eof`: the peer closed), else None."""
    head, sep, body = data.partition(b"\r\n\r\n")
    if not sep:
        return None
    lines = head.split(b"\r\n")
    parts = lines[0].split(None, 2)
    if len(parts) < 2 or not parts[0].startswith(b"HTTP/") or not parts[1].isdigit():
        return None
    headers = {}
    for line in lines[1:]:
        name, _colon, value = line.partition(b":")
        headers[name.strip().lower()] = value.strip().lower()
    status = int(parts[1])
    if b"chunked" in headers.get(b"transfer-encoding", b""):
        payload = _unchunk(body)
        return None if payload is None else (status, payload)
    length = headers.get(b"content-length", b"")
    if length.isdigit():
        return (status, body[: int(length)]) if len(body) >= int(length) else None
    return (status, body) if eof else None


def docker_running(path, timeout=DOCKER_TIMEOUT_S):
    """The number of running containers (GET /containers/json on the API's unix socket), or None when the
    daemon doesn't answer.  A plain HTTP/1.0 request: http.client would add 3.5 MB of resident memory
    (the email package, ssl) to a helper that has a budget of 25 MB, for one GET."""
    deadline = time.monotonic() + timeout
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    data = b""
    reply = None
    try:
        sock.settimeout(timeout)
        sock.connect(path)
        sock.sendall(b"GET /containers/json HTTP/1.0\r\nHost: docker\r\nAccept: application/json\r\n\r\n")
        while len(data) < DOCKER_MAX_BYTES:
            left = deadline - time.monotonic()
            if left <= 0:
                return None
            sock.settimeout(left)
            chunk = sock.recv(65536)
            if not chunk:
                reply = http_reply(data, True)
                break
            data += chunk
            reply = http_reply(data, False)
            if reply:
                break
    except OSError:
        return None
    finally:
        sock.close()
    if not reply or reply[0] != 200:
        return None
    try:
        items = json.loads(reply[1])
    except ValueError:
        return None
    return len(items) if isinstance(items, list) else None


def default_spawn(argv, env):
    """Start a program detached (own session, no stdio) and let it run: (ok, error).  Nobody waits for
    its answer: the dock watches the app go instead."""
    try:
        proc = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                env=env, start_new_session=True, close_fds=True)
    except OSError as exc:
        return False, str(exc)
    threading.Thread(target=proc.wait, daemon=True).start()  # reaps it
    return True, ""


def die_with_parent(sig=signal.SIGTERM):
    """PR_SET_PDEATHSIG: the kernel sends `sig` when the parent process dies.  True when it is armed."""
    try:
        return ctypes.CDLL(None, use_errno=True).prctl(1, int(sig), 0, 0, 0) == 0
    except (OSError, AttributeError):
        return False


# ---------------------------------------------------------------------------
# the helper
# ---------------------------------------------------------------------------


class Background:
    def __init__(self, sm, sampler, spawn=None, docker=None, is_exe=None, getppid=None):
        self.sm = sm  # the sampler's module
        self.s = sampler
        self.cfg = sampler.cfg
        c = self.cfg
        self.spawn = spawn or default_spawn
        self.docker = docker or docker_running
        self.is_exe = is_exe or (lambda path: os.path.isfile(path) and os.access(path, os.X_OK))
        self.getppid = getppid or os.getppid
        self.ppid = self.getppid()
        self.emit = None  # set by serve(): where a worker thread's result goes
        slice_ = "user.slice/user-%d.slice/user@%d.service/app.slice" % (c.uid, c.uid)
        self.app_slice = os.path.join(c.sys, "fs/cgroup", slice_)
        self.docker_sock = os.path.join(c.run, "docker.sock")

        self.listed = {}  # key -> record of every app in the list the dock has
        self.sent = None  # [(app, lead)] of the last snapshot
        self.seq = 0
        self.first = {}  # key -> when it was first seen windowless (monotonic), while it stays so
        self.primed = False  # the first build lists what already runs at once
        self.pending_at = None  # when an app that is not listed yet is due
        self.docker_n = None
        self.docker_at = None
        self.docker_up = False  # docker.service has processes
        self.cg_seen = None
        self.win_seen = None
        self.want = False  # a rebuild is asked for
        self.recount = False  # ... and that one reads the container count afresh
        self.last_build = -1e9
        self.next_watch = 0.0
        self.next_full = 0.0
        self.follow_until = 0.0

    # -- classification ------------------------------------------------------

    def _plumbing(self, g, roots):
        """True for a part of the desktop itself: its unit or one of its root programs is named like one."""
        if g.unit.lower().startswith(PLUMBING_PREFIXES):
            return True
        for p in roots:
            for name in self.s.desktop_names(p.info) + [p.info.comm.lower()]:
                if name.startswith(PLUMBING_PREFIXES) or name in PLUMBING_NAMES:
                    return True
        return False

    def _wrapped(self, roots, by_pid, entry):
        """The program a shell script started, for each root that is a shell running one (bash steam.sh): the
        first process below it that is not a shell and that the app's desktop entry answers to, else the first
        that is not a shell.  A quit has to reach that program and not only its wrapper."""
        kids = {}
        for p in by_pid.values():
            kids.setdefault(p.ppid, []).append(p)
        out = []
        for root in roots:
            if not root.info.shell:
                continue
            queue = sorted(kids.get(root.pid, ()), key=lambda p: p.pid)
            seen = {root.pid}
            first = named = None
            while queue and named is None:
                p = queue.pop(0)
                if p.pid in seen:
                    continue
                seen.add(p.pid)
                if not self.sm.is_shell(p.info.argv):
                    first = first or p
                    if entry is not None and any(self.s.desktop.lookup(n) is entry for n in self.s.desktop_names(p.info)):
                        named = p
                else:
                    queue.extend(sorted(kids.get(p.pid, ()), key=lambda q: q.pid))
            if named or first:
                out.append(named or first)
        return out

    @staticmethod
    def _hints(entry, known):
        """The ids and names a tray item of this app may go by (lowercase; the shell compares them
        as lowercase letters and digits)."""
        out = []
        words = [entry.get(k) for k in ("id", "Name", "StartupWMClass", "Icon")] if entry else []
        if known:
            words += list(known.get("tray", ())) + [known["name"]]
        for text in words:
            text = (text or "").strip().lower()
            if text and "/" not in text and text not in out:
                out.append(text)
        return out[:TRAY_HINTS]

    @staticmethod
    def _games(groups):
        """The names of the Steam games that run, sorted: the sampler's `app:steam_app_N` groups, whether or not
        they have a window yet.  They run inside Steam's own scope, so quitting Steam may end them."""
        return sorted(g.name for key, g in groups.items() if key.startswith("app:steam_app_"))

    def _record(self, g, games=()):
        """The record of a windowless group that is an app the user would recognise, or None.  `games` are the
        Steam games that run (they are Steam's, not apps of their own here)."""
        s, c = self.s, self.cfg
        by_pid = {p.pid: p for p in g.members}
        roots = [by_pid[pid] for pid in g.roots if pid in by_pid]
        if not roots or self._plumbing(g, roots):
            return None
        known = KNOWN_SERVICES.get(g.unit) if g.kind == "svc" else None
        entry = None
        if known:
            kind, name = "service", known["name"]
            icon = s.icons.resolve(known["icon"], "", "", "box")
            desktop = ""
        else:
            rest = [p for p in sorted(by_pid.values(), key=lambda p: p.pid) if p not in roots]
            entry = s.group_entry(roots + rest)
            if (entry is None or entry.get("NoDisplay") or entry.get("Hidden")
                    or entry.get("Type", "Application") != "Application" or entry["id"].lower().startswith(PLUMBING_PREFIXES)):
                return None
            kind = "app"
            _ident, name, icon = s._identity(entry["id"])
            desktop = entry["id"] + ".desktop"
        ident = entry["id"].lower() if entry is not None else ""
        if ident in APP_QUIT:
            quit_ = ident
        elif g.unit.endswith(".service"):
            quit_ = "unit"
        else:
            quit_ = "terminate"
        ordered = sorted(by_pid.values(), key=lambda p: p.pid)
        return {
            "key": g.key, "unit": g.unit, "kind": kind, "name": name, "icon": icon, "desktop": desktop, "quit": quit_,
            "ident": ident, "games": list(games) if ident == "steam" else [],
            "procs": len(ordered), "mem": int(sum(p.mem for p in ordered)),
            "since": int(s.btime + min(p.start for p in ordered) / float(c.clk_tck)),
            "tray": self._hints(entry, known), "containers": bool(known and known.get("containers")),
            "members": [(p.pid, p.start) for p in ordered],
            "roots": [(p.pid, p.start) for p in roots],
            "wrapped": [(p.pid, p.start) for p in self._wrapped(roots, by_pid, entry)],
        }

    def build(self, now):
        """Scan, group and classify.  False when Hyprland's window list can't be read: without it every app
        looks windowless, so the list stays as it was."""
        s = self.s
        recount, self.recount = self.recount, False
        self.want = False
        self.last_build = now
        self.next_full = now + FULL_S
        s._refresh_clients(force=True)
        if not s._clients_ok:
            if self.pending_at is not None:
                self.pending_at = now + BLIND_S  # no window list, nothing to settle on: ask again in a while, not at once
            return False
        procs = s._scan(now, False, want_io=False)
        s.desktop.refresh()
        groups = s.build_groups(procs, False)
        wall = self.cfg.wall()
        games = self._games(groups)
        windowed = {key.partition(":")[2] for key, g in groups.items() if g.section == "apps" and g.windows}  # app:<identity>
        found = []
        for g in groups.values():
            if g.section != "background" or g.protected or g.own or not g.members:
                continue
            rec = self._record(g, games)
            # what runs on beside an app's window (a crash handler that detached) does not make it a background app
            if rec and rec["ident"] not in windowed:
                found.append(rec)
        self.docker_up = any(r["unit"] == "docker.service" for r in found)
        if not self.docker_up:
            self.docker_n = self.docker_at = None  # a daemon that stopped has no count to remember
        # An app is listed once it has been windowless for SETTLE_S and has run for STARTUP_S; what was
        # running when the helper started counts as settled.
        keys = {r["key"] for r in found}
        self.first = {k: t for k, t in self.first.items() if k in keys}
        ready, pending = [], None
        for rec in found:
            first = self.first.setdefault(rec["key"], now if self.primed else -math.inf)
            age = wall - rec["since"]
            if now >= first + SETTLE_S and age >= STARTUP_S:
                ready.append(rec)
            else:
                due = max(first + SETTLE_S, now + max(0.0, STARTUP_S - age) + 0.05)
                pending = due if pending is None else min(pending, due)
        self.primed = True
        self.pending_at = pending
        ready.sort(key=lambda r: (r["kind"] != "app", r["name"].casefold(), r["key"]))
        for rec in ready:
            if rec["containers"]:
                rec["count"] = self._containers(now, fresh=recount)
        self.listed = {r["key"]: r for r in ready[:MAX_APPS]}
        return True

    def _containers(self, now, fresh=False):
        """The running container count, read from the API at most every DOCKER_EVERY_S (DOCKER_FRESH_S when a person
        asked), only while the unit has processes (the daemon of an on-demand setup must not be started by a look
        at its socket)."""
        if not self.docker_up:
            self.docker_n = self.docker_at = None
            return None
        gap = DOCKER_FRESH_S if fresh else DOCKER_EVERY_S
        if self.docker_at is None or now - self.docker_at >= gap:
            self.docker_n = self.docker(self.docker_sock)
            self.docker_at = now
        return self.docker_n

    # -- the snapshot -------------------------------------------------------

    @staticmethod
    def _lead(rec):
        """The first words of the subtitle: what the app is doing."""
        if rec["kind"] == "app":
            return ("Running " + games_text(rec["games"])) if rec["games"] else "No window"
        n = rec.get("count")
        if n is None:
            return "Running"
        return "No containers running" if n == 0 else "%d container%s running" % (n, "" if n == 1 else "s")

    def _app(self, rec):
        lead = self._lead(rec)
        app = {
            "key": rec["key"], "name": rec["name"], "icon": rec["icon"], "desktop": rec["desktop"], "kind": rec["kind"],
            "unit": rec["unit"], "procs": rec["procs"], "mem": rec["mem"], "since": rec["since"],
            "subtitle": "%s · %s" % (lead, fmt_bytes(rec["mem"])), "quit": rec["quit"],
            "open": "desktop" if rec["kind"] == "app" and rec["desktop"] else None, "tray_hint": list(rec["tray"]),
        }
        if rec.get("count") is not None:
            app["containers"] = rec["count"]
        if rec["games"]:
            app["games"] = list(rec["games"])
        return app, lead

    @staticmethod
    def _same(old, new):
        """The same list as far as the dock cares: everything equal, a memory figure within MEM_JITTER."""
        if len(old) != len(new):
            return False
        for (a, lead_a), (b, lead_b) in zip(old, new):
            if lead_a != lead_b or a.keys() != b.keys() or any(a[k] != b[k] for k in a if k not in ("mem", "subtitle")):
                return False
            if abs(a["mem"] - b["mem"]) > MEM_JITTER * max(a["mem"], 1):
                return False
        return True

    def snapshot(self):
        """The `apps` message when the list changed since the last one (always the first time), else None."""
        new = [self._app(r) for r in self.listed.values()]
        if self.sent is not None and self._same(self.sent, new):
            return None
        self.sent = new
        self.seq += 1
        return {"type": "apps", "seq": self.seq, "apps": [a for a, _lead in new]}

    # -- the two cheap signals -----------------------------------------------

    def cgroup_dirs(self):
        """The unit directories under the user manager's app.slice and its sub-slices (a frozenset of names), or
        None when the tree can't be read.  Directories are told from files by the entry itself: no stat."""
        found = set()
        todo = [self.app_slice]
        cut = len(self.app_slice) + 1
        while todo:
            base = todo.pop()
            try:
                with os.scandir(base) as it:
                    for e in it:
                        if e.is_dir(follow_symlinks=False):
                            found.add(e.path[cut:])
                            if e.name.endswith(".slice"):
                                todo.append(e.path)
            except FileNotFoundError:
                if base == self.app_slice:
                    return None
            except OSError:
                return None
        return frozenset(found)

    def window_set(self):
        """The mapped windows as a frozenset of (pid, address), for a helper without socket2 events; None when
        Hyprland can't be asked."""
        s, c = self.s, self.cfg
        fn = c.clients_fn or (s.hypr.fetch if s.hypr.sock_dir() else None)
        if fn is None:
            return None
        try:
            clients = fn()
        except Exception:
            return None
        return None if clients is None else frozenset((cl["pid"], cl["address"]) for cl in clients)

    def watch(self, now):
        """Look at the two signals: True when one moved.  Without socket2 events (no Hyprland, or its socket
        broke) the window list itself is looked at too."""
        self.next_watch = now + WATCH_S
        moved = False
        dirs = self.cgroup_dirs()
        if dirs is None:
            self.next_watch = now + BLIND_S
            moved = True  # blind: rebuild on every look
        elif dirs != self.cg_seen:
            moved = True
        self.cg_seen = dirs
        if self.s.hypr.events is None:
            wins = self.window_set()
            if wins != self.win_seen:
                moved = True
            self.win_seen = wins
        return moved

    def step(self, now):
        """The work due at `now`: look at the signals, rebuild when one moved or something else is due, and
        return the messages (the snapshot, when the list changed)."""
        if now >= self.next_watch and self.watch(now):
            self.want = True
        following = now < self.follow_until and now - self.last_build >= FOLLOW_EVERY_S
        pending = self.pending_at is not None and now >= self.pending_at
        if (self.want or now >= self.next_full or pending or following) and now - self.last_build >= MIN_GAP_S:
            self.build(now)
            msg = self.snapshot()
            return [msg] if msg else []
        return []

    def start(self, now=None):
        """The first build, and the first `apps` message (sent even when the list is empty).  The two signals
        are baselined before it, so what moves during the build is seen by the next look."""
        now = self.cfg.clock() if now is None else now
        self.cg_seen = self.cgroup_dirs()
        if self.s.hypr.event_fd() is None:
            self.win_seen = self.window_set()
        try:
            self.build(now)
        except Exception as exc:
            self._guard("build", exc)
        self.next_watch = now + WATCH_S
        return self.snapshot()

    def wake_in(self, now):
        """Seconds until the next thing is due: a look at the signals, or a rebuild (never sooner than MIN_GAP_S
        after the last one)."""
        rebuilds = [self.next_full]
        if self.want:
            rebuilds.append(now)
        if self.pending_at is not None:
            rebuilds.append(self.pending_at)
        if now < self.follow_until:
            rebuilds.append(self.last_build + FOLLOW_EVERY_S)
        at = min(self.next_watch, max(min(rebuilds), self.last_build + MIN_GAP_S))
        return max(0.0, at - now)

    # -- quitting ------------------------------------------------------------

    @staticmethod
    def _result(op, key, code, error=None):
        text = "" if code is None else (error or ERROR_TEXT.get(code, "Something went wrong"))
        return {"type": "result", "op": op, "key": key, "ok": code is None, "error": text, "code": code or ""}

    def _alive(self, pids):
        """True while any of these (pid, start time) pairs is still the process that was listed."""
        for pid, start in pids:
            st = self.s._pid_state(pid)
            if st is not None and st[0] == start and st[1] != "Z":
                return True
        return False

    def _refusal(self, rec):
        """A code when the app may not be quit from here, read from the processes as they are now: one of them
        is protected (it may have become the desktop's since the list was built), or, for a service, its
        unit is the session's, the helper's own or not a plain unit name."""
        sm, s = self.sm, self.s
        for pid, start in rec["members"]:
            if s._check_target(pid, start, signal.SIGTERM) == "protected":
                return "protected"
        if rec["quit"] == "unit":
            unit = rec["unit"]
            own = s._static.get(self.cfg.pid)
            if not sm.UNIT_NAME_RE.match(unit) or unit.startswith("-"):
                return "failed"
            if unit.startswith(sm.NEVER_RESTART_PREFIXES + sm.SESSION_UNIT_PREFIXES) or (own and own.unit == unit):
                return "protected"
        return None

    def _quit_command(self, recipe):
        """The argv that asks an app to quit itself (APP_QUIT), or None when its program isn't there."""
        spec = APP_QUIT[recipe]
        for program in spec["programs"]:
            path = os.path.join(self.cfg.home, program[2:]) if program.startswith("~/") else program
            if self.is_exe(path):
                return [path] + list(spec["args"])
        return None

    def _signal(self, targets, sig_name, what):
        res = self.s._deliver(targets, sig_name, what)
        return None if res.get("ok") else res.get("error") or "failed"

    def _systemctl(self, *args):
        rc, _out, err = self.cfg.systemctl(["--user"] + list(args))
        if rc != 0:
            self.sm.log("systemctl --user %s -> rc=%s %s" % (" ".join(args), rc, self.sm.clean_text(err, 160)))
        return rc == 0

    def _ledger(self, unit):
        """Note a force-quit unit in the ended-by-user ledger; a ledger error never changes the result."""
        c = self.cfg
        try:
            c.ledger_fn(c.ledger_path, {"ts": c.wall(), "pid": 0, "ppid": 0, "start": 0, "comm": "",
                                        "unit": unit[:200], "sig": "KILL", "via": "background"})
        except Exception as exc:
            self.sm.log_limited("ledger", "ledger write failed: %s: %s" % (type(exc).__name__, exc))

    def _run_action(self, op, rec):
        """Do what quitting (or forcing) this record means: None when it was done, else the code."""
        key = rec["key"]
        if not self._alive(rec["members"]):
            return "gone"
        refusal = self._refusal(rec)
        if refusal:
            return refusal
        if rec["quit"] == "unit":
            unit = rec["unit"]
            if op == "quit":
                return None if self._systemctl("stop", "--no-block", unit) else "failed"
            # a queued stop first: Restart= would bring a killed service straight back
            self._systemctl("stop", "--no-block", unit)
            if not self._systemctl("kill", "-s", "SIGKILL", unit):
                return "failed"
            self._ledger(unit)
            return None
        if op == "force":
            return self._signal(rec["members"], "KILL", "background force %s" % key)
        argv = self._quit_command(rec["quit"]) if rec["quit"] in APP_QUIT else None
        # The recipe asks the running program to exit; with only its wrapper or a logger left it would start the app.
        if argv and self._alive(rec["wrapped"] or rec["roots"]):
            ok, err = self.spawn(argv, self.cfg.env)
            if not ok:
                self.sm.log("quit %s: %s failed (%s)" % (key, argv[0], err))
            return None if ok else "failed"
        # the app's own processes: the wrapped program first, then the wrappers and other roots
        targets = list(dict.fromkeys(rec["wrapped"] + rec["roots"]))
        return self._signal(targets, "TERM", "background quit %s" % key)

    def _act(self, op, key):
        rec = self.listed.get(key) if isinstance(key, str) else None
        if rec is None:
            self.sm.log("%s %s -> gone (not in the list)" % (op, key))
            return [self._result(op, key if isinstance(key, str) else "", "gone")]

        def run():
            try:
                code = self._run_action(op, rec)
            except Exception as exc:  # one bad action must not end the helper
                self.sm.log("%s %s failed: %s: %s" % (op, key, type(exc).__name__, exc))
                code = "failed"
            self.sm.log("%s %s -> %s" % (op, key, code or "ok"))
            if code is None:
                self.follow_until = self.cfg.clock() + FOLLOW_S
            if code is None or code == "gone":
                self.want = True  # the list moves on at once: the app goes, or the list was out of date
            return self._result(op, key, code)

        if self.cfg.async_restart and self.emit:
            def worker():
                try:
                    self.emit(run())
                except BrokenPipeError:
                    pass  # the shell is gone

            threading.Thread(target=worker, daemon=True).start()
            return []
        return [run()]

    def handle(self, cmd):
        """One command; the replies that are ready (a quit that runs on a worker thread answers by itself)."""
        op = cmd.get("op") if isinstance(cmd, dict) else None
        if op == "refresh":
            self.want = self.recount = True
            return []
        if op in ("quit", "force"):
            return self._act(op, cmd.get("key"))
        if op == "docker_status":
            return [{"type": "docker", "containers": self._containers(self.cfg.clock(), fresh=True)}]
        if op is None:
            return []
        return [{"type": "error", "where": "command", "message": "unknown op %s" % self.sm.clean_text(str(op), 40)}]

    # -- main loop ----------------------------------------------------------

    def _guard(self, what, exc):
        """An exception inside the loop: one stderr line a minute, then carry on."""
        if isinstance(exc, BrokenPipeError):
            raise exc
        self.sm.log_limited("guard-" + what, "%s failed: %s: %s" % (what, type(exc).__name__, exc))

    def serve(self, stdin_fd, out_write):
        """Run until stdin closes or the parent dies.  `out_write(line)` writes one output line."""
        lock = threading.Lock()
        c = self.cfg

        def emit(msg):
            line = json.dumps(msg, separators=(",", ":"), allow_nan=False)
            with lock:
                out_write(line + "\n")

        self.emit = emit
        emit({"type": "hello", "version": PROTOCOL})
        emit(self.start())
        buf = b""
        quiet_until = 0.0  # socket2 is left alone (its events pile up in the socket) until then
        try:
            while self.getppid() == self.ppid:
                now = c.clock()
                ev = self.s.hypr.event_fd()
                wait = self.wake_in(now)
                if ev is not None and now < quiet_until:
                    wait = min(wait, quiet_until - now)
                ready, _w, _x = select.select([stdin_fd] + ([ev] if ev is not None and now >= quiet_until else []), [], [], wait)
                if stdin_fd in ready:
                    try:
                        data = os.read(stdin_fd, 65536)
                    except OSError:
                        data = b""
                    if not data:
                        break
                    buf += data
                    while b"\n" in buf:
                        line, buf = buf.split(b"\n", 1)
                        line = line.strip()
                        if not line:
                            continue
                        try:
                            cmd = json.loads(line.decode("utf-8", "replace"))
                        except (ValueError, RecursionError):
                            self.sm.log_limited("badjson", "ignoring malformed command")
                            continue
                        try:
                            for reply in self.handle(cmd):
                                emit(reply)
                        except Exception as exc:
                            self._guard("command", exc)
                    if len(buf) > 1 << 20:
                        buf = b""
                if ev is not None and ev in ready:
                    quiet_until = now + EVENTS_EVERY_S
                    if self.s.hypr.drain_events() or self.s.hypr.events is None:
                        self.want = True  # a window opened or closed, or Hyprland went away
                try:
                    for msg in self.step(c.clock()):
                        emit(msg)
                except Exception as exc:
                    self._guard("step", exc)
        except BrokenPipeError:
            pass
        times = os.times()
        self.sm.log("exit: cpu=%.3fs (user %.3f sys %.3f)" % (times.user + times.system, times.user, times.system))


def run(sm, cfg, stdin_fd, write):
    """Entry of `sampler.py --background`: end with the parent, then serve until stdin closes."""
    die_with_parent()
    if os.getppid() != cfg.ppid:  # the parent was gone before the signal was armed
        return
    Background(sm, sm.Sampler(cfg)).serve(stdin_fd, write)
