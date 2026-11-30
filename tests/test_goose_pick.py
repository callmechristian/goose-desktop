"""goose-pick: fuzzel's dmenu mode on the resident palette. The flags, rows and titles as the
palette gets them (the module's own functions), then the script as callers run it: against a fake
resident socket (acknowledgement, index, text, cancel, a newer menu taking over, the resident going
away, no acknowledgement in time, a SIGTERM) and, without a resident, a fake fuzzel it turns into.
No real fuzzel, Quickshell or socket of the session is used: every run gets a private runtime
folder, GOOSE_PICK_SOCKET and GOOSE_PICK_FUZZEL.

    python3 -m unittest discover -s tests          # from the repo root
"""
import importlib.machinery
import importlib.util
import json
import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / 'home/.local/bin/goose-pick'


def load():
    loader = importlib.machinery.SourceFileLoader('goose_pick_under_test', str(SCRIPT))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


gp = load()

# Stands in for /usr/bin/fuzzel: records its argv, pid and stdin, then answers as told.
FAKE_FUZZEL = '''#!/usr/bin/python3 -I
import json, os, signal, sys
folder = os.environ['FAKE_FUZZEL_DIR']
data = sys.stdin.buffer.read()
with open(os.path.join(folder, 'call.json'), 'w') as record:
    json.dump({'argv': sys.argv[1:], 'pid': os.getpid(), 'stdin': data.decode('utf-8', 'surrogateescape')}, record)
if os.environ.get('FAKE_FUZZEL_SIGNAL'):
    os.kill(os.getpid(), signal.SIGTERM)
sys.stdout.write(os.environ.get('FAKE_FUZZEL_OUT', ''))
sys.exit(int(os.environ.get('FAKE_FUZZEL_STATUS', '0')))
'''


class ParseTest(unittest.TestCase):
    def test_both_value_forms(self):
        options, fuzzel = gp.parse(['--dmenu', '--prompt=Power: ', '--mesg', 'AC · 100%', '--placeholder',
                                    'Find…', '--search=Main'])
        self.assertEqual(options['--prompt'], 'Power: ')
        self.assertEqual(options['--mesg'], 'AC · 100%')
        self.assertEqual(options['--placeholder'], 'Find…')
        self.assertEqual(options['--search'], 'Main')
        self.assertEqual(fuzzel, ['--dmenu', '--prompt=Power: ', '--mesg', 'AC · 100%', '--placeholder', 'Find…',
                                  '--search=Main'])

    def test_a_value_may_look_like_a_flag(self):
        options, _ = gp.parse(['--dmenu', '--prompt', '--index'])
        self.assertEqual(options['--prompt'], '--index')
        self.assertNotIn('--index', options)

    def test_goose_extensions_are_stripped_for_fuzzel_in_both_forms(self):
        options, fuzzel = gp.parse(['--dmenu', '--goose-meta', ' · ', '--index', '--goose-icon=power',
                                    '--goose-verb', 'Open'])
        self.assertEqual((options['--goose-meta'], options['--goose-icon'], options['--goose-verb']),
                         (' · ', 'power', 'Open'))
        self.assertEqual(fuzzel, ['--dmenu', '--index'])

    def test_fuzzel_window_flags_are_accepted_and_ignored(self):
        options, fuzzel = gp.parse(['--dmenu', '--width=70', '--lines', '10', '--layer=overlay', '--log-level=none',
                                    '--log-no-syslog', '--cache=/dev/null', '--no-icons', '--only-match'])
        self.assertIsNotNone(options)
        self.assertEqual(fuzzel[2:4], ['--lines', '10'])

    def test_anything_else_is_left_to_fuzzel(self):
        for argv in (['--prompt=x'], ['-d'], ['--dmenu', '--select=Sleep'], ['--dmenu', '--index=1'],
                     ['--dmenu', '--prompt'], ['--dmenu', 'stray'], ['--dmenu', '--goose-future=1']):
            with self.subTest(argv=argv):
                options, fuzzel = gp.parse(argv)
                self.assertIsNone(options)
                self.assertNotIn('--goose-future=1', fuzzel)

    def test_rows_and_icon_metadata(self):
        rows = gp.rows_of(b'Lock screen\0icon\x1fsystem-lock-screen\nSleep\nOdd\0other\x1fx\n')
        self.assertEqual(rows, [(b'Lock screen', b'system-lock-screen'), (b'Sleep', b''), (b'Odd', b'')])
        self.assertEqual(gp.rows_of(b'a\nb'), [(b'a', b''), (b'b', b'')])     # no last newline
        self.assertEqual(gp.rows_of(b''), [])
        self.assertEqual(gp.rows_of(b'a\n\nb\n'), [(b'a', b''), (b'', b''), (b'b', b'')])  # indexes stay lines

    def test_titles_read_cleanly(self):
        for prompt, title in (('Shortcuts  /  ', 'Shortcuts'), ('Close the session? ', 'Close the session?'),
                              ('Files (partial)> ', 'Files (partial)'), ('AC · 100% · full: ', 'AC · 100% · full'),
                              ('Swap workspace 3 with: ', 'Swap workspace 3 with'), ('', '')):
            self.assertEqual(gp.title_of(prompt), title)

    def request(self, argv, data):
        options, _ = gp.parse(['--dmenu', *argv])
        return gp.request_for(options, gp.rows_of(data))

    def test_kinds(self):
        self.assertEqual(self.request(['--only-match'], b'a\n')['text'], 'none')
        self.assertEqual(self.request([], b'a\n')['text'], 'allow')
        self.assertEqual(self.request([], b'')['text'], 'only')
        self.assertEqual(self.request(['--prompt-only=Name: '], b'')['text'], 'only')
        self.assertEqual(self.request(['--prompt-only=Name: '], b'')['title'], 'Name')

    def test_a_choosers_current_value(self):
        voices = b'Amy\nBrian\nClaire\n'
        self.assertEqual(self.request(['--only-match', '--goose-selected=1'], voices)['selected'], 1)
        self.assertEqual(self.request(['--goose-selected', '0'], voices)['selected'], 0)
        for value in ('3', '-1', 'x', '1.0', '٢'):         # no such row, or no index: the menu shows unmarked
            with self.subTest(value=value):
                self.assertNotIn('selected', self.request(['--goose-selected=' + value], voices))
        self.assertNotIn('selected', self.request(['--prompt-only=Name: ', '--goose-selected=0'], b''))
        _, fuzzel = gp.parse(['--dmenu', '--goose-selected', '1', '--index'])
        self.assertEqual(fuzzel, ['--dmenu', '--index'])

    def test_columns_as_fuzzel_shows_and_matches_them(self):
        files = (b'2025.pdf  \xc2\xb7  ~/Documents/Taxes\tDocuments/Taxes/2025.pdf\0icon\x1ffile-text\n'
                 b'receipts\tDocuments/receipts/\n')
        request = self.request(['--only-match', '--with-nth=1', '--match-nth', '2', '--goose-meta=  \u00b7  '], files)
        self.assertEqual(request['rows'], [
            {'title': '2025.pdf', 'subtitle': '~/Documents/Taxes', 'icon': 'file-text', 'search': 'Documents/Taxes/2025.pdf'},
            {'title': 'receipts', 'search': 'Documents/receipts/'}])
        self.assertEqual(self.request(['--with-nth=2'], b'1\tFirst\n2\n')['rows'], [{'title': 'First'}, {'title': ''}])
        self.assertEqual(self.request(['--with-nth=2', '--match-nth=1', '--nth-delimiter=;'], b'a;b\n')['rows'],
                         [{'title': 'b', 'search': 'a'}])
        self.assertEqual(self.request([], b'a\tb\n')['rows'], [{'title': 'a\tb'}], 'no column flags: the whole row')
        for argv in (['--with-nth={2} {1}'], ['--match-nth=0'], ['--with-nth=x'], ['--nth-delimiter=::'],
                     ['--nth-delimiter=\u00b7'], ['--with-nth=\u0662']):
            with self.subTest(argv=argv):
                options, fuzzel = gp.parse(['--dmenu', *argv])
                self.assertIsNone(options, 'a format string or a bad column is fuzzel\'s to show')
                self.assertEqual(fuzzel, ['--dmenu', *argv])

    def test_the_request_encodes_as_json_without_the_json_module(self):
        tricky = ['plain', 'quote " and backslash \\', 'tab\tnew\nline\rcarriage', '\x00\x01\x1f\x7f',
                  'ünïcødé ★ 🦢', '\u2028\u2029', '</script>', '']
        request = {'v': 1, 'op': 'pick', 'rows': [{'title': text, 'subtitle': text} for text in tricky],
                   'text': 'none', 'selected': 0, 'flag': True, 'none': False, 'until': 1759600000123}
        self.assertEqual(json.loads(gp.encoded(request)), request)
        with self.assertRaises(UnicodeError):
            gp.encoded({'title': 'Caf\udce9'}).encode()
        # The request needs no json module: it loads only after the request is sent.
        probe = ('import importlib.machinery, importlib.util, sys\n'
                 'loader = importlib.machinery.SourceFileLoader("gp", sys.argv[1])\n'
                 'module = importlib.util.module_from_spec(importlib.util.spec_from_loader("gp", loader))\n'
                 'loader.exec_module(module)\n'
                 'options, _ = module.parse(["--dmenu", "--prompt=Power: "])\n'
                 'module.encoded(module.request_for(options, module.rows_of(b"Sleep\\n")))\n'
                 'print("json" in sys.modules)\n')
        result = subprocess.run([sys.executable, '-I', '-B', '-c', probe, str(SCRIPT)], capture_output=True, text=True,
                                timeout=20)
        self.assertEqual((result.returncode, result.stdout.strip()), (0, 'False'), result.stderr)

    def test_a_long_menu_is_the_same_json_from_the_json_module(self):
        rows = [(('row %d \u2605 "quoted" \\ tab\there \x01' % n).encode(), b'file') for n in range(gp.LONG_MENU + 1)]
        options, _ = gp.parse(['--dmenu', '--prompt=Files> ', '--mesg=Partial results: limit.'])
        request = dict(gp.request_for(options, rows), until=1759600000123)
        long_line, short_line = gp.request_line(request, rows), gp.request_line(request, rows[:2])
        for line in (long_line, short_line):
            self.assertTrue(line.endswith(b'\n') and line.count(b'\n') == 1)
            self.assertEqual(json.loads(line), request)
        self.assertIn('\u2605'.encode(), long_line, 'UTF-8 as it is, never \\u escapes')
        with self.assertRaises(UnicodeError):
            gp.request_line(dict(request, title='Caf\udce9'), rows)

    def test_request_fields_and_defaults(self):
        request = self.request(['--index', '--prompt=Power: ', '--mesg=AC', '--placeholder=Find', '--search=Sl',
                                '--goose-meta= · '], b'Smart hide \xc2\xb7 reveal\0icon\x1fview-hidden\nPlain\n')
        self.assertEqual(request, {
            'v': 1, 'op': 'pick', 'title': 'Power', 'placeholder': 'Find', 'message': 'AC', 'query': 'Sl',
            'text': 'allow', 'verb': '', 'icon': 'goose',
            'rows': [{'title': 'Smart hide', 'subtitle': 'reveal', 'icon': 'view-hidden'}, {'title': 'Plain'}]})
        styled = self.request(['--goose-verb=Open', '--goose-icon=power', '--no-icons'], b'A\0icon\x1fx\n')
        self.assertEqual((styled['verb'], styled['icon'], styled['rows']), ('Open', 'power', [{'title': 'A'}]))


class FakeResident:
    """The resident launcher's socket: runs `script(connection, replies, resident)` for each
    connection, after reading its request line."""

    def __init__(self, path, script, connections=1):
        self.path = path
        self.requests, self.events = [], []
        self.received = threading.Event()
        self.server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.server.bind(path)
        self.server.listen(4)
        self.server.settimeout(10)
        self.threads = []
        self.accepter = threading.Thread(target=self.accept, args=(script, connections), daemon=True)
        self.accepter.start()

    def accept(self, script, connections):
        for _ in range(connections):
            try:
                connection, _ = self.server.accept()
            except OSError:
                return
            thread = threading.Thread(target=self.serve, args=(script, connection), daemon=True)
            thread.start()
            self.threads.append(thread)

    def serve(self, script, connection):
        # Both closed at the end, so that the client then reads the end of the stream.
        with connection, connection.makefile('rb') as replies:
            connection.settimeout(10)
            line = replies.readline()
            if line:
                self.requests.append(json.loads(line))
            self.received.set()
            script(connection, replies, self)

    @staticmethod
    def send(connection, *messages):
        connection.sendall(b''.join(json.dumps(message).encode() + b'\n' for message in messages))

    def wait_eof(self, connection):
        """Until the client closes its end (goose-pick exits, or gives up)."""
        try:
            while connection.recv(4096):
                pass
            self.events.append(('eof', time.monotonic()))
        except OSError:
            self.events.append(('error', time.monotonic()))

    def close(self):
        try:
            self.server.shutdown(socket.SHUT_RDWR)  # wakes an accept still waiting (close alone does not)
        except OSError:
            pass                                    # closed already
        self.server.close()
        self.accepter.join(10)
        for thread in self.threads:
            thread.join(10)
        if os.path.exists(self.path):
            os.unlink(self.path)


def answering(*messages):
    def script(connection, replies, resident):
        resident.send(connection, *messages)
        resident.wait_eof(connection)
    return script


class ScriptTest(unittest.TestCase):
    """The script as a menu runs it."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.folder = Path(self.tmp.name)
        self.socket = str(self.folder / 'launcher.sock')
        self.fuzzel = self.folder / 'fuzzel'
        self.fuzzel.write_text(FAKE_FUZZEL)
        self.fuzzel.chmod(0o755)
        self.resident = None

    def tearDown(self):
        if self.resident:
            self.resident.close()

    def serve(self, script, connections=1):
        self.resident = FakeResident(self.socket, script, connections)
        return self.resident

    def env(self, **extra):
        # A private runtime folder and no display: nothing here can reach the session.
        return {'PATH': '/usr/bin:/bin', 'LANG': 'C.UTF-8', 'XDG_RUNTIME_DIR': str(self.folder),
                'GOOSE_PICK_SOCKET': self.socket, 'GOOSE_PICK_FUZZEL': str(self.fuzzel),
                'FAKE_FUZZEL_DIR': str(self.folder), **extra}

    def run_pick(self, argv, data=b'', **extra):
        return subprocess.run([str(SCRIPT), *argv], input=data, capture_output=True, env=self.env(**extra),
                              timeout=20)

    def fuzzel_call(self):
        path = self.folder / 'call.json'
        return json.loads(path.read_text()) if path.exists() else None

    POWER = b'Lock screen\0icon\x1fsystem-lock-screen\nSleep\0icon\x1fsystem-suspend\n'

    def test_index_answer_prints_the_row_or_its_index(self):
        self.serve(answering({'ack': True}, {'index': 1}))
        sent = time.time()
        result = self.run_pick(['--dmenu', '--only-match', '--prompt=Power: '], self.POWER)
        self.assertEqual((result.returncode, result.stdout), (0, b'Sleep\n'))
        # until: the palette refuses the menu once fuzzel could have taken its place.
        until = self.resident.requests[0]['until']
        self.assertLess(sent * 1000, until)
        self.assertLess(until, (time.time() + gp.ACK_SECONDS) * 1000)
        self.assertEqual(self.resident.requests[0]['rows'], [{'title': 'Lock screen', 'icon': 'system-lock-screen'},
                                                             {'title': 'Sleep', 'icon': 'system-suspend'}])
        self.assertEqual((self.resident.requests[0]['title'], self.resident.requests[0]['text']), ('Power', 'none'))
        self.assertIsNone(self.fuzzel_call())
        self.resident.close()
        self.serve(answering({'ack': True}, {'index': 1}))
        result = self.run_pick(['--dmenu', '--index', '--only-match', '--prompt', 'Power: '], self.POWER)
        self.assertEqual((result.returncode, result.stdout), (0, b'1\n'))

    def test_the_answer_is_the_whole_row_with_meta(self):
        self.serve(answering({'ack': True}, {'index': 0}))
        result = self.run_pick(['--dmenu', '--goose-meta', ' · '], 'Smart hide · reveal at the edge\n'.encode())
        self.assertEqual(result.stdout, 'Smart hide · reveal at the edge\n'.encode())
        self.assertEqual(self.resident.requests[0]['rows'], [{'title': 'Smart hide', 'subtitle': 'reveal at the edge'}])

    def test_typed_text(self):
        self.serve(answering({'ack': True}, {'text': 'Mail ünd more'}))
        result = self.run_pick(['--dmenu', '--prompt=Workspace: '], b'1\n2\n')
        self.assertEqual((result.returncode, result.stdout), (0, 'Mail ünd more\n'.encode()))
        self.assertEqual(self.resident.requests[0]['text'], 'allow')

    def test_typed_line_breaks_become_spaces(self):
        """A pasted line break never ends the answer early (a caller reads one line)."""
        self.serve(answering({'ack': True}, {'text': 'line one\nline two\r\nthree'}))
        result = self.run_pick(['--dmenu', '--prompt-only=Search: '])
        self.assertEqual((result.returncode, result.stdout), (0, b'line one line two three\n'))

    def test_an_argument_that_is_no_text_means_fuzzel(self):
        """argv bytes that are no UTF-8 cannot travel as JSON: fuzzel shows the menu, bytes as given."""
        self.serve(answering({'ack': True}, {'index': 0}))
        env = {key.encode(): value.encode() for key, value in self.env(FAKE_FUZZEL_OUT='a\n').items()}
        result = subprocess.run([bytes(SCRIPT), b'--dmenu', b'--prompt=Caf\xe9: '], input=b'a\n', capture_output=True,
                                env=env, timeout=20)
        self.assertEqual((result.returncode, result.stdout), (0, b'a\n'))
        self.assertEqual(result.stderr, b'')
        self.assertEqual(self.fuzzel_call()['argv'], ['--dmenu', '--prompt=Caf\udce9: '])     # its byte, as given
        self.resident.close()
        self.assertEqual(self.resident.requests, [])          # the palette was never asked

    def test_text_entry_only_reads_no_stdin(self):
        self.serve(answering({'ack': True}, {'text': 'Notes'}))
        result = self.run_pick(['--dmenu', '--prompt-only=Name workspace 3: ', '--search=Old'], b'not rows\n')
        self.assertEqual((result.returncode, result.stdout), (0, b'Notes\n'))
        request = self.resident.requests[0]
        self.assertEqual((request['rows'], request['text'], request['query'], request['title']),
                         ([], 'only', 'Old', 'Name workspace 3'))

    def test_only_match_never_returns_typed_text(self):
        self.serve(answering({'ack': True}, {'text': 'rm -rf'}))
        result = self.run_pick(['--dmenu', '--index', '--only-match'], b'a\nb\n')
        self.assertEqual((result.returncode, result.stdout), (1, b''))

    def test_an_index_outside_the_rows_is_an_error(self):
        self.serve(answering({'ack': True}, {'index': 2}))
        result = self.run_pick(['--dmenu', '--index'], b'a\nb\n')
        self.assertEqual((result.returncode, result.stdout), (1, b''))

    def test_cancel(self):
        self.serve(answering({'ack': True}, {'cancel': True}))
        result = self.run_pick(['--dmenu', '--index'], b'a\n')
        self.assertEqual((result.returncode, result.stdout), (2, b''))
        self.assertIsNone(self.fuzzel_call())

    def test_a_newer_menu_takes_over(self):
        """Two menus at once: the first is cancelled (2) when the second is shown."""
        first = {}
        shown = threading.Event()

        def script(connection, replies, resident):
            if not first:
                first['connection'] = connection
                resident.send(connection, {'ack': True})
                shown.set()
                resident.wait_eof(connection)
            else:
                resident.send(first['connection'], {'cancel': True})
                resident.send(connection, {'ack': True}, {'index': 0})
                resident.wait_eof(connection)

        self.serve(script, connections=2)
        older = subprocess.Popen([str(SCRIPT), '--dmenu', '--prompt=Older'], stdin=subprocess.PIPE,
                                 stdout=subprocess.PIPE, env=self.env())
        older.stdin.write(b'a\n')
        older.stdin.close()
        self.assertTrue(shown.wait(10))
        newer = self.run_pick(['--dmenu', '--prompt=Newer'], b'b\n')
        self.assertEqual(older.wait(10), 2)
        self.assertEqual(older.stdout.read(), b'')
        older.stdout.close()
        self.assertEqual((newer.returncode, newer.stdout), (0, b'b\n'))

    def test_the_resident_going_away_cancels(self):
        self.serve(lambda connection, replies, resident: resident.send(connection, {'ack': True}))
        result = self.run_pick(['--dmenu'], b'a\n')
        self.assertEqual((result.returncode, result.stdout), (2, b''))
        self.assertIsNone(self.fuzzel_call())

    def test_sigterm_closes_the_connection(self):
        self.serve(answering({'ack': True}))
        process = subprocess.Popen([str(SCRIPT), '--dmenu', '--index'], stdin=subprocess.PIPE,
                                   stdout=subprocess.PIPE, env=self.env())
        process.stdin.write(b'a\n')
        process.stdin.close()
        self.assertTrue(self.resident.received.wait(10))
        time.sleep(0.2)                                 # past the acknowledgement: waiting for the user
        sent = time.monotonic()
        process.terminate()
        self.assertEqual(process.wait(10), -signal.SIGTERM)
        process.stdout.close()
        self.resident.close()
        self.assertEqual(self.resident.events[0][0], 'eof')
        self.assertLess(self.resident.events[0][1] - sent, 1.0)

    def test_without_a_resident_it_becomes_fuzzel(self):
        """No socket: fuzzel runs in the same process with the argv minus --goose-*, the rows as
        read (icon metadata too), and its output and exit status are the answer."""
        process = subprocess.Popen([str(SCRIPT), '--dmenu', '--index', '--goose-meta', ' · ', '--prompt=Power: ',
                                    '--goose-icon=power', '--width=70'], stdin=subprocess.PIPE,
                                   stdout=subprocess.PIPE, env=self.env(FAKE_FUZZEL_OUT='1\n'))
        out, _ = process.communicate(self.POWER, timeout=20)
        self.assertEqual((process.returncode, out), (0, b'1\n'))
        call = self.fuzzel_call()
        self.assertEqual(call['argv'], ['--dmenu', '--index', '--prompt=Power: ', '--width=70'])
        self.assertEqual(call['stdin'].encode('utf-8', 'surrogateescape'), self.POWER)
        self.assertEqual(call['pid'], process.pid)

    def test_fuzzel_exit_status_and_signals_pass_through(self):
        result = self.run_pick(['--dmenu'], b'a\n', FAKE_FUZZEL_STATUS='2')
        self.assertEqual((result.returncode, result.stdout), (2, b''))
        result = self.run_pick(['--dmenu'], b'a\n', FAKE_FUZZEL_SIGNAL='1')
        self.assertEqual(result.returncode, -signal.SIGTERM)  # an outside click's SIGTERM, as before

    def test_long_lists_reach_fuzzel_whole(self):
        data = b''.join(b'Documents/project-%05d/report.pdf\n' % number for number in range(9000))
        self.assertGreater(len(data), 4 * 65536)
        result = self.run_pick(['--dmenu', '--index'], data, FAKE_FUZZEL_OUT='7\n')
        self.assertEqual((result.returncode, result.stdout), (0, b'7\n'))
        self.assertEqual(self.fuzzel_call()['stdin'].encode(), data)

    def test_more_rows_than_the_resident_takes_go_to_fuzzel(self):
        self.serve(answering({'ack': True}, {'index': 0}))
        data = b''.join(b'row %d\n' % number for number in range(gp.MAX_ROWS + 1))
        result = self.run_pick(['--dmenu', '--index'], data, FAKE_FUZZEL_OUT='20000\n')
        self.assertEqual((result.returncode, result.stdout), (0, b'20000\n'))
        self.assertEqual(self.fuzzel_call()['stdin'].encode(), data)
        self.resident.close()
        self.assertEqual(self.resident.requests, [])          # the resident was never asked

    def test_a_stale_socket_file_means_fuzzel(self):
        stale = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        stale.bind(self.socket)
        stale.close()                                   # the file stays; nobody listens
        started = time.monotonic()
        result = self.run_pick(['--dmenu'], b'a\n', FAKE_FUZZEL_OUT='a\n')
        self.assertEqual((result.returncode, result.stdout), (0, b'a\n'))
        self.assertLess(time.monotonic() - started, 1.5)

    def test_unknown_flags_and_no_dmenu_go_straight_to_fuzzel(self):
        for argv in (['--dmenu', '--select=b', '--goose-icon=x'], ['--prompt=x']):
            with self.subTest(argv=argv):
                result = self.run_pick(argv, b'a\nb\n', FAKE_FUZZEL_OUT='b\n')
                self.assertEqual((result.returncode, result.stdout), (0, b'b\n'))
                call = self.fuzzel_call()
                self.assertEqual(call['argv'], [arg for arg in argv if not arg.startswith('--goose-')])
                self.assertEqual(call['stdin'], 'a\nb\n')     # fuzzel's own stdin, unread

    def test_fuzzel_starts_on_a_choosers_current_value(self):
        """fuzzel has no check to show: its cursor starts there (--select-index), for a row that exists."""
        voices = b'Amy\nBrian\nClaire\n'
        for selected, expected in (('1', ['--select-index=1']), ('3', []), ('x', [])):
            with self.subTest(selected=selected):
                result = self.run_pick(['--dmenu', '--index', '--goose-selected=' + selected, '--goose-icon=speech'], voices,
                                       GOOSE_PICK_SOCKET=str(self.folder / 'none.sock'), FAKE_FUZZEL_OUT='1\n')
                self.assertEqual((result.returncode, result.stdout), (0, b'1\n'))
                self.assertEqual(self.fuzzel_call()['argv'], ['--dmenu', '--index', *expected])

    def test_prompt_only_fallback_leaves_stdin_to_fuzzel(self):
        result = self.run_pick(['--dmenu', '--prompt-only=Search history: '], b'untouched', FAKE_FUZZEL_OUT='q\n')
        self.assertEqual((result.returncode, result.stdout), (0, b'q\n'))
        self.assertEqual(self.fuzzel_call()['stdin'], 'untouched')

    def test_a_refusal_means_fuzzel(self):
        self.serve(answering({'error': 'too many rows'}))
        result = self.run_pick(['--dmenu', '--index'], b'a\n', FAKE_FUZZEL_OUT='0\n')
        self.assertEqual((result.returncode, result.stdout), (0, b'0\n'))
        self.assertIn(b'too many rows', result.stderr)

    def test_no_acknowledgement_in_time_means_fuzzel(self):
        self.serve(lambda connection, replies, resident: resident.wait_eof(connection))
        started = time.monotonic()
        result = self.run_pick(['--dmenu', '--index'], b'a\n', FAKE_FUZZEL_OUT='0\n')
        took = time.monotonic() - started
        self.assertEqual((result.returncode, result.stdout), (0, b'0\n'))
        self.assertGreaterEqual(took, gp.ACK_SECONDS)
        self.assertLess(took, gp.ACK_SECONDS + 2)
        self.resident.close()
        self.assertEqual(self.resident.events[0][0], 'eof')   # it hung up before fuzzel showed the menu


if __name__ == '__main__':
    unittest.main()
