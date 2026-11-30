"""Contacts' Message button (phase 11), in a real Contacts under quickshell: private, offscreen, stripped environment.

A scratch copy of the repo's goose-contacts (kit and goose-notify's Focus.js linked from the repo), a fixture backend on
temp XDG folders with made-up contacts, GOOSE_CONTACTS_NO_OPEN=1 (links are recorded, never opened), no Hyprland, no display, no
session bus of the user's. The focuser is given stand-in windows over IPC, as goose-notify's checks do; nothing can focus a real window.
"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import notify_support as ns

ROOT = ns.ROOT
CONTACTS = ROOT / 'home/.local/lib/goose-contacts'
KIT = ROOT / 'home/.local/lib/goose-style'
try:
    import vobject  # noqa: F401  (the backend's own dependencies)
    import phonenumbers  # noqa: F401
    BACKEND = True
except ImportError:
    BACKEND = False
NEEDS = unittest.skipUnless(ns.QUICKSHELL and ns.DBUS_DAEMON and BACKEND,
                            'needs quickshell, dbus-daemon and the contacts backend dependencies (vobject, phonenumbers)')
# Warnings that come with running Contacts' window offscreen, not with a fault.
HARMLESS = ('HYPRLAND_INSTANCE_SIGNATURE', 'This plugin does not support', 'Setting `width` is deprecated', 'Setting `height` is deprecated')
FORBIDDEN = ('HYPRLAND_INSTANCE_SIGNATURE', 'WAYLAND_DISPLAY', 'DISPLAY')


def bad_lines(log):
    return [line.strip() for line in log.splitlines()
            if any(word in line for word in ns.BAD_OUTPUT) and not any(text in line for text in HARMLESS)]


def card(uid, fn, *lines):
    given, _, family = fn.partition(' ')
    return '\r\n'.join(['BEGIN:VCARD', 'VERSION:3.0', f'UID:{uid}', f'FN:{fn}', f'N:{family};{given};;;', *lines, 'END:VCARD']) + '\r\n'


def scratch_contacts(dest: Path, fixture=None) -> Path:
    """goose-contacts in `dest/goose-contacts` (files copied, the kit symlinks pointed at this repo's kit) and the one file of
    goose-notify the focuser imports (NotifyFocus.js, a symlink in the repo too) linked from this repo."""
    target = dest / 'goose-contacts'
    target.mkdir(parents=True)
    for path in CONTACTS.iterdir():
        if path.name == 'NotifyFocus.js':
            (target / path.name).symlink_to(ns.NOTIFY / 'Focus.js')
        elif path.is_symlink():
            (target / path.name).symlink_to(KIT / path.name)
        elif path.is_file() and path.suffix in ('.qml', '.js', '.json', '.svg') or path.name == 'qmldir':
            shutil.copy(path, target / path.name)
    if fixture:
        shutil.copy(ROOT / 'tests/fixtures' / fixture, target / fixture)
    return target / (fixture or 'shell.qml')


@unittest.skipUnless(ns.QUICKSHELL and ns.DBUS_DAEMON, 'needs quickshell and dbus-daemon')
class MessageButtonPane(unittest.TestCase):
    """The real detail pane alone (tests/fixtures/contacts_message_pane.qml): the Message button's visibility and enabled state."""

    @classmethod
    def setUpClass(cls):
        cls.rig = ns.Rig()
        try:
            fixture = scratch_contacts(cls.rig.home / '.local/lib', 'contacts_message_pane.qml')
            cls.env = cls.rig.env()
            assert not [name for name in FORBIDDEN if name in cls.env]
            log = cls.rig.open_log('pane.log')
            cls.child = cls.rig.spawn([ns.QUICKSHELL, '--no-color', '-p', str(fixture)], env=cls.env, stdout=log, stderr=subprocess.STDOUT)
            cls.log_path = log.name
            if not ns.wait_for(lambda: cls.ipc('heard').startswith('['), 20):
                raise AssertionError('the pane fixture did not start:\n' + cls.log())
        except BaseException:
            cls.rig.close()
            raise

    @classmethod
    def tearDownClass(cls):
        problems = bad_lines(cls.log())
        cls.rig.close()
        assert not problems, problems

    @classmethod
    def log(cls):
        return Path(cls.log_path).read_text(errors='replace')

    @classmethod
    def ipc(cls, function, *args):
        result = subprocess.run([ns.QUICKSHELL, 'ipc', '--pid', str(cls.child.pid), 'call', 'pane', function, *map(str, args)],
                                env=cls.env, capture_output=True, text=True, timeout=10, stdin=subprocess.DEVNULL)
        return (result.stdout + result.stderr).strip()

    def show(self, origins, name='Ana Popescu', busy=False):
        contact = {'uid': 'ana', 'fn': name, 'kind': 'person', 'tier': '', 'profile': None}
        if origins is not None:
            contact['origins'] = origins
        self.assertEqual(self.ipc('set', json.dumps({'contact': contact, 'busy': busy})), 'ok')
        return json.loads(self.ipc('button'))

    def test_visible_only_for_a_gaggle_origin(self):
        self.assertTrue(self.show(['mail:ana@example.test', 'gaggle:12'])['visible'])
        for origins in (['mail:ana@example.test', 'gaggle:abc', 'gaggle:'], [], None, ['gaggle:1234567890123456789'], ['Gaggle:12']):
            self.assertFalse(self.show(origins)['visible'], str(origins))
        state = self.show(['gaggle:7', 'gaggle:9', 'gaggle:7'])
        self.assertTrue(state['visible'])
        self.assertEqual(state['ids'], ['7', '9'])
        self.assertEqual(self.ipc('set', json.dumps({'contact': None})), 'ok')
        self.assertFalse(json.loads(self.ipc('button'))['visible'], 'no contact, no button')

    def test_enabled_while_the_pane_is_not_busy(self):
        self.assertTrue(self.show(['gaggle:12'])['enabled'])
        self.assertFalse(self.show(['gaggle:12'], busy=True)['enabled'])
        self.assertEqual(self.ipc('click'), 'false', 'a busy pane takes no click')
        self.assertTrue(self.show(['gaggle:12'], busy=False)['enabled'])

    def test_secondary_first_and_named_for_the_contact(self):
        state = self.show(['gaggle:12'], 'Ana Popescu')
        self.assertEqual((state['text'], state['icon'], state['primary'], state['editPrimary'], state['name']),
                         ('Message', 'message-square', False, True, 'Message Ana Popescu in Gaggle'))
        self.assertEqual(state['order'], ['messageButton', 'editButton', 'deleteButton'], 'first, before Edit')
        self.assertEqual(self.show(['gaggle:12'], 'Dar Rus')['name'], 'Message Dar Rus in Gaggle')

    def test_a_click_asks_for_the_gaggle_people_of_the_card(self):
        before = len(json.loads(self.ipc('heard')))
        self.show(['x:1', 'gaggle:7', 'gaggle:9'])
        self.assertEqual(self.ipc('click'), 'true')
        self.assertEqual(json.loads(self.ipc('heard'))[before:], [['7', '9']])
        self.show(['x:1'])
        self.assertEqual(self.ipc('click'), 'false')
        self.assertEqual(len(json.loads(self.ipc('heard'))), before + 1)


@NEEDS
class MessageButtonUi(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.rig = ns.Rig()
        try:
            data = cls.rig.home / 'data/goose-contacts/contacts'
            data.mkdir(parents=True)
            (data / 'ana.vcf').write_text(card('ana', 'Ana Popescu', 'X-GOOSE-ORIGIN:gaggle:12'))
            (data / 'dar.vcf').write_text(card('dar', 'Dar Rus', 'X-GOOSE-ORIGIN:gaggle:7', 'X-GOOSE-ORIGIN:gaggle:9',
                                               'X-GOOSE-ORIGIN:gaggle:7', 'X-GOOSE-ORIGIN:mail:dar@example.test'))
            (data / 'eva.vcf').write_text(card('eva', 'Eva Mare', 'X-GOOSE-ORIGIN:mail:eva@example.test',
                                               'X-GOOSE-ORIGIN:gaggle:abc', 'X-GOOSE-ORIGIN:gaggle:1234567890123456789'))
            (data / 'ion.vcf').write_text(card('ion', 'Ion Pop'))
            lib = cls.rig.home / '.local/lib'
            shell = scratch_contacts(lib)
            env = cls.rig.env(GOOSE_CONTACTS_NO_OPEN='1', GOOSE_CONTACTS_PYTHON=sys.executable,
                              GOOSE_CONTACTS_BACKEND=str(CONTACTS / 'backend.py'), GOOSE_CONTACTS_FOCUS_WATCH_MS='1500')
            assert not [name for name in FORBIDDEN if name in env], 'the environment must not reach the session'
            log = cls.rig.open_log('contacts.log')
            cls.child = cls.rig.spawn([ns.QUICKSHELL, '--no-color', '-p', str(shell)], env=env, stdout=log, stderr=subprocess.STDOUT)
            cls.log_path = log.name
            cls.env = env
            if not ns.wait_for(lambda: cls.ipc('messageButton').startswith('{'), 20):
                raise AssertionError('Contacts did not start:\n' + cls.log())
        except BaseException:
            cls.rig.close()
            raise

    @classmethod
    def tearDownClass(cls):
        problems = bad_lines(cls.log())
        cls.rig.close()
        assert not problems, problems

    @classmethod
    def log(cls):
        return Path(cls.log_path).read_text(errors='replace')

    @classmethod
    def ipc(cls, function, *args):
        result = subprocess.run([ns.QUICKSHELL, 'ipc', '--pid', str(cls.child.pid), 'call', 'contacts', function, *map(str, args)],
                                env=cls.env, capture_output=True, text=True, timeout=10, stdin=subprocess.DEVNULL)
        return (result.stdout + result.stderr).strip()

    def open(self, uid):
        """Shows the profile of `uid` and returns the Message button's state."""
        self.assertTrue(ns.wait_for(lambda: self.ipc('openContact', uid) == 'true', 15), 'the backend came up')
        self.assertTrue(ns.wait_for(lambda: json.loads(self.ipc('profileDump') or '{}').get('name') not in (None, ''), 10), uid)
        return json.loads(self.ipc('messageButton'))

    def focus(self):
        return json.loads(self.ipc('gaggleFocus'))

    def windows(self, windows):
        self.assertEqual(self.ipc('gaggleWindows', json.dumps({'list': windows})), 'ok')

    def links(self):
        return json.loads(self.ipc('openedLinks'))

    def setUp(self):
        self.assertEqual(self.ipc('gaggleReset'), 'ok')
        self.windows([])

    # ---- the button
    def test_the_button_shows_for_a_gaggle_origin_only(self):
        ana = self.open('ana')
        self.assertTrue(ana['visible'] and ana['enabled'])
        self.assertEqual((ana['text'], ana['name'], ana['primary'], ana['ids']),
                         ('Message', 'Message Ana Popescu in Gaggle', False, ['12']))
        self.assertEqual(ana['icon'], 'message-square')
        dar = self.open('dar')
        self.assertTrue(dar['visible'])
        self.assertEqual((dar['name'], dar['ids']), ('Message Dar Rus in Gaggle', ['7', '9']), 'one entry per person, in order')
        for uid in ('eva', 'ion'):
            self.assertFalse(self.open(uid)['visible'], uid + ': no gaggle:<digits> origin')

    def test_the_button_is_first_in_the_row_before_edit(self):
        self.open('ana')
        message = [int(n) for n in self.ipc('profileRect', 'messageButton').split(',')]
        edit = [int(n) for n in self.ipc('profileRect', 'editButton').split(',')]
        delete = [int(n) for n in self.ipc('profileRect', 'deleteButton').split(',')]
        self.assertLess(message[0] + message[2], edit[0] + 1)
        self.assertLess(edit[0], delete[0])
        self.assertEqual(message[1], edit[1], 'one row')

    # ---- the click
    def test_a_click_records_the_gaggle_link_and_never_anything_else(self):
        self.open('ana')
        before = len(self.links())
        self.assertEqual(self.ipc('messageClick'), 'true')
        self.assertEqual(self.links()[before:], ['gaggle://contact/ana?person=12'])
        self.open('dar')
        self.assertEqual(self.ipc('messageClick'), 'true')
        self.assertEqual(self.links()[-1], 'gaggle://contact/dar?person=7&person=9')
        self.open('ion')
        self.assertEqual(self.ipc('messageClick'), 'false', 'no button, no click')
        self.assertTrue(all(link.startswith('gaggle://contact/') for link in self.links()))

    def test_open_gaggle_encodes_the_uid_and_refuses_what_it_cannot_build(self):
        before = len(self.links())
        for uid, ids in (('ana@home+1=x', ['5']), ('a.b_c-d', ['1', '22', '1']), ('x', ['5']), ('', ['5']), ('ana', []),
                         ('ana', ['0x1']), ('ana', ['1234567890123456789']), ('../ana', ['5']), ('a/b', ['5']),
                         ('a b', ['5']), ('ana', [' 5', '5\n', '-5', '5.0'])):
            self.assertEqual(self.ipc('gaggleOpen', uid or '""', json.dumps({'list': ids})), 'ok')
        self.assertEqual(self.links()[before:], ['gaggle://contact/ana%40home%2B1%3Dx?person=5',
                                                 'gaggle://contact/a.b_c-d?person=1&person=22',
                                                 'gaggle://contact/x?person=5'])

    # ---- the focus
    def click(self, uid='ana'):
        self.open(uid)
        self.assertEqual(self.ipc('messageClick'), 'true')

    def test_no_hyprland_means_nothing_to_focus_and_no_call(self):
        self.click()
        state = self.focus()
        self.assertFalse(state['live'])
        self.assertEqual((state['requests'], state['calls']), (1, []))
        self.assertTrue(state['watching'])
        self.assertTrue(ns.wait_for(lambda: not self.focus()['watching'], 5), 'the watch ends')

    def test_the_window_is_there_at_once(self):
        self.windows([{'address': '0xaaa', 'appId': 'foot'}, {'address': '0xbbb', 'appId': 'gaggle'}])
        self.click()
        state = self.focus()
        self.assertEqual(state['calls'], [{'address': '0xbbb', 'kind': 'focus'}])
        self.assertFalse(state['watching'])
        self.assertGreaterEqual(state['refreshes'], 1, 'the window details are asked for first')

    def test_the_window_appears_after_a_delay(self):
        self.windows([{'address': '0xaaa', 'appId': 'foot'}])
        self.click()
        self.assertTrue(self.focus()['watching'])
        self.assertTrue(ns.wait_for(lambda: self.focus()['refreshes'] >= 3, 3), 'it asks for the window details again while it waits')
        self.assertEqual(self.focus()['calls'], [])
        self.windows([{'address': '0xaaa', 'appId': 'foot'}, {'address': '0xccc', 'appId': 'Gaggle'}])
        self.assertTrue(ns.wait_for(lambda: self.focus()['calls'], 3))
        self.assertEqual(self.focus()['calls'], [{'address': '0xccc', 'kind': 'focus'}])
        self.assertTrue(ns.wait_for(lambda: not self.focus()['watching'], 3))

    def test_a_minimized_window_is_restored(self):
        self.windows([{'address': '0xddd', 'appId': 'gaggle', 'workspace': 'special:goose-minimized'}])
        self.click()
        self.assertEqual(self.focus()['calls'], [{'address': '0xddd', 'kind': 'restore'}])

    def test_no_window_within_the_watch_ends_it_quietly(self):
        self.windows([{'address': '0xaaa', 'appId': 'foot'}])
        self.click()
        self.assertTrue(self.focus()['watching'])
        self.assertTrue(ns.wait_for(lambda: not self.focus()['watching'], 5), 'GOOSE_CONTACTS_FOCUS_WATCH_MS=1500 ends it')
        self.assertEqual(self.focus()['calls'], [])
        self.windows([{'address': '0xeee', 'appId': 'gaggle'}])
        self.ipc('profileDump')
        self.assertEqual(self.focus()['calls'], [], 'a window that comes later is left alone: the click is over')

    def test_a_newer_click_replaces_the_watch(self):
        self.click('ana')
        self.assertTrue(self.focus()['watching'])
        self.assertEqual(self.ipc('messageClick'), 'true')
        self.assertEqual(self.focus()['requests'], 2)
        self.windows([{'address': '0xfff', 'appId': 'gaggle'}])
        self.assertTrue(ns.wait_for(lambda: self.focus()['calls'], 3))
        self.assertTrue(ns.wait_for(lambda: not self.focus()['watching'], 3))
        self.assertEqual(self.focus()['calls'], [{'address': '0xfff', 'kind': 'focus'}], 'one focus for two clicks: one watch')

    def test_stand_in_windows_are_refused_without_the_mock(self):
        # (The rig always mocks links, so this holds the source: the hooks check linksMocked.)
        text = (CONTACTS / 'shell.qml').read_text()
        for name in ('gaggleWindows', 'gaggleOpen', 'gaggleReset'):
            body = text.split(f'function {name}(', 1)[1].split('\n', 2)[1]
            self.assertIn('if (!store.linksMocked) return "refused";', body, name)

    def test_the_environment_the_app_ran_in_reached_nothing_of_the_session(self):
        self.assertFalse([name for name in FORBIDDEN if name in self.env])
        self.assertIsNone(os.environ.get('GOOSE_CONTACTS_NO_OPEN'))


if __name__ == '__main__':
    unittest.main()
