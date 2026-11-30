"""The fake Gaggle core's own controls (tests/fixtures/fake_gaggle_api.py), held to the wire the real core is
building: the history and status controls, /v1/quick/lines, and the silent clamps of lines= and limit=.

    python3 -m unittest tests.test_fake_gaggle_api -v
"""
import json
from pathlib import Path
import tempfile
import unittest
import urllib.error
import urllib.request

from tests.quick_reply_harness import load_fake


class FakeCore(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.fake = load_fake().FakeGaggle(Path(self.folder.name))
        self.port = self.fake.start()
        self.token = self.fake.state.token
        self.addCleanup(self.folder.cleanup)
        self.addCleanup(self.fake.stop)

    def get(self, path, auth=True):
        request = urllib.request.Request('http://127.0.0.1:%d%s' % (self.port, path))
        if auth:
            request.add_header('Authorization', 'Bearer ' + self.token)
        try:
            with urllib.request.urlopen(request, timeout=10) as answer:
                body = answer.read()
                return answer.status, (json.loads(body) if body else None)
        except urllib.error.HTTPError as error:
            body = error.read()
            error.close()
            try:
                return error.code, json.loads(body)
            except ValueError:
                return error.code, body

    def test_history_for_an_absent_ben_adds_him_and_keeps_the_others(self):
        status, _ = self.get('/__test/history?key=person:1&count=60', auth=False)
        self.assertEqual(status, 200)
        status, answer = self.get('/v1/quick?lines=3')
        self.assertEqual(status, 200)
        keys = [item['key'] for item in answer['items']]
        self.assertEqual(keys[0], 'person:1')
        self.assertIn('person:12', keys)
        mina = next(item for item in answer['items'] if item['key'] == 'person:12')
        self.assertEqual(len(mina['recent']), 3, 'the others keep their lines')
        status, page = self.get('/v1/quick/lines?key=person:12&limit=2')
        self.assertEqual(status, 200)
        self.assertEqual(len(page['lines']), 2)
        status, page = self.get('/v1/quick/lines?key=person:1&limit=50')
        self.assertEqual((status, len(page['lines']), page['has_more']), (200, 50, True))
        # more history for a conversation already in
        status, _ = self.get('/__test/history?key=person:12&count=40', auth=False)
        self.assertEqual(status, 200)
        status, page = self.get('/v1/quick/lines?key=person:12&limit=50')
        self.assertEqual(status, 200)
        self.assertEqual(len(page['lines']), 40)
        ids = [each['id'] for each in page['lines']]
        self.assertEqual(ids, sorted(ids))

    def test_a_status_moves_on_and_only_my_lines(self):
        status, _ = self.get('/__test/status?key=person:12&id=102&to=delivered', auth=False)
        self.assertEqual(status, 200)
        _, page = self.get('/v1/quick/lines?key=person:12')
        self.assertEqual({each['id']: each.get('status') for each in page['lines']}, {101: None, 102: 'delivered', 103: None})
        status, _ = self.get('/__test/status?key=person:12&id=101&to=read', auth=False)
        self.assertEqual(status, 404, 'an incoming line has no receipt')
        status, _ = self.get('/__test/status?key=person:12&id=102&to=nonsense', auth=False)
        self.assertEqual(status, 400)
        self.get('/__test/status?key=person:12&id=102&to=failed&error=no%20link', auth=False)
        _, page = self.get('/v1/quick/lines?key=person:12')
        mine = next(each for each in page['lines'] if each['id'] == 102)
        self.assertEqual((mine['status'], mine['error']), ('failed', 'no link'))

    def test_lines_answers_as_the_core_does(self):
        _, page = self.get('/v1/quick/lines?key=person:12')
        self.assertEqual([each['id'] for each in page['lines']], [101, 102, 103])
        self.assertFalse(page['has_more'])
        self.assertEqual(self.get('/v1/quick/lines?key=person:12&before=103&limit=1')[1]['lines'][0]['id'], 102)
        self.assertEqual(self.get('/v1/quick/lines?key=nope')[0], 400)
        self.assertEqual(self.get('/v1/quick/lines?key=person:12&before=0')[0], 400)
        self.assertEqual(self.get('/v1/quick/lines?key=person:12&before=9999')[0], 404)
        self.assertEqual(self.get('/v1/quick/lines?key=person:99')[0], 404)
        self.assertEqual(self.get('/v1/quick/lines?key=person:12', auth=False)[0], 401)
        # limit clamps silently: none or nonsense is 20, 0 is 1, 999 is 50
        self.get('/__test/history?key=person:1&count=60', auth=False)
        count = lambda query: len(self.get('/v1/quick/lines?key=person:1' + query)[1]['lines'])
        self.assertEqual(count(''), 20)
        self.assertEqual(count('&limit=x'), 20)
        self.assertEqual(count('&limit=0'), 1)
        self.assertEqual(count('&limit=999'), 50)

    def test_a_lost_message_is_a_json_404_for_a_page_asked_before_it_and_is_in_no_page_after(self):
        self.get('/__test/history?key=person:1&count=60', auth=False)
        _, body = self.get('/v1/quick/lines?key=person:1&limit=5')
        before = body['lines'][0]['id']
        self.get('/__test/lines?mode=ok&gone=%d' % before, auth=False)
        self.get('/__test/lines?mode=ok&delay=0', auth=False)       # (a later mode call keeps the name)
        self.assertEqual(self.get('/v1/quick/lines?key=person:1&before=%d' % (before + 1))[0], 200, 'only that message')
        status, body = self.get('/v1/quick/lines?key=person:1&before=%d' % before)
        self.assertEqual((status, body['error']['code']), (404, 'not_found'), 'a JSON error: not the old core\'s plain 404')
        # it is lost for good: no page holds it, and asking before it again is an unknown message like any other
        _, page = self.get('/v1/quick/lines?key=person:1&limit=50')
        self.assertNotIn(before, [each['id'] for each in page['lines']])
        self.assertEqual(self.get('/v1/quick/lines?key=person:1&before=%d' % before)[0], 404)
        # gone= clears the names that were not used yet
        self.get('/__test/history?key=person:12&count=3', auth=False)
        self.get('/__test/lines?mode=ok&gone=103', auth=False)
        self.get('/__test/lines?mode=ok&gone=', auth=False)
        self.assertEqual(self.get('/v1/quick/lines?key=person:12&before=103')[0], 200)

    def test_the_old_core_mode_answers_a_plain_404(self):
        self.get('/__test/lines?mode=plain404', auth=False)
        status, body = self.get('/v1/quick/lines?key=person:12')
        self.assertEqual(status, 404)
        self.assertIsInstance(body, bytes, 'no JSON error body')

    def test_the_old_core_mode_answers_quick_as_a_core_from_before_the_thread_does(self):
        self.get('/__test/history?key=person:1&count=60', auth=False)
        self.get('/__test/old?on=1', auth=False)
        status, answer = self.get('/v1/quick?hours=3&limit=8&lines=12')
        self.assertEqual(status, 200)
        ben = next(item for item in answer['items'] if item['key'] == 'person:1')
        self.assertNotIn('recent_more', ben)
        self.assertEqual(len(ben['recent']), 3, 'lines= is not known: three lines')
        for each in ben['recent']:
            self.assertLessEqual(set(each), {'from_me', 'sender', 'text', 'at'}, 'no id, status, kind or network')
        self.get('/__test/old?on=0', auth=False)
        status, answer = self.get('/v1/quick?lines=12')
        ben = next(item for item in answer['items'] if item['key'] == 'person:1')
        self.assertEqual((len(ben['recent']), ben['recent_more']), (12, True))
        self.assertIn('id', ben['recent'][0])

    def test_quick_clamps_lines_silently(self):
        self.get('/__test/history?key=person:1&count=60', auth=False)
        size = lambda query: len(next(i for i in self.get('/v1/quick' + query)[1]['items'] if i['key'] == 'person:1')['recent'])
        self.assertEqual(size(''), 3)
        self.assertEqual(size('?lines=x'), 3)
        self.assertEqual(size('?lines=0'), 1)
        self.assertEqual(size('?lines=12'), 12)
        self.assertEqual(size('?lines=500'), 30)

    def test_my_unread_pointer_stops_at_my_own_line(self):
        _, answer = self.get('/v1/quick?lines=3')
        mina = next(item for item in answer['items'] if item['key'] == 'person:12')
        self.assertEqual({each['id']: each.get('unread', False) for each in mina['recent']}, {101: False, 102: False, 103: True})


if __name__ == '__main__':
    unittest.main()
