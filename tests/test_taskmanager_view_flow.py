"""Navigating to Network or GPU in an open Task Manager makes the real sampler measure the Top apps
and Top GPU processes. A scratch copy of the app (a test-only IpcHandler reads app.sys and app.page
back) runs on a private offscreen Quickshell, with its own runtime and config folders, no display,
Wayland, Hyprland or session bus, and the REAL sampler.py (it reads /proc, read-only).

The bug this guards: sendView() ran from onPageChanged, before isPerf followed the page, so
Apps -> Network told the sampler {page: performance} with no `sub`; the sampler never built
sys.top_net (or top_gpu) and the card stayed away. Opening on the page directly worked.

    python3 -m unittest tests.test_taskmanager_view_flow -v
Skipped without Quickshell.
"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'home/.local/lib/goose-taskmanager'
KIT = ROOT / 'home/.local/lib/goose-style'
QUICKSHELL = '/usr/bin/quickshell'

# Test-only: what the page holds, as JSON. Appended to the scratch copy's main.qml, never to the repo's.
PROBE = '''
    IpcHandler {
        target: "probe"
        // Qt 6.12 hands a list out of a property var as its list type, which Array.isArray refuses.
        function isList(v): bool {
            return !!v && typeof v === "object" && typeof v.length === "number";
        }
        function sys(): string {
            const s = app.sys;
            return JSON.stringify({page: app.page, loaded: app.loaded,
                                   top_net: !!s && isList(s.top_net), top_gpu: !!s && isList(s.top_gpu)});
        }
    }
}
'''


@unittest.skipUnless(os.access(QUICKSHELL, os.X_OK), 'needs quickshell')
class OpenWindowNavigation(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.work = Path(tempfile.mkdtemp(prefix='tm-view-'))
        cls.runtime = Path(tempfile.mkdtemp(prefix='tm-rt-', dir='/tmp'))   # socket paths stay under 108 bytes
        os.chmod(cls.runtime, 0o700)
        app = cls.work / 'app'
        app.mkdir()
        for path in APP.iterdir():
            if path.is_file() and path.suffix in ('.qml', '.js', '.py'):
                shutil.copy(path, app / path.name)
        (app / 'style').symlink_to(KIT)
        main = (app / 'main.qml').read_text().rstrip()
        assert main.endswith('}')
        (app / 'main.qml').write_text(main[:-1] + PROBE)
        home = cls.work / 'home'
        cls.env = {'PATH': '/usr/bin:/bin', 'HOME': str(home), 'LANG': 'C.UTF-8', 'XDG_RUNTIME_DIR': str(cls.runtime),
                   'XDG_CONFIG_HOME': str(home / 'config'), 'XDG_CACHE_HOME': str(home / 'cache'),
                   'XDG_DATA_HOME': str(home / 'data'), 'XDG_STATE_HOME': str(home / 'state'), 'NO_AT_BRIDGE': '1',
                   'QT_QPA_PLATFORM': 'offscreen', 'QT_QUICK_BACKEND': 'software', 'QS_DISABLE_CRASH_HANDLER': '1',
                   'GOOSE_TASKMANAGER_PAGE': 'apps'}
        cls.log = (cls.work / 'quickshell.log').open('w')
        cls.proc = subprocess.Popen([QUICKSHELL, '--path', str(app / 'main.qml')], env=cls.env, stdout=cls.log,
                                    stderr=cls.log, stdin=subprocess.DEVNULL, start_new_session=True)

    @classmethod
    def tearDownClass(cls):
        cls.proc.terminate()        # our own child, by pid
        try:
            cls.proc.wait(5)
        except subprocess.TimeoutExpired:
            cls.proc.kill()
            cls.proc.wait()
        cls.log.close()
        shutil.rmtree(cls.work, True)
        shutil.rmtree(cls.runtime, True)

    def ipc(self, target, function, *args):
        result = subprocess.run([QUICKSHELL, 'ipc', '--pid', str(self.proc.pid), 'call', target, '--', function, *args],
                                env=self.env, capture_output=True, text=True, timeout=10)
        return (result.stdout + result.stderr).strip()

    def probe(self):
        try:
            return json.loads(self.ipc('probe', 'sys'))
        except ValueError:
            return None

    def wait_for(self, check, seconds=12):
        end = time.monotonic() + seconds
        state = None
        while time.monotonic() < end:
            state = self.probe()
            if state and check(state):
                return state
            time.sleep(0.25)
        return state

    def go(self, page):
        self.assertTrue(self.ipc('taskmanager', 'show', page).startswith('ok'), page)

    def test_top_lists_arrive_after_navigating_not_only_after_opening_there(self):
        first = self.wait_for(lambda s: s['loaded'], 20)
        self.assertTrue(first and first['loaded'], 'the first sample arrives (quickshell.log: %s)'
                        % (self.work / 'quickshell.log'))
        # Apps -> Startup -> Services -> Network: the sampler's view must carry the sub page.
        for page in ('startup', 'services', 'network'):
            self.go(page)
        state = self.wait_for(lambda s: s['top_net'])
        self.assertEqual(state['page'], 'perf:network')
        self.assertTrue(state['top_net'], 'sys.top_net arrives after navigating to Network: %s' % state)
        # Network -> GPU (a sub page to a sub page), then Apps -> Network again.
        self.go('gpu')
        state = self.wait_for(lambda s: s['top_gpu'])
        self.assertTrue(state['top_gpu'], 'sys.top_gpu arrives after navigating to GPU: %s' % state)
        self.go('apps')
        self.go('network')
        state = self.wait_for(lambda s: s['top_net'] and s['page'] == 'perf:network')
        self.assertTrue(state['top_net'], 'and again from Apps: %s' % state)


if __name__ == '__main__':
    unittest.main()
