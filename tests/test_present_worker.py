"""The presentation supervisor (home/.local/lib/goose-present/worker.py).

Session: the lease and what it publishes into status.json, the mirror (start, stop, freeze, a window that never opens,
a projector that leaves or arrives), pdfpc (its screens, the mirror around it, a presentation that ends with its PDF)
and the requests desktop-presentation sends. It runs against the real desktop-presentation module with its state in a
temporary folder and stand-in tools (tests/test_desktop_presentation.py's Case).

Served: the real GLib and D-Bus adapter in a process of its own, on a PRIVATE bus (a dbus-daemon with no service
directories) with a stand-in logind on it, its own NOTIFY_SOCKET and a stand-in Hyprland event socket: it signals
ready, holds the inhibitor, plays "GoOSe slides" (the phone's media buttons click the slides), answers on its private
socket, mirrors a projector that is plugged in, and lets go of everything on SIGTERM, after which the unit's cleanup
releases the lease. Nothing reaches the desktop, the session bus or the system bus.

    python3 -m unittest tests.test_present_worker
"""
import importlib.machinery
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
WORKER = ROOT / 'home/.local/lib/goose-present/worker.py'
FIXTURES = ROOT / 'tests/fixtures'
DBUS_DAEMON = shutil.which('dbus-daemon')


def load(name, path):
    loader = importlib.machinery.SourceFileLoader(name, str(path))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    keep, sys.dont_write_bytecode = sys.dont_write_bytecode, True
    try:
        loader.exec_module(module)
    finally:
        sys.dont_write_bytecode = keep
    return module


helpers = load('presentation_test_helpers', Path(__file__).with_name('test_desktop_presentation.py'))
Case, fake_tool, calls, MONITORS = helpers.Case, helpers.fake_tool, helpers.calls, helpers.MONITORS
strict_pdfpc, PDFPC_M, PANEL, PROJECTOR = helpers.strict_pdfpc, helpers.PDFPC_M, helpers.PANEL, helpers.PROJECTOR
try:
    from gi.repository import Gio, GLib
except ImportError:                                  # pragma: no cover
    Gio = GLib = None


class SessionCase(Case):
    def setUp(self):
        super().setUp()
        self.w = load('present_worker_under_test', WORKER)
        self.spawned, self.killed = [], []
        self.session = self.new()

    def new(self, **kwargs):
        return self.w.Session(self.p.Core(), clock=lambda: 1760000000.0, spawn=self.spawn,
                              kill=lambda pid, sig: self.killed.append((pid, sig)), **kwargs)

    def spawn(self, argv, env):
        self.spawned.append((argv, env))
        return 4000 + len(self.spawned)

    def lease(self):
        return self.control()['holders']['present']

    def repls(self):
        return [argv[1] for argv in calls(self.bin, 'hyprctl') if argv[0] == 'repl']

    def evals(self):
        return [argv[1] for argv in calls(self.bin, 'hyprctl') if argv[0] == 'eval']

    def pdf_file(self, name='talk.pdf'):
        path = self.folder / name
        path.write_bytes(b'%PDF-1.5\n')
        return str(path)


class LeaseTest(SessionCase):
    def test_begin_takes_the_lease_and_turns_privacy_on(self):
        self.write_control({'mode': 'off', 'recording': {'pid': 1, 'start': 'x'}})
        self.session.begin()
        control = self.control()
        self.assertEqual(control['mode'], 'on')
        self.assertEqual(self.lease(), {'pid': os.getpid(), 'start': self.p.process_start(os.getpid()),
                                        'since': 1760000000, 'mode_before': 'off', 'mirror': None, 'mirrored': False,
                                        'frozen': False, 'clicker': False, 'pdf': False})
        status = self.status()
        self.assertEqual((status['active'], status['reason'], status['present']['active'], status['present']['since']),
                         (True, 'Presenting', True, 1760000000))

    def test_a_presentation_for_a_pdf_waits_for_it_and_no_longer(self):
        session = self.new(origin='pdf', mirror=False)
        session.begin()
        ((seconds, wait),) = session.timers
        self.assertEqual(seconds, self.w.PDF_WAIT)
        with mock.patch('sys.stderr'):
            wait()
        self.assertTrue(session.ended, 'no PDF arrived')
        session = self.new(origin='pdf', mirror=False)
        session.begin()
        session.request({'op': 'pdf', 'path': self.pdf_file()})
        session.timers[0][1]()
        self.assertFalse(session.ended, 'its PDF arrived')
        self.assertEqual(self.new().timers, [], 'only a presentation for a PDF waits')

    def test_publish_writes_into_its_own_lease_only(self):
        self.session.begin()
        self.session.clicker(True)
        self.assertTrue(self.status()['present']['clicker'])
        control = self.control()
        control['holders']['present']['pid'] = 1            # another presentation's lease now
        self.write_control(control)
        self.session.publish(pdf=True)
        self.assertFalse(self.lease()['pdf'])
        self.assertTrue(self.session.published['pdf'])

    def test_clicks_go_to_the_slides_and_failures_are_only_logged(self):
        deliver = self.patch('deliver', return_value=True)
        self.session.click('next')
        deliver.assert_called_once_with('next')
        deliver.side_effect = self.p.PresentationError('The desktop did not answer in time.')
        with mock.patch('sys.stderr', new_callable=io.StringIO) as err:
            self.session.click('prev')
        self.assertIn('did not answer', err.getvalue())

    def test_the_phone_buttons(self):
        # Play, Pause and Stop never click: KDE Connect's "Pause media during calls" sends them when the phone rings
        # and when the call ends.
        self.assertEqual(self.w.MPRIS_ACTIONS, {'Next': 'next', 'Previous': 'prev', 'PlayPause': 'blank'})

    @unittest.skipIf(GLib is None, 'needs python gi')
    def test_the_player_says_it_cannot_pause(self):
        # The plugin pauses every Playing player (Pause where CanPause, else Stop); the phone's notification offers a
        # pause button only where CanPause. Playing keeps "GoOSe slides" in the phone's notification.
        properties = self.w.mpris_properties(GLib)[self.w.PLAYER_INTERFACE]
        player = {name: value.unpack() for name, value in properties.items()}
        self.assertEqual((player['PlaybackStatus'], player['CanPause'], player['CanPlay'], player['CanGoNext'],
                          player['CanGoPrevious']), ('Playing', False, True, True, True))


class MirrorSessionTest(SessionCase):
    def test_the_panel_is_mirrored_to_the_first_external_screen(self):
        self.session.begin()
        self.assertEqual(self.session.mirror_on(), {'ok': True})
        self.assertEqual(self.repls(), ['goose_mirror.start("eDP-1", "HDMI-A-1", "auto")'])
        lease = self.lease()
        self.assertEqual((lease['mirror'], lease['mirrored'], lease['frozen']),
                         ({'from': 'eDP-1', 'to': 'HDMI-A-1'}, True, False))
        self.assertEqual(self.status()['present']['mirror'], {'from': 'eDP-1', 'to': 'HDMI-A-1'})
        self.assertEqual([seconds for seconds, _ in self.session.timers], [self.w.VERIFY_DELAY])

    def test_the_capture_setting_and_the_chosen_screen(self):
        self.p.save_settings({'mirror_on_present': True, 'mirror_backend': 'screencopy-shm'})
        monitors = MONITORS + [dict(MONITORS[1], name='DP-1', x=0)]
        self.patch('HYPRCTL', str(self.hyprctl(monitors=monitors)))
        session = self.new(target='DP-1')
        session.begin()
        session.mirror_on()
        session.mirror_on(target='HDMI-A-1')
        self.assertEqual(self.repls(), ['goose_mirror.start("eDP-1", "DP-1", "screencopy-shm")',
                                        'goose_mirror.start("eDP-1", "HDMI-A-1", "screencopy-shm")'])

    def test_an_open_mirror_is_adopted(self):
        self.patch('HYPRCTL', str(self.hyprctl(repl='RUNNING', clients=[{'class': 'at.yrlf.wl_mirror', 'address': '0xabc'}],
                                               name='running-hyprctl')))
        self.session.begin()
        self.session.mirror_on()
        self.assertEqual(self.session.mirror_window, 'abc')
        self.assertEqual(self.session.timers, [])

    def test_the_mirror_intent_is_recorded_before_it_starts(self):
        self.patch('HYPRCTL', str(self.hyprctl(repl='error: the compositor went away', name='failing-hyprctl')))
        self.session.begin()
        with self.assertRaises(self.p.PresentationError):
            self.session.mirror_on()
        lease = self.lease()
        self.assertEqual((lease['mirrored'], lease['mirror']), (True, None),
                         'a worker that dies right after the start still has its mirror closed')

    def test_an_open_mirror_is_published_on_its_own_screen(self):
        monitors = MONITORS + [dict(MONITORS[1], id=2, name='DP-1', x=0)]
        clients = [{'class': 'at.yrlf.wl_mirror', 'address': '0xbeef', 'monitor': 1}]
        self.patch('HYPRCTL', str(self.hyprctl(monitors=monitors, repl='RUNNING', clients=clients, name='open-hyprctl')))
        self.session.begin()
        self.session.mirror_on(target='DP-1')
        self.assertEqual(self.lease()['mirror'], {'from': 'eDP-1', 'to': 'HDMI-A-1'})
        self.assertEqual(self.session.mirror_window, 'beef')

    def test_why_a_mirror_does_not_start(self):
        self.session.begin()
        for monitors, repl, words in ((MONITORS[:1], 'STARTED', 'Connect a projector'),
                                      (MONITORS[1:], 'STARTED', 'no laptop screen'),
                                      (MONITORS, 'error: attempt to index a nil value', 'reload the desktop settings'),
                                      (MONITORS, 'NO_TARGET', 'Connect a projector')):
            with self.subTest(words=words):
                self.patch('HYPRCTL', str(self.hyprctl(monitors=monitors, repl=repl, name='h%d' % len(words))))
                with self.assertRaisesRegex(self.p.PresentationError, words):
                    self.session.mirror_on()
                with mock.patch('sys.stderr'):
                    self.assertEqual(self.session.mirror_on(quiet=True)['ok'], False)
        self.assertIsNone(self.lease()['mirror'])
        with self.assertRaisesRegex(self.p.PresentationError, 'Connect a projector'):
            self.session.mirror_on(target='DP-9')

    def test_off_freeze_and_a_window_that_never_opened(self):
        self.session.begin()
        self.session.mirror_on()
        self.assertEqual(self.session.mirror_freeze(), {'ok': True, 'frozen': True})
        self.assertEqual(self.session.mirror_freeze(), {'ok': True, 'frozen': False})
        self.assertEqual(calls(self.bin, 'wl-present'), [['freeze'], ['unfreeze']])
        self.session.mirror_freeze()
        self.session.mirror_off()
        self.assertEqual(self.evals(), [self.p.STOP_MIRROR])
        lease = self.lease()
        self.assertEqual((lease['mirror'], lease['frozen'], lease['mirrored']), (None, False, True))
        self.assertFalse(self.session.want_mirror)
        with self.assertRaisesRegex(self.p.PresentationError, 'Nothing is mirrored'):
            self.session.mirror_freeze()
        self.session.mirror_on()
        with mock.patch('sys.stderr'):
            self.session.verify_mirror()
        self.assertIsNone(self.lease()['mirror'], 'no wl-mirror window after the wait: no mirror')

    def test_events_follow_the_mirror_window_and_the_screens(self):
        self.session.begin()
        self.session.mirror_on()
        self.session.event('openwindow', 'feed,1,foot,~')
        self.assertIsNone(self.session.mirror_window)
        self.session.event('openwindow', 'abc,special:x,at.yrlf.wl_mirror,Wayland Mirror, Output eDP-1')
        self.assertEqual(self.session.mirror_window, 'abc')
        self.session.verify_mirror()
        self.assertIsNotNone(self.lease()['mirror'], 'a window that opened is kept')
        self.session.event('closewindow', 'feed')
        self.assertIsNotNone(self.lease()['mirror'])
        self.session.event('closewindow', 'abc')
        self.assertIsNone(self.lease()['mirror'])
        self.assertTrue(self.session.want_mirror, 'a closed window is not a "mirror off"')
        self.session.mirror_on()
        self.session.event('monitorremoved', 'DP-7')
        self.assertIsNotNone(self.lease()['mirror'])
        self.session.event('monitorremoved', 'HDMI-A-1')
        self.assertIsNone(self.lease()['mirror'])
        self.assertEqual(self.evals()[-1], self.p.STOP_MIRROR)

    def test_a_projector_plugged_in_is_mirrored_after_it_settles(self):
        self.patch('HYPRCTL', str(self.hyprctl(monitors=MONITORS[:1], name='alone-hyprctl')))
        self.session.begin()
        with mock.patch('sys.stderr'):
            self.session.mirror_on(quiet=True)
        self.session.timers.clear()
        for data in ('2,eDP-2,BOE', '3,bad name,X', 'junk'):
            self.session.event('monitoraddedv2', data)
        self.assertEqual(self.session.timers, [], 'internal or odd outputs are never mirrored to')
        self.patch('HYPRCTL', str(self.hyprctl(name='both-hyprctl')))
        self.session.event('monitoraddedv2', '1,HDMI-A-1,Dell Inc. DELL S2817Q')
        ((seconds, later),) = self.session.timers
        self.assertEqual(seconds, self.w.HOTPLUG_DELAY)
        self.session.timers.clear()
        later()
        self.assertEqual(self.lease()['mirror'], {'from': 'eDP-1', 'to': 'HDMI-A-1'})
        self.session.event('monitoraddedv2', '4,DP-1,Projector')
        self.assertEqual([s for s, _ in self.session.timers], [self.w.VERIFY_DELAY], 'already mirroring: no second one')

    def test_no_projector_mirroring_when_turned_off(self):
        session = self.new(mirror=False)
        session.begin()
        session.event('monitoraddedv2', '1,HDMI-A-1,Dell')
        self.assertEqual(session.timers, [])
        self.p.save_settings({'mirror_on_present': False, 'mirror_backend': 'auto'})
        self.assertFalse(self.new().want_mirror)
        self.assertTrue(self.new(mirror=True).want_mirror)


class PdfSessionTest(SessionCase):
    def test_pdfpc_gets_its_screens_and_the_mirror_steps_aside(self):
        self.session.begin()
        self.session.mirror_on()
        path = self.pdf_file()
        self.assertEqual(self.session.request({'op': 'pdf', 'path': path, 'presenter': PANEL, 'presentation': PROJECTOR}),
                         {'ok': True})
        ((argv, env),) = self.spawned
        self.assertEqual(argv, [self.p.PDFPC, '--presenter-screen=' + PANEL, '--presentation-screen=' + PROJECTOR,
                                '--', path])
        self.assertEqual(env['PATH'], '/usr/bin:/bin')
        self.assertNotIn('NOTIFY_SOCKET', env)
        lease = self.lease()
        self.assertEqual((lease['pdf'], lease['mirror']), (True, None))
        self.assertTrue(self.session.request({'op': 'mirror', 'arg': 'on'})['error'].startswith('pdfpc shows the slides'))
        self.assertFalse(self.session.child_exited(4001), 'a presentation that was on before goes on')
        self.assertEqual(self.lease()['pdf'], False)
        self.assertEqual(self.lease()['mirror'], {'from': 'eDP-1', 'to': 'HDMI-A-1'}, 'and its mirror comes back')

    def test_a_pdfpc_that_does_not_start_changes_nothing(self):
        self.session.begin()
        self.session.mirror_on()
        def broken(argv, env):
            raise FileNotFoundError(argv[0])
        self.session.spawn = broken
        reply = self.session.request({'op': 'pdf', 'path': self.pdf_file()})
        self.assertEqual(reply, {'ok': False, 'error': 'pdfpc could not start.'})
        lease = self.lease()
        self.assertEqual((lease['pdf'], lease['mirror']), (False, {'from': 'eDP-1', 'to': 'HDMI-A-1'}),
                         'the mirror came back')
        self.session.spawn = self.spawn
        self.session.request({'op': 'pdf', 'path': self.pdf_file()})
        self.session.spawn = broken
        self.assertFalse(self.session.request({'op': 'pdf', 'path': self.pdf_file('b.pdf')})['ok'])
        self.assertEqual(self.killed, [], 'the PDF showing stays when the next one does not start')
        self.assertEqual((self.session.pdf_pid, self.lease()['pdf']), (4001, True))

    def test_one_screen_and_a_second_pdf(self):
        self.session.begin()
        first, second = self.pdf_file('a.pdf'), self.pdf_file('b.pdf')
        self.session.request({'op': 'pdf', 'path': first, 'single': True})
        self.session.request({'op': 'pdf', 'path': second, 'presenter': PROJECTOR, 'presentation': PROJECTOR})
        self.assertEqual([argv for argv, _ in self.spawned],
                         [[self.p.PDFPC, '-S', '--', first], [self.p.PDFPC, '--', second]])
        self.assertEqual(self.killed, [(4001, signal.SIGTERM)], 'the first PDF gives way')
        self.assertFalse(self.session.child_exited(4001), 'and its exit no longer counts')
        self.assertTrue(self.lease()['pdf'])

    def test_screens_pdfpc_could_not_find_are_never_passed(self):
        self.session.begin()
        for screens in ({'presenter': 0, 'presentation': 1}, {'presenter': 'x' * 65, 'presentation': PROJECTOR},
                        {'presenter': 'a\nb', 'presentation': PROJECTOR}, {'presenter': PANEL},
                        {'presenter': PANEL, 'presentation': None}, {'single': 'yes'}):
            with self.subTest(screens=screens):
                self.session.request(dict({'op': 'pdf', 'path': self.pdf_file()}, **screens))
                self.assertEqual(self.spawned[-1][0][1:-1], ['--'], 'pdfpc places its windows itself')

    def test_the_screens_desktop_presentation_picks_are_ones_pdfpc_accepts(self):
        # The contract with pdfpc itself, which a stand-in that accepted anything once hid: what pdfpc_screens makes
        # of `pdfpc -M`, as the worker passes it, is accepted by a pdfpc that checks its screens like pdfpc 4.7.
        pdfpc = strict_pdfpc(self.bin, 'checking-pdfpc')
        rows = self.p.parse_pdfpc_monitors(subprocess.run([str(pdfpc), '-M'], capture_output=True, text=True).stdout)
        screens = self.p.pdfpc_screens(MONITORS, rows)
        self.session.begin()
        self.session.request(dict({'op': 'pdf', 'path': self.pdf_file()}, **screens))
        argv = self.spawned[-1][0]
        accepted = subprocess.run([str(pdfpc), *argv[1:]], capture_output=True, text=True)
        self.assertEqual((accepted.returncode, accepted.stderr), (0, ''), argv)
        # The monitor numbers the first version passed: pdfpc gives up on them.
        refused = subprocess.run([str(pdfpc), '-1', '0', '-2', '1', '--', argv[-1]], capture_output=True, text=True)
        self.assertEqual((refused.returncode, refused.stderr.strip()), (1, 'Monitor "0" not found'))

    def test_a_presentation_started_for_its_pdf_ends_with_it(self):
        session = self.new(origin='pdf', mirror=False)
        session.begin()
        session.request({'op': 'pdf', 'path': self.pdf_file()})
        self.assertFalse(session.ended)
        self.assertTrue(session.child_exited(4001, 0, 600.0))
        self.assertTrue(session.ended)
        self.assertNotIn('pdf_failed', self.lease())

    def test_a_pdfpc_that_fails_as_it_starts_is_reported(self):
        notify = self.patch('notify')
        # A presentation for its PDF ends, and the unit's cleanup reports it once presentation mode is back.
        session = self.new(origin='pdf', mirror=False)
        session.begin()
        session.request({'op': 'pdf', 'path': self.pdf_file()})
        with mock.patch('sys.stderr', new_callable=io.StringIO) as err:
            self.assertTrue(session.child_exited(4001, 1, 0.4))
        self.assertIn('pdfpc ended with status 1', err.getvalue())
        self.assertNotIn(self.folder.name, err.getvalue(), 'no path in the log')
        self.assertEqual((session.ended, self.lease()['pdf_failed'], self.lease()['pdf']), (True, True, False))
        notify.assert_not_called()
        # A presentation that goes on reports it at once, and its mirror comes back.
        self.session.begin()
        self.session.mirror_on()
        self.session.request({'op': 'pdf', 'path': self.pdf_file()})
        with mock.patch('sys.stderr'):
            self.assertFalse(self.session.child_exited(4002, 1, 2.0))
        notify.assert_called_once_with('pdfpc could not show that PDF.')
        self.assertEqual(self.lease()['mirror'], {'from': 'eDP-1', 'to': 'HDMI-A-1'})
        self.assertNotIn('pdf_failed', self.lease())

    def test_an_ending_that_is_no_failure_is_not_reported(self):
        notify = self.patch('notify')
        for status, ran in ((0, 0.5), (1, 600.0), (-15, 0.5), (None, None)):
            with self.subTest(status=status, ran=ran):
                session = self.new(origin='pdf', mirror=False)
                session.begin()
                session.request({'op': 'pdf', 'path': self.pdf_file()})
                self.assertTrue(session.child_exited(session.pdf_pid, status, ran))
                self.assertNotIn('pdf_failed', self.lease())
        notify.assert_not_called()

    def test_bad_pdf_requests(self):
        self.session.begin()
        text = self.folder / 'notes.txt'
        text.write_text('hello')
        for request in ({'op': 'pdf'}, {'op': 'pdf', 'path': 'talk.pdf'}, {'op': 'pdf', 'path': str(text)},
                        {'op': 'pdf', 'path': str(self.folder / 'missing.pdf')}):
            with self.subTest(request=request):
                self.assertFalse(self.session.request(request)['ok'])
        self.assertEqual(self.spawned, [])


class RequestTest(SessionCase):
    def test_requests(self):
        self.session.begin()
        for request in (None, [], {'op': 'reboot'}, {'op': 'mirror', 'arg': 'sideways'},
                        {'op': 'mirror', 'arg': 'on', 'to': 'HDMI-A-1; reboot'}):
            with self.subTest(request=request):
                reply = self.session.request(request)
                self.assertEqual(reply['ok'], False)
                self.assertIsInstance(reply['error'], str)
        self.assertEqual(self.session.request({'op': 'mirror', 'arg': 'on', 'to': 'HDMI-A-1'}), {'ok': True})
        self.assertEqual(self.session.request({'op': 'status'})['present']['mirror'], {'from': 'eDP-1', 'to': 'HDMI-A-1'})
        self.assertEqual(self.session.request({'op': 'mirror', 'arg': 'freeze'}), {'ok': True, 'frozen': True})
        self.assertEqual(self.session.request({'op': 'mirror', 'arg': 'off'}), {'ok': True})

    def test_the_mirror_problems_are_the_command_lines_words(self):
        self.session.begin()
        self.patch('HYPRCTL', str(self.hyprctl(monitors=MONITORS[:1], name='alone-hyprctl')))
        reply = self.session.request({'op': 'mirror', 'arg': 'on'})
        self.assertEqual(reply, {'ok': False, 'error': self.p.mirror_problem('NO_TARGET')})
        with self.assertRaises(self.p.PresentationError) as cli:
            self.p.mirror_route(MONITORS[:1])
        self.assertEqual(str(cli.exception), reply['error'])


def start_private_bus(folder, runtime):
    """A session bus of its own: a dbus-daemon with no service directories (it activates nothing)."""
    (folder / 'bus.conf').write_text(
        '<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN" '
        '"http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">'
        '<busconfig><type>session</type><listen>unix:tmpdir=' + str(runtime) + '</listen><auth>EXTERNAL</auth>'
        '<policy context="default"><allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/>'
        '<allow own="*"/></policy></busconfig>')
    bare = {'PATH': '/usr/bin:/bin', 'XDG_RUNTIME_DIR': str(runtime)}
    address, pid = subprocess.check_output([DBUS_DAEMON, '--config-file=' + str(folder / 'bus.conf'), '--fork',
                                            '--print-address=1', '--print-pid=1'], text=True, env=bare).splitlines()
    return address, int(pid)


@unittest.skipUnless(DBUS_DAEMON and Gio is not None, 'needs dbus-daemon and python gi')
class ServedTest(unittest.TestCase):
    """The real adapter, end to end, on a private bus."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='present-served-', dir=os.environ.get('TMPDIR') or '/tmp')
        self.addCleanup(self.tmp.cleanup)
        self.folder = Path(self.tmp.name)
        self.runtime = self.folder / 'run'
        self.runtime.mkdir(mode=0o700)
        self.bin = self.folder / 'bin'
        self.bin.mkdir()
        self.processes = []
        self.addCleanup(self.stop_processes)
        self.address, bus_pid = start_private_bus(self.folder, self.runtime)
        self.processes.append(bus_pid)
        self.monitors = self.folder / 'monitors.json'
        self.monitors.write_text(json.dumps(MONITORS[:1]))
        body = (f'MONITORS = {str(self.monitors)!r}\n'
                'if argv[:2] == ["-j", "monitors"]: print(open(MONITORS).read())\n'
                'elif argv[:2] == ["-j", "clients"]: print("[]")\n'
                'elif argv[:1] == ["eval"]: print("ok")\n'
                'elif argv[:1] == ["repl"] and "send_shortcut" in argv[1]: print("SENT")\n'
                'elif argv[:1] == ["repl"]: print("STARTED")\n')
        self.tools = {'HYPRCTL': str(fake_tool(self.bin, 'hyprctl', body)),
                      'BUSCTL': str(fake_tool(self.bin, 'busctl', status=1)),
                      'WL_PRESENT': str(fake_tool(self.bin, 'wl-present')),
                      'CLIPBOARD': '/usr/bin/true', 'DICTATION': str(self.bin / 'none'), 'SHARE': str(self.bin / 'none'),
                      'OVERLAY': str(self.bin / 'none'), 'PDFPC': str(self.bin / 'none'),
                      'NOTIFY_SEND': str(fake_tool(self.bin, 'notify-send'))}
        self.state = self.runtime / 'desktop-presentation'

    def stop_processes(self):
        """Every process this test started, by pid (the bus) or by its Popen (reaped too)."""
        for process in self.processes:
            if isinstance(process, subprocess.Popen):
                if process.poll() is None:
                    process.terminate()
                    try:
                        process.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        process.wait()
                continue
            try:
                os.kill(process, signal.SIGTERM)
            except ProcessLookupError:
                pass

    def wait_for(self, what, condition, seconds=15):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            try:
                value = condition()
            except (OSError, ValueError, KeyError):
                value = None
            if value:
                return value
            time.sleep(0.05)
        self.fail('timed out waiting for ' + what)

    def status(self):
        return json.loads((self.state / 'status.json').read_text())

    def start_logind(self):
        self.logind_log = self.folder / 'logind.log'
        bare = {'PATH': '/usr/bin:/bin', 'XDG_RUNTIME_DIR': str(self.runtime), 'MOCK_BUS': self.address,
                'MOCK_LOG': str(self.logind_log), 'DBUS_SESSION_BUS_ADDRESS': self.address}
        logind = subprocess.Popen([sys.executable, '-I', str(FIXTURES / 'present_fake_logind.py')], env=bare,
                                  stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.processes.append(logind)
        self.wait_for('the stand-in logind', lambda: self.logind_log.exists() and 'ready' in self.logind_log.read_text())

    def start_worker(self, **config):
        """The worker as its unit would run it, with Hyprland's event socket and systemd's notify socket: (the
        process, the listening event socket) once it signalled READY=1."""
        hypr = self.runtime / 'hypr' / 'test_signature'
        hypr.mkdir(parents=True)
        events = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        events.bind(str(hypr / '.socket2.sock'))
        events.listen(1)
        self.addCleanup(events.close)
        notify = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
        notify.bind(str(self.runtime / 'notify.sock'))
        notify.settimeout(20)
        self.addCleanup(notify.close)
        path = self.folder / 'config.json'
        path.write_text(json.dumps(dict({
            'helper': str(ROOT / 'home/.local/bin/desktop-presentation'),
            'constants': dict(self.tools, RUNTIME=str(self.runtime), ROOT=str(self.state),
                              SETTINGS=str(self.folder / 'present.json'), WORKER=str(WORKER),
                              OVERLAY_STATUS=str(self.runtime / 'none.json'))}, **config)))
        env = {'PATH': '/usr/bin:/bin', 'HOME': str(self.folder), 'XDG_RUNTIME_DIR': str(self.runtime),
               'DBUS_SESSION_BUS_ADDRESS': self.address, 'DBUS_SYSTEM_BUS_ADDRESS': self.address,
               'HYPRLAND_INSTANCE_SIGNATURE': 'test_signature', 'NOTIFY_SOCKET': str(self.runtime / 'notify.sock'),
               'LANG': 'C.UTF-8'}
        log = (self.folder / 'worker.log').open('w')
        self.addCleanup(log.close)
        worker = subprocess.Popen([sys.executable, '-I', str(FIXTURES / 'present_worker_run.py'), str(path)], env=env,
                                  stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT)
        self.processes.append(worker)
        message = notify.recv(4096)
        self.assertTrue(message.startswith(b'READY=1'), message)
        return worker, events

    def core(self):
        """desktop-presentation as the test's own process uses it: the same folder and tools."""
        core = load('desktop_presentation_for_served', ROOT / 'home/.local/bin/desktop-presentation')
        for name, value in dict(self.tools, RUNTIME=self.runtime, ROOT=self.state).items():
            setattr(core, name, value)
        core.notifications = lambda *argv: True
        core.mirror_processes = lambda *args: []        # never the live /proc: a real mirror is not ours to end
        return core

    def released(self, core):
        """The unit's cleanup after the worker: the lease goes and presentation mode returns to automatic."""
        with mock.patch.dict(os.environ, {'XDG_RUNTIME_DIR': str(self.runtime), 'HYPRLAND_INSTANCE_SIGNATURE': 'test_signature'}):
            self.assertTrue(core.cleanup())
        control = json.loads((self.state / 'control.json').read_text())
        self.assertEqual((control['mode'], 'holders' in control), ('auto', False))
        self.assertEqual(self.status()['present']['active'], False)
        worker_log = (self.folder / 'worker.log').read_text()
        self.assertNotIn('Traceback', worker_log)
        self.assertNotIn('Warning', worker_log)

    def test_a_presentation_served_from_ready_to_released(self):
        self.start_logind()
        worker, events = self.start_worker()
        # Ready: the lease, privacy, the inhibitor, the player, the private socket.
        status = self.status()
        self.assertEqual((status['active'], status['reason'], status['present']['active']), (True, 'Presenting', True))
        self.assertIsNone(status['present']['mirror'], 'no projector yet')
        self.wait_for('the inhibitor', lambda: 'Inhibit idle:handle-lid-switch GoOSe Presenting block' in self.logind_log.read_text())
        self.wait_for('the clicker', lambda: self.status()['present']['clicker'])
        self.assertEqual(oct((self.state / 'present.sock').stat().st_mode & 0o777), oct(0o600))
        bus = Gio.DBusConnection.new_for_address_sync(
            self.address, Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION,
            None, None)
        self.addCleanup(bus.close_sync, None)

        def get_all(interface):
            reply = bus.call_sync('org.mpris.MediaPlayer2.goose_slides', '/org/mpris/MediaPlayer2',
                                  'org.freedesktop.DBus.Properties', 'GetAll', GLib.Variant('(s)', (interface,)),
                                  None, Gio.DBusCallFlags.NONE, 5000, None)
            return reply.unpack()[0]
        player = get_all('org.mpris.MediaPlayer2.Player')
        self.assertEqual((player['PlaybackStatus'], player['Metadata']['xesam:title'], player['CanGoNext'],
                          player['CanPause']), ('Playing', 'Presenting', True, False))
        self.assertEqual(get_all('org.mpris.MediaPlayer2')['Identity'], 'GoOSe slides')

        def call(method):
            bus.call_sync('org.mpris.MediaPlayer2.goose_slides', '/org/mpris/MediaPlayer2',
                          'org.mpris.MediaPlayer2.Player', method, None, None, Gio.DBusCallFlags.NONE, 5000, None)

        def get(name):
            return bus.call_sync('org.mpris.MediaPlayer2.goose_slides', '/org/mpris/MediaPlayer2',
                                 'org.freedesktop.DBus.Properties', 'Get',
                                 GLib.Variant('(ss)', ('org.mpris.MediaPlayer2.Player', name)), None,
                                 Gio.DBusCallFlags.NONE, 5000, None).unpack()[0]
        # KDE Connect's "Pause media during calls", as kdeconnect 26.08's pausemusic plugin does it: the phone rings
        # (a Playing player is paused, or stopped where it can't pause), then the call ends (Play), and Pause for good
        # measure. None of it clicks: no blank screen, no "b" typed into the focused window.
        self.assertEqual(get('PlaybackStatus'), 'Playing')
        call('Pause' if get('CanPause') else 'Stop')
        call('Play')
        call('Pause')
        for method, key in (('Next', 'Next'), ('Previous', 'Prior'), ('PlayPause', 'b')):
            call(method)
            self.wait_for('the %s key' % key, lambda key=key: any(
                argv[0] == 'repl' and 'key = "%s"' % key in argv[1] for argv in calls(self.bin, 'hyprctl')))
        self.assertTrue(calls(self.bin, 'busctl'), 'pdfpc was asked first')
        keys = [argv[1] for argv in calls(self.bin, 'hyprctl') if argv[0] == 'repl' and 'send_shortcut' in argv[1]]
        self.assertEqual(len(keys), 3, 'Next, Prior and one b: the calls before them clicked nothing')
        self.assertEqual(len(calls(self.bin, 'busctl')), 3)
        # The private socket answers, and a projector that is plugged in is mirrored once it settled.
        core = self.core()
        self.assertEqual(core.ask_worker({'op': 'status'})['present']['mirror'], None)
        connection, _ = events.accept()
        self.addCleanup(connection.close)
        self.monitors.write_text(json.dumps(MONITORS))
        connection.sendall(b'activewindowv2>>abc\nmonitoraddedv2>>1,HDMI-A-1,Dell Inc. DELL S2817Q\n')
        self.wait_for('the mirror', lambda: self.status()['present']['mirror'] == {'from': 'eDP-1', 'to': 'HDMI-A-1'})
        connection.sendall(b'openwindow>>5a5a,1,at.yrlf.wl_mirror,Wayland Mirror\n')
        time.sleep(0.3)
        connection.sendall(b'closewindow>>5a5a\n')
        self.wait_for('the closed mirror', lambda: self.status()['present']['mirror'] is None)
        # SIGTERM (present off, logout): everything is let go and the unit's cleanup releases the lease.
        os.kill(worker.pid, signal.SIGTERM)
        self.assertEqual(worker.wait(timeout=15), 0, (self.folder / 'worker.log').read_text())
        self.assertFalse((self.state / 'present.sock').exists())
        self.wait_for('the inhibitor to be released', lambda: 'released' in self.logind_log.read_text())
        with self.assertRaises(Exception):
            bus.call_sync('org.mpris.MediaPlayer2.goose_slides', '/org/mpris/MediaPlayer2',
                          'org.mpris.MediaPlayer2.Player', 'Next', None, None, Gio.DBusCallFlags.NO_AUTO_START, 2000, None)
        self.released(core)

    def test_a_presentation_for_a_pdf_ends_with_pdfpc(self):
        # No logind on this bus: presenting goes on without the inhibitor.
        self.monitors.write_text(json.dumps(MONITORS))
        pdfpc = strict_pdfpc(self.bin, then='import time\ntime.sleep(1.5)')
        self.tools['PDFPC'] = str(pdfpc)
        talk = self.folder / 'Talk.pdf'
        talk.write_bytes(b'%PDF-1.5\n')
        worker, _ = self.start_worker(origin='pdf', mirror=False)
        self.assertIsNone(self.status()['present']['mirror'], 'a PDF is presented without the mirror')
        core = self.core()
        request = {'op': 'pdf', 'path': str(talk), 'presenter': PANEL, 'presentation': PROJECTOR}
        self.assertEqual(core.ask_worker(request), {'ok': True})
        self.wait_for('pdfpc', lambda: calls(self.bin, 'pdfpc'))
        self.assertEqual(calls(self.bin, 'pdfpc'),
                         [['--presenter-screen=' + PANEL, '--presentation-screen=' + PROJECTOR, '--', str(talk)]])
        self.assertTrue(self.status()['present']['pdf'])
        self.assertEqual(worker.wait(timeout=15), 0, 'the presentation ended with its PDF')
        self.assertIn('no inhibitor', (self.folder / 'worker.log').read_text())
        self.assertFalse(core.presenting_now(), 'its lease names no live worker (status.json follows at the cleanup)')
        self.released(core)
        self.assertEqual(calls(self.bin, 'notify-send'), [], 'a PDF that was shown is no failure')

    def test_a_pdf_pdfpc_cannot_show_is_reported_when_the_presentation_has_ended(self):
        # What the first version's monitor numbers did, end to end: pdfpc gives up at once.
        self.monitors.write_text(json.dumps(MONITORS))
        self.tools['PDFPC'] = str(strict_pdfpc(self.bin, then='import time\ntime.sleep(1.5)'))
        talk = self.folder / 'Talk.pdf'
        talk.write_bytes(b'%PDF-1.5\n')
        worker, _ = self.start_worker(origin='pdf', mirror=False)
        core = self.core()
        request = {'op': 'pdf', 'path': str(talk), 'presenter': PANEL, 'presentation': 'Projector 9000'}
        self.assertEqual(core.ask_worker(request), {'ok': True})
        self.assertEqual(worker.wait(timeout=15), 0, 'the presentation ended with its PDF')
        self.assertIn('pdfpc ended with status 1', (self.folder / 'worker.log').read_text())
        lease = json.loads((self.state / 'control.json').read_text())['holders']['present']
        self.assertEqual((lease['pdf'], lease['pdf_failed']), (False, True))
        self.assertEqual(calls(self.bin, 'notify-send'), [], 'not while presentation mode still clears notifications')
        self.released(core)
        (argv,) = calls(self.bin, 'notify-send')
        self.assertEqual(argv[-1], 'pdfpc could not show that PDF.')
        self.assertNotIn('Talk', (self.folder / 'worker.log').read_text())


if __name__ == '__main__':
    unittest.main()
