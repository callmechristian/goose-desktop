"""Explicit local microphone capture, offline transcription and guarded delivery."""
import argparse
from array import array
from contextlib import contextmanager
import fcntl
import json
import math
import os
from pathlib import Path
import re
import secrets
import select
import signal
import stat
import subprocess
import sys
import tempfile
import time
import wave

HOME = Path('/home/xhr1s')
ROOT = Path('/run/user') / str(os.getuid()) / 'desktop-dictation'
CONFIG = HOME / '.config/xhr1s-desktop/dictation.json'
HELPER = HOME / '.local/bin/desktop-dictation'
# Menus show on the resident palette (fuzzel's dmenu, drop-in; fuzzel itself when it is not running).
PICKER = HOME / '.local/bin/goose-pick'
ENGINE = HOME / '.local/share/xhr1s-dictation-runtime/transcribe'
PREVIEW = HOME / '.local/share/xhr1s-desktop/dictation-preview'
PRESENTATION = ROOT.parent / 'desktop-presentation/status.json'
UNIT = 'xhr1s-dictation.service'
DESCRIPTION = 'Local dictation (xhr1s)'
DEFAULT = {'version': 1, 'language': 'auto', 'microphone': 'default', 'max_seconds': 120, 'auto_insert': True}
TOKEN = re.compile(r'[a-f0-9]{32}\Z')
SOURCE = re.compile(r'[A-Za-z0-9_.:@-]{1,240}\Z')
ACTIVE = {'active', 'activating', 'deactivating', 'reloading'}
MAX_TEXT = 8000
# The microphone level while recording: the newest 40 ms of 16 kHz PCM16, 25 times a second, so
# the voice orbs follow syllables (4-6 a second) instead of stepping at 10 Hz.
LEVEL_INTERVAL = .04
LEVEL_BYTES = 1280


class DictationError(Exception):
    pass


def directory(path):
    path.mkdir(mode=0o700, exist_ok=True)
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise DictationError('Dictation storage must be private and user-owned.')


def initialize():
    directory(ROOT)
    directory(ROOT / 'jobs')


def read_json(path, fallback=None, limit=65536):
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError:
        return fallback
    with os.fdopen(fd, 'rb') as source:
        info = os.fstat(source.fileno())
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                or info.st_mode & 0o077 or info.st_nlink != 1 or info.st_size > limit):
            raise DictationError('Dictation metadata is unavailable or unsafe.')
        try:
            data = json.load(source)
        except (ValueError, UnicodeError):
            raise DictationError('Dictation metadata is invalid.') from None
    if not isinstance(data, dict):
        raise DictationError('Dictation metadata is invalid.')
    return data


def write_json(path, value):
    fd, name = tempfile.mkstemp(prefix='.dictation-', dir=path.parent)
    try:
        with os.fdopen(fd, 'w') as target:
            json.dump(value, target, ensure_ascii=False)
            target.write('\n')
        os.replace(name, path)
    finally:
        Path(name).unlink(missing_ok=True)


@contextmanager
def locked():
    initialize()
    fd = os.open(ROOT/'state.lock', os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077 or info.st_nlink != 1:
            raise DictationError('Dictation lock is unsafe.')
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)


def token_path(token):
    if not isinstance(token, str) or not TOKEN.fullmatch(token):
        raise DictationError('The dictation request has expired.')
    path = ROOT/'jobs'/token
    directory(path)
    return path


def state():
    return read_json(ROOT/'status.json', {'phase':'idle','mode':'dictation','started_at':0,'request_id':''})


def publish(token, phase, error=None, **extra):
    with locked():
        current = state()
        if current.get('request_id') != token:
            return False
        current.update(phase=phase, error=error, level=0.0)
        current.update(extra)
        write_json(ROOT/'status.json', current)
        return True


def recording_level(path):
    """Read only the newest 40 ms of PCM from the private, growing recording."""
    try:
        with path.open('rb') as handle:
            size = handle.seek(0, os.SEEK_END)
            if size < 4096:
                return 0.0
            start = max(4096, size - LEVEL_BYTES)
            # Stay on a sample boundary (WAV data starts at an even offset), even when the
            # recorder has only written half of the newest sample.
            handle.seek(start - start % 2)
            data = handle.read(LEVEL_BYTES)
        samples = array('h')
        samples.frombytes(data[:len(data) & ~1])
        if sys.byteorder != 'little':
            samples.byteswap()
        if not samples:
            return 0.0
        rms = math.sqrt(sum(sample * sample for sample in samples) / len(samples)) / 32768
        return round(min(1.0, rms / 0.16), 3)
    except OSError:
        return 0.0


def presentation_active():
    try:
        value = read_json(PRESENTATION)
        return not value or type(value.get('active')) is not bool or value['active']
    except (OSError, DictationError):
        return True


def run(argv, timeout=5, **kwargs):
    try:
        result = subprocess.run(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL, timeout=timeout, **kwargs)
        if len(result.stdout) > 2*1024*1024:
            raise DictationError('A desktop service returned too much data.')
        return result
    except (OSError, subprocess.SubprocessError):
        raise DictationError('A required desktop service is unavailable.') from None


def config():
    value = read_json(CONFIG, dict(DEFAULT))
    # Migrate the original preview-only settings without resetting the microphone.
    value.setdefault('auto_insert',True)
    if (set(value) != set(DEFAULT) or type(value.get('version')) is not int or value['version'] != 1
            or value.get('language') not in ('auto','en','es')
            or type(value.get('auto_insert')) is not bool
            or not isinstance(value.get('microphone'), str) or not SOURCE.fullmatch(value['microphone'])
            or type(value.get('max_seconds')) is not int or not 10 <= value['max_seconds'] <= 120):
        raise DictationError('Dictation settings are invalid.')
    return value


def microphones():
    result = run(['/usr/bin/pactl','-f','json','list','sources'])
    try:
        values = json.loads(result.stdout)
    except ValueError:
        raise DictationError('Microphone information is unavailable.') from None
    if result.returncode or not isinstance(values, list) or len(values)>256:
        raise DictationError('Microphone information is unavailable.')
    devices = []
    for item in values:
        name = item.get('name','')
        if (not isinstance(name,str) or not SOURCE.fullmatch(name) or name.endswith('.monitor')
                or name.startswith('desktop_capture_') or item.get('monitor_of_sink') not in (None,'',-1,4294967295)):
            continue
        description = re.sub(r'[\x00-\x1f\x7f]', ' ', str(item.get('description',name)))[:120]
        devices.append({'name':name,'description':description,'mute':bool(item.get('mute',False))})
    return devices


def microphone(settings):
    selected = settings['microphone']
    if selected == 'default':
        result = run(['/usr/bin/pactl','get-default-source'])
        selected = result.stdout.decode().strip()
        if result.returncode or not SOURCE.fullmatch(selected):
            raise DictationError('The default microphone is unavailable.')
    matches = [d for d in microphones() if d['name']==selected]
    if not matches:
        raise DictationError('The selected microphone is disconnected. Choose another in Dictation settings.')
    if matches[0]['mute']:
        raise DictationError('The selected microphone is muted. Unmute it in Audio settings.')
    return selected


def unit_state(expected=None):
    result = run(['/usr/bin/systemctl','--user','show',UNIT,
        '--property=LoadState,ActiveState,Transient,Description,ExecStart'])
    values = dict(line.split('=',1) for line in result.stdout.decode().splitlines() if '=' in line)
    if values.get('LoadState')=='not-found':
        return False
    if result.returncode or not values.get('ActiveState'):
        raise DictationError('The dictation service could not be checked.')
    if values['ActiveState'] not in ACTIVE:
        return False
    start = values.get('ExecStart','')
    match = re.search(r'argv\[\]='+re.escape(str(HELPER))+r' _worker ([a-f0-9]{32}) ',start)
    if (result.returncode or values.get('Transient')!='yes' or values.get('Description')!=DESCRIPTION
            or not start.startswith('{ path='+str(HELPER)+' ; ') or not match):
        raise DictationError('Another service uses the dictation name; it was left alone.')
    return match.group(1)==expected if expected else True


def process_start(pid):
    if type(pid) is not int or pid<2:
        return None
    try:
        p = Path('/proc')/str(pid)
        if p.stat().st_uid != os.getuid():
            return None
        fields = (p/'stat').read_text().rsplit(') ',1)[1].split()
        return None if fields[0] in ('Z','X') else fields[19]
    except (OSError,IndexError):
        return None


def hide_locked():
    identity = read_json(ROOT/'preview-process.json',{})
    pid = identity.get('pid')
    if not process_start(pid) or process_start(pid)!=identity.get('start'):
        return
    try:
        fd = os.pidfd_open(pid)
    except ProcessLookupError:
        return
    try:
        if process_start(pid)!=identity.get('start'):
            return
        signal.pidfd_send_signal(fd,signal.SIGTERM)
        if not select.select([fd],[],[],1)[0]:
            signal.pidfd_send_signal(fd,signal.SIGKILL)
            if not select.select([fd],[],[],.3)[0]:
                raise DictationError('Dictation preview could not close.')
    except ProcessLookupError:
        pass
    finally:
        os.close(fd)


def hide():
    with locked():
        hide_locked()


def preview():
    with locked():
        value = state()
        if value.get('phase')!='ready' or presentation_active():
            raise DictationError('Dictation preview is unavailable or hidden during presentation.')
        payload = read_json(ROOT/'preview.json',{})
        if payload.get('request_id') != value['request_id']:
            raise DictationError('The dictation request has expired.')
        identity = read_json(ROOT/'preview-process.json',{})
        if identity.get('start') and process_start(identity.get('pid'))==identity['start']:
            return
        environment = dict(os.environ,DICTATION_REQUEST_ID=value['request_id'])
        child = subprocess.Popen(['/usr/bin/quickshell','--no-duplicate','-p',str(PREVIEW)],env=environment,
            stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        started = process_start(child.pid)
        if not started:
            raise DictationError('Dictation preview could not start; reopen it from Dictation controls.')
        write_json(ROOT/'preview-process.json',{'pid':child.pid,'start':started})


def clean_files(token):
    folder = token_path(token)
    for name in ('recording.wav','transcript.json','request.json','stop.json','cancel.json'):
        (folder/name).unlink(missing_ok=True)
    try:
        folder.rmdir()
    except OSError:
        pass


def cleanup(token):
    # Executed after all job children have stopped, including forced termination.
    try:
        with locked():
            current = state()
            if current.get('request_id')==token:
                try:
                    hide_locked()
                finally:
                    (ROOT/'preview.json').unlink(missing_ok=True)
                    (ROOT/'preview-process.json').unlink(missing_ok=True)
                    if current.get('phase') not in ('idle','error'):
                        current.update(phase='idle',error=None,level=0.0)
                    write_json(ROOT/'status.json',current)
    finally:
        clean_files(token)


def terminate(child):
    if child is None or child.poll() is not None:
        return
    child.send_signal(signal.SIGINT)
    try:
        child.wait(timeout=3)
    except subprocess.TimeoutExpired:
        child.kill()
        child.wait(timeout=3)


def valid_audio(path, maximum):
    try:
        with wave.open(str(path),'rb') as audio:
            duration = audio.getnframes()/audio.getframerate()
            if audio.getnchannels()!=1 or audio.getsampwidth()!=2 or audio.getframerate()!=16000:
                raise DictationError('Microphone audio format was not supported.')
            if not .3 <= duration <= maximum+2:
                raise DictationError('No usable speech was recorded. Try a longer phrase.')
    except (wave.Error,EOFError):
        raise DictationError('The microphone recording could not be finalized.') from None


def no_speech_message(result):
    measurements = result.get('input_audio')
    if isinstance(measurements, dict):
        values = [measurements.get(key) for key in ('rms', 'peak', 'clipped_fraction')]
        if all(type(value) in (int, float) and math.isfinite(value) and 0 <= value <= 1 for value in values):
            rms, peak, clipped_fraction = values
            if peak >= .999 and clipped_fraction >= .01:
                return 'Microphone input is overloaded and distorted. Lower the input volume in Audio settings and try again.'
            if rms < .0002:
                return 'Microphone input was silent or too quiet. Check the selected microphone, mute and input level in Audio settings.'
    return 'No clear speech was detected. Try a longer phrase closer to the microphone.'


def automatic_insert(token,text,request,cancel_check=None):
    """Insert only into the still-focused original target; otherwise keep a draft."""
    import delivery
    if request.get('mode')!='dictation' or not request.get('config',{}).get('auto_insert',True):
        return False,''
    with locked():
        current=state()
        if (current.get('request_id')!=token or current.get('phase')!='transcribing'
                or (token_path(token)/'cancel.json').exists()):
            return False,'Automatic insertion was cancelled; review this draft before using it.'
        if presentation_active():
            return False,'Automatic insertion paused for presentation mode; review this draft later.'
    def interrupted():
        return bool((cancel_check and cancel_check()) or (token_path(token)/'cancel.json').exists()
                    or state().get('request_id')!=token or presentation_active())
    try:
        # Release the state lock so Cancel can signal this worker while the
        # independent clipboard owner is starting. Recheck just before keys.
        delivery.paste_text(text,request.get('target') or {},automatic=True,cancel_check=interrupted)
    except delivery.DeliveryError:
        return False,'Automatic insertion could not verify the original focused app. Review, Paste or Copy this draft.'
    with locked():
        current=state()
        if current.get('request_id')!=token:
            return True,''
        current.update(phase='idle',error=None,level=0.0)
        write_json(ROOT/'status.json',current)
        (ROOT/'preview.json').unlink(missing_ok=True)
        return True,''


def worker(token):
    if not TOKEN.fullmatch(os.environ.get('INVOCATION_ID','')):
        raise DictationError('Use the desktop dictation controls to start recording.')
    folder = token_path(token)
    request = read_json(folder/'request.json')
    if not request or request.get('request_id')!=token:
        raise DictationError('The dictation request has expired.')
    settings = request['config']
    cancelled = False
    def cancel_signal(*_):
        nonlocal cancelled
        cancelled = True
    signal.signal(signal.SIGINT,cancel_signal)
    signal.signal(signal.SIGTERM,cancel_signal)
    audio = folder/'recording.wav'
    transcript = folder/'transcript.json'
    recorder = engine = None
    try:
        if (folder/'stop.json').exists() or (folder/'cancel.json').exists():
            return 0
        source = microphone(settings)
        publish(token,'recording',started_at=time.time())
        recorder = subprocess.Popen(['/usr/bin/pw-record','--target',source,'--rate','16000','--channels','1',
            '--format','s16','--container','wav','--sample-count',str(settings['max_seconds']*16000),
            '--properties','{ node.name=xhr1s-dictation node.dont-fallback=true node.dont-reconnect=true node.dont-move=true media.role=Communication }',
            str(audio)],stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        deadline = time.monotonic()+settings['max_seconds']+2
        while recorder.poll() is None and not cancelled:
            if (folder/'stop.json').exists() or (folder/'cancel.json').exists() or time.monotonic()>=deadline:
                break
            publish(token, 'recording', level=recording_level(audio))
            time.sleep(LEVEL_INTERVAL)
        natural = recorder.poll()
        terminate(recorder)
        if cancelled or (folder/'cancel.json').exists():
            return 0
        if natural not in (None,0):
            raise DictationError('Microphone recording failed. Check the selected source in Dictation settings.')
        valid_audio(audio,settings['max_seconds'])
        publish(token,'transcribing')
        engine = subprocess.Popen([str(ENGINE),str(audio),'--output',str(transcript),'--language',settings['language']],
            stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        deadline = time.monotonic()+180
        while engine.poll() is None and not cancelled and not (folder/'cancel.json').exists():
            if time.monotonic()>=deadline:
                raise DictationError('Local transcription took too long. Try a shorter recording.')
            time.sleep(.15)
        terminate(engine)
        audio.unlink(missing_ok=True)
        if cancelled or (folder/'cancel.json').exists():
            return 0
        if engine.returncode:
            raise DictationError('Local transcription failed. Check dictation engine availability or try again.')
        result = read_json(transcript,{},limit=131072)
        text = result.get('text','')
        if not isinstance(text,str) or not text.strip():
            raise DictationError(no_speech_message(result))
        if len(text)>MAX_TEXT or len(text.encode())>32768:
            raise DictationError('The transcript was too long. Try a shorter recording.')
        if request.get('mode') == 'agent':
            import input_rules
            text = input_rules.correct(text, result.get('language'))
        transcript.unlink(missing_ok=True)
        inserted,notice=automatic_insert(token,text,request,cancel_check=lambda:cancelled)
        if inserted:
            return 0
        if cancelled or (folder/'cancel.json').exists():
            return 0
        target = request.get('target') or {}
        if request.get('mode') == 'agent':
            notice = ('This question continues the conversation selected when recording began.'
                      if request.get('conversation_id') else 'This question starts a new agent conversation.')
        payload = {'request_id':token,'text':text,'language':str(result.get('language',''))[:20],
            'mode':request['mode'],'target_label':target.get('class',''),
            'notice':notice,
            'paste_available':bool(target.get('paste_available',False)),
            'paste_reason':target.get('paste_reason','Copy is available when safe paste cannot be established.')}
        if request.get('direct_send'):
            import delivery
            failure = ''
            with locked():
                current = state()
                if current.get('request_id') != token or (folder/'cancel.json').exists():
                    return 0
                if presentation_active():
                    failure = 'Voice sending paused for presentation mode. Your draft is saved in Dictation controls.'
                    payload['notice'] = failure
                    current.update(phase='ready', error=failure, level=0.0)
                else:
                    current.update(phase='sending', error=None, level=0.0)
                write_json(ROOT/'preview.json', payload)
                write_json(ROOT/'status.json', current)
            if not failure:
                try:
                    delivery.send_agent(text, cloud_confirmed=True,
                        conversation_id=request['conversation_id'], request_id=token,
                        open_workspace=False)
                except Exception as error:
                    failure = (str(error) if isinstance(error, delivery.DeliveryError)
                               else 'GoOSe did not confirm receipt. Check the conversation before retrying.')
                    failure += ' Your draft is saved in Dictation controls for 10 minutes.'
                    with locked():
                        current = state()
                        if current.get('request_id') != token:
                            return 0
                        payload['notice'] = failure
                        write_json(ROOT/'preview.json', payload)
                        current.update(phase='ready', error=failure, level=0.0)
                        write_json(ROOT/'status.json', current)
                else:
                    with locked():
                        current = state()
                        if current.get('request_id') != token:
                            return 0
                        (ROOT/'preview.json').unlink(missing_ok=True)
                        current.update(phase='idle', error=None, level=0.0)
                        write_json(ROOT/'status.json', current)
                    return 0
            notify_error(failure)
        else:
            with locked():
                if state().get('request_id')!=token:
                    return 0
                write_json(ROOT/'preview.json',payload)
            publish(token,'ready')
            if not presentation_active():
                preview()
        transcript.unlink(missing_ok=True)
        deadline = time.monotonic()+600
        while not cancelled and time.monotonic()<deadline and not (folder/'cancel.json').exists():
            current = state()
            if current.get('request_id')!=token or current.get('phase')!='ready':
                break
            time.sleep(.3)
        return 0
    except (DictationError,OSError,subprocess.SubprocessError):
        message = sys.exception()
        fixed = str(message) if isinstance(message,DictationError) else 'Dictation could not finish. Try again from Dictation controls.'
        terminate(recorder)
        terminate(engine)
        publish(token,'error',fixed)
        notify_error(fixed)
        return 1
    finally:
        terminate(recorder)
        terminate(engine)
        audio.unlink(missing_ok=True)
        transcript.unlink(missing_ok=True)


def recording_runs(current):
    """Whether `current` (the status) is a recording a second press would stop: its launcher is still
    submitting the worker, or the worker's unit is active."""
    if current.get('phase') != 'recording':
        return False
    if current.get('launcher_start') and process_start(current.get('launcher_pid')) == current['launcher_start']:
        return True
    return bool(unit_state())


def start(mode, conversation_id=None, direct_agent=False):
    import delivery
    live = read_json(ROOT.parent/'desktop-live-talk/status.json', {})
    if live.get('active'):
        raise DictationError('End live talk with Super+Ctrl+A before starting dictation.')
    if direct_agent and mode != 'agent':
        raise DictationError('Only agent voice input can send directly.')
    if conversation_id is not None and (mode != 'agent' or not isinstance(conversation_id,str) or not TOKEN.fullmatch(conversation_id)):
        raise DictationError('Choose a valid agent conversation before recording a follow-up.')
    if direct_agent and conversation_id is None:
        # A second keypress must still stop its recording, and at once: it asks neither GoOSe's window nor the
        # agent anything, whatever they are doing, and whether or not the recording has a conversation.
        with locked():
            current = state()
            stopping = (current.get('phase') == 'recording' and current.get('mode') == 'agent'
                        and recording_runs(current))
            if stopping:
                saved = read_json(token_path(current['request_id'])/'request.json', {})
                if saved.get('direct_send') and TOKEN.fullmatch(str(saved.get('conversation_id', ''))):
                    conversation_id = saved['conversation_id']
        if conversation_id is None and not stopping:
            # The conversation GoOSe shows (the popout's when one is open); with none selected, the last one a voice
            # question went to if that was under ten minutes ago; else a new one. Kept with the recording's identity.
            conversation_id = delivery.selected_agent_conversation()
            if conversation_id is None:
                conversation_id = delivery.recent_voice_conversation()
    with locked():
        current = state()
        # A second hotkey may arrive while systemd-run is still submitting the
        # first worker. Treat it as Stop, never create a competing recording.
        if (current.get('phase')=='recording' and current.get('launcher_start')
                and process_start(current.get('launcher_pid'))==current['launcher_start']):
            write_json(token_path(current['request_id'])/'stop.json',{})
            return
        if unit_state():
            if current.get('phase')=='recording':
                write_json(token_path(current['request_id'])/'stop.json',{})
                return
            if current.get('phase')=='transcribing':
                raise DictationError('Local transcription is still running. Use Cancel to discard it.')
            if current.get('phase')=='ready':
                saved = read_json(token_path(current['request_id'])/'request.json',{})
                if saved.get('mode') != mode or saved.get('conversation_id') != conversation_id:
                    raise DictationError('Finish or discard the existing voice draft in Dictation controls before starting in another conversation.')
                if direct_agent and saved.get('direct_send'):
                    raise DictationError('Your voice draft needs review after an unconfirmed send. Reopen it from Dictation controls.')
                reopen = True
            else:
                raise DictationError('Dictation is finishing. Try again shortly.')
        else:
            reopen = False
            if not ENGINE.is_file() or not os.access(ENGINE,os.X_OK):
                raise DictationError('The local speech engine is not installed.')
            settings = config()
            microphone(settings)  # Check availability without opening an audio stream.
            token = secrets.token_hex(16)
            folder = token_path(token)
            target = delivery.capture_target() if mode=='dictation' else {}
            write_json(folder/'request.json',{'request_id':token,'mode':mode,'config':settings,'target':target,
                'conversation_id':conversation_id,'direct_send':direct_agent})
            write_json(ROOT/'status.json',{'request_id':token,'phase':'recording','mode':mode,'started_at':time.time(),
                'launcher_pid':os.getpid(),'launcher_start':process_start(os.getpid()),'error':None,'level':0.0})
    if reopen:
        preview(); return
    try:
        result = run(['/usr/bin/systemd-run','--user','--quiet','--collect','--service-type=exec',
            '--unit='+UNIT,'--description='+DESCRIPTION,'--property=PartOf=graphical-session.target',
            '--property=KillMode=mixed','--property=TimeoutStopSec=10s','--property=RuntimeMaxSec=20min',
            '--property=UMask=0077','--property=NoNewPrivileges=yes','--property=Nice=8',
            '--property=MemoryMax=3G','--property=CPUQuota=400%','--property=LimitCORE=0',
            '--property=RestrictAddressFamilies=AF_UNIX','--property=StandardOutput=null','--property=StandardError=null',
            '--property=ExecStopPost='+str(HELPER)+' _cleanup '+token,
            '--',str(HELPER),'_worker',token],timeout=10)
        if result.returncode:
            raise DictationError('The dictation worker could not start.')
    except DictationError:
        if unit_state(token):
            run(['/usr/bin/systemctl','--user','stop',UNIT],timeout=15)
        else:
            cleanup(token)
        raise


def stop(cancel=False, expected=None):
    with locked():
        current = state()
        token = current.get('request_id')
        if expected and expected!=token:
            raise DictationError('The dictation request has expired.')
        if not token:
            return
        if current.get('phase') == 'sending':
            raise DictationError('GoOSe is receiving this voice question. Check its conversation before retrying or discarding the draft.')
        folder = token_path(token)
        write_json(folder/('cancel.json' if cancel else 'stop.json'),{})
        running = unit_state(token)
    if cancel:
        if running:
            result = run(['/usr/bin/systemctl','--user','stop',UNIT],timeout=15)
            if result.returncode:
                raise DictationError('Dictation did not stop; check its user service.')
        else:
            cleanup(token)
        publish(token,'idle')


def deliver(action, data):
    import delivery
    if (not isinstance(data,dict) or set(data)!={'request_id','text'} or not isinstance(data.get('text'),str)
            or len(data['text'])>MAX_TEXT or len(data['text'].encode())>32768):
        raise DictationError('Edited text must be at most 8,000 characters.')
    token = data['request_id']
    with locked():
        current = state()
        if current.get('phase')!='ready' or current.get('request_id')!=token:
            raise DictationError('The dictation request has expired.')
        if action!='discard' and presentation_active():
            raise DictationError('Dictation delivery is hidden during presentation mode.')
        text = data['text']
        request = read_json(token_path(token)/'request.json',{})
        if action=='paste':
            if current.get('mode')!='dictation':
                raise DictationError('Use Send to agent or Copy for voice questions.')
            delivery.paste_text(text,request.get('target') or {})
        elif action=='copy':
            delivery.copy_text(text)
        elif action=='agent':
            if current.get('mode')!='agent':
                raise DictationError('Start Voice to agent to send a reviewed question.')
            if request.get('request_id') != token or request.get('mode') != 'agent':
                raise DictationError('The voice question request has expired.')
            sent = delivery.send_agent(text,cloud_confirmed=True,
                conversation_id=request.get('conversation_id'),request_id=token)
            if not sent.get('viewer_opened'):
                notify_error('Your voice question was queued. Open Super+A and select its conversation to read its answer.')
        elif action!='discard':
            raise DictationError('Unknown dictation action.')
        # Keep only metadata after successful delivery. The worker exits shortly.
        (ROOT/'preview.json').unlink(missing_ok=True)
        current.update(phase='idle',error=None,level=0.0)
        write_json(ROOT/'status.json',current)
    return {'ok':True,'message':'Discarded.' if action=='discard' else 'Done.','close':True}


LANGUAGES = ('auto','en','es')
LIMITS = (30,60,120)
# The dock's words for what dictation is doing (Desktop tools' Dictation tile).
PHASES = {'recording':'Listening','transcribing':'Transcribing','sending':'Sending to GoOSe','ready':'Review voice','error':'Failed, retry'}


def choose(labels,prompt,*,glyph='mic',icons=None,meta=None,current=None,message=None):
    """A short menu on the resident palette: the chosen index, or None (Esc, or no menu). glyph: the
    palette's header glyph; icons: one glyph per label, or none (a menu shows its icons on every row or
    none); meta: the text between a row's title and its muted note ("Language: auto"); current: the
    index of the chooser's current value, which the palette checks and starts on; message: its status."""
    argv = [str(PICKER),'--dmenu','--index','--only-match','--log-level=none','--log-no-syslog',
        '--width=64','--lines=10','--prompt='+prompt,'--goose-icon='+glyph]
    rows = labels
    if icons:
        if len(icons)!=len(labels):
            raise DictationError('Menu icons must match their rows.')
        rows = [label+'\0icon\x1f'+icon for label,icon in zip(labels,icons)]
    else:
        argv.append('--no-icons')
    if meta:
        argv.append('--goose-meta='+meta)
    if current is not None:
        argv.append('--goose-selected=%d'%current)
    if message:
        argv.append('--mesg='+message)
    result = subprocess.run(argv,input='\n'.join(rows)+'\n',text=True,capture_output=True)
    answer = result.stdout.strip()
    return int(answer) if not result.returncode and answer.isdigit() and int(answer)<len(labels) else None


def current_index(values,current):
    """Where a chooser's current value is among its values, or None."""
    return values.index(current) if current in values else None


def settings_menu():
    settings = config()
    while True:
        index = choose(['Language: '+settings['language'],'Microphone: '+settings['microphone'],
                        'Recording limit: '+str(settings['max_seconds'])+' seconds',
                        'Insertion: '+('Automatic when original app stays focused' if settings['auto_insert'] else 'Preview first'),
                        'Done'],'Dictation settings: ',meta=': ',icons=['globe','mic','timer','clipboard-paste','check'])
        if index is None or index==4:
            return
        if index==0:
            picked = choose(['Automatic language','English','Spanish'],'Speech language: ',glyph='globe',
                            current=current_index(LANGUAGES,settings['language']))
            if picked is not None:settings['language']=LANGUAGES[picked]
        elif index==1:
            devices = microphones()
            names = ['default']+[d['name'] for d in devices]
            # A device as Recording settings lists one: its description, and its node (what the settings
            # row shows) as the muted note.
            picked = choose(['Default microphone at recording start']+[d['description']+' · '+d['name'] for d in devices],
                            'Microphone: ',meta=' · ',current=current_index(names,settings['microphone']))
            if picked is not None:settings['microphone']=names[picked]
        elif index==2:
            picked = choose(['30 seconds','60 seconds','120 seconds'],'Recording limit: ',glyph='timer',
                            current=current_index(LIMITS,settings['max_seconds']))
            if picked is not None:settings['max_seconds']=LIMITS[picked]
        else:
            settings['auto_insert']=not settings['auto_insert']
        write_json(CONFIG,settings)


def menu():
    current = state()
    phase = current.get('phase','idle')
    labels = ['Dictate text — start / stop','Voice to agent — start / stop','Stop microphone and transcribe',
              'Reopen transcript preview','Cancel and discard','Dictation settings']
    # The entity glyph is mic, and audio-lines while it transcribes or sends (goose-style DESIGN).
    picked = choose(labels,'Dictation: ',glyph='audio-lines' if phase in ('transcribing','sending') else 'mic',
                    icons=['mic','mic','mic-off','file-text','trash','sliders-horizontal'],meta=' — ',
                    message=PHASES.get(phase,'Idle'))
    if picked==0:start('dictation')
    elif picked==1:start('agent')
    elif picked==2:stop()
    elif picked==3:preview()
    elif picked==4:stop(cancel=True)
    elif picked==5:settings_menu()


def notify_error(message):
    try:
        subprocess.run(['/usr/bin/notify-send','--app-name=Dictation','--','Dictation',message],
            stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=2)
    except (OSError,subprocess.SubprocessError):
        pass


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action',choices=['toggle','agent-toggle','agent-review-toggle','stop','cancel','preview','hide','menu','status','config','deliver','_worker','_cleanup'])
    parser.add_argument('argument',nargs='?')
    parser.add_argument('--request-id')
    parser.add_argument('--conversation',help='continue this saved conversation after reviewing the voice question')
    parser.add_argument('--json',action='store_true')
    args = parser.parse_args()
    if args.conversation is not None and (args.action not in ('agent-toggle', 'agent-review-toggle') or not TOKEN.fullmatch(args.conversation)):
        parser.error('--conversation requires an agent voice action and a saved 32-character hex ID')
    try:
        initialize()
        if args.action=='_worker':return worker(args.argument)
        if args.action=='_cleanup':cleanup(args.argument)
        elif args.action=='toggle':start('dictation')
        elif args.action=='agent-toggle':start('agent',conversation_id=args.conversation,direct_agent=True)
        elif args.action=='agent-review-toggle':start('agent',conversation_id=args.conversation)
        elif args.action=='stop':stop()
        elif args.action=='cancel':stop(cancel=True,expected=args.request_id)
        elif args.action=='hide':hide()
        elif args.action=='preview':preview()
        elif args.action=='menu':menu()
        elif args.action=='status':
            current = state()
            print(json.dumps(current) if args.json else 'Dictation: '+current['phase'])
        elif args.action=='config':
            if args.json:print(json.dumps(config()))
            else:settings_menu()
        elif args.action=='deliver':
            raw = sys.stdin.buffer.read(65537)
            if len(raw)>65536:raise DictationError('Edited text is too long.')
            try:data=json.loads(raw)
            except (ValueError,UnicodeError):raise DictationError('Edited text is invalid.') from None
            print(json.dumps(deliver(args.argument,data)))
        return 0
    except Exception as error:
        # Delivery errors are fixed strings; never print arbitrary audio/model errors.
        import delivery
        message = str(error) if isinstance(error,(DictationError,delivery.DeliveryError)) else 'Dictation is unavailable. Check its local controls and settings.'
        if args.action=='deliver':
            print(json.dumps({'ok':False,'message':message,'close':False}))
        elif args.action not in ('_worker','_cleanup'):
            print(message,file=sys.stderr)
            notify_error(message)
        return 1


if __name__=='__main__':
    raise SystemExit(main())
