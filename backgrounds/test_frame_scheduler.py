"""Exercise the scheduler functions from the wallpaper controller without a compositor."""

from pathlib import Path
import re
import subprocess
import unittest


SHELL = Path(__file__).parent / "qml" / "WallpaperController.qml"
FUNCTIONS = ("baseDelay", "armSceneTimer", "syncSceneSchedules", "processSceneTick")


def function_source(source: str, name: str) -> str:
    match = re.search(r"\bfunction " + name + r"\([^)]*\)(?:\s*:\s*\w+)?\s*\{", source)
    if not match:
        raise AssertionError(f"Missing scheduler function {name}")
    depth = 1
    end = match.end()
    while depth:
        if source[end] == "{":
            depth += 1
        elif source[end] == "}":
            depth -= 1
        end += 1
    return re.sub(r"\)\s*:\s*\w+\s*\{", ") {", source[match.start():end], count=1)


class SchedulerTest(unittest.TestCase):
    def test_due_times_and_source_steps(self):
        source = SHELL.read_text()
        functions = "\n".join(function_source(source, name) for name in FUNCTIONS)
        script = r"""
let now = 0;
const Date = {now: () => now};
const Qt = {callLater: () => {}};
let scenePlans = {}, sceneSchedules = {}, sceneTimes = {}, effectTimes = {};
let impulses = [], schedulerBusy = false, armedSceneDue = 0;
const sceneTimer = {running: false, interval: 0,
    restart() {this.running = true}, stop() {this.running = false}};
const controller = {syncSceneSchedules: () => syncSceneSchedules()};
function check(value, message) {if (!value) throw new Error(message)}
function tick(at) {now = at; sceneTimer.running = false; processSceneTick()}
""" + functions + r"""

scenePlans = {plasma: {base: true, effects: false, kind: 'ascii-preset',
    source: 'plasma', interval: 60000}};
syncSceneSchedules();
check(sceneTimer.interval === 60000, 'one-minute timer arm');
check(sceneSchedules.plasma.baseDue === 60000, 'one-minute deadline');
tick(60000);
check(sceneTimes.plasma === 100, 'one bounded simulation step');
check(sceneSchedules.plasma.baseDue === 120000, 'next one-minute deadline');
scenePlans = {};
syncSceneSchedules();
check(!sceneTimer.running, 'paused timer stopped');
now = 180000;
scenePlans = {plasma: {base: true, effects: false, kind: 'ascii-preset',
    source: 'plasma', interval: 60000}};
syncSceneSchedules();
check(sceneTimes.plasma === 100, 'pause holds scene time');
check(sceneSchedules.plasma.baseDue === 240000, 'resume skips wall-time catchup');
scenePlans.plasma.effects = true;
syncSceneSchedules();
check(sceneSchedules.plasma.effectDue === 180100, 'effect gets own short deadline');
tick(180100);
check(sceneTimes.plasma === 100 && effectTimes.plasma === 100,
      'effect tick leaves base clock unchanged');
scenePlans.plasma.effects = false;
syncSceneSchedules();
check(sceneSchedules.plasma.baseDue === 240000 && sceneTimer.interval >= 59000,
      'effect expiry restores distant base deadline');

const loop = {frames: [{duration_ms: 120}, {duration_ms: 370}]};
now = 0; scenePlans = {loop: {base: true, effects: false,
    kind: 'ascii-file', source: 'loop', interval: 0, loop}};
syncSceneSchedules();
check(sceneSchedules.loop.baseDue === 120, 'source-timed first loop frame');
tick(120);
check(sceneTimes.loop === 120 && sceneSchedules.loop.baseDue === 490,
      'source-timed second loop frame');
tick(490);
check(sceneTimes.loop === 490 && sceneSchedules.loop.baseDue === 610,
      'source-timed loop wrap');
scenePlans.loop = {base: true, effects: false, kind: 'ascii-file',
    source: 'loop-with-override', interval: 60000, loop};
syncSceneSchedules();
tick(60490);
check(sceneTimes.loop === 120 && sceneSchedules.loop.frameIndex === 1,
      'slow loop advances exactly one source frame');

now = 0; scenePlans = {gif: {base: true, effects: false, kind: 'gif',
    source: 'gif', interval: 60000, gifCount: 3, gifDuration: 900}};
syncSceneSchedules();
tick(60000);
check(sceneTimes.gif === 450, 'GIF source frame one center');
tick(120000);
check(sceneTimes.gif === 750, 'GIF source frame two center');
tick(180000);
check(sceneTimes.gif === 1050, 'GIF source frame zero on wrap with monotonic clock');
console.log('SCHEDULER RESULT 17 passed 0 failed');
"""
        result = subprocess.run(["node", "-"], input=script, text=True,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=5)
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("SCHEDULER RESULT 17 passed 0 failed", result.stdout)


if __name__ == "__main__":
    unittest.main()
