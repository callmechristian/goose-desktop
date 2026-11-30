#!/usr/bin/python3 -I
"""A fake Gaggle API for quick reply's tests: the calls quick reply makes (GET /v1/quick?...&lines=N,
GET /v1/quick/lines for a conversation's older lines, POST /v1/send), the photo thumbnails (GET /v1/media/<id>/thumbnail, a per-media signature in the query,
as the real core hands out: HMAC-SHA256(token, "thumb:<id>"); the token itself is accepted there too, as the
core does, but quick reply must never use it) and a few
control calls (GET or POST /__test/<name>) that the QML fixture makes to change what comes next:
send, store, stored, say, photo, quick, lines (how /v1/quick/lines answers: ok | error | hang | plain404 for an
old core; gone=<id>[,<id>] names messages the core loses when a page is first asked before one: that page answers a
JSON 404 not_found, as it does for a message merged away or deleted, and the message is in no later page; gone= clears
the names), old (on=1: /v1/quick answers as an OLD core does, three lines each with only from_me, sender, text and
at: no id, status, kind, network, recent_more and no lines=), items, token, api, and two for the thread: status (key, id, to[, error]) moves a line of mine on
(pending, sent, delivered, read, played, failed) and history (key, count) seeds or extends a conversation's
history to count lines (person:1 is Ben, who is not in the list until items?set=ben or his first history call).
A conversation keeps its whole history oldest first (State.history); /v1/quick shows the last `lines` of it
(default 3) and says recent_more when there are older ones. It is
never the real core: it listens on 127.0.0.1 on a port the caller chose, keeps its state in memory
and records every request for the test to read.

    FakeGaggle(folder).start() -> the port; .api_file is the api.json a quick reply reads
"""
from datetime import datetime, timedelta, timezone
import hashlib
import hmac
import http.server
import itertools
import json
import re
from pathlib import Path
import struct
import threading
import time
import urllib.parse
import zlib


def png(width, height, pixel):
    """A PNG (8-bit RGB) from pixel(x, y) -> (r, g, b), written by hand so no image library is needed."""
    rows = b''.join(b'\0' + b''.join(bytes(pixel(x, y)) for x in range(width)) for y in range(height))

    def chunk(kind, data):
        body = kind + data
        return struct.pack('>I', len(data)) + body + struct.pack('>I', zlib.crc32(body) & 0xffffffff)
    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', width, height, 8, 2, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(rows)) + chunk(b'IEND', b''))


def portrait(x, y):
    """A warm square 'photo' of a face-like blob on a gradient: it must read as a photo in a circle."""
    dx, dy = x - 48, y - 40
    if dx * dx + dy * dy < 17 * 17:
        return (226, 178, 148)
    if (x - 48) ** 2 + (y - 92) ** 2 < 36 * 36:
        return (92, 112, 150)
    return (40 + y // 3, 74 + x // 4, 110 + y // 4)


def iso(minutes_ago):
    return (datetime.now(timezone.utc) - timedelta(minutes=minutes_ago)).strftime('%Y-%m-%dT%H:%M:%S.000Z')


# Message ids: the sample conversations have fixed ones (so a test can name them), every other line (a send, a
# message that arrives) takes the next of these, which only ever go up.
_NEXT_ID = itertools.count(9001)


def line(minutes_ago, text, from_me=False, sender=None, id=None, kind='text', network='whatsapp', status=None,
         played_at=None, edited=None, unread=None, error=None):
    """A QuickLine as the core sends it. A stored line of mine has status 'sent' unless another is given; optional
    fields (sender, played_at, edited, unread, error) are only present when given."""
    out = {'id': id if id is not None else next(_NEXT_ID), 'from_me': from_me, 'text': text, 'at': iso(minutes_ago),
           'kind': kind, 'network': network}
    if from_me:
        out['status'] = status or 'sent'
        if error:
            out['error'] = error
    if sender:
        out['sender'] = sender
    if played_at:
        out['played_at'] = played_at
    if edited:
        out['edited'] = True
    if unread:
        out['unread'] = True
    return out


# One more or less busy stretch of a conversation: the minutes before each line, by its id, so the same id always
# lands at the same place and older lines can be added before the first.
_GAPS = (2, 3, 1, 90, 2, 4, 600, 3, 2, 240)


def thread_line(id, minutes_ago, group=False):
    """A generated line: who writes, what kind and what became of it depend on the id alone."""
    mine = id % 3 == 0
    text = 'Message %d: %s' % (id, ('sounds good', 'see you at the gym later, bring the rope', 'ok', 'did you get my photo?',
                                   'ha, no way', 'running ten minutes late')[id % 6])
    kind, network = 'text', 'whatsapp'
    status = played_at = error = None
    if id % 9 in (4, 6):
        kind, text = 'voice', 'Voice note 0:%02d' % (5 + id % 40)
    elif id % 13 == 5:
        kind, text = 'image', 'Photo'
    if mine:
        status = ('read', 'read', 'delivered', 'sent', 'failed', 'read')[id // 3 % 6]
        if kind == 'voice':
            status, played_at = 'played', iso(max(0, minutes_ago - 1))
        if status == 'failed':
            error = 'telegram is not linked.'
            network = 'telegram'
    return line(minutes_ago, text, from_me=mine, sender=None if mine or not group else ('Jonas', 'Priya')[id % 2], id=id,
                kind=kind, network=network, status=status, played_at=played_at, error=error, edited=(id % 17 == 0 and mine) or None)


def thread(count, newest_id, newest_minutes_ago, group=False):
    """`count` generated lines oldest first, the newest with id `newest_id` `newest_minutes_ago` minutes ago."""
    out = []
    minutes = newest_minutes_ago
    for id in range(newest_id, newest_id - count, -1):
        if id < 1:
            break
        out.append(thread_line(id, minutes, group))
        minutes += _GAPS[id % len(_GAPS)]
    out.reverse()
    return out


def ben_item():
    """Ben Okafor: a person with a long history (60 lines over a few days) to page back through."""
    recent = thread(60, 2000, 30)
    return {'key': 'person:1', 'type': 'person', 'person_id': 1, 'name': 'Ben Okafor', 'networks': ['whatsapp', 'telegram'],
            'reply_network': 'whatsapp', 'unread': 2, 'last_at': iso(30), 'last_incoming_at': iso(30), 'recent': recent}


def sample_items(ben=False):
    """The conversations, each with its whole history as `recent` (oldest first); State splits that off. Ben is
    only in when asked for: the list tests count five."""
    items = [
        {'key': 'person:12', 'type': 'person', 'person_id': 12, 'name': 'Mina Park', 'avatar_thumb': '/v1/media/7/thumbnail?size=96',
         'networks': ['whatsapp', 'telegram'], 'reply_network': 'whatsapp', 'unread': 2, 'last_at': iso(2),
         'last_incoming_at': iso(2),
         'recent': [line(9, 'Did you see the new route at the gym?', id=101),
                    line(6, 'Not yet! Is it any good?', from_me=True, id=102, status='read'),
                    line(2, 'Are we still on for Saturday? I can bring the rope and the good chalk.', id=103)]},
        {'key': 'chat:5', 'type': 'group', 'chat_id': 5, 'name': 'Climbing crew', 'networks': ['whatsapp'],
         'reply_network': 'whatsapp', 'unread': 3, 'last_at': iso(11), 'last_incoming_at': iso(11),
         'recent': [line(30, 'Gym is open until 22:00 tonight', sender='Jonas', id=201),
                    line(14, 'Photo', sender='Priya', id=202, kind='image'),
                    line(11, 'Count me in for Saturday!', sender='Jonas', id=203)]},
        {'key': 'person:3', 'type': 'person', 'person_id': 3, 'name': 'Alex Rivera', 'networks': ['whatsapp'],
         'reply_network': 'whatsapp', 'unread': 1, 'last_at': iso(34), 'last_incoming_at': iso(34),
         'recent': [line(60, 'On my way', from_me=True, id=301, status='delivered'),
                    line(40, 'Voice note 0:12', id=302, kind='voice'), line(34, 'See you!! \U0001F64C', id=303)]},
        {'key': 'person:21', 'type': 'person', 'person_id': 21, 'name': 'Sam Okafor', 'networks': ['telegram'],
         'reply_network': 'telegram', 'unread': 0, 'last_at': iso(75), 'last_incoming_at': iso(120),
         'recent': [line(120, 'Invoice attached, thanks again', id=401, network='telegram'),
                    line(75, 'You are welcome', from_me=True, id=402, network='telegram')]},
        {'key': 'person:8', 'type': 'person', 'person_id': 8, 'name': 'Dana', 'networks': ['whatsapp'],
         'reply_network': 'whatsapp', 'unread': 1, 'last_at': iso(160), 'last_incoming_at': iso(160),
         'recent': [line(160, 'Line one of a message that goes on\nand a second line\nand a third\nand a fourth line that is cut\nand a fifth', id=501)]},
    ]
    if ben:
        items.insert(0, ben_item())
    for item in items:
        # The newest incoming lines are the unread ones.
        left = item['unread']
        for each in reversed(item['recent']):
            if each['from_me']:
                break                # a send of mine moves the core's read pointer: nothing before it is unread
            if left:
                each['unread'] = True
                left -= 1
    return items


class State:
    def __init__(self):
        self.lock = threading.Lock()
        self.items = []
        self.history = {}              # key -> every line of the conversation, oldest first (items hold none)
        self.adopt(sample_items())
        self.token = 'tok-' + format(int(time.time()) & 0xffffff, 'x')
        self.send_mode = 'ok'          # ok | fail (409) | bad (500 without a body) | hang (accepts, never answers) | unauth (401)
        self.by_request = {}           # request_id -> the message a send made (a repeat gets it back, as the core does)
        self.quick_delay = 0.0
        self.send_delay = 0.0          # seconds an answered send takes
        self.send_backdate = 0.0       # seconds the core stamps a new message earlier than now (it stored it a while ago)
        self.store = False             # a send is stored as my own last line and its conversation goes to the top
        self.quick_mode = 'ok'         # ok | error (500) | hang
        self.photo_mode = 'ok'         # ok | 404 (a photo not downloaded yet) | 500
        self.release = threading.Event()   # set at stop: lets a hung request go
        self.requests = []             # every request: {method, path, auth, body}
        self.sent = []                 # the bodies of POST /v1/send that were answered 200/201
        self.lines_mode = 'ok'         # how /v1/quick/lines answers: ok | error (500) | hang | plain404 (an old core)
        self.old_core = False          # /v1/quick as a core from before the thread answers it (see the control "old")
        self.lines_delay = 0.0
        self.gone_ids = set()          # messages the core has lost: a page before one is a JSON 404 not_found

    def adopt(self, items):
        """Make `items` the list: each one's `recent` (its whole history) moves to State.history, and the history of a
        conversation that left the list goes (the caller holds the lock, or is the constructor)."""
        self.items = items
        self.history = {}
        for item in items:
            self.history[item['key']] = item.pop('recent', None) or []

    def view(self, count):
        """The list as /v1/quick gives it: each conversation's last `count` lines, and whether older ones exist."""
        out = []
        for item in self.items:
            lines = self.history.get(item['key'], [])
            shown = dict(item, recent=[dict(each) for each in lines[-count:]])
            if len(lines) > count:
                shown['recent_more'] = True
            out.append(shown)
        return out


def clamp(raw, default, low, high):
    """queryInt then min(max()) as the core reads a count: a missing or non-numeric value is the default, the rest is
    clamped silently."""
    try:
        value = int(raw)
    except (TypeError, ValueError):
        value = default
    return min(max(value, low), high)


def thumb_sig(token, media_id):
    """The signature the real core puts in a thumbnail link."""
    return hmac.new(token.encode(), ('thumb:%s' % media_id).encode(), hashlib.sha256).hexdigest()


class Handler(http.server.BaseHTTPRequestHandler):
    server_version = 'FakeGaggle/1'

    def log_message(self, *args):       # nothing goes to the console
        pass

    @property
    def state(self):
        return self.server.state

    def reply(self, status, payload=None, content_type='application/json', raw=None):
        body = raw if raw is not None else (json.dumps(payload).encode() if payload is not None else b'')
        self.send_response(status)
        self.send_header('Content-Type', content_type)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def authorised(self, query):
        header = self.headers.get('Authorization', '')
        token = header[7:] if header.startswith('Bearer ') else None
        args = dict(pair.split('=', 1) for pair in query.split('&') if '=' in pair)
        media = re.match(r'^/v1/media/([0-9]+)/thumbnail$', self.path.split('?')[0])
        if token is None and media and hmac.compare_digest(args.get('sig', ''), thumb_sig(self.state.token, media.group(1))):
            return True, None
        if token is None and self.path.split('?')[0].startswith('/v1/media/'):
            token = args.get('token')
        return token == self.state.token, token

    def signed(self, items):
        """The items as the core sends them: a photo link carries its signature, never the token."""
        out = []
        for item in items:
            item = dict(item)
            thumb = item.get('avatar_thumb')
            media = re.match(r'^/v1/media/([0-9]+)/thumbnail', thumb or '')
            if media:
                item['avatar_thumb'] = thumb + ('&' if '?' in thumb else '?') + 'sig=' + thumb_sig(self.state.token, media.group(1))
            out.append(item)
        return out

    @staticmethod
    def args(query):
        return {key: urllib.parse.unquote(value) for key, value in
                (pair.split('=', 1) for pair in query.split('&') if '=' in pair)}

    def lines(self, query):
        """GET /v1/quick/lines?key=&before=&limit=: a page of a conversation's history, as the core answers."""
        state = self.state
        if state.lines_delay:
            time.sleep(state.lines_delay)
        if state.lines_mode == 'hang':
            state.release.wait(60)
            return
        if state.lines_mode == 'error':
            return self.reply(500, {'error': {'code': 'internal', 'message': 'internal error'}})
        if state.lines_mode == 'plain404':       # a core without the route: the server's own plain 404
            return self.reply(404, content_type='text/plain; charset=utf-8', raw=b'404 page not found\n')

        def bad(message):
            return self.reply(400, {'error': {'code': 'bad_request', 'message': message}})
        args = self.args(query)
        key = args.get('key', '')
        if not re.match(r'^(person|chat):[0-9]+$', key):
            return bad('key must be person:<id> or chat:<id>')
        before = None
        if 'before' in args:
            if not re.match(r'^[0-9]+$', args['before']) or int(args['before']) < 1:
                return bad('before must be a positive message id')
            before = int(args['before'])
        limit = clamp(args.get('limit'), 20, 1, 50)
        with state.lock:
            if before is not None and before in state.gone_ids:
                # The message is lost (merged away, deleted): this page is for nobody, and from now on no page holds it.
                state.gone_ids.discard(before)
                for held in state.history.values():
                    held[:] = [each for each in held if each['id'] != before]
                return self.reply(404, {'error': {'code': 'not_found', 'message': 'unknown message'}})
            lines = state.history.get(key)
            if lines is None:
                return self.reply(404, {'error': {'code': 'not_found', 'message': 'unknown conversation'}})
            end = len(lines)
            if before is not None:
                at = next((i for i, each in enumerate(lines) if each['id'] == before), None)
                if at is None:
                    return self.reply(404, {'error': {'code': 'not_found', 'message': 'unknown message'}})
                end = at
            first = max(0, end - limit)
            page = [dict(each) for each in lines[first:end]]
        return self.reply(200, {'key': key, 'lines': page, 'has_more': first > 0})

    def body_json(self):
        length = int(self.headers.get('Content-Length') or 0)
        data = self.rfile.read(length) if length else b''
        try:
            return json.loads(data) if data else None
        except ValueError:
            return None

    def do_GET(self):
        path, _, query = self.path.partition('?')
        state = self.state
        if path.startswith('/__test/'):
            return self.control(path[len('/__test/'):], query, None)
        ok, token = self.authorised(query)
        with state.lock:
            state.requests.append({'method': 'GET', 'path': self.path, 'auth': ok, 'body': None, 'header': self.headers.get('Authorization') is not None})
        if not ok:
            return self.reply(401, {'error': {'code': 'unauthorized', 'message': 'missing or wrong bearer token'}})
        if path == '/v1/quick':
            if state.quick_delay:
                time.sleep(state.quick_delay)
            if state.quick_mode == 'hang':
                state.release.wait(60)
                return
            if state.quick_mode == 'error':
                return self.reply(500, {'error': {'code': 'internal', 'message': 'internal error'}})
            args = self.args(query)
            count = clamp(args.get('lines'), 3, 1, 30)      # the core clamps silently; a non-number reads as the default
            with state.lock:
                if state.old_core:
                    items = state.view(3)
                    for item in items:
                        item.pop('recent_more', None)
                        item['recent'] = [{key: each[key] for key in ('from_me', 'sender', 'text', 'at') if key in each}
                                          for each in item['recent']]
                else:
                    items = state.view(count)
            return self.reply(200, {'items': self.signed(items)})
        if path == '/v1/quick/lines':
            return self.lines(query)
        if path.startswith('/v1/media/') and path.endswith('/thumbnail'):
            if state.photo_mode == '404':
                return self.reply(404, {'error': {'code': 'not_found', 'message': 'media has no thumbnail'}})
            if state.photo_mode == '500':
                return self.reply(500, {'error': {'code': 'internal', 'message': 'internal error'}})
            return self.reply(200, content_type='image/png', raw=png(96, 96, portrait))
        return self.reply(404, {'error': {'code': 'not_found', 'message': 'not found'}})

    def do_POST(self):
        path, _, query = self.path.partition('?')
        state = self.state
        body = self.body_json()
        if path.startswith('/__test/'):
            return self.control(path[len('/__test/'):], query, body)
        ok, token = self.authorised(query)
        with state.lock:
            state.requests.append({'method': 'POST', 'path': self.path, 'auth': ok, 'body': body})
        if not ok:
            return self.reply(401, {'error': {'code': 'unauthorized', 'message': 'missing or wrong bearer token'}})
        if path == '/v1/send':
            if state.send_mode == 'hang':
                state.release.wait(60)
                return
            if state.send_mode == 'fail':
                return self.reply(409, {'error': {'code': 'not_connected', 'message': 'telegram is not linked.'}})
            if state.send_mode == 'bad':
                return self.reply(500)
            if state.send_mode == 'unauth':
                return self.reply(401, {'error': {'code': 'unauthorized', 'message': 'missing or wrong bearer token'}})
            request_id = (body or {}).get('request_id')
            with state.lock:
                first = state.by_request.get(request_id)  # engine.Send: a repeat returns the first message, with its time
            if first is not None:
                if state.send_delay:
                    time.sleep(state.send_delay)
                return self.reply(200, first)
            with state.lock:
                message = {'id': next(_NEXT_ID), 'status': 'pending', 'text': (body or {}).get('text', ''),
                           'sent_at': iso(state.send_backdate / 60)}
                state.by_request[request_id] = message
                state.sent.append(body)
                if state.store:
                    self.store_line(body, message['sent_at'], message['id'], 'pending')
            if state.send_delay:
                time.sleep(state.send_delay)
            return self.reply(201, message)
        return self.reply(404, {'error': {'code': 'not_found', 'message': 'not found'}})

    def store_line(self, body, at=None, id=None, status=None):
        """The core keeps a sent message as my last line of its conversation and puts that conversation on top
        (the caller holds the lock). The line's words are one line, as store.PreviewWords makes them: every run of
        blanks and line breaks is one space."""
        body = body or {}
        state = self.state
        for item in state.items:
            if (body.get('person_id') and item.get('person_id') == body['person_id']) or \
                    (body.get('chat_id') and item.get('chat_id') == body['chat_id']):
                stored = line(0, ' '.join(body.get('text', '').split()), from_me=True, id=id, status=status,
                              network=body.get('network') or item.get('reply_network') or 'whatsapp')
                if at:
                    stored['at'] = at
                state.history[item['key']] = state.history.get(item['key'], []) + [stored]
                item['last_at'] = iso(0)
                item['unread'] = 0
                state.items = [item] + [other for other in state.items if other is not item]
                return

    def wake(self):
        """A hung core wakes up: the requests it was holding are let go (their connections close), and the next
        hang gets a fresh latch."""
        old, self.state.release = self.state.release, threading.Event()
        old.set()

    def control(self, name, query, body):
        """What the fixture asks of the fake between steps."""
        state = self.state
        args = dict(pair.split('=', 1) for pair in query.split('&') if '=' in pair)
        if name == 'send':
            self.wake()
            state.send_mode = args.get('mode', 'ok')
            state.send_delay = float(args.get('delay', '0'))
            state.send_backdate = float(args.get('backdate', '0'))
        elif name == 'store':
            state.store = args.get('on') == '1'
        elif name == 'stored':
            # The core stores a send it had not stored yet: my own line, and the conversation goes to the top.
            key = urllib.parse.unquote(args.get('key', ''))
            with state.lock:
                for item in state.items:
                    if item['key'] == key:
                        text = urllib.parse.unquote(args.get('text', ''))
                        # It is the message a send of these words made: the same id, and the answer's time.
                        stored = {each['id'] for lines in state.history.values() for each in lines}
                        made = next((m for m in reversed(list(state.by_request.values()))
                                     if m['id'] not in stored and ' '.join(m['text'].split()) == ' '.join(text.split())), None)
                        self.store_line({'person_id': item.get('person_id'), 'chat_id': item.get('chat_id'), 'text': text},
                                        made and made['sent_at'], made and made['id'], made and 'pending')
                        break
        elif name == 'say':
            # A message arrives in a conversation: its last line, and it goes to the top.
            key = urllib.parse.unquote(args.get('key', ''))
            text = urllib.parse.unquote(args.get('text', 'Hello'))
            with state.lock:
                for item in state.items:
                    if item['key'] == key:
                        state.history[key] = state.history.get(key, []) + [
                            line(0, text, sender=urllib.parse.unquote(args.get('sender', '')) or None,
                                 network=item.get('reply_network') or 'whatsapp', unread=True)]
                        item['last_at'] = item['last_incoming_at'] = iso(0)
                        state.items = [item] + [other for other in state.items if other is not item]
                        break
        elif name == 'photo':
            state.photo_mode = args.get('mode', 'ok')
        elif name == 'quick':
            self.wake()
            state.quick_mode = args.get('mode', 'ok')
            state.quick_delay = float(args.get('delay', '0'))
        elif name == 'items':
            which = args.get('set', 'all')
            everything = sample_items()
            with state.lock:
                if which == 'none':
                    state.adopt([])
                elif which == 'one':
                    state.adopt(everything[:1])
                elif which == 'two':
                    state.adopt(everything[:2])
                elif which == 'new':      # a message from someone new arrives on top
                    fresh = {'key': 'person:99', 'type': 'person', 'person_id': 99, 'name': 'Noor Haddad', 'networks': ['telegram'],
                             'reply_network': 'telegram', 'unread': 1, 'last_at': iso(0), 'last_incoming_at': iso(0),
                             'recent': [line(0, 'Quick question about tomorrow', network='telegram', unread=True)]}
                    state.adopt([fresh] + everything)
                elif which == 'ben':      # Ben, with his 60 lines, on top of the five
                    state.adopt([ben_item()] + everything)
                elif which == 'without-first':
                    state.adopt(everything[1:])
                else:
                    state.adopt(everything)
        elif name == 'old':
            state.old_core = args.get('on') == '1'
        elif name == 'lines':
            self.wake()
            state.lines_mode = args.get('mode', 'ok')
            state.lines_delay = float(args.get('delay', '0'))
            if 'gone' in args:
                state.gone_ids = {int(each) for each in args['gone'].split(',') if each.isdigit() and int(each) > 0}
        elif name == 'status':
            # A line of mine moves on (the core's receipts): pending, sent, delivered, read, played or failed.
            key = urllib.parse.unquote(args.get('key', ''))
            to = args.get('to', '')
            if to not in ('pending', 'sent', 'delivered', 'read', 'played', 'failed'):
                return self.reply(400, {'error': {'code': 'bad_request', 'message': 'unknown status'}})
            found = False
            with state.lock:
                for each in state.history.get(key, []):
                    if str(each['id']) == args.get('id') and each['from_me']:
                        found = True
                        each['status'] = to
                        each.pop('error', None)
                        if to == 'failed':
                            each['error'] = urllib.parse.unquote(args.get('error', 'not delivered'))
                        if to == 'played':
                            each['played_at'] = iso(0)
                for message in state.by_request.values():
                    if str(message['id']) == args.get('id'):
                        message['status'] = to
            if not found:
                return self.reply(404, {'error': {'code': 'not_found', 'message': 'no such line of mine'}})
        elif name == 'history':
            # A conversation gets (at least) `count` lines: older ones are added before the first. person:1 is Ben,
            # who is put on top of the list when he is not in it yet.
            key = urllib.parse.unquote(args.get('key', ''))
            count = max(0, min(500, int(args.get('count', '60'))))
            with state.lock:
                if key == 'person:1' and not any(item['key'] == key for item in state.items):
                    ben = ben_item()
                    state.history[ben['key']] = ben.pop('recent')
                    state.items = [ben] + state.items
                held = state.history.get(key)
                if held is None:
                    return self.reply(404, {'error': {'code': 'not_found', 'message': 'unknown conversation'}})
                if len(held) < count and held and held[0]['id'] > 1:
                    oldest = held[0]
                    ago = (datetime.now(timezone.utc) - datetime.strptime(oldest['at'], '%Y-%m-%dT%H:%M:%S.000Z').replace(
                        tzinfo=timezone.utc)).total_seconds() / 60 + _GAPS[oldest['id'] % len(_GAPS)]
                    group = any(item['key'] == key and item['type'] == 'group' for item in state.items)
                    state.history[key] = thread(count - len(held), oldest['id'] - 1, ago, group) + held
        elif name == 'token':
            state.token = args.get('value', 'tok-rotated')
            if args.get('write') != '0':
                self.server.write_api()
        elif name == 'api':
            self.server.write_api(missing=args.get('mode') == 'missing', closed=args.get('mode') == 'closed')
        return self.reply(200, {'ok': True})


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, address, state, api_file):
        super().__init__(address, Handler)
        self.state = state
        self.api_file = api_file

    def write_api(self, missing=False, closed=False):
        """api.json as the core writes it: atomically, addr and token. `closed` points at a port nobody listens on."""
        if missing:
            try:
                self.api_file.unlink()
            except FileNotFoundError:
                pass
            return
        addr = '127.0.0.1:1' if closed else '127.0.0.1:%d' % self.server_address[1]
        temp = self.api_file.with_name(self.api_file.name + '.tmp')
        temp.write_text(json.dumps({'addr': addr, 'token': self.state.token}))
        temp.replace(self.api_file)


class FakeGaggle:
    def __init__(self, folder):
        self.folder = Path(folder)
        self.api_file = self.folder / 'api.json'
        self.state = State()
        self.server = None
        self.thread = None

    def start(self):
        self.server = Server(('127.0.0.1', 0), self.state, self.api_file)
        while self.server.server_address[1] == 47317:       # the real core's port is never used
            self.server.server_close()
            self.server = Server(('127.0.0.1', 0), self.state, self.api_file)
        self.server.write_api()
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        return self.server.server_address[1]

    def stop(self):
        self.state.release.set()        # a hung request goes
        if self.server:
            self.server.shutdown()
            self.server.server_close()

    def sends(self):
        with self.state.lock:
            return [dict(body) for body in self.state.sent]

    def requests(self, method=None, prefix=None):
        with self.state.lock:
            return [r for r in self.state.requests if (method is None or r['method'] == method)
                    and (prefix is None or r['path'].startswith(prefix))]
