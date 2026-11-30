"""GPU Screen Recorder (gpu-screen-recorder 6.1.x) for desktop-capture: whether it can record here, its
command lines, the screen a selection lies on, and its control socket.

Nothing here starts a recorder or reads the desktop's state by itself: desktop-capture and the
instant replay worker pass in what they read (Hyprland's monitors, paths) and run the commands.

- Capture is by monitor (KMS), through gsr-kms-server. It needs CAP_SYS_ADMIN among that helper's
  permitted file capabilities, as gpu-screen-recorder itself checks; without it every start asks for an
  administrator password (pkexec), which is no way to start a recording or an always-on buffer.
- A region is `-w WxH+X+Y` in Hyprland's layout coordinates (slurp's), matched by gsr to the monitor that
  holds its centre. gsr records one monitor at a time, so a region over two screens is not its job.
- The control socket (`-ipc PATH`) speaks newline-terminated JSON: {"id","name","data"} answered by
  {"id","result":"ok"|"error","data"}. gsr listens from early in its start, but answers only once it
  records, so the first answer is the sign that it is ready (gpu-screen-recorder(1), IPC).
- gsr-kms-server runs in gsr's process group and handles no signals: a signal for gsr goes to gsr's pid,
  never to its group.
"""
import json
import math
import os
import re
import signal
import socket
import struct
import subprocess
import time

GSR = '/usr/bin/gpu-screen-recorder'
KMS_SERVER = '/usr/bin/gsr-kms-server'
CAP_SYS_ADMIN = 21
VFS_CAP_REVISIONS = (0x01000000, 0x02000000, 0x03000000)
REQUEST_ID = 1
MAX_REPLY = 64 * 1024
# A replay buffer's constant bitrate (kbit/s): up to 1080p, and above it.
REPLAY_KBPS = (15000, 20000)
MONITOR_NAME = re.compile(r'[A-Za-z0-9_.:-]{1,64}\Z')

# gpu-screen-recorder's exit codes (include/recorder/error.h) in the words a person reads. 2 (unsupported)
# is also what 6.1.3 exits with when `-a default_output` or `default_input` finds no default device in the
# sound server (or can't reach it), before it looks at the screen: with sound, it may be either.
EXIT_MESSAGES = {
    2: "GPU Screen Recorder can't record this screen.",
    3: 'Capturing the screen failed.',
    11: "The graphics card didn't say which videos it can encode.",
    22: "The graphics driver couldn't be loaded for recording.",
    50: "The sound device to record isn't available.",
    51: "The screen to record isn't connected.",
    52: 'No video encoder is available for this screen.',
    53: "This screen's resolution can't be encoded.",
    54: "This screen's graphics card can't encode H.264 video.",
}
EXIT_MONITOR_MISSING = 51
EXIT_SOUND_OR_SCREEN = "GPU Screen Recorder couldn't find the sound device to record, or can't record this screen."


class IpcError(Exception):
    """No answer: nothing listens on the socket, it closed, it answered nonsense or too late."""


def exit_message(code, sound=False):
    """What gsr's exit `code` means; `sound`: it was asked to record sound (-a)."""
    if code is None:
        return 'GPU Screen Recorder stopped unexpectedly.'
    if code < 0:
        return 'GPU Screen Recorder was stopped by a signal.'
    if code == 2 and sound:
        return EXIT_SOUND_OR_SCREEN
    return EXIT_MESSAGES.get(code, 'GPU Screen Recorder stopped with an error.')


def kms_capable(path=KMS_SERVER):
    """Whether the KMS helper holds CAP_SYS_ADMIN in its permitted file capabilities (its
    security.capability attribute, as libcap's cap_get_file reads it)."""
    try:
        raw = os.getxattr(path, 'security.capability')
    except OSError:
        return False
    if len(raw) < 8:
        return False
    magic, permitted = struct.unpack_from('<II', raw)
    if magic & 0xFF000000 not in VFS_CAP_REVISIONS:
        return False
    return bool(permitted & (1 << CAP_SYS_ADMIN))


def available(gsr=GSR, kms_server=KMS_SERVER):
    """(usable, the reason when it is not): installed, and its KMS helper may capture screens."""
    if not os.access(gsr, os.X_OK) or not os.access(kms_server, os.X_OK):
        return False, 'GPU Screen Recorder is not installed.'
    if not kms_capable(kms_server):
        return False, "GPU Screen Recorder's screen capture helper lacks its capture permission."
    return True, ''


# ------------------------------------------------------------------------------------------------ screens

def parse_monitors(raw):
    """Hyprland's `monitors -j` as plain monitors: name, layout position and logical size (what slurp
    and region coordinates use), the mode's pixels, scale, transform and focus. Disabled or malformed
    entries are left out."""
    try:
        value = json.loads(raw) if isinstance(raw, (str, bytes)) else raw
    except ValueError:
        return []
    monitors = []
    for item in value if isinstance(value, list) else []:
        if not isinstance(item, dict) or item.get('disabled') is True:
            continue
        name = item.get('name')
        numbers = [item.get(key) for key in ('x', 'y', 'width', 'height')]
        scale = item.get('scale', 1)
        transform = item.get('transform', 0)
        if (not isinstance(name, str) or not MONITOR_NAME.fullmatch(name)
                or not all(type(number) is int for number in numbers)
                or type(scale) not in (int, float) or not math.isfinite(scale) or scale <= 0
                or type(transform) is not int or not 0 <= transform <= 7
                or numbers[2] <= 0 or numbers[3] <= 0):
            continue
        x, y, pixels_w, pixels_h = numbers
        width, height = pixels_w / scale, pixels_h / scale
        if transform % 2:
            width, height = height, width
        monitors.append({'name': name, 'x': x, 'y': y, 'width': width, 'height': height,
                         'pixels': (pixels_w, pixels_h), 'scale': float(scale), 'transform': transform,
                         'focused': item.get('focused') is True,
                         'description': item.get('description') if isinstance(item.get('description'), str) else ''})
    return monitors


def focused_monitor(monitors):
    return next((monitor for monitor in monitors if monitor['focused']), None)


def find_monitor(monitors, name):
    return next((monitor for monitor in monitors if monitor['name'] == name), None)


def monitor_for_region(monitors, x, y, width, height, slack=1.0):
    """The monitor that holds the whole region (layout coordinates), or None when it spans screens or
    lies outside them. `slack` absorbs fractional-scale rounding at the edges."""
    for monitor in monitors:
        if (x >= monitor['x'] - slack and y >= monitor['y'] - slack
                and x + width <= monitor['x'] + monitor['width'] + slack
                and y + height <= monitor['y'] + monitor['height'] + slack):
            return monitor
    return None


def monitor_geometry(monitor):
    """A monitor's layout rectangle as desktop-capture records it ('x,y WxH', whole even pixels)."""
    width = int(monitor['width']) - int(monitor['width']) % 2
    height = int(monitor['height']) - int(monitor['height']) % 2
    return f"{monitor['x']},{monitor['y']} {width}x{height}"


def region_target(x, y, width, height):
    """gsr's region capture source: WxH+X+Y (a negative X reads '+-2566', which its parser accepts)."""
    return f'{width}x{height}+{x}+{y}'


def replay_kbps(monitor):
    width, height = monitor['pixels']
    return REPLAY_KBPS[0] if width * height <= 1920 * 1080 else REPLAY_KBPS[1]


# ------------------------------------------------------------------------------------------------ commands

def audio_arguments(audio, system_source='default', microphone_source='default'):
    """-a options for desktop-capture's audio modes: one track; 'both' mixes the two sources into it.
    A 'default' source follows the default device, a named one is that PulseAudio source."""
    system = 'default_output' if system_source == 'default' else 'device:' + system_source
    microphone = 'default_input' if microphone_source == 'default' else 'device:' + microphone_source
    return {'none': [], 'system': ['-a', system], 'microphone': ['-a', microphone],
            'both': ['-a', system + '|' + microphone]}[audio]


def record_command(target, output, ipc_path, audio_args, gsr=GSR, fps=60):
    """A regular recording of `target` (a monitor name or a region) into the reserved `output` file:
    H.264 and AAC in MP4, so it plays on phones, in browsers and in chats."""
    return [gsr, '-w', target, '-c', 'mp4', '-k', 'h264', '-ac', 'aac', '-f', str(fps), '-q', 'very_high',
            '-cursor', 'yes', '-v', 'no', '-ipc', str(ipc_path), *audio_args, '-o', str(output)]


def replay_command(target, folder, ipc_path, seconds, kbps, audio_args, gsr=GSR):
    """An instant replay buffer of `target`: the last `seconds` kept in memory at a constant bitrate (so
    its size is known), saved on request into `folder` as Replay_<date>.mp4."""
    return [gsr, '-w', target, '-c', 'mp4', '-k', 'h264', '-ac', 'aac', '-f', '60', '-bm', 'cbr',
            '-q', str(kbps), '-r', str(seconds), '-replay-storage', 'ram', '-cursor', 'yes', '-v', 'no',
            '-ipc', str(ipc_path), *audio_args, '-o', str(folder)]


# ------------------------------------------------------------------------------------------------ control socket

def request(path, name, data=None, *, timeout=10.0, connect_patience=0.0, abort=None):
    """Send one request on a connection of its own and return (ok, data) from the answer. A socket that
    is not there yet is tried again for `connect_patience` seconds (gsr creates it as it starts); the
    answer is awaited up to `timeout` seconds in all. `abort()` returning true gives up at once.
    Raises IpcError without an answer."""
    deadline = time.monotonic() + timeout
    give_up_connecting = time.monotonic() + max(0.0, connect_patience)
    message = {'id': REQUEST_ID, 'name': name}
    if data is not None:
        message['data'] = data
    payload = (json.dumps(message, separators=(',', ':')) + '\n').encode()
    while True:
        if abort and abort():
            raise IpcError('given up')
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM | socket.SOCK_CLOEXEC)
        sock.settimeout(max(0.05, min(1.0, deadline - time.monotonic())))
        try:
            sock.connect(str(path))
            break
        except (FileNotFoundError, ConnectionRefusedError) as error:
            sock.close()
            if time.monotonic() >= min(give_up_connecting, deadline):
                raise IpcError('not listening') from error
            time.sleep(0.05)
        except OSError as error:
            sock.close()
            raise IpcError('unreachable') from error
    with sock:
        try:
            sock.sendall(payload)
        except OSError as error:
            raise IpcError('the request was not sent') from error
        reply = b''
        while b'\n' not in reply:
            if abort and abort():
                raise IpcError('given up')
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise IpcError('no answer in time')
            sock.settimeout(min(0.2, remaining))
            try:
                chunk = sock.recv(4096)
            except socket.timeout:
                continue
            except OSError as error:
                raise IpcError('the answer was lost') from error
            if not chunk:
                raise IpcError('closed before answering')
            reply += chunk
            if len(reply) > MAX_REPLY:
                raise IpcError('the answer is too large')
    try:
        answer = json.loads(reply.split(b'\n', 1)[0])
    except ValueError as error:
        raise IpcError('the answer is not JSON') from error
    if (not isinstance(answer, dict) or answer.get('id') != REQUEST_ID
            or answer.get('result') not in ('ok', 'error')):
        raise IpcError('the answer is not one of gsr')
    return answer['result'] == 'ok', answer.get('data')


def signal_pid(process, signum):
    """Signal gsr itself, never its process group (gsr-kms-server is in it)."""
    try:
        os.kill(process.pid, signum)
    except ProcessLookupError:
        pass


def stop_recording(process, ipc_path, *, ipc_timeout=20.0, grace=6.0):
    """Stop a regular recording so that gsr writes its file to the end: the socket's `stop` (answered
    once the file is saved), else SIGINT to gsr, then SIGKILL. Returns (exit code, how it stopped)."""
    how = 'ipc'
    try:
        request(ipc_path, 'stop', timeout=ipc_timeout, abort=lambda: process.poll() is not None)
    except IpcError:
        how = 'signal'
    try:
        return process.wait(timeout=grace if how == 'ipc' else 0.1), how
    except subprocess.TimeoutExpired:
        pass
    how = 'signal'
    signal_pid(process, signal.SIGINT)
    try:
        return process.wait(timeout=grace), how
    except subprocess.TimeoutExpired:
        signal_pid(process, signal.SIGKILL)
        return process.wait(timeout=3), 'killed'
