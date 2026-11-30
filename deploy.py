#!/usr/bin/python3 -I
"""Deploy the goose-desktop repo into $HOME without clobbering live edits.

home/ in this repo mirrors $HOME. A manifest records the hash of every file as
last deployed or adopted, so three states are distinguishable per path:

  in-sync   live == repo
  pending   repo changed, live still matches the manifest -> safe to deploy
  drift     live changed since the manifest (edited outside git) -> never
            overwritten; `adopt` copies it into the repo for review/commit
  held      the Task Manager's Startup page changed it on purpose (a unit or login entry
            turned off) and listed it in ~/.local/state/goose-desktop/startup-held.json:
            repo and live differ, but deploy leaves it as it is (status says so, exit
            status unaffected). `adopt` makes the change permanent (for a link or entry that is gone live,
            it removes it from the repo too); the entry may stay.

Commands:
  status             list pending, drift and untracked-in-manifest paths
  diff  [PATH...]    unified diff repo -> live for pending/drift paths
  deploy [--apply] [--no-restart] [--only PATH...]
                     dry run by default; --apply writes pending paths only. --only limits that to
                     the named paths (relative to $HOME, or absolute under it): every other pending
                     path is reported and left alone, and so are other drift and held paths. A
                     named path that is not tracked is an error (exit 2) and nothing is written.
  restart [--force]  restart the desktop shell now (after a deploy deferred it), with the
                     same checks; --force restarts even while dictation, a screen recording
                     or live talk is running
  adopt PATH...|--all-drift   copy live -> repo (then commit) and record it
  init               record current live hashes for paths identical to repo

deploy writes the shared QML libraries (goose-style, goose-motion) first and the desktop shell
last, then brings the running programs up to date:
  - First every QML file of the deployed shell is compiled in a throwaway Quickshell (a private
    Xvfb and runtime directory, no session bus; nothing is created or shown). A file that doesn't
    compile (a missing type or property, a syntax error) leaves the running shell alone and is
    reported loudly: neither a restart nor a reload would bring up the new files.
  - The desktop shell restarts when a new QML file landed in it or in the kit, or a kit or JS
    file changed: Quickshell's hot reload never sees those. A restart waits while dictation, a
    screen recording or live talk is running (the dock shows them); `restart` finishes it later.
    The old instance is killed (SIGKILL: Quickshell's own exit can crash in Qt's shortcut teardown,
    and its crash handler then relaunches the default config). The new instance is started through
    Hyprland and must list its `shell` IPC target; it is retried once, then reported loudly. Other
    shell QML changes only ask the running shell to reload (`shell reload` IPC), and so does a change
    to a program the shell keeps running (the dock's background-apps helper, the power watcher):
    the reload stops the old one and starts the new files.
  - Instances are found by their exact config file in `quickshell list --all` and addressed by pid,
    never by Quickshell's --path lookup (its index can name another config's instance, such as the
    wallpaper's).
  - After a kit change the agent UI restarts the same way (its files compiled first) while it is
    hidden with no popout; otherwise it gets a reminder, as do Settings, the launcher, Projects and the Task Manager.
  - goose-notify (the resident that owns the notifications, goose-notify/notify.qml) restarts the
    same way after a change to its files or the kit (its files compiled first), and starts if it does not run
    yet. The name is free for a moment: the new instance takes it, and a notification sent in between starts
    goose-notify through goose-notify.service. A deploy that changes a user unit (.config/systemd/user) runs
    `systemctl --user daemon-reload`, after every file is written (the unit lands before the D-Bus
    activation file that names it).
  - The image viewer (goose-viewer/shell.qml, the resident behind goose-view) restarts the same way
    after a change to its files or the kit, and starts if it does not run yet. It starts hidden (no
    window), so a restart never puts one on screen; the next `goose-view` maps it again.
  - The wallpaper restarts when its QML, plugins or helpers changed (once its files compile): its
    launcher stops the confirmed instance and its helpers, and Hyprland starts the new one.
  - The resident app launcher (Super+R) restarts the same way after a launcher or kit change, and
    starts if it doesn't run yet.
  - An open Task Manager reloads by itself when one of its own existing QML files changed; after
    any other change it runs (a JS file, sampler.py or the kit, or a new QML file) it is restarted
    only when it is not the focused window, on its own workspace and without switching to it (its
    files compiled first); the focused window gets a reminder.
--no-restart restarts nothing: the shell is only asked to reload, with a reminder.
Exit status: 3 when a running program could not be brought up to date (a restart failed, waited
or was refused because the new files don't compile), otherwise 1 with drift, 0 when all is done.
"""
import argparse
import contextlib
import difflib
import fnmatch
import hashlib
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time

REPO = Path(__file__).resolve().parent
TREE = REPO / 'home'
HOME = Path.home()
MANIFEST = HOME / '.local/state/goose-desktop/manifest.json'
# Shared QML libraries every Quickshell surface imports (the desktop shell through symlinks).
LIBRARIES = (Path('.local/lib/goose-style'), Path('.local/lib/goose-motion'))
# The desktop shell. Quickshell reloads it by itself only when one of its own QML files changes
# content: never for a library file it reaches through a folder symlink, a JS file or a `touch`.
SHELL = Path('.config/quickshell')
RUNTIME = ('.qml', '.js', '.qsb', '.svg', '.png')
SYSTEMD_USER = Path('.config/systemd/user')
DBUS_SERVICES = Path('.local/share/dbus-1/services')
QUICKSHELL = '/usr/bin/quickshell'
HYPRCTL = 'hyprctl'
AGENT_UI = HOME / 'goose-agent/ui/main.qml'
# Started by Hyprland, so a new instance belongs to the session rather than to this process:
# the shell as hyprland.lua starts it, the agent UI as desktop-agent does.
SHELL_LAUNCH = 'uwsm app -- quickshell --no-duplicate'
AGENT_LAUNCH = f'uwsm app -- {QUICKSHELL} --no-duplicate --daemonize --path {AGENT_UI}'
# The wallpaper (backgrounds/ in this repo). It keeps the plugins it mapped and the helper processes
# it started until it restarts, and its hot reload misses new QML files, so a change to any of them
# restarts it. Its launcher stops the confirmed instance with its helpers and hands the start to
# Hyprland. The picker and backgroundctl load their files on each start.
WALLPAPER = Path('.config/xhr1s-backgrounds/qml')
WALLPAPER_PLUGINS = Path('.config/xhr1s-backgrounds/native')
WALLPAPER_HELPERS = (Path('.local/share/xhr1s-backgrounds/background_runtime.py'),
                     Path('.local/share/xhr1s-backgrounds/cursor_runtime.py'),
                     Path('.local/bin/desktop-background-runtime'))
WALLPAPER_START = HOME / '.local/bin/desktop-background-start'
WALLPAPER_TIMEOUT = 45  # its launcher waits up to 30 s for Hyprland's start
# The resident app launcher behind Super+R/D (goose-launcher/resident.qml): loaded once, so it
# opens on the key press. It loads the kit, so a kit change restarts it as one of its own does;
# a deploy also starts it when it doesn't run yet (the binds fall back to the one-shot launcher).
LAUNCHER_DIR = Path('.local/lib/goose-launcher')
LAUNCHER = HOME / LAUNCHER_DIR / 'resident.qml'
LAUNCHER_LAUNCH = f'uwsm app -- {QUICKSHELL} --no-duplicate --path {LAUNCHER}'
# goose-notify (goose-notify/notify.qml): the resident behind org.freedesktop.Notifications. It loads the kit and holds the
# bus name, so a change to its files or the kit restarts it (SIGKILL by pid, then Hyprland starts it, as for the launcher);
# a deploy also starts it when it doesn't run yet. The same command is in hyprland.lua's hyprland.start, which the Task
# Manager identifies it by.
NOTIFY_DIR = Path('.local/lib/goose-notify')
NOTIFY = HOME / NOTIFY_DIR / 'notify.qml'
NOTIFY_LAUNCH = f'uwsm app -- {QUICKSHELL} --no-duplicate --path {NOTIFY}'
# The image viewer (goose-viewer/shell.qml): a resident like goose-notify and the launcher. It loads the kit, so a change to
# its files or the kit restarts it (SIGKILL by pid, then Hyprland starts it); a deploy also starts it when it doesn't run
# yet. It starts with no window and maps one only when goose-view asks, so a restart is invisible. Started by its
# explicit QML file, as the launcher and goose-notify are, and as goose-view and the session start do.
VIEWER_DIR = Path('.local/lib/goose-viewer')
VIEWER = HOME / VIEWER_DIR / 'shell.qml'
VIEWER_LAUNCH = f'uwsm app -- {QUICKSHELL} --no-duplicate --path {VIEWER}'
# The Task Manager (goose-taskmanager/main.qml): a window the user opens on demand (desktop-taskmanager).
# Quickshell reloads it by itself, sampler.py included, when one of its own existing QML files changes;
# a new QML file, a JS file, sampler.py or the kit it reaches through its `style` symlink does not
# reload it, so an open window then keeps running old code until it is restarted.
TASKMANAGER_DIR = Path('.local/lib/goose-taskmanager')
TASKMANAGER = HOME / TASKMANAGER_DIR / 'main.qml'
TASKMANAGER_CLASS = 'goose-taskmanager'
# Programs the desktop shell starts once and keeps for as long as it runs: the dock's background-apps helper (its
# launcher and the sampler and background.py it imports) and the power watcher. A new copy reaches
# them only when the shell reloads, which stops the old one and starts the files as they are now.
SHELL_HELPERS = (Path('.local/bin/desktop-background-apps'), Path('.local/bin/desktop-power'),
                 TASKMANAGER_DIR / 'sampler.py', TASKMANAGER_DIR / 'background.py')
# User services that run a program of this tree for the whole session: a running one keeps the old code (and
# writes the state files the old way) until it restarts, so a deploy that changes its program restarts it when it
# runs (`systemctl --user try-restart`). The presentation watcher rewrites status.json about once a second; the
# presentation worker is goose-present.service's program (restarting it ends a live presentation, so busy() holds it).
SERVICE_PROGRAMS = {Path('.local/bin/desktop-presentation'): 'xhr1s-presentation.service',
                    Path('.local/lib/goose-present/worker.py'): 'goose-present.service'}
POLL = 0.25             # seconds between checks while an instance stops or starts
GONE_POLLS = 40         # an old instance gets 10 s to exit
READY_POLLS = 80        # a new one gets 20 s to list its IPC target
XVFB = '/usr/bin/Xvfb'
PREFLIGHT_TIMEOUT = 60
# Offscreen Quickshell has no PanelWindow backend, so without an X server those files can't be
# compiled; that is the one error the check then lets pass.
NO_PANEL_BACKEND = 'No PanelWindow backend loaded'
# What the dock shows live, which a restart would blank: the status files the shell reads.
RUNTIME_DIR = Path(os.environ.get('XDG_RUNTIME_DIR') or f'/run/user/{os.getuid()}')


def fingerprint(path):
    """sha256 of a file's bytes, 'link:' + target for symlinks, None if absent."""
    try:
        if path.is_symlink():
            return 'link:' + os.readlink(path)
        if not path.is_file():
            return None
        return hashlib.sha256(path.read_bytes()).hexdigest()
    except FileNotFoundError:
        return None


def tracked():
    for path in sorted(TREE.rglob('*')):
        if path.is_symlink() or path.is_file():
            if '__pycache__' not in path.parts:
                yield path.relative_to(TREE)


def untracked():
    """Live files inside managed module/config directories that the repo lacks."""
    roots = [d for base in ('.config', '.local/lib') for d in (TREE / base).iterdir()
             if (TREE / base).is_dir() and d.is_dir() and not d.is_symlink()]
    for root in roots:
        live_root = HOME / root.relative_to(TREE)
        if live_root.is_symlink() or not live_root.is_dir():
            continue
        for path in sorted(live_root.rglob('*')):
            if (path.is_file() or path.is_symlink()) and not ignored(path):
                rel = path.relative_to(HOME)
                if not ((TREE / rel).exists() or (TREE / rel).is_symlink()):
                    yield rel


def ignored(path):
    """Match any path component against the repo's .gitignore name patterns."""
    patterns = [line.strip().rstrip('/') for line in (REPO / '.gitignore').read_text().splitlines()
                if line.strip() and not line.startswith('#')]
    return any(fnmatch.fnmatch(part, pattern) for part in path.parts for pattern in patterns)


def load_manifest():
    try:
        return json.loads(MANIFEST.read_text())
    except FileNotFoundError:
        return {}


def save_manifest(manifest):
    MANIFEST.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    fd, tmp = tempfile.mkstemp(dir=MANIFEST.parent, prefix='.manifest-')
    with os.fdopen(fd, 'w') as stream:
        json.dump(manifest, stream, indent=1, sort_keys=True)
        stream.flush()
        os.fsync(stream.fileno())
    os.replace(tmp, MANIFEST)


HELD_NAME = 'startup-held.json'
HELD_REASON = 'turned off in Startup'


def held_file():
    """Where the Startup page lists what it changed on purpose: next to the manifest."""
    return MANIFEST.parent / HELD_NAME


def load_held():
    """The paths (relative to $HOME, as Path) the Startup page holds out of deploy. Missing,
    unreadable or unrecognised content holds nothing (deploy then behaves as without the overlay);
    an entry that is not a plain relative path is ignored, so the file can never name a path outside
    the tracked tree. Only the two kinds of path the Startup page changes are accepted: an enable
    link, .config/systemd/user/<target>.wants|.requires/<unit>, and a login entry,
    .config/autostart/<name>.desktop; anything else in the file is ignored, so a hand-edited or
    corrupt file cannot freeze the rest of the deployment."""
    try:
        data = json.loads(held_file().read_text())
    except (OSError, ValueError):
        return {}
    entries = data.get('held') if isinstance(data, dict) and data.get('version') == 1 else None
    held = {}
    for raw in entries if isinstance(entries, dict) else ():
        rel = Path(raw) if isinstance(raw, str) and raw else None
        if rel is not None and not rel.is_absolute() and '..' not in rel.parts and holdable(rel):
            held[rel] = entries[raw]
    return held


def holdable(rel):
    """Is this the kind of path the Startup page may hold out of deploy?"""
    parts = rel.parts
    if len(parts) == 5 and parts[:3] == ('.config', 'systemd', 'user'):
        return parts[3].endswith(('.wants', '.requires')) and not parts[3].startswith('.')
    return len(parts) == 3 and parts[:2] == ('.config', 'autostart') and parts[2].endswith('.desktop')


def held_reason(entry):
    """What to say about a held path: the entry's own reason (the Startup page words it: turned off,
    repaired), else the default."""
    reason = entry.get('reason') if isinstance(entry, dict) else None
    if isinstance(reason, str):
        reason = ''.join(ch if ch.isprintable() else ' ' for ch in reason).strip()[:80]
        if reason:
            return reason
    return HELD_REASON


# Hand-written files that existed live before the repo tracked them, by the sha256 of that original content. A live
# copy that still matches is the original, not an edit made outside git, so the first deploy replaces it; without this
# every such file would be drift (no manifest record yet) and be skipped until someone ran `adopt`. Any other content
# is still drift.
ORIGINALS = {
    Path('.config/gtk-3.0/gtk.css'): frozenset({'c995a198cbcb8e0d989dc78b907020d775ff51c71d445236775ad17e1f2194c3'}),
    Path('.config/gtk-4.0/gtk.css'): frozenset({'e26620274f3df3c121f39fcb4c32928c59f9d452d2d21a9c56c56b59a4b9c3b5'}),
}


def classify(manifest, held=None):
    """Each tracked path's state: in-sync, pending, drift, or held (the Startup page changed it
    on purpose: repo and live differ, and deploy leaves it as it is, edited-since-manifest or not)."""
    held = load_held() if held is None else held
    states = {}
    for rel in tracked():
        repo, live = fingerprint(TREE / rel), fingerprint(HOME / rel)
        recorded = manifest.get(str(rel))
        if repo == live:
            states[rel] = 'in-sync'
        elif rel in held:
            states[rel] = 'held'
        elif live is None or live == recorded or live in ORIGINALS.get(rel, ()):
            states[rel] = 'pending'
        else:
            states[rel] = 'drift'
    return states


# Files that stay private (0600) live, whatever mode the checkout gives them: git keeps only the
# executable bit, so a fresh worktree has them 0644, and copy_entry otherwise keeps the source's mode.
PRIVATE_FILES = frozenset({Path('.config/Thunar/uca.xml')})


def copy_entry(source, target, mode=None):
    """Copy a file or symlink atomically, keeping mode (or setting `mode`); never follow a target symlink."""
    target.parent.mkdir(parents=True, exist_ok=True)
    tmp = target.with_name('.' + target.name + '.goose-deploy')
    if tmp.is_symlink() or tmp.exists():
        tmp.unlink()
    if source.is_symlink():
        os.symlink(os.readlink(source), tmp)
    else:
        mode = source.stat().st_mode & 0o7777 if mode is None else mode
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, mode)
        with os.fdopen(fd, 'wb') as stream:
            stream.write(source.read_bytes())
            stream.flush()
            os.fsync(stream.fileno())
        os.chmod(tmp, mode)
    os.replace(tmp, target)


def inside(rel, roots):
    return any(rel == root or root in rel.parents for root in roots)


def write_order(rel):
    """The libraries first and the shell last, so a reload a write triggers never compiles a new
    shell against an old kit. In each group new files land before the existing files that may
    import them, and existing QML last: that is what a running Quickshell watches, so the reload
    it triggers sees the rest of its group in place."""
    group = 0 if inside(rel, LIBRARIES) else 2 if inside(rel, (SHELL,)) else 1
    # A D-Bus activation file names a user unit: the unit lands first.
    rank = 1 if inside(rel, (DBUS_SERVICES,)) else 0
    exists = (HOME / rel).exists() or (HOME / rel).is_symlink()
    return (group, rank, exists, exists and rel.suffix == '.qml', str(rel))


def loaded(rel):
    """A file a running Quickshell surface loads (not docs, sources or tools)."""
    return rel.suffix in RUNTIME or rel.name == 'qmldir'


def kit_runtime(rel):
    """A goose-style or goose-motion file that running surfaces load (the galleries are only for
    the galleries; docs, sources and tools are never loaded)."""
    return inside(rel, LIBRARIES) and loaded(rel) and 'gallery' not in rel.parts


def shell_runtime(rel):
    return inside(rel, (SHELL,)) and loaded(rel)


def wallpaper_runtime(rel):
    """A file the running wallpaper loads, maps or runs."""
    return inside(rel, (WALLPAPER,)) and loaded(rel) or inside(rel, (WALLPAPER_PLUGINS,)) or rel in WALLPAPER_HELPERS


def notify_runtime(rel):
    """A file a running goose-notify loads: its QML and JS, or the shared kit."""
    return inside(rel, (NOTIFY_DIR,)) and loaded(rel) or kit_runtime(rel)


def viewer_runtime(rel):
    """A file a running image viewer loads: its QML and JS, or the shared kit."""
    return inside(rel, (VIEWER_DIR,)) and loaded(rel) or kit_runtime(rel)


def systemd_unit(rel):
    """A file of the user's systemd units (a unit, a drop-in, a .wants link): systemd must reread them."""
    return inside(rel, (SYSTEMD_USER,))


def taskmanager_runtime(rel):
    """A file a running Task Manager loads or runs: its QML and JS, sampler.py, or the shared kit."""
    return inside(rel, (TASKMANAGER_DIR,)) and (loaded(rel) or rel.suffix == '.py') or kit_runtime(rel)


def taskmanager_step(written, created=()):
    """None (nothing it runs changed), 'reload' (one of its own existing QML files changed, so
    Quickshell reloads it by itself, with the rest) or 'restart' (it needs a new process)."""
    if not any(taskmanager_runtime(rel) for rel in written):
        return None
    own = [rel for rel in written if rel.suffix == '.qml' and inside(rel, (TASKMANAGER_DIR,)) and rel not in set(created)]
    return 'reload' if own else 'restart'


def plan(written, created=()):
    """What the running programs need after `written` landed; `created` are the ones that did
    not exist before. Pure: no I/O. Returns {shell: 'restart' | 'reload' | None, reasons: [...],
    agent: bool (the kit changed), libraries: [...] (for the reminder),
    wallpaper: bool (restart it), launcher: bool, notify: bool (restart or start goose-notify),
    viewer: bool (restart or start the image viewer),
    systemd: bool (a user unit changed: daemon-reload), taskmanager, services}."""
    new_qml = [rel for rel in sorted(created) if rel.suffix == '.qml' and (kit_runtime(rel) or shell_runtime(rel))]
    kit = [rel for rel in written if kit_runtime(rel)]
    code = [rel for rel in written if shell_runtime(rel) and (rel.suffix == '.js' or rel.name == 'qmldir')]
    reasons = []
    if new_qml:
        reasons.append('new QML ' + ', '.join(rel.name for rel in new_qml))
    libraries = sorted({rel.parts[2] for rel in kit})
    if libraries:
        reasons.append(' and '.join(libraries) + ' changed')
    if code:
        reasons.append(', '.join(rel.name for rel in code) + ' changed')
    shell = 'restart' if reasons else 'reload' if any(shell_runtime(rel) or rel in SHELL_HELPERS for rel in written) else None
    launcher = bool(kit) or any(inside(rel, (LAUNCHER_DIR,)) and loaded(rel) for rel in written)
    services = sorted({unit for rel, unit in SERVICE_PROGRAMS.items() if rel in written})
    return {'shell': shell, 'reasons': reasons, 'agent': bool(kit), 'libraries': libraries,
            'wallpaper': any(wallpaper_runtime(rel) for rel in written),
            'launcher': launcher, 'notify': any(notify_runtime(rel) for rel in written),
            'viewer': any(viewer_runtime(rel) for rel in written),
            'systemd': any(systemd_unit(rel) for rel in written),
            'taskmanager': taskmanager_step(written, created), 'services': services}


def run(argv, timeout=5, env=None):
    """(returncode, stdout and stderr, stripped); a missing program, an OS error or a timeout is a
    failed answer, never an exception."""
    try:
        result = subprocess.run(argv, capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL,
                                env=env)
    except FileNotFoundError as error:
        return 127, str(error)
    except (OSError, subprocess.SubprocessError) as error:
        return 1, str(error)
    return result.returncode, (result.stdout + result.stderr).strip()


def sleep(seconds):
    time.sleep(seconds)


def last_line(text):
    return text.strip().splitlines()[-1] if text.strip() else 'no answer'


def loud(message):
    """A failure the user must see: on stderr, marked."""
    for line in message.splitlines():
        print('!! ' + line, file=sys.stderr)


def config_file(path):
    """The QML file Quickshell runs for `path` (a folder runs its shell.qml), symlinks resolved."""
    path = Path(path)
    return os.path.realpath(path / 'shell.qml' if path.is_dir() else path)


def instances(path):
    """The running Quickshell instances of exactly `path` (any display) as [(pid, id)], [] when
    there is none, None when that can't be told. Every instance is listed and kept only when its
    config file is `path`'s: Quickshell's own lookup by path (`list --path`, `ipc --path`) goes
    through an index that can name another config's instances (it answered for the desktop shell
    with the wallpaper). A pid below 1 is never kept: os.kill would signal a group, or everything."""
    code, out = run([QUICKSHELL, 'list', '--all', '--json'])
    if code != 0:
        return None
    if out.startswith('No running instances'):
        return []
    try:
        listed = json.loads(out)
    except ValueError:
        return None
    if not isinstance(listed, list):
        return None
    wanted = config_file(path)
    return [(item['pid'], str(item.get('id', ''))) for item in listed
            if isinstance(item, dict) and type(item.get('pid')) is int and item['pid'] > 0
            and isinstance(item.get('config_path'), str) and os.path.isabs(item['config_path'])
            and os.path.realpath(item['config_path']) == wanted]


def targets(pid):
    """The IPC targets the instance `pid` lists (`quickshell ipc --pid PID show`)."""
    code, out = run([QUICKSHELL, 'ipc', '--pid', str(pid), 'show'])
    if code != 0:
        return set()
    return {line.split()[1] for line in out.splitlines() if line.startswith('target ') and len(line.split()) > 1}


# `hyprctl eval` answers exactly "ok" when the code ran, and "error: ..." (non-zero) when it
# raised, so an assert makes a check of it.
HYPR_CAN_EXEC = ('assert(type(hl) == "table" and type(hl.dispatch) == "function" and type(hl.dsp) == "table"'
                 ' and type(hl.dsp.exec_cmd) == "function", "hl.dispatch(hl.dsp.exec_cmd(...)) is unavailable")')


def hyprland():
    """Whether Hyprland answers and can start a program (hl.dispatch, hl.dsp.exec_cmd): checked
    before anything is stopped."""
    code, out = run([HYPRCTL, 'eval', HYPR_CAN_EXEC])
    return code == 0 and out == 'ok'


def lua_string(text):
    return '"' + text.replace('\\', '\\\\').replace('"', '\\"').replace('\n', ' ') + '"'


def start_with_hyprland(command, workspace=None):
    """Ask Hyprland to run `command` (hl.dsp.exec_cmd); (accepted, answer). Accepted only when
    the dispatch itself reports success (its result's `ok`), so a launch Hyprland refused fails
    at once instead of after the wait for the new instance. `workspace` (a regular workspace id)
    opens the window there without switching to it ("N silent")."""
    rule = f', {{workspace="{int(workspace)} silent"}}' if isinstance(workspace, int) and workspace > 0 else ''
    code, out = run([HYPRCTL, 'eval', f'local r = hl.dispatch(hl.dsp.exec_cmd({lua_string(command)}{rule})); '
                     'assert(type(r) == "table" and r.ok == true, "Hyprland did not start it")'])
    return code == 0 and out == 'ok', out


# ---- Preflight: compile the files a restart would load, without touching the session.

PREFLIGHT_QML = '''import QtQuick
import Quickshell
// goose-deploy's preflight: compiles each file (a component, never an object), prints one line
// per file that doesn't compile, then quits.
ShellRoot {
    Timer {
        running: true
        interval: 0
        onTriggered: {
            for (const url of %s) {
                const component = Qt.createComponent(url, Component.PreferSynchronous);
                if (component.status !== Component.Ready)
                    console.log("GOOSE_PREFLIGHT error " + url + " " + JSON.stringify(component.errorString()));
            }
            console.log("GOOSE_PREFLIGHT done");
            Qt.quit();
        }
    }
}
'''


def qml_files(root):
    """The QML files directly in `root`: everything a Quickshell config there can load."""
    return sorted(path for path in Path(root).glob('*.qml') if path.is_file())


@contextlib.contextmanager
def private_x():
    """A private Xvfb display for the preflight (Quickshell has a PanelWindow backend on X11, none
    offscreen), or None. Only displays :200 and up, only when their lock and socket are free, and
    only once the lock holds this server's pid. Never -displayfd: it can pick :0, and an X server
    exiting there deletes the desktop's Xwayland socket. Stopped by pid when the block ends."""
    proc = display = None
    start = 200 + os.getpid() % 300
    for n in list(range(start, 520)) + list(range(200, start)):
        lock, sock = Path(f'/tmp/.X{n}-lock'), Path(f'/tmp/.X11-unix/X{n}')
        if lock.exists() or sock.exists():
            continue
        try:
            proc = subprocess.Popen([XVFB, f':{n}', '-screen', '0', '640x480x24', '-nolisten', 'tcp', '-nolisten', 'local'],
                                    stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except OSError:
            break                           # no Xvfb here
        for _ in range(200):
            if proc.poll() is not None or sock.exists():
                break
            time.sleep(0.025)
        try:
            ours = proc.poll() is None and sock.exists() and int(lock.read_text().strip()) == proc.pid
        except (OSError, ValueError):
            ours = False
        if ours:
            display = f':{n}'
            break
        stop_process(proc)
        proc = None
    try:
        yield display
    finally:
        if proc:
            stop_process(proc)


def stop_process(proc):
    if proc.poll() is None:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()


def preflight(files, imports=()):
    """Compile `files` in a throwaway Quickshell that reaches nothing of the session: a private
    X display (offscreen when there is no Xvfb), a private runtime directory, no session bus, no
    Wayland or Hyprland; `imports` go first on its QML_IMPORT_PATH (the wallpaper's plugins).
    Returns (verdict, problems): True when every file compiles; False with
    problems = [(file name, its first error's root cause)]; None when the check couldn't run
    (problems = [why]). Offscreen, files rooted in a PanelWindow can't be compiled and pass."""
    files = [Path(path) for path in files]
    if not files:
        return True, []
    work = tempfile.mkdtemp(prefix='goose-pf-', dir='/tmp')
    try:
        os.chmod(work, 0o700)
        runtime = Path(work) / 'rt'
        runtime.mkdir(mode=0o700)
        (Path(work) / 'shell.qml').write_text(PREFLIGHT_QML % json.dumps([path.as_uri() for path in files]))
        env = {key: value for key, value in os.environ.items()
               if key not in ('WAYLAND_DISPLAY', 'HYPRLAND_INSTANCE_SIGNATURE', 'DISPLAY', 'QT_QPA_PLATFORMTHEME',
                              'QT_QUICK_BACKEND', 'AT_SPI_BUS_ADDRESS', 'QS_CONFIG_PATH', 'QS_CONFIG_NAME',
                              'QS_MANIFEST')}
        env.update(XDG_RUNTIME_DIR=str(runtime), DBUS_SESSION_BUS_ADDRESS=f'unix:path={runtime}/no-bus',
                   NO_AT_BRIDGE='1')
        if imports:
            env['QML_IMPORT_PATH'] = os.pathsep.join([str(path) for path in imports]
                                                     + [p for p in env.get('QML_IMPORT_PATH', '').split(os.pathsep) if p])
        with private_x() as display:
            if display:
                env.update(QT_QPA_PLATFORM='xcb', DISPLAY=display)
            else:
                env.update(QT_QPA_PLATFORM='offscreen', QT_QUICK_BACKEND='software')
            code, out = run([QUICKSHELL, '-p', str(Path(work) / 'shell.qml'), '--no-color'], timeout=PREFLIGHT_TIMEOUT,
                            env=env)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    if 'GOOSE_PREFLIGHT done' not in out:
        return None, [f'Quickshell stopped before the check finished ({last_line(out)})']
    problems = []
    for line in out.splitlines():
        head, _, rest = line.partition('GOOSE_PREFLIGHT error ')
        if not rest:
            continue
        url, _, message = rest.partition(' ')
        try:
            lines = [part.strip() for part in json.loads(message).splitlines() if part.strip()]
        except ValueError:
            lines = [message.strip()]
        cause = lines[-1] if lines else 'unknown error'
        if NO_PANEL_BACKEND in cause:
            continue
        problems.append((url.rsplit('/', 1)[-1], cause.replace('file://' + str(HOME), '~')))
    return (not problems), problems


def report_preflight(name, problems, then):
    """The loud account of a failed preflight: each root cause once, with the files it breaks."""
    causes = {}
    for file, cause in problems:
        causes.setdefault(cause, []).append(file)
    loud(f"goose-deploy: the {name} doesn't compile with the deployed files, so the running one was left alone:")
    for cause, names in causes.items():
        loud(f'  {cause}' + (f'  (breaks {", ".join(names)})' if len(names) > 1 else ''))
    loud(f'Fix that (or deploy what it needs), then {then}.')


def status_file(name):
    try:
        value = json.loads((RUNTIME_DIR / name).read_text())
    except (OSError, ValueError):
        return {}
    return value if isinstance(value, dict) else {}


def busy():
    """What a shell restart would cut off now, from the status files the dock shows: dictation,
    a screen recording, live talk, a presentation (its pill and stop would blank in front of an
    audience). An unreadable status counts as idle."""
    reasons = []
    if status_file('desktop-dictation/status.json').get('phase') in ('recording', 'transcribing', 'sending'):
        reasons.append('dictation is running')
    if status_file('desktop-capture/status.json').get('recording') is True:
        reasons.append('a screen recording is running')
    if status_file('desktop-live-talk/status.json').get('active') is True:
        reasons.append('live talk is on')
    present = status_file('desktop-presentation/status.json').get('present')
    if isinstance(present, dict) and present.get('active') is True:
        reasons.append('a presentation is running')
    return reasons


def exited(pid):
    """Whether process `pid` is gone (signal 0 is never delivered: it only checks)."""
    try:
        os.kill(pid, 0)
    except (ProcessLookupError, PermissionError):
        return True                 # PermissionError: the pid is another user's now, so ours is gone
    return False


def stop(path, running):
    """Kill the instances in `running` with SIGKILL (by pid: exact, whatever display) and wait
    until they are gone: no longer listed for `path` and their processes exited. True once they
    are. Never Quickshell's graceful exit (`quickshell kill`): Qt can crash tearing down a
    QShortcut, and Quickshell's crash handler then relaunches the instance (once the default
    config, inside the agent UI's process), or the exit hangs. A killed process runs neither."""
    pids = {pid for pid, _ in running}
    for pid in sorted(pids):
        try:
            os.kill(pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass                    # already gone (its pid may be another user's now)
    for _ in range(GONE_POLLS):
        listed = instances(path)
        if listed is not None and not pids & {pid for pid, _ in listed} and all(exited(pid) for pid in pids):
            return True
        sleep(POLL)
    return False


def wait_ready(path, target, old):
    """The pid of a new instance of `path` (not in `old`) once it lists IPC `target`, or None."""
    for _ in range(READY_POLLS):
        for pid, _ in instances(path) or []:
            if pid not in old and target in targets(pid):
                return pid
        sleep(POLL)
    return None


def restart(name, path, launch, target, workspace=None):
    """Restart the running Quickshell instance of `path`: stop it, have Hyprland start `launch`,
    wait until the new instance lists IPC `target`, and retry once. Returns 'restarted',
    'not-running', 'unchanged' (the old instance still runs: it could not be stopped, or there
    was no way to start a new one) or 'failed' (it was stopped and nothing came back ready)."""
    running = instances(path)
    if running is None:
        loud(f"goose-deploy: can't list the running {name} (quickshell list failed), so it was not restarted.")
        return 'unchanged'
    if not running:
        return 'not-running'
    if not hyprland():
        loud(f"goose-deploy: Hyprland didn't confirm it can start a new {name} (`hyprctl eval`), so it was not restarted.")
        return 'unchanged'
    old, stopped, detail = set(), False, ''
    for attempt in (1, 2):
        if attempt == 2:
            running = instances(path) or []
        old |= {pid for pid, _ in running}
        if running and not stop(path, running):
            detail = f'the {"old " if not stopped else ""}{name} did not exit'
            continue
        stopped = True
        accepted, answer = start_with_hyprland(launch, workspace)
        if not accepted:
            detail = f'Hyprland did not start it ({last_line(answer)})'
            continue
        pid = wait_ready(path, target, old)
        if pid:
            print(f'restarted the {name} (pid {pid})' + (' on the second try' if attempt == 2 else ''))
            return 'restarted'
        detail = f'the new {name} did not list its `{target}` IPC target within {READY_POLLS * POLL:g} s'
    loud(f'goose-deploy: the {name} did not come back after a restart: {detail}.' if stopped
         else f'goose-deploy: the {name} was not restarted: {detail}.')
    return 'failed' if stopped else 'unchanged'


def no_instance(answer):
    """Quickshell's answer when the instance asked for doesn't run (any more)."""
    return 'No running instances' in answer or 'No instance found' in answer


def reload_shell():
    """Ask the running desktop shell to reload from disk (shell.qml's `shell` IPC target), by pid
    (see instances()). A shell that is still reloading from the writes answers "not ready", and
    one without the target (it is deployed in this run) "not found": retry."""
    running = instances(HOME / SHELL)
    if running is None:
        print("desktop shell not reloaded (quickshell list failed); it keeps the old files until it restarts")
        return
    if not running:
        print('the desktop shell is not running; it loads the new files when it starts')
        return
    command = [QUICKSHELL, 'ipc', '--pid', str(running[0][0]), 'call', 'shell', 'reload']
    answer = ''
    for attempt in range(6):
        if attempt:
            sleep(.5)
        code, answer = run(command)
        if code == 0 and not answer:
            print('reloaded the desktop shell')
            return
        if no_instance(answer):
            print('the desktop shell is not running; it loads the new files when it starts')
            return
        if code:
            break
    print(f'desktop shell not reloaded ({last_line(answer)}); it keeps the old files until it restarts')


def agent_state():
    """(running, state): the agent UI's `agent state` answer ({visible, popout, ...}), asked by
    pid (see instances()); state is None when it can't be read."""
    running = instances(AGENT_UI)
    if running is None:
        return True, None
    if not running:
        return False, None
    code, out = run([QUICKSHELL, 'ipc', '--pid', str(running[0][0]), 'call', 'agent', 'state'])
    if no_instance(out):
        return False, None
    if code != 0:
        return True, None
    try:
        state = json.loads(out)
    except ValueError:
        return True, None
    return True, state if isinstance(state, dict) else None


def restart_service(unit, no_restart=False, force=False):
    """A user service whose program changed runs the new one: restarted if it runs, left alone if it doesn't.
    Like the shell, it is left alone while dictation, a recording, live talk or a presentation runs (force
    restarts it anyway). False when it did not restart."""
    if no_restart:
        print(f'{unit} keeps its old program until it restarts: run `systemctl --user try-restart {unit}`')
        return True
    waiting = [] if force else busy()
    if waiting:
        loud(f'goose-deploy: {unit} was not restarted while {" and ".join(waiting)}: it still runs its old program. '
             f'When that is over, run `systemctl --user try-restart {unit}` (`--force` restarts it now).')
        return False
    code, out = run(['systemctl', '--user', 'try-restart', unit], timeout=30)
    if code == 0:
        print(f'restarted {unit} if it was running (its program changed)')
        return True
    loud(f'goose-deploy: {unit} did not restart ({last_line(out)}); run `systemctl --user restart {unit}`')
    return False


def reload_systemd():
    """systemd rereads the user's unit files (a unit or a drop-in changed). Nothing is started or stopped."""
    code, out = run(['systemctl', '--user', 'daemon-reload'], timeout=30)
    if code == 0:
        print('reloaded the user systemd units (a unit file changed)')
        return True
    loud(f'goose-deploy: systemctl --user daemon-reload failed ({last_line(out)}); run it by hand, so a changed unit takes effect.')
    return False


# By hand, an instance is stopped with SIGKILL by its pid, never with `quickshell kill` (see stop()).
SHELL_HELP = ('run `goose-deploy restart` (by hand: `kill -KILL <pid>` with the pid of ~/.config/quickshell/shell.qml '
              'in `quickshell list --all`, then press Super+Ctrl+R)')
AGENT_HELP = ('run `kill -KILL <pid>` with the pid of ~/goose-agent/ui/main.qml in `quickshell list --all`, '
              'then open GoOSe (Super+A)')


GTK_RESTART_NOTE = ('GTK programs read their CSS and theme once, when they start. To see the change: restart '
                    'xdg-desktop-portal-gtk (`systemctl --user restart xdg-desktop-portal-gtk`; the portal file chooser) and '
                    'thunar.service (`systemctl --user try-restart thunar.service`; it closes every open Thunar window), and '
                    'close and reopen any other GTK window; open ones keep the old look.')


def gtk_style_changed(paths):
    """Did a deploy write GTK CSS or a GTK theme (the goose sheets, the gtk-3.0/gtk-4.0 entry sheets, a user theme)?"""
    return any((p.parts[:2] == ('.config', 'goose') and p.suffix == '.css') or p.parts[:2] in (('.config', 'gtk-3.0'), ('.config', 'gtk-4.0'))
               or p.parts[:3] == ('.local', 'share', 'themes') for p in paths)


# Two programs a deploy never restarts by itself: Hyprland (a restart would end the session) and the Notes app (a
# restart closes and reopens every note window, which must not happen over a fullscreen game).
HYPRLAND_CONFIG = Path('.config/hypr/hyprland.lua')
HYPRLAND_RELOAD_NOTE = ('Hyprland loads its Lua once and reloads it by itself only when hyprland.lua changes; the modules '
                        'it loads with dofile (desktop-switcher.lua and the others) are not watched. To use the new Lua: '
                        'run `hyprctl reload`.')
NOTES_RESTART_NOTE = ('The running Notes app keeps the code it started with. To use the new code: restart goose-notes.service '
                      '(`systemctl --user restart goose-notes.service`) when nothing is fullscreen; the restart closes and '
                      'reopens the note windows on the focused screen.')


def hyprland_lua_changed(paths):
    """Did a deploy write a Hyprland Lua module (.config/hypr/*.lua) without hyprland.lua? A written hyprland.lua
    makes Hyprland reload by itself, and the reload runs the modules again, so only then is a reload left to do."""
    lua = [p for p in paths if p.parts[:2] == ('.config', 'hypr') and p.suffix == '.lua']
    return bool(lua) and HYPRLAND_CONFIG not in lua


def notes_app_changed(paths):
    """Did a deploy write the Notes app's code (goose-notes' Python modules, or the desktop-notes launcher)?"""
    return any((p.parts[:3] == ('.local', 'lib', 'goose-notes') and p.suffix == '.py') or p == Path('.local/bin/desktop-notes')
               for p in paths)


def describe(steps, no_restart=False):
    """The dry run's account of what --apply would do to running programs."""
    reasons = '; '.join(steps['reasons'])
    if steps['shell'] == 'restart' and not no_restart:
        print(f'would restart the desktop shell ({reasons}) once its files compile, unless dictation, '
              'a screen recording or live talk is running')
    elif steps['shell']:
        print('would reload the desktop shell' + (f' (it needs a restart: {reasons})' if steps['shell'] == 'restart' else ''))
    if steps['agent']:
        print('would remind you to restart the agent UI' if no_restart
              else 'would restart the agent UI if it is hidden with no popout (otherwise remind you)')
    if steps.get('systemd'):
        print('would run systemctl --user daemon-reload (a user unit changed)')
    for unit in steps.get('services', ()):
        print(f'would remind you to restart {unit}' if no_restart else f'would restart {unit} if it runs')
    if steps.get('wallpaper'):
        print('would remind you to restart the wallpaper' if no_restart
              else 'would restart the wallpaper (its launcher hands the start to Hyprland) once its files compile')
    if steps.get('taskmanager') == 'restart':
        print('would remind you to restart the open Task Manager' if no_restart
              else 'would restart an open Task Manager that is not the focused window (otherwise remind you), once its files compile')
    elif steps.get('taskmanager'):
        print('the open Task Manager, if any, reloads by itself')
    if steps.get('launcher'):
        print('would remind you to restart the app launcher' if no_restart
              else 'would restart (or start) the resident app launcher once its files compile')
    if steps.get('notify'):
        print('would remind you to restart goose-notify' if no_restart
              else 'would restart (or start) goose-notify, the notification resident, once its files compile')
    if steps.get('viewer'):
        print('would remind you to restart the image viewer' if no_restart
              else 'would restart (or start) the image viewer, hidden, once its files compile')


def checked(name, root, then, imports=()):
    """Compile the files of `name` (in `root`) before it is restarted or reloaded. False (and a
    loud report ending with `then`, what to do once fixed) when one doesn't; a check that can't
    run lets the restart go ahead as before."""
    verdict, problems = preflight(qml_files(root), imports) if imports else preflight(qml_files(root))
    if verdict is None:
        print(f"couldn't check the {name} files first ({problems[0]}); going ahead")
    elif verdict is False:
        report_preflight(name, problems, then)
        return False
    return True


def refresh_shell(steps, no_restart=False, force=False):
    """The desktop shell's part of refresh(). False when it was left on the old files."""
    reasons = '; '.join(steps['reasons'])
    detail = f' ({reasons})' if reasons else ''
    if not checked('desktop shell', HOME / SHELL, 'run `goose-deploy restart`'):
        return False
    if steps['shell'] != 'restart' or no_restart:
        reload_shell()
        if steps['shell'] == 'restart':
            loud(f'goose-deploy: --no-restart: the desktop shell needs a restart{detail}; {SHELL_HELP}.')
        return True
    waiting = [] if force else busy()
    if waiting:
        loud(f'goose-deploy: the desktop shell was not restarted while {" and ".join(waiting)}: it still runs the\n'
             f'old files{detail}. When that is over, run `goose-deploy restart` (`--force` restarts it now).')
        return False
    print(f'restarting the desktop shell{detail}')
    outcome = restart('desktop shell', HOME / SHELL, SHELL_LAUNCH, 'shell')
    if outcome == 'not-running':
        print('the desktop shell is not running; it loads the new files when it starts')
    elif outcome == 'unchanged':
        reload_shell()
        loud(f'goose-deploy: the desktop shell still runs the old files{detail}; to restart it, {SHELL_HELP}.')
        return False
    elif outcome == 'failed':
        loud('goose-deploy: the desktop shell may be down. Press Super+Ctrl+R to start it; if it fails again, read\n'
             'its log: `quickshell log --id <id>` with the last ~/.config/quickshell/shell.qml id in\n'
             '`quickshell list --all --show-dead`.')
        return False
    return True


def refresh_wallpaper(no_restart=False):
    """The wallpaper's part of refresh(): restart it on its new files through its own launcher,
    which confirms the instance by its exact config file, stops it and its helpers and hands the
    start to Hyprland. False when it was left on the old files or may be down."""
    again = f'run `{WALLPAPER_START} --replace`'
    if no_restart:
        loud(f'goose-deploy: --no-restart: the wallpaper runs its old files until you {again}.')
        return True
    if not checked('wallpaper', HOME / WALLPAPER, again, imports=(HOME / WALLPAPER_PLUGINS,)):
        return False
    code, out = run([WALLPAPER_START, '--replace'], timeout=WALLPAPER_TIMEOUT)
    if code == 0:
        print(f'restarted the wallpaper: {last_line(out)}')
        return True
    loud(f'goose-deploy: the wallpaper did not restart ({last_line(out)}). Its launcher logs to\n'
         f'{RUNTIME_DIR}/xhr1s-backgrounds-start.log; {again}.')
    return False


def refresh_launcher(no_restart=False):
    """The resident app launcher's part of refresh(): restart it on the new files, or start it
    when it doesn't run yet. False when it was left on the old files or may be down."""
    again = 'press Super+R (it starts the launcher when it is down)'
    if no_restart:
        print(f'the app launcher keeps its old files (--no-restart); when you are done, {again}')
        return True
    if not checked('app launcher', HOME / LAUNCHER_DIR, again):
        return False
    outcome = restart('app launcher', LAUNCHER, LAUNCHER_LAUNCH, 'launcher')
    if outcome == 'not-running':
        accepted, answer = start_with_hyprland(LAUNCHER_LAUNCH)
        pid = wait_ready(LAUNCHER, 'launcher', set()) if accepted else None
        if pid:
            print(f'started the app launcher (pid {pid})')
            return True
        print(f'the app launcher did not start ({last_line(answer) if not accepted else "no IPC target"}); '
              'Super+R opens the one-shot launcher meanwhile')
        return True
    return outcome in ('restarted',)


def refresh_viewer(no_restart=False):
    """The image viewer's part of refresh(): restart it on the new files, or start it when it doesn't run
    yet. It starts with no window, so neither shows anything. False when it was left on the old files or may
    be down."""
    again = f'start it with `{VIEWER_LAUNCH}`; goose-view starts it when it is down'
    if no_restart:
        print(f'the image viewer keeps its old files (--no-restart); when you are done, {again}')
        return True
    if not checked('image viewer', HOME / VIEWER_DIR, again):
        return False
    outcome = restart('image viewer', VIEWER, VIEWER_LAUNCH, 'viewer')
    if outcome == 'not-running':
        accepted, answer = start_with_hyprland(VIEWER_LAUNCH)
        pid = wait_ready(VIEWER, 'viewer', set()) if accepted else None
        if pid:
            print(f'started the image viewer (pid {pid})')
            return True
        print(f'the image viewer did not start ({last_line(answer) if not accepted else "no IPC target"}); '
              'goose-view starts it when it opens a photo')
        return True
    if outcome == 'failed':
        loud(f'goose-deploy: the image viewer may be down. goose-view starts it when it opens a photo; or {again}.')
    return outcome in ('restarted',)


def refresh_notify(no_restart=False):
    """goose-notify's part of refresh(): restart it on the new files, or start it when it doesn't run yet.
    The bus name is free for a moment; the new instance takes it. False when it was left on the old files or
    may be down."""
    again = f'start it with `{NOTIFY_LAUNCH}`; a notification sent meanwhile starts it through goose-notify.service'
    if no_restart:
        print(f'goose-notify keeps its old files (--no-restart); when you are done, {again}')
        return True
    if not checked('goose-notify', HOME / NOTIFY_DIR, again):
        return False
    outcome = restart('goose-notify', NOTIFY, NOTIFY_LAUNCH, 'notify')
    if outcome == 'not-running':
        accepted, answer = start_with_hyprland(NOTIFY_LAUNCH)
        pid = wait_ready(NOTIFY, 'notify', set()) if accepted else None
        if pid:
            print(f'started goose-notify (pid {pid})')
            return True
        print(f'goose-notify did not start ({last_line(answer) if not accepted else "no IPC target"}); '
              'the next notification starts it through goose-notify.service')
        return True
    if outcome == 'failed':
        loud('goose-deploy: goose-notify may be down. The next notification starts it through goose-notify.service; '
             f'or {again}.')
    return outcome in ('restarted',)


def taskmanager_window(pids):
    """The Task Manager's window as Hyprland has it: {'workspace': id, 'focused': bool, 'pid': pid}
    for the window of one of `pids`, else None (also when Hyprland can't be asked)."""
    code, out = run([HYPRCTL, 'clients', '-j'])
    try:
        clients = json.loads(out) if code == 0 else []
    except ValueError:
        return None
    for client in clients if isinstance(clients, list) else []:
        if isinstance(client, dict) and client.get('class') == TASKMANAGER_CLASS and client.get('pid') in pids:
            workspace = (client.get('workspace') or {}).get('id')
            return {'workspace': workspace if type(workspace) is int else None,
                    'focused': client.get('focusHistoryID') == 0, 'pid': client['pid']}
    return None


def refresh_taskmanager(step, no_restart=False):
    """The Task Manager's part of refresh(). It is a window someone may be reading: an open one is
    restarted only when it is not the focused window, on the workspace it was on (silently, so
    nothing is switched to), after its files compile. False when it was left on old files because
    they don't compile or the restart failed; a reminder alone is fine."""
    again = 'close it (Ctrl+W) and press Ctrl+Shift+Esc'
    running = instances(TASKMANAGER)
    if not running:
        return True                 # not open (or can't be told): it loads the new files when opened
    if step == 'reload':
        print('the Task Manager is open; Quickshell reloads it on its new files by itself')
        return True
    if no_restart:
        print(f'the Task Manager keeps its old files (--no-restart); {again}')
        return True
    if not checked('Task Manager', HOME / TASKMANAGER_DIR, again):
        return False
    window = taskmanager_window({pid for pid, _ in running})
    if window is None or window['focused']:
        why = 'it is the focused window' if window else "Hyprland didn't say where its window is"
        print(f'the Task Manager keeps its old files ({why}); {again}')
        return True
    return restart('Task Manager', TASKMANAGER, f'uwsm app -- {QUICKSHELL} --no-duplicate --path {TASKMANAGER}',
                   'taskmanager', window['workspace']) in ('restarted', 'not-running')


def refresh(steps, no_restart=False, force=False):
    """Bring the running programs up to date after a deploy. False when one was left behind (a
    restart failed, waited, or the new files don't compile)."""
    ok = True
    if steps.get('systemd'):
        ok = reload_systemd()
    if steps['shell']:
        ok = refresh_shell(steps, no_restart, force) and ok
    if steps['agent']:
        running, state = agent_state()
        if not running:
            pass                    # it loads the kit when it starts
        elif no_restart or state is None or state.get('visible') is not False or state.get('popout') is not False:
            why = '--no-restart' if no_restart else 'its state is unknown' if state is None else 'it is open'
            print(f'the agent UI keeps the old kit ({why}); when you are done, {AGENT_HELP}')
        elif not checked('agent UI', AGENT_UI.parent, AGENT_HELP):
            ok = False
        else:
            print('restarting the agent UI (hidden, no popout) for the new kit')
            outcome = restart('agent UI', AGENT_UI, AGENT_LAUNCH, 'agent')
            if outcome == 'unchanged':
                print(f'the agent UI keeps the old kit; {AGENT_HELP}')
            elif outcome == 'failed':
                loud('goose-deploy: open GoOSe with Super+A to start the agent UI again.')
                ok = False
    if steps['libraries']:
        print(' and '.join(steps['libraries']) + ' changed: Settings, the launcher, Projects and the Task Manager load '
              f"{'them' if len(steps['libraries']) > 1 else 'it'} when they start, so restart any that are open")
    if steps.get('wallpaper'):
        ok = refresh_wallpaper(no_restart) and ok
    if steps.get('launcher'):
        ok = refresh_launcher(no_restart) and ok
    if steps.get('notify'):
        ok = refresh_notify(no_restart) and ok
    if steps.get('viewer'):
        ok = refresh_viewer(no_restart) and ok
    if steps.get('taskmanager'):
        ok = refresh_taskmanager(steps['taskmanager'], no_restart) and ok
    for unit in steps.get('services', ()):
        ok = restart_service(unit, no_restart, force) and ok
    return ok


def show_diff(rel):
    def lines(path):
        if path.is_symlink():
            return ['-> ' + os.readlink(path) + '\n']
        try:
            return path.read_text().splitlines(keepends=True)
        except (FileNotFoundError, UnicodeDecodeError):
            return ['<binary or absent>\n'] if path.exists() else []
    sys.stdout.writelines(difflib.unified_diff(
        lines(HOME / rel), lines(TREE / rel), f'live/{rel}', f'repo/{rel}'))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest='command', required=True)
    sub.add_parser('status')
    sub.add_parser('init')
    diff = sub.add_parser('diff')
    diff.add_argument('paths', nargs='*')
    deploy = sub.add_parser('deploy')
    deploy.add_argument('--apply', action='store_true')
    deploy.add_argument('--no-restart', action='store_true',
                        help='never restart the shell or the agent UI; only reload the shell and remind')
    deploy.add_argument('--only', nargs='+', metavar='PATH',
                        help='write only these pending paths; report the other pending ones and leave them alone')
    restart_now = sub.add_parser('restart', help='restart the desktop shell now, with the same checks')
    restart_now.add_argument('--force', action='store_true',
                             help='restart even while dictation, a screen recording or live talk is running')
    adopt = sub.add_parser('adopt')
    adopt.add_argument('paths', nargs='*')
    adopt.add_argument('--all-drift', action='store_true')
    args = parser.parse_args()

    if args.command == 'restart':
        steps = {'shell': 'restart', 'reasons': [], 'agent': False, 'libraries': []}
        return 0 if refresh(steps, force=args.force) else 3

    manifest = load_manifest()
    states = classify(manifest)

    if args.command == 'init':
        count = 0
        for rel, state in states.items():
            if state == 'in-sync':
                manifest[str(rel)] = fingerprint(HOME / rel)
                count += 1
        save_manifest(manifest)
        drift = sum(1 for s in states.values() if s != 'in-sync')
        print(f'recorded {count} in-sync paths; {drift} differ (run status)')
        return 0

    if args.command == 'status':
        by_state = {}
        for rel, state in states.items():
            by_state.setdefault(state, []).append(rel)
        for state in ('drift', 'pending'):
            for rel in by_state.get(state, []):
                print(f'{state:8} {rel}')
        held = load_held()
        for rel in by_state.get('held', []):
            print(f'{"held":8} {rel}  ({held_reason(held.get(rel))})')
        missing = [p for p in manifest if not (TREE / p).exists() and not (TREE / p).is_symlink()]
        for rel in missing:
            print(f'removed  {rel}  (in manifest, gone from repo; live copy left alone)')
        for rel in untracked():
            print(f'new      {rel}  (live only; adopt to track)')
        print(f"{len(by_state.get('in-sync', []))} in sync, {len(by_state.get('pending', []))} pending, "
              f"{len(by_state.get('drift', []))} drift" + (f", {len(by_state['held'])} held" if by_state.get('held') else ''))
        return 1 if by_state.get('drift') else 0

    if args.command == 'diff':
        wanted = {Path(p) for p in args.paths}
        for rel, state in states.items():
            if state != 'in-sync' and (not wanted or rel in wanted):
                show_diff(rel)
        return 0

    if args.command == 'deploy':
        pending = sorted((rel for rel, s in states.items() if s == 'pending'), key=write_order)
        drift = [rel for rel, s in states.items() if s == 'drift']
        unselected = []
        if args.only:
            selected = set()
            for raw in args.only:
                # abspath, not resolve(): a symlink is named as a symlink.
                path = Path(os.path.abspath(HOME / raw))
                try:
                    rel = path.relative_to(HOME)
                except ValueError:
                    rel = None
                if rel not in states:
                    print(f'not a tracked path: {raw}', file=sys.stderr)
                    return 2
                selected.add(rel)
            unselected = [rel for rel in pending if rel not in selected]
            pending = [rel for rel in pending if rel in selected]
            drift = [rel for rel in drift if rel in selected]
            states = {rel: s for rel, s in states.items() if s != 'held' or rel in selected}
        # New files (before the writes): a new QML type needs a fresh shell, not a reload.
        created = {rel for rel in pending if not ((HOME / rel).exists() or (HOME / rel).is_symlink())}
        for rel in pending:
            print(('write  ' if args.apply else 'would write  ') + str(rel))
            if args.apply:
                copy_entry(TREE / rel, HOME / rel, mode=0o600 if rel in PRIVATE_FILES else None)
                manifest[str(rel)] = fingerprint(HOME / rel)
        for rel in unselected:
            print(f'SKIP not selected (--only): {rel}')
        for rel in drift:
            print(f'SKIP drift (edited outside git; adopt or discard first): {rel}')
        held = load_held()
        for rel, state in states.items():
            if state == 'held':
                print(f'SKIP held ({held_reason(held.get(rel))}; `adopt` makes it permanent): {rel}')
        steps = plan(pending, created)
        failed = False
        if args.apply:
            save_manifest(manifest)
            failed = not refresh(steps, args.no_restart)
            if gtk_style_changed(pending):
                print(GTK_RESTART_NOTE)
            if hyprland_lua_changed(pending):
                print(HYPRLAND_RELOAD_NOTE)
            if notes_app_changed(pending):
                print(NOTES_RESTART_NOTE)
        elif pending:
            describe(steps, args.no_restart)
            if gtk_style_changed(pending):
                print('would remind you to restart GTK programs (xdg-desktop-portal-gtk, thunar.service)')
            if hyprland_lua_changed(pending):
                print('would remind you to run `hyprctl reload` for the new Hyprland Lua')
            if notes_app_changed(pending):
                print('would remind you to restart goose-notes.service (the open Notes app keeps the old code)')
            print('dry run; re-run with --apply')
        # A program left behind outranks drift: the shell may be on old files, or down.
        return 3 if failed else 1 if drift else 0

    if args.command == 'adopt':
        targets = [rel for rel, s in states.items() if s == 'drift'] if args.all_drift else []
        retired = []
        for raw in args.paths:
            # abspath, not resolve(): a symlink is adopted as a symlink.
            rel = Path(os.path.abspath(os.path.expanduser(raw))).relative_to(HOME)
            live = HOME / rel
            if live.is_dir() and not live.is_symlink():
                targets += [p.relative_to(HOME) for p in sorted(live.rglob('*'))
                            if (p.is_file() or p.is_symlink()) and '__pycache__' not in p.parts]
            elif live.is_file() or live.is_symlink():
                targets.append(rel)
            elif (TREE / rel).is_file() or (TREE / rel).is_symlink():
                # Tracked but gone live: that is what a turned-off link or entry looks like.
                # Adopting it means the repo drops it too, which is how a hold becomes permanent.
                retired.append(rel)
            else:
                print(f'not a live file or directory: {rel}', file=sys.stderr)
                return 2
        for rel in retired:
            (TREE / rel).unlink()
            manifest.pop(str(rel), None)
            print(f'removed {rel} from the repo (review and commit)')
        for rel in targets:
            copy_entry(HOME / rel, TREE / rel)
            manifest[str(rel)] = fingerprint(HOME / rel)
            print(f'adopted {rel}')
        save_manifest(manifest)
        if targets or retired:
            print('review with `git -C %s diff` and commit' % REPO)
        return 0
    return 2


if __name__ == '__main__':
    sys.exit(main())
