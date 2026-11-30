#!/usr/bin/env python3
"""Startup and Services backend of the Task Manager (v2).

Read side
    startup_message()   what starts at login: Hyprland exec lines, XDG autostart,
                        enabled user units and timers, with honest idle-cost fields
    services_message()  every loaded or enabled unit of the user (or, read-only,
                        the system) manager
    journal()           the last 200 journal lines of a user unit, sanitised

Write side (user manager only, never root, never a path from the UI)
    unit_action()       start | stop | restart | enable | disable (+ --now)
    autostart_set()     turn a startup item on or off ("unit:", "xdg:" keys)
    autostart_repair()  fix a broken XDG entry (only the Bitwarden mapping)
    stop_scope()        stop a running optional Hyprland item for this session

Every effect is injectable, so tests never touch the real session:
    runner(argv, timeout=None) -> (rc, stdout, stderr)   systemctl, systemd-analyze, journalctl
    home, cgroot, proc, hyprland_lua, system_autostart_dirs, manifest_path, held_path
    wall(), mono(), env (XDG_CURRENT_DESKTOP, PATH), icon_fn, protected_fn, own_unit_fn

The slow inventory (unit files, timers, hyprland.lua, XDG entries, the critical chain) is cached
for INVENTORY_TTL seconds and read again after any write or `invalidate()`; a steady refresh is
one `list-units` of the app scopes plus one batched `show`.

Keys the UI sends back are resolved against a fresh inventory, never turned into
paths: "hypr:<id>", "xdg:<desktop file name>", "unit:<unit name>".

Held overlay: before a toggle changes a file the repo tracks, the path is written to
~/.local/state/goose-desktop/startup-held.json so `goose-deploy` leaves it alone
(see HeldFile).  The entry is removed again if the toggle fails.
"""
import fnmatch
import hashlib
import json
import math
import os
import re
import shlex
import stat
import subprocess
import sys
import tempfile
import threading
import time

# ---------------------------------------------------------------------------
# text and name hygiene
# ---------------------------------------------------------------------------

_CTRL_RE = re.compile(
    # C0/C1 controls, bidi marks and embeddings, zero-width characters, the
    # line and paragraph separators and the byte-order mark (same set as sampler.py)
    "[\x00-\x1f\x7f-\x9f؜​-‏ -‮⁠-⁩﻿]"
)

# A unit name: no leading dash (it would read as an option), no slash, no space.
UNIT_RE = re.compile(r"^[A-Za-z0-9_:\\][A-Za-z0-9:_.@\\-]{0,254}\.(service|timer|socket)$")
SCOPE_RE = re.compile(r"^app-Hyprland-[A-Za-z0-9_:\\][A-Za-z0-9:_.@\\-]{0,200}\.scope$")
# A desktop file name: plain ASCII, no slash, no leading dot.
DESKTOP_RE = re.compile(r"^[A-Za-z0-9_][A-Za-z0-9._+-]{0,150}\.desktop$")
HYPR_ID_RE = re.compile(r"^[a-z0-9][a-z0-9-]{0,60}$")

# The v1 sampler's guards (sampler.py): the units that end the session or the sound.
SESSION_UNIT_PREFIXES = ("wayland-wm", "wayland-session", "graphical-session")
NEVER_RESTART_PREFIXES = ("wayland-wm@", "wayland-session", "dbus", "pipewire", "wireplumber")

SHOW_PROPS = (
    "Id,Description,LoadState,ActiveState,SubState,UnitFileState,ActiveEnterTimestamp,"
    "ActiveEnterTimestampMonotonic,CPUUsageNSec,MemoryCurrent,NRestarts,Result,FragmentPath,"
    "SourcePath,ControlGroup,MainPID,ExecMainStatus,Triggers,TriggeredBy,"
    "NextElapseUSecRealtime,LastTriggerUSec"
).split(",")
U64_MAX = 18446744073709551615

TOGGLE_TYPES = (".service", ".timer", ".socket")
ACTION_TYPES = (".service",)  # start, stop, restart
UNIT_ACTIONS = ("start", "stop", "restart", "enable", "disable")
# UnitFileState values `systemctl enable|disable` can act on.
INSTALLABLE = {"enabled", "enabled-runtime", "disabled", "linked", "linked-runtime"}

HELD_REASON = "Turned off in Startup"
HELD_REASON_REPAIR = "Repaired in Startup"
OVERRIDE_MARK = "X-GoOSe-Startup-Override=true"

XDG_FILE_LIMIT = 131072  # the biggest autostart entry read or rewritten
INVENTORY_TTL = 60.0  # the slow inventory (unit files, timers, XDG, hyprland.lua) is re-read this often
GLOBAL_UNIT_DIRS = ("/etc/systemd/user", "/usr/lib/systemd/user")

IDLE_HIGH_CPU, IDLE_HIGH_MEM = 2.0, 400 * 1024 * 1024
IDLE_MED_CPU, IDLE_MED_MEM = 0.5, 100 * 1024 * 1024


def clean_text(text, limit=None):
    """Untrusted text: drop control and bidi characters, trim, cap."""
    if not text:
        return ""
    text = _CTRL_RE.sub(" ", str(text)).strip()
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
    return round(value, digits) if digits is not None else value


def ascii_key(name):
    """A key for a name the UI cannot send back verbatim (odd characters)."""
    return name.encode("ascii", "backslashreplace").decode("ascii")


def unit_escape(text):
    """`systemd-escape` for a path-free string (what the XDG generator does to a file stem)."""
    out = []
    for i, ch in enumerate(text):
        if ch == "/":
            out.append("-")
        elif (ch.isascii() and ch.isalnum()) or ch in ":_" or (ch == "." and i > 0):
            out.append(ch)
        else:
            out.extend("\\x%02x" % b for b in ch.encode("utf-8"))
    return "".join(out)


def unit_description(name, desc):
    """systemd describes a unit without a Description= by its own name, which says nothing."""
    desc = clean_text(desc, 200)
    stem = name.rsplit(".", 1)[0]
    if desc in (name, stem, stem.replace("\\x2d", "-")):
        return ""
    return desc


# ---------------------------------------------------------------------------
# the never-disable policy (study H)
# ---------------------------------------------------------------------------
# level: "locked"  never stopped, disabled or restarted here
#        "confirm" allowed behind a confirm dialog (the text is the dialog's)
#        "free"    allowed without a dialog
# Unknown names are not in these tables: they default to "confirm" with a generic text,
# and the tests fail when a unit or Hyprland row of THIS machine is not listed.

SESSION = "Part of your desktop session"
UNIT_POLICY = [
    # desktop session (ending any of these logs you out)
    ("wayland-wm@*", "locked", SESSION, ""),
    ("wayland-wm-env@*", "locked", SESSION, ""),
    ("wayland-wm-app-daemon.service", "locked", "Needed to start apps", ""),
    ("wayland-session*", "locked", SESSION, ""),
    ("graphical-session*", "locked", SESSION, ""),
    ("xdg-desktop-autostart.target", "locked", SESSION, ""),
    ("*.target", "locked", SESSION, ""),
    # buses, sound, secrets, portals
    ("dbus*", "locked", "Needed for apps to talk to each other", ""),
    ("dconf*", "locked", "Needed to store app settings", ""),
    ("pipewire*", "locked", "Needed for sound and screen sharing", ""),
    ("wireplumber*", "locked", "Needed for sound", ""),
    ("gnome-keyring-daemon*", "locked", "Needed for saved passwords", ""),
    ("p11-kit-server*", "locked", "Needed for saved passwords", ""),
    ("app-gnome\\x2dkeyring*", "locked", "Needed for saved passwords", ""),
    ("xdg-desktop-portal*", "locked", "Needed for file pickers and screen sharing", ""),
    ("xdg-document-portal*", "locked", "Needed for file pickers", ""),
    ("xdg-permission-store*", "locked", "Needed for file pickers", ""),
    ("at-spi-dbus-bus*", "locked", "Needed by accessibility tools", ""),
    ("systemd-userdbd*", "locked", "Part of your desktop session", ""),
    ("xhr1s-utility-runtime.service", "locked", "Needed to create folders other services rely on", ""),
    # these can be started by D-Bus as units of their own, and are as needed as their processes
    ("goose-notify.service", "locked", "Needed for notifications", ""),
    ("hyprpolkitagent*", "locked", "Needed for administrator prompts", ""),
    # allowed behind a confirm dialog.  The text is only the consequence, a clause that goes
    # after "From your next login, " or before " until you start it again": no capital
    # unless it is a name, no full stop.  The page builds the sentence around it.
    ("goose-agent.service", "confirm", "",
     "Super+A, notifications and scheduled work don't run"),
    ("hypridle.service", "confirm", "",
     "the screen doesn't dim or lock when you're idle"),
    ("goose-steward.timer", "confirm", "", "GoOSe health checks don't run"),
    ("goose-insights.timer", "confirm", "", "GoOSe health reports don't run"),
    # free to toggle
    ("goose-notes.service", "free", "", ""),
    ("xhr1s-clipboard.service", "free", "", ""),
    ("xhr1s-presentation.service", "free", "", ""),
    ("xhr1s-keep-awake.service", "free", "", ""),
    # a presentation (desktop-presentation present on): a transient unit; stopping it ends the presentation
    ("goose-present.service", "free", "", ""),
    # GoOSe Contacts: the six-hourly local duplicate and name review
    ("goose-contacts-enrich.service", "free", "", ""),
    ("goose-contacts-enrich.timer", "free", "", ""),
    # GNOME's disk and USB drive monitor, started with the session
    ("gvfs-udisks2-volume-monitor.service", "confirm", "",
     "disks and USB drives don't show up in the file manager"),
    ("goose-review.service", "free", "", ""),
    ("goose-review.timer", "free", "", ""),
    ("goose-steward.service", "free", "", ""),
    ("goose-insights.service", "free", "", ""),
    ("xdg-user-dirs.service", "free", "", ""),
    ("thunar.service", "free", "", ""),
    ("evolution-alarm-notify.service", "free", "", ""),
]

# Extra sentence for Restart, by unit (the page adds it to its own "It stops for a moment" text).
RESTART_NOTES = {"goose-agent.service": "Running agent work stops."}

XDG_POLICY = [
    ("gnome-keyring-*.desktop", "locked", "Needed for saved passwords", ""),
    ("at-spi-dbus-bus.desktop", "locked", "Needed by accessibility tools", ""),
    ("nm-applet.desktop", "confirm", "",
     "there's no network icon to manage connections from"),
    ("xdg-user-dirs.desktop", "free", "", ""),
    ("org.gnome.Evolution-alarm-notify.desktop", "free", "", ""),
    ("bitwarden.desktop", "free", "", ""),
]

HYPR_POLICY = {
    "uwsm-finalize": ("locked", SESSION, ""),
    "app-daemon": ("locked", "Needed to start apps", ""),
    "notify": ("locked", "Needed for notifications", ""),
    "hyprpolkitagent": ("locked", "Needed for administrator prompts", ""),
    "quickshell-shell": ("locked", "Needed for your panel, dock and menus", ""),
    # Both are in the v1 protected set (the sampler never ends them), so Startup shows no Stop
    # for them (see _hypr_stoppable).  The texts stay for the day that rule changes.
    "wallpaper": ("confirm", "", "the wallpaper stops"),
    "launcher": ("confirm", "", "the app launcher may open slowly on its next key press"),
    # Starts hidden; goose-view starts it again when it opens a photo, so stopping it only makes the next photo slower.
    "viewer": ("confirm", "", "the next photo opens a little slower"),
}

# System units are read-only here; this only words the "Needs administrator" row.
SYSTEM_POLICY = [
    ("getty@*", "locked", "Text login", ""),
    ("autovt@*", "locked", "Text login", ""),
    ("NetworkManager*", "locked", "Your network connection", ""),
    ("systemd-*", "locked", "Part of the system", ""),
    ("*.target", "locked", "Part of the system", ""),
    ("bluetooth.service", "confirm", "", "Bluetooth devices stop working"),
    ("nvidia-powerd.service", "confirm", "", "NVIDIA dynamic power management stops"),
]

# Not a consequence clause: the page shows it whole when a row has no text of its own.
DEFAULT_CONFIRM = "GoOSe doesn't know what relies on this."


class Policy:
    __slots__ = ("level", "reason", "confirm", "explicit")

    def __init__(self, level, reason="", confirm="", explicit=True):
        self.level = level
        self.reason = reason
        self.confirm = confirm
        self.explicit = explicit

    @property
    def locked(self):
        return self.level == "locked"

    @property
    def needs_confirm(self):
        return self.level == "confirm"

    def as_dict(self):
        return {"level": self.level, "reason": self.reason, "confirm": self.confirm,
                "explicit": self.explicit}


def _lookup(table, name):
    for glob, level, reason, confirm in table:
        if fnmatch.fnmatchcase(name, glob):
            return Policy(level, reason, confirm, True)
    return Policy("confirm", "", DEFAULT_CONFIRM, False)


_XDG_UNIT_RE = re.compile(r"^app-(.+)@autostart\.service$")


def unit_unescape(text):
    """Undo `unit_escape` for the stem of an XDG-generated unit: '\\x2d' -> '-'."""
    try:
        raw = re.sub(r"\\x([0-9a-fA-F]{2})", lambda m: chr(int(m.group(1), 16)), text)
        return raw.encode("latin-1").decode("utf-8")
    except (UnicodeError, ValueError):
        return text


def xdg_file_of_unit(name):
    """'app-nm\\x2dapplet@autostart.service' -> 'nm-applet.desktop'; None for any other unit."""
    m = _XDG_UNIT_RE.match(name or "")
    if not m or "@" in m.group(1):
        return None
    stem = unit_unescape(m.group(1))
    return stem + ".desktop" if stem and "/" not in stem else None


def unit_policy(name):
    """A unit the XDG generator made from an autostart entry follows that entry's policy
    (XDG_POLICY), so Services and Startup agree about it."""
    desktop = xdg_file_of_unit(name)
    if desktop is not None:
        pol = _lookup(XDG_POLICY, desktop)
        if pol.explicit:
            return pol
    return _lookup(UNIT_POLICY, name)


def xdg_policy(filename):
    return _lookup(XDG_POLICY, filename)


def system_policy(name):
    return _lookup(SYSTEM_POLICY, name)


def hypr_policy(item_id):
    row = HYPR_POLICY.get(item_id)
    if row is None:
        return Policy("confirm", "", DEFAULT_CONFIRM, False)
    return Policy(row[0], row[1], row[2], True)


def policy_for_key(key):
    kind, _, name = key.partition(":")
    if kind == "unit":
        return unit_policy(name)
    if kind == "xdg":
        return xdg_policy(name)
    if kind == "hypr":
        return hypr_policy(name)
    if kind == "system":
        return system_policy(name)
    return Policy("confirm", "", DEFAULT_CONFIRM, False)


def v1_protected(unit, extra=(), own=""):
    """The v1 guards for stopping or restarting a unit."""
    return bool(
        unit.startswith(NEVER_RESTART_PREFIXES)
        or unit in extra
        or (own and unit == own)
    )


# ---------------------------------------------------------------------------
# icons (names are in the kit's lucide set; icon_fn may refine from a desktop Icon=)
# ---------------------------------------------------------------------------

UNIT_ICONS = [
    ("goose-agent*", "message-square"), ("goose-notes*", "notebook-pen"),
    ("goose-present*", "presentation"), ("goose-*", "goose"),
    ("hypridle*", "moon"), ("xhr1s-clipboard*", "clipboard"), ("xhr1s-presentation*", "presentation"),
    ("xhr1s-keep-awake*", "coffee"),
    ("pipewire*", "volume-2"), ("wireplumber*", "volume-2"),
    ("gnome-keyring*", "key-round"), ("p11-kit*", "key-round"), ("ssh-agent*", "key-round"),
    ("bluetooth*", "bluetooth"), ("NetworkManager*", "network"),
    ("wayland-wm-app-daemon*", "app-window"),
    ("wayland-*", "monitor"), ("graphical-session*", "monitor"),
]
UNIT_FALLBACK_ICON = "box"  # the same as an app without a better one on the Apps page
# Friendly titles; the unit's own Description moves to the subtitle.
UNIT_TITLES = [
    ("goose-agent.service", "GoOSe agent"),
    ("wayland-wm@*", "Hyprland session"),
    ("wayland-wm-app-daemon.service", "App launcher daemon"),
]
XDG_ICONS = [
    ("bitwarden*", "bitwarden"), ("nm-applet*", "network"), ("gnome-keyring*", "key-round"),
    ("at-spi*", "glasses"), ("xdg-user-dirs*", "folder"), ("*Evolution*", "calendar"),
]
HYPR_ICONS = {
    "uwsm-finalize": "power", "app-daemon": "app-window", "notify": "bell", "hyprpolkitagent": "shield",
    "quickshell-shell": "goose", "wallpaper": "image", "launcher": "goose", "viewer": "image",
}
_ICON_RE = re.compile(r"^[a-z0-9][a-z0-9-]{0,40}$")


def _icon_from(table, name, fallback):
    for glob, icon in table:
        if fnmatch.fnmatchcase(name, glob):
            return icon
    return fallback


# ---------------------------------------------------------------------------
# runner
# ---------------------------------------------------------------------------


def default_runner(argv, timeout=40):
    """Run a command; return (returncode, stdout, stderr).  Never raises."""
    try:
        env = dict(os.environ)
        env["LC_ALL"] = "C"
        res = subprocess.run(list(argv), capture_output=True, text=True, timeout=timeout, env=env)
        return res.returncode, res.stdout, res.stderr
    except (OSError, subprocess.SubprocessError) as exc:
        return 127, "", str(exc)


def runner_from_systemctl(systemctl_fn, fallback=default_runner):
    """Adapt a sampler-style `systemctl(args)` function: argv[0]=='systemctl' goes
    through it, anything else (systemd-analyze, journalctl) through `fallback`."""

    def run(argv, timeout=None):
        if argv and argv[0] == "systemctl":
            return systemctl_fn(list(argv[1:]))
        return fallback(argv) if timeout is None else fallback(argv, timeout)

    return run


# ---------------------------------------------------------------------------
# small parsers
# ---------------------------------------------------------------------------


def parse_desktop(text):
    """The [Desktop Entry] group as a dict (locale variants ignored, first value wins)."""
    out = {}
    group = None
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("[") and line.endswith("]"):
            group = line[1:-1]
            continue
        if group != "Desktop Entry" or "=" not in line:
            continue
        key, _, value = line.partition("=")
        key = key.strip()
        if "[" in key:
            continue
        out.setdefault(key, value.strip())
    return out


def set_hidden(text, hidden):
    """text with Hidden=true added (or every Hidden= line removed) in [Desktop Entry].
    Returns None when the file has no [Desktop Entry] group."""
    lines = text.splitlines()
    out = []
    in_group = False
    seen = False
    for raw in lines:
        line = raw.strip()
        if line.startswith("[") and line.endswith("]"):
            in_group = line == "[Desktop Entry]"
            seen = seen or in_group
            out.append(raw)
            if in_group and hidden:
                out.append("Hidden=true")
            continue
        if in_group and re.match(r"^Hidden\s*=", line):
            continue
        out.append(raw)
    if not seen:
        return None
    return "\n".join(out) + "\n"


def set_exec(text, new_exec):
    """text with the Exec= line of [Desktop Entry] replaced; None when there is none."""
    out = []
    in_group = False
    done = False
    for raw in text.splitlines():
        line = raw.strip()
        if line.startswith("[") and line.endswith("]"):
            in_group = line == "[Desktop Entry]"
        if in_group and not done and re.match(r"^Exec\s*=", line):
            out.append("Exec=" + new_exec)
            done = True
            continue
        out.append(raw)
    return "\n".join(out) + "\n" if done else None


_SPAN_RE = re.compile(r"(\d+(?:\.\d+)?)\s*(us|ms|min|s|h|d)\b")
_SPAN_UNITS = {"us": 1e-6, "ms": 1e-3, "s": 1.0, "min": 60.0, "h": 3600.0, "d": 86400.0}


def parse_span(text):
    """'1min 19.407s' -> 79.407; None when there is no number."""
    total = 0.0
    found = False
    for value, unit in _SPAN_RE.findall(text):
        total += float(value) * _SPAN_UNITS[unit]
        found = True
    return round(total, 3) if found else None


def parse_analyze(text):
    """`systemd-analyze` -> {firmware, loader, kernel, initrd, userspace, total} seconds (known ones only)."""
    for line in text.splitlines():
        if not line.startswith("Startup finished in"):
            continue
        body = line[len("Startup finished in"):]
        head, _, total = body.partition("=")
        out = {}
        for part in head.split("+"):
            m = re.match(r"\s*(.*?)\s*\((firmware|loader|kernel|initrd|userspace)\)\s*$", part)
            if m:
                value = parse_span(m.group(1))
                if value is not None:
                    out[m.group(2)] = value
        value = parse_span(total)
        if value is not None:
            out["total"] = value
        return out
    return {}


_CHAIN_UNIT_RE = re.compile(r"([A-Za-z0-9_:\\][A-Za-z0-9:_.@\\-]*\.(?:service|target|socket|timer|path|mount))")


def parse_chain(text):
    """Unit names on a `systemd-analyze critical-chain` output."""
    names = set()
    for line in text.splitlines():
        m = _CHAIN_UNIT_RE.search(line)
        if m and "@" in line:
            names.add(m.group(1))
    return names


def parse_show(text):
    """`systemctl show` of several units -> {Id: {prop: value}} (blocks split by blank lines)."""
    out = {}
    block = {}

    def flush():
        if block.get("Id"):
            out[block["Id"]] = dict(block)
        block.clear()

    for line in text.splitlines():
        if not line.strip():
            flush()
            continue
        key, sep, value = line.partition("=")
        if sep:
            block[key] = value
    flush()
    return out


def parse_unix(value):
    """'@1791179849' -> 1791179849; None for anything else."""
    if value and value.startswith("@"):
        try:
            return int(value[1:])
        except ValueError:
            return None
    return None


def prop_int(value):
    """A systemd u64 property: None for '[not set]', empty or the u64 maximum."""
    try:
        n = int(value)
    except (TypeError, ValueError):
        return None
    if n < 0 or n >= U64_MAX:
        return None
    return n


def parse_hyprland_exec(text):
    """The commands `hl.exec_cmd("...")` runs inside hl.on("hyprland.start", ...), in order."""
    m = re.search(r"""hl\.on\(\s*["']hyprland\.start["']\s*,\s*function\s*\(\s*\)""", text)
    if not m:
        return []
    body = text[m.end():]
    end = re.search(r"^\s*end\s*\)", body, re.M)
    if end:
        body = body[:end.start()]
    cmds = []
    pat = re.compile(r"""hl\.exec_cmd\(\s*(?:"((?:[^"\\]|\\.)*)"|'((?:[^'\\]|\\.)*)')\s*\)""")
    for line in body.splitlines():
        if line.strip().startswith("--"):
            continue
        for hit in pat.finditer(line):
            raw = hit.group(1) if hit.group(1) is not None else hit.group(2)
            cmds.append(re.sub(r"\\(.)", r"\1", raw))
        if len(cmds) >= 64:
            break
    return cmds


# ---------------------------------------------------------------------------
# Hyprland rows: command -> stable id
# ---------------------------------------------------------------------------


def _exec_tokens(cmd, home):
    try:
        tokens = shlex.split(cmd)
    except ValueError:
        tokens = cmd.split()
    tokens = [home + t[1:] if t.startswith("~/") else t for t in tokens]
    if tokens[:3] == ["uwsm", "app", "--"]:
        tokens = tokens[3:]
    return tokens


def hypr_identify(cmd, home):
    """-> dict(id, kind, exe, tokens) for one exec line.  kind: oneshot | unit | scope."""
    tokens = _exec_tokens(cmd, home)
    try:
        raw = shlex.split(cmd) if cmd.strip() else []
    except ValueError:  # an unbalanced quote: one bad line must not empty the page
        raw = cmd.split()
    exe = os.path.basename(tokens[0]) if tokens else ""
    info = {"kind": "scope", "exe": exe, "tokens": tokens, "unit": ""}
    if raw[:2] == ["uwsm", "finalize"]:
        info.update(id="uwsm-finalize", kind="oneshot")
    elif "wayland-wm-app-daemon.service" in tokens:
        info.update(id="app-daemon", kind="unit", unit="wayland-wm-app-daemon.service")
    elif exe == "hyprpolkitagent":
        info["id"] = "hyprpolkitagent"
    elif exe == "quickshell" and any(t.endswith("goose-notify/notify.qml") for t in tokens):
        # goose-notify, the notification resident (it holds the notification name); before the generic
        # quickshell rules, which would take it for the desktop shell or the launcher.
        info["id"] = "notify"
    elif exe == "quickshell" and any(_is_viewer_path(t) for t in tokens):
        # the image viewer, a resident that starts with no window
        info["id"] = "viewer"
    elif exe == "quickshell" and any(t.endswith("resident.qml") for t in tokens):
        info["id"] = "launcher"
    elif exe == "quickshell" and not any(t in ("--path", "-p") or t.startswith("--path=") for t in tokens):
        info["id"] = "quickshell-shell"
    elif exe == "desktop-background-start":
        info["id"] = "wallpaper"
    else:
        slug = re.sub(r"[^a-z0-9]+", "-", exe.lower()).strip("-")[:40] or "command"
        info["id"] = slug
    return info


HYPR_TEXT = {
    "uwsm-finalize": ("Session environment", "Hands your desktop environment to systemd"),
    "app-daemon": ("App launcher daemon", "Starts every app you launch"),
    "notify": ("Notifications", "Shows desktop notifications"),
    "hyprpolkitagent": ("Administrator prompts", "Asks for your password when an app needs it"),
    "quickshell-shell": ("Desktop shell", "Panel, dock and menus"),
    "wallpaper": ("Wallpaper", "Animated desktop background"),
    "launcher": ("App launcher", "Opens instantly on its key press"),
    "viewer": ("Image viewer", "Opens photos instantly"),
}


def _is_viewer_path(token):
    """The image viewer's config: its shell.qml (or its folder)."""
    return token.endswith("goose-viewer/shell.qml") or token.rstrip("/").endswith("goose-viewer")


def _quickshell_proc_matches(item_id, args):
    """Does a quickshell process (argv) belong to this Hyprland row?"""
    path_flag = any(a in ("--path", "-p") or a.startswith("--path=") for a in args)
    resident = any(a.endswith("resident.qml") for a in args)
    if item_id == "notify":
        return any(a.endswith("goose-notify/notify.qml") for a in args)
    if item_id == "viewer":
        return any(_is_viewer_path(a) for a in args)
    if item_id == "launcher":
        return resident
    if item_id == "quickshell-shell":
        return not path_flag
    return True


# ---------------------------------------------------------------------------
# held overlay file (contract with deploy.py)
# ---------------------------------------------------------------------------


class HeldFile:
    """~/.local/state/goose-desktop/startup-held.json, mode 0600, atomic writes.

    {"version": 1, "held": {"<repo-relative path>": {"since": epoch, "key": ..., "reason": ...}}}
    """

    def __init__(self, path, wall=time.time):
        self.path = path
        self.wall = wall
        self.lock = threading.RLock()

    def read(self):
        """-> held dict ({} when missing or unreadable)."""
        try:
            with open(self.path, "r", encoding="utf-8") as fh:
                data = json.load(fh)
            held = data.get("held") if isinstance(data, dict) else None
            return held if isinstance(held, dict) else {}
        except (OSError, ValueError):
            return {}

    def _version_ok(self):
        try:
            with open(self.path, "r", encoding="utf-8") as fh:
                data = json.load(fh)
            return isinstance(data, dict) and data.get("version", 1) == 1
        except FileNotFoundError:
            return True
        except (OSError, ValueError):
            return True  # unreadable: replaced by a valid file

    def write(self, held):
        """Atomic replace.  Raises OSError."""
        directory = os.path.dirname(self.path)
        os.makedirs(directory, mode=0o700, exist_ok=True)
        fd, tmp = tempfile.mkstemp(prefix=".startup-held.", dir=directory)
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                json.dump({"version": 1, "held": held}, fh, indent=1, sort_keys=True)
                fh.write("\n")
                fh.flush()
                os.fsync(fh.fileno())
            os.chmod(tmp, 0o600)
            os.replace(tmp, self.path)
        except BaseException:
            try:
                os.unlink(tmp)
            except OSError:
                pass
            raise

    def update(self, add=None, remove=()):
        """Add entries ({rel: {key, reason}}) and drop others.  Returns an undo token.
        Raises OSError (also when the file has a newer version)."""
        with self.lock:
            if not self._version_ok():
                raise OSError("startup-held.json has an unknown version")
            held = self.read()
            undo = {}
            for rel in list((add or {}).keys()) + list(remove):
                undo[rel] = dict(held[rel]) if rel in held else None
            for rel in remove:
                held.pop(rel, None)
            now = int(self.wall())
            for rel, entry in (add or {}).items():
                prev = held.get(rel)
                held[rel] = {
                    "since": prev.get("since", now) if isinstance(prev, dict) else now,
                    "key": entry["key"],
                    "reason": entry.get("reason", HELD_REASON),
                }
            self.write(held)
            return undo

    def restore(self, undo, only=None):
        """Put entries back the way `update` found them (best effort).  With `only`, just
        those paths: the others stay as `update` left them."""
        with self.lock:
            try:
                held = self.read()
                for rel, prev in undo.items():
                    if only is not None and rel not in only:
                        continue
                    if prev is None:
                        held.pop(rel, None)
                    else:
                        held[rel] = prev
                self.write(held)
                return True
            except OSError:
                return False


def fingerprint(path):
    """Same as deploy.py: sha256 of the bytes, 'link:<target>' for symlinks, None when absent."""
    try:
        if os.path.islink(path):
            return "link:" + os.readlink(path)
        if not os.path.isfile(path):
            return None
        with open(path, "rb") as fh:
            return hashlib.sha256(fh.read()).hexdigest()
    except OSError:
        return None


def write_atomic(path, data, mode=0o644):
    directory = os.path.dirname(path)
    os.makedirs(directory, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".startup.", dir=directory)
    try:
        with os.fdopen(fd, "wb") as fh:
            fh.write(data)
            fh.flush()
            os.fsync(fh.fileno())
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def read_bytes(path, limit=262144):
    """The first `limit` bytes of a regular file.  A FIFO or device in a folder we list must
    not hang the page: open without blocking, then refuse anything that is not a plain file.
    Raises OSError."""
    fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_CLOEXEC)
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise OSError("not a regular file")
        with os.fdopen(fd, "rb", closefd=False) as fh:
            return fh.read(limit)
    finally:
        os.close(fd)


def read_text(path, limit=262144):
    try:
        return read_bytes(path, limit).decode("utf-8", "replace")
    except OSError:
        return None


# ---------------------------------------------------------------------------
# the backend
# ---------------------------------------------------------------------------


class Startup:
    def __init__(self, home=None, runner=None, **kw):
        self.home = home or os.path.expanduser("~")
        self.runner = runner or default_runner
        self.env = kw.get("env", dict(os.environ))
        self.cgroot = kw.get("cgroot", "/sys/fs/cgroup")
        self.proc = kw.get("proc", "/proc")
        self.wall = kw.get("wall", time.time)
        self.mono = kw.get("mono", time.monotonic)
        self.desktop = kw.get("desktop") or self.env.get("XDG_CURRENT_DESKTOP", "")
        self.path_dirs = kw.get("path_dirs")
        if self.path_dirs is None:
            self.path_dirs = [p for p in (self.env.get("PATH") or "/usr/local/bin:/usr/bin:/bin").split(":") if p]
        self.hyprland_lua = kw.get("hyprland_lua") or os.path.join(self.home, ".config/hypr/hyprland.lua")
        self.user_autostart = kw.get("user_autostart") or os.path.join(self.home, ".config/autostart")
        sysdirs = kw.get("system_autostart_dirs")
        if sysdirs is None:
            cfg_dirs = [d for d in (self.env.get("XDG_CONFIG_DIRS") or "/etc/xdg").split(":") if d]
            sysdirs = [os.path.join(d, "autostart") for d in cfg_dirs]
        self.system_autostart_dirs = sysdirs
        self.state_dir = kw.get("state_dir") or os.path.join(self.home, ".local/state/goose-desktop")
        self.manifest_path = kw.get("manifest_path") or os.path.join(self.state_dir, "manifest.json")
        self.held = HeldFile(kw.get("held_path") or os.path.join(self.state_dir, "startup-held.json"), self.wall)
        # where a unit can be turned on for every user (read only; see _global_wants)
        self.global_unit_dirs = kw.get("global_unit_dirs")
        if self.global_unit_dirs is None:
            self.global_unit_dirs = list(GLOBAL_UNIT_DIRS)
        self.grub_path = kw.get("grub_path") or "/etc/default/grub"
        self.cmdline_path = kw.get("cmdline_path") or os.path.join(self.proc, "cmdline")
        self.inventory_ttl = kw.get("inventory_ttl", INVENTORY_TTL)
        self._memo = {}
        self._gen = 0
        self.icon_fn = kw.get("icon_fn")
        self.protected_fn = kw.get("protected_fn") or (lambda: set())
        self.own_unit_fn = kw.get("own_unit_fn") or (lambda: "")
        self.action_lock = kw.get("lock") or threading.Lock()
        self.system_ttl = kw.get("system_ttl", 60.0)
        self._sys_cache = None
        self._sys_time = -1e9
        self._analyze = None
        self._analyze_time = -1e9
        self._chain = None
        self._mgr = None

    # -- factory for the sampler ---------------------------------------------

    @classmethod
    def for_sampler(cls, cfg, icons=None, protected_fn=None, own_unit_fn=None, lock=None, **kw):
        """Wire a sampler Config: its home, environment, clocks and systemctl runner."""
        return cls(
            home=cfg.home,
            runner=runner_from_systemctl(cfg.systemctl),
            env=cfg.env,
            proc=cfg.proc,
            wall=cfg.wall,
            mono=cfg.clock,
            icon_fn=(icons.resolve if icons is not None else None),
            protected_fn=protected_fn,
            own_unit_fn=own_unit_fn,
            lock=lock,
            **kw,
        )

    # -- the slow inventory is cached -------------------------------------------

    def invalidate(self):
        """Forget the cached inventory: the page was just opened, or something changed."""
        self._gen += 1
        self._mgr = None

    def _cached(self, key, fn):
        """fn() at most once per inventory_ttl, and again after `invalidate`.  The generation
        is read before fn runs, so an invalidate during a slow read leaves a stale entry."""
        entry = self._memo.get(key)
        now = self.mono()
        if entry is not None and entry[0] == self._gen and now - entry[1] < self.inventory_ttl:
            return entry[2]
        gen = self._gen
        value = fn()
        self._memo[key] = (gen, now, value)
        return value

    # -- helpers ---------------------------------------------------------------

    def _run(self, argv):
        """Run a command through the injected runner; never raises."""
        try:
            rc, out, err = self.runner(list(argv))
            return rc, out or "", err or ""
        except Exception as exc:  # noqa: BLE001
            return 127, "", str(exc)

    def _ctl(self, scope="user"):
        return ["systemctl", "--user"] if scope == "user" else ["systemctl"]

    def _json_list(self, argv):
        rc, out, _ = self._run(argv)
        if rc != 0:
            return []
        try:
            data = json.loads(out)
        except ValueError:
            return []
        return [row for row in data if isinstance(row, dict)] if isinstance(data, list) else []

    def _show(self, units, scope="user"):
        """{unit: props} through batched `systemctl show` (one block per unit)."""
        units = [u for u in dict.fromkeys(units) if u]
        out = {}
        for i in range(0, len(units), 120):
            chunk = units[i:i + 120]
            rc, text, _ = self._run(
                self._ctl(scope) + ["show", "--no-pager", "--timestamp=unix", "-p", ",".join(SHOW_PROPS)] + chunk
            )
            if rc != 0 and not text:
                continue
            blocks = parse_show(text)
            for name in chunk:
                if name in blocks:
                    out[name] = blocks[name]
        return out

    def manifest(self):
        try:
            with open(self.manifest_path, "r", encoding="utf-8") as fh:
                data = json.load(fh)
            return data if isinstance(data, dict) else {}
        except (OSError, ValueError):
            return {}

    def _icon(self, hint, fallback, app_id=""):
        icon = fallback
        if self.icon_fn is not None and hint:
            try:
                got = self.icon_fn(hint, app_id, "", fallback)
                if isinstance(got, str) and _ICON_RE.match(got):
                    icon = got
            except Exception:  # noqa: BLE001
                pass
        return icon

    def _own_and_protected(self):
        try:
            prot = set(self.protected_fn() or ())
        except Exception:  # noqa: BLE001
            prot = set()
        try:
            own = self.own_unit_fn() or ""
        except Exception:  # noqa: BLE001
            own = ""
        return prot, own

    # -- time and cost ---------------------------------------------------------

    def _started(self, props):
        ts = parse_unix(props.get("ActiveEnterTimestamp"))
        if ts is None:
            mono = prop_int(props.get("ActiveEnterTimestampMonotonic"))
            if mono:
                ts = int(self.wall() - (self.mono() - mono / 1e6))
        return ts if ts else None

    def _cost(self, props, item, with_disk):
        """cpu_s, cpu_avg_pct, mem, disk_read and the idle-cost tier for an active unit."""
        active = props.get("ActiveState") in ("active", "activating", "deactivating", "reloading")
        cpu_ns = prop_int(props.get("CPUUsageNSec"))
        mem = prop_int(props.get("MemoryCurrent"))
        if cpu_ns is not None:
            item["cpu_s"] = round(cpu_ns / 1e9, 2)
        if mem is not None and active:
            item["mem"] = mem
        started = item.get("started_ts")
        if cpu_ns is not None and started and active:
            span = max(1.0, self.wall() - started)
            item["cpu_avg_pct"] = round(cpu_ns / 1e9 / span * 100.0, 1)
        if with_disk and active:
            disk = self._disk_read(props.get("ControlGroup", ""))
            if disk is not None:
                item["disk_read"] = disk
        if self._state(props) == "running":
            cpu = item.get("cpu_avg_pct")
            mem = item.get("mem")
            if cpu is not None or mem is not None:
                if (cpu or 0) >= IDLE_HIGH_CPU or (mem or 0) >= IDLE_HIGH_MEM:
                    item["cost_tier"] = "high"
                elif (cpu or 0) >= IDLE_MED_CPU or (mem or 0) >= IDLE_MED_MEM:
                    item["cost_tier"] = "medium"
                else:
                    item["cost_tier"] = "low"

    def _cgroup_pids(self, control_group, cap=200):
        if not control_group or not control_group.startswith("/") or ".." in control_group.split("/"):
            return []
        text = read_text(os.path.join(self.cgroot, control_group.lstrip("/"), "cgroup.procs"), 65536)
        pids = []
        for tok in (text or "").split():
            if tok.isdigit():
                pids.append(int(tok))
            if len(pids) >= cap:
                break
        return pids

    def _disk_read(self, control_group):
        total = 0
        seen = False
        for pid in self._cgroup_pids(control_group):
            text = read_text(os.path.join(self.proc, str(pid), "io"), 4096)
            if not text:
                continue
            for line in text.splitlines():
                if line.startswith("read_bytes:"):
                    try:
                        total += int(line.split(":", 1)[1])
                        seen = True
                    except ValueError:
                        pass
        return total if seen else None

    def _cmdline(self, pid):
        raw = read_text(os.path.join(self.proc, str(pid), "cmdline"), 8192)
        if not raw:
            return []
        return [a for a in raw.split("\0") if a]

    # -- state mapping -----------------------------------------------------------

    @staticmethod
    def _state(props):
        active = props.get("ActiveState", "")
        sub = props.get("SubState", "")
        if active == "failed":
            return "failed"
        if active in ("active", "activating", "reloading", "deactivating"):
            if active == "active" and sub in ("exited", "dead"):
                return "exited"
            return "running"
        if active == "inactive" and props.get("Result") == "success" and prop_int(
            props.get("ActiveEnterTimestampMonotonic")
        ):
            return "exited"
        return "stopped"

    # -- Hyprland inventory ------------------------------------------------------

    def _hypr_static(self):
        """[{id, cmd, info}] for the exec lines of the deployed hyprland.lua (no live state)."""
        text = read_text(self.hyprland_lua) or ""
        cmds = parse_hyprland_exec(text)
        rows = []
        used = {}
        for cmd in cmds:
            info = hypr_identify(cmd, self.home)
            base = info["id"]
            n = used.get(base, 0) + 1
            used[base] = n
            item_id = base if n == 1 else "%s-%d" % (base, n)
            rows.append({"id": item_id, "cmd": cmd, "info": info})
        return rows

    def _scope_names(self, rows):
        """The live app-Hyprland scopes, when any row runs in one (one list-units)."""
        if not any(r["info"]["kind"] == "scope" for r in rows):
            return []
        names = [
            row.get("unit", "")
            for row in self._json_list(
                self._ctl() + ["list-units", "--all", "--no-pager", "--output=json", "app-Hyprland-*.scope"]
            )
        ]
        return [n for n in names if SCOPE_RE.match(n)]

    @staticmethod
    def _hypr_units(rows):
        return [r["info"]["unit"] for r in rows if r["info"]["kind"] == "unit"]

    def _hypr_bind(self, rows, props):
        """Attach each row's live scope (or unit) and its properties from a `show` result."""
        for row in rows:
            row.pop("scope", None)
            row.pop("props", None)
            if row["info"]["kind"] == "scope":
                row["scope"], row["props"] = self._pick_scope(row, props)
            elif row["info"]["kind"] == "unit":
                row["scope"] = row["info"]["unit"]
                row["props"] = props.get(row["info"]["unit"], {})
        return rows

    def hypr_rows(self, scope_cache=None):
        """[{id, cmd, info, scope, props}] for the exec lines of the deployed hyprland.lua, fresh."""
        rows = self._hypr_static()
        names = self._scope_names(rows)
        props = self._show(names + self._hypr_units(rows))
        return self._hypr_bind(rows, props)

    def _pick_scope(self, row, props):
        info = row["info"]
        prefix = "app-Hyprland-%s-" % unit_escape(info["exe"])
        best = ("", {})
        best_started = -1
        for name, p in props.items():
            if not name.startswith(prefix) or p.get("ActiveState") != "active":
                continue
            if info["exe"] == "quickshell":
                ok = False
                for pid in self._cgroup_pids(p.get("ControlGroup", ""), cap=40):
                    args = self._cmdline(pid)
                    if args and os.path.basename(args[0]) == "quickshell" and _quickshell_proc_matches(
                        row["id"], args[1:]
                    ):
                        ok = True
                        break
                if not ok:
                    continue
            started = prop_int(p.get("ActiveEnterTimestampMonotonic")) or 0
            if started >= best_started:
                best, best_started = (name, p), started
        return best

    @staticmethod
    def _hypr_policy_of(row):
        info = row["info"]
        return hypr_policy(info["id"] if info["id"] in HYPR_POLICY else row["id"])

    @staticmethod
    def _hypr_stoppable(row, pol, prot, own):
        """Can Stop be offered for this Hyprland row?  One rule for the control and for
        `stop_scope`: a running scope, a row GoOSe knows (an unknown exec line must never
        bind to the newest scope of the same program), not locked, and not one of the
        sampler's protected scopes (the wallpaper and the app launcher are)."""
        scope = row.get("scope") or ""
        state = Startup._state(row.get("props") or {}) if scope else "stopped"
        return bool(
            row["info"]["kind"] == "scope"
            and scope and SCOPE_RE.match(scope)
            and state == "running"
            and pol.explicit and not pol.locked
            and not v1_protected(scope, prot, own)
        )

    def _hypr_items(self, rows, with_disk=True):
        manifest = self.manifest()
        held = self.held.read()
        prot, own = self._own_and_protected()
        out = []
        for row in rows:
            item_id = row["id"]
            info = row["info"]
            pol = self._hypr_policy_of(row)
            name, desc = HYPR_TEXT.get(info["id"], (None, None))
            if name is None:
                name = clean_text(info["exe"] or item_id, 80).replace("-", " ").capitalize()
                desc = "Started by your Hyprland config"
            props = row.get("props") or {}
            scope = row.get("scope") or ""
            if info["kind"] == "oneshot":
                state = "exited"
            elif scope:
                state = self._state(props)
            else:
                state = "stopped"
            key = "hypr:" + item_id
            item = self._base_item(
                key, "hyprland", name, desc,
                HYPR_ICONS.get(info["id"], "app-window"), state,
                enabled=True, can_toggle=False,
            )
            item["lock_reason"] = pol.reason if pol.locked else "Starts from your Hyprland config"
            can_stop = self._hypr_stoppable(row, pol, prot, own)
            item["controls"] = {"start": False, "stop": can_stop, "restart": False, "repair": False}
            item["needs_confirm"] = bool(can_stop and pol.needs_confirm)
            item["confirm_text"] = pol.confirm if item["needs_confirm"] else ""
            item["takes_effect"] = "now"
            item["source_path"] = self.hyprland_lua
            item["repo_managed"] = ".config/hypr/hyprland.lua" in manifest
            item["held"] = key in {v.get("key") for v in held.values() if isinstance(v, dict)}
            item["unit"] = scope if SCOPE_RE.match(scope) or UNIT_RE.match(scope) else ""
            item["command"] = clean_text(row["cmd"], 300)
            if scope and info["kind"] != "oneshot":
                ts = self._started(props)
                if ts:
                    item["started_ts"] = ts
                    self._offset(item, props)
                self._cost(props, item, with_disk)
                restarts = prop_int(props.get("NRestarts"))
                if restarts:
                    item["restarts"] = restarts
            out.append(item)
        return out

    # -- XDG inventory -----------------------------------------------------------

    def _which(self, program):
        if not program:
            return False
        if os.path.isabs(program):
            return os.access(program, os.X_OK) and os.path.isfile(program)
        for d in self.path_dirs:
            cand = os.path.join(d, program)
            if os.path.isfile(cand) and os.access(cand, os.X_OK):
                return True
        return False

    def _desktops(self):
        return {d for d in self.desktop.split(":") if d}

    def xdg_entries(self):
        """[{file, key, user_path, path, data, hidden, user_owned, flags...}] sorted by name."""
        files = {}
        for d in self.system_autostart_dirs:
            try:
                names = sorted(os.listdir(d))
            except OSError:
                continue
            for n in names:
                if n.endswith(".desktop"):
                    files.setdefault(n, os.path.join(d, n))
        try:
            for n in sorted(os.listdir(self.user_autostart)):
                if n.endswith(".desktop"):
                    files[n] = os.path.join(self.user_autostart, n)
        except OSError:
            pass
        entries = []
        for name in sorted(files):
            path = files[name]
            text = read_text(path, 131072)
            if text is None:
                continue
            data = parse_desktop(text)
            odd = not DESKTOP_RE.match(name)
            user_owned = os.path.dirname(path) == self.user_autostart
            if user_owned and OVERRIDE_MARK in text:
                # our own Hidden=true override: judge the entry by the system file underneath
                for d in self.system_autostart_dirs:
                    base = read_text(os.path.join(d, name), 131072)
                    if base is not None:
                        data = {**parse_desktop(base), **data}
                        break
            hidden = data.get("Hidden", "").lower() == "true"
            entry = {
                "file": name,
                "key": "xdg:" + (ascii_key(name) if odd else name),
                "odd": odd,
                "path": path,
                "user_owned": user_owned,
                "text": text,
                "data": data,
                "hidden": hidden,
                "override": OVERRIDE_MARK in text,
                "skip": "",
                "broken": False,
            }
            self._xdg_flags(entry)
            entries.append(entry)
        return entries

    def _xdg_flags(self, entry):
        data = entry["data"]
        if data.get("X-systemd-skip", "").lower() == "true":
            entry["skip"] = "Handled by another part of the session"
            return
        desk = self._desktops()
        only = {x for x in data.get("OnlyShowIn", "").split(";") if x}
        notshow = {x for x in data.get("NotShowIn", "").split(";") if x}
        if (only and not (only & desk)) or (notshow & desk):
            entry["skip"] = "Not used on this desktop"
            return
        tryexec = data.get("TryExec", "")
        if tryexec and not self._which(tryexec):
            entry["skip"] = "Program not installed"
            return
        exec_line = data.get("Exec", "")
        if not exec_line and entry["hidden"]:
            return  # a bare Hidden=true override has nothing to run
        try:
            tokens = shlex.split(exec_line)
        except ValueError:
            tokens = []
        if not tokens or not self._which(tokens[0]):
            entry["broken"] = True

    @staticmethod
    def xdg_unit(filename):
        return "app-%s@autostart.service" % unit_escape(filename[:-len(".desktop")])

    def _xdg_units(self, entries):
        return [self.xdg_unit(e["file"]) for e in entries if not e["odd"]]

    def _xdg_items(self, with_disk=True, entries=None, props_all=None):
        if entries is None:
            entries = self.xdg_entries()
        if props_all is None:
            props_all = self._show(self._xdg_units(entries))
        manifest = self.manifest()
        held = self.held.read()
        held_keys = {v.get("key") for v in held.values() if isinstance(v, dict)}
        items = []
        for e in entries:
            name = e["file"]
            data = e["data"]
            pol = xdg_policy(name)
            unit = self.xdg_unit(name) if not e["odd"] else ""
            props = props_all.get(unit, {}) if unit else {}
            loaded = props.get("LoadState") == "loaded"
            # A unit that is still running although its file is hidden or gone (a turned-off
            # entry keeps running until the next login) says more than the file does.
            live = props.get("ActiveState") in ("active", "activating", "reloading", "deactivating")
            title = clean_text(data.get("Name") or name[:-8], 80) or name[:-8]
            desc = clean_text(data.get("Comment", ""), 200)
            # a generated unit that ran says more than the file alone
            if e["skip"]:
                state = "skipped"
            elif live:
                state = self._state(props)
            elif e["broken"]:
                state = "broken"
            elif e["hidden"]:
                state = "stopped"
            elif loaded:
                state = self._state(props)
                if props.get("Result") == "exec-condition":
                    state = "skipped"
                    e["skip"] = "Not used on this desktop"
            else:
                state = "stopped"
            enabled = not e["hidden"]
            rel = ".config/autostart/" + name
            hint = data.get("Icon", "")
            icon = self._icon(hint, _icon_from(XDG_ICONS, name, "app-window"), name[:-8])
            item = self._base_item(e["key"], "xdg", title, desc, icon, state, enabled=enabled, can_toggle=True)
            if e["odd"]:
                item.update(can_toggle=False, lock_reason="Unusual file name")
            elif e["skip"]:
                item.update(can_toggle=False, lock_reason=e["skip"], skip_reason=e["skip"])
            elif pol.locked:
                item.update(can_toggle=False, lock_reason=pol.reason)
            if e["broken"]:
                item["skip_reason"] = "Program missing"
                item["can_toggle"] = bool(item["can_toggle"]) and enabled
            repair = bool(
                e["broken"] and not e["odd"] and self._repair_target(e) is not None
            )
            item["controls"] = {"start": False, "stop": state == "running" and not pol.locked,
                                "restart": False, "repair": repair}
            item["needs_confirm"] = bool(
                (item["can_toggle"] or item["controls"]["stop"]) and pol.needs_confirm)
            item["confirm_text"] = pol.confirm if item["needs_confirm"] else ""
            item["takes_effect"] = "next_login"
            item["source_path"] = e["path"]
            item["repo_managed"] = rel in manifest and e["user_owned"]
            item["held"] = e["key"] in held_keys
            item["unit"] = unit
            if (loaded or live) and state != "skipped":
                ts = self._started(props)
                if ts:
                    item["started_ts"] = ts
                    self._offset(item, props)
                self._cost(props, item, with_disk)
                restarts = prop_int(props.get("NRestarts"))
                if restarts:
                    item["restarts"] = restarts
                if props.get("Result") and props.get("Result") != "success":
                    item["result"] = clean_text(props["Result"], 40)
            items.append(item)
        return items

    # -- systemd user units ------------------------------------------------------

    def _enabled_units(self, scope="user"):
        rows = self._json_list(
            self._ctl(scope)
            + ["list-unit-files", "--no-pager", "--output=json", "--type=service,socket,timer",
               "--state=enabled,enabled-runtime"]
        )
        return [r.get("unit_file", "") for r in rows if UNIT_RE.match(r.get("unit_file", "") or "")]

    def _held_units(self):
        out = []
        for entry in self.held.read().values():
            key = entry.get("key", "") if isinstance(entry, dict) else ""
            if key.startswith("unit:") and UNIT_RE.match(key[5:]):
                out.append(key[5:])
        return out

    def _timers(self):
        """{timer: {next, last}} in epoch seconds from list-timers."""
        out = {}
        for row in self._json_list(self._ctl() + ["list-timers", "--all", "--no-pager", "--output=json"]):
            name = row.get("unit", "")
            nxt = row.get("next")
            last = row.get("last")
            out[name] = {
                "next": int(nxt / 1e6) if isinstance(nxt, (int, float)) and nxt > 0 else None,
                "last": int(last / 1e6) if isinstance(last, (int, float)) and last > 0 else None,
                "activates": row.get("activates", ""),
            }
        return out

    def _wants_links(self, unit):
        """Repo-relative paths of the live `<target>.wants/<unit>` links."""
        base = os.path.join(self.home, ".config/systemd/user")
        out = []
        try:
            for d in sorted(os.listdir(base)):
                if d.endswith(".wants") or d.endswith(".requires"):
                    if os.path.lexists(os.path.join(base, d, unit)):
                        out.append(".config/systemd/user/%s/%s" % (d, unit))
        except OSError:
            pass
        return out

    def _own_link(self, unit):
        """Does the user's own config hold a link that turns `unit` on: a `<target>.wants/<unit>`
        entry, or an alias link that points at it?"""
        if self._wants_links(unit):
            return True
        base = os.path.join(self.home, ".config/systemd/user")
        try:
            for n in os.listdir(base):
                path = os.path.join(base, n)
                if os.path.islink(path) and os.path.basename(os.readlink(path)) == unit:
                    return True
        except OSError:
            pass
        return False

    def _global_wants(self, unit):
        """Is `unit` turned on for every user, by a link under /etc or /usr/lib?  `systemctl
        --user disable` removes only the user's own links, so it cannot undo that."""
        for base in self.global_unit_dirs:
            try:
                for d in os.listdir(base):
                    if (d.endswith(".wants") or d.endswith(".requires")) and os.path.lexists(
                            os.path.join(base, d, unit)):
                        return True
            except OSError:
                continue
        return False

    def _unit_item(self, name, props, timers, chain, manifest, held_keys, with_disk=True, prot=(), own="",
                   enabled_units=()):
        pol = unit_policy(name)
        is_timer = name.endswith(".timer")
        source = "timer" if is_timer else "systemd"
        ufs = props.get("UnitFileState", "")
        installable = ufs in INSTALLABLE
        enabled = ufs in ("enabled", "enabled-runtime")
        loaded = props.get("LoadState") == "loaded"
        state = self._state(props)
        key = "unit:" + name
        desc = unit_description(name, props.get("Description", ""))
        icon = "timer" if is_timer else _icon_from(UNIT_ICONS, name, UNIT_FALLBACK_ICON)
        title, sub = self._unit_title(name, desc)
        # A locked unit has no switch at all, turned on or off: enabling one is as wrong as
        # disabling it (a D-Bus-activated daemon switched on cannot be undone from here).
        item = self._base_item(key, source, title, sub, icon, state,
                               enabled=enabled, can_toggle=installable and not pol.locked)
        if pol.locked:
            item["lock_reason"] = pol.reason
        elif not installable and ufs:
            item["lock_reason"] = "Started by something else"
        rels = self._wants_links(name)
        if enabled and item["can_toggle"] and not rels and not self._own_link(name) and self._global_wants(name):
            item.update(can_toggle=False, lock_reason="Turned on for every user by the system")
        # Off, but started by an enabled socket, path or timer when something asks for it
        if not enabled and loaded:
            via = [t for t in props.get("TriggeredBy", "").split() if t in enabled_units]
            if via:
                item["starts"] = "on_demand"
                if not item["can_toggle"]:
                    item["lock_reason"] = "Starts when needed, through %s" % clean_text(via[0], 100)
        safe = name.endswith(".service") and not pol.locked and not v1_protected(name, prot, own)
        item["controls"] = {
            # not for a unit that is already up ("exited" is active), nor for a locked one
            "start": state not in ("running", "exited") and name.endswith(".service") and not pol.locked,
            "stop": state == "running" and safe,
            "restart": state == "running" and safe and loaded,
            "repair": False,
        }
        item["needs_confirm"] = bool(
            pol.needs_confirm
            and ((item["can_toggle"] and enabled) or item["controls"]["stop"] or item["controls"]["restart"])
        )
        item["confirm_text"] = pol.confirm if item["needs_confirm"] else ""
        if item["needs_confirm"] and not pol.explicit:
            item["confirm_generic"] = True
        if name in RESTART_NOTES and item["controls"]["restart"]:
            item["restart_text"] = RESTART_NOTES[name]
        item["takes_effect"] = "next_login"
        item["source_path"] = clean_text(props.get("FragmentPath") or props.get("SourcePath") or "", 300)
        home_rel = item["source_path"][len(self.home) + 1:] if item["source_path"].startswith(self.home + "/") else ""
        item["repo_managed"] = bool(home_rel in manifest or any(rel in manifest for rel in rels))
        item["held"] = key in held_keys
        item["unit"] = name
        item["on_login_path"] = name in chain
        ts = self._started(props)
        if ts and state in ("running", "exited"):
            item["started_ts"] = ts
            self._offset(item, props)
        self._cost(props, item, with_disk)
        restarts = prop_int(props.get("NRestarts"))
        if restarts:
            item["restarts"] = restarts
        result = props.get("Result", "")
        if result and result != "success":
            item["result"] = clean_text(result, 40)
        if is_timer:
            t = timers.get(name, {})
            if t.get("next"):
                item["next_ts"] = t["next"]
            if t.get("last"):
                item["last_ts"] = t["last"]
        return item

    @staticmethod
    def _unit_title(name, desc):
        """(title, subtitle).  A known daemon gets its friendly name and keeps its Description
        underneath.  Any other unit's Description is the title and its technical name the
        subtitle, without ".service" (a .socket or .timer keeps its type, which says something).
        Without a Description the name is the title."""
        stem = name.rsplit(".", 1)[0].replace("\\x2d", "-")
        short = stem if name.endswith(".service") else name
        for glob, friendly in UNIT_TITLES:
            if fnmatch.fnmatchcase(name, glob):
                return friendly, clean_text(desc, 200) if desc else clean_text(short, 100)
        if desc:
            return clean_text(desc, 100), clean_text(short, 100)
        return clean_text(stem, 100), ""

    def _offset(self, item, props):
        mono = prop_int(props.get("ActiveEnterTimestampMonotonic"))
        base = self._manager_base()
        if mono and base and mono >= base:
            item["start_offset_ms"] = int((mono - base) / 1000)

    def _manager_base(self):
        """The user manager's UserspaceTimestampMonotonic (µs), cached with the inventory."""
        return prop_int(self._manager().get("UserspaceTimestampMonotonic"))

    def _manager(self):
        return self._cached("mgr", self._manager_props)

    def _manager_props(self):
        rc, out, _ = self._run(
            self._ctl() + ["show", "--no-pager", "--timestamp=unix", "-p",
                           "UserspaceTimestamp,UserspaceTimestampMonotonic,FinishTimestamp"]
        )
        props = {}
        for line in out.splitlines():
            k, sep, v = line.partition("=")
            if sep:
                props[k] = v
        return props

    def _base_item(self, key, source, name, desc, icon, state, enabled, can_toggle):
        name = clean_text(name, 100)
        desc = clean_text(desc, 200)
        if name and desc.lower().startswith(name.lower()):
            desc = ""  # a subtitle that only repeats the title
        return {
            "key": key, "source": source, "name": name, "description": desc,
            "icon": icon, "state": state, "skip_reason": "", "enabled": bool(enabled),
            "can_toggle": bool(can_toggle), "lock_reason": "", "needs_confirm": False, "confirm_text": "",
            "controls": {"start": False, "stop": False, "restart": False, "repair": False},
            "takes_effect": "next_login", "source_path": "", "repo_managed": False, "held": False,
            "on_login_path": False, "unit": "",
        }

    def _critical_chain(self):
        def build():
            rc, out, _ = self._run(["systemd-analyze", "--user", "--no-pager", "critical-chain",
                                    "graphical-session.target"])
            return parse_chain(out) if rc == 0 else set()
        return self._cached("chain", build)

    def _boot_notes(self):
        """What the machine says about its own boot, read-only: GRUB_TIMEOUT from
        /etc/default/grub and whether the kernel command line unlocks a disk (rd.luks*)."""
        def build():
            notes = {}
            text = read_text(self.grub_path, 65536) or ""
            style = ""
            for raw in text.splitlines():
                line = raw.strip()
                if line.startswith("GRUB_TIMEOUT_STYLE="):
                    style = line.partition("=")[2].strip().strip("\"'").lower()
                elif line.startswith("GRUB_TIMEOUT="):
                    value = line.partition("=")[2].strip().strip("\"'")
                    try:
                        seconds = float(value)
                    except ValueError:
                        continue
                    if seconds >= 0 and style != "hidden":
                        notes["grub_timeout"] = seconds
            cmdline = read_text(self.cmdline_path, 8192) or ""
            if any(tok.startswith("rd.luks") for tok in cmdline.split()):
                notes["disk_unlock"] = True
            return notes
        return self._cached("bootnotes", build)

    def _boot(self, props):
        now = self.wall()
        if self._analyze is None or (not self._analyze and now - self._analyze_time > 60):
            rc, out, _ = self._run(["systemd-analyze", "--no-pager"])
            self._analyze = parse_analyze(out) if rc == 0 else {}
            self._analyze_time = now
        boot = dict(self._analyze)
        ts = parse_unix(self._manager().get("UserspaceTimestamp"))
        if ts:
            boot["session_start"] = ts
        for key, unit in (("graphical_at", "graphical-session.target"),
                          ("autostart_at", "xdg-desktop-autostart.target")):
            at = parse_unix(props.get(unit, {}).get("ActiveEnterTimestamp"))
            if at:
                boot[key] = at
        # systemd's total counts the boot menu and a disk password prompt: say so
        notes = self._boot_notes()
        menu = notes.get("grub_timeout", 0) > 0 or boot.get("loader", 0) > 1.0
        unlock = bool(notes.get("disk_unlock"))
        if "grub_timeout" in notes:
            boot["grub_timeout"] = notes["grub_timeout"]
        if unlock:
            boot["disk_unlock"] = True
        includes = (["boot_menu"] if menu else []) + (["disk_unlock"] if unlock else [])
        if includes:
            boot["includes"] = includes
            boot["includes_text"] = " and ".join(
                {"boot_menu": "the boot menu", "disk_unlock": "your disk password"}[i] for i in includes)
        labels = (("firmware", "Firmware"), ("loader", "Boot menu"), ("kernel", "Kernel"),
                  ("initrd", "Disk unlock and early boot" if unlock else "Early boot"),
                  ("userspace", "System startup"))
        boot["phases"] = [{"key": k, "label": label, "seconds": boot[k]} for k, label in labels if k in boot]
        return boot

    def _startup_units(self):
        """The enabled (and held, turned-off) unit names the Startup page lists."""
        enabled = self._enabled_cached()
        return [n for n in dict.fromkeys(enabled + self._held_units())
                if "@." not in n and not n.startswith("app-")]

    def startup_message(self, seq=0):
        """{t:"startup", seq, boot, items}: all four sources.  A source that fails leaves only
        its own rows out (its name is then in `failed_sources`).

        Every tick runs one `list-units` for the app scopes and one batched `show`.  The slow
        inventory (unit files, timers, hyprland.lua, XDG, the critical chain) is read again only
        every inventory_ttl seconds or after `invalidate()`."""
        failed = []

        def guard(source, fn, default):
            try:
                return fn()
            except Exception:  # noqa: BLE001  one broken source must not empty the page
                failed.append(source)
                return default

        manifest = self.manifest()
        held_keys = {v.get("key") for v in self.held.read().values() if isinstance(v, dict)}
        rows = guard("hyprland", lambda: [dict(r) for r in self._cached("hypr", self._hypr_static)], [])
        entries = guard("xdg", lambda: [dict(e) for e in self._cached("xdg", self.xdg_entries)], [])
        names = guard("units", self._startup_units, [])
        enabled_all = guard("units", self._enabled_cached, [])
        timers = guard("units", lambda: self._cached("timers", self._timers), {})
        scope_names = guard("hyprland", lambda: self._scope_names(rows), [])
        known_jobs = list((self._peek("triggers") or {}).values())
        wanted = (names + ["graphical-session.target", "xdg-desktop-autostart.target"] + scope_names
                  + self._hypr_units(rows) + self._xdg_units(entries) + known_jobs)
        shown = self._show(wanted)
        # a timer is judged by the job it triggers
        triggers = self._cached("triggers", lambda: {
            n: shown[n]["Triggers"].split()[0] for n in names
            if n.endswith(".timer") and n in shown and shown[n].get("Triggers", "").strip()})
        extra = self._show([t for t in triggers.values() if t not in shown])
        chain = guard("units", self._critical_chain, set())
        starters = guard("units", lambda: self._starters(shown, enabled_all), set(enabled_all))
        prot, own = self._own_and_protected()

        def hypr():
            return self._hypr_items(self._hypr_bind(rows, shown))

        def xdg():
            return self._xdg_items(entries=entries, props_all=shown)

        def units_items():
            units = []
            for name in names:
                props = shown.get(name)
                if not props:
                    continue
                item = self._unit_item(name, props, timers, chain, manifest, held_keys, prot=prot, own=own,
                                       enabled_units=starters)
                if name.endswith(".timer"):
                    job = (extra.get(triggers.get(name, "")) or shown.get(triggers.get(name, "")) or {})
                    if job.get("ActiveState") == "failed":
                        item["state"] = "failed"
                        item["result"] = clean_text(job.get("Result", "failed"), 40)
                units.append(item)
            order = {"systemd": 0, "timer": 1}
            units.sort(key=lambda i: (order.get(i["source"], 2), i["name"].lower()))
            return units

        out = {"t": "startup", "seq": int(seq), "boot": guard("boot", lambda: self._boot(shown), {}),
               "items": guard("hyprland", hypr, []) + guard("xdg", xdg, []) + guard("units", units_items, [])}
        if failed:
            out["failed_sources"] = sorted(set(failed))
        return out

    def _peek(self, key):
        entry = self._memo.get(key)
        if entry is not None and entry[0] == self._gen and self.mono() - entry[1] < self.inventory_ttl:
            return entry[2]
        return None

    def _enabled_cached(self):
        return self._cached("enabled", self._enabled_units)

    def _starters(self, props_all, enabled_all):
        """The units that start something on their own: every enabled unit, and a socket, path or
        timer that is always on without being enabled (dbus.socket is `static`, wanted by
        sockets.target).  Their state is read once per inventory TTL."""
        enabled = set(enabled_all)
        wanted = sorted({t for p in props_all.values() for t in p.get("TriggeredBy", "").split()} - enabled)
        if not wanted:
            return enabled
        known = self._cached("starters", dict)
        missing = [t for t in wanted if t not in known]
        if missing:
            shown = self._show(missing)
            for name in missing:
                known[name] = (shown.get(name) or {}).get("UnitFileState", "")
        return enabled | {t for t in wanted
                          if known.get(t) in ("enabled", "enabled-runtime")
                          or (known.get(t) == "static" and t.endswith((".socket", ".path", ".timer")))}

    # -- services ----------------------------------------------------------------

    def services_message(self, scope="user", force=False):
        """{t:"services", scope, units:[...]}.  The system scope is cached for system_ttl seconds."""
        if scope == "system":
            now = self.wall()
            if not force and self._sys_cache is not None and now - self._sys_time < self.system_ttl:
                return self._sys_cache
            msg = {"t": "services", "scope": "system", "units": self._services("system")}
            self._sys_cache, self._sys_time = msg, now
            return msg
        if force:
            self.invalidate()
        return {"t": "services", "scope": "user", "units": self._services("user")}

    def _services(self, scope):
        listing = self._json_list(
            self._ctl(scope) + ["list-units", "--type=service", "--all", "--no-pager", "--output=json"]
        )
        # a unit whose file is gone but whose process still runs (not-found, active) stays in the list
        names = [r.get("unit", "") for r in listing if r.get("load") == "loaded" or r.get("active") == "active"]
        enabled_all = self._enabled_cached() if scope == "user" else self._enabled_units(scope)
        names += enabled_all
        if scope == "user":
            names += self._held_units()
        names = [n for n in dict.fromkeys(names) if UNIT_RE.match(n or "") and "@." not in n and n.endswith(".service")]
        props_all = self._show(names, scope)
        manifest = self.manifest() if scope == "user" else {}
        held_keys = {v.get("key") for v in self.held.read().values() if isinstance(v, dict)} if scope == "user" else set()
        chain = self._critical_chain() if scope == "user" else set()
        prot, own = self._own_and_protected() if scope == "user" else (set(), "")
        starters = self._starters(props_all, enabled_all) if scope == "user" else set()
        out = []
        for name in names:
            props = props_all.get(name)
            if not props:
                continue
            if props.get("LoadState") not in ("loaded", "masked") and props.get("ActiveState") != "active":
                continue
            if scope == "system":
                item = self._system_unit(name, props)
            else:
                item = self._unit_item(name, props, {}, chain, manifest, held_keys, with_disk=False,
                                       prot=prot, own=own, enabled_units=starters)
                ctl = item["controls"]
                item["can_start"] = ctl["start"]
                item["can_stop"] = ctl["stop"]
                item["can_restart"] = ctl["restart"]
                item["can_enable"] = bool(item["can_toggle"])
            item["sub_state"] = clean_text(props.get("SubState", ""), 30)
            pid = prop_int(props.get("MainPID"))
            if pid:
                item["pid"] = pid
            status = props.get("ExecMainStatus", "")
            if status.isdigit() and props.get("ActiveState") in ("failed", "inactive"):
                item["main_status"] = int(status)
            out.append(item)
        out.sort(key=lambda i: i["name"].lower())
        return out

    def _system_unit(self, name, props):
        pol = system_policy(name)
        ufs = props.get("UnitFileState", "")
        state = self._state(props)
        desc = unit_description(name, props.get("Description", ""))
        title, sub = self._unit_title(name, desc)
        item = self._base_item("system:" + name, "systemd", title, sub,
                               _icon_from(UNIT_ICONS, name, UNIT_FALLBACK_ICON), state,
                               enabled=ufs in ("enabled", "enabled-runtime"), can_toggle=False)
        item["lock_reason"] = "Needs administrator"
        item["needs_admin"] = True
        item["needs_confirm"] = False
        item["confirm_text"] = pol.confirm
        item["unit"] = name
        item["source_path"] = clean_text(props.get("FragmentPath", ""), 300)
        item.update(can_start=False, can_stop=False, can_restart=False, can_enable=False)
        ts = self._started(props)
        if ts and state in ("running", "exited"):
            item["started_ts"] = ts
        self._cost(props, item, False)
        restarts = prop_int(props.get("NRestarts"))
        if restarts:
            item["restarts"] = restarts
        result = props.get("Result", "")
        if result and result != "success":
            item["result"] = clean_text(result, 40)
        return item

    # -- operations ----------------------------------------------------------------

    @staticmethod
    def _result(rid, ok, error="", detail=""):
        msg = {"t": "result", "id": rid, "ok": bool(ok), "alive": []}
        if not ok:
            msg["error"] = error or "failed"
            if detail:
                msg["detail"] = clean_text(detail, 200)
        return msg

    def _unit_state(self, unit):
        props = self._show([unit]).get(unit)
        return props or {}

    def _reconcile_held(self, key):
        """Drop held entries of `key` whose live file matches what deploy recorded."""
        manifest = self.manifest()
        drop = []
        for rel, entry in self.held.read().items():
            if not isinstance(entry, dict) or entry.get("key") != key:
                continue
            recorded = manifest.get(rel)
            live = fingerprint(os.path.join(self.home, rel))
            if recorded is None or recorded == live:
                drop.append(rel)
        if drop:
            try:
                self.held.update(remove=drop)
            except OSError:
                pass

    def unit_action(self, rid, unit, action, now=False, scope="user"):
        """start | stop | restart | enable | disable of a user unit.  -> {t:"result", ...}"""
        try:
            return self._unit_action(rid, unit, action, now, scope)
        finally:
            self.invalidate()  # the next listing shows what happened

    def _unit_action(self, rid, unit, action, now=False, scope="user"):
        unit = str(unit or "")
        action = str(action or "")
        if scope not in ("user", "system"):
            return self._result(rid, False, "bad_target")
        if action not in UNIT_ACTIONS or not UNIT_RE.match(unit):
            return self._result(rid, False, "bad_target")
        if scope == "system":
            return self._result(rid, False, "needs_admin")
        toggle = action in ("enable", "disable")
        if not unit.endswith(TOGGLE_TYPES if toggle else ACTION_TYPES):
            return self._result(rid, False, "bad_target")
        prot, own = self._own_and_protected()
        pol = unit_policy(unit)
        if action in ("stop", "restart", "disable"):
            if v1_protected(unit, prot, own):
                return self._result(rid, False, "protected")
            if pol.locked:
                return self._result(rid, False, "locked")
        elif action == "enable" and pol.locked:
            return self._result(rid, False, "locked")  # turning one on cannot be undone from here
        props = self._unit_state(unit)
        loaded = bool(props) and props.get("LoadState") == "loaded"
        # a unit whose file is gone but still runs can be stopped
        still_up = bool(props) and action == "stop" and props.get("ActiveState") == "active"
        if not loaded and not still_up:
            return self._result(rid, False, "gone")
        if toggle:
            if props.get("UnitFileState", "") not in INSTALLABLE:
                return self._result(rid, False, "static")
            return self._toggle_unit(rid, unit, action == "enable", bool(now))
        with self.action_lock:
            rc, _out, err = self._run(self._ctl() + [action, unit])
        if rc != 0:
            return self._result(rid, False, "failed", err)
        return self._result(rid, True)

    def _toggle_unit(self, rid, unit, enabled, now):
        key = "unit:" + unit
        undo = None
        rels = []
        if not enabled:
            rels = self._wants_links(unit)
            if rels:
                try:
                    undo = self.held.update(add={rel: {"key": key, "reason": HELD_REASON} for rel in rels})
                except OSError as exc:
                    return self._result(rid, False, "held_failed", str(exc))
        argv = self._ctl() + ["enable" if enabled else "disable"] + (["--now"] if now else []) + [unit]
        with self.action_lock:
            rc, _out, err = self._run(argv)
        if rc != 0:
            # `systemctl disable` removes the links before it reloads, so a timeout or a reload
            # error can leave the unit disabled: trust the files and the unit as they are now
            seen = self._unit_state(unit).get("UnitFileState", "")
            if undo is not None:
                still_there = {rel for rel in rels if os.path.lexists(os.path.join(self.home, rel))}
                self.held.restore(undo, only=still_there)
            if (seen in ("enabled", "enabled-runtime")) == enabled and seen in INSTALLABLE:
                return self._result(rid, True)  # it did change after all
            return self._result(rid, False, "failed", err)
        if enabled:
            self._reconcile_held(key)
        else:
            # a unit that is turned on for every user (a link under /etc or /usr/lib) stays on
            seen = self._unit_state(unit).get("UnitFileState", "")
            if seen in ("enabled", "enabled-runtime"):
                if undo is not None:
                    still_there = {rel for rel in rels if os.path.lexists(os.path.join(self.home, rel))}
                    self.held.restore(undo, only=still_there)
                return self._result(rid, False, "global")
        return self._result(rid, True)

    # -- autostart -------------------------------------------------------------------

    def _resolve_xdg(self, key):
        """The inventory entry for an `xdg:<file>` key, or None.  Never builds a path from the key."""
        name = key[4:]
        if not DESKTOP_RE.match(name):
            return None
        for e in self.xdg_entries():
            if e["file"] == name and not e["odd"]:
                return e
        return None

    def autostart_set(self, rid, key, enabled, now=False):
        try:
            return self._autostart_set(rid, key, enabled, now)
        finally:
            self.invalidate()

    def _autostart_set(self, rid, key, enabled, now=False):
        key = str(key or "")
        enabled = bool(enabled)
        kind, _, name = key.partition(":")
        if kind == "unit":
            if not UNIT_RE.match(name):
                return self._result(rid, False, "bad_target")
            return self.unit_action(rid, name, "enable" if enabled else "disable", now=now)
        if kind == "hypr":
            if not HYPR_ID_RE.match(name):
                return self._result(rid, False, "bad_target")
            return self._result(rid, False, "locked")  # Hyprland lines are read-only in v2
        if kind != "xdg":
            return self._result(rid, False, "bad_target")
        entry = self._resolve_xdg(key)
        if entry is None:
            return self._result(rid, False, "bad_target") if not DESKTOP_RE.match(name) else self._result(rid, False, "gone")
        pol = xdg_policy(entry["file"])
        if pol.locked:
            return self._result(rid, False, "locked")
        if entry["skip"]:
            return self._result(rid, False, "static")
        if enabled and entry["broken"]:
            return self._result(rid, False, "broken")
        if enabled == (not entry["hidden"]):
            return self._result(rid, True)  # already so
        return self._write_xdg(rid, entry, hide=not enabled, now=now)

    def _write_xdg(self, rid, entry, hide, now=False):
        name = entry["file"]
        target = os.path.join(self.user_autostart, name)
        if os.path.dirname(target) != self.user_autostart:
            return self._result(rid, False, "bad_target")
        rel = ".config/autostart/" + name
        key = entry["key"]
        original = None
        if entry["user_owned"]:
            try:
                original = read_bytes(target, XDG_FILE_LIMIT + 1)
            except OSError:
                return self._result(rid, False, "failed", "cannot read the entry")
            if len(original) > XDG_FILE_LIMIT:
                return self._result(rid, False, "failed", "the entry is too large")
        delete = False
        if hide:
            if entry["user_owned"]:
                new = set_hidden(original.decode("utf-8", "replace"), True)
                if new is None:
                    return self._result(rid, False, "failed", "not a desktop entry")
            else:
                title = clean_text(entry["data"].get("Name", ""), 80) or name[:-8]
                new = "[Desktop Entry]\nType=Application\nName=%s\nHidden=true\n%s\n" % (title, OVERRIDE_MARK)
        else:
            if not entry["user_owned"]:
                return self._result(rid, False, "static")
            text = original.decode("utf-8", "replace")
            if OVERRIDE_MARK in text:
                delete, new = True, ""
            else:
                new = set_hidden(text, False)
                if new is None:
                    return self._result(rid, False, "failed", "not a desktop entry")
        undo = None
        manifest = self.manifest()
        if hide and entry["user_owned"] and rel in manifest:
            try:
                undo = self.held.update(add={rel: {"key": key, "reason": HELD_REASON}})
            except OSError as exc:
                return self._result(rid, False, "held_failed", str(exc))
        try:
            if delete:
                os.unlink(target)
            else:
                write_atomic(target, new.encode("utf-8"))
        except OSError as exc:
            if undo is not None:
                self.held.restore(undo)
            return self._result(rid, False, "failed", str(exc))
        with self.action_lock:
            rc, _out, err = self._run(self._ctl() + ["daemon-reload"])
        if rc != 0:
            self._revert_file(target, original)
            if undo is not None:
                self.held.restore(undo)
            return self._result(rid, False, "failed", err)
        if hide and now:
            unit = self.xdg_unit(name)
            with self.action_lock:
                self._run(self._ctl() + ["stop", unit])
        if not hide:
            self._reconcile_held(key)
        return self._result(rid, True)

    @staticmethod
    def _revert_file(path, original):
        try:
            if original is None:
                os.unlink(path)
            else:
                write_atomic(path, original)
        except OSError:
            pass

    # known GoOSe wrappers for entries whose program is gone
    REPAIRS = {"bitwarden.desktop": (".local/bin/desktop-bitwarden", "--autostart")}

    def _repair_target(self, entry):
        """The replacement Exec= for a broken user-owned entry, or None."""
        spec = self.REPAIRS.get(entry["file"])
        if spec is None or not entry["user_owned"]:
            return None
        wrapper = os.path.join(self.home, spec[0])
        if not (os.path.isfile(wrapper) and os.access(wrapper, os.X_OK)):
            return None
        return (wrapper + " " + spec[1]).strip()

    def autostart_repair(self, rid, key):
        try:
            return self._autostart_repair(rid, key)
        finally:
            self.invalidate()

    def _autostart_repair(self, rid, key):
        key = str(key or "")
        if not key.startswith("xdg:") or not DESKTOP_RE.match(key[4:]):
            return self._result(rid, False, "bad_target")
        entry = self._resolve_xdg(key)
        if entry is None:
            return self._result(rid, False, "gone")
        new_exec = self._repair_target(entry) if entry["broken"] else None
        if new_exec is None:
            return self._result(rid, False, "no_repair")
        target = os.path.join(self.user_autostart, entry["file"])
        original = entry["text"].encode("utf-8")
        new = set_exec(entry["text"], new_exec)
        if new is None:
            return self._result(rid, False, "no_repair")
        rel = ".config/autostart/" + entry["file"]
        undo = None
        if rel in self.manifest():
            try:
                undo = self.held.update(add={rel: {"key": entry["key"], "reason": HELD_REASON_REPAIR}})
            except OSError as exc:
                return self._result(rid, False, "held_failed", str(exc))
        try:
            write_atomic(target, new.encode("utf-8"))
        except OSError as exc:
            if undo is not None:
                self.held.restore(undo)
            return self._result(rid, False, "failed", str(exc))
        with self.action_lock:
            rc, _out, err = self._run(self._ctl() + ["daemon-reload"])
        if rc != 0:
            self._revert_file(target, original)
            if undo is not None:
                self.held.restore(undo)
            return self._result(rid, False, "failed", err)
        self._reconcile_held(entry["key"])
        return self._result(rid, True)

    def stop_scope(self, rid, key):
        """Stop a running optional Hyprland item for this session."""
        try:
            return self._stop_scope(rid, key)
        finally:
            self.invalidate()

    def _stop_scope(self, rid, key):
        key = str(key or "")
        if not key.startswith("hypr:") or not HYPR_ID_RE.match(key[5:]):
            return self._result(rid, False, "bad_target")
        item_id = key[5:]
        rows = [r for r in self.hypr_rows() if r["id"] == item_id]
        if not rows:
            return self._result(rid, False, "gone")
        row = rows[0]
        pol = self._hypr_policy_of(row)
        scope = row.get("scope") or ""
        if row["info"]["kind"] != "scope":
            return self._result(rid, False, "locked")
        prot, own = self._own_and_protected()
        if pol.locked or not pol.explicit:
            return self._result(rid, False, "locked")
        if scope and v1_protected(scope, prot, own):
            return self._result(rid, False, "protected")
        if not scope or not SCOPE_RE.match(scope) or not self._hypr_stoppable(row, pol, prot, own):
            return self._result(rid, False, "gone")
        with self.action_lock:
            rc, _out, err = self._run(self._ctl() + ["stop", scope])
        if rc != 0:
            return self._result(rid, False, "failed", err)
        return self._result(rid, True)

    def journal(self, rid, unit, scope="user"):
        """{t:"journal", id, ok, lines} for a user unit: the last 200 lines, sanitised."""
        unit = str(unit or "")
        reply = {"t": "journal", "id": rid, "ok": False, "lines": []}
        if scope == "system":
            reply["error"] = "needs_admin"
            return reply
        if not UNIT_RE.match(unit):
            reply["error"] = "bad_target"
            return reply
        rc, out, _err = self._run(
            ["journalctl", "--user", "--no-hostname", "-u", unit, "-n", "200", "--no-pager", "-o", "short-iso"]
        )
        if rc != 0:
            reply["error"] = "failed"
            return reply
        lines = []
        for raw in out.splitlines()[-200:]:
            line = clean_text(raw, 500)
            if line:
                lines.append(line)
        reply.update(ok=True, lines=lines[-200:], unit=clean_text(unit, 100))
        return reply


# ---------------------------------------------------------------------------
# command line: a read-only snapshot for debugging and fixtures
# ---------------------------------------------------------------------------


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    what = argv[0] if argv else "startup"
    st = Startup()
    if what == "startup":
        msg = st.startup_message()
    elif what == "services":
        msg = st.services_message(argv[1] if len(argv) > 1 else "user")
    else:
        sys.stderr.write("usage: startup.py [startup | services [user|system]]\n")
        return 2
    json.dump(msg, sys.stdout, indent=1, ensure_ascii=False)
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
