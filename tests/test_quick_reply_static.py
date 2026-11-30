"""Quick reply's files held to the contract without running any of them: the kit's rules for surface files
(tokens only, no hex), the privacy rule (nothing logs a name, a message, a draft or the token), the one
NotificationServer per process (in notify.qml, never here), the interface notify.qml binds to, the symlink
to the kit, and the catalogue row that puts Super+. in the Super+/ shortcut list.

    python3 -m unittest tests.test_quick_reply_static -v
"""
import importlib.machinery
import importlib.util
import json
import os
from pathlib import Path
import re
import sys
import unittest

ROOT = Path(__file__).resolve().parents[1]
NOTIFY = ROOT / 'home/.local/lib/goose-notify'
SURFACE = sorted(NOTIFY.glob('QuickReply*.qml'))
CODE = SURFACE + [NOTIFY / 'GaggleClient.js']


def code_only(text: str) -> str:
    """The text without comments (block and // line ones; a // inside a URL string is not one). Strings stay: a
    hex colour or a log call in one is still one."""
    text = re.sub(r'/\*.*?\*/', '', text, flags=re.S)
    return re.sub(r'(^|\s)//.*$', r'\1', text, flags=re.M)


class QuickReplyFiles(unittest.TestCase):
    def test_the_files_the_checker_pins_exist(self):
        for name in ('QuickReply.qml', 'QuickReplyCard.qml', 'QuickReplySmall.qml', 'GaggleClient.js', 'QuickReplyThread.qml',
                     'QuickReplyLine.qml', 'QuickReplyGlyph.qml'):
            self.assertTrue((NOTIFY / name).is_file(), name)

    def test_the_kit_is_linked_as_goose_launcher_links_it(self):
        link = NOTIFY / 'style'
        self.assertTrue(link.is_symlink())
        self.assertEqual(os.readlink(link), '/home/xhr1s/.local/lib/goose-style')
        self.assertEqual(os.readlink(ROOT / 'home/.local/lib/goose-launcher/style'), os.readlink(link))

    def test_surface_files_have_no_hex_literals(self):
        for path in SURFACE:
            for number, line in enumerate(code_only(path.read_text()).splitlines(), 1):
                with self.subTest(file=path.name, line=number):
                    self.assertIsNone(re.search(r'#[0-9a-fA-F]{3,8}\b', line), line.strip())

    def test_nothing_logs_or_prints(self):
        # A goose-notify started by uwsm or systemd writes its output to the journal, and Quickshell keeps
        # every log: a name, a message, a draft or the token must never reach either.
        for path in CODE:
            text = code_only(path.read_text())
            for number, line in enumerate(text.splitlines(), 1):
                with self.subTest(file=path.name, line=number):
                    self.assertIsNone(re.search(r'\bconsole\.|\bprint\s*\(|\bqDebug\b|printErrors:\s*true', line), line.strip())

    def test_quick_reply_declares_no_notification_server(self):
        # One NotificationServer per process (notify.qml's): a second one would get every notification twice.
        for path in SURFACE:
            self.assertNotIn('NotificationServer', code_only(path.read_text()), path.name)

    def test_the_interface_notify_qml_binds_to(self):
        text = (NOTIFY / 'QuickReply.qml').read_text()
        self.assertRegex(text, r'\nScope\s*\{')
        for member in (r'function open\(key\)', r'function close\(\)', r'function notificationArrived\(conversation\)',
                       r'property var modes', r'readonly property bool shown'):
            self.assertRegex(text, member)
        self.assertIn('WlrLayershell.namespace: "goose-quick-reply"', text)
        self.assertIn('WlrLayer.Overlay', text)
        self.assertIn('WlrKeyboardFocus.Exclusive', text)
        self.assertIn('GOOSE_GAGGLE_API_FILE', text)
        self.assertIn('watchChanges: true', text)
        # The overlay never opens the event stream or the presence call (that would count as the app being in use).
        for path in CODE:
            self.assertNotRegex(code_only(path.read_text()), r'/v1/events|/v1/presence', path.name)

    def test_the_overlay_stays_up_after_a_send_and_the_shortcut_toggles(self):
        text = code_only((NOTIFY / 'QuickReply.qml').read_text())

        def body(name, until):
            start = text.index('    function %s(' % name)
            return text[start:text.index(until, start)]
        # A successful send no longer closes it, and its toast is only for a send that ends after the close.
        sent = body('sent', '    function showOwnLine(')
        self.assertNotRegex(sent, r'\bclose\(\)')
        self.assertRegex(sent, r'if \(!here\) \{[^}]*sentToast\.show\("Sent to ')
        self.assertEqual(text.count('"Sent to '), 1)
        self.assertIn('afterSend.restart()', sent)
        self.assertRegex(text, r'id: afterSend\s+interval: 1500')
        # Super+. closes an overlay that is up and not closing, and opens it otherwise; Reply and IPC only open.
        shortcut = body('shortcut', '    function refresh(')
        self.assertRegex(shortcut, r'if \(ready && !closing\)\s+close\(\)\s+else\s+open\(""\)')
        # The poll is 4 s while shown; notify.qml reads the focused conversation from a readonly property.
        self.assertRegex(text, r'property int pollInterval: 4000\b')
        self.assertRegex(text, r'readonly property string focusedConversation: ready && !closing \? focusKey : ""')
        # Esc closes from the stage and from the field (also while a send is out: the field is only read-only).
        # It closes on Esc's release, so the key is never handed to the window below while held.
        self.assertEqual(len(re.findall(r'Qt\.Key_Escape', text)), 2)
        self.assertRegex(text, r'Keys\.onReleased: event => \{\s+if \(event\.key === Qt\.Key_Escape\) \{\s+if \(!event\.isAutoRepeat\)\s+root\.escapeReleased\(\)')
        card = code_only((NOTIFY / 'QuickReplyCard.qml').read_text())
        self.assertRegex(card, r'Qt\.Key_Escape\) \{\s+if \(!event\.isAutoRepeat\)\s+card\.escapePressed\(\)')
        self.assertRegex(card, r'Keys\.onReleased: event => \{\s+if \(event\.key === Qt\.Key_Escape\) \{\s+if \(!event\.isAutoRepeat\)\s+card\.escapeReleased\(\)')
        self.assertIn('onEscapePressed: root.escapePressed()', text)
        self.assertIn('onEscapeReleased: root.escapeReleased()', text)
        self.assertNotIn('closeRequested', card)

    def test_the_thread_is_a_bottom_to_top_list_that_never_takes_the_keyboard(self):
        thread = code_only((NOTIFY / 'QuickReplyThread.qml').read_text())
        self.assertRegex(thread, r'verticalLayoutDirection:\s*ListView\.BottomToTop')
        # The reply field keeps the keyboard: the list takes no focus and no key of its own.
        for setting in (r'focus:\s*false', r'activeFocusOnTab:\s*false', r'keyNavigationEnabled:\s*false'):
            self.assertRegex(thread, setting)
        # The model is a ListModel kept in step by key: it is bound once and never assigned afterwards.
        self.assertEqual(len(re.findall(r'\bmodel:\s*rows\b', thread)), 1)
        self.assertNotRegex(thread, r'(?<![\w.])model\s*=[^=]')
        self.assertNotRegex(thread, r'\.model\s*=[^=]')
        self.assertIn('rows.setProperty(', thread)
        self.assertIn('rows.insert(', thread)
        # The keys of the thread are the reply field's: PageUp/PageDown, Ctrl+End and Ctrl+R.
        card = code_only((NOTIFY / 'QuickReplyCard.qml').read_text())
        for key in ('Qt.Key_PageUp', 'Qt.Key_PageDown', 'Qt.Key_End', 'Qt.Key_R'):
            self.assertIn(key, card)
        # No kit icon name stands in for the drawings the kit lacks (an unknown name draws the app-window glyph).
        for path in SURFACE:
            self.assertNotRegex(code_only(path.read_text()), r'GooseIcon\s*\{[^}]*(check-check|"send")', path.name)

    def test_notify_qml_keeps_the_focused_conversations_cards_off_the_screen(self):
        text = code_only((NOTIFY / 'notify.qml').read_text())
        self.assertRegex(text, r'function inFocusedQuickReply\(row\)')
        self.assertIn('quickReply.item.focusedConversation', text)
        # It is history as usual, and seen: the focused conversation is tested before the modes, so it is never
        # counted as unseen (a message read in the open overlay under Do not disturb included).
        arrive = text[text.index('    function arrive(n)'):text.index('    function watch(n)')]
        self.assertEqual(arrive.count('unseen += 1'), 1)
        self.assertRegex(arrive, r'if \(!inFocusedQuickReply\(row\)\) \{\s+if \(row\.suppressed\) unseen \+= 1;\s+else show\(row, true\);')
        replaced = text[text.index('    function replaced(id)'):text.index('    function inFocusedQuickReply(')]
        self.assertLess(replaced.index('inFocusedQuickReply(row)'), replaced.index('row.suppressed) {'))
        # A card that waited in the queue is not shown once its conversation is the one in front of the person.
        fill = text[text.index('    function fill()'):text.index('    function closeCard(')]
        self.assertIn('!inFocusedQuickReply(row)', fill)

    def test_a_late_send_and_a_background_look_leave_the_open_overlay_alone(self):
        text = code_only((NOTIFY / 'QuickReply.qml').read_text())
        post = text[text.index('    function post('):text.index('    function sent(')]
        # The clock and the request of the newest send are only touched by that send's own answer.
        self.assertRegex(post, r'if \(sendRequest === handle\) \{\s+sendWatch\.stop\(\)\s+sendRequest = null')
        # A retry after a 401 stays the send of the opening it was made in.
        self.assertIn('post(item, text, true, mine)', post)
        self.assertIn('const stale = mine !== session', post)
        # A list that no longer holds the focused conversation keeps it (no jump, no setText from a poll).
        apply = text[text.index('    function applyList('):text.index('    function setIndex(')]
        self.assertRegex(apply, r'Gaggle\.indexOfKey\(list, before\) < 0')
        self.assertIn('list.splice(', apply)
        # The core's stored copy is told from the optimistic line by its words and, when known, its time.
        client = code_only((NOTIFY / 'GaggleClient.js').read_text())
        self.assertIn('words(stored.text) === wanted', client)
        self.assertIn('sentAtMs', client)

    def test_the_window_lines_the_offscreen_tests_patch_are_unique(self):
        # tests/quick_reply_harness.py swaps each PanelWindow for a FloatingWindow by exact text.
        text = (NOTIFY / 'QuickReply.qml').read_text()
        self.assertEqual(text.count('    PanelWindow {\n        id: window\n'), 1)
        self.assertEqual(text.count('    PanelWindow {\n        id: sentWindow\n'), 1)
        self.assertEqual(len(re.findall(r'\bPanelWindow\s*\{', text)), 2)

    def test_the_hotkey_is_in_the_shortcut_list(self):
        loader = importlib.machinery.SourceFileLoader('desktop_commands_quick_reply', str(ROOT / 'home/.local/bin/desktop-commands'))
        spec = importlib.util.spec_from_loader(loader.name, loader)
        module = importlib.util.module_from_spec(spec)
        sys.modules[loader.name] = module
        loader.exec_module(module)
        catalogue = json.loads((ROOT / 'home/.local/share/xhr1s-desktop/commands.json').read_text())
        commands = module.validate_catalogue(catalogue)
        row = next(item for item in commands if item['id'] == 'messages.quick-reply')
        self.assertEqual(row, {'id': 'messages.quick-reply', 'category': 'Desktop', 'title': 'Quick reply to messages',
                               'keys': ['Super+.']})
        guide = [entry for entry in module.shortcut_entries(commands) if entry['value']['id'] == 'messages.quick-reply']
        self.assertEqual([entry['fields']['keys'] for entry in guide], [['Super+.']])
        self.assertEqual(guide[0]['icon'], 'message-circle')


if __name__ == '__main__':
    unittest.main()
