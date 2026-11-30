"""Renders of the dock with the Gaggle beads on a private Xvfb: the real DesktopDock on a busy wallpaper, at 1920 and 2560 wide.

The GPU path (OpenGL under Mesa's software rasteriser) renders the photo's circular mask and the shadows; the display is a
private Xvfb on a high number (200 and up, only after checking its lock and socket are not there; never -displayfd, which
can take :0 and delete Xwayland's socket). Quickshell runs under `env -i` with only the display, a scratch HOME and runtime
directory, no Wayland or Hyprland, no session bus. The photo comes from the fake core of tests/fixtures/fake_gaggle_beads.py.

    python3 tests/gaggle_beads_shots.py OUTDIR [WIDTH ...]     (default 1920 2560)
Needs quickshell, Xvfb, ImageMagick's `import` and python's PIL.
"""
import json
import os
from pathlib import Path
import random
import shutil
import subprocess
import sys
import tempfile
import time
import importlib.util

ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / 'tests/fixtures'


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, str(path))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


harness = load('gaggle_beads_shots_harness', ROOT / 'tests/test_background_apps_ui.py')
fake = load('fake_gaggle_beads', FIXTURES / 'fake_gaggle_beads.py')


def free_display():
    start = 200 + os.getpid() % 300
    for n in list(range(start, 520)) + list(range(200, start)):
        if not Path('/tmp/.X%d-lock' % n).exists() and not Path('/tmp/.X11-unix/X%d' % n).exists():
            return n
    raise RuntimeError('no free display in :200-:519')


class Xvfb:
    def __enter__(self):
        for _ in range(20):
            n = free_display()
            self.proc = subprocess.Popen(['Xvfb', ':%d' % n, '-screen', '0', '2560x600x24', '-nolisten', 'tcp', '-nolisten', 'local'],
                                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env={'PATH': '/usr/bin:/bin'})
            sock, lock = Path('/tmp/.X11-unix/X%d' % n), Path('/tmp/.X%d-lock' % n)
            for _ in range(200):
                if self.proc.poll() is not None or sock.exists():
                    break
                time.sleep(0.025)
            try:
                if self.proc.poll() is None and sock.exists() and int(lock.read_text().strip()) == self.proc.pid:
                    self.display = ':%d' % n
                    return self
            except (OSError, ValueError):
                pass
            if self.proc.poll() is None:
                self.proc.terminate()
                self.proc.wait(timeout=5)
        raise RuntimeError('no private Xvfb')

    def __exit__(self, *exc):
        self.proc.terminate()
        try:
            self.proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.proc.kill()


def wallpaper(path, width, height):
    """A busy wallpaper: gradient, blobs and speckle, the sort a bubble without a surface behind it has to read on."""
    from PIL import Image, ImageDraw, ImageFilter
    rng = random.Random(17)
    img = Image.new('RGB', (width, height))
    px = img.load()
    for y in range(height):
        for x in range(width):
            px[x, y] = (40 + x * 90 // width, 60 + y * 60 // height, 110 + (x + y) * 50 // (width + height))
    draw = ImageDraw.Draw(img, 'RGBA')
    for _ in range(60):
        cx, cy, r = rng.randrange(width), rng.randrange(height), rng.randrange(30, 220)
        draw.ellipse([cx - r, cy - r, cx + r, cy + r], fill=(rng.randrange(256), rng.randrange(256), rng.randrange(256), 70))
    img = img.filter(ImageFilter.GaussianBlur(6))
    draw = ImageDraw.Draw(img)
    for _ in range(width * height // 400):
        x, y = rng.randrange(width), rng.randrange(height)
        draw.point((x, y), fill=(255, 255, 255))
    img.save(path)


def items(core, with_sentinel=False):
    """The core's list for a render: a photo with news, a mention in a quiet group, a reaction, two I have read, three more with news."""
    def last(text, mine=False, sender=''):
        return {'from_me': mine, 'text': text, 'sender': sender, 'at': fake.iso(1)}
    thumb = core.signed('/v1/media/7/thumbnail?size=96')
    return {'rev': 'shot', 'items': [
        {'key': 'person:12', 'type': 'person', 'person_id': 12, 'name': 'Chiara Rossi', 'avatar_thumb': thumb, 'networks': ['whatsapp'],
         'news': True, 'unread': 2, 'unread_chats': [121, 122], 'last_at': fake.iso(1), 'last': last('Perfetto! A stasera')},
        {'key': 'chat:5', 'type': 'group', 'chat_id': 5, 'name': 'Climbing crew', 'networks': ['whatsapp'], 'quiet': True, 'news': True,
         'unread': 31, 'mentions': 1, 'last_at': fake.iso(2), 'last': last('who has the rope this weekend?', sender='Jonas')},
        {'key': 'person:3', 'type': 'person', 'person_id': 3, 'name': 'Alex Rivera', 'networks': ['telegram'], 'news': True, 'unread': 0,
         'reactions': 1, 'reaction_emoji': '\U0001F525', 'unread_chats': [31], 'last_at': fake.iso(40), 'last': last('See you!!', mine=True)},
        {'key': 'person:21', 'type': 'person', 'person_id': 21, 'name': 'Sam Okafor', 'networks': ['telegram'], 'news': False,
         'last_at': fake.iso(4), 'last': last('You are welcome', mine=True)},
        {'key': 'person:8', 'type': 'person', 'person_id': 8, 'name': 'Dana', 'networks': ['whatsapp'], 'news': False,
         'last_at': fake.iso(12), 'last': last('ok')},
        {'key': 'person:9', 'type': 'person', 'person_id': 9, 'name': 'Mina Park', 'networks': ['whatsapp'], 'news': True, 'unread': 4,
         'unread_chats': [91], 'last_at': fake.iso(3), 'last': last('Are we still on for Saturday?')},
        {'key': 'person:10', 'type': 'person', 'person_id': 10, 'name': 'Leo', 'networks': ['whatsapp'], 'news': True, 'unread': 1,
         'unread_chats': [101], 'last_at': fake.iso(5), 'last': last('hi')}]}


def compose(dest, card, width):
    """Crops the private display to the window and puts the hover card's own pixels (with their alpha) over the black box a
    bare X server draws for a transparent popup window."""
    from PIL import Image
    img = Image.open(dest).convert('RGBA').crop((0, 0, width, 360))
    if card.exists():
        px = img.load()
        xs, ys = [], []
        for y in range(360):
            for x in range(width):
                if px[x, y][:3] == (0, 0, 0):
                    xs.append(x)
                    ys.append(y)
        if xs:
            layer = Image.open(card).convert('RGBA')
            left, top = min(xs), min(ys)
            # The black box is the popup window: the card's image is the window's content.
            # What lies under a transparent window is the desktop's: the wallpaper is not in a bare X's popup, so keep what was behind it.
            img.paste(Image.alpha_composite(wallpaper_under(dest, left, top, layer.size), layer), (left, top))
    img.convert('RGB').save(dest)


def wallpaper_under(dest, left, top, size):
    from PIL import Image
    base = Image.open(str(dest) + '.wall.png').convert('RGBA')
    return base.crop((left, top, left + size[0], top + size[1]))


def shoot(out, width, count=None, hover=0, name=None):
    """One render; returns the PNG path. `count` shows only the first conversations."""
    out = Path(out)
    out.mkdir(parents=True, exist_ok=True)
    name = name or ('beads-%d' % width)
    dest = out / (name + '.png')
    with tempfile.TemporaryDirectory(prefix='beads-shot-') as folder, Xvfb() as x:
        folder = Path(folder)
        core = fake.Core(folder / 'gaggle')
        core.start()
        runtime = Path(tempfile.mkdtemp(prefix='goose-qs-rt-', dir='/tmp'))
        try:
            os.chmod(runtime, 0o700)
            harness.surface(folder / 'surface')
            wallpaper(folder / 'wallpaper.png', width, 360)
            shutil.copy(folder / 'wallpaper.png', str(dest) + '.wall.png')
            data = items(core)
            if count is not None:
                data['items'] = data['items'][:count]
            text = (FIXTURES / 'gaggle_beads_shot.qml').read_text()
            for old, new in (('WIDTH', str(width)), ('WALLPAPER', str(folder / 'wallpaper.png')), ('CORE_PORT', str(core.port)),
                             ('ITEMS', json.dumps(data)), ('HOVER', str(hover)), ('CARD_PNG', str(folder / 'card.png'))):
                text = text.replace(old, new)
            env = harness.quickshell_environment(runtime, folder / 'home', 'unix:path=%s/no-session-bus' % runtime)
            env.update(QT_QPA_PLATFORM='xcb', DISPLAY=x.display)
            env.pop('QT_QUICK_BACKEND', None)
            (folder / 'surface/main.qml').write_text(text)
            proc = subprocess.Popen([harness.QUICKSHELL, '-p', str(folder / 'surface/main.qml'), '--no-color'], env=env,
                                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, stdin=subprocess.DEVNULL)
            logs = []
            deadline = time.time() + 60
            try:
                for line in proc.stdout:
                    logs.append(line)
                    if 'READY' in line and 'qml:' in line:
                        subprocess.run(['import', '-display', x.display, '-window', 'root', str(dest)], check=True,
                                       env={'PATH': '/usr/bin:/bin', 'HOME': str(folder)}, timeout=30)
                        break
                    if time.time() > deadline:
                        break
            finally:
                proc.terminate()
                try:
                    proc.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    proc.kill()
            if not dest.exists():
                raise RuntimeError('no render:\n' + ''.join(logs)[-3000:])
            compose(dest, folder / 'card.png', width)
        finally:
            core.close()
            shutil.rmtree(runtime, ignore_errors=True)
    Path(str(dest) + '.wall.png').unlink()
    return dest


if __name__ == '__main__':
    target = Path(sys.argv[1])
    for w in [int(a) for a in sys.argv[2:]] or [1920, 2560]:
        print(shoot(target, w))
