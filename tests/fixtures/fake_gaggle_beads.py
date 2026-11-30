#!/usr/bin/python3 -I
"""A fake Gaggle core for the dock's bead model (tests/test_gaggle_beads_ui.py): the calls the dock makes,
GET /v1/beads (the long poll: it answers when the list differs from ?etag=, or after ?wait= seconds, capped at
`wait_cap`), POST /v1/ui/open (also with popout true) and POST /v1/beads/close ({key}, {all: true} or {except: key}: it closes, answers
the new list and wakes the parked polls), and the right-click menu's calls: POST /v1/chats/<id>/read, POST /v1/snooze and
PATCH /v1/chats/<id> (it records them, nothing more), the signed photo thumbnails, and control calls (GET or POST /__test/<name>)
that the QML fixture makes between steps. It is never the real core: it listens on 127.0.0.1, keeps its state in
memory and records every request for the test to read.

    FakeCore(folder, wait_cap=1.0).start() -> the port; writes folder/api.json while the core "runs"
    The control calls are served on a port of their own (.control_port) that stop/start never closes.

Controls:  set?n=3[&mention=1]   the list (n conversations, the first with the sentinel line and a photo)
           api?present=0|1       api.json written / removed (the core started / stopped)
           token                 a new token in api.json; the old one is refused (401) from now on
           mode?beads=ok|404|500 what GET /v1/beads answers
           mode?close=ok|500|legacy what POST /v1/beads/close answers (500: nothing is closed; legacy: a core from before the menu,
                                 which answers 400 to {except})
           stop / start          the listening socket closed / opened again on the same port (a refused connection)
           stats                 {polls, opens, requests...} as JSON
"""
import hashlib
import hmac
import http.server
import importlib.util
import json
from pathlib import Path
import re
import socketserver
import threading
import time

HERE = Path(__file__).resolve().parent
_spec = importlib.util.spec_from_file_location('fake_gaggle_api', str(HERE / 'fake_gaggle_api.py'))
_api = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_api)

SENTINEL = 'SENTINEL-the-words-of-a-message-9d1c'


def iso(minutes_ago):
    return _api.iso(minutes_ago)


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


class Core:
    def __init__(self, folder, wait_cap=1.0):
        self.folder = Path(folder)
        self.api_file = self.folder / 'api.json'
        self.wait_cap = wait_cap
        self.lock = threading.Condition()
        self.token = 'tok-one'
        self.items = []
        self.rev = 0
        self.mode = 'ok'
        self.close_mode = 'ok'
        self.requests = []
        self.port = 0
        self.control_port = 0
        self.httpd = None
        self.control = None
        self.thread = None

    # ---- the list
    def make_items(self, n, mention=False):
        out = []
        for i in range(1, n + 1):
            group = i == 3
            item = {'key': ('chat:%d' % i) if group else ('person:%d' % i), 'type': 'group' if group else 'person',
                    'name': 'Person Number %d' % i, 'networks': ['whatsapp'], 'news': True, 'unread': i, 'mentions': 0,
                    'reactions': 0, 'last_at': iso(1),
                    'last': {'from_me': False, 'text': SENTINEL if i == 1 else 'line %d' % i, 'at': iso(1)}}
            if group:
                item.update({'chat_id': i, 'quiet': True, 'mentions': 1 if mention else 0, 'sender': 'Ana'})
                item['last']['sender'] = 'Ana'
            else:
                item['person_id'] = i
                item['unread_chats'] = [100 + i]
            if i == 1:
                item['avatar_thumb'] = self.signed('/v1/media/7/thumbnail?size=96')
            out.append(item)
        return out

    def signed(self, rel):
        media = re.match(r'^/v1/media/([0-9]+)/', rel).group(1)
        return rel + '&sig=' + _api.thumb_sig(self.token, media)

    def set_items(self, n, mention=False):
        with self.lock:
            self.items = self.make_items(n, mention)
            self.rev += 1
            self.lock.notify_all()

    def rev_text(self):
        return '%08x' % (self.rev * 2654435761 & 0xffffffff)

    # ---- api.json
    def write_api(self):
        self.folder.mkdir(parents=True, exist_ok=True)
        tmp = self.folder / 'api.json.tmp'
        tmp.write_text(json.dumps({'addr': '127.0.0.1:%d' % self.port, 'token': self.token}))
        tmp.replace(self.api_file)

    def remove_api(self):
        try:
            self.api_file.unlink()
        except FileNotFoundError:
            pass

    # ---- the socket
    def start(self):
        self.httpd = Server(('127.0.0.1', self.port), self.handler(False))
        self.port = self.httpd.server_address[1]
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()
        if self.control is None:
            self.control = Server(('127.0.0.1', 0), self.handler(True))
            self.control_port = self.control.server_address[1]
            threading.Thread(target=self.control.serve_forever, daemon=True).start()
        return self.port

    def close(self):
        self.stop()
        if self.control is not None:
            self.control.shutdown()
            self.control.server_close()
            self.control = None

    def stop(self):
        if self.httpd is not None:
            self.httpd.shutdown()
            self.httpd.server_close()
            self.httpd = None
        with self.lock:
            self.lock.notify_all()

    def handler(self, controls):
        core = self

        class Handler(http.server.BaseHTTPRequestHandler):
            server_version = 'FakeCore/1'

            def log_message(self, *args):
                pass

            def reply(self, status, payload=None, content_type='application/json', raw=None):
                body = raw if raw is not None else (json.dumps(payload).encode() if payload is not None else b'')
                self.send_response(status)
                self.send_header('Content-Type', content_type)
                self.send_header('Content-Length', str(len(body)))
                self.end_headers()
                try:
                    self.wfile.write(body)
                except OSError:
                    pass

            def json_body(self):
                length = int(self.headers.get('Content-Length') or 0)
                data = self.rfile.read(length) if length else b''
                try:
                    return json.loads(data) if data else None
                except ValueError:
                    return None

            def record(self, **extra):
                entry = {'method': self.command, 'path': self.path, 'bearer': self.headers.get('Authorization', ''),
                         'at': time.time(), 'host': self.headers.get('Host', '')}
                entry.update(extra)
                with core.lock:
                    core.requests.append(entry)
                return entry

            def authorised(self, path, query):
                header = self.headers.get('Authorization', '')
                if header == 'Bearer ' + core.token:
                    return True
                media = re.match(r'^/v1/media/([0-9]+)/thumbnail$', path)
                return bool(media and hmac.compare_digest(query.get('sig', ''), _api.thumb_sig(core.token, media.group(1))))

            def do_GET(self):
                path, _, raw = self.path.partition('?')
                query = dict(pair.split('=', 1) for pair in raw.split('&') if '=' in pair)
                if controls:
                    return self.control(path[len('/__test/'):], query) if path.startswith('/__test/') else self.reply(404)
                self.record()
                if not self.authorised(path, query):
                    return self.reply(401, {'error': {'code': 'unauthorized', 'message': 'missing or wrong bearer token'}})
                if path == '/v1/beads':
                    return self.beads(query)
                if re.match(r'^/v1/media/[0-9]+/thumbnail$', path):
                    return self.reply(200, content_type='image/png', raw=_api.png(96, 96, _api.portrait))
                return self.reply(404, {'error': {'code': 'not_found', 'message': 'not found'}})

            def do_POST(self):
                path, _, raw = self.path.partition('?')
                query = dict(pair.split('=', 1) for pair in raw.split('&') if '=' in pair)
                body = self.json_body()
                if controls:
                    return self.control(path[len('/__test/'):], query) if path.startswith('/__test/') else self.reply(404)
                self.record(body=body)
                if not self.authorised(path, query):
                    return self.reply(401, {'error': {'code': 'unauthorized', 'message': 'missing or wrong bearer token'}})
                if path == '/v1/ui/open':
                    return self.reply(202, {'delivered': True, 'started': False})
                if path == '/v1/beads/close':
                    if core.close_mode == '500':
                        return self.reply(500, {'error': {'code': 'internal', 'message': 'internal error'}})
                    with core.lock:
                        if isinstance(body, dict) and body.get('all') is True:
                            core.items = []
                        elif isinstance(body, dict) and isinstance(body.get('key'), str):
                            core.items = [item for item in core.items if item['key'] != body['key']]
                        elif isinstance(body, dict) and isinstance(body.get('except'), str) and core.close_mode != 'legacy':
                            core.items = [item for item in core.items if item['key'] == body['except']]
                        else:
                            return self.reply(400, {'error': {'code': 'bad_request', 'message': 'give exactly one of key and all'}})
                        core.rev += 1
                        core.lock.notify_all()
                        return self.reply(200, {'rev': core.rev_text(), 'items': [dict(item) for item in core.items]})
                if re.match(r'^/v1/chats/[0-9]+/read$', path):
                    return self.reply(200, {'ok': True})
                if path == '/v1/snooze':
                    return self.reply(200, {'snoozed': True})
                return self.reply(404, {'error': {'code': 'not_found', 'message': 'not found'}})

            def do_PATCH(self):
                path = self.path.partition('?')[0]
                body = self.json_body()
                self.record(body=body)
                if self.headers.get('Authorization', '') != 'Bearer ' + core.token:
                    return self.reply(401, {'error': {'code': 'unauthorized', 'message': 'missing or wrong bearer token'}})
                if re.match(r'^/v1/chats/[0-9]+$', path):
                    return self.reply(200, {'id': int(path.rsplit('/', 1)[1])})
                return self.reply(404, {'error': {'code': 'not_found', 'message': 'not found'}})

            def beads(self, query):
                if core.mode == '404':
                    return self.reply(404, {'error': {'code': 'not_found', 'message': 'not found'}})
                if core.mode == '500':
                    return self.reply(500, {'error': {'code': 'internal', 'message': 'internal error'}})
                wait = min(float(query.get('wait', '0') or 0), core.wait_cap)
                etag = query.get('etag', '')
                deadline = time.time() + wait
                with core.lock:
                    while core.rev_text() == etag and time.time() < deadline and core.httpd is not None:
                        core.lock.wait(max(0.0, deadline - time.time()))
                    items = [dict(item) for item in core.items]
                    rev = core.rev_text()
                return self.reply(200, {'rev': rev, 'items': items})

            def control(self, name, query):
                if name == 'set':
                    core.set_items(int(query.get('n', '0')), query.get('mention') == '1')
                elif name == 'api':
                    if query.get('present') == '1':
                        core.write_api()
                    else:
                        core.remove_api()
                elif name == 'token':
                    core.token = 'tok-' + format(int(time.time() * 1000) & 0xffffff, 'x')
                    core.write_api()
                    core.set_items(len(core.items))     # (the photo links are signed with the new token)
                elif name == 'mode':
                    core.mode = query.get('beads', core.mode)
                    core.close_mode = query.get('close', core.close_mode)
                elif name == 'stop':
                    threading.Thread(target=core.stop, daemon=True).start()
                elif name == 'start':
                    threading.Thread(target=core.start, daemon=True).start()
                elif name == 'stats':
                    with core.lock:
                        return self.reply(200, {'requests': len(core.requests), 'polls': len([r for r in core.requests if r['path'].startswith('/v1/beads')]),
                                                'opens': [r.get('body') for r in core.requests if r['path'] == '/v1/ui/open'],
                                'closes': [r.get('body') for r in core.requests if r['path'] == '/v1/beads/close'],
                                'menu': [[r['method'], r['path'], r.get('body')] for r in core.requests
                                         if r['path'].startswith('/v1/chats/') or r['path'] == '/v1/snooze'],
                                                'thumbs': len([r for r in core.requests if '/thumbnail' in r['path']])})
                return self.reply(200, {'ok': True})

        return Handler
