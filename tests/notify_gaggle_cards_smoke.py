#!/usr/bin/python3
"""Cross-repo smoke of Gaggle's own cards on goose-notify: the call card (Gaggle phase 9) and the later
cards (phase 10: reminder, back from snooze), with a fake gaggled on a private D-Bus.

    python3 tests/notify_gaggle_cards_smoke.py GAGGLED [OUTDIR]      # OUTDIR default /tmp/gaggle-cards

A part whose fake routes the core does not have (404) is skipped and says so. Each step prints PASS or
FAIL; the run ends with ALL PASSED or FAILED n. Safety as in notify_gaggle_smoke.py: a private bus, an
offscreen goose-notify with a stripped environment, the fake core with a scratch home and never port
47317, and only processes this script started are stopped.
"""
import json
from pathlib import Path
import sys
import time
import urllib.error
import urllib.request

sys.path.insert(0, str(Path(__file__).resolve().parent))
import notify_support as ns  # noqa: E402
import notify_gaggle_smoke as base  # noqa: E402
from notify_gaggle_smoke import Core, Watcher, check, gaggle_rows, wait  # noqa: E402


def call(core, method, path, body=None):
    request = urllib.request.Request('http://%s%s' % (core.api['addr'], path), method=method,
                                     data=json.dumps(body).encode() if body is not None else None,
                                     headers={'Authorization': 'Bearer ' + core.api['token'], 'Content-Type': 'application/json'})
    with urllib.request.urlopen(request, timeout=10) as answer:
        raw = answer.read()
        return json.loads(raw) if raw else None


def iso(seconds_ahead):
    return time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(time.time() + seconds_ahead))


def hints_of(args):
    return {str(k): v for k, v in args[6].items()}


def new_notify(watcher, start, category, seconds):
    """The first Gaggle Notify call after index start with that category."""
    def find():
        for args in watcher.notifies()[start:]:
            if str(hints_of(args).get('category', '')) == category:
                return args
        return None
    return wait(watcher, find, seconds)


def row_for(inst, summary, category):
    for r in gaggle_rows(inst):
        if r.get('summary') == summary and r.get('active') and (r.get('hints') or {}).get('category', category) == category:
            return r
    return None


def card_checks(watcher, inst, args, name, body_start, actions, category, resident, timeout):
    app, replaces, icon, summary, body, acts, hints, expire = args
    hints = {str(k): v for k, v in hints.items()}
    check(f'{category}: summary is the name', str(summary) == name, str(summary))
    check(f'{category}: body starts {body_start!r}', str(body).startswith(body_start), str(body)[:80])
    check(f'{category}: actions', [str(a) for a in acts] == actions, str([str(a) for a in acts]))
    check(f'{category}: resident={resident}', bool(hints.get('resident', False)) == resident, repr(hints.get('resident')))
    check(f'{category}: expire_timeout {timeout}', int(expire) == timeout, str(int(expire)))
    check(f'{category}: desktop-entry gaggle and a conversation hint',
          str(hints.get('desktop-entry')) == 'gaggle' and str(hints.get('x-goose-conversation', '')).startswith('gaggle:'),
          str({k: str(hints.get(k)) for k in ('desktop-entry', 'x-goose-conversation')}))


def capture(watcher, inst, path, summary=None):
    """A screenshot of the cards once a card (of that summary, if given) is on screen and has settled."""
    def shown():
        on = set(inst.status()['cards'])
        return any(r['id'] in on and (summary is None or str(r.get('summary')) == summary) for r in gaggle_rows(inst))
    wait(watcher, shown, 6)
    time.sleep(1.0)
    inst.ipc('capture', str(path))
    wait(watcher, lambda: path.is_file() and path.stat().st_size > 0, 4)


def calls_part(core, watcher, inst, out, pid, name):
    start = len(watcher.notifies())
    try:
        c = call(core, 'POST', '/v1/fake/call', {'person_id': pid})
    except urllib.error.HTTPError as e:
        if e.code == 404:
            print('SKIP calls: this core has no /v1/fake/call')
            return
        raise
    args = new_notify(watcher, start, 'call.incoming', 8)
    if not check('a ringing call shows a call card', args is not None, json.dumps(gaggle_rows(inst))[:1500]):
        return
    card_checks(watcher, inst, args, name, 'Incoming voice call · ', ['default', 'Open', 'decline', 'Decline'], 'call.incoming', True, 0)
    row = wait(watcher, lambda: next((r for r in gaggle_rows(inst) if r['active'] and str(r.get('summary')) == name
                                      and [a['id'] for a in r['actions']] == ['default', 'decline']), None), 4)
    if not check('the call card is in goose-notify\'s history', row is not None, json.dumps(gaggle_rows(inst))[:1500]):
        return
    nid = row['id']
    check('the call card is on screen', wait(watcher, lambda: nid in inst.status()['cards'], 4), json.dumps(inst.status()))
    capture(watcher, inst, out / 'call-card.png', name)
    time.sleep(9)
    check('a resident, never-expiring call card is still on screen after 10 s', nid in inst.status()['cards'], json.dumps(inst.status()))
    live = call(core, 'GET', '/v1/calls/live')['calls']
    check('the core lists the call as live', any(x['id'] == c['id'] for x in live), json.dumps(live)[:300])

    # Decline from the card: ActionInvoked decline -> the core declines -> the call ends -> the core closes the card.
    check('Decline answers ok', inst.ipc('invoke', nid, 'decline') == 'ok')
    check('ActionInvoked decline went to Gaggle', wait(watcher, lambda: watcher.client.invoked(nid) == ['decline'], 4),
          str(watcher.client.invoked(nid)))
    check('the core closes the call card (CloseNotification)', wait(watcher, lambda: nid in watcher.closes(), 12), str(watcher.closes()[-5:]))
    check('the card leaves the screen', wait(watcher, lambda: nid not in inst.status()['cards'], 4))
    check('no live call is left', wait(watcher, lambda: call(core, 'GET', '/v1/calls/live')['calls'] == [], 6))
    msgs = call(core, 'GET', f'/v1/people/{pid}/messages?limit=20')['messages']
    last_call = next((m for m in reversed(msgs) if m.get('call')), None)
    check('the conversation has a declined call row', last_call is not None and last_call['call'].get('outcome') == 'declined',
          json.dumps(last_call)[:300] if last_call else 'none')

    # A missed call: the card closes, and the missed call notifies like a message.
    start = len(watcher.notifies())
    c2 = call(core, 'POST', '/v1/fake/call', {'person_id': pid, 'video': True})
    args = new_notify(watcher, start, 'call.incoming', 8)
    check('a video call says so', args is not None and str(args[4]).startswith('Incoming video call · '), str(args[4]) if args else 'none')
    before_closes = len(watcher.closes())
    call(core, 'POST', f"/v1/fake/call/{c2['id']}/end", {'reason': 'missed'})
    check('the missed call\'s card is closed', wait(watcher, lambda: len(watcher.closes()) > before_closes, 8))
    msg = new_notify(watcher, start, 'im.received', 10)
    lines = [str(x) for x in (hints_of(msg).get('x-goose-lines') or [])] if msg else []
    check('a missed call notifies as a message, "Missed video call"', any('Missed video call' in l for l in lines), str(lines))
    capture(watcher, inst, out / 'missed-call-card.png', name)


def later_part(core, watcher, inst, out, pid, name, unreachable):
    try:
        call(core, 'GET', '/v1/later')
    except urllib.error.HTTPError as e:
        if e.code == 404:
            print('SKIP later: this core has no /v1/later')
            return
        raise
    msgs = call(core, 'GET', f'/v1/people/{pid}/messages?limit=30')['messages']
    target = next((m for m in reversed(msgs) if not m.get('from_me') and m.get('kind') == 'text'), None)
    if not check('the person has a text message to be reminded of', target is not None):
        return

    # Reminder: fires in 3 s as a resident card; In 1 hour moves it; Done removes it.
    start = len(watcher.notifies())
    rem = call(core, 'POST', '/v1/reminders', {'message_id': target['id'], 'due_at': iso(3)})['reminder']
    args = new_notify(watcher, start, 'gaggle.reminder', 15)
    if check('a due reminder shows a reminder card', args is not None, json.dumps(gaggle_rows(inst))[:1500]):
        card_checks(watcher, inst, args, name, 'Reminder', ['default', 'Open', 'later', 'In 1 hour', 'done', 'Done'], 'gaggle.reminder', True, 0)
        row = wait(watcher, lambda: next((r for r in gaggle_rows(inst) if r['active'] and [a['id'] for a in r['actions']] == ['default', 'later', 'done']), None), 4)
        if check('the reminder card is on screen', row is not None and wait(watcher, lambda: row['id'] in inst.status()['cards'], 4)):
            capture(watcher, inst, out / 'reminder-card.png', name)
            nid = row['id']
            check('In 1 hour answers ok', inst.ipc('invoke', nid, 'later') == 'ok')
            check('the core closes the reminder card', wait(watcher, lambda: nid in watcher.closes(), 8), str(watcher.closes()[-5:]))
            later = call(core, 'GET', '/v1/later')
            r2 = next((r for r in later['reminders'] if r['id'] == rem['id']), None)
            check('the reminder is pending again, about an hour away',
                  r2 is not None and r2['state'] == 'pending' and r2['due_at'] > iso(3500), json.dumps(r2)[:300])
            start = len(watcher.notifies())
            call(core, 'PATCH', f"/v1/reminders/{rem['id']}", {'due_at': iso(2)})
            args = new_notify(watcher, start, 'gaggle.reminder', 15)
            row = args and wait(watcher, lambda: next((r for r in gaggle_rows(inst) if r['active'] and [a['id'] for a in r['actions']] == ['default', 'later', 'done']), None), 4)
            if check('it fires again when moved to now', bool(row)):
                nid = row['id']
                check('Done answers ok', inst.ipc('invoke', nid, 'done') == 'ok')
                check('the core closes it after Done', wait(watcher, lambda: nid in watcher.closes(), 8))
                check('the reminder is gone', wait(watcher, lambda: all(r['id'] != rem['id'] for r in call(core, 'GET', '/v1/later')['reminders']), 6))

    # Send later: a text 3 s ahead goes out through the normal send path.
    sc = call(core, 'POST', '/v1/scheduled', {'request_id': 'cards-smoke-%d' % time.time(), 'person_id': pid, 'text': 'Scheduled from the cards smoke', 'send_at': iso(3)})['scheduled']
    def out_msg(person):
        return next((m for m in call(core, 'GET', f'/v1/people/{person}/messages?limit=10')['messages']
                     if m.get('from_me') and m.get('text') == 'Scheduled from the cards smoke'), None)
    sent = wait(watcher, lambda: (lambda m: m if m and m.get('status') not in ('pending', None) else None)(out_msg(pid)), 20) or out_msg(pid)
    check('a scheduled text goes out on time and is sent', sent is not None and sent.get('status') in ('sent', 'delivered', 'read'),
          json.dumps({k: sent.get(k) for k in ('status',)}) if sent else 'none')
    check('and leaves the Later list', all(s['id'] != sc['id'] for s in call(core, 'GET', '/v1/later')['scheduled']))
    # A scheduled send whose delivery fails says so on a card, as a quick reply does.
    start = len(watcher.notifies())
    call(core, 'POST', '/v1/scheduled', {'request_id': 'cards-smoke-u-%d' % time.time(), 'person_id': unreachable,
                                         'text': 'Scheduled from the cards smoke', 'send_at': iso(3)})
    args = new_notify(watcher, start, 'im.error', 20)
    check('a scheduled send that fails to deliver raises the Couldn\'t send card',
          args is not None and str(args[3]).startswith("Couldn't send to Ulrich"), str(args[3]) if args else 'none')

    # Snooze for 5 s: the person leaves the inbox, then comes back on top with a back card.
    start = len(watcher.notifies())
    call(core, 'POST', '/v1/snooze', {'person_id': pid, 'until': iso(5)})
    inbox = call(core, 'GET', '/v1/inbox?tab=people')
    check('a snoozed person leaves the inbox, and the count says so',
          all((i.get('person') or {}).get('id') != pid for i in inbox['items']) and inbox.get('snoozed') == 1, str(inbox.get('snoozed')))
    args = new_notify(watcher, start, 'gaggle.snooze', 20)
    if check('the snooze ends with a back card', args is not None, json.dumps(gaggle_rows(inst))[:1500]):
        card_checks(watcher, inst, args, name, 'Back from snooze', ['default', 'Open'], 'gaggle.snooze', False, -1)
        capture(watcher, inst, out / 'back-card.png', name)
    inbox = call(core, 'GET', '/v1/inbox?tab=people')
    top = inbox['items'][0] if inbox['items'] else {}
    check('the person is back, on top, with surfaced_at', (top.get('person') or {}).get('id') == pid and top.get('surfaced_at'),
          json.dumps({k: top.get(k) for k in ('surfaced_at',)}))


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
        inst.ipc('hold', 'true')
        core = Core(rig, binary)
        if not check('the fake core publishes api.json', core.ready(), (rig.work / 'gaggled.log').read_text()[-2000:]):
            return
        time.sleep(2)
        people = {i['person']['display_name']: i['person']['id'] for i in call(core, 'GET', '/v1/inbox?tab=people')['items'] if i.get('person')}
        # Ben is reachable; Ulrich is the demo's contact whose sends always fail (fake failSends).
        if not check('the demo has Ben and Ulrich', 'Ben Okafor' in people and 'Ulrich Vance' in people, str(sorted(people))):
            return
        calls_part(core, watcher, inst, out, people['Ben Okafor'], 'Ben Okafor')
        later_part(core, watcher, inst, out, people['Ben Okafor'], 'Ben Okafor', people['Ulrich Vance'])

        core.child.terminate()
        core.child.wait(timeout=10)
        log = inst.log()
        leaks = [w for w in ('Scheduled from the cards smoke', core.api['token']) if w in log]
        check('goose-notify\'s log holds no message text or token', not leaks, str(leaks))
        gaggled_log = (rig.work / 'gaggled.log').read_text()
        check('gaggled\'s log holds no message text', 'Scheduled from the cards smoke' not in gaggled_log)
        check('gaggled stops cleanly (exit 0, no panic)', core.child.returncode == 0 and 'panic:' not in gaggled_log,
              f'exit {core.child.returncode}; ' + next((l for l in gaggled_log.splitlines() if 'panic:' in l), ''))
        bad = [l for l in log.splitlines() if any(w in l for w in ('TypeError', 'ReferenceError', 'Cannot read property'))]
        check('goose-notify logged no script errors', not bad, '\n'.join(bad[:5]))
        print('shots in ' + str(out))


if __name__ == '__main__':
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    main(sys.argv[1], Path(sys.argv[2]) if len(sys.argv) > 2 else Path('/tmp/gaggle-cards'))
    print('ALL PASSED' if base.failures == 0 else 'FAILED %d' % base.failures)
    sys.exit(1 if base.failures else 0)
