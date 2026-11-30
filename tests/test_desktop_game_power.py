"""desktop-game-power: GameMode's start/end hook for the ASUS Performance profile.

A fake asusctl (a script that keeps its profile in a file) and a fake power_supply directory stand in for
the machine, so no real profile is read or set:

    python3 -m unittest tests.test_desktop_game_power -v
"""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'home/.local/bin/desktop-game-power'

FAKE_ASUSCTL = """#!/bin/sh
# profile get -> two lines like the real one; profile set NAME -> remembered in $FAKE_PROFILE_FILE
echo "$@" >> "$FAKE_LOG"
case "$1 $2" in
  "profile get") printf 'Active profile: %s\\n\\nAC profile Performance\\n' "$(cat "$FAKE_PROFILE_FILE")" ;;
  "profile set") printf '%s' "$3" > "$FAKE_PROFILE_FILE" ;;
esac
[ -n "$FAKE_FAIL" ] && exit 1
exit 0
"""


class GamePower(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = Path(self.tmp.name)
        self.supply = root / 'power_supply'
        self.runtime = root / 'run'
        self.runtime.mkdir()
        self.profile = root / 'profile'
        self.log = root / 'log'
        self.log.write_text('')
        self.asusctl = root / 'asusctl'
        self.asusctl.write_text(FAKE_ASUSCTL)
        self.asusctl.chmod(0o755)
        self.profile.write_text('Balanced')
        self.supply_add('ADP0', 'Mains', 1)
        self.supply_add('BAT0', 'Battery', None)
        self.state = self.runtime / 'desktop-game-power.previous'

    def supply_add(self, name, kind, online):
        d = self.supply / name
        d.mkdir(parents=True, exist_ok=True)
        (d / 'type').write_text(kind + '\n')
        if online is not None:
            (d / 'online').write_text('%d\n' % online)

    def run_hook(self, action, asusctl=None, **extra):
        env = {'PATH': '/usr/bin:/bin', 'XDG_RUNTIME_DIR': str(self.runtime),
               'DESKTOP_GAME_POWER_SUPPLY': str(self.supply),
               'DESKTOP_GAME_POWER_ASUSCTL': str(asusctl or self.asusctl),
               'FAKE_PROFILE_FILE': str(self.profile), 'FAKE_LOG': str(self.log)}
        env.update(extra)
        result = subprocess.run([str(SCRIPT), action] if action else [str(SCRIPT)], env=env,
                                capture_output=True, text=True, timeout=20)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout + result.stderr, '')
        return result

    def current(self):
        return self.profile.read_text()

    def test_on_mains_a_game_gets_performance_and_the_old_profile_comes_back(self):
        self.run_hook('start')
        self.assertEqual(self.current(), 'Performance')
        self.assertEqual(self.state.read_text(), 'Balanced\n')
        self.run_hook('end')
        self.assertEqual(self.current(), 'Balanced')
        self.assertFalse(self.state.exists())

    def test_quiet_comes_back_as_quiet(self):
        self.profile.write_text('Quiet')
        self.run_hook('start')
        self.run_hook('end')
        self.assertEqual(self.current(), 'Quiet')

    def test_on_battery_nothing_changes(self):
        (self.supply / 'ADP0' / 'online').write_text('0\n')
        self.run_hook('start')
        self.assertEqual(self.current(), 'Balanced')
        self.assertFalse(self.state.exists())
        self.assertNotIn('set', self.log.read_text())

    def test_a_usb_charger_is_not_mains(self):
        (self.supply / 'ADP0' / 'online').write_text('0\n')
        self.supply_add('ucsi', 'USB', 1)
        self.run_hook('start')
        self.assertEqual(self.current(), 'Balanced')

    def test_already_performance_leaves_no_state(self):
        self.profile.write_text('Performance')
        self.run_hook('start')
        self.assertFalse(self.state.exists())
        self.run_hook('end')
        self.assertEqual(self.current(), 'Performance')

    def test_a_second_game_keeps_the_first_remembered_profile(self):
        self.run_hook('start')
        self.run_hook('start')
        self.assertEqual(self.state.read_text(), 'Balanced\n')
        self.run_hook('end')
        self.assertEqual(self.current(), 'Balanced')

    def test_a_profile_chosen_during_the_game_is_left_alone(self):
        self.run_hook('start')
        self.profile.write_text('Quiet')
        self.run_hook('end')
        self.assertEqual(self.current(), 'Quiet')
        self.assertFalse(self.state.exists())

    def test_end_without_start_does_nothing(self):
        self.run_hook('end')
        self.assertEqual(self.current(), 'Balanced')
        self.assertNotIn('set', self.log.read_text())

    def test_it_never_fails(self):
        # no asusctl, a failing asusctl, no power_supply, a bad argument, an unwritable runtime dir
        self.run_hook('start', asusctl=Path(self.tmp.name) / 'missing')
        self.run_hook('end', asusctl=Path(self.tmp.name) / 'missing')
        self.run_hook('start', FAKE_FAIL='1')
        self.run_hook('end', FAKE_FAIL='1')
        self.run_hook('start', DESKTOP_GAME_POWER_SUPPLY=str(Path(self.tmp.name) / 'nothing'))
        self.run_hook('start', XDG_RUNTIME_DIR=str(Path(self.tmp.name) / 'no-such-dir'))
        self.run_hook('bogus')
        self.run_hook(None)

    def test_a_garbled_state_file_is_dropped_not_run(self):
        self.state.write_text('Performance; touch pwned\n')
        self.profile.write_text('Performance')
        self.run_hook('end')
        self.assertFalse(self.state.exists())
        self.assertFalse((self.runtime / 'pwned').exists())
        self.assertNotIn('set', self.log.read_text())

    def test_the_gamemode_config_points_at_the_hook(self):
        text = (ROOT / 'home/.config/gamemode.ini').read_text()
        self.assertIn('[custom]\nstart=/home/xhr1s/.local/bin/desktop-game-power start\n'
                      'end=/home/xhr1s/.local/bin/desktop-game-power end\n', text)
        self.assertIn('desiredgov=performance', text)
        self.assertTrue(os.access(SCRIPT, os.X_OK))


if __name__ == '__main__':
    unittest.main()
