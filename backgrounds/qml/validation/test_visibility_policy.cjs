#!/usr/bin/env node
// Which outputs animate, for Hyprland snapshots in `hyprctl -j` shape.
// Run with node test_visibility_policy.cjs; prints "VISIBILITY RESULT n passed 0 failed".
// The shell's per-output wiring is checked end to end by outputs_check.py; this
// file covers the pure policy (BackgroundPolicy.js) with fixtures, including the
// live desktop and the user's configuration from 2026-10-02.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const policyPath = path.join(__dirname, '..', 'BackgroundPolicy.js');
const context = vm.createContext({});
vm.runInContext(fs.readFileSync(policyPath, 'utf8').replace(/^\.pragma library\s*\n/, ''), context,
  {filename: policyPath});
const Policy = context;
const fixture = name => JSON.parse(fs.readFileSync(path.join(__dirname, 'fixtures', name), 'utf8'));
const clone = value => JSON.parse(JSON.stringify(value));

const liveConfigText = fs.readFileSync(path.join(__dirname, 'fixtures', 'config-live-2026-10-02.json'), 'utf8');
const liveConfig = Policy.parseConfig(liveConfigText);
const liveDesktop = fixture('hyprland-live-2026-10-02.json');
const RUNNING = Policy.parseRuntime('{"ac":false,"locked":false,"monitors":{"eDP-1":true,"HDMI-A-1":true}}');

// The decision WallpaperOutput makes for every output, from one snapshot.
function desktop(config, hypr, runtime = RUNNING, options = {}) {
  const names = hypr.monitors.map(monitor => monitor.name);
  const own = {};
  for (const name of names) {
    const view = Policy.outputView(name, hypr);
    const workspaceId = Policy.effectiveWorkspaceId(view, (options.origins || {})[name]);
    const selection = Policy.resolve(config, workspaceId);
    own[name] = {view, workspaceId, selection, reasons: Policy.outputReasons({
      config, descriptor: selection.descriptor, workspaceId, view, runtime,
      globalMotion: options.globalMotion !== false, idle: options.idle === true, output: name})};
  }
  const result = {};
  for (const name of names) {
    const item = own[name];
    const members = names.filter(other => item.selection.flowId && own[other].selection.flowId === item.selection.flowId);
    const flow = item.selection.flowId ? Policy.flowMotion(members.map(other => own[other].reasons), false) : null;
    const reasons = Policy.pauseReasons(item.reasons, flow);
    result[name] = {animates: reasons.length === 0, reasons: Array.from(reasons), key: item.selection.key,
      source: item.selection.descriptor.name, workspace: item.workspaceId,
      needsRuntime: item.reasons.eligible
        && (!flow || Policy.flowMotion(members.map(other => own[other].reasons), true).runs)};
  }
  return result;
}

function windowOn(workspace, monitor, extra = {}) {
  return Object.assign({address: '0x' + Math.random().toString(16).slice(2, 10), mapped: true, hidden: false,
    floating: true, pinned: false, fullscreen: 0, monitor, workspace: {id: workspace, name: String(workspace)}}, extra);
}

// The live layout: eDP-1 (id 0) shows workspace 1, HDMI-A-1 (id 1) workspace 2.
function twoMonitors(clients = [], extra = {}) {
  return {
    monitors: [
      Object.assign({id: 0, name: 'eDP-1', x: -6, y: 360, width: 1920, height: 1080, focused: true,
        activeWorkspace: {id: 1, name: '1'}, specialWorkspace: {id: 0, name: ''}}, extra['eDP-1'] || {}),
      Object.assign({id: 1, name: 'HDMI-A-1', x: -2566, y: 0, width: 2560, height: 1440, focused: false,
        reserved: [0, 0, 0, 62], activeWorkspace: {id: 2, name: '2'}, specialWorkspace: {id: 0, name: ''}},
        extra['HDMI-A-1'] || {})],
    workspaces: [{id: 1, name: '1', monitor: 'eDP-1', hasfullscreen: false},
                 {id: 2, name: '2', monitor: 'HDMI-A-1', hasfullscreen: false}].concat(extra.workspaces || []),
    clients,
  };
}

let passed = 0;
function test(name, body) {
  body();
  passed += 1;
  console.log('PASS', name);
}
const animates = (state, name) => state[name].animates;

test('the live configuration validates and resolves every workspace', () => {
  assert.equal(Policy.resolve(liveConfig, 1).key, 'workspace:1');
  assert.equal(Policy.resolve(liveConfig, 1).descriptor.name, 'Ember Drift');
  assert.equal(Policy.resolve(liveConfig, 2).descriptor.name, 'Plasma');
  assert.equal(Policy.resolve(liveConfig, 3).key, 'flow:current-flow');
  assert.equal(Policy.resolve(liveConfig, 4).key, 'flow:current-flow');
  assert.equal(Policy.resolve(liveConfig, 5).key, 'default:5');
  assert.equal(Policy.resolve(liveConfig, -1).key, 'default:-1');
  assert.deepEqual(Array.from(liveConfig.paused_workspaces), []);
});

test('workspace 1 animates its own scene on eDP-1 with the live configuration', () => {
  const state = desktop(liveConfig, twoMonitors([windowOn(1, 0), windowOn(2, 1)]));
  assert.equal(state['eDP-1'].key, 'workspace:1');
  assert.equal(state['eDP-1'].source, 'Ember Drift');
  assert.ok(animates(state, 'eDP-1') && animates(state, 'HDMI-A-1'));
});

test('focus never pauses an output', () => {
  const hypr = twoMonitors([windowOn(1, 0), windowOn(2, 1)]);
  const focusedLaptop = desktop(liveConfig, hypr);
  hypr.monitors[0].focused = false;
  hypr.monitors[1].focused = true;
  const focusedExternal = desktop(liveConfig, hypr);
  assert.deepEqual(focusedExternal, focusedLaptop);
  assert.ok(animates(focusedExternal, 'eDP-1') && animates(focusedExternal, 'HDMI-A-1'));
});

test('the captured live desktop: a fullscreen window on workspace 1 pauses eDP-1 only', () => {
  const state = desktop(liveConfig, liveDesktop);
  const fullscreenOnLaptop = liveDesktop.clients.some(client => client.workspace.id === 1 && client.fullscreen);
  assert.equal(animates(state, 'eDP-1'), !fullscreenOnLaptop);
  if (fullscreenOnLaptop) assert.deepEqual(state['eDP-1'].reasons, ['fullscreen']);
  assert.ok(animates(state, 'HDMI-A-1'));
  // Leaving fullscreen while keeping the whole screen (a borderless game) still hides it.
  const borderless = clone(liveDesktop);
  borderless.clients.forEach(client => { client.fullscreen = 0; client.fullscreenClient = 0; });
  borderless.workspaces.forEach(workspace => { workspace.hasfullscreen = false; });
  if (fullscreenOnLaptop) assert.deepEqual(desktop(liveConfig, borderless)['eDP-1'].reasons, ['covered']);
  // Back in a window, the wallpaper shows around it.
  const windowed = clone(borderless);
  windowed.clients.forEach(client => {
    if (client.size[0] >= 1920) { client.at = [314, 600]; client.size = [1280, 720]; }
  });
  const after = desktop(liveConfig, windowed);
  assert.ok(animates(after, 'eDP-1') && animates(after, 'HDMI-A-1'));
});

test('a window covering an output without fullscreen or maximize pauses only that output', () => {
  // A borderless game on eDP-1 (-6,360 1920x1080), fullscreen 0.
  const game = windowOn(1, 0, {at: [-6, 360], size: [1920, 1080], xwayland: true});
  const state = desktop(liveConfig, twoMonitors([game, windowOn(2, 1)]));
  assert.deepEqual(state['eDP-1'].reasons, ['covered']);
  assert.ok(animates(state, 'HDMI-A-1'));
  assert.ok(!state['eDP-1'].needsRuntime, 'a covered output needs no helper');
  // Its one-pixel border may sit inside the screen.
  game.at = [-5, 361]; game.size = [1918, 1078];
  assert.deepEqual(desktop(liveConfig, twoMonitors([game]))['eDP-1'].reasons, ['covered']);
  // Larger than the screen still covers it; three pixels short does not.
  game.at = [-20, 340]; game.size = [1960, 1120];
  assert.deepEqual(desktop(liveConfig, twoMonitors([game]))['eDP-1'].reasons, ['covered']);
  game.at = [-6, 360]; game.size = [1917, 1080];
  assert.ok(animates(desktop(liveConfig, twoMonitors([game])), 'eDP-1'));
  // On another workspace, hidden, or on the other monitor's workspace: no effect.
  assert.ok(animates(desktop(liveConfig, twoMonitors([windowOn(5, 0, {at: [-6, 360], size: [1920, 1080]})])), 'eDP-1'));
  assert.ok(animates(desktop(liveConfig, twoMonitors([windowOn(1, 0, {at: [-6, 360], size: [1920, 1080], hidden: true})])), 'eDP-1'));
  const elsewhere = desktop(liveConfig, twoMonitors([windowOn(2, 1, {at: [-6, 360], size: [1920, 1080]})]));
  assert.ok(animates(elsewhere, 'eDP-1') && animates(elsewhere, 'HDMI-A-1'));
  // Pinned or on the open special workspace, it covers its own output.
  const pinned = desktop(liveConfig, twoMonitors([windowOn(9, 0, {pinned: true, at: [-6, 360], size: [1920, 1080]})]));
  assert.deepEqual(pinned['eDP-1'].reasons, ['covered']);
  const special = {id: -98, name: 'special:magic'};
  const scratch = windowOn(-98, 1, {workspace: special, at: [-2566, 0], size: [2560, 1440]});
  assert.deepEqual(desktop(liveConfig, twoMonitors([scratch], {'HDMI-A-1': {specialWorkspace: special}}))['HDMI-A-1'].reasons,
    ['covered']);
  // Quickshell hands lists inside lastIpcObject over as array-like sequences.
  const sequence = values => Object.assign({length: values.length}, values);
  assert.deepEqual(Array.from(Policy.numberList(sequence([-6, 360]), 2)), [-6, 360]);
  assert.equal(Policy.numberList(sequence([-6, 'x']), 2), null);
  assert.equal(Policy.numberList([1, 2, 3], 2), null);
  const sequenced = desktop(liveConfig, twoMonitors([windowOn(1, 0, {at: sequence([-6, 360]), size: sequence([1920, 1080])})],
    {'HDMI-A-1': {reserved: sequence([0, 0, 0, 62])}}));
  assert.deepEqual(sequenced['eDP-1'].reasons, ['covered']);
  assert.deepEqual(desktop(liveConfig, twoMonitors([windowOn(2, 1, {at: [-2566, 0], size: [2560, 1378]})],
    {'HDMI-A-1': {reserved: sequence([0, 0, 0, 62])}}))['HDMI-A-1'].reasons, ['covered']);
  // Fullscreen and maximized name the obstruction first.
  assert.deepEqual(desktop(liveConfig, twoMonitors([Object.assign({}, game, {at: [-6, 360], size: [1920, 1080], fullscreen: 2})]))['eDP-1'].reasons,
    ['fullscreen']);
});

test('a window filling the work area above a bar covers the output', () => {
  // HDMI-A-1 reserves 62 px at the bottom ([left, top, right, bottom]).
  const filling = windowOn(2, 1, {at: [-2566, 0], size: [2560, 1378]});
  const state = desktop(liveConfig, twoMonitors([filling]));
  assert.deepEqual(state['HDMI-A-1'].reasons, ['covered']);
  assert.ok(animates(state, 'eDP-1'));
  // The live floating windows and a tiled one inside 14 px gaps leave it in view.
  assert.ok(animates(desktop(liveConfig, twoMonitors([windowOn(2, 1, {at: [-2552, 14], size: [2532, 1350]})])), 'HDMI-A-1'));
  assert.ok(animates(desktop(liveConfig, liveDesktop), 'HDMI-A-1'));
  filling.size = [2560, 1300];
  assert.ok(animates(desktop(liveConfig, twoMonitors([filling])), 'HDMI-A-1'));
});

test('scaled and rotated monitors cover by their logical size', () => {
  // A 2560x1600 panel at scale 1.25 rotated 90 degrees: 1280 x 2048 logical.
  const rotated = {id: 0, name: 'eDP-1', x: 0, y: 0, width: 2560, height: 1600, scale: 1.25, transform: 1,
    reserved: [0, 0, 0, 0], activeWorkspace: {id: 1, name: '1'}, specialWorkspace: {id: 0, name: ''}};
  const hypr = {monitors: [rotated], workspaces: [], clients: [windowOn(1, 0, {at: [0, 0], size: [1280, 2048]})]};
  assert.equal(Policy.outputView('eDP-1', hypr).obstruction, 'covered');
  hypr.clients[0].size = [2048, 1280];
  assert.equal(Policy.outputView('eDP-1', hypr).obstruction, '');
  const area = Policy.workArea(rotated);
  assert.deepEqual([area.x, area.y, area.width, area.height], [0, 0, 1280, 2048]);
  assert.equal(Policy.workArea({x: 0, y: 0}), null, 'unknown geometry covers nothing');
  assert.equal(Policy.outputView('eDP-1', {monitors: [Object.assign({}, rotated, {width: undefined})],
    clients: [windowOn(1, 0, {at: [-100, -100], size: [9000, 9000]})]}).obstruction, '');
});

test('floating and tiled windows that leave the wallpaper in view never pause', () => {
  const state = desktop(liveConfig, twoMonitors([
    windowOn(1, 0, {at: [8, 368], size: [1900, 1000], floating: false}),
    windowOn(1, 0, {at: [430, 506], size: [1103, 669]}),
    windowOn(2, 1, {at: [-2552, 14], size: [2532, 1352], floating: false})]));
  assert.ok(animates(state, 'eDP-1') && animates(state, 'HDMI-A-1'));
});

test('maximized (mode 1), fullscreen (mode 2) and both (mode 3) pause only their output', () => {
  for (const [mode, reason] of [[1, 'maximized'], [2, 'fullscreen'], [3, 'fullscreen']]) {
    const state = desktop(liveConfig, twoMonitors([windowOn(1, 0, {fullscreen: mode}), windowOn(2, 1)]));
    assert.deepEqual(state['eDP-1'].reasons, [reason], `mode ${mode}`);
    assert.ok(animates(state, 'HDMI-A-1'), `mode ${mode} on eDP-1 leaves HDMI-A-1`);
  }
  const external = desktop(liveConfig, twoMonitors([windowOn(1, 0), windowOn(2, 1, {fullscreen: 1})]));
  assert.ok(animates(external, 'eDP-1'));
  assert.deepEqual(external['HDMI-A-1'].reasons, ['maximized']);
});

test('windows on other workspaces, hidden or unmapped do not pause', () => {
  const state = desktop(liveConfig, twoMonitors([
    windowOn(5, 0, {fullscreen: 2}),
    windowOn(1, 0, {fullscreen: 2, hidden: true}),
    windowOn(1, 0, {fullscreen: 1, mapped: false})]));
  assert.ok(animates(state, 'eDP-1'));
});

test('a pinned maximized window covers its own output on any workspace', () => {
  const state = desktop(liveConfig, twoMonitors([windowOn(7, 0, {pinned: true, fullscreen: 1})]));
  assert.deepEqual(state['eDP-1'].reasons, ['maximized']);
  assert.ok(animates(state, 'HDMI-A-1'));
});

test('an open special workspace pauses its output only while it shows a fullscreen or maximized window', () => {
  const special = {id: -98, name: 'special:magic'};
  const window = windowOn(-98, 1, {workspace: special, fullscreen: 1});
  const closed = desktop(liveConfig, twoMonitors([window]));
  assert.ok(animates(closed, 'HDMI-A-1'));
  const open = desktop(liveConfig, twoMonitors([window], {'HDMI-A-1': {specialWorkspace: special}}));
  assert.deepEqual(open['HDMI-A-1'].reasons, ['maximized']);
  assert.ok(animates(open, 'eDP-1'));
  window.fullscreen = 0;
  assert.ok(animates(desktop(liveConfig, twoMonitors([window], {'HDMI-A-1': {specialWorkspace: special}})), 'HDMI-A-1'));
});

test('a workspace fullscreen flag pauses before the window list catches up', () => {
  const hypr = twoMonitors([]);
  hypr.workspaces[0].hasfullscreen = true;
  const state = desktop(liveConfig, hypr);
  assert.deepEqual(state['eDP-1'].reasons, ['fullscreen']);
  assert.ok(animates(state, 'HDMI-A-1'));
});

test('Quickshell placeholder workspace IDs (-1) are covered until Hyprland replies', () => {
  const ref = (native, ipc) => { const value = Policy.workspaceRef(native, ipc); return value && Object.assign({}, value); };
  assert.deepEqual(ref({id: -1, name: '1'}, {id: 1, name: '1'}), {id: 1, name: '1'});
  assert.deepEqual(ref({id: 2, name: '2'}, {id: 9, name: '9'}), {id: 2, name: '2'});
  assert.deepEqual(ref(null, {id: 1, name: '1'}), {id: 1, name: '1'});
  // A reply from before a workspace switch names another workspace: the
  // placeholder's own name decides, not the stale reply.
  assert.deepEqual(ref({id: -1, name: '3'}, {id: 2, name: '2'}), {id: 3, name: '3'});
  // No reply yet: a regular workspace's name is its ID.
  assert.deepEqual(ref({id: -1, name: '1'}, null), {id: 1, name: '1'});
  assert.deepEqual(ref({id: -1, name: '1'}, {}), {id: 1, name: '1'});
  // Named and special workspaces keep the placeholder and match by name.
  assert.deepEqual(ref({id: -1, name: 'special:magic'}, null), {id: -1, name: 'special:magic'});
  assert.deepEqual(ref({id: -1, name: 'web'}, {id: 2, name: '2'}), {id: -1, name: 'web'});
  assert.deepEqual(ref({id: -1, name: '0'}, null), {id: -1, name: '0'});
  assert.equal(Policy.workspaceRef(null, null), null);
  // Without a repaired ID the old shell resolved workspace -1, the default still.
  assert.equal(Policy.resolve(liveConfig, -1).descriptor.name, 'GoOSe Ember');
  // A window whose workspace kept the placeholder still matches by name.
  const hypr = twoMonitors([windowOn(1, 0, {workspace: {id: -1, name: '1'}, fullscreen: 2})]);
  assert.deepEqual(desktop(liveConfig, hypr)['eDP-1'].reasons, ['fullscreen']);
});

test('the Show Desktop workspace keeps the wallpaper of the workspace it came from', () => {
  const hypr = twoMonitors([], {'eDP-1': {activeWorkspace: {id: -1337, name: 'mouse-free-eDP-1-1'}}});
  const state = desktop(liveConfig, hypr, RUNNING, {origins: {'eDP-1': 1}});
  assert.equal(state['eDP-1'].key, 'workspace:1');
  assert.ok(animates(state, 'eDP-1'));
});

test('lock and display state: unknown never pauses, locked pauses all, a dark display pauses itself', () => {
  const hypr = twoMonitors([windowOn(1, 0), windowOn(2, 1)]);
  const unknown = desktop(liveConfig, hypr, Policy.unknownRuntime());
  assert.ok(animates(unknown, 'eDP-1') && animates(unknown, 'HDMI-A-1'));
  const locked = desktop(liveConfig, hypr, Policy.parseRuntime(
    '{"ac":true,"locked":true,"monitors":{"eDP-1":true,"HDMI-A-1":true}}'));
  assert.deepEqual(locked['eDP-1'].reasons, ['locked']);
  assert.deepEqual(locked['HDMI-A-1'].reasons, ['locked']);
  assert.ok(locked['eDP-1'].needsRuntime, 'the helper keeps running to see the unlock');
  const dark = desktop(liveConfig, hypr, Policy.parseRuntime(
    '{"ac":true,"locked":false,"monitors":{"eDP-1":false,"HDMI-A-1":true}}'));
  assert.deepEqual(dark['eDP-1'].reasons, ['display-off']);
  assert.ok(animates(dark, 'HDMI-A-1'));
});

test('battery power holds every output only on positive evidence, and keeps the helper running', () => {
  const hypr = twoMonitors([windowOn(1, 0), windowOn(2, 1)]);
  const sample = (ac, reason) => Policy.parseRuntime(JSON.stringify({ac, locked: false,
    monitors: {'eDP-1': true, 'HDMI-A-1': true}, lockSource: 'goose-lock', reason}));
  for (const reason of ['battery-discharging', 'battery-power']) {
    const state = desktop(liveConfig, hypr, sample(false, reason));
    assert.deepEqual(state['eDP-1'].reasons, ['on-battery'], reason);
    assert.deepEqual(state['HDMI-A-1'].reasons, ['on-battery'], reason);
    assert.ok(state['eDP-1'].needsRuntime && state['HDMI-A-1'].needsRuntime,
      'the helper keeps running to see the charger');
  }
  for (const reason of ['power-unknown', 'power-conflict', 'power-unavailable', '']) {
    const state = desktop(liveConfig, hypr, sample(false, reason));
    assert.ok(animates(state, 'eDP-1') && animates(state, 'HDMI-A-1'), `${reason || 'no reason'} never pauses`);
  }
  assert.ok(animates(desktop(liveConfig, hypr, sample(true, '')), 'eDP-1'), 'mains power animates');
  // Older samples without a reason (and the shell's fixtures) never pause for power.
  assert.ok(animates(desktop(liveConfig, hypr, RUNNING), 'eDP-1'));
  // A covered output stays covered on battery; the reasons combine.
  const covered = desktop(liveConfig, twoMonitors([windowOn(1, 0, {fullscreen: 2})]), sample(false, 'battery-discharging'));
  assert.deepEqual(covered['eDP-1'].reasons, ['fullscreen', 'on-battery']);
});

test('helper samples that establish nothing pause nothing', () => {
  const hypr = twoMonitors([windowOn(1, 0), windowOn(2, 1)]);
  // /proc unreadable: the helper reports locked with lockSource "unknown".
  const lockUnknown = Policy.parseRuntime('{"ac":true,"locked":true,"lockSource":"unknown",' +
    '"monitors":{"eDP-1":true,"HDMI-A-1":true},"reason":"lock-state-unavailable"}');
  assert.equal(lockUnknown.locked, false);
  const state = desktop(liveConfig, hypr, lockUnknown);
  assert.ok(animates(state, 'eDP-1') && animates(state, 'HDMI-A-1'));
  // A Hyprland request failed or timed out (0.4 s, a busy compositor): locked,
  // every known output off, reason compositor-unavailable.
  const stalled = Policy.parseRuntime('{"ac":true,"locked":true,"lockSource":"unknown",' +
    '"monitors":{"eDP-1":false,"HDMI-A-1":false},"reason":"compositor-unavailable"}');
  assert.deepEqual(Object.keys(stalled.monitors), []);
  const after = desktop(liveConfig, hypr, stalled);
  assert.ok(animates(after, 'eDP-1') && animates(after, 'HDMI-A-1'));
  // Positive evidence still pauses: GoOSe lock held, a dark display, a closed lid.
  const gooseLocked = Policy.parseRuntime('{"ac":true,"locked":true,"lockSource":"goose-lock",' +
    '"monitors":{"eDP-1":true,"HDMI-A-1":true},"reason":""}');
  assert.deepEqual(desktop(liveConfig, hypr, gooseLocked)['eDP-1'].reasons, ['locked']);
  const lid = Policy.parseRuntime('{"ac":true,"locked":false,"lockSource":"goose-lock",' +
    '"monitors":{"eDP-1":false,"HDMI-A-1":true},"reason":"lid-closed"}');
  const docked = desktop(liveConfig, hypr, lid);
  assert.deepEqual(docked['eDP-1'].reasons, ['display-off']);
  assert.ok(animates(docked, 'HDMI-A-1'));
  assert.ok(docked['eDP-1'].needsRuntime, 'the helper keeps running to see the lid open');
});

test('ten minutes without input holds every output and stops the helper', () => {
  const hypr = twoMonitors([windowOn(1, 0), windowOn(2, 1)]);
  const idle = desktop(liveConfig, hypr, RUNNING, {idle: true});
  assert.deepEqual(idle['eDP-1'].reasons, ['idle']);
  assert.deepEqual(idle['HDMI-A-1'].reasons, ['idle']);
  assert.ok(!idle['eDP-1'].needsRuntime && !idle['HDMI-A-1'].needsRuntime);
  const back = desktop(liveConfig, hypr, RUNNING, {idle: false});
  assert.ok(animates(back, 'eDP-1') && animates(back, 'HDMI-A-1'));
  const flow = {'eDP-1': {activeWorkspace: {id: 4, name: '4'}}, 'HDMI-A-1': {activeWorkspace: {id: 3, name: '3'}}};
  const flowIdle = desktop(liveConfig, twoMonitors([], flow), RUNNING, {idle: true});
  assert.ok(!animates(flowIdle, 'eDP-1') && !animates(flowIdle, 'HDMI-A-1'));
});

test('the runtime helper is needed exactly while some output could animate', () => {
  const visible = desktop(liveConfig, twoMonitors([windowOn(1, 0), windowOn(2, 1)]));
  assert.ok(visible['eDP-1'].needsRuntime && visible['HDMI-A-1'].needsRuntime);
  const covered = desktop(liveConfig, twoMonitors([windowOn(1, 0, {fullscreen: 2}), windowOn(2, 1, {fullscreen: 1})]));
  assert.ok(!covered['eDP-1'].needsRuntime && !covered['HDMI-A-1'].needsRuntime);
});

test('settings hold a visible output: modes, the motion switch and still sources', () => {
  const hypr = twoMonitors([windowOn(1, 0)]);
  const off = clone(liveConfig); off.mode = 'off';
  assert.deepEqual(desktop(off, hypr)['eDP-1'].reasons, ['motion-off']);
  const empty = clone(liveConfig); empty.mode = 'empty';
  const emptyState = desktop(empty, hypr);
  assert.deepEqual(emptyState['eDP-1'].reasons, ['workspace-has-windows']);
  assert.ok(animates(emptyState, 'HDMI-A-1'));
  const paused = clone(liveConfig); paused.paused_workspaces = [1];
  const pausedState = desktop(paused, hypr);
  assert.deepEqual(pausedState['eDP-1'].reasons, ['workspace-animation-paused']);
  assert.ok(animates(pausedState, 'HDMI-A-1'));
  assert.deepEqual(desktop(liveConfig, hypr, RUNNING, {globalMotion: false})['eDP-1'].reasons, ['global-motion-off']);
  const still = desktop(liveConfig, twoMonitors([], {'eDP-1': {activeWorkspace: {id: 5, name: '5'}}}));
  assert.deepEqual(still['eDP-1'].reasons, ['static-image']);
});

test('a Flow keeps its shared clock while one member is covered', () => {
  const flow = {'eDP-1': {activeWorkspace: {id: 4, name: '4'}}, 'HDMI-A-1': {activeWorkspace: {id: 3, name: '3'}}};
  const both = desktop(liveConfig, twoMonitors([], flow));
  assert.equal(both['eDP-1'].key, 'flow:current-flow');
  assert.ok(animates(both, 'eDP-1') && animates(both, 'HDMI-A-1'));
  const covered = desktop(liveConfig, twoMonitors([windowOn(3, 1, {fullscreen: 2})], flow));
  assert.deepEqual(covered['HDMI-A-1'].reasons, ['fullscreen']);
  assert.ok(animates(covered, 'eDP-1'), 'the visible member keeps animating');
  const held = clone(liveConfig); held.paused_workspaces = [4];
  const heldState = desktop(held, twoMonitors([], flow));
  assert.deepEqual(heldState['eDP-1'].reasons, ['workspace-animation-paused']);
  assert.deepEqual(heldState['HDMI-A-1'].reasons, ['flow-member-paused'], 'a held member holds the group');
  const allCovered = desktop(liveConfig, twoMonitors([windowOn(3, 1, {fullscreen: 2}), windowOn(4, 0, {fullscreen: 1})], flow));
  assert.ok(!allCovered['eDP-1'].needsRuntime && !allCovered['HDMI-A-1'].needsRuntime);
});

test('an output Hyprland has not described yet waits', () => {
  const state = desktop(liveConfig, {monitors: [{id: 0, name: 'eDP-1'}], workspaces: [], clients: []});
  assert.deepEqual(state['eDP-1'].reasons.slice(0, 1), ['workspace-unknown']);
  assert.ok(!state['eDP-1'].needsRuntime);
});

console.log(`VISIBILITY RESULT ${passed} passed 0 failed`);
