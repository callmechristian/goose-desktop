"""goose-notify, the resident that owns the desktop's notifications, under a real Quickshell, offscreen.

Every scenario runs a private world (tests/notify_support.py): a dbus-daemon of its own, a short 0700 runtime folder, a
scratch HOME, no display, no Wayland, no Hyprland, no system bus. goose-notify is a scratch copy whose layer-shell window is
a FloatingWindow, driven with `quickshell ipc --pid <its own pid>` and notified over the private bus with dbus-python. Nothing
reaches the live session: no session bus, no live Hyprland or shell, no mako, no real screen, no Gaggle.

  ServerTest     capabilities, Notify to a card to the history snapshot, replaces_id, actions and invoke (and
                 `expired`), dismiss, dismissAll and restore, the timeouts and the pause, the three-card limit and
                 the queue, the three modes (critical overrides, the Presenting exception), "Show banners while
                 gaming", the layer the cards draw on, the change file
  FocusTest      a click on a card's body (and a middle click, and the bridge's default) brings the app's window forward:
                 the match, the most recent window, restore for a minimized one, the wait for a window to appear
  HistoryCapTest the 100-row history and what the rows beyond it do
  PrivacyTest    notification text reaches no log and no file
  TakeoverTest   another owner of the name is left alone unless its exe is exactly the one allowed (a replaced
                 binary's "(deleted)" included)
  DuplicateTest  two instances started at the same moment: one leaves, the pid file names the owner
  RestartTest    the modes and the pid survive a hard restart; the game-banners setting survives a restart and a reboot
  LayerShellTest the real, unpatched card stack against a fake layer-shell compositor: its layer at run time reaches
                 the compositor as set_layer
  QuickReplyTest the hook for quick reply (open, notificationArrived, the start request)
  IntegratedQuickReplyTest the real QuickReply.qml inside goose-notify against a fake Gaggle API: Reply opens
                 the overlay on that conversation, arrivals refetch, an api.json that appears later is found, a message for the
                 conversation an open overlay shows gets no card
  BridgeTest     desktop-notifications against a real instance
  ModelTest      the dock's NotificationModel against a real instance (modes, the dot, invoke, game sync, the setting)
  CardTest       one card: its buttons, the X on hover, the countdown and its pause; the stack's clock after a quiet stretch
  DockBellTest   the dock's bell dot follows what arrived hidden; the center's "Show banners while gaming" switch
  ActivationTest a notification sent while nothing owns the name starts goose-notify (private bus, own activation file)
  ServiceFilesTest the user unit and the D-Bus activation file that retire mako

    python3 -m unittest tests.test_notify -v
Skipped without Quickshell, dbus-daemon and python's dbus and gi.
"""
import configparser
import importlib.util
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import time
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import notify_support as ns
from test_background_apps_ui import surface as dock_surface

ROOT = ns.ROOT
FIXTURES = ROOT / 'tests/fixtures'
BRIDGE = ROOT / 'home/.local/bin/desktop-notifications'
DBUS_PYTHON = importlib.util.find_spec('dbus') is not None and importlib.util.find_spec('gi') is not None
NEEDS = unittest.skipUnless(ns.QUICKSHELL and ns.DBUS_DAEMON and DBUS_PYTHON,
                            'needs quickshell, dbus-daemon and python dbus and gi')
SENTINEL = 'Zebra-7f3c'
# Warnings that come with running offscreen on a private bus, not with a fault.
HARMLESS = ('HYPRLAND_INSTANCE_SIGNATURE', 'does not support setting window masks')


def bad_lines(log, allowed=()):
    return [line.strip() for line in log.splitlines()
            if any(word in line for word in ns.BAD_OUTPUT) and not any(text in line for text in HARMLESS + tuple(allowed))]


def gaggle_hints(client, count=1, lines=('Hello',), conversation='gaggle:person:12', **extra):
    hints = {'category': 'im.received', 'desktop-entry': 'gaggle', 'x-goose-conversation': conversation,
             'x-goose-label': 'WhatsApp', 'x-goose-count': client.dbus.Int32(count),
             'x-goose-lines': client.hint_strings(*lines)}
    hints.update(extra)
    return hints


@NEEDS
class ServerTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.rig = ns.Rig()
        cls.inst = cls.rig.start_notify()
        if not cls.inst.ready():
            cls.rig.close()
            raise AssertionError('goose-notify did not start:\n' + cls.inst.log())
        cls.client = ns.Client(cls.rig.bus)
        ns.wait_for(lambda: cls.client.owner_pid() == cls.inst.pid, 8)

    @classmethod
    def tearDownClass(cls):
        problems = bad_lines(cls.inst.log())
        cls.rig.close()
        assert not problems, problems

    def setUp(self):
        """Every test starts on an empty screen with every mode off."""
        for mode in ('goose-game', 'goose-dnd', 'xhr1s-presentation'):
            self.inst.ipc('mode', mode, 'false')
        self.inst.ipc('setGameBanners', 'false')
        self.inst.ipc('hold', 'false')
        self.inst.ipc('focus', '', target='stub')
        self.inst.ipc('dismissAll')
        self.cards([])

    def cards(self, expected, queued=None, seconds=6):
        """Waits until the cards on screen are exactly `expected` (a set); returns the status."""
        def settled():
            status = self.inst.status()
            ok = set(status['cards']) == set(expected) and (queued is None or status['queued'] == queued)
            return status if ok else None
        status = ns.wait_for(settled, seconds, 0.1)
        self.assertIsNotNone(status, f'cards {self.inst.status()["cards"]}, queued {self.inst.status()["queued"]}, '
                                     f'expected {sorted(expected)}')
        return status

    def row(self, ident):
        for row in self.inst.json('snapshot'):
            if row['id'] == ident:
                return row
        self.fail(f'no history row {ident}')

    def test_startup_files_and_the_name(self):
        state = self.inst.state_dir
        self.assertEqual((state / 'notify.pid').read_text().splitlines(), [str(self.inst.pid), 'notifications quick-reply'])
        self.assertEqual(oct(state.stat().st_mode & 0o777), '0o700')
        for name in ('modes.json', 'changed'):
            self.assertEqual(oct((state / name).stat().st_mode & 0o777), '0o600', name)
        changed = ns.wait_for(lambda: self.inst.changed() or None, 5)
        self.assertEqual(sorted(changed), ['gameBanners', 'modes', 'owner', 'pid', 'seq', 'unseen'])
        settings = self.rig.home / 'state/goose-notify'
        self.assertEqual((oct(settings.stat().st_mode & 0o777), oct((settings / 'settings.json').stat().st_mode & 0o777)),
                         ('0o700', '0o600'), 'the settings folder and file, in the scratch state home')
        self.assertEqual((changed['pid'], changed['owner']), (self.inst.pid, True))
        self.assertEqual(self.client.owner_pid(), self.inst.pid)

    def test_capabilities_and_server_information(self):
        server = self.client.interface()
        self.assertEqual([str(c) for c in server.GetCapabilities()],
                         ['persistence', 'body', 'body-markup', 'body-hyperlinks', 'actions', 'icon-static', 'inline-reply'])
        self.assertEqual([str(c) for c in server.GetServerInformation()], ['quickshell', 'quickshell', '', '1.2'])

    def test_a_notification_is_a_card_and_a_history_row(self):
        ident = self.client.notify('Quarterly numbers', 'The <b>final</b> figures &amp; <a href="x">a link</a><br>second line',
                                   app='Mail', icon='mail', actions=['default', 'Open', 'reply', 'Reply'],
                                   hints={'desktop-entry': 'thunderbird'}, timeout=0)
        self.cards([ident])
        row = self.row(ident)
        self.assertEqual(row['body'], 'The final figures & a link\nsecond line')
        self.assertEqual({k: row[k] for k in ('id', 'active', 'app', 'summary', 'icon', 'critical', 'actions')},
                         {'id': ident, 'active': True, 'app': 'Mail', 'summary': 'Quarterly numbers', 'icon': 'thunderbird',
                          'critical': False, 'actions': [{'id': 'default', 'label': 'Open'}, {'id': 'reply', 'label': 'Reply'}]})
        self.assertLess(abs(row['time'] - time.time()), 10)
        for key in ('image', 'conversation', 'count', 'suppressed'):
            self.assertNotIn(key, row)

    def test_hints_reach_the_row_and_a_critical_one_says_so(self):
        picture = self.rig.work / 'avatar.png'
        ns.write_png(picture, 8, lambda x, y: (200, 120, 80, 255))
        ident = self.client.notify('Mina Park', 'Hi', app='Gaggle', timeout=0, actions=['default', 'Open'],
                                   hints=gaggle_hints(self.client, count=3, lines=('a', 'b', 'c'),
                                                      **{'image-path': 'file://' + str(picture)}))
        urgent = self.client.notify('Battery', 'Low', app='Battery', timeout=0, hints={'urgency': self.client.dbus.Byte(2)})
        self.cards([ident, urgent])
        row = self.row(ident)
        self.assertEqual((row['conversation'], row['count'], row['image']), ('gaggle:person:12', 3, 'file://' + str(picture)))
        self.assertTrue(self.row(urgent)['critical'])

    def test_a_bare_image_path_is_the_file(self):
        # What Messenger sends: an absolute path with no file:// (Quickshell makes it image://icon//path).
        picture = self.rig.work / 'bare avatar.png'
        ns.write_png(picture, 8, lambda x, y: (90, 160, 200, 255))
        ident = self.client.notify('Mina Park', 'Hi', app='Gaggle', timeout=0, actions=['default', 'Open'],
                                   hints=gaggle_hints(self.client, count=1, lines=('a',), **{'image-path': str(picture)}))
        self.cards([ident])
        self.assertEqual(self.row(ident)['image'], 'file://' + str(picture))

    def test_replaces_id_updates_the_same_card_and_row(self):
        hints = gaggle_hints(self.client, count=1, lines=('one',))
        first = self.client.notify('Mina', 'one', app='Gaggle', hints=hints, timeout=0, actions=['default', 'Open'])
        self.cards([first])
        again = self.client.notify('Mina', 'two', app='Gaggle', replaces=first, timeout=0, actions=['default', 'Open'],
                                   hints=gaggle_hints(self.client, count=2, lines=('one', 'two')))
        self.assertEqual(again, first)
        # (an identical replace changes nothing at all)
        self.client.notify('Mina', 'two', app='Gaggle', replaces=first, timeout=0, actions=['default', 'Open'],
                           hints=gaggle_hints(self.client, count=2, lines=('one', 'two')))
        self.client.pump(0.5)
        self.cards([first])

        def updated():
            rows = [r for r in self.inst.json('snapshot') if r['id'] == first]
            return rows and rows[0]['count'] == 2 and rows[0]['body'] == 'two'
        self.assertTrue(ns.wait_for(updated, 5), 'the row follows the replace')
        self.assertEqual(len([r for r in self.inst.json('snapshot') if r['id'] == first]), 1)

    def test_a_replace_of_an_unknown_or_closed_id_is_a_new_notification(self):
        unknown = self.client.notify('Ghost', replaces=9999, timeout=0)
        self.assertNotEqual(unknown, 9999)
        self.cards([unknown])
        gone = self.client.notify('Short', timeout=300)
        self.assertEqual(self.client.wait_closed(gone), 1)
        fresh = self.client.notify('Again', replaces=gone, timeout=0)
        self.assertNotEqual(fresh, gone)
        self.cards([unknown, fresh])

    def test_invoke_runs_the_action_then_the_notification_is_gone(self):
        ident = self.client.notify('Mail', 'x', app='Mail', actions=['default', 'Open', 'reply', 'Reply'], timeout=0)
        self.cards([ident])
        self.assertEqual(self.inst.ipc('invoke', ident, 'reply'), 'ok')
        self.client.pump(0.5)
        self.assertEqual(self.client.invoked(ident), ['reply'])
        self.assertEqual(self.client.wait_closed(ident), 2, 'the server closes it after an action')
        self.cards([])
        self.assertFalse(self.row(ident)['active'])
        # It can no longer act: the same, another action, an unknown id.
        self.assertEqual(self.inst.ipc('invoke', ident, 'reply'), 'expired')
        self.assertEqual(self.inst.ipc('invoke', 424242, 'default'), 'expired')
        other = self.client.notify('Other', actions=['default', 'Open'], timeout=0)
        self.assertEqual(self.inst.ipc('invoke', other, 'archive'), 'expired', 'an action it does not offer')
        self.assertEqual(self.client.invoked(other), [])
        self.assertTrue(self.row(other)['active'])

    def test_dismiss_keeps_history_and_restore_brings_the_card_back(self):
        ident = self.client.notify('Hello', 'x', actions=['default', 'Open'], timeout=0)
        self.cards([ident])
        self.assertEqual(self.inst.ipc('dismiss', ident), 'ok')
        self.assertEqual(self.client.wait_closed(ident), 2)
        self.cards([])
        self.assertFalse(self.row(ident)['active'])
        self.assertEqual(self.inst.ipc('restore'), 'ok')
        self.cards([ident])
        self.assertFalse(self.row(ident)['active'], 'a restored card cannot act: its app was told')
        self.assertEqual(self.inst.ipc('invoke', ident, 'default'), 'expired')
        self.inst.ipc('dismissAll')
        self.cards([])
        self.assertEqual(self.inst.ipc('restore'), 'ok', 'the one before it comes back next, as mako had it')
        self.inst.ipc('dismissAll')

    def test_dismiss_all_closes_every_notification_to_its_app(self):
        ids = [self.client.notify(f'n{i}', timeout=0) for i in range(4)]
        self.cards(ids[:3], queued=[ids[3]])
        self.assertEqual(self.inst.ipc('dismissAll'), 'ok')
        self.cards([], queued=[])
        for ident in ids:
            self.assertEqual(self.client.wait_closed(ident), 2)
            self.assertFalse(self.row(ident)['active'])

    def test_an_app_that_closes_its_notification_removes_the_card(self):
        ident = self.client.notify('Closing', timeout=0)
        self.cards([ident])
        self.client.interface().CloseNotification(ident)
        self.cards([])
        self.assertEqual(self.client.closed(ident) or self.client.wait_closed(ident), 3)
        self.assertFalse(self.row(ident)['active'])

    def test_timeouts_expire_the_card_and_the_pointer_pauses_them(self):
        short = self.client.notify('Short', timeout=400)
        self.assertEqual(self.client.wait_closed(short), 1, 'expired')
        self.cards([])
        self.assertFalse(self.row(short)['active'], 'it stays in the history, no longer actionable')
        self.inst.ipc('hold', 'true')
        held = self.client.notify('Held', timeout=300)
        self.client.pump(1.3)
        self.assertIsNone(self.client.closed(held), 'a paused card does not expire')
        self.cards([held])
        self.inst.ipc('hold', 'false')
        self.assertEqual(self.client.wait_closed(held), 1)
        never = self.client.notify('Never', timeout=0)
        urgent = self.client.notify('Urgent', timeout=-1, hints={'urgency': self.client.dbus.Byte(2)})
        self.client.pump(1.5)
        self.cards([never, urgent])

    def test_three_cards_at_a_time_and_the_rest_wait(self):
        ids = [self.client.notify(f'n{i}', timeout=0) for i in range(5)]
        status = self.cards(ids[:3], queued=ids[3:])
        self.assertEqual(status['more'], 2)
        self.inst.ipc('dismiss', ids[2])
        self.cards([ids[0], ids[1], ids[3]], queued=[ids[4]])
        self.inst.ipc('dismissAll')
        self.cards([], queued=[])

    def test_a_cards_own_signals_do_what_the_pointer_and_buttons_mean(self):
        """(The signals are sent over IPC: offscreen has no pointer. CardTest runs the card's side of them.)"""
        withdefault = self.client.notify('With default', actions=['default', 'Open', 'read', 'Mark read'], timeout=0)
        nodefault = self.client.notify('No default', actions=['read', 'Mark read'], timeout=0)
        middle = self.client.notify('Middle', actions=['default', 'Open'], timeout=0)
        self.cards([withdefault, nodefault, middle])
        self.assertEqual(self.inst.ipc('card', nodefault, 'activate'), 'ok')
        self.assertEqual(self.client.wait_closed(nodefault), 2, 'a click on a card with no default dismisses it')
        self.assertEqual(self.client.invoked(nodefault), [])
        self.inst.ipc('card', withdefault, 'activate')
        self.assertEqual(self.client.wait_closed(withdefault), 2)
        self.assertEqual(self.client.invoked(withdefault), ['default'], 'a click runs default, and nothing else closes it twice')
        self.inst.ipc('card', middle, 'middle')
        self.client.pump(0.5)
        self.assertEqual(self.client.invoked(middle), ['default'])
        self.cards([])
        self.assertFalse(any(r['active'] for r in self.inst.json('snapshot') if r['id'] in (withdefault, nodefault, middle)))
        # The X dismisses, a button asks for its action, the countdown expires, Reply opens quick reply.
        x = self.client.notify('X', timeout=0)
        button = self.client.notify('Button', actions=['read', 'Mark read'], timeout=0)
        run_out = self.client.notify('Countdown', timeout=0)
        reply = self.client.notify('Mina', timeout=0, hints=gaggle_hints(self.client, conversation='gaggle:person:77'))
        self.cards([x, button, run_out], queued=[reply])
        self.inst.ipc('card', x, 'dismiss')
        self.assertEqual(self.client.wait_closed(x), 2)
        self.inst.ipc('card', button, 'action:read')
        self.client.pump(0.4)
        self.assertEqual(self.client.invoked(button), ['read'])
        self.inst.ipc('card', run_out, 'expire')
        self.assertEqual(self.client.wait_closed(run_out), 1)
        self.cards([reply], queued=[])
        self.assertEqual(self.inst.ipc('card', reply, 'reply:person:77'), 'ok')
        self.assertEqual(self.inst.json('state', target='stub')['opened'][-1], 'person:77')
        self.assertEqual(self.inst.ipc('card', reply, 'nonsense'), 'unknown')

    def test_a_quiet_replace_updates_in_place_and_never_brings_a_card_back(self):
        # Messenger re-sends a voice note's card with its words and suppress-sound: an update, not an arrival.
        quiet = {'suppress-sound': self.client.dbus.Boolean(True)}
        # On screen: the card itself changes.
        shown = self.client.notify('Mina', 'Voice note 0:04', app='Gaggle', timeout=0, actions=['default', 'Open'],
                                   hints=gaggle_hints(self.client, lines=('Voice note 0:04',)))
        self.cards([shown])
        self.client.notify('Mina', 'Voice note 0:04: see you at six', app='Gaggle', replaces=shown, timeout=0,
                           actions=['default', 'Open'], hints=gaggle_hints(self.client, lines=('Voice note 0:04: see you at six',), **quiet))
        self.assertTrue(ns.wait_for(lambda: self.row(shown)['body'] == 'Voice note 0:04: see you at six', 5))
        self.cards([shown])
        # Seen in quick reply (so no card), then quick reply closed: the words arriving bring no card either.
        self.assertEqual(self.inst.ipc('focus', 'person:13', target='stub'), 'ok')
        seen = self.client.notify('Dari', 'Voice note 0:09', app='Gaggle', timeout=0, actions=['default', 'Open'],
                                  hints=gaggle_hints(self.client, lines=('Voice note 0:09',), conversation='gaggle:person:13'))
        self.client.pump(0.4)
        self.cards([shown])
        self.assertEqual(self.inst.ipc('focus', '', target='stub'), 'ok')
        self.client.notify('Dari', 'Voice note 0:09: on my way', app='Gaggle', replaces=seen, timeout=0, actions=['default', 'Open'],
                           hints=gaggle_hints(self.client, lines=('Voice note 0:09: on my way',), conversation='gaggle:person:13', **quiet))
        self.assertTrue(ns.wait_for(lambda: self.row(seen)['body'] == 'Voice note 0:09: on my way', 5))
        self.client.pump(0.4)
        self.cards([shown])
        # A replace without the hint is a new message for that conversation: it shows.
        self.client.notify('Dari', 'And one more', app='Gaggle', replaces=seen, timeout=0, actions=['default', 'Open'],
                           hints=gaggle_hints(self.client, count=2, lines=('Voice note 0:09: on my way', 'And one more'),
                                              conversation='gaggle:person:13'))
        self.cards([shown, seen])

    def test_a_quiet_replace_of_a_hidden_one_is_not_another_unseen_arrival(self):
        self.assertEqual(self.inst.ipc('mode', 'goose-dnd', 'true'), 'ok')
        before = self.inst.status()['unseen']
        ident = self.client.notify('Mina', 'Voice note 0:04', app='Gaggle', timeout=0, actions=['default', 'Open'],
                                   hints=gaggle_hints(self.client, lines=('Voice note 0:04',)))
        self.client.pump(0.4)
        self.assertEqual(self.inst.status()['unseen'], before + 1)
        self.client.notify('Mina', 'Voice note 0:04: see you at six', app='Gaggle', replaces=ident, timeout=0, actions=['default', 'Open'],
                           hints=gaggle_hints(self.client, lines=('Voice note 0:04: see you at six',),
                                              **{'suppress-sound': self.client.dbus.Boolean(True)}))
        self.assertTrue(ns.wait_for(lambda: self.row(ident)['body'] == 'Voice note 0:04: see you at six', 5))
        self.cards([])
        self.assertEqual(self.inst.status()['unseen'], before + 1)

    def test_do_not_disturb_hides_cards_but_keeps_everything(self):
        self.assertEqual(self.inst.ipc('mode', 'goose-dnd', 'true'), 'ok')
        self.assertEqual(self.inst.json('modes'), ['goose-dnd'])
        before = self.inst.status()['unseen']
        quiet = self.client.notify('Quiet', 'x', actions=['default', 'Open', 'later', 'Later'], timeout=0)
        self.client.pump(0.4)
        self.cards([])
        self.assertEqual(self.inst.status()['unseen'], before + 1)
        row = self.row(quiet)
        self.assertEqual((row['active'], row.get('suppressed')), (True, True))
        # A replace of a hidden one updates its row, still hidden, and counts as another arrival.
        self.client.notify('Quiet 2', 'y', replaces=quiet, actions=['default', 'Open', 'later', 'Later'], timeout=0)
        self.assertTrue(ns.wait_for(lambda: self.row(quiet)['summary'] == 'Quiet 2', 5))
        self.cards([])
        self.assertEqual(self.inst.status()['unseen'], before + 2)
        # The center can still act on it, and the app hears.
        self.assertEqual(self.inst.ipc('invoke', quiet, 'later'), 'ok')
        self.client.pump(0.4)
        self.assertEqual(self.client.invoked(quiet), ['later'])
        # A critical one shows anyway.
        urgent = self.client.notify('Urgent', timeout=0, hints={'urgency': self.client.dbus.Byte(2)})
        self.cards([urgent])
        # Leaving the mode never pops the hidden ones up.
        self.inst.ipc('mode', 'goose-dnd', 'false')
        self.client.notify('Hidden then shown', timeout=0)
        self.client.pump(0.4)
        self.assertEqual(len(self.inst.status()['cards']), 2, 'only the critical one and the new one')

    def test_game_mode_is_the_same_and_turning_it_on_clears_what_it_hides(self):
        shown = self.client.notify('Routine', timeout=0)
        urgent = self.client.notify('Urgent', timeout=0, hints={'urgency': self.client.dbus.Byte(2)})
        self.cards([shown, urgent])
        self.inst.ipc('mode', 'goose-game', 'true')
        self.cards([urgent])
        self.assertTrue(self.row(shown)['active'], 'hidden, not closed: it can still act')
        self.assertTrue(self.row(shown).get('suppressed'))
        later = self.client.notify('Later', timeout=0)
        self.client.pump(0.3)
        self.cards([urgent])
        self.assertTrue(self.row(later).get('suppressed'))

    def test_show_banners_while_gaming_lets_routine_cards_through_under_game_mode(self):
        critical = {'urgency': self.client.dbus.Byte(2)}
        self.assertEqual(self.inst.ipc('gameBanners'), 'false', 'off unless the person turned it on')
        self.assertFalse(self.inst.status()['gameBanners'])
        self.inst.ipc('mode', 'goose-game', 'true')
        early = self.client.notify('Early', timeout=0)
        self.client.pump(0.4)
        self.cards([])
        unseen = self.inst.status()['unseen']
        # On: a routine notification pops up while goose-game is on, a critical one as always.
        self.assertEqual(self.inst.ipc('setGameBanners', 'true'), 'ok')
        self.assertEqual(self.inst.ipc('gameBanners'), 'true')
        self.assertTrue(ns.wait_for(lambda: self.inst.changed().get('gameBanners') is True, 5), 'the change file says so')
        self.cards([], queued=[])
        self.assertTrue(self.row(early).get('suppressed'), 'turning it on never brings a hidden one back')
        shown = self.client.notify('Routine', timeout=0)
        low = self.client.notify('Low', timeout=0, hints={'urgency': self.client.dbus.Byte(0)})
        urgent = self.client.notify('Urgent', timeout=0, hints=critical)
        self.cards([shown, low, urgent])
        self.assertFalse(self.row(shown).get('suppressed'))
        self.assertEqual(self.inst.status()['unseen'], unseen, 'what showed did not arrive hidden')
        # Do not disturb wins: it takes the routine cards off, and a new routine one stays hidden.
        self.inst.ipc('mode', 'goose-dnd', 'true')
        self.cards([urgent])
        quiet = self.client.notify('Quiet', timeout=0)
        self.client.pump(0.4)
        self.cards([urgent])
        self.assertTrue(self.row(quiet).get('suppressed'), 'game + Do not disturb + the setting: still hidden')
        self.assertEqual(self.inst.status()['unseen'], unseen + 1)
        self.inst.ipc('mode', 'goose-dnd', 'false')
        # Presentation hides everything whatever the setting says.
        self.inst.ipc('mode', 'xhr1s-presentation', 'true')
        self.cards([])
        presenting = self.client.notify('Presenting?', timeout=0)
        self.client.pump(0.4)
        self.cards([])
        self.assertTrue(self.row(presenting).get('suppressed'))
        self.inst.ipc('mode', 'xhr1s-presentation', 'false')
        # Off while gaming: the routine cards on screen leave (and stay in the history, able to act).
        again = self.client.notify('Again', timeout=0, actions=['default', 'Open', 'later', 'Later'])
        self.cards([again])
        self.assertEqual(self.inst.ipc('setGameBanners', 'false'), 'ok')
        self.cards([])
        self.assertEqual((self.row(again)['active'], self.row(again).get('suppressed')), (True, True))
        self.assertEqual(self.inst.ipc('invoke', again, 'later'), 'ok', 'the center can still act on it')
        self.assertTrue(ns.wait_for(lambda: self.inst.changed().get('gameBanners') is False, 5))
        later = self.client.notify('Later', timeout=0)
        self.client.pump(0.4)
        self.cards([])
        self.assertTrue(self.row(later).get('suppressed'), 'hidden again, as before')
        # A critical one shows either way.
        urgent = self.client.notify('Urgent too', timeout=0, hints=critical)
        self.cards([urgent])
        # Without game mode the setting changes nothing: everything shows or hides as the other modes say.
        self.inst.ipc('mode', 'goose-game', 'false')
        self.inst.ipc('setGameBanners', 'true')
        free = self.client.notify('Free', timeout=0)
        self.cards([urgent, free])
        self.inst.ipc('mode', 'goose-dnd', 'true')
        self.cards([urgent])

    def test_the_cards_draw_above_a_fullscreen_game_only_while_goose_game_is_on(self):
        self.assertEqual(self.inst.status()['layer'], 'top')
        self.inst.ipc('mode', 'goose-dnd', 'true')
        self.assertEqual(self.inst.status()['layer'], 'top', 'Do not disturb alone is no game')
        self.inst.ipc('mode', 'goose-game', 'true')
        self.assertEqual(self.inst.status()['layer'], 'overlay')
        self.inst.ipc('setGameBanners', 'true')
        self.assertEqual(self.inst.status()['layer'], 'overlay', 'the setting changes what shows, not where')
        self.inst.ipc('mode', 'goose-dnd', 'false')
        self.assertEqual(self.inst.status()['layer'], 'overlay')
        self.inst.ipc('mode', 'goose-game', 'false')
        self.assertEqual(self.inst.status()['layer'], 'top')
        self.inst.ipc('mode', 'xhr1s-presentation', 'true')
        self.assertEqual(self.inst.status()['layer'], 'top', 'below the presenter\'s drawing overlay')

    def test_presentation_hides_everything_but_presentings_own_notices(self):
        self.inst.ipc('mode', 'xhr1s-presentation', 'true')
        urgent = self.client.notify('Urgent', timeout=0, hints={'urgency': self.client.dbus.Byte(2)})
        plain = self.client.notify('Routine', timeout=0)
        name_only = self.client.notify('Name only', app='Presenting', timeout=0)
        category_only = self.client.notify('Category only', app='Other', timeout=0, hints={'category': 'goose.presenting'})
        self.client.pump(0.5)
        self.cards([])
        for ident in (urgent, plain, name_only, category_only):
            self.assertTrue(self.row(ident).get('suppressed'), ident)
        notice = self.client.notify("Couldn't start", 'Try again.', app='Presenting', timeout=-1,
                                    hints={'category': 'goose.presenting'})
        self.cards([notice])
        critical_notice = self.client.notify('Drawing', app='Presenting', timeout=-1,
                                            hints={'category': 'goose.presenting', 'urgency': self.client.dbus.Byte(2)})
        self.cards([notice, critical_notice])
        # The Presenting notices time out after six seconds even when critical (the unit check is in tst_notify_history).
        self.inst.ipc('mode', 'xhr1s-presentation', 'false')
        self.assertEqual(self.inst.json('modes'), [])

    def test_turning_a_mode_on_removes_the_cards_it_hides(self):
        ids = [self.client.notify(f'n{i}', timeout=0) for i in range(5)]
        self.cards(ids[:3], queued=ids[3:])
        self.inst.ipc('mode', 'xhr1s-presentation', 'true')
        self.cards([], queued=[])
        self.assertTrue(all(self.row(i)['active'] for i in ids))

    def test_unknown_modes_are_refused(self):
        self.assertEqual(self.inst.ipc('mode', 'sleep', 'true'), 'invalid')
        self.assertEqual(self.inst.json('modes'), [])

    def test_the_change_file_counts_changes_and_carries_no_text(self):
        start = ns.wait_for(lambda: self.inst.changed().get('seq'), 5)
        ident = self.client.notify(SENTINEL, f'{SENTINEL} body', timeout=0)
        self.cards([ident])
        self.assertTrue(ns.wait_for(lambda: self.inst.changed().get('seq', 0) > start, 5))
        mid = self.inst.changed()
        self.inst.ipc('mode', 'goose-dnd', 'true')
        self.assertTrue(ns.wait_for(lambda: self.inst.changed().get('modes') == ['goose-dnd'], 5))
        self.assertGreater(self.inst.changed()['seq'], mid['seq'])
        self.assertIs(self.inst.changed()['gameBanners'], False, 'the setting rides along, off by default')
        before = self.inst.changed()['seq']
        self.inst.ipc('setGameBanners', 'true')
        self.assertTrue(ns.wait_for(lambda: self.inst.changed().get('gameBanners') is True, 5), 'changing it rewrites the file')
        self.assertGreater(self.inst.changed()['seq'], before)
        self.assertEqual(self.inst.changed()['modes'], ['goose-dnd'])
        self.client.notify('Hidden', timeout=0)
        self.assertTrue(ns.wait_for(lambda: self.inst.changed().get('unseen', 0) >= 1, 5))
        self.assertEqual(self.inst.ipc('seen'), 'ok')
        self.assertTrue(ns.wait_for(lambda: self.inst.changed().get('unseen') == 0, 5))
        raw = (self.inst.state_dir / 'changed').read_text()
        self.assertNotIn(SENTINEL, raw)
        self.assertEqual(json.loads((self.inst.state_dir / 'modes.json').read_text()), ['goose-dnd'])
        self.assertEqual([p.name for p in self.inst.state_dir.iterdir() if p.name.endswith('.tmp') or '.pid.' in p.name], [])


@NEEDS
class FocusTest(unittest.TestCase):
    """A click on a card's body brings the app's window forward. Offscreen there is no Hyprland, so the checks IPC hands
    goose-notify stand-in windows and a hook that records what it is asked to focus or restore (GOOSE_UISHOT=1)."""

    @classmethod
    def setUpClass(cls):
        cls.rig = ns.Rig()
        cls.inst = cls.rig.start_notify(GOOSE_NOTIFY_FOCUS_WATCH_MS='1500')
        if not cls.inst.ready():
            cls.rig.close()
            raise AssertionError('goose-notify did not start:\n' + cls.inst.log())
        cls.client = ns.Client(cls.rig.bus)
        ns.wait_for(lambda: cls.client.owner_pid() == cls.inst.pid, 8)

    @classmethod
    def tearDownClass(cls):
        problems = bad_lines(cls.inst.log())
        cls.rig.close()
        assert not problems, problems

    def setUp(self):
        self.inst.ipc('hold', 'true')
        self.inst.ipc('dismissAll')
        # The instance is shared: a previous test's window watch (no window yet) must run out before this one sets
        # windows, or it would focus them too.
        self.assertTrue(ns.wait_for(lambda: not self.inst.status()['focusPending'], 5))
        self.windows([])
        self.inst.ipc('launchables', 'null')

    def launchables(self, names):
        self.assertEqual(self.inst.ipc('launchables', json.dumps({'list': names})), 'ok')

    def launches(self):
        return json.loads(self.inst.ipc('launchLog'))

    def expired_row(self, **notify):
        """A Gaggle row whose card has timed out: the notification is gone, the row stays in the history."""
        ident = self.gaggle(**notify)
        self.inst.ipc('card', ident, 'expire')
        self.assertEqual(self.client.wait_closed(ident), 1)
        self.assertTrue(ns.wait_for(lambda: not self.row(ident)['active'], 5))
        return ident

    def row(self, ident):
        return next(r for r in self.inst.json('snapshot') if r['id'] == ident)

    def windows(self, windows):
        self.assertEqual(self.inst.ipc('windows', json.dumps({'list': windows})), 'ok')

    def calls(self):
        return json.loads(self.inst.ipc('focusLog'))

    def gaggle(self, **extra):
        hints = {'desktop-entry': 'gaggle', 'category': 'im.received'}
        hints.update(extra)
        ident = self.client.notify('Mina Park', 'Hi', app='Gaggle', actions=['default', 'Open', 'read', 'Mark read'],
                                   hints=hints, timeout=0)
        self.assertTrue(ns.wait_for(lambda: ident in self.inst.status()['cards'], 5))
        return ident

    def settle(self, seconds=0.6):
        self.client.pump(seconds)

    def test_a_click_on_the_body_focuses_the_apps_window(self):
        self.windows([{'address': '0xaaa', 'appId': 'foot'}, {'address': '0xbbb', 'appId': 'gaggle'}])
        ident = self.gaggle()
        self.inst.ipc('card', ident, 'activate')
        self.assertEqual(self.client.wait_closed(ident), 2)
        self.assertEqual(self.client.invoked(ident), ['default'])
        self.assertEqual(self.calls(), [{'address': '0xbbb', 'kind': 'focus'}])
        self.assertFalse(self.inst.status()['focusPending'])

    def test_without_the_hook_the_window_is_activated_through_its_handle(self):
        self.windows([{'address': '0xbbb', 'appId': 'gaggle'}])
        self.assertEqual(self.inst.ipc('realFocus', 'true'), 'ok')
        ident = self.gaggle()
        self.inst.ipc('card', ident, 'activate')
        self.assertEqual(self.client.wait_closed(ident), 2)
        self.assertEqual(self.calls(), [{'address': '0xbbb', 'kind': 'activate'}])

    def test_a_middle_click_and_the_bridges_invoke_focus_it_too(self):
        self.windows([{'address': '0xbbb', 'appId': 'Gaggle'}])
        middle = self.gaggle()
        self.inst.ipc('card', middle, 'middle')
        self.settle()
        self.assertEqual(self.client.invoked(middle), ['default'])
        self.assertEqual(self.calls(), [{'address': '0xbbb', 'kind': 'focus'}])
        self.windows([{'address': '0xccc', 'appId': 'gaggle'}])
        bridged = self.gaggle()
        self.assertEqual(self.inst.ipc('invoke', bridged, 'default'), 'ok')
        self.settle()
        self.assertEqual(self.calls(), [{'address': '0xccc', 'kind': 'focus'}])

    def test_other_actions_and_a_dismiss_never_move_the_focus(self):
        self.windows([{'address': '0xbbb', 'appId': 'gaggle'}])
        buttons = self.gaggle()
        self.inst.ipc('card', buttons, 'action:read')
        self.settle()
        self.assertEqual(self.client.invoked(buttons), ['read'])
        reply = self.gaggle()
        self.inst.ipc('card', reply, 'reply:person:12')
        closed = self.gaggle()
        self.inst.ipc('card', closed, 'dismiss')
        self.assertEqual(self.client.wait_closed(closed), 2)
        expired = self.gaggle()
        self.inst.ipc('card', expired, 'expire')
        self.assertEqual(self.client.wait_closed(expired), 1)
        bridged = self.gaggle()
        self.assertEqual(self.inst.ipc('invoke', bridged, 'read'), 'ok')
        self.assertEqual(self.inst.ipc('dismiss', self.gaggle()), 'ok')
        # A card with no default action: a click only dismisses it.
        plain = self.client.notify('Plain', app='Gaggle', actions=['read', 'Mark read'], hints={'desktop-entry': 'gaggle'}, timeout=0)
        self.assertTrue(ns.wait_for(lambda: plain in self.inst.status()['cards'], 5))
        self.inst.ipc('card', plain, 'activate')
        self.assertEqual(self.client.wait_closed(plain), 2)
        self.settle()
        self.assertEqual(self.calls(), [])
        self.assertFalse(self.inst.status()['focusPending'])
        # An action that is gone does nothing either.
        self.assertEqual(self.inst.ipc('invoke', buttons, 'default'), 'expired')
        self.assertEqual(self.calls(), [])

    def test_a_card_for_a_popped_out_chat_focuses_that_pop_out(self):
        marker = 'gaggle-popout:person:'
        self.windows([{'address': '0x111', 'appId': 'gaggle'},
                      {'address': '0x222', 'appId': 'gaggle', 'initialTitle': marker + '12'},
                      {'address': '0x333', 'appId': 'gaggle', 'initialTitle': marker + '13'}])
        for conversation, address in (('gaggle:person:13', '0x333'), ('gaggle:person:12', '0x222'),
                                      ('gaggle:person:99', '0x111'), ('gaggle:chat:13', '0x111')):
            ident = self.gaggle(**{'x-goose-conversation': conversation})
            self.inst.ipc('card', ident, 'activate')
            self.assertEqual(self.client.wait_closed(ident), 2)
            self.assertEqual(self.calls()[-1], {'address': address, 'kind': 'focus'}, conversation)

    def test_a_minimized_pop_out_is_restored_and_a_tray_main_window_is_waited_for(self):
        self.windows([{'address': '0x222', 'appId': 'gaggle', 'initialTitle': 'gaggle-popout:person:12', 'workspace': 'special:goose-minimized'}])
        ident = self.gaggle(**{'x-goose-conversation': 'gaggle:person:12'})
        self.inst.ipc('card', ident, 'activate')
        self.assertEqual(self.client.wait_closed(ident), 2)
        self.assertEqual(self.calls(), [{'address': '0x222', 'kind': 'restore'}])
        # Another conversation's card with only that pop-out open: not its window; the click waits for the main window.
        self.windows([{'address': '0x222', 'appId': 'gaggle', 'initialTitle': 'gaggle-popout:person:12'}])
        other = self.gaggle(**{'x-goose-conversation': 'gaggle:person:13'})
        self.inst.ipc('card', other, 'activate')
        self.assertEqual(self.client.wait_closed(other), 2)
        self.settle()
        self.assertEqual(self.calls(), [])
        self.assertTrue(self.inst.status()['focusPending'])
        self.windows([{'address': '0x222', 'appId': 'gaggle', 'initialTitle': 'gaggle-popout:person:12'},
                      {'address': '0x111', 'appId': 'gaggle'}])
        self.assertTrue(ns.wait_for(lambda: self.calls() == [{'address': '0x111', 'kind': 'focus'}], 3))

    def test_the_first_listed_window_of_the_app_is_the_one_not_the_focused_player(self):
        self.windows([{'address': '0x111', 'appId': 'gaggle', 'focusHistoryID': 4},
                      {'address': '0x222', 'appId': 'gaggle', 'focusHistoryID': 1, 'activated': True},
                      {'address': '0x333', 'appId': 'gaggle-helper', 'focusHistoryID': 0}])
        ident = self.gaggle()
        self.inst.ipc('card', ident, 'activate')
        self.assertEqual(self.client.wait_closed(ident), 2)
        self.assertEqual(self.calls(), [{'address': '0x111', 'kind': 'focus'}])

    def test_a_minimized_main_window_is_restored_while_the_player_has_the_focus(self):
        self.windows([{'address': '0x111', 'appId': 'gaggle', 'workspace': 'special:goose-minimized'},
                      {'address': '0x222', 'appId': 'gaggle', 'activated': True, 'focusHistoryID': 0}])
        ident = self.gaggle()
        self.inst.ipc('card', ident, 'activate')
        self.assertEqual(self.client.wait_closed(ident), 2)
        self.assertEqual(self.calls(), [{'address': '0x111', 'kind': 'restore'}])

    def test_a_click_fetches_the_window_details_again_and_keeps_asking_while_it_waits(self):
        before = int(self.inst.ipc('refreshes'))
        ident = self.gaggle()
        self.inst.ipc('card', ident, 'activate')
        self.assertEqual(self.client.wait_closed(ident), 2)
        self.assertGreaterEqual(int(self.inst.ipc('refreshes')), before + 1, 'asked on the click')
        self.assertTrue(ns.wait_for(lambda: int(self.inst.ipc('refreshes')) >= before + 3, 3), 'and again while it waits')
        self.assertTrue(ns.wait_for(lambda: not self.inst.status()['focusPending'], 4), 'the wait ends')

    def test_a_minimized_window_is_restored_not_focused(self):
        self.windows([{'address': '0x111', 'appId': 'gaggle', 'workspace': 'special:goose-minimized'}])
        ident = self.gaggle()
        self.inst.ipc('card', ident, 'activate')
        self.assertEqual(self.client.wait_closed(ident), 2)
        self.assertEqual(self.calls(), [{'address': '0x111', 'kind': 'restore'}])

    def test_the_app_name_matches_only_exactly_and_only_without_a_desktop_entry_match(self):
        self.windows([{'address': '0x111', 'appId': 'thunderbird'}, {'address': '0x222', 'appId': 'mail'}])
        ident = self.client.notify('New mail', app='Mail', actions=['default', 'Open'], timeout=0)
        self.assertTrue(ns.wait_for(lambda: ident in self.inst.status()['cards'], 5))
        self.inst.ipc('card', ident, 'activate')
        self.assertEqual(self.client.wait_closed(ident), 2)
        self.assertEqual(self.calls(), [{'address': '0x222', 'kind': 'focus'}], 'the app name, no desktop entry')
        self.windows([{'address': '0x333', 'appId': 'mailspring'}])
        near = self.client.notify('New mail', app='Mail', actions=['default', 'Open'], timeout=0)
        self.assertTrue(ns.wait_for(lambda: near in self.inst.status()['cards'], 5))
        self.inst.ipc('card', near, 'activate')
        self.assertEqual(self.client.wait_closed(near), 2)
        self.assertEqual(self.calls(), [], 'a near name is not the app')
        self.assertTrue(self.inst.status()['focusPending'])
        # The desktop entry wins over a window that only has the app's name.
        self.windows([{'address': '0x444', 'appId': 'gaggle'}, {'address': '0x555', 'appId': 'Gaggle-notes'}])
        ident = self.gaggle()
        self.inst.ipc('card', ident, 'activate')
        self.assertEqual(self.client.wait_closed(ident), 2)
        self.assertEqual(self.calls(), [{'address': '0x444', 'kind': 'focus'}])

    def test_a_click_waits_for_the_window_to_appear(self):
        ident = self.gaggle()
        self.inst.ipc('card', ident, 'activate')
        self.assertEqual(self.client.wait_closed(ident), 2)
        self.assertTrue(self.inst.status()['focusPending'], 'no window yet: the click keeps watching')
        self.assertEqual(self.calls(), [])
        self.assertEqual(self.inst.ipc('windows', json.dumps({'list': [{'address': '0x777', 'appId': 'gaggle'}]})), 'ok')
        self.assertTrue(ns.wait_for(lambda: self.calls() == [{'address': '0x777', 'kind': 'focus'}], 3),
                        'the window was focused when it appeared: %r' % self.calls())
        self.assertFalse(self.inst.status()['focusPending'])
        self.settle(0.8)
        self.assertEqual(len(self.calls()), 1, 'once')

    def test_the_wait_ends_and_a_newer_click_replaces_it(self):
        ident = self.gaggle()
        self.inst.ipc('card', ident, 'activate')
        self.assertTrue(self.inst.status()['focusPending'])
        self.assertTrue(ns.wait_for(lambda: not self.inst.status()['focusPending'], 4), 'the wait ends after a few seconds')
        self.windows([{'address': '0x777', 'appId': 'gaggle'}])
        self.settle(0.8)
        self.assertEqual(self.calls(), [], 'a window that appears after the wait is left alone')
        # A newer click replaces a pending one: the first app's window appearing later is not focused.
        self.windows([])
        first = self.gaggle()
        self.inst.ipc('card', first, 'activate')
        self.assertTrue(self.inst.status()['focusPending'])
        self.inst.ipc('windows', json.dumps({'list': [{'address': '0x888', 'appId': 'mail'}]}))
        other = self.client.notify('Mail', app='Mail', actions=['default', 'Open'], hints={'desktop-entry': 'mail'}, timeout=0)
        self.assertTrue(ns.wait_for(lambda: other in self.inst.status()['cards'], 5))
        self.inst.ipc('card', other, 'activate')
        self.assertEqual(self.client.wait_closed(other), 2)
        self.assertEqual(self.calls(), [{'address': '0x888', 'kind': 'focus'}])
        self.assertFalse(self.inst.status()['focusPending'], 'the newer click replaced the wait')
        self.inst.ipc('windows', json.dumps({'list': [{'address': '0x888', 'appId': 'mail'}, {'address': '0x999', 'appId': 'gaggle'}]}))
        self.settle(0.8)
        self.assertEqual(self.calls(), [], 'the replaced wait does not focus the first app later')

    # ---- A click on a row of the notification center (the bridge's `open`)
    def test_an_expired_row_focuses_its_apps_window(self):
        self.windows([{'address': '0xaaa', 'appId': 'foot'}, {'address': '0xbbb', 'appId': 'gaggle'}])
        ident = self.expired_row()
        self.assertTrue(self.row(ident)['opens'])
        self.assertEqual(self.inst.ipc('open', ident), 'ok')
        self.assertEqual(self.calls(), [{'address': '0xbbb', 'kind': 'focus'}])
        self.assertEqual(self.client.invoked(ident), [], 'the app is not told anything: the notification is gone')
        self.assertEqual(self.launches(), [])

    def test_an_expired_rows_minimized_window_is_restored(self):
        self.windows([{'address': '0xbbb', 'appId': 'gaggle', 'workspace': 'special:goose-minimized'}])
        ident = self.expired_row()
        self.assertEqual(self.inst.ipc('open', ident), 'ok')
        self.assertEqual(self.calls(), [{'address': '0xbbb', 'kind': 'restore'}])

    def test_a_row_without_a_default_action_still_focuses_the_sender(self):
        self.windows([{'address': '0xbbb', 'appId': 'gaggle'}])
        plain = self.client.notify('Plain', app='Gaggle', actions=['read', 'Mark read'], hints={'desktop-entry': 'gaggle'}, timeout=0)
        self.assertTrue(ns.wait_for(lambda: plain in self.inst.status()['cards'], 5))
        self.assertEqual(self.inst.ipc('open', plain), 'ok')
        self.assertEqual(self.calls(), [{'address': '0xbbb', 'kind': 'focus'}])
        self.assertEqual(self.client.invoked(plain), [])
        # Opening the app from the center never closes the notification (a resident one, e.g. a player's, stays).
        self.assertIn(plain, self.inst.status()['cards'])

    def test_a_row_with_no_window_launches_its_desktop_entry_and_watches_for_the_window(self):
        self.launchables(['gaggle'])
        ident = self.expired_row()
        self.assertEqual(self.inst.ipc('open', ident), 'launched')
        self.assertEqual(self.launches(), ['gaggle'])
        self.assertEqual(self.calls(), [])
        self.assertTrue(self.inst.status()['focusPending'])
        self.inst.ipc('windows', json.dumps({'list': [{'address': '0xddd', 'appId': 'gaggle'}]}))
        self.assertTrue(ns.wait_for(lambda: self.calls() == [{'address': '0xddd', 'kind': 'focus'}], 5),
                        'the window that appears after the launch is focused')

    def test_a_row_launches_by_app_name_when_it_names_no_desktop_entry(self):
        self.launchables(['mail'])
        ident = self.client.notify('Hello', app='Mail', timeout=0)
        self.assertTrue(ns.wait_for(lambda: ident in self.inst.status()['cards'], 5))
        self.inst.ipc('card', ident, 'expire')
        self.assertEqual(self.client.wait_closed(ident), 1)
        self.assertEqual(self.inst.ipc('open', ident), 'launched')
        self.assertEqual(self.launches(), ['mail'])

    def test_an_unresolvable_row_is_unresolved_and_launches_nothing(self):
        self.launchables(['foot'])
        # An app with no window and no desktop entry.
        ident = self.expired_row()
        self.assertEqual(self.inst.ipc('open', ident), 'unresolved')
        # A notification that names no app at all.
        anonymous = self.client.notify('Anonymous', app='', timeout=0)
        self.assertTrue(ns.wait_for(lambda: anonymous in self.inst.status()['cards'], 5))
        self.inst.ipc('card', anonymous, 'expire')
        self.assertEqual(self.client.wait_closed(anonymous), 1)
        self.assertFalse(self.row(anonymous).get('opens', False))
        self.assertEqual(self.inst.ipc('open', anonymous), 'unresolved')
        self.assertEqual((self.launches(), self.calls()), ([], []))
        self.assertFalse(self.inst.status()['focusPending'])
        # A row that is not in the history (never was).
        self.assertEqual(self.inst.ipc('open', 999999), 'expired')

    def test_an_active_row_with_a_default_action_still_invokes_it_and_focuses(self):
        self.windows([{'address': '0xbbb', 'appId': 'gaggle'}])
        self.launchables(['gaggle'])
        ident = self.gaggle()
        self.assertEqual(self.inst.ipc('open', ident), 'ok')
        self.settle()
        self.assertEqual(self.client.invoked(ident), ['default'])
        self.assertEqual(self.calls(), [{'address': '0xbbb', 'kind': 'focus'}])
        self.assertEqual(self.launches(), [])

    def test_an_active_row_with_a_default_action_and_no_window_is_invoked_and_watched_as_a_card_is(self):
        ident = self.gaggle()
        self.assertEqual(self.inst.ipc('open', ident), 'ok')
        self.settle()
        self.assertEqual(self.client.invoked(ident), ['default'])
        self.assertTrue(self.inst.status()['focusPending'])
        self.assertEqual(self.launches(), [], 'the app got ActionInvoked: it starts itself')

    def test_a_notification_that_names_no_app_focuses_nothing(self):
        self.windows([{'address': '0x111', 'appId': 'gaggle'}, {'address': '0x222', 'appId': 'foot'}])
        ident = self.client.notify('Anonymous', app='', actions=['default', 'Open'], timeout=0)
        self.assertTrue(ns.wait_for(lambda: ident in self.inst.status()['cards'], 5))
        self.inst.ipc('card', ident, 'activate')
        self.assertEqual(self.client.wait_closed(ident), 2)
        self.assertEqual(self.calls(), [])
        self.assertFalse(self.inst.status()['focusPending'])


@NEEDS
class HistoryCapTest(unittest.TestCase):
    def test_a_hundred_rows_and_the_oldest_beyond_that_are_expired(self):
        with ns.Rig() as rig:
            inst = rig.start_notify()
            self.assertTrue(inst.ready(), inst.log())
            client = ns.Client(rig.bus)
            ns.wait_for(lambda: client.owner_pid() == inst.pid, 8)
            inst.ipc('mode', 'goose-dnd', 'true')            # no cards: only the history is under test
            ids = [client.notify(f'n{i}', timeout=0) for i in range(105)]
            self.assertTrue(ns.wait_for(lambda: len(inst.json('snapshot')) == 100 and inst.status()['alive'] == 100, 10))
            rows = inst.json('snapshot')
            self.assertEqual([r['id'] for r in rows], list(reversed(ids[5:])))
            for ident in ids[:5]:
                self.assertEqual(client.wait_closed(ident), 1, 'the cap expires what it drops')
            for ident in ids[5:]:
                self.assertIsNone(client.closed(ident))
            self.assertEqual(bad_lines(inst.log()), [])


@NEEDS
class RestoreTest(unittest.TestCase):
    def test_nothing_dismissed_nothing_to_restore(self):
        with ns.Rig() as rig:
            inst = rig.start_notify()
            self.assertTrue(inst.ready(), inst.log())
            self.assertEqual(inst.ipc('restore'), 'none')
            client = ns.Client(rig.bus)
            ns.wait_for(lambda: client.owner_pid() == inst.pid, 8)
            ident = client.notify('Still here', timeout=0)
            ns.wait_for(lambda: ident in inst.status()['cards'], 5)
            self.assertEqual(inst.ipc('restore'), 'none', 'a notification still on screen was not dismissed')
            inst.ipc('dismiss', ident)
            self.assertEqual(inst.ipc('restore'), 'ok')
            self.assertEqual(inst.ipc('restore'), 'none')


@NEEDS
class PrivacyTest(unittest.TestCase):
    def test_notification_text_reaches_no_log_and_no_file(self):
        with ns.Rig() as rig:
            inst = rig.start_notify()
            self.assertTrue(inst.ready(), inst.log())
            client = ns.Client(rig.bus)
            ns.wait_for(lambda: client.owner_pid() == inst.pid, 8)
            hints = gaggle_hints(client, lines=(f'{SENTINEL} line',), **{'x-goose-label': f'{SENTINEL} label'})
            ident = client.notify(f'{SENTINEL} summary', f'{SENTINEL} body', app=f'{SENTINEL} app', hints=hints, timeout=0,
                                  actions=['default', f'{SENTINEL} action'])
            self.assertTrue(ns.wait_for(lambda: ident in inst.status()['cards'], 5))
            inst.ipc('mode', 'goose-dnd', 'true')
            client.notify(f'{SENTINEL} hidden', timeout=0)
            inst.ipc('dismiss', ident)
            inst.ipc('restore')
            client.pump(1.0)
            inst.status()
            needle = SENTINEL.encode()
            hits = []
            for base in (rig.runtime, rig.work):
                for path in base.rglob('*'):
                    if path.is_file() and not path.is_symlink() and path.suffix not in ('.qml', '.js', '.png', '.svg') \
                            and 'goose-style' not in path.parts:
                        try:
                            if needle in path.read_bytes():
                                hits.append(str(path))
                        except OSError:
                            pass
            self.assertEqual(hits, [], 'notification text found on disk')
            self.assertNotIn(SENTINEL, inst.log())


@NEEDS
class TakeoverTest(unittest.TestCase):
    def owner(self, rig):
        child = rig.spawn([sys.executable, '-W', 'ignore', str(FIXTURES / 'notify_name_owner.py')],
                          env={**rig.env(), 'ADDR': rig.bus}, stdout=subprocess.PIPE, text=True)
        self.assertEqual(child.stdout.readline().strip(), 'ready')
        return child

    def test_another_owner_is_left_alone_and_the_name_is_taken_when_it_leaves(self):
        with ns.Rig() as rig:
            owner = self.owner(rig)
            inst = rig.start_notify(GOOSE_NOTIFY_RECHECK_MS='1000')
            self.assertTrue(inst.ready(), inst.log())
            client = ns.Client(rig.bus)
            time.sleep(3.2)
            self.assertIsNone(owner.poll(), 'a process that is not mako is never stopped')
            self.assertEqual(client.owner_pid(), owner.pid)
            self.assertFalse(inst.status()['owner'])
            self.assertFalse(inst.changed()['owner'])
            log = inst.log()
            warnings = [line for line in log.splitlines() if 'WARN' in line and not any(h in line for h in ns.OWNED_WARNINGS + (
                'HYPRLAND_INSTANCE_SIGNATURE', 'window masks'))]
            self.assertEqual(warnings, [])
            self.assertEqual(sum(1 for line in log.splitlines() if any(w in line for w in ns.OWNED_WARNINGS)), 2,
                             'exactly the two warnings Quickshell logs when the name is taken')
            owner.send_signal(signal.SIGUSR1)
            self.assertTrue(ns.wait_for(lambda: client.owner_pid() == inst.pid, 8), 'Quickshell takes the name by itself')
            self.assertTrue(ns.wait_for(lambda: inst.status()['owner'], 8), 'and the next look says so')
            self.assertTrue(ns.wait_for(lambda: inst.changed().get('owner') is True, 5))
            ident = client.notify('Mine now', timeout=0)
            self.assertTrue(ns.wait_for(lambda: ident in inst.status()['cards'], 5))

    def test_an_owner_whose_exe_is_the_one_allowed_is_stopped(self):
        with ns.Rig() as rig:
            owner = self.owner(rig)
            inst = rig.start_notify(GOOSE_NOTIFY_TAKEOVER_EXE=os.path.realpath(sys.executable))
            self.assertTrue(inst.ready(), inst.log())
            client = ns.Client(rig.bus)
            self.assertTrue(ns.wait_for(lambda: owner.poll() is not None, 6), 'it was asked to stop (SIGTERM)')
            self.assertTrue(ns.wait_for(lambda: client.owner_pid() == inst.pid, 8))
            self.assertTrue(ns.wait_for(lambda: inst.status()['owner'], 8))
            self.assertEqual(bad_lines(inst.log(), ns.OWNED_WARNINGS), [])

    def test_an_owner_whose_binary_was_replaced_while_it_ran_is_still_stopped(self):
        """After a pacman upgrade of mako, /proc/<pid>/exe of the running mako reads "<path> (deleted)": it is
        still mako, and it would otherwise keep the name (and the old banners) for the whole session."""
        with ns.Rig() as rig:
            copy = rig.work / 'mako'
            shutil.copy(os.path.realpath(sys.executable), copy)
            owner = rig.spawn([str(copy), '-W', 'ignore', str(FIXTURES / 'notify_name_owner.py')],
                              env={**rig.env(), 'ADDR': rig.bus, 'PYTHONHOME': '/usr'}, stdout=subprocess.PIPE, text=True)
            self.assertEqual(owner.stdout.readline().strip(), 'ready')
            copy.unlink()
            self.assertTrue(os.readlink(f'/proc/{owner.pid}/exe').endswith(' (deleted)'))
            inst = rig.start_notify(GOOSE_NOTIFY_TAKEOVER_EXE=str(copy))
            self.assertTrue(inst.ready(), inst.log())
            client = ns.Client(rig.bus)
            self.assertTrue(ns.wait_for(lambda: owner.poll() is not None, 6), 'it was asked to stop (SIGTERM)')
            self.assertTrue(ns.wait_for(lambda: client.owner_pid() == inst.pid, 8))
            self.assertTrue(ns.wait_for(lambda: inst.status()['owner'], 8))

    def test_a_different_deleted_binary_is_not_mako(self):
        with ns.Rig() as rig:
            copy = rig.work / 'other-daemon'
            shutil.copy(os.path.realpath(sys.executable), copy)
            owner = rig.spawn([str(copy), '-W', 'ignore', str(FIXTURES / 'notify_name_owner.py')],
                              env={**rig.env(), 'ADDR': rig.bus, 'PYTHONHOME': '/usr'}, stdout=subprocess.PIPE, text=True)
            self.assertEqual(owner.stdout.readline().strip(), 'ready')
            copy.unlink()
            inst = rig.start_notify(GOOSE_NOTIFY_TAKEOVER_EXE=str(rig.work / 'mako'), GOOSE_NOTIFY_RECHECK_MS='1000')
            self.assertTrue(inst.ready(), inst.log())
            time.sleep(3.2)
            self.assertIsNone(owner.poll(), 'only the exact exe, deleted or not, is stopped')
            self.assertFalse(inst.status()['owner'])

    def test_it_never_stops_itself(self):
        with ns.Rig() as rig:
            inst = rig.start_notify(GOOSE_NOTIFY_TAKEOVER_EXE=os.path.realpath(shutil.which('quickshell')))
            self.assertTrue(inst.ready(), inst.log())
            client = ns.Client(rig.bus)
            self.assertTrue(ns.wait_for(lambda: inst.status()['owner'], 6))
            time.sleep(2.5)
            self.assertTrue(inst.alive())
            self.assertEqual(client.owner_pid(), inst.pid)


@NEEDS
class DuplicateTest(unittest.TestCase):
    """`quickshell --no-duplicate` is not atomic: two starts at the same moment (login: hyprland.start, and the D-Bus
    activation of an early notifier) both come up. One owns the name. The other must leave, and the pid file must
    name the owner, or the callers (the bridge, the dock, Super+.) talk to the one that has no name."""

    def start_extra(self, rig, name):
        folder = rig.work / name
        config = ns.scratch_copy(folder)
        log = rig.open_log(name + '.log')
        child = rig.spawn([ns.QUICKSHELL, '--no-color', '-p', str(config)], env=rig.env(GOOSE_NOTIFY_RECHECK_MS='1000'),
                          stdout=log, stderr=subprocess.STDOUT)
        return ns.Instance(rig, child, folder, log.name)

    def test_two_instances_started_together_leave_one_that_owns_everything(self):
        with ns.Rig() as rig:
            first, second = self.start_extra(rig, 'first'), self.start_extra(rig, 'second')
            both = (first, second)
            self.assertTrue(ns.wait_for(lambda: sum(1 for i in both if i.alive()) == 1, 30),
                            'one of the two must leave:\n' + first.log() + second.log())
            survivor = first if first.alive() else second
            loser = second if survivor is first else first
            client = ns.Client(rig.bus)
            self.assertTrue(ns.wait_for(lambda: client.owner_pid() == survivor.pid, 8), 'the survivor owns the name')
            self.assertTrue(ns.wait_for(lambda: survivor.status()['owner'], 8))
            pid_file = rig.runtime / 'goose-notify' / 'notify.pid'
            self.assertTrue(ns.wait_for(lambda: pid_file.read_text().split()[0] == str(survivor.pid), 8),
                            'the pid file names the owner, not the instance that left: ' + pid_file.read_text())
            self.assertTrue(ns.wait_for(lambda: survivor.changed().get('owner') is True, 5))
            self.assertIn('leaving', loser.log())
            ident = client.notify('Still works', timeout=0)
            self.assertTrue(ns.wait_for(lambda: ident in survivor.status()['cards'], 5))
            self.assertTrue(survivor.alive())


@NEEDS
class RestartTest(unittest.TestCase):
    def test_modes_and_the_pid_survive_a_hard_restart(self):
        with ns.Rig() as rig:
            first = rig.start_notify()
            self.assertTrue(first.ready(), first.log())
            client = ns.Client(rig.bus)
            ns.wait_for(lambda: client.owner_pid() == first.pid, 8)
            first.ipc('mode', 'goose-game', 'true')
            first.ipc('mode', 'goose-dnd', 'true')
            self.assertTrue(ns.wait_for(lambda: first.changed().get('modes') == ['goose-game', 'goose-dnd'], 5))
            self.assertEqual(client.notify('One', timeout=0), 1)
            first.stop()
            ns.wait_for(lambda: client.owner_pid() is None, 5)
            second = rig.start_notify()
            self.assertTrue(second.ready(), second.log())
            self.assertNotEqual(second.pid, first.pid)
            self.assertEqual(second.json('modes'), ['goose-game', 'goose-dnd'], 'restored before the server exists')
            self.assertEqual((second.state_dir / 'notify.pid').read_text().splitlines()[0], str(second.pid))
            self.assertTrue(ns.wait_for(lambda: second.changed().get('pid') == second.pid, 5))
            self.assertEqual(second.changed()['modes'], ['goose-game', 'goose-dnd'])
            ns.wait_for(lambda: client.owner_pid() == second.pid, 8)
            client.server = None
            quiet = client.notify('Quiet', timeout=0)
            self.assertEqual(quiet, 1, 'ids start again from 1 in a new instance')
            client.pump(0.5)
            self.assertEqual(second.status()['cards'], [], 'game and Do not disturb still hide it')

    def test_the_game_banners_setting_survives_a_restart_and_a_reboot(self):
        with ns.Rig() as rig:
            settings = rig.home / 'state/goose-notify/settings.json'
            first = rig.start_notify()
            self.assertTrue(first.ready(), first.log())
            self.assertEqual(first.ipc('gameBanners'), 'false', 'no file yet: off')
            self.assertEqual(first.changed()['gameBanners'], False)
            self.assertEqual(first.ipc('setGameBanners', 'true'), 'ok')
            self.assertTrue(ns.wait_for(lambda: settings.exists() and json.loads(settings.read_text() or '{}') == {'gameBanners': True}, 5))
            self.assertEqual((oct(settings.stat().st_mode & 0o777), oct(settings.parent.stat().st_mode & 0o777)), ('0o600', '0o700'))
            first.stop()
            # A restart (a deploy): it is still on, in the first change file too.
            second = rig.start_notify()
            self.assertTrue(second.ready(), second.log())
            self.assertEqual(second.ipc('gameBanners'), 'true')
            self.assertTrue(ns.wait_for(lambda: second.changed().get('pid') == second.pid and second.changed().get('gameBanners') is True, 5))
            self.assertTrue(second.status()['gameBanners'])
            second.stop()
            # A reboot: the runtime folder is gone (modes with it), the state folder is not.
            shutil.rmtree(rig.runtime / 'goose-notify')
            third = rig.start_notify()
            self.assertTrue(third.ready(), third.log())
            self.assertEqual((third.ipc('gameBanners'), third.json('modes')), ('true', []))
            self.assertEqual(third.ipc('setGameBanners', 'false'), 'ok')
            self.assertTrue(ns.wait_for(lambda: json.loads(settings.read_text()) == {'gameBanners': False}, 5))
            third.stop()
            fourth = rig.start_notify()
            self.assertTrue(fourth.ready(), fourth.log())
            self.assertEqual(fourth.ipc('gameBanners'), 'false')
            for inst in (first, second, third, fourth):
                self.assertEqual(bad_lines(inst.log()), [])

    def test_an_unreadable_settings_file_is_the_defaults(self):
        with ns.Rig() as rig:
            folder = rig.home / 'state/goose-notify'
            folder.mkdir(parents=True)
            for content in ('{not json', '', '[true]', '{"gameBanners": "true"}', '{"gameBanners": 1}', 'null', '{"other": true}'):
                (folder / 'settings.json').write_text(content)
                inst = rig.start_notify()
                self.assertTrue(inst.ready(), inst.log())
                self.assertEqual(inst.ipc('gameBanners'), 'false', content)
                inst.stop()
            (folder / 'settings.json').write_text('{"gameBanners": true, "future": 1}')
            inst = rig.start_notify()
            self.assertTrue(inst.ready(), inst.log())
            self.assertEqual(inst.ipc('gameBanners'), 'true')

    def test_without_xdg_state_home_the_state_folder_is_under_home_never_the_real_one(self):
        with ns.Rig() as rig:
            inst = rig.start_notify(XDG_STATE_HOME='')
            self.assertTrue(inst.ready(), inst.log())
            inst.ipc('setGameBanners', 'true')
            settings = rig.home / '.local/state/goose-notify/settings.json'
            self.assertTrue(ns.wait_for(lambda: settings.exists() and json.loads(settings.read_text() or '{}') == {'gameBanners': True}, 5),
                            'under the scratch HOME')
            self.assertFalse((rig.home / 'state').exists())

    def test_unreadable_saved_modes_start_empty(self):
        with ns.Rig() as rig:
            folder = rig.runtime / 'goose-notify'
            folder.mkdir(mode=0o700)
            (folder / 'modes.json').write_text('{not json')
            inst = rig.start_notify()
            self.assertTrue(inst.ready(), inst.log())
            self.assertEqual(inst.json('modes'), [])
            (folder / 'modes.json').write_text('["goose-dnd", "sleep", "goose-dnd", 7]')
            inst.stop()
            again = rig.start_notify()
            self.assertTrue(again.ready(), again.log())
            self.assertEqual(again.json('modes'), ['goose-dnd'], 'known names, once each')


@NEEDS
class QuickReplyTest(unittest.TestCase):
    """notify.qml's side of the hook QuickReply.qml plugs into (the real file is another lane's; the stand-in records)."""

    def test_open_and_notification_arrived(self):
        with ns.Rig() as rig:
            inst = rig.start_notify()
            self.assertTrue(inst.ready(), inst.log())
            self.assertEqual((inst.state_dir / 'notify.pid').read_text().splitlines()[1], 'notifications quick-reply')
            client = ns.Client(rig.bus)
            ns.wait_for(lambda: client.owner_pid() == inst.pid, 8)
            self.assertEqual(inst.ipc('quickReply', 'gaggle:person:12'), 'ok')
            self.assertEqual(inst.ipc('quickReply', 'chat:5'), 'ok')
            self.assertEqual(inst.ipc('quickReply', ''), 'ok')
            first = client.notify('Mina', 'x', app='Gaggle', timeout=0, hints=gaggle_hints(client, conversation='gaggle:person:12'))
            client.notify('Mina', 'y', app='Gaggle', replaces=first, timeout=0,
                          hints=gaggle_hints(client, count=2, lines=('x', 'y'), conversation='gaggle:person:12'))
            client.notify('Other app', 'z', timeout=0)
            client.notify('Telegram', 'z', app='Gaggle', timeout=0, hints=gaggle_hints(client, conversation='gaggle:chat:5'))
            client.notify('Odd', 'z', app='Else', timeout=0, hints=gaggle_hints(client, conversation='other:7'))
            client.pump(0.6)
            state = inst.json('state', target='stub')
            self.assertEqual(state['opened'], ['person:12', 'chat:5', ''])
            self.assertEqual(state['arrivals'], ['person:12', 'person:12', 'chat:5'],
                             'each new or replaced Gaggle notification, with the prefix stripped')

    def test_modes_are_bound_into_quick_reply(self):
        with ns.Rig() as rig:
            inst = rig.start_notify()
            self.assertTrue(inst.ready(), inst.log())
            inst.ipc('mode', 'xhr1s-presentation', 'true')
            self.assertTrue(ns.wait_for(lambda: inst.json('state', target='stub')['modes'] == ['xhr1s-presentation'], 5))

    def test_without_quick_reply_it_says_so_and_the_pid_file_does_not_claim_it(self):
        with ns.Rig() as rig:
            inst = rig.start_notify(quick_reply=False)
            self.assertTrue(inst.ready(), inst.log())
            self.assertEqual((inst.state_dir / 'notify.pid').read_text().splitlines()[1], 'notifications')
            self.assertEqual(inst.ipc('quickReply', 'person:1'), 'unavailable')
            self.assertFalse(inst.status()['quickReply'])

    def test_a_fresh_start_request_opens_quick_reply_with_a_notice(self):
        with ns.Rig() as rig:
            folder = rig.runtime / 'goose-notify'
            folder.mkdir(mode=0o700)
            (folder / 'quick-reply.request').write_text(str(int(time.time() * 1000)))
            inst = rig.start_notify()
            self.assertTrue(inst.ready(), inst.log())
            self.assertTrue(ns.wait_for(lambda: inst.json('state', target='stub')['opened'] == [''], 6))
            self.assertFalse((folder / 'quick-reply.request').exists(), 'the request is consumed')
            self.assertTrue(ns.wait_for(lambda: inst.status()['cards'] == [-1], 3), 'its own notice, with no notification behind it')

    def test_an_old_request_is_ignored(self):
        with ns.Rig() as rig:
            folder = rig.runtime / 'goose-notify'
            folder.mkdir(mode=0o700)
            (folder / 'quick-reply.request').write_text(str(int((time.time() - 30) * 1000)))
            inst = rig.start_notify()
            self.assertTrue(inst.ready(), inst.log())
            time.sleep(1.5)
            self.assertEqual(inst.json('state', target='stub')['opened'], [])
            self.assertEqual(inst.status()['cards'], [])


@NEEDS
class IntegratedQuickReplyTest(unittest.TestCase):
    """The real QuickReply.qml inside goose-notify (its windows made offscreen-safe), against quick reply's fake
    Gaggle API (tests/fixtures/fake_gaggle_api.py, 127.0.0.1, a port of its own): a card's Reply opens the overlay on
    that conversation in-process, a Gaggle notification refetches the open list, and an api.json that appears after
    goose-notify started is found."""

    def setUp(self):
        sys.path.insert(0, str(ROOT / 'tests'))
        import quick_reply_harness as qh
        self.qh = qh
        self.fake_module = qh.load_fake()

    def offscreen_noise(self, log):
        return bad_lines(log, self.qh.EXPECTED_WARNINGS)

    def qr(self, inst):
        return json.loads(inst.ipc('status', target='qrcheck'))

    def test_reply_opens_the_overlay_on_that_conversation_and_arrivals_refetch(self):
        with ns.Rig() as rig:
            folder = rig.work / 'gaggle'
            folder.mkdir()
            fake = self.fake_module.FakeGaggle(folder)
            fake.start()
            try:
                inst = rig.start_notify(quick_reply='real', GOOSE_GAGGLE_API_FILE=str(fake.api_file))
                self.assertTrue(inst.ready(), inst.log())
                self.assertEqual((inst.state_dir / 'notify.pid').read_text().splitlines()[1], 'notifications quick-reply')
                client = ns.Client(rig.bus)
                ns.wait_for(lambda: client.owner_pid() == inst.pid, 8)
                inst.ipc('hold', 'true')
                ident = client.notify('Climbing crew', 'z', app='Gaggle', timeout=0, actions=['default', 'Open', 'read', 'Mark read'],
                                      hints=gaggle_hints(client, conversation='gaggle:chat:5'))
                self.assertTrue(ns.wait_for(lambda: ident in inst.status()['cards'], 5))
                self.assertEqual(inst.ipc('card', ident, 'reply:chat:5'), 'ok')
                state = ns.wait_for(lambda: (lambda s: s if s['phase'] == 'ready' and s['key'] == 'chat:5' else None)(self.qr(inst)), 8)
                self.assertTrue(state, self.qr(inst))
                self.assertTrue(state['shown'] and state['keyboard'])
                self.assertEqual(client.invoked(ident), [], 'Reply is the shell\'s own button, no action on Gaggle')
                self.assertTrue(inst.status()['cards'], 'the card stays until Gaggle closes it')
                # A Messenger notification arriving while it is open refetches the list (the poll is 4 s away).
                asked = len(fake.requests('GET', '/v1/quick?'))
                client.notify('Climbing crew', 'z2', app='Gaggle', replaces=ident, timeout=0, actions=['default', 'Open'],
                              hints=gaggle_hints(client, count=2, lines=('z', 'z2'), conversation='gaggle:chat:5'))
                self.assertTrue(ns.wait_for(lambda: len(fake.requests('GET', '/v1/quick?')) > asked, 3),
                                'notificationArrived refetched the list')
                self.assertEqual(self.qr(inst)['key'], 'chat:5', 'the focused conversation is kept')
                # IPC quickReply with the notification's own key retargets the open overlay.
                self.assertEqual(inst.ipc('quickReply', 'gaggle:person:12'), 'ok')
                self.assertTrue(ns.wait_for(lambda: self.qr(inst)['key'] == 'person:12', 4))
                self.assertEqual(self.offscreen_noise(inst.log()), [])
            finally:
                fake.stop()

    def test_a_message_for_the_conversation_an_open_quick_reply_shows_gets_no_card(self):
        with ns.Rig() as rig:
            folder = rig.work / 'gaggle'
            folder.mkdir()
            fake = self.fake_module.FakeGaggle(folder)
            fake.start()
            try:
                inst = rig.start_notify(quick_reply='real', GOOSE_GAGGLE_API_FILE=str(fake.api_file))
                self.assertTrue(inst.ready(), inst.log())
                client = ns.Client(rig.bus)
                ns.wait_for(lambda: client.owner_pid() == inst.pid, 8)
                inst.ipc('hold', 'true')
                actions = ['default', 'Open']
                # Quick reply closed: the card pops as ever.
                closed = client.notify('Climbing crew', 'a', app='Gaggle', timeout=0, actions=actions,
                                       hints=gaggle_hints(client, conversation='gaggle:chat:5'))
                self.assertTrue(ns.wait_for(lambda: closed in inst.status()['cards'], 5), 'no overlay, so a card')
                self.assertEqual(inst.ipc('dismissAll'), 'ok')
                self.assertTrue(ns.wait_for(lambda: inst.status()['cards'] == [], 5))
                inst.ipc('seen')
                # Open on the group: its messages are in front of the person, so no card and nothing unseen.
                self.assertEqual(inst.ipc('quickReply', 'chat:5'), 'ok')
                self.assertTrue(ns.wait_for(lambda: self.qr(inst)['focusedConversation'] == 'chat:5', 8), self.qr(inst))
                rows = inst.status()['rows']
                watched = client.notify('Climbing crew', 'b', app='Gaggle', timeout=0, actions=actions,
                                        hints=gaggle_hints(client, conversation='gaggle:chat:5'))
                self.assertTrue(ns.wait_for(lambda: inst.status()['rows'] == rows + 1, 5), 'it is in the history as usual')
                client.pump(0.5)
                status = inst.status()
                self.assertEqual((status['cards'], status['queued'], status['unseen']), ([], [], 0),
                                 'no card, and it counts as seen')
                # A replace of it (a second line) keeps no card either; the open list is read again.
                asked = len(fake.requests('GET', '/v1/quick?'))
                client.notify('Climbing crew', 'b2', app='Gaggle', replaces=watched, timeout=0, actions=actions,
                              hints=gaggle_hints(client, count=2, lines=('b', 'b2'), conversation='gaggle:chat:5'))
                self.assertTrue(ns.wait_for(lambda: len(fake.requests('GET', '/v1/quick?')) > asked, 3))
                status = inst.status()
                self.assertEqual((status['cards'], status['unseen']), ([], 0))
                # Another conversation still pops, with its card.
                other = client.notify('Mina', 'c', app='Gaggle', timeout=0, actions=actions,
                                      hints=gaggle_hints(client, conversation='gaggle:person:12'))
                self.assertTrue(ns.wait_for(lambda: other in inst.status()['cards'], 5), 'another conversation pops as usual')
                self.assertEqual(inst.status()['unseen'], 0)
                # Focus moves: the card follows the focus, not the first conversation.
                self.assertEqual(inst.ipc('quickReply', 'person:12'), 'ok')
                self.assertTrue(ns.wait_for(lambda: self.qr(inst)['focusedConversation'] == 'person:12', 4))
                inst.ipc('dismissAll')
                self.assertTrue(ns.wait_for(lambda: inst.status()['cards'] == [], 5))
                client.notify('Mina', 'd', app='Gaggle', timeout=0, actions=actions,
                              hints=gaggle_hints(client, conversation='gaggle:person:12'))
                client.pump(0.5)
                self.assertEqual(inst.status()['cards'], [], 'Mina is the focused one now')
                crew = client.notify('Climbing crew', 'e', app='Gaggle', timeout=0, actions=actions,
                                     hints=gaggle_hints(client, conversation='gaggle:chat:5'))
                self.assertTrue(ns.wait_for(lambda: crew in inst.status()['cards'], 5), 'the group pops now')
                # Closed again: every conversation pops.
                inst.ipc('dismissAll')
                self.assertEqual(inst.ipc('close', target='qrcheck'), 'ok')
                self.assertTrue(ns.wait_for(lambda: not self.qr(inst)['shown'], 5), self.qr(inst))
                self.assertEqual(self.qr(inst)['focusedConversation'], '')
                again = client.notify('Mina', 'f', app='Gaggle', timeout=0, actions=actions,
                                      hints=gaggle_hints(client, conversation='gaggle:person:12'))
                self.assertTrue(ns.wait_for(lambda: again in inst.status()['cards'], 5), 'closed, so it pops')
                self.assertEqual(self.offscreen_noise(inst.log()), [])
            finally:
                fake.stop()

    def test_a_queued_card_and_a_hidden_one_for_the_open_conversation_are_seen_not_shown(self):
        with ns.Rig() as rig:
            folder = rig.work / 'gaggle'
            folder.mkdir()
            fake = self.fake_module.FakeGaggle(folder)
            fake.start()
            try:
                inst = rig.start_notify(quick_reply='real', GOOSE_GAGGLE_API_FILE=str(fake.api_file))
                self.assertTrue(inst.ready(), inst.log())
                client = ns.Client(rig.bus)
                ns.wait_for(lambda: client.owner_pid() == inst.pid, 8)
                inst.ipc('hold', 'true')
                actions = ['default', 'Open']
                # Three cards fill the screen; the group's message waits in the queue (quick reply is closed).
                others = [client.notify(f'other{i}', timeout=0) for i in range(3)]
                self.assertTrue(ns.wait_for(lambda: set(inst.status()['cards']) == set(others), 5), inst.status())
                waiting = client.notify('Climbing crew', 'q', app='Gaggle', timeout=0, actions=actions,
                                        hints=gaggle_hints(client, conversation='gaggle:chat:5'))
                self.assertTrue(ns.wait_for(lambda: inst.status()['queued'] == [waiting], 5), inst.status())
                # Quick reply opens on that group: its messages are in front of the person now.
                self.assertEqual(inst.ipc('quickReply', 'chat:5'), 'ok')
                self.assertTrue(ns.wait_for(lambda: self.qr(inst)['focusedConversation'] == 'chat:5', 8), self.qr(inst))
                # A slot frees: the waiting card does not take it.
                self.assertEqual(inst.ipc('dismiss', others[0]), 'ok')
                self.assertTrue(ns.wait_for(lambda: set(inst.status()['cards']) == set(others[1:]), 5), inst.status())
                client.pump(0.5)
                status = inst.status()
                self.assertEqual((sorted(status['cards']), status['queued']), (sorted(others[1:]), []),
                                 'the queued card for the open conversation never pops')
                # Do not disturb: a message the person reads in the open overlay is seen, not unseen.
                inst.ipc('dismissAll')
                inst.ipc('seen')
                self.assertEqual(inst.ipc('mode', 'goose-dnd', 'true'), 'ok')
                rows = inst.status()['rows']
                client.notify('Climbing crew', 'r', app='Gaggle', timeout=0, actions=actions,
                              hints=gaggle_hints(client, conversation='gaggle:chat:5'))
                self.assertTrue(ns.wait_for(lambda: inst.status()['rows'] == rows + 1, 5))
                self.assertEqual(inst.status()['unseen'], 0, 'read in the open overlay: seen, even under Do not disturb')
                # Another conversation is hidden by the mode and counts as unseen, as ever.
                client.notify('Mina', 's', app='Gaggle', timeout=0, actions=actions,
                              hints=gaggle_hints(client, conversation='gaggle:person:12'))
                self.assertTrue(ns.wait_for(lambda: inst.status()['unseen'] == 1, 5), inst.status())
                self.assertEqual(self.offscreen_noise(inst.log()), [])
            finally:
                fake.stop()

    def test_an_api_file_that_appears_later_is_found(self):
        # goose-notify starts at login, before gaggled: the folder of api.json may not exist yet.
        with ns.Rig() as rig:
            folder = rig.work / 'gaggle'
            inst = rig.start_notify(quick_reply='real', GOOSE_GAGGLE_API_FILE=str(folder / 'api.json'))
            self.assertTrue(inst.ready(), inst.log())
            self.assertEqual(inst.ipc('quickReply', ''), 'ok')
            self.assertTrue(ns.wait_for(lambda: self.qr(inst)['phase'] == 'down', 6), self.qr(inst))
            folder.mkdir()
            fake = self.fake_module.FakeGaggle(folder)
            fake.start()
            try:
                # The hotkey again (or the next poll) reads api.json again.
                self.assertEqual(inst.ipc('quickReply', ''), 'ok')
                self.assertTrue(ns.wait_for(lambda: self.qr(inst)['phase'] == 'ready', 6), self.qr(inst))
                self.assertEqual(self.offscreen_noise(inst.log()), [])
            finally:
                fake.stop()


@NEEDS
class InlineReplyTest(unittest.TestCase):
    """Reply typed in an app's own notification (the `inline-reply` capability, Mailgoose's B3): the real
    NotificationReply.qml (its window made plain, an `rcheck` IPC target added in the scratch copy only) inside
    goose-notify, notified over the private bus. What the app hears is the bus's own NotificationReplied signal."""

    @classmethod
    def setUpClass(cls):
        cls.rig = ns.Rig()
        cls.inst = cls.rig.start_notify()
        if not cls.inst.ready():
            cls.rig.close()
            raise AssertionError('goose-notify did not start:\n' + cls.inst.log())
        cls.client = ns.Client(cls.rig.bus)
        ns.wait_for(lambda: cls.client.owner_pid() == cls.inst.pid, 8)

    @classmethod
    def tearDownClass(cls):
        # (Quickshell 0.3.2 warns, with no text, when a replace lists inline-reply again: it counts the old one.)
        problems = bad_lines(cls.inst.log(), ('duplicate inline-reply actions',))
        cls.rig.close()
        assert not problems, problems

    def setUp(self):
        for mode in ('goose-game', 'goose-dnd', 'xhr1s-presentation'):
            self.inst.ipc('mode', mode, 'false')
        self.inst.ipc('hold', 'true')
        self.close_overlay()
        self.inst.ipc('dismissAll')
        self.client.pump(0.5)
        self.client.signals.clear()

    def reply_state(self):
        return json.loads(self.inst.ipc('status', target='rcheck'))

    def close_overlay(self):
        """Esc, the way a person closes it, then waits until it is gone."""
        if self.reply_state()['shown']:
            self.inst.ipc('press', 'escape', target='rcheck')
            self.inst.ipc('release', 'escape', target='rcheck')
        self.assertTrue(ns.wait_for(lambda: not self.reply_state()['shown'], 5), self.reply_state())

    def mail(self, summary='Dariana K.', body='Are you free for lunch?', timeout=0, reply=True, **hints):
        actions = ['default', 'Open']
        if reply:
            actions += ['inline-reply', 'Reply']
        actions += ['done', 'Done', 'later', 'Later']
        extra = {'desktop-entry': 'mailgoose'}
        if reply:
            extra['x-kde-reply-placeholder-text'] = 'Reply to Dariana K.'
        extra.update(hints)
        ident = self.client.notify(summary, body, app='Mailgoose', timeout=timeout, actions=actions, hints=extra)
        self.assertTrue(ns.wait_for(lambda: ident in self.inst.status()['cards'], 5), self.inst.status())
        return ident

    def open_reply(self, ident):
        self.assertEqual(self.inst.ipc('card', ident, f'reply:n:{ident}'), 'ok', 'the card\'s own Reply')
        state = ns.wait_for(lambda: (lambda s: s if s['shown'] and s['id'] == ident and s['field'] else None)(self.reply_state()), 8)
        self.assertTrue(state, self.reply_state())
        return state

    def replies(self):
        self.client.pump(0.05)
        return [signal for signal in self.client.signals if signal[0] == 'NotificationReplied']

    def row(self, ident):
        return next(row for row in self.inst.json('snapshot') if row['id'] == ident)

    # ---- What is offered
    def test_the_server_advertises_inline_reply_and_the_row_says_which_take_one(self):
        self.assertIn('inline-reply', [str(c) for c in self.client.interface().GetCapabilities()])
        answerable = self.mail()
        plain = self.mail('Newsletter', reply=False)
        self.client.pump(0.3)
        self.assertIs(self.row(answerable).get('inlineReply'), True)
        self.assertNotIn('inlineReply', self.row(plain))
        # The action is never a plain button, in the snapshot the center reads or for the bridge's invoke.
        self.assertEqual([a['id'] for a in self.row(answerable)['actions']], ['default', 'done', 'later'])
        self.assertEqual(self.inst.ipc('invoke', answerable, 'inline-reply'), 'expired')
        self.client.pump(0.3)
        self.assertEqual(self.client.invoked(answerable), [], 'the app was sent no ActionInvoked')
        self.assertEqual(self.inst.ipc('reply', plain), 'expired', 'no reply to a notification that takes none')
        self.assertFalse(self.reply_state()['shown'])
        # An app that lists the action but not the server's capability is not offered Reply either: the flag is
        # Quickshell's (hasInlineReply), which a row without the action never has.
        self.assertEqual(self.inst.ipc('reply', 424242), 'expired')

    def test_the_overlay_opens_for_that_notification_with_its_name_and_lines(self):
        ident = self.mail('Dariana K.', 'ignored body', **{'x-goose-lines': self.client.hint_strings('Are you free for lunch?', 'Or tomorrow?'),
                                                         'x-goose-label': 'Inbox'})
        other = self.mail('Someone else', 'not this one')
        self.assertEqual(self.inst.ipc('card', ident, f'reply:n:{ident}'), 'ok')
        state = ns.wait_for(lambda: (lambda s: s if s['shown'] and s['field'] else None)(self.reply_state()), 8)
        self.assertTrue(state, self.reply_state())
        self.assertEqual((state['id'], state['lines'], state['messages'], state['keyboard']), (ident, 2, True, True))
        view = json.loads(self.inst.ipc('view', target='rcheck'))
        self.assertEqual((view['name'], view['where'], view['placeholder'], view['lines'], view['error']),
                         ('Dariana K.', 'Inbox', 'Reply to Dariana K.', ['Are you free for lunch?', 'Or tomorrow?'], ''))
        self.assertEqual(self.inst.status()['replyOpen'], ident)
        self.assertNotEqual(ident, other)
        # The IPC bridge route opens the same overlay, and one with no lines shows the body.
        self.close_overlay()
        self.assertEqual(self.inst.ipc('reply', other), 'ok')
        self.assertTrue(ns.wait_for(lambda: self.reply_state()['id'] == other, 5))
        view = json.loads(self.inst.ipc('view', target='rcheck'))
        self.assertEqual((view['name'], view['where'], view['lines']), ('Someone else', 'Mailgoose', ['not this one']))
        self.assertEqual(self.client.invoked(ident), [], 'Reply is the shell\'s own button, no action goes to the app')

    # ---- Sending
    def test_enter_sends_the_words_through_the_notification_exactly_once(self):
        ident = self.mail()
        self.open_reply(ident)
        self.inst.ipc('type', 'Tomorrow works, 12:30?', target='rcheck')
        self.assertEqual(self.inst.ipc('key', 'enter', target='rcheck'), 'ok')
        self.assertTrue(ns.wait_for(lambda: self.replies() or None, 5))
        self.client.pump(0.4)
        self.assertEqual(self.replies(), [('NotificationReplied', ident, 'Tomorrow works, 12:30?')])
        self.assertTrue(ns.wait_for(lambda: not self.reply_state()['shown'], 5), 'the overlay closes')
        # A second Enter (a held key, a double tap) finds no overlay and nothing to send.
        self.inst.ipc('key', 'enter', target='rcheck')
        self.client.pump(0.4)
        self.assertEqual(len(self.replies()), 1)
        state = self.reply_state()
        self.assertEqual((state['drafts'], state['length']), ([], 0), 'the draft is spent')
        # Quickshell closes the notification as it sends; the app then updates its own card (a new notification).
        self.assertEqual(self.client.wait_closed(ident), 2)
        self.assertEqual(self.inst.ipc('reply', ident), 'expired')

    def test_an_empty_field_sends_nothing(self):
        ident = self.mail()
        self.open_reply(ident)
        self.inst.ipc('type', '   ', target='rcheck')
        self.inst.ipc('key', 'enter', target='rcheck')
        self.client.pump(0.5)
        self.assertEqual(self.replies(), [])
        self.assertTrue(self.reply_state()['shown'])

    # ---- Closing and keeping
    def test_esc_closes_on_release_and_the_words_stay_as_a_draft(self):
        ident = self.mail()
        self.open_reply(ident)
        self.inst.ipc('type', 'half a thought', target='rcheck')
        self.assertEqual(self.inst.ipc('press', 'escape', target='rcheck'), 'ok')
        self.client.pump(0.5)
        state = self.reply_state()
        self.assertEqual((state['shown'], state['closing'], state['escapeDown'], state['keyboard']), (True, False, True, True),
                         'a pressed Esc closes nothing, so the key never leaks to a game below')
        self.assertEqual(self.inst.ipc('release', 'escape', target='rcheck'), 'ok')
        self.assertTrue(ns.wait_for(lambda: not self.reply_state()['shown'], 5))
        self.assertEqual(self.reply_state()['drafts'], [str(ident)], 'the words stay in memory')
        self.assertEqual(self.replies(), [], 'closing sends nothing')
        self.assertTrue(self.row(ident)['active'])
        # Reopened, the words are back.
        self.assertEqual(self.inst.ipc('reply', ident), 'ok')
        self.assertTrue(ns.wait_for(lambda: self.reply_state()['shown'] and self.reply_state()['length'] == len('half a thought'), 5),
                        self.reply_state())
        self.assertEqual(self.inst.ipc('field', target='rcheck'), 'half a thought')

    def test_a_card_that_times_out_or_is_dismissed_cannot_take_the_notification_from_an_open_reply(self):
        ident = self.mail()
        self.open_reply(ident)
        self.inst.ipc('type', 'still typing', target='rcheck')
        self.assertEqual(self.inst.ipc('card', ident, 'expire'), 'ok')
        self.client.pump(0.6)
        self.assertEqual(self.client.closed(ident), None, 'the app was not told it expired')
        self.assertEqual(self.inst.status()['alive'], 1)
        self.assertNotIn(ident, self.inst.status()['cards'], 'the card itself left')
        self.assertTrue(self.row(ident)['active'])
        self.assertEqual(self.inst.ipc('dismissAll'), 'ok')
        self.client.pump(0.4)
        self.assertEqual(self.client.closed(ident), None, 'dismissing everything waits too')
        state = self.reply_state()
        self.assertEqual((state['shown'], state['lost'], state['length']), (True, False, len('still typing')))
        # Sending still works: the notification is alive.
        self.inst.ipc('key', 'enter', target='rcheck')
        self.assertTrue(ns.wait_for(lambda: self.replies() or None, 5))
        self.assertEqual(self.replies()[0][1:], (ident, 'still typing'))

    def test_a_held_expiry_happens_once_the_overlay_is_closed_without_a_send(self):
        ident = self.mail()
        self.open_reply(ident)
        self.inst.ipc('card', ident, 'expire')
        self.client.pump(0.3)
        self.assertIsNone(self.client.closed(ident))
        self.close_overlay()
        self.assertEqual(self.client.wait_closed(ident), 1, 'the timeout the card had reached is applied now')
        self.assertFalse(self.row(ident)['active'])

    def test_the_app_withdrawing_the_notification_keeps_the_words_and_says_so(self):
        ident = self.mail()
        self.open_reply(ident)
        self.inst.ipc('type', 'do not lose this', target='rcheck')
        self.client.interface().CloseNotification(ident)
        state = ns.wait_for(lambda: (lambda s: s if s['lost'] else None)(self.reply_state()), 5)
        self.assertTrue(state, self.reply_state())
        self.assertEqual((state['shown'], state['length'], state['error']), (True, len('do not lose this'), True))
        self.assertEqual(self.inst.ipc('field', target='rcheck'), 'do not lose this')
        self.assertEqual(json.loads(self.inst.ipc('view', target='rcheck'))['error'],
                         'This notification is gone, so nothing can be sent. Your words are on the clipboard.')
        # Enter sends nothing: there is no notification to hand them to.
        self.inst.ipc('key', 'enter', target='rcheck')
        self.client.pump(0.5)
        self.assertEqual(self.replies(), [])
        self.assertEqual(self.inst.ipc('field', target='rcheck'), 'do not lose this')

    def test_a_replace_of_the_open_notification_updates_its_lines_and_leaves_the_field_alone(self):
        ident = self.mail(**{'x-goose-lines': self.client.hint_strings('first')})
        self.open_reply(ident)
        self.inst.ipc('type', 'keep me', target='rcheck')
        self.client.notify('Dariana K.', 'b', app='Mailgoose', replaces=ident, timeout=0, actions=['default', 'Open', 'inline-reply', 'Reply'],
                           hints={'desktop-entry': 'mailgoose', 'x-kde-reply-placeholder-text': 'Reply to Dariana K.',
                                  'x-goose-lines': self.client.hint_strings('first', 'second')})
        self.assertTrue(ns.wait_for(lambda: json.loads(self.inst.ipc('view', target='rcheck'))['lines'] == ['first', 'second'], 5))
        self.assertEqual((self.reply_state()['lost'], self.inst.ipc('field', target='rcheck')), (False, 'keep me'))
        self.assertTrue(self.reply_state()['shown'])

    # ---- Modes
    def test_presenting_hides_the_lines_but_not_the_field(self):
        ident = self.mail()
        self.inst.ipc('mode', 'xhr1s-presentation', 'true')
        self.assertEqual(self.inst.ipc('reply', ident), 'ok')
        state = ns.wait_for(lambda: (lambda s: s if s['shown'] and s['field'] else None)(self.reply_state()), 8)
        self.assertTrue(state, self.reply_state())
        self.assertEqual((state['hidden'], state['messages'], state['lines']), (True, False, 1))
        self.inst.ipc('type', 'fine', target='rcheck')
        self.inst.ipc('key', 'enter', target='rcheck')
        self.assertTrue(ns.wait_for(lambda: self.replies() or None, 5))
        self.assertEqual(self.replies()[0][2], 'fine')
        self.inst.ipc('mode', 'xhr1s-presentation', 'false')

    def test_nothing_of_the_words_reaches_the_log(self):
        ident = self.mail('Zebra-7f3c Person', 'Zebra-7f3c body')
        self.open_reply(ident)
        self.inst.ipc('type', 'Zebra-7f3c reply words', target='rcheck')
        self.inst.ipc('key', 'enter', target='rcheck')
        self.assertTrue(ns.wait_for(lambda: self.replies() or None, 5))
        self.assertNotIn('Zebra-7f3c', self.inst.log())
        for path in self.rig.runtime.rglob('*'):
            if path.is_file() and path.stat().st_size < 1 << 20:
                self.assertNotIn(SENTINEL.encode(), path.read_bytes(), str(path))
                self.assertNotIn(b'Zebra-7f3c', path.read_bytes(), str(path))
        for path in self.rig.home.rglob('*'):
            if path.is_file() and path.stat().st_size < 1 << 20:
                self.assertNotIn(b'Zebra-7f3c', path.read_bytes(), str(path))


@NEEDS
class InlineReplyClipboardTest(unittest.TestCase):
    """The words typed into a Reply whose notification went away are put on the clipboard at once (Mailgoose never got
    them, so no draft exists anywhere else). The route is wl-copy with the text on its stdin; the private harness has no
    Wayland compositor, so a stand-in `wl-copy` first on PATH records what it was given (its argv and its stdin up to EOF).
    That proves what goose-notify hands wl-copy and how; it cannot prove that the real wl-copy then owns the selection
    under Hyprland while an exclusive-keyboard layer surface is up (needs a live session)."""

    WORDS = 'Tomorrow at 12:30, the usual place.\nSecond line, with accents: caf\u00e9 \u2014 ok.'

    def start(self, rig, body='cat > "$COPY_OUT"; printf "%s\\n" "$@" > "$COPY_ARGV"', with_copier=True):
        bin_dir = rig.work / 'standin-bin'
        bin_dir.mkdir()
        if with_copier:
            script = bin_dir / 'wl-copy'
            script.write_text('#!/bin/sh\n' + body + '\n')
            script.chmod(0o755)
        # sh, cat and printf come from /usr/bin; the stand-in's folder comes first (no real wl-copy when `with_copier` is off).
        self.out, self.argv = rig.work / 'copy-out', rig.work / 'copy-argv'
        if not with_copier:
            # Only the tools goose-notify's own helpers need, so there is no wl-copy anywhere on PATH.
            for tool in ('sh', 'mkdir', 'chmod', 'mv', 'rm', 'sed', 'grep', 'readlink', 'gdbus', 'cat', 'printf', 'true'):
                (bin_dir / tool).symlink_to(shutil.which(tool))
        path = str(bin_dir) if not with_copier else f'{bin_dir}:/usr/bin:/bin'
        inst = rig.start_notify(PATH=path, COPY_OUT=self.out, COPY_ARGV=self.argv)
        self.assertTrue(inst.ready(), inst.log())
        client = ns.Client(rig.bus)
        ns.wait_for(lambda: client.owner_pid() == inst.pid, 8)
        inst.ipc('hold', 'true')
        return inst, client

    def open_on_mail(self, inst, client):
        ident = client.notify('Dariana K.', 'Lunch?', app='Mailgoose', timeout=0, actions=['default', 'Open', 'inline-reply', 'Reply'],
                              hints={'desktop-entry': 'mailgoose'})
        self.assertTrue(ns.wait_for(lambda: ident in inst.status()['cards'], 5))
        self.assertEqual(inst.ipc('reply', ident), 'ok')
        self.assertTrue(ns.wait_for(lambda: json.loads(inst.ipc('status', target='rcheck'))['field'], 8))
        return ident

    def state(self, inst):
        return json.loads(inst.ipc('status', target='rcheck'))

    def copied(self):
        return self.out.read_text() if self.out.exists() else None

    def test_words_go_to_wl_copy_on_stdin_when_the_notification_is_withdrawn_and_stay_until_the_owner_closes(self):
        with ns.Rig() as rig:
            inst, client = self.start(rig)
            ident = self.open_on_mail(inst, client)
            inst.ipc('type', self.WORDS, target='rcheck')
            self.assertIsNone(self.copied(), 'nothing is copied while the notification is there')
            client.interface().CloseNotification(ident)
            self.assertTrue(ns.wait_for(lambda: self.copied() == self.WORDS, 5), self.copied())
            self.assertTrue(ns.wait_for(lambda: self.state(inst)['copy'] == 'ok', 5), self.state(inst))
            self.assertEqual(self.argv.read_text().split(), ['--type', 'text/plain;charset=utf-8'])
            self.assertNotIn('Tomorrow', self.argv.read_text(), 'the words are never in argv')
            self.assertEqual(json.loads(inst.ipc('view', target='rcheck'))['error'],
                             'This notification is gone, so nothing can be sent. Your words are on the clipboard.')
            self.assertTrue(self.state(inst)['shown'], 'the overlay stays open until the owner closes it')
            # Words typed after it went are copied too, and Esc straight after typing still copies the last of them.
            inst.ipc('type', self.WORDS + ' More.', target='rcheck')
            self.assertTrue(ns.wait_for(lambda: self.copied() == self.WORDS + ' More.', 5), self.copied())
            inst.ipc('type', self.WORDS + ' More. Last words.', target='rcheck')
            inst.ipc('press', 'escape', target='rcheck')
            inst.ipc('release', 'escape', target='rcheck')
            self.assertTrue(ns.wait_for(lambda: not self.state(inst)['shown'], 5))
            self.assertTrue(ns.wait_for(lambda: self.copied() == self.WORDS + ' More. Last words.', 5), self.copied())
            # Not the words, nowhere: no log line, no file under the runtime folder or the home (the stand-in's own
            # output sits outside both, standing for the clipboard).
            log = inst.log()
            self.assertNotIn('Tomorrow', log)
            self.assertNotIn('Last words', log)
            for folder in (rig.runtime, rig.home):
                for path in folder.rglob('*'):
                    if path.is_file() and path.stat().st_size < 1 << 20:
                        self.assertNotIn(b'Tomorrow', path.read_bytes(), str(path))
            self.assertEqual(bad_lines(log), [])

    def test_an_empty_field_copies_nothing_and_the_message_does_not_promise_words(self):
        with ns.Rig() as rig:
            inst, client = self.start(rig)
            ident = self.open_on_mail(inst, client)
            client.interface().CloseNotification(ident)
            self.assertTrue(ns.wait_for(lambda: self.state(inst)['lost'], 5))
            client.pump(0.6)
            self.assertIsNone(self.copied())
            self.assertEqual(json.loads(inst.ipc('view', target='rcheck'))['error'], 'This notification is gone, so nothing can be sent.')

    def test_a_wl_copy_that_fails_falls_back_to_the_qt_clipboard_and_never_says_it_copied_when_it_did_not(self):
        with ns.Rig() as rig:
            inst, client = self.start(rig, body='cat > /dev/null; exit 1')
            ident = self.open_on_mail(inst, client)
            inst.ipc('type', self.WORDS, target='rcheck')
            client.interface().CloseNotification(ident)
            state = ns.wait_for(lambda: (lambda s: s if s['copy'] in ('ok', 'failed') else None)(self.state(inst)), 5)
            self.assertTrue(state, self.state(inst))
            error = json.loads(inst.ipc('view', target='rcheck'))['error']
            if state['copy'] == 'ok':
                self.assertEqual(inst.ipc('clipboard', target='rcheck'), self.WORDS, 'the fallback really holds the words')
                self.assertTrue(error.endswith('Your words are on the clipboard.'), error)
            else:
                self.assertTrue(error.endswith('Copy your words before you close this.'), error)
            self.assertTrue(self.state(inst)['shown'])

    def test_no_wl_copy_at_all_is_the_same_fallback_not_a_hang(self):
        with ns.Rig() as rig:
            inst, client = self.start(rig, with_copier=False)
            ident = self.open_on_mail(inst, client)
            inst.ipc('type', self.WORDS, target='rcheck')
            client.interface().CloseNotification(ident)
            state = ns.wait_for(lambda: (lambda s: s if s['copy'] in ('ok', 'failed') else None)(self.state(inst)), 5)
            self.assertTrue(state, self.state(inst))
            if state['copy'] == 'ok':
                self.assertEqual(inst.ipc('clipboard', target='rcheck'), self.WORDS)
            self.assertTrue(self.state(inst)['shown'])


@NEEDS
class InlineReplyAndGaggleTest(unittest.TestCase):
    """Gaggle's Reply and Super+. behave as before with the new overlay beside them: Gaggle's card opens quick reply (never
    the other overlay), an app's Reply opens the other one, and the two never hold the keyboard together."""

    def setUp(self):
        sys.path.insert(0, str(ROOT / 'tests'))
        import quick_reply_harness as qh
        self.qh = qh
        self.fake_module = qh.load_fake()

    def test_each_reply_opens_its_own_overlay_and_the_shortcut_stays_gaggles(self):
        with ns.Rig() as rig:
            folder = rig.work / 'gaggle'
            folder.mkdir()
            fake = self.fake_module.FakeGaggle(folder)
            fake.start()
            try:
                inst = rig.start_notify(quick_reply='real', GOOSE_GAGGLE_API_FILE=str(fake.api_file))
                self.assertTrue(inst.ready(), inst.log())
                client = ns.Client(rig.bus)
                ns.wait_for(lambda: client.owner_pid() == inst.pid, 8)
                inst.ipc('hold', 'true')
                gaggle = client.notify('Climbing crew', 'z', app='Gaggle', timeout=0, actions=['default', 'Open', 'read', 'Mark read'],
                                       hints=gaggle_hints(client, conversation='gaggle:chat:5'))
                mail = client.notify('Dariana K.', 'Lunch?', app='Mailgoose', timeout=0,
                                     actions=['default', 'Open', 'inline-reply', 'Reply'], hints={'desktop-entry': 'mailgoose'})
                self.assertTrue(ns.wait_for(lambda: {gaggle, mail} <= set(inst.status()['cards']), 5))
                rows = {row['id']: row for row in inst.json('snapshot')}
                self.assertNotIn('inlineReply', rows[gaggle], 'Gaggle\'s Reply is its own (the quick reply key), not an inline one')
                self.assertTrue(rows[mail]['inlineReply'])
                # Messenger's card: quick reply on its key, the app's overlay stays shut.
                self.assertEqual(inst.ipc('card', gaggle, 'reply:chat:5'), 'ok')
                state = ns.wait_for(lambda: (lambda s: s if s['phase'] == 'ready' and s['key'] == 'chat:5' else None)(
                    json.loads(inst.ipc('status', target='qrcheck'))), 8)
                self.assertTrue(state)
                self.assertFalse(json.loads(inst.ipc('status', target='rcheck'))['shown'])
                self.assertEqual(client.invoked(gaggle), [], 'no action on Gaggle')
                # An app's Reply opens its own overlay and takes the keyboard from Messenger's.
                self.assertEqual(inst.ipc('card', mail, f'reply:n:{mail}'), 'ok')
                self.assertTrue(ns.wait_for(lambda: json.loads(inst.ipc('status', target='rcheck'))['id'] == mail, 5))
                self.assertTrue(ns.wait_for(lambda: not json.loads(inst.ipc('status', target='qrcheck'))['shown'], 5),
                                'two overlays never hold the keyboard together')
                inst.ipc('type', 'half typed', target='rcheck')
                # Super+. (quick reply's own open) is Messenger's again: it takes over, and the words stay as a draft.
                self.assertEqual(inst.ipc('quickReply', ''), 'ok')
                self.assertTrue(ns.wait_for(lambda: not json.loads(inst.ipc('status', target='rcheck'))['shown'], 5))
                self.assertTrue(ns.wait_for(lambda: json.loads(inst.ipc('status', target='qrcheck'))['shown'], 5))
                self.assertEqual(json.loads(inst.ipc('status', target='rcheck'))['drafts'], [str(mail)])
                self.assertEqual(inst.ipc('reply', mail), 'ok')
                self.assertTrue(ns.wait_for(lambda: json.loads(inst.ipc('status', target='rcheck'))['length'] == len('half typed'), 5))
                self.assertEqual(self.qh.unexpected(inst.log()), [])
            finally:
                fake.stop()


@NEEDS
class BridgeTest(unittest.TestCase):
    """desktop-notifications, the real script, against a real private goose-notify (the bridge finds it by HOME and
    the runtime folder, as live)."""

    def run_bridge(self, rig, *args):
        env = {'PATH': '/usr/bin:/bin', 'HOME': str(rig.home), 'XDG_RUNTIME_DIR': str(rig.runtime), 'LANG': 'C.UTF-8',
               'DBUS_SESSION_BUS_ADDRESS': 'unix:path=%s/no-bus' % rig.runtime}
        result = subprocess.run([sys.executable, '-I', str(BRIDGE), *args], env=env, capture_output=True, text=True, timeout=20,
                                stdin=subprocess.DEVNULL)
        return result.returncode, result.stdout, result.stderr

    def test_every_command_against_a_real_instance(self):
        with ns.Rig() as rig:
            inst = rig.start_notify()
            self.assertTrue(inst.ready(), inst.log())
            client = ns.Client(rig.bus)
            ns.wait_for(lambda: client.owner_pid() == inst.pid, 8)
            ident = client.notify('Mail', 'body', app='Mail', actions=['default', 'Open', 'reply', 'Reply'], timeout=0)
            self.assertTrue(ns.wait_for(lambda: ident in inst.status()['cards'], 5))
            code, out, err = self.run_bridge(rig, 'snapshot')
            self.assertEqual(code, 0, err)
            rows = json.loads(out)
            self.assertEqual((rows[0]['id'], rows[0]['active'], rows[0]['actions'][1]), (ident, True, {'id': 'reply', 'label': 'Reply'}))
            self.assertEqual(self.run_bridge(rig, 'modes')[:2], (0, '[]\n'))
            self.assertEqual(self.run_bridge(rig, 'mode', 'add', 'goose-game')[0], 0)
            self.assertEqual(self.run_bridge(rig, 'toggle')[0], 0)
            self.assertEqual(json.loads(self.run_bridge(rig, 'modes')[1]), ['goose-game', 'goose-dnd'])
            self.assertEqual(self.run_bridge(rig, 'toggle')[0], 0)
            self.assertEqual(self.run_bridge(rig, 'mode', 'remove', 'goose-game')[0], 0)
            self.assertEqual(json.loads(self.run_bridge(rig, 'modes')[1]), [])
            self.assertEqual(self.run_bridge(rig, 'invoke', str(ident), 'reply')[0], 0)
            client.pump(0.5)
            self.assertEqual(client.invoked(ident), ['reply'])
            code, out, err = self.run_bridge(rig, 'invoke', str(ident), 'reply')
            self.assertEqual(code, 2, 'exit 2: it can no longer act')
            self.assertEqual(self.run_bridge(rig, 'invoke', '7777', 'default')[0], 2)
            other = client.notify('Other', timeout=0)
            self.assertEqual(self.run_bridge(rig, 'dismiss', str(other))[0], 0)
            self.assertEqual(client.wait_closed(other), 2)
            self.assertEqual(self.run_bridge(rig, 'restore')[0], 0)
            third = client.notify('Third', timeout=0)
            self.assertEqual(self.run_bridge(rig, 'dismiss', '--all')[0], 0)
            self.assertEqual(client.wait_closed(third), 2)
            self.assertEqual(self.run_bridge(rig, 'seen')[0], 0)
            self.assertEqual(self.run_bridge(rig, 'game-banners')[:2], (0, 'off\n'))
            self.assertEqual(self.run_bridge(rig, 'game-banners', 'on')[:2], (0, ''))
            self.assertEqual(self.run_bridge(rig, 'game-banners')[:2], (0, 'on\n'))
            self.assertEqual(inst.ipc('gameBanners'), 'true')
            self.assertEqual(self.run_bridge(rig, 'game-banners', 'toggle')[:2], (0, ''))
            self.assertEqual(self.run_bridge(rig, 'game-banners')[:2], (0, 'off\n'))
            self.assertEqual(self.run_bridge(rig, 'game-banners', 'toggle')[0], 0)
            self.assertEqual(self.run_bridge(rig, 'game-banners')[1], 'on\n')
            self.assertEqual(self.run_bridge(rig, 'game-banners', 'off')[0], 0)
            self.assertEqual(self.run_bridge(rig, 'game-banners')[1], 'off\n')
            self.assertNotEqual(self.run_bridge(rig, 'game-banners', 'maybe')[0], 0)
            self.assertEqual(json.loads(self.run_bridge(rig, 'modes')[1]), [], 'the setting is no mode')
            self.assertEqual(self.run_bridge(rig, 'arrived', '5')[0], 0)
            self.assertEqual(bad_lines(inst.log()), [])
            inst.stop()
            code, out, err = self.run_bridge(rig, 'snapshot')
            self.assertEqual((code, out), (1, ''), 'a dead instance: exit 1')
            self.assertIn('desktop-notifications:', err)
            self.assertNotIn('Traceback', err)
            self.assertEqual(self.run_bridge(rig, 'invoke', '1', 'default')[0], 1)
            code, out, err = self.run_bridge(rig, 'game-banners')
            self.assertEqual((code, out), (1, ''))
            self.assertEqual(self.run_bridge(rig, 'game-banners', 'on')[0], 1)


@NEEDS
class ModelTest(unittest.TestCase):
    """The dock's NotificationModel in a private Quickshell of its own, against a private goose-notify through the
    repo's bridge (GOOSE_NOTIFICATIONS_BRIDGE): modes and the bell's dot from the change file, the snapshot while viewing,
    invoke's results, and the game mode sent again when goose-notify restarts."""

    def start_model(self, rig):
        surface = rig.work / 'model'
        surface.mkdir()
        shutil.copy(ROOT / 'home/.config/quickshell/NotificationModel.qml', surface / 'NotificationModel.qml')
        shutil.copy(FIXTURES / 'notify_model.qml', surface / 'shell.qml')
        log = rig.open_log('model.log')
        env = rig.env(GOOSE_NOTIFICATIONS_BRIDGE=str(BRIDGE))
        env['PATH'] = '/usr/bin:/bin'
        child = rig.spawn([ns.QUICKSHELL, '--no-color', '-p', str(surface / 'shell.qml')], env=env, stdout=log,
                          stderr=subprocess.STDOUT)
        model = ns.Instance(rig, child, surface, log.name)

        def answered():
            try:
                model.json('state', target='model')
                return True
            except (ValueError, subprocess.SubprocessError):
                return False
        self.assertTrue(ns.wait_for(answered, 15, 0.2), 'the model shell did not start:\n' + model.log())
        return model

    def state(self, model):
        return model.json('state', target='model')

    def test_a_row_click_goes_through_the_bridge_to_open(self):
        with ns.Rig() as rig:
            inst = rig.start_notify(GOOSE_NOTIFY_FOCUS_WATCH_MS='1500')
            self.assertTrue(inst.ready(), inst.log())
            client = ns.Client(rig.bus)
            ns.wait_for(lambda: client.owner_pid() == inst.pid, 8)
            inst.ipc('mode', 'goose-dnd', 'true')            # no cards: the rows are what is under test
            model = self.start_model(rig)
            self.assertTrue(ns.wait_for(lambda: self.state(model)['pid'] == inst.pid, 8))
            inst.ipc('launchables', json.dumps({'list': ['mail']}))
            # (a stand-in window list: offscreen there is no Hyprland to ask)
            inst.ipc('windows', json.dumps({'list': []}))
            nameless = client.notify('Anonymous', app='', timeout=0)
            mail = client.notify('Mail', 'x', app='Mail', hints={'desktop-entry': 'mail'}, timeout=0)
            self.assertTrue(ns.wait_for(lambda: inst.status()['alive'] == 2, 8))
            self.assertEqual(model.ipc('open', mail, target='model'), 'queued')
            self.assertTrue(ns.wait_for(lambda: f'{mail} default ok' in self.state(model)['results'], 8))
            self.assertEqual(json.loads(inst.ipc('launchLog')), ['mail'])
            self.assertEqual(model.ipc('open', nameless, target='model'), 'queued')
            self.assertTrue(ns.wait_for(lambda: f'{nameless} default unresolved' in self.state(model)['results'], 8))
            self.assertEqual(model.ipc('open', 999999, target='model'), 'queued')
            self.assertTrue(ns.wait_for(lambda: '999999 default expired' in self.state(model)['results'], 8))
            self.assertEqual(bad_lines(model.log()), [])

    def test_modes_the_dot_the_snapshot_and_invoke(self):
        with ns.Rig() as rig:
            inst = rig.start_notify()
            self.assertTrue(inst.ready(), inst.log())
            client = ns.Client(rig.bus)
            ns.wait_for(lambda: client.owner_pid() == inst.pid, 8)
            model = self.start_model(rig)
            self.assertTrue(ns.wait_for(lambda: self.state(model)['pid'] == inst.pid, 8), 'the pid comes from the change file')
            # The game mode follows the fullscreen game, through the bridge.
            model.ipc('gaming', 'true', target='model')
            self.assertTrue(ns.wait_for(lambda: 'goose-game' in self.state(model)['modes'], 8))
            self.assertTrue(self.state(model)['quiet'])
            self.assertEqual(inst.json('modes'), ['goose-game'])
            model.ipc('gaming', 'false', target='model')
            self.assertTrue(ns.wait_for(lambda: self.state(model)['modes'] == [], 8))
            # Do not disturb: toggle, then a hidden arrival puts the dot up.
            model.ipc('toggle', target='model')
            self.assertTrue(ns.wait_for(lambda: self.state(model)['manual'], 8))
            hidden = client.notify('Hidden', 'x', app='Mail', actions=['default', 'Open'], timeout=0)
            self.assertTrue(ns.wait_for(lambda: self.state(model)['unseen'] == 1, 8), 'arrived hidden: the dot')
            # Opening the center reads the snapshot and clears the dot.
            model.ipc('view', 'true', target='model')
            self.assertTrue(ns.wait_for(lambda: [e['id'] for e in self.state(model)['entries']] == [hidden], 8))
            self.assertTrue(ns.wait_for(lambda: self.state(model)['unseen'] == 0, 8))
            self.assertTrue(self.state(model)['entries'][0]['suppressed'])
            # A new arrival while viewing shows up by itself (the change file moved).
            visible = client.notify('Urgent', 'x', app='Mail', timeout=0, hints={'urgency': client.dbus.Byte(2)})
            self.assertTrue(ns.wait_for(lambda: [e['id'] for e in self.state(model)['entries']] == [visible, hidden], 8))
            self.assertEqual(self.state(model)['unseen'], 0, 'the center is open: nothing arrives unseen')
            # invoke: ok, then expired.
            self.assertEqual(model.ipc('invoke', hidden, 'default', target='model'), 'queued')
            self.assertTrue(ns.wait_for(lambda: f'{hidden} default ok' in self.state(model)['results'], 8))
            self.assertEqual(model.ipc('invoke', hidden, 'default', target='model'), 'queued')
            self.assertTrue(ns.wait_for(lambda: f'{hidden} default expired' in self.state(model)['results'], 8))
            self.assertEqual(model.ipc('invoke', 5, 'bad action', target='model'), 'refused')
            client.pump(0.3)
            self.assertEqual(client.invoked(hidden), ['default'])
            model.ipc('view', 'false', target='model')
            self.assertEqual(bad_lines(model.log()), [])
            self.assertEqual(bad_lines(inst.log()), [])

    def test_show_banners_while_gaming_follows_the_setting_through_the_bridge(self):
        with ns.Rig() as rig:
            inst = rig.start_notify()
            self.assertTrue(inst.ready(), inst.log())
            model = self.start_model(rig)
            self.assertTrue(ns.wait_for(lambda: self.state(model)['pid'] == inst.pid, 8))
            self.assertEqual((self.state(model)['gameBanners'], self.state(model)['reason']), (False, 'Banners on'))
            model.ipc('gaming', 'true', target='model')
            self.assertTrue(ns.wait_for(lambda: 'goose-game' in self.state(model)['modes'], 8), 'goose-game is still sent as before')
            state = self.state(model)
            self.assertEqual((state['quiet'], state['reason']), (True, 'Gaming · routine banners are quiet'))
            # The switch asks the bridge; the setting lives in goose-notify and comes back through the change file.
            model.ipc('toggleGameBanners', target='model')
            self.assertTrue(ns.wait_for(lambda: self.state(model)['gameBanners'], 8))
            self.assertEqual(inst.ipc('gameBanners'), 'true')
            state = self.state(model)
            self.assertEqual((state['quiet'], state['reason'], state['modes']), (False, 'Gaming · banners still show', ['goose-game']))
            # Do not disturb still silences them, and says so.
            inst.ipc('mode', 'goose-dnd', 'true')
            self.assertTrue(ns.wait_for(lambda: self.state(model)['manual'], 8))
            state = self.state(model)
            self.assertEqual((state['quiet'], state['reason']), (True, 'Gaming · routine banners are quiet'))
            inst.ipc('mode', 'goose-dnd', 'false')
            self.assertTrue(ns.wait_for(lambda: not self.state(model)['manual'], 8))
            self.assertFalse(self.state(model)['quiet'])
            # Not gaming: the setting alone makes nothing quiet or loud.
            model.ipc('gaming', 'false', target='model')
            self.assertTrue(ns.wait_for(lambda: self.state(model)['modes'] == [], 8))
            state = self.state(model)
            self.assertEqual((state['quiet'], state['reason'], state['gameBanners']), (False, 'Banners on', True))
            model.ipc('toggleGameBanners', target='model')
            self.assertTrue(ns.wait_for(lambda: not self.state(model)['gameBanners'], 8))
            self.assertEqual(inst.ipc('gameBanners'), 'false')
            self.assertEqual(bad_lines(model.log()), [])
            self.assertEqual(bad_lines(inst.log()), [])

    def test_a_dock_that_starts_before_goose_notify_still_watches_it(self):
        """The first deploy restarts the dock before it starts goose-notify, and at every login both start together:
        the folder goose-notify makes does not exist when the dock starts. A watched file in a folder that is not
        there yet is never seen (Quickshell 0.3.2), so the dock makes the folder itself."""
        with ns.Rig() as rig:
            folder = rig.runtime / 'goose-notify'
            self.assertFalse(folder.exists())
            model = self.start_model(rig)
            self.assertTrue(ns.wait_for(folder.is_dir, 8), 'the dock makes the folder it will watch')
            self.assertEqual(folder.stat().st_mode & 0o777, 0o700)
            self.assertEqual(self.state(model)['pid'], 0, 'nothing runs yet')
            inst = rig.start_notify()
            self.assertTrue(inst.ready(), inst.log())
            self.assertTrue(ns.wait_for(lambda: self.state(model)['pid'] == inst.pid, 10),
                            'the pid arrives although the dock started first')
            # Modes arrive too, and the dot: Do not disturb from the dock itself, then a hidden arrival.
            client = ns.Client(rig.bus)
            ns.wait_for(lambda: client.owner_pid() == inst.pid, 8)
            inst.ipc('mode', 'goose-dnd', 'true')
            self.assertTrue(ns.wait_for(lambda: self.state(model)['modes'] == ['goose-dnd'], 8), 'modes arrive')
            self.assertTrue(self.state(model)['manual'])
            client.notify('Hidden', 'x', app='Mail', timeout=0)
            self.assertTrue(ns.wait_for(lambda: self.state(model)['unseen'] == 1, 8), 'the arrived-hidden dot arrives')
            # An open center follows new arrivals, and the game mode is sent when the instance changes.
            model.ipc('view', 'true', target='model')
            client.notify('Another', 'y', app='Mail', timeout=0, hints={'urgency': client.dbus.Byte(2)})
            self.assertTrue(ns.wait_for(lambda: len(self.state(model)['entries']) == 2, 8))
            model.ipc('gaming', 'true', target='model')
            self.assertTrue(ns.wait_for(lambda: 'goose-game' in inst.json('modes'), 8))
            self.assertEqual(bad_lines(model.log()), [])

    def test_goose_notify_restarting_gets_the_game_mode_again(self):
        with ns.Rig() as rig:
            first = rig.start_notify()
            self.assertTrue(first.ready(), first.log())
            model = self.start_model(rig)
            self.assertTrue(ns.wait_for(lambda: self.state(model)['pid'] == first.pid, 8))
            model.ipc('gaming', 'true', target='model')
            self.assertTrue(ns.wait_for(lambda: 'goose-game' in self.state(model)['modes'], 8))
            first.stop()
            # A restart that lost the saved modes (a wiped runtime folder, say): the dock sends the game mode again.
            (rig.runtime / 'goose-notify' / 'modes.json').write_text('[]')
            second = rig.start_notify()
            self.assertTrue(second.ready(), second.log())
            self.assertTrue(ns.wait_for(lambda: self.state(model)['pid'] == second.pid, 8))
            self.assertTrue(ns.wait_for(lambda: second.json('modes') == ['goose-game'], 10), 'game mode sent again')
            self.assertTrue(ns.wait_for(lambda: self.state(model)['modes'] == ['goose-game'], 8))


@NEEDS
class LayerShellTest(unittest.TestCase):
    """The real, unpatched NotificationCards.qml (a PanelWindow on a layer-shell surface) against a fake compositor that
    only logs layer-shell requests (tests/fake_layer_shell.py). Offscreen Quickshell has no layer shell, and the live
    Hyprland is not for tests, so this is what shows that Quickshell 0.3.2 sends a change of WlrLayershell.layer at run
    time to the compositor (zwlr_layer_surface_v1.set_layer), which is how a card that shows over a fullscreen game gets
    above it: Hyprland draws the Top layer under a fullscreen window and the Overlay layer over it."""

    def requests(self, log):
        return [line for line in log.read_text().splitlines() if line.startswith(('get_layer_surface', 'set_layer'))]

    def test_the_stack_moves_to_the_overlay_layer_while_a_game_is_fullscreen_and_back(self):
        with ns.Rig() as rig:
            log, wayland = rig.start_layer_shell()
            inst = rig.start_notify(quick_reply=False, layer_shell=True, **wayland)
            self.assertTrue(inst.ready(), inst.log())
            client = ns.Client(rig.bus)
            ns.wait_for(lambda: client.owner_pid() == inst.pid, 8)
            self.assertEqual(inst.status()['layer'], 'top')
            # An ordinary card: the window comes up on the Top layer.
            client.notify('One', timeout=0)
            self.assertTrue(ns.wait_for(lambda: self.requests(log) == ['get_layer_surface ns=goose-notifications layer=top'], 8),
                            self.requests(log))
            # A game goes fullscreen while that card is up: the same surface is moved, with set_layer.
            inst.ipc('mode', 'goose-game', 'true')
            self.assertTrue(ns.wait_for(lambda: self.requests(log)[-1:] == ['set_layer overlay'], 8), self.requests(log))
            self.assertEqual(inst.status()['layer'], 'overlay')
            # The game ends: back to Top.
            inst.ipc('mode', 'goose-game', 'false')
            self.assertTrue(ns.wait_for(lambda: self.requests(log)[-1:] == ['set_layer top'], 8), self.requests(log))
            self.assertEqual(inst.status()['layer'], 'top')
            self.assertEqual(len([r for r in self.requests(log) if r.startswith('get_layer_surface')]), 1, 'one window throughout')
            # Gaming with the setting on and nothing on screen: the next card's window comes up on Overlay at once.
            inst.ipc('dismissAll')
            self.assertTrue(ns.wait_for(lambda: inst.status()['cards'] == [], 8))
            inst.ipc('setGameBanners', 'true')
            inst.ipc('mode', 'goose-game', 'true')
            routine = client.notify('Routine', timeout=0)
            self.assertTrue(ns.wait_for(lambda: inst.status()['cards'] == [routine], 8), inst.status())
            self.assertTrue(ns.wait_for(lambda: self.requests(log)[-1].endswith('overlay'), 8), self.requests(log))
            self.assertEqual(bad_lines(inst.log(), allowed=('QuickReply.qml', 'NotificationReply.qml')), [])


@NEEDS
class CardTest(unittest.TestCase):
    def test_a_card_has_its_buttons_its_x_and_its_countdown(self):
        with ns.Rig() as rig:
            config = ns.scratch_copy(rig.home / '.local/lib/goose-notify')
            (config.parent / 'main.qml').write_text((FIXTURES / 'notify_card.qml').read_text())
            env = rig.env()
            env['DBUS_SESSION_BUS_ADDRESS'] = 'unix:path=%s/no-session-bus' % rig.runtime
            result = subprocess.run([ns.QUICKSHELL, '-p', str(config.parent / 'main.qml'), '--no-color'], env=env,
                                    capture_output=True, text=True, timeout=60, stdin=subprocess.DEVNULL)
            logs = result.stdout + result.stderr
            failed = [line for line in logs.splitlines() if 'FAIL' in line]
            self.assertEqual((result.returncode, failed, bad_lines(logs)), (0, [], []), logs[-3000:])
            self.assertIn('ALL PASSED', logs)


    def test_the_first_card_after_a_quiet_stretch_gets_a_fresh_clock(self):
        with ns.Rig() as rig:
            config = ns.scratch_copy(rig.home / '.local/lib/goose-notify')
            (config.parent / 'main.qml').write_text((FIXTURES / 'notify_cards.qml').read_text())
            env = rig.env()
            env['DBUS_SESSION_BUS_ADDRESS'] = 'unix:path=%s/no-session-bus' % rig.runtime
            result = subprocess.run([ns.QUICKSHELL, '-p', str(config.parent / 'main.qml'), '--no-color'], env=env,
                                    capture_output=True, text=True, timeout=60, stdin=subprocess.DEVNULL)
            logs = result.stdout + result.stderr
            failed = [line for line in logs.splitlines() if 'FAIL' in line]
            self.assertEqual((result.returncode, failed, bad_lines(logs)), (0, [], []), logs[-3000:])
            self.assertIn('ALL PASSED', logs)


@NEEDS
class DockBellTest(unittest.TestCase):
    def test_the_bell_has_a_dot_while_notifications_arrived_hidden(self):
        with ns.Rig() as rig:
            dock_surface(rig.work / 'surface')
            (rig.work / 'surface/main.qml').write_text((FIXTURES / 'notify_dock_dot.qml').read_text())
            env = rig.env()
            env['DBUS_SESSION_BUS_ADDRESS'] = 'unix:path=%s/no-session-bus' % rig.runtime
            result = subprocess.run([ns.QUICKSHELL, '-p', str(rig.work / 'surface/main.qml'), '--no-color'], env=env,
                                    capture_output=True, text=True, timeout=60, stdin=subprocess.DEVNULL)
            logs = result.stdout + result.stderr
            failed = [line for line in logs.splitlines() if 'FAIL' in line]
            self.assertEqual((result.returncode, failed, bad_lines(logs)), (0, [], []), logs[-3000:])
            self.assertIn('ALL PASSED', logs)


@NEEDS
class ActivationTest(unittest.TestCase):
    """A notification sent while nothing owns the name starts goose-notify: a private dbus-daemon with an activation file
    of the test's own (the real one routes to goose-notify.service through dbus-broker; this proves the program behind
    it takes the name and gets the message the bus held back)."""

    def test_a_notification_sent_while_it_is_down_starts_goose_notify_and_arrives(self):
        with ns.Rig(services=True) as rig:
            config = ns.scratch_copy(rig.home / '.local/lib/goose-notify')
            env = ' '.join(f'{k}={v}' for k, v in rig.env().items())
            wrapper = rig.work / 'activate.sh'
            wrapper.write_text(f'#!/bin/sh\nexec /usr/bin/env -i {env} {ns.QUICKSHELL} --no-color --no-duplicate --path {config} '
                               f'> {rig.work}/activated.log 2>&1\n')
            wrapper.chmod(0o755)
            (rig.services / 'goose-notify-test.service').write_text(
                f'[D-BUS Service]\nName=org.freedesktop.Notifications\nExec={wrapper}\n')
            pid_file = rig.runtime / 'goose-notify/notify.pid'
            instance = None
            try:
                self.assertFalse(pid_file.exists(), 'nothing runs yet')
                result = subprocess.run(
                    ['/usr/bin/gdbus', 'call', '--address', rig.bus, '--dest', 'org.freedesktop.Notifications',
                     '--object-path', '/org/freedesktop/Notifications', '--method', 'org.freedesktop.Notifications.Notify',
                     'Mail', '0', '', 'Woken up', 'body', "['default','Open']", '{}', '0', '--timeout', '40'],
                    env={'PATH': '/usr/bin:/bin'}, capture_output=True, text=True, timeout=60, stdin=subprocess.DEVNULL)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.strip(), '(uint32 1,)')
                instance = ns.Instance.attach(rig, int(pid_file.read_text().split()[0]), config.parent, str(rig.work / 'activated.log'))
                status = instance.status()
                self.assertEqual(status['cards'], [1], 'the notification that woke it is on screen')
                self.assertEqual(instance.json('snapshot')[0]['summary'], 'Woken up')
                self.assertEqual(ns.Client(rig.bus).owner_pid(), instance.pid)
            finally:
                if instance:
                    instance.stop()


class ServiceFilesTest(unittest.TestCase):
    """The files that retire mako agree with each other and with the command hyprland.start uses."""

    def parse(self, path, **kw):
        parser = configparser.ConfigParser(interpolation=None, strict=False, delimiters=('=',), **kw)
        parser.optionxform = str
        parser.read(path)
        return parser

    def test_the_activation_file_routes_the_name_to_the_unit(self):
        path = ROOT / 'home/.local/share/dbus-1/services/fr.emersion.mako.service'
        service = self.parse(path)['D-BUS Service']
        self.assertEqual(service['Name'], 'org.freedesktop.Notifications')
        self.assertEqual(service['SystemdService'], 'goose-notify.service')
        self.assertEqual(service['Exec'], '/bin/false', 'never run: dbus-broker activates the unit')
        self.assertNotIn('mako', service['Exec'])
        # The same file name as the system's, so the user's directory shadows it (as org.freedesktop.secrets here).
        self.assertEqual(path.name, 'fr.emersion.mako.service')

    def test_the_unit_runs_goose_notify_the_way_hyprland_start_does(self):
        unit = self.parse(ROOT / 'home/.config/systemd/user/goose-notify.service')
        service = unit['Service']
        self.assertEqual((service['Type'], service['BusName']), ('dbus', 'org.freedesktop.Notifications'))
        self.assertEqual(service['ExecStart'], '/usr/bin/quickshell --no-duplicate --path /home/xhr1s/.local/lib/goose-notify/notify.qml')
        self.assertEqual(service['Restart'], 'no', 'a deploy kills the instance on purpose and Hyprland starts the next')
        self.assertEqual(service['Slice'], 'app.slice')
        self.assertIn('WAYLAND_DISPLAY', service['ExecCondition'])
        self.assertNotIn('Install', unit, 'not enabled: only D-Bus activation starts it')
        for key in ('After', 'PartOf'):
            self.assertEqual(unit['Unit'][key], 'graphical-session.target')
        lua = (ROOT / 'home/.config/hypr/hyprland.lua').read_text()
        self.assertIn(f'hl.exec_cmd("uwsm app -- {service["ExecStart"]}")', lua)

    @unittest.skipUnless(shutil.which('systemd-analyze'), 'needs systemd-analyze')
    def test_systemd_accepts_the_unit(self):
        result = subprocess.run(['systemd-analyze', 'verify', '--user', str(ROOT / 'home/.config/systemd/user/goose-notify.service')],
                                capture_output=True, text=True, timeout=30, stdin=subprocess.DEVNULL)
        self.assertEqual((result.returncode, result.stderr.strip()), (0, ''))

    def test_nothing_in_the_tree_still_starts_or_configures_mako(self):
        offenders = []
        for path in (ROOT / 'home').rglob('*'):
            if path.is_file() and not path.is_symlink() and '__pycache__' not in path.parts and path.suffix not in ('.png', '.svg', '.json', '.qsb'):
                try:
                    text = path.read_text()
                except (UnicodeDecodeError, OSError):
                    continue
                if 'makoctl' in text or 'uwsm app -- mako' in text or '/usr/bin/mako' in text.replace('GOOSE_NOTIFY_TAKEOVER_EXE', ''):
                    offenders.append(str(path.relative_to(ROOT)))
        # (goose-notify itself names mako's exe: it stops a D-Bus-activated mako, and only that. Its README
        # documents that rule; docs start nothing.)
        self.assertEqual(sorted(offenders), ['home/.local/lib/goose-notify/README.md', 'home/.local/lib/goose-notify/notify.qml'])


if __name__ == '__main__':
    unittest.main()
