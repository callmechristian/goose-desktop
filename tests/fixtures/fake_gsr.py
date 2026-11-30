#!/usr/bin/python3 -I
"""Stands in for /usr/bin/gpu-screen-recorder in the capture tests: no screen, no GPU, no sound.

It records its argv and what happens to it as JSON lines in $FAKE_GSR_RECORD, binds its -ipc socket at once and
answers requests only once it "records" ($FAKE_GSR_STARTUP seconds after it starts, 0.2 by default), as gsr does:

  set-paused   ok for a regular recording; in replay mode (-r) gsr's own error
  save-replay  replay mode: writes <-o>/Replay_<date>.mp4 and answers with its path
  stop         a recording writes its -o file and answers with the path; a replay answers; then it exits 0

SIGINT and SIGTERM end it like gsr: a recording writes its file first; exit 0.

What each start does comes from $FAKE_GSR_PLAN, a JSON list taken in turn (the last one repeats), counted in
$FAKE_GSR_RECORD.count:
  "ok"          start and record
  "exit:N"      exit with N when it would have started (no answer: gsr's start failed)
  "crash:S:N"   record, then exit with N after S seconds
  "hang"        never answer (a start that never finishes)
  "stubborn"    record, but ignore SIGINT and the socket's stop (only SIGKILL ends it)
  "slowsave:S"  record; a save takes S seconds
"""
import datetime
import fcntl
import json
import os
import signal
import socket
import sys
import threading
import time

args = sys.argv[1:]


def option(name):
    return args[args.index(name) + 1] if name in args and args.index(name) + 1 < len(args) else None


RECORD = os.environ.get('FAKE_GSR_RECORD', '/dev/null')
IPC = option('-ipc')
OUTPUT = option('-o')
REPLAY = option('-r') is not None
STARTUP = float(os.environ.get('FAKE_GSR_STARTUP', '0.2'))


def log(**event):
    event['pid'] = os.getpid()
    event['t'] = time.time()
    fd = os.open(RECORD, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
    try:
        os.write(fd, (json.dumps(event) + '\n').encode())
    finally:
        os.close(fd)


def behaviour():
    plan = json.loads(os.environ.get('FAKE_GSR_PLAN', '["ok"]'))
    counter = RECORD + '.count'
    fd = os.open(counter, os.O_RDWR | os.O_CREAT, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        raw = os.read(fd, 32)
        count = int(raw or b'0')
        os.lseek(fd, 0, os.SEEK_SET)
        os.ftruncate(fd, 0)
        os.write(fd, str(count + 1).encode())
    finally:
        os.close(fd)
    return plan[min(count, len(plan) - 1)]


BEHAVIOUR = behaviour()
stopping = threading.Event()


def on_signal(signum, _frame):
    log(event='signal', signal=signum)
    if BEHAVIOUR == 'stubborn' and signum == signal.SIGINT:
        return
    stopping.set()


signal.signal(signal.SIGINT, on_signal)
signal.signal(signal.SIGTERM, on_signal)
log(event='start', argv=args, behaviour=BEHAVIOUR)


def finish_recording():
    if not REPLAY and OUTPUT:
        with open(OUTPUT, 'wb') as video:
            video.write(b'\x00\x00\x00\x18ftypmp42fake video')


def reply(connection, request_id, ok, data=None):
    message = {'id': request_id, 'result': 'ok' if ok else 'error'}
    if data is not None:
        message['data'] = data
    try:
        connection.sendall((json.dumps(message) + '\n').encode())
    except OSError:
        pass


def handle(connection, request):
    name = request.get('name')
    request_id = request.get('id', 0)
    log(event='request', name=name, data=request.get('data'))
    if name == 'set-paused':
        if REPLAY:
            reply(connection, request_id, False, 'pausing is not supported when recording a replay')
        else:
            reply(connection, request_id, True)
    elif name == 'save-replay':
        if not REPLAY:
            reply(connection, request_id, False, 'option -r is required to save a replay')
            return
        if BEHAVIOUR.startswith('slowsave:'):
            time.sleep(float(BEHAVIOUR.split(':')[1]))
        path = os.path.join(OUTPUT, 'Replay_' + datetime.datetime.now().strftime('%Y-%m-%d_%H-%M-%S') + '.mp4')
        with open(path, 'wb') as video:
            video.write(b'\x00\x00\x00\x18ftypmp42fake replay')
        log(event='saved', path=path)
        reply(connection, request_id, True, path)
    elif name == 'stop':
        if BEHAVIOUR == 'stubborn':
            return                              # never answers
        finish_recording()
        reply(connection, request_id, True, None if REPLAY else OUTPUT)
        stopping.set()
    else:
        reply(connection, request_id, False, "unknown request name '%s'" % name)


def read_request(connection):
    connection.settimeout(2)
    data = b''
    while b'\n' not in data:
        chunk = connection.recv(4096)
        if not chunk:
            return None
        data += chunk
    return json.loads(data.split(b'\n', 1)[0])


server = None
if IPC:
    try:
        os.unlink(IPC)
    except OSError:
        pass
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind(IPC)
    server.listen(8)
    server.settimeout(0.05)

started_at = None
begun = time.monotonic()
waiting = []
try:
    while not stopping.is_set():
        now = time.monotonic()
        if started_at is None and now - begun >= STARTUP:
            if BEHAVIOUR.startswith('exit:'):
                code = int(BEHAVIOUR.split(':')[1])
                log(event='exit', code=code)
                if server is not None:
                    server.close()
                    os.unlink(IPC)
                sys.exit(code)
            if BEHAVIOUR != 'hang':
                started_at = now
                log(event='recording')
                for connection, request in waiting:
                    handle(connection, request)
                    connection.close()
                waiting = []
        if started_at is not None and BEHAVIOUR.startswith('crash:'):
            _, after, code = BEHAVIOUR.split(':')
            if now - started_at >= float(after):
                log(event='exit', code=int(code))
                server.close()
                os.unlink(IPC)
                sys.exit(int(code))
        if server is None:
            time.sleep(0.05)
            continue
        try:
            connection, _ = server.accept()
        except socket.timeout:
            continue
        try:
            request = read_request(connection)
        except (OSError, ValueError):
            connection.close()
            continue
        if request is None:
            connection.close()
        elif started_at is None:
            waiting.append((connection, request))
        else:
            handle(connection, request)
            connection.close()
finally:
    if server is not None:
        server.close()
        try:
            os.unlink(IPC)
        except OSError:
            pass
finish_recording()
log(event='exit', code=0)
sys.exit(0)
