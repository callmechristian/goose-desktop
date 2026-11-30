"""goose-deploy's restart planning and its restart flow, against a simulated Quickshell and
Hyprland: no real process is started, stopped or asked anything (every subprocess goes through
deploy.run and every signal through os.kill, which the tests replace; the simulated pids are above
Linux's pid limit, so none can name a real process; deploy.sleep advances a fake clock).

    python3 -m unittest discover -s tests          # from the repo root
    GOOSE_DEPLOY_UNDER_TEST=/path/to/deploy.py python3 -m unittest tests.test_deploy_restart
"""
import contextlib
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import re
import signal
import sys
import tempfile
import unittest
from unittest import mock

DEPLOY = Path(os.environ.get('GOOSE_DEPLOY_UNDER_TEST') or Path(__file__).resolve().parents[1] / 'deploy.py')


def load():
    spec = importlib.util.spec_from_file_location('goose_deploy_under_test', DEPLOY)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


deploy = load()
P = Path
SHELL_QML = P('.config/quickshell/NotificationCenter.qml')
SHELL_JS = P('.config/quickshell/PanelVisibility.js')
KIT_QML = P('.local/lib/goose-style/GooseRowGroup.qml')
KIT_NEW = P('.local/lib/goose-style/GooseChoice.qml')
KIT_JS = P('.local/lib/goose-style/GooseStyle.js')
KIT_QSB = P('.local/lib/goose-style/shaders/voice_orb.frag.qsb')
KIT_DOC = P('.local/lib/goose-style/DESIGN.md')
KIT_GALLERY = P('.local/lib/goose-style/gallery/ContainersGallery.qml')
MOTION_QMLDIR = P('.local/lib/goose-motion/qmldir')
NOTIFY_QML = P('.local/lib/goose-notify/notify.qml')
NOTIFY_CARD = P('.local/lib/goose-notify/NotificationCard.qml')
NOTIFY_JS = P('.local/lib/goose-notify/History.js')
NOTIFY_STYLE_LINK = P('.local/lib/goose-notify/style')
VIEWER_QML = P('.local/lib/goose-viewer/shell.qml')
VIEWER_NEW = P('.local/lib/goose-viewer/Toolbar.qml')
VIEWER_JS = P('.local/lib/goose-viewer/Logic.js')
VIEWER_STYLE_LINK = P('.local/lib/goose-viewer/style')
VIEWER_HELPER = P('.local/bin/goose-view')
NOTIFY_UNIT = P('.config/systemd/user/goose-notify.service')
NOTIFY_ACTIVATION = P('.local/share/dbus-1/services/fr.emersion.mako.service')
SCRIPT = P('.local/bin/desktop-notifications')
WALLPAPER = P('.config/xhr1s-backgrounds/qml')


class PlanTest(unittest.TestCase):
    def test_content_only_shell_change_reloads(self):
        steps = deploy.plan([SHELL_QML])
        self.assertEqual(steps['shell'], 'reload')
        self.assertFalse(steps['agent'])
        self.assertEqual(steps['reasons'], [])
        self.assertFalse(steps['notify'])
        self.assertFalse(steps['systemd'])

    def test_new_shell_qml_restarts(self):
        new = P('.config/quickshell/NotificationRow.qml')
        steps = deploy.plan([SHELL_QML, new], {new})
        self.assertEqual(steps['shell'], 'restart')
        self.assertIn('new QML NotificationRow.qml', steps['reasons'])
        self.assertFalse(steps['agent'])

    def test_new_kit_qml_restarts_shell_and_agent(self):
        steps = deploy.plan([KIT_NEW, SHELL_QML], {KIT_NEW})
        self.assertEqual(steps['shell'], 'restart')
        self.assertTrue(steps['agent'])
        self.assertEqual(steps['libraries'], ['goose-style'])
        self.assertEqual(steps['reasons'], ['new QML GooseChoice.qml', 'goose-style changed'])

    def test_changed_kit_files_restart(self):
        for rel in (KIT_QML, KIT_JS, KIT_QSB):
            with self.subTest(rel=str(rel)):
                steps = deploy.plan([rel])
                self.assertEqual(steps['shell'], 'restart')
                self.assertTrue(steps['agent'])

    def test_motion_qmldir_restarts(self):
        steps = deploy.plan([MOTION_QMLDIR])
        self.assertEqual(steps['shell'], 'restart')
        self.assertEqual(steps['libraries'], ['goose-motion'])

    def test_shell_js_restarts_without_the_agent(self):
        steps = deploy.plan([SHELL_JS])
        self.assertEqual(steps['shell'], 'restart')
        self.assertEqual(steps['reasons'], ['PanelVisibility.js changed'])
        self.assertFalse(steps['agent'])

    def test_programs_the_shell_keeps_running_make_it_reload(self):
        # the dock's background-apps helper and the power watcher start once with the shell: only a
        # reload starts the new files
        for rel in (P('.local/bin/desktop-background-apps'), P('.local/bin/desktop-power'),
                    P('.local/lib/goose-taskmanager/sampler.py'), P('.local/lib/goose-taskmanager/background.py')):
            for created in (set(), {rel}):
                with self.subTest(rel=str(rel), created=bool(created)):
                    steps = deploy.plan([rel], created)
                    self.assertEqual(steps['shell'], 'reload')
                    self.assertEqual(steps['reasons'], [])
                    self.assertFalse(steps['agent'])
        # what the Task Manager alone loads, and scripts that are only launched, leave the shell alone
        for rel in (P('.local/lib/goose-taskmanager/startup.py'), P('.local/lib/goose-taskmanager/details.py'),
                    P('.local/bin/desktop-taskmanager'), SCRIPT):
            with self.subTest(rel=str(rel)):
                self.assertIsNone(deploy.plan([rel])['shell'])
        self.assertEqual(deploy.plan([P('.local/lib/goose-taskmanager/background.py')])['taskmanager'], 'restart')  # as before

    def test_galleries_docs_and_tools_load_nowhere(self):
        for written, created in (([KIT_GALLERY], set()), ([KIT_GALLERY], {KIT_GALLERY}),
                                 ([KIT_DOC], set()), ([SCRIPT], set()), ([NOTIFY_STYLE_LINK], set())):
            with self.subTest(written=[str(rel) for rel in written]):
                steps = deploy.plan(written, created)
                self.assertIsNone(steps['shell'])
                self.assertFalse(steps['agent'])
                self.assertEqual(steps['libraries'], [])

    def test_doc_beside_shell_qml_still_only_reloads(self):
        self.assertEqual(deploy.plan([KIT_DOC, SHELL_QML])['shell'], 'reload')

    def test_goose_notify_restarts_on_its_files_or_the_kit(self):
        for written in ([NOTIFY_QML], [NOTIFY_CARD], [NOTIFY_JS], [KIT_QML], [KIT_JS], [NOTIFY_QML, SHELL_QML]):
            with self.subTest(written=[str(rel) for rel in written]):
                self.assertTrue(deploy.plan(written)['notify'])
        for written in ([KIT_DOC], [KIT_GALLERY], [SHELL_QML], [SCRIPT], [NOTIFY_STYLE_LINK], [NOTIFY_UNIT]):
            with self.subTest(written=[str(rel) for rel in written]):
                self.assertFalse(deploy.plan(written)['notify'])

    def test_the_image_viewer_restarts_on_its_files_or_the_kit(self):
        for written in ([VIEWER_QML], [VIEWER_JS], [VIEWER_NEW], [KIT_QML], [KIT_JS], [VIEWER_QML, SHELL_QML]):
            with self.subTest(written=[str(rel) for rel in written]):
                self.assertTrue(deploy.plan(written)['viewer'])
        for written in ([KIT_DOC], [KIT_GALLERY], [SHELL_QML], [VIEWER_STYLE_LINK], [VIEWER_HELPER], [NOTIFY_QML]):
            with self.subTest(written=[str(rel) for rel in written]):
                self.assertFalse(deploy.plan(written)['viewer'])

    def test_a_changed_user_unit_asks_systemd_to_reread_them(self):
        for written in ([NOTIFY_UNIT], [P('.config/systemd/user/goose-notes.service')],
                        [P('.config/systemd/user/graphical-session.target.wants/goose-notes.service')],
                        [P('.config/systemd/user/thunar.service.d/limits.conf')]):
            with self.subTest(written=[str(rel) for rel in written]):
                self.assertTrue(deploy.plan(written)['systemd'])
        self.assertFalse(deploy.plan([NOTIFY_ACTIVATION, SHELL_QML])['systemd'])

    def test_the_unit_is_written_before_the_activation_file_that_names_it(self):
        order = sorted([NOTIFY_ACTIVATION, NOTIFY_UNIT, P('.local/bin/desktop-notifications')], key=deploy.write_order)
        self.assertLess(order.index(NOTIFY_UNIT), order.index(NOTIFY_ACTIVATION))
        order = sorted([SHELL_QML, NOTIFY_ACTIVATION, KIT_QML], key=deploy.write_order)
        self.assertEqual(order[0], KIT_QML)
        self.assertEqual(order[-1], SHELL_QML)

    def test_a_service_whose_program_changed_is_restarted(self):
        self.assertEqual(deploy.plan([P('.local/bin/desktop-presentation')])['services'], ['xhr1s-presentation.service'])
        self.assertEqual(deploy.plan([P('.local/lib/goose-present/worker.py')])['services'], ['goose-present.service'])
        self.assertEqual(deploy.plan([SCRIPT, SHELL_QML])['services'], [])

    def test_launcher_and_kit_files_restart_the_resident_launcher(self):
        for rel in (P('.local/lib/goose-launcher/Launcher.qml'), P('.local/lib/goose-launcher/Search.js'),
                    P('.local/lib/goose-launcher/resident.qml'), KIT_QML, KIT_JS):
            with self.subTest(rel=str(rel)):
                self.assertTrue(deploy.plan([rel])['launcher'])
        for rel in (SHELL_QML, KIT_DOC, P('.local/lib/goose-launcher/README.md'), WALLPAPER / 'AsciiScene.qml'):
            with self.subTest(rel=str(rel)):
                self.assertFalse(deploy.plan([rel])['launcher'])

    def test_wallpaper_files_restart_the_wallpaper_only(self):
        for rel in (WALLPAPER / 'WallpaperOutput.qml', WALLPAPER / 'AsciiEngine.js',
                    P('.config/xhr1s-backgrounds/native/Goose/Ascii/libgooseasciiplugin.so'),
                    P('.config/xhr1s-backgrounds/native/Goose/Gif/qmldir'),
                    P('.local/share/xhr1s-backgrounds/background_runtime.py')):
            with self.subTest(rel=str(rel)):
                steps = deploy.plan([rel], {rel})
                self.assertTrue(steps['wallpaper'])
                self.assertIsNone(steps['shell'])
                self.assertFalse(steps['agent'])
        # The picker, the CLI and the launcher load their files on each start; docs load nowhere.
        for rel in (P('.config/xhr1s-backgrounds/picker/PickerView.qml'), P('.local/share/xhr1s-backgrounds/backgroundctl.py'),
                    P('.local/bin/desktop-background-start'), WALLPAPER / 'README.md', SHELL_QML, KIT_QML):
            with self.subTest(rel=str(rel)):
                self.assertFalse(deploy.plan([rel])['wallpaper'])


def shell_id(config):
    """Quickshell's shell id of a config file: the md5 of its path."""
    return hashlib.md5(str(config).encode()).hexdigest()


def config_of(path):
    """The QML file Quickshell runs for `path`: a folder runs its shell.qml."""
    return str(Path(path) / 'shell.qml') if Path(path).is_dir() else str(path)


class World:
    """A simulated session: Quickshell instances (each a process running one config file),
    Hyprland.

    Every deploy.run call is answered from this state and recorded in `calls`, and so is every
    os.kill (patched in deploy), as ['os.kill', pid, signal name]; deploy.sleep is one clock tick,
    which lets scheduled events (an instance exiting, a launched one becoming ready) happen.

    It answers as Quickshell 0.3.1 did live: `list --all --json` lists every instance with its
    config_path, and `ipc --pid` reaches exactly that instance. Quickshell's lookup by path
    (`list --path`, `ipc --path`) goes through its by-path index, which `misfile` points at another
    config's instances, as the live index pointed ~/.config/quickshell at the wallpaper. Its
    graceful exit (`quickshell kill`) crashes in Qt's shortcut teardown, and the crash handler
    relaunches the default config in the same process; SIGKILL ends the process and nothing
    relaunches it. Pids start above Linux's pid limit (2**22), so a signal that ever got past the
    patch could reach no real process."""

    FIRST_PID = 4_200_000

    def __init__(self):
        self.next_pid = self.FIRST_PID
        self.instances = {}             # pid -> {config, id, launched, targets, ready_at, unlisted_at, gone_at}
        self.by_path = {}               # config file -> the shell id its by-path entry points at (else its own)
        self.clock = 0
        self.calls = []
        self.hyprland = True            # hyprctl reaches a compositor
        self.can_exec = True            # its Lua API has hl.dispatch and hl.dsp.exec_cmd
        self.eval_ok = True             # a launch's dispatch reports ok
        self.launches = []              # behaviour of successive launches: 'ok' | 'broken' | 'none'
        self.started = []               # pids of the instances Hyprland started, in order
        self.alive_at_launch = []       # SIGKILLed pids whose process still existed at a launch
        self.relaunched = []            # pids the crash handler relaunched (the default config) in place
        self.reloaded = []              # pids that ran `shell reload`
        self.reap_ticks = 0             # how long a killed process outlives its listing (not yet reaped)
        self.agent_state = {'visible': False, 'popout': False}
        self.kill_stuck = set()         # pids that no signal ends (stuck in the kernel)
        self.busy = []                  # what deploy.busy() reports
        self.service_restart = (0, '')  # what `systemctl --user try-restart` answers
        self.daemon_reload = (0, '')    # ... and `systemctl --user daemon-reload`
        self.shell_check = (True, [])   # deploy.preflight's verdict for the shell's files
        self.agent_check = (True, [])   # ... and for the agent UI's
        self.checked = []               # which preflights ran: 'shell' | 'agent' | 'wallpaper'
        self.wallpaper_check = (True, [])   # ... and for the wallpaper's
        self.preflight_imports = {}     # which: the import paths its preflight was given
        self.wallpaper_start = 'ok'     # desktop-background-start --replace: 'ok' | 'fails'
        self.clients = []               # what `hyprctl clients -j` answers
        self.clients_ok = True          # ... and whether Hyprland answers it
        self.tm_check = (True, [])      # deploy.preflight's verdict for the Task Manager's files
        self.launched_in = []           # the workspace rule of each launch, in order (None: no rule)

    @property
    def shell_config(self):
        return str(deploy.HOME / deploy.SHELL / 'shell.qml')

    @property
    def agent_config(self):
        return str(deploy.AGENT_UI)

    @property
    def launcher_config(self):
        return str(deploy.LAUNCHER)

    @property
    def wallpaper_config(self):
        return str(deploy.HOME / WALLPAPER / 'shell.qml')

    @property
    def notify_config(self):
        return str(deploy.NOTIFY)

    @property
    def viewer_config(self):
        return config_of(deploy.VIEWER)

    @property
    def taskmanager_config(self):
        return str(deploy.TASKMANAGER)

    def window(self, pid, workspace=2, focused=False, cls='goose-taskmanager'):
        """A Hyprland client of process `pid` (the Task Manager's window by default)."""
        self.clients.append({'class': cls, 'pid': pid, 'workspace': {'id': workspace, 'name': str(workspace)},
                             'focusHistoryID': 0 if focused else 3, 'mapped': True})

    def preflight(self, files, imports=()):
        which = ('agent' if any('goose-agent' in str(path) for path in files)
                 else 'wallpaper' if any('xhr1s-backgrounds' in str(path) for path in files)
                 else 'taskmanager' if any('goose-taskmanager' in str(path) for path in files) else 'shell')
        self.checked.append(which)
        self.preflight_imports[which] = [str(path) for path in imports]
        return {'agent': self.agent_check, 'wallpaper': self.wallpaper_check,
                'taskmanager': self.tm_check}.get(which, self.shell_check)

    def add(self, config, targets, ready=True):
        """A running instance of the QML file `config`; its pid."""
        pid = self.next_pid
        self.next_pid += 1
        self.instances[pid] = {'config': str(config), 'id': f'id{pid}', 'launched': self.clock, 'targets': set(targets),
                               'ready_at': self.clock if ready else None, 'unlisted_at': None, 'gone_at': None}
        return pid

    def alive(self, pid):
        """Its process exists (killed but not yet reaped counts)."""
        info = self.instances.get(pid)
        return info is not None and (info['gone_at'] is None or self.clock < info['gone_at'])

    def listed(self, pid):
        """Quickshell lists it: its process runs and holds the instance lock."""
        return self.alive(pid) and (self.instances[pid]['unlisted_at'] is None or self.clock < self.instances[pid]['unlisted_at'])

    def running(self, config):
        """The listed pids running the QML file `config`, oldest first."""
        return [pid for pid, info in self.instances.items() if self.listed(pid) and info['config'] == str(config)]

    def killed(self):
        """The pids deploy sent SIGKILL, in order."""
        return [int(call[1]) for call in self.calls if call[0] == 'os.kill' and call[2] == 'SIGKILL']

    def misfile(self, config, under):
        """Point the by-path entry of the config file `under` at the instances of `config`."""
        self.by_path[str(under)] = shell_id(config)

    def by_path_lookup(self, path):
        """(config file, pids) that Quickshell's lookup by path (`--path`) finds for `path`."""
        config = config_of(path)
        wanted = self.by_path.get(config, shell_id(config))
        return config, [pid for pid, info in self.instances.items() if self.listed(pid) and shell_id(info['config']) == wanted]

    def listing(self, pids):
        return json.dumps([{'config_path': self.instances[pid]['config'], 'id': self.instances[pid]['id'],
                            'launch_time': '2026-10-02T20:40:%02d' % (self.instances[pid]['launched'] % 60), 'pid': pid,
                            'shell_id': shell_id(self.instances[pid]['config'])} for pid in pids], indent=4)

    def tick(self, seconds):
        self.clock += 1

    def kill(self, pid, sig):
        """os.kill: signal 0 only checks the process; SIGKILL ends it at the next tick (its lock
        goes with it, the process once reaped), and nothing relaunches it."""
        assert pid > 0 and sig in (0, signal.SIGKILL), f'os.kill({pid}, {sig}) must never be sent'
        self.calls.append(['os.kill', str(pid), signal.Signals(sig).name if sig else '0'])
        if not self.alive(pid):
            raise ProcessLookupError(3, 'No such process')
        if sig == signal.SIGKILL and pid not in self.kill_stuck:
            self.instances[pid]['unlisted_at'] = self.clock + 1
            self.instances[pid]['gone_at'] = self.clock + 1 + self.reap_ticks

    def ipc(self, pid, request):
        """`quickshell ipc` to the instance `pid`: `show`, or `call TARGET FUNCTION`."""
        if not self.listed(pid):
            return 255, f'No instance found for pid {pid}'
        info = self.instances[pid]
        ready = info['ready_at'] is not None and self.clock >= info['ready_at']
        if request == ['show']:
            return 0, '\n'.join(f'target {t}\n  function x(): void' for t in sorted(info['targets'])) if ready else ''
        if request[0] == 'call' and (not ready or request[1] not in info['targets']):
            return 0, 'Target not found.'
        if request == ['call', 'shell', 'reload']:
            self.reloaded.append(pid)
            return 0, ''
        if request == ['call', 'agent', 'state']:
            return 0, 'Function not found.' if self.agent_state is None else json.dumps(self.agent_state)
        raise AssertionError(f'unexpected ipc to {pid}: {request}')

    def run(self, argv, timeout=5):
        argv = [str(a) for a in argv]
        self.calls.append(argv)
        qs = deploy.QUICKSHELL
        if argv[:2] == [qs, 'list'] and '--all' in argv:
            pids = [pid for pid in self.instances if self.listed(pid)]
            return 0, self.listing(pids) if pids else 'No running instances.'
        if argv[:2] == [qs, 'list'] and '--path' in argv:
            config, pids = self.by_path_lookup(argv[argv.index('--path') + 1])
            if not pids:
                return 0, f'No running instances for "{config}"\nUse --all to list all instances.'
            return 0, self.listing(pids)
        if argv[:3] == [qs, 'ipc', '--pid']:
            return self.ipc(int(argv[3]), argv[4:])
        if argv[:3] == [qs, 'ipc', '--path']:
            config, pids = self.by_path_lookup(argv[3])
            if not pids:
                return 255, f'No running instances for "{config}"'
            return self.ipc(pids[0], [arg for arg in argv[4:] if arg != '--any-display'])
        if argv[:2] == [qs, 'kill']:
            # The graceful exit: Qt crashes tearing down a QShortcut, and Quickshell's crash handler
            # relaunches the default config in the same process.
            pid = int(argv[argv.index('--pid') + 1])
            if self.listed(pid) and pid not in self.kill_stuck:
                self.instances[pid].update(config=self.shell_config, id=f'id{pid}r', launched=self.clock,
                                           targets={'shell'})
                self.relaunched.append(pid)
            return 0, f'Killed id{pid}'
        if argv == [deploy.HYPRCTL, 'clients', '-j']:
            return (0, json.dumps(self.clients)) if self.clients_ok else (1, 'HYPRLAND_INSTANCE_SIGNATURE not set!')
        if argv[:2] == [deploy.HYPRCTL, 'eval'] and not self.hyprland:
            return 1, 'HYPRLAND_INSTANCE_SIGNATURE not set! (is hyprland running?)'
        if argv[:2] == [deploy.HYPRCTL, 'eval'] and argv[2] == deploy.HYPR_CAN_EXEC:
            # As Hyprland answers: exactly "ok", or the assert's error and a non-zero status.
            return (0, 'ok') if self.can_exec else (7, 'error: [string "assert(type(hl) == ..."]:1: '
                                                        'hl.dispatch(hl.dsp.exec_cmd(...)) is unavailable')
        if argv[:2] == [deploy.HYPRCTL, 'eval']:
            assert 'hl.dsp.exec_cmd(' in argv[2] and 'r.ok == true' in argv[2], argv[2]
            if not self.eval_ok:
                return 7, 'error: [string "local r = hl.dispatch(..."]:1: Hyprland did not start it'
            self.alive_at_launch += [pid for pid in self.killed() if self.alive(pid)]
            behaviour = self.launches.pop(0) if self.launches else 'ok'
            if behaviour != 'none':
                match = re.search(r'exec_cmd\("((?:[^"\\]|\\.)*)"(?:, \{workspace="(\d+) silent"\})?\)', argv[2])
                words = match.group(1).split()
                self.launched_in.append(int(match.group(2)) if match.group(2) else None)
                config = config_of(words[words.index('--path') + 1]) if '--path' in words else self.shell_config
                targets = ({'agent'} if config == self.agent_config else {'launcher'} if config == self.launcher_config
                           else {'notify'} if config == self.notify_config
                           else {'viewer'} if config == self.viewer_config
                           else {'taskmanager'} if config == self.taskmanager_config else {'shell'})
                pid = self.add(config, targets, ready=False)
                self.started.append(pid)
                if behaviour == 'ok':
                    self.instances[pid]['ready_at'] = self.clock + 3
            return 0, 'ok'
        if argv == ['systemctl', '--user', 'daemon-reload']:
            return self.daemon_reload
        if argv[:3] == ['systemctl', '--user', 'try-restart'] and len(argv) == 4:
            return self.service_restart
        if argv == [str(deploy.WALLPAPER_START), '--replace']:
            # The wallpaper's launcher: it stops the confirmed instance and Hyprland starts the new one.
            if self.wallpaper_start != 'ok':
                return 1, 'desktop-background-start: no new wallpaper after 30 s'
            old = self.running(self.wallpaper_config)
            for pid in old:
                self.instances[pid]['unlisted_at'] = self.instances[pid]['gone_at'] = self.clock
            new = self.add(self.wallpaper_config, {'background'})
            return 0, f"desktop-background-start: replaced pid {', '.join(map(str, old))} with pid {new} (through Hyprland)"
        raise AssertionError('unexpected command: ' + ' '.join(argv))

    def commands(self, *heads):
        return [call for call in self.calls if tuple(call[:len(heads)]) == heads]


class RestartTest(unittest.TestCase):
    def setUp(self):
        self.world = World()
        # A private home holding the config files (a folder's config is its shell.qml).
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        home = Path(tmp.name)
        for rel in (deploy.SHELL / 'shell.qml', P('goose-agent/ui/main.qml'), WALLPAPER / 'shell.qml'):
            (home / rel).parent.mkdir(parents=True, exist_ok=True)
            (home / rel).write_text('')
        agent_ui = home / 'goose-agent/ui/main.qml'
        patches = [mock.patch.object(deploy, 'run', self.world.run),
                   mock.patch.object(deploy.os, 'kill', self.world.kill),
                   mock.patch.object(deploy, 'sleep', self.world.tick),
                   mock.patch.object(deploy, 'preflight', self.world.preflight),
                   mock.patch.object(deploy, 'qml_files', lambda root: [P(root) / 'shell.qml']),
                   mock.patch.object(deploy, 'busy', lambda: list(self.world.busy)),
                   mock.patch.object(deploy, 'HOME', home),
                   mock.patch.object(deploy, 'AGENT_UI', agent_ui),
                   mock.patch.object(deploy, 'AGENT_LAUNCH', deploy.AGENT_LAUNCH.replace(str(deploy.AGENT_UI), str(agent_ui)))]
        for patch in patches:
            patch.start()
            self.addCleanup(patch.stop)
        self.shell_path = deploy.HOME / deploy.SHELL
        # As live: the wallpaper runs, and Quickshell's by-path index files it under the shell.
        self.wallpaper = self.world.add(self.world.wallpaper_config, {'background'})
        self.world.misfile(self.world.wallpaper_config, under=self.world.shell_config)

    def refresh(self, steps, no_restart=False, force=False):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            ok = deploy.refresh(steps, no_restart, force)
        self.assertAddressedExactly()
        self.assertUntouched(self.wallpaper)
        return ok, out.getvalue(), err.getvalue()

    def assertAddressedExactly(self):
        """Instances were found in `list --all` and addressed by pid: Quickshell was never asked to
        find one by path, nor to stop one itself (`quickshell kill`)."""
        for call in self.world.commands(deploy.QUICKSHELL):
            self.assertNotIn('--path', call)
            self.assertNotEqual(call[1], 'kill', 'never a graceful exit: it can crash and be relaunched')
        self.assertEqual(self.world.relaunched, [])

    def assertUntouched(self, pid):
        """`pid` still runs and was never signalled nor asked anything."""
        self.assertTrue(self.world.listed(pid))
        self.assertNotIn(str(pid), [call[1] for call in self.world.commands('os.kill')])
        self.assertNotIn(str(pid), [call[3] for call in self.world.commands(deploy.QUICKSHELL, 'ipc', '--pid')])

    def restart_steps(self, agent=False):
        return {'shell': 'restart', 'reasons': ['new QML GooseChoice.qml'], 'agent': agent,
                'libraries': ['goose-style'] if agent else []}

    def launch_evals(self):
        return [call[2] for call in self.world.calls
                if call[:2] == [deploy.HYPRCTL, 'eval'] and call[2] != deploy.HYPR_CAN_EXEC]

    def launched(self):
        """The commands Hyprland was asked to start, in order."""
        out = []
        for code in self.launch_evals():
            match = re.search(r'hl\.dsp\.exec_cmd\("((?:[^"\\]|\\.)*)"\)', code)
            out.append(match.group(1) if match else code)
        return out

    def test_restarts_the_shell_through_hyprland(self):
        old = self.world.add(self.world.shell_config, {'shell', 'feedback'})
        ok, out, err = self.refresh(self.restart_steps())
        self.assertTrue(ok, err)
        self.assertEqual(err, '')
        self.assertEqual(self.launch_evals(), ['local r = hl.dispatch(hl.dsp.exec_cmd("uwsm app -- quickshell --no-duplicate")); '
                                               'assert(type(r) == "table" and r.ok == true, "Hyprland did not start it")'])
        check_at = self.world.calls.index([deploy.HYPRCTL, 'eval', deploy.HYPR_CAN_EXEC])
        kill_at = self.world.calls.index(['os.kill', str(old), 'SIGKILL'])
        eval_at = next(i for i, call in enumerate(self.world.calls) if call[1:2] == ['eval'] and i != check_at)
        self.assertLess(check_at, kill_at, "Hyprland's API is checked before anything is stopped")
        self.assertLess(kill_at, eval_at, 'the old shell must be gone before --no-duplicate starts')
        # The old instance's process had exited before the launch.
        self.assertEqual(self.world.alive_at_launch, [])
        self.assertFalse(self.world.alive(old))
        self.assertIn(f'restarted the desktop shell (pid {self.world.started[0]})', out)
        self.assertEqual(self.world.checked, ['shell'], 'the new files are compiled before the restart')
        self.assertEqual(self.world.reloaded, [], 'no reload IPC on a restart')

    def test_not_running_is_left_alone(self):
        # Only the wallpaper runs, filed under the shell's path by Quickshell's index.
        ok, out, err = self.refresh(self.restart_steps())
        self.assertTrue(ok)
        self.assertIn('not running', out)
        self.assertEqual(self.launch_evals(), [])
        self.assertEqual(self.world.killed(), [])

    def test_without_hyprland_nothing_is_stopped(self):
        shell = self.world.add(self.world.shell_config, {'shell'})
        self.world.hyprland = False
        ok, out, err = self.refresh(self.restart_steps())
        self.assertFalse(ok)
        self.assertEqual(self.world.killed(), [])
        self.assertEqual(self.launch_evals(), [])
        self.assertIn("Hyprland didn't confirm it can start a new desktop shell", err)
        self.assertIn('reloaded the desktop shell', out)            # best effort for the old one
        self.assertEqual(self.world.reloaded, [shell])
        self.assertIn('Super+Ctrl+R', err)
        self.assertIn('`goose-deploy restart`', err)
        self.assertIn('`kill -KILL <pid>`', err)

    def test_a_broken_first_start_is_retried_once(self):
        old = self.world.add(self.world.shell_config, {'shell'})
        self.world.launches = ['broken', 'ok']
        ok, out, err = self.refresh(self.restart_steps())
        self.assertTrue(ok, err)
        self.assertEqual(len(self.launch_evals()), 2)
        self.assertIn('on the second try', out)
        broken = [pid for pid, info in self.world.instances.items() if info['ready_at'] is None]
        self.assertEqual(len(broken), 1)
        self.assertEqual(self.world.killed(), [old, broken[0]])
        self.assertEqual(self.world.alive_at_launch, [])
        self.assertEqual(self.world.running(self.world.shell_config), [self.world.started[1]])

    def test_two_failed_starts_are_reported_loudly(self):
        self.world.add(self.world.shell_config, {'shell'})
        self.world.launches = ['broken', 'broken']
        ok, out, err = self.refresh(self.restart_steps())
        self.assertFalse(ok)
        self.assertEqual(len(self.launch_evals()), 2)
        self.assertIn('!! goose-deploy: the desktop shell did not come back after a restart', err)
        self.assertIn('Super+Ctrl+R', err)
        self.assertIn('quickshell log --id', err)

    def test_hyprland_refusing_the_launch_is_reported(self):
        self.world.add(self.world.shell_config, {'shell'})
        self.world.eval_ok = False
        ok, out, err = self.refresh(self.restart_steps())
        self.assertFalse(ok)
        self.assertIn('Hyprland did not start it', err)
        self.assertIn('may be down', err)

    def test_an_instance_that_will_not_exit_is_not_duplicated(self):
        old = self.world.add(self.world.shell_config, {'shell'})
        self.world.kill_stuck.add(old)
        ok, out, err = self.refresh(self.restart_steps())
        self.assertFalse(ok)
        self.assertEqual(self.world.killed(), [old, old], 'SIGKILLed on each try')
        self.assertEqual(self.launch_evals(), [], 'never launch while the old instance still runs')
        self.assertIn('was not restarted: the old desktop shell did not exit', err)
        self.assertIn('still runs the old files', err)

    def test_no_restart_reloads_and_reminds(self):
        shell = self.world.add(self.world.shell_config, {'shell'})
        self.world.add(self.world.agent_config, {'agent'})
        ok, out, err = self.refresh(self.restart_steps(agent=True), no_restart=True)
        self.assertTrue(ok)
        self.assertEqual(self.world.killed(), [])
        self.assertEqual(self.launch_evals(), [])
        self.assertIn('reloaded the desktop shell', out)
        self.assertEqual(self.world.reloaded, [shell])
        self.assertIn('--no-restart', err)
        self.assertIn('`goose-deploy restart`', err)
        self.assertIn('the agent UI keeps the old kit (--no-restart)', out)
        self.assertIn('`kill -KILL <pid>`', out)

    def test_content_only_change_reloads(self):
        shell = self.world.add(self.world.shell_config, {'shell'})
        steps = {'shell': 'reload', 'reasons': [], 'agent': False, 'libraries': []}
        ok, out, err = self.refresh(steps)
        self.assertTrue(ok)
        self.assertEqual(self.world.commands(deploy.QUICKSHELL, 'ipc'),
                         [[deploy.QUICKSHELL, 'ipc', '--pid', str(shell), 'call', 'shell', 'reload']])
        self.assertEqual(self.world.reloaded, [shell])
        self.assertEqual(self.launch_evals(), [])

    def test_hidden_agent_restarts_after_a_kit_change(self):
        self.world.add(self.world.shell_config, {'shell'})
        agent = self.world.add(self.world.agent_config, {'agent'})
        ok, out, err = self.refresh(self.restart_steps(agent=True))
        self.assertTrue(ok, err)
        self.assertEqual(self.launched()[1], f'uwsm app -- /usr/bin/quickshell --no-duplicate --daemonize --path {deploy.AGENT_UI}')
        self.assertEqual(self.world.checked, ['shell', 'agent'], "the agent UI's files are compiled before its restart")
        self.assertIn(agent, self.world.killed())
        self.assertEqual(self.world.commands(deploy.QUICKSHELL, 'ipc', '--pid', str(agent)),
                         [[deploy.QUICKSHELL, 'ipc', '--pid', str(agent), 'call', 'agent', 'state']])
        self.assertIn('restarted the agent UI', out)
        self.assertIn('Settings, the launcher, Projects and the Task Manager', out)

    def test_open_agent_is_only_reminded(self):
        for state in ({'visible': True, 'popout': False}, {'visible': False, 'popout': True}, None):
            with self.subTest(state=state):
                self.setUp()
                agent = self.world.add(self.world.agent_config, {'agent'})
                self.world.agent_state = state
                ok, out, err = self.refresh({'shell': None, 'reasons': [], 'agent': True, 'libraries': ['goose-style'],})
                self.assertTrue(ok)
                self.assertNotIn(agent, self.world.killed())
                self.assertEqual(self.world.running(self.world.agent_config), [agent])
                self.assertIn('the agent UI keeps the old kit', out)

    def test_agent_not_running_is_left_alone(self):
        ok, out, err = self.refresh({'shell': None, 'reasons': [], 'agent': True, 'libraries': ['goose-style'],})
        self.assertTrue(ok)
        self.assertEqual(self.launch_evals(), [])
        self.assertNotIn('agent UI', out)

    def test_a_changed_user_unit_is_reloaded_not_restarted(self):
        ok, out, err = self.refresh({'shell': None, 'reasons': [], 'agent': False, 'libraries': [], 'systemd': True})
        self.assertTrue(ok)
        self.assertEqual(self.world.commands('systemctl'), [['systemctl', '--user', 'daemon-reload']])
        self.assertIn('reloaded the user systemd units', out)
        self.assertEqual(self.world.killed(), [])
        self.assertEqual(self.launch_evals(), [])

    def test_a_failed_daemon_reload_is_loud_and_leaves_the_rest_to_go_on(self):
        self.world.daemon_reload = (1, 'Failed to connect to bus')
        shell = self.world.add(self.world.shell_config, {'shell'})
        ok, out, err = self.refresh({'shell': 'reload', 'reasons': [], 'agent': False, 'libraries': [], 'systemd': True})
        self.assertFalse(ok)
        self.assertIn('daemon-reload failed', err)
        self.assertEqual(self.world.reloaded, [shell], 'the shell still reloads')

    def test_lua_string_escapes(self):
        self.assertEqual(deploy.lua_string('a "b" \\c'), '"a \\"b\\" \\\\c"')

    # ---- Hyprland must confirm it can start programs, and a launch must report ok.

    def test_missing_exec_api_stops_nothing(self):
        self.world.add(self.world.shell_config, {'shell'})
        self.world.can_exec = False
        ok, out, err = self.refresh(self.restart_steps())
        self.assertFalse(ok)
        self.assertEqual(self.world.killed(), [])
        self.assertEqual(self.launch_evals(), [])
        self.assertIn("Hyprland didn't confirm it can start a new desktop shell", err)

    def test_a_launch_answer_other_than_ok_is_not_accepted(self):
        accepted, answer = None, None
        with mock.patch.object(deploy, 'run', lambda argv, timeout=5: (0, 'ok, but not quite')):
            accepted, answer = deploy.start_with_hyprland('true')
        self.assertFalse(accepted)
        self.assertEqual(answer, 'ok, but not quite')
        with mock.patch.object(deploy, 'run', lambda argv, timeout=5: (0, 'ok')):
            self.assertEqual(deploy.start_with_hyprland('true'), (True, 'ok'))
        with mock.patch.object(deploy, 'run', lambda argv, timeout=5: (0, 'error: nope')):
            self.assertFalse(deploy.hyprland())

    # ---- Preflight: the new files must compile before anything is stopped or reloaded.

    NOTICE = ('~/.config/quickshell/CalendarAgendaContent.qml:301:13: Cannot assign to non-existent '
              'property "notice"')

    def test_files_that_do_not_compile_leave_the_shell_alone(self):
        old = self.world.add(self.world.shell_config, {'shell'})
        self.world.shell_check = (False, [('CalendarAgendaContent.qml', self.NOTICE), ('DesktopDock.qml', self.NOTICE),
                                          ('shell.qml', self.NOTICE)])
        ok, out, err = self.refresh(self.restart_steps())
        self.assertFalse(ok)
        self.assertEqual(self.world.killed(), [])
        self.assertEqual(self.launch_evals(), [])
        self.assertEqual(self.world.reloaded, [], 'no reload of broken files either')
        self.assertTrue(self.world.alive(old))
        self.assertIn("!! goose-deploy: the desktop shell doesn't compile with the deployed files", err)
        self.assertEqual(err.count('Cannot assign to non-existent property "notice"'), 1, 'each cause once')
        self.assertIn('(breaks CalendarAgendaContent.qml, DesktopDock.qml, shell.qml)', err)
        self.assertIn('goose-deploy restart', err)

    def test_files_that_do_not_compile_are_not_reloaded(self):
        self.world.add(self.world.shell_config, {'shell'})
        self.world.shell_check = (False, [('NotificationCenter.qml', '~/x.qml:1:1: Expected token `}`')])
        steps = {'shell': 'reload', 'reasons': [], 'agent': False, 'libraries': []}
        ok, out, err = self.refresh(steps)
        self.assertFalse(ok)
        self.assertEqual(self.world.reloaded, [])
        self.assertIn('Expected token', err)

    def test_a_check_that_cannot_run_goes_ahead(self):
        self.world.add(self.world.shell_config, {'shell'})
        self.world.shell_check = (None, ['Quickshell stopped before the check finished (no answer)'])
        ok, out, err = self.refresh(self.restart_steps())
        self.assertTrue(ok, err)
        self.assertIn("couldn't check the desktop shell files first", out)
        self.assertIn('restarted the desktop shell (pid', out)

    def test_an_agent_ui_that_does_not_compile_keeps_running(self):
        self.world.add(self.world.shell_config, {'shell'})
        agent = self.world.add(self.world.agent_config, {'agent'})
        self.world.agent_check = (False, [('ChatView.qml', '~/goose-agent/ui/ChatView.qml:9:5: GooseThing is not a type')])
        ok, out, err = self.refresh(self.restart_steps(agent=True))
        self.assertFalse(ok)
        self.assertNotIn(agent, self.world.killed())
        self.assertTrue(self.world.listed(agent))
        self.assertEqual(len(self.launch_evals()), 1, 'only the shell was started')
        self.assertIn("the agent UI doesn't compile with the deployed files", err)
        self.assertIn('`kill -KILL <pid>`', err)
        self.assertIn('restarted the desktop shell', out)

    # ---- A restart waits while the dock shows something live.

    def test_a_busy_session_defers_the_restart(self):
        old = self.world.add(self.world.shell_config, {'shell'})
        self.world.busy = ['dictation is running', 'live talk is on']
        ok, out, err = self.refresh(self.restart_steps())
        self.assertFalse(ok)
        self.assertTrue(self.world.alive(old))
        self.assertEqual(self.world.killed(), [])
        self.assertEqual(self.launch_evals(), [])
        self.assertIn('not restarted while dictation is running and live talk is on', err)
        self.assertIn('`goose-deploy restart`', err)

    def test_force_restarts_a_busy_session(self):
        self.world.add(self.world.shell_config, {'shell'})
        self.world.busy = ['a screen recording is running']
        ok, out, err = self.refresh(self.restart_steps(), force=True)
        self.assertTrue(ok, err)
        self.assertIn('restarted the desktop shell (pid', out)

    def test_busy_never_blocks_a_reload(self):
        shell = self.world.add(self.world.shell_config, {'shell'})
        self.world.busy = ['live talk is on']
        steps = {'shell': 'reload', 'reasons': [], 'agent': False, 'libraries': []}
        ok, out, err = self.refresh(steps)
        self.assertTrue(ok)
        self.assertIn('reloaded the desktop shell', out)
        self.assertEqual(self.world.reloaded, [shell])

    def test_a_service_whose_program_changed_restarts_if_it_runs(self):
        steps = {'shell': None, 'reasons': [], 'agent': False, 'libraries': [],
                 'services': ['xhr1s-presentation.service']}
        ok, out, err = self.refresh(steps)
        self.assertTrue(ok)
        self.assertEqual(self.world.commands('systemctl'), [['systemctl', '--user', 'try-restart', 'xhr1s-presentation.service']])
        self.assertIn('restarted xhr1s-presentation.service if it was running', out)
        self.world.calls.clear()
        ok, out, err = self.refresh(steps, no_restart=True)
        self.assertEqual((ok, self.world.commands('systemctl')), (True, []))
        self.assertIn('systemctl --user try-restart xhr1s-presentation.service', out)
        self.world.service_restart = (1, 'Job for xhr1s-presentation.service failed.')
        ok, out, err = self.refresh(steps)
        self.assertFalse(ok)
        self.assertIn('!! goose-deploy: xhr1s-presentation.service did not restart (Job for xhr1s-presentation.service failed.)', err)

    def test_a_service_is_not_restarted_while_the_session_is_busy(self):
        steps = {'shell': None, 'reasons': [], 'agent': False, 'libraries': [],
                 'services': ['xhr1s-presentation.service']}
        self.world.busy = ['a presentation is running']
        ok, out, err = self.refresh(steps)
        self.assertFalse(ok)
        self.assertEqual(self.world.commands('systemctl'), [])
        self.assertIn('xhr1s-presentation.service was not restarted while a presentation is running', err)
        ok, out, err = self.refresh(steps, force=True)
        self.assertTrue(ok, err)
        self.assertEqual(self.world.commands('systemctl'), [['systemctl', '--user', 'try-restart', 'xhr1s-presentation.service']])

    # ---- Instances are found by their exact config file and addressed by pid (a, c), and a
    # restart hard-kills: nothing relaunches the old instance (b).

    def test_a_wallpaper_listed_under_the_shell_path_is_never_stopped_or_addressed(self):
        shell = self.world.add(self.world.shell_config, {'shell'})
        agent = self.world.add(self.world.agent_config, {'agent'})
        # The trap, as live: Quickshell's lookup by path finds only the wallpaper for the shell.
        self.assertEqual(self.world.by_path_lookup(self.shell_path)[1], [self.wallpaper])
        self.assertEqual(deploy.instances(self.shell_path), [(shell, f'id{shell}')])
        ok, out, err = self.refresh(self.restart_steps(agent=True))     # checks the wallpaper too
        self.assertTrue(ok, err)
        self.assertEqual(self.world.killed(), [shell, agent])
        self.assertEqual(self.world.running(self.world.wallpaper_config), [self.wallpaper])
        self.assertEqual(self.world.running(self.world.shell_config), [self.world.started[0]])
        self.assertEqual(self.world.running(self.world.agent_config), [self.world.started[1]])

    def test_a_killed_shell_is_not_relaunched_and_the_new_one_starts_once(self):
        old = self.world.add(self.world.shell_config, {'shell'})
        ok, out, err = self.refresh(self.restart_steps())
        self.assertTrue(ok, err)
        self.assertEqual(self.world.killed(), [old])
        self.assertFalse(self.world.alive(old))
        self.assertEqual(len(self.launch_evals()), 1)
        self.assertEqual(len(self.world.started), 1)
        for _ in range(deploy.READY_POLLS):     # nothing comes back later either
            self.world.tick(deploy.POLL)
        self.assertEqual(self.world.running(self.world.shell_config), self.world.started, 'the launched shell and nothing else')

    def test_a_killed_agent_ui_leaves_no_default_config_behind(self):
        # Live, the graceful exit's crash handler relaunched ~/.config/quickshell inside the agent
        # UI's process: a second desktop shell.
        shell = self.world.add(self.world.shell_config, {'shell'})
        agent = self.world.add(self.world.agent_config, {'agent'})
        ok, out, err = self.refresh({'shell': None, 'reasons': [], 'agent': True, 'libraries': ['goose-style']})
        self.assertTrue(ok, err)
        self.assertEqual(self.world.killed(), [agent])
        self.assertFalse(self.world.alive(agent))
        self.assertEqual(self.world.running(self.world.shell_config), [shell], 'still exactly one desktop shell')
        self.assertEqual(len(self.world.started), 1)
        self.assertEqual(self.world.running(self.world.agent_config), self.world.started)
        self.assertIn(f'restarted the agent UI (pid {self.world.started[0]})', out)

    def test_the_launch_waits_until_the_killed_process_is_gone(self):
        old = self.world.add(self.world.shell_config, {'shell'})
        self.world.reap_ticks = 3       # unlisted at once, but its process outlives that
        ok, out, err = self.refresh(self.restart_steps())
        self.assertTrue(ok, err)
        self.assertEqual(self.world.alive_at_launch, [])
        self.assertFalse(self.world.alive(old))
        self.assertEqual(len(self.launch_evals()), 1)

    def test_reload_and_agent_state_address_the_exact_pid(self):
        shell = self.world.add(self.world.shell_config, {'shell'})
        agent = self.world.add(self.world.agent_config, {'agent'})
        self.world.agent_state = {'visible': True, 'popout': False}
        steps = {'shell': 'reload', 'reasons': [], 'agent': True, 'libraries': ['goose-style']}
        ok, out, err = self.refresh(steps)
        self.assertTrue(ok, err)
        self.assertEqual(self.world.commands(deploy.QUICKSHELL, 'ipc'),
                         [[deploy.QUICKSHELL, 'ipc', '--pid', str(shell), 'call', 'shell', 'reload'],
                          [deploy.QUICKSHELL, 'ipc', '--pid', str(agent), 'call', 'agent', 'state']])
        self.assertEqual(self.world.reloaded, [shell])
        self.assertIn('reloaded the desktop shell', out)
        self.assertIn('the agent UI keeps the old kit (it is open)', out)
        self.assertEqual(self.world.killed(), [])

    def test_an_instance_gone_before_its_ipc_call_is_not_running(self):
        self.world.add(self.world.shell_config, {'shell'})
        self.world.add(self.world.agent_config, {'agent'})
        listed = self.world.run

        def run(argv, timeout=5):       # each exits right after it was listed
            if argv[:3] == [deploy.QUICKSHELL, 'ipc', '--pid']:
                self.world.instances[int(argv[3])]['gone_at'] = self.world.clock
            return listed(argv, timeout)
        out = io.StringIO()
        with mock.patch.object(deploy, 'run', run), contextlib.redirect_stdout(out):
            deploy.reload_shell()
            self.assertEqual(deploy.agent_state(), (False, None))
        self.assertIn('the desktop shell is not running', out.getvalue())

    def test_instances_match_the_exact_config_file(self):
        shell = self.world.add(self.world.shell_config, {'shell'})
        agent = self.world.add(self.world.agent_config, {'agent'})
        gallery = self.world.add(self.shell_path / 'Gallery.qml', {'gallery'})    # another file in the shell's folder
        self.assertEqual(deploy.instances(self.shell_path), [(shell, f'id{shell}')])
        self.assertEqual(deploy.instances(self.shell_path / 'shell.qml'), [(shell, f'id{shell}')])
        self.assertEqual(deploy.instances(self.shell_path / 'Gallery.qml'), [(gallery, f'id{gallery}')])
        self.assertEqual(deploy.instances(deploy.AGENT_UI), [(agent, f'id{agent}')])
        self.assertEqual(deploy.instances(deploy.HOME / WALLPAPER), [(self.wallpaper, f'id{self.wallpaper}')])
        self.assertEqual(deploy.instances(deploy.HOME / 'nothing-runs-here'), [])
        self.assertEqual(self.world.commands(deploy.QUICKSHELL), [[deploy.QUICKSHELL, 'list', '--all', '--json']] * 6)

    def test_instances_resolve_symlinks(self):
        real = deploy.HOME / 'src/shell'
        real.mkdir(parents=True)
        (real / 'shell.qml').write_text('')
        linked = deploy.HOME / '.config/linked'
        linked.symlink_to(real)
        resolved = self.world.add(real / 'shell.qml', {'shell'})            # listed by its real path
        through = self.world.add(linked / 'shell.qml', {'shell'})           # listed through the link
        self.assertEqual(deploy.instances(linked), [(resolved, f'id{resolved}'), (through, f'id{through}')])
        self.assertEqual(deploy.instances(real), [(resolved, f'id{resolved}'), (through, f'id{through}')])

    def test_a_listing_that_cannot_be_read(self):
        for answer, expected in (((0, 'No running instances.'), []), ((255, 'Segmentation fault'), None),
                                 ((0, 'not json'), None), ((0, '{"pid": 4200000}'), None)):
            with self.subTest(answer=answer), mock.patch.object(deploy, 'run', lambda argv, timeout=5, answer=answer: answer):
                self.assertEqual(deploy.instances(self.shell_path), expected)

    def test_entries_without_a_usable_pid_or_config_are_skipped(self):
        # Pid 0 or -1 would make os.kill signal a process group or every process.
        config = self.world.shell_config
        listing = json.dumps([{'config_path': config, 'id': 'a', 'pid': 0}, {'config_path': config, 'id': 'b', 'pid': -1},
                              {'config_path': config, 'id': 'c', 'pid': True}, {'config_path': config, 'id': 'd', 'pid': '7'},
                              {'id': 'e', 'pid': 4_200_100}, {'config_path': '.config/quickshell/shell.qml', 'id': 'f', 'pid': 4_200_101},
                              {'config_path': config, 'id': 'g', 'pid': 4_200_102}])
        with mock.patch.object(deploy, 'run', lambda argv, timeout=5: (0, listing)):
            self.assertEqual(deploy.instances(self.shell_path), [(4_200_102, 'g')])

    def test_stop_accepts_an_instance_that_already_exited(self):
        pid = self.world.add(self.world.shell_config, {'shell'})
        self.world.instances[pid]['gone_at'] = self.world.clock    # exited after it was listed
        self.assertTrue(deploy.stop(self.shell_path, [(pid, f'id{pid}')]))
        self.assertEqual(self.world.killed(), [pid])


class WallpaperRestartTest(unittest.TestCase):
    """The wallpaper restarts through its own launcher; deploy never signals or addresses it."""
    def setUp(self):
        self.world = World()
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        home = Path(tmp.name)
        (home / WALLPAPER).mkdir(parents=True)
        (home / WALLPAPER / 'shell.qml').write_text('')
        patches = [mock.patch.object(deploy, 'run', self.world.run),
                   mock.patch.object(deploy.os, 'kill', self.world.kill),
                   mock.patch.object(deploy, 'sleep', self.world.tick),
                   mock.patch.object(deploy, 'preflight', self.world.preflight),
                   mock.patch.object(deploy, 'qml_files', lambda root: [P(root) / 'shell.qml']),
                   mock.patch.object(deploy, 'HOME', home),
                   mock.patch.object(deploy, 'WALLPAPER_START', home / '.local/bin/desktop-background-start')]
        for patch in patches:
            patch.start()
            self.addCleanup(patch.stop)
        self.old = self.world.add(self.world.wallpaper_config, {'background'})
        self.steps = {'shell': None, 'reasons': [], 'agent': False, 'libraries': [], 'wallpaper': True}

    def refresh(self, no_restart=False):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            ok = deploy.refresh(self.steps, no_restart)
        self.assertEqual(self.world.commands('os.kill'), [], 'the launcher stops the wallpaper, never deploy')
        self.assertEqual(self.world.commands(deploy.QUICKSHELL), [])
        return ok, out.getvalue(), err.getvalue()

    def launcher_calls(self):
        return self.world.commands(str(deploy.WALLPAPER_START))

    def test_restarts_through_its_launcher_once_its_files_compile(self):
        ok, out, err = self.refresh()
        self.assertTrue(ok, err)
        self.assertEqual(self.world.checked, ['wallpaper'])
        self.assertEqual(self.world.preflight_imports['wallpaper'], [str(deploy.HOME / deploy.WALLPAPER_PLUGINS)])
        self.assertEqual(self.launcher_calls(), [[str(deploy.WALLPAPER_START), '--replace']])
        self.assertFalse(self.world.listed(self.old))
        self.assertEqual(len(self.world.running(self.world.wallpaper_config)), 1)
        self.assertIn('restarted the wallpaper: desktop-background-start: replaced pid', out)

    def test_files_that_do_not_compile_leave_it_running(self):
        self.world.wallpaper_check = (False, [('WallpaperOutput.qml', 'Type WallpaperView unavailable')])
        ok, out, err = self.refresh()
        self.assertFalse(ok)
        self.assertEqual(self.launcher_calls(), [])
        self.assertTrue(self.world.listed(self.old))
        self.assertIn("the wallpaper doesn't compile", err)
        self.assertIn('Type WallpaperView unavailable', err)

    def test_a_failed_restart_is_reported_loudly(self):
        self.world.wallpaper_start = 'fails'
        ok, out, err = self.refresh()
        self.assertFalse(ok)
        self.assertIn('the wallpaper did not restart (desktop-background-start: no new wallpaper after 30 s)', err)
        self.assertIn('xhr1s-backgrounds-start.log', err)

    def test_no_restart_only_reminds(self):
        ok, out, err = self.refresh(no_restart=True)
        self.assertTrue(ok)
        self.assertEqual(self.launcher_calls(), [])
        self.assertEqual(self.world.checked, [])
        self.assertIn('--replace', err)

    def test_the_dry_run_says_so(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            deploy.describe(self.steps)
        self.assertIn('would restart the wallpaper', out.getvalue())
        self.assertEqual(self.launcher_calls(), [])


class LauncherRestartTest(unittest.TestCase):
    """The resident app launcher: restarted by its exact config path, or started when it isn't running."""
    def setUp(self):
        self.world = World()
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        home = Path(tmp.name)
        launcher = home / deploy.LAUNCHER_DIR / 'resident.qml'
        launcher.parent.mkdir(parents=True)
        launcher.write_text('')
        patches = [mock.patch.object(deploy, 'run', self.world.run),
                   mock.patch.object(deploy.os, 'kill', self.world.kill),
                   mock.patch.object(deploy, 'sleep', self.world.tick),
                   mock.patch.object(deploy, 'preflight', self.world.preflight),
                   mock.patch.object(deploy, 'qml_files', lambda root: [P(root) / 'resident.qml']),
                   mock.patch.object(deploy, 'HOME', home),
                   mock.patch.object(deploy, 'LAUNCHER', launcher),
                   mock.patch.object(deploy, 'LAUNCHER_LAUNCH', deploy.LAUNCHER_LAUNCH.replace(str(deploy.LAUNCHER), str(launcher)))]
        for patch in patches:
            patch.start()
            self.addCleanup(patch.stop)
        self.steps = {'shell': None, 'reasons': [], 'agent': False, 'libraries': [], 'launcher': True}

    def refresh(self, no_restart=False):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            ok = deploy.refresh(self.steps, no_restart)
        for call in self.world.commands(deploy.QUICKSHELL):
            self.assertNotIn('--path', call)
        return ok, out.getvalue(), err.getvalue()

    def test_a_running_launcher_restarts_on_its_new_files(self):
        old = self.world.add(self.world.launcher_config, {'launcher'})
        ok, out, err = self.refresh()
        self.assertTrue(ok, err)
        self.assertIn(old, self.world.killed())
        self.assertEqual(len(self.world.running(self.world.launcher_config)), 1)
        self.assertNotIn(old, self.world.running(self.world.launcher_config))
        self.assertIn('restarted the app launcher', out)

    def test_a_launcher_that_does_not_run_yet_is_started(self):
        ok, out, err = self.refresh()
        self.assertTrue(ok, err)
        self.assertEqual(self.world.killed(), [])
        self.assertEqual(len(self.world.running(self.world.launcher_config)), 1)
        self.assertIn('started the app launcher', out)

    def test_files_that_do_not_compile_leave_it_alone(self):
        old = self.world.add(self.world.launcher_config, {'launcher'})
        self.world.shell_check = (False, [('Launcher.qml', 'Type GooseRow unavailable')])
        ok, out, err = self.refresh()
        self.assertFalse(ok)
        self.assertEqual(self.world.killed(), [])
        self.assertTrue(self.world.listed(old))

    def test_no_restart_leaves_it(self):
        old = self.world.add(self.world.launcher_config, {'launcher'})
        ok, out, err = self.refresh(no_restart=True)
        self.assertTrue(ok)
        self.assertEqual(self.world.killed(), [])
        self.assertTrue(self.world.listed(old))


class NotifyRestartTest(unittest.TestCase):
    """goose-notify, the notification resident: restarted by its exact config path (SIGKILL by pid, then Hyprland starts
    it with the command hyprland.start uses), or started when it isn't running. It never touches mako."""
    def setUp(self):
        self.world = World()
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        home = Path(tmp.name)
        notify = home / deploy.NOTIFY_DIR / 'notify.qml'
        notify.parent.mkdir(parents=True)
        notify.write_text('')
        patches = [mock.patch.object(deploy, 'run', self.world.run),
                   mock.patch.object(deploy.os, 'kill', self.world.kill),
                   mock.patch.object(deploy, 'sleep', self.world.tick),
                   mock.patch.object(deploy, 'preflight', self.world.preflight),
                   mock.patch.object(deploy, 'qml_files', lambda root: [P(root) / 'notify.qml']),
                   mock.patch.object(deploy, 'HOME', home),
                   mock.patch.object(deploy, 'NOTIFY', notify),
                   mock.patch.object(deploy, 'NOTIFY_LAUNCH', deploy.NOTIFY_LAUNCH.replace(str(deploy.NOTIFY), str(notify)))]
        for patch in patches:
            patch.start()
            self.addCleanup(patch.stop)
        self.notify = notify
        self.steps = {'shell': None, 'reasons': [], 'agent': False, 'libraries': [], 'notify': True}

    def refresh(self, no_restart=False):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            ok = deploy.refresh(self.steps, no_restart)
        for call in self.world.commands(deploy.QUICKSHELL):
            self.assertNotIn('--path', call)
        for call in self.world.calls:
            self.assertNotIn('mako', ' '.join(call).replace('goose-notify.service', ''))
        return ok, out.getvalue(), err.getvalue()

    def test_the_command_is_the_one_hyprland_starts(self):
        self.assertEqual(deploy.NOTIFY_LAUNCH.split(' -- ', 1)[1],
                         f'/usr/bin/quickshell --no-duplicate --path {self.notify}')
        lua = (deploy.TREE / '.config/hypr/hyprland.lua').read_text()
        self.assertIn('hl.exec_cmd("uwsm app -- /usr/bin/quickshell --no-duplicate --path /home/xhr1s/.local/lib/goose-notify/notify.qml")', lua)

    def test_a_running_goose_notify_restarts_on_its_new_files(self):
        old = self.world.add(self.world.notify_config, {'notify'})
        ok, out, err = self.refresh()
        self.assertTrue(ok, err)
        self.assertIn(old, self.world.killed())
        self.assertEqual(len(self.world.running(self.world.notify_config)), 1)
        self.assertNotIn(old, self.world.running(self.world.notify_config))
        self.assertIn('restarted the goose-notify', out)
        self.assertEqual(self.launched(), [f'uwsm app -- /usr/bin/quickshell --no-duplicate --path {self.notify}'])

    def launched(self):
        out = []
        for call in self.world.calls:
            if call[:2] == [deploy.HYPRCTL, 'eval'] and call[2] != deploy.HYPR_CAN_EXEC:
                match = re.search(r'hl\.dsp\.exec_cmd\("((?:[^"\\]|\\.)*)"\)', call[2])
                out.append(match.group(1) if match else call[2])
        return out

    def test_goose_notify_that_does_not_run_yet_is_started(self):
        ok, out, err = self.refresh()
        self.assertTrue(ok, err)
        self.assertEqual(self.world.killed(), [])
        self.assertEqual(len(self.world.running(self.world.notify_config)), 1)
        self.assertIn('started goose-notify', out)

    def test_files_that_do_not_compile_leave_it_alone(self):
        old = self.world.add(self.world.notify_config, {'notify'})
        self.world.shell_check = (False, [('NotificationCard.qml', 'Type GooseRow unavailable')])
        ok, out, err = self.refresh()
        self.assertFalse(ok)
        self.assertEqual(self.world.killed(), [])
        self.assertTrue(self.world.listed(old))
        self.assertIn("goose-notify doesn't compile", err)

    def test_a_restart_that_brings_nothing_back_says_where_notifications_come_from(self):
        self.world.add(self.world.notify_config, {'notify'})
        self.world.launches = ['none', 'none']
        ok, out, err = self.refresh()
        self.assertFalse(ok)
        self.assertIn('goose-notify.service', err)

    def test_no_restart_leaves_it(self):
        old = self.world.add(self.world.notify_config, {'notify'})
        ok, out, err = self.refresh(no_restart=True)
        self.assertTrue(ok)
        self.assertEqual(self.world.killed(), [])
        self.assertTrue(self.world.listed(old))
        self.assertIn('keeps its old files', out)

    def test_the_dry_run_says_so(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            deploy.describe(self.steps)
            deploy.describe({'shell': None, 'reasons': [], 'agent': False, 'libraries': [], 'systemd': True})
        self.assertIn('would restart (or start) goose-notify', out.getvalue())
        self.assertIn('would run systemctl --user daemon-reload', out.getvalue())
        self.assertEqual(self.world.killed(), [])


class ViewerRestartTest(unittest.TestCase):
    """The image viewer, a resident that starts with no window: restarted by its exact config path (SIGKILL by pid, then
    Hyprland starts it by its folder), or started when it isn't running. Neither shows a window."""
    def setUp(self):
        self.world = World()
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        home = Path(tmp.name)
        folder = home / deploy.VIEWER_DIR
        folder.mkdir(parents=True)
        viewer = folder / 'shell.qml'
        viewer.write_text('')
        patches = [mock.patch.object(deploy, 'run', self.world.run),
                   mock.patch.object(deploy.os, 'kill', self.world.kill),
                   mock.patch.object(deploy, 'sleep', self.world.tick),
                   mock.patch.object(deploy, 'preflight', self.world.preflight),
                   mock.patch.object(deploy, 'qml_files', lambda root: [P(root) / 'shell.qml']),
                   mock.patch.object(deploy, 'HOME', home),
                   mock.patch.object(deploy, 'VIEWER', viewer),
                   mock.patch.object(deploy, 'VIEWER_LAUNCH', deploy.VIEWER_LAUNCH.replace(str(deploy.VIEWER), str(viewer)))]
        for patch in patches:
            patch.start()
            self.addCleanup(patch.stop)
        self.folder = folder
        self.steps = {'shell': None, 'reasons': [], 'agent': False, 'libraries': [], 'viewer': True}

    def refresh(self, no_restart=False):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            ok = deploy.refresh(self.steps, no_restart)
        for call in self.world.commands(deploy.QUICKSHELL):
            self.assertNotIn('--path', call)
        return ok, out.getvalue(), err.getvalue()

    def launched(self):
        out = []
        for call in self.world.calls:
            if call[:2] == [deploy.HYPRCTL, 'eval'] and call[2] != deploy.HYPR_CAN_EXEC:
                match = re.search(r'hl\.dsp\.exec_cmd\("((?:[^"\\]|\\.)*)"\)', call[2])
                out.append(match.group(1) if match else call[2])
        return out

    def test_the_command_starts_the_qml_file_without_duplicates(self):
        self.assertEqual(deploy.VIEWER_LAUNCH.split(' -- ', 1)[1],
                         f'/usr/bin/quickshell --no-duplicate --path {self.folder}/shell.qml')

    def test_a_running_viewer_restarts_on_its_new_files(self):
        old = self.world.add(self.world.viewer_config, {'viewer'})
        ok, out, err = self.refresh()
        self.assertTrue(ok, err)
        self.assertIn(old, self.world.killed())
        self.assertEqual(len(self.world.running(self.world.viewer_config)), 1)
        self.assertNotIn(old, self.world.running(self.world.viewer_config))
        self.assertIn('restarted the image viewer', out)
        self.assertEqual(self.launched(), [f'uwsm app -- /usr/bin/quickshell --no-duplicate --path {self.folder}/shell.qml'])

    def test_a_viewer_that_does_not_run_yet_is_started(self):
        ok, out, err = self.refresh()
        self.assertTrue(ok, err)
        self.assertEqual(self.world.killed(), [])
        self.assertEqual(len(self.world.running(self.world.viewer_config)), 1)
        self.assertIn('started the image viewer', out)

    def test_files_that_do_not_compile_leave_it_alone(self):
        old = self.world.add(self.world.viewer_config, {'viewer'})
        self.world.shell_check = (False, [('Viewer.qml', 'Type GooseRow unavailable')])
        ok, out, err = self.refresh()
        self.assertFalse(ok)
        self.assertEqual(self.world.killed(), [])
        self.assertTrue(self.world.listed(old))
        self.assertIn("image viewer doesn't compile", err)

    def test_no_restart_leaves_it(self):
        old = self.world.add(self.world.viewer_config, {'viewer'})
        ok, out, err = self.refresh(no_restart=True)
        self.assertTrue(ok)
        self.assertEqual(self.world.killed(), [])
        self.assertTrue(self.world.listed(old))
        self.assertIn('keeps its old files', out)

    def test_the_dry_run_says_so(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            deploy.describe(self.steps)
        self.assertIn('would restart (or start) the image viewer', out.getvalue())


class PreflightTest(unittest.TestCase):
    """deploy.preflight against canned Quickshell output: no Quickshell or X server runs."""

    def check(self, output, display=':321', code=0):
        seen = {}

        @contextlib.contextmanager
        def fake_x():
            yield display

        def fake_run(argv, timeout=5, env=None):
            seen.update(argv=argv, env=env, qml=Path(argv[2]).read_text())
            return code, output
        with mock.patch.object(deploy, 'private_x', fake_x), mock.patch.object(deploy, 'run', fake_run):
            verdict = deploy.preflight([Path('/home/u/.config/quickshell/shell.qml'), Path('/home/u/.config/quickshell/A.qml')])
        return verdict, seen

    @staticmethod
    def error(url, *lines):
        return ' DEBUG qml: GOOSE_PREFLIGHT error ' + url + ' ' + json.dumps('\n'.join(lines) + '\n')

    def test_everything_compiles(self):
        (verdict, problems), seen = self.check(' DEBUG qml: GOOSE_PREFLIGHT done')
        self.assertEqual((verdict, problems), (True, []))
        self.assertIn('file:///home/u/.config/quickshell/A.qml', seen['qml'])
        self.assertIn('Qt.createComponent', seen['qml'])
        self.assertNotIn('createObject', seen['qml'], 'compile only: nothing is created')

    def test_the_sandbox_reaches_nothing_of_the_session(self):
        with mock.patch.dict(os.environ, {'WAYLAND_DISPLAY': 'wayland-1', 'HYPRLAND_INSTANCE_SIGNATURE': 'sig',
                                          'DISPLAY': ':0', 'DBUS_SESSION_BUS_ADDRESS': 'unix:path=/run/user/1000/bus',
                                          'XDG_RUNTIME_DIR': '/run/user/1000'}):
            _, seen = self.check(' DEBUG qml: GOOSE_PREFLIGHT done')
        env = seen['env']
        for name in ('WAYLAND_DISPLAY', 'HYPRLAND_INSTANCE_SIGNATURE'):
            self.assertNotIn(name, env)
        self.assertEqual(env['DISPLAY'], ':321')
        self.assertEqual(env['QT_QPA_PLATFORM'], 'xcb')
        self.assertTrue(env['XDG_RUNTIME_DIR'].startswith('/tmp/goose-pf-'))
        self.assertTrue(env['DBUS_SESSION_BUS_ADDRESS'].startswith('unix:path=' + env['XDG_RUNTIME_DIR']))
        self.assertFalse(Path(env['XDG_RUNTIME_DIR']).exists(), 'the private directory is removed')
        _, seen = self.check(' DEBUG qml: GOOSE_PREFLIGHT done', display=None)
        self.assertEqual(seen['env']['QT_QPA_PLATFORM'], 'offscreen')
        self.assertNotIn('DISPLAY', seen['env'])

    def test_root_causes_are_reported(self):
        out = '\n'.join([
            self.error('file:///home/u/.config/quickshell/Cal.qml',
                       f'file://{deploy.HOME}/.config/quickshell/Cal.qml:301:13: Cannot assign to non-existent property "notice"'),
            self.error('file:///home/u/.config/quickshell/Dock.qml',
                       f'file://{deploy.HOME}/.config/quickshell/Dock.qml:283:13: Type Cal unavailable',
                       f'file://{deploy.HOME}/.config/quickshell/Cal.qml:301:13: Cannot assign to non-existent property "notice"'),
            ' DEBUG qml: GOOSE_PREFLIGHT done'])
        (verdict, problems), _ = self.check(out)
        self.assertFalse(verdict)
        cause = '~/.config/quickshell/Cal.qml:301:13: Cannot assign to non-existent property "notice"'
        self.assertEqual(problems, [('Cal.qml', cause), ('Dock.qml', cause)])

    def test_offscreen_panel_windows_pass(self):
        out = '\n'.join([
            self.error('file:///home/u/.config/quickshell/shell.qml',
                       'file:///home/u/.config/quickshell/shell.qml:58:5: Type SystemFeedback unavailable',
                       'file:///home/u/.config/quickshell/SystemFeedback.qml:9:1: No PanelWindow backend loaded.'),
            ' DEBUG qml: GOOSE_PREFLIGHT done'])
        (verdict, problems), _ = self.check(out, display=None)
        self.assertEqual((verdict, problems), (True, []))

    def test_a_run_that_never_finishes_is_unknown(self):
        (verdict, problems), _ = self.check('Segmentation fault', code=139)
        self.assertIsNone(verdict)
        self.assertIn('Segmentation fault', problems[0])

    def test_no_files_is_nothing_to_check(self):
        self.assertEqual(deploy.preflight([]), (True, []))


class BusyTest(unittest.TestCase):
    """deploy.busy reads the dock's status files (a temporary runtime directory here)."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        patch = mock.patch.object(deploy, 'RUNTIME_DIR', self.root)
        patch.start()
        self.addCleanup(patch.stop)

    def write(self, name, value):
        path = self.root / name / 'status.json'
        path.parent.mkdir(exist_ok=True)
        path.write_text(value if isinstance(value, str) else json.dumps(value))

    def test_idle_and_unreadable_are_not_busy(self):
        self.assertEqual(deploy.busy(), [])
        self.write('desktop-dictation', {'phase': 'idle'})
        self.write('desktop-capture', {'recording': False})
        self.write('desktop-live-talk', '{not json')
        self.assertEqual(deploy.busy(), [])

    def test_live_activities_are_named(self):
        self.write('desktop-dictation', {'phase': 'recording'})
        self.write('desktop-capture', {'recording': True})
        self.write('desktop-live-talk', {'active': True, 'phase': 'listening'})
        self.assertEqual(deploy.busy(), ['dictation is running', 'a screen recording is running', 'live talk is on'])
        self.write('desktop-dictation', {'phase': 'ready'})
        self.assertEqual(deploy.busy(), ['a screen recording is running', 'live talk is on'])

    def test_a_presentation_is_named_and_privacy_mode_alone_is_not(self):
        self.write('desktop-presentation', {'active': True, 'mode': 'on', 'present': {'active': False}})
        self.assertEqual(deploy.busy(), [])
        self.write('desktop-presentation', {'active': True, 'mode': 'auto'})
        self.assertEqual(deploy.busy(), [], 'a status from before presenting')
        self.write('desktop-presentation', {'active': False, 'mode': 'off', 'present': 'yes'})
        self.assertEqual(deploy.busy(), [])
        self.write('desktop-presentation', {'active': False, 'mode': 'off', 'present': {'active': True, 'since': 1}})
        self.assertEqual(deploy.busy(), ['a presentation is running'])


class DeployCommandTest(unittest.TestCase):
    """`deploy` itself: new files are told apart before they are written, and the plan reaches
    refresh (apply) or the dry run's account."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = Path(self.tmp.name)
        self.home, tree = root / 'home', root / 'repo' / 'home'
        for base in (self.home, tree):
            (base / '.config/quickshell').mkdir(parents=True)
            (base / '.local/lib/goose-style').mkdir(parents=True)
        (tree / '.config/quickshell/shell.qml').write_text('new shell\n')
        (self.home / '.config/quickshell/shell.qml').write_text('old shell\n')
        (tree / '.local/lib/goose-style/GooseChoice.qml').write_text('new type\n')
        manifest = root / 'manifest.json'
        manifest.write_text(json.dumps({'.config/quickshell/shell.qml': deploy.fingerprint(self.home / '.config/quickshell/shell.qml')}))
        for name, value in (('HOME', self.home), ('TREE', tree), ('MANIFEST', manifest)):
            patch = mock.patch.object(deploy, name, value)
            patch.start()
            self.addCleanup(patch.stop)

    def deploy(self, *args, command='deploy', refreshed=True):
        seen = {}

        def refresh(steps, no_restart=False, force=False):
            seen.update(steps=steps, no_restart=no_restart, force=force)
            return refreshed
        out = io.StringIO()
        with mock.patch.object(deploy, 'refresh', refresh), mock.patch.object(sys, 'argv', ['goose-deploy', command, *args]), \
                contextlib.redirect_stdout(out):
            code = deploy.main()
        return code, seen, out.getvalue()

    def test_a_program_left_behind_outranks_drift(self):
        # A drifted file: live differs from both the repo and the manifest.
        (deploy.TREE / '.config/quickshell/Other.qml').write_text('repo\n')
        (self.home / '.config/quickshell/Other.qml').write_text('edited live\n')
        code, seen, out = self.deploy('--apply', refreshed=False)
        self.assertEqual(code, 3)
        self.assertIn('SKIP drift', out)
        code, seen, out = self.deploy('--apply')
        self.assertEqual(code, 1, 'drift alone still says 1')

    def test_restart_command(self):
        code, seen, out = self.deploy(command='restart')
        self.assertEqual(code, 0)
        self.assertEqual(seen['steps']['shell'], 'restart')
        self.assertFalse(seen['force'])
        self.assertFalse(seen['steps']['agent'])
        code, seen, out = self.deploy('--force', command='restart', refreshed=False)
        self.assertEqual(code, 3)
        self.assertTrue(seen['force'])

    def test_apply_plans_a_restart_for_a_new_kit_type(self):
        code, seen, out = self.deploy('--apply', '--no-restart')
        self.assertEqual(code, 0)
        self.assertTrue((self.home / '.local/lib/goose-style/GooseChoice.qml').exists())
        self.assertEqual(seen['steps']['shell'], 'restart')
        self.assertIn('new QML GooseChoice.qml', seen['steps']['reasons'])
        self.assertTrue(seen['no_restart'])
        # The kit lands before the shell.
        self.assertLess(out.index('GooseChoice.qml'), out.index('shell.qml'))

    def test_dry_run_describes_and_writes_nothing(self):
        code, seen, out = self.deploy()
        self.assertEqual(code, 0)
        self.assertEqual(seen, {})
        self.assertFalse((self.home / '.local/lib/goose-style/GooseChoice.qml').exists())
        self.assertIn('would restart the desktop shell (new QML GooseChoice.qml; goose-style changed)', out)
        self.assertIn('would restart the agent UI if it is hidden', out)
        self.assertIn('dry run; re-run with --apply', out)

    def add_files(self, *rels):
        for rel in rels:
            (deploy.TREE / rel).parent.mkdir(parents=True, exist_ok=True)
            (deploy.TREE / rel).write_text('new\n')

    def deploy_without_touching_programs(self, *args):
        """A deploy run that fails on any command it would run (hyprctl, systemctl, anything): the notes are text only."""
        with mock.patch.object(deploy, 'run', side_effect=AssertionError('a deploy of these files runs no command')), \
                mock.patch.object(os, 'kill', side_effect=AssertionError('and signals nothing')):
            return self.deploy(*args)

    def test_a_written_hyprland_lua_module_says_to_reload_hyprland_and_does_not(self):
        self.add_files('.config/hypr/desktop-switcher.lua')
        code, _, out = self.deploy_without_touching_programs('--apply', '--no-restart')
        self.assertEqual(code, 0)
        self.assertTrue((self.home / '.config/hypr/desktop-switcher.lua').exists())
        self.assertIn(deploy.HYPRLAND_RELOAD_NOTE, out)
        self.assertIn('`hyprctl reload`', out)
        self.assertNotIn(deploy.NOTES_RESTART_NOTE, out)
        self.assertNotIn(deploy.GTK_RESTART_NOTE, out)

    def test_a_written_notes_app_file_says_to_restart_the_service_and_does_not(self):
        for rel in ('.local/lib/goose-notes/app.py', '.local/lib/goose-notes/notes_core.py', '.local/bin/desktop-notes'):
            with self.subTest(rel=rel):
                self.add_files(rel)
                code, _, out = self.deploy_without_touching_programs('--apply', '--no-restart')
                self.assertEqual(code, 0)
                self.assertIn(deploy.NOTES_RESTART_NOTE, out)
                self.assertIn('goose-notes.service', out)
                self.assertIn('nothing is fullscreen', out)
                self.assertIn('keeps the code it started with', out)
                self.assertNotIn(deploy.HYPRLAND_RELOAD_NOTE, out)

    def test_the_dry_run_names_both_reminders_and_prints_neither_note(self):
        self.add_files('.config/hypr/desktop-controls.lua', '.local/lib/goose-notes/store.py')
        code, seen, out = self.deploy_without_touching_programs()
        self.assertEqual((code, seen), (0, {}))
        self.assertIn('would remind you to run `hyprctl reload`', out)
        self.assertIn('would remind you to restart goose-notes.service', out)
        self.assertNotIn(deploy.HYPRLAND_RELOAD_NOTE, out)
        self.assertNotIn(deploy.NOTES_RESTART_NOTE, out)

    def test_other_files_get_neither_note(self):
        self.add_files('.config/hypr/notes.txt', '.local/lib/goose-notes/README.md', '.local/lib/goose-taskmanager/details.py')
        _, _, out = self.deploy_without_touching_programs('--apply', '--no-restart')
        self.assertNotIn('hyprctl reload', out)
        self.assertNotIn('goose-notes.service', out)

    def test_which_writes_count(self):
        self.assertTrue(deploy.hyprland_lua_changed([P('.config/hypr/desktop-switcher.lua')]))
        self.assertTrue(deploy.hyprland_lua_changed([SHELL_QML, P('.config/hypr/window-minimize.lua')]))
        # hyprland.lua itself makes Hyprland reload, modules and all: nothing left to remind.
        self.assertFalse(deploy.hyprland_lua_changed([P('.config/hypr/hyprland.lua')]))
        self.assertFalse(deploy.hyprland_lua_changed([P('.config/hypr/hyprland.lua'), P('.config/hypr/desktop-switcher.lua')]))
        self.assertFalse(deploy.hyprland_lua_changed([SHELL_QML, P('.config/hypr/hyprland.conf'), P('.config/hyprlock/x.lua')]))
        self.assertTrue(deploy.notes_app_changed([P('.local/lib/goose-notes/app.py')]))
        self.assertTrue(deploy.notes_app_changed([P('.local/bin/desktop-notes')]))
        self.assertFalse(deploy.notes_app_changed([P('.local/lib/goose-notes/README.md'), P('.local/bin/desktop-taskmanager'), SHELL_QML]))


TM = P('.local/lib/goose-taskmanager')
WANTS = P('.config/systemd/user/graphical-session.target.wants/goose-notes.service')
AUTOSTART = P('.config/autostart/bitwarden.desktop')


class TaskManagerPlanTest(unittest.TestCase):
    def step(self, written, created=()):
        return deploy.plan(list(written), set(created))['taskmanager']

    def test_its_own_existing_qml_reloads_by_itself(self):
        self.assertEqual(self.step([TM / 'EndTaskFlow.qml']), 'reload')
        self.assertEqual(self.step([TM / 'Model.js', TM / 'EndTaskFlow.qml']), 'reload')   # the QML write reloads it all
        self.assertEqual(self.step([KIT_QML, TM / 'ProcessTable.qml']), 'reload')

    def test_what_a_reload_misses_needs_a_restart(self):
        for written, created in (([TM / 'Model.js'], ()), ([TM / 'sampler.py'], ()), ([TM / 'startup.py'], ()),
                                 ([KIT_QML], ()), ([KIT_JS], ()), ([TM / 'NewView.qml'], [TM / 'NewView.qml'])):
            with self.subTest(written=[str(p) for p in written]):
                self.assertEqual(self.step(written, created), 'restart')

    def test_unrelated_files_leave_it_alone(self):
        for rel in (SHELL_QML, P('.local/lib/goose-launcher/Launcher.qml'), TM / 'README.md', KIT_DOC,
                    KIT_GALLERY, P('.local/bin/desktop-taskmanager')):
            with self.subTest(rel=str(rel)):
                self.assertIsNone(self.step([rel]))

    def test_a_kit_change_still_restarts_the_shell_too(self):
        steps = deploy.plan([KIT_QML])
        self.assertEqual((steps['shell'], steps['taskmanager']), ('restart', 'restart'))


class TaskManagerRestartTest(unittest.TestCase):
    def setUp(self):
        self.world = World()
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        home = Path(tmp.name)
        main = home / TM / 'main.qml'
        main.parent.mkdir(parents=True)
        main.write_text('')
        for patch in (mock.patch.object(deploy, 'run', self.world.run), mock.patch.object(deploy.os, 'kill', self.world.kill),
                      mock.patch.object(deploy, 'sleep', self.world.tick), mock.patch.object(deploy, 'preflight', self.world.preflight),
                      mock.patch.object(deploy, 'qml_files', lambda root: [P(root) / 'main.qml']),
                      mock.patch.object(deploy, 'HOME', home), mock.patch.object(deploy, 'TASKMANAGER', main)):
            patch.start()
            self.addCleanup(patch.stop)
        self.steps = {'shell': None, 'reasons': [], 'agent': False, 'libraries': [], 'taskmanager': 'restart'}

    def refresh(self, no_restart=False):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            ok = deploy.refresh(self.steps, no_restart)
        for call in self.world.commands(deploy.QUICKSHELL):
            self.assertNotIn('--path', call)
            self.assertNotEqual(call[1], 'kill')
        return ok, out.getvalue(), err.getvalue()

    def launches(self):
        return [call[2] for call in self.world.calls
                if call[:2] == [deploy.HYPRCTL, 'eval'] and call[2] != deploy.HYPR_CAN_EXEC]

    def open_window(self, **kw):
        pid = self.world.add(self.world.taskmanager_config, {'taskmanager'})
        self.world.window(pid, **kw)
        return pid

    def test_an_open_unfocused_window_restarts_on_its_workspace_without_switching(self):
        old = self.open_window(workspace=2)
        ok, out, err = self.refresh()
        self.assertTrue(ok, err)
        self.assertEqual(self.world.killed(), [old])
        self.assertEqual(self.world.launched_in, [2])
        launch = self.launches()
        self.assertEqual(len(launch), 1)
        self.assertIn(f'exec_cmd("uwsm app -- {deploy.QUICKSHELL} --no-duplicate --path {deploy.TASKMANAGER}", '
                      '{workspace="2 silent"})', launch[0])
        self.assertNotIn('--daemonize', launch[0])      # it would drop the workspace rule
        self.assertEqual(len(self.world.running(self.world.taskmanager_config)), 1)
        self.assertEqual(self.world.checked, ['taskmanager'])
        self.assertIn('restarted the Task Manager', out)

    def test_the_focused_window_is_only_reminded(self):
        old = self.open_window(focused=True)
        ok, out, err = self.refresh()
        self.assertTrue(ok)
        self.assertEqual(self.world.killed(), [])
        self.assertTrue(self.world.listed(old))
        self.assertIn('focused window', out)
        self.assertIn('Ctrl+Shift+Esc', out)

    def test_not_open_is_left_alone(self):
        ok, out, err = self.refresh()
        self.assertTrue(ok)
        self.assertEqual((self.world.killed(), self.launches(), self.world.checked), ([], [], []))

    def test_a_reload_step_never_signals_it(self):
        self.open_window()
        self.steps['taskmanager'] = 'reload'
        ok, out, err = self.refresh()
        self.assertTrue(ok)
        self.assertEqual((self.world.killed(), self.world.checked), ([], []))
        self.assertIn('reloads it on its new files by itself', out)

    def test_no_restart_reminds(self):
        self.open_window()
        ok, out, err = self.refresh(no_restart=True)
        self.assertTrue(ok)
        self.assertEqual(self.world.killed(), [])
        self.assertIn('--no-restart', out)

    def test_files_that_do_not_compile_leave_it_running(self):
        old = self.open_window()
        self.world.tm_check = (False, [('EndTaskFlow.qml', 'Type GooseDialog unavailable')])
        ok, out, err = self.refresh()
        self.assertFalse(ok)
        self.assertEqual(self.world.killed(), [])
        self.assertTrue(self.world.listed(old))
        self.assertIn("the Task Manager doesn't compile", err)

    def test_a_window_hyprland_cannot_place_is_only_reminded(self):
        self.open_window()
        self.world.clients_ok = False
        ok, out, err = self.refresh()
        self.assertTrue(ok)
        self.assertEqual(self.world.killed(), [])
        self.assertIn("didn't say where its window is", out)

    def test_another_clients_class_or_pid_is_not_the_window(self):
        old = self.world.add(self.world.taskmanager_config, {'taskmanager'})
        self.world.window(old + 1)                          # right class, another process
        self.world.window(old, cls='foot')                  # right process, another class
        ok, out, err = self.refresh()
        self.assertEqual(self.world.killed(), [])

    def test_a_special_workspace_gets_no_rule(self):
        self.open_window(workspace=-98)
        self.refresh()
        self.assertEqual(self.world.launched_in, [None])

    def test_a_failed_restart_is_reported_loudly(self):
        self.open_window()
        self.world.launches = ['broken', 'broken']
        ok, out, err = self.refresh()
        self.assertFalse(ok)

    def test_the_dry_run_says_so(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            deploy.describe(self.steps)
            deploy.describe(self.steps, True)
            deploy.describe({**self.steps, 'taskmanager': 'reload'})
        text = out.getvalue()
        self.assertIn('would restart an open Task Manager that is not the focused window', text)
        self.assertIn('would remind you to restart the open Task Manager', text)
        self.assertIn('the open Task Manager, if any, reloads by itself', text)


class HeldTest(unittest.TestCase):
    """The held overlay: what the Startup page turned off stays off through deploy."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = Path(self.tmp.name)
        self.home, self.tree = root / 'home', root / 'repo' / 'home'
        for base in (self.home, self.tree):
            (base / WANTS.parent).mkdir(parents=True)
            (base / AUTOSTART.parent).mkdir(parents=True)
            (base / '.config/quickshell').mkdir(parents=True)
            (base / '.local/lib').mkdir(parents=True)
            (base / WANTS).symlink_to('../goose-notes.service')           # the unit is enabled
            (base / AUTOSTART).write_text('[Desktop Entry]\nExec=bitwarden\n')
            (base / '.config/quickshell/shell.qml').write_text('shell\n')
        (root / 'state').mkdir()
        self.manifest = root / 'state' / 'manifest.json'
        self.held_path = root / 'state' / 'startup-held.json'
        for name, value in (('HOME', self.home), ('TREE', self.tree), ('MANIFEST', self.manifest)):
            patch = mock.patch.object(deploy, name, value)
            patch.start()
            self.addCleanup(patch.stop)
        self.manifest.write_text(json.dumps({str(rel): deploy.fingerprint(self.home / rel)
                                             for rel in (WANTS, AUTOSTART, P('.config/quickshell/shell.qml'))}))

    def hold(self, *rels, **raw):
        entries = {str(rel): {'since': 1759000000, 'key': 'unit:goose-notes.service', 'reason': 'Turned off in Startup'}
                   for rel in rels}
        self.held_path.write_text(json.dumps({'version': 1, 'held': {**entries, **raw}}))

    def turn_off(self):
        """What the Startup page does: remove the enable symlink and hide the XDG entry, live only."""
        (self.home / WANTS).unlink()
        (self.home / AUTOSTART).write_text('[Desktop Entry]\nExec=bitwarden\nHidden=true\n')

    def command(self, *args):
        out, err = io.StringIO(), io.StringIO()
        refreshed = []
        with mock.patch.object(deploy, 'refresh', lambda steps, no_restart=False, force=False: refreshed.append(steps) or True), \
                mock.patch.object(sys, 'argv', ['goose-deploy', *args]), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = deploy.main()
        return code, out.getvalue(), err.getvalue()

    def test_the_file_sits_next_to_the_manifest(self):
        self.assertEqual(deploy.held_file(), self.held_path)

    def test_without_the_file_a_removed_link_is_pending_as_before(self):
        self.turn_off()
        states = deploy.classify(deploy.load_manifest())
        self.assertEqual(states[WANTS], 'pending', 'deploy would re-enable the unit')
        self.assertEqual(states[AUTOSTART], 'drift', 'and refuse the edited entry')

    def test_a_listed_path_that_differs_is_held(self):
        self.turn_off()
        self.hold(WANTS)
        states = deploy.classify(deploy.load_manifest())
        self.assertEqual(states[WANTS], 'held')
        self.assertEqual(states[AUTOSTART], 'drift', 'only what is listed')
        self.assertEqual(states[P('.config/quickshell/shell.qml')], 'in-sync')

    def test_held_beats_drift_for_an_entry_edited_live(self):
        self.turn_off()
        (self.home / AUTOSTART).write_text('[Desktop Entry]\nExec=bitwarden\nHidden=true\nX-Extra=1\n')
        self.manifest.write_text(json.dumps({str(AUTOSTART): 'an older hash'}))
        self.assertEqual(deploy.classify(deploy.load_manifest())[AUTOSTART], 'drift')
        self.hold(AUTOSTART)
        self.assertEqual(deploy.classify(deploy.load_manifest())[AUTOSTART], 'held')

    def test_a_listed_path_that_matches_is_in_sync(self):
        self.hold(WANTS)                                    # re-enabled, entry not yet removed
        self.assertEqual(deploy.classify(deploy.load_manifest())[WANTS], 'in-sync')

    def test_unusable_files_hold_nothing(self):
        for text in ('', 'not json', '[]', '{"version": 2, "held": {"%s": {}}}' % WANTS, '{"version": 1}',
                     '{"version": 1, "held": []}'):
            with self.subTest(text=text):
                self.held_path.write_text(text)
                self.assertEqual(deploy.load_held(), {})
        self.held_path.unlink()
        self.assertEqual(deploy.load_held(), {})

    def test_only_relative_paths_inside_home_count(self):
        self.hold(WANTS, **{'/etc/passwd': {}, '../outside': {}, 'a/../../b': {}, '': {}})
        self.assertEqual(set(deploy.load_held()), {WANTS})

    def test_status_prints_it_and_the_exit_stays_zero(self):
        self.turn_off()
        self.hold(WANTS, AUTOSTART)
        code, out, err = self.command('status')
        self.assertEqual(code, 0)
        self.assertRegex(out, rf'held\s+{re.escape(str(WANTS))}\s+\(Turned off in Startup\)')
        self.assertRegex(out, rf'held\s+{re.escape(str(AUTOSTART))}\s+\(Turned off in Startup\)')
        self.assertIn('1 in sync, 0 pending, 0 drift, 2 held', out)

    def test_status_without_held_keeps_its_summary(self):
        code, out, err = self.command('status')
        self.assertEqual(code, 0)
        self.assertIn('3 in sync, 0 pending, 0 drift\n', out)
        self.assertNotIn('held', out)

    def test_status_still_fails_on_drift_beside_held(self):
        self.turn_off()
        self.hold(WANTS)
        (self.home / '.config/quickshell/shell.qml').write_text('edited live\n')
        self.manifest.write_text('{}')
        code, out, err = self.command('status')
        self.assertEqual(code, 1)

    def test_deploy_skips_a_held_path_and_exits_zero(self):
        self.turn_off()
        self.hold(WANTS, AUTOSTART)
        code, out, err = self.command('deploy', '--apply')
        self.assertEqual(code, 0)
        self.assertFalse((self.home / WANTS).is_symlink(), 'the unit stays turned off')
        self.assertIn('Hidden=true', (self.home / AUTOSTART).read_text())
        self.assertNotIn('write  ', out)
        self.assertIn(f'SKIP held (Turned off in Startup; `adopt` makes it permanent): {WANTS}', out)
        self.assertNotIn('dry run', out)

    def test_deploy_still_writes_everything_else_beside_a_held_path(self):
        self.turn_off()
        self.hold(WANTS, AUTOSTART)
        (self.tree / '.config/quickshell/shell.qml').write_text('new shell\n')
        code, out, err = self.command('deploy', '--apply')
        self.assertEqual(code, 0)
        self.assertEqual((self.home / '.config/quickshell/shell.qml').read_text(), 'new shell\n')
        self.assertFalse((self.home / WANTS).is_symlink())
        self.assertIn('write  .config/quickshell/shell.qml', out)

    def test_without_the_entry_deploy_restores_the_link(self):
        (self.home / WANTS).unlink()
        code, out, err = self.command('deploy', '--apply')
        self.assertTrue((self.home / WANTS).is_symlink())

    def test_the_dry_run_names_a_held_path_and_writes_nothing(self):
        self.turn_off()
        self.hold(WANTS, AUTOSTART)
        code, out, err = self.command('deploy')
        self.assertEqual(code, 0)
        self.assertIn('SKIP held', out)
        self.assertFalse((self.home / WANTS).is_symlink())

    def test_adopt_makes_it_permanent_and_leaves_the_entry(self):
        self.turn_off()
        self.hold(AUTOSTART)
        code, out, err = self.command('adopt', str(self.home / AUTOSTART))
        self.assertEqual(code, 0)
        self.assertIn(f'adopted {AUTOSTART}', out)
        self.assertEqual((self.tree / AUTOSTART).read_text(), (self.home / AUTOSTART).read_text())
        self.assertEqual(deploy.classify(deploy.load_manifest())[AUTOSTART], 'in-sync')
        self.assertTrue(self.held_path.exists(), 'adopt clears nothing by itself')

    def test_adopt_all_drift_leaves_held_paths_alone(self):
        self.turn_off()
        self.hold(AUTOSTART)
        code, out, err = self.command('adopt', '--all-drift')
        self.assertEqual(code, 0)
        self.assertNotIn('adopted', out)
        self.assertNotIn('Hidden', (self.tree / AUTOSTART).read_text())

    def test_status_and_skip_print_each_entrys_own_reason(self):
        # TM-36: a repaired entry is not "turned off"; an entry without a reason gets the default
        self.turn_off()
        entries = {str(WANTS): {'since': 1, 'key': 'unit:goose-notes.service'},
                   str(AUTOSTART): {'since': 1, 'key': 'xdg:bitwarden.desktop', 'reason': 'Repaired in Startup\x1b[2J'}}
        self.held_path.write_text(json.dumps({'version': 1, 'held': entries}))
        code, out, err = self.command('status')
        self.assertRegex(out, rf'held\s+{re.escape(str(WANTS))}\s+\(turned off in Startup\)')
        self.assertRegex(out, rf'held\s+{re.escape(str(AUTOSTART))}\s+\(Repaired in Startup \[2J\)')
        self.assertNotIn('\x1b', out)
        code, out, err = self.command('deploy')
        self.assertIn(f'SKIP held (Repaired in Startup [2J; `adopt` makes it permanent): {AUTOSTART}', out)
        self.assertIn(f'SKIP held (turned off in Startup; `adopt` makes it permanent): {WANTS}', out)

    def test_only_enable_links_and_login_entries_can_be_held(self):
        # TM-36: a hand-edited file must not freeze arbitrary tracked paths
        shell = P('.config/quickshell/shell.qml')
        self.hold(WANTS, AUTOSTART, shell, **{
            '.config/systemd/user/goose-notes.service': {},          # the unit file itself
            '.config/systemd/user/default.target.d/x.conf': {},      # a drop-in
            '.config/systemd/user/sockets.target.wants/a/b': {},     # too deep
            '.config/autostart/notes.txt': {},
            '.config/autostart/sub/x.desktop': {},
            '.config/systemd/user/graphical-session.target.requires/goose-agent.service': {}})
        self.assertEqual(set(deploy.load_held()),
                         {WANTS, AUTOSTART, P('.config/systemd/user/graphical-session.target.requires/goose-agent.service')} - {shell})

    def test_adopt_retires_a_held_path_that_is_gone_live(self):
        # TM-36: the turned-off link is absent live; adopt removes it from the repo and the manifest
        self.turn_off()
        self.hold(WANTS)
        code, out, err = self.command('adopt', str(self.home / WANTS))
        self.assertEqual(code, 0, err)
        self.assertIn(f'removed {WANTS} from the repo (review and commit)', out)
        self.assertNotIn(str(WANTS), json.loads(self.manifest.read_text()))
        self.assertFalse((self.tree / WANTS).is_symlink() or (self.tree / WANTS).exists())
        self.assertNotIn(str(WANTS), [str(r) for r in deploy.classify(deploy.load_manifest())])
        self.assertIn('review with', out)

    def test_adopt_still_refuses_a_path_neither_live_nor_tracked(self):
        code, out, err = self.command('adopt', str(self.home / '.config/autostart/none.desktop'))
        self.assertEqual(code, 2)
        self.assertIn('not a live file or directory', err)

    def test_the_diff_still_shows_a_held_path(self):
        self.turn_off()
        self.hold(AUTOSTART)
        code, out, err = self.command('diff')
        self.assertIn('Hidden=true', out)


class OnlyTest(unittest.TestCase):
    """deploy --only PATH...: those pending paths are written, every other one is reported and left alone."""

    LIB = P('.local/lib/xhr1s-mouse-release/hyprland-mouse-release.so')
    OTHER = P('.config/quickshell/shell.qml')
    THIRD = P('.config/hypr/third.lua')

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = Path(self.tmp.name)
        self.home, self.tree = root / 'home', root / 'repo' / 'home'
        for base in (self.home, self.tree):
            for rel in (self.LIB, self.OTHER, self.THIRD):
                (base / rel).parent.mkdir(parents=True, exist_ok=True)
                (base / rel).write_text('old\n')
        (root / 'state').mkdir()
        self.manifest = root / 'state' / 'manifest.json'
        for name, value in (('HOME', self.home), ('TREE', self.tree), ('MANIFEST', self.manifest)):
            patch = mock.patch.object(deploy, name, value)
            patch.start()
            self.addCleanup(patch.stop)
        self.manifest.write_text(json.dumps({str(rel): deploy.fingerprint(self.home / rel)
                                             for rel in (self.LIB, self.OTHER, self.THIRD)}))
        for rel in (self.LIB, self.OTHER, self.THIRD):
            (self.tree / rel).write_text('new\n')

    def command(self, *args):
        out, err = io.StringIO(), io.StringIO()
        refreshed = []
        with mock.patch.object(deploy, 'refresh', lambda steps, no_restart=False, force=False: refreshed.append((steps, no_restart)) or True), \
                mock.patch.object(sys, 'argv', ['goose-deploy', *args]), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = deploy.main()
        self.refreshed = refreshed
        return code, out.getvalue(), err.getvalue()

    def live(self, rel):
        return (self.home / rel).read_text()

    def test_only_the_named_path_is_written_and_the_rest_reported(self):
        code, out, err = self.command('deploy', '--apply', '--no-restart', '--only', str(self.LIB))
        self.assertEqual(code, 0, err)
        self.assertEqual(self.live(self.LIB), 'new\n')
        self.assertEqual(self.live(self.OTHER), 'old\n')
        self.assertEqual(self.live(self.THIRD), 'old\n')
        self.assertIn(f'write  {self.LIB}', out)
        self.assertIn(f'SKIP not selected (--only): {self.OTHER}', out)
        self.assertIn(f'SKIP not selected (--only): {self.THIRD}', out)
        self.assertEqual([no_restart for _, no_restart in self.refreshed], [True])

    def test_the_manifest_records_only_what_was_written(self):
        self.command('deploy', '--apply', '--only', str(self.LIB))
        manifest = json.loads(self.manifest.read_text())
        self.assertEqual(manifest[str(self.LIB)], deploy.fingerprint(self.home / self.LIB))
        states = deploy.classify(manifest)
        self.assertEqual(states[self.LIB], 'in-sync')
        self.assertEqual(states[self.OTHER], 'pending', 'still deployable later')
        self.assertEqual(states[self.THIRD], 'pending')

    def test_the_dry_run_writes_nothing(self):
        code, out, err = self.command('deploy', '--only', str(self.LIB))
        self.assertEqual(code, 0)
        self.assertIn(f'would write  {self.LIB}', out)
        self.assertEqual(self.live(self.LIB), 'old\n')

    def test_several_paths_and_absolute_names(self):
        code, out, err = self.command('deploy', '--apply', '--only', str(self.home / self.OTHER), str(self.THIRD))
        self.assertEqual(code, 0, err)
        self.assertEqual((self.live(self.OTHER), self.live(self.THIRD), self.live(self.LIB)), ('new\n', 'new\n', 'old\n'))

    def test_an_untracked_name_writes_nothing_and_exits_two(self):
        for raw in ('.config/none.txt', '/etc/passwd', '../outside', str(self.LIB.parent)):
            with self.subTest(raw=raw):
                code, out, err = self.command('deploy', '--apply', '--only', str(self.LIB), raw)
                self.assertEqual(code, 2)
                self.assertIn('not a tracked path', err)
                self.assertEqual(self.live(self.LIB), 'old\n')

    def test_drift_on_another_path_does_not_matter(self):
        (self.home / self.OTHER).write_text('edited live\n')
        code, out, err = self.command('deploy', '--apply', '--only', str(self.LIB))
        self.assertEqual(code, 0, err)
        self.assertEqual(self.live(self.OTHER), 'edited live\n')
        self.assertNotIn('SKIP drift', out)

    def test_drift_on_the_named_path_is_skipped_and_exits_one(self):
        (self.home / self.LIB).write_text('edited live\n')
        code, out, err = self.command('deploy', '--apply', '--only', str(self.LIB))
        self.assertEqual(code, 1)
        self.assertEqual(self.live(self.LIB), 'edited live\n')
        self.assertIn(f'SKIP drift (edited outside git; adopt or discard first): {self.LIB}', out)

    def test_a_named_path_already_in_sync_is_a_no_op(self):
        (self.tree / self.LIB).write_text('old\n')
        code, out, err = self.command('deploy', '--apply', '--only', str(self.LIB))
        self.assertEqual(code, 0)
        self.assertNotIn('write  ', out)
        self.assertEqual(self.live(self.OTHER), 'old\n')

    def test_without_only_everything_pending_is_written(self):
        code, out, err = self.command('deploy', '--apply')
        self.assertEqual(code, 0, err)
        self.assertEqual((self.live(self.LIB), self.live(self.OTHER), self.live(self.THIRD)), ('new\n',) * 3)


if __name__ == '__main__':
    unittest.main()
