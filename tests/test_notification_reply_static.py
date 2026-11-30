"""NotificationReply.qml (the Reply overlay for an app's own notification) and the lines that open it, held to the
contract without running any of them: the kit's rules for surface files (tokens only), the privacy rule (nothing logs
a name, a line, a draft or a placeholder), no second NotificationServer, no network, the keyboard rules it shares with
quick reply (exclusive only while open, Esc closes on its release), that quick reply's own file keeps being Gaggle's
alone, and the window lines the offscreen tests patch.

    python3 -m unittest tests.test_notification_reply_static -v
"""
from pathlib import Path
import re
import sys
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tests'))
from test_quick_reply_static import code_only      # noqa: E402

NOTIFY = ROOT / 'home/.local/lib/goose-notify'
REPLY = NOTIFY / 'NotificationReply.qml'


def code(name):
    return code_only((NOTIFY / name).read_text())


class NotificationReplyFiles(unittest.TestCase):
    def test_no_hex_literals_and_nothing_logs_or_prints(self):
        text = code('NotificationReply.qml')
        for number, line in enumerate(text.splitlines(), 1):
            with self.subTest(line=number):
                self.assertIsNone(re.search(r'#[0-9a-fA-F]{3,8}\b', line), line.strip())
                self.assertIsNone(re.search(r'\bconsole\.|\bprint\s*\(|\bqDebug\b|printErrors:\s*true', line), line.strip())

    def test_no_server_no_network_no_gaggle(self):
        text = code('NotificationReply.qml')
        for word in ('NotificationServer', 'XMLHttpRequest', 'GaggleClient', 'Gaggle.', 'api.json', '/v1/'):
            self.assertNotIn(word, text)

    def test_it_is_a_scope_with_the_interface_notify_qml_uses(self):
        text = code('NotificationReply.qml')
        self.assertRegex(text, r'\nScope\s*\{')
        for member in (r'function open\(shownData\)', r'function close\(\)', r'function update\(shownData\)', r'function sent\(id\)',
                       r'function lose\(id, why\)', r'function forget\(id\)', r'function clickedAway\(\)', r'property var modes',
                       r'readonly property bool shown', r'signal sendRequested\(int id, string text\)', r'signal finished\(int id, bool sent\)'):
            self.assertRegex(text, member)
        self.assertIn('QuickReplyCard {', text)

    def test_the_keyboard_rules_of_quick_reply(self):
        text = code('NotificationReply.qml')
        # Exclusive only while it is open: given back at once when closing.
        self.assertIn('WlrLayershell.keyboardFocus: root.closing ? WlrKeyboardFocus.None : WlrKeyboardFocus.Exclusive', text)
        self.assertIn('WlrLayershell.namespace: "goose-quick-reply"', text)
        self.assertIn('WlrLayer.Overlay', text)
        # Esc closes on its release, never on its press (a key still held would reach the window below).
        self.assertEqual(len(re.findall(r'Qt\.Key_Escape', text)), 2)
        self.assertRegex(text, r'Keys\.onReleased: event => \{\s+if \(event\.key === Qt\.Key_Escape\) \{\s+if \(!event\.isAutoRepeat\)\s+root\.escapeReleased\(\)')
        press = text[text.index('    function escapePressed()'):text.index('    function escapeReleased()')]
        self.assertNotRegex(press, r'\bclose\(\)')
        self.assertIn('onEscapePressed: root.escapePressed()', text)
        self.assertIn('onEscapeReleased: root.escapeReleased()', text)
        self.assertRegex(text, r'id: escapeHold\s+interval: 1500')

    def test_enter_hands_the_words_over_once_and_closing_sends_nothing(self):
        text = code('NotificationReply.qml')
        send = text[text.index('    function send()'):text.index('    readonly property real legendHeight')]
        self.assertEqual(len(re.findall(r'sendRequested\(', send)), 1)
        self.assertRegex(send, r'if \(!ready \|\| closing \|\| !data\)\s+return')
        sent = text[text.index('    function sent(id)'):text.index('    function lose(')]
        self.assertRegex(sent, r'delete drafts\[id\]')
        self.assertRegex(sent, r'\bclose\(\)')
        # A draft of a notification that is still there survives the overlay closing.
        finish = text[text.index('    function finish()'):text.index('    function focusSoon()')]
        self.assertRegex(finish, r'if \(lostWhy\.length > 0\) \{\s+copyWords\(\)[^}]*delete drafts\[id\]')
        # The words go to wl-copy on stdin (never argv), with Qt's clipboard as the only fallback, and are never logged.
        self.assertIn('command: ["wl-copy", "--type", "text/plain;charset=utf-8"]', text)
        self.assertIn('write(root.copyText)', text)
        self.assertNotIn('copyText', re.search(r'command: \[[^\]]*\]', text).group(0))
        self.assertNotIn('Your words are kept', text)
        self.assertNotIn('Your words are kept', code('notify.qml'))

    def test_the_window_lines_the_offscreen_tests_patch_are_unique(self):
        # tests/quick_reply_harness.py swaps the PanelWindow for a FloatingWindow by exact text (the first six patches).
        sys.path.insert(0, str(ROOT / 'tests'))
        import quick_reply_harness as qh
        text = REPLY.read_text()
        for old, _ in qh.REPLY_WINDOW_PATCH:
            self.assertEqual(text.count(old), 1, old.strip()[:70])
        self.assertEqual(len(re.findall(r'\bPanelWindow\s*\{', text)), 1)

    def test_it_reuses_the_quick_reply_card_and_the_card_stays_gaggles_by_default(self):
        card = code('QuickReplyCard.qml')
        self.assertRegex(card, r'property string whereText: ""')
        self.assertRegex(card, r'property string placeholderText: ""')
        # Both override only when set: an empty one is the card quick reply has always drawn.
        self.assertIn('card.whereText.length > 0 ? card.whereText : Gaggle.networkLabel(card.network)', card)
        self.assertIn('card.placeholderText.length > 0 ? card.placeholderText : card.item ? "Reply to " + Gaggle.replyName(card.item) : "Reply"', card)
        quick = code('QuickReply.qml')
        self.assertNotIn('NotificationReply', quick)
        self.assertNotIn('inlineReply', quick)


class NotifyQmlWiring(unittest.TestCase):
    def test_the_server_takes_replies_and_the_overlay_is_its_own_loader(self):
        text = code('notify.qml')
        self.assertIn('inlineReplySupported: true', text)
        self.assertEqual(text.count('NotificationServer {'), 1)
        self.assertIn('source: "NotificationReply.qml"', text)
        self.assertIn('hasInlineReply: n.hasInlineReply', text)
        # The card's Reply goes to reply(key): "n:<id>" to the new overlay, a Messenger key to quick reply as before.
        self.assertIn('onReplyRequested: key => root.reply(key)', text)
        reply = text[text.index('    function reply(key)'):text.index('    function replyOpenOn(id)')]
        self.assertRegex(reply, r'id > 0 \? openReply\(id\) : openQuickReply\(key\)')
        self.assertRegex(text, r'function quickReply\(key: string\): string \{ return root\.openQuickReply\(')

    def test_the_words_go_to_sendInlineReply_once_and_nothing_logs_them(self):
        text = code('notify.qml')
        self.assertEqual(text.count('sendInlineReply('), 1)
        send = text[text.index('    function sendReply('):text.index('    function replyFinished(')]
        self.assertRegex(send, r'replyOverlay\.item\.sent\(id\);\s+n\.sendInlineReply\(text\);')
        self.assertNotRegex(send, r'console\.|print\(')

    def test_a_card_cannot_take_the_notification_from_an_open_reply(self):
        text = code('notify.qml')
        for name, kind in (('dismiss', 'dismiss'), ('expire', 'expire')):
            body = text[text.index('    function %s(id)' % name):text.index('    function ', text.index('    function %s(id)' % name) + 10)]
            self.assertIn('replyOpenOn(id)', body)
            self.assertIn('heldEnd[id]', body)
            # (the hold comes before markClosed and before the app is told)
            self.assertLess(body.index('replyOpenOn(id)'), body.index('markClosed(id)'))

    def test_the_dock_center_gets_no_plain_reply_button(self):
        # The center offers no Messenger Reply, so it offers none for these rows either: its buttons come from the
        # snapshot's actions, which never hold inline-reply.
        center = (ROOT / 'home/.config/quickshell/NotificationCenter.qml').read_text()
        self.assertNotIn('replyKey', center)
        self.assertNotIn('quickReply', center)


if __name__ == '__main__':
    unittest.main()
