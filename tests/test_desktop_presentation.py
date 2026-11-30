"""desktop-presentation: the lease holders and what status.json says, presenting (the transient unit, its cleanup),
the phone clicker's routing, zoom, the mirror commands, pdfpc's screens, the settings and the present menu.

Nothing reaches the desktop: the module's state folder, settings file and every tool it runs (systemd-run,
systemctl, hyprctl, busctl, wl-present, pdfpc, zenity, the overlay, the preview helpers) are temporary stand-ins
that record what they were asked; desktop-notifications is never run; menus go to a fake palette socket.

    python3 -m unittest tests.test_desktop_presentation
"""
import importlib.machinery
import importlib.util
import json
import os
from pathlib import Path
import socket
import stat
import sys
import tempfile
import threading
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
    keep, sys.dont_write_bytecode = sys.dont_write_bytecode, True
    try:
        loader.exec_module(module)
    finally:
        sys.dont_write_bytecode = keep
    return module


KIT = load('lucide_for_presentation_tests', LUCIDE).CANONICAL
# The live layout (hyprctl -j monitors, 2026-10-13), with the fields presenting reads.
MONITORS = [
    {'id': 0, 'name': 'eDP-1', 'x': -6, 'y': 360, 'width': 1920, 'height': 1080, 'disabled': False,
     'mirrorOf': 'none', 'make': 'BOE', 'model': 'NE156FHM-NX6', 'description': 'BOE NE156FHM-NX6'},
    {'id': 1, 'name': 'HDMI-A-1', 'x': -2566, 'y': 0, 'width': 2560, 'height': 1440, 'disabled': False,
     'mirrorOf': 'none', 'make': 'Dell Inc.', 'model': 'DELL S2817Q',
     'description': 'Dell Inc. DELL S2817Q J42MC84K279I'},
]
# `pdfpc -M` in pdfpc 4.7's format (' %d: %c %s \t[...]': %c is '*' on the primary monitor, %s the model).
PDFPC_M = ('Monitors: 2\n 0: * NE156FHM-NX6 \t[1920x1080+-6+360@144Hz \tscale=100%]\n'
           ' 1:   DELL S2817Q \t[2560x1440+-2566+0@60Hz \tscale=100%]\n')
PANEL, PROJECTOR = 'NE156FHM-NX6', 'DELL S2817Q'


def fake_tool(folder, name, body='', status=0):
    """A stand-in program: records its argv as a JSON line in <name>.log, then runs `body` (Python, with `argv`)."""
    path = folder / name
    record = folder / (name + '.log')
    path.write_text('#!/usr/bin/python3 -I\nimport json, sys\nargv = sys.argv[1:]\n'
                    f'with open({str(record)!r}, "a") as out:\n    out.write(json.dumps(argv) + "\\n")\n'
                    + body + f'\nsys.exit({status})\n')
    path.chmod(0o755)
    return path


STRICT_PDFPC = r'''import re
LISTING = %r
if argv == ["-M"]:
    print(LISTING, end="")
    sys.exit(0)
# pdfpc 4.7 (src/pdfpc.vala) compares --presenter-screen and --presentation-screen (-1, -2) with each monitor's model
# and ends with this message and status 1 when none matches; a number is no model.
models = [match[1] for match in re.finditer(r"^ ?\d+: [* ] (.*?) \t\[", LISTING, re.M)]
wanted, index = [], 0
while index < len(argv) and argv[index] != "--":
    arg = argv[index]
    for flag, short in (("--presenter-screen", "-1"), ("--presentation-screen", "-2")):
        if arg.startswith(flag + "="):
            wanted.append(arg.split("=", 1)[1])
        elif arg in (flag, short):
            index += 1
            wanted.append(argv[index])
    index += 1
for name in wanted:
    if name not in models:
        print('Monitor "%%s" not found' %% name, file=sys.stderr)
        sys.exit(1)
'''


def strict_pdfpc(folder, name='pdfpc', listing=PDFPC_M, then=''):
    """A stand-in pdfpc that checks its screens the way pdfpc 4.7 does: `-M` lists `listing`, and a screen that names
    no listed model ends it at once with 'Monitor "X" not found' and status 1; otherwise `then` (Python) runs."""
    return fake_tool(folder, name, STRICT_PDFPC % listing + then)


def calls(folder, name):
    record = folder / (name + '.log')
    return [json.loads(line) for line in record.read_text().splitlines()] if record.exists() else []


class Case(unittest.TestCase):
    """A fresh module with its state folder, settings and tools in a temporary folder."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='present-', dir=os.environ.get('TMPDIR') or None)
        self.addCleanup(self.tmp.cleanup)
        self.folder = Path(self.tmp.name)
        self.runtime = self.folder / 'run'
        self.runtime.mkdir(mode=0o700)
        self.bin = self.folder / 'bin'
        self.bin.mkdir()
        env = mock.patch.dict(os.environ, {'XDG_RUNTIME_DIR': str(self.runtime), 'HOME': str(self.folder),
                                           'HYPRLAND_INSTANCE_SIGNATURE': 'test_signature',
                                           'DBUS_SESSION_BUS_ADDRESS': 'unix:path=%s/no-bus' % self.runtime})
        env.start()
        self.addCleanup(env.stop)
        for name in ('WAYLAND_DISPLAY', 'DISPLAY'):
            os.environ.pop(name, None)
        self.p = load('desktop_presentation_under_test', BIN / 'desktop-presentation')
        tools = {
            'RUNTIME': self.runtime, 'ROOT': self.runtime / 'desktop-presentation',
            'SETTINGS': self.folder / 'config/present.json', 'OVERLAY_STATUS': self.runtime / 'overlay-status.json',
            'PHONE_STATUS': self.runtime / 'desktop-phone' / 'status.json',
            'CLIPBOARD': str(fake_tool(self.bin, 'desktop-clipboard')),
            'DICTATION': str(self.bin / 'no-dictation'), 'SHARE': str(self.bin / 'no-share'),
            'OVERLAY': str(self.bin / 'no-overlay'), 'GOOSE_PICK': str(GOOSE_PICK),
            'SYSTEMD_RUN': str(fake_tool(self.bin, 'systemd-run')),
            'SYSTEMCTL': str(fake_tool(self.bin, 'systemctl', 'print("ActiveState=inactive")')),
            'HYPRCTL': str(self.hyprctl()), 'BUSCTL': str(fake_tool(self.bin, 'busctl', status=1)),
            'WL_PRESENT': str(fake_tool(self.bin, 'wl-present')), 'PDFPC': str(self.pdfpc()),
            'ZENITY': str(fake_tool(self.bin, 'zenity', status=1)), 'NOTIFY_SEND': str(fake_tool(self.bin, 'notify-send')),
        }
        for name, value in tools.items():
            patcher = mock.patch.object(self.p, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)
        self.notifications = self.patch('notifications', return_value=True)
        # The live /proc is never scanned for wl-mirror: a test must not signal a real mirror.
        self.scan_mirrors = self.p.mirror_processes
        self.mirrors = self.patch('mirror_processes', return_value=[])

    def hyprctl(self, monitors=MONITORS, repl='STARTED', clients=(), key='SENT', name='hyprctl'):
        """A stand-in hyprctl: the monitors and clients given, `ok` for eval, and for repl `key` for a key that is
        sent (SENT or REFUSED) and `repl` for anything else (goose_mirror.start's answer)."""
        body = (f'MONITORS = {json.dumps(monitors)!r}\nCLIENTS = {json.dumps(list(clients))!r}\n'
                'if argv[:2] == ["-j", "monitors"]: print(MONITORS)\n'
                'elif argv[:2] == ["-j", "clients"]: print(CLIENTS)\n'
                'elif argv[:2] == ["-j", "getoption"]: print(json.dumps({"option": argv[2], "float": 1.0}))\n'
                'elif argv[:1] == ["eval"]: print("ok")\n'
                f'elif argv[:1] == ["repl"] and "send_shortcut" in argv[1]: print({key!r})\n'
                f'elif argv[:1] == ["repl"]: print({repl!r})\n')
        return fake_tool(self.bin, name, body)

    def pdfpc(self):
        return strict_pdfpc(self.bin)

    def patch(self, name, *args, **kwargs):
        patcher = mock.patch.object(self.p, name, *args, **kwargs)
        value = patcher.start()
        self.addCleanup(patcher.stop)
        return value

    def lease(self, **extra):
        """A lease of this test process (a live pid with its real start time)."""
        return dict({'pid': os.getpid(), 'start': self.p.process_start(os.getpid()), 'since': 1760000000}, **extra)

    def dead_lease(self, **extra):
        return dict({'pid': os.getpid(), 'start': 'not-its-start-time', 'since': 1760000000}, **extra)

    def write_control(self, control):
        self.p.initialize()
        self.p.atomic_json(self.p.ROOT / 'control.json', control)

    def control(self):
        return json.loads((self.p.ROOT / 'control.json').read_text())

    def status(self):
        return json.loads((self.p.ROOT / 'status.json').read_text())


class DesiredTest(Case):
    def test_nothing_held_is_ready(self):
        state = self.p.desired({'mode': 'auto'})
        self.assertEqual((state['active'], state['reason'], state['present']),
                         (False, 'Ready for recording / sharing', self.p.IDLE_PRESENT))

    def test_a_live_present_lease_turns_automatic_privacy_on(self):
        state = self.p.desired({'mode': 'auto', 'holders': {'present': self.lease()}})
        self.assertEqual((state['active'], state['reason']), (True, 'Presenting'))
        self.assertEqual(state['present'], {'active': True, 'since': 1760000000, 'mirror': None, 'clicker': False,
                                            'pdf': False, 'frozen': False})

    def test_what_the_worker_published_shows(self):
        lease = self.lease(mirror={'from': 'eDP-1', 'to': 'HDMI-A-1'}, clicker=True, pdf=True, frozen=True, mirrored=True)
        present = self.p.desired({'mode': 'on', 'holders': {'present': lease}})['present']
        self.assertEqual(present, {'active': True, 'since': 1760000000, 'mirror': {'from': 'eDP-1', 'to': 'HDMI-A-1'},
                                   'clicker': True, 'pdf': True, 'frozen': True})

    def test_odd_published_values_are_dropped(self):
        for since in (float('inf'), float('nan'), -5, True):
            self.assertIsNone(self.p.desired({'holders': {'present': self.lease(since=since)}})['present']['since'])
        lease = self.lease(mirror={'from': 'eDP-1', 'to': 'HDMI A 1"'}, clicker='yes', frozen=True, since='today')
        present = self.p.desired({'mode': 'on', 'holders': {'present': lease}})['present']
        self.assertEqual((present['mirror'], present['clicker'], present['frozen'], present['since']),
                         (None, False, False, None))

    def test_a_dead_worker_is_no_presentation(self):
        state = self.p.desired({'mode': 'auto', 'holders': {'present': self.dead_lease()}})
        self.assertEqual((state['active'], state['present']['active']), (False, False))
        self.assertEqual(self.p.desired({'mode': 'on', 'holders': {'present': self.dead_lease()}})['reason'], 'Manual')

    def test_privacy_switched_off_while_presenting(self):
        state = self.p.desired({'mode': 'off', 'holders': {'present': self.lease()}})
        self.assertEqual((state['active'], state['reason'], state['present']['active']),
                         (False, 'Manually disabled', True))

    def test_the_recording_lease_keeps_its_old_slot(self):
        control = {'mode': 'auto', 'recording': self.lease(), 'holders': {'present': self.lease()}}
        self.assertEqual(sorted(self.p.holders(control)), ['present', 'recording'])
        state = self.p.desired(control)
        self.assertEqual((state['recording'], state['reason']), (True, 'Presenting'))
        self.assertEqual(self.p.desired({'recording': self.lease()})['reason'], 'Recording')

    def test_malformed_holders_are_nobody(self):
        for holders in ([], 'present', {'present': 'pid'}, {'present': None}, {'other': self.lease()}):
            with self.subTest(holders=holders):
                self.assertEqual(self.p.holders({'holders': holders}), {})
                self.assertFalse(self.p.desired({'holders': holders})['active'])

    def test_unknown_modes_still_raise(self):
        with self.assertRaises(self.p.PresentationError):
            self.p.desired({'mode': 'presenting'})


class ReconcileTest(Case):
    def test_status_carries_the_presentation_and_a_dead_lease_stays_for_cleanup(self):
        self.write_control({'mode': 'on', 'holders': {'present': self.lease(clicker=True)}})
        state = self.p.reconcile()
        self.assertTrue(self.status()['present']['active'])
        self.assertEqual(state['reason'], 'Presenting')
        dead = self.dead_lease(mirrored=True)
        self.write_control({'mode': 'on', 'holders': {'present': dead}, 'recording': self.dead_lease()})
        self.p.reconcile()
        control = self.control()
        self.assertEqual(control['holders']['present'], dead, 'the cleanup still needs it')
        self.assertNotIn('recording', control, 'a dead recording lease goes as before')
        self.assertEqual(self.status()['present'], self.p.IDLE_PRESENT)

    def test_the_share_card_hides_with_the_other_previews_once_installed(self):
        self.write_control({'mode': 'auto'})
        self.p.reconcile()
        self.p.reconcile(lambda c: c.update(mode='on'))
        self.assertEqual(calls(self.bin, 'desktop-clipboard'), [['hide']])
        self.assertFalse(self.status()['preview_error'])
        share = fake_tool(self.bin, 'desktop-share', status=1)
        self.patch('SHARE', str(share))
        self.p.reconcile(lambda c: c.update(mode='off'))
        self.p.reconcile(lambda c: c.update(mode='on'))
        self.assertEqual(calls(self.bin, 'desktop-share'), [['hide']])
        self.assertTrue(self.status()['preview_error'], 'a share card that would not close blocks recording')


class PresentOnOffTest(Case):
    def test_present_on_starts_the_unit_and_waits_for_it(self):
        self.patch('reconcile', return_value=self.p.desired({'mode': 'auto'}))
        self.p.present_on()
        (argv,) = calls(self.bin, 'systemd-run')
        self.assertEqual(argv, [
            '--user', '--quiet', '--collect', '--service-type=notify', '--unit=goose-present.service',
            '--description=GoOSe presenting', '--property=PartOf=graphical-session.target',
            '--property=After=graphical-session.target', '--property=TimeoutStartSec=20s',
            '--property=TimeoutStopSec=30s', '--property=UMask=0077', '--property=StandardInput=null',
            '--property=NotifyAccess=main',
            '--property=ExecStopPost=/home/xhr1s/.local/bin/desktop-presentation _present-cleanup',
            '--', '/home/xhr1s/.local/bin/desktop-presentation', '_present-worker', '--origin=manual'])
        self.assertFalse(any('NoNewPrivileges' in arg for arg in argv))

    def test_the_mirror_and_screen_requests_reach_the_worker_argv(self):
        self.patch('reconcile', return_value=self.p.desired({'mode': 'auto'}))
        self.p.present_on(mirror=True, target='HDMI-A-1')
        self.p.present_on(mirror=False, origin='pdf')
        first, second = calls(self.bin, 'systemd-run')
        self.assertEqual(first[-3:], ['--origin=manual', '--mirror', '--to=HDMI-A-1'])
        self.assertEqual(second[-2:], ['--origin=pdf', '--no-mirror'])
        with self.assertRaises(self.p.PresentationError):
            self.p.present_on(target='HDMI-A-1; reboot')

    def test_a_running_presentation_is_not_started_twice(self):
        self.patch('reconcile', return_value=self.p.desired({'mode': 'on', 'holders': {'present': self.lease()}}))
        ask = self.patch('ask_worker', return_value={'ok': True})
        self.p.present_on()
        ask.assert_not_called()
        self.p.present_on(mirror=True, target='HDMI-A-1')
        ask.assert_called_once_with({'op': 'mirror', 'arg': 'on', 'to': 'HDMI-A-1'})
        self.assertEqual(calls(self.bin, 'systemd-run'), [])

    def test_a_presentation_still_starting_is_waited_for_not_started_again(self):
        counter = self.folder / 'asked'
        body = (f'import os\nPATH = {str(counter)!r}\nn = int(open(PATH).read()) if os.path.exists(PATH) else 0\n'
                'open(PATH, "w").write(str(n + 1))\nprint("ActiveState=" + ("activating" if n < 2 else "active"))')
        self.patch('SYSTEMCTL', str(fake_tool(self.bin, 'starting-systemctl', body)))
        self.patch('reconcile', return_value=self.p.desired({'mode': 'auto'}))
        ask = self.patch('ask_worker', return_value={'ok': True})
        self.p.present_on(mirror=True)
        self.assertEqual(counter.read_text(), '3', 'asked until it was up')
        ask.assert_called_once_with({'op': 'mirror', 'arg': 'on', 'to': None})
        self.assertEqual(calls(self.bin, 'systemd-run'), [])

    def test_a_unit_that_does_not_start_is_an_error(self):
        self.patch('reconcile', return_value=self.p.desired({'mode': 'auto'}))
        self.patch('SYSTEMD_RUN', str(fake_tool(self.bin, 'failing-run', status=1)))
        with self.assertRaisesRegex(self.p.PresentationError, 'Presenting could not start'):
            self.p.present_on()

    def started(self, mirror=None):
        """reconcile before the start (nothing presents), then the new presentation (with `mirror` published)."""
        before = self.p.desired({'mode': 'auto'})
        after = self.p.desired({'mode': 'on', 'holders': {'present': self.lease(mirror=mirror)}})
        return self.patch('reconcile', side_effect=[before] + [after] * 4)

    def test_an_explicit_mirror_that_did_not_start_says_why(self):
        # The supervisor's first try only logs; the command asks again so that the reason reaches the user.
        self.started()
        ask = self.patch('ask_worker', side_effect=self.p.PresentationError(self.p.mirror_problem('NO_TARGET')))
        off = self.patch('present_off')
        with self.assertRaisesRegex(self.p.PresentationError, 'Connect a projector'):
            self.p.present_on(mirror=True, target='HDMI-A-1')
        ask.assert_called_once_with({'op': 'mirror', 'arg': 'on', 'to': 'HDMI-A-1'})
        off.assert_not_called()                    # present on --mirror: the presentation itself goes on

    def test_a_presentation_started_only_for_its_mirror_ends_with_it(self):
        self.started()
        self.patch('ask_worker', side_effect=self.p.PresentationError(self.p.mirror_problem(None)))
        off = self.patch('present_off')
        with self.assertRaisesRegex(self.p.PresentationError, 'Super\\+Shift\\+R'):
            self.p.present_on(mirror=True, for_mirror=True)
        off.assert_called_once_with()

    def test_a_mirror_that_started_with_the_presentation_is_not_asked_for_twice(self):
        self.started(mirror={'from': 'eDP-1', 'to': 'HDMI-A-1'})
        ask = self.patch('ask_worker')
        state = self.p.present_on(mirror=True, for_mirror=True)
        ask.assert_not_called()
        self.assertEqual(state['present']['mirror'], {'from': 'eDP-1', 'to': 'HDMI-A-1'})
        self.started()
        self.p.present_on()                          # no mirror asked for: none is chased
        ask.assert_not_called()

    def test_present_off_stops_the_unit_and_toggle_follows_the_state(self):
        self.patch('SYSTEMCTL', str(fake_tool(self.bin, 'active-systemctl', 'print("ActiveState=active")')))
        cleanup = self.patch('cleanup', return_value=False)
        self.p.present_off()
        self.assertIn(['--user', 'stop', 'goose-present.service'], calls(self.bin, 'active-systemctl'))
        cleanup.assert_called_once_with()
        on, off = self.patch('present_on'), self.patch('present_off')
        self.write_control({'mode': 'auto'})
        self.p.present_toggle()
        on.assert_called_once_with()
        self.write_control({'mode': 'on', 'holders': {'present': self.lease()}})
        self.p.present_toggle()
        off.assert_called_once_with()


class StartStopEdgesTest(Case):
    def test_present_off_still_stops_when_systemctl_does_not_say(self):
        self.patch('SYSTEMCTL', str(fake_tool(self.bin, 'mute-systemctl', status=1)))
        cleanup = self.patch('cleanup', return_value=False)
        self.p.present_off()
        self.assertIn(['--user', 'stop', 'goose-present.service'], calls(self.bin, 'mute-systemctl'))
        cleanup.assert_called_once_with()
        self.write_control({'mode': 'on', 'holders': {'present': self.lease()}})
        with self.assertRaisesRegex(self.p.PresentationError, 'did not stop'):
            self.p.present_off()

    def test_a_presentation_started_for_a_pdf_that_does_not_open_ends(self):
        pdf = self.folder / 'talk.pdf'
        pdf.write_bytes(b'%PDF-1.4\n')
        self.patch('reconcile', return_value=self.p.desired({'mode': 'auto'}))
        on, off = self.patch('present_on'), self.patch('present_off')
        self.patch('ask_worker', side_effect=self.p.PresentationError('pdfpc could not start.'))
        with self.assertRaisesRegex(self.p.PresentationError, 'pdfpc could not start'):
            self.p.pdf(str(pdf))
        on.assert_called_once_with(mirror=False, origin='pdf')
        off.assert_called_once_with()

    def test_a_pdf_that_does_not_open_in_a_running_presentation_leaves_it_running(self):
        pdf = self.folder / 'talk.pdf'
        pdf.write_bytes(b'%PDF-1.4\n')
        self.patch('reconcile', return_value=self.p.desired({'mode': 'on', 'holders': {'present': self.lease()}}))
        off = self.patch('present_off')
        self.patch('ask_worker', side_effect=self.p.PresentationError('pdfpc could not start.'))
        with self.assertRaises(self.p.PresentationError):
            self.p.pdf(str(pdf))
        off.assert_not_called()

    def test_a_request_waits_for_a_presentation_that_is_still_starting(self):
        settled = self.patch('settled_unit_state', return_value='inactive')
        with self.assertRaisesRegex(self.p.PresentationError, 'No presentation is running'):
            self.p.ask_worker({'op': 'status'})
        settled.assert_called_once_with()


class CleanupTest(Case):
    def hyprctl_calls(self):
        return calls(self.bin, 'hyprctl')

    def test_nothing_to_clean_without_a_lease_or_with_a_live_worker(self):
        self.write_control({'mode': 'on'})
        self.assertFalse(self.p.cleanup())
        self.write_control({'mode': 'on', 'holders': {'present': self.lease(mirrored=True)}})
        self.assertFalse(self.p.cleanup())
        self.assertEqual(self.hyprctl_calls(), [])
        self.assertEqual(self.control()['mode'], 'on')

    def test_the_mirror_overlay_and_zoom_go_before_privacy_returns_to_automatic(self):
        order = []
        overlay = fake_tool(self.bin, 'desktop-present-overlay')
        self.patch('OVERLAY', str(overlay))
        real_eval, real_reconcile = self.p.lua_eval, self.p.reconcile
        self.patch('lua_eval', side_effect=lambda code: order.append(('eval', code)) or real_eval(code))
        self.patch('overlay', side_effect=lambda *argv: order.append(('overlay',) + argv))
        self.patch('reconcile', side_effect=lambda *a, **k: order.append(('reconcile',)) or real_reconcile(*a, **k))
        lease = self.dead_lease(mirrored=True)
        self.write_control({'mode': 'off', 'holders': {'present': lease}, 'sharing_count': 0})
        self.assertTrue(self.p.cleanup())
        self.assertEqual(order, [('eval', self.p.STOP_MIRROR), ('overlay', 'quit'), ('eval', self.p.RESET_ZOOM),
                                 ('reconcile',)])
        control = self.control()
        self.assertEqual((control['mode'], 'holders' in control), ('auto', False))
        self.assertFalse(self.status()['present']['active'])

    def test_a_presentation_that_never_mirrored_leaves_mirrors_alone(self):
        self.write_control({'mode': 'on', 'holders': {'present': self.dead_lease(mirrored=False)}})
        self.assertTrue(self.p.cleanup())
        evals = [argv[1] for argv in self.hyprctl_calls() if argv[0] == 'eval']
        self.assertEqual(evals, [self.p.RESET_ZOOM])

    def test_a_manual_on_from_before_comes_back(self):
        for before, after in (('on', 'on'), ('off', 'auto'), ('auto', 'auto'), (None, 'auto')):
            with self.subTest(before=before):
                self.write_control({'mode': 'on', 'holders': {'present': self.dead_lease(mode_before=before)}})
                self.assertTrue(self.p.cleanup())
                self.assertEqual(self.control()['mode'], after)

    def test_a_mirror_hyprland_does_not_close_is_ended_by_pid(self):
        kills = []
        self.mirrors.side_effect = [[424242]] * 10 + [[]]
        with mock.patch.object(self.p.os, 'kill', side_effect=lambda pid, sig: kills.append((pid, sig))), \
                mock.patch.object(self.p.time, 'sleep'):
            self.write_control({'mode': 'on', 'holders': {'present': self.dead_lease(mirrored=True)}})
            self.assertTrue(self.p.cleanup())
        self.assertEqual(kills, [(424242, self.p.signal.SIGTERM)])
        self.assertEqual(self.control()['mode'], 'auto')

    def test_a_mirror_that_will_not_close_keeps_presentation_mode_on(self):
        self.mirrors.return_value = [424242]
        with mock.patch.object(self.p.os, 'kill'), mock.patch.object(self.p.time, 'sleep'):
            self.write_control({'mode': 'on', 'holders': {'present': self.dead_lease(mirrored=True)}})
            self.assertTrue(self.p.cleanup())
        control = self.control()
        self.assertEqual((control['mode'], 'holders' in control), ('on', False))
        self.assertEqual((self.status()['active'], self.status()['present']['active']), (True, False))

    def test_the_wl_mirror_scan_is_this_users_and_by_program_name(self):
        proc = self.folder / 'proc'                # the real scan, against a fake /proc
        for pid, argv in ((10, b'/usr/bin/wl-mirror\0-S\0eDP-1\0'), (11, b'/usr/bin/foot\0'), (12, b'wl-mirror\0'),
                          (13, b'/usr/bin/wl-mirror-helper\0')):
            (proc / str(pid)).mkdir(parents=True)
            (proc / str(pid) / 'cmdline').write_bytes(argv)
        (proc / 'self').mkdir()
        (proc / '14').mkdir()                       # a process that is gone: no cmdline
        self.assertEqual(sorted(self.scan_mirrors(proc)), [10, 12])

    def test_a_desktop_that_is_going_away_still_releases_the_lease(self):
        self.patch('HYPRCTL', str(self.bin / 'gone'))
        self.write_control({'mode': 'on', 'holders': {'present': self.dead_lease(mirrored=True)}})
        self.assertTrue(self.p.cleanup())
        self.assertEqual(self.control()['mode'], 'auto')

    def test_a_pdf_pdfpc_could_not_show_is_reported_once_presentation_mode_is_back(self):
        order = []
        real_reconcile = self.p.reconcile
        self.patch('reconcile', side_effect=lambda *a, **k: order.append('reconcile') or real_reconcile(*a, **k))
        self.patch('notify', side_effect=lambda message: order.append(message))
        self.write_control({'mode': 'auto', 'holders': {'present': self.dead_lease(pdf_failed=True)}})
        self.assertTrue(self.p.cleanup())
        # After presentation mode ends: its end clears the notifications on screen.
        self.assertEqual(order, ['reconcile', 'pdfpc could not show that PDF.'])
        self.assertFalse(self.p.cleanup(), 'reported once')
        self.assertEqual(order[2:], [])
        self.write_control({'mode': 'auto', 'holders': {'present': self.dead_lease(pdf=True)}})
        self.assertTrue(self.p.cleanup())
        self.assertEqual(order[2:], ['reconcile'], 'a PDF that ended as it should is not reported')

    def test_the_report_gets_through_presentation_mode(self):
        self.write_control({'mode': 'auto', 'holders': {'present': self.dead_lease(pdf_failed=True)}})
        self.p.cleanup()
        (argv,) = calls(self.bin, 'notify-send')
        self.assertEqual(argv, ['--app-name=Presenting', '--category=goose.presenting', '--expire-time=6000', '--',
                                'Presenting', 'pdfpc could not show that PDF.'])


class RemoteTest(Case):
    def presenting(self):
        self.write_control({'mode': 'on', 'holders': {'present': self.lease()}})

    def test_not_presenting_ignores_the_click(self):
        self.write_control({'mode': 'on'})
        reconcile = self.patch('reconcile')
        self.assertEqual(self.p.remote('next'), 3)
        self.write_control({'mode': 'on', 'holders': {'present': self.dead_lease()}})
        self.assertEqual(self.p.remote('next'), 3)
        reconcile.assert_not_called()
        self.assertEqual((calls(self.bin, 'busctl'), calls(self.bin, 'hyprctl')), ([], []))
        (self.p.ROOT / 'control.json').write_text('{broken')
        self.assertEqual(self.p.remote('next'), 3, 'an unreadable state fails closed')

    def test_pdfpc_takes_its_action_over_dbus_and_nothing_starts_it(self):
        self.presenting()
        self.patch('BUSCTL', str(fake_tool(self.bin, 'busctl-ok')))
        for action, expected in (('next', 'next'), ('prev', 'prev'), ('first', 'gotoFirst'), ('last', 'gotoLast'),
                                 ('blank', 'blank')):
            self.assertEqual(self.p.remote(action), 0)
            self.assertEqual(calls(self.bin, 'busctl-ok')[-1],
                             ['--user', 'call', '--auto-start=no', '--timeout=2', 'io.github.pdfpc', '/io/github/pdfpc',
                              'io.github.pdfpc', 'TriggerAction', 's', expected])
        self.assertEqual(calls(self.bin, 'hyprctl'), [])

    def test_anything_else_gets_the_key(self):
        self.presenting()
        for action, key in (('next', 'Next'), ('prev', 'Prior'), ('first', 'Home'), ('last', 'End'), ('blank', 'b')):
            self.assertEqual(self.p.remote(action), 0)
            argv = calls(self.bin, 'hyprctl')[-1]
            self.assertEqual(argv[0], 'repl')
            self.assertIn('send_shortcut({mods = "", key = "%s", window = target})' % key, argv[1])
            self.assertIn('at.yrlf.wl_mirror', argv[1], 'a focused mirror passes the key to the window behind it')

    def test_a_refused_key_is_an_error(self):
        self.presenting()
        self.patch('HYPRCTL', str(self.hyprctl(key='REFUSED', name='refusing-hyprctl')))
        with self.assertRaisesRegex(self.p.PresentationError, 'did not take the click'):
            self.p.remote('next')
        with self.assertRaises(self.p.PresentationError):
            self.p.remote('reboot')

    def test_the_command_line_exit_codes(self):
        self.write_control({'mode': 'on'})
        with mock.patch('sys.stderr'):
            self.assertEqual(self.p.main(['remote', 'next']), 3)
        self.presenting()
        self.assertEqual(self.p.main(['remote', 'next']), 0)
        with mock.patch('sys.stderr'):
            self.assertEqual(self.p.main(['remote', 'sideways']), 1)


class ZoomAndEnvironmentTest(Case):
    def test_zoom_runs_the_module_functions(self):
        for action, code in (('in', 'goose_zoom.step(1.25)'), ('out', 'goose_zoom.step(0.8)'),
                             ('toggle', 'goose_zoom.toggle(2)'), ('reset', 'goose_zoom.reset()')):
            self.p.zoom(action)
            self.assertEqual(calls(self.bin, 'hyprctl')[-1], ['eval', code])
        self.patch('HYPRCTL', str(fake_tool(self.bin, 'old-hyprctl', 'print("error: attempt to index a nil value")', 7)))
        with self.assertRaisesRegex(self.p.PresentationError, 'Super\\+Shift\\+R'):
            self.p.zoom('in')
        with self.assertRaises(self.p.PresentationError):
            self.p.zoom('sideways')
        self.assertEqual(self.p.zoom_factor(), 1.0)

    def test_tools_get_the_session_environment_and_nothing_else(self):
        os.environ['SECRET_TOKEN'] = 'x'
        os.environ['WAYLAND_DISPLAY'] = 'wayland-1'
        env = self.p.session_env()
        self.assertNotIn('SECRET_TOKEN', env)
        self.assertEqual((env['PATH'], env['WAYLAND_DISPLAY'], env['HYPRLAND_INSTANCE_SIGNATURE']),
                         ('/usr/bin:/bin', 'wayland-1', 'test_signature'))

    def test_a_run_command_without_hyprlands_signature_finds_it(self):
        os.environ.pop('HYPRLAND_INSTANCE_SIGNATURE')
        self.assertNotIn('HYPRLAND_INSTANCE_SIGNATURE', self.p.session_env())
        for name in ('old_one', 'new_one'):
            folder = self.runtime / 'hypr' / name
            folder.mkdir(parents=True)
            (folder / '.socket.sock').touch()
            os.utime(folder, (1000, 1000) if name == 'old_one' else None)
        (self.runtime / 'hypr' / 'bad name').mkdir()
        self.assertEqual(self.p.session_env()['HYPRLAND_INSTANCE_SIGNATURE'], 'new_one')


class MirrorTest(Case):
    def state(self, mirror=None, active=True):
        lease = self.lease(mirror=mirror) if active else None
        return self.p.desired({'mode': 'on' if active else 'auto', 'holders': {'present': lease} if lease else {}})

    def test_mirroring_without_a_presentation_starts_one(self):
        self.patch('reconcile', return_value=self.state(active=False))
        on = self.patch('present_on')
        self.p.mirror('on', 'HDMI-A-1')
        on.assert_called_once_with(mirror=True, target='HDMI-A-1', for_mirror=True)
        self.p.mirror('toggle')
        self.assertEqual(on.call_args, mock.call(mirror=True, target=None, for_mirror=True))

    def test_nothing_to_mirror_to_starts_nothing(self):
        self.patch('reconcile', return_value=self.state(active=False))
        on = self.patch('present_on')
        for monitors, target, words in ((MONITORS[:1], None, 'Connect a projector'),
                                        (MONITORS, 'DP-9', 'Connect a projector'),
                                        (MONITORS[1:], None, 'no laptop screen')):
            with self.subTest(words=words, target=target):
                self.patch('HYPRCTL', str(self.hyprctl(monitors=monitors, name='h%d' % len(monitors))))
                with self.assertRaisesRegex(self.p.PresentationError, words):
                    self.p.mirror('on', target)
        self.patch('HYPRCTL', str(fake_tool(self.bin, 'mute-hyprctl', status=1)))
        with self.assertRaisesRegex(self.p.PresentationError, 'not answering'):
            self.p.mirror('toggle')
        on.assert_not_called()
        self.assertEqual(calls(self.bin, 'systemd-run'), [])

    def test_the_command_line_says_why_and_leaves_no_presentation(self):
        # Before the fix: `mirror toggle` with no projector started a presentation, exit 0, no word.
        self.patch('HYPRCTL', str(self.hyprctl(monitors=MONITORS[:1], name='alone-hyprctl')))
        self.write_control({'mode': 'auto'})
        with mock.patch('sys.stderr'):
            self.assertEqual(self.p.main(['--notify-errors', 'mirror', 'toggle']), 1)
        self.assertEqual(calls(self.bin, 'notify-send')[0][-1], 'Connect a projector or another screen first.')
        self.assertEqual(calls(self.bin, 'systemd-run'), [])
        self.assertFalse(self.status()['active'])

    def test_the_words_are_the_supervisors(self):
        for answer in (None, 'NO_SOURCE', 'NO_TARGET', 'BAD_BACKEND', 'SOMETHING'):
            words = self.p.mirror_problem(answer)
            self.assertTrue(words.endswith('.') and words[0].isupper(), words)
        self.assertEqual(self.p.mirror_route(MONITORS), ('eDP-1', 'HDMI-A-1'))
        both = MONITORS + [dict(MONITORS[1], name='DP-1', x=0)]
        self.assertEqual(self.p.mirror_route(both, preferred='DP-1'), ('eDP-1', 'DP-1'))
        self.assertEqual(self.p.mirror_route(both, 'HDMI-A-1', preferred='DP-1'), ('eDP-1', 'HDMI-A-1'))
        self.assertEqual(self.p.mirror_route(MONITORS, preferred='DP-1'), ('eDP-1', 'HDMI-A-1'), 'a preference gone')

    def test_a_running_presentation_is_asked(self):
        self.patch('reconcile', return_value=self.state())
        ask = self.patch('ask_worker', return_value={'ok': True})
        self.p.mirror('on', 'HDMI-A-1')
        self.p.mirror('off')
        self.assertEqual(ask.call_args_list, [mock.call({'op': 'mirror', 'arg': 'on', 'to': 'HDMI-A-1'}),
                                              mock.call({'op': 'mirror', 'arg': 'off'})])
        with self.assertRaisesRegex(self.p.PresentationError, 'Nothing is mirrored'):
            self.p.mirror('freeze')

    def test_off_without_a_presentation_closes_a_leftover_mirror(self):
        self.patch('reconcile', return_value=self.state(active=False))
        self.p.mirror('off')
        self.assertEqual(calls(self.bin, 'hyprctl'), [['eval', self.p.STOP_MIRROR]])

    def test_the_picture_while_mirroring(self):
        self.patch('reconcile', return_value=self.state(mirror={'from': 'eDP-1', 'to': 'HDMI-A-1'}))
        ask = self.patch('ask_worker', return_value={'ok': True})
        self.p.mirror('freeze')
        ask.assert_called_once_with({'op': 'mirror', 'arg': 'freeze'})
        for action in ('fit', 'cover', 'region', 'full'):
            self.p.mirror(action)
        self.assertEqual(calls(self.bin, 'wl-present'), [['set-scaling', 'fit'], ['set-scaling', 'cover'],
                                                         ['set-region'], ['unset-region']])
        self.p.mirror('toggle')
        self.assertEqual(ask.call_args, mock.call({'op': 'mirror', 'arg': 'off'}))

    def test_odd_requests_are_refused(self):
        self.patch('reconcile', return_value=self.state(active=False))
        for action, target in (('sideways', None), ('on', 'HDMI-A-1 && reboot'), ('fit', None)):
            with self.subTest(action=action), self.assertRaises(self.p.PresentationError):
                self.p.mirror(action, target)


class OutputsAndPdfTest(Case):
    def test_mirror_outputs(self):
        self.assertEqual(self.p.mirror_outputs(MONITORS), ('eDP-1', ['HDMI-A-1']))
        mux = [dict(MONITORS[0], name='eDP-2'), dict(MONITORS[1], name='DP-3')]
        self.assertEqual(self.p.mirror_outputs(mux), ('eDP-2', ['DP-3']))
        mirrored = [MONITORS[0], dict(MONITORS[1], mirrorOf='eDP-1')]
        self.assertEqual(self.p.mirror_outputs(mirrored), ('eDP-1', []))
        disabled = [dict(MONITORS[0], disabled=True), MONITORS[1]]
        self.assertEqual(self.p.mirror_outputs(disabled), (None, []))
        self.assertEqual(self.p.mirror_outputs([{'name': 'eDP-1 x'}, 'junk', MONITORS[1]]), (None, []))

    def test_pdfpc_monitor_list(self):
        rows = self.p.parse_pdfpc_monitors(PDFPC_M)
        self.assertEqual(rows, [
            {'index': 0, 'primary': True, 'model': PANEL, 'width': 1920, 'height': 1080, 'x': -6, 'y': 360},
            {'index': 1, 'primary': False, 'model': PROJECTOR, 'width': 2560, 'height': 1440, 'x': -2566, 'y': 0}])
        # What pdfpc 4.7 printed under a private Xvfb: the primary marker is no part of the model.
        self.assertEqual(self.p.parse_pdfpc_monitors(' 0: * screen \t[1920x1080+0+0@0Hz \tscale=100%]\n')[0]['model'],
                         'screen')
        self.assertEqual(self.p.parse_pdfpc_monitors('Monitors: 0\nGtk-WARNING: cannot open display\n'), [])

    def test_pdfpc_finds_its_screens_by_model(self):
        rows = self.p.parse_pdfpc_monitors(PDFPC_M)
        expected = {'presenter': PANEL, 'presentation': PROJECTOR}
        self.assertEqual(self.p.pdfpc_screens(MONITORS, rows), expected)
        self.assertEqual(self.p.pdfpc_screens(MONITORS, rows[::-1]), expected, 'whatever order pdfpc lists them in')
        hidpi = [dict(row, x=row['x'] * 2, y=row['y'] * 2) for row in rows]
        self.assertEqual(self.p.pdfpc_screens(MONITORS, hidpi), expected, 'by model when the positions disagree')
        unnamed = [{key: value for key, value in monitor.items() if key != 'model'} for monitor in MONITORS]
        self.assertEqual(self.p.pdfpc_screens(unnamed, rows), expected, 'by position without a model')

    def test_screens_pdfpc_could_not_tell_apart_are_left_to_it(self):
        rows = self.p.parse_pdfpc_monitors(PDFPC_M)
        twins = [dict(row, model=PROJECTOR) for row in rows]
        lid_closed = [dict(MONITORS[1], name='DP-1', x=0), MONITORS[1]]
        odd = [dict(rows[0], model='x' * 65), rows[1]]
        nameless = [dict(rows[0], model='(null)'), rows[1]]
        for monitors, listing, why in ((MONITORS, [], 'pdfpc -M said nothing'), (MONITORS, twins, 'two of one model'),
                                       (lid_closed, rows, 'no laptop panel'), (MONITORS, odd, 'a model too long'),
                                       (MONITORS, nameless, 'no model'), ([], rows, 'the desktop did not answer'),
                                       (MONITORS, rows[:1], 'the projector is not listed')):
            with self.subTest(why=why):
                self.assertEqual(self.p.pdfpc_screens(monitors, listing), {})
        self.assertEqual(self.p.pdfpc_screens(MONITORS[:1], rows[:1]), {'single': True}, 'one screen: pdfpc -S')
        self.assertEqual(self.p.pdfpc_screens(MONITORS[1:], []), {'single': True}, 'one screen, lid closed')

    def test_only_a_pdf_is_presented(self):
        pdf = self.folder / 'talk.pdf'
        pdf.write_bytes(b'%PDF-1.7\n...')
        self.assertEqual(self.p.checked_pdf(str(pdf)), str(pdf))
        text = self.folder / 'notes.pdf'
        text.write_text('not a pdf')
        fifo = self.folder / 'pipe.pdf'
        os.mkfifo(fifo)
        for path in (text, self.folder / 'missing.pdf', self.folder, fifo):
            with self.subTest(path=path.name), self.assertRaises(self.p.PresentationError):
                self.p.checked_pdf(str(path))

    def test_a_pdf_starts_a_presentation_without_the_mirror_and_its_path_only_reaches_the_worker(self):
        pdf = self.folder / 'Quarterly review.pdf'
        pdf.write_bytes(b'%PDF-1.4\n')
        self.patch('reconcile', return_value=self.p.desired({'mode': 'auto'}))
        ask = self.patch('ask_worker', return_value={'ok': True})
        self.p.pdf(str(pdf))
        (argv,) = calls(self.bin, 'systemd-run')
        self.assertEqual(argv[-2:], ['--origin=pdf', '--no-mirror'])
        ask.assert_called_once_with({'op': 'pdf', 'path': str(pdf), 'presenter': PANEL, 'presentation': PROJECTOR})
        everything = json.dumps([calls(self.bin, name) for name in ('systemd-run', 'systemctl', 'hyprctl', 'pdfpc')])
        self.assertNotIn('Quarterly', everything)

    def test_one_screen_needs_no_monitor_list(self):
        pdf = self.folder / 'talk.pdf'
        pdf.write_bytes(b'%PDF-1.4\n')
        self.patch('HYPRCTL', str(self.hyprctl(monitors=MONITORS[:1], name='laptop-hyprctl')))
        self.patch('reconcile', return_value=self.p.desired({'mode': 'on', 'holders': {'present': self.lease()}}))
        ask = self.patch('ask_worker', return_value={'ok': True})
        self.p.pdf(str(pdf))
        ask.assert_called_once_with({'op': 'pdf', 'path': str(pdf), 'single': True})
        self.assertEqual(calls(self.bin, 'pdfpc'), [], 'pdfpc -M only runs when there is a choice')

    def test_a_cancelled_chooser_does_nothing(self):
        start = self.patch('present_on')
        self.assertIsNone(self.p.pdf())
        self.assertEqual(calls(self.bin, 'zenity'), [['--file-selection', '--title=Present a PDF',
                                                       '--file-filter=PDF files | *.pdf *.PDF']])
        start.assert_not_called()


class SettingsTest(Case):
    def test_defaults_and_validation(self):
        self.assertEqual(self.p.load_settings(), self.p.DEFAULT_SETTINGS)
        self.p.SETTINGS.parent.mkdir(parents=True)
        for text in ('{bad', '[]', '{"version": 2, "mirror_on_present": false}',
                     '{"version": 1, "mirror_on_present": "no", "mirror_backend": "x"}'):
            self.p.SETTINGS.write_text(text)
            self.assertEqual(self.p.load_settings(), self.p.DEFAULT_SETTINGS, text)
        self.p.SETTINGS.write_text('{"version": 1, "mirror_on_present": false, "mirror_backend": "screencopy-shm"}')
        self.assertEqual(self.p.load_settings(), {'version': 1, 'mirror_on_present': False,
                                                  'mirror_backend': 'screencopy-shm'})

    def test_saved_privately_and_atomically(self):
        self.p.save_settings({'mirror_on_present': False, 'mirror_backend': 'auto', 'stray': 1})
        self.assertEqual(stat.S_IMODE(self.p.SETTINGS.stat().st_mode), 0o600)
        self.assertEqual(json.loads(self.p.SETTINGS.read_text()),
                         {'version': 1, 'mirror_on_present': False, 'mirror_backend': 'auto'})
        with self.assertRaises(self.p.PresentationError):
            self.p.save_settings({'mirror_backend': 'export-dmabuf'})
        self.assertEqual([path.name for path in self.p.SETTINGS.parent.iterdir()], ['present.json'])

    def test_a_symlinked_settings_file_is_not_followed(self):
        self.p.SETTINGS.parent.mkdir(parents=True)
        target = self.folder / 'elsewhere.json'
        target.write_text('{"version": 1, "mirror_on_present": false}')
        self.p.SETTINGS.symlink_to(target)
        self.assertEqual(self.p.load_settings(), self.p.DEFAULT_SETTINGS)


class Palette:
    """The resident palette's socket: records each pick request and answers with the next scripted index (or a
    cancel once the script has run out)."""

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
                reply = {'cancel': True} if answer == 'cancel' else {'index': answer}
                connection.sendall(b'{"ack":true}\n' + json.dumps(reply).encode() + b'\n')

    def close(self):
        self.server.shutdown(socket.SHUT_RDWR)
        self.server.close()
        self.thread.join(5)


class MenuTest(Case):
    def setUp(self):
        super().setUp()
        os.environ['GOOSE_PICK_SOCKET'] = str(self.runtime / 'palette.sock')
        os.environ['GOOSE_PICK_FUZZEL'] = str(fake_tool(self.bin, 'fuzzel', status=2))
        self.palette = None
        self.addCleanup(lambda: self.palette and self.palette.close())

    def answers(self, *answers):
        if self.palette:
            self.palette.close()
            os.unlink(self.palette.path)
        self.palette = Palette(self.runtime / 'palette.sock', answers)
        return self.palette

    def rows(self, request):
        return [(row['title'], row.get('subtitle'), row.get('icon')) for row in request['rows']]

    def check_look(self, request):
        self.assertEqual((request['v'], request['op']), (1, 'pick'))
        self.assertIn(request['icon'], KIT)
        icons = [row.get('icon') for row in request['rows']]
        self.assertTrue(all(icons), 'icons on every row')
        for icon in icons:
            self.assertIn(icon, KIT)
        for row in request['rows']:
            self.assertNotIn('—', row['title'] + row.get('subtitle', ''))

    def test_the_menu_when_not_presenting(self):
        self.write_control({'mode': 'auto'})
        self.answers('cancel')
        self.p.present_menu()
        (request,) = self.palette.requests
        self.check_look(request)
        self.assertEqual((request['title'], request['icon'], request['message']),
                         ('Presenting', 'presentation', 'Not presenting · Presentation mode is automatic'))
        self.assertEqual(self.rows(request), [
            ('Start presenting', 'Mirrors to HDMI-A-1', 'presentation'),
            ('Mirror to HDMI-A-1', 'Shows eDP-1 and starts presenting', 'cast'),
            ('Zoom 2x', 'Super+Ctrl+Z', 'zoom-in'),
            ('Present a PDF…', 'Notes here, slides on HDMI-A-1', 'file-text'),
            ('Mirror settings…', 'Mirrors when you present', 'sliders-horizontal'),
            ('Presentation mode…', 'Automatic', 'presentation')])

    def phone(self, **device):
        """desktop-phone's status file (the phone lane's contract), private like the real one."""
        self.p.PHONE_STATUS.parent.mkdir(mode=0o700, exist_ok=True)
        self.p.PHONE_STATUS.write_text(json.dumps({'version': 1, 'daemon': 'running', 'device': dict(
            {'id': 'abc', 'name': 'Galaxy S22', 'type': 'phone', 'paired': True, 'reachable': True}, **device)}))
        os.chmod(self.p.PHONE_STATUS, 0o600)

    def test_the_menu_while_presenting_with_the_overlay_installed(self):
        self.patch('OVERLAY', str(fake_tool(self.bin, 'desktop-present-overlay')))
        self.p.OVERLAY_STATUS.write_text(json.dumps({'ink': False, 'keys': {'active': True}, 'spotlight': 'maybe'}))
        os.chmod(self.p.OVERLAY_STATUS, 0o600)
        self.phone()
        lease = self.lease(mirror={'from': 'eDP-1', 'to': 'HDMI-A-1'}, clicker=True, frozen=True, mode_before='auto')
        self.write_control({'mode': 'on', 'holders': {'present': lease}})
        self.answers('cancel')
        self.p.present_menu()
        (request,) = self.palette.requests
        self.check_look(request)
        self.assertTrue(request['message'].startswith('Presenting since '), request['message'])
        self.assertTrue(request['message'].endswith(' · Mirroring eDP-1 to HDMI-A-1 · Phone clicker ready'))
        self.assertEqual(self.rows(request), [
            ('Stop presenting', 'Presentation mode returns to automatic', 'circle-stop'),
            ('Stop mirroring', 'eDP-1 on HDMI-A-1', 'cast'),
            ('Unfreeze the picture', 'The projector follows the screen again', 'circle-play'),
            ('Draw on screen', 'Super+Shift+I', 'pen-line'),
            ('Spotlight', 'Dims all but the pointer', 'flashlight'),
            ('Hide keys', 'Super+Shift+K', 'keyboard'),
            ('Zoom 2x', 'Super+Ctrl+Z', 'zoom-in'),
            ('Present a PDF…', 'Notes here, slides on HDMI-A-1', 'file-text'),
            ('Mirror settings…', 'Mirrors when you present', 'sliders-horizontal'),
            ('Presentation mode…', 'On', 'presentation')])

    def test_the_clicker_is_ready_only_with_the_phone_there(self):
        lease = self.lease(clicker=True)
        self.write_control({'mode': 'on', 'holders': {'present': lease}})
        state = self.p.reconcile()
        self.assertNotIn('Phone', self.p.status_line(state), 'no phone status at all')
        for broken in ({'reachable': False}, {'paired': False}, {'reachable': 'yes'}):
            with self.subTest(device=broken):
                self.phone(**broken)
                self.assertNotIn('Phone', self.p.status_line(state))
        self.phone()
        os.chmod(self.p.PHONE_STATUS, 0o644)
        self.assertNotIn('Phone', self.p.status_line(state), 'a status file others can write is not read')
        os.chmod(self.p.PHONE_STATUS, 0o600)
        self.assertTrue(self.p.status_line(state).endswith(' · Phone clicker ready'))
        self.p.PHONE_STATUS.write_text('{broken')
        self.assertNotIn('Phone', self.p.status_line(state))
        self.write_control({'mode': 'on', 'holders': {'present': self.lease(clicker=False)}})
        self.phone()
        self.assertNotIn('Phone', self.p.status_line(self.p.reconcile()), 'GoOSe slides is not playing')

    def test_stopping_says_where_presentation_mode_goes(self):
        for before, words in (('on', 'Presentation mode stays on'), ('auto', 'Presentation mode returns to automatic'),
                              ('off', 'Presentation mode returns to automatic'),
                              (None, 'Presentation mode returns to automatic')):
            with self.subTest(before=before):
                self.write_control({'mode': 'on', 'holders': {'present': self.lease(mode_before=before)}})
                self.answers('cancel')
                self.p.present_menu()
                self.assertEqual(self.rows(self.palette.requests[0])[0], ('Stop presenting', words, 'circle-stop'))
                # and what the cleanup does matches the words
                self.write_control({'mode': 'on', 'holders': {'present': self.dead_lease(mode_before=before)}})
                self.p.cleanup()
                self.assertEqual(self.control()['mode'], 'on' if before == 'on' else 'auto')

    def test_a_laptop_alone(self):
        self.patch('HYPRCTL', str(self.hyprctl(monitors=MONITORS[:1], name='laptop-hyprctl')))
        self.write_control({'mode': 'off'})
        self.answers('cancel')
        self.p.present_menu()
        titles = [row[0] for row in self.rows(self.palette.requests[0])]
        self.assertEqual(titles, ['Start presenting', 'Zoom 2x', 'Present a PDF…', 'Presentation mode…'])
        self.assertEqual(self.rows(self.palette.requests[0])[0][1], 'Hides notifications')
        self.assertEqual(self.rows(self.palette.requests[0])[2][1], 'Full screen with notes')

    def test_each_row_does_what_it_says(self):
        self.patch('OVERLAY', str(fake_tool(self.bin, 'desktop-present-overlay')))
        lease = self.lease(mirror={'from': 'eDP-1', 'to': 'HDMI-A-1'})
        self.write_control({'mode': 'on', 'holders': {'present': lease}})
        perform = self.patch('perform')
        expected = [('present', 'off'), ('mirror', 'off'), ('mirror', 'freeze'), ('overlay', 'ink', 'on'),
                    ('overlay', 'spotlight', 'toggle'), ('overlay', 'keys', 'toggle'), ('zoom', 'toggle'), ('pdf',),
                    ('settings',), ('privacy',)]
        self.answers(*range(len(expected)))
        for _ in expected:
            self.p.present_menu()
        self.assertEqual([call.args[0] for call in perform.call_args_list], expected)

    def test_perform(self):
        names = ('present_on', 'present_off', 'mirror', 'overlay', 'zoom', 'pdf', 'settings_menu', 'menu')
        mocks = {name: self.patch(name) for name in names}
        for action in (('present', 'on'), ('present', 'off'), ('mirror', 'on', 'HDMI-A-1'), ('overlay', 'ink', 'on'),
                       ('zoom', 'toggle'), ('pdf',), ('settings',), ('privacy',)):
            self.p.perform(action)
        mocks['present_on'].assert_called_once_with()
        mocks['present_off'].assert_called_once_with()
        mocks['mirror'].assert_called_once_with('on', 'HDMI-A-1')
        mocks['overlay'].assert_called_once_with('ink', 'on')
        mocks['zoom'].assert_called_once_with('toggle')
        for name in ('pdf', 'settings_menu', 'menu'):
            mocks[name].assert_called_once_with()

    def test_settings_menu(self):
        self.write_control({'mode': 'auto'})
        self.answers(0, 1, 1)
        self.p.settings_menu()
        self.assertFalse(self.p.load_settings()['mirror_on_present'])
        self.p.settings_menu()
        settings_request, chooser = self.palette.requests[1:]
        self.check_look(settings_request)
        self.assertEqual([row[0] for row in self.rows(settings_request)], ['Mirror when you present', 'Capture'])
        self.assertEqual((chooser['selected'], chooser['message']), (0, 'Applies to the next mirror'))
        self.assertEqual(self.p.load_settings()['mirror_backend'], 'screencopy-shm')

    def test_settings_while_mirroring_shape_the_picture(self):
        lease = self.lease(mirror={'from': 'eDP-1', 'to': 'HDMI-A-1'})
        self.write_control({'mode': 'on', 'holders': {'present': lease}})
        mirror = self.patch('mirror')
        self.answers(2)
        self.p.settings_menu()
        request = self.palette.requests[0]
        self.assertEqual([row[0] for row in self.rows(request)][:4],
                         ['Fit the screen', 'Fill the projector', 'Show a region…', 'Show the whole screen'])
        mirror.assert_called_once_with('region')


class NotificationsTest(unittest.TestCase):
    """Presenting's own messages get through presentation mode: goose-notify's rule for them needs the app name every
    presenting helper sends (desktop-presentation; desktop-present-overlay sends the same) AND the category
    goose.presenting, and presentation hides everything else, critical alerts included (tests/qml/tst_notify_history.qml
    runs the rule itself; this only checks the words the senders and the rule share)."""

    def test_presentings_messages_stay_visible(self):
        history = (ROOT / 'home/.local/lib/goose-notify/History.js').read_text()
        self.assertIn('app === "Presenting" && category === "goose.presenting"', history)
        self.assertIn('MODES = ["goose-game", "goose-dnd", "xhr1s-presentation"]', history)
        source = (BIN / 'desktop-presentation').read_text()
        self.assertIn("'--app-name=Presenting'", source)
        self.assertIn("MODE = 'xhr1s-presentation'", source)

    def test_the_modes_go_through_the_bridge_never_makoctl(self):
        source = (BIN / 'desktop-presentation').read_text()
        self.assertNotIn('makoctl', source)
        self.assertIn("notifications('mode', 'add' if state['active'] else 'remove', MODE)", source)


class CatalogueTest(Case):
    """The palette's presentation entries (commands.json): desktop-commands accepts them, desktop-presentation runs
    them, their glyphs are the kit's, and their shortcuts are the keys Hyprland binds."""

    def setUp(self):
        super().setUp()
        self.commands = load('desktop_commands_for_presentation', BIN / 'desktop-commands')
        self.catalogue = json.loads((ROOT / 'home/.local/share/xhr1s-desktop/commands.json').read_text())
        self.entries = [entry for entry in self.catalogue['commands']
                        if entry.get('argv', [''])[0] == '/home/xhr1s/.local/bin/desktop-presentation']

    def test_desktop_commands_accepts_them_and_desktop_presentation_runs_them(self):
        self.commands.validate_catalogue(self.catalogue)
        self.assertIn('/home/xhr1s/.local/bin/desktop-presentation', self.commands.ALLOWED_EXECUTABLES)
        verbs = {'present': self.p.PRESENT_VERBS, 'mirror': self.p.MIRROR_VERBS, 'zoom': tuple(self.p.ZOOM),
                 'remote': tuple(self.p.REMOTE), 'pdf': (None,), 'toggle': (None,), 'menu': (None,)}
        ids = [entry['id'] for entry in self.entries]
        for name in ('presentation.present', 'presentation.options', 'presentation.mirror', 'presentation.freeze',
                     'presentation.pdf', 'presentation.zoom-in', 'presentation.zoom-out', 'presentation.zoom-toggle',
                     'presentation.zoom-reset'):
            self.assertIn(name, ids)
        for entry in self.entries:
            with self.subTest(entry=entry['id']):
                args = self.p.parser().parse_args(entry['argv'][1:])
                self.assertIn(args.argument, verbs[args.action])

    def test_their_glyphs_are_the_kits(self):
        for entry in self.entries:
            glyph = self.commands.ACTION_GLYPHS.get(entry['id']) or self.commands.CATEGORY_GLYPHS[entry['category'].casefold()]
            self.assertIn(glyph, KIT, entry['id'])

    def test_their_shortcuts_are_the_bound_keys(self):
        lua = (ROOT / 'home/.config/hypr/desktop-controls.lua').read_text()
        bound = {'Super+Shift+D': 'hl.bind("SUPER + SHIFT + D", app("/home/xhr1s/.local/bin/desktop-presentation toggle")',
                 'Super+Shift+P': 'hl.bind("SUPER + SHIFT + P", app("/home/xhr1s/.local/bin/desktop-presentation '
                                  '--notify-errors present toggle")',
                 'Super+=': 'hl.bind("SUPER + equal", function() if goose_zoom then goose_zoom.step(1.25) end end',
                 'Super+-': 'hl.bind("SUPER + minus", function() if goose_zoom then goose_zoom.step(0.8) end end',
                 'Super+Ctrl+Z': 'hl.bind("SUPER + CTRL + Z", function() if goose_zoom then goose_zoom.toggle(2) end end'}
        seen = set()
        for entry in self.entries:
            for key in entry['keys']:
                with self.subTest(key=key):
                    self.assertIn(bound[key], lua)
                    seen.add(key)
        self.assertEqual(seen, set(bound))


class CommandLineTest(Case):
    def test_old_commands_keep_their_contract(self):
        with mock.patch('sys.stderr'):
            self.assertEqual(self.p.main(['acquire', 'present']), 1)
            self.assertEqual(self.p.main(['release']), 1)
            self.assertEqual(self.p.main(['present', 'sideways']), 1)
            self.assertEqual(self.p.main(['mirror', 'sideways']), 1)
        with mock.patch('sys.stdout') as out:
            self.assertEqual(self.p.main(['status', '--json']), 0)
        state = json.loads(''.join(call.args[0] for call in out.write.call_args_list))
        self.assertEqual((state['active'], state['present']), (False, self.p.IDLE_PRESENT))

    def test_present_on_takes_the_mirror_choice(self):
        start = self.patch('present_on', return_value=self.p.desired({'mode': 'auto'}))
        with mock.patch('sys.stdout'):
            self.p.main(['present', 'on'])
            self.p.main(['present', 'on', '--no-mirror'])
            self.p.main(['present', 'on', '--mirror', '--to', 'HDMI-A-1'])
        self.assertEqual(start.call_args_list, [mock.call(mirror=None, target=None), mock.call(mirror=False, target=None),
                                                mock.call(mirror=True, target='HDMI-A-1')])

    def test_errors_can_also_notify(self):
        with mock.patch('sys.stderr'):
            self.assertEqual(self.p.main(['--notify-errors', 'zoom', 'sideways']), 1)
        (argv,) = calls(self.bin, 'notify-send')
        self.assertEqual(argv[:5], ['--app-name=Presenting', '--category=goose.presenting', '--expire-time=6000', '--',
                                    'Presenting'])

    def test_the_worker_refuses_to_run_outside_its_unit(self):
        os.environ.pop('NOTIFY_SOCKET', None)
        with mock.patch.object(self.p, 'WORKER', ROOT / 'home/.local/lib/goose-present/worker.py'), \
                mock.patch('sys.stderr') as err:
            self.assertEqual(self.p.main(['_present-worker']), 1)
        self.assertIn('its own service', ''.join(call.args[0] for call in err.write.call_args_list))
        self.assertFalse((self.p.ROOT / 'control.json').exists(), 'no lease was taken')


if __name__ == '__main__':
    unittest.main()
