#!/usr/bin/python3 -I
"""A stand-in for /usr/bin/quickshell in the desktop-webcam checks (installed as a file named
`quickshell`, so /proc names it so). Everything it knows lives in $FAKE_QS_STATE:

- `--no-duplicate --path CONFIG` is an instance: it registers itself (its pid, the config path, the
  request it found in GOOSE_CAMERA_BUBBLE) and waits to be killed. $FAKE_QS_BEHAVIOUR is what its
  camera does: active (the default), starting (never opens), error:CODE (fails with CODE), silent
  (never answers IPC), noenv (ignores the environment and waits for configure), exit (quits at once),
  crash (registers with its camera opening, answers, then dies 0.3 s later, as after a crash in the
  camera or GPU stack or a config that failed to load).
  $FAKE_QS_LATE=N: its first N IPC calls get Quickshell's "Target not found." (status 0), as while a
  config is still loading.
- `list --all --json` lists the live registered instances, as Quickshell does (with none, its
  "No running instances." text, status 0); while the file list-fails exists, it fails (status 1).
- `ipc --pid PID call cameraBubble -- status|configure JSON|hide` answers like the bubble's IpcHandler.
Every call is appended to calls.jsonl.
"""
import fcntl
import json
import os
from pathlib import Path
import sys
import time

STATE = Path(os.environ['FAKE_QS_STATE'])


class Locked:
    def __enter__(self):
        self.fd = os.open(STATE / 'lock', os.O_CREAT | os.O_RDWR, 0o600)
        fcntl.flock(self.fd, fcntl.LOCK_EX)
        path = STATE / 'instances.json'
        self.value = json.loads(path.read_text()) if path.exists() else {}
        return self

    def __exit__(self, *exc):
        (STATE / 'instances.json.tmp').write_text(json.dumps(self.value))
        os.replace(STATE / 'instances.json.tmp', STATE / 'instances.json')
        os.close(self.fd)


def alive(pid):
    try:
        state = Path('/proc/%d/stat' % pid).read_text().rsplit(')', 1)[1].split()[0]
    except (OSError, IndexError):
        return False
    return state not in ('Z', 'X')


def log(entry):
    with open(STATE / 'calls.jsonl', 'a') as out:
        out.write(json.dumps(entry) + '\n')


def snapshot(request, phase, error=''):
    request = request or {}
    return {'version': 1, 'phase': phase, 'error': error, 'token': request.get('token', ''),
            'kind': request.get('kind', ''), 'device': request.get('device', ''), 'label': request.get('label', ''),
            'mirror': request.get('mirror', False), 'monitor': request.get('monitor', ''),
            'corner': request.get('corner', ''), 'size': request.get('size', ''), 'area': request.get('area'),
            'screen': request.get('monitor', ''), 'in_area': request.get('area') is not None, 'locked': False,
            'test': False}


def started(behaviour):
    if behaviour.startswith('error:'):
        return 'error', behaviour.split(':', 1)[1]
    return ('starting', '') if behaviour in ('starting', 'crash') else ('active', '')


def main(args):
    log({'argv': args})
    if args[:3] == ['list', '--all', '--json']:
        if (STATE / 'list-fails').exists():
            print('quickshell: could not list the instances', file=sys.stderr)
            return 1
        with Locked() as state:
            listed = [{'config_path': item['config_path'], 'id': 'fake' + pid, 'pid': int(pid),
                       'launch_time': '2026-10-13T12:00:00', 'shell_id': 'f' * 32}
                      for pid, item in state.value.items() if alive(int(pid))]
        print(json.dumps(listed, indent=4) if listed else 'No running instances.')
        return 0
    if args[:1] == ['ipc']:
        pid = args[args.index('--pid') + 1]
        rest = args[args.index('--') + 1:]
        if args[args.index('call') + 1] != 'cameraBubble':
            return 1
        with Locked() as state:
            item = state.value.get(pid)
            if item is None or not alive(int(pid)) or item['behaviour'] == 'silent':
                print('No running instances', file=sys.stderr)
                return 1
            if item.get('late', 0) > 0:
                item['late'] -= 1
                print('Target not found.')
                return 0
            if rest[0] == 'status':
                print(json.dumps(item['state']))
            elif rest[0] == 'configure':
                try:
                    request = json.loads(rest[1])
                except (IndexError, ValueError):
                    print('invalid')
                    return 0
                item.setdefault('configured', []).append(request)
                phase, error = item['state']['phase'], item['state']['error']
                if phase == 'waiting':
                    phase, error = started(item['behaviour'])
                item['state'] = snapshot(request, phase, error)
                print('ok')
            elif rest[0] == 'hide':
                item['state']['phase'] = 'leaving'
                item['hidden'] = True
            else:
                return 1
        return 0
    if '--path' in args:
        behaviour = os.environ.get('FAKE_QS_BEHAVIOUR', 'active')
        if behaviour == 'exit':
            return 1
        raw = os.environ.get('GOOSE_CAMERA_BUBBLE')
        request = json.loads(raw) if raw and behaviour != 'noenv' else None
        phase, error = started(behaviour) if request else ('waiting', '')
        with Locked() as state:
            state.value[str(os.getpid())] = {
                'config_path': args[args.index('--path') + 1], 'behaviour': behaviour, 'env_request': raw,
                'late': int(os.environ.get('FAKE_QS_LATE', '0')),
                'argv': args, 'test_env': {key: value for key, value in os.environ.items() if key.startswith('GOOSE_CAMERA_BUBBLE_')},
                'state': snapshot(request, phase, error)}
        if behaviour == 'crash':
            time.sleep(0.3)
            os._exit(139)
        while True:
            time.sleep(60)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
