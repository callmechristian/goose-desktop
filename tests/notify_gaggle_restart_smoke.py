#!/usr/bin/python3
"""Gaggle phase 10 on goose-notify across a gaggled restart: resident reminder cards shown by one gaggled are adopted by the next
(same boot, same notification server) from $GAGGLE_HOME/notify-state.json. A click on an old card still works, and settling a
reminder in the app still closes its old card. No second card for an adopted reminder.

    python3 tests/notify_gaggle_restart_smoke.py GAGGLED

A core without /v1/later (before phase 10) is skipped and says so.

Safety as in notify_gaggle_smoke.py: a private bus, an offscreen goose-notify with a stripped environment, the
fake core with a scratch home and never port 47317, and only processes this script started are stopped.
"""
import json
from pathlib import Path
import subprocess
import sys
import time
import urllib.error
import urllib.request

sys.path.insert(0, str(Path(__file__).resolve().parent))
import notify_support as ns  # noqa: E402
import notify_gaggle_smoke as base  # noqa: E402
from notify_gaggle_smoke import Core, Watcher, check, gaggle_rows, wait  # noqa: E402
from notify_gaggle_cards_smoke import call, iso  # noqa: E402


class Again(Core):
    """A second gaggled on the first one's home (the restart): same bus, a new port, its own log."""

    def __init__(self, rig, binary):
        self.home = rig.work / 'gaggle'
        (self.home / 'api.json').unlink(missing_ok=True)
        self.port = base.free_port()
        self.log = open(rig.work / 'gaggled-2.log', 'w')
        env = {'PATH': '/usr/bin:/bin', 'HOME': str(rig.home), 'XDG_RUNTIME_DIR': str(rig.runtime),
               'GAGGLE_FAKE': '1', 'GAGGLE_NOTIFY': 'dbus', 'GAGGLE_HOME': str(self.home),
               'GAGGLE_ADDR': '127.0.0.1:%d' % self.port, 'GAGGLE_CONTACTS_API_FILE': str(rig.work / 'no-contacts.json'),
               'DBUS_SESSION_BUS_ADDRESS': rig.bus}
        self.child = rig.spawn([binary], env=env, stdout=self.log, stderr=subprocess.STDOUT)
        self.api = None


def reminder_rows(inst):
    return [r for r in gaggle_rows(inst) if r['active'] and [a['id'] for a in r['actions']] == ['default', 'later', 'done']]


def stop(core, name, log_name):
    core.child.terminate()
    core.child.wait(timeout=15)
    log = (core.home.parent / log_name).read_text()
    check(f'{name} stops cleanly (exit 0, no panic)', core.child.returncode == 0 and 'panic:' not in log,
          f'exit {core.child.returncode}; ' + next((l for l in log.splitlines() if 'panic:' in l), ''))


def main(binary):
    with ns.Rig() as rig:
        inst = rig.start_notify(quick_reply='real', GOOSE_GAGGLE_API_FILE=str(rig.work / 'gaggle/api.json'))
        if not check('goose-notify starts on the private bus', inst.ready(), inst.log()):
            return
        watcher = Watcher(rig.bus)
        check('goose-notify owns the name', wait(watcher, lambda: watcher.client.owner_pid() == inst.pid, 5))
        inst.ipc('hold', 'true')
        core = Core(rig, binary)
        if not check('the first fake core publishes api.json', core.ready(), (rig.work / 'gaggled.log').read_text()[-2000:]):
            return
        time.sleep(2)
        try:
            call(core, 'GET', '/v1/later')
        except urllib.error.HTTPError as e:
            if e.code == 404:
                print('SKIP: this core has no /v1/later')
                return
            raise
        people = {i['person']['display_name']: i['person']['id'] for i in call(core, 'GET', '/v1/inbox?tab=people')['items'] if i.get('person')}
        pid = people.get('Ben Okafor')
        msgs = [m for m in call(core, 'GET', f'/v1/people/{pid}/messages?limit=30')['messages'] if not m.get('from_me') and m.get('kind') == 'text']
        if not check('Ben has two text messages to be reminded of', pid and len(msgs) >= 2):
            return

        # Two reminders come due on the first gaggled: two resident cards.
        start = len(watcher.notifies())
        r1 = call(core, 'POST', '/v1/reminders', {'message_id': msgs[-1]['id'], 'due_at': iso(2)})['reminder']
        r2 = call(core, 'POST', '/v1/reminders', {'message_id': msgs[-2]['id'], 'due_at': iso(2)})['reminder']
        rows = wait(watcher, lambda: (lambda rs: rs if len(rs) == 2 else None)(reminder_rows(inst)), 20) or reminder_rows(inst)
        if not check('both reminders show a resident card', len(rows) == 2, json.dumps(gaggle_rows(inst))[:1200]):
            return
        on = set(inst.status()['cards'])
        check('both cards are on screen', all(r['id'] in on for r in rows), str(on))
        by_body = {}
        for args in watcher.notifies()[start:]:
            by_body.setdefault(str(args[4]), args)
        ids = sorted(r['id'] for r in rows)
        want = {'reminder:%d' % r1['id'], 'reminder:%d' % r2['id']}

        def saved_keys():
            try:
                doc = json.loads((core.home / 'notify-state.json').read_text())
            except (OSError, ValueError):
                return set()
            return {e.get('key', '') for e in doc.get('entries', [])}
        keys = wait(watcher, lambda: (lambda k: k if want <= k else None)(saved_keys()), 5) or saved_keys()
        check('notify-state.json records both cards under reminder:<id>', want <= keys, str(sorted(keys)))

        # Restart gaggled: the cards stay on screen (resident) while it is down.
        stop(core, 'the first gaggled', 'gaggled.log')
        time.sleep(1)
        on = set(inst.status()['cards'])
        check('the cards stay up while gaggled is down', all(i in on for i in ids), str(on))
        closes_before = len(watcher.closes())
        start = len(watcher.notifies())
        core = Again(rig, binary)
        if not check('the second fake core publishes api.json', core.ready(), (rig.work / 'gaggled-2.log').read_text()[-2000:]):
            return
        time.sleep(4)
        fresh = [a for a in watcher.notifies()[start:] if str({str(k): v for k, v in a[6].items()}.get('category', '')) == 'gaggle.reminder']
        check('no second card for an adopted reminder (a show replaces the old card in place)',
              all(int(a[1]) in ids for a in fresh), json.dumps([[int(a[1]), str(a[3])] for a in fresh]))
        check('the restart closed neither card', not set(watcher.closes()[closes_before:]) & set(ids), str(watcher.closes()[closes_before:]))
        rows_now = {r['id'] for r in reminder_rows(inst)}
        check('both cards are still there after the restart', set(ids) <= rows_now, str(rows_now))

        # A click on an old card works: Done on the first one settles it, and the new gaggled closes that card.
        row1 = next((r for r in reminder_rows(inst) if r['id'] in ids), None)
        later = call(core, 'GET', '/v1/later')['reminders']
        check('both reminders are still due on the second gaggled', sorted(r['state'] for r in later) == ['due', 'due'], json.dumps(later)[:400])
        nid = row1['id'] if row1 else ids[0]
        check('Done on an old card answers ok', inst.ipc('invoke', nid, 'done') == 'ok')
        check('the second gaggled closes that card', wait(watcher, lambda: nid in watcher.closes(), 8), str(watcher.closes()[-5:]))
        left = call(core, 'GET', '/v1/later')['reminders']
        check('that reminder is gone, the other still due', len(left) == 1 and left[0]['state'] == 'due', json.dumps(left)[:400])

        # Settling the other in the app (as the app's Done does) closes its old card too.
        other = [i for i in ids if i != nid][0]
        if left:
            r = urllib.request.Request('http://%s/v1/reminders/%d' % (core.api['addr'], left[0]['id']), method='DELETE',
                                            headers={'Authorization': 'Bearer ' + core.api['token']})
            with urllib.request.urlopen(r, timeout=10) as answer:
                check('the app\'s Done answers 204', answer.status == 204, str(answer.status))
        check('and the second gaggled closes the other old card', wait(watcher, lambda: other in watcher.closes(), 8), str(watcher.closes()[-5:]))
        check('no reminders left', call(core, 'GET', '/v1/later')['reminders'] == [])
        stop(core, 'the second gaggled', 'gaggled-2.log')
        log = inst.log()
        bad = [l for l in log.splitlines() if any(w in l for w in ('TypeError', 'ReferenceError', 'Cannot read property'))]
        check('goose-notify logged no script errors', not bad, '\n'.join(bad[:5]))
        check('goose-notify\'s log holds no token', core.api['token'] not in log)


if __name__ == '__main__':
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    main(sys.argv[1])
    print('ALL PASSED' if base.failures == 0 else 'FAILED %d' % base.failures)
    sys.exit(1 if base.failures else 0)
