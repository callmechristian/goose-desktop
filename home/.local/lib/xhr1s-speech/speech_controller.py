"""Local, explicit speech playback with bounded in-memory requests and immediate controls."""
import argparse
from array import array
from collections import deque
from contextlib import contextmanager
import fcntl
import hashlib
import importlib.util
import json
import math
import os
from pathlib import Path
import re
import secrets
import shutil
import signal
import socket
import stat
import struct
import subprocess
import sys
import tempfile
import threading
import time
import wave
import speech_personality

HOME = Path('/home/xhr1s')
ROOT = Path('/run/user') / str(os.getuid()) / 'desktop-speech'
CONFIG = HOME / '.config/xhr1s-desktop/speech.json'
HELPER = HOME / '.local/bin/desktop-speech'
# Menus show on the resident palette (fuzzel's dmenu, drop-in; fuzzel itself when it is not running).
PICKER = HOME / '.local/bin/goose-pick'
ENGINE = HOME / '.local/share/xhr1s-speech-runtime/synthesize'
PRESENTATION = ROOT.parent / 'desktop-presentation/status.json'
DICTATION = ROOT.parent / 'desktop-dictation/status.json'
LIVE_TALK = ROOT.parent / 'desktop-live-talk/status.json'
UNIT = 'xhr1s-speech.service'
DESCRIPTION = 'Local speech output (xhr1s)'
_voice_spec = importlib.util.spec_from_file_location('local_voice_catalog', ENGINE.with_name('voice_catalog.py'))
VOICE_CATALOG = importlib.util.module_from_spec(_voice_spec)
_voice_spec.loader.exec_module(VOICE_CATALOG)
DEFAULT = dict(version=2, muted=False, voice_replies=True, agent_replies=False, language='auto', rate=1.0,
               voice_en=VOICE_CATALOG.DEFAULT_VOICES['en'], voice_es=VOICE_CATALOG.DEFAULT_VOICES['es'])
SOURCES = ('manual', 'voice', 'agent', 'codex', 'talk', 'preview', 'selection', 'clipboard')
MAX_CHARS = 16000
MAX_BYTES = 65536
MAX_PACKET = 70000
MAX_QUEUE = 4
MAX_QUEUE_AGE = 300
REPLAY_WINDOW = 15
AUTOMATIC_SOURCES = ('voice', 'agent', 'codex', 'talk')
# Playback level updates per second (40 ms windows): the voice orbs follow syllables, which come
# 4-6 a second, so a 10 Hz envelope only stepped between them.
LEVEL_RATE = 25
_lock_cache = (0, False)


class SpeechError(Exception):
    pass


class Cancelled(Exception):
    pass


def directory(path):
    path.mkdir(mode=0o700, exist_ok=True)
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise SpeechError('Speech storage must be private and user-owned.')


def initialize():
    directory(ROOT)
    directory(ROOT / 'jobs')


def read_json(path, fallback=None, limit=8192):
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        return fallback
    with os.fdopen(fd, 'rb') as handle:
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                or info.st_mode & 0o077 or info.st_nlink != 1 or info.st_size > limit):
            raise SpeechError('Speech metadata is unavailable or unsafe.')
        try:
            value = json.load(handle)
        except (ValueError, UnicodeError):
            raise SpeechError('Speech metadata is invalid.') from None
    if not isinstance(value, dict):
        raise SpeechError('Speech metadata is invalid.')
    return value


def write_json(path, value):
    fd, temporary = tempfile.mkstemp(prefix='.speech-', dir=path.parent)
    try:
        with os.fdopen(fd, 'w') as handle:
            json.dump(value, handle, ensure_ascii=False)
            handle.write('\n')
        os.replace(temporary, path)
    finally:
        Path(temporary).unlink(missing_ok=True)


@contextmanager
def locked(name='state.lock', blocking=True):
    initialize()
    fd = os.open(ROOT / name, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    try:
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                or info.st_mode & 0o077 or info.st_nlink != 1):
            raise SpeechError('Speech lock is unsafe.')
        fcntl.flock(fd, fcntl.LOCK_EX | (0 if blocking else fcntl.LOCK_NB))
        yield
    finally:
        os.close(fd)


def config():
    value = read_json(CONFIG, dict(DEFAULT))
    # Upgrade the exact legacy schema without resetting language, speed or reply preferences.
    if type(value.get('version')) is int and value['version'] == 1 and set(value) == set(DEFAULT) - {'voice_en', 'voice_es'}:
        value = dict(value, version=2, voice_en=DEFAULT['voice_en'], voice_es=DEFAULT['voice_es'])
    if (set(value) != set(DEFAULT) or type(value.get('version')) is not int or value['version'] != 2
            or any(type(value.get(key)) is not bool for key in ('muted', 'voice_replies', 'agent_replies'))
            or value.get('language') not in ('auto', 'en', 'es')
            or type(value.get('rate')) not in (int, float) or not 0.6 <= value['rate'] <= 1.8):
        raise SpeechError('Speech settings are invalid.')
    for language in ('en', 'es'):
        checked_voice(value['voice_' + language], language)
    return value


def effective_config(source='agent'):
    settings = config()
    if source not in ('voice', 'agent', 'codex', 'talk', 'preview'):
        return settings, []
    try:
        overrides, rules = speech_personality.overrides(speech_personality.load(), VOICE_CATALOG.VOICES)
    except speech_personality.ProfileError as error:
        raise SpeechError(str(error)) from None
    for language in ('en', 'es'):
        key = 'voice_' + language
        if key in overrides and not VOICE_CATALOG.available(ENGINE.parent, overrides[key]):
            # Keep the saved selection for the UI; speech uses the installed
            # desktop voice until the selected model is available again.
            del overrides[key]
    # Desktop mute is a global stop for speech. The GoOSe profile may add a
    # mute, but it must never silently unmute the desktop preference.
    overrides['muted'] = settings['muted'] or overrides.get('muted', False)
    settings.update(overrides)
    return settings, rules


def checked_voice(voice_id, language=None):
    if (not isinstance(voice_id, str) or voice_id not in VOICE_CATALOG.VOICES
            or (language and VOICE_CATALOG.VOICES[voice_id]['language'] != language)):
        raise SpeechError('Choose an installed voice for this language.')
    return VOICE_CATALOG.VOICES[voice_id]


def preferences():
    return dict(ok=True, settings=config(), voices=VOICE_CATALOG.catalog(ENGINE.parent), status=status())


def display_settings():
    try:
        return effective_config()[0]
    except SpeechError:
        return config()


def metadata(settings=None, **extra):
    settings = settings or display_settings()
    return dict(phase='idle', source='none', queue_count=0, error=None,
                muted=settings['muted'], voice_replies=settings['voice_replies'],
                agent_replies=settings['agent_replies'], voice_en=settings['voice_en'], voice_es=settings['voice_es'], **extra)


def status():
    value = read_json(ROOT / 'status.json', metadata())
    settings = display_settings()
    value.update({key: settings[key] for key in ('muted', 'voice_replies', 'agent_replies', 'voice_en', 'voice_es')})
    return value


def validate_text(value):
    if (not isinstance(value, str) or not value.strip() or len(value) > MAX_CHARS
            or len(value.encode('utf-8')) > MAX_BYTES
            or re.search(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]', value)):
        raise SpeechError('Speech needs 1–16,000 characters of plain text without control codes.')
    return value.strip()


def spoken_reply(text):
    """Read the prose of automatic replies; leave full code and links in their text UI."""
    text = re.sub(r'(?ms)^\s*(`{3,}|~{3,})[^\n]*\n.*?(?:^\s*\1\s*$|\Z)',
                  'Code omitted; see the text reply.', text)
    text = re.sub(r'!?\[([^\]\n]+)\]\([^\s)]+(?:\s+"[^"]*")?\)', r'\1', text)
    text = re.sub(r'https?://[^\s<>]+', 'link', text)
    text = re.sub(r'(?m)^\s{0,3}(?:#{1,6}|[-*+]|>)\s+', '', text)
    text = text.replace('**', '').replace('__', '').replace('`', '')
    return text.strip() or 'The reply is ready; see the text.'


def blocked_reason():
    try:
        if session_locked():
            return 'Speech is paused while the screen is locked.'
        presentation = read_json(PRESENTATION)
        if not presentation or type(presentation.get('active')) is not bool:
            return 'Presentation status is unavailable.'
        if presentation['active']:
            return 'Speech is paused during presentation mode.'
        dictation = read_json(DICTATION, {})
        if dictation and dictation.get('phase') not in ('idle', 'recording', 'transcribing', 'sending', 'ready', 'error'):
            return 'Microphone status is unavailable.'
        if dictation.get('phase') == 'recording':
            return 'Speech is paused while the microphone is recording.'
        live_talk = read_json(LIVE_TALK, {})
        if live_talk.get('active') and live_talk.get('phase') == 'listening':
            return 'Speech is paused while live talk is listening.'
    except (SpeechError, OSError):
        return 'Desktop privacy status is unavailable.'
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


def chunks(text, limit=600):
    """Bound first-audio latency without keeping a second model resident."""
    while len(text) > limit:
        window = text[:limit + 1]
        matches = list(re.finditer(r'[.!?](?:["\u201d\u2019\'])?\s+|\n\n', window))
        split = matches[-1].end() if matches and matches[-1].end() > limit // 3 else window.rfind(' ')
        if split < limit // 3:
            split = limit
        yield text[:split].strip()
        text = text[split:].lstrip()
    if text:
        yield text


def gated(settings, source):
    if settings['muted']:
        return 'Speech is muted.'
    if source == 'voice' and not settings['voice_replies']:
        return 'Spoken voice replies are off.'
    if source in ('agent', 'codex') and not settings['agent_replies']:
        return 'Automatic agent replies are off.'
    return blocked_reason()


def language_for(text, requested, settings):
    if requested != 'auto':
        return requested
    if settings['language'] != 'auto':
        return settings['language']
    words = re.findall(r'[a-záéíóúüñ]+', text.lower())
    spanish = {'el', 'los', 'las', 'una', 'unos', 'unas', 'para', 'pero', 'está', 'están',
               'es', 'son', 'tiene', 'tienes', 'puedes', 'también', 'qué', 'cómo', 'hola', 'gracias'}
    english = {'the', 'is', 'are', 'and', 'this', 'that', 'you', 'your', 'with', 'for', 'can', 'have'}
    es = sum(word in spanish for word in words)
    en = sum(word in english for word in words)
    distinct_spanish = bool(set(words) & {'hola', 'gracias', 'cómo', 'qué', 'también'})
    return 'es' if es > en and (es >= 2 or distinct_spanish or any(c in text.lower() for c in 'ñ¿¡')) else 'en'


def stop_process(process):
    if process and process.poll() is None:
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass


def playback_levels(path):
    """An RMS envelope of the synthesized WAV, LEVEL_RATE windows a second; no output capture needed."""
    levels = []
    with wave.open(str(path), 'rb') as audio:
        if audio.getsampwidth() != 2:
            raise SpeechError('The local speech engine returned unsupported audio.')
        frame_count = max(1, audio.getframerate() // LEVEL_RATE)
        while True:
            data = audio.readframes(frame_count)
            if not data:
                break
            samples = array('h')
            samples.frombytes(data[:len(data) & ~1])
            if sys.byteorder != 'little':
                samples.byteswap()
            if not samples:
                continue
            rms = math.sqrt(sum(sample * sample for sample in samples) / len(samples)) / 32768
            levels.append(round(min(1.0, rms / 0.16), 3))
    if not levels:
        raise SpeechError('The local speech engine returned empty audio.')
    return levels


class SpeechDaemon:
    def __init__(self):
        self.condition = threading.Condition(threading.RLock())
        self.queue = deque()
        self.current = None
        self.process = None
        self.generation = 0
        self.phase = 'idle'
        self.error = None
        self.level = 0.0
        self.closing = False
        self.recent_replies = deque()
        self.last_job_id = None
        self.last_job_outcome = None

    def publish(self):
        value = metadata()
        visible_job = self.current or (self.queue[0] if self.queue else None)
        value.update(phase=self.phase, source=visible_job['source'] if visible_job else 'none',
                     queue_count=len(self.queue), error=self.error, level=self.level,
                     job_id=visible_job['id'] if visible_job else None,
                     last_job_id=self.last_job_id, last_job_outcome=self.last_job_outcome)
        write_json(ROOT / 'status.json', value)

    def cancel(self, message=None):
        with self.condition:
            if self.current:
                self.last_job_id = self.current['id']
                self.last_job_outcome = 'cancelled'
            self.generation += 1
            self.queue.clear()
            self.recent_replies.clear()
            stop_process(self.process)
            self.phase = 'idle'
            self.level = 0.0
            self.error = message
            self.current = None
            self.publish()
            self.condition.notify_all()

    def cancel_job(self, job_id):
        if not isinstance(job_id, str) or not re.fullmatch(r'[a-f0-9]{32}', job_id):
            raise SpeechError('Choose a valid speech job.')
        with self.condition:
            if self.current and self.current['id'] == job_id:
                self.generation += 1
                for queued in self.queue:
                    queued['generation'] = self.generation
                stop_process(self.process)
                self.current = None
                self.last_job_id = job_id
                self.last_job_outcome = 'cancelled'
                self.phase = 'queued' if self.queue else 'idle'
                self.level = 0.0
                self.publish()
                self.condition.notify_all()
                return dict(ok=True, stopped=True)
            before = len(self.queue)
            self.queue = deque(job for job in self.queue if job['id'] != job_id)
            if len(self.queue) != before:
                self.last_job_id = job_id
                self.last_job_outcome = 'cancelled'
                if not self.current:
                    self.phase = 'queued' if self.queue else 'idle'
                self.publish()
                return dict(ok=True, stopped=True)
            return dict(ok=True, stopped=False)

    def submit(self, request):
        source = request.get('source', 'manual')
        requested = request.get('language', 'auto')
        if source not in SOURCES or requested not in ('auto', 'en', 'es'):
            raise SpeechError('The speech source or language is invalid.')
        text = validate_text(request.get('text'))
        if source in AUTOMATIC_SOURCES:
            text = spoken_reply(text)
        with self.condition:
            settings, rules = effective_config(source)
            reason = gated(settings, source)
            if reason:
                return dict(ok=True, accepted=False, skipped=True, message=reason)
            explicit_voice = request.get('voice')
            language = (checked_voice(explicit_voice)['language'] if requested == 'auto' and explicit_voice
                        else language_for(text, requested, settings))
            text = speech_personality.pronounce(text, language, rules)
            if len(text) > MAX_CHARS or len(text.encode('utf-8')) > MAX_BYTES:
                raise SpeechError('Output pronunciation makes speech too long.')
            voice_id = explicit_voice or settings['voice_' + language]
            checked_voice(voice_id, language)
            if not VOICE_CATALOG.available(ENGINE.parent, voice_id):
                raise SpeechError('This voice is unavailable. Choose another installed voice in Settings.')
            fingerprint = (hashlib.sha256(json.dumps((text, language, voice_id, settings['rate']),
                                                ensure_ascii=False).encode('utf-8')).digest()
                           if source in AUTOMATIC_SOURCES and source != 'talk' else None)
            if fingerprint is not None:
                now = time.monotonic()
                while self.recent_replies and now - self.recent_replies[0][0] > REPLAY_WINDOW:
                    self.recent_replies.popleft()
                if (any(job.get('fingerprint') == fingerprint for job in self.queue)
                        or self.current and self.current.get('fingerprint') == fingerprint
                        or any(saved == fingerprint for _, saved in self.recent_replies)):
                    return dict(ok=True, accepted=False, skipped=True, message='This reply was already spoken or queued.')
                # A new automatic reply replaces older automatic replies still waiting.
                self.queue = deque(job for job in self.queue if job['source'] not in AUTOMATIC_SOURCES)
            if len(self.queue) + bool(self.current) >= MAX_QUEUE:
                raise SpeechError('The speech queue is full. Stop it or wait for a reply to finish.')
            job_id = secrets.token_hex(16)
            self.queue.append(dict(id=job_id, text=text, source=source, fingerprint=fingerprint,
                                   language=language, voice=voice_id,
                                   rate=settings['rate'], generation=self.generation, queued_at=time.time()))
            if not self.current:
                self.phase = 'queued'
            self.error = None
            self.publish()
            self.condition.notify()
        return dict(ok=True, accepted=True, queued=True, job_id=job_id, message='Speech queued.')

    def check(self, generation, source):
        with self.condition:
            if self.closing or generation != self.generation:
                raise Cancelled()
        reason = gated(effective_config(source)[0], source)
        if reason:
            self.cancel()
            raise Cancelled()

    def run_process(self, arguments, job, input_data=None, timeout=180, levels=None):
        self.check(job['generation'], job['source'])
        with self.condition:
            if job['generation'] != self.generation:
                raise Cancelled()
            process = subprocess.Popen(arguments, stdin=subprocess.PIPE if input_data is not None else subprocess.DEVNULL,
                                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
            self.process = process
        deadline = time.monotonic() + timeout
        playback_started = time.monotonic()
        # Playback publishes its level at LEVEL_RATE; synthesis keeps the 100 ms poll.
        poll = 1 / LEVEL_RATE if levels is not None else .10
        try:
            first = True
            while True:
                self.check(job['generation'], job['source'])
                if time.monotonic() > deadline:
                    raise SpeechError('Speech processing took too long. Try a shorter text.')
                try:
                    process.communicate(input=input_data if first else None, timeout=poll)
                    break
                except subprocess.TimeoutExpired:
                    first = False
                    if levels is not None:
                        index = min(len(levels) - 1, int((time.monotonic() - playback_started) * LEVEL_RATE))
                        with self.condition:
                            if job['generation'] == self.generation:
                                self.level = levels[index] if index >= 0 else 0.0
                                self.publish()
            self.check(job['generation'], job['source'])
            if process.returncode:
                raise SpeechError('Local speech output failed. Check the speech engine and audio output.')
        finally:
            stop_process(process)
            try:
                process.wait(timeout=2)
            except subprocess.TimeoutExpired:
                pass
            with self.condition:
                if self.process is process:
                    self.process = None
                if levels is not None and job['generation'] == self.generation:
                    self.level = 0.0
                    self.publish()

    def worker(self):
        while True:
            with self.condition:
                self.condition.wait_for(lambda: self.queue or self.closing)
                if self.closing:
                    return
                job = self.queue.popleft()
                if time.time() - job['queued_at'] > MAX_QUEUE_AGE:
                    job.pop('text', None)
                    self.last_job_id = job['id']
                    self.last_job_outcome = 'expired'
                    self.phase = 'queued' if self.queue else 'idle'
                    self.publish()
                    continue
                self.current = job
                self.phase = 'synthesizing'
                self.error = None
                self.publish()
            folder = None
            completed = False
            try:
                self.check(job['generation'], job['source'])
                folder = Path(tempfile.mkdtemp(prefix='job-', dir=ROOT / 'jobs'))
                output = folder / 'speech.wav'
                for passage in chunks(job['text']):
                    with self.condition:
                        if job['generation'] != self.generation:
                            raise Cancelled()
                        self.phase = 'synthesizing'
                        self.publish()
                    self.run_process([str(ENGINE), '--output', str(output), '--language', job['language'],
                                      '--voice', job['voice'], '--rate', str(job['rate'])], job, passage.encode('utf-8'))
                    info = output.lstat()
                    if not stat.S_ISREG(info.st_mode) or info.st_size < 44 or info.st_size > 128 * 1024 * 1024:
                        raise SpeechError('The local speech engine returned invalid audio.')
                    levels = playback_levels(output)
                    with self.condition:
                        if job['generation'] != self.generation:
                            raise Cancelled()
                        self.phase = 'speaking'
                        self.publish()
                    self.run_process(['/usr/bin/pw-play', '--properties={ media.name="Local speech" node.name="xhr1s-speech" }',
                                      str(output)], job, timeout=1200, levels=levels)
                    output.unlink(missing_ok=True)
                completed = True
            except Cancelled:
                pass
            except (SpeechError, OSError, wave.Error, subprocess.SubprocessError):
                with self.condition:
                    if job['generation'] == self.generation:
                        self.error = 'Local speech failed. Check the speech engine and audio output.'
                        notify(self.error)
            finally:
                if folder:
                    shutil.rmtree(folder, ignore_errors=True)
                job.pop('text', None)
                passage = None
                with self.condition:
                    if completed and job['generation'] == self.generation and job['fingerprint'] is not None:
                        self.recent_replies.append((time.monotonic(), job['fingerprint']))
                    if job['generation'] == self.generation:
                        self.last_job_id = job['id']
                        self.last_job_outcome = 'completed' if completed else 'error'
                    if self.current is job:
                        self.current = None
                    self.phase = 'queued' if self.queue else ('error' if self.error else 'idle')
                    self.level = 0.0
                    self.publish()

    def handle(self, request):
        action = request.get('action')
        if action == 'speak':
            return self.submit(request)
        if action == 'stop':
            self.cancel()
            return dict(ok=True, message='Speech stopped; queue cleared.')
        if action == 'stop_job':
            return self.cancel_job(request.get('job_id'))
        if action == 'refresh':
            with self.condition:
                if self.current and gated(effective_config(self.current['source'])[0], self.current['source']):
                    self.cancel()
                else:
                    self.publish()
            return dict(ok=True)
        if action == 'ping':
            return dict(ok=True)
        raise SpeechError('Unknown speech action.')

    def serve(self):
        initialize()
        with locked('daemon.lock', blocking=False):
            # A crashed daemon never replays requests. Remove only its private temporary audio.
            for path in (ROOT / 'jobs').iterdir():
                if re.fullmatch(r'job-[a-z0-9_]+', path.name) and path.is_dir() and not path.is_symlink():
                    shutil.rmtree(path)
            server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            endpoint = ROOT / 'control.sock'
            endpoint.unlink(missing_ok=True)
            server.bind(str(endpoint))
            os.chmod(endpoint, 0o600)
            server.listen(8)
            thread = threading.Thread(target=self.worker, name='local-speech-worker', daemon=True)
            self.publish()
            thread.start()
            def shutdown(*unused):
                self.closing = True
                self.cancel()
                server.close()
            previous = {number: signal.signal(number, shutdown) for number in (signal.SIGTERM, signal.SIGINT)}
            try:
                while not self.closing:
                    try:
                        connection, _ = server.accept()
                    except OSError:
                        if self.closing:
                            break
                        raise
                    with connection:
                        connection.settimeout(.5)
                        try:
                            pid, uid, gid = struct.unpack('3i', connection.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
                            if uid != os.getuid():
                                continue
                            payload = receive(connection, MAX_PACKET)
                            request = json.loads(payload)
                            if not isinstance(request, dict):
                                raise SpeechError('Invalid speech request.')
                            result = self.handle(request)
                        except (OSError, ValueError, SpeechError):
                            result = dict(ok=False, message='The speech request could not be completed.')
                        finally:
                            # The request body must not remain referenced while accept() sleeps.
                            payload = None
                            request = None
                        try:
                            connection.sendall(json.dumps(result).encode() + b'\n')
                        except OSError:
                            pass
            finally:
                self.closing = True
                self.cancel()
                thread.join(timeout=4)
                server.close()
                endpoint.unlink(missing_ok=True)
                for number, handler in previous.items():
                    signal.signal(number, handler)
        return 0


def receive(connection, limit):
    payload = bytearray()
    deadline = time.monotonic() + .5
    while len(payload) <= limit:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise SpeechError('The speech request timed out.')
        connection.settimeout(remaining)
        chunk = connection.recv(min(8192, limit + 1 - len(payload)))
        if not chunk:
            break
        payload.extend(chunk)
        if b'\n' in chunk:
            break
    if len(payload) > limit or not payload.endswith(b'\n'):
        raise SpeechError('Invalid speech request.')
    return bytes(payload)


def contact(request):
    connection = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        connection.settimeout(1.5)
        connection.connect(str(ROOT / 'control.sock'))
        pid, uid, gid = struct.unpack('3i', connection.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
        if uid != os.getuid():
            raise SpeechError('Speech service ownership could not be verified.')
        connection.sendall(json.dumps(request, ensure_ascii=False).encode('utf-8') + b'\n')
        result = json.loads(receive(connection, 4096))
        if not isinstance(result, dict) or type(result.get('ok')) is not bool:
            raise SpeechError('Speech service returned invalid metadata.')
        return result
    except (FileNotFoundError, ConnectionRefusedError):
        return None
    except (OSError, ValueError):
        raise SpeechError('Speech service is unavailable.') from None
    finally:
        connection.close()


def start_service():
    with locked('launch.lock'):
        if contact(dict(action='ping')):
            return
        arguments = ['/usr/bin/systemd-run', '--user', '--quiet', '--collect', '--service-type=exec',
                     '--unit=' + UNIT, '--description=' + DESCRIPTION,
                     '--property=PartOf=graphical-session.target', '--property=KillMode=mixed',
                     '--property=TimeoutStopSec=5s', '--property=UMask=0077', '--property=NoNewPrivileges=yes',
                     '--property=Nice=10', '--property=MemoryMax=2G', '--property=CPUQuota=200%',
                     '--property=LimitCORE=0', '--property=RestrictAddressFamilies=AF_UNIX',
                     '--property=StandardOutput=null', '--property=StandardError=null',
                     '--property=ExecStopPost=' + str(HELPER) + ' _cleanup',
                     '--', str(HELPER), '_daemon']
        result = subprocess.run(arguments, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                stderr=subprocess.DEVNULL, timeout=8)
        # Another launch, or a previous daemon finishing shutdown, may briefly own the unit name.
        for _ in range(30):
            if contact(dict(action='ping')):
                return
            time.sleep(.05)
        raise SpeechError('The local speech service could not start.')


def speak(text, source='manual', language='auto', voice=None):
    text = validate_text(text)
    reason = gated(effective_config(source)[0], source)
    if reason:
        return dict(ok=True, accepted=False, skipped=True, message=reason)
    if not ENGINE.is_file() or not os.access(ENGINE, os.X_OK):
        raise SpeechError('The local speech engine is not installed.')
    if voice is not None:
        checked_voice(voice, None if language == 'auto' else language)
    start_service()
    request = dict(action='speak', text=text, source=source, language=language)
    if voice is not None:
        request['voice'] = voice
    result = contact(request)
    if not result:
        raise SpeechError('The local speech service stopped before accepting text.')
    return result


def sample(voice_id):
    voice = checked_voice(voice_id)
    return speak(voice['sample'], 'manual', voice['language'], voice_id)


def control(action, job_id=None):
    request = dict(action=action)
    if job_id is not None:
        request['job_id'] = job_id
    result = contact(request)
    if result is None:
        write_json(ROOT / 'status.json', metadata())
        return dict(ok=True, message='Speech is idle.')
    return result


def change_setting(key, value):
    with locked():
        settings = config()
        if key in ('muted', 'voice_replies', 'agent_replies'):
            if value not in ('on', 'off', 'toggle'):
                raise SpeechError('Use on, off, or toggle.')
            settings[key] = not settings[key] if value == 'toggle' else value == 'on'
        elif key == 'language':
            if value not in ('auto', 'en', 'es'):
                raise SpeechError('Choose auto, en, or es.')
            settings[key] = value
        elif key == 'rate':
            try:
                rate = float(value)
            except ValueError:
                raise SpeechError('Choose a speech rate from 0.6 to 1.8.') from None
            if not 0.6 <= rate <= 1.8:
                raise SpeechError('Choose a speech rate from 0.6 to 1.8.')
            settings[key] = rate
        elif key == 'voice':
            voice = checked_voice(value)
            if not VOICE_CATALOG.available(ENGINE.parent, value):
                raise SpeechError('This voice is unavailable. Choose another installed voice in Settings.')
            key = 'voice_' + voice['language']
            settings[key] = value
        else:
            raise SpeechError('Unknown speech setting.')
        directory(CONFIG.parent)
        write_json(CONFIG, settings)
    control('stop' if key == 'muted' and settings['muted'] else 'refresh')
    return dict(ok=True, **{key: settings[key]})


def selected_text(primary):
    # Reading either clipboard is an explicit action, never automatic or background monitoring.
    arguments = ['/usr/bin/wl-paste', '--no-newline', '--type', 'text']
    if primary:
        arguments.append('--primary')
    process = subprocess.Popen(arguments, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    try:
        import selectors
        selector = selectors.DefaultSelector()
        selector.register(process.stdout, selectors.EVENT_READ)
        data = bytearray()
        deadline = time.monotonic() + 2
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0 or not selector.select(remaining):
                raise SpeechError('No readable selected text is available.' if primary else 'No readable clipboard text is available.')
            chunk = os.read(process.stdout.fileno(), min(8192, MAX_BYTES + 1 - len(data)))
            if not chunk:
                break
            data.extend(chunk)
            if len(data) > MAX_BYTES:
                raise SpeechError('Selected text is too long; choose a shorter passage.')
        process.wait(timeout=.5)
        if process.returncode:
            raise SpeechError('This application does not expose selected text. Copy it and use Speak clipboard.')
        try:
            return validate_text(data.decode('utf-8'))
        except UnicodeError:
            raise SpeechError('The selection is not UTF-8 text.') from None
    finally:
        if process.poll() is None:
            process.kill()
        process.wait(timeout=2)
        process.stdout.close()
        if 'selector' in locals():
            selector.close()


# The dock's Stop, Super+Ctrl+Esc, the launcher and this menu's Stop all run this: it stops
# desktop speech and clears its queue, and stops GoOSe's own voice through the agent, whose speech
# this daemon doesn't own. It names what didn't stop on stderr, one line each, and notifies by
# itself when GoOSe's voice goes on.
STOP_EVERY_VOICE = [str(HOME / '.local/bin/desktop-agent'), 'stop-speech', '--all']


def stop_every_voice():
    """The menu's Stop, the same as the dock's, Super+Ctrl+Esc and the launcher's. Unless
    desktop-agent says desktop speech stopped, desktop speech is stopped here as well, as before:
    when desktop-agent is missing, too slow or too old for stop-speech, fails without naming what
    didn't stop, or names desktop speech. Its failure then raises in this daemon's own words (its
    diagnostic lines are not for people), and the menu notifies it. A GoOSe voice failure is not
    notified again: desktop-agent has notified it."""
    try:
        result = subprocess.run(STOP_EVERY_VOICE, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE, text=True, timeout=20, check=False)
    except (OSError, subprocess.SubprocessError):
        return control('stop')
    if result.returncode == 0:
        return dict(ok=True, message='Speech stopped; queue cleared.')
    # Status 1 is the stop's own failure, a line for each voice that didn't stop. Anything else says
    # nothing about desktop speech: 2 is a usage error (it never ran), and a signal can cut its
    # report short.
    problems = result.stderr.splitlines() if result.returncode == 1 else []
    goose = any(line.startswith("GoOSe's voice didn't stop") for line in problems)
    if goose and not any(line.startswith("Desktop speech didn't stop") for line in problems):
        return dict(ok=False, message="Couldn't stop GoOSe's voice.")
    stopped = control('stop')
    return dict(ok=False, message="Couldn't stop GoOSe's voice.") if goose else stopped


LANGUAGES = ('auto', 'en', 'es')
RATES = ('0.8', '1.0', '1.2', '1.4', '1.6')


def choose(labels, prompt, *, glyph='speech', icons=None, meta=None, current=None):
    """A short menu on the resident palette: the chosen index, or None (Esc, or no menu). glyph: the
    palette's header glyph; icons: one glyph per label, or none (a menu shows its icons on every row or
    none); meta: the text between a row's title and its muted note ("Language: auto"); current: the
    index of the chooser's current value, which the palette checks and starts on."""
    argv = [str(PICKER), '--dmenu', '--index', '--only-match', '--log-level=none', '--log-no-syslog',
            '--width=66', '--lines=10', '--prompt=' + prompt, '--goose-icon=' + glyph]
    rows = labels
    if icons:
        if len(icons) != len(labels):
            raise SpeechError('Menu icons must match their rows.')
        rows = [label + '\0icon\x1f' + icon for label, icon in zip(labels, icons)]
    else:
        argv.append('--no-icons')
    if meta:
        argv.append('--goose-meta=' + meta)
    if current is not None:
        argv.append('--goose-selected=%d' % current)
    result = subprocess.run(argv, input='\n'.join(rows) + '\n', text=True, capture_output=True)
    answer = result.stdout.strip()
    return int(answer) if not result.returncode and answer.isdigit() and int(answer) < len(labels) else None


def current_index(values, current):
    """Where a chooser's current value is among its values, or None."""
    return values.index(current) if current in values else None


def voices_in_use(settings, voices):
    """The voices in use, one per language (as indexes into voices)."""
    return [n for n, voice in enumerate(voices) if settings['voice_' + voice['language']] == voice['id']]


def current_voice(settings, voices):
    """The voice to check: the one in use for the language speech is set to (English for automatic,
    which tells the languages apart by the text), else the first voice in use."""
    in_use = voices_in_use(settings, voices)
    return next((n for n in in_use if voices[n]['language'] == settings['language']), in_use[0] if in_use else None)


def voice_labels(settings, voices):
    """The voice chooser's rows ("Kristin · English (US)": the language is the muted note). Each
    language has a voice in use: the check marks one (current_voice), and the others say so in
    their note ("Davefx · Spanish (Spain) · in use"), as the old " · selected" did for both."""
    checked, in_use = current_voice(settings, voices), voices_in_use(settings, voices)
    return [voice['label'] + (' · in use' if n in in_use and n != checked else '') for n, voice in enumerate(voices)]


def menu():
    settings = config()
    labels = ['Speak selected text', 'Speak clipboard text', 'Stop speech and clear its queue',
              'Unmute speech' if settings['muted'] else 'Mute speech',
              'Spoken voice replies: ' + ('on' if settings['voice_replies'] else 'off'),
              'Speak GoOSe replies: ' + ('on' if settings['agent_replies'] else 'off'),
              'Language: ' + settings['language'], 'Speed: ' + str(settings['rate']) + '×',
              'Choose or preview a voice…']
    # The glyphs of Settings' Speech page (the entity glyph while it speaks, volume-x while muted); a stop
    # is circle-stop, as a recording's (Settings' square button reads as an empty checkbox in a row tile).
    picked = choose(labels, 'Local speech: ', glyph='volume-x' if settings['muted'] else 'speech', meta=': ',
                    icons=['speech', 'clipboard', 'circle-stop', 'volume-2' if settings['muted'] else 'volume-x',
                           'message-circle', 'message-square', 'globe', 'gauge', 'audio-waveform'])
    if picked in (0, 1):
        reason = gated(settings, 'selection' if picked == 0 else 'clipboard')
        if reason:
            return dict(ok=True, accepted=False, skipped=True, message=reason)
        return speak(selected_text(picked == 0), 'selection' if picked == 0 else 'clipboard')
    if picked == 2:
        return stop_every_voice()
    if picked in (3, 4, 5):
        return change_setting(('muted', 'voice_replies', 'agent_replies')[picked - 3], 'toggle')
    if picked == 6:
        language = choose(['Automatic (English / Spanish)', 'English', 'Spanish'], 'Speech language: ', glyph='globe',
                          current=current_index(LANGUAGES, settings['language']))
        if language is not None:
            return change_setting('language', LANGUAGES[language])
    if picked == 7:
        nearest = next((n for n, value in enumerate(RATES) if abs(float(value) - settings['rate']) < .005), None)
        rate = choose([value + '×' for value in RATES], 'Speech speed: ', glyph='gauge', current=nearest)
        if rate is not None:
            return change_setting('rate', RATES[rate])
    if picked == 8:
        voices = [v for v in VOICE_CATALOG.catalog(ENGINE.parent) if v['available']]
        index = choose(voice_labels(settings, voices), 'Voice: ', meta=' · ', current=current_voice(settings, voices))
        if index is not None:
            voice = voices[index]
            action = choose(['Use this voice (silent)', 'Listen to a short sample'], voice['label'] + ': ',
                            icons=['check', 'play'])
            if action == 0:
                return change_setting('voice', voice['id'])
            if action == 1:
                return sample(voice['id'])
    return dict(ok=True)


def notify(message):
    try:
        subprocess.run(['/usr/bin/notify-send', '--app-name=Speech', '--', 'Local speech', message],
                       stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=2)
    except (OSError, subprocess.SubprocessError):
        pass


def cleanup():
    initialize()
    for path in (ROOT / 'jobs').iterdir():
        if re.fullmatch(r'job-[a-z0-9_]+', path.name) and path.is_dir() and not path.is_symlink():
            shutil.rmtree(path)
    write_json(ROOT / 'status.json', metadata())
    (ROOT / 'control.sock').unlink(missing_ok=True)


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=('speak', 'selected', 'clipboard', 'stop', 'mute', 'voice-replies',
                                          'agent-replies', 'language', 'rate', 'voice', 'sample', 'voices', 'preferences',
                                          'menu', 'status', 'config', '_daemon', '_cleanup', '_init'))
    parser.add_argument('value', nargs='?', default='toggle')
    parser.add_argument('--source', choices=SOURCES, default='manual')
    parser.add_argument('--language', choices=('auto', 'en', 'es'), default='auto')
    parser.add_argument('--voice', dest='request_voice', choices=tuple(VOICE_CATALOG.VOICES))
    parser.add_argument('--job-id')
    parser.add_argument('--json', action='store_true')
    args = parser.parse_args()
    try:
        initialize()
        if args.action == '_init':
            control('refresh')
            return 0
        if args.action == '_daemon':
            return SpeechDaemon().serve()
        if args.action == '_cleanup':
            cleanup()
            return 0
        if args.action == 'speak':
            raw = sys.stdin.buffer.read(MAX_BYTES + 1)
            if len(raw) > MAX_BYTES:
                raise SpeechError('Speech input is too long; choose a shorter passage.')
            try:
                text = raw.decode('utf-8')
            except UnicodeError:
                raise SpeechError('Speech input must be UTF-8 text.') from None
            result = speak(text, args.source, args.language, args.request_voice)
        elif args.action in ('selected', 'clipboard'):
            source = 'selection' if args.action == 'selected' else 'clipboard'
            reason = gated(effective_config(source)[0], source)
            result = (dict(ok=True, accepted=False, skipped=True, message=reason) if reason else
                      speak(selected_text(args.action == 'selected'), source, args.language, args.request_voice))
        elif args.action == 'stop':
            result = control('stop_job' if args.job_id else 'stop', args.job_id)
        elif args.action in ('mute', 'voice-replies', 'agent-replies', 'language', 'rate', 'voice'):
            key = 'muted' if args.action == 'mute' else args.action.replace('-', '_')
            result = change_setting(key, args.value)
        elif args.action == 'menu':
            result = menu()
        elif args.action == 'status':
            result = status()
        elif args.action == 'voices':
            result = dict(ok=True, voices=VOICE_CATALOG.catalog(ENGINE.parent))
        elif args.action == 'preferences':
            result = preferences()
        elif args.action == 'sample':
            result = sample(args.request_voice or args.value)
        else:
            result = config()
        if result.get('skipped') and args.action in ('selected', 'clipboard', 'menu'):
            notify(result['message'])
        print(json.dumps(result, ensure_ascii=False))
        return 0 if result.get('ok', True) else 1
    except (SpeechError, OSError, subprocess.SubprocessError):
        error = sys.exception()
        message = str(error) if isinstance(error, SpeechError) else 'Local speech is unavailable. Check Speech controls.'
        if args.action in ('selected', 'clipboard', 'menu'):
            notify(message)
        print(json.dumps(dict(ok=False, message=message)))
        return 1


if __name__ == '__main__':
    raise SystemExit(main())
