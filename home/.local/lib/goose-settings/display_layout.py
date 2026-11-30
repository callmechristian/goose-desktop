#!/usr/bin/python3 -I
"""Preview, confirm and automatically revert Hyprland display positions."""
import fcntl
import json
import math
import os
from pathlib import Path
import re
import secrets
import subprocess
import sys
import time


HOME = Path.home()
GENERATED = HOME / '.config/hypr/display-layout.generated.lua'
STATE_DIR = HOME / '.cache/goose-settings'
PENDING = STATE_DIR / 'display-pending.json'
LOCK = STATE_DIR / 'display-layout.lock'
HELPER = Path(__file__).resolve()
TIMEOUT = 20
NAME = re.compile(r'[A-Za-z0-9_-]{1,40}\Z')


def command(*args):
    result = subprocess.run(['hyprctl', *args], capture_output=True, text=True, timeout=8)
    if result.returncode or 'error' in result.stdout.lower():
        raise ValueError((result.stderr or result.stdout or 'Hyprland rejected the display layout.').strip()[:240])
    return result.stdout


def monitors():
    data = json.loads(command('-j', 'monitors'))
    result = []
    for item in data:
        if item.get('disabled') or item.get('mirrorOf') not in ('none', None):
            continue
        name = item.get('name')
        scale = item.get('scale')
        if not isinstance(name, str) or not NAME.fullmatch(name) or not isinstance(scale, (int, float)) or scale <= 0:
            raise ValueError('A connected display has unsupported properties.')
        width, height = item['width'], item['height']
        if item.get('transform', 0) % 2:
            width, height = height, width
        logical_width = round(width / scale)
        logical_height = round(height / scale)
        refresh = ('%.3f' % item['refreshRate']).rstrip('0').rstrip('.')
        selected_mode = f"{item['width']}x{item['height']}@{refresh}"
        matching_modes = []
        for available in item.get('availableModes', []):
            try:
                resolution, rate = available.split('@', 1)
                if resolution == f"{item['width']}x{item['height']}":
                    matching_modes.append((abs(float(rate.rstrip('Hz')) - item['refreshRate']), available))
            except (ValueError, AttributeError):
                continue
        if matching_modes:
            difference, mode = min(matching_modes)
            if difference < 1:
                selected_mode = mode.removesuffix('Hz')
        result.append({'name': name, 'description': item.get('description') or name,
                       'width': logical_width, 'height': logical_height,
                       'x': item['x'], 'y': item['y'], 'scale': scale,
                       'mode': selected_mode,
                       'transform': item.get('transform', 0)})
    if not result:
        raise ValueError('No active displays were found.')
    return result


def _read_pending():
    try:
        return json.loads(PENDING.read_text())
    except FileNotFoundError:
        return None


def _write(path, content):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    temporary = path.with_name('.' + path.name + '-' + secrets.token_hex(6))
    try:
        with open(temporary, 'x') as stream:
            os.chmod(temporary, 0o600)
            stream.write(content)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, path)
    finally:
        temporary.unlink(missing_ok=True)


class Locked:
    def __enter__(self):
        STATE_DIR.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.fd = os.open(LOCK, os.O_RDWR | os.O_CREAT, 0o600)
        fcntl.flock(self.fd, fcntl.LOCK_EX)
        return self

    def __exit__(self, *_):
        os.close(self.fd)


def snapshot():
    pending = _read_pending()
    return {'displays': monitors(),
            'display_pending': {'token': pending['token'],
                                'seconds': max(0, math.ceil(pending['deadline'] - time.time()))}
            if pending else None}


def validate(positions, displays):
    if not isinstance(positions, list) or len(positions) != len(displays):
        raise ValueError('Position every connected display.')
    by_name = {item['name']: item for item in displays}
    if len(by_name) != len(displays):
        raise ValueError('Duplicate display names are unsupported.')
    placed = {}
    for item in positions:
        if not isinstance(item, dict) or set(item) != {'name', 'x', 'y'}:
            raise ValueError('Invalid display position.')
        name, x, y = item['name'], item['x'], item['y']
        if name not in by_name or name in placed or type(x) is not int or type(y) is not int:
            raise ValueError('Invalid display position.')
        if not -16384 <= x <= 16384 or not -16384 <= y <= 16384:
            raise ValueError('Keep display positions within the desktop layout.')
        placed[name] = {'name': name, 'x': x, 'y': y, 'width': by_name[name]['width'],
                        'height': by_name[name]['height']}
    if set(placed) != set(by_name):
        raise ValueError('Position every connected display.')
    rects = list(placed.values())
    neighbors = {item['name']: set() for item in rects}
    for i, left in enumerate(rects):
        for right in rects[i + 1:]:
            overlap_x = min(left['x'] + left['width'], right['x'] + right['width']) - max(left['x'], right['x'])
            overlap_y = min(left['y'] + left['height'], right['y'] + right['height']) - max(left['y'], right['y'])
            if overlap_x > 0 and overlap_y > 0:
                raise ValueError('Displays cannot overlap.')
            if (overlap_x == 0 and overlap_y > 0) or (overlap_y == 0 and overlap_x > 0):
                neighbors[left['name']].add(right['name'])
                neighbors[right['name']].add(left['name'])
    seen = {rects[0]['name']}
    frontier = list(seen)
    while frontier:
        for name in neighbors[frontier.pop()] - seen:
            seen.add(name)
            frontier.append(name)
    if len(seen) != len(rects):
        raise ValueError('Displays must share an edge so the pointer can cross.')
    return placed


# The laptop panel's two connector names: eDP-1 on the Intel GPU, eDP-2 when the ASUS MUX gives it to the
# NVIDIA GPU (a reboot switches). The saved line is written under both names, so the layout survives the switch
# either way; Hyprland ignores a rule for an output that isn't there.
PANEL_TWINS = {'eDP-1': 'eDP-2', 'eDP-2': 'eDP-1'}


def lua(displays, placed):
    lines = ['-- Saved from GoOSe Settings. Edit positions in Displays.']
    names = {item['name'] for item in displays}
    for item in displays:
        name = item['name']
        position = f"{placed[name]['x']}x{placed[name]['y']}"
        twin = PANEL_TWINS.get(name)
        for output in (name,) if twin is None or twin in names else (name, twin):
            lines.append('hl.monitor({ output = %s, mode = %s, position = %s, scale = %s, transform = %d })' % (
                json.dumps(output), json.dumps(item['mode']), json.dumps(position),
                format(item['scale'], '.6g'), item['transform']))
    return '\n'.join(lines) + '\n'


def _restore_config(pending):
    if pending['old_exists']:
        _write(GENERATED, pending['old_content'])
    else:
        GENERATED.unlink(missing_ok=True)


def _revert_locked(pending):
    _restore_config(pending)
    command('reload')
    PENDING.unlink(missing_ok=True)


def _start_watchdog(token):
    # A transient user service survives closing the settings window.
    subprocess.run(['systemd-run', '--user', '--collect', '--property=Type=exec',
                    '--unit=goose-display-rollback-' + token,
                    '/usr/bin/python3', '-I', str(HELPER), 'watchdog', token],
                   check=True, capture_output=True, text=True, timeout=5)


def _verify_positions(expected):
    deadline = time.monotonic() + 2
    while True:
        observed = {item['name']: [item['x'], item['y']] for item in monitors()}
        if observed == expected:
            return
        if time.monotonic() >= deadline:
            raise ValueError('Hyprland did not apply every display position.')
        time.sleep(0.1)


def apply(positions):
    with Locked():
        if _read_pending():
            raise ValueError('Confirm or revert the current display preview first.')
        displays = monitors()
        placed = validate(positions, displays)
        original = GENERATED.read_text() if GENERATED.exists() else ''
        pending = {'token': secrets.token_hex(16), 'deadline': time.time() + TIMEOUT,
                   'old_exists': GENERATED.exists(), 'old_content': original,
                   'candidate': lua(displays, placed),
                   'positions': {name: [item['x'], item['y']] for name, item in placed.items()}}
        _write(PENDING, json.dumps(pending))
        try:
            _start_watchdog(pending['token'])
        except Exception:
            PENDING.unlink(missing_ok=True)
            raise
        try:
            _write(GENERATED, pending['candidate'])
            command('reload')
            _verify_positions(pending['positions'])
        except Exception:
            _revert_locked(pending)
            raise
    return snapshot()


def confirm(token):
    with Locked():
        pending = _read_pending()
        if not pending or not secrets.compare_digest(token, pending['token']):
            raise ValueError('This display preview has expired.')
        if time.time() >= pending['deadline']:
            _revert_locked(pending)
            raise ValueError('Display preview expired and was reverted.')
        try:
            if GENERATED.read_text() != pending['candidate']:
                raise ValueError('Display settings changed during preview.')
            _verify_positions(pending['positions'])
        except Exception:
            _revert_locked(pending)
            raise
        PENDING.unlink(missing_ok=True)
    return snapshot()


def revert(token):
    with Locked():
        pending = _read_pending()
        if not pending or not secrets.compare_digest(token, pending['token']):
            raise ValueError('This display preview has expired.')
        _revert_locked(pending)
    return snapshot()


def watchdog(token):
    while True:
        try:
            with Locked():
                pending = _read_pending()
                if not pending or not secrets.compare_digest(token, pending['token']):
                    return
                remaining = pending['deadline'] - time.time()
                if remaining <= 0:
                    _revert_locked(pending)
                    return
        except (OSError, ValueError, subprocess.SubprocessError):
            # Keep trying if the compositor is restarting at the deadline.
            time.sleep(2)
            continue
        time.sleep(min(remaining, 2))


if __name__ == '__main__':
    if len(sys.argv) == 3 and sys.argv[1] == 'watchdog':
        watchdog(sys.argv[2])
