#!/usr/bin/env python3
"""The real picker (shell.qml), offscreen, on a scratch config:

  1. desktop-background-picker --workspace 1 starts it on workspace 1;
  2. a second launch (--workspace 2, --motion, --default), as Settings' rows make, finds it by its
     exact config file and opens that target through the `background-picker` IPC target;
  3. through its view, workspace 1 gets Plasma in cyan with a brighter exposure: Apply runs the
     CLI on the scratch config, the view reloads and has nothing left to apply;
  4. a change made elsewhere (the CLI, as the dock's desktop tools do) reloads the view;
  5. "Use the default" (its confirm dialog, accepted) removes workspace 1's own wallpaper, and
     the view follows the default with nothing left to apply, even over unapplied edits;
  6. workspace 3 (in current-flow with workspace 4) takes the default still: Apply asks to end
     the group, and once accepted workspace 3 follows the default and the group is gone;
  7. with a CLI that can't start, the picker shows "Can't read your backgrounds" instead of
     loading forever.

Nothing reaches the desktop session: a scratch HOME, a private runtime directory (no instance
registers beside the user's, and `quickshell list/ipc` see only these), no session bus, no
Wayland or Hyprland, the software renderer; every process started here is stopped by pid.

    python3 check_picker_live.py [--keep]
"""
import argparse
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
from queue import Empty, Queue

HERE = Path(__file__).resolve().parent
PICKER = HERE.parent
BACKGROUNDS = PICKER.parent
REPO = BACKGROUNDS.parent
KIT = REPO / 'home/.local/lib/goose-style'
NATIVE = REPO / 'home/.config/xhr1s-backgrounds/native'
LAUNCHER = REPO / 'home/.local/bin/desktop-background-picker'
QUICKSHELL = shutil.which('quickshell') or '/usr/bin/quickshell'
SKIP = {'validation', 'style', 'shaders', 'GooseStyle.js', '__pycache__'}

HARNESS = r'''
import QtQuick
import Quickshell
import "PickerModel.js" as Model
ShellRoot {
    id: harness
    property int step: 0
    function find(o, name, depth) {
        depth = depth || 0
        if (!o || depth > 40) return null
        if (o.objectName === name) return o
        let d = []
        try { d = o.data || [] } catch (e) { return null }
        for (let i = 0; i < d.length; ++i) {
            const r = find(d[i], name, depth + 1)
            if (r) return r
        }
        return null
    }
    PickerShell { id: shell }
    Timer {
        interval: 100
        repeat: true
        running: true
        onTriggered: {
            const v = shell.picker
            if (harness.step === 0 && v.loaded && v.targetKey === "workspace:1") {
                v.setDraft(Model.chooseSource(v.draft, v.shown, {source: "preset", preset: "plasma"}))
                v.edit("options.palette", "cyan")
                v.edit("grade.exposure", 0.5)
                console.log("STEP plan " + JSON.stringify(v.plan.commands))
                v.apply()
                harness.step = 1
            } else if (harness.step === 1 && !v.busy && (v.doneText || v.applyError)) {
                console.log("STEP applied " + JSON.stringify({done: v.doneText, error: v.applyError}))
                harness.step = 2
            } else if (harness.step === 2 && !v.dirty && v.savedDraft.preset === "plasma") {
                const saved = v.config.workspaces["1"]
                console.log("STEP synced " + JSON.stringify({dirty: v.dirty, edited: v.edited, footer: v.footerStatus.text,
                    saved: [saved.animation.id, saved.animation.options.palette, saved.grade.exposure]}))
                console.log("READY_EXTERNAL")
                harness.step = 3
            } else if (harness.step === 3 && v.config.workspaces["2"] && v.config.workspaces["2"].grade.exposure === 0.3) {
                console.log("STEP external reload")
                v.edit("options.palette", "amber")              // an edit Use the default replaces
                harness.find(v, "resetDialog").ask(v.target)
                harness.step = 4
            } else if (harness.step === 4 && harness.find(v, "resetDialog").opened) {
                harness.find(v, "resetDialog").accept()
                harness.step = 5
            } else if (harness.step === 5 && !v.busy && !v.config.workspaces["1"] && v.draft.source === "still" && !v.dirty) {
                console.log("STEP reset " + JSON.stringify({target: v.targetKey, source: v.draft.source, done: v.doneText}))
                v.selectTarget("workspace:3")
                harness.step = 6
            } else if (harness.step === 6 && v.targetKey === "workspace:3" && v.target && v.target.flowId === "current-flow") {
                // The default still: what workspace 3 shows without its group.
                v.setDraft(Model.chooseSource(v.draft, v.shown, {source: "still", still: "ember"}))
                console.log("STEP flow plan " + JSON.stringify(v.plan.commands))
                v.apply()
                harness.step = 7
            } else if (harness.step === 7 && harness.find(v, "endGroupDialog").opened) {
                console.log("STEP end group " + JSON.stringify(harness.find(v, "endGroupDialog").text))
                harness.find(v, "endGroupDialog").accept()
                harness.step = 8
            } else if (harness.step === 8 && !v.busy && v.config && Object.keys(v.config.flows).length === 0 && !v.dirty) {
                console.log("RESULT " + JSON.stringify({reset: true, target: v.targetKey, flows: Object.keys(v.config.flows),
                                                        own3: !!v.config.workspaces["3"], source: v.draft.source}))
                harness.step = 9
            }
        }
    }
}
'''


def environment(home, runtime, scratch):
    env = {k: v for k, v in os.environ.items()
           if k not in ('WAYLAND_DISPLAY', 'HYPRLAND_INSTANCE_SIGNATURE', 'DISPLAY', 'DBUS_SESSION_BUS_ADDRESS',
                        'QT_QPA_PLATFORMTHEME', 'XDG_CONFIG_HOME', 'XDG_DATA_HOME', 'XDG_STATE_HOME', 'XDG_CACHE_HOME',
                        'QML_IMPORT_PATH', 'GOOSE_BACKGROUND_TARGET')}
    env.update(HOME=str(home), XDG_RUNTIME_DIR=runtime, QT_QPA_PLATFORM='offscreen', QT_QUICK_BACKEND='software',
               NO_AT_BRIDGE='1', GOOSE_BACKGROUND_CLI=str(scratch / 'desktop-background'),
               GOOSE_BACKGROUND_CONFIG=str(scratch / 'config.json'), GOOSE_BACKGROUND_ASSETS=str(scratch / 'assets'))
    return env


def install_picker(directory, main=None):
    """The picker as goose-deploy installs it, its links pointing at the repo's kit and shaders."""
    directory.mkdir(parents=True)
    for path in PICKER.iterdir():
        if path.name not in SKIP and path.is_file():
            shutil.copy2(path, directory / path.name)
    (directory / 'style').symlink_to(KIT, target_is_directory=True)
    (directory / 'GooseStyle.js').symlink_to(KIT / 'GooseStyle.js')
    (directory / 'shaders').symlink_to(BACKGROUNDS / 'qml/shaders', target_is_directory=True)
    if main:
        shutil.copy2(directory / 'shell.qml', directory / 'PickerShell.qml')
        (directory / 'main.qml').write_text(main)


def scratch_config(scratch):
    assets = scratch / 'assets'
    assets.mkdir(parents=True, mode=0o700)
    for name in ('goose-ember.svg', 'dark-aurora.svg'):
        shutil.copy2(BACKGROUNDS / 'assets' / name, assets / name)
    text = (HERE / 'fixture-config.json').read_text().replace(str(BACKGROUNDS / 'assets'), str(assets))
    (scratch / 'config.json').write_text(text)
    (scratch / 'config.json').chmod(0o600)
    cli = scratch / 'desktop-background'
    cli.write_text('#!/usr/bin/bash\nexec /usr/bin/python3 %s --config %s --assets %s "$@"\n'
                   % (BACKGROUNDS / 'backgroundctl.py', scratch / 'config.json', assets))
    cli.chmod(0o755)


def status(pid, env):
    result = subprocess.run([QUICKSHELL, 'ipc', '--pid', str(pid), 'call', 'background-picker', 'status'],
                            capture_output=True, text=True, timeout=10, env=env)
    try:
        return json.loads(result.stdout) if result.returncode == 0 else None
    except ValueError:
        return None


def wait_for(predicate, timeout, what):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        value = predicate()
        if value:
            return value
        time.sleep(0.25)
    raise AssertionError('timed out waiting for ' + what)


def stop(process):
    if process and process.poll() is None:
        os.kill(process.pid, signal.SIGKILL)       # Quickshell's graceful exit can crash in teardown
        process.wait(timeout=10)


def launcher_and_ipc(temp, env, failures):
    picker = Path(env['HOME']) / '.config/xhr1s-backgrounds/picker'
    install_picker(picker)
    (picker.parent / 'native').symlink_to(NATIVE, target_is_directory=True)
    log = open(temp / 'live-picker.log', 'w')
    process = subprocess.Popen([sys.executable, str(LAUNCHER), '--workspace', '1'], env=env, stdout=log,
                               stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
    try:
        first = wait_for(lambda: (lambda s: s if s and s.get('loaded') else None)(status(process.pid, env)), 60,
                         'the picker to start and load')
        print('started  ', json.dumps(first))
        if first.get('target') != 'workspace:1':
            failures.append(f"started on {first.get('target')!r}, not workspace:1")
        for args, key, field in ((['--workspace', '2'], 'workspace:2', 'target'), (['--motion'], 'motion', 'page'),
                                 (['--default'], 'default', 'target'), (['--workspace', '1'], 'workspace:1', 'target')):
            launch = subprocess.run([sys.executable, str(LAUNCHER), *args], env=env, capture_output=True, text=True,
                                    timeout=30)
            shown = wait_for(lambda: (lambda s: s if s and s.get(field) == key else None)(status(process.pid, env)), 15,
                             f'the open picker to show {key}')
            print('relaunch ', ' '.join(args), '->', json.dumps(shown), launch.stderr.strip())
            if launch.returncode != 0:
                failures.append(f"relaunch {' '.join(args)} exited {launch.returncode}")
        listed = subprocess.run([QUICKSHELL, 'list', '--all', '--json'], capture_output=True, text=True, env=env)
        count = sum(1 for item in json.loads(listed.stdout or '[]') if item.get('config_path', '').endswith('picker/shell.qml'))
        if count != 1:
            failures.append(f'{count} pickers are running after the relaunches, not one')
    finally:
        stop(process)
        log.close()


def apply_through_view(temp, env, scratch, failures):
    surface = temp / 'harness'
    install_picker(surface, HARNESS)
    run_env = dict(env, QML_IMPORT_PATH=str(NATIVE), GOOSE_BACKGROUND_TARGET='workspace:1')
    process = subprocess.Popen([QUICKSHELL, '-p', str(surface / 'main.qml'), '--no-color'], env=run_env,
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, text=True)
    lines, result = [], None
    queue = Queue()
    reader = threading.Thread(target=lambda: [queue.put(line.rstrip('\n')) for line in process.stdout], daemon=True)
    reader.start()
    try:
        deadline = time.monotonic() + 90
        while time.monotonic() < deadline and result is None:
            try:
                line = queue.get(timeout=0.5)
            except Empty:
                if process.poll() is not None:
                    break
                continue
            lines.append(line)
            if 'STEP ' in line:
                print('harness  ', line.split('STEP ', 1)[1][:220])
            if 'READY_EXTERNAL' in line:
                # The dock's desktop tools and the CLI change the config behind the picker's back.
                subprocess.run([env['GOOSE_BACKGROUND_CLI'], '--no-notify', '--workspace', '2', 'grade',
                                'exposure', '0.3'], check=True, env=env, timeout=30)
            if 'RESULT ' in line:
                result = line.split('RESULT ', 1)[1]
    finally:
        stop(process)
        (temp / 'harness.log').write_text('\n'.join(lines))
    print('harness  ', 'RESULT', result)
    try:
        finished = json.loads(result or '{}')
    except ValueError:
        finished = {}
    if finished.get('reset') is not True or finished.get('target') != 'workspace:3' or finished.get('own3'):
        failures.append('the view did not finish: ' + str(result))
    config = json.loads((scratch / 'config.json').read_text())
    print('config    workspace 1 after Use the default:', config['workspaces'].get('1', 'none (the default)'))
    print('config    flows after workspace 3 took the default:', sorted(config['flows']))
    if '1' in config['workspaces']:
        failures.append('workspace 1 kept its own wallpaper after Use the default')
    if config['flows'] or '3' in config['workspaces']:
        failures.append('workspace 3 did not leave current-flow for the default: '
                        + json.dumps({'flows': sorted(config['flows']), 'own3': '3' in config['workspaces']}))
    planned = [line.split('STEP flow plan ', 1)[1] for line in lines if 'STEP flow plan ' in line]
    if planned != ['[["workspace","reset","3"]]']:
        failures.append(f'workspace 3 planned {planned}, not a `workspace reset 3`')
    synced = [json.loads(line.split('STEP synced ', 1)[1]) for line in lines if 'STEP synced ' in line]
    if not synced or synced[0].get('saved') != ['plasma', 'cyan', 0.5] or synced[0].get('dirty'):
        failures.append(f'Apply did not save plasma in cyan at exposure 0.5 for workspace 1: {synced}')
    warnings = [line for line in lines if ' WARN' in line and 'HYPRLAND_INSTANCE_SIGNATURE' not in line
                and 'quickshell.hyprland.ipc' not in line]   # no Hyprland here, by design
    for line in warnings[:10]:
        print('warning  ', line.strip()[:240])
    if warnings:
        failures.append(f'{len(warnings)} QML warnings in the harness log')


def missing_cli(temp, env, failures):
    """A CLI that can't start (Quickshell's Process then never reports `exited`) is a load error."""
    home = temp / 'home-missing'
    picker = home / '.config/xhr1s-backgrounds/picker'
    install_picker(picker)
    run_env = dict(env, HOME=str(home), QML_IMPORT_PATH=str(NATIVE),
                   GOOSE_BACKGROUND_CLI=str(temp / 'no-such-desktop-background'))
    log = open(temp / 'missing-cli.log', 'w')
    process = subprocess.Popen([QUICKSHELL, '-p', str(picker / 'shell.qml'), '--no-color'], env=run_env, stdout=log,
                               stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
    try:
        shown = wait_for(lambda: (lambda s: s if s and s.get('error') else None)(status(process.pid, run_env)), 60,
                         'the picker to report the missing CLI')
        print('missing  ', json.dumps(shown))
        if shown.get('loaded') or "couldn't start" not in shown.get('error', ''):
            failures.append(f'a CLI that cannot start was not reported: {shown}')
    except AssertionError as error:
        failures.append(str(error))
    finally:
        stop(process)
        log.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--keep', action='store_true', help='keep the scratch directory (logs, config)')
    args = parser.parse_args()
    temp = Path(tempfile.mkdtemp(prefix='goose-picker-live-', dir='/tmp'))
    runtime = tempfile.mkdtemp(prefix='goose-qs-rt-', dir='/tmp')     # short: socket paths are limited
    os.chmod(runtime, 0o700)
    failures = []
    try:
        home = temp / 'home'
        scratch = temp / 'scratch'
        scratch_config(scratch)
        env = environment(home, runtime, scratch)
        launcher_and_ipc(temp, env, failures)
        apply_through_view(temp, env, scratch, failures)
        missing_cli(temp, env, failures)
    finally:
        shutil.rmtree(runtime, True)
        if args.keep:
            print('kept', temp)
        else:
            shutil.rmtree(temp, True)
    print('FAIL' if failures else 'PASS', *failures, sep='\n  ' if failures else '')
    return 1 if failures else 0


if __name__ == '__main__':
    sys.exit(main())
