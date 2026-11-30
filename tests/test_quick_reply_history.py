"""Quick reply's thread (QuickReplyThread.qml, QuickReplyLine.qml, design A Ticks + D Window) under a real Quickshell,
offscreen, against the fake Gaggle API: tests/fixtures/quick_reply_history.qml drives the focused card on Ben, who has
sixty lines, with real key events and the wheel.

It checks what the thread shows (the time of every line, the status of mine as ticks, the day pills, a failed line and
its Retry, the legend on one line), how it goes back (PageUp, exactly one page of older lines asked of the core, merged
without a repeat, the loading footer, the start of the conversation, Ctrl+End), that what is on the screen stays put
(a page landing, a line arriving, a status changing; no row made again), Ctrl+R and the Retry pill sending a failed
line as a new send, a core without the route or one that errs or does not answer, an old core (times only), presenting
(nothing shown, nothing asked for) and Up/Down (the other conversation at its newest line, a late page dropped); and,
afterwards, the requests the fake saw. Each log line is PASS or FAIL; the run ends with ALL PASSED or FAILED n. With
P6_SHOTS=<folder> the pictures of the states are saved there.

    python3 -m unittest tests.test_quick_reply_history -v
Skipped without Quickshell.
"""
import os
from pathlib import Path
import re
import sys
import tempfile
import unittest
import urllib.parse

sys.path.insert(0, str(Path(__file__).resolve().parent))
import quick_reply_harness as harness      # noqa: E402


@unittest.skipUnless(harness.QUICKSHELL, 'needs quickshell')
class QuickReplyHistory(unittest.TestCase):
    def test_the_thread_shows_receipts_times_and_days_and_goes_back_through_what_was_said(self):
        shots = os.environ.get('P6_SHOTS')
        with tempfile.TemporaryDirectory(prefix='qr-shots-') as scratch:
            folder = Path(shots) if shots else Path(scratch)
            code, logs, fake = harness.Run('quick_reply_history.qml', shots=folder).go()
            self.assertEqual((code, harness.unexpected(logs)), (0, []), logs[-6000:])
            self.assertIn('ALL PASSED', logs)

        # What the fake core saw: pages of older lines, each asked for by the oldest id the thread held.
        pages = [urllib.parse.urlsplit(r['path']) for r in fake.requests('GET', '/v1/quick/lines')]
        self.assertTrue(pages)
        queries = [urllib.parse.parse_qs(page.query) for page in pages]
        for query in queries:
            self.assertEqual(query['key'], ['person:1'], 'only Ben was paged')
            self.assertEqual(query['limit'], ['30'])
        # (the first page's cursor is the oldest of the twelve lines the list gave: ids 1989..2000)
        self.assertEqual(queries[0]['before'], ['1989'])
        self.assertEqual(queries[1]['before'], ['1959'], 'then the oldest of the page before')
        for query in queries:
            self.assertRegex(query['before'][0], r'^[0-9]+$')
        pages_asked = fake.requests('GET', '/v1/quick/lines')
        self.assertTrue(all(r['header'] for r in pages_asked), 'every page with a bearer header')
        # (the overlay held a stale token for one page: the core refused it, and the page was asked again with the new one)
        refused = [i for i, r in enumerate(pages_asked) if not r['auth']]
        self.assertEqual(len(refused), 1, 'exactly the one page of the stale token was refused')
        self.assertEqual((pages_asked[refused[0] + 1]['auth'], pages_asked[refused[0] + 1]['path']), (True, pages_asked[refused[0]]['path']),
                         'and asked again, under the token api.json held')
        # A message the core lost: the page asked before it answered a JSON 404, and the next page was asked before the oldest
        # line the list gives, not before the same id again (the thread was not left on Try again).
        befores = [int(query['before'][0]) for query in queries]
        lost = [i for i in range(len(befores) - 2) if befores[i + 1] == befores[i] - 30 and befores[i + 2] == befores[i]]
        self.assertTrue(lost, 'the first page, the page before a lost message, and the page asked again from the window: %s' % befores)
        self.assertNotEqual(befores[lost[0] + 2], befores[lost[0] + 1], 'the second try uses a different `before`')
        # Lists are asked for with the contract's window, and only that (the pages are on their own route).
        quick = fake.requests('GET', '/v1/quick?')
        self.assertTrue(all(r['path'] == '/v1/quick?hours=3&limit=8&lines=12' for r in quick), [r['path'] for r in quick])
        # Scrolling reads nothing: the only POSTs are the two retries and the one send from the field.
        sends = fake.sends()
        self.assertEqual(len(sends), 3)
        self.assertEqual((sends[2]['person_id'], sends[2]['text'], sends[2]['mark_read']), (1, 'On my way', True))
        sends = sends[:2]
        for body in sends:
            self.assertEqual((body['person_id'], body['network'], body['mark_read']), (1, 'telegram', True))
            self.assertRegex(body['request_id'], r'^qr-[0-9a-z]+-[0-9a-z]+$')
        self.assertEqual(sends[0]['text'], sends[1]['text'], 'the failed line\'s words, twice')
        self.assertTrue(sends[0]['text'].startswith('Message 1992: '), 'the failed line, not another')
        self.assertNotEqual(sends[0]['request_id'], sends[1]['request_id'], 'each retry is a new request')
        self.assertEqual(set(sends[0]), {'request_id', 'network', 'text', 'mark_read', 'person_id'})
        # The overlay never opens the event stream or the presence call.
        self.assertEqual(fake.requests(prefix='/v1/events'), [])
        self.assertEqual(fake.requests(prefix='/v1/presence'), [])


if __name__ == '__main__':
    unittest.main()
