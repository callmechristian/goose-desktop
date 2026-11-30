#!/usr/bin/python3 -I
"""GoOSe Task Manager sampler.

A long-running, stdlib-only (plus ctypes for NVML) sampler and action handler.
It speaks JSON lines: commands on stdin, messages on stdout, diagnostics on
stderr.  See the Task Manager spec, section 3.

    sampler.py --stream      long-running (the app starts it like this)
    sampler.py --once        one `hello` line and one full `tick` line
    sampler.py --background  the background-apps helper of the dock (background.py; desktop-background-apps)

Everything that touches the machine goes through the Config object, so the
tests can point it at fake /proc and /sys trees and inject the signal function,
the systemctl runner, the Hyprland client list and NVML.
"""
import ctypes
import json
import math
import os
import re
import select
import shlex
import signal
import socket
import subprocess
import sys
import threading
import time
import types

SCHEMA = 1
SIGNALS = {
    "TERM": signal.SIGTERM,
    "KILL": signal.SIGKILL,
    "STOP": signal.SIGSTOP,
    "CONT": signal.SIGCONT,
}
PF_KTHREAD = 0x00200000
SECTION_ORDER = {"agents": 0, "apps": 1, "background": 2, "system": 3}
# User units that make up the graphical session (the compositor, uwsm's binders,
# envelopes and the app daemon): ending one ends the session.
SESSION_UNIT_PREFIXES = ("wayland-wm", "wayland-session", "graphical-session")
NEVER_RESTART_PREFIXES = ("wayland-wm@", "wayland-session", "dbus", "pipewire", "wireplumber")
UNIT_NAME_RE = re.compile(r"^[A-Za-z0-9:_.@\\-]+\.service$")
_CTRL_RE = re.compile(
    # C0/C1 controls, bidi marks and embeddings, zero-width characters, the
    # line and paragraph separators (U+2028/2029) and the byte-order mark
    "[\x00-\x1f\x7f-\x9f\u061c\u200b-\u200f\u2028-\u202e\u2060-\u2069\ufeff]"
)
_STEAM_RE = re.compile(r"SteamLaunch AppId=(\d+)")
_TYPE_RE = re.compile(r"(?:^| )--type=([A-Za-z0-9_-]+)")
_ACF_NAME_RE = re.compile(r'"name"\s+"([^"]*)"')

_last_log = {}


def log(msg):
    """One stderr line per call."""
    try:
        sys.stderr.write("sampler: %s\n" % msg)
        sys.stderr.flush()
    except Exception:
        pass


def log_limited(key, msg, every=60.0):
    now = time.monotonic()
    if now - _last_log.get(key, -1e9) >= every:
        _last_log[key] = now
        log(msg)


def clean_text(text, limit=None):
    """Untrusted text: drop control and bidi characters, trim, cap."""
    if not text:
        return ""
    text = _CTRL_RE.sub(" ", text).strip()
    if limit is not None and len(text) > limit:
        text = text[:limit]
    return text


def num(value, digits=None):
    """A finite JSON number, never NaN or Infinity."""
    try:
        value = float(value)
    except (TypeError, ValueError):
        return 0
    if not math.isfinite(value):
        return 0
    if digits is not None:
        return round(value, digits)
    return value


def read_bytes(path, limit=-1):
    """Whole file (procfs files may need several reads), or None."""
    try:
        fd = os.open(path, os.O_RDONLY)
    except OSError:
        return None
    try:
        chunks = []
        got = 0
        while True:
            want = 65536 if limit < 0 else min(65536, limit - got)
            if want <= 0:
                break
            chunk = os.read(fd, want)
            if not chunk:
                break
            chunks.append(chunk)
            got += len(chunk)
        return b"".join(chunks)
    except OSError:
        return None
    finally:
        os.close(fd)


def read_small(path):
    """One read for a single-record procfs file (stat, statm, io), or None."""
    try:
        fd = os.open(path, os.O_RDONLY)
    except OSError:
        return None
    try:
        return os.read(fd, 4096)
    except OSError:
        return None
    finally:
        os.close(fd)


def read_text(path):
    data = read_bytes(path)
    if data is None:
        return None
    return data.decode("utf-8", "replace")


def read_int(path):
    text = read_text(path)
    if text is None:
        return None
    try:
        return int(text.strip())
    except ValueError:
        return None


def parse_range_list(text):
    out = []
    for part in (text or "").strip().split(","):
        part = part.strip()
        if not part:
            continue
        try:
            if "-" in part:
                lo, hi = part.split("-", 1)
                out.extend(range(int(lo), int(hi) + 1))
            else:
                out.append(int(part))
        except ValueError:
            return []
    return out


def _as_int(value):
    """An int from a JSON number (integral floats are fine), else None."""
    if isinstance(value, bool):
        return None
    if isinstance(value, int):
        return value
    if isinstance(value, float) and value.is_integer():
        return int(value)
    return None


def _file_name(path):
    """The last component of a path; Wine programs show Windows paths."""
    return re.split(r"[\\/]", path)[-1]


def prettify(name):
    name = re.sub(r"[-_.]+", " ", name or "").strip()
    return name[:1].upper() + name[1:] if name else ""


def unescape_unit(unit):
    """systemd's \\xNN escapes decoded as UTF-8 bytes ('caf\\xc3\\xa9' -> 'café'),
    cleaned for display."""
    def run(m):
        data = bytes(int(h, 16) for h in re.findall(r"\\x([0-9a-fA-F]{2})", m.group(0)))
        return data.decode("utf-8", "replace")

    return clean_text(re.sub(r"(?:\\x[0-9a-fA-F]{2})+", run, unit or ""))


_DBUS_UNIT_RE = re.compile(r"^dbus-:\d+\.\d+-(.+?)@\d+$")


def unit_stem(unit):
    """A unit name for people: '.service' off, and a D-Bus activated
    'dbus-:1.24-org.a11y.atspi.Registry@0.service' as 'org.a11y.atspi.Registry'."""
    name = unescape_unit(unit)
    if name.endswith(".service"):
        name = name[: -len(".service")]
    m = _DBUS_UNIT_RE.match(name)
    return m.group(1) if m else name


def scope_display(unit):
    """app-Hyprland-desktop\\x2dcommands-13863e01.scope -> desktop-commands."""
    name = unescape_unit(unit)
    for suffix in (".scope", ".service"):
        if name.endswith(suffix):
            name = name[: -len(suffix)]
    if name.startswith("app-"):
        name = name[4:]
        if name.startswith("Hyprland-"):
            name = name[len("Hyprland-"):]
    name = re.sub(r"-[0-9a-f]{8}$", "", name)
    return prettify(name) if name else unescape_unit(unit)


# ---------------------------------------------------------------------------
# configuration (every root and effect is injectable)
# ---------------------------------------------------------------------------


def default_systemctl(args):
    """Run systemctl; return (returncode, stdout, stderr)."""
    try:
        res = subprocess.run(
            ["systemctl"] + list(args),
            capture_output=True,
            text=True,
            timeout=40,
        )
        return res.returncode, res.stdout, res.stderr
    except (OSError, subprocess.SubprocessError) as exc:
        return 127, "", str(exc)


LEDGER_MAX_BYTES = 128 * 1024
LEDGER_KEEP_SECONDS = 7 * 86400
LEDGER_KEEP_LINES = 500


def write_ledger(path, entry):
    """Append one JSON line to the ended-by-user ledger (private; 0700 dir, 0600 file).
    Over LEDGER_MAX_BYTES the file is first rewritten with the last 7 days, at most 500 lines."""
    os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
    try:
        big = os.lstat(path).st_size > LEDGER_MAX_BYTES
    except OSError:
        big = False
    if big:
        _trim_ledger(path)
    line = (json.dumps(entry, separators=(",", ":")) + "\n").encode()
    fd = os.open(path, os.O_APPEND | os.O_CREAT | os.O_WRONLY | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
    try:
        os.write(fd, line)
    finally:
        os.close(fd)


def _trim_ledger(path):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC)
    with os.fdopen(fd, "rb") as fh:
        raw = fh.read()
    cutoff = time.time() - LEDGER_KEEP_SECONDS
    keep = []
    for ln in raw.decode("utf-8", "replace").splitlines():
        try:
            ts = float(json.loads(ln).get("ts", 0))
        except (ValueError, TypeError, AttributeError):
            continue
        if ts >= cutoff:
            keep.append(ln)
    keep = keep[-LEDGER_KEEP_LINES:]
    tmp = "%s.%d.tmp" % (path, os.getpid())
    tfd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600)
    try:
        with os.fdopen(tfd, "wb") as out:
            out.write(("\n".join(keep) + "\n" if keep else "").encode())
        os.replace(tmp, path)
    except Exception:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


class Config:
    def __init__(self, **kw):
        self.proc = kw.get("proc", "/proc")
        self.sys = kw.get("sys", "/sys")
        self.uid = kw.get("uid", os.getuid())
        self.home = kw.get("home", os.path.expanduser("~"))
        self.env = kw.get("env", dict(os.environ))
        self.run = kw.get("run") or self.env.get("XDG_RUNTIME_DIR") or "/run/user/%d" % self.uid
        self.pid = kw.get("pid", os.getpid())
        self.ppid = kw.get("ppid", os.getppid())
        self.clk_tck = kw.get("clk_tck") or os.sysconf("SC_CLK_TCK")
        self.page = kw.get("page") or os.sysconf("SC_PAGE_SIZE")
        self.kill_fn = kw.get("kill_fn", os.kill)
        self.systemctl = kw.get("systemctl", default_systemctl)
        self.clients_fn = kw.get("clients_fn")  # None: Hyprland socket
        self.nvml_factory = kw.get("nvml_factory", Nvml)
        self.clock = kw.get("clock", time.monotonic)
        self.wall = kw.get("wall", time.time)
        self.sleep = kw.get("sleep", time.sleep)
        self.statvfs = kw.get("statvfs", os.statvfs)
        self.settle = kw.get("settle", 0.15)  # seconds to wait before the alive check
        self.async_restart = kw.get("async_restart", False)
        self.app_dirs = kw.get("app_dirs") or [
            os.path.join(self.home, ".local/share/applications"),
            "/usr/share/applications",
        ]
        self.lucide_path = kw.get("lucide_path")
        # v2 backends: a factory (sampler -> object) replaces the real module, so tests inject fakes
        self.net_factory = kw.get("net_factory")
        self.gpu_factory = kw.get("gpu_factory")
        self.details_factory = kw.get("details_factory")
        self.startup_factory = kw.get("startup_factory")
        self.pci_ids = kw.get("pci_ids")  # a pci.ids file for the GPU names (default: hwdata's)
        self.nvml_api_factory = kw.get("nvml_api_factory")  # (nvml object) -> per-process api, or None
        self.use_units = kw.get("use_units", True)
        # the ended-by-user ledger goose-agent reads to tell "the user ended it" from "something killed it"
        self.ledger_path = kw.get("ledger_path") or os.path.join(self.home, ".local/state/goose-desktop/ended-by-user.jsonl")
        self.ledger_fn = kw.get("ledger_fn", write_ledger)  # (path, entry dict)
        here = os.path.dirname(os.path.abspath(__file__))
        self.here = kw.get("here", here)


# ---------------------------------------------------------------------------
# icons (kit resolver, optional)
# ---------------------------------------------------------------------------


class Icons:
    def __init__(self, cfg):
        self.module = None
        self.cache = {}
        paths = []
        if cfg.lucide_path:
            paths.append(cfg.lucide_path)
        paths.append(os.path.join(cfg.here, "..", "goose-style", "lucide.py"))
        paths.append(os.path.join(cfg.home, ".local/lib/goose-style/lucide.py"))
        for path in paths:
            if not os.path.isfile(path):
                continue
            try:
                import importlib.util

                spec = importlib.util.spec_from_file_location("goose_lucide", path)
                mod = importlib.util.module_from_spec(spec)
                spec.loader.exec_module(mod)
                if hasattr(mod, "resolve"):
                    self.module = mod
                    break
            except Exception as exc:  # pragma: no cover - defensive
                log_limited("icons", "lucide resolver unavailable: %s" % exc)

    def resolve(self, identifier="", app_id="", categories="", fallback="app-window"):
        key = (identifier, app_id, categories, fallback)
        hit = self.cache.get(key)
        if hit is not None:
            return hit
        out = fallback
        if self.module is not None:
            try:
                out = self.module.resolve(identifier, app_id, categories, fallback=fallback) or fallback
            except Exception:
                out = fallback
        self.cache[key] = out
        return out


STARTUP_OPS = ("unit_action", "autostart_set", "autostart_repair", "stop_scope", "journal")

# ---------------------------------------------------------------------------
# the v2 backends, loaded by path like lucide.py (each is optional)
# ---------------------------------------------------------------------------

BACKENDS = {"sockdiag": "sockdiag.py", "gpuprocs": "gpuprocs.py", "details": "details.py", "startup": "startup.py",
            "background": "background.py"}
VIEW_PAGES = ("apps", "processes", "performance", "startup", "services")
VIEW_SUBS = ("cpu", "memory", "gpu", "disk", "network")
VIEW_COLS = ("net", "gpu", "vram")
NET_GAP = 5.0  # seconds without net sampling after which the first sample is only a baseline
DEVICE_FRESH = 3.0  # seconds a per-process net or GPU reading may be shown after it was taken
SIDE_EVERY = 10.0  # Startup and Services refresh while shown
TOP_COUNT = 8


def load_backend(cfg, name):
    """The module `name` (see BACKENDS) loaded from the sampler's own folder, or None."""
    path = os.path.join(cfg.here, BACKENDS[name])
    if not os.path.isfile(path):
        return None
    try:
        import importlib.util

        spec = importlib.util.spec_from_file_location("goose_" + name, path)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod
    except Exception as exc:  # pragma: no cover - defensive
        log_limited("backend-" + name, "%s unavailable: %s" % (name, exc))
        return None


# ---------------------------------------------------------------------------
# NVML through ctypes
# ---------------------------------------------------------------------------


class _NvmlUtil(ctypes.Structure):
    _fields_ = [("gpu", ctypes.c_uint), ("memory", ctypes.c_uint)]


class _NvmlMem(ctypes.Structure):
    _fields_ = [("total", ctypes.c_ulonglong), ("free", ctypes.c_ulonglong), ("used", ctypes.c_ulonglong)]


class Nvml:
    """Minimal NVML client.  Constructing it initialises the library (about
    55 ms), so callers create it lazily and only while the GPU is awake."""

    def __init__(self, libname="libnvidia-ml.so.1"):
        self.lib = ctypes.CDLL(libname)
        rc = self.lib.nvmlInit_v2()
        if rc != 0:
            raise OSError("nvmlInit failed: %d" % rc)
        self.handles = {}

    def _handle(self, addr):
        handle = self.handles.get(addr)
        if handle is not None:
            return handle
        h = ctypes.c_void_p()
        bus = addr if len(addr.split(":")[0]) == 8 else "0000" + addr
        rc = self.lib.nvmlDeviceGetHandleByPciBusId_v2(bus.encode(), ctypes.byref(h))
        if rc != 0:
            rc = self.lib.nvmlDeviceGetHandleByIndex_v2(0, ctypes.byref(h))
            if rc != 0:
                raise OSError("nvml handle: %d" % rc)
        self.handles[addr] = h
        return h

    def name(self, addr):
        buf = ctypes.create_string_buffer(96)
        if self.lib.nvmlDeviceGetName(self._handle(addr), buf, 96) != 0:
            return ""
        return buf.value.decode("utf-8", "replace")

    def query(self, addr):
        h = self._handle(addr)
        out = {}
        util = _NvmlUtil()
        if self.lib.nvmlDeviceGetUtilizationRates(h, ctypes.byref(util)) == 0:
            out["busy"] = int(util.gpu)
        mem = _NvmlMem()
        if self.lib.nvmlDeviceGetMemoryInfo(h, ctypes.byref(mem)) == 0:
            out["mem_used"] = int(mem.used)
            out["mem_total"] = int(mem.total)
        temp = ctypes.c_uint()
        if self.lib.nvmlDeviceGetTemperature(h, 0, ctypes.byref(temp)) == 0:
            out["temp_c"] = int(temp.value)
        power = ctypes.c_uint()
        if self.lib.nvmlDeviceGetPowerUsage(h, ctypes.byref(power)) == 0:
            out["power_w"] = round(power.value / 1000.0, 1)
        return out


# ---------------------------------------------------------------------------
# desktop entries
# ---------------------------------------------------------------------------


def exec_basename(line):
    try:
        toks = shlex.split(line)
    except ValueError:
        toks = line.split()
    skip = {"env", "uwsm-app", "uwsm", "--", "sh", "bash", "nohup"}
    i = 0
    while i < len(toks):
        tok = toks[i]
        if tok in skip or ("=" in tok and not tok.startswith("/") and not tok.startswith("%")) or tok.startswith("-"):
            i += 1
            continue
        if tok.startswith("%"):
            i += 1
            continue
        return os.path.basename(tok).lower()
    return ""


def parse_desktop_file(text):
    """Return the [Desktop Entry] keys we use, or None."""
    entry = {}
    in_entry = False
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("["):
            in_entry = line == "[Desktop Entry]"
            continue
        if not in_entry or "=" not in line:
            continue
        key, value = line.split("=", 1)
        key = key.strip()
        if key in ("Name", "Icon", "StartupWMClass", "Exec", "Categories", "NoDisplay", "Hidden", "Type"):
            entry.setdefault(key, value.strip())
    if "Name" not in entry:
        return None
    return entry


class DesktopIndex:
    def __init__(self, dirs, clock=time.monotonic):
        self.dirs = list(dirs)
        self.clock = clock
        self.by_id = {}
        self.by_class = {}
        self.by_exec = {}
        self.mtimes = None
        self.checked = None
        self.version = 0
        self.refresh(force=True)

    def _mtimes(self):
        out = []
        for d in self.dirs:
            try:
                out.append(os.stat(d).st_mtime_ns)
            except OSError:
                out.append(None)
        return out

    def refresh(self, force=False):
        """Rebuild when a directory mtime changed (checked at most every 30 s)."""
        now = self.clock()
        if not force and self.checked is not None and now - self.checked < 30.0:
            return False
        self.checked = now
        mt = self._mtimes()
        if not force and mt == self.mtimes:
            return False
        self.mtimes = mt
        by_id, by_class, by_exec = {}, {}, {}
        for d in self.dirs:  # earlier dirs win
            try:
                names = sorted(os.listdir(d))
            except OSError:
                continue
            for fn in names:
                if not fn.endswith(".desktop"):
                    continue
                text = read_text(os.path.join(d, fn))
                if text is None:
                    continue
                entry = parse_desktop_file(text)
                if not entry:
                    continue
                did = fn[: -len(".desktop")]
                entry["id"] = did
                entry["NoDisplay"] = entry.get("NoDisplay", "").lower() == "true"
                entry["Hidden"] = entry.get("Hidden", "").lower() == "true"
                by_id.setdefault(did.lower(), entry)
                wm = entry.get("StartupWMClass", "").lower()
                if wm:
                    by_class.setdefault(wm, entry)
                base = exec_basename(entry.get("Exec", ""))
                if base:
                    by_exec.setdefault(base, entry)
        self.by_id, self.by_class, self.by_exec = by_id, by_class, by_exec
        self.version += 1
        return True

    def lookup(self, cls):
        key = (cls or "").lower()
        if not key:
            return None
        return self.by_id.get(key) or self.by_class.get(key) or self.by_exec.get(key)


# ---------------------------------------------------------------------------
# Hyprland
# ---------------------------------------------------------------------------


def parse_clients(text):
    """Parse `j/clients` JSON into [{pid, cls, title, address}], mapped only."""
    try:
        data = json.loads(text)
    except (TypeError, ValueError):
        return None
    if not isinstance(data, list):
        return None
    out = []
    for c in data:
        if not isinstance(c, dict):
            continue
        pid = c.get("pid")
        if not isinstance(pid, int) or pid <= 0:
            continue
        if c.get("mapped") is False:
            continue
        cls = c.get("initialClass") or c.get("class") or ""
        out.append(
            {
                "pid": pid,
                "cls": str(cls),
                "title": str(c.get("title") or ""),
                "address": str(c.get("address") or ""),
            }
        )
    return out


class Hypr:
    def __init__(self, cfg):
        self.cfg = cfg
        self.events = None
        self.dir_ = None

    def sock_dir(self):
        base = os.path.join(self.cfg.run, "hypr")
        sig = self.cfg.env.get("HYPRLAND_INSTANCE_SIGNATURE")
        if sig and os.path.isdir(os.path.join(base, sig)):
            return os.path.join(base, sig)
        try:
            dirs = [d for d in os.listdir(base) if os.path.isdir(os.path.join(base, d))]
        except OSError:
            return None
        if len(dirs) == 1:
            return os.path.join(base, dirs[0])
        return None

    def _request(self, d, payload):
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.settimeout(1.0)
        try:
            s.connect(os.path.join(d, ".socket.sock"))
            s.sendall(payload)
            chunks = []
            while True:
                chunk = s.recv(65536)
                if not chunk:
                    break
                chunks.append(chunk)
            return b"".join(chunks).decode("utf-8", "replace")
        finally:
            s.close()

    def fetch(self):
        """Return the client list, or None when Hyprland can't be read."""
        d = self.sock_dir()
        if d:
            try:
                clients = parse_clients(self._request(d, b"j/clients"))
                if clients is not None:
                    return clients
            except OSError:
                pass
        try:
            res = subprocess.run(["hyprctl", "clients", "-j"], capture_output=True, text=True, timeout=3)
            if res.returncode == 0:
                return parse_clients(res.stdout)
        except (OSError, subprocess.SubprocessError):
            pass
        return None

    def event_fd(self):
        """Non-blocking socket2 connection (lazily), or None."""
        if self.events is None:
            d = self.sock_dir()
            if not d:
                return None
            try:
                s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                s.connect(os.path.join(d, ".socket2.sock"))
                s.setblocking(False)
                self.events = s
            except OSError:
                self.events = None
                return None
        return self.events

    def drain_events(self):
        """True when an openwindow/closewindow event arrived."""
        s = self.events
        if s is None:
            return False
        dirty = False
        try:
            while True:
                data = s.recv(65536)
                if not data:
                    s.close()
                    self.events = None
                    break
                text = data.decode("utf-8", "replace")
                if "openwindow>>" in text or "closewindow>>" in text:
                    dirty = True
                if len(data) < 65536:
                    break
        except BlockingIOError:
            pass
        except OSError:
            self.events = None
        return dirty


# ---------------------------------------------------------------------------
# process model
# ---------------------------------------------------------------------------


def parse_cgroup(text, uid):
    """Return (manager, unit, in_session_slice) for a /proc/<pid>/cgroup body.

    manager is "user" for processes under this user's systemd --user manager,
    "system" for the system manager, "login" for a user.slice login scope."""
    path = ""
    for line in (text or "").splitlines():
        if line.startswith("0::"):
            path = line[3:]
            break
    if not path and text:
        first = text.splitlines()[0]
        path = first.split(":", 2)[-1]
    comps = [c for c in path.split("/") if c]
    own = "user@%d.service" % uid
    if own in comps:
        rest = comps[comps.index(own) + 1 :]
        unit = ""
        for c in rest:
            if c.endswith(".service") or c.endswith(".scope"):
                unit = c
                break
        return "user", unit, "session.slice" in rest
    if comps and comps[0] == "user.slice":
        for c in comps:
            if c.endswith(".scope"):
                return "login", c, False
        return "login", "", False
    unit = ""
    for c in comps:
        if c.endswith(".service") or c.endswith(".scope"):
            unit = c
            break
    return "system", unit, False


# Entity glyphs for the Quickshell instances this desktop runs, by label.
QUICKSHELL_ICONS = {
    "App launcher": "goose",
    "Desktop shell": "goose",
    "Task Manager": "activity",
    "GoOSe Settings": "settings-2",
    "Wallpaper": "image",
    "Camera bubble": "webcam",
    "Presenting overlay": "presentation",
}
AGENT_NAMES = {"claude": "Claude Code", "codex": "Codex", "kimi": "Kimi", "goose": "GoOSe agent"}
# The glyph of an agent group: the entity table's agent glyph for the GoOSe
# agent (Super+A), the generic bot for the coding agents.
AGENT_STATUS_TEXT = {"working": "Working", "waiting": "Needs you", "idle": "Idle"}
AGENT_ICONS = {"claude": "bot", "codex": "bot", "kimi": "bot", "goose": "message-square"}
GENERIC_ICONS = ("app-window", "message-square")


def quickshell_kind(argv, home):
    """(label, protected) for a quickshell command line; the label comes from
    an untrusted path or config name, so it is cleaned."""
    label, protected = _quickshell_kind(argv, home)
    return clean_text(label, 80) or "Quickshell", protected


def _quickshell_kind(argv, home):
    path = ""
    name = ""
    i = 1
    while i < len(argv):
        a = argv[i]
        if a in ("-p", "--path") and i + 1 < len(argv):
            path = argv[i + 1]
            i += 2
            continue
        if a.startswith("--path="):
            path = a[len("--path=") :]
        elif a in ("-c", "--config") and i + 1 < len(argv):
            name = argv[i + 1]
            i += 2
            continue
        elif a.startswith("--config="):
            name = a[len("--config=") :]
        i += 1
    if not path and not name:
        return "Desktop shell", True
    if not path:
        return prettify(name), False
    norm = path.rstrip("/")
    base = os.path.basename(norm)
    parent = os.path.basename(os.path.dirname(norm)) if base.endswith(".qml") else base
    if parent == "xhr1s-backgrounds" or "xhr1s-backgrounds" in norm.split("/"):
        return "Wallpaper", True
    if parent == "goose-launcher":
        return "App launcher", base == "resident.qml"
    if parent == "goose-notify":
        # The notification resident holds org.freedesktop.Notifications: protected like the wallpaper.
        return "Notifications", True
    names = {
        "goose-settings": "GoOSe Settings",
        "goose-taskmanager": "Task Manager",
        "goose-camera-bubble": "Camera bubble",
        "goose-present-overlay": "Presenting overlay",
    }
    return names.get(parent, parent or "Quickshell"), False


def python_script(argv):
    """The script basename (or module) of a python command line, or ''."""
    if not argv or not os.path.basename(argv[0]).startswith("python"):
        return ""
    i = 1
    while i < len(argv):
        a = argv[i]
        if a == "-m" and i + 1 < len(argv):
            return argv[i + 1]
        if a == "-c":
            return ""
        if a in ("-W", "-X", "-Q"):
            i += 2
            continue
        if a.startswith("-"):
            i += 1
            continue
        return os.path.basename(a)
    return ""


_JS_RUNTIMES = ("node", "nodejs", "bun", "deno")
# node flags that take a separate value (the script is the first plain argument after them)
_JS_VALUE_FLAGS = ("-r", "--require", "--import", "--loader", "--experimental-loader", "-C", "--conditions")
_JS_EVAL_FLAGS = ("-e", "--eval", "-p", "--print")


def js_script(argv):
    """The script basename of a node, nodejs, bun or deno command line, or ''."""
    if not argv or os.path.basename(argv[0]) not in _JS_RUNTIMES:
        return ""
    runtime = os.path.basename(argv[0])
    i = 1
    while i < len(argv):
        a = argv[i]
        if a in _JS_EVAL_FLAGS:
            return ""
        if a in _JS_VALUE_FLAGS:
            i += 2
            continue
        if a.startswith("-"):
            i += 1
            continue
        if runtime in ("bun", "deno") and a == "run":
            i += 1
            continue
        return os.path.basename(a)
    return ""


SHELLS = ("bash", "sh", "dash", "zsh", "fish")
# shell options that take a separate value (the script is the first plain argument after them)
_SHELL_VALUE_FLAGS = ("-o", "+o", "-O", "+O", "--rcfile", "--init-file")
_FISH_VALUE_FLAGS = ("-C", "-d", "-o", "-D", "-p")
# Names that many programs share (shells, interpreters, wrappers): they say nothing about the app, so a
# desktop entry is never looked up by one of them.  (Names that start with "python" count too.)
GENERIC_COMMANDS = frozenset(SHELLS) | frozenset((
    "env", "node", "nodejs", "bun", "deno", "perl", "ruby", "java", "electron", "wine", "wine64", "flatpak",
    "uwsm", "uwsm-app", "systemd", "systemd-run", "dbus-launch", "gdbus", "xdg-open", "sudo", "exe",
))


def is_shell(argv):
    """True for a shell interpreter's command line (a login shell is '-bash')."""
    return bool(argv) and os.path.basename(argv[0]).lstrip("-") in SHELLS


def shell_script(argv):
    """The script basename of a shell command line (bash steam.sh ...), or '' for an
    interactive shell or one that runs a command string (-c) or reads stdin (-s)."""
    if not is_shell(argv):
        return ""
    takes_value = _FISH_VALUE_FLAGS if os.path.basename(argv[0]).lstrip("-") == "fish" else _SHELL_VALUE_FLAGS
    i = 1
    while i < len(argv):
        a = argv[i]
        if a == "--":
            return os.path.basename(argv[i + 1]) if i + 1 < len(argv) else ""
        if a == "-":
            return ""
        if a in takes_value:
            i += 2
            continue
        if a.startswith("--") or (len(a) > 1 and a[0] in "-+"):
            if a[0] == "-" and not a.startswith("--") and ("c" in a[1:] or "s" in a[1:]):
                return ""
            i += 1
            continue
        return os.path.basename(a)
    return ""


class Info:
    """Static per-process data, read once per (pid, start, comm)."""

    __slots__ = (
        "pid", "start", "comm", "raw_comm", "uid", "user", "cmd", "argv", "exe", "manager", "unit",
        "in_session", "kernel", "protected", "base_label", "script", "shell", "chromium_type",
        "steam_app", "quickshell", "icon_cache", "cwd",
    )


class Proc:
    """One process in one scan."""

    __slots__ = ("pid", "start", "ppid", "state", "ticks", "mem", "threads", "cpu", "disk", "info")


class Group:
    __slots__ = (
        "key", "section", "name", "subtitle", "icon", "members", "roots", "windows", "unit",
        "status", "titles", "own", "protected", "can_end", "can_restart", "kind", "cpu", "mem", "disk",
        "has_disk", "hosts", "net_rx", "net_tx", "has_net", "dev",
    )

    def __init__(self, key, section, name="", icon="app-window"):
        self.key = key
        self.section = section
        self.name = name
        self.subtitle = ""
        self.icon = icon
        self.members = []
        self.roots = []
        self.windows = 0
        self.unit = ""
        self.status = None
        self.titles = []
        self.own = False
        self.protected = False
        self.can_end = False
        self.can_restart = False
        self.kind = ""
        self.cpu = 0.0
        self.mem = 0
        self.disk = 0
        self.has_disk = False
        self.hosts = []  # [{"name", "working"}] of the agents running inside this group
        self.net_rx = 0
        self.net_tx = 0
        self.has_net = False
        self.dev = {}  # gpuprocs.group_fields of the members: gpu, gpu_dev, vram (only what is known)


# ---------------------------------------------------------------------------
# the sampler
# ---------------------------------------------------------------------------


class Sampler:
    def __init__(self, cfg=None):
        self.cfg = cfg or Config()
        c = self.cfg
        self.icons = Icons(c)
        self.desktop = DesktopIndex(c.app_dirs, clock=c.clock)
        self.hypr = Hypr(c)
        self.view = {"page": "apps", "expanded": set(), "kernel": False, "mine": True, "interval": 1000,
                     "sub": "", "scope": "user", "cols": frozenset()}
        self.paused = False
        self.seq = 0
        self._emit_lock = threading.Lock()
        self.emit = None  # set by serve()

        # process state
        self._static = {}
        self._prev_ticks = {}  # pid -> (start, ticks)
        self._prev_io = {}  # pid -> (start, bytes)
        self._prev_mem = {}  # pid -> (start, rss pages, mem bytes, scan number)
        self._prev_proc_time = None
        self._procs = {}  # last scan
        self._groups = []
        self._groups_by_key = {}
        self._host_rows = {}  # pid -> [{name, working}] of the agents running inside that process
        self._agent_kinds = {}  # pid -> kind, from the latest grouping or Processes tick
        self._proc_scan_time = None
        self._pw = {}
        self._quick_cache = {}

        # sys state
        self._prev_cpu = None
        self._prev_cores = None
        self._prev_disk = {}
        self._prev_net = {}
        self._prev_rc6 = {}
        self._prev_sys_time = None
        self._sys = None
        self._slow = {}
        self._slow_time = None
        self._lists = {}
        self._missed_units = set()
        self._force_heavy = False
        self._heavy_time = None
        self._scan_n = 0
        self._nproc_total = 0
        self._fs = []
        self._fs_time = None
        self._nvml = None
        self._nvml_failed_at = None

        # v2 backends, created lazily (a view that does not need one never loads it)
        self._backends = {}
        self._net = None
        self._net_tried = False
        self._net_pp = {}  # pid -> {"net_rx", "net_tx"}
        self._net_pp_t = None
        self._net_t = None  # clock of the last net sample
        self._net_attr = None
        self._net_mode = ""
        self._gp = None
        self._gp_tried = False
        self._gpu_pp = {}  # pid -> gpuprocs entry
        self._gpu_pp_t = None
        self._gpu_n = 0
        self._gpu_names = None
        self._gpu_named = set()
        self._details = None
        self._startup = None
        self._startup_tried = False
        self._prot_cache = (set(), "")
        self._side_key = None
        self._side_time = -1e9
        self._side_force = False
        self._side_busy = False
        self._side_seq = 0

        # discovery
        self.btime = 0
        self.ncpu = 1
        self.cpu_ids = []
        self.gpus = []  # dicts: id, name, kind, addr, drm, vendor
        self._discover()
        self._init_gpu_names()

        # units / clients
        self._units_user = {}
        self._units_sys = {}
        self._units_user_time = None
        self._units_sys_time = None
        self._unit_miss_time = None
        self._clients = []
        self._clients_time = None
        self._clients_dirty = False
        self._clients_ok = False  # the last read of the window list worked
        self._ident_cache = {}
        self._ident_version = -1
        self._claude_cache = {}
        self._app_names = {}
        self._pending_results = []
        self._restart_lock = threading.Lock()
        self._error_times = {}

    # -- discovery ---------------------------------------------------------

    def _discover(self):
        c = self.cfg
        stat = read_text(os.path.join(c.proc, "stat")) or ""
        cpu_ids = []
        for line in stat.splitlines():
            if line.startswith("cpu") and line[3:4].isdigit():
                cpu_ids.append(int(line.split()[0][3:]))
            elif line.startswith("btime"):
                try:
                    self.btime = int(line.split()[1])
                except (IndexError, ValueError):
                    pass
        self.cpu_ids = cpu_ids
        self.ncpu = max(1, len(cpu_ids) or (os.cpu_count() or 1))
        # GPUs: PCI display controllers
        pci = os.path.join(c.sys, "bus/pci/devices")
        try:
            addrs = sorted(os.listdir(pci))
        except OSError:
            addrs = []
        n_intel = n_nv = n_amd = 0
        for addr in addrs:
            d = os.path.join(pci, addr)
            klass = (read_text(os.path.join(d, "class")) or "").strip()
            if not klass.startswith("0x03"):
                continue
            vendor = (read_text(os.path.join(d, "vendor")) or "").strip().lower()
            drm = ""
            try:
                cards = sorted(x for x in os.listdir(os.path.join(d, "drm")) if x.startswith("card") and "-" not in x)
                if cards:
                    drm = os.path.join(d, "drm", cards[0])
            except OSError:
                pass
            if vendor == "0x8086":
                gid = "intel" if n_intel == 0 else "intel%d" % n_intel
                n_intel += 1
                self.gpus.append({"id": gid, "name": "Intel Graphics", "kind": "igpu", "addr": addr, "drm": drm, "vendor": "intel", "dir": d})
            elif vendor == "0x10de":
                gid = "nvidia%d" % n_nv
                n_nv += 1
                self.gpus.append({"id": gid, "name": "NVIDIA GPU", "kind": "dgpu", "addr": addr, "drm": drm, "vendor": "nvidia", "dir": d})
            elif vendor == "0x1002":
                gid = "amd%d" % n_amd
                n_amd += 1
                kind = "igpu" if os.path.exists(os.path.join(d, "mem_info_vis_vram_total")) is False else "dgpu"
                self.gpus.append({"id": gid, "name": "AMD Radeon Graphics", "kind": kind, "addr": addr, "drm": drm, "vendor": "amd", "dir": d})

    def _nvml_obj(self):
        """Lazily create the NVML client; retry a failed init at most every 60 s."""
        if self._nvml is not None:
            return self._nvml
        now = self.cfg.clock()
        if self._nvml_failed_at is not None and now - self._nvml_failed_at < 60.0:
            return None
        try:
            self._nvml = self.cfg.nvml_factory()
        except Exception as exc:
            self._nvml_failed_at = now
            self._error("nvidia", "NVML unavailable: %s" % exc)
            return None
        return self._nvml

    def _nvidia_state(self, gpu):
        status = (read_text(os.path.join(gpu["dir"], "power/runtime_status")) or "").strip()
        if status == "active":
            return "active"
        if status:
            return "asleep"
        return "unknown"

    def _error(self, where, message):
        """Non-fatal error message, at most once a minute per `where`."""
        now = self.cfg.clock()
        last = self._error_times.get(where)
        if last is not None and now - last < 60.0:
            return
        self._error_times[where] = now
        log("%s: %s" % (where, message))
        if self.emit:
            self.emit({"t": "error", "where": where, "message": clean_text(str(message), 200)})

    # -- v2 backends -------------------------------------------------------

    def _backend(self, name):
        """The loaded module (cached), or None."""
        if name not in self._backends:
            self._backends[name] = load_backend(self.cfg, name)
        return self._backends[name]

    def _have(self, name):
        """True when the backend exists (not yet loaded: hello lists it without the import)."""
        c = self.cfg
        factory = {"sockdiag": c.net_factory, "gpuprocs": c.gpu_factory, "details": c.details_factory,
                   "startup": c.startup_factory}[name]
        return factory is not None or os.path.isfile(os.path.join(c.here, BACKENDS[name]))

    def _init_gpu_names(self):
        """Names from pci.ids while a GPU sleeps (NVML upgrades them once)."""
        mod = self._backend("gpuprocs") if self.gpus else None
        if mod is None:
            return
        try:
            extra = {"pci_ids": self.cfg.pci_ids} if self.cfg.pci_ids else {}
            self._gpu_names = mod.GpuNames(self.gpus, sys_root=self.cfg.sys, **extra)
            for g in self.gpus:
                g["name"] = self._gpu_names.name(g["id"], g["name"])
        except Exception as exc:  # pragma: no cover - defensive
            self._gpu_names = None
            log_limited("gpunames", "pci.ids names unavailable: %s" % exc)

    def _refine_name(self, g, nvml_name):
        """The GPU's real name once NVML gives it: the new name the first time it differs, else None."""
        if g["id"] in self._gpu_named:
            return None
        self._gpu_named.add(g["id"])
        nvml_name = clean_text(nvml_name, 96)
        if not nvml_name:
            return None
        if self._gpu_names is not None:
            new = self._gpu_names.upgrade(g["id"], nvml_name)
        else:
            new = nvml_name if nvml_name != g["name"] else None
        if new:
            g["name"] = new
        return new

    def _net_obj(self):
        if self._net is None and not self._net_tried:
            self._net_tried = True
            c = self.cfg
            try:
                if c.net_factory is not None:
                    self._net = c.net_factory(self)
                else:
                    mod = self._backend("sockdiag")
                    self._net = mod.NetProc(c) if mod is not None else None
            except Exception as exc:
                self._net = None
                self._error("network", "per-app network unavailable: %s" % exc)
        return self._net

    def _gpuprocs_obj(self):
        if self._gp is None and not self._gp_tried:
            self._gp_tried = True
            c = self.cfg
            try:
                if c.gpu_factory is not None:
                    self._gp = c.gpu_factory(self)
                else:
                    mod = self._backend("gpuprocs")
                    if mod is not None:
                        self._gp = mod.GpuProcs(self.gpus, proc=c.proc, sys_root=c.sys, uid=c.uid, clock=c.clock,
                                                nvml_api=self._nvml_api, hold_s=3.0)
            except Exception as exc:
                self._gp = None
                self._error("gpu", "per-process GPU unavailable: %s" % exc)
        return self._gp

    def _nvml_api(self):
        """The per-process NVML api, called only while an NVIDIA card is awake (GpuProcs checks)."""
        nv = self._nvml_obj()
        if nv is None:
            return None
        if self.cfg.nvml_api_factory is not None:
            return self.cfg.nvml_api_factory(nv)
        mod = self._backend("gpuprocs")
        try:
            return mod.NvmlProcApi.from_nvml(nv) if mod is not None else None
        except Exception as exc:
            self._error("nvidia", "per-process NVML unavailable: %s" % exc)
            return None

    def _details_obj(self):
        if self._details is None:
            c = self.cfg
            try:
                if c.details_factory is not None:
                    self._details = c.details_factory(self)
                else:
                    mod = self._backend("details")
                    if mod is not None:
                        self._details = mod.Details(proc=c.proc, uid=c.uid, clock=c.clock, clk_tck=c.clk_tck,
                                                    btime=self.btime or None, user_name=self._user_name)
            except Exception as exc:
                self._error("details", "details unavailable: %s" % exc)
        return self._details

    def _startup_obj(self):
        if self._startup is None and not self._startup_tried:
            self._startup_tried = True
            c = self.cfg
            try:
                if c.startup_factory is not None:
                    self._startup = c.startup_factory(self)
                else:
                    mod = self._backend("startup")
                    if mod is not None:
                        self._startup = mod.Startup.for_sampler(
                            c, icons=self.icons, lock=self._restart_lock,
                            protected_fn=lambda: set(self._prot_cache[0]), own_unit_fn=lambda: self._prot_cache[1])
            except Exception as exc:
                self._startup = None
                self._error("startup", "Startup unavailable: %s" % exc)
        return self._startup

    # -- hello -------------------------------------------------------------

    def hello(self):
        c = self.cfg
        cpu_model = ""
        info = read_text(os.path.join(c.proc, "cpuinfo")) or ""
        for line in info.splitlines():
            if line.startswith("model name"):
                cpu_model = clean_text(line.split(":", 1)[-1], 120)
                break
        mem = self._meminfo()
        out = {
            "t": "hello",
            "v": SCHEMA,
            "ncpu": self.ncpu,
            "cpu_model": cpu_model,
            "mem_total": mem.get("MemTotal", 0),
            "swap_total": mem.get("SwapTotal", 0),
            "hostname": clean_text((read_text(os.path.join(c.proc, "sys/kernel/hostname")) or "").strip(), 80),
            "boot": self.btime,
        }
        p = parse_range_list(read_text(os.path.join(c.sys, "devices/cpu_core/cpus")) or "")
        e = parse_range_list(read_text(os.path.join(c.sys, "devices/cpu_atom/cpus")) or "")
        if p or e:
            out["cores"] = {"p": p, "e": e}
        gpus = []
        for g in self.gpus:
            name = g["name"]
            if g["vendor"] == "nvidia" and self._nvidia_state(g) == "active":
                nv = self._nvml_obj()
                if nv is not None:
                    try:
                        name = nv.name(g["addr"]) or name
                    except Exception:
                        pass
                g["name"] = name
                self._gpu_named.add(g["id"])
                if self._gpu_names is not None:
                    self._gpu_names.upgrade(g["id"], name)
            gpus.append({"id": g["id"], "name": g["name"], "kind": g["kind"]})
        out["gpus"] = gpus
        out["disks"] = self._disk_list(fresh=True)
        out["nets"] = [{"id": n, "kind": k} for n, k in self._net_list(fresh=True)]
        features = ["tree"]
        for feature, backend in (("netproc", "sockdiag"), ("gpuproc", "gpuprocs"), ("details", "details")):
            if self._have(backend):
                features.append(feature)
        if self._have("startup"):
            features += ["startup", "services"]
        out["features"] = sorted(features, key=lambda f: ("netproc", "gpuproc", "details", "startup", "services", "tree").index(f))
        if "netproc" in features:
            net = self._net_obj()
            if net is not None:
                try:
                    out["netacct"] = self._net_mode = net.probe()
                except Exception as exc:
                    log_limited("netprobe", "netacct probe failed: %s" % exc)
        return out

    # -- system sampling ---------------------------------------------------

    def _meminfo(self):
        text = read_text(os.path.join(self.cfg.proc, "meminfo")) or ""
        out = {}
        for line in text.splitlines():
            key, _, rest = line.partition(":")
            parts = rest.split()
            if parts:
                try:
                    out[key] = int(parts[0]) * (1024 if len(parts) > 1 else 1)
                except ValueError:
                    pass
        return out

    def _psi(self):
        out = {}
        for name, key, kind in (("cpu", "cpu", "some"), ("memory", "mem", "some"), ("memory", "mem_full", "full"), ("io", "io", "some")):
            text = read_text(os.path.join(self.cfg.proc, "pressure", name))
            if not text:
                continue
            for line in text.splitlines():
                if line.startswith(kind + " "):
                    m = re.search(r"avg10=([0-9.]+)", line)
                    if m:
                        out[key] = num(m.group(1), 2)
        return out

    def _disk_list(self, fresh=False):
        now = self.cfg.clock()
        hit = self._lists.get("disk")
        if hit is not None and not fresh and now - hit[0] < 10.0:
            return hit[1]
        out = self._disk_list_read()
        self._lists["disk"] = (now, out)
        return out

    def _disk_list_read(self):
        sysd = os.path.join(self.cfg.sys, "block")
        try:
            names = sorted(os.listdir(sysd))
        except OSError:
            return []
        out = []
        for n in names:
            if not re.match(r"^(nvme\d+n\d+|sd[a-z]+|vd[a-z]+|xvd[a-z]+|mmcblk\d+)$", n):
                continue
            model = clean_text(read_text(os.path.join(sysd, n, "device/model")) or "", 60)
            size = (read_int(os.path.join(sysd, n, "size")) or 0) * 512
            d = {"id": n}
            if model:
                d["model"] = model
            if size:
                d["size"] = size
            out.append(d)
        return out

    def _net_list(self, fresh=False):
        now = self.cfg.clock()
        hit = self._lists.get("net")
        if hit is not None and not fresh and now - hit[0] < 10.0:
            return hit[1]
        out = self._net_list_read()
        self._lists["net"] = (now, out)
        return out

    def _net_list_read(self):
        base = os.path.join(self.cfg.sys, "class/net")
        try:
            names = sorted(os.listdir(base))
        except OSError:
            return []
        out = []
        for n in names:
            if n == "lo" or re.match(r"^(veth|docker|br-|virbr|vnet|tun|tap)", n):
                continue
            wifi = os.path.isdir(os.path.join(base, n, "wireless")) or os.path.isdir(os.path.join(base, n, "phy80211"))
            if wifi:
                kind = "wifi"
            elif (read_text(os.path.join(base, n, "type")) or "").strip() == "1":
                kind = "ethernet"
            else:
                kind = "other"
            out.append((n, kind))
        return out

    def _hwmon(self):
        """{name: [dirs]} resolved by name (the numbers are unstable)."""
        base = os.path.join(self.cfg.sys, "class/hwmon")
        out = {}
        try:
            names = sorted(os.listdir(base), key=lambda s: (len(s), s))
        except OSError:
            return out
        for n in names:
            d = os.path.join(base, n)
            name = (read_text(os.path.join(d, "name")) or "").strip()
            if name:
                out.setdefault(name, []).append(d)
        return out

    def _nvme_disks(self, ctrl_dir, ctrl):
        """Disk ids (nvme0n1 ...) of an NVMe controller: the namespaces listed
        under the controller's device directory (the hwmon device link points
        at /sys/class/nvme/<ctrl>), else the disks whose id starts with it."""
        if not ctrl:
            return []
        ns = re.compile(r"^%s(n\d+)$" % re.escape(ctrl))
        try:
            found = [e for e in os.listdir(ctrl_dir) if ns.match(e)]
        except OSError:
            found = []
        if not found:
            found = [d["id"] for d in self._disk_list() if ns.match(d["id"])]
        return sorted(found)

    def _slow_sample(self, heavy=True):
        """Values refreshed every 5 s.  The cheap ones (CPU frequency and
        package temperature) always; the heavy ones (NVMe, DIMM, Wi-Fi, ACPI
        temperatures and fans cost ~25 ms and wake the NVMe drives) only when
        the Performance page is showing."""
        c = self.cfg
        out = {}
        # average CPU frequency
        freqs = []
        cpu_base = os.path.join(c.sys, "devices/system/cpu")
        for i in self.cpu_ids:
            v = read_int(os.path.join(cpu_base, "cpu%d/cpufreq/scaling_cur_freq" % i))
            if v:
                freqs.append(v)
        if freqs:
            out["freq_mhz"] = int(round(sum(freqs) / len(freqs) / 1000.0))
        hw = self._hwmon()
        # package temperature
        temp = None
        for d in hw.get("coretemp", []):
            for k in range(1, 40):
                label = (read_text(os.path.join(d, "temp%d_label" % k)) or "").strip()
                if label.startswith("Package"):
                    v = read_int(os.path.join(d, "temp%d_input" % k))
                    if v is not None:
                        temp = v / 1000.0
                        break
            if temp is None:
                v = read_int(os.path.join(d, "temp1_input"))
                if v is not None:
                    temp = v / 1000.0
            if temp is not None:
                break
        if temp is None:
            for d in hw.get("k10temp", []):
                v = read_int(os.path.join(d, "temp1_input"))
                if v is not None:
                    temp = v / 1000.0
                    break
        if temp is not None:
            out["temp_c"] = int(round(temp))
        if not heavy:
            return out
        # other temperatures
        temps = []
        nvmes = []
        disk_temps = {}
        for d in hw.get("nvme", []):
            v = read_int(os.path.join(d, "temp1_input"))
            if v is None:
                continue
            dev = os.path.realpath(os.path.join(d, "device")) if os.path.exists(os.path.join(d, "device")) else ""
            link = os.path.basename(dev)
            nvmes.append((link, v / 1000.0))
            for disk in self._nvme_disks(dev, link):
                disk_temps[disk] = int(round(v / 1000.0))
        nvmes.sort()
        for idx, (link, c_) in enumerate(nvmes):
            label = "NVMe" if len(nvmes) == 1 else "NVMe %s" % (re.sub(r"\D", "", link) or idx)
            temps.append({"label": label, "c": int(round(c_))})
        mem_t = []
        for d in hw.get("spd5118", []):
            v = read_int(os.path.join(d, "temp1_input"))
            if v is not None:
                mem_t.append(v / 1000.0)
        if mem_t:
            temps.append({"label": "Memory", "c": int(round(max(mem_t)))})
        for d in hw.get("iwlwifi_1", []) + hw.get("iwlwifi", []):
            v = read_int(os.path.join(d, "temp1_input"))
            if v is not None:
                temps.append({"label": "Wi-Fi", "c": int(round(v / 1000.0))})
                break
        for d in hw.get("acpitz", []):
            v = read_int(os.path.join(d, "temp1_input"))
            if v is not None:
                temps.append({"label": "System", "c": int(round(v / 1000.0))})
                break
        if temps:
            out["temps"] = temps
        if disk_temps:
            out["disk_temps"] = disk_temps  # {disk id: C}, merged into sys.disk
        # fans
        fans = []
        for name in sorted(hw):
            for d in hw[name]:
                try:
                    entries = sorted(os.listdir(d))
                except OSError:
                    continue
                for e in entries:
                    m = re.match(r"^fan(\d+)_input$", e)
                    if not m:
                        continue
                    rpm = read_int(os.path.join(d, e))
                    if rpm is None:
                        continue
                    raw = (read_text(os.path.join(d, "fan%s_label" % m.group(1))) or "").strip()
                    label = clean_text(raw.replace("_", " "), 40) if raw else "Fan %s" % m.group(1)
                    if raw:
                        label = label[:1].upper() + label[1:]
                        label = re.sub(r"^(Cpu|Gpu)\b", lambda mm: mm.group(1).upper(), label)
                    fans.append({"label": label, "rpm": rpm})
        if fans:
            out["fans"] = fans
        return out

    def _fs_sample(self):
        c = self.cfg
        text = read_text(os.path.join(c.proc, "self/mounts")) or read_text(os.path.join(c.proc, "mounts")) or ""
        fstypes = {"ext2", "ext3", "ext4", "btrfs", "xfs", "f2fs", "vfat", "ntfs", "ntfs3", "exfat", "zfs", "reiserfs", "jfs"}
        seen = {}
        for line in text.splitlines():
            parts = line.split()
            if len(parts) < 3:
                continue
            dev, mount, fstype = parts[0], parts[1], parts[2]
            if fstype not in fstypes or not dev.startswith("/dev/"):
                continue
            mount = re.sub(r"\\([0-7]{3})", lambda m: chr(int(m.group(1), 8)), mount)
            if mount.startswith(("/run", "/var/lib/docker", "/var/lib/containers", "/snap", "/sys", "/proc")):
                continue
            key = dev
            if key not in seen or len(mount) < len(seen[key]):
                seen[key] = mount
        out = []
        for mount in sorted(seen.values(), key=lambda m: (m != "/", m)):
            try:
                st = c.statvfs(mount)
            except OSError:
                continue
            size = st.f_blocks * st.f_frsize
            if size <= 0:
                continue
            used = (st.f_blocks - st.f_bfree) * st.f_frsize
            out.append({"mount": clean_text(mount, 200), "used": int(used), "size": int(size)})
        return out

    def _gpu_sample(self):
        c = self.cfg
        out = []
        for g in self.gpus:
            d = {"id": g["id"]}
            if g["vendor"] == "intel":
                gt = os.path.join(g["drm"], "gt/gt0") if g["drm"] else ""
                rc6 = read_int(os.path.join(gt, "rc6_residency_ms")) if gt else None
                if rc6 is None and gt:
                    rc6 = read_int(os.path.join(gt, "gtidle/idle_residency_ms"))
                prev = self._prev_rc6.get(g["id"])
                if rc6 is not None:
                    self._prev_rc6[g["id"]] = (rc6, c.clock())
                    if prev is not None:
                        elapsed = c.clock() - prev[1]
                        if elapsed > 0:
                            busy = 100.0 * (1.0 - (rc6 - prev[0]) / (elapsed * 1000.0))
                            d["busy"] = num(min(100.0, max(0.0, busy)), 1)
                freq = read_int(os.path.join(gt, "rps_act_freq_mhz")) if gt else None
                if not freq and gt:
                    freq = read_int(os.path.join(gt, "rps_cur_freq_mhz"))
                if freq:
                    d["freq_mhz"] = freq
            elif g["vendor"] == "nvidia":
                state = self._nvidia_state(g)
                if state in ("active", "unknown"):  # no runtime-PM file: the GPU is always on
                    nv = self._nvml_obj()
                    if nv is None:
                        d["state"] = "unavailable"
                    else:
                        try:
                            d.update(nv.query(g["addr"]))
                            d["state"] = "active"
                            if g["id"] not in self._gpu_named:
                                try:
                                    new = self._refine_name(g, nv.name(g["addr"]))
                                except Exception:
                                    new = None
                                if new:
                                    d["name"] = new  # sent once: the real name replaces hello's
                        except Exception as exc:
                            self._error("nvidia", "NVML query failed: %s" % exc)
                            d = {"id": g["id"], "state": "unavailable"}
                elif state == "asleep":
                    d["state"] = "asleep"
                else:
                    d["state"] = "unavailable"
            elif g["vendor"] == "amd":
                busy = read_int(os.path.join(g["dir"], "gpu_busy_percent"))
                if busy is not None:
                    d["busy"] = busy
            out.append(d)
        return out

    def _sample_sys(self):
        c = self.cfg
        now = c.clock()
        dt = (now - self._prev_sys_time) if self._prev_sys_time is not None else 0.0
        self._prev_sys_time = now
        out = {}
        # CPU
        stat = read_text(os.path.join(c.proc, "stat")) or ""
        total = None
        cores = {}
        for line in stat.splitlines():
            if not line.startswith("cpu"):
                continue
            f = line.split()
            try:
                vals = [int(x) for x in f[1:]]
            except ValueError:
                continue
            if f[0] == "cpu":
                total = vals
            elif f[0][3:].isdigit():
                cores[int(f[0][3:])] = vals

        def busy(prev, cur):
            if prev is None or cur is None:
                return 0.0
            idle = (cur[3] + (cur[4] if len(cur) > 4 else 0)) - (prev[3] + (prev[4] if len(prev) > 4 else 0))
            tot = sum(cur[:8]) - sum(prev[:8])
            if tot <= 0:
                return 0.0
            return min(100.0, max(0.0, 100.0 * (1.0 - idle / tot)))

        prev_total = self._prev_cpu
        prev_cores = self._prev_cores or {}
        out["cpu"] = num(busy(prev_total, total), 1)
        out["cores"] = [num(busy(prev_cores.get(i), cores.get(i)), 1) for i in self.cpu_ids]
        self._prev_cpu = total
        self._prev_cores = cores
        # slow values
        if self._slow_time is None or now - self._slow_time >= 5.0:
            heavy = self._force_heavy or self.view["page"] == "performance"
            fresh = self._slow_sample(heavy=heavy)
            if not heavy:
                for k in ("temps", "fans", "disk_temps"):
                    if k in self._slow:
                        fresh[k] = self._slow[k]  # resend the cached values
            self._slow = fresh
            self._slow_time = now
            self._heavy_time = now if heavy else self._heavy_time
        elif self.view["page"] == "performance" and (self._heavy_time is None or now - self._heavy_time >= 5.0):
            fresh = self._slow_sample(heavy=True)
            self._slow = fresh
            self._heavy_time = now
        for k in ("freq_mhz", "temp_c"):
            if k in self._slow:
                out[k] = self._slow[k]
        # load, counts, uptime
        la = (read_text(os.path.join(c.proc, "loadavg")) or "").split()
        if len(la) >= 4:
            try:
                out["load"] = [num(la[0], 2), num(la[1], 2), num(la[2], 2)]
                out["threads"] = int(la[3].split("/")[1])
            except (ValueError, IndexError):
                pass
        up = (read_text(os.path.join(c.proc, "uptime")) or "").split()
        if up:
            try:
                out["uptime"] = int(float(up[0]))
            except ValueError:
                pass
        # memory
        m = self._meminfo()
        if m:
            total_mem = m.get("MemTotal", 0)
            avail = m.get("MemAvailable", m.get("MemFree", 0))
            out["mem"] = {
                "used": max(0, total_mem - avail),
                "avail": avail,
                "cached": m.get("Cached", 0),
                "buffers": m.get("Buffers", 0),
                "shmem": m.get("Shmem", 0),
                "anon": m.get("AnonPages", 0),
                "swap_used": max(0, m.get("SwapTotal", 0) - m.get("SwapFree", 0)),
            }
        psi = self._psi()
        if psi:
            out["psi"] = psi
        out["gpu"] = self._gpu_sample()
        # disks
        disks = []
        text = read_text(os.path.join(c.proc, "diskstats")) or ""
        phys = {d["id"] for d in self._disk_list()}
        cur = {}
        for line in text.splitlines():
            f = line.split()
            if len(f) < 13 or f[2] not in phys:
                continue
            try:
                cur[f[2]] = (int(f[5]), int(f[9]), int(f[12]))
            except ValueError:
                continue
        for name in sorted(cur):
            prev = self._prev_disk.get(name)
            d = {"id": name, "read": 0, "write": 0, "busy": 0.0}
            temp = self._slow.get("disk_temps", {}).get(name)
            if temp is not None:
                d["temp_c"] = temp
            if prev is not None and dt > 0:
                d["read"] = int(max(0, cur[name][0] - prev[0]) * 512 / dt)
                d["write"] = int(max(0, cur[name][1] - prev[1]) * 512 / dt)
                d["busy"] = num(min(100.0, max(0.0, (cur[name][2] - prev[2]) / (dt * 10.0))), 1)
            disks.append(d)
        self._prev_disk = cur
        out["disk"] = disks
        # filesystems, every 10 s
        if self._fs_time is None or now - self._fs_time >= 10.0:
            self._fs = self._fs_sample()
            self._fs_time = now
        out["fs"] = self._fs
        # network
        nets = []
        text = read_text(os.path.join(c.proc, "net/dev")) or ""
        cur = {}
        for line in text.splitlines()[2:]:
            name, _, rest = line.partition(":")
            name = name.strip()
            f = rest.split()
            if not name or len(f) < 9:
                continue
            try:
                cur[name] = (int(f[0]), int(f[8]))
            except ValueError:
                continue
        wanted = [n for n, _k in self._net_list()]
        base = os.path.join(c.sys, "class/net")
        for name in wanted:
            if name not in cur:
                continue
            prev = self._prev_net.get(name)
            d = {"id": name, "rx": 0, "tx": 0}
            if prev is not None and dt > 0:
                d["rx"] = int(max(0, cur[name][0] - prev[0]) / dt)
                d["tx"] = int(max(0, cur[name][1] - prev[1]) / dt)
            oper = (read_text(os.path.join(base, name, "operstate")) or "").strip()
            carrier = (read_text(os.path.join(base, name, "carrier")) or "").strip()
            d["up"] = oper == "up" or (oper == "unknown" and carrier == "1")
            speed = read_int(os.path.join(base, name, "speed")) if d["up"] else None
            if speed and speed > 0:
                d["speed_mbps"] = speed
            nets.append(d)
        self._prev_net = cur
        out["net"] = nets
        for k in ("fans", "temps"):
            if k in self._slow:
                out[k] = self._slow[k]
        return out

    # -- units -------------------------------------------------------------

    def _list_units(self, user):
        args = (["--user"] if user else []) + ["list-units", "--type=service,scope", "--state=running", "--output=json", "--no-pager", "--full"]
        try:
            rc, out, _err = self.cfg.systemctl(args)
        except Exception as exc:
            self._error("systemd", "systemctl failed: %s" % exc)
            return None
        if rc != 0:
            return None
        try:
            data = json.loads(out)
        except ValueError:
            return None
        units = {}
        for u in data if isinstance(data, list) else []:
            if isinstance(u, dict) and u.get("unit"):
                units[u["unit"]] = {
                    "description": clean_text(str(u.get("description") or ""), 120),
                    "active": u.get("active", ""),
                    "sub": u.get("sub", ""),
                }
        return units

    def _refresh_units(self, force=False):
        if not self.cfg.use_units:
            return
        now = self.cfg.clock()
        if force or self._units_user_time is None or now - self._units_user_time >= 20.0:
            units = self._list_units(True)
            self._units_user_time = now
            if units is not None:
                self._units_user = units
        if force or self._units_sys_time is None or now - self._units_sys_time >= 60.0:
            units = self._list_units(False)
            self._units_sys_time = now
            if units is not None:
                self._units_sys = units

    def _note_unit_miss(self):
        """An unlisted unit showed up: refresh early, at most every 3 s."""
        if not self.cfg.use_units:
            return
        now = self.cfg.clock()
        if self._units_user_time is not None and now - self._units_user_time < 3.0:
            return
        units = self._list_units(True)
        self._units_user_time = now
        if units is not None:
            self._units_user = units

    def unit_description(self, unit, user=True):
        table = self._units_user if user else self._units_sys
        u = table.get(unit)
        return u["description"] if u and u["description"] else ""

    def _unit_running_service(self, unit):
        u = self._units_user.get(unit)
        return bool(u) and unit.endswith(".service") and u.get("sub") in ("running", "start", "")

    # -- Hyprland clients --------------------------------------------------

    def _refresh_clients(self, force=False):
        c = self.cfg
        now = c.clock()
        if not force and not self._clients_dirty and self._clients_time is not None and now - self._clients_time < 2.0:
            return
        if self._clients_dirty and self._clients_time is not None and now - self._clients_time < 0.2:
            return
        fn = c.clients_fn or self.hypr.fetch
        try:
            clients = fn()
        except Exception as exc:
            clients = None
            self._error("hyprland", "client list failed: %s" % exc)
        self._clients_time = now
        self._clients_dirty = False
        self._clients_ok = clients is not None
        if clients is None:
            if not self._clients:
                self._error("hyprland", "can't read Hyprland windows")
            return
        self._clients = clients

    def _identity(self, cls):
        """(identity key, name, icon) for a window class, cached."""
        if self._ident_version != self.desktop.version:
            self._ident_cache = {}
            self._ident_version = self.desktop.version
        hit = self._ident_cache.get(cls)
        if hit is not None:
            return hit
        entry = self.desktop.lookup(cls)
        if entry:
            ident = entry["id"].lower()
            name = clean_text(entry.get("Name", ""), 80) or clean_text(prettify(cls), 80)
            icon = self.icons.resolve(entry.get("Icon", ""), cls, entry.get("Categories", ""), "app-window")
        else:
            ident = (cls or "unknown").lower()
            name = clean_text(prettify(cls), 80) or "Window"
            icon = self.icons.resolve("", cls, "", "app-window")
        hit = (ident, name, icon)
        self._ident_cache[cls] = hit
        return hit

    # -- process scan ------------------------------------------------------

    def _make_info(self, pid, start, comm, flags, ppid):
        c = self.cfg
        info = Info()
        info.pid = pid
        info.start = start
        info.raw_comm = comm
        info.comm = clean_text(comm, 64)
        info.kernel = bool(flags & PF_KTHREAD) or pid == 2
        info.icon_cache = None
        info.cwd = None
        info.steam_app = 0
        info.script = ""
        info.shell = ""
        info.chromium_type = ""
        info.quickshell = None
        info.argv = []
        info.exe = ""
        info.cmd = ""
        info.protected = False
        info.in_session = False
        info.manager = ""
        info.unit = ""
        info.base_label = ""
        info.uid = 0
        info.user = "root"
        if info.kernel:
            return info
        status = read_bytes(os.path.join(c.proc, str(pid), "status")) or b""
        m = re.search(rb"^Uid:\s+(\d+)", status, re.M)
        info.uid = int(m.group(1)) if m else 0
        info.user = self._user_name(info.uid)
        raw = read_bytes(os.path.join(c.proc, str(pid), "cmdline"), 8192) or b""
        parts = raw.split(b"\0")
        if parts and parts[-1] == b"":
            parts.pop()
        info.argv = [p.decode("utf-8", "replace") for p in parts[:64]]
        info.cmd = clean_text(raw.replace(b"\0", b" ").decode("utf-8", "replace"), 400)
        if info.uid == c.uid:
            try:
                info.exe = os.readlink(os.path.join(c.proc, str(pid), "exe"))
            except OSError:
                info.exe = ""
        cg = read_text(os.path.join(c.proc, str(pid), "cgroup")) or ""
        info.manager, info.unit, info.in_session = parse_cgroup(cg, c.uid)
        argv0 = os.path.basename(info.argv[0]) if info.argv else ""
        if "SteamLaunch" in info.cmd:
            m = _STEAM_RE.search(info.cmd)
            if m:
                info.steam_app = int(m.group(1))
        if argv0 in ("quickshell", "qs") or info.comm in ("quickshell", "qs"):
            info.quickshell = quickshell_kind(info.argv or ["quickshell"], c.home)
        info.script = python_script(info.argv) or js_script(info.argv)
        info.shell = shell_script(info.argv)
        mt = _TYPE_RE.search(info.cmd)
        if mt:
            info.chromium_type = mt.group(1)
        info.protected = self._is_protected(info)
        return info

    _users = {}

    def _user_name(self, uid):
        name = Sampler._users.get(uid)
        if name is None:
            try:
                import pwd

                name = pwd.getpwuid(uid).pw_name
            except (ImportError, KeyError):
                name = str(uid)
            Sampler._users[uid] = name
        return name

    def _is_protected(self, info):
        if info.kernel:
            return False
        if info.manager == "login" and info.uid == self.cfg.uid:
            # the user's login session scope: uwsm's signal handler (a TERM to
            # it stops the whole graphical session), its `systemctl --user
            # start --wait`, and the login shell.  (Another user's processes
            # are refused as not_yours anyway.)
            return True
        if info.manager == "system" and info.unit and info.uid == self.cfg.uid:
            # Our own process in a unit of the SYSTEM manager (the eBPF network helper
            # goose-netacct runs as this user).  Ending it would leave it down until reboot, and
            # a system unit is no business of an End task.
            return True
        if info.manager == "user":
            if info.unit.startswith(SESSION_UNIT_PREFIXES) or info.in_session or info.unit == "init.scope":
                return True
        comm = info.comm.lower()
        if comm in ("hyprland", ".hyprland-wrapp", "start-hyprland"):
            return True
        if comm.startswith("gnome-keyring"):
            return True
        if info.argv and os.path.basename(info.argv[0]).startswith("gnome-keyring-daemon"):
            return True
        if info.quickshell and info.quickshell[1]:
            return True
        return False

    def _scan(self, now, kernel_view=False, want_io=True):
        """One pass over /proc.  The background helper turns `want_io` off: it never shows disk rates."""
        c = self.cfg
        proc = c.proc
        try:
            names = os.listdir(proc)
        except OSError:
            names = []
        old_static = self._static
        static = {}
        prev_ticks = self._prev_ticks
        prev_io = self._prev_io
        reset = self._prev_proc_time is None or now - self._prev_proc_time > 15.0
        dt = 0.0 if reset else now - self._prev_proc_time
        cur_ticks = {}
        cur_io = {}
        prev_mem = self._prev_mem
        cur_mem = {}
        procs = {}
        clk = float(c.clk_tck)
        page = c.page
        ncpu = self.ncpu
        uid_me = c.uid
        # Kernel threads never change identity in practice: trust the cache
        # between full passes unless the user wants to see them.
        self._scan_n += 1
        trust = (not kernel_view) and self._scan_n % 30 != 1
        nproc = 0
        for name in names:
            if not name.isdigit():
                continue
            nproc += 1
            if trust:
                known = old_static.get(int(name))
                if known is not None and known.kernel:
                    static[known.pid] = known
                    continue
            raw = read_small("%s/%s/stat" % (proc, name))
            if not raw:
                continue
            r = raw.rfind(b")")
            lp = raw.find(b"(")
            if r < 0 or lp < 0:
                continue
            f = raw[r + 2 :].split()
            if len(f) < 22:
                continue
            pid = int(name)
            try:
                start = int(f[19])
                ppid = int(f[1])
                flags = int(f[6])
                ticks = int(f[11]) + int(f[12])
                threads = int(f[17])
            except ValueError:
                continue
            comm = raw[lp + 1 : r].decode("utf-8", "replace")
            info = old_static.get(pid)
            # exec keeps the pid and the start time but changes the name, so a
            # new comm means a new identity (cmdline, cgroup, protection)
            if info is None or info.start != start or info.raw_comm != comm:
                info = self._make_info(pid, start, comm, flags, ppid)
            static[pid] = info
            p = Proc()
            p.pid = pid
            p.start = start
            p.ppid = ppid
            p.state = chr(f[0][0]) if f[0] else "?"
            p.ticks = ticks
            p.threads = threads
            p.info = info
            p.disk = None
            cpu = 0.0
            prev = prev_ticks.get(pid)
            if prev is not None and prev[0] == start and dt > 0:
                cpu = (ticks - prev[1]) / clk / dt / ncpu * 100.0
                if cpu < 0.0:
                    cpu = 0.0
                elif cpu > 100.0:
                    cpu = 100.0
            p.cpu = cpu
            cur_ticks[pid] = (start, ticks)
            mem = 0
            if not info.kernel:
                # statm is only re-read when the resident size moved (or now
                # and then), which spares most reads for idle processes.
                try:
                    rss = int(f[21])
                except ValueError:
                    rss = -1
                pm = prev_mem.get(pid)
                if pm is not None and pm[0] == start and pm[1] == rss and self._scan_n - pm[3] < 10:
                    mem = pm[2]
                    cur_mem[pid] = pm
                else:
                    sm = read_small("%s/%s/statm" % (proc, name))
                    if sm:
                        sf = sm.split()
                        if len(sf) >= 3:
                            try:
                                mem = max(0, int(sf[1]) - int(sf[2])) * page
                            except ValueError:
                                mem = 0
                    cur_mem[pid] = (start, rss, mem, self._scan_n)
                if want_io and info.uid == uid_me:
                    io = read_small("%s/%s/io" % (proc, name))
                    if io:
                        total = 0
                        for line in io.split(b"\n"):
                            if line.startswith(b"read_bytes:") or line.startswith(b"write_bytes:"):
                                try:
                                    total += int(line.split()[1])
                                except (IndexError, ValueError):
                                    pass
                        cur_io[pid] = (start, total)
                        pio = prev_io.get(pid)
                        if pio is not None and pio[0] == start and dt > 0:
                            p.disk = max(0, total - pio[1]) / dt
                        else:
                            p.disk = 0.0
            p.mem = mem
            procs[pid] = p
        self._static = static
        self._nproc_total = nproc
        self._prev_ticks = cur_ticks
        self._prev_io = cur_io
        self._prev_mem = cur_mem
        self._prev_proc_time = now
        self._procs = procs
        self._proc_scan_time = now
        return procs

    # -- labels ------------------------------------------------------------

    @staticmethod
    def _binary_name(info):
        """The program's own file name: argv[0]'s basename, or the exe's when
        argv[0] is /proc/self/exe, or the (truncated) comm."""
        argv0 = info.argv[0] if info.argv else ""
        base = _file_name(argv0)
        if not base or argv0.startswith("/proc/"):
            base = os.path.basename(info.exe) if info.exe else info.comm
        return clean_text(base, 80)

    def _long_comm(self, info):
        """A label for a 15-character comm, which the kernel truncated."""
        comm = info.comm
        for cand in (_file_name(info.argv[0]) if info.argv else "", os.path.basename(info.exe) if info.exe else ""):
            if cand and cand.startswith(comm):
                return clean_text(cand, 80)
        if "-contentproc" in info.argv:  # a Gecko child process: '<App> <process type>'
            kind = info.argv[-1]
            if re.fullmatch(r"[A-Za-z][A-Za-z0-9_-]{0,19}", kind):
                return clean_text("%s %s" % (prettify(self._binary_name(info)), kind), 80)
        return comm + "\u2026"

    def label_of(self, p, unit_root=False):
        info = p.info
        if info.kernel:
            return info.comm
        if info.quickshell:
            return info.quickshell[0]
        if info.chromium_type:
            t = info.chromium_type
            word = {"gpu-process": "GPU", "renderer": "renderer", "utility": "utility", "zygote": "zygote"}.get(t, t.replace("-", " "))
            binary = self._binary_name(info)
            exe = os.path.basename(info.exe) if info.exe else ""
            chromium = binary.lower().startswith(("chromium", "chrome")) or exe.lower().startswith(("chromium", "chrome"))
            return "%s %s" % ("Chromium" if chromium else binary, word)
        if info.script:
            if unit_root and info.manager == "user" and info.unit.endswith(".service"):
                desc = self._described(info.unit, self.unit_description(info.unit))
                if desc:
                    return desc
            return clean_text(info.script, 80)
        if info.argv and os.path.basename(info.argv[0]) in _JS_RUNTIMES:
            return os.path.basename(info.argv[0])  # a bare node: not 'node-MainThread'
        if len(info.raw_comm) >= 15:
            return self._long_comm(info)
        return info.comm

    def _row_icon(self, p, label):
        info = p.info
        if info.icon_cache is None:
            if info.kernel:
                info.icon_cache = "cpu"
            elif info.quickshell and info.quickshell[0] in QUICKSHELL_ICONS:
                info.icon_cache = QUICKSHELL_ICONS[info.quickshell[0]]
            else:
                exe = os.path.basename(info.argv[0]) if info.argv else info.comm
                info.icon_cache = self.icons.resolve(label.lower(), exe or info.comm, "", "app-window")
        return info.icon_cache

    def _project_of(self, p):
        info = p.info
        if info.cwd is None:
            try:
                info.cwd = os.readlink(os.path.join(self.cfg.proc, str(p.pid), "cwd"))
            except OSError:
                info.cwd = ""
        cwd = info.cwd
        if not cwd:
            return ""
        home = self.cfg.home.rstrip("/")
        if cwd.rstrip("/") == home:
            return "Home"
        return clean_text(os.path.basename(cwd.rstrip("/")), 60)

    def _claude_session(self, p):
        """Metadata from ~/.claude/sessions/<pid>.json, validated, else None."""
        path = os.path.join(self.cfg.home, ".claude/sessions/%d.json" % p.pid)
        try:
            st = os.stat(path)
        except OSError:
            return None
        key = (p.pid, p.start)
        hit = self._claude_cache.get(key)
        if hit is not None and hit[0] == st.st_mtime_ns:
            return hit[1]
        data = None
        raw = read_bytes(path, 65536)
        if raw:
            try:
                parsed = json.loads(raw.decode("utf-8", "replace"))
                if isinstance(parsed, dict):
                    data = {
                        k: parsed.get(k)
                        for k in ("pid", "cwd", "name", "status", "waitingFor", "procStart", "startedAt", "kind", "entrypoint")
                    }
            except ValueError:
                data = None
        if data is not None and not self._session_matches(data, p):
            data = None
        self._claude_cache[key] = (st.st_mtime_ns, data)
        return data

    @staticmethod
    def _claude_status(sess):
        """'working', 'waiting' or 'idle' from a session's metadata, else ''."""
        st = sess.get("status")
        wf = sess.get("waitingFor")
        if st == "busy":
            return "working"
        if st == "waiting" or (isinstance(wf, str) and wf.strip()):
            return "waiting"
        if st == "idle":
            return "idle"
        return ""

    def _agent_status(self, p, kind):
        """The status of the agent rooted at p, when it is known (Claude Code only)."""
        if kind != "claude":
            return ""
        sess = self._claude_session(p)
        return self._claude_status(sess) if sess else ""

    def _session_matches(self, data, p):
        if data.get("pid") != p.pid:
            return False
        ps = data.get("procStart")
        if ps is not None and str(ps).strip() != "":
            return str(ps).strip() == str(p.start)
        started = data.get("startedAt")
        if isinstance(started, (int, float)):
            proc_start = self.btime + p.start / float(self.cfg.clk_tck)
            return abs(started / 1000.0 - proc_start) <= 120.0
        return False

    # -- grouping ----------------------------------------------------------

    def _goose_members(self, procs):
        return [p for p in procs.values() if p.info.manager == "user" and p.info.unit == "goose-agent.service"]

    def _agent_roots(self, procs):
        """{pid: kind} for every agent root: a Claude Code, Codex or Kimi
        process, and the top process of the GoOSe agent's service unit."""
        c = self.cfg
        roots = {}
        goose_members = self._goose_members(procs)
        goose_pids = {p.pid for p in goose_members}
        versions = os.path.join(c.home, ".local/share/claude/versions") + "/"
        for p in procs.values():
            if p.info.kernel or p.pid in goose_pids:
                continue
            comm = p.info.comm
            if comm == "claude" or (p.info.exe and p.info.exe.startswith(versions)):
                roots[p.pid] = "claude"
            elif comm == "codex":
                roots[p.pid] = "codex"
            elif comm == "kimi":
                roots[p.pid] = "kimi"
        goose_tops = sorted(p.pid for p in goose_members if p.ppid not in goose_pids)
        if goose_tops:
            roots[goose_tops[0]] = "goose"
        return roots

    def build_groups(self, procs, kernel_view):
        c = self.cfg
        children = {}
        for p in procs.values():
            children.setdefault(p.ppid, []).append(p.pid)
        depth = {}

        def depth_of(pid):
            chain = []
            cur = pid
            while cur in procs and cur not in depth:
                chain.append(cur)
                cur = procs[cur].ppid
                if len(chain) > 4096:
                    break
            base = depth.get(cur, 0 if cur not in procs else 0)
            for q in reversed(chain):
                base += 1
                depth[q] = base
            return depth.get(pid, 0)

        for pid in procs:
            if pid not in depth:
                depth_of(pid)

        claimed = {}
        groups = {}

        def claim(root, group, stops=()):
            stack = [root]
            while stack:
                pid = stack.pop()
                p = procs.get(pid)
                if p is None or pid in claimed:
                    continue
                if pid != root and pid in stops:
                    continue
                claimed[pid] = group
                group.members.append(p)
                stack.extend(children.get(pid, ()))

        def get_group(key, section, name="", icon="app-window"):
            g = groups.get(key)
            if g is None:
                g = Group(key, section, name, icon)
                groups[key] = g
            return g

        # 1. kernel threads
        kernel = [p for p in procs.values() if p.info.kernel]
        if kernel:
            kg = Group("sys:kernel", "system", "Kernel threads", "cpu")
            for p in kernel:
                claimed[p.pid] = kg
                kg.members.append(p)
            if kernel_view:
                groups[kg.key] = kg

        # 2. agents
        roots = self._agent_roots(procs)  # pid -> kind
        self._agent_kinds = roots
        goose_members = self._goose_members(procs)
        goose_pids = {p.pid for p in goose_members}
        goose_tops = sorted(p.pid for p in goose_members if p.ppid not in goose_pids)

        def has_root_ancestor(pid):
            cur = procs[pid].ppid
            guard = 0
            while cur in procs and guard < 4096:
                if cur in roots:
                    return True
                cur = procs[cur].ppid
                guard += 1
            return False

        for pid in sorted(roots, key=lambda x: (depth.get(x, 0), x)):
            if pid in claimed:
                continue
            kind = roots[pid]
            if kind != "goose" and (has_root_ancestor(pid)):
                continue
            g = Group("agent:%s:%d" % (kind, pid), "agents", AGENT_NAMES[kind], AGENT_ICONS[kind])
            g.kind = kind
            g.roots = [pid]
            if kind == "goose":
                g.roots = goose_tops
                g.unit = "goose-agent.service"
                for t in goose_tops:
                    claim(t, g)
                for m in goose_members:
                    claim(m.pid, g)
            else:
                claim(pid, g)
            groups[g.key] = g

        # 3. apps (steam games first, then window owners)
        self._refresh_clients()
        by_pid = {}
        for cl in self._clients:
            by_pid.setdefault(cl["pid"], []).append(cl)
        owners = [pid for pid in by_pid if pid in procs and pid not in claimed and not procs[pid].info.kernel]
        owner_set = set(owners)
        games = [p.pid for p in procs.values() if p.info.steam_app and p.pid not in claimed and not p.info.kernel]
        game_set = set(games)
        stops = owner_set | game_set
        for pid in sorted(games, key=lambda x: (depth.get(x, 0), x)):
            if pid in claimed:
                continue
            n = procs[pid].info.steam_app
            g = get_group("app:steam_app_%d" % n, "apps", self._steam_name(n), "gamepad-2")
            g.roots.append(pid)
            claim(pid, g, stops)
        owner_ident = {}
        for pid in sorted(owners, key=lambda x: (depth.get(x, 0), x)):
            ident, name, icon = self._identity(by_pid[pid][0]["cls"])
            owner_ident[pid] = ident
            if pid in claimed:
                continue
            g = get_group("app:" + ident, "apps", name, icon)
            g.roots.append(pid)
            claim(pid, g, stops)
        # (b) unclaimed ancestors with one identity join that group
        cand = {}
        for pid in owners:
            w = procs[pid]
            g0 = claimed.get(pid)
            if g0 is None or g0.section != "apps":
                continue
            a = w.ppid
            guard = 0
            while a in procs and a != 1 and a not in claimed and guard < 4096:
                ap = procs[a]
                if ap.info.protected or ap.info.kernel or ap.info.uid != w.info.uid or ap.info.unit != w.info.unit:
                    break
                cand.setdefault(a, set()).add(g0.key)
                a = ap.ppid
                guard += 1
        for a in sorted(cand, key=lambda x: (depth.get(x, 0), x)):
            if len(cand[a]) != 1 or a in claimed:
                continue
            g = groups[next(iter(cand[a]))]
            g.roots.append(a)
            claim(a, g, stops)
        # windows and titles
        for cl in self._clients:
            g = claimed.get(cl["pid"])
            if g is not None and g.section == "apps":
                g.windows += 1
                g.titles.append(cl["title"])

        # 4 / 5. background and system
        for p in procs.values():
            if p.pid in claimed:
                continue
            info = p.info
            if info.uid == c.uid:
                unit = info.unit
                if not unit:
                    key, kind = "scope:unknown", "scope"
                elif unit.endswith(".service"):
                    key, kind = "svc:" + unit, "svc"
                else:
                    key, kind = "scope:" + unit, "scope"
                g = groups.get(key)
                if g is None:
                    g = Group(key, "background", "", "box")
                    g.unit = unit
                    g.kind = kind
                    groups[key] = g
            else:
                unit = info.unit if info.manager == "system" else ""
                key = "sys:" + unit if unit else "sys:other"
                g = groups.get(key)
                if g is None:
                    g = Group(key, "system", "", "box")
                    g.unit = unit
                    g.kind = "sys"
                    groups[key] = g
            claimed[p.pid] = g
            g.members.append(p)

        self._finalize(groups, procs, depth, claimed)
        self._attach_hosts(groups, procs, claimed)
        return groups

    def _attach_hosts(self, groups, procs, claimed):
        """Tell each group, and each process, which agents run inside it (a
        terminal that hosts Claude Code): walk every agent root's parents to
        the first process that a non-agent group owns, and on up while the
        same group owns them.  Ending any of them ends the agent."""
        self._host_rows = {}
        for ag in groups.values():
            if ag.section != "agents":
                continue
            working = bool(ag.status and ag.status.get("kind") == "working")
            entry = {"name": ag.name, "working": working}
            for root in ag.roots:
                cur = procs[root].ppid if root in procs else 0
                guard = 0
                host = None
                while cur in procs and guard < 4096:
                    owner = claimed.get(cur)
                    if host is None:
                        if owner is not None and owner.section != "agents":
                            host = owner
                            if host.protected or host.section == "system":
                                break
                            host.hosts.append(dict(entry))
                    elif owner is not host:
                        break
                    if host is not None:
                        self._host_rows.setdefault(cur, []).append(dict(entry))
                    cur = procs[cur].ppid
                    guard += 1

    def _process_hosts(self, procs, roots):
        """{pid: [{"name", "working"}]} for the Processes page: the user's
        unprotected processes above each agent root that share the root's
        unit and are not agent roots themselves."""
        out = {}
        for root, kind in sorted(roots.items()):
            rp = procs.get(root)
            if rp is None:
                continue
            entry = {"name": AGENT_NAMES[kind], "working": self._agent_status(rp, kind) == "working"}
            cur = rp.ppid
            guard = 0
            while cur in procs and guard < 4096:
                q = procs[cur]
                if (
                    q.info.uid != self.cfg.uid
                    or q.info.protected
                    or q.info.kernel
                    or cur in roots
                    or q.pid == 1
                    or q.info.manager != rp.info.manager
                    or q.info.unit != rp.info.unit
                ):
                    break
                out.setdefault(cur, []).append(dict(entry))
                cur = q.ppid
                guard += 1
        return out

    def _steam_name(self, n):
        hit = self._app_names.get(n)
        if hit:
            return hit
        name = ""
        for base in (".local/share/Steam/steamapps", ".steam/steam/steamapps"):
            text = read_text(os.path.join(self.cfg.home, base, "appmanifest_%d.acf" % n))
            if text:
                m = _ACF_NAME_RE.search(text)
                if m:
                    name = clean_text(m.group(1), 80)
                    break
        name = name or "Steam game %d" % n
        self._app_names[n] = name
        return name

    def _finalize(self, groups, procs, depth, claimed):
        c = self.cfg
        net_pp = self._net_pp
        gpu_pp = self._gpu_pp
        gpu_mod = self._backend("gpuprocs") if gpu_pp else None
        for g in groups.values():
            members = g.members
            if net_pp or gpu_pp:
                entries = []
                for p in members:
                    n = net_pp.get(p.pid)
                    if n is not None:
                        g.net_rx += n["net_rx"]
                        g.net_tx += n["net_tx"]
                        g.has_net = True
                    e = gpu_pp.get(p.pid)
                    if e is not None:
                        entries.append(e)
                if entries and gpu_mod is not None:
                    g.dev = gpu_mod.group_fields(entries)
            cpu = 0.0
            mem = 0
            disk = 0.0
            has_disk = False
            units = set()
            protected = False
            state_t = False
            for p in members:
                cpu += p.cpu
                mem += p.mem
                if p.disk is not None:
                    disk += p.disk
                    has_disk = True
                units.add(p.info.unit if p.info.manager == "user" else "")
                if p.info.protected:
                    protected = True
                if p.state == "T":
                    state_t = True
                if p.pid == c.pid or p.pid == c.ppid:
                    g.own = True
            g.cpu, g.mem, g.disk, g.has_disk = cpu, mem, disk, has_disk
            g.protected = protected
            if not g.unit and len(units) == 1:
                only = next(iter(units))
                if only:
                    g.unit = only
            # tops
            mpids = {p.pid for p in members}
            tops = [p for p in members if p.ppid not in mpids]
            tops.sort(key=lambda p: (depth.get(p.pid, 0), p.pid))
            top = tops[0] if tops else (members[0] if members else None)
            if g.section == "background" and not g.roots:
                g.roots = [p.pid for p in tops]
            if g.section == "system":
                g.roots = [p.pid for p in tops]
            if g.section == "apps":
                known = set(g.roots)
                for t in tops:
                    if t.pid not in known:
                        g.roots.append(t.pid)
            # names
            if g.section == "background":
                if g.kind == "svc":
                    desc = self._described(g.unit, self.unit_description(g.unit))
                    if (not desc and g.unit and self._units_user_time is not None
                            and g.unit not in self._units_user and g.unit not in self._missed_units):
                        self._missed_units.add(g.unit)  # one early refresh per unknown unit
                        self._unit_missing = True
                    stem = unit_stem(g.unit)
                    g.name = desc or stem
                    if g.unit.startswith("wayland-wm@"):
                        g.name = "Hyprland session"  # the unit's own description is a sentence
                    g.subtitle = stem if stem != g.name else ""
                else:
                    g.name = self.label_of(top) if top is not None and not g.unit.startswith(("session-",)) else (scope_display(g.unit) if g.unit else "Other")
                    if top is not None and g.name == top.info.comm and g.unit and not g.unit.startswith("session-"):
                        g.name = top.info.comm
                if top is not None and g.kind != "svc":
                    g.icon = self._row_icon(top, self.label_of(top))
                    if g.icon == "app-window":
                        g.icon = "box"  # a windowless background scope, like a service
                    if top.info.shell and not g.unit.startswith("session-"):
                        self._script_name(g, top, members, depth)
            elif g.section == "system":
                if g.key == "sys:kernel":
                    pass
                elif g.key == "sys:other":
                    g.name = "Other system processes"
                else:
                    desc = self._described(g.unit, self.unit_description(g.unit, user=False))
                    stem = unit_stem(g.unit)
                    g.name = desc or prettify(unescape_unit(g.unit).rsplit(".", 1)[0])
                    g.subtitle = stem if stem != g.name else ""
            elif g.section == "agents":
                root = procs.get(g.roots[0]) if g.roots else None
                proj = self._project_of(root) if root is not None else ""
                norm = lambda t: (t or "").lower().replace(" ", "-")  # noqa: E731
                if proj and norm(proj) in (norm(g.name), norm(g.unit.rsplit(".", 1)[0] if g.unit else "")):
                    proj = ""  # 'GoOSe agent  goose-agent' says the same thing twice
                sub = proj
                if g.kind == "claude" and root is not None:
                    sess = self._claude_session(root)
                    if sess:
                        nm = clean_text(str(sess.get("name") or ""), 60)
                        if nm:
                            sub = (sub + " · " + nm) if sub else nm
                        kind = self._claude_status(sess)
                        if kind:
                            g.status = {"kind": kind, "text": AGENT_STATUS_TEXT[kind]}
                g.subtitle = sub
            elif g.section == "apps":
                if g.windows == 1 and g.titles:
                    g.subtitle = clean_text(g.titles[0], 80)
                elif g.windows > 1:
                    g.subtitle = "%d windows" % g.windows
            if state_t and (g.status is None or g.status["kind"] == "idle"):
                g.status = {"kind": "paused", "text": "Paused"}
            g.can_end = (not g.protected) and g.section != "system" and not g.own
            g.can_restart = bool(
                g.unit
                and g.unit.endswith(".service")
                and not g.protected
                and g.section != "system"
                and self._restartable(g.unit)
            )
        return groups

    _unit_missing = False

    # -- desktop entries of windowless groups --------------------------------

    @staticmethod
    def desktop_names(info):
        """The names a desktop entry may answer to for one process: its script (steam.sh -> steam), its
        program file and its command name.  Names that many programs share (bash, python3) are left out."""
        names = []
        script = info.shell or info.script
        for raw in (os.path.splitext(script)[0] if script else "",
                    _file_name(info.argv[0]) if info.argv else "",
                    os.path.basename(info.exe) if info.exe else "", info.comm):
            name = raw.strip().lower()
            if name and name not in names and name not in GENERIC_COMMANDS and not name.startswith("python"):
                names.append(name)
        return names

    def group_entry(self, procs):
        """The desktop entry that the first of `procs` with one answers to (the caller puts a group's
        roots first), or None."""
        for p in procs:
            for name in self.desktop_names(p.info):
                entry = self.desktop.lookup(name)
                if entry:
                    return entry
        return None

    def _script_name(self, g, top, members, depth):
        """A windowless scope whose root is a shell running a script (bash steam.sh) takes the name of what
        the script starts: the desktop entry of the script, else of the first member that has one, else the
        script's own name.  A plain interactive shell keeps its name."""
        ordered = sorted(members, key=lambda p: (p is not top, depth.get(p.pid, 0), p.pid))
        entry = self.group_entry(ordered)
        if entry:
            _ident, g.name, g.icon = self._identity(entry["id"])
        else:
            g.name = clean_text(top.info.shell, 80)

    @staticmethod
    def _described(unit, desc):
        """systemd describes a unit without a Description= as its own name:
        that says nothing, so it counts as no description."""
        if desc and desc in (unit, unescape_unit(unit), unit_stem(unit)):
            return ""
        return desc

    def _restartable(self, unit):
        if not unit.endswith(".service") or not UNIT_NAME_RE.match(unit):
            return False
        if unit.startswith(NEVER_RESTART_PREFIXES):
            return False
        return self._unit_running_service(unit)

    # -- tick --------------------------------------------------------------

    def set_view(self, cmd):
        v = self.view
        page = cmd.get("page", v["page"])
        if page not in VIEW_PAGES:
            page = "apps"
        expanded = cmd.get("expanded", None)
        if isinstance(expanded, list):
            v["expanded"] = {str(x) for x in expanded[:2000]}
        v["page"] = page
        if "kernel" in cmd:
            v["kernel"] = bool(cmd["kernel"])
        if "mine" in cmd:
            v["mine"] = bool(cmd["mine"])
        iv = cmd.get("interval")
        if isinstance(iv, (int, float)) and not isinstance(iv, bool):
            v["interval"] = int(min(10000, max(250, iv)))
        # `sub` matters only for performance, `scope` only for services, `cols` only for the lists
        sub = cmd.get("sub", v["sub"])
        v["sub"] = sub if sub in VIEW_SUBS else ""
        scope = cmd.get("scope", v["scope"])
        v["scope"] = scope if scope in ("user", "system") else "user"
        if "cols" in cmd or page not in ("apps", "processes"):
            cols = cmd.get("cols")
            v["cols"] = frozenset(x for x in cols if x in VIEW_COLS) if isinstance(cols, list) and page in ("apps", "processes") else frozenset()

    def _row(self, p, unit_roots):
        info = p.info
        label = self.label_of(p, p.pid in unit_roots)
        row = {
            "pid": p.pid,
            "start": p.start,
            "ppid": p.ppid,
            "uid": info.uid,
            "user": info.user,
            "name": info.comm,
            "cmd": info.cmd,
            "state": p.state,
            "cpu": num(p.cpu, 1),
            "mem": int(p.mem),
            "threads": p.threads,
            "unit": info.unit,
            "kernel": info.kernel,
            "protected": bool(info.protected or p.pid == 1 or p.pid == self.cfg.pid or p.pid == self.cfg.ppid),
            "icon": self._row_icon(p, label),
            "label": label,
        }
        if p.disk is not None:
            row["disk"] = int(p.disk)
        n = self._net_pp.get(p.pid)
        if n is not None:
            row["net_rx"] = n["net_rx"]
            row["net_tx"] = n["net_tx"]
        e = self._gpu_pp.get(p.pid)
        if e is not None:
            for k in ("gpu", "gpu_dev", "vram"):
                if k in e:
                    row[k] = e[k]
        kind = self._agent_kinds.get(p.pid)
        if kind:
            row["agent"] = kind
            row["icon"] = AGENT_ICONS[kind]
            status = self._agent_status(p, kind)
            if status:
                row["agent_status"] = status
        hosts = self._host_rows.get(p.pid)
        if hosts:
            row["hosts"] = [dict(h) for h in hosts]
        return row

    def _unit_roots(self, procs):
        """Pids that are the top process of their user service unit."""
        in_unit = {}
        for p in procs.values():
            if p.info.manager == "user" and p.info.unit.endswith(".service"):
                in_unit[p.pid] = p.info.unit
        return {pid for pid, u in in_unit.items() if in_unit.get(procs[pid].ppid) != u}

    def group_dict(self, g, expanded, procs, unit_roots):
        d = {
            "key": g.key,
            "section": g.section,
            "name": g.name,
            "icon": g.icon,
            "count": len(g.members),
            "cpu": num(g.cpu, 1),
            "mem": int(g.mem),
            "windows": g.windows,
            "protected": g.protected,
            "can_end": g.can_end,
            "can_restart": g.can_restart,
        }
        if g.subtitle:
            d["subtitle"] = g.subtitle
        if g.has_disk:
            d["disk"] = int(g.disk)
        if g.has_net:
            d["net_rx"] = int(g.net_rx)
            d["net_tx"] = int(g.net_tx)
        if g.dev:
            d.update(g.dev)
        if g.unit:
            d["unit"] = g.unit
        if g.status:
            d["status"] = g.status
        roots = [[p.pid, p.start] for p in (procs.get(pid) for pid in g.roots) if p is not None]
        if roots:
            d["roots"] = roots
        if g.hosts:
            d["hosts"] = [dict(h) for h in g.hosts]
        if g.key in expanded:
            members = sorted(g.members, key=lambda p: (-p.cpu, p.pid))
            rows = [self._row(p, unit_roots) for p in members]
            if g.section == "agents":
                for row in rows:
                    if row["icon"] in GENERIC_ICONS:
                        row["icon"] = g.icon  # an agent's helpers wear the agent's glyph
            d["members"] = rows
        return d

    def _device_needs(self, once=False):
        """(net, gpu): which per-process devices the view on screen shows."""
        if once:
            return True, True
        v = self.view
        page = v["page"]
        if page in ("apps", "processes"):
            cols = v["cols"]
            return "net" in cols, "gpu" in cols or "vram" in cols
        if page == "performance":
            return v["sub"] == "network", v["sub"] == "gpu"
        return False, False

    def _sample_net(self, procs, now):
        """One per-process network sample.  After a gap the first sample is only a baseline
        (its rates would be averaged over the gap), so the columns stay empty for that tick."""
        net = self._net_obj()
        if net is None:
            return
        gap = self._net_t is None or now - self._net_t > NET_GAP
        rx = tx = 0
        for n in (self._sys or {}).get("net", []):
            rx += n.get("rx", 0)
            tx += n.get("tx", 0)
        try:
            res = net.sample(procs, self.cfg.uid, now, want=True, phys=(rx, tx))
        except Exception as exc:
            self._error("network", "per-app network failed: %s" % exc)
            return
        self._net_t = now
        self._net_mode = res.get("netacct") or self._net_mode
        if res.get("error"):
            self._error("network", res["error"])
        if gap:
            self._net_pp, self._net_attr = {}, None
            return
        self._net_pp = res.get("per_pid") or {}
        self._net_pp_t = now
        self._net_attr = res.get("attr")

    def _sample_gpu(self, procs, now, query=True):
        gp = self._gpuprocs_obj()
        if gp is None:
            return
        c = self.cfg
        pids = {pid: p.start for pid, p in procs.items() if p.info.uid == c.uid and not p.info.kernel}
        try:
            self._gpu_pp = gp.sample(pids, nvidia=True, fdinfo=True, nvidia_query=query)
            self._gpu_pp_t = now
            for where, msg in gp.take_errors():
                self._error(where, msg)
        except Exception as exc:
            self._gpu_pp = {}
            self._error("gpu", "per-process GPU failed: %s" % exc)

    def _sample_devices(self, procs, now, once=False):
        """Per-process network and GPU readings, only for what the view shows; stale ones go."""
        need_net, need_gpu = self._device_needs(once)
        if need_net:
            self._sample_net(procs, now)
        if need_gpu:
            # NVML keeps its samples between two queries, so it is asked every other tick
            self._gpu_n += 1
            self._sample_gpu(procs, now, query=self._gpu_n % 2 == 1 or once)
        if self._net_pp and (self._net_pp_t is None or now - self._net_pp_t > DEVICE_FRESH):
            self._net_pp = {}
            self._net_attr = None
        if self._gpu_pp and (self._gpu_pp_t is None or now - self._gpu_pp_t > DEVICE_FRESH):
            self._gpu_pp = {}

    def _top_lists(self, groups, sysd):
        """sys.top_net and sys.top_gpu (the Network and GPU pages): the top app groups."""
        sub = self.view["sub"]
        if sub == "network":
            rows = [g for g in groups.values() if g.has_net and g.net_rx + g.net_tx > 0]
            rows.sort(key=lambda g: (-(g.net_rx + g.net_tx), g.name.lower()))
            sysd["top_net"] = [{"key": g.key, "name": g.name, "icon": g.icon, "rx": int(g.net_rx), "tx": int(g.net_tx)}
                               for g in rows[:TOP_COUNT]]
        elif sub == "gpu":
            rows = [g for g in groups.values() if g.dev.get("gpu", 0) > 0 or g.dev.get("vram", 0) > 0]
            rows.sort(key=lambda g: (-g.dev.get("gpu", 0), -g.dev.get("vram", 0), g.name.lower()))
            out = []
            for g in rows[:TOP_COUNT]:
                item = {"key": g.key, "name": g.name, "icon": g.icon, "gpu": g.dev.get("gpu", 0), "vram": g.dev.get("vram", 0)}
                if g.dev.get("gpu_dev"):
                    item["dev"] = g.dev["gpu_dev"]
                out.append(item)
            sysd["top_gpu"] = out

    def tick(self, resample=True, once=False):
        """Build one tick message from the current view."""
        c = self.cfg
        now = c.clock()
        view = self.view
        page = view["page"]
        out = {"t": "tick", "ts": int(c.wall() * 1000), "seq": self.seq}
        # `sys` rides only on ticks that sampled it: a view change re-sends the
        # list but must not add a duplicate sample to the graphs
        sysd = None
        if resample or self._sys is None:
            self._sys = self._sample_sys()
            sysd = out["sys"] = dict(self._sys)
        self.seq += 1
        top = page == "performance" and view["sub"] in ("network", "gpu")  # the Top apps / Top GPU processes lists
        need_procs = page in ("apps", "processes") or once or top
        if need_procs:
            fresh = resample or self._proc_scan_time is None
            if fresh:
                self._refresh_units()
                self._scan(now, view["kernel"] and not once and page != "performance")
                self._sample_devices(self._procs, now, once)
            procs = self._procs
            if sysd is not None:
                sysd["procs"] = self._nproc_total
                if self._device_needs(once)[0] and self._net_t is not None:
                    sysd["netacct"] = self._net_mode
                    if self._net_attr:
                        sysd["net_attr"] = dict(self._net_attr)
            expanded = view["expanded"]
            if page == "apps" or once or top:
                self.desktop.refresh()
                groups = self.build_groups(procs, view["kernel"] and not once and page != "performance")
                if self._unit_missing:
                    self._unit_missing = False
                    self._note_unit_miss()
                self._groups_by_key = groups
                if top and sysd is not None:
                    self._top_lists(groups, sysd)
            if page == "apps" or once:
                unit_roots = self._unit_roots(procs)
                glist = sorted(groups.values(), key=lambda g: (SECTION_ORDER[g.section], -g.cpu, g.name.lower()))
                if once:
                    expanded = {g.key for g in glist}
                out["groups"] = [self.group_dict(g, expanded, procs, unit_roots) for g in glist]
            if page == "processes" or once:
                unit_roots = self._unit_roots(procs)
                self._agent_kinds = self._agent_roots(procs)
                if not once:
                    self._host_rows = self._process_hosts(procs, self._agent_kinds)
                mine = view["mine"] and not once
                kernel = view["kernel"] and not once
                rows = []
                for p in procs.values():
                    if p.info.kernel and not kernel:
                        continue
                    if mine and p.info.uid != c.uid:
                        continue
                    rows.append(p)
                rows.sort(key=lambda p: (-p.cpu, p.pid))
                out["procs"] = [self._row(p, unit_roots) for p in rows]
                # every ordinary process of every user, for "N of M processes"
                out["total"] = sum(1 for p in procs.values() if not p.info.kernel)
        elif sysd is not None:
            try:
                sysd["procs"] = sum(1 for n in os.listdir(c.proc) if n.isdigit())
            except OSError:
                pass
        return out

    # -- actions -----------------------------------------------------------

    def _pid_state(self, pid):
        """(start, state) from /proc/<pid>/stat, or None."""
        raw = read_bytes(os.path.join(self.cfg.proc, str(pid), "stat"))
        if not raw:
            return None
        r = raw.rfind(b")")
        f = raw[r + 2 :].split()
        if r < 0 or len(f) < 20:
            return None
        try:
            return int(f[19]), chr(f[0][0])
        except (ValueError, IndexError):
            return None

    def _fresh_info(self, pid, start):
        """A newly built Info for (pid, start), or None when it is gone or the
        start time no longer matches."""
        raw = read_bytes(os.path.join(self.cfg.proc, str(pid), "stat")) or b""
        r = raw.rfind(b")")
        lp = raw.find(b"(")
        f = raw[r + 2 :].split()
        try:
            if r < 0 or lp < 0 or int(f[19]) != start:
                return None
            flags = int(f[6])
            ppid = int(f[1])
        except (ValueError, IndexError):
            return None
        return self._make_info(pid, start, raw[lp + 1 : r].decode("utf-8", "replace"), flags, ppid)

    def _ledger_snapshot(self, pid, start):
        """What a target was before the signal: {pid, ppid, start, comm, unit}, or None when it is gone."""
        info = self._fresh_info(pid, start)
        if info is None:
            return None
        raw = read_bytes(os.path.join(self.cfg.proc, str(pid), "stat")) or b""
        try:  # (Info does not keep the parent: it is the second field after the comm)
            ppid = int(raw[raw.rfind(b")") + 2 :].split()[1])
        except (ValueError, IndexError):
            ppid = 0
        unit = ""
        for ln in (read_bytes(os.path.join(self.cfg.proc, str(pid), "cgroup")) or b"").decode("utf-8", "replace").splitlines():
            if ln.startswith("0::"):
                unit = ln[3:].rstrip("/").rsplit("/", 1)[-1][:200]
                break
        return {"pid": pid, "ppid": ppid, "start": start, "comm": info.comm, "unit": unit}

    def _record_ledger(self, snaps, sig_name, delivered):
        """Write the delivered targets to the ledger; an error here never changes the result."""
        try:
            c = self.cfg
            now = c.wall()
            for pid, start in delivered:
                snap = snaps.get((pid, start))
                if snap:
                    c.ledger_fn(c.ledger_path, dict(ts=now, **snap, sig=sig_name, via="taskmanager"))
        except Exception as exc:
            log_limited("ledger", "ledger write failed: %s: %s" % (type(exc).__name__, exc))

    def _check_target(self, pid, start, sig):
        """Return an error code for a refused target, or None when it may be signalled."""
        c = self.cfg
        if not isinstance(pid, int) or isinstance(pid, bool) or pid <= 0:
            return "bad_target"
        st = self._pid_state(pid)
        if st is None or st[0] != start:
            return "gone"
        if pid == 1 or pid == c.pid or pid == c.ppid:
            return "protected"
        # Never trust the scan cache here: exec keeps the pid and start time but
        # changes what the process is, and protection follows what it is now.
        info = self._fresh_info(pid, start)
        if info is None:
            return "gone"
        if info.kernel:
            return "protected"
        if info.uid != c.uid:
            return "not_yours"
        if sig in (signal.SIGTERM, signal.SIGKILL, signal.SIGSTOP) and info.protected:
            return "protected"
        return None

    def _deliver(self, targets, sig_name, what):
        """Signal (pid, start) targets. Returns the result dict (without id/t)."""
        c = self.cfg
        sig = SIGNALS.get(sig_name)
        if sig is None:
            log("%s -> refused (bad_signal %r)" % (what, sig_name))
            return {"ok": False, "error": "bad_signal", "alive": []}
        checks = []
        for pid, start in targets:
            checks.append((pid, start, self._check_target(pid, start, sig)))
        errors = [e for _p, _s, e in checks if e]
        hard = [e for e in errors if e not in ("gone",)]
        if hard:
            err = hard[0]
            log("%s sig=%s -> refused (%s)" % (what, sig_name, err))
            return {"ok": False, "error": err, "alive": [p for p, _s, e in checks if e is None or e != "gone"]}
        live = [(p, s) for p, s, e in checks if e is None]
        if not live:
            log("%s sig=%s -> gone" % (what, sig_name))
            return {"ok": False, "error": "gone", "alive": []}
        snaps = {}
        if sig_name in ("TERM", "KILL"):
            try:
                for pid, start in live:
                    snaps[(pid, start)] = self._ledger_snapshot(pid, start)
            except Exception as exc:
                log_limited("ledger", "ledger snapshot failed: %s: %s" % (type(exc).__name__, exc))
        delivered = []
        failure = ""
        for pid, start in live:
            try:
                c.kill_fn(pid, sig)
                delivered.append((pid, start))
            except ProcessLookupError:
                pass
            except PermissionError:
                failure = failure or "not_yours"
            except OSError:
                failure = failure or "failed"
        if snaps and delivered:
            self._record_ledger(snaps, sig_name, delivered)
        if sig_name in ("TERM", "KILL") and delivered and c.settle:
            c.sleep(c.settle)
        alive = []
        for pid, start in delivered:
            st = self._pid_state(pid)
            if st is not None and st[0] == start and st[1] != "Z":
                alive.append(pid)
        ok = bool(delivered) and not failure
        res = {"ok": ok, "alive": alive}
        if not ok:
            res["error"] = failure or "gone"
        log("%s sig=%s -> %s (%d signalled)" % (what, sig_name, "ok" if ok else res["error"], len(delivered)))
        return res

    def handle(self, cmd):
        """Handle one command dict; return a list of reply messages."""
        c = self.cfg
        op = cmd.get("op") if isinstance(cmd, dict) else None
        rid = cmd.get("id", "") if isinstance(cmd, dict) else ""
        if op == "view":
            self.set_view(cmd)
            return []
        if op == "pause":
            self.paused = True
            return []
        if op == "resume":
            self.paused = False
            return []
        if op == "signal":
            targets = []
            listed = cmd.get("targets")
            for t in listed if isinstance(listed, list) else []:
                if not isinstance(t, dict):
                    continue
                pid, start = _as_int(t.get("pid")), _as_int(t.get("start"))
                if pid is not None and start is not None:
                    targets.append((pid, start))
            if not targets or len(targets) > 512:
                return [{"t": "result", "id": rid, "ok": False, "error": "bad_target", "alive": []}]
            res = self._deliver(targets, str(cmd.get("sig", "")).upper(), "signal %s" % ",".join(str(p) for p, _s in targets[:8]))
            res.update({"t": "result", "id": rid})
            return [res]
        if op == "group_signal":
            key = str(cmd.get("key", ""))
            sig_name = str(cmd.get("sig", "")).upper()
            g = self._groups_by_key.get(key)
            if g is None:
                log("group_signal %s -> gone (no such group)" % key)
                return [{"t": "result", "id": rid, "ok": False, "error": "gone", "alive": []}]
            if g.own and sig_name != "CONT":
                log("group_signal %s -> refused (own group)" % key)
                return [{"t": "result", "id": rid, "ok": False, "error": "protected", "alive": []}]
            # Targets come from the grouping the user was looking at, with the
            # start times it recorded, so a pid reused since then reads as 'gone'
            # (the latest scan could already hold the new process).
            if sig_name == "TERM":
                roots = set(g.roots)
                targets = [(p.pid, p.start) for p in g.members if p.pid in roots]
            else:
                targets = [(p.pid, p.start) for p in g.members]
            if g.protected and sig_name in ("TERM", "KILL", "STOP"):
                log("group_signal %s -> refused (protected)" % key)
                return [{"t": "result", "id": rid, "ok": False, "error": "protected", "alive": []}]
            if g.section == "system" or not targets:
                err = "not_yours" if g.section == "system" else "gone"
                return [{"t": "result", "id": rid, "ok": False, "error": err, "alive": []}]
            skipped = 0
            if sig_name in ("KILL", "STOP", "CONT"):
                # A group can hold a process of another user (sudo in a
                # terminal): leave those out instead of refusing the whole group.
                mine = []
                for pid, start in targets:
                    info = self._fresh_info(pid, start)
                    if info is not None and (info.kernel or info.uid != c.uid):
                        skipped += 1
                    else:
                        mine.append((pid, start))  # gone ones stay: _deliver reads them as 'gone'
                targets = mine
                if not targets:
                    log("group_signal %s -> refused (not_yours)" % key)
                    return [{"t": "result", "id": rid, "ok": False, "error": "not_yours", "alive": [], "skipped": skipped}]
            res = self._deliver(targets, sig_name, "group_signal %s" % key)
            if skipped:
                res["skipped"] = skipped
            res.update({"t": "result", "id": rid})
            return [res]
        if op == "restart_unit":
            return self._restart_unit(rid, str(cmd.get("unit", "")))
        if op == "details":
            return self._details_op(cmd, rid)
        if op in STARTUP_OPS:
            return self._startup_op(op, cmd, rid)
        if op is None:
            return []
        return [{"t": "error", "where": "command", "message": "unknown op %s" % clean_text(str(op), 40)}]

    # -- details -----------------------------------------------------------

    def _fresh_devices(self, now):
        """A details request wants this process's GPU and network now, whatever columns are on
        screen: sample what is older than a tick (the panel polls every few seconds)."""
        procs = self._procs
        if not procs:
            return
        if self._gpu_pp_t is None or now - self._gpu_pp_t > 1.5:
            self._sample_gpu(procs, now)
        if self._net_t is None or now - self._net_t > 1.5:
            self._sample_net(procs, now)

    def _details_op(self, cmd, rid):
        det = self._details_obj()
        key = cmd.get("key")
        kind = "group" if isinstance(key, str) and key else "proc"
        if det is None:
            return [{"t": "details", "id": rid, "kind": kind, "ok": False, "error": "failed"}]
        c = self.cfg
        try:
            if kind == "group":
                g = self._groups_by_key.get(key)
                if g is None:
                    return [{"t": "details", "id": rid, "kind": "group", "ok": False, "error": "gone"}]
                members = [{"pid": p.pid, "start": p.start, "name": self.label_of(p), "cpu": num(p.cpu, 1), "mem": int(p.mem)}
                           for p in g.members]
                return [det.group(rid, key, members, windows=g.windows, unit=g.unit)]
            pid, start = _as_int(cmd.get("pid")), _as_int(cmd.get("start"))
            if pid is None or start is None or pid <= 0:
                return [{"t": "details", "id": rid, "kind": "proc", "ok": False, "error": "bad_target"}]
            now = c.clock()
            self._fresh_devices(now)
            info = self._static.get(pid)
            unit = info.unit if info is not None and info.start == start and info.manager == "user" else None
            entry = self._gpu_pp.get(pid) or {}
            net = self._net_pp.get(pid)
            return [det.process(rid, pid, start, gpu=entry.get("devs"),
                                net={"rx": net["net_rx"], "tx": net["net_tx"]} if net else None, unit=unit)]
        except Exception as exc:
            self._error("details", "details failed: %s" % exc)
            return [{"t": "details", "id": rid, "kind": kind, "ok": False, "error": "failed"}]

    # -- Startup and Services ----------------------------------------------

    def _refresh_protected(self, max_age=30.0):
        """The user units of protected processes and the sampler's own unit, for the Startup
        guards.  Taken on the main thread (a scan is not thread safe); the views that call this
        do not scan on their own, so an old scan is renewed."""
        c = self.cfg
        now = c.clock()
        if self._proc_scan_time is None or now - self._proc_scan_time > max_age:
            try:
                self._scan(now)
            except Exception as exc:
                log_limited("protscan", "process scan for Startup failed: %s" % exc)
        units = {p.info.unit for p in self._procs.values() if p.info.manager == "user" and p.info.protected and p.info.unit}
        own = self._static.get(c.pid)
        self._prot_cache = (units, own.unit if own is not None and own.unit else "")

    def _off_thread(self, run, fail):
        """Run `run()` -> message.  In the app (stream mode) it goes to a worker thread that
        emits the message when done: systemctl calls can take tens of seconds.  Returns the
        reply list for the caller (empty when threaded)."""

        def guarded():
            try:
                return run()
            except Exception as exc:
                self._error("startup", "%s: %s" % (type(exc).__name__, exc))
                return fail

        if self.cfg.async_restart and self.emit:
            def worker():
                msg = guarded()
                if msg:
                    self.emit(msg)

            threading.Thread(target=worker, daemon=True).start()
            return []
        msg = guarded()
        return [msg] if msg else []

    def _startup_op(self, op, cmd, rid):
        is_journal = op == "journal"
        fail = ({"t": "journal", "id": rid, "ok": False, "lines": [], "error": "failed"} if is_journal
                else {"t": "result", "id": rid, "ok": False, "error": "failed", "alive": []})
        st = self._startup_obj()
        if st is None:
            return [fail]
        bad = ({"t": "journal", "id": rid, "ok": False, "lines": [], "error": "bad_target"} if is_journal
               else {"t": "result", "id": rid, "ok": False, "error": "bad_target", "alive": []})
        unit, key = cmd.get("unit"), cmd.get("key")
        if op == "unit_action":
            action, scope = cmd.get("action"), cmd.get("scope", "user")
            if not isinstance(unit, str) or not isinstance(action, str) or scope not in ("user", "system"):
                return [bad]
            now_flag = cmd.get("now") is True

            def call():
                return st.unit_action(rid, unit, action, now=now_flag, scope=scope)
        elif op == "autostart_set":
            if not isinstance(key, str) or not isinstance(cmd.get("enabled"), bool):
                return [bad]
            enabled, now_flag = cmd["enabled"], cmd.get("now") is True

            def call():
                return st.autostart_set(rid, key, enabled, now=now_flag)
        elif op in ("autostart_repair", "stop_scope"):
            if not isinstance(key, str):
                return [bad]

            def call():
                return getattr(st, op)(rid, key)
        else:
            scope = cmd.get("scope", "user")
            if not isinstance(unit, str) or scope not in ("user", "system"):
                return [bad]

            def call():
                return st.journal(rid, unit, scope=scope)

        if not is_journal:
            self._refresh_protected()

        def run():
            msg = call()
            if not is_journal:
                self._side_force = True  # the page shows the new state without waiting 10 s
            return msg

        return self._off_thread(run, fail)

    def side_messages(self, force=False):
        """The Startup or Services message when one is due (entering the page, then every 10 s
        while it is visible).  Built off the tick thread in the app."""
        v = self.view
        page = v["page"]
        if page not in ("startup", "services"):
            self._side_key = None
            return []
        c = self.cfg
        now = c.clock()
        scope = v["scope"] if page == "services" else ""
        key = (page, scope)
        if not (force or self._side_force or key != self._side_key or now - self._side_time >= SIDE_EVERY):
            return []
        if self._side_busy:
            return []
        st = self._startup_obj()
        if st is None:
            return []
        fresh = force or self._side_force or key != self._side_key
        self._side_key, self._side_time, self._side_force = key, now, False
        self._refresh_protected()
        self._side_seq += 1
        seq = self._side_seq
        if fresh:
            # entering the page, or after a write: read the slow inventory again
            getattr(st, "invalidate", lambda: None)()

        def run():
            # No action_lock here: a listing only reads, and a slow or hung systemctl would
            # hold up every later Start, Stop or toggle (the lock serialises those).
            try:
                if page == "startup":
                    return st.startup_message(seq)
                return st.services_message(scope)
            finally:
                self._side_busy = False

        self._side_busy = True
        return self._off_thread(run, None)

    def _restart_unit(self, rid, unit):
        c = self.cfg
        self._refresh_units(force=self._units_user_time is None)
        protected_units = {p.info.unit for p in self._procs.values() if p.info.manager == "user" and p.info.protected}
        own = self._static.get(c.pid)
        own_unit = own.unit if own is not None else ""
        err = ""
        if not UNIT_NAME_RE.match(unit) or not unit.endswith(".service"):
            err = "bad_target"
        elif unit.startswith(NEVER_RESTART_PREFIXES) or unit in protected_units:
            err = "protected"
        elif unit == own_unit and own_unit:
            err = "protected"
        elif unit not in self._units_user:
            self._note_unit_miss()
            if unit not in self._units_user:
                err = "gone"
        if err:
            log("restart_unit %s -> refused (%s)" % (unit, err))
            return [{"t": "result", "id": rid, "ok": False, "error": err, "alive": []}]

        def run():
            with self._restart_lock:
                rc, _out, stderr = c.systemctl(["--user", "restart", unit])
            if rc == 0:
                log("restart_unit %s -> ok" % unit)
                msg = {"t": "result", "id": rid, "ok": True, "alive": []}
            else:
                log("restart_unit %s -> failed rc=%s" % (unit, rc))
                msg = {"t": "result", "id": rid, "ok": False, "error": "failed", "alive": []}
            return msg

        if c.async_restart and self.emit:
            def worker():
                self.emit(run())

            threading.Thread(target=worker, daemon=True).start()
            return []
        return [run()]

    # -- main loop ---------------------------------------------------------

    def _view_state(self):
        v = self.view
        return (v["page"], frozenset(v["expanded"]), v["kernel"], v["mine"], v["sub"], v["scope"], v["cols"], self.paused)

    def _guard(self, what, exc):
        """An exception inside the loop: log it (a traceback line, rate limited)
        and tell the app once a minute, then carry on."""
        import traceback

        if isinstance(exc, BrokenPipeError):
            raise exc  # the app is gone: serve() ends quietly
        tb = traceback.extract_tb(exc.__traceback__)
        where = "%s:%d" % (os.path.basename(tb[-1].filename), tb[-1].lineno) if tb else "?"
        log_limited("guard-" + what, "%s failed: %s: %s (%s)" % (what, type(exc).__name__, exc, where))
        try:
            self._error("sampler", "%s failed: %s" % (what, type(exc).__name__))
        except BrokenPipeError:
            raise
        except Exception:
            pass

    def serve(self, stdin_fd, out_write):
        """Run until stdin closes.  `out_write(line)` writes one output line."""
        lock = self._emit_lock

        def emit(msg):
            try:
                line = json.dumps(msg, separators=(",", ":"), allow_nan=False)
            except ValueError:
                line = json.dumps(_scrub(msg), separators=(",", ":"), allow_nan=False)
            with lock:
                out_write(line + "\n")

        self.emit = emit
        c = self.cfg
        emit(self.hello())
        try:
            self._refresh_units(force=True)
            self.desktop.refresh(force=True)
            # prime the counters so the first tick has real rates
            self._sample_sys()
            if self.view["page"] in ("apps", "processes"):
                self._scan(c.clock())
        except Exception as exc:
            self._guard("start", exc)
        next_tick = c.clock() + 0.4
        buf = b""
        eof = False
        try:
            while not eof:
                now = c.clock()
                timeout = None if self.paused else max(0.0, next_tick - now)
                rlist = [stdin_fd]
                ev = self.hypr.event_fd() if self.view["page"] == "apps" else None
                if ev is not None:
                    rlist.append(ev)
                ready, _w, _x = select.select(rlist, [], [], timeout)
                changed = False
                if stdin_fd in ready:
                    try:
                        data = os.read(stdin_fd, 65536)
                    except OSError:
                        data = b""
                    if not data:
                        eof = True
                    buf += data
                    while b"\n" in buf:
                        line, buf = buf.split(b"\n", 1)
                        line = line.strip()
                        if not line:
                            continue
                        try:
                            cmd = json.loads(line.decode("utf-8", "replace"))
                        except (ValueError, RecursionError):  # nesting can overflow the parser
                            log_limited("badjson", "ignoring malformed command")
                            continue
                        before = self._view_state()
                        try:
                            for reply in self.handle(cmd):
                                emit(reply)
                        except Exception as exc:  # one bad command must not end the sampler
                            self._guard("command", exc)
                        after = self._view_state()
                        if before != after:
                            changed = True
                            if before[-1] and not after[-1]:
                                next_tick = c.clock()
                    if len(buf) > 1 << 20:
                        buf = b""
                if ev is not None and ev in ready:
                    if self.hypr.drain_events():
                        self._clients_dirty = True
                if eof:
                    break
                if self.paused:
                    continue
                now = c.clock()
                if now >= next_tick:
                    try:
                        emit(self.tick(resample=True))
                        for msg in self.side_messages():
                            emit(msg)
                    except Exception as exc:  # the next tick may well succeed
                        self._guard("tick", exc)
                    next_tick = max(next_tick + self.view["interval"] / 1000.0, now + 0.05)
                    if next_tick < now:
                        next_tick = now + self.view["interval"] / 1000.0
                elif changed:
                    stale = self._proc_scan_time is None or now - self._proc_scan_time > 2.5 * self.view["interval"] / 1000.0
                    try:
                        emit(self.tick(resample=stale and self.view["page"] in ("apps", "processes")))
                        for msg in self.side_messages():
                            emit(msg)
                    except Exception as exc:
                        self._guard("tick", exc)
        except BrokenPipeError:
            pass
        times = os.times()
        log("exit: cpu=%.3fs (user %.3f sys %.3f)" % (times.user + times.system, times.user, times.system))


def _scrub(obj):
    """Replace non-finite numbers so a message can always be encoded."""
    if isinstance(obj, float):
        return obj if math.isfinite(obj) else 0
    if isinstance(obj, dict):
        return {k: _scrub(v) for k, v in obj.items()}
    if isinstance(obj, (list, tuple)):
        return [_scrub(v) for v in obj]
    return obj


def run_once(sampler, write):
    """--once: hello plus one full tick, after two samples ~500 ms apart."""
    c = sampler.cfg

    def emit(msg):
        try:
            line = json.dumps(msg, separators=(",", ":"), allow_nan=False)
        except ValueError:
            line = json.dumps(_scrub(msg), separators=(",", ":"), allow_nan=False)
        write(line + "\n")

    sampler.emit = None  # --once prints exactly two lines; errors go to stderr only
    sampler._force_heavy = True
    sampler._refresh_units(force=True)
    emit(sampler.hello())
    sampler._sample_sys()
    sampler._scan(c.clock())
    sampler._sample_devices(sampler._procs, c.clock(), once=True)  # the baseline of the rates
    c.sleep(0.5)
    emit(sampler.tick(resample=True, once=True))


def parse_args(argv):
    opts = {"mode": "stream", "interval": 1000}
    kw = {}
    it = iter(argv)
    for a in it:
        if a == "--once":
            opts["mode"] = "once"
        elif a == "--stream":
            opts["mode"] = "stream"
        elif a == "--background":
            opts["mode"] = "background"
        elif a in ("--proc", "--sys", "--home", "--run"):
            kw[a[2:]] = next(it, "")
        elif a == "--interval":
            try:
                opts["interval"] = int(next(it, "1000"))
            except ValueError:
                pass
        elif a in ("-h", "--help"):
            print(__doc__)
            sys.exit(0)
    return opts, kw


def run_background(kw):
    """--background: the dock's background-apps helper (background.py), run until stdin closes."""
    cfg = Config(use_units=False, **kw)  # the groups are named without a `systemctl list-units`
    cfg.async_restart = True  # a quit or a force quit never holds up the snapshots
    mod = load_backend(cfg, "background")
    if mod is None:
        log("background.py is missing or broken")
        return 1

    def write(text):
        sys.stdout.write(text)
        sys.stdout.flush()

    # the module itself (a copy of its names when it was loaded without being registered, as the tests do)
    me = sys.modules.get(__name__) or types.SimpleNamespace(**globals())
    try:
        mod.run(me, cfg, sys.stdin.fileno(), write)
    except (BrokenPipeError, KeyboardInterrupt):
        pass
    return 0


def main(argv=None):
    opts, kw = parse_args(sys.argv[1:] if argv is None else argv)
    try:
        os.nice(5)
    except OSError:
        pass
    if opts["mode"] == "background":
        return run_background(kw)
    cfg = Config(**kw)
    cfg.async_restart = opts["mode"] == "stream"  # systemctl restart can take a while
    sampler = Sampler(cfg)
    sampler.view["interval"] = opts["interval"]

    def write(text):
        sys.stdout.write(text)
        sys.stdout.flush()

    try:
        if opts["mode"] == "once":
            run_once(sampler, write)
        else:
            sampler.serve(sys.stdin.fileno(), write)
    except BrokenPipeError:
        pass
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
