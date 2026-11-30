#!/usr/bin/python3 -I
"""A stand-in for desktop-phone in the desktop-webcam checks: `camera on --wait N` and `camera off`.
It appends its argv to $FAKE_PHONE_LOG and keeps the phone status file ($FAKE_PHONE_STATUS, 0600) as
the phone lane's contract shapes it. $FAKE_PHONE_BEHAVIOUR: ok (default), fail (exit 1), unreachable
(exit 3); $FAKE_PHONE_FACING: front (default) or back."""
import json
import os
import sys


def write_status(active):
    path = os.environ['FAKE_PHONE_STATUS']
    facing = os.environ.get('FAKE_PHONE_FACING', 'front')
    value = {'version': 1, 'daemon': 'running',
             'device': {'id': 'abc', 'name': 'Galaxy S22', 'type': 'phone', 'paired': True, 'reachable': True,
                        'battery': {'charge': 78, 'charging': True}, 'network': None},
             'devices': [], 'mirror': {'active': False},
             'camera': {'active': active, 'device': '/dev/video10', 'facing': facing},
             'adb': {'connected': True}, 'updated_at': 1760000000}
    temporary = path + '.tmp'
    fd = os.open(temporary, os.O_CREAT | os.O_WRONLY | os.O_TRUNC, 0o600)
    with os.fdopen(fd, 'w') as out:
        json.dump(value, out)
    os.replace(temporary, path)


def main(args):
    with open(os.environ['FAKE_PHONE_LOG'], 'a') as log:
        log.write(json.dumps(args) + '\n')
    behaviour = os.environ.get('FAKE_PHONE_BEHAVIOUR', 'ok')
    if args[:2] == ['camera', 'on']:
        if behaviour == 'fail':
            print('desktop-phone: the camera did not start', file=sys.stderr)
            return 1
        if behaviour == 'unreachable':
            return 3
        write_status(True)
        return 0
    if args[:2] == ['camera', 'off']:
        write_status(False)
        return 0
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
