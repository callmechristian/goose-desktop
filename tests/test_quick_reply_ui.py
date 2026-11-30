"""Quick reply (goose-notify's QuickReply.qml) under a real Quickshell, offscreen, against a fake Gaggle API.

One scenario (tests/fixtures/quick_reply_flow.qml) on its own private Quickshell: no display, Wayland or
Hyprland, no session bus, a private runtime directory and a scratch HOME (see tests/quick_reply_harness.py).
It drives the overlay with real key events and checks, step by step:
  - the order of the list (newest incoming first), the keyboard in the reply field at once, and the first
    keys typed landing in it, even before the list arrived;
  - Up and Down (no wrap), a draft that stays with its conversation, Tab and Shift+Tab between networks,
    Shift+Enter and the field growing to four lines;
  - Enter: nothing on an empty or blank field, a send that leaves the overlay up (the field empty, the words
    as the last bubble once, the list read again at once and 1.5 s later, no duplicate after the core's copy
    arrives, the focus kept on the conversation when the core moves it to the top), a failed send that keeps
    the words and says why, a retry that repeats its request id;
  - the overlay as a toggleable chat: the poll every 4 s, new lines joining without touching the field,
    Super+. closing and opening it, Esc closing in one tap (with a draft of several lines, with a send out),
    the toast only for a send that ends after it was closed;
  - the dismiss shortcut, Reply from a card (open on a key), a refetch when a notification arrives,
    a conversation that drops out of the list;
  - the layout's measures (600 wide card, 64 avatar, 44 field below the messages, 520x52 small cards at
    72% and 42%), presenting (messages hidden), the empty state, an API error, Gaggle not running and a
    changed token;
and afterwards the requests the fake saw (the send bodies, the bearer token, the photo's query token).

Each log line is PASS or FAIL, and the run ends with ALL PASSED or FAILED n. With P6_SHOTS=<folder> the pictures
of the states are saved there (otherwise in a temporary folder).

    python3 -m unittest tests.test_quick_reply_ui -v
Skipped without Quickshell.
"""
import os
from pathlib import Path
import re
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import quick_reply_harness as harness      # noqa: E402


@unittest.skipUnless(harness.QUICKSHELL, 'needs quickshell')
class QuickReplyUi(unittest.TestCase):
    def test_the_overlay_follows_a_conversation_from_the_first_key_to_the_sent_confirmation(self):
        shots = os.environ.get('P6_SHOTS')
        with tempfile.TemporaryDirectory(prefix='qr-shots-') as scratch:
            folder = Path(shots) if shots else Path(scratch)
            code, logs, fake = harness.Run('quick_reply_flow.qml', shots=folder).go()
            self.assertEqual((code, harness.unexpected(logs)), (0, []), logs[-6000:])
            self.assertIn('ALL PASSED', logs)
            self.check_small_photo_is_round(logs, folder / '02-moved-to-a-group.png')

        # What the fake core saw.
        sends = fake.sends()
        self.assertEqual([(body.get('person_id'), body.get('chat_id'), body['network'], body['text']) for body in sends],
                         [(12, None, 'telegram', 'Are you free?'), (12, None, 'whatsapp', 'On my way'),
                          (None, 5, 'whatsapp', 'Count me in too'), (12, None, 'whatsapp', 'hold on'),
                          (3, None, 'whatsapp', 'see you\nat  6'), (3, None, 'whatsapp', 'ok'),
                          (3, None, 'whatsapp', 'first')])
        for body in sends:
            self.assertIs(body['mark_read'], True)
            self.assertRegex(body['request_id'], r'^qr-[0-9a-z]+-[0-9a-z]+$')
            self.assertEqual(set(body), {'request_id', 'network', 'text', 'mark_read', 'chat_id' if body.get('chat_id') else 'person_id'})
        posts = [r for r in fake.requests('POST', '/v1/send')]
        failed_post, retried_post = posts[0], posts[1]
        self.assertEqual(failed_post['body']['text'], 'Are you free?')
        # (the retry changed its text and changed it back: same words, same request id)
        self.assertEqual(failed_post['body']['request_id'], retried_post['body']['request_id'],
                         'a repeat of the same send keeps its request id')
        self.assertTrue(all(r['auth'] for r in posts[:2]))
        # Lists were asked for with the bearer token and the contract's window.
        quick = fake.requests('GET', '/v1/quick?')
        self.assertTrue(quick)
        self.assertTrue(all(r['path'] == '/v1/quick?hours=3&limit=8&lines=12' for r in quick), [r['path'] for r in quick])
        # The thread's older pages (/v1/quick/lines?key=...) are asked for only when the oldest line comes near and older ones exist
        # (tests/test_quick_reply_history.py scrolls back); no conversation here has more than the list's window, so none is.
        self.assertEqual(fake.requests('GET', '/v1/quick/lines'), [])
        everything = {r['path'].partition('?')[0] for r in fake.requests('GET', '/v1/') if not r['path'].startswith('/v1/media/')}
        self.assertLessEqual(everything, {'/v1/quick', '/v1/quick/lines'})
        self.assertIn('/v1/quick', everything)
        self.assertTrue(any(r['header'] for r in quick if r['auth']))
        # Photos carry the core's per-photo signature in the query (an Image cannot send a header, and Qt
        # logs its URL when a load fails), never the token, and quick reply never opens the event stream.
        photos = fake.requests('GET', '/v1/media/')
        self.assertTrue(photos)
        self.assertTrue(all(re.match(r'^/v1/media/7/thumbnail\?size=96&sig=[0-9a-f]{64}$', r['path']) for r in photos),
                        [r['path'] for r in photos])
        self.assertTrue(all(r['auth'] and not r['header'] for r in photos))
        self.assertEqual(fake.requests(prefix='/v1/events'), [])
        self.assertEqual(fake.requests(prefix='/v1/presence'), [])

    def check_small_photo_is_round(self, logs, picture):
        """A small card is faded as a whole (a layer): the opaque mask that cuts the photo to a circle must not turn
        translucent, or the photo's square corners show. The corner of the face is the card's own colour."""
        try:
            from PIL import Image
        except ImportError:
            self.skipTest('needs PIL for the picture check')
        match = re.search(r'GEOM small-face (\d+) (\d+) (\d+) (\d+)', logs)
        self.assertTrue(match, 'the flow did not report where the small photo is')
        x, y, size, fade = (int(v) for v in match.groups())
        self.assertEqual(fade, 72)
        image = Image.open(picture).convert('RGB')
        corner = image.getpixel((x + 1, y + 1))             # outside the circle, inside the photo's square
        card = image.getpixel((x - 6, y + 1))               # the card's own surface, beside the face
        photo = image.getpixel((x + size // 2, y + size // 2))
        self.assertTrue(max(abs(a - b) for a, b in zip(corner, card)) <= 8,
                        'the photo shows through its corner: corner %s, card %s' % (corner, card))
        self.assertGreater(max(abs(a - b) for a, b in zip(photo, card)), 20, 'the photo is not there at all')

    def test_a_hung_core_and_a_missing_photo_end_in_a_message_not_in_a_stuck_overlay(self):
        shots = os.environ.get('P6_SHOTS')
        run = harness.Run('quick_reply_resilience.qml', shots=Path(shots) if shots else None)
        code, logs, fake = run.go()
        # (the one warning this scenario is about: Qt says so when a photo answers 404)
        problems = [line for line in harness.unexpected(logs) if 'Error transferring http://127.0.0.1:' not in line]
        self.assertEqual((code, problems), (0, []), logs[-6000:])
        self.assertIn('ALL PASSED', logs)
        self.assertIn('server replied: Not Found', logs, 'the 404 scenario did not run, so the token check below proves nothing')
        # A photo that answers 404 makes Qt log the URL it asked for: the full-access token must not be in it,
        # in the console or in Quickshell's own log files.
        self.assertTrue(run.token)
        for where, text in (('console', logs), ('log files', run.log_files)):
            self.assertNotIn(run.token, text, 'the token reached the ' + where)
            self.assertNotIn('token=', text, 'a token parameter reached the ' + where)
        photos = fake.requests('GET', '/v1/media/')
        self.assertTrue(photos)
        self.assertTrue(all('token' not in r['path'] for r in photos))

    def test_the_animations_run_and_everything_fits_a_small_screen(self):
        shots = os.environ.get('P6_SHOTS')
        code, logs, fake = harness.Run('quick_reply_motion.qml', shots=Path(shots) if shots else None, size=(1280, 640),
                                       motion=True).go()
        self.assertEqual((code, harness.unexpected(logs)), (0, []), logs[-6000:])
        self.assertIn('ALL PASSED', logs)


if __name__ == '__main__':
    unittest.main()
