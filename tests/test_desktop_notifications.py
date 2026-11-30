"""desktop-notifications, the bridge to goose-notify: its CLI and exit codes, the rows it hands the center,
finding the instance by its pid file, and what it passes to `quickshell ipc`. Quickshell is never run here:
the module's `call` (or `subprocess.run`) is replaced, and the pid files live in a temporary XDG_RUNTIME_DIR.
(tests/test_notify.py runs the same bridge against a real private goose-notify.)

    python3 -m unittest discover -s tests          # from the repo root
"""
import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

SCRIPT = Path(__file__).resolve().parents[1] / 'home/.local/bin/desktop-notifications'


def load():
    loader = importlib.machinery.SourceFileLoader('desktop_notifications_under_test', str(SCRIPT))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


dn = load()


def row(ident, **extra):
    value = {'id': ident, 'active': True, 'app': 'Mail', 'summary': 'Hello', 'body': 'World', 'icon': 'thunderbird',
             'critical': False, 'time': 1_790_000_000, 'actions': []}
    value.update(extra)
    return value


class ActionsTest(unittest.TestCase):
    def test_keeps_the_apps_order_and_labels(self):
        got = dn.actions([{'id': 'default', 'label': 'Open chat'}, {'id': 'reply', 'label': 'Reply'},
                          {'id': 'mark-read', 'label': 'Mark as read'}])
        self.assertEqual(got, [{'id': 'default', 'label': 'Open chat'}, {'id': 'reply', 'label': 'Reply'},
                               {'id': 'mark-read', 'label': 'Mark as read'}])

    def test_default_without_a_label_stays_others_go(self):
        got = dn.actions([{'id': 'default', 'label': ''}, {'id': 'blank', 'label': '  '}, {'id': 'app.reply', 'label': 'Reply'}])
        self.assertEqual(got, [{'id': 'default', 'label': ''}, {'id': 'app.reply', 'label': 'Reply'}])

    def test_keys_that_are_not_safe_to_pass_back_are_dropped(self):
        bad = ['-a', '--help', '$(id)', 'with space', 'x' * 200, 'semi;colon', '', 'ok_1.two:three@four+five-six']
        got = dn.actions([{'id': key, 'label': 'Label'} for key in bad])
        self.assertEqual([a['id'] for a in got], ['ok_1.two:three@four+five-six'])

    def test_labels_are_plain_and_bounded(self):
        got = dn.actions([{'id': 'open', 'label': 'Open\n  more ' + 'x' * 100}])
        self.assertEqual(got[0]['label'], ('Open more ' + 'x' * 100)[:len(got[0]['label'])])
        self.assertLessEqual(len(got[0]['label']), 64)

    def test_at_most_eight_and_only_lists_of_maps(self):
        many = [{'id': f'a{i}', 'label': f'Action {i}'} for i in range(12)]
        self.assertEqual(len(dn.actions(many)), dn.MAX_ACTIONS)
        self.assertEqual(dn.actions({'default': 'Open'}), [])
        self.assertEqual(dn.actions(['default', 'Open']), [])
        self.assertEqual(dn.actions(None), [])


class RowsTest(unittest.TestCase):
    def test_row_fields_and_the_optional_ones(self):
        got = dn.clean_row(row(9, app='GoOSe', summary='Done', critical=True, icon='goose-agent',
                               actions=[{'id': 'default', 'label': 'Open chat'}], image='file:///a.png',
                               conversation='gaggle:person:12', count=3, suppressed=True))
        self.assertEqual(got, {'id': 9, 'active': True, 'app': 'GoOSe', 'summary': 'Done', 'body': 'World',
                               'icon': 'goose-agent', 'critical': True, 'time': 1_790_000_000,
                               'actions': [{'id': 'default', 'label': 'Open chat'}], 'image': 'file:///a.png',
                               'conversation': 'gaggle:person:12', 'count': 3, 'suppressed': True})
        plain = dn.clean_row(row(10))
        for key in ('image', 'conversation', 'count', 'suppressed'):
            self.assertNotIn(key, plain)

    def test_missing_and_wrong_types_read_as_empty(self):
        got = dn.clean_row({'id': 4, 'summary': None, 'body': 7, 'app': None, 'active': 'yes', 'time': 'soon', 'critical': 1})
        self.assertEqual((got['summary'], got['body'], got['app'], got['icon'], got['active'], got['time'], got['critical']),
                         ('', '', 'Application', '', False, None, False))

    def test_invalid_and_duplicate_ids_are_skipped(self):
        listed = [row(3), row(3, summary='again'), row(0), row(-1), row('7'), row(2**32), 'junk', row(True), row(5)]
        with mock.patch.object(dn, 'call', return_value=json.dumps(listed)):
            self.assertEqual([r['id'] for r in dn.snapshot()], [3, 5])

    def test_bounded(self):
        with mock.patch.object(dn, 'call', return_value=json.dumps([row(i) for i in range(1, 300)])):
            self.assertEqual(len(dn.snapshot()), dn.ROWS)
        long = dn.clean_row(row(1, summary='s' * 999, body='b' * 9999, app='a' * 999, icon='i' * 999, image='f' * 9999))
        self.assertEqual((len(long['summary']), len(long['body']), len(long['app']), len(long['icon']), len(long['image'])),
                         (300, 4000, 100, 256, 1024))

    def test_a_service_that_sends_no_list_is_unreachable(self):
        for answer in ('', 'not json', '{"id": 1}', 'null'):
            with self.subTest(answer=answer), mock.patch.object(dn, 'call', return_value=answer):
                with self.assertRaises(dn.Unreachable):
                    dn.snapshot()
        with mock.patch.object(dn, 'call', return_value='{"a": 1}'):
            with self.assertRaises(dn.Unreachable):
                dn.modes()
        with mock.patch.object(dn, 'call', return_value='["goose-dnd", "junk", "xhr1s-presentation"]'):
            self.assertEqual(dn.modes(), ['goose-dnd', 'xhr1s-presentation'])


class InstanceTest(unittest.TestCase):
    """The pid file names the instance, and only a process that runs goose-notify's notify.qml counts."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        os.chmod(self.tmp.name, 0o700)
        patch = mock.patch.dict(os.environ, {'XDG_RUNTIME_DIR': self.tmp.name, 'HOME': self.tmp.name})
        patch.start()
        self.addCleanup(patch.stop)
        self.folder = Path(self.tmp.name) / 'goose-notify'
        self.folder.mkdir(mode=0o700)
        self.children = []
        self.addCleanup(self.stop_children)

    def stop_children(self):
        for child in self.children:
            child.kill()
            child.wait()

    def sleeper(self, *args):
        child = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(60)', *args], stdin=subprocess.DEVNULL)
        self.children.append(child)
        return child

    def test_a_running_instance_is_found_by_its_pid_file(self):
        child = self.sleeper(dn.notify_qml())
        (self.folder / 'notify.pid').write_text(f'{child.pid}\nnotifications quick-reply\n')
        self.assertEqual(dn.instance_pid(), child.pid)

    def test_anything_else_is_not_running(self):
        pid_file = self.folder / 'notify.pid'
        with self.assertRaises(dn.Unreachable):
            dn.instance_pid()                                   # no file
        other = self.sleeper('/somewhere/else/notify.qml')
        for content in (f'{other.pid}\n', f'{other.pid}\nnotifications\n',   # a process that is not goose-notify
                        '4194303\nnotifications\n', 'abc\n', '', '1\n', '-5\n', f'{other.pid} x\n'):
            with self.subTest(content=content):
                pid_file.write_text(content)
                with self.assertRaises(dn.Unreachable):
                    dn.instance_pid()

    def test_a_path_that_only_contains_the_name_is_not_the_instance(self):
        child = self.sleeper(dn.notify_qml() + '.bak')
        (self.folder / 'notify.pid').write_text(f'{child.pid}\n')
        with self.assertRaises(dn.Unreachable):
            dn.instance_pid()

    def test_call_runs_quickshell_ipc_by_pid(self):
        child = self.sleeper(dn.notify_qml())
        (self.folder / 'notify.pid').write_text(f'{child.pid}\nnotifications\n')
        seen = []

        def run(argv, **kw):
            seen.append((argv, kw.get('timeout')))
            return subprocess.CompletedProcess(argv, 0, 'ok\n', '')
        with mock.patch.object(dn.subprocess, 'run', run):
            self.assertEqual(dn.call('invoke', 17, 'default'), 'ok')
        self.assertEqual(seen, [(['/usr/bin/quickshell', 'ipc', '--pid', str(child.pid), 'call', 'notify', 'invoke', '17', 'default'],
                                 dn.TIMEOUT)])
        self.assertNotIn('--path', seen[0][0])

    def test_a_failing_or_slow_call_is_unreachable(self):
        child = self.sleeper(dn.notify_qml())
        (self.folder / 'notify.pid').write_text(f'{child.pid}\n')
        for result in (subprocess.CompletedProcess([], 1, '', 'no instance'), subprocess.TimeoutExpired([], 3), FileNotFoundError('x')):
            with self.subTest(result=repr(result)):
                def run(argv, **kw):
                    if isinstance(result, BaseException):
                        raise result
                    return result
                with mock.patch.object(dn.subprocess, 'run', run), self.assertRaises(dn.Unreachable):
                    dn.call('snapshot')


class CommandTest(unittest.TestCase):
    """The CLI against a stand-in for goose-notify's IPC: what each command asks, and the exit status."""

    def main(self, *argv, answers=None, down=False):
        calls = []
        out, err = io.StringIO(), io.StringIO()
        answers = answers or {}

        def call(function, *args):
            calls.append((function, *args))
            if down:
                raise dn.Unreachable('goose-notify is not running')
            return answers.get(function, 'ok')
        with mock.patch.object(dn, 'call', call), contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            try:
                code = dn.main(list(argv))
            except SystemExit as exit:
                code = exit.code
        return code, calls, out.getvalue(), err.getvalue()

    def test_invoke_asks_goose_notify(self):
        self.assertEqual(self.main('invoke', '17', 'default')[:2], (0, [('invoke', 17, 'default')]))
        self.assertEqual(self.main('invoke', '17', 'app.reply')[:2], (0, [('invoke', 17, 'app.reply')]))

    def test_invoke_says_when_the_notification_can_no_longer_act(self):
        code, calls, out, err = self.main('invoke', '42', 'default', answers={'invoke': 'expired'})
        self.assertEqual(code, dn.EXPIRED)
        self.assertIn('no longer act', err)

    def test_open_asks_goose_notify_and_prints_what_it_did(self):
        for answer in ('ok', 'launched'):
            code, calls, out, err = self.main('open', '17', answers={'open': answer})
            self.assertEqual((code, calls, out.strip()), (0, [('open', 17)], answer))

    def test_open_with_no_window_and_nothing_to_start_is_exit_three(self):
        code, calls, out, err = self.main('open', '17', answers={'open': 'unresolved'})
        self.assertEqual((code, out.strip()), (dn.UNRESOLVED, 'unresolved'))

    def test_open_of_a_row_that_left_the_history_is_exit_two(self):
        code, calls, out, err = self.main('open', '42', answers={'open': 'expired'})
        self.assertEqual(code, dn.EXPIRED)
        self.assertIn('no longer in the list', err)

    def test_open_failing_is_a_failure_and_refuses_bad_ids(self):
        self.assertEqual(self.main('open', '17', answers={'open': 'weird'})[0], 1)
        for bad in ('0', 'x', '99999999999'):
            self.assertNotEqual(self.main('open', bad)[0], 0)

    def test_the_rows_keep_the_opens_mark(self):
        row = {'id': 5, 'active': False, 'app': 'Mail', 'summary': 's', 'body': '', 'icon': '', 'critical': False, 'time': 1000,
               'actions': [], 'opens': True}
        self.assertTrue(dn.clean_row(row)['opens'])
        del row['opens']
        self.assertNotIn('opens', dn.clean_row(row))

    def test_invoke_failing_is_a_failure_not_an_expiry(self):
        code, calls, out, err = self.main('invoke', '17', 'default', answers={'invoke': 'weird'})
        self.assertEqual(code, 1)
        self.assertNotIn('Traceback', err)

    def test_goose_notify_down_is_exit_one_with_a_short_message(self):
        for argv in (('invoke', '17', 'default'), ('snapshot',), ('modes',), ('toggle',), ('dismiss', '3'),
                     ('dismiss', '--all'), ('mode', 'add', 'goose-game'), ('restore',), ('seen',),
                     ('game-banners',), ('game-banners', 'on'), ('game-banners', 'toggle')):
            with self.subTest(argv=argv):
                code, calls, out, err = self.main(*argv, down=True)
                self.assertEqual(code, 1)
                self.assertIn('desktop-notifications:', err)
                self.assertNotIn('Traceback', err)
                self.assertEqual(out, '')

    def test_invoke_refuses_anything_else(self):
        for argv in (('invoke', '17'), ('invoke', '17', '$(id)'), ('invoke', '17', 'a b'), ('invoke', '17', '--', '-a'),
                     ('invoke', '0', 'default'), ('invoke', 'x', 'default'), ('invoke', '99999999999', 'default'),
                     ('invoke', '17', 'x' * 200)):
            with self.subTest(argv=argv):
                code, calls, out, err = self.main(*argv)
                self.assertNotEqual(code, 0)
                self.assertEqual(calls, [])

    def test_dismiss_one_all_or_nothing(self):
        self.assertEqual(self.main('dismiss', '8')[:2], (0, [('dismiss', 8)]))
        self.assertEqual(self.main('dismiss', '--all')[:2], (0, [('dismissAll',)]))
        self.assertEqual(self.main('dismiss')[:2], (0, []))
        self.assertNotEqual(self.main('dismiss', 'x')[0], 0)

    def test_toggle_flips_do_not_disturb(self):
        self.assertEqual(self.main('toggle', answers={'modes': '[]'})[:2], (0, [('modes',), ('mode', 'goose-dnd', 'true')]))
        self.assertEqual(self.main('toggle', answers={'modes': '["goose-dnd", "goose-game"]'})[:2],
                         (0, [('modes',), ('mode', 'goose-dnd', 'false')]))

    def test_mode_add_and_remove_only_known_names(self):
        self.assertEqual(self.main('mode', 'add', 'goose-game')[:2], (0, [('mode', 'goose-game', 'true')]))
        self.assertEqual(self.main('mode', 'remove', 'xhr1s-presentation')[:2], (0, [('mode', 'xhr1s-presentation', 'false')]))
        for argv in (('mode', 'add', 'sleep'), ('mode', 'toggle', 'goose-game'), ('mode', 'add'), ('mode',)):
            with self.subTest(argv=argv):
                code, calls, out, err = self.main(*argv)
                self.assertNotEqual(code, 0)
                self.assertEqual(calls, [])
        code, calls, out, err = self.main('mode', 'add', 'goose-dnd', answers={'mode': 'invalid'})
        self.assertEqual(code, 1)

    def test_game_banners_prints_on_or_off(self):
        code, calls, out, err = self.main('game-banners', answers={'gameBanners': 'true'})
        self.assertEqual((code, calls, out), (0, [('gameBanners',)], 'on\n'))
        code, calls, out, err = self.main('game-banners', answers={'gameBanners': 'false'})
        self.assertEqual((code, calls, out), (0, [('gameBanners',)], 'off\n'))

    def test_game_banners_on_off_and_toggle_set_it(self):
        self.assertEqual(self.main('game-banners', 'on')[:3], (0, [('setGameBanners', 'true')], ''))
        self.assertEqual(self.main('game-banners', 'off')[:3], (0, [('setGameBanners', 'false')], ''))
        self.assertEqual(self.main('game-banners', 'toggle', answers={'gameBanners': 'false'})[:3],
                         (0, [('gameBanners',), ('setGameBanners', 'true')], ''))
        self.assertEqual(self.main('game-banners', 'toggle', answers={'gameBanners': 'true'})[:3],
                         (0, [('gameBanners',), ('setGameBanners', 'false')], ''))

    def test_game_banners_refuses_anything_else_and_a_service_that_does_not_make_sense(self):
        for argv in (('game-banners', 'maybe'), ('game-banners', 'on', 'off'), ('game-banners', '--now'), ('game-banners', 'ON')):
            with self.subTest(argv=argv):
                code, calls, out, err = self.main(*argv)
                self.assertNotEqual(code, 0)
                self.assertEqual(calls, [])
        for argv, answers in ((('game-banners',), {'gameBanners': 'maybe'}), (('game-banners', 'toggle'), {'gameBanners': ''}),
                              (('game-banners', 'on'), {'setGameBanners': 'invalid'})):
            with self.subTest(argv=argv):
                code, calls, out, err = self.main(*argv, answers=answers)
                self.assertEqual((code, out), (1, ''))
                self.assertIn('desktop-notifications:', err)
                self.assertNotIn('Traceback', err)

    def test_the_help_names_game_banners(self):
        self.assertIn('game-banners', dn.__doc__)
        self.assertIn('game-banners', dn.parser().format_help())

    def test_restore_seen_and_snapshot_modes_print(self):
        self.assertEqual(self.main('restore')[:2], (0, [('restore',)]))
        self.assertEqual(self.main('seen')[:2], (0, [('seen',)]))
        code, calls, out, err = self.main('snapshot', answers={'snapshot': json.dumps([row(2, image='file:///x.png'), row(1)])})
        self.assertEqual((code, [r['id'] for r in json.loads(out)]), (0, [2, 1]))
        code, calls, out, err = self.main('modes', answers={'modes': '["goose-game"]'})
        self.assertEqual((code, json.loads(out)), (0, ['goose-game']))

    def test_arrived_is_the_old_hook_and_does_nothing(self):
        self.assertEqual(self.main('arrived', '42')[:2], (0, []))
        self.assertEqual(self.main('arrived')[:2], (0, []))


if __name__ == '__main__':
    unittest.main()
