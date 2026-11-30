#!/usr/bin/env node
// node test_picker_model.cjs: the picker's pure state (PickerModel.js) without Qt. The file's
// first line is a QML-only pragma; the rest runs unchanged in a plain JavaScript context.
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const modelPath = path.join(__dirname, '..', 'PickerModel.js');
const M = vm.createContext({});
vm.runInContext(fs.readFileSync(modelPath, 'utf8').replace(/^\.pragma library\s*\n/, ''), M, {filename: modelPath});
const config = JSON.parse(fs.readFileSync(path.join(__dirname, 'fixture-config.json'), 'utf8'));
const monitors = [
  {name: 'HDMI-A-1', model: 'DELL S2817Q', x: -2566, y: 0, width: 2560, height: 1440, workspace: 2, focused: true},
  {name: 'eDP-1', model: '', x: -6, y: 360, width: 1920, height: 1080, workspace: 1, focused: false},
];
const workspaces = [{id: 1, name: '1', monitor: 'eDP-1'}, {id: 2, name: '2', monitor: 'HDMI-A-1'}];
const plain = value => JSON.parse(JSON.stringify(value));
const targets = M.buildTargets(config, workspaces, monitors, 2, []);
const target = key => M.findTarget(targets, key);
const planFor = (key, draft) => { const t = target(key); return plain(M.plan(t, t.shown, t.base, draft)); };
const draftOf = key => M.draftFrom(target(key).shown);
let passed = 0;
function test(name, body) { body(); passed++; }

test('every workspace that is open, configured or in a group is listed, workspace 1 always', () => {
  assert.deepEqual(plain(targets.workspaces.map(t => t.key)), ['workspace:1', 'workspace:2', 'workspace:3', 'workspace:4']);
  const empty = M.buildTargets({version: 3, mode: 'visible', default: config.default, workspaces: {}, flows: {}}, [], [], 0, []);
  assert.deepEqual(plain(empty.workspaces.map(t => t.key)), ['workspace:1']);
  const extra = M.buildTargets(config, workspaces, monitors, 2, [7]);
  assert.ok(extra.workspaces.some(t => t.key === 'workspace:7'));
  assert.equal(target('workspace:1').where, 'Shown on the laptop screen');
  assert.equal(target('workspace:2').where, 'Shown on DELL S2817Q');
  assert.equal(target('workspace:3').flowId, 'current-flow');
  assert.equal(target('workspace:3').subtitle, 'Flow field · current-flow');
  assert.equal(target('workspace:3').base, config.default, 'a Flow member is edited from a copy of the default');
  assert.deepEqual(plain(targets.shared.map(t => t.key)), ['default', 'flow:current-flow']);
  assert.equal(target('default').title, 'Other workspaces');
  // A group is named by its workspaces, as Settings names it; its ID follows its wallpaper.
  assert.equal(target('flow:current-flow').title, 'Workspaces 3 and 4');
  assert.equal(target('flow:current-flow').subtitle, 'Flow field · current-flow');
});

test("a member of a two-workspace group knows leaving ends it, and what the other one shows then", () => {
  const t = target('workspace:3');
  assert.equal(t.endsGroup, true);
  assert.deepEqual(plain(t.partners), [{id: 4, own: false, label: 'GoOSe Ember'}]);
  assert.equal(M.partnersAfter(t), 'workspace 4 goes back to the default, GoOSe Ember');
  const owned = JSON.parse(JSON.stringify(config));
  owned.workspaces['4'] = JSON.parse(JSON.stringify(config.workspaces['2']));
  assert.equal(M.partnersAfter(M.findTarget(M.buildTargets(owned, workspaces, monitors, 2, []), 'workspace:3')),
               'workspace 4 goes back to its own wallpaper, Plasma');
  const three = JSON.parse(JSON.stringify(config));
  three.flows['current-flow'].workspace_ids.push(5);
  three.flows['current-flow'].output_slots['5'] = {connector: 'DP-1'};
  const member = M.findTarget(M.buildTargets(three, workspaces, monitors, 2, []), 'workspace:3');
  assert.equal(member.endsGroup, false);
  assert.equal(M.partnersAfter(member), 'workspaces 4 and 5 keep sharing it');
  assert.equal(M.partnersAfter(target('workspace:1')), '', 'not in a group');
});

test('a Flow member whose draft is its fallback leaves the group: Apply always has a command', () => {
  // Workspace 3 shows the group's Flow field; the GoOSe Ember still is the default it falls back to.
  for (const key of ['workspace:3', 'workspace:4']) {
    const t = target(key);
    const draft = M.chooseSource(M.draftFrom(t.shown), t.shown, {source: 'still', still: 'ember'});
    const result = planFor(key, draft);
    assert.equal(result.dirty, true, key);
    assert.deepEqual(result.commands, [['workspace', 'reset', String(t.id)]], key + ': `workspace reset` takes no target');
  }
  // With a hidden wallpaper of its own, a write that changes nothing takes it out of the group.
  const owned = JSON.parse(JSON.stringify(config));
  owned.workspaces['3'] = JSON.parse(JSON.stringify(config.default));
  owned.workspaces['3'].name = 'Aurora';
  owned.workspaces['3'].poster = owned.workspaces['3'].poster.replace('goose-ember.svg', 'dark-aurora.svg');
  owned.workspaces['3'].grade.exposure = 0.25;
  const t = M.findTarget(M.buildTargets(owned, workspaces, monitors, 2, []), 'workspace:3');
  let draft = M.chooseSource(M.draftFrom(t.shown), t.shown, {source: 'still', still: 'aurora'});
  draft = M.withValue(draft, 'grade.exposure', 0.25);
  assert.deepEqual(plain(M.plan(t, t.shown, t.base, draft)).commands, [['--workspace', '3', 'grade', 'exposure', '0.25']]);
  // Anything else still writes its own copy, and the group's own wallpaper never needs this.
  assert.deepEqual(planFor('flow:current-flow', M.chooseSource(draftOf('flow:current-flow'), target('flow:current-flow').shown,
                                                               {source: 'still', still: 'ember'})).commands,
                   [['--flow', 'current-flow', 'preset', 'ember']]);
});

test("animates() is the wallpaper's own rule (BackgroundPolicy.isAnimated)", () => {
  const policyPath = path.join(__dirname, '..', '..', 'qml', 'BackgroundPolicy.js');
  const P = vm.createContext({});
  vm.runInContext(fs.readFileSync(policyPath, 'utf8').replace(/^\.pragma library\s*\n/, ''), P, {filename: policyPath});
  const still = config.default, scene = config.workspaces['1'];
  const variants = [still, scene, config.flows['current-flow'].wallpaper, null,
    Object.assign({}, still, {interaction: Object.assign({}, still.interaction, {level: 'subtle', input_mode: 'desktop', click: 'ripple'})}),
    Object.assign({}, still, {interaction: Object.assign({}, still.interaction, {level: 'subtle', input_mode: 'passive', click: 'ripple'})}),
    Object.assign({}, still, {animation: {kind: 'gif', path: '/x/animation.gif'}}),
    Object.assign({}, still, {animation: {kind: 'ascii-file', path: '/x/a.asciiwall'}}),
    Object.assign({}, still, {animation: {kind: 'ascii-3d', model: {kind: 'builtin', id: 'cube'}, options: {spin_deg_s: 0}}}),
    Object.assign({}, still, {animation: {kind: 'ascii-3d', model: {kind: 'builtin', id: 'cube'}, options: {spin_deg_s: 12}}}),
    Object.assign({}, still, {animation: {kind: 'ascii-3d', model: {kind: 'builtin', id: 'cube'}, options: {spin_deg_s: 0}},
                              interaction: Object.assign({}, still.interaction, {level: 'playful', cursor: 'tilt'})})];
  for (const wall of variants)
    assert.equal(M.animates(wall), wall ? P.isAnimated(wall) : false, JSON.stringify(wall && wall.animation));
  assert.equal(M.animates(config.workspaces['1']), true);
  assert.equal(M.animates(config.default), false, 'the GoOSe Ember still holds still');
});

test('an untouched draft has nothing to apply, for every target', () => {
  for (const t of targets.workspaces.concat(targets.shared)) {
    const result = planFor(t.key, M.draftFrom(t.shown));
    assert.equal(result.dirty, false, t.key);
    assert.deepEqual(result.commands, [], t.key);
  }
});

test('workspace 1: one changed field is one command for workspace 1', () => {
  const draft = M.withValue(draftOf('workspace:1'), 'options.palette', 'cyan');
  assert.deepEqual(planFor('workspace:1', draft).commands, [['--workspace', '1', 'ascii-options', 'palette', 'cyan']]);
});

test('workspace 1: a new scene sends every option, then the grade against the reset one', () => {
  let draft = M.chooseSource(draftOf('workspace:1'), target('workspace:1').shown, {source: 'preset', preset: 'plasma'});
  assert.equal(draft.grade.exposure, 0, 'a new scene starts from a neutral grade');
  draft = M.withValue(draft, 'grade.exposure', 0.5);
  draft = M.withValue(draft, 'interaction.level', 'subtle');
  draft = M.withValue(draft, 'interaction.cursor', 'attract');
  const commands = planFor('workspace:1', draft).commands;
  assert.deepEqual(commands[0].slice(0, 6), ['--workspace', '1', 'ascii-options', '--preset', 'plasma', 'palette']);
  assert.ok(commands[0].includes('pattern') && commands[0].includes('resolution'));
  assert.deepEqual(commands.slice(1), [
    ['--workspace', '1', 'grade', 'exposure', '0.5'],
    ['--workspace', '1', 'interaction', 'level', 'subtle'],
    ['--workspace', '1', 'interaction', 'cursor', 'attract'],
  ]);
});

test('choosing the saved scene again brings back its settings', () => {
  const t = target('workspace:2');
  let draft = M.chooseSource(M.draftFrom(t.shown), t.shown, {source: 'preset', preset: 'starfield'});
  draft = M.chooseSource(draft, t.shown, {source: 'preset', preset: 'plasma'});
  assert.equal(draft.options.charset, 'dots');
  assert.equal(planFor('workspace:2', draft).dirty, false);
});

test('a Flow member gets its own copy: the whole scene, from the default', () => {
  const draft = M.withValue(draftOf('workspace:3'), 'options.motion_rate', 2);
  const result = planFor('workspace:3', draft);
  assert.equal(result.dirty, true);
  assert.deepEqual(result.commands[0].slice(0, 5), ['--workspace', '3', 'ascii-options', '--preset', 'flow-field']);
  assert.ok(result.commands[0].join(' ').includes('motion_rate 2'));
  assert.ok(!result.commands[0].includes('resolution'), 'a migrated scene keeps its glyph sizing');
});

test('editing the group itself sends only what changed', () => {
  const draft = M.withValue(draftOf('flow:current-flow'), 'options.palette', 'amber');
  assert.deepEqual(planFor('flow:current-flow', draft).commands, [['--flow', 'current-flow', 'ascii-options', 'palette', 'amber']]);
});

test('a glyph size edit ends legacy sizing, so the grid is saved too', () => {
  const draft = M.withValue(draftOf('flow:current-flow'), 'options.font_px', 24);
  assert.equal(draft.options.legacyGrid, false);
  assert.deepEqual(planFor('flow:current-flow', draft).commands,
                   [['--flow', 'current-flow', 'ascii-options', 'resolution', 'auto', 'font_px', '24']]);
});

test('the default takes a built-in still; a different still resets nothing else', () => {
  const draft = M.chooseSource(draftOf('default'), target('default').shown, {source: 'still', still: 'aurora'});
  assert.deepEqual(planFor('default', draft).commands, [['--default', 'preset', 'aurora']]);
});

test('3D objects: a new built-in sends its controls, another keeps them and resets the grade', () => {
  let draft = M.chooseSource(draftOf('workspace:1'), target('workspace:1').shown, {source: 'model', model: 'torus'});
  draft = M.withValue(draft, 'modelOptions.spin_deg_s', -12);
  const commands = planFor('workspace:1', draft).commands;
  assert.deepEqual(commands[0].slice(0, 5), ['--workspace', '1', 'model-options', '--builtin', 'torus']);
  assert.ok(commands[0].join(' ').includes('spin_deg_s -12'));
  draft = M.withValue(draft, 'grade.glow', 0.3);
  const cube = M.chooseModel(draft, target('workspace:1').shown, 'cube');
  assert.equal(cube.modelOptions.spin_deg_s, -12);
  assert.equal(cube.grade.glow, 0);
});

test('files are imported on Apply; their timing follows the import', () => {
  const t = target('workspace:2');
  let gif = M.chooseSource(M.draftFrom(t.shown), t.shown, {source: 'gif', file: '/home/me/loop.gif'});
  gif = M.withValue(gif, 'mediaInterval', 1000);
  assert.deepEqual(planFor('workspace:2', gif).commands,
                   [['--workspace', '2', 'import', '/home/me/loop.gif'], ['--workspace', '2', 'interval', '1000']]);
  const loop = M.chooseSource(M.draftFrom(t.shown), t.shown, {source: 'loop', file: '/home/me/rain.asciiwall'});
  assert.deepEqual(planFor('workspace:2', loop).commands, [['--workspace', '2', 'ascii', 'file', '/home/me/rain.asciiwall']]);
  const model = M.chooseSource(M.draftFrom(t.shown), t.shown, {source: 'model', file: '/home/me/goose.obj'});
  const commands = planFor('workspace:2', model).commands;
  assert.deepEqual(commands[0], ['--workspace', '2', 'ascii', 'model', '/home/me/goose.obj']);
  assert.deepEqual(commands[1].slice(0, 3), ['--workspace', '2', 'model-options']);
  assert.equal(M.previewAnimation(model).kind, 'none', 'a model is prepared before it can be previewed');
  const pending = M.chooseSource(M.draftFrom(t.shown), t.shown, {source: 'image'});
  assert.equal(planFor('workspace:2', pending).valid, false, 'an image without a file cannot apply');
});

test('interaction: effects a source cannot use are off, and the order suits backgroundctl', () => {
  let draft = draftOf('workspace:1');
  draft = M.withValue(draft, 'interaction.level', 'playful');
  draft = M.withValue(draft, 'interaction.input_mode', 'desktop');
  draft = M.withValue(draft, 'interaction.click', 'ripple');
  draft = M.withValue(draft, 'interaction.cursor', 'tilt');          // 3D only
  const effective = plain(M.effectiveInteraction(draft));
  assert.equal(effective.cursor, 'none');
  assert.equal(effective.click, 'ripple');
  assert.deepEqual(planFor('workspace:1', draft).commands.map(c => c[3]), ['level', 'input_mode', 'click']);
  const off = M.withValue(draft, 'interaction.level', 'off');
  assert.equal(M.effectiveInteraction(off).input_mode, 'passive');
  assert.equal(planFor('workspace:1', off).dirty, false, 'off with leftovers saves nothing new');
});

test('invalid fields block Apply with a message each', () => {
  let draft = M.withValue(draftOf('workspace:1'), 'options.seed', '12ab');
  draft = M.withValue(draft, 'grade.midtone', '#80808');
  draft = M.withValue(draft, 'options.grid.mode', 'custom');
  draft = M.withValue(draft, 'options.grid.cols', 340);
  draft = M.withValue(draft, 'options.grid.rows', 130);
  const result = planFor('workspace:1', draft);
  assert.equal(result.valid, false);
  assert.deepEqual(Object.keys(result.problems).sort(), ['grid', 'midtone', 'seed']);
  let model = M.chooseSource(draftOf('workspace:1'), target('workspace:1').shown, {source: 'model', model: 'cube'});
  model = M.withValue(model, 'modelOptions.ramp', 'x');
  for (const axis of ['light_x', 'light_y', 'light_z']) model = M.withValue(model, 'modelOptions.' + axis, 0);
  assert.deepEqual(Object.keys(planFor('workspace:1', model).problems).sort(), ['light', 'ramp']);
});

test('an imported model cannot move to one workspace of its group', () => {
  const flowWall = JSON.parse(JSON.stringify(config.flows['current-flow'].wallpaper));
  flowWall.animation = {kind: 'ascii-3d', model: {kind: 'prepared', path: '/x/mesh.json'}, options: {palette: 'goose', font_px: 20,
                        spin_deg_s: 12, zoom: 1, ramp: ' .:-=+*#%@'}};
  const t = Object.assign({}, target('workspace:3'), {shown: flowWall});
  const result = plain(M.plan(t, t.shown, t.base, M.withValue(M.draftFrom(flowWall), 'modelOptions.zoom', 1.5)));
  assert.ok(result.problems.source);
  assert.deepEqual(result.commands, []);
});

test("the preview canvas is the target screen, or a group's screens together", () => {
  assert.deepEqual(plain(M.canvasFor(target('workspace:1'), monitors)), {width: 1920, height: 1080});
  assert.deepEqual(plain(M.canvasFor(target('workspace:2'), monitors)), {width: 2560, height: 1440});
  assert.deepEqual(plain(M.canvasFor(target('flow:current-flow'), monitors)), {width: 2566 + 1914, height: 1440});
  assert.deepEqual(plain(M.canvasFor(target('workspace:4'), monitors)), {width: 2560, height: 1440}, 'not shown: the focused screen');
});

test("workspace 1 behind Quickshell's placeholder ID is still workspace 1", () => {
  assert.equal(M.workspaceId({id: -1, name: '1'}, {id: 1, name: '1'}), 1, "Hyprland's reply wins");
  assert.equal(M.workspaceId({id: -1, name: '1'}, null), 1, 'a numeric name is the last resort');
  assert.equal(M.workspaceId({id: -1, name: '1'}, {id: 2, name: '2'}), 1, 'a stale reply for another workspace loses');
  assert.equal(M.workspaceId({id: -1, name: 'notes'}, {id: 4, name: 'other'}), 0);
  assert.equal(M.workspaceId({id: 2, name: '2'}, {id: 7}), 2, 'a real ID stays');
  assert.equal(M.workspaceId({id: -1, name: 'mouse-free-1'}, null), 0);
  assert.equal(M.workspaceId(null, null), 0);
  assert.equal(M.regularWorkspace(1, '1'), true);
  assert.equal(M.regularWorkspace(-98, 'special:scratch'), false);
  assert.equal(M.regularWorkspace(1001, 'mouse-free-1'), false);
});

console.log(`PASS picker model: ${passed} checks`);
