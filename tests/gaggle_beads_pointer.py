"""The dock's Gaggle beads under a REAL pointer: XTest events on a private Xvfb, into the real DesktopDock (tests/fixtures/
gaggle_beads_pointer.qml). It proves what the offscreen fixtures cannot: that a plain click opens a bubble's conversation in a window of its own (Pop out) and nothing changes under the
pointer (no x), that a right click opens the bubble's menu (a popup of its own) and a click on one of its rows asks the right thing,
that Close bubble and a middle click close it and never open the chat, that a click outside or Escape dismisses the menu where an X
server can (the compositor's popup grab is a live check), that "+N" opens and closes the list, and what a row's x, its menu and a click
on a row ask.

The display is a private Xvfb on a high number (200 and up, only after checking its lock and socket are not there; never
-displayfd, which can take :0 and delete Xwayland's socket). Quickshell runs under `env -i` with only the display, a scratch HOME
and runtime directory, no Wayland or Hyprland, no session bus. The pointer is XTest on that display only (libXtst through ctypes).

    python3 tests/gaggle_beads_pointer.py OUTDIR     writes the renders beads-hover.png, beads-menu.png, menu-zoom.png, beads-list.png and beads-list-menu.png there
Needs quickshell, Xvfb, ImageMagick's `import` and python's PIL.
"""
import ctypes
import ctypes.util
import importlib.util
import json
import os
from pathlib import Path
import queue
import shutil
import subprocess
import sys
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / 'tests/fixtures'


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, str(path))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


shots = load('gaggle_beads_pointer_shots', ROOT / 'tests/gaggle_beads_shots.py')
harness = shots.harness
fake = shots.fake


class Pointer:
    """XTest on one display: motion and buttons, nothing else."""

    def __init__(self, display):
        self.x11 = ctypes.CDLL(ctypes.util.find_library('X11'))
        self.xtst = ctypes.CDLL(ctypes.util.find_library('Xtst'))
        self.x11.XOpenDisplay.restype = ctypes.c_void_p
        self.x11.XOpenDisplay.argtypes = [ctypes.c_char_p]
        for fn in (self.xtst.XTestFakeMotionEvent,):
            fn.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_ulong]
        self.xtst.XTestFakeButtonEvent.argtypes = [ctypes.c_void_p, ctypes.c_uint, ctypes.c_int, ctypes.c_ulong]
        self.x11.XFlush.argtypes = [ctypes.c_void_p]
        self.x11.XCloseDisplay.argtypes = [ctypes.c_void_p]
        self.x11.XStringToKeysym.restype = ctypes.c_ulong
        self.x11.XStringToKeysym.argtypes = [ctypes.c_char_p]
        self.x11.XKeysymToKeycode.restype = ctypes.c_ubyte
        self.x11.XKeysymToKeycode.argtypes = [ctypes.c_void_p, ctypes.c_ulong]
        self.xtst.XTestFakeKeyEvent.argtypes = [ctypes.c_void_p, ctypes.c_uint, ctypes.c_int, ctypes.c_ulong]
        self.dpy = self.x11.XOpenDisplay(display.encode())
        if not self.dpy:
            raise RuntimeError('cannot open ' + display)

    def move(self, x, y, steps=4):
        # A few steps, as a hand does: a hover handler wants motion, not a jump.
        for i in range(1, steps + 1):
            self.xtst.XTestFakeMotionEvent(self.dpy, -1, int(self.x0 + (x - self.x0) * i / steps), int(self.y0 + (y - self.y0) * i / steps), 0)
            self.x11.XFlush(self.dpy)
            time.sleep(0.03)
        self.x0, self.y0 = x, y

    x0 = 5
    y0 = 5

    def click(self, button=1):
        self.xtst.XTestFakeButtonEvent(self.dpy, button, 1, 0)
        self.x11.XFlush(self.dpy)
        time.sleep(0.06)
        self.xtst.XTestFakeButtonEvent(self.dpy, button, 0, 0)
        self.x11.XFlush(self.dpy)
        time.sleep(0.15)

    def key(self, name):
        code = self.x11.XKeysymToKeycode(self.dpy, self.x11.XStringToKeysym(name.encode()))
        self.xtst.XTestFakeKeyEvent(self.dpy, code, 1, 0)
        self.x11.XFlush(self.dpy)
        time.sleep(0.06)
        self.xtst.XTestFakeKeyEvent(self.dpy, code, 0, 0)
        self.x11.XFlush(self.dpy)
        time.sleep(0.15)

    def close(self):
        self.x11.XCloseDisplay(self.dpy)


class Run:
    """One Quickshell on a private Xvfb with a line reader."""

    def __init__(self, width=1920):
        self.width = width
        self.lines = []
        self.pos = {}
        self.states = []
        self.asked = []
        self.q = queue.Queue()

    def __enter__(self):
        self.xvfb = shots.Xvfb().__enter__()
        self.folder = Path(tempfile.mkdtemp(prefix='beads-pointer-'))
        core = fake.Core(self.folder / 'gaggle')
        self.runtime = Path(tempfile.mkdtemp(prefix='goose-qs-rt-', dir='/tmp'))
        os.chmod(self.runtime, 0o700)
        harness.surface(self.folder / 'surface')
        shots.wallpaper(self.folder / 'wallpaper.png', self.width, 360)
        data = shots.items(core)
        self.list_png = self.folder / 'list.png'
        self.card_png = self.folder / 'card.png'
        self.menu_png = self.folder / 'menu.png'
        self.ov_png = self.folder / 'ov.png'
        text = (FIXTURES / 'gaggle_beads_pointer.qml').read_text()
        for old, new in (('WIDTH', str(self.width)), ('WALLPAPER', str(self.folder / 'wallpaper.png')), ('ITEMS', json.dumps(data)),
                         ('LIST_PNG', str(self.list_png)), ('CARD_PNG', str(self.card_png)), ('MENU_PNG', str(self.menu_png)), ('OV_PNG', str(self.ov_png))):
            text = text.replace(old, new)
        # (the fake core is only a source of the signed thumbnail link; the model is in test mode and asks nobody)
        env = harness.quickshell_environment(self.runtime, self.folder / 'home', 'unix:path=%s/no-session-bus' % self.runtime)
        env.update(QT_QPA_PLATFORM='xcb', DISPLAY=self.xvfb.display)
        env.pop('QT_QUICK_BACKEND', None)
        (self.folder / 'surface/main.qml').write_text(text)
        self.proc = subprocess.Popen([harness.QUICKSHELL, '-p', str(self.folder / 'surface/main.qml'), '--no-color'], env=env,
                                     stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, stdin=subprocess.DEVNULL)
        threading.Thread(target=self.read, daemon=True).start()
        self.core = core
        return self

    def read(self):
        for line in self.proc.stdout:
            self.q.put(line.rstrip('\n'))
        self.q.put(None)

    def pump(self, timeout=0.05):
        try:
            line = self.q.get(timeout=timeout)
        except queue.Empty:
            return False
        if line is None:
            return False
        self.lines.append(line)
        if 'qml: POS ' in line:
            _, _, rest = line.partition('qml: POS ')
            name, x, y = rest.split()
            self.pos[name] = (int(x), int(y))
        elif 'qml: STATE ' in line:
            self.states.append(json.loads(line.partition('qml: STATE ')[2]))
        elif 'qml: ASKED ' in line:
            what, _, last = line.partition('qml: ASKED ')[2].partition(' ')
            self.asked.append((what, json.loads(last)))
        return True

    def wait(self, marker=None, cond=None, timeout=30):
        end = time.time() + timeout
        while time.time() < end:
            while self.pump(0.02):
                pass
            if marker and any(marker in line for line in self.lines):
                return True
            if cond and cond():
                return True
        raise RuntimeError('timed out waiting for %s\n%s' % (marker or 'a condition', '\n'.join(self.lines[-30:])))

    def settle(self, seconds=0.4):
        end = time.time() + seconds
        while time.time() < end:
            self.pump(0.02)

    def screenshot(self, dest, popup_png, corner):
        """The private display cropped to the dock, with the popup's own pixels (alpha and all) over the black box a bare X
        server draws for a transparent popup window (it sits at `corner`, as the fixture reported)."""
        from PIL import Image
        dest = Path(dest)
        subprocess.run(['import', '-display', self.xvfb.display, '-window', 'root', str(dest)], check=True,
                       env={'PATH': '/usr/bin:/bin', 'HOME': str(self.folder)}, timeout=30)
        img = Image.open(dest).convert('RGBA').crop((0, 0, self.width, 360))
        layer = Image.open(popup_png).convert('RGBA')
        x, y = self.pos[corner]
        # The popup window is the black box that starts at `corner`; the grabbed layer may be a little larger than it.
        black = img.convert('RGB').load()
        w = h = 0
        while x + w < self.width and black[x + w, y + 8][:3] == (0, 0, 0):
            w += 1
        while y + h < 360 and black[x + 8, y + h][:3] == (0, 0, 0):
            h += 1
        layer = layer.crop((0, 0, min(w, layer.size[0]), min(h, layer.size[1])))
        wall = Image.open(self.folder / 'wallpaper.png').convert('RGBA').crop((x, y, x + layer.size[0], y + layer.size[1]))
        img.paste(Image.alpha_composite(wall, layer), (x, y))
        img.convert('RGB').save(dest)

    def zoom(self, src, dest, corner, popup_png, factor=3):
        """The composed render cropped to the popup and the bubble it points at, enlarged, for looking at the words."""
        from PIL import Image
        img = Image.open(src).convert('RGB')
        layer = Image.open(popup_png)
        x, y = self.pos[corner]
        box = (max(0, x - 16), max(0, y - 16), min(img.size[0], x + layer.size[0] + 16), min(img.size[1], y + layer.size[1] + 90))
        crop = img.crop(box)
        crop.resize((crop.size[0] * factor, crop.size[1] * factor), Image.LANCZOS).save(dest)

    def __exit__(self, *exc):
        self.proc.terminate()
        try:
            self.proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            self.proc.kill()
        self.core.close()
        self.xvfb.__exit__(*exc)
        shutil.rmtree(self.runtime, ignore_errors=True)
        shutil.rmtree(self.folder, ignore_errors=True)


def scenario(out=None, report=None):
    """Drives the pointer through the whole story. Returns a list of (name, ok, detail); with `out`, writes the renders there."""
    results = []

    def check(name, actual, expected):
        results.append((name, actual == expected, 'got %r, wanted %r' % (actual, expected)))

    with Run() as run:
        run.wait(marker='qml: READY')
        run.settle(0.3)
        pointer = Pointer(run.xvfb.display)
        try:
            beads = sorted(k for k in run.pos if k.startswith('bead'))
            check('five beads and +N are laid out', [len(beads), 'more' in run.pos], [5, True])
            last_state = lambda: run.states[-1] if run.states else {}

            def menu_for(name):
                """A right click on a bubble, and the wait for its menu to be up and laid out."""
                run.lines.clear()
                pointer.move(*run.pos[name])
                run.settle(0.3)
                pointer.click(3)
                run.wait(marker='qml: MENUED')
                run.settle(0.2)
            run.asked.clear()

            # Nothing changes under the pointer: no x appears, the badge stays, the hover card shows.
            pointer.move(60, 300)
            run.settle(0.3)
            marks = last_state()['marked'][:5]
            pointer.move(*run.pos['bead1'])
            run.settle(0.5)
            check('hovering a bubble changes nothing on it (no x, the marks stay) and opens no menu', [last_state()['marked'][:5], last_state()['menu']], [marks, False])
            if out:
                run.wait(marker='qml: CARDPNG')
                run.settle(0.2)
                run.screenshot(Path(out) / 'beads-hover.png', run.card_png, 'cardwin')
            pointer.move(60, 300)
            run.settle(0.3)

            # A plain click opens the conversation in a window of its own (Pop out).
            pointer.move(*run.pos['bead0'])
            run.settle(0.3)
            pointer.click(1)
            run.settle(0.3)
            check('a left click asks for the conversation in a window of its own, closes nothing, opens no menu', [run.asked, last_state()['menu']],
                  [[('popout', {'person_id': 12, 'popout': True})], False])
            run.asked.clear()

            # A right click opens the bubble's menu (a popup of its own) and asks for nothing.
            run.lines.clear()
            pointer.move(*run.pos['bead0'])
            run.settle(0.3)
            pointer.click(3)
            run.wait(marker='qml: MENUED')
            run.settle(0.5)
            check('a right click opens the menu for that bubble and asks for nothing', [last_state()['menu'], last_state()['menuKey'], run.asked], [True, 'person:12', []])
            check('the menu has its rows', sorted(k for k in run.pos if k.startswith('menu_')),
                  sorted('menu_' + i for i in ['popout', 'open', 'read', 'snooze-hour', 'snooze-tomorrow', 'close', 'close-others', 'close-all']))
            if out:
                run.wait(marker='qml: MENUPNG')
                run.screenshot(Path(out) / 'beads-menu.png', run.menu_png, 'menuwin')
                run.zoom(Path(out) / 'beads-menu.png', Path(out) / 'menu-zoom.png', 'menuwin', run.menu_png)

            # Pop out asks the core for a window of its own.
            pointer.move(*run.pos['menu_popout'])
            run.settle(0.3)
            pointer.click(1)
            run.settle(0.4)
            check('Pop out (the menu first row, the action of a click) asks for the conversation in a window of its own, and the menu goes', [run.asked, last_state()['menu']],
                  [[('popout', {'person_id': 12, 'popout': True})], False])
            run.asked.clear()

            # Mark as read reads the person's unread chats.
            menu_for('bead0')
            pointer.move(*run.pos['menu_read'])
            run.settle(0.3)
            pointer.click(1)
            run.settle(0.4)
            check('Mark as read reads both of their chats (one request each)', [[a[0] for a in run.asked], last_state()['menu']], [['read', 'read'], False])
            run.asked.clear()

            # Open in Messenger (the second row) asks for a plain open of the main window: no popout key.
            menu_for('bead0')
            pointer.move(*run.pos['menu_open'])
            run.settle(0.3)
            pointer.click(1)
            run.settle(0.4)
            check('Open in Gaggle asks for a plain open (no popout key) and the menu goes', [run.asked, last_state()['menu']],
                  [[('open', None)], False])
            run.asked.clear()

            # Close bubble closes, and never opens the chat.
            menu_for('bead0')
            pointer.move(*run.pos['menu_close'])
            run.settle(0.3)
            pointer.click(1)
            run.settle(0.4)
            check('Close bubble asks to close that bubble, opens nothing, and the menu goes', [run.asked, last_state()['menu']],
                  [[('close', {'key': 'person:12'})], False])
            run.asked.clear()

            # A click outside dismisses the menu (a real X server grabs a popup like this; the compositor's grab is a live check).
            menu_for('bead3')
            pointer.move(60, 300)
            run.settle(0.2)
            pointer.click(1)
            run.settle(0.5)
            # (An X server has no popup grab: this click lands on the wallpaper and the menu stays. Hyprland's compositor dismisses a grabbing
            # popup on a click outside it, as it does the "+N" list: PopupWindow.grabFocus is true, held by the dock fixture. A live check.)
            check('a click outside asks for nothing and opens nothing', [run.asked, [a[0] for a in run.asked if a[0] == 'open']], [[], []])
            pointer.move(*run.pos['menu_open'])
            run.settle(0.2)
            pointer.key('Escape')
            run.settle(0.4)
            check('Escape dismisses the menu', last_state()['menu'], False)

            # Escape dismisses it too.
            menu_for('bead4')
            pointer.move(*run.pos['menu_open'])
            run.settle(0.2)
            pointer.key('Escape')
            run.settle(0.4)
            check('Escape dismisses the menu, and asks for nothing', [last_state()['menu'], run.asked], [False, []])

            # A group's bell: the quiet group says "on", and a click turns it on.
            menu_for('bead1')
            pointer.move(*run.pos['menu_quiet'])
            run.settle(0.3)
            pointer.click(1)
            run.settle(0.4)
            check('the quiet group\'s bell is turned on', run.asked, [('quiet', {'quiet': False})])
            run.asked.clear()

            # A middle click on a bubble closes it too (never opens it).
            pointer.move(*run.pos['bead2'])
            run.settle(0.3)
            pointer.click(2)
            run.settle(0.3)
            check('a middle click asks to close, and opens nothing', [run.asked, last_state()['menu']], [[('close', {'key': 'person:3'})], False])
            run.asked.clear()

            # "+N" opens the list; a click outside dismisses it.
            pointer.move(*run.pos['more'])
            run.settle(0.3)
            pointer.click(1)
            run.wait(marker='qml: LISTED')
            run.wait(marker='qml: LISTPNG')
            run.settle(0.4)
            check('a click on +N opens the list', last_state().get('list'), True)
            check('the list has a row for each hidden conversation, each with its x, and Close all',
                  [sorted(k for k in run.pos if k.startswith('row') and not k.startswith('rowx')), 'closeall' in run.pos], [['row0', 'row1'], True])
            if out:
                run.screenshot(Path(out) / 'beads-list.png', run.list_png, 'listwin')
            pointer.move(*run.pos['rowx1'])
            run.settle(0.3)
            pointer.click(1)
            run.settle(0.3)
            check("a row's x closes just that bubble and leaves the list open", [run.asked, last_state().get('list')],
                  [[('close', {'key': 'person:10'})], True])
            run.asked.clear()
            # A right click on a row turns the card into that bubble's menu; a row of it acts and the list goes.
            run.lines.clear()
            pointer.move(*run.pos['row1'])
            run.settle(0.3)
            pointer.click(3)
            run.wait(marker='qml: OVMENU')
            run.settle(0.4)
            check("a right click on a row shows its menu in the card (the list stays the one popup)", [last_state()['list'], last_state()['menu'], run.asked], [True, False, []])
            if out:
                run.wait(marker='qml: OVPNG')
                run.screenshot(Path(out) / 'beads-list-menu.png', run.ov_png, 'listwin')
            pointer.move(*run.pos['ovpopout'])
            run.settle(0.3)
            pointer.click(1)
            run.settle(0.5)
            check("Pop out from a row's menu asks for that conversation's window and the list goes", [run.asked, last_state().get('list')],
                  [[('popout', {'person_id': 10, 'popout': True})], False])
            run.asked.clear()
            pointer.move(*run.pos['more'])
            run.settle(0.3)
            pointer.click(1)
            run.wait(cond=lambda: last_state().get('list'))
            run.settle(0.5)
            pointer.move(*run.pos['row0'])
            run.settle(0.3)
            pointer.click(1)
            run.settle(0.5)
            check("a click on a row asks for that conversation's window and the list goes", [[a[0] for a in run.asked], last_state().get('list')], [['popout'], False])
            run.asked.clear()
        except RuntimeError as error:
            results.append(('the scenario ran to its end', False, str(error)[-1500:]))
        finally:
            pointer.close()
    return results


if __name__ == '__main__':
    target = Path(sys.argv[1])
    target.mkdir(parents=True, exist_ok=True)
    bad = 0
    for name, ok, detail in scenario(target):
        print(('PASS ' if ok else 'FAIL ') + name + ('' if ok else ': ' + detail))
        bad += 0 if ok else 1
    sys.exit(1 if bad else 0)
