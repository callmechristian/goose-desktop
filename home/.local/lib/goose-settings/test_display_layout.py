"""Display positioning rules and preview lifecycle without touching Hyprland."""
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch


spec = importlib.util.spec_from_file_location('display_layout', Path(__file__).with_name('display_layout.py'))
layout = importlib.util.module_from_spec(spec)
spec.loader.exec_module(layout)


def displays():
    return [
        {'name': 'HDMI-A-1', 'description': 'Dell', 'width': 2560, 'height': 1440,
         'x': -2560, 'y': 0, 'scale': 1, 'mode': '2560x1440@59.95', 'transform': 0},
        {'name': 'eDP-1', 'description': 'Laptop', 'width': 1920, 'height': 1080,
         'x': 0, 'y': 0, 'scale': 1, 'mode': '1920x1080@144', 'transform': 0},
    ]


class LayoutTests(unittest.TestCase):
    def test_the_laptop_panel_is_saved_under_both_connector_names(self):
        current = displays()
        placed = layout.validate([{'name': 'HDMI-A-1', 'x': -2560, 'y': 0},
                                  {'name': 'eDP-1', 'x': 0, 'y': 180}], current)
        lines = layout.lua(current, placed).splitlines()
        self.assertEqual(lines[1:], [
            'hl.monitor({ output = "HDMI-A-1", mode = "2560x1440@59.95", position = "-2560x0", scale = 1, transform = 0 })',
            'hl.monitor({ output = "eDP-1", mode = "1920x1080@144", position = "0x180", scale = 1, transform = 0 })',
            'hl.monitor({ output = "eDP-2", mode = "1920x1080@144", position = "0x180", scale = 1, transform = 0 })'])
        # In dGPU mode the panel is eDP-2: the eDP-1 twin follows it.
        current[1]['name'] = 'eDP-2'
        placed = layout.validate([{'name': 'HDMI-A-1', 'x': -2560, 'y': 0},
                                  {'name': 'eDP-2', 'x': 0, 'y': 180}], current)
        self.assertEqual([line.split('"')[1] for line in layout.lua(current, placed).splitlines()[1:]],
                         ['HDMI-A-1', 'eDP-2', 'eDP-1'])
        # Both connected at once (never on this laptop): each keeps its own line, no twins.
        both = displays() + [dict(displays()[1], name='eDP-2', x=1920)]
        placed = layout.validate([{'name': 'HDMI-A-1', 'x': -2560, 'y': 0}, {'name': 'eDP-1', 'x': 0, 'y': 0},
                                  {'name': 'eDP-2', 'x': 1920, 'y': 0}], both)
        self.assertEqual([line.split('"')[1] for line in layout.lua(both, placed).splitlines()[1:]],
                         ['HDMI-A-1', 'eDP-1', 'eDP-2'])

    def test_vertical_alignment_and_pointer_edge(self):
        current = displays()
        placed = layout.validate([{'name': 'HDMI-A-1', 'x': -2560, 'y': 0},
                                  {'name': 'eDP-1', 'x': 0, 'y': 180}], current)
        self.assertEqual(placed['eDP-1']['y'], 180)
        for positions, message in (
            ([{'name': 'HDMI-A-1', 'x': -2560, 'y': 0}, {'name': 'eDP-1', 'x': 0, 'y': 1500}], 'share an edge'),
            ([{'name': 'HDMI-A-1', 'x': -2560, 'y': 0}, {'name': 'eDP-1', 'x': -100, 'y': 180}], 'overlap'),
            ([{'name': 'HDMI-A-1', 'x': -2560, 'y': 0}, {'name': 'eDP-1', 'x': 0, 'y': True}], 'Invalid')):
            with self.assertRaisesRegex(ValueError, message):
                layout.validate(positions, current)

    def test_preview_confirm_and_revert_restore_saved_rules(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            generated = root / 'saved.lua'
            generated.write_text('old layout\n')
            monitor_data = displays()
            original = [(item['x'], item['y']) for item in monitor_data]

            def fake_command(*args):
                if args[0] == 'reload':
                    if generated.read_text() == 'old layout\n':
                        for item, (x, y) in zip(monitor_data, original):
                            item['x'], item['y'] = x, y
                    else:
                        monitor_data[1]['y'] = 180
                return 'ok'

            positions = [{'name': 'HDMI-A-1', 'x': -2560, 'y': 0},
                         {'name': 'eDP-1', 'x': 0, 'y': 180}]
            with patch.object(layout, 'STATE_DIR', root), \
                 patch.object(layout, 'PENDING', root / 'pending.json'), \
                 patch.object(layout, 'LOCK', root / 'lock'), \
                 patch.object(layout, 'GENERATED', generated), \
                 patch.object(layout, 'monitors', side_effect=lambda: [dict(item) for item in monitor_data]), \
                 patch.object(layout, 'command', side_effect=fake_command), \
                 patch.object(layout, '_start_watchdog'):
                preview = layout.apply(positions)
                self.assertEqual(preview['displays'][1]['y'], 180)
                self.assertIn('position = "0x180"', generated.read_text())
                self.assertTrue(preview['display_pending']['seconds'] > 0)
                with self.assertRaisesRegex(ValueError, 'current display preview'):
                    layout.apply(positions)
                reverted = layout.revert(preview['display_pending']['token'])
                self.assertEqual(reverted['displays'][1]['y'], 0)
                self.assertEqual(generated.read_text(), 'old layout\n')
                preview = layout.apply(positions)
                pending = json.loads((root / 'pending.json').read_text())
                pending['deadline'] = 0
                (root / 'pending.json').write_text(json.dumps(pending))
                layout.watchdog(preview['display_pending']['token'])
                self.assertEqual(layout.snapshot()['displays'][1]['y'], 0)
                self.assertEqual(generated.read_text(), 'old layout\n')
                preview = layout.apply(positions)
                kept = layout.confirm(preview['display_pending']['token'])
                self.assertIsNone(kept['display_pending'])
                self.assertIn('position = "0x180"', generated.read_text())
                self.assertEqual(kept['displays'][1]['y'], 180)


if __name__ == '__main__':
    unittest.main()
