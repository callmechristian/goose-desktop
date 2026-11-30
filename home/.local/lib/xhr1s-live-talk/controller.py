"""Hands-free, turn-based local voice conversation with GoOSe.

The microphone and audio files stay local. Only corrected transcript text is
submitted to the dedicated GoOSe talk thread. A failed or uncertain submission
ends the session; it is never automatically sent again.
"""

from __future__ import annotations

import argparse
from array import array
from collections import deque
from contextlib import contextmanager
import fcntl
import importlib.util
import json
import math
import os
from pathlib import Path
import re
import secrets
import select
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
import wave


HOME = Path('/home/xhr1s')
ROOT = Path('/run/user') / str(os.getuid()) / 'desktop-live-talk'
HELPER = HOME / '.local/bin/desktop-live-talk'
DICTATION_SOURCE = HOME / '.local/lib/xhr1s-dictation/controller.py'
INPUT_RULES_SOURCE = HOME / '.local/lib/xhr1s-dictation/input_rules.py'
TRANSCRIBE = HOME / '.local/share/xhr1s-dictation-runtime/transcribe'
SPEECH = HOME / '.local/bin/desktop-speech'
SPEECH_STATUS = ROOT.parent / 'desktop-speech/status.json'
DICTATION_STATUS = ROOT.parent / 'desktop-dictation/status.json'
PRESENTATION_STATUS = ROOT.parent / 'desktop-presentation/status.json'
# GoOSe's own voice: the agent's converted (RVC) speech, which desktop speech doesn't own. Live
# talk neither listens nor speaks while it is busy, and reads its status as the desktop shell does
# (DesktopUtilitiesModel: gooseSpeakingStale, gooseWorkingStale), so the live talk stage and this
# controller agree. A speaking status is rewritten with its level 25 times a second, so one older
# than 2.5 s was left behind by a writer that stopped. The preparing stages (queued, synthesizing,
# converting, which the status reads as synthesizing) are written once a stage and a conversion
# can take minutes, so they count for 300 s; a shorter limit would open the microphone while
# GoOSe is about to speak. After its voice ends, the microphone stays closed GOOSE_DRAIN longer
# for the playback tail, as after live talk's own reply.
GOOSE_SPEECH_STATUS = ROOT.parent / 'goose-rvc/status.json'
GOOSE_BUSY = {'queued', 'synthesizing', 'converting', 'speaking'}
GOOSE_SPEAKING_STALE = 2.5
GOOSE_WORKING_STALE = 300
GOOSE_DRAIN = .35
# Why live talk is paused. The status says it twice: the sentence in `error`, for people, and
# `waiting_for`, for programs ('' while not paused). The shell reads `waiting_for`, never the
# wording: the live talk stage (LiveTalkPanel.yieldsCorner) steps aside for "dictation", "speech"
# and "goose_voice", whose activity the talk indicator shows in the same corner, and while live
# talk waits for "goose_voice" the indicator says live talk comes next. Any other reason (a status
# that can't be read) waits for "status".
GOOSE_PAUSE = "Waiting for GoOSe's voice to finish."
WAITING_FOR = {
    'Paused while the screen is locked.': 'lock',
    'Paused during presentation mode.': 'presentation',
    'Paused while dictation is in use.': 'dictation',
    'Paused while desktop speech is muted.': 'mute',
    'Paused while desktop speech is playing.': 'speech',
    GOOSE_PAUSE: 'goose_voice',
}
UNIT = 'xhr1s-live-talk.service'
DESCRIPTION = 'GoOSe live talk (xhr1s)'
TOKEN = re.compile(r'[a-f0-9]{32}\Z')
ACTIVE = {'active', 'activating', 'deactivating', 'reloading'}
FRAME_SAMPLES = 1600  # 100 ms at 16 kHz.
FRAME_BYTES = FRAME_SAMPLES * 2
# The microphone level for the orb: the loudest 40 ms of the audio since the last update, about
# 25 times a second, so it follows syllables (4-6 a second); turn detection keeps its 100 ms
# frames. The interval sits a little under 40 ms so audio arriving every ~21 ms is not held to
# every third read.
LEVEL_BYTES = 640 * 2
LEVEL_INTERVAL = .035
MAX_UTTERANCE_SECONDS = 30
MAX_TEXT = 8000
STOPPED = False
_lock_cache = (0.0, False)


def _local_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


dictation = _local_module('live_talk_dictation', DICTATION_SOURCE)
input_rules = _local_module('live_talk_input_rules', INPUT_RULES_SOURCE)


class TalkError(Exception):
    pass


class Paused(Exception):
    pass


class Stopped(Exception):
    pass


def directory(path: Path):
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise TalkError('Live talk storage must be private and user-owned.')


def initialize():
    directory(ROOT)
    directory(ROOT / 'jobs')


def read_json(path: Path, fallback=None, limit=65536):
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        return fallback
    with os.fdopen(fd, 'rb') as handle:
        info = os.fstat(handle.fileno())
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                or info.st_mode & 0o077 or info.st_nlink != 1 or info.st_size > limit):
            raise TalkError('Live talk status is unavailable or unsafe.')
        try:
            value = json.load(handle)
        except (ValueError, UnicodeError):
            raise TalkError('Live talk status is invalid.') from None
    if not isinstance(value, dict):
        raise TalkError('Live talk status is invalid.')
    return value


def write_json(path: Path, value: dict):
    fd, temporary = tempfile.mkstemp(prefix='.talk-', dir=path.parent)
    try:
        with os.fdopen(fd, 'w', encoding='utf-8') as handle:
            json.dump(value, handle, ensure_ascii=False)
            handle.write('\n')
        os.replace(temporary, path)
    finally:
        Path(temporary).unlink(missing_ok=True)


@contextmanager
def locked():
    initialize()
    fd = os.open(ROOT/'state.lock', os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077 or info.st_nlink != 1:
            raise TalkError('Live talk lock is unsafe.')
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)


def empty_status():
    return {'active': False, 'phase': 'idle', 'level': 0.0, 'caption': '', 'reply': '',
            'error': '', 'waiting_for': '', 'session_id': '', 'updated_at': time.time()}


def status():
    return read_json(ROOT/'status.json', empty_status(), limit=16384)


def control():
    return read_json(ROOT/'control.json', {}, limit=4096)


def publish(run_id: str, **changes):
    with locked():
        if control().get('run_id') != run_id:
            return False
        value = status()
        value.update(changes)
        value['updated_at'] = time.time()
        write_json(ROOT/'status.json', value)
        return True


def publish_pause(run_id: str, reason: str):
    return publish(run_id, phase='paused', level=0.0, error=reason,
                   waiting_for=WAITING_FOR.get(reason, 'status'))


def set_speech_job(run_id: str, job_id: str):
    with locked():
        current = control()
        if current.get('run_id') != run_id:
            return False
        current['speech_job_id'] = job_id
        write_json(ROOT/'control.json', current)
        return not current.get('stop', False)


def stopped(run_id: str):
    if STOPPED:
        return True
    try:
        return control().get('run_id') != run_id or control().get('stop') is True
    except TalkError:
        return True


def check_stop(run_id: str):
    if stopped(run_id):
        raise Stopped()


def run(argv, *, input_data=None, timeout=8):
    try:
        options = {'stdout': subprocess.PIPE, 'stderr': subprocess.DEVNULL,
                   'timeout': timeout, 'check': False}
        if input_data is None:
            options['stdin'] = subprocess.DEVNULL
        else:
            options['input'] = input_data
        result = subprocess.run(argv, **options)
    except (OSError, subprocess.SubprocessError):
        raise TalkError('A required desktop service is unavailable.') from None
    if len(result.stdout) > 65536:
        raise TalkError('A desktop service returned too much data.')
    return result


def unit_state(expected=None):
    result = run(['/usr/bin/systemctl', '--user', 'show', UNIT,
                  '--property=LoadState,ActiveState,Transient,Description,ExecStart'])
    values = dict(line.split('=', 1) for line in result.stdout.decode().splitlines() if '=' in line)
    if values.get('LoadState') == 'not-found':
        return False
    if result.returncode or not values.get('ActiveState'):
        raise TalkError('The live talk service could not be checked.')
    if values['ActiveState'] not in ACTIVE:
        return False
    start = values.get('ExecStart', '')
    match = re.search(r'argv\[\]=' + re.escape(str(HELPER)) + r' _worker ([a-f0-9]{32}) ', start)
    if (values.get('Transient') != 'yes' or values.get('Description') != DESCRIPTION
            or not start.startswith('{ path=' + str(HELPER) + ' ; ') or not match):
        raise TalkError('Another service uses the live talk name; it was left alone.')
    return match.group(1) == expected if expected else True


def process_start(pid):
    if type(pid) is not int or pid < 2:
        return None
    try:
        process = Path('/proc')/str(pid)
        if process.stat().st_uid != os.getuid():
            return None
        fields = (process/'stat').read_text().rsplit(') ', 1)[1].split()
        return None if fields[0] in ('Z', 'X') else fields[19]
    except (OSError, IndexError):
        return None


def goose_lock_held():
    """Is GoOSe's lock file held (desktop-lock is locking the session)? A shared, non-blocking probe: it
    fails only while the exclusive lock is held, and never creates the file."""
    try:
        fd = os.open(Path(os.environ.get('XDG_RUNTIME_DIR') or f'/run/user/{os.getuid()}') / 'goose-lock' / 'lock',
                     os.O_RDONLY | os.O_CLOEXEC | os.O_NOFOLLOW)
    except OSError:
        return False
    try:
        fcntl.flock(fd, fcntl.LOCK_SH | fcntl.LOCK_NB)
    except BlockingIOError:
        return True
    except OSError:
        return False
    finally:
        os.close(fd)
    return False


def session_locked():
    """Locked by GoOSe: desktop-lock holds its lock file for as long as the session is locked."""
    global _lock_cache
    now = time.monotonic()
    if now - _lock_cache[0] < .5:
        return _lock_cache[1]
    active = goose_lock_held()
    _lock_cache = (now, active)
    return active


def goose_voice_status():
    """GoOSe's own voice status as the agent wrote it (see GOOSE_SPEECH_STATUS), or {} when it is
    missing, unreadable or invalid. That is no speech, as in the shell: the agent reports its own
    failures."""
    try:
        value = read_json(GOOSE_SPEECH_STATUS, {}, limit=16384)
    except (OSError, TalkError):
        return {}
    updated = value.get('updated')
    if value.get('route') != 'goose_rvc' or type(updated) not in (int, float) or not math.isfinite(updated):
        return {}
    return value


def goose_speech_busy(now=None, value=None):
    """Whether GoOSe's own voice is busy: its status (`value`, read when not given) names a busy
    phase and is fresh (a status from the future after a clock change counts no longer than one
    written now), or a job of it ended less than GOOSE_DRAIN ago."""
    value = goose_voice_status() if value is None else value
    if not value:
        return False
    age = (time.time() if now is None else now) - value['updated']
    phase = value.get('phase')
    if phase in GOOSE_BUSY:
        limit = GOOSE_SPEAKING_STALE if phase == 'speaking' else GOOSE_WORKING_STALE
        return abs(age) <= limit
    return (phase in {'idle', 'error'} and isinstance(value.get('last_job_id'), str)
            and bool(value['last_job_id']) and 0 <= age < GOOSE_DRAIN)


def guard_reason(goose_voice=True):
    """Why live talk must not listen or speak now, or '' when it may. With `goose_voice` false,
    GoOSe's own voice is left out, where it must neither drop nor end anything:
    - a turn already recorded: the microphone closed before GoOSe's voice could make a sound (the
      agent starts no job while live talk listens, and a job has to synthesize and convert before
      it plays), so the turn is sent and only the reply waits for GoOSe (wait_until_speech_allowed);
    - live talk's own reply, once it plays: GoOSe's voice never ends it. Super+Ctrl+Esc stops both
      voices at once, and a reply stopped that way must not wait for GoOSe and then play again."""
    try:
        if session_locked():
            return 'Paused while the screen is locked.'
        presentation = read_json(PRESENTATION_STATUS)
        if not presentation or type(presentation.get('active')) is not bool:
            return 'Presentation status is unavailable.'
        if presentation['active']:
            return 'Paused during presentation mode.'
        microphone = read_json(DICTATION_STATUS, {'phase': 'idle'})
        if microphone.get('phase') not in {'idle', 'error'}:
            return 'Paused while dictation is in use.'
        speech = read_json(SPEECH_STATUS)
        if not speech or type(speech.get('muted')) is not bool:
            return 'Speech status is unavailable.'
        if speech['muted']:
            return 'Paused while desktop speech is muted.'
        if (speech.get('phase') in {'queued', 'synthesizing', 'speaking'}
                or isinstance(speech.get('queue_count'), int) and speech['queue_count'] > 0
                or isinstance(speech.get('job_id'), str) and speech['job_id']):
            return 'Paused while desktop speech is playing.'
        if speech.get('phase') not in {'idle', 'error'}:
            return 'Speech status is unavailable.'
        if goose_voice and goose_speech_busy():
            return GOOSE_PAUSE
    except (OSError, TalkError):
        return 'Desktop privacy status is unavailable.'
    return ''


def rms_level(pcm: bytes):
    samples = array('h')
    samples.frombytes(pcm[:len(pcm) & ~1])
    if sys.byteorder != 'little':
        samples.byteswap()
    if not samples:
        return 0.0
    return math.sqrt(sum(sample*sample for sample in samples)/len(samples))/32768.0


def meter_level(audio: bytes, received: int):
    """The orb's level, on the detector's scale: the loudest 40 ms window of `audio`, so a
    syllable's peak survives whether the audio arrives in small reads or in larger blocks.
    `audio` is the tail of a stream of `received` bytes; it is trimmed to whole samples."""
    audio = audio[(received-len(audio)) % 2:len(audio) - received % 2]
    if len(audio) <= LEVEL_BYTES:
        return round(min(1.0, rms_level(audio)/.16), 3)
    last = len(audio) - LEVEL_BYTES
    loudest = max(rms_level(audio[offset:offset+LEVEL_BYTES])
                  for offset in [*range(0, last, LEVEL_BYTES//2), last])
    return round(min(1.0, loudest/.16), 3)


class TurnDetector:
    """Adaptive RMS endpointing with 500 ms pre-roll and a 30 second cap."""
    def __init__(self):
        self.preroll = deque(maxlen=5)
        self.frames = []
        self.noise = .003
        self.attack = 0
        self.quiet = 0
        self.voiced = 0
        self.started = False
        self.done = False
        self.level = 0.0

    def feed(self, frame: bytes):
        if len(frame) != FRAME_BYTES or self.done:
            raise ValueError('Expected one 100 ms PCM16 frame.')
        energy = rms_level(frame)
        self.level = round(min(1.0, energy/.16), 3)
        threshold = max(.012, min(.08, self.noise*3.5))
        if not self.started:
            self.preroll.append(frame)
            if energy > threshold:
                self.attack += 1
            else:
                self.attack = 0
                self.noise = .92*self.noise + .08*energy
            if self.attack >= 2:
                self.started = True
                self.frames.extend(self.preroll)
                self.voiced = self.attack
            return False
        self.frames.append(frame)
        release = max(.008, min(.06, self.noise*2.0))
        if energy > release:
            self.quiet = 0
            self.voiced += 1
        else:
            self.quiet += 1
        if self.quiet >= 8 or len(self.frames) >= MAX_UTTERANCE_SECONDS*10:
            self.done = True
            return True
        return False

    def audio(self):
        if not self.done or self.voiced < 3:
            return b''
        # Include the trailing silence for the offline VAD, within its cap.
        return b''.join(self.frames[:MAX_UTTERANCE_SECONDS*10])


def terminate(process):
    if process is None or process.poll() is not None:
        return
    process.send_signal(signal.SIGINT)
    try:
        process.wait(timeout=2)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait(timeout=2)


def capture_utterance(run_id: str, settings: dict):
    check_stop(run_id)
    reason = guard_reason()
    if reason:
        raise Paused(reason)
    source = dictation.microphone(settings)
    detector = TurnDetector()
    process = None
    try:
        process = subprocess.Popen(['/usr/bin/pw-record', '--target', source,
            '--rate', '16000', '--channels', '1', '--format', 's16', '--raw',
            '--properties', '{ node.name=xhr1s-live-talk node.dont-fallback=true node.dont-reconnect=true node.dont-move=true media.role=Communication }',
            '-'], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, bufsize=0)
        pending = bytearray()
        recent = bytearray()  # the audio since the last level update, after 20 ms of context
        received = 0
        fresh = False         # audio arrived since the last level update
        last_audio = time.monotonic()
        last_publish = 0.0
        while True:
            check_stop(run_id)
            reason = guard_reason()
            if reason:
                raise Paused(reason)
            if process.poll() is not None:
                raise TalkError('The microphone disconnected. Check Dictation settings and try again.')
            if select.select([process.stdout], [], [], .1)[0]:
                chunk = os.read(process.stdout.fileno(), FRAME_BYTES*4)
                if not chunk:
                    raise TalkError('The microphone stopped providing audio.')
                pending.extend(chunk)
                recent.extend(chunk)
                received += len(chunk)
                fresh = True
                last_audio = time.monotonic()
            if time.monotonic()-last_audio > 3:
                raise TalkError('The microphone stopped providing audio.')
            while len(pending) >= FRAME_BYTES:
                frame = bytes(pending[:FRAME_BYTES])
                del pending[:FRAME_BYTES]
                if detector.feed(frame):
                    return detector.audio()
            now = time.monotonic()
            if fresh and now-last_publish >= LEVEL_INTERVAL:
                publish(run_id, phase='listening', level=meter_level(bytes(recent), received))
                del recent[:-(LEVEL_BYTES//2)]
                last_publish = now
                fresh = False
    finally:
        terminate(process)
        if process and process.stdout:
            process.stdout.close()
        publish(run_id, level=0.0)


def transcribe_audio(run_id: str, pcm: bytes, settings: dict):
    if not pcm:
        return ''
    folder = Path(tempfile.mkdtemp(prefix='turn-', dir=ROOT/'jobs'))
    process = None
    try:
        audio = folder/'utterance.wav'
        result = folder/'transcript.json'
        with wave.open(str(audio), 'wb') as wav:
            wav.setnchannels(1)
            wav.setsampwidth(2)
            wav.setframerate(16000)
            wav.writeframes(pcm)
        audio.chmod(0o600)
        process = subprocess.Popen([str(TRANSCRIBE), str(audio), '--output', str(result),
                                    '--language', settings['language']],
                                   stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                   stderr=subprocess.DEVNULL)
        deadline = time.monotonic()+180
        while process.poll() is None:
            check_stop(run_id)
            # GoOSe's voice starting now never drops the turn: only its reply waits (guard_reason).
            reason = guard_reason(goose_voice=False)
            if reason:
                raise Paused(reason)
            if time.monotonic() > deadline:
                raise TalkError('Local transcription took too long. Try a shorter utterance.')
            time.sleep(.1)
        if process.returncode:
            raise TalkError('Local transcription failed. Check the dictation engine.')
        data = read_json(result, {}, limit=131072)
        text = data.get('text', '')
        if not isinstance(text, str) or len(text) > MAX_TEXT or len(text.encode()) > 32768:
            raise TalkError('The spoken turn was too long. Try a shorter utterance.')
        if text.strip():
            text = input_rules.correct(text, data.get('language'))
        return text.strip()
    finally:
        terminate(process)
        shutil.rmtree(folder, ignore_errors=True)


def goose_request(method: str, params: dict):
    path = str(HOME/'goose-agent')
    if path not in sys.path:
        sys.path.insert(0, path)
    from client import request
    return request(method, params)


def send_turn(run_id: str, session_id: str, text: str):
    request_id = secrets.token_hex(16)
    check_stop(run_id)
    try:
        result = goose_request('talk_send', {'id': session_id, 'text': text, 'request_id': request_id})
    except Exception:
        raise TalkError('GoOSe did not confirm the spoken turn. Check its conversation before starting again; nothing was retried.') from None
    if not isinstance(result, dict) or result.get('id') != session_id or not isinstance(result.get('turn'), str) or not result['turn']:
        raise TalkError('GoOSe did not confirm the spoken turn. Check its conversation before starting again; nothing was retried.')
    return result['turn']


def wait_for_reply(run_id: str, session_id: str, turn_id: str):
    deadline = time.monotonic()+300
    while True:
        check_stop(run_id)
        # The turn is already accepted. Keep tracking it through a screen lock,
        # presentation, mute, or another speech job; defer playback instead of
        # forgetting the answer and accepting a second utterance.
        if time.monotonic() > deadline:
            raise TalkError('GoOSe did not finish this spoken turn. Check its conversation before restarting.')
        try:
            result = goose_request('talk_status', {'id': session_id})
        except Exception:
            raise TalkError('GoOSe status is unavailable. Check its conversation before restarting.') from None
        if not isinstance(result, dict) or result.get('id') != session_id:
            raise TalkError('GoOSe returned an unexpected talk session. Nothing was resent.')
        if result.get('delivery_uncertain'):
            raise TalkError('GoOSe delivery is uncertain. Check its conversation before restarting.')
        if result.get('last_completed_turn') == turn_id and result.get('status') == 'ready':
            answer = result.get('answer')
            if not isinstance(answer, str) or not answer.strip():
                raise TalkError('GoOSe finished without a spoken reply. Check its conversation.')
            return answer.strip()
        if result.get('status') in {'failed', 'interrupted'} or result.get('error'):
            raise TalkError('GoOSe could not finish this spoken turn. Check its conversation before restarting.')
        time.sleep(.4)


def wait_until_speech_allowed(run_id: str):
    """Holds live talk's reply until nothing keeps it from speaking. True when it may speak now.
    False when a job of GoOSe's own voice was busy while the reply waited and was stopped, and is
    the last job GoOSe's voice ended (last_job_outcome "stopped": the dock's Stop, GoOSe's Stop,
    Super+Ctrl+Esc). Stop means quiet, so the reply is not spoken the moment GoOSe's voice ends.
    A GoOSe job the agent refused or that failed ends "error", a finished one "completed"; the
    reply then plays, as it does when a newer GoOSe job replaced the stopped one and finished."""
    held_by = set()
    while True:
        check_stop(run_id)
        reason = guard_reason()
        goose = goose_voice_status()
        if not reason:
            last = goose.get('last_job_id')
            return not (isinstance(last, str) and last in held_by
                        and goose.get('last_job_outcome') == 'stopped')
        job = goose.get('job_id')
        if (goose.get('phase') in GOOSE_BUSY and isinstance(job, str) and TOKEN.fullmatch(job)
                and goose_speech_busy(value=goose)):
            held_by.add(job)
        publish_pause(run_id, reason)
        time.sleep(.35)


def speech_command(action: str, *, text: str = '', job_id: str = ''):
    argv = [str(SPEECH), action]
    if action == 'speak':
        argv += ['--source', 'talk']
    if action == 'stop' and job_id:
        argv += ['--job-id', job_id]
    argv.append('--json')
    result = run(argv, input_data=text.encode('utf-8') if action == 'speak' else None, timeout=10)
    try:
        value = json.loads(result.stdout)
    except (ValueError, UnicodeError):
        raise TalkError('Local speech did not confirm its request.') from None
    if result.returncode or not isinstance(value, dict):
        raise TalkError('Local speech is unavailable.')
    return value


def stop_speech_job(job_id: str):
    if not TOKEN.fullmatch(job_id):
        return
    try:
        speech_command('stop', job_id=job_id)
    except TalkError:
        pass


def wait_for_speech(run_id: str, job_id: str):
    deadline = time.monotonic()+1200
    while True:
        check_stop(run_id)
        if time.monotonic() > deadline:
            raise TalkError('Speech playback took too long and was stopped.')
        current = read_json(SPEECH_STATUS, {}, limit=16384)
        if current.get('last_job_id') == job_id:
            if current.get('last_job_outcome') == 'completed':
                return
            # A hold first: a lock, presentation or mute cancels the reply, which plays again
            # once it is over.
            reason = guard_reason(goose_voice=False)
            if reason:
                raise Paused(reason)
            if current.get('last_job_outcome') == 'cancelled':
                # Stopped by hand (Super+Ctrl+Esc, the dock's Stop, the speech menu): the user
                # takes the floor. No error and no replay; live talk listens again.
                return
            raise TalkError('Speech playback ended before the reply finished.')
        if current.get('job_id') == job_id:
            phase = current.get('phase')
            if phase in {'synthesizing', 'queued'}:
                publish(run_id, phase='preparing', level=0.0)
            elif phase == 'speaking':
                level = current.get('level')
                publish(run_id, phase='speaking', level=max(0.0, min(1.0, float(level))) if type(level) in (int, float) and math.isfinite(level) else 0.0)
        elif current.get('phase') in {'idle', 'error'}:
            reason = guard_reason(goose_voice=False)
            if reason:
                raise Paused(reason)
            raise TalkError('Speech playback did not confirm this reply.')
        time.sleep(.15)


def one_turn(run_id: str, session_id: str):
    settings = dictation.config()
    publish(run_id, phase='listening', level=0.0)
    pcm = capture_utterance(run_id, settings)
    if not pcm:
        return
    publish(run_id, phase='transcribing', level=0.0)
    text = transcribe_audio(run_id, pcm, settings)
    if not text:
        return
    check_stop(run_id)
    # The turn is recorded: GoOSe's voice holds only the reply (see guard_reason).
    reason = guard_reason(goose_voice=False)
    if reason:
        raise Paused(reason)
    publish(run_id, phase='thinking', caption=text[:1000], reply='', level=0.0)
    turn_id = send_turn(run_id, session_id, text)
    answer = wait_for_reply(run_id, session_id, turn_id)
    publish(run_id, phase='preparing', reply=answer[:4000], level=0.0)
    while True:
        if not wait_until_speech_allowed(run_id):
            # GoOSe's voice held the reply and was stopped: it is not spoken. Its caption stays,
            # and live talk listens again.
            return
        publish(run_id, phase='preparing', error='', waiting_for='')
        result = speech_command('speak', text=answer[:16000])
        job_id = result.get('job_id')
        if not result.get('accepted') or not isinstance(job_id, str) or not TOKEN.fullmatch(job_id):
            raise TalkError('Local speech could not play the reply. Check speech mute and voice settings.')
        if not set_speech_job(run_id, job_id):
            stop_speech_job(job_id)
            raise Stopped()
        try:
            wait_for_speech(run_id, job_id)
        except Paused:
            # The speech daemon cancels when a lock, presentation, or mute
            # arrives. Keep the accepted answer and speak it after the hold.
            stop_speech_job(job_id)
        except Exception:
            stop_speech_job(job_id)
            raise
        else:
            break
        finally:
            set_speech_job(run_id, '')
    # Playback hardware may have a short tail after the daemon marks the job
    # complete. Keep the microphone closed until it has drained.
    time.sleep(.35)
    check_stop(run_id)


def worker(run_id: str):
    if not TOKEN.fullmatch(run_id) or not TOKEN.fullmatch(os.environ.get('INVOCATION_ID', '')):
        raise TalkError('Use the live talk controls to start listening.')
    if control().get('run_id') != run_id:
        raise TalkError('This live talk request has expired.')
    global STOPPED
    STOPPED = False
    signal.signal(signal.SIGTERM, lambda *_: globals().__setitem__('STOPPED', True))
    signal.signal(signal.SIGINT, lambda *_: globals().__setitem__('STOPPED', True))
    try:
        check_stop(run_id)
        data = goose_request('talk_new', {})
        session_id = data.get('id') if isinstance(data, dict) else None
        if not isinstance(session_id, str) or not TOKEN.fullmatch(session_id):
            raise TalkError('GoOSe could not start a live talk conversation.')
        # Still "starting": the phase turns "listening" only once the guard below lets it listen.
        # GoOSe's own voice stops while live talk reads "listening", so a voice already playing
        # must see "paused" here, never a moment of "listening" first.
        publish(run_id, session_id=session_id)
        while True:
            check_stop(run_id)
            reason = guard_reason()
            if reason:
                publish_pause(run_id, reason)
                time.sleep(.35)
                continue
            publish(run_id, error='', waiting_for='')
            try:
                one_turn(run_id, session_id)
            except Paused as pause:
                publish_pause(run_id, str(pause))
                time.sleep(.35)
    except Stopped:
        publish(run_id, active=False, phase='idle', level=0.0, caption='', reply='', error='',
                waiting_for='')
        return 0
    except Exception as error:
        message = str(error) if isinstance(error, TalkError) else 'Live talk stopped. Check the microphone, GoOSe, and local speech.'
        session_id = status().get('session_id', '')
        if session_id:
            message += ' Conversation: '+session_id
        publish(run_id, active=False, phase='error', level=0.0, error=message[:400], waiting_for='')
        notify_error(message)
        return 1
    finally:
        try:
            job_id = control().get('speech_job_id', '')
            if isinstance(job_id, str):
                stop_speech_job(job_id)
        except (OSError, TalkError):
            pass


def cleanup(run_id: str):
    if not isinstance(run_id, str) or not TOKEN.fullmatch(run_id):
        return
    with locked():
        current = control()
        if current.get('run_id') != run_id:
            return
        current_status = status()
        if current_status.get('phase') != 'error':
            current_status = empty_status()
        else:
            current_status.update(active=False, level=0.0, updated_at=time.time())
        write_json(ROOT/'status.json', current_status)
        (ROOT/'control.json').unlink(missing_ok=True)
    for path in (ROOT/'jobs').iterdir():
        if path.is_dir() and not path.is_symlink() and path.name.startswith('turn-'):
            shutil.rmtree(path, ignore_errors=True)


def stop():
    with locked():
        current = control()
        run_id = current.get('run_id', '')
        if not TOKEN.fullmatch(str(run_id)):
            return
        session_id = status().get('session_id', '')
        current['stop'] = True
        write_json(ROOT/'control.json', current)
        job_id = current.get('speech_job_id', '')
        running = unit_state(run_id)
    if isinstance(job_id, str):
        stop_speech_job(job_id)
    if running:
        result = run(['/usr/bin/systemctl', '--user', 'stop', UNIT], timeout=15)
        if result.returncode:
            raise TalkError('Live talk did not stop. Check its user service.')
    if isinstance(session_id, str) and TOKEN.fullmatch(session_id):
        try:
            run([str(HOME/'.local/bin/goose-agentctl'), '_request'],
                input_data=json.dumps({'method': 'talk_stop', 'params': {'id': session_id}}).encode(),
                timeout=12)
        except TalkError:
            # The local session is already closed. Never replay a spoken turn
            # just because cancellation acknowledgement was unavailable.
            pass


def start():
    if not TRANSCRIBE.is_file() or not os.access(TRANSCRIBE, os.X_OK):
        raise TalkError('The local dictation engine is unavailable.')
    if not SPEECH.is_file() or not os.access(SPEECH, os.X_OK):
        raise TalkError('Local speech is unavailable.')
    with locked():
        current = control()
        existing = current.get('run_id', '')
        if TOKEN.fullmatch(str(existing)):
            if unit_state(existing) or (current.get('launcher_start')
                    and process_start(current.get('launcher_pid')) == current['launcher_start']):
                raise TalkError('Live talk is already starting or running.')
        if unit_state():
            raise TalkError('Another live talk service is already running.')
        run_id = secrets.token_hex(16)
        write_json(ROOT/'control.json', {'run_id': run_id, 'stop': False,
            'launcher_pid': os.getpid(), 'launcher_start': process_start(os.getpid()), 'speech_job_id': ''})
        initial = empty_status()
        initial.update(active=True, phase='starting')
        write_json(ROOT/'status.json', initial)
    try:
        result = run(['/usr/bin/systemd-run', '--user', '--quiet', '--collect', '--service-type=exec',
            '--unit='+UNIT, '--description='+DESCRIPTION, '--property=PartOf=graphical-session.target',
            '--property=KillMode=mixed', '--property=TimeoutStopSec=10s',
            '--property=UMask=0077', '--property=NoNewPrivileges=yes', '--property=Nice=8',
            '--property=MemoryMax=3G', '--property=CPUQuota=200%', '--property=LimitCORE=0',
            '--property=RestrictAddressFamilies=AF_UNIX', '--property=StandardOutput=null',
            '--property=StandardError=null', '--property=ExecStopPost='+str(HELPER)+' _cleanup '+run_id,
            '--', str(HELPER), '_worker', run_id], timeout=10)
        if result.returncode:
            raise TalkError('Live talk could not start.')
        if control().get('run_id') == run_id and control().get('stop'):
            stop()
    except TalkError:
        if unit_state(run_id):
            stop()
        else:
            cleanup(run_id)
        raise


def toggle():
    with locked():
        current = control()
        run_id = current.get('run_id', '')
        active = bool(TOKEN.fullmatch(str(run_id)) and
            (unit_state(run_id) or (current.get('launcher_start') and
             process_start(current.get('launcher_pid')) == current['launcher_start'])))
    if active:
        stop()
    else:
        start()


def notify_error(message: str):
    try:
        subprocess.run(['/usr/bin/notify-send', '--app-name=GoOSe', '--', 'Live talk', message[:300]],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=2)
    except (OSError, subprocess.SubprocessError):
        pass


def main(argv=None):
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=('toggle', 'start', 'stop', 'status', '_worker', '_cleanup'))
    parser.add_argument('run_id', nargs='?')
    parser.add_argument('--json', action='store_true')
    args = parser.parse_args(argv)
    try:
        initialize()
        if args.action == '_worker':
            return worker(args.run_id)
        if args.action == '_cleanup':
            cleanup(args.run_id)
        elif args.action == 'toggle':
            toggle()
        elif args.action == 'start':
            start()
        elif args.action == 'stop':
            stop()
        elif args.action == 'status':
            value = status()
            print(json.dumps(value) if args.json else 'Live talk: '+value['phase'])
        return 0
    except Exception as error:
        message = str(error) if isinstance(error, TalkError) else 'Live talk is unavailable. Check its controls.'
        if args.action not in {'_worker', '_cleanup'}:
            print(message, file=sys.stderr)
            notify_error(message)
        return 1


if __name__ == '__main__':
    raise SystemExit(main())
