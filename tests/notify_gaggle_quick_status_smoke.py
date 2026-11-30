#!/usr/bin/python3
"""Cross-repo smoke of phase 22: the quick reply thread (ticks, times, days, scroll-back) against the REAL
fake-mode gaggled, with goose-notify's real QuickReply.qml offscreen on a private D-Bus.

    python3 tests/notify_gaggle_quick_status_smoke.py GAGGLED [OUTDIR]      # OUTDIR default /tmp/p22-shots/status

Each step prints PASS or FAIL; the run ends with ALL PASSED or FAILED n. Steps, all by real keys and the real
overlay's own delegates (the extra `qrcheck` hooks live in the scratch copy only and return ids, statuses and
flags, never a word):
  - Alice (reads in about 3 s): a line typed and sent is followed on the overlay from pending through sent and
    delivered to read, compared with the core's own message at each look; a PNG for each state;
  - Ulrich (every send fails): the line ends Failed with a Retry, Ctrl+R sends it again as a new line that
    fails again;
  - Dmitri (Telegram, never reads): the line stays delivered;
  - Ben (370 messages): PageUp until the overlay fetched /v1/quick/lines twice or more, the rows have unique
    ids and older days have their day pills, Ctrl+End puts the newest line back in view;
  - Mina's voice note, played, reads "Played";
  - no message text in goose-notify's or gaggled's log, none in status().
Dmitri and Mina have no message in the last three hours, so the smoke sends each one line through the core's API
(the way the app would) and snoozes Chiara, so that both are among the eight conversations the overlay lists.

Safety as in notify_gaggle_smoke.py: a private bus, an offscreen goose-notify with a stripped environment, the
fake core with a scratch home and never port 47317, and only processes this script started are stopped.
"""
import json
from pathlib import Path
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
import notify_support as ns  # noqa: E402
from notify_gaggle_smoke import Core, Watcher, check, wait  # noqa: E402
import notify_gaggle_smoke as base  # noqa: E402
from notify_gaggle_cards_smoke import call, iso  # noqa: E402

RANK = {'pending': 0, 'sent': 1, 'delivered': 2, 'read': 3, 'played': 4}
WORDS = ('smoke tick', 'smoke fail', 'smoke quiet', 'seedword')   # nothing of these may reach a log or status()


def main(binary, out):
    out.mkdir(parents=True, exist_ok=True)
    for old in out.glob('*.png'):
        old.unlink()
    with ns.Rig() as rig:
        inst = rig.start_notify(quick_reply='real', GOOSE_GAGGLE_API_FILE=str(rig.work / 'gaggle/api.json'))
        if not check('goose-notify starts on the private bus', inst.ready(), inst.log()):
            return
        watcher = Watcher(rig.bus)
        inst.ipc('hold', 'true')
        core = Core(rig, binary)
        if not check('the fake core publishes api.json', core.ready(), (rig.work / 'gaggled.log').read_text()[-2000:]):
            return
        time.sleep(2)

        def qr():
            return json.loads(inst.ipc('status', target='qrcheck'))

        def view():
            return json.loads(inst.ipc('view', target='qrcheck'))

        def key(name):
            return inst.ipc('key', name, target='qrcheck') == 'ok'

        def shot(name):
            path = out / (name + '.png')
            inst.ipc('capture', str(path), target='qrcheck')
            ns.wait_for(lambda: path.is_file() and path.stat().st_size > 2000, 5, 0.1)
            return path.is_file()

        def person(name):
            people = core.get('/v1/quick?hours=3&limit=20&lines=1')['items']
            return next((i for i in people if i['name'].startswith(name)), None)

        def inbox_person(name):
            for item in core.get('/v1/inbox?tab=people')['items']:
                if item['person']['display_name'].startswith(name):
                    return item
            return None

        def open_on(name, key_):
            """The overlay up on that conversation, its thread built."""
            inst.ipc('quickReply', '')
            wait(watcher, lambda: qr()['phase'] == 'ready', 10)
            inst.ipc('quickReply', 'gaggle:' + key_)
            ok = wait(watcher, lambda: qr()['key'] == key_ and qr()['shown'] and qr()['built'] > 0 and qr()['rows'] > 0, 8)
            time.sleep(0.8)
            return check('quick reply opens on ' + name + ' with its thread built', ok, json.dumps(qr()))

        def send(text):
            inst.ipc('type', text, target='qrcheck')
            inst.ipc('send', target='qrcheck')
            return wait(watcher, lambda: (lambda s: s['shown'] and not s['closing'] and not s['sending'] and not s['error']
                                          and s['length'] == 0)(qr()), 8)

        def close():
            inst.ipc('close', target='qrcheck')
            wait(watcher, lambda: not qr()['shown'], 6)

        def core_status(mid):
            return core.get('/v1/messages/%d' % mid)['status']

        def core_mine(key_, word):
            item = next((i for i in core.get('/v1/quick?hours=3&limit=20&lines=30')['items'] if i['key'] == key_), None)
            return [l for l in (item or {}).get('recent', []) if l['from_me'] and word in l['text']]

        # ---- Dmitri and Mina enter the list through a line sent by the core's API; Chiara steps aside
        dmitri = inbox_person('Дмитрий')
        mina = inbox_person('Mina')
        chiara = inbox_person('Chiara')
        if not check('the demo has Dmitri, Mina and Chiara', bool(dmitri and mina and chiara)):
            return
        call(core, 'POST', '/v1/send', {'request_id': 'seed-dmitri', 'network': 'telegram', 'text': 'seedword one',
                                        'person_id': dmitri['person']['id']})
        call(core, 'POST', '/v1/send', {'request_id': 'seed-mina', 'network': 'whatsapp', 'text': 'seedword two',
                                        'person_id': mina['person']['id']})
        call(core, 'POST', '/v1/snooze', {'person_id': chiara['person']['id'], 'until': iso(3 * 3600)})
        time.sleep(3)
        listed = {i['name']: i['key'] for i in core.quick()}
        keys = {n: next((k for name, k in listed.items() if name.startswith(n)), None)
                for n in ('Alice', 'Ulrich', 'Ben', 'Mina', 'Дмитрий')}
        if not check('the core lists Alice, Ulrich, Ben, Mina and Dmitri in its eight', all(keys.values()), json.dumps(keys)):
            return

        # ---- Alice: one line followed from pending to read
        if not open_on('Alice', keys['Alice']):
            return
        before = {r['id'] for r in view()['rows'] if r['mine']}
        check('the thread opens on its newest line', qr()['atNewest'] and view()['newestShown'], json.dumps(qr()))
        check('every line has a time', all(r['timed'] for r in view()['rows']))
        check('the opened thread shows a day pill', qr()['days'] >= 1 and any(r['pill'] for r in view()['rows']), json.dumps(qr()))
        shot('alice-0-opened')
        check('a send keeps the overlay up and the field empty', send('smoke tick'), json.dumps(qr()))
        seen = []          # the states the overlay showed for the new line, in order
        ahead = []         # looks where the overlay was ahead of the core
        mid = None
        end = time.time() + 16
        while time.time() < end:
            rows = [r for r in view()['rows'] if r['mine'] and r['id'] not in before]
            line = rows[0] if rows else None
            if line:
                if not seen or seen[-1] != line['status']:
                    seen.append(line['status'])
                    shot('alice-%d-%s' % (len(seen), line['status']))
                if line['id'] > 0:
                    mid = line['id']
                    if RANK.get(core_status(mid), 0) < RANK.get(line['status'], 0):
                        ahead.append((line['status'], core_status(mid)))
                if line['status'] == 'read':
                    break
            time.sleep(0.15)
        check('the new line went through pending/sent/delivered to read, in order',
              bool(seen) and seen[-1] == 'read' and [RANK[s] for s in seen] == sorted(RANK[s] for s in seen), str(seen))
        check('and showed at least three of the four states', len(set(seen)) >= 3, str(seen))
        if 'delivered' not in seen:
            print('NOTE the poll missed Delivered this time: states seen ' + str(seen))
        check('the overlay was never ahead of the core', not ahead, str(ahead))
        check('the line has the core\'s id and the core says read', mid is not None and core_status(mid) == 'read', str(mid))
        line = next((r for r in view()['rows'] if r['id'] == mid), None)
        check('Read draws two checks in the accent, the word Read is its name',
              bool(line) and line['glyph'] == 'check-check' and line['word'] == 'Read' and line['timed'], json.dumps(line))
        check('the status counts in status() say one read of mine at least', qr()['ticks']['read'] >= 1, json.dumps(qr()['ticks']))
        check('ids are unique', len({r['id'] for r in view()['rows'] if r['id']}) == len([r for r in view()['rows'] if r['id']]))
        close()

        # ---- Ulrich: every send fails; Ctrl+R sends it again
        if not open_on('Ulrich', keys['Ulrich']):
            return
        old_ids = {r['id'] for r in view()['rows']}
        check('a send keeps the overlay up', send('smoke fail'), json.dumps(qr()))
        failed = wait(watcher, lambda: next((r for r in view()['rows'] if r['mine'] and r['id'] not in old_ids
                                             and r['status'] == 'failed'), None), 10)
        check('Ulrich\'s line ends Failed', bool(failed), json.dumps(view()['rows'][:3]))
        if failed:
            check('Failed shows its word and a Retry, the thread says retryable',
                  failed['word'] == 'Failed' and failed['retry'] and failed['glyph'] == 'alert' and qr()['retryable'],
                  json.dumps([failed, qr()['retryable']]))
        time.sleep(0.5)
        shot('ulrich-1-failed')
        sent_once = len(core_mine(keys['Ulrich'], 'smoke fail'))
        known = {r['id'] for r in view()['rows']}
        check('Ctrl+R reaches the field', key('ctrl+r'))
        again = wait(watcher, lambda: next((r for r in view()['rows'] if r['mine'] and r['id'] not in known), None), 8)
        check('Ctrl+R makes a new line', bool(again), json.dumps(view()['rows'][:3]))
        if again:
            shot('ulrich-2-after-retry')
        final = wait(watcher, lambda: next((r for r in view()['rows'] if r['mine'] and r['id'] not in known
                                            and r['status'] == 'failed'), None), 10)
        check('the new line fails again and has a Retry', bool(final) and final['retry'], json.dumps(view()['rows'][:3]))
        check('the core got a second send of the same words',
              wait(watcher, lambda: len(core_mine(keys['Ulrich'], 'smoke fail')) == sent_once + 1, 6),
              '%s then %s' % (sent_once, len(core_mine(keys['Ulrich'], 'smoke fail'))))
        shot('ulrich-3-failed-again')
        close()

        # ---- Dmitri: delivered and never read
        if not open_on('Dmitri', keys['Дмитрий']):
            return
        known = {r['id'] for r in view()['rows']}
        check('a send keeps the overlay up', send('smoke quiet'), json.dumps(qr()))
        states = []
        end = time.time() + 12
        while time.time() < end:
            rows = [r for r in view()['rows'] if r['mine'] and r['id'] not in known]
            if rows and (not states or states[-1] != rows[0]['status']):
                states.append(rows[0]['status'])
            time.sleep(0.2)
        check('Dmitri\'s line reached Delivered and stayed there', bool(states) and states[-1] == 'delivered'
              and 'read' not in states, str(states))
        check('his seeded line is Delivered too', any(r['mine'] and r['status'] == 'delivered' for r in view()['rows']))
        shot('dmitri-delivered')
        close()

        # ---- Ben: 370 messages, scroll back by key
        if not open_on('Ben', keys['Ben']):
            return
        start = qr()
        check('Ben\'s thread is longer than its window and can page', start['scrollable'] and start['hasMore'], json.dumps(start))
        shot('ben-0-opened')
        presses = 0
        while presses < 40 and qr()['olderFetches'] < 2:
            key('pageup')
            presses += 1
            time.sleep(0.45)
        state = qr()
        check('PageUp fetched /v1/quick/lines at least twice', state['olderFetches'] >= 2, json.dumps(state))
        wait(watcher, lambda: not qr()['loadingOlder'], 6)
        time.sleep(0.5)
        shot('ben-1-scrolled-back')
        rows = view()['rows']
        ids = [r['id'] for r in rows if r['id']]
        check('the thread grew with older lines', len(rows) > start['rows'], '%s then %s' % (start['rows'], len(rows)))
        check('every row has a unique id', len(ids) == len(rows) and len(set(ids)) == len(ids), '%d rows, %d ids, %d unique' % (len(rows), len(ids), len(set(ids))))
        pills = [r for r in rows if r['pill']]
        check('older days show day pills (more than one day, each day start has its pill)',
              len(pills) >= 2 and all(r['pill'] == r['day'] for r in rows if r['built']), '%d pills, %d day starts' % (len(pills), sum(1 for r in rows if r['day'])))
        check('the view is away from the newest with the jump pill up', not qr()['atNewest'] and qr()['jump'], json.dumps(qr()))
        key('ctrl+end')
        check('Ctrl+End puts the newest line back in view',
              wait(watcher, lambda: qr()['atNewest'] and view()['newestShown'] and qr()['newCount'] == 0, 4), json.dumps(qr()))
        time.sleep(0.3)
        shot('ben-2-back-at-newest')
        close()

        # ---- Mina: her voice note was played
        if not open_on('Mina', keys['Mina']):
            return
        rows = view()['rows']
        played = [r for r in rows if r['mine'] and r['kind'] == 'voice' and r['status'] == 'played']
        check('Mina\'s own voice note is played', bool(played), json.dumps(rows[:6]))
        if played:
            check('it says "· Played" with a time, no tick', played[0]['mark'].startswith('· Played') and played[0]['glyph'] == '', json.dumps(played[0]))
        check('the status counts say one played', qr()['ticks']['played'] >= 1, json.dumps(qr()['ticks']))
        shot('mina-played')
        raw = inst.ipc('status', target='qrcheck')
        check('status() holds no message text', not any(w in raw for w in WORDS))
        close()

        # ---- Logs: no text anywhere
        core.child.terminate()
        core.child.wait(timeout=10)
        log = inst.log()
        leaks = [w for w in WORDS + ('Got it, thanks', core.api['token']) if w in log]
        check('goose-notify\'s log holds no message text or token', not leaks, str(leaks))
        gaggled_log = (rig.work / 'gaggled.log').read_text()
        check('gaggled\'s log holds no message text', not [w for w in WORDS + ('Got it, thanks',) if w in gaggled_log])
        check('gaggled stops cleanly (exit 0, no panic)', core.child.returncode == 0 and 'panic:' not in gaggled_log,
              'exit %s' % core.child.returncode)
        bad = [l for l in log.splitlines() if any(w in l for w in ('TypeError', 'ReferenceError', 'Cannot read property', 'is not a function'))]
        check('goose-notify logged no script errors', not bad, '\n'.join(bad[:5]))
        print('shots in ' + str(out))


if __name__ == '__main__':
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    main(sys.argv[1], Path(sys.argv[2]) if len(sys.argv) > 2 else Path('/tmp/p22-shots/status'))
    print('ALL PASSED' if base.failures == 0 else 'FAILED %d' % base.failures)
    sys.exit(1 if base.failures else 0)
