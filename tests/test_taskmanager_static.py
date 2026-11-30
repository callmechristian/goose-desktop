"""Static guards for two Task Manager mistakes that are easy to reintroduce and hard to see in a test run.

1. A section label in ProcessTable whose `first:` depends on `index`.  A ListView leaves a stale
   delegate (index -1, still visible) drawn over live rows when a row is removed and the height of
   the row that then takes the first place changes in the same layout pass.
2. A `.clear()` rebuild in TaskManager.applyRowOps.  The keyed diff exists so delegates persist;
   clearing the model throws them (and the scroll position and hover) away on every tick.

It also checks that every action that signals a row goes through EndTaskLogic.settled() (the logic
EndTaskFlow wraps), so a held row (frozen list, Ctrl down) that was just ended or is being ended is
not asked a second time.
"""
from pathlib import Path
import re
import unittest

APP = Path(__file__).resolve().parents[1] / 'home/.local/lib/goose-taskmanager'


def function_body(text, name):
    """The text of `function name(...) { ... }`, by brace matching."""
    start = re.search(r'\bfunction\s+%s\s*\(' % re.escape(name), text)
    if not start:
        raise AssertionError('no function %s' % name)
    open_at = text.index('{', start.end())
    depth = 0
    for at in range(open_at, len(text)):
        if text[at] == '{':
            depth += 1
        elif text[at] == '}':
            depth -= 1
            if depth == 0:
                return text[open_at:at + 1]
    raise AssertionError('unbalanced braces in %s' % name)


class TaskManagerStatic(unittest.TestCase):
    def test_no_section_header_depends_on_its_index(self):
        text = (APP / 'ProcessTable.qml').read_text()
        self.assertIn('GooseSectionHeader', text)
        bad = [(n, line.strip()) for n, line in enumerate(text.splitlines(), 1)
               if re.search(r'\bfirst\s*:', line) and 'index' in line]
        self.assertEqual(bad, [], 'a section header height must not depend on index')

    def test_a_placeholder_row_is_as_tall_as_a_live_one(self):
        """A row that closed under a held list (`gone`) is the same delegate with the same height:
        no height may read the index or the placeholder flag (ghost-row rule)."""
        text = (APP / 'ProcessTable.qml').read_text()
        delegate = text[text.index('delegate: Item {'):]
        heights = re.findall(r'^\s*height\s*:(.*)$', delegate.split('GooseTableRow {')[0], re.M)
        self.assertTrue(heights, 'the delegate sets its height')
        for expr in heights:
            self.assertNotRegex(expr, r'\b(index|gone|ending|contextOnly)\b', expr)
        self.assertNotRegex(text, r'\bheight\s*:[^\n]*\bgone\b')

    def test_held_rows_are_only_for_list_updates(self):
        """Placeholders apply to a plain update of the lists, never to a sort, a search, a filter, a page
        change or something the user opened or closed (those ask refreshRows for force or structural)."""
        text = (APP / 'TaskManager.qml').read_text()
        body = function_body(text, 'holding')
        self.assertIn('!force', body)
        self.assertIn('!structural', body)
        self.assertIn('holdPlaceholders', body)
        for name in ('expand', 'toggleSection', 'expandTree'):
            self.assertIn('refreshRows(false, true)', function_body(text, name), name)

    def test_the_order_hold_does_not_end_when_the_pointer_rests(self):
        """Two flags: holdOrder (the pointer over the list, however long) rations re-sorts; holdPlaceholders
        (the same, but a pointer that rested 30 s lets go) rations the Closed rows and the waiting newcomers.
        A re-sort under a still pointer every 2 s was the regression."""
        text = (APP / 'TaskManager.qml').read_text()
        order = re.search(r'readonly property bool holdOrder:([^\n]*)', text).group(1)
        placeholders = re.search(r'readonly property bool holdPlaceholders:([^\n]*)', text).group(1)
        self.assertNotIn('restExpired', order)
        self.assertIn('pointerHeld', order)
        self.assertIn('restExpired', placeholders)
        for name in ('buildApps', 'buildProcs'):
            body = function_body(text, name)
            self.assertIn('!holdOrder', body, name)
            self.assertNotIn('!holdPlaceholders', body, name)
        # Scrolling is activity too: the rows hold for another 30 s.
        self.assertIn('onMovementStarted: table.pointerMoved()', (APP / 'ProcessTable.qml').read_text())

    def test_a_released_placeholder_ends_the_cursor(self):
        """settle() asks Model.cursorLeft about the row the cursor was on (still the placeholder at that
        point), so a placeholder let go after the end flow forgot the end does not hand the cursor to the
        neighbour (a repeated Delete would end a row nobody chose)."""
        body = function_body((APP / 'TaskManager.qml').read_text(), 'settle')
        self.assertIn('Model.cursorLeft(', body)
        self.assertIn('currentRow', body)

    def test_a_row_menu_closes_when_its_row_closes(self):
        body = function_body((APP / 'TaskManager.qml').read_text(), 'refreshRows')
        self.assertIn('ctxMenu.close()', body)
        self.assertRegex(body, r'there\.gone|\.gone')

    def test_pages_the_sampler_does_not_offer_are_skipped(self):
        text = (APP / 'TaskManager.qml').read_text()
        self.assertIn('hello.features', text)
        self.assertIn('pageAvailable(target)', function_body(text, 'go'))
        self.assertIn('startupPage: tm.startupAvailable', text)
        self.assertIn('servicesPage: tm.servicesAvailable', text)

    def test_apply_row_ops_never_clears_the_model(self):
        body = function_body((APP / 'TaskManager.qml').read_text(), 'applyRowOps')
        self.assertNotIn('.clear()', body)
        for op in ('remove', 'insert', 'move', 'set'):
            self.assertIn('"%s"' % op, body)

    def test_every_signalling_action_checks_settled(self):
        text = (APP / 'EndTaskLogic.qml').read_text()
        for name in ('endTask', 'forceQuit', 'togglePause'):
            self.assertIn('settled(row)', function_body(text, name), name)
        settled = function_body(text, 'settled')
        self.assertIn('inFlight(row)', settled)
        self.assertIn('endedRecently(', settled)


if __name__ == '__main__':
    unittest.main()
