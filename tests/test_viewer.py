"""The image viewer (home/.local/lib/goose-viewer), the resident, under a real Quickshell, offscreen.

Every scenario runs a private world: a short 0700 runtime folder, a scratch HOME and XDG_STATE_HOME, no
display, no Wayland, no Hyprland, no session bus (tests/notify_support.py's stripped environment). The
viewer runs straight from the repo (its `style` link reaches the repo's kit, never the deployed one) and
is driven with `quickshell ipc --pid <its own pid> call viewer ...`. The helper is a fake goose-view
(GOOSE_VIEW_HELPER) that works on a scratch folder of tiny PNGs: it lists them, moves them to a fake Trash
and back, renames them, and logs every call. Nothing of the live session is reachable: no live
goose-view, no real Trash, no window on a real screen, no clipboard.

  StartTest     starts with no window, writes its pid file, refuses a bad open and stays hidden, hides again
  OpenTest      one path lists its folder (sorted, the photo's own place), several paths are the list and
                scan nothing, the window is titled "<name> - Viewer", a changed sort lists again
  TrashTest     Del moves to the next photo and Undo (also Ctrl+Z's action) brings the photo back and
                returns to it; the last photo steps back; a refusal is said and changes nothing
  GridTest      g opens the grid, Esc leaves it, a selection is trashed with one toast and undone with one Undo
  RenameTest    a rename follows the file; a name that exists or is invalid shows the reason and keeps the file
  SettingsTest  the background is saved in 0600 settings.json and comes back after a restart
  NoHelperTest  a missing helper does not break the viewer: copy says it could not
  EditTest      Crop and Mark up: both doors in and out, the pictures that can't be edited, nothing navigates while
                editing, the status object, Cancel with and without changes, Save copy and Overwrite (the spec the
                helper gets, the overlay PNG, the shown copy, Undo), a refusal stays in the editor
  SendTest      Send to: the three doors (right-click menu, toolbar, grid), the helper argv each row sends for the photo and
                for a selection, rows that can't work stay dimmed with their reason, the Gaggle sheet (list, search, pick,
                message, Send / Cancel / Esc, the toasts, a partial failure, Gaggle down) and a long send beside other calls

    python3 -m unittest tests.test_viewer -v
Skipped without Quickshell.
"""
import json
import os
from pathlib import Path
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import notify_support as ns

ROOT = ns.ROOT
VIEWER = ROOT / 'home/.local/lib/goose-viewer'
NEEDS = unittest.skipUnless(ns.QUICKSHELL, 'needs quickshell')
# Warnings that come with running offscreen without a session bus, not with a fault.
HARMLESS = ('HYPRLAND_INSTANCE_SIGNATURE', 'does not support setting window masks', 'DBUS_SESSION_BUS_ADDRESS',
            'org.freedesktop.portal', 'Could not connect', 'dbus')

# A stand-in for goose-view: the same commands and JSON, on a scratch folder. It logs each call (one JSON
# list per line) to $FAKE_VIEW_STATE/calls.log and keeps its fake Trash in $FAKE_VIEW_STATE/trash.
FAKE_HELPER = '''#!/usr/bin/python3
import json, os, sys, hashlib, time

state = os.environ["FAKE_VIEW_STATE"]
args = sys.argv[1:]
# Like the real goose-view: its helper commands are `goose-view helper CMD ...`. Anything else would OPEN the
# arguments as files (that is how the viewer once re-opened a photo it had just opened, without end), so the
# fake logs it as a STRAY and fails.
if not args or args[0] != "helper":
    with open(os.path.join(state, "stray.log"), "a") as log:
        log.write(json.dumps(args) + "\\n")
    sys.stderr.write("would open " + " ".join(args) + "\\n")
    sys.exit(1)
args = args[1:]
with open(os.path.join(state, "calls.log"), "a") as log:
    log.write(json.dumps(args) + "\\n")

def out(data):
    sys.stdout.write(json.dumps(data) + "\\n")
    sys.exit(0)

def refuse(message, code=2):
    sys.stderr.write(message + "\\n")
    sys.exit(code)

IMAGES = (".png", ".jpg", ".jpeg", ".gif", ".webp")
cmd = args[0] if args else ""
if cmd == "list":
    # list-delay (seconds) makes the answer late, list-override.json (a whole answer) makes it say something else
    if os.path.exists(os.path.join(state, "list-delay")):
        time.sleep(float(open(os.path.join(state, "list-delay")).read()))
    if os.path.exists(os.path.join(state, "list-override.json")):
        out(json.load(open(os.path.join(state, "list-override.json"))))
    path = args[1]
    folder = os.path.dirname(path)
    names = sorted(n for n in os.listdir(folder) if n.lower().endswith(IMAGES))
    paths = [os.path.join(folder, n) for n in names]
    if path not in paths:
        refuse("not found")
    out({"paths": paths, "index": paths.index(path)})
elif cmd == "info":
    path = args[1]
    if not os.path.exists(path):
        refuse("not found")
    out({"width": 8, "height": 8, "bytes": os.path.getsize(path), "mime": "image/png",
         "taken": "2026:11:08 17:42:10", "camera": "Fake Cam"})
elif cmd in ("copy-image", "copy-path", "copy-file", "copy-for-files", "show-in-folder"):
    out({"ok": True})
elif cmd == "trash":
    path = args[1]
    if not os.path.exists(path):
        refuse("not found")
    if os.path.basename(path).startswith("locked"):
        refuse("It is protected")
    if "--expect" in args:
        info = os.stat(path)
        if args[args.index("--expect") + 1] != "%d,%d" % (info.st_size, info.st_mtime_ns):
            refuse("That file was changed after it was saved, so it was left alone.")
    token = hashlib.sha1((path + str(len(os.listdir(os.path.join(state, "trash"))))).encode()).hexdigest()[:16]
    folder = os.path.join(state, "trash", token)
    os.makedirs(folder)
    os.rename(path, os.path.join(folder, "file"))
    with open(os.path.join(folder, "origin"), "w") as origin:
        origin.write(path)
    out({"token": token})
elif cmd == "untrash":
    folder = os.path.join(state, "trash", args[1])
    if not os.path.isdir(folder):
        refuse("not in the Trash")
    origin = open(os.path.join(folder, "origin")).read()
    if "--check" in args:
        out({"path": origin, "check": True})
    refuses = os.path.join(state, "untrash-refuses")
    if os.path.exists(refuses) and open(refuses).read() == args[1]:
        refuse("A file with that name is already there")
    os.rename(os.path.join(folder, "file"), origin)
    out({"path": origin})
elif cmd == "rename":
    path, name = args[1], args[2]
    if "/" in name or not name.strip():
        refuse("That is not a file name")
    target = os.path.join(os.path.dirname(path), name)
    if os.path.exists(target):
        refuse("A file named " + name + " already exists")
    os.rename(path, target)
    out({"path": target})
elif cmd == "save-edit":
    # The real one does the pixels; this one records the spec (specs.log), keeps the overlay it was handed (the real
    # helper deletes it) under overlays/, and writes a picture of the size the spec asks for.
    spec = json.loads(args[1])
    with open(os.path.join(state, "specs.log"), "a") as log:
        log.write(json.dumps(spec) + "\\n")
    src = spec["source"]
    if not os.path.exists(src):
        refuse("not found")
    if os.path.basename(src).startswith("locked"):
        refuse("It is protected")
    stem, ext = os.path.splitext(os.path.basename(src))
    folder = os.path.dirname(src)
    size = (0, 0)
    img = None
    try:
        from PIL import Image
        turns = getattr(Image, "Transpose", Image)
        img = Image.open(src).convert("RGBA")
        for _ in range(spec["quarter"]):
            img = img.transpose(turns.ROTATE_270)
        if spec["flip"]:
            img = img.transpose(turns.FLIP_LEFT_RIGHT)
        c = spec["crop"]
        if c:
            img = img.crop((c["x"], c["y"], c["x"] + c["w"], c["y"] + c["h"]))
        size = img.size
        if ext.lower() in (".jpg", ".jpeg"):
            img = img.convert("RGB")
    except ImportError:
        pass
    overlay = spec.get("overlay")
    if overlay:
        os.makedirs(os.path.join(state, "overlays"), exist_ok=True)
        os.replace(overlay, os.path.join(state, "overlays", os.path.basename(overlay)))
    result = {"mode": spec["mode"], "width": size[0], "height": size[1]}
    if spec["mode"] == "overwrite":
        token = hashlib.sha1((src + str(len(os.listdir(os.path.join(state, "trash"))))).encode()).hexdigest()[:16]
        held = os.path.join(state, "trash", token)
        os.makedirs(held)
        os.rename(src, os.path.join(held, "file"))
        with open(os.path.join(held, "origin"), "w") as origin:
            origin.write(src)
        target = src
        result["token"] = token
    else:
        target = os.path.join(folder, stem + "-edited" + ext)
        n = 2
        while os.path.exists(target):
            target = os.path.join(folder, "%s-edited-%d%s" % (stem, n, ext))
            n += 1
    if img is not None:
        img.save(target)
    else:
        open(target, "wb").write(b"edited")
    result["path"] = target
    info = os.stat(target)
    result["stamp"] = "%d,%d" % (info.st_size, info.st_mtime_ns)
    out(result)
elif cmd == "send-targets":
    # send-targets.json (a whole answer) says what can be reached; the default is everything
    if os.path.exists(os.path.join(state, "send-targets.json")):
        out(json.load(open(os.path.join(state, "send-targets.json"))))
    out({"phone": {"name": "Galaxy S22"}, "gaggle": True, "email": True})
elif cmd == "gaggle-chats":
    if os.path.exists(os.path.join(state, "chats-delay")):
        time.sleep(float(open(os.path.join(state, "chats-delay")).read()))
    if os.path.exists(os.path.join(state, "gaggle-down")):
        refuse("Gaggle isn't running.")
    if os.path.exists(os.path.join(state, "chats.json")):
        out({"chats": json.load(open(os.path.join(state, "chats.json")))})
    out({"chats": [
        {"id": "p3", "name": "Ana Mar\u00eda", "kind": "person", "networks": ["whatsapp"], "last_at": "2026-11-20T09:14:05Z", "unread": 0},
        {"id": "c7", "name": "Book club", "kind": "group", "networks": ["whatsapp", "telegram"], "last_at": "2026-11-19T20:01:00Z", "unread": 2},
        {"id": "p9", "name": "Jos\u00e9 Luis", "kind": "person", "networks": ["telegram"], "last_at": "2026-11-01T08:00:00Z", "unread": 0}]})
elif cmd == "gaggle-send":
    # gaggle-delay (seconds) makes the send slow; gaggle-send-result "partial" makes it fail after one photo
    rest = args[2:]
    if rest[:1] == ["--text"]:
        rest = rest[2:]
    if os.path.exists(os.path.join(state, "gaggle-delay")):
        time.sleep(float(open(os.path.join(state, "gaggle-delay")).read()))
    result = open(os.path.join(state, "gaggle-send-result")).read() if os.path.exists(os.path.join(state, "gaggle-send-result")) else ""
    if result == "partial":
        refuse("Sent 1 of %d. WhatsApp did not accept it." % len(rest))
    if result == "queued":              # the network had not answered when the wait ended
        out({"sent": 0, "queued": len(rest), "total": len(rest)})
    if result == "mixed":
        out({"sent": len(rest) - 1, "queued": 1, "total": len(rest)})
    if result == "unconfirmed":
        refuse("Gaggle didn't confirm the send. Check the chat before sending again.")
    out({"sent": len(rest), "total": len(rest)})
elif cmd == "phone-send":
    if os.path.exists(os.path.join(state, "phone-delay")):
        time.sleep(float(open(os.path.join(state, "phone-delay")).read()))
    if os.path.exists(os.path.join(state, "phone-send-unconfirmed")):
        refuse("Your phone didn't confirm in time. The files may still arrive.", 1)
    if os.path.exists(os.path.join(state, "phone-send-refuses")):
        refuse("Your phone isn't connected. Open KDE Connect on the phone, then try again.")
    out({"sent": len(args) - 1})
elif cmd == "email":
    out({"started": True})
elif cmd == "apps":
    out({"apps": [{"id": "swayimg.desktop", "name": "Swayimg", "icon": "image"}]})
elif cmd == "open-with":
    out({"ok": True})
else:
    refuse("unknown command", 1)
'''


class Rig:
    """The private world and the one resident in it."""

    def __init__(self):
        self.work = Path(tempfile.mkdtemp(prefix='viewer-', dir='/tmp'))
        # Quickshell's socket path is limited to 108 bytes: a short runtime folder, mode 0700.
        self.runtime = Path(tempfile.mkdtemp(prefix='gv-rt-', dir='/tmp'))
        os.chmod(self.runtime, 0o700)
        self.home = self.work / 'home'
        self.home.mkdir()
        self.photos = self.work / 'photos'
        self.photos.mkdir()
        self.state = self.work / 'fake'
        (self.state / 'trash').mkdir(parents=True)
        self.helper = self.work / 'goose-view'
        self.helper.write_text(FAKE_HELPER)
        self.helper.chmod(0o755)
        self.children = []
        self.logs = []
        self.starts = 0

    def photo(self, name, shade=120):
        path = self.photos / name
        ns.write_png(path, 8, lambda x, y: (shade, 90, 60, 255))
        return str(path)

    def gif(self, name, frames=3):
        """A small animated GIF (it fits the window, like the one that looped the viewer)."""
        from PIL import Image
        path = self.photos / name
        images = [Image.new('RGB', (16, 16), (40 * i + 20, 90, 60)) for i in range(frames)]
        images[0].save(path, save_all=True, append_images=images[1:], duration=40, loop=0)
        return str(path)

    def picture(self, name, width, height, colour=(40, 90, 60)):
        """A plain picture of any size and format PIL writes (the 8 px photos are too small to crop)."""
        from PIL import Image
        path = self.photos / name
        Image.new('RGB', (width, height), colour).save(path)
        return str(path)

    def specs(self):
        """The save-edit specs the fake helper was given, oldest first."""
        try:
            return [json.loads(line) for line in (self.state / 'specs.log').read_text().splitlines()]
        except OSError:
            return []

    def photos_named(self, *names):
        return [self.photo(name, 60 + 30 * i) for i, name in enumerate(names)]

    def env(self, **extra):
        env = ns.environment(self.runtime, self.home, 'unix:path=%s/no-bus' % self.runtime, FAKE_VIEW_STATE=str(self.state),
                             GOOSE_VIEW_HELPER=str(self.helper))
        env.update(extra)
        return env

    def start(self, **extra):
        self.starts += 1
        log = open(self.work / ('quickshell.log' if self.starts == 1 else 'quickshell.log.%d' % self.starts), 'w')
        self.logs.append(log)
        child = subprocess.Popen([ns.QUICKSHELL, '--no-color', '-p', str(VIEWER)], env=self.env(**extra), stdout=log,
                                 stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
        self.children.append(child)
        return Viewer(self, child, log.name)

    def calls(self):
        try:
            return [json.loads(line) for line in (self.state / 'calls.log').read_text().splitlines()]
        except OSError:
            return []

    def strays(self):
        """Calls the fake got without the word `helper` (the real goose-view would have opened them)."""
        try:
            return [json.loads(line) for line in (self.state / 'stray.log').read_text().splitlines()]
        except OSError:
            return []

    def close(self):
        for child in reversed(self.children):
            if child.poll() is None:
                child.kill()
                child.wait()
        for log in self.logs:
            log.close()
        shutil.rmtree(self.runtime, ignore_errors=True)
        shutil.rmtree(self.work, ignore_errors=True)


class Viewer:
    """One running resident, addressed by pid."""

    def __init__(self, rig, child, log):
        self.rig, self.child, self.log_path = rig, child, log
        self.pid = child.pid

    def ipc(self, function, *args, timeout=10):
        result = subprocess.run([ns.QUICKSHELL, 'ipc', '--pid', str(self.pid), 'call', 'viewer', function, *map(str, args)],
                                env=self.rig.env(), capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL)
        return (result.stdout + result.stderr).strip()

    def status(self):
        return json.loads(self.ipc('status'))

    def ready(self, seconds=20):
        def answered():
            try:
                return self.status()['folderReady']
            except (ValueError, KeyError, subprocess.SubprocessError):
                return False
        return bool(ns.wait_for(answered, seconds, 0.2))

    def until(self, check, seconds=8, message=''):
        """Waits until check(status) is true; returns that status, or fails with the last one."""
        def seen():
            try:
                status = self.status()
            except (ValueError, subprocess.SubprocessError):
                return None
            return status if check(status) else None
        status = ns.wait_for(seen, seconds, 0.1)
        if status is None:
            raise AssertionError('%s; last status %s' % (message or 'never happened', self.status()))
        return status

    def open(self, paths, index=0):
        return self.ipc('open', json.dumps({'paths': paths, 'index': index}))

    def act(self, name, arg=None):
        return self.ipc('act', name) if arg is None else self.ipc('actArg', name, arg)

    def log(self):
        return Path(self.log_path).read_text(errors='replace')

    def stop(self):
        if self.child.poll() is None:
            self.child.kill()
            self.child.wait()


def bad_lines(log, allowed=()):
    return [line.strip() for line in log.splitlines()
            if any(word in line for word in ns.BAD_OUTPUT) and not any(text in line for text in HARMLESS + tuple(allowed))]


@NEEDS
class ViewerCase(unittest.TestCase):
    """A fresh resident per test, with three photos in a folder."""
    allowed_log = ()        # log text a test provokes on purpose (a file that is not a picture)

    def setUp(self):
        self.rig = Rig()
        self.addCleanup(self.rig.close)
        self.names = ('a.png', 'b.png', 'c.png')
        self.paths = self.rig.photos_named(*self.names)
        self.viewer = self.rig.start()
        if not self.viewer.ready():
            self.fail('the viewer did not start:\n' + self.viewer.log())
        self.addCleanup(self.check_log)

    def check_log(self):
        self.viewer.stop()
        self.assertEqual(bad_lines(self.viewer.log(), self.allowed_log), [])
        self.assertEqual(self.rig.strays(), [], 'the viewer ran its helper without the word `helper` (goose-view would have opened the files)')

    def open_folder(self, at=1):
        self.assertEqual(self.viewer.open([self.paths[at]]), 'ok')
        return self.viewer.until(lambda s: s['visible'] and s['count'] == len(self.names) and s['path'] == self.paths[at],
                                 message='the folder did not list')


class StartTest(ViewerCase):
    def test_it_starts_with_no_window(self):
        status = self.viewer.status()
        self.assertEqual((status['visible'], status['count'], status['path'], status['mode']), (False, 0, '', 'view'))
        self.assertEqual(self.rig.calls(), [], 'it asks the helper for nothing until it is told to open')

    def test_the_pid_file_names_the_instance_in_a_private_folder(self):
        folder = self.rig.runtime / 'goose-viewer'
        self.assertEqual((folder / 'viewer.pid').read_text().splitlines(), [str(self.viewer.pid), 'viewer'])
        self.assertEqual(stat.S_IMODE(folder.stat().st_mode), 0o700)
        self.assertEqual(self.viewer.status()['pid'], self.viewer.pid)

    def test_a_bad_open_is_refused_and_no_window_appears(self):
        for payload in ('nope', '{"paths": "x"}', '[1]', '{"paths": []}', '{"paths": ["relative.png"]}', '{"paths": ["/a.png"], "index": 4}'):
            self.assertEqual(self.viewer.ipc('open', payload), 'invalid', payload)
        status = self.viewer.status()
        self.assertEqual((status['visible'], status['count']), (False, 0))

    def test_hide_closes_the_window_and_the_next_open_maps_it_again(self):
        self.open_folder()
        self.assertEqual(self.viewer.ipc('hide'), 'ok')
        self.viewer.until(lambda s: not s['visible'], message='still visible after hide')
        self.assertEqual(self.viewer.open(self.paths, 2), 'ok')
        status = self.viewer.until(lambda s: s['visible'] and s['index'] == 2, message='did not map again')
        self.assertEqual(status['path'], self.paths[2])

    def test_escape_and_q_close_the_window(self):
        self.open_folder()
        self.assertEqual(self.viewer.act('escape'), 'ok')
        self.viewer.until(lambda s: not s['visible'], message='Esc did not close the window')
        self.open_folder()
        self.assertEqual(self.viewer.act('hide'), 'ok')
        self.viewer.until(lambda s: not s['visible'], message='q did not close the window')

    def test_an_unknown_action_is_named_unknown(self):
        self.assertEqual(self.viewer.act('nonsense'), 'unknown')


class OpenTest(ViewerCase):
    def test_one_path_lists_its_folder_and_keeps_its_place(self):
        status = self.open_folder(1)
        self.assertEqual((status['index'], status['count'], status['mode']), (1, 3, 'view'))
        self.assertIn(['list', self.paths[1], '--sort', 'date'], self.rig.calls())
        self.assertEqual(status['title'], 'b.png — Viewer')

    def test_several_paths_are_the_list_and_scan_no_folder(self):
        self.assertEqual(self.viewer.open(self.paths[:2], 1), 'ok')
        status = self.viewer.until(lambda s: s['visible'] and s['path'] == self.paths[1], message='did not open')
        self.assertEqual((status['count'], status['index'], status['explicit']), (2, 1, True))
        time.sleep(0.5)
        self.assertEqual([call for call in self.rig.calls() if call[0] == 'list'], [])

    def test_stepping_goes_along_the_list_and_stops_at_the_ends(self):
        self.open_folder(0)
        self.viewer.act('next')
        self.viewer.until(lambda s: s['index'] == 1, message='next')
        self.viewer.act('last')
        self.viewer.until(lambda s: s['index'] == 2, message='last')
        self.viewer.act('next')
        time.sleep(0.3)
        self.assertEqual(self.viewer.status()['index'], 2)
        self.viewer.act('first')
        self.viewer.until(lambda s: s['index'] == 0, message='first')
        self.viewer.act('prev')
        time.sleep(0.3)
        self.assertEqual(self.viewer.status()['index'], 0)

    def test_the_photo_is_shown_fit_and_the_view_state_is_kept_per_photo(self):
        self.open_folder(0)
        status = self.viewer.until(lambda s: s['loaded'], message='the photo did not decode')
        self.assertEqual((status['view'], status['quarter'], status['flipped']), ('fit', 0, False))
        self.viewer.act('rotateRight')
        self.viewer.act('flip')
        status = self.viewer.until(lambda s: s['quarter'] == 1 and s['flipped'], message='rotate and flip')
        self.assertEqual(status['view'], 'fit')
        self.viewer.act('next')
        status = self.viewer.until(lambda s: s['index'] == 1, message='next')
        self.assertEqual((status['quarter'], status['flipped'], status['view']), (0, False, 'fit'), 'a new photo starts fresh')

    def test_zoom_actions_change_the_zoom_and_fit_returns(self):
        self.open_folder(0)
        self.viewer.until(lambda s: s['loaded'], message='the photo did not decode')
        self.viewer.act('actual')
        status = self.viewer.until(lambda s: s['view'] == 'actual', message='real size')
        self.assertEqual(status['zoom'], 100)
        self.viewer.act('setPercent', '400')
        status = self.viewer.until(lambda s: s['zoom'] == 400, message='typed zoom')
        self.assertEqual(status['view'], 'zoom')
        self.viewer.act('fit')
        self.viewer.until(lambda s: s['view'] == 'fit', message='fit')

    def test_the_sort_is_remembered_and_lists_again(self):
        self.open_folder(1)
        self.assertEqual(self.viewer.act('sort', 'name'), 'ok')
        status = self.viewer.until(lambda s: s['sort'] == 'name', message='sort')
        self.assertEqual(status['path'], self.paths[1], 'the photo on screen stays')
        self.viewer.until(lambda s: ['list', self.paths[1], '--sort', 'name'] in self.rig.calls() or False, message='listed again')

    def test_info_and_the_background_cycle_are_state_the_status_reports(self):
        self.open_folder(0)
        self.viewer.act('info')
        status = self.viewer.until(lambda s: s['info'] and s['infoLoaded'], message='info')
        self.viewer.act('background')
        self.viewer.until(lambda s: s['background'] == 'light', message='light')
        self.viewer.act('background')
        self.viewer.until(lambda s: s['background'] == 'checker', message='checker')
        self.viewer.act('background')
        self.viewer.until(lambda s: s['background'] == 'dark', message='dark')

    def test_controls_start_shown_and_never_hide_on_their_own(self):
        self.open_folder(0)
        self.assertTrue(self.viewer.status()['controls'])
        time.sleep(2.2)         # the old idle timer was 1.5 s
        self.assertTrue(self.viewer.status()['controls'], 'no idle auto-hide any more')

    def test_one_click_on_the_picture_toggles_the_controls(self):
        self.open_folder(0)
        self.viewer.act('stageTap')
        self.viewer.until(lambda s: not s['controls'] and not s['controlsWanted'], message='click hides')
        self.viewer.act('stageTap')
        self.viewer.until(lambda s: s['controls'] and s['controlsWanted'], message='click shows')

    def test_a_double_click_is_fit_and_actual_and_leaves_the_controls(self):
        self.open_folder(0)
        self.assertEqual(self.viewer.status()['view'], 'fit')
        self.viewer.act('stageDoubleTap')
        self.viewer.until(lambda s: s['view'] == 'actual', message='double click -> 1:1')
        self.assertTrue(self.viewer.status()['controls'], 'a double click does not toggle')
        self.viewer.act('stageDoubleTap')
        self.viewer.until(lambda s: s['view'] == 'fit', message='double click -> fit')
        self.assertTrue(self.viewer.status()['controls'])
        self.viewer.act('toggleControls')
        self.viewer.until(lambda s: not s['controls'], message='hide')
        self.viewer.act('stageDoubleTap')
        self.viewer.until(lambda s: s['view'] == 'actual', message='double click -> 1:1, hidden')
        self.assertFalse(self.viewer.status()['controls'], 'hidden stays hidden')

    def test_movement_and_zoom_never_show_hidden_controls(self):
        self.open_folder(0)
        self.viewer.act('toggleControls')
        self.viewer.until(lambda s: not s['controls'], message='hide')
        # The pointer is parked at the window's corner offscreen (on the top bar's place); zoom keys, stepping
        # and a wait must not bring the controls back.
        self.viewer.act('zoomIn')
        self.viewer.act('next')
        self.viewer.act('zoomOut')
        time.sleep(1.0)
        self.assertFalse(self.viewer.status()['controls'])

    def test_the_button_and_t_toggle_the_controls_and_keys_keep_working_hidden(self):
        self.open_folder(0)
        self.viewer.act('toggleControls')       # what the top bar's button and the t key both end in
        self.viewer.until(lambda s: not s['controls'], message='hidden')
        self.assertEqual(self.viewer.act('next'), 'ok')
        self.viewer.until(lambda s: s['index'] == 1, message='next while hidden')
        self.viewer.act('info')
        status = self.viewer.until(lambda s: s['info'] and s['infoLoaded'], message='info')
        self.assertFalse(status['controls'], 'the info panel does not bring the controls back')
        self.viewer.act('info')
        self.viewer.act('toggleControls')
        self.viewer.until(lambda s: s['controls'], message='shown again')

    def test_a_click_on_a_control_does_not_toggle(self):
        self.open_folder(0)
        self.viewer.act('stageTap', 'toolbar')
        self.viewer.act('stageTap', 'topBar')
        self.viewer.act('stageTap', 'strip')
        self.viewer.act('zoomIn')               # the toolbar button's own action
        time.sleep(0.5)
        self.assertTrue(self.viewer.status()['controls'], 'clicks that land on the controls leave them alone')

    def test_rename_shows_the_top_bar_even_when_hidden(self):
        self.open_folder(0)
        self.viewer.act('toggleControls')
        self.viewer.until(lambda s: not s['controls'], message='hidden')
        self.viewer.act('rename')
        self.viewer.until(lambda s: s['renaming'] and s['controls'], message='rename forces the controls')
        self.viewer.act('escape')
        self.viewer.until(lambda s: not s['renaming'] and not s['controls'], message='back to hidden')

    def test_copy_and_open_with_go_through_the_helper(self):
        self.open_folder(0)
        self.viewer.act('copyImage')
        self.viewer.until(lambda s: s['toast'] == 'Copied image' and s['toastTone'] == 'success', message='copy image')
        self.viewer.act('copyPath')
        self.viewer.until(lambda s: s['toast'] == 'Copied path', message='copy path')
        self.viewer.act('openWith', 'swayimg.desktop')
        self.viewer.until(lambda s: ['open-with', 'swayimg.desktop', self.paths[0]] in self.rig.calls() or False, message='open with')
        self.assertIn(['copy-image', self.paths[0]], self.rig.calls())
        self.assertIn(['copy-path', self.paths[0]], self.rig.calls())


class LoopTest(ViewerCase):
    """2026-11-12: opening an animated GIF ran `goose-view list FILE --sort date` (no word `helper`), which
    OPENED the file again, which listed it again, many times a second; every open raised and focused the window and
    Hyprland warped the pointer to its centre each time. An open lists once, the count stays flat, the window is
    shown once, and the helper is always run as `helper CMD ...`."""

    def settle_after_open(self, path, seconds=3.0):
        self.assertEqual(self.viewer.open([path]), 'ok')
        self.viewer.until(lambda s: s['visible'] and s['path'] == path, message='did not open')
        flips = []
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            status = self.viewer.status()
            flips.append((status['visible'], status['path'], status['count']))
            time.sleep(0.1)
        return flips

    def check_flat(self, path):
        flips = self.settle_after_open(path)
        lists = [call for call in self.rig.calls() if call[0] == 'list']
        self.assertEqual(lists, [['list', path, '--sort', 'date']], 'exactly one list per open')
        self.assertEqual(len(set(flips[5:])), 1, 'visible, path and count stay put: %s' % sorted(set(flips)))
        status = self.viewer.status()
        self.assertTrue(status['visible'])
        self.assertEqual((status['opens'], status['shows'], status['openRepeats'], status['listCalls']), (1, 1, 0, 1))
        self.assertEqual(status['helperTripped'], 0)
        # Still one list a moment later: nothing re-lists on its own.
        time.sleep(0.5)
        self.assertEqual(len([call for call in self.rig.calls() if call[0] == 'list']), 1)
        self.assertEqual(self.rig.strays(), [])

    def test_opening_a_gif_lists_once_and_stays_flat(self):
        gif = self.rig.gif('let-me-in.gif')
        self.check_flat(gif)

    def test_opening_a_png_lists_once_and_stays_flat(self):
        self.check_flat(self.paths[1])

    def test_the_same_open_again_is_swallowed(self):
        gif = self.rig.gif('x.gif')
        self.settle_after_open(gif, 0.5)
        for _ in range(5):
            self.assertEqual(self.viewer.open([gif]), 'ok')
        time.sleep(0.5)
        status = self.viewer.status()
        self.assertEqual((status['opens'], status['shows'], status['openRepeats'], status['listCalls']), (1, 1, 5, 1))
        self.assertEqual(len([call for call in self.rig.calls() if call[0] == 'list']), 1)

    def test_another_photo_opens_and_lists_its_own_folder_once(self):
        gif = self.rig.gif('x.gif')
        self.settle_after_open(gif, 0.5)
        self.assertEqual(self.viewer.open([self.paths[0]]), 'ok')
        status = self.viewer.until(lambda s: s['path'] == self.paths[0] and s['count'] == 4, message='second open')
        self.assertEqual((status['opens'], status['shows']), (2, 2))
        time.sleep(0.5)
        self.assertEqual(len([call for call in self.rig.calls() if call[0] == 'list']), 2)

    def test_a_sort_change_lists_once_more(self):
        self.settle_after_open(self.paths[0], 0.5)
        self.viewer.act('sort', 'name')
        self.viewer.until(lambda s: s['sort'] == 'name' and s['listCalls'] == 2, message='sort')
        time.sleep(0.5)
        self.assertEqual(len([call for call in self.rig.calls() if call[0] == 'list']), 2)

    def test_the_helper_breaker_stops_a_runaway(self):
        # Many calls in a burst: those beyond the breaker's limit are refused, not forked.
        self.open_folder(0)
        for _ in range(60):
            self.viewer.act('copyPath')
        time.sleep(1.0)
        status = self.viewer.status()
        self.assertGreater(status['helperTripped'], 0)
        self.assertLess(len(self.rig.calls()), 60, 'some of the 60 were refused, not run')

    def test_there_is_one_window_in_the_resident(self):
        text = (VIEWER / 'shell.qml').read_text()
        self.assertEqual(text.count('FloatingWindow {'), 1)
        self.assertEqual(text.count('PanelWindow'), 0)
        for name in os.listdir(VIEWER):
            if name.endswith('.qml') and name != 'shell.qml':
                self.assertNotRegex((VIEWER / name).read_text(), r'FloatingWindow\s*\{', name)

    def test_nothing_but_the_open_handler_shows_the_window(self):
        sources = {name: (VIEWER / name).read_text() for name in os.listdir(VIEWER) if name.endswith('.qml')}
        self.assertEqual(sources['Viewer.qml'].count('showRequested();'), 1)
        self.assertEqual(sources['shell.qml'].count('window.visible = true'), 1)
        self.assertNotIn('requestActivate', ''.join(sources.values()))
        body = sources['Viewer.qml']
        open_handler = body[body.index('function openFromIpc'):body.index('function openPaths')]
        self.assertIn('showRequested();', open_handler)

    def test_the_helper_is_always_run_with_the_word_helper(self):
        self.assertIn('[program, "helper"].concat(args)', (VIEWER / 'Helper.qml').read_text())
        self.open_folder(1)
        self.viewer.act('info')
        self.viewer.until(lambda s: s['infoLoaded'], message='info')
        self.assertTrue(self.rig.calls())
        self.assertEqual(self.rig.strays(), [])


class TrashTest(ViewerCase):
    def trash_dir(self):
        return self.rig.state / 'trash'

    def test_trash_moves_on_to_the_next_photo_and_undo_brings_it_back(self):
        self.open_folder(1)
        self.assertEqual(self.viewer.act('trash'), 'ok')
        status = self.viewer.until(lambda s: s['count'] == 2, message='the photo did not leave the list')
        self.assertEqual((status['path'], status['index']), (self.paths[2], 1), 'the next photo slides into its place')
        self.assertEqual((status['undo'], status['toast']), (1, 'Moved b.png to Trash'))
        self.assertFalse(Path(self.paths[1]).exists())
        self.assertEqual(len(list(self.trash_dir().iterdir())), 1)
        self.assertEqual(self.viewer.act('undo'), 'ok')
        status = self.viewer.until(lambda s: s['count'] == 3, message='undo did not restore')
        self.assertEqual((status['path'], status['index'], status['undo']), (self.paths[1], 1, 0), 'and it returns to the photo')
        self.assertTrue(Path(self.paths[1]).exists())
        self.assertEqual(status['toast'], 'Restored b.png')

    def test_trashing_the_last_photo_steps_back(self):
        self.open_folder(2)
        self.viewer.act('trash')
        status = self.viewer.until(lambda s: s['count'] == 2, message='not trashed')
        self.assertEqual((status['path'], status['index']), (self.paths[1], 1))

    def test_trashing_every_photo_leaves_an_empty_viewer_and_undo_fills_it(self):
        self.open_folder(0)
        for expected in (2, 1, 0):
            self.viewer.act('trash')
            self.viewer.until(lambda s, expected=expected: s['count'] == expected, message='count %d' % expected)
        self.assertEqual(self.viewer.status()['path'], '')
        self.viewer.act('undo')
        status = self.viewer.until(lambda s: s['count'] == 1, message='undo of the last one')
        self.assertEqual(status['path'], self.paths[2])

    def test_a_refusal_is_said_and_nothing_changes(self):
        locked = self.rig.photo('locked.png')
        self.assertEqual(self.viewer.open([locked]), 'ok')
        self.viewer.until(lambda s: s['visible'] and s['path'] == locked and s['count'] == 4, message='did not list')
        self.viewer.act('trash')
        status = self.viewer.until(lambda s: s['toastTone'] == 'danger', message='no refusal shown')
        self.assertIn('It is protected', status['toast'])
        self.assertEqual((status['count'], status['undo']), (4, 0))
        self.assertTrue(Path(locked).exists())

    def test_undo_with_nothing_to_undo_does_nothing(self):
        self.open_folder(0)
        self.assertEqual(self.viewer.act('undo'), 'ok')
        time.sleep(0.3)
        self.assertEqual(self.viewer.status()['count'], 3)


class GridTest(ViewerCase):
    def test_g_opens_the_grid_and_escape_leaves_it_before_closing(self):
        self.open_folder(1)
        self.viewer.act('grid')
        self.viewer.until(lambda s: s['mode'] == 'grid', message='grid')
        self.assertTrue(self.viewer.status()['controls'])
        self.viewer.act('escape')
        status = self.viewer.until(lambda s: s['mode'] == 'view', message='Esc did not leave the grid')
        self.assertTrue(status['visible'], 'Esc left the grid, not the window')

    def test_opening_a_tile_shows_that_photo(self):
        self.open_folder(0)
        self.viewer.act('grid')
        self.viewer.act('gridRight')
        self.viewer.act('gridRight')
        self.viewer.act('gridOpen')
        status = self.viewer.until(lambda s: s['mode'] == 'view' and s['index'] == 2, message='open from the grid')
        self.assertEqual(status['path'], self.paths[2])

    def test_a_selection_is_trashed_with_one_undo(self):
        self.open_folder(0)
        self.viewer.act('grid')
        self.viewer.act('gridSelectAll')
        status = self.viewer.until(lambda s: s['selected'] == 3, message='select all')
        self.viewer.act('gridTrash')
        status = self.viewer.until(lambda s: s['count'] == 0, message='the selection was not trashed')
        self.assertEqual((status['undo'], status['toast']), (1, 'Moved 3 photos to Trash'), 'one toast, one Undo')
        self.viewer.act('undo')
        status = self.viewer.until(lambda s: s['count'] == 3, message='undo did not bring all back')
        self.assertEqual(status['undo'], 0)
        for path in self.paths:
            self.assertTrue(Path(path).exists(), path)

    def test_copying_a_selection_sends_all_its_files_in_one_call(self):
        self.open_folder(0)
        self.viewer.act('grid')
        self.viewer.act('gridSelectAll')
        self.viewer.until(lambda s: s['selected'] == 3, message='select all')
        self.viewer.act('gridCopy')
        status = self.viewer.until(lambda s: s['toast'] == 'Copied 3 files', message='copy of the selection')
        self.assertIn(['copy-file'] + self.paths, self.rig.calls())

    def test_copying_a_selection_for_files_sends_all_its_files_in_one_call(self):
        self.open_folder(0)
        self.viewer.act('grid')
        self.viewer.act('gridSelectAll')
        self.viewer.until(lambda s: s['selected'] == 3, message='select all')
        self.viewer.act('copySelectionForFiles')
        self.viewer.until(lambda s: s['toast'] == '3 files copied for Files', message='copy of the selection for Files')
        self.assertIn(['copy-for-files'] + self.paths, self.rig.calls())

    def test_the_menu_copy_for_files_sends_the_photo(self):
        self.open_folder(1)
        self.assertEqual(self.viewer.act('copyForFiles'), 'ok')
        self.viewer.until(lambda s: s['toast'] == 'Copied for Files', message='copy for Files')
        self.assertIn(['copy-for-files', self.paths[1]], self.rig.calls())


class SendTest(ViewerCase):
    """Send to: the three doors (the right-click menu, the toolbar's Send to, the grid's Send selected), what each row asks of
    the helper for the photo on screen and for a grid selection, the rows that can't work now, and the Gaggle sheet."""

    ANA = 'Ana María'

    def state_file(self, name, text=''):
        (self.rig.state / name).write_text(text)

    def targets(self, **answer):
        self.state_file('send-targets.json', json.dumps(answer))

    def calls_of(self, command):
        return [call for call in self.rig.calls() if call and call[0] == command]

    def open_menu(self):
        """The toolbar's Send to menu, once the helper has told what can be reached."""
        self.assertEqual(self.viewer.act('sendMenu'), 'ok')
        return self.viewer.until(lambda s: s['send']['menuOpen'] and s['send']['targets'] is not None, message='the Send to menu did not open')

    def open_sheet(self, act='sendGaggle'):
        self.assertEqual(self.viewer.act(act), 'ok')
        return self.viewer.until(lambda s: s['send']['sheetOpen'] and s['send']['loaded'], message='the Gaggle sheet did not open')

    # ---- The three doors

    def test_the_toolbar_door_opens_the_menu_and_asks_what_can_be_reached(self):
        self.open_folder(1)
        status = self.open_menu()
        self.assertEqual(status['send']['targets'], {'phone': {'name': 'Galaxy S22'}, 'gaggle': True, 'email': True})
        self.assertEqual([(row['kind'], row['text'], row['reason']) for row in status['send']['menuRows']],
                         [('gaggle', 'Gaggle conversation…', ''), ('phone', 'Your phone', ''), ('email', 'New email', '')])
        self.assertEqual(status['send']['menuRows'][1]['note'], 'Galaxy S22', 'a connected phone shows its name')
        self.assertEqual(len(self.calls_of('send-targets')), 1)

    def test_the_right_click_menu_door_has_the_same_rows(self):
        self.open_folder(1)
        self.assertEqual(self.viewer.act('contextMenu'), 'ok')
        status = self.viewer.until(lambda s: s['send']['contextMenuOpen'] and s['send']['targets'] is not None, message='the right-click menu did not open')
        self.assertEqual([row['kind'] for row in status['send']['contextMenuRows']], ['gaggle', 'phone', 'email'])
        self.assertEqual(status['send']['contextMenuRows'][0]['text'], 'Gaggle conversation…')

    def test_the_grid_door_opens_the_menu_for_the_selection(self):
        self.open_folder(0)
        self.viewer.act('grid')
        self.viewer.act('gridSelectAll')
        self.viewer.until(lambda s: s['mode'] == 'grid' and s['selected'] == 3, message='select all')
        self.assertEqual(self.viewer.act('gridSendMenu'), 'ok')
        self.viewer.until(lambda s: s['send']['menuOpen'] and s['send']['targets'] is not None, message='the Send selected menu did not open')
        self.assertEqual(self.viewer.act('sendMenu'), 'ok', 'the view door does nothing in the grid')

    def test_the_menu_is_refreshed_when_it_opens_but_not_on_every_open(self):
        self.open_folder(1)
        self.open_menu()
        self.assertEqual(self.viewer.act('sendMenu'), 'ok')
        self.assertEqual(self.viewer.act('contextMenu'), 'ok')
        time.sleep(0.5)
        self.assertEqual(len(self.calls_of('send-targets')), 1, 'asked again within a few seconds: the cached answer is used')

    # ---- The rows, for the photo on screen

    def test_your_phone_sends_the_photo_and_says_so(self):
        self.open_folder(1)
        self.open_menu()
        self.assertEqual(self.viewer.act('sendPhone'), 'ok')
        self.viewer.until(lambda s: s['toast'] == 'Sent to Galaxy S22' and s['toastTone'] == 'success', message='phone send toast')
        self.assertIn(['phone-send', self.paths[1]], self.rig.calls())

    def test_a_phone_that_refuses_is_said_in_goose_shares_words(self):
        self.open_folder(1)
        self.state_file('phone-send-refuses')
        self.assertEqual(self.viewer.act('sendPhone'), 'ok')
        status = self.viewer.until(lambda s: s['toastTone'] == 'danger', message='phone refusal')
        self.assertEqual(status['toast'], "Couldn't send to your phone: Your phone isn't connected. Open KDE Connect on the phone, then try again.")

    def test_new_email_hands_the_photo_to_the_helper(self):
        self.open_folder(2)
        self.assertEqual(self.viewer.act('sendEmail'), 'ok')
        self.viewer.until(lambda s: s['toast'] == 'Opening a new email', message='email toast')
        self.assertIn(['email', self.paths[2]], self.rig.calls())

    def test_gaggle_conversation_opens_the_sheet_with_the_photo(self):
        self.open_folder(1)
        status = self.open_sheet()
        self.assertEqual(status['send']['sources'], [self.paths[1]])
        self.assertEqual(self.calls_of('gaggle-chats'), [['gaggle-chats']])
        self.assertEqual(self.calls_of('gaggle-send'), [], 'opening the sheet sends nothing')

    # ---- The rows, for a grid selection

    def select_in_grid(self):
        self.open_folder(0)
        self.viewer.act('grid')
        self.viewer.until(lambda s: s['mode'] == 'grid', message='grid')
        self.viewer.act('gridSelectAll')
        self.viewer.until(lambda s: s['selected'] == 3, message='select all')

    def test_the_grid_sends_the_selection_to_the_phone_in_one_call(self):
        self.select_in_grid()
        self.assertEqual(self.viewer.act('gridSendMenu'), 'ok')
        self.viewer.until(lambda s: s['send']['targets'] is not None, message='targets')
        self.viewer.act('gridSendPhone')
        self.viewer.until(lambda s: s['toast'] == 'Sent 3 photos to Galaxy S22', message='phone toast for the selection')
        self.assertIn(['phone-send'] + self.paths, self.rig.calls())

    def test_the_grid_sends_the_selection_by_email_in_one_call(self):
        self.select_in_grid()
        self.viewer.act('gridSendEmail')
        self.viewer.until(lambda s: s['toast'] == 'Opening a new email', message='email toast')
        self.assertIn(['email'] + self.paths, self.rig.calls())

    def test_the_grid_sends_the_cursors_tile_when_nothing_is_selected(self):
        self.open_folder(1)
        self.viewer.act('grid')
        self.viewer.until(lambda s: s['mode'] == 'grid' and s['selected'] == 0, message='grid')
        self.viewer.act('gridSendEmail')
        self.viewer.until(lambda s: s['toast'] == 'Opening a new email', message='email toast')
        self.assertIn(['email', self.paths[1]], self.rig.calls())

    def test_the_grid_opens_the_gaggle_sheet_with_the_whole_selection(self):
        self.select_in_grid()
        status = self.open_sheet('gridSendGaggle')
        self.assertEqual(status['send']['sources'], self.paths)
        self.assertEqual(self.viewer.act('gaggleSelect', 'p3'), 'ok')
        self.assertEqual(self.viewer.act('gaggleSend'), 'ok')
        status = self.viewer.until(lambda s: s['toast'] == 'Sent 3 photos to ' + self.ANA, message='sent toast')
        self.assertEqual(status['mode'], 'grid')
        self.assertIn(['gaggle-send', 'p3'] + self.paths, self.rig.calls())

    # ---- Rows that can't work now

    def test_rows_that_cannot_work_stay_in_the_menu_dimmed_with_their_reason(self):
        self.open_folder(1)
        self.targets(phone=None, gaggle=False, email=False)
        status = self.open_menu()
        rows = {row['kind']: row for row in status['send']['menuRows']}
        self.assertEqual(rows['gaggle']['reason'], "Gaggle isn't running")
        self.assertEqual(rows['phone']['reason'], "Your phone isn't connected. Open KDE Connect on it.")
        self.assertEqual(rows['email']['reason'], 'Mailgoose isn\'t installed')
        self.assertEqual([row['note'] for row in status['send']['menuRows']], ['Not running', 'Not connected', 'Not installed'])
        self.assertEqual(len(status['send']['menuRows']), 3, 'the rows stay')

    def test_choosing_a_blocked_row_says_why_and_does_nothing_else(self):
        self.open_folder(1)
        self.targets(phone=None, gaggle=False, email=False)
        self.open_menu()
        self.viewer.act('sendPhone')
        self.viewer.until(lambda s: s['toast'] == "Your phone isn't connected. Open KDE Connect on it.", message='phone reason')
        self.viewer.act('sendGaggle')
        self.viewer.until(lambda s: s['toast'] == "Gaggle isn't running", message='gaggle reason')
        self.assertFalse(self.viewer.status()['send']['sheetOpen'])
        self.viewer.act('sendEmail')
        self.viewer.until(lambda s: s['toast'] == "Mailgoose isn't installed", message='email reason')
        for command in ('phone-send', 'gaggle-chats', 'gaggle-send', 'email'):
            self.assertEqual(self.calls_of(command), [], command)

    def test_nothing_is_blocked_before_the_helper_has_answered(self):
        self.open_folder(1)
        self.assertIsNone(self.viewer.status()['send']['targets'])
        self.assertEqual([row['reason'] for row in self.viewer.status()['send']['menuRows']], ['', '', ''])

    # ---- Not in the Edit screen

    def test_send_is_not_available_while_editing(self):
        big = self.rig.picture('d-big.png', 200, 120)
        self.assertEqual(self.viewer.open([big]), 'ok')
        self.viewer.until(lambda s: s['visible'] and s['path'] == big and s['loaded'], message='load')
        self.viewer.act('crop')
        self.viewer.until(lambda s: s['mode'] == 'edit', message='edit')
        for name in ('sendMenu', 'sendGaggle', 'sendPhone', 'sendEmail', 'gridSendPhone'):
            self.assertEqual(self.viewer.act(name), 'ok', name)
        time.sleep(0.4)
        status = self.viewer.status()
        self.assertFalse(status['send']['menuOpen'] or status['send']['sheetOpen'])
        for command in ('send-targets', 'phone-send', 'email', 'gaggle-chats'):
            self.assertEqual(self.calls_of(command), [], command)

    # ---- The Messenger sheet

    def test_the_sheet_lists_the_conversations_the_helper_gave_in_order(self):
        self.open_folder(1)
        status = self.open_sheet()
        self.assertEqual([(chat['id'], chat['name'], chat['networks']) for chat in status['send']['chats']],
                         [('p3', self.ANA, 'WhatsApp'), ('c7', 'Book club', 'WhatsApp · Telegram'), ('p9', 'José Luis', 'Telegram')])
        self.assertEqual((status['send']['query'], status['send']['selected'], status['send']['text'], status['send']['error']), ('', '', '', ''))

    def test_the_search_ignores_case_and_accents(self):
        self.open_folder(1)
        self.open_sheet()
        self.viewer.act('gaggleQuery', 'JOSE')
        status = self.viewer.until(lambda s: s['send']['query'] == 'JOSE' and [c['id'] for c in s['send']['chats']] == ['p9'], message='accent-insensitive search')
        self.viewer.act('gaggleQuery', 'maria ana')
        self.viewer.until(lambda s: [c['id'] for c in s['send']['chats']] == ['p3'], message='every word, any order')
        self.viewer.act('gaggleQuery', 'zzz')
        status = self.viewer.until(lambda s: s['send']['chats'] == [], message='no match')
        self.assertEqual(status['send']['total'], 3)
        self.viewer.act('gaggleQuery', '')
        self.viewer.until(lambda s: len(s['send']['chats']) == 3, message='cleared')

    def test_one_conversation_is_picked_at_a_time_by_click_or_arrow_and_send_waits_for_it(self):
        self.open_folder(1)
        self.open_sheet()
        self.assertEqual(self.viewer.act('gaggleSend'), 'invalid', 'nothing picked: nothing to send to')
        self.viewer.act('gaggleSelect', 'c7')
        self.viewer.until(lambda s: s['send']['selected'] == 'c7', message='select c7')
        self.viewer.act('gaggleSelect', 'p9')
        self.viewer.until(lambda s: s['send']['selected'] == 'p9', message='one at a time')
        self.assertEqual(self.viewer.act('gaggleSelect', 'p404'), 'invalid')
        self.assertEqual(self.viewer.status()['send']['selected'], 'p9')
        self.viewer.act('gaggleMove', 'up')
        self.viewer.until(lambda s: s['send']['selected'] == 'c7', message='Up')
        self.viewer.act('gaggleMove', 'down')
        self.viewer.act('gaggleMove', 'down')
        self.viewer.until(lambda s: s['send']['selected'] == 'p9', message='Down stops at the last')
        self.assertEqual(self.calls_of('gaggle-send'), [])

    def test_a_pick_that_the_search_filters_out_is_dropped(self):
        self.open_folder(1)
        self.open_sheet()
        self.viewer.act('gaggleSelect', 'p9')
        self.viewer.until(lambda s: s['send']['selected'] == 'p9', message='select')
        self.viewer.act('gaggleQuery', 'book')
        self.viewer.until(lambda s: s['send']['selected'] == '' and [c['id'] for c in s['send']['chats']] == ['c7'], message='the pick goes with its row')

    def test_send_closes_the_sheet_at_once_and_says_sending_then_sent(self):
        self.open_folder(1)
        self.state_file('gaggle-delay', '1.2')
        self.open_sheet()
        self.viewer.act('gaggleSelect', 'p3')
        self.viewer.act('gaggleText', 'Look at this')
        self.assertEqual(self.viewer.act('gaggleSend'), 'ok')
        status = self.viewer.until(lambda s: not s['send']['sheetOpen'] and s['toast'] == 'Sending to ' + self.ANA + '…',
                                   message='the sheet did not close with a Sending toast')
        self.assertEqual(status['send']['sending'], 1)
        self.viewer.until(lambda s: s['toast'] == 'Sent to ' + self.ANA and s['toastTone'] == 'success', seconds=10, message='sent toast')
        self.assertEqual(self.viewer.status()['send']['sending'], 0)
        self.assertEqual(self.viewer.status()['undo'], 0, 'a message has no Undo')
        self.assertEqual(self.calls_of('gaggle-send'), [['gaggle-send', 'p3', '--text', 'Look at this', self.paths[1]]])

    def test_no_message_means_no_text_flag_and_a_caption_starting_with_a_dash_is_passed_whole(self):
        self.open_folder(1)
        self.open_sheet()
        self.viewer.act('gaggleSelect', 'c7')
        self.viewer.act('gaggleSend')
        self.viewer.until(lambda s: s['toast'] == 'Sent to Book club', message='sent without a caption')
        self.open_sheet()
        self.viewer.act('gaggleSelect', 'c7')
        self.viewer.act('gaggleText', '-3 degrees --text')
        self.viewer.act('gaggleSend')
        self.viewer.until(lambda s: len(self.calls_of('gaggle-send')) == 2, message='second send')
        self.assertEqual(self.calls_of('gaggle-send'), [['gaggle-send', 'c7', self.paths[1]],
                                                        ['gaggle-send', 'c7', '--text', '-3 degrees --text', self.paths[1]]])

    def test_a_partial_failure_says_how_many_went_and_why(self):
        self.select_in_grid()
        self.state_file('gaggle-send-result', 'partial')
        self.open_sheet('gridSendGaggle')
        self.viewer.act('gaggleSelect', 'p3')
        self.viewer.act('gaggleSend')
        status = self.viewer.until(lambda s: s['toastTone'] == 'danger', message='failure toast')
        self.assertEqual(status['toast'], 'Sent 1 of 3 to ' + self.ANA + ': WhatsApp did not accept it.')

    def test_a_message_gaggle_still_holds_is_on_its_way_not_a_failure(self):
        """The core keeps a pending message and sends it when the network answers: a toast that says "Couldn't" would
        invite a second send."""
        self.open_folder(1)
        self.state_file('gaggle-send-result', 'queued')
        self.open_sheet()
        self.viewer.act('gaggleSelect', 'p3')
        self.viewer.act('gaggleSend')
        status = self.viewer.until(lambda s: s['toast'].startswith('Gaggle is still'), message='queued toast')
        self.assertEqual((status['toast'], status['toastTone']), ('Gaggle is still sending it to ' + self.ANA, 'neutral'))
        self.assertNotIn("Couldn't", status['toast'])

    def test_some_sent_and_the_rest_on_its_way_says_both(self):
        self.select_in_grid()
        self.state_file('gaggle-send-result', 'mixed')
        self.open_sheet('gridSendGaggle')
        self.viewer.act('gaggleSelect', 'p3')
        self.viewer.act('gaggleSend')
        status = self.viewer.until(lambda s: s['toast'].startswith('Sent 2 of 3'), message='mixed toast')
        self.assertEqual((status['toast'], status['toastTone']), ('Sent 2 of 3 to ' + self.ANA + ', the rest is still on its way', 'neutral'))
        self.state_file('gaggle-send-result', 'queued')
        self.open_sheet('gridSendGaggle')
        self.viewer.act('gaggleSelect', 'p3')
        self.viewer.act('gaggleSend')
        self.viewer.until(lambda s: s['toast'] == 'Gaggle is still sending them to ' + self.ANA, message='several queued')

    def test_a_send_the_core_never_confirmed_says_to_check_the_chat(self):
        self.open_folder(1)
        self.state_file('gaggle-send-result', 'unconfirmed')
        self.open_sheet()
        self.viewer.act('gaggleSelect', 'p3')
        self.viewer.act('gaggleSend')
        status = self.viewer.until(lambda s: s['toast'].startswith("Gaggle didn't confirm"), message='unconfirmed toast')
        self.assertEqual((status['toast'], status['toastTone']),
                         ("Gaggle didn't confirm the send. Check the chat before sending again.", 'neutral'))

    def test_a_send_the_viewers_limit_stopped_may_have_gone_and_says_so(self):
        """The limit (200 s) is scaled down here: the helper sleeps past it and is stopped."""
        self.viewer.stop()
        self.viewer = self.rig.start(GOOSE_VIEWER_LIMIT_SCALE='0.01')
        self.assertTrue(self.viewer.ready(), self.viewer.log())
        self.open_folder(1)
        self.state_file('gaggle-delay', '8')
        self.open_sheet()
        self.viewer.act('gaggleSelect', 'p3')
        self.viewer.act('gaggleSend')
        status = self.viewer.until(lambda s: s['toast'].startswith('Gaggle may have sent'), seconds=10, message='limit toast')
        self.assertEqual((status['toast'], status['toastTone']),
                         ('Gaggle may have sent some of them. Check the chat before sending again.', 'neutral'))
        self.assertNotIn("Couldn't", status['toast'])
        self.assertEqual(status['send']['sending'], 0)

    def test_a_phone_that_did_not_confirm_says_the_files_may_still_arrive(self):
        self.open_folder(1)
        self.state_file('phone-send-unconfirmed')
        self.viewer.act('sendPhone')
        status = self.viewer.until(lambda s: s['toast'].startswith("Your phone didn't confirm"), message='phone toast')
        self.assertEqual((status['toast'], status['toastTone']), ("Your phone didn't confirm in time. The files may still arrive.", 'neutral'))
        self.assertNotIn("Couldn't", status['toast'])

    def test_a_phone_send_the_viewers_limit_stopped_says_the_same(self):
        self.viewer.stop()
        self.viewer = self.rig.start(GOOSE_VIEWER_LIMIT_SCALE='0.01')
        self.assertTrue(self.viewer.ready(), self.viewer.log())
        self.open_folder(1)
        self.state_file('phone-delay', '8')
        self.viewer.act('sendPhone')
        status = self.viewer.until(lambda s: s['toast'].startswith("Your phone didn't confirm"), seconds=10, message='phone limit toast')
        self.assertEqual(status['toast'], "Your phone didn't confirm in time. The files may still arrive.")

    def test_more_than_fifty_files_are_not_sent_by_email_and_the_viewer_says_so_first(self):
        for number in range(48):
            self.rig.photo('x%02d.png' % number, 40 + number)
        self.assertEqual(self.viewer.open([self.paths[1]]), 'ok')
        self.viewer.until(lambda s: s['visible'] and s['count'] == 51, message='the folder did not list')
        self.viewer.act('grid')
        self.viewer.until(lambda s: s['mode'] == 'grid' and s['count'] == 51, message='51 photos in the grid')
        self.viewer.act('gridSelectAll')
        self.viewer.until(lambda s: s['selected'] == 51, message='select all')
        self.viewer.act('gridSendEmail')
        status = self.viewer.until(lambda s: s['toast'].startswith('A new email'), message='email limit toast')
        self.assertEqual(status['toast'], 'A new email can take at most 50 files.')
        self.assertNotIn('Opening', status['toast'])
        time.sleep(0.3)
        self.assertEqual(self.calls_of('email'), [], 'nothing was handed to the helper')

    def test_nothing_can_be_sent_from_a_sheet_that_was_cancelled(self):
        self.open_folder(1)
        self.open_sheet()
        self.viewer.act('gaggleSelect', 'p3')
        self.assertEqual(self.viewer.act('gaggleCancel'), 'ok')
        self.assertEqual(self.viewer.act('gaggleSend'), 'invalid', 'a send during the fade-out')
        self.assertEqual(self.viewer.act('gaggleSelect', 'p3'), 'invalid')
        self.viewer.until(lambda s: not s['send']['sheetOpen'], message='closed')
        self.assertEqual(self.viewer.status()['send']['selected'], '', 'Cancel clears the pick')
        time.sleep(0.4)
        self.assertEqual(self.calls_of('gaggle-send'), [])

    def test_the_sheet_counts_as_open_only_once_it_has_opened_and_is_cleared_when_it_starts_closing(self):
        sheet = (VIEWER / 'GaggleSheet.qml').read_text()
        self.assertIn('onAboutToHide:', sheet)
        hide = sheet[sheet.index('onAboutToHide:'):]
        hide = hide[:hide.index('}')]
        self.assertIn('sent = true', hide)
        self.assertIn('selected = ""', hide)
        viewer = (VIEWER / 'Viewer.qml').read_text()
        act = viewer[viewer.index('function gaggleAct'):]
        self.assertIn('gaggleSheet.opened', act[:act.index('switch')])
        self.assertNotIn('gaggleSheet.visible', act[:act.index('switch')])

    def test_gaggle_not_running_is_said_in_the_sheet_and_nothing_can_be_sent(self):
        self.open_folder(1)
        self.state_file('gaggle-down')
        status = self.open_sheet()
        self.assertEqual((status['send']['error'], status['send']['total'], status['send']['chats']), ("Gaggle isn't running.", 0, []))
        self.assertEqual(self.viewer.act('gaggleSelect', 'p3'), 'invalid')
        self.assertEqual(self.viewer.act('gaggleSend'), 'invalid')
        self.assertEqual(self.calls_of('gaggle-send'), [])

    def test_no_conversations_yet_is_said_in_the_sheet(self):
        self.open_folder(1)
        self.state_file('chats.json', '[]')
        status = self.open_sheet()
        self.assertEqual((status['send']['error'], status['send']['total']), ('', 0))
        self.assertEqual(self.viewer.act('gaggleSend'), 'invalid')

    def test_escape_and_cancel_close_the_sheet_and_send_nothing(self):
        self.open_folder(1)
        self.open_sheet()
        self.viewer.act('gaggleSelect', 'p3')
        self.assertEqual(self.viewer.act('escape'), 'ok')
        status = self.viewer.until(lambda s: not s['send']['sheetOpen'], message='Esc did not close the sheet')
        self.assertTrue(status['visible'], 'Esc closed the sheet, not the window')
        self.open_sheet()
        self.assertEqual(self.viewer.act('gaggleCancel'), 'ok')
        self.viewer.until(lambda s: not s['send']['sheetOpen'], message='Cancel did not close the sheet')
        self.assertEqual(self.viewer.act('gaggleCancel'), 'invalid', 'sheet acts need the sheet')
        self.assertEqual(self.calls_of('gaggle-send'), [])
        self.open_sheet()
        self.assertEqual(self.viewer.status()['send']['selected'], '', 'a new sheet starts with nothing picked')

    def test_a_late_conversation_list_does_not_fill_a_sheet_that_was_closed(self):
        self.open_folder(1)
        self.state_file('chats-delay', '1.0')
        self.assertEqual(self.viewer.act('sendGaggle'), 'ok')
        self.viewer.until(lambda s: s['send']['sheetOpen'], message='sheet')
        self.assertEqual(self.viewer.act('gaggleCancel'), 'ok')
        self.viewer.until(lambda s: not s['send']['sheetOpen'], message='closed')
        time.sleep(1.6)
        status = self.viewer.status()
        self.assertEqual((status['send']['total'], status['send']['sheetOpen']), (0, False))

    def test_a_long_send_runs_beside_the_other_helper_calls_and_is_not_cut_off(self):
        self.open_folder(1)
        self.state_file('gaggle-delay', '4.6')           # past the four seconds a helper start is given
        self.open_sheet()
        self.viewer.act('gaggleSelect', 'p3')
        self.viewer.act('gaggleSend')
        self.viewer.until(lambda s: s['send']['sending'] == 1, message='sending')
        self.viewer.act('copyPath')
        self.viewer.until(lambda s: ['copy-path', self.paths[1]] in self.rig.calls(), message='another helper call waited for the send')
        self.assertEqual(self.viewer.status()['send']['sending'], 1, 'the send is still running')
        self.viewer.until(lambda s: s['toast'] == 'Sent to ' + self.ANA, seconds=15, message='the long send was cut off')

    def test_hiding_the_window_closes_the_menu_and_the_sheet(self):
        self.open_folder(1)
        self.open_sheet()
        self.viewer.ipc('hide')
        self.viewer.until(lambda s: not s['visible'] and not s['send']['sheetOpen'], message='hide closes the sheet')


class RenameTest(ViewerCase):
    def test_a_rename_follows_the_file(self):
        self.open_folder(1)
        self.assertEqual(self.viewer.act('renameTo', 'holiday.png'), 'ok')
        new = str(self.rig.photos / 'holiday.png')
        status = self.viewer.until(lambda s: s['path'] == new, message='the path did not follow the rename')
        self.assertEqual((status['count'], status['index'], status['renameError']), (3, 1, ''))
        self.assertTrue(Path(new).exists())
        self.assertFalse(Path(self.paths[1]).exists())
        self.assertEqual(status['title'], 'holiday.png — Viewer')

    def test_a_name_that_exists_is_refused_with_the_reason(self):
        self.open_folder(1)
        self.viewer.act('renameTo', 'a.png')
        status = self.viewer.until(lambda s: s['renameError'] != '', message='no reason shown')
        self.assertEqual(status['renameError'], 'A file named a.png already exists')
        self.assertEqual(status['path'], self.paths[1])
        self.assertTrue(Path(self.paths[1]).exists())

    def test_a_bad_name_is_refused_before_the_helper_hears_of_it(self):
        self.open_folder(1)
        before = len(self.rig.calls())
        for name, reason in ((' ', 'Type a name'), ('x/y.png', "A name can't contain /"), ('..', 'Pick another name')):
            self.viewer.act('renameTo', name)
            self.viewer.until(lambda s, reason=reason: s['renameError'] == reason, message=reason)
        self.assertEqual([call for call in self.rig.calls()[before:] if call[0] == 'rename'], [])

    def test_the_same_name_is_not_a_rename(self):
        self.open_folder(1)
        self.viewer.act('renameTo', 'b.png')
        time.sleep(0.4)
        self.assertEqual([call for call in self.rig.calls() if call[0] == 'rename'], [])
        self.assertEqual(self.viewer.status()['renameError'], '')


class SettingsTest(ViewerCase):
    def test_the_background_is_saved_privately_and_restored(self):
        self.open_folder(0)
        self.viewer.act('background')
        folder = self.rig.home / 'state/goose-viewer'
        file = folder / 'settings.json'

        def saved():
            try:
                return json.loads(file.read_text())['background'] == 'light'
            except (OSError, ValueError, KeyError):
                return False
        self.assertTrue(ns.wait_for(saved, 8, 0.1), 'settings.json never held the background')
        self.assertEqual(stat.S_IMODE(folder.stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE(file.stat().st_mode), 0o600)
        self.viewer.stop()
        again = self.rig.start()
        self.assertTrue(again.ready(), again.log())
        self.addCleanup(again.stop)
        status = again.until(lambda s: s['settingsLoaded'], message='settings did not load')
        self.assertEqual(status['background'], 'light')
        self.assertFalse(status['visible'], 'a restart shows no window')

    def test_hidden_controls_are_remembered_and_the_first_run_shows_them(self):
        self.open_folder(0)
        self.assertTrue(self.viewer.status()['controls'], 'a first run shows the controls')
        self.viewer.act('toggleControls')
        file = self.rig.home / 'state/goose-viewer/settings.json'

        def saved():
            try:
                return json.loads(file.read_text())['controls'] is False
            except (OSError, ValueError, KeyError):
                return False
        self.assertTrue(ns.wait_for(saved, 8, 0.1), 'settings.json never held controls: false')
        self.viewer.stop()
        again = self.rig.start()
        self.assertTrue(again.ready(), again.log())
        self.addCleanup(again.stop)
        again.until(lambda s: s['settingsLoaded'], message='settings did not load')
        self.assertFalse(again.status()['controls'], 'the next open starts hidden')

    def test_a_broken_settings_file_falls_back_to_the_defaults(self):
        self.viewer.stop()
        folder = self.rig.home / 'state/goose-viewer'
        folder.mkdir(parents=True)
        (folder / 'settings.json').write_text('{ not json')
        again = self.rig.start()
        self.assertTrue(again.ready(), again.log())
        self.addCleanup(again.stop)
        status = again.until(lambda s: s['settingsLoaded'], message='settings did not load')
        self.assertEqual((status['background'], status['sort'], status['tile']), ('dark', 'date', 160))


class EditTest(ViewerCase):
    """The Edit screen (Crop and Mark up). The pointer's own gestures are not driven here (offscreen has no pointer);
    the test hooks editSetCrop and editAddOp go through the same clamping and validation a gesture ends in."""

    def setUp(self):
        super().setUp()
        self.big = self.rig.picture('d-big.png', 200, 120)

    def open_big(self):
        """Opens the 200 x 120 picture alone: its folder is listed (the three photos and this one)."""
        self.assertEqual(self.viewer.open([self.big]), 'ok')
        return self.viewer.until(lambda s: s['visible'] and s['path'] == self.big and s['loaded'] and s['count'] == len(self.paths) + 1,
                                 message='the big picture did not load')

    def edit(self, tool='crop'):
        self.open_big()
        self.assertEqual(self.viewer.act('crop' if tool == 'crop' else 'markup'), 'ok')
        return self.viewer.until(lambda s: s['mode'] == 'edit', message='did not enter the Edit screen')

    def saved_spec(self, n=1):
        ns.wait_for(lambda: len(self.rig.specs()) >= n, 8, 0.1)
        self.assertGreaterEqual(len(self.rig.specs()), n, 'save-edit never reached the helper')
        return self.rig.specs()[n - 1]

    # ---- In and out

    def test_crop_and_mark_up_enter_edit_mode_with_their_tool(self):
        status = self.edit('crop')
        edit = status['edit']
        self.assertEqual((edit['tool'], edit['ink'], edit['ratio'], edit['ratioTurned']), ('crop', 'ember', 'free', False))
        self.assertEqual(edit['crop'], {'x': 0, 'y': 0, 'w': 200, 'h': 120})
        self.assertEqual((edit['width'], edit['height'], edit['quarter'], edit['flip']), (200, 120, 0, False))
        self.assertEqual((edit['ops'], edit['undo'], edit['redo'], edit['dirty'], edit['saving'], edit['confirm']), (0, 0, 0, False, False, False))
        self.assertTrue(edit['canOverwrite'])
        # Nothing to lose: Cancel goes back at once.
        self.assertEqual(self.viewer.act('editCancel'), 'ok')
        status = self.viewer.until(lambda s: s['mode'] == 'view', message='Cancel did not leave')
        self.assertIsNone(status['edit'])
        self.assertEqual(self.viewer.act('markup'), 'ok')
        status = self.viewer.until(lambda s: s['mode'] == 'edit', message='Mark up did not enter')
        self.assertEqual(status['edit']['tool'], 'arrow')
        self.assertEqual(self.viewer.act('editEscape'), 'ok')
        self.viewer.until(lambda s: s['mode'] == 'view', message='Esc did not leave')
        self.assertEqual(self.rig.specs(), [])

    def test_a_picture_that_cannot_be_edited_says_why_and_stays_in_view(self):
        gif = self.rig.gif('moving.gif')
        self.assertEqual(self.viewer.open([gif]), 'ok')
        self.viewer.until(lambda s: s['visible'] and s['path'] == gif and s['loaded'], message='gif did not load')
        for act in ('crop', 'markup'):
            self.assertEqual(self.viewer.act(act), 'ok')
            status = self.viewer.until(lambda s: s['toast'] == "Animated pictures can't be edited", message='no reason for the gif')
            self.assertEqual(status['mode'], 'view')
        self.assertEqual(self.viewer.status()['editReason'], "Animated pictures can't be edited")
        svg = self.rig.photos / 'drawing.svg'
        svg.write_text('<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20"><rect width="20" height="20"/></svg>')
        self.assertEqual(self.viewer.open([str(svg), self.paths[0]]), 'ok')
        status = self.viewer.until(lambda s: s['path'] == str(svg), message='svg did not open')
        self.assertEqual(status['editReason'], "SVG pictures can't be edited")
        self.viewer.act('crop')
        status = self.viewer.until(lambda s: s['toast'] == "SVG pictures can't be edited", message='no reason for the svg')
        self.assertEqual(status['mode'], 'view')
        broken = self.rig.photos / 'broken.png'
        broken.write_bytes(b'this is not a png')
        self.allowed_log = ('broken.png: Unsupported image format',)     # Qt says so, once per place that shows it
        self.assertEqual(self.viewer.open([str(broken), self.paths[0]]), 'ok')
        status = self.viewer.until(lambda s: s['path'] == str(broken) and s['failed'], message='the broken file did not fail')
        self.assertEqual(status['editReason'], "This picture couldn't be loaded")
        self.viewer.act('markup')
        self.viewer.until(lambda s: s['toast'] == "This picture couldn't be loaded", message='no reason for the broken picture')
        self.assertEqual(self.viewer.status()['mode'], 'view')

    def test_the_edit_acts_only_work_in_edit_mode(self):
        self.open_big()
        for act, arg in (('editTool', 'pen'), ('editInk', 'red'), ('editUndo', None), ('editSave', None), ('editCancel', None)):
            self.assertEqual(self.viewer.act(act, arg), 'invalid', act)
        self.assertEqual(self.viewer.act('editNonsense'), 'unknown')
        self.assertEqual(self.viewer.status()['mode'], 'view')
        self.assertEqual(self.rig.specs(), [])

    def test_nothing_navigates_while_editing(self):
        self.edit()
        before = self.viewer.status()
        for act in ('next', 'prev', 'first', 'last', 'grid', 'trash', 'rename', 'undo', 'info', 'rotateRight', 'flip', 'hide', 'toggleControls'):
            self.assertEqual(self.viewer.act(act), 'ok', act)
        time.sleep(0.4)
        status = self.viewer.status()
        self.assertEqual((status['mode'], status['path'], status['index'], status['count'], status['quarter'], status['flipped'], status['visible']),
                         ('edit', before['path'], before['index'], before['count'], 0, False, True))
        self.assertEqual([call for call in self.rig.calls() if call[0] in ('trash', 'rename')], [])

    def test_the_window_closing_while_editing_drops_the_edits(self):
        self.edit()
        self.assertEqual(self.viewer.act('editAddOp', json.dumps({'kind': 'arrow', 'points': [{'x': 10, 'y': 10}, {'x': 90, 'y': 60}]})), 'ok')
        self.assertTrue(self.viewer.status()['edit']['dirty'])
        self.assertEqual(self.viewer.ipc('hide'), 'ok')
        self.viewer.until(lambda s: not s['visible'] and s['mode'] == 'view', message='hide did not leave edit mode')
        self.assertEqual(self.viewer.open([self.big]), 'ok')
        self.viewer.until(lambda s: s['visible'] and s['mode'] == 'view' and s['loaded'], message='the next open is not in view mode')
        self.viewer.act('crop')
        status = self.viewer.until(lambda s: s['mode'] == 'edit', message='editing again')
        self.assertEqual((status['edit']['ops'], status['edit']['dirty'], status['edit']['undo']), (0, False, 0))

    # ---- The edit state

    def test_crop_ratios_and_the_hooks_clamp_like_a_gesture(self):
        self.edit()
        act = self.viewer.act
        self.assertEqual(act('editSetCrop', '10,10,100,50'), 'ok')
        edit = self.viewer.status()['edit']
        self.assertEqual((edit['crop'], edit['undo'], edit['dirty']), ({'x': 10, 'y': 10, 'w': 100, 'h': 50}, 1, True))
        self.assertEqual(act('editSetCrop', '3,500,3000,2'), 'ok')
        self.assertEqual(self.viewer.status()['edit']['crop'], {'x': 0, 'y': 104, 'w': 200, 'h': 16}, 'inside the picture, at least 16 px')
        self.assertEqual(act('editSetCrop', '3,-20,50,40'), 'ok')
        self.assertEqual(self.viewer.status()['edit']['crop'], {'x': 3, 'y': 0, 'w': 50, 'h': 40})
        for bad in ('1,2,3', 'a,b,c,d', '', '1,2,3,nan'):
            self.assertEqual(act('editSetCrop', bad), 'invalid', bad)
        self.assertEqual(act('editSetCrop', '0,0,200,120'), 'ok')
        self.assertEqual(act('editRatio', '1:1'), 'ok')
        edit = self.viewer.status()['edit']
        self.assertEqual((edit['ratio'], edit['crop']), ('1:1', {'x': 40, 'y': 0, 'w': 120, 'h': 120}), 'the largest square on the crop centre')
        self.assertEqual(act('editRatio', '4:3'), 'ok')
        self.assertEqual(self.viewer.status()['edit']['crop'], {'x': 20, 'y': 0, 'w': 160, 'h': 120}, 'landscape on a landscape picture')
        self.assertEqual(act('editTurnRatio'), 'ok')
        edit = self.viewer.status()['edit']
        self.assertEqual((edit['ratioTurned'], edit['crop']), (True, {'x': 55, 'y': 0, 'w': 90, 'h': 120}), '4:3 turned is 3:4, kept inside')
        self.assertEqual(act('editRatio', 'nonsense'), 'invalid')
        self.assertEqual(act('editRatio', 'free'), 'ok')
        self.assertEqual(self.viewer.status()['edit']['ratio'], 'free')

    def test_ops_are_validated_and_inks_and_tools_picked(self):
        self.edit('markup')
        act = self.viewer.act
        self.assertEqual(act('editTool', 'blur'), 'ok')
        self.assertEqual(self.viewer.status()['edit']['tool'], 'blur')
        self.assertEqual(act('editTool', 'lasso'), 'invalid')
        self.assertEqual(act('editInk', 'red'), 'ok')
        self.assertEqual(act('editInk', 'purple'), 'invalid')
        self.assertEqual(self.viewer.status()['edit']['ink'], 'red')
        good = [{'kind': 'arrow', 'points': [{'x': 10, 'y': 10}, {'x': 90, 'y': 60}]},
                {'kind': 'box', 'ink': 'yellow', 'points': [{'x': 5, 'y': 5}, {'x': 50, 'y': 40}]},
                {'kind': 'pen', 'points': [{'x': 5, 'y': 5}]},
                {'kind': 'highlighter', 'points': [{'x': 5, 'y': 5}, {'x': 60, 'y': 7}, {'x': 120, 'y': 9}]},
                {'kind': 'text', 'text': 'Look here', 'points': [{'x': 20, 'y': 80}]},
                {'kind': 'blur', 'points': [{'x': 100, 'y': 20}, {'x': 160, 'y': 70}]}]
        for n, op in enumerate(good, 1):
            self.assertEqual(act('editAddOp', json.dumps(op)), 'ok', op['kind'])
            self.assertEqual(self.viewer.status()['edit']['ops'], n)
        bad = [{'kind': 'arrow', 'points': [{'x': 10, 'y': 10}, {'x': 12, 'y': 11}]}, {'kind': 'box', 'points': [{'x': 5, 'y': 5}]},
               {'kind': 'text', 'text': '   ', 'points': [{'x': 20, 'y': 80}]}, {'kind': 'blur', 'points': [{'x': 1, 'y': 1}, {'x': 4, 'y': 40}]},
               {'kind': 'laser', 'points': [{'x': 1, 'y': 1}]}, {'kind': 'pen', 'ink': 'purple', 'points': [{'x': 1, 'y': 1}]},
               {'kind': 'pen', 'points': []}, {'kind': 'pen', 'points': [{'x': 'a', 'y': 1}]}]
        for op in bad:
            self.assertEqual(act('editAddOp', json.dumps(op)), 'invalid', json.dumps(op))
        self.assertEqual(act('editAddOp', 'not json'), 'invalid')
        edit = self.viewer.status()['edit']
        self.assertEqual((edit['ops'], edit['kinds'], edit['undo']), (6, ['arrow', 'box', 'pen', 'highlighter', 'text', 'blur'], 6))

    def test_undo_and_redo_step_through_the_gestures(self):
        self.edit('markup')
        act = self.viewer.act
        arrow = json.dumps({'kind': 'arrow', 'points': [{'x': 10, 'y': 10}, {'x': 90, 'y': 60}]})
        act('editAddOp', arrow)
        act('editSetCrop', '10,10,100,60')
        act('editAddOp', arrow)
        edit = self.viewer.status()['edit']
        self.assertEqual((edit['ops'], edit['undo'], edit['redo']), (2, 3, 0))
        act('editUndo')
        edit = self.viewer.status()['edit']
        self.assertEqual((edit['ops'], edit['crop']['w'], edit['undo'], edit['redo']), (1, 100, 2, 1))
        act('editUndo')
        edit = self.viewer.status()['edit']
        self.assertEqual((edit['ops'], edit['crop']['w'], edit['undo'], edit['redo']), (1, 200, 1, 2))
        act('editRedo')
        self.assertEqual(self.viewer.status()['edit']['crop']['w'], 100)
        act('editAddOp', arrow)
        edit = self.viewer.status()['edit']
        self.assertEqual((edit['ops'], edit['redo']), (2, 0), 'a new action clears redo')
        act('editUndo')
        act('editUndo')
        act('editUndo')
        edit = self.viewer.status()['edit']
        self.assertEqual((edit['ops'], edit['dirty'], edit['undo']), (0, False, 0), 'all the way back: nothing to lose')
        act('editUndo')
        self.assertEqual(self.viewer.status()['edit']['undo'], 0, 'undo with nothing to undo does nothing')

    def test_cancel_with_changes_asks_and_keep_or_discard_answers(self):
        self.edit('markup')
        act = self.viewer.act
        act('editAddOp', json.dumps({'kind': 'box', 'points': [{'x': 5, 'y': 5}, {'x': 50, 'y': 40}]}))
        self.assertEqual(act('editCancel'), 'ok')
        status = self.viewer.until(lambda s: s['edit'] and s['edit']['confirm'], message='no question')
        self.assertEqual(status['mode'], 'edit')
        act('editKeep')
        status = self.viewer.until(lambda s: s['edit'] and not s['edit']['confirm'], message='Keep editing did not close the question')
        self.assertEqual((status['mode'], status['edit']['ops']), ('edit', 1))
        act('editEscape')
        self.viewer.until(lambda s: s['edit'] and s['edit']['confirm'], message='Esc asks too')
        act('editEscape')
        self.viewer.until(lambda s: s['edit'] and not s['edit']['confirm'], message='Esc answers Keep editing')
        act('editCancel')
        self.viewer.until(lambda s: s['edit'] and s['edit']['confirm'], message='asked again')
        act('editDiscard')
        status = self.viewer.until(lambda s: s['mode'] == 'view', message='Discard did not leave')
        self.assertEqual((status['path'], status['count'], status['toast']), (self.big, 4, ''))
        self.assertEqual(self.rig.specs(), [])

    # ---- Saving

    def test_save_copy_sends_the_spec_and_the_overlay_and_shows_the_copy(self):
        self.edit('markup')
        act = self.viewer.act
        act('editSetCrop', '20,10,100,80')
        act('editInk', 'red')
        act('editAddOp', json.dumps({'kind': 'arrow', 'points': [{'x': 30, 'y': 30}, {'x': 90, 'y': 70}]}))
        act('editAddOp', json.dumps({'kind': 'blur', 'points': [{'x': 40, 'y': 20}, {'x': 80, 'y': 50}]}))
        self.assertEqual(act('editSave'), 'ok')
        spec = self.saved_spec()
        copy = str(self.rig.photos / 'd-big-edited.png')
        self.assertEqual((spec['source'], spec['quarter'], spec['flip'], spec['mode']), (self.big, 0, False, 'copy'))
        self.assertEqual(spec['crop'], {'x': 20, 'y': 10, 'w': 100, 'h': 80})
        self.assertEqual(spec['blurs'], [{'x': 20, 'y': 10, 'w': 40, 'h': 30}], 'in the cropped output pixels')
        overlay = Path(spec['overlay'])
        self.assertEqual(overlay.parent, self.rig.runtime / 'goose-viewer')
        self.assertRegex(overlay.name, r'^edit-%d-\d+\.png$' % self.viewer.pid)
        kept = self.rig.state / 'overlays' / overlay.name
        # the fake logs the spec first and keeps the overlay a moment later: wait for it, don't race it
        ns.wait_for(kept.exists, 8, 0.1)
        self.assertTrue(kept.exists(), 'the overlay PNG was written before the helper ran')
        from PIL import Image
        png = Image.open(kept).convert('RGBA')
        self.assertEqual(png.size, (100, 80), 'the crop at full size')
        self.assertEqual(png.getpixel((5, 75))[3], 0, 'transparent outside the strokes')
        self.assertEqual(png.getpixel((0, 0))[3], 0)
        self.assertGreater(png.getpixel((40, 40))[3], 0, 'the arrow passes through the middle')
        for got, want in zip(png.getpixel((40, 40))[:3], (240, 84, 74)):
            self.assertAlmostEqual(got, want, delta=3, msg='in the red ink (Theme.inkRed)')
        status = self.viewer.until(lambda s: s['mode'] == 'view' and s['path'] == copy, message='the copy was not shown')
        self.assertEqual((status['count'], status['toast'], status['undo'], status['undoShown']), (5, 'Saved d-big-edited.png', 1, True))
        self.assertTrue(Path(copy).exists())
        self.assertEqual(status['revision'], 1)
        self.viewer.until(lambda s: s['loaded'] and not s['failed'], message='the copy did not load (under its ?r=1 URL)')
        self.assertTrue(self.viewer.status()['source'].endswith('d-big-edited.png?r=1'), self.viewer.status()['source'])
        # Undo: the copy goes to the Trash and the original is shown again.
        self.assertEqual(act('undo'), 'ok')
        status = self.viewer.until(lambda s: s['count'] == 4 and s['path'] == self.big, message='undo did not drop the copy')
        trashed = [call for call in self.rig.calls() if call[:2] == ['trash', copy]]
        info = os.stat(self.rig.state / 'trash' / next(iter(os.listdir(self.rig.state / 'trash'))) / 'file')
        self.assertEqual([call[2:] for call in trashed], [['--expect', '%d,%d' % (info.st_size, info.st_mtime_ns)]],
                         'Undo trashes only the file that was saved')
        self.assertFalse(Path(copy).exists())
        self.assertEqual(status['undo'], 0)
        self.assertEqual(self.rig.strays(), [])

    def test_the_copy_follows_the_original_in_an_explicit_list(self):
        self.assertEqual(self.viewer.open([self.big, self.paths[0]]), 'ok')
        self.viewer.until(lambda s: s['visible'] and s['path'] == self.big and s['loaded'], message='did not load')
        self.viewer.act('crop')
        self.viewer.until(lambda s: s['mode'] == 'edit', message='edit')
        self.viewer.act('editSetCrop', '0,0,100,60')
        self.viewer.act('editSave')
        copy = str(self.rig.photos / 'd-big-edited.png')
        status = self.viewer.until(lambda s: s['mode'] == 'view' and s['path'] == copy, message='the copy was not shown')
        self.assertEqual((status['index'], status['count'], status['explicit']), (1, 3, True), 'inserted right after the original')
        self.assertEqual([call for call in self.rig.calls() if call[0] == 'list'], [], 'an explicit list is not scanned')
        self.assertEqual(self.rig.specs()[0]['overlay'], None, 'no overlay without marks')
        self.assertEqual(self.rig.specs()[0]['blurs'], [])
        self.viewer.act('undo')
        status = self.viewer.until(lambda s: s['count'] == 2 and s['path'] == self.big, message='undo')
        self.assertEqual(status['index'], 0)

    def test_overwrite_bumps_the_revision_and_undo_brings_the_original_back(self):
        from PIL import Image
        self.edit()
        act = self.viewer.act
        act('editSetCrop', '0,0,100,60')
        self.assertEqual(act('editOverwrite'), 'ok')
        spec = self.saved_spec()
        self.assertEqual((spec['mode'], spec['crop'], spec['overlay'], spec['source']), ('overwrite', {'x': 0, 'y': 0, 'w': 100, 'h': 60}, None, self.big))
        status = self.viewer.until(lambda s: s['mode'] == 'view' and s['revision'] == 1, message='no revision bump')
        self.assertEqual((status['path'], status['toast'], status['undo'], status['count']), (self.big, 'Saved over d-big.png', 1, 4))
        self.assertEqual(Image.open(self.big).size, (100, 60))
        status = self.viewer.until(lambda s: s['loaded'] and not s['failed'], message='the new pixels did not load under ?r=1')
        self.assertTrue(status['source'].endswith('d-big.png?r=1'), status['source'])
        self.assertEqual(act('undo'), 'ok')
        status = self.viewer.until(lambda s: s['revision'] == 2 and s['toast'] == 'Restored d-big.png', message='undo did not restore')
        calls = self.rig.calls()
        self.assertTrue(any(call[:2] == ['trash', self.big] for call in calls))
        self.assertTrue(any(call[0] == 'untrash' and call[2:] == ['--check'] for call in calls), 'checked before the edited file moves')
        # an info request queued by the overwrite's own refresh may slip in between; it is not part of the undo
        undo = [call[0] for call in calls if call[0] in ('trash', 'untrash')]
        self.assertEqual(undo, ['untrash', 'trash', 'untrash'], 'checked, then the edited file goes to the Trash, then the original comes back')
        self.assertEqual(Image.open(self.big).size, (200, 120), 'the original is back')
        self.viewer.until(lambda s: s['loaded'] and not s['failed'] and s['source'].endswith('?r=2'), message='the restored pixels did not load')

    def overwritten(self):
        """Edit, Overwrite and wait until it is saved; the (original token, original bytes' size) of the fake Trash."""
        self.edit()
        self.viewer.act('editSetCrop', '0,0,100,60')
        self.viewer.act('editOverwrite')
        self.viewer.until(lambda s: s['mode'] == 'view' and s['revision'] == 1 and s['undo'] == 1, message='no overwrite')

    def test_undo_of_an_overwrite_leaves_everything_alone_when_the_original_is_not_in_the_trash_any_more(self):
        from PIL import Image
        self.overwritten()
        for held in (self.rig.state / 'trash').iterdir():       # the Trash was emptied
            shutil.rmtree(held)
        self.assertEqual(self.viewer.act('undo'), 'ok')
        status = self.viewer.until(lambda s: s['undo'] == 0 and s['toast'].startswith("Couldn't bring back the original"),
                                   message='no word about the failed undo')
        self.assertIn('not in the Trash', status['toast'])
        self.assertEqual(Image.open(self.big).size, (100, 60), 'the edited picture is still at its path')
        self.assertEqual([call[0] for call in self.rig.calls() if call[0] in ('trash', 'untrash')], ['untrash'], 'only the check ran')
        self.assertEqual(status['revision'], 1)
        self.viewer.act('undo')
        self.assertEqual(self.viewer.status()['undo'], 0, 'the dead entry is not offered again')

    def test_undo_of_an_overwrite_does_not_trash_a_file_that_changed_since(self):
        from PIL import Image
        self.overwritten()
        time.sleep(0.05)
        Image.new('RGB', (30, 30), (9, 9, 9)).save(self.big)      # something else is at that path now
        self.viewer.act('undo')
        status = self.viewer.until(lambda s: s['undo'] == 0 and 'was changed after it was saved' in s['toast'], message='no word')
        self.assertEqual(Image.open(self.big).size, (30, 30))
        self.assertEqual([call[0] for call in self.rig.calls() if call[0] == 'untrash' and '--check' not in call], [])
        self.assertTrue(any((self.rig.state / 'trash').iterdir()), 'the original stays in the Trash')

    def test_undo_of_an_overwrite_puts_the_edit_back_when_the_original_cannot_come_back(self):
        from PIL import Image
        self.overwritten()
        # the check passes, then the old place is taken by the edited file's own replacement: the fake refuses the real untrash
        real = next((self.rig.state / 'trash').iterdir())
        (self.rig.state / 'untrash-refuses').write_text(real.name)
        self.viewer.act('undo')
        status = self.viewer.until(lambda s: s['undo'] == 0 and "your edit stays" in s['toast'], message='no word: ' + self.viewer.status()['toast'])
        self.assertEqual(Image.open(self.big).size, (100, 60), 'the edited picture is back at its path')
        self.assertEqual([call[0] for call in self.rig.calls() if call[0] in ('trash', 'untrash')],
                         ['untrash', 'trash', 'untrash', 'untrash'], 'check, trash edited, failed untrash, edited back')

    def test_the_undo_of_a_saved_copy_follows_a_rename(self):
        self.edit()
        self.viewer.act('editSetCrop', '0,0,100,60')
        self.viewer.act('editSave')
        copy = str(self.rig.photos / 'd-big-edited.png')
        self.viewer.until(lambda s: s['mode'] == 'view' and s['path'] == copy and s['undo'] == 1, message='no copy')
        self.assertEqual(self.viewer.act('renameTo', 'mine.png'), 'ok')
        renamed = str(self.rig.photos / 'mine.png')
        self.viewer.until(lambda s: s['path'] == renamed, message='no rename')
        self.assertEqual(self.viewer.status()['undo'], 1)
        self.viewer.act('undo')
        status = self.viewer.until(lambda s: s['undo'] == 0 and s['count'] == 4, message='undo did not drop the renamed copy')
        self.assertTrue(any(call[:2] == ['trash', renamed] for call in self.rig.calls()))
        self.assertEqual(status['path'], self.big)

    def test_a_stranger_at_the_old_name_is_never_trashed_by_undo(self):
        self.edit()
        self.viewer.act('editSetCrop', '0,0,100,60')
        self.viewer.act('editSave')
        copy = self.rig.photos / 'd-big-edited.png'
        self.viewer.until(lambda s: s['mode'] == 'view' and s['path'] == str(copy) and s['undo'] == 1, message='no copy')
        copy.rename(self.rig.photos / 'moved-by-hand.png')           # behind the viewer's back
        stranger = self.rig.picture('d-big-edited.png', 20, 20)      # an unrelated file at the old name
        self.viewer.act('undo')
        status = self.viewer.until(lambda s: s['undo'] == 0 and 'was changed after it was saved' in s['toast'], message='no word')
        self.assertTrue(Path(stranger).exists())
        self.assertEqual(self.rig.calls().count(['trash', stranger]), 0)

    def test_the_editor_keeps_its_own_file_when_the_list_changes_under_it(self):
        from PIL import Image
        (self.rig.state / 'list-delay').write_text('1.2')
        self.assertEqual(self.viewer.open([self.big]), 'ok')
        self.viewer.until(lambda s: s['path'] == self.big and s['loaded'], message='did not load')
        self.viewer.act('crop')
        self.viewer.until(lambda s: s['mode'] == 'edit', message='edit')
        (self.rig.state / 'list-override.json').write_text(json.dumps({'paths': self.paths, 'index': 0}))
        self.viewer.act('editSetCrop', '0,0,100,60')
        status = self.viewer.until(lambda s: s['path'] == self.paths[0], seconds=8, message='the list did not change under the editor')
        self.assertEqual(status['mode'], 'edit')
        self.assertEqual(self.viewer.act('editSave'), 'ok')
        self.assertEqual(self.saved_spec()['source'], self.big, 'the file the editor was opened on, not the one the list moved to')
        self.assertEqual(Image.open(self.big).size, (200, 120), 'the other photo and the original were not touched')
        self.assertTrue((self.rig.photos / 'd-big-edited.png').exists())

    def test_a_still_gif_and_a_still_webp_can_be_edited_a_moving_one_cannot(self):
        from PIL import Image
        for name, fmt in (('still.gif', 'GIF'), ('still.webp', 'WEBP')):
            path = self.rig.photos / name
            Image.new('RGB', (40, 30), (20, 90, 160)).save(path, fmt)
            self.assertEqual(self.viewer.open([str(path), self.paths[0]]), 'ok')
            status = self.viewer.until(lambda s: s['path'] == str(path) and s['loaded'], message=name + ' did not load')
            self.assertEqual(status['editReason'], '', name)
            self.assertEqual(self.viewer.act('crop'), 'ok')
            status = self.viewer.until(lambda s: s['mode'] == 'edit', message=name + ' did not enter edit')
            self.assertEqual((status['edit']['width'], status['edit']['height']), (40, 30))
            self.viewer.act('editCancel')
            self.viewer.until(lambda s: s['mode'] == 'view', message='left')
        moving = self.rig.photos / 'moving.webp'
        frames = [Image.new('RGB', (40, 30), (40 * i + 20, 90, 60)) for i in range(3)]
        frames[0].save(moving, save_all=True, append_images=frames[1:], duration=60, loop=0)
        self.assertEqual(self.viewer.open([str(moving), self.paths[0]]), 'ok')
        status = self.viewer.until(lambda s: s['path'] == str(moving) and s['loaded'], message='moving webp did not load')
        self.assertEqual(status['editReason'], "Animated pictures can't be edited")

    def test_the_spec_carries_the_oriented_size(self):
        self.open_big()
        self.viewer.act('rotateRight')
        self.viewer.until(lambda s: s['quarter'] == 1, message='rotate')
        self.viewer.act('crop')
        self.viewer.until(lambda s: s['mode'] == 'edit', message='edit')
        self.viewer.act('editSave')
        self.assertEqual(self.saved_spec()['size'], {'w': 120, 'h': 200})

    def test_overwrite_is_refused_for_a_format_that_cannot_be_written_back(self):
        from PIL import Image
        bmp = str(self.rig.photos / 'flat.bmp')
        Image.new('RGB', (60, 40), (1, 2, 3)).save(bmp)
        self.assertEqual(self.viewer.open([bmp, self.paths[0]]), 'ok')
        self.viewer.until(lambda s: s['path'] == bmp and s['loaded'], message='the bmp did not load')
        self.viewer.act('crop')
        status = self.viewer.until(lambda s: s['mode'] == 'edit', message='edit')
        self.assertFalse(status['edit']['canOverwrite'])
        self.assertEqual(self.viewer.act('editOverwrite'), 'ok')
        status = self.viewer.until(lambda s: s['toast'] == 'Only a copy can be saved for .bmp pictures', message='no reason given')
        self.assertEqual((status['mode'], status['edit']['saving']), ('edit', False))
        self.assertEqual(self.rig.specs(), [])

    def test_the_view_turn_is_what_the_save_writes(self):
        self.open_big()
        self.viewer.act('rotateRight')
        self.viewer.act('flip')
        self.viewer.until(lambda s: s['quarter'] == 1 and s['flipped'], message='rotate and flip')
        self.viewer.act('crop')
        status = self.viewer.until(lambda s: s['mode'] == 'edit', message='edit')
        edit = status['edit']
        self.assertEqual((edit['quarter'], edit['flip'], edit['width'], edit['height']), (1, True, 120, 200), 'edited as it was on screen')
        self.assertEqual(edit['crop'], {'x': 0, 'y': 0, 'w': 120, 'h': 200})
        self.viewer.act('editSave')
        spec = self.saved_spec()
        self.assertEqual((spec['quarter'], spec['flip'], spec['crop']), (1, True, None), 'the whole picture is no crop')
        self.viewer.until(lambda s: s['mode'] == 'view', message='saved')
        from PIL import Image
        self.assertEqual(Image.open(self.rig.photos / 'd-big-edited.png').size, (120, 200))

    def test_a_refusal_stays_in_the_editor_with_the_helpers_words(self):
        locked = self.rig.picture('locked-big.png', 200, 120)
        self.assertEqual(self.viewer.open([locked]), 'ok')
        self.viewer.until(lambda s: s['visible'] and s['path'] == locked and s['loaded'], message='did not load')
        self.viewer.act('markup')
        self.viewer.until(lambda s: s['mode'] == 'edit', message='edit')
        self.viewer.act('editAddOp', json.dumps({'kind': 'box', 'points': [{'x': 5, 'y': 5}, {'x': 50, 'y': 40}]}))
        self.viewer.act('editSave')
        status = self.viewer.until(lambda s: s['toastTone'] == 'danger', message='no refusal shown')
        self.assertEqual((status['toast'], status['mode'], status['edit']['saving'], status['edit']['ops']), ('It is protected', 'edit', False, 1))
        folder = self.rig.runtime / 'goose-viewer'
        self.assertTrue(ns.wait_for(lambda: not list(folder.glob('edit-*.png')), 8, 0.1), 'the overlay of a refused save is cleaned up')
        self.assertEqual(self.viewer.status()['count'], 5)
        # ...and the person can try again or leave.
        self.viewer.act('editCancel')
        self.viewer.until(lambda s: s['edit'] and s['edit']['confirm'], message='asks to discard')
        self.viewer.act('editDiscard')
        self.viewer.until(lambda s: s['mode'] == 'view', message='left')


class StaticTest(unittest.TestCase):
    """What must hold of the files whatever Quickshell does (no Qt needed)."""

    def qml(self):
        return sorted(VIEWER.glob('*.qml'))

    def test_the_window_starts_hidden_and_has_the_app_id_the_desktop_entry_matches(self):
        shell = (VIEWER / 'shell.qml').read_text()
        self.assertEqual(shell.splitlines()[0], '//@ pragma AppId goose-viewer')
        block = shell.split('FloatingWindow {', 1)[1].split('Viewer {', 1)[0]
        self.assertIn('visible: false', block, 'a restart must never map a window')
        self.assertNotIn('visible: true', block)

    def test_surface_files_carry_no_colour_literals(self):
        import re
        for path in self.qml():
            text = path.read_text()
            self.assertEqual(re.findall(r'(?<![&\w])#[0-9a-fA-F]{3,8}\b', text), [], path.name)
            self.assertEqual(re.findall(r'Qt\.rgba\(|"transparent"', text), [], path.name)

    def test_the_kit_link_is_relative_so_a_checkout_uses_its_own_kit(self):
        self.assertEqual(os.readlink(VIEWER / 'style'), '../goose-style')

    def test_send_to_is_in_all_three_doors_and_no_v2_hook_is_left(self):
        toolbar = (VIEWER / 'Toolbar.qml').read_text()
        grid = (VIEWER / 'FolderGrid.qml').read_text()
        menu = (VIEWER / 'ActionsMenu.qml').read_text()
        send = (VIEWER / 'SendMenu.qml').read_text()
        self.assertIn('label: "Send to"', toolbar)
        self.assertIn('label: "Send selected', grid)
        self.assertIn('SendMenu {', menu)
        self.assertIn('title: "Send to"', send)
        # the menu raises `choose` for the three kinds; each door wires onChoose (the menu has no handler of its own)
        self.assertIn('signal choose', send)
        for row in ('choose("gaggle")', 'choose("phone")', 'choose("email")'):
            self.assertIn(row, send)
        self.assertNotIn('onChoose', send)
        for door in (menu, (VIEWER / 'Viewer.qml').read_text()):
            self.assertIn('onChoose: kind =>', door)
        # in the order of the board: after the copy entries, before Open in
        self.assertLess(menu.index('text: "Copy for Files"'), menu.index('SendMenu {'))
        self.assertLess(menu.index('SendMenu {'), menu.index('AppsMenu {'))
        # the grid's button sits between the copy buttons and Trash
        self.assertLess(grid.index('id: copyForFilesButton'), grid.index('id: sendButton'))
        self.assertLess(grid.index('id: sendButton'), grid.index('id: trashButton'))
        for path in self.qml():
            self.assertNotIn('TODO(v2)', path.read_text(), path.name)
        # Crop and Mark up are real buttons and menu entries
        for label in ('label: "Crop"', 'label: "Mark up"'):
            self.assertIn(label, toolbar)
        for label in ('text: "Crop"', 'text: "Mark up"'):
            self.assertIn(label, menu)

    def test_every_send_command_goes_through_the_helper(self):
        """Send calls are Helper.run([...]), which makes `<program> helper <command> ...`: the viewer starts nothing itself."""
        viewer = (VIEWER / 'Viewer.qml').read_text()
        for command in ('send-targets', 'gaggle-chats', 'gaggle-send', 'phone-send', 'email'):
            self.assertIn('["%s"' % command, viewer, command)

    def test_no_drag_and_drop_anywhere(self):
        """2026-11-12: a Wayland drag from this viewer trapped the owner's mouse. Pointer tracking is MouseArea,
        DragHandler or PointHandler inside the window; no Drag.* attached properties, DropArea or startDrag in code."""
        import re
        for path in self.qml():
            code = '\n'.join(line for line in path.read_text().splitlines() if not line.strip().startswith('//'))
            self.assertIsNone(re.search(r'\bDrag\.\w+|DropArea\s*\{|startDrag', code), path.name)

    def test_every_icon_button_has_a_name(self):
        for path in self.qml():
            text = path.read_text()
            for block in text.split('GooseIconButton {')[1:]:
                head = block.split('}', 1)[0]
                self.assertTrue('hint:' in head or 'Accessible.name' in head, path.name + ': ' + head[:80])
            for block in text.split('ViewerButton {')[1:]:
                head = block.split('\n        }', 1)[0] if '\n        }' in block else block
                self.assertIn('label:', head, path.name + ': ' + head[:80])


class NoHelperTest(unittest.TestCase):
    @NEEDS
    def test_a_missing_helper_does_not_break_the_viewer(self):
        rig = Rig()
        self.addCleanup(rig.close)
        path = rig.photo('a.png')
        viewer = rig.start(GOOSE_VIEW_HELPER=str(rig.work / 'not-installed'))
        self.addCleanup(viewer.stop)
        self.assertTrue(viewer.ready(), viewer.log())
        self.assertEqual(viewer.open([path]), 'ok')
        status = viewer.until(lambda s: s['visible'] and s['path'] == path, message='did not open without the helper')
        self.assertEqual(status['count'], 1, 'with no listing, the one photo is the list')
        viewer.act('copyImage')
        status = viewer.until(lambda s: s['toastTone'] == 'danger', message='no message about the missing helper')
        self.assertIn("Couldn't copy", status['toast'])


if __name__ == '__main__':
    unittest.main()
