"""The power, presentation, dock, window-layout and capture menus on the resident palette: what each
asks goose-pick for (title, status line, header glyph, row icons and notes, the current value, the
Enter verb), what each does with the answer (a row's index or text, a cancel, typed text that is no
row) and what fuzzel gets when no palette is running. Every glyph must be one of the kit's.

Nothing reaches the desktop: the real goose-pick talks to a fake palette socket (a thread in this
process) in a temporary runtime folder, fuzzel is a recording stand-in, the compositor, systemd,
logind, PipeWire and every file the tools would change are stubbed or temporary.

    python3 -m unittest discover -s tests          # from the repo root
"""
import contextlib
import fcntl
import importlib.machinery
import importlib.util
import io
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import types
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
BIN = ROOT / 'home/.local/bin'
GOOSE_PICK = BIN / 'goose-pick'
LUCIDE = ROOT / 'home/.local/lib/goose-style/lucide.py'


def load(name, path):
    loader = importlib.machinery.SourceFileLoader(name, str(path))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


def kit_glyphs():
    """The glyph names the kit's icon set has (what the palette can draw; anything else shows as an app window)."""
    keep, sys.dont_write_bytecode = sys.dont_write_bytecode, True
    try:
        return load('lucide_under_test', LUCIDE).CANONICAL
    finally:
        sys.dont_write_bytecode = keep


KIT = kit_glyphs()
power = load('desktop_power_under_test', BIN / 'desktop-power')
presentation = load('desktop_presentation_under_test', BIN / 'desktop-presentation')
dock = load('desktop_dock_under_test', BIN / 'desktop-dock')
capture = load('desktop_capture_under_test', BIN / 'desktop-capture')

# Stands in for /usr/bin/fuzzel: records its argv and stdin, then answers as told.
FAKE_FUZZEL = '''#!/usr/bin/python3 -I
import json, os, signal, sys
data = sys.stdin.buffer.read()
with open(os.environ['FAKE_FUZZEL_RECORD'], 'w') as out:
    json.dump({'argv': sys.argv[1:], 'stdin': data.decode('utf-8', 'surrogateescape')}, out)
if os.environ.get('FAKE_FUZZEL_SIGNAL'):
    os.kill(os.getpid(), signal.SIGTERM)       # an outside click: desktop-popup-dismiss ends fuzzel
sys.stdout.write(os.environ.get('FAKE_FUZZEL_OUT', ''))
sys.exit(int(os.environ.get('FAKE_FUZZEL_STATUS', '0')))
'''
# Stands in for hyprctl: records what it was asked, never reaches a compositor.
FAKE_HYPRCTL = '''#!/bin/sh
printf '%s\\n' "$*" >> "$FAKE_HYPRCTL_RECORD"
'''


class Palette:
    """The resident palette's socket: records each pick request and answers with the next scripted
    answer (an index, the typed text as ('text', s), or 'cancel'); a cancel once the script has run out."""

    def __init__(self, path, answers):
        self.path, self.answers, self.requests = path, list(answers), []
        self.server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.server.bind(str(path))
        self.server.listen(8)
        self.thread = threading.Thread(target=self.serve, daemon=True)
        self.thread.start()

    def serve(self):
        while True:
            try:
                connection, _ = self.server.accept()
            except OSError:
                return
            with connection, connection.makefile('rb') as stream:
                line = stream.readline()
                if not line:
                    continue
                self.requests.append(json.loads(line))
                answer = self.answers.pop(0) if self.answers else 'cancel'
                if answer == 'cancel':
                    reply = {'cancel': True}
                elif isinstance(answer, tuple):
                    reply = {'text': answer[1]}
                else:
                    reply = {'index': answer}
                connection.sendall(b'{"ack":true}\n' + json.dumps(reply).encode() + b'\n')

    def close(self):
        if self.server.fileno() < 0:
            return                                  # closed already
        self.server.shutdown(socket.SHUT_RDWR)      # wakes the accept (close alone does not)
        self.server.close()
        self.thread.join(5)
        os.unlink(self.path)


class Case(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.folder = Path(self.tmp.name)
        self.fuzzel = self.folder / 'fuzzel'
        self.fuzzel.write_text(FAKE_FUZZEL)
        self.fuzzel.chmod(0o755)
        self.fuzzel_record = self.folder / 'fuzzel.json'
        self.socket = self.folder / 'palette.sock'
        self.palette = None
        self.addCleanup(lambda: self.palette and self.palette.close())
        # A private runtime folder and socket, a fake fuzzel and no display: nothing can reach the session.
        environment = mock.patch.dict(os.environ, {
            'XDG_RUNTIME_DIR': str(self.folder), 'GOOSE_PICK_SOCKET': str(self.socket),
            'GOOSE_PICK_FUZZEL': str(self.fuzzel), 'FAKE_FUZZEL_RECORD': str(self.fuzzel_record),
            'HOME': str(self.folder)})
        environment.start()
        self.addCleanup(environment.stop)
        for name in ('WAYLAND_DISPLAY', 'DISPLAY', 'HYPRLAND_INSTANCE_SIGNATURE', 'DBUS_SESSION_BUS_ADDRESS'):
            os.environ.pop(name, None)
        # The repo's goose-pick, never the installed one.
        for module, value in ((power, str(GOOSE_PICK)), (presentation, str(GOOSE_PICK)),
                              (dock, str(GOOSE_PICK)), (capture, GOOSE_PICK)):
            patcher = mock.patch.object(module, 'GOOSE_PICK', value)
            patcher.start()
            self.addCleanup(patcher.stop)

    def answers(self, *answers):
        """A new palette (the one before it closes) that answers each menu in turn; the requests it got
        are in self.palette.requests."""
        if self.palette:
            self.palette.close()
        self.palette = Palette(self.socket, answers)
        return self.palette

    def patch(self, module, name, *args, **kwargs):
        patcher = mock.patch.object(module, name, *args, **kwargs)
        value = patcher.start()
        self.addCleanup(patcher.stop)
        return value

    def requests(self):
        return self.palette.requests

    def check_look(self, request):
        """What every menu on the palette shares: a pick, glyphs from the kit and icons on all rows or none."""
        self.assertEqual((request['v'], request['op']), (1, 'pick'))
        self.assertIn(request['icon'], KIT)
        icons = [row.get('icon') for row in request['rows']]
        self.assertTrue(all(icons) or not any(icons), f'icons on all rows or none: {icons}')
        for icon in filter(None, icons):
            self.assertIn(icon, KIT, 'a glyph the kit has')

    def fuzzel_asked(self):
        return json.loads(self.fuzzel_record.read_text())


class PowerMenuTest(Case):
    def setUp(self):
        super().setUp()
        self.patch(power, 'unit_state', return_value='inactive')
        self.patch(power, 'capability', side_effect=lambda action: 'no' if action == 'hibernate' else 'yes')
        self.patch(power, 'battery_summary', return_value='AC · 100% · full')
        self.performed = self.patch(power, 'perform')

    def test_the_menu_on_the_palette(self):
        self.answers('cancel')
        power.menu()
        request, = self.requests()
        self.check_look(request)
        # The battery summary is a status line: the footer, under a plain title; Enter has no single verb.
        self.assertEqual((request['title'], request['message'], request['icon'], request['text'], request['verb']),
                         ('Power', 'AC · 100% · full', 'power', 'none', ''))
        self.assertEqual(request['rows'], [
            {'title': 'Lock screen', 'icon': 'lock-keyhole'},
            {'title': 'Keep awake until logout', 'icon': 'coffee'},
            {'title': 'Sleep', 'icon': 'moon'},
            {'title': 'Hibernate', 'subtitle': 'unavailable', 'icon': 'archive'},
            {'title': 'Restart', 'icon': 'refresh-cw'},
            {'title': 'Shut down', 'icon': 'power'}])
        self.assertEqual(len({row['icon'] for row in request['rows']}), 6, 'one glyph for each row')
        self.performed.assert_not_called()

    def test_keep_awake_reads_as_turning_it_off_while_it_is_on(self):
        power.unit_state.return_value = 'active'
        self.answers('cancel')
        power.menu()
        self.assertEqual(self.requests()[0]['rows'][1], {'title': 'Turn keep-awake off', 'icon': 'coffee'})

    def test_each_row_performs_its_action(self):
        self.answers(0, 1, 2, 3, 4, 5)
        for _ in range(6):
            power.menu()
        self.assertEqual([call.args[0] for call in self.performed.call_args_list],
                         ['lock', 'keep-awake-toggle', 'suspend', 'hibernate', 'reboot', 'poweroff'])

    def test_cancel_and_a_closed_palette_do_nothing(self):
        self.answers('cancel')
        power.menu()
        self.performed.assert_not_called()

    def test_an_answer_that_is_no_row_does_nothing(self):
        self.answers(('text', '2'))          # typed digits: the palette's rows are the only answers
        power.menu()
        self.performed.assert_not_called()

    def test_a_click_away_in_fuzzel_cancels(self):
        os.environ['FAKE_FUZZEL_SIGNAL'] = '1'          # goose-pick, as fuzzel, ends with SIGTERM
        power.menu()
        self.performed.assert_not_called()

    def test_fuzzel_gets_the_same_menu_when_no_palette_runs(self):
        os.environ['FAKE_FUZZEL_OUT'] = '2\n'
        power.menu()
        self.performed.assert_called_once_with('suspend')
        asked = self.fuzzel_asked()
        self.assertEqual(asked['argv'], ['--dmenu', '--index', '--only-match', '--log-level=none', '--log-no-syslog',
                                         '--layer=overlay', '--width=70', '--lines=10', '--prompt=Power: ',
                                         '--mesg=AC · 100% · full'])
        self.assertEqual(asked['stdin'].splitlines()[3], 'Hibernate · unavailable\0icon\x1farchive')


class PowerConfirmTest(Case):
    def setUp(self):
        super().setUp()
        self.states = {power.UNIT: 'inactive', 'hypridle.service': 'active'}
        self.patch(power, 'unit_state', side_effect=lambda name=power.UNIT: self.states[name])
        self.patch(power, 'capability', return_value='yes')
        self.ran = []
        self.patch(power, 'run', side_effect=lambda argv, **kwargs: self.ran.append(argv))

    def test_cancel_comes_first_and_nothing_runs_unless_the_action_is_chosen(self):
        for action, question, glyph in (('suspend', 'Put this computer to sleep?', 'moon'),
                                        ('hibernate', 'Hibernate this computer?', 'archive'),
                                        ('reboot', 'Restart this computer?', 'refresh-cw'),
                                        ('poweroff', 'Shut this computer down?', 'power')):
            with self.subTest(action=action):
                self.answers(0)                                  # Cancel
                power.power(action)
                request, = self.requests()
                self.check_look(request)
                self.assertEqual(request['title'], question)
                self.assertEqual(request['rows'], [{'title': 'Cancel', 'icon': 'x'},
                                                   {'title': power.POWER_ACTIONS[action] + ' now', 'icon': glyph}])
                self.assertEqual((request['icon'], request['text']), (glyph, 'none'))
                self.assertEqual(request['verb'], '', 'Enter is Cancel or the action by the row: no verb')
                self.assertEqual(self.ran, [])

    def test_the_consequence_is_the_footer(self):
        for action, expected in (('suspend', 'Your session will lock first.'),
                                 ('reboot', 'Save your work before continuing.')):
            with self.subTest(action=action):
                self.answers('cancel')
                power.power(action)
                self.assertEqual(self.requests()[0]['message'], expected)

    def test_keep_awake_is_named_when_sleeping_turns_it_off(self):
        self.states[power.UNIT] = 'active'
        self.answers('cancel')
        power.power('hibernate')
        self.assertEqual(self.requests()[0]['message'], 'Keep-awake will be turned off. Your session will lock first.')

    def test_choosing_the_action_asks_systemd_to_check_inhibitors(self):
        self.answers(1)
        power.power('reboot')
        self.assertEqual(self.ran, [[power.SYSTEMCTL, '--check-inhibitors=yes', 'reboot']])

    def test_sleeping_stops_keep_awake_first(self):
        self.states[power.UNIT] = 'active'
        stops = []

        def run(argv, **kwargs):
            self.ran.append(argv)
            if argv[1:3] == ['--user', 'stop']:
                self.states[power.UNIT] = 'inactive'
                stops.append(argv)

        power.run.side_effect = run
        self.answers(1)
        power.power('suspend')
        self.assertEqual(self.ran, [[power.SYSTEMCTL, '--user', 'stop', power.UNIT],
                                    [power.SYSTEMCTL, '--check-inhibitors=yes', 'suspend']])

    def test_escape_and_the_wrong_row_never_confirm(self):
        self.answers('cancel', ('text', '1'))
        power.power('poweroff')
        power.power('poweroff')
        self.assertEqual(self.ran, [])

    def test_fuzzel_confirmation_when_no_palette_runs(self):
        os.environ['FAKE_FUZZEL_OUT'] = '0\n'
        power.power('suspend')
        self.assertEqual(self.ran, [])
        asked = self.fuzzel_asked()
        self.assertIn('--prompt=Put this computer to sleep? ', asked['argv'])
        self.assertIn('--mesg=Your session will lock first.', asked['argv'])
        self.assertEqual(asked['stdin'], 'Cancel\0icon\x1fx\nSleep now\0icon\x1fmoon\n')
        self.assertFalse([arg for arg in asked['argv'] if arg.startswith('--goose-')])

    def test_a_click_away_in_fuzzel_never_confirms(self):
        os.environ['FAKE_FUZZEL_SIGNAL'] = '1'
        power.power('poweroff')
        self.assertEqual(self.ran, [])

    def test_icons_must_match_the_rows(self):
        with self.assertRaises(power.PowerError):
            power.pick(['a', 'b'], 'x', icons=['moon'])


class PowerLockTest(Case):
    """Lock screen: desktop-lock, unless the session is locked already: GoOSe's lock file held."""
    def setUp(self):
        super().setUp()
        self.popen = self.patch(power.subprocess, 'Popen')
        self.popen.return_value.wait.return_value = 0

    def test_it_starts_desktop_lock_in_the_background(self):
        power.lock()
        self.assertEqual(self.popen.call_args.args[0], [power.DESKTOP_LOCK, '--background'])
        self.assertTrue(self.popen.call_args.kwargs['start_new_session'])

    def test_a_failed_start_is_an_error(self):
        self.popen.return_value.wait.return_value = 1
        with self.assertRaises(power.PowerError):
            power.lock()
        self.popen.side_effect = OSError('missing')
        with self.assertRaises(power.PowerError):
            power.lock()

    def test_the_held_lock_file_is_not_locked_over(self):
        self.assertFalse(power.goose_lock_held())
        lock_dir = self.folder / 'goose-lock'
        lock_dir.mkdir()
        fd = os.open(lock_dir / 'lock', os.O_CREAT | os.O_RDWR, 0o600)
        self.addCleanup(lambda: fd >= 0 and os.close(fd))
        self.assertFalse(power.goose_lock_held(), 'a file nobody holds is no lock')
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        self.assertTrue(power.goose_lock_held())
        power.lock()
        self.popen.assert_not_called()


class PresentationMenuTest(Case):
    def state(self, mode='auto', active=False, reason='Ready for recording / sharing'):
        return {'mode': mode, 'active': active, 'reason': reason}

    def setUp(self):
        super().setUp()
        self.reconcile = self.patch(presentation, 'reconcile', return_value=self.state())
        self.notifications = self.patch(presentation, 'notifications', return_value=True)

    def test_the_menu_on_the_palette(self):
        self.answers('cancel')
        presentation.menu()
        request, = self.requests()
        self.check_look(request)
        self.assertEqual((request['title'], request['icon'], request['text'], request['verb']),
                         ('Presentation', 'presentation', 'none', ''))
        self.assertEqual(request['message'], 'Presentation off · Ready for recording / sharing')
        self.assertEqual(request['rows'], [
            {'title': 'Automatic', 'subtitle': 'recording and detected screen sharing', 'icon': 'zap'},
            {'title': 'Presentation on', 'icon': 'presentation'},
            {'title': 'Presentation off', 'subtitle': 'override automatic mode', 'icon': 'circle-stop'},
            {'title': 'Show last saved notification', 'icon': 'bell'}])
        self.assertEqual(self.reconcile.call_count, 1, 'a cancel changes nothing')

    def test_the_mode_in_force_is_the_choosers_current_value(self):
        for mode, active, reason, index in (('auto', False, 'Ready for recording / sharing', 0),
                                            ('on', True, 'Manual', 1), ('off', False, 'Manually disabled', 2),
                                            ('auto', True, 'Recording and screen sharing', 0)):
            with self.subTest(mode=mode, active=active):
                self.reconcile.return_value = self.state(mode, active, reason)
                self.answers('cancel')
                presentation.menu()
                request = self.requests()[0]
                self.assertEqual(request['selected'], index)
                self.assertEqual(request['message'],
                                 ('Presentation on · ' if active else 'Presentation off · ') + reason)

    def test_an_unknown_mode_marks_no_row(self):
        self.reconcile.return_value = self.state(mode='surprise')
        self.answers('cancel')
        presentation.menu()
        self.assertNotIn('selected', self.requests()[0])

    def test_the_first_three_rows_set_the_mode(self):
        self.answers(0, 1, 2)
        for mode in ('auto', 'on', 'off'):
            self.reconcile.reset_mock()
            presentation.menu()
            change = self.reconcile.call_args_list[1].args[0]
            control = {'mode': 'other', 'kept': 1}
            change(control)
            self.assertEqual(control, {'mode': mode, 'kept': 1})
        self.notifications.assert_not_called()

    def test_the_last_row_restores_the_last_notification_unless_presenting(self):
        self.answers(3, 3)
        presentation.menu()
        self.notifications.assert_called_once_with('restore')
        self.reconcile.side_effect = [self.state(), self.state('on', True, 'Manual')]
        with self.assertRaises(presentation.PresentationError):
            presentation.menu()                    # a presentation began while the menu was open
        self.notifications.assert_called_once_with('restore')

    def test_cancel_and_typed_text_change_nothing(self):
        self.answers('cancel', ('text', '1'))
        presentation.menu()
        presentation.menu()
        self.assertEqual(self.reconcile.call_count, 2)
        self.notifications.assert_not_called()

    def test_a_click_away_in_fuzzel_changes_nothing(self):
        os.environ['FAKE_FUZZEL_SIGNAL'] = '1'
        presentation.menu()
        self.assertEqual(self.reconcile.call_count, 1)
        self.notifications.assert_not_called()

    def test_the_status_command_says_what_the_menu_says(self):
        self.assertEqual(presentation.describe(self.state('on', True, 'Manual')), 'Presentation on · Manual')
        self.assertEqual(presentation.describe(self.state()), 'Presentation off · Ready for recording / sharing')

    def test_fuzzel_gets_the_same_menu_when_no_palette_runs(self):
        os.environ['FAKE_FUZZEL_OUT'] = '1\n'
        presentation.menu()
        change = self.reconcile.call_args_list[1].args[0]
        control = {}
        change(control)
        self.assertEqual(control, {'mode': 'on'})
        asked = self.fuzzel_asked()
        self.assertEqual(asked['argv'], ['--dmenu', '--index', '--only-match', '--log-level=none', '--log-no-syslog',
                                         '--width=66', '--lines=4', '--prompt=Presentation: ',
                                         '--mesg=Presentation off · Ready for recording / sharing', '--select-index=0'])
        self.assertTrue(asked['stdin'].startswith('Automatic — recording and detected screen sharing\0icon\x1fzap\n'))


class DockMenuTest(Case):
    def setUp(self):
        super().setUp()
        self.config = self.folder / '.config/xhr1s-desktop/dock.json'

    def run_dock(self, *argv):
        with mock.patch.object(sys, 'argv', ['desktop-dock', *argv]):
            dock.main()

    def saved(self):
        return json.loads(self.config.read_text())

    def test_the_menu_on_the_palette(self):
        self.answers('cancel')
        self.run_dock()
        request, = self.requests()
        self.check_look(request)
        self.assertEqual((request['title'], request['icon'], request['text'], request['verb']),
                         ('Dock visibility', 'eye', 'none', ''))
        self.assertEqual(request['rows'], [
            {'title': 'Smart hide', 'subtitle': 'reveal each section at the bottom edge', 'icon': 'eye-off'},
            {'title': 'Always visible', 'subtitle': 'reserve space below maximized apps', 'icon': 'eye'}])
        self.assertFalse(self.config.exists(), 'a cancel saves nothing')

    def test_the_saved_policy_is_the_current_value(self):
        self.config.parent.mkdir(parents=True)
        for text, expected in (('{"mode": "always"}', 1), ('{"mode": "smart"}', 0), ('{}', 0), ('{"mode": 3}', 0),
                               ('not json', 0), ('[1, 2]', 0), ('null', 0), ('', 0), ('\udc80\n', 0)):
            with self.subTest(text=text):
                self.config.write_text(text, errors='surrogateescape')
                self.assertEqual(dock.current(), expected)
                self.answers('cancel')
                self.run_dock()
                self.assertEqual(self.requests()[0]['selected'], expected)

    def test_no_saved_policy_is_smart_hide_as_the_shell_reads_it(self):
        self.assertEqual(dock.current(), 0)
        self.answers('cancel')
        self.run_dock()
        self.assertEqual(self.requests()[0]['selected'], 0)

    def test_each_row_saves_its_policy(self):
        self.answers(1, 0)
        self.run_dock()
        self.assertEqual(self.saved(), {'mode': 'always'})
        self.run_dock()
        self.assertEqual(self.saved(), {'mode': 'smart'})

    def test_an_answer_that_is_no_row_saves_nothing(self):
        self.answers(('text', '1'))
        self.run_dock()
        self.assertFalse(self.config.exists())

    def test_a_click_away_in_fuzzel_saves_nothing(self):
        os.environ['FAKE_FUZZEL_SIGNAL'] = '1'
        self.run_dock()
        self.assertFalse(self.config.exists())

    def test_the_policy_commands_never_open_the_menu(self):
        self.answers()
        self.run_dock('always')
        self.assertEqual(self.saved(), {'mode': 'always'})
        self.run_dock('smart')
        self.assertEqual(self.saved(), {'mode': 'smart'})
        self.assertEqual(self.requests(), [])

    def test_fuzzel_gets_the_same_menu_when_no_palette_runs(self):
        os.environ['FAKE_FUZZEL_OUT'] = '1\n'
        self.run_dock()
        self.assertEqual(self.saved(), {'mode': 'always'})
        asked = self.fuzzel_asked()
        # fuzzel's cursor starts on the saved policy too (it has no check to show).
        self.assertEqual(asked['argv'], ['--dmenu', '--index', '--only-match', '--cache=/dev/null',
                                         '--prompt=Dock visibility  /  ', '--width=62', '--lines=2', '--select-index=0'])
        self.assertEqual(asked['stdin'], 'Smart hide · reveal each section at the bottom edge\0icon\x1feye-off\n'
                                         'Always visible · reserve space below maximized apps\0icon\x1feye\n')


ZONES = ['left', 'right', 'top', 'bottom', 'top_left', 'top_right', 'bottom_left', 'bottom_right', 'center']


class WindowLayoutMenuTest(Case):
    """desktop-window-layout (a shell script) as Super+Z runs it: the real script and the real goose-pick,
    with a recording hyprctl on PATH and a temporary home."""

    def setUp(self):
        super().setUp()
        bin_folder = self.folder / '.local/bin'
        bin_folder.mkdir(parents=True)
        (bin_folder / 'goose-pick').symlink_to(GOOSE_PICK)
        self.hyprctl = self.folder / 'bin'
        self.hyprctl.mkdir()
        (self.hyprctl / 'hyprctl').write_text(FAKE_HYPRCTL)
        (self.hyprctl / 'hyprctl').chmod(0o755)
        self.record = self.folder / 'hyprctl.log'
        os.environ['FAKE_HYPRCTL_RECORD'] = str(self.record)

    def script(self):
        environment = dict(os.environ, PATH=f'{self.hyprctl}:/usr/bin:/bin')
        return subprocess.run([str(BIN / 'desktop-window-layout')], env=environment, capture_output=True,
                              text=True, timeout=30)

    def snapped(self):
        return self.record.read_text().splitlines() if self.record.exists() else []

    def test_the_menu_on_the_palette(self):
        self.answers('cancel')
        self.assertEqual(self.script().returncode, 0)
        request, = self.requests()
        self.check_look(request)
        self.assertEqual((request['title'], request['icon'], request['text'], request['verb']),
                         ('Window layout', 'columns-2', 'none', 'Place'))
        self.assertEqual([row['title'] for row in request['rows']],
                         ['Left half', 'Right half', 'Top half', 'Bottom half', 'Top left quarter', 'Top right quarter',
                          'Bottom left quarter', 'Bottom right quarter', 'Center (80%)'])
        self.assertEqual([row['icon'] for row in request['rows']],
                         ['arrow-left', 'arrow-right', 'arrow-up', 'arrow-down'] + ['grid-2x2'] * 4 + ['target'])
        self.assertEqual(self.snapped(), [])

    def test_each_row_snaps_its_zone(self):
        for index, zone in enumerate(ZONES):
            with self.subTest(zone=zone):
                self.record.unlink(missing_ok=True)
                self.answers(index)
                result = self.script()
                self.assertEqual((result.returncode, result.stderr), (0, ''))
                self.assertEqual(self.snapped(), [f'eval desktop_zones.snap("{zone}")'])

    def test_cancel_changes_nothing(self):
        self.answers('cancel')
        self.assertEqual((self.script().returncode, self.snapped()), (0, []))

    def test_typed_text_is_no_zone(self):
        self.answers(('text', 'Left half'))
        self.assertEqual((self.script().returncode, self.snapped()), (0, []))

    def test_a_click_away_in_fuzzel_changes_nothing(self):
        os.environ['FAKE_FUZZEL_SIGNAL'] = '1'
        self.assertEqual((self.script().returncode, self.snapped()), (0, []))

    def test_fuzzel_answers_by_the_rows_text_when_no_palette_runs(self):
        os.environ['FAKE_FUZZEL_OUT'] = 'Bottom right quarter\n'
        self.assertEqual(self.script().returncode, 0)
        self.assertEqual(self.snapped(), ['eval desktop_zones.snap("bottom_right")'])
        asked = self.fuzzel_asked()
        self.assertEqual(asked['argv'], ['--dmenu', '--only-match', '--prompt=Window layout: '])
        self.assertEqual(asked['stdin'].splitlines()[0], 'Left half\0icon\x1farrow-left')
        os.environ['FAKE_FUZZEL_OUT'] = 'something else\n'
        self.record.unlink()
        self.assertEqual(self.script().returncode, 0)
        self.assertEqual(self.snapped(), [])
        os.environ['FAKE_FUZZEL_STATUS'] = '2'              # cancelled in fuzzel
        os.environ['FAKE_FUZZEL_OUT'] = ''
        self.assertEqual(self.script().returncode, 0)
        self.assertEqual(self.snapped(), [])


class CaptureMenusTest(Case):
    def setUp(self):
        super().setUp()
        self.patch(capture, 'recording_state', return_value=False)
        self.patch(capture, 'replay_unit_state', return_value=False)
        # A private runtime folder; the share sheet and the camera bubble are not installed unless a test
        # installs them (stand-ins that record their argv), so nothing here depends on the live desktop.
        runtime = self.folder / 'capture-runtime'
        runtime.mkdir(mode=0o700)
        self.patch(capture, 'RUNTIME', runtime)
        self.patch(capture, 'SHARE', self.folder / 'desktop-share')
        self.patch(capture, 'WEBCAM', self.folder / 'desktop-webcam')
        self.patch(capture, 'WEBCAM_STATUS', self.folder / 'webcam-status.json')
        self.patch(capture, 'REPLAY_SETTINGS', self.folder / 'replay-settings.json')

    def install(self, name, status=0):
        """A stand-in for desktop-share or desktop-webcam that records how it was run."""
        record = self.folder / (name + '.calls')
        tool = self.folder / name
        tool.write_text('#!/bin/sh\nprintf "%s\\n" "$*" >> ' + str(record) + '\nexit ' + str(status) + '\n')
        tool.chmod(0o755)
        return record

    def test_choose_asks_for_a_row_only(self):
        self.answers(1)
        self.assertEqual(capture.choose(['a', 'b', 'c'], 'Capture: ', icons=['x', 'x', 'x']), 1)
        request, = self.requests()
        self.assertEqual((request['title'], request['text'], request['icon'], request['verb']),
                         ('Capture', 'none', 'camera', ''))

    def test_choose_answers_none_for_a_cancel_and_for_anything_but_a_row(self):
        # Typed digits are no index (the old menu read them as one), nor is an index past the rows.
        for answer in ('cancel', ('text', '2'), 7):
            with self.subTest(answer=answer):
                self.answers(answer)
                self.assertIsNone(capture.choose(['a', 'b', 'c'], 'Capture: '))

    def test_choose_passes_the_header_glyph_the_notes_and_the_current_row(self):
        self.answers('cancel')
        capture.choose(['a: 1', 'b: 2'], 'Pick: ', icons=['mic', 'mic'], glyph='mic', meta=': ', current=1)
        request, = self.requests()
        self.assertEqual((request['icon'], request['selected']), ('mic', 1))
        self.assertEqual(request['rows'], [{'title': 'a', 'subtitle': '1', 'icon': 'mic'},
                                           {'title': 'b', 'subtitle': '2', 'icon': 'mic'}])
        self.answers('cancel')
        capture.choose(['a', 'b'], 'Pick: ', current=0)
        self.assertEqual(self.requests()[0]['selected'], 0)

    def test_a_click_away_in_fuzzel_is_a_cancel(self):
        os.environ['FAKE_FUZZEL_SIGNAL'] = '1'
        self.assertIsNone(capture.choose(['a', 'b'], 'Capture: '))

    def test_choose_marks_no_row_without_a_current_value(self):
        self.answers('cancel')
        capture.choose(['a', 'b'], 'Pick: ')
        self.assertNotIn('selected', self.requests()[0])

    def test_icons_must_match_the_rows(self):
        with self.assertRaises(capture.CaptureError):
            capture.choose(['a', 'b'], 'x', icons=['mic'])

    def test_the_capture_menu(self):
        self.answers('cancel')
        capture.capture_menu()
        request, = self.requests()
        self.check_look(request)
        self.assertEqual((request['title'], request['icon'], request['text'], request['verb']),
                         ('Capture', 'camera', 'none', ''))
        # Without the share sheet and the camera bubble installed, their rows don't show.
        self.assertEqual(request['rows'], [
            {'title': 'Screenshot selected region', 'icon': 'square-dashed'},
            {'title': 'Screenshot full desktop', 'icon': 'monitor'},
            {'title': 'Record selected region', 'icon': 'video'},
            {'title': 'Record screen', 'icon': 'monitor'},
            {'title': 'Instant replay…', 'icon': 'rotate-ccw-clock'},
            {'title': 'Recording settings', 'icon': 'sliders-horizontal'}])
        capture.recording_state.return_value = True
        self.answers('cancel')
        capture.capture_menu()
        self.check_look(self.requests()[0])
        # While it records, one row stops it (no second way to start one).
        self.assertEqual([row['title'] for row in self.requests()[0]['rows']][:4],
                         ['Screenshot selected region', 'Screenshot full desktop', 'Stop recording', 'Instant replay…'])
        self.assertEqual(self.requests()[0]['rows'][2], {'title': 'Stop recording', 'icon': 'circle-stop'})

    def test_the_capture_menu_with_the_share_sheet_and_the_camera_bubble(self):
        self.install('desktop-share')
        self.install('desktop-webcam')
        self.answers('cancel')
        capture.capture_menu()
        request, = self.requests()
        self.check_look(request)
        self.assertEqual(request['rows'][4:], [
            {'title': 'Instant replay…', 'icon': 'rotate-ccw-clock'},
            {'title': 'Camera bubble', 'icon': 'webcam'},
            {'title': 'Share last capture', 'icon': 'share-2'},
            {'title': 'Recording settings', 'icon': 'sliders-horizontal'}])

    def test_the_capture_menu_says_what_is_on(self):
        self.install('desktop-webcam')
        (self.folder / 'webcam-status.json').write_text(json.dumps({'version': 1, 'visible': True}))
        (self.folder / 'webcam-status.json').chmod(0o600)
        (capture.RUNTIME / 'replay.json').write_text(json.dumps({'version': 1, 'active': True, 'phase': 'buffering'}))
        (capture.RUNTIME / 'replay.json').chmod(0o600)
        self.answers('cancel')
        capture.capture_menu()
        rows = self.requests()[0]['rows']
        self.assertEqual(rows[4], {'title': 'Instant replay…', 'subtitle': 'On', 'icon': 'rotate-ccw-clock'})
        self.assertEqual(rows[5], {'title': 'Camera bubble', 'subtitle': 'On', 'icon': 'webcam'})

    def test_the_capture_menu_rows_do_what_they_say(self):
        shots = self.patch(capture, 'screenshot')
        settings = self.patch(capture, 'config_menu')
        starts = self.patch(capture, 'start_recording')
        replays = self.patch(capture, 'replay_menu')
        self.answers(0, 1, 2, 3, 4, 5)
        for _ in range(6):
            capture.capture_menu()
        self.assertEqual([call.args for call in shots.call_args_list], [('region',), ('full',)])
        self.assertEqual([call.args for call in starts.call_args_list], [('region',), ('screen',)])
        replays.assert_called_once_with()
        settings.assert_called_once_with()

    def test_the_camera_and_share_rows_run_their_tools(self):
        share = self.install('desktop-share')
        webcam = self.install('desktop-webcam')
        self.answers(5, 6)
        capture.capture_menu()                          # Camera bubble
        capture.capture_menu()                          # Share last capture
        self.assertEqual(webcam.read_text(), 'toggle\n')
        self.assertEqual(share.read_text(), 'last\n')

    def test_stop_recording_opens_the_share_sheet_after_the_lock(self):
        capture.recording_state.return_value = True
        video = self.folder / 'Videos/Recordings/recording-x.mp4'
        video.parent.mkdir(parents=True)
        video.write_bytes(b'video')
        self.patch(capture, 'USER_HOME', self.folder)
        share = self.install('desktop-share')
        def stop(*args, **kwargs):
            # The sheet waits for the lock to be released: taking it here must still work afterwards.
            return {'phase': 'finished', 'output': str(video), 'run_id': 'a' * 32}
        self.patch(capture, 'stop_recording', side_effect=stop)
        held = []
        real_lock = capture.record_lock
        @contextlib.contextmanager
        def lock(*args):
            held.append(True)
            with real_lock(*args):
                yield
            held.append(False)
        self.patch(capture, 'record_lock', lock)
        notes = self.patch(capture, 'notify')
        self.answers(2)                                 # Stop recording
        capture.capture_menu()
        self.assertEqual(held, [True, False])
        self.assertEqual(share.read_text(), '--kind recording ' + str(video) + '\n')
        notes.assert_not_called()

    def test_a_stop_without_the_share_sheet_says_where_the_video_is(self):
        capture.recording_state.return_value = True
        video = self.folder / 'Videos/Recordings/recording-x.mp4'
        video.parent.mkdir(parents=True)
        video.write_bytes(b'video')
        self.patch(capture, 'USER_HOME', self.folder)
        self.patch(capture, 'stop_recording', return_value={'phase': 'finished', 'output': str(video)})
        notes = self.patch(capture, 'notify')
        self.answers(2)
        capture.capture_menu()
        notes.assert_called_once_with('Recording saved: ' + str(video), recording=True)

    def only_the_menu_ran(self, run):
        """The tools screenshot_actions starts (zenity, wl-copy, Satty) were not: only goose-pick was."""
        self.assertEqual([call.args[0][0] for call in run.call_args_list], [str(GOOSE_PICK)] * len(run.call_args_list))

    def test_the_screenshot_menu(self):
        self.answers('cancel')
        save = self.patch(capture, 'save_screenshot')
        run = self.patch(capture, 'run', wraps=capture.run)
        capture.screenshot_actions(Path('/nonexistent/shot.png'))
        request, = self.requests()
        self.check_look(request)
        self.assertEqual((request['title'], request['icon'], request['text'], request['verb']),
                         ('Screenshot', 'camera', 'none', ''))
        self.assertEqual([(row['title'], row['icon']) for row in request['rows']], [
            ('Save to ~/Pictures/Screenshots', 'save'), ('Save to folder…', 'folder-open'),
            ('Copy to clipboard', 'copy'), ('Edit in Satty', 'pencil'), ('Discard', 'trash')])
        save.assert_not_called()
        self.only_the_menu_ran(run)

    def test_the_screenshot_menu_shares_when_the_share_sheet_is_installed(self):
        share = self.install('desktop-share')
        save = self.patch(capture, 'save_screenshot', return_value=Path('/pictures/shot.png'))
        notes = self.patch(capture, 'notify')
        self.answers('cancel', 4)
        capture.screenshot_actions(Path('/nonexistent/shot.png'))
        request = self.requests()[0]
        self.check_look(request)
        self.assertEqual([(row['title'], row['icon']) for row in request['rows']], [
            ('Save to ~/Pictures/Screenshots', 'save'), ('Save to folder…', 'folder-open'),
            ('Copy to clipboard', 'copy'), ('Edit in Satty', 'pencil'), ('Share…', 'share-2'), ('Discard', 'trash')])
        save.assert_not_called()
        with contextlib.redirect_stdout(io.StringIO()) as out:
            capture.screenshot_actions(Path('/nonexistent/shot.png'))      # Share…
        # Saved first (the region's image is a temp file that goes), then the sheet gets the saved file.
        save.assert_called_once_with(Path('/nonexistent/shot.png'), None)
        self.assertEqual(share.read_text(), '--kind screenshot /pictures/shot.png\n')
        self.assertEqual(out.getvalue(), '/pictures/shot.png\n')
        notes.assert_not_called()

    def test_a_sheet_that_fails_still_says_where_the_screenshot_is(self):
        self.install('desktop-share', status=1)
        self.patch(capture, 'save_screenshot', return_value=Path('/pictures/shot.png'))
        notes = self.patch(capture, 'notify')
        self.answers(4)
        with contextlib.redirect_stdout(io.StringIO()):
            capture.screenshot_actions(Path('/nonexistent/shot.png'))
        notes.assert_called_once_with('Saved: /pictures/shot.png')

    def test_discard_is_last_with_the_share_row_too(self):
        self.install('desktop-share')
        save = self.patch(capture, 'save_screenshot')
        self.answers(5)
        capture.screenshot_actions(Path('/nonexistent/shot.png'))
        save.assert_not_called()

    def test_discard_and_typed_digits_leave_the_screenshot_alone(self):
        save = self.patch(capture, 'save_screenshot')
        run = self.patch(capture, 'run', wraps=capture.run)
        self.answers(4, ('text', '0'))
        capture.screenshot_actions(Path('/nonexistent/shot.png'))
        capture.screenshot_actions(Path('/nonexistent/shot.png'))
        save.assert_not_called()
        self.assertEqual(run.call_count, 2)
        self.only_the_menu_ran(run)

    def test_saving_still_saves(self):
        save = self.patch(capture, 'save_screenshot', return_value=Path('/pictures/shot.png'))
        self.patch(capture, 'notify')
        self.answers(0)
        with contextlib.redirect_stdout(io.StringIO()) as out:
            capture.screenshot_actions(Path('/nonexistent/shot.png'))
        save.assert_called_once_with(Path('/nonexistent/shot.png'), None)
        self.assertEqual(out.getvalue(), '/pictures/shot.png\n')

    def settings(self, **config):
        saved = []
        state = {'version': 1, 'audio': 'none', 'system_source': 'default', 'microphone_source': 'default', **config}
        self.patch(capture, 'load_config', side_effect=lambda: dict(state))
        self.patch(capture, 'save_config', side_effect=lambda value: saved.append(dict(value)))
        return saved

    def test_the_recording_settings_menu_shows_name_and_value(self):
        self.settings(audio='both', system_source='alsa_output.speakers.monitor')
        self.answers(4)
        capture.config_menu()
        request, = self.requests()
        self.check_look(request)
        self.assertEqual((request['title'], request['icon'], request['text'], request['verb']),
                         ('Recording settings', 'video', 'none', ''))
        # One glyph per setting, the one its chooser leads with; never Live talk's audio-lines.
        self.assertEqual(request['rows'], [
            {'title': 'Audio', 'subtitle': 'System sound + microphone', 'icon': 'volume-2'},
            {'title': 'System source', 'subtitle': 'alsa_output.speakers.monitor', 'icon': 'headphones'},
            {'title': 'Microphone source', 'subtitle': 'default', 'icon': 'mic'},
            {'title': 'Recorder', 'subtitle': 'Automatic', 'icon': 'film'},
            {'title': 'Done', 'icon': 'check'}])

    def test_the_recorder_chooser_marks_the_saved_one_and_saves_the_new_one(self):
        saved = self.settings(version=2, engine='auto')
        self.answers(3, 2, 4)                   # Recorder, wf-recorder, Done
        capture.config_menu()
        chooser = self.requests()[1]
        self.check_look(chooser)
        self.assertEqual((chooser['title'], chooser['icon'], chooser['selected']), ('Recorder', 'film', 0))
        self.assertEqual(chooser['rows'], [
            {'title': 'Automatic', 'subtitle': 'GPU Screen Recorder when it can, else wf-recorder'},
            {'title': 'GPU Screen Recorder', 'subtitle': '60 FPS, one screen at a time'},
            {'title': 'wf-recorder', 'subtitle': '30 FPS, any region'}])
        self.assertEqual([config['engine'] for config in saved], ['wf-recorder'])
        self.assertEqual(saved[0]['version'], 2)

    def test_version_1_settings_read_as_the_automatic_recorder(self):
        self.settings()                         # {'version': 1, ...}, as the tracked file is
        self.answers(4)
        capture.config_menu()
        self.assertEqual(self.requests()[0]['rows'][3], {'title': 'Recorder', 'subtitle': 'Automatic', 'icon': 'film'})

    def test_the_audio_chooser_marks_the_saved_mode_and_saves_the_new_one(self):
        saved = self.settings(audio='system')
        self.answers(0, 2, 4)                   # Audio, Microphone, Done
        capture.config_menu()
        chooser = self.requests()[1]
        self.check_look(chooser)
        self.assertEqual((chooser['title'], chooser['icon'], chooser['selected']), ('Record audio', 'volume-2', 1))
        self.assertEqual([row['title'] for row in chooser['rows']],
                         ['No audio', 'System sound', 'Microphone', 'System sound + microphone'])
        self.assertEqual([row.get('icon') for row in chooser['rows']], [None] * 4)      # values of one kind: no tiles
        self.assertEqual([(config['audio']) for config in saved], ['microphone'])

    def test_cancelling_the_audio_chooser_keeps_the_mode(self):
        saved = self.settings(audio='system')
        self.answers(0, 'cancel', 4)
        capture.config_menu()
        self.assertEqual([config['audio'] for config in saved], ['system'])
        self.assertEqual(self.requests()[2]['rows'][0]['subtitle'], 'System sound')

    def devices(self):
        self.patch(capture, 'sources', return_value=[
            {'name': 'alsa_output.pci.analog-stereo.monitor', 'description': 'Built-in Audio Speakers', 'monitor': True, 'sink': ''},
            {'name': 'alsa_output.usb.monitor', 'description': 'USB Headset', 'monitor': True, 'sink': ''},
            {'name': 'alsa_input.pci.analog-stereo', 'description': 'Built-in Audio Microphone', 'monitor': False, 'sink': ''}])
        self.patch(capture, 'resolve_sources',
                   side_effect=lambda config: {'system': 'alsa_output.pci.analog-stereo.monitor',
                                               'microphone': 'alsa_input.pci.analog-stereo'})

    def test_the_source_chooser_lists_the_default_then_devices_and_marks_the_saved_one(self):
        self.devices()
        saved = self.settings(system_source='alsa_output.usb.monitor')
        self.answers(1, 0, 4)                   # System source -> Default, Done
        capture.config_menu()
        chooser = self.requests()[1]
        self.check_look(chooser)
        self.assertEqual((chooser['title'], chooser['icon'], chooser['selected']), ('System source', 'headphones', 2))
        self.assertEqual(chooser['rows'], [
            {'title': 'Default output monitor', 'subtitle': 'Built-in Audio Speakers'},
            {'title': 'Built-in Audio Speakers', 'subtitle': 'alsa_output.pci.analog-stereo.monitor'},
            {'title': 'USB Headset', 'subtitle': 'alsa_output.usb.monitor'}])
        self.assertEqual([config['system_source'] for config in saved], ['default'])

    def test_a_device_row_saves_its_node(self):
        self.devices()
        saved = self.settings()
        self.answers(2, 1, 4)                   # Microphone source -> the device, Done
        capture.config_menu()
        chooser = self.requests()[1]
        self.check_look(chooser)
        self.assertEqual((chooser['title'], chooser['icon'], chooser['selected']), ('Microphone source', 'mic', 0))
        self.assertEqual(chooser['rows'][1], {'title': 'Built-in Audio Microphone', 'subtitle': 'alsa_input.pci.analog-stereo'})
        self.assertEqual([config['microphone_source'] for config in saved], ['alsa_input.pci.analog-stereo'])

    def test_an_unplugged_saved_source_marks_no_row(self):
        self.devices()
        self.settings(microphone_source='alsa_input.unplugged')
        self.answers(2, 'cancel', 4)
        capture.config_menu()
        self.assertNotIn('selected', self.requests()[1])

    def test_a_default_that_cannot_be_resolved_says_so(self):
        self.patch(capture, 'sources', return_value=[])
        self.patch(capture, 'resolve_sources', side_effect=capture.CaptureError('no default'))
        self.settings()
        self.answers(1, 'cancel', 4)
        capture.config_menu()
        self.assertEqual(self.requests()[1]['rows'], [{'title': 'Default output monitor', 'subtitle': 'unavailable'}])

    def test_fuzzel_gets_the_same_menu_when_no_palette_runs(self):
        self.settings()
        os.environ['FAKE_FUZZEL_OUT'] = '4\n'
        capture.config_menu()                   # Recording settings, answered 4: Done
        asked = self.fuzzel_asked()
        self.assertEqual(asked['argv'], ['--dmenu', '--index', '--only-match', '--prompt=Recording settings: '])
        self.assertTrue(asked['stdin'].startswith('Audio: No audio\0icon\x1fvolume-2\n'))
        self.assertIn('Recorder: Automatic\0icon\x1ffilm\nDone\0icon\x1fcheck\n', asked['stdin'])


class WiringTest(unittest.TestCase):
    def test_the_dock_launches_through_uwsm_apps_daemon_client(self):
        text = (ROOT / 'home/.config/quickshell/shell.qml').read_text()
        self.assertIn('Quickshell.execDetached(["/usr/bin/uwsm-app", "--"].concat(command));', text)
        self.assertNotIn('"uwsm"', text)

    def test_no_tool_still_names_fuzzel_directly(self):
        for source in ('desktop-power', 'desktop-presentation', 'desktop-dock', 'desktop-capture',
                       'desktop-window-layout'):
            self.assertNotRegex((BIN / source).read_text(), r"""/usr/bin/fuzzel|['"]fuzzel['"]|\bfuzzel\s+--dmenu""", source)


if __name__ == '__main__':
    unittest.main()
