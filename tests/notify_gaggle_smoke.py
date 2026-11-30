#!/usr/bin/python3
"""The cross-repo smoke of phase 6: a fake Gaggle core talking to goose-notify (with the real quick
reply) over a private D-Bus, on this host. Not part of the unittest suite: it needs a static fake
gaggled built from the Gaggle repo, so the integrator runs it by hand.

    python3 tests/notify_gaggle_smoke.py GAGGLED [OUTDIR]       # OUTDIR default /tmp/p6-shots/int

What it does, each step printing PASS or FAIL and the run ending with ALL PASSED or FAILED n:
  - a private dbus-daemon, an offscreen goose-notify on it (notify_support's Rig, quick_reply='real'),
    then the fake core (GAGGLE_FAKE=1, GAGGLE_NOTIFY=dbus, a temp GAGGLE_HOME, a free port, no contacts
    API) on the same bus;
  - quick reply opens over IPC by pid, a reply is sent: the overlay stays up (the field empties, no
    "Sent to" toast) until it is closed; closed, the demo contact answers (about 9 s later) and the answer
    arrives as a grouped Gaggle card: image, label, lines, count, actions;
  - a card's Reply opens the overlay on that person; Mark read closes the card and the core marks the
    chat read; a second answer, which arrives while the overlay is open on that conversation, pops no card
    and is counted as seen, and a quick reply send (mark_read) closes its notification in the core.
  - screenshots of the card, the overlay and the overlay after a send into OUTDIR.

Safety: nothing here reaches the live desktop. The bus is private (no service directories), every Qt
process is offscreen with a stripped environment and a private 0700 runtime, the core is the fake one
with a scratch home and never port 47317, and only processes this script started are stopped.
"""
import json
import os
from pathlib import Path
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import urllib.request

sys.path.insert(0, str(Path(__file__).resolve().parent))
import notify_support as ns

failures = 0


def check(name, ok, detail=''):
    global failures
    if ok:
        print('PASS ' + name, flush=True)
    else:
        failures += 1
        print('FAIL ' + name + (': ' + detail if detail else ''), flush=True)
    return ok


def free_port():
    with socket.socket() as s:
        s.bind(('127.0.0.1', 0))
        port = s.getsockname()[1]
    return port if port != 47317 else free_port()


class Core:
    """The fake gaggled, on the rig's private bus."""

    def __init__(self, rig, binary, **extra_env):
        self.home = rig.work / 'gaggle'
        self.home.mkdir()
        self.port = free_port()
        self.log = open(rig.work / 'gaggled.log', 'w')
        env = {'PATH': '/usr/bin:/bin', 'HOME': str(rig.home), 'XDG_RUNTIME_DIR': str(rig.runtime),
               'GAGGLE_FAKE': '1', 'GAGGLE_NOTIFY': 'dbus', 'GAGGLE_HOME': str(self.home),
               'GAGGLE_ADDR': '127.0.0.1:%d' % self.port, 'GAGGLE_CONTACTS_API_FILE': str(rig.work / 'no-contacts.json'),
               'DBUS_SESSION_BUS_ADDRESS': rig.bus}
        env.update(extra_env)
        self.child = rig.spawn([binary], env=env, stdout=self.log, stderr=subprocess.STDOUT)
        self.api = None

    def ready(self, seconds=60):
        def read():
            try:
                return json.loads((self.home / 'api.json').read_text())
            except (OSError, ValueError):
                return None
        self.api = ns.wait_for(read, seconds, 0.2)
        return self.api is not None

    def get(self, path):
        request = urllib.request.Request('http://%s%s' % (self.api['addr'], path),
                                         headers={'Authorization': 'Bearer ' + self.api['token']})
        with urllib.request.urlopen(request, timeout=5) as answer:
            return json.loads(answer.read())

    def quick(self):
        return self.get('/v1/quick?hours=3&limit=8')['items']

    def item(self, key):
        return next((i for i in self.quick() if i['key'] == key), None)


class Watcher:
    """Eavesdrops on the private bus: every Notify call's hints, and the server's signals (ns.Client)."""

    def __init__(self, address):
        self.client = ns.Client(address)
        dbus = self.client.dbus
        self.calls = []
        self.client.bus.add_match_string("type='method_call',interface='org.freedesktop.Notifications',eavesdrop='true'")

        def filt(bus, message):
            if message.get_member() in ('Notify', 'CloseNotification') and message.get_type() == 1:
                self.calls.append((message.get_member(), message.get_args_list()))
            return None
        self.client.bus.add_message_filter(filt)
        self.dbus = dbus

    def pump(self, seconds=0.3):
        self.client.pump(seconds)

    def notifies(self):
        return [args for member, args in self.calls if member == 'Notify' and str(args[0]) == 'Gaggle']

    def closes(self):
        return [int(args[0]) for member, args in self.calls if member == 'CloseNotification']


def gaggle_rows(inst):
    return [r for r in json.loads(inst.ipc('snapshot')) if r['app'] == 'Gaggle']


def wait(watcher, check_fn, seconds):
    end = time.time() + seconds
    while time.time() < end:
        watcher.pump(0.2)
        value = check_fn()
        if value:
            return value
    return check_fn()


def main(binary, out):
    out.mkdir(parents=True, exist_ok=True)
    for old in out.glob('*.png'):
        old.unlink()
    with ns.Rig() as rig:
        inst = rig.start_notify(quick_reply='real', GOOSE_GAGGLE_API_FILE=str(rig.work / 'gaggle/api.json'))
        if not check('goose-notify starts on the private bus', inst.ready(), inst.log()):
            return
        watcher = Watcher(rig.bus)
        check('goose-notify owns the name', wait(watcher, lambda: watcher.client.owner_pid() == inst.pid, 5))
        check('the pid file says it serves quick reply',
              (inst.state_dir / 'notify.pid').read_text().splitlines()[1] == 'notifications quick-reply')
        inst.ipc('hold', 'true')
        core = Core(rig, binary)
        if not check('the fake core publishes api.json', core.ready(), (rig.work / 'gaggled.log').read_text()[-2000:]):
            return
        time.sleep(2)  # the demo replay settles (a 4-minute-old line may flash and is closed again)

        def qr():
            return json.loads(inst.ipc('status', target='qrcheck'))

        # ---- Quick reply opens on the newest, by IPC, by pid
        check('IPC quickReply answers ok', inst.ipc('quickReply', '') == 'ok')
        state = wait(watcher, lambda: (lambda s: s if s['phase'] == 'ready' else None)(qr()), 10) or qr()
        check('quick reply lists the fake core\'s conversations', state['phase'] == 'ready' and state['count'] > 0, json.dumps(state))
        items = core.quick()
        direct = [i for i in items if i['type'] == 'person']
        if not check('the core has a direct conversation to answer', bool(direct)):
            return
        target = next((i for i in direct if i['name'].startswith('Alex')), direct[0])
        key = target['key']
        inst.ipc('quickReply', 'gaggle:' + key)
        check('IPC quickReply(gaggle:key) focuses that conversation', wait(watcher, lambda: qr()['key'] == key, 5), json.dumps(qr()))
        time.sleep(1.0)
        inst.ipc('capture', str(out / 'overlay-open.png'), target='qrcheck')

        def send(text):
            """Types and sends; True once the overlay is still up with the field emptied and no toast (the
            bubble is the confirmation: a send does not close quick reply)."""
            inst.ipc('type', text, target='qrcheck')
            inst.ipc('send', target='qrcheck')
            return wait(watcher, lambda: (lambda s: s['shown'] and not s['closing'] and not s['sending'] and not s['error']
                                          and s['length'] == 0 and not s['toast'])(qr()), 8)

        before = len(watcher.notifies())
        check('a quick reply send keeps the overlay up, the field emptied, no toast', send('Testing quick reply from the smoke'), json.dumps(qr()))
        check('the overlay still has that person focused', qr()['key'] == key, json.dumps(qr()))
        time.sleep(0.3)
        inst.ipc('capture', str(out / 'overlay-sent.png'), target='qrcheck')
        mine = wait(watcher, lambda: any(l['from_me'] and 'smoke' in l['text'] for l in (core.item(key) or {}).get('recent', [])), 6)
        check('the core has the own message', mine)
        # Esc (the overlay's own close) is what ends it; closed, the answer below pops a card.
        inst.ipc('close', target='qrcheck')
        check('closing takes the overlay down', wait(watcher, lambda: not qr()['shown'], 6), json.dumps(qr()))

        # ---- The demo contact answers: a grouped Messenger notification
        def answered():
            rows = [r for r in gaggle_rows(inst) if r['active'] and r.get('conversation') == 'gaggle:' + key]
            return rows[0] if rows else None
        row = wait(watcher, answered, 20)
        if not check('the answer arrives as a Gaggle notification', row, json.dumps(gaggle_rows(inst))):
            print((rig.work / 'gaggled.log').read_text()[-3000:])
            return
        calls = watcher.notifies()[before:]
        args = calls[-1] if calls else None
        if check('the Notify call was heard on the bus', args is not None):
            app, replaces, icon, summary, body, actions, hints, timeout = args
            hints = {str(k): v for k, v in hints.items()}
            check('app Gaggle, icon gaggle, default timeout', (str(app), str(icon), int(timeout)) == ('Gaggle', 'gaggle', -1))
            check('actions are default/Open and read/Mark read', [str(a) for a in actions] == ['default', 'Open', 'read', 'Mark read'],
                  str([str(a) for a in actions]))
            check('hints: category im.received, desktop-entry gaggle, urgency 1',
                  (str(hints.get('category')), str(hints.get('desktop-entry')), int(hints.get('urgency', 0))) == ('im.received', 'gaggle', 1))
            image = str(hints.get('image-path', ''))
            check('hint image-path is an absolute PNG in the core\'s notify cache',
                  image.startswith(str(core.home / 'cache/notify/')) and image.endswith('.png') and Path(image).is_file(), image)
            check('hint x-goose-conversation is gaggle:' + key, str(hints.get('x-goose-conversation')) == 'gaggle:' + key)
            check('hint x-goose-label names the network', str(hints.get('x-goose-label')) in ('WhatsApp', 'Telegram'))
            lines = hints.get('x-goose-lines')
            check('hint x-goose-lines is an as of 1..3 lines', lines is not None and lines.signature == 's' and 1 <= len(lines) <= 3)
            check('hint x-goose-count is an int32', isinstance(hints.get('x-goose-count'), watcher.dbus.Int32), repr(hints.get('x-goose-count')))
            check('summary is the display name', str(summary) == target['name'])
        check('the history row has the image, the conversation and the actions',
              row.get('image', '').endswith('.png') and [a['id'] for a in row['actions']] == ['default', 'read'], json.dumps({k: row[k] for k in ('image', 'actions') if k in row}))
        nid = row['id']
        check('the card is on screen', wait(watcher, lambda: nid in inst.status()['cards'], 4), json.dumps(inst.status()))
        time.sleep(1.0)
        inst.ipc('capture', str(out / 'card.png'))

        # ---- Reply opens the overlay on that person (the card's own signal, as its button sends)
        check('the card\'s Reply opens quick reply', inst.ipc('card', nid, 'reply:' + key) == 'ok')
        check('the overlay is up on that person', wait(watcher, lambda: qr()['shown'] and qr()['key'] == key, 8), json.dumps(qr()))
        time.sleep(1.0)
        inst.ipc('capture', str(out / 'overlay-reply.png'), target='qrcheck')
        inst.ipc('close', target='qrcheck')
        wait(watcher, lambda: not qr()['shown'], 4)
        check('Reply invoked nothing on Gaggle', watcher.client.invoked(nid) == [])

        # ---- Mark read: the card closes and the core marks the chat read
        unread_before = (core.item(key) or {}).get('unread', 0)
        check('the conversation has unread before Mark read', unread_before > 0, str(unread_before))
        check('Mark read answers ok', inst.ipc('invoke', nid, 'read') == 'ok')
        check('the card leaves', wait(watcher, lambda: nid not in inst.status()['cards'], 4))
        check('ActionInvoked read went to Gaggle', wait(watcher, lambda: watcher.client.invoked(nid) == ['read'], 4), str(watcher.client.invoked(nid)))
        check('the core marked the chat read', wait(watcher, lambda: (core.item(key) or {}).get('unread', -1) == 0, 6),
              str((core.item(key) or {}).get('unread')))
        check('the row is no longer active', not next(r for r in gaggle_rows(inst) if r['id'] == nid)['active'])

        # ---- A second answer arrives while the overlay is open on that conversation: no card, seen, not
        # unseen; a quick reply send (mark_read) then closes its notification in the core
        inst.ipc('quickReply', key)
        wait(watcher, lambda: qr()['shown'] and qr()['key'] == key, 6)
        unseen = inst.status()['unseen']
        check('a second send keeps the overlay up', send('A second line from the smoke'), json.dumps(qr()))
        second = wait(watcher, lambda: next((r for r in gaggle_rows(inst) if r['active'] and r['id'] != nid
                                             and r.get('conversation') == 'gaggle:' + key), None), 20)
        if check('a second answer notifies again', second):
            sid = second['id']
            check('the conversation open in quick reply gets no card', sid not in inst.status()['cards'], json.dumps(inst.status()))
            check('and counts as seen, not unseen', inst.status()['unseen'] == unseen, '%s then %s' % (unseen, inst.status()['unseen']))
            check('the overlay is still up on that person', qr()['shown'] and qr()['key'] == key, json.dumps(qr()))
            inst.ipc('card', sid, 'reply:' + key)
            check('Reply on it keeps the overlay on that person', wait(watcher, lambda: qr()['shown'] and qr()['key'] == key, 6))
            check('a quick reply send keeps the overlay up', send('Closing it with a reply'), json.dumps(qr()))
            check('the core closed the notification (CloseNotification)', wait(watcher, lambda: sid in watcher.closes(), 6),
                  str(watcher.closes()))
            check('its row went inactive and no card ever showed',
                  wait(watcher, lambda: not next(r for r in gaggle_rows(inst) if r['id'] == sid)['active'] and sid not in inst.status()['cards'], 4))
            check('and the core shows nothing unread', wait(watcher, lambda: (core.item(key) or {}).get('unread', -1) == 0, 3),
                  str((core.item(key) or {}).get('unread')))
            inst.ipc('close', target='qrcheck')
            check('closing takes the overlay down again', wait(watcher, lambda: not qr()['shown'], 6), json.dumps(qr()))

        # ---- Logs: no notification text, no token
        core.child.terminate()
        core.child.wait(timeout=10)
        log = inst.log()
        leaks = [w for w in ('smoke', 'Got it, thanks', core.api['token']) if w in log]
        check('goose-notify\'s log holds no message text or token', not leaks, str(leaks))
        gaggled_log = (rig.work / 'gaggled.log').read_text()
        check('gaggled\'s log holds no message text', 'smoke' not in gaggled_log and 'Got it, thanks' not in gaggled_log)
        # It held a live notification connection: closing it on stop once panicked (gaggle ac7f325).
        check('gaggled stops cleanly (exit 0, no panic)', core.child.returncode == 0 and 'panic:' not in gaggled_log,
              f'exit {core.child.returncode}; ' + next((l for l in gaggled_log.splitlines() if 'panic:' in l), ''))
        bad = [l for l in log.splitlines() if any(w in l for w in ('TypeError', 'ReferenceError', 'Cannot read property'))]
        check('goose-notify logged no script errors', not bad, '\n'.join(bad[:5]))
        print('shots in ' + str(out))


if __name__ == '__main__':
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    main(sys.argv[1], Path(sys.argv[2]) if len(sys.argv) > 2 else Path('/tmp/p6-shots/int'))
    print('ALL PASSED' if failures == 0 else 'FAILED %d' % failures)
    sys.exit(1 if failures else 0)
