"""A click on a Gaggle card's body, end to end, in a private world.

goose-notify (a scratch copy, offscreen) and Gaggle's fake core (gaggled built with GAGGLE_FAKE=1) share a
private D-Bus. The core's demo contact answers a message sent through the API; that arrives as a Gaggle card; the
card's own `activate` signal (what a left click on its body emits) goes through the checks IPC (GOOSE_UISHOT=1);
the core must see ActionInvoked "default" and answer it with a ui.open event for that conversation on its event
stream (/v1/events), the way the app would get it. With no event client attached, the ui.open is held for the next
one (the app being started). The click also focuses the app's window (a stand-in list
of windows over the checks IPC), or watches for it to appear.

    python3 -m unittest tests.test_notify_chain -v

Skipped without the fake core: GAGGLED_FAKE or /home/xhr1s/Projects/gaggle/.claude-work/bin/gaggled-fake (build:
`scripts/gx sh -c 'cd core && go build -o /workspace/.claude-work/bin/gaggled-fake ./cmd/gaggled'` in the Gaggle repo).

Nothing here reaches the live desktop: the bus, the runtime folder and the home are private, every process is
offscreen with a stripped environment, the core runs with a scratch GAGGLE_HOME on a free port (never 47317), it is
told to start no app (GAGGLE_APP_LAUNCH=[]) and reads no real account.
"""
import base64
import json
import os
from pathlib import Path
import socket
import sys
import threading
import time
import unittest
import urllib.request

sys.path.insert(0, str(Path(__file__).resolve().parent))
import notify_support as ns
from notify_gaggle_smoke import Core, Watcher, gaggle_rows
from test_notify import NEEDS

FAKE_CORE = os.environ.get('GAGGLED_FAKE') or '/home/xhr1s/Projects/gaggle/.claude-work/bin/gaggled-fake'
HAVE_CORE = os.access(FAKE_CORE, os.X_OK)


class EventStream:
    """The app's side of the core: a minimal WebSocket client for /v1/events that keeps every event it hears."""

    def __init__(self, api):
        host, port = api['addr'].split(':')
        self.sock = socket.create_connection((host, int(port)), timeout=5)
        key = base64.b64encode(os.urandom(16)).decode()
        self.sock.sendall((f'GET /v1/events?token={api["token"]} HTTP/1.1\r\nHost: {api["addr"]}\r\nUpgrade: websocket\r\n'
                           f'Connection: Upgrade\r\nSec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n').encode())
        head = b''
        while b'\r\n\r\n' not in head:
            chunk = self.sock.recv(1)
            if not chunk:
                raise AssertionError('the event stream closed during the handshake')
            head += chunk
        if b' 101 ' not in head.split(b'\r\n')[0]:
            raise AssertionError('no WebSocket upgrade: ' + head.decode(errors='replace'))
        self.sock.settimeout(0.5)
        self.events = []
        self.lock = threading.Lock()
        self.open = True
        self.thread = threading.Thread(target=self.read, daemon=True)
        self.thread.start()

    def take(self, count):
        data = b''
        while len(data) < count:
            try:
                chunk = self.sock.recv(count - len(data))
            except socket.timeout:
                if not self.open:
                    raise EOFError
                continue
            if not chunk:
                raise EOFError
            data += chunk
        return data

    def read(self):
        message = b''
        try:
            while self.open:
                first, second = self.take(2)
                size = second & 0x7f
                if size == 126:
                    size = int.from_bytes(self.take(2), 'big')
                elif size == 127:
                    size = int.from_bytes(self.take(8), 'big')
                payload = self.take(size)  # server frames are not masked
                opcode = first & 0x0f
                if opcode == 8:
                    break
                if opcode in (1, 0):
                    message += payload
                    if first & 0x80:
                        with self.lock:
                            self.events.append(json.loads(message))
                        message = b''
        except (EOFError, OSError, ValueError):
            pass

    def of(self, kind):
        with self.lock:
            return [e for e in self.events if e.get('type') == kind]

    def close(self):
        self.open = False
        try:
            self.sock.close()
        except OSError:
            pass
        self.thread.join(timeout=3)


@NEEDS
@unittest.skipUnless(HAVE_CORE, 'needs the fake Gaggle core (see the module docstring)')
class CardClickChainTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.rig = ns.Rig()
        cls.inst = cls.rig.start_notify()
        if not cls.inst.ready():
            cls.rig.close()
            raise AssertionError('goose-notify did not start:\n' + cls.inst.log())
        cls.watcher = Watcher(cls.rig.bus)
        ns.wait_for(lambda: cls.watcher.client.owner_pid() == cls.inst.pid, 8)
        cls.inst.ipc('hold', 'true')
        cls.core = Core(cls.rig, FAKE_CORE, GAGGLE_APP_LAUNCH='[]')
        if not cls.core.ready():
            log = (cls.rig.work / 'gaggled.log').read_text()[-2000:]
            cls.rig.close()
            raise AssertionError('the fake core did not start:\n' + log)
        time.sleep(2)  # the demo replay settles (an old line may flash and is closed again)
        cls.streams = []

    @classmethod
    def tearDownClass(cls):
        for stream in cls.streams:
            stream.close()
        cls.core.child.terminate()
        cls.core.child.wait(timeout=10)
        cls.rig.close()

    def stream(self):
        stream = EventStream(self.core.api)
        self.streams.append(stream)
        return stream

    def wait(self, check, seconds):
        end = time.time() + seconds
        while time.time() < end:
            self.watcher.pump(0.2)
            value = check()
            if value:
                return value
        return check()

    def post(self, path, body):
        request = urllib.request.Request('http://%s%s' % (self.core.api['addr'], path), data=json.dumps(body).encode(),
                                         headers={'Authorization': 'Bearer ' + self.core.api['token'], 'Content-Type': 'application/json'})
        with urllib.request.urlopen(request, timeout=5) as answer:
            return json.loads(answer.read())

    def card_for_answer(self, number):
        """Sends a message to a demo contact, waits for its answer's card; returns (person id, notification id)."""
        direct = [i for i in self.core.quick() if i['type'] == 'person']
        self.assertTrue(direct, 'the core has no direct conversation')
        target = next((i for i in direct if i['name'].startswith('Alex')), direct[0])
        key = target['key']
        self.post('/v1/send', {'request_id': f'chain-{number}-{time.time()}', 'person_id': int(key.split(':')[1]), 'text': f'ping {number}'})
        known = {r['id'] for r in gaggle_rows(self.inst)}
        row = self.wait(lambda: next((r for r in gaggle_rows(self.inst)
                                      if r['active'] and r['id'] not in known and r.get('conversation') == 'gaggle:' + key), None), 25)
        self.assertTrue(row, 'no card for the demo answer: ' + json.dumps(gaggle_rows(self.inst)))
        self.assertIn('default', [a['id'] for a in row['actions']])
        self.assertIn(row['id'], self.inst.status()['cards'])
        return int(key.split(':')[1]), row['id']

    def test_a_click_on_the_body_opens_that_conversation_in_the_app(self):
        stream = self.stream()
        person, nid = self.card_for_answer(1)
        before = len(stream.of('ui.open'))
        # The app's window is up (a stand-in: offscreen has no compositor): the click must bring it forward too.
        self.assertEqual(self.inst.ipc('windows', json.dumps({'list': [{'address': '0xabc', 'appId': 'gaggle'}]})), 'ok')
        self.assertEqual(self.inst.ipc('card', nid, 'activate'), 'ok')
        self.assertTrue(self.wait(lambda: self.watcher.client.invoked(nid) == ['default'], 5),
                        'ActionInvoked default never reached the core: %r' % self.watcher.client.invoked(nid))
        opened = self.wait(lambda: stream.of('ui.open')[before:], 8)
        self.assertEqual([e['payload'] for e in opened], [{'person_id': person}])
        self.assertNotIn(nid, self.inst.status()['cards'])
        self.assertEqual(json.loads(self.inst.ipc('focusLog')), [{'address': '0xabc', 'kind': 'focus'}])

    def test_a_click_with_no_app_attached_is_held_for_the_app_that_starts(self):
        for stream in self.streams:
            stream.close()
        self.streams.clear()
        self.wait(lambda: False, 1)
        person, nid = self.card_for_answer(2)
        self.assertEqual(self.inst.ipc('windows', json.dumps({'list': []})), 'ok')
        self.assertEqual(self.inst.ipc('card', nid, 'activate'), 'ok')
        self.assertTrue(self.wait(lambda: self.watcher.client.invoked(nid) == ['default'], 5))
        self.assertTrue(self.inst.status()['focusPending'], 'no window yet: the shell watches for it')
        self.assertEqual(self.inst.ipc('windows', json.dumps({'list': [{'address': '0xdef', 'appId': 'gaggle'}]})), 'ok')
        self.assertTrue(self.wait(lambda: json.loads(self.inst.ipc('focusLog')) == [{'address': '0xdef', 'kind': 'focus'}], 3),
                        'the window that appears is focused')
        late = self.stream()  # the app comes up and attaches
        opened = self.wait(lambda: late.of('ui.open'), 8)
        self.assertEqual([e['payload'] for e in opened], [{'person_id': person}])


if __name__ == '__main__':
    unittest.main()
