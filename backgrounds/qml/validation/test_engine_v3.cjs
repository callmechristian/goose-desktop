#!/usr/bin/env node
// Run with node test_engine_v3.cjs. The first two lines are QML-only imports;
// the scene math itself runs unchanged in a plain JavaScript context.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');

const enginePath = path.join(__dirname, '..', 'AsciiEngine.js');
const source = fs.readFileSync(enginePath, 'utf8').replace(/^\.pragma library\s*\n/, '')
  .replace(/^\.import "GooseStyle.js" as Goose\s*\n/, '');
const context = vm.createContext({Goose: {
  background: '#0B0C0D', subtle: '#7D8583', accent: '#D98B5F', text: '#EEEAE4'
}});
vm.runInContext(source, context, {filename: enginePath});

function descriptor(id, more = {}) {
  return {kind: 'ascii-preset', id, options: {
    palette: 'goose', seed: 42, grid: {mode: 'auto'}, font_px: 20,
    motion_rate: 1, density: 0.5, ...more
  }};
}
function state(animation, timeMs = 0, other = {}) {
  return {animation, grade: {}, interaction: {level: 'off'}, timeMs,
    canvasX: 0, canvasY: 0, canvasWidth: 640, canvasHeight: 360,
    cursorX: -1000, cursorY: -1000, impulses: [], ...other};
}
function visible(frame) {
  let count = 0;
  for (let i = 0; i < frame.frame.length; i += 2)
    if (frame.frame[i] !== ' ') count++;
  return count;
}
function cells(id, density, more = {}) {
  return context.frameCells(640, 360, state(descriptor(id, {density, ...more})));
}

const fontSizes = [18, 20, 24, 28];
const modern = fontSizes.map(font_px => context.gridMetrics(2560, 1440,
  descriptor('plasma', {font_px}), 2560, 1440, null));
assert(modern.every(metric => metric.cols === modern[0].cols && metric.rows === modern[0].rows));
assert.deepEqual(modern.map(metric => metric.fontPx), fontSizes);
assert(modern[0].cols * modern[0].rows <= 6000);
const old = context.gridMetrics(2560, 1440,
  {kind: 'ascii-preset', id: 'plasma', options: {font_px: 20}}, 2560, 1440, null);
assert(old.legacyGrid && old.fontPx > 20);

const modes = ['low', 'auto', 'high'].map(mode => context.gridMetrics(2560, 1440,
  descriptor('plasma', {grid: {mode}}), 2560, 1440, null));
assert(modes[0].cols * modes[0].rows < modes[1].cols * modes[1].rows);
assert(modes[1].cols * modes[1].rows < modes[2].cols * modes[2].rows);
assert(modes[0].cols * modes[0].rows <= 3000);
assert(modes[2].cols * modes[2].rows <= 12000);
const custom = context.gridMetrics(320, 360,
  descriptor('plasma', {grid: {mode: 'custom', cols: 120, rows: 50}, font_px: 48}),
  2560, 1440, null);
assert.equal(custom.cols, 120);
assert.equal(custom.rows, 50);
assert.equal(custom.fontPx, 48);
assert.equal(custom.cellWidth, 2560 / 120);
const invalid = context.gridMetrics(640, 360,
  descriptor('plasma', {grid: {mode: 'custom', cols: 340, rows: 130}}),
  640, 360, null);
assert.equal(invalid.gridError, 'invalid-grid');
assert(invalid.cols * invalid.rows <= 6000);
const flowLeft = context.gridMetrics(1280, 1440, descriptor('plasma'), 2560, 1440, null);
const flowRight = context.gridMetrics(1280, 1440, descriptor('plasma'), 2560, 1440, null);
assert.equal(flowLeft.cols, flowRight.cols);
assert.equal(flowLeft.rows, flowRight.rows);

for (const id of ['plasma', 'character-rain', 'ember-drift', 'starfield', 'flow-field']) {
  const counts = [0, 0.001, 0.5, 1].map(density => visible(cells(id, density)));
  assert.equal(counts[0], 0, `${id}: 0% coverage must be empty`);
  assert(counts[1] > 0, `${id}: 0.1% coverage must be visible`);
  assert(counts[1] <= counts[2] && counts[2] <= counts[3],
    `${id}: coverage must grow across its range: ${counts}`);
  const frozen = descriptor(id, {motion_rate: 0});
  assert.equal(context.frameCells(640, 360, state(frozen, 0)).frame,
    context.frameCells(640, 360, state(frozen, 5000)).frame,
    `${id}: zero motion rate must freeze the base scene`);
  const moving = descriptor(id, {motion_rate: 1});
  assert.notEqual(context.frameCells(640, 360, state(moving, 0)).frame,
    context.frameCells(640, 360, state(moving, 5000)).frame,
    `${id}: motion rate must affect the scene`);
}

// The native path uses cached scene tables. Its cells must remain identical to
// the direct per-cell path used by Canvas and row-text fallback renderers.
for (const id of ['character-rain', 'ember-drift', 'starfield']) {
  const animation = descriptor(id, {density: 0.43, motion_rate: 1.3});
  const frame = context.frameCells(640, 360, state(animation, 2370));
  const {cols, rows} = frame.metrics;
  const seed = context.seedParts(animation.options);
  const ramp = context.glyphRamp(context.sceneName(animation), animation.options);
  for (let row = 0; row < rows; row++) for (let col = 0; col < cols; col++) {
    const sample = context.presetCell(context.sceneName(animation), col, row,
      cols, rows, 2370, animation.options, seed);
    const intensity = context.clamp(sample[1], 0, 1);
    let glyph = sample[0];
    if (intensity <= 0.07) glyph = ' ';
    else if (glyph === '') glyph = ramp[Math.max(1,
      Math.min(ramp.length - 1, Math.floor(intensity * (ramp.length - 1))))];
    const index = row * cols + col;
    assert.equal(frame.frame[2 * index], glyph, `${id} cell ${col},${row}`);
    assert.equal(frame.frame.charCodeAt(2 * index + 1),
      0xE000 + Math.min(31, Math.floor(intensity * 31)), `${id} tone ${col},${row}`);
  }
}

// Ember Drift draws each ember as one head glyph ('*' or '.') with a dimmer
// tail below it, never as the same glyph stacked on two rows.
for (const time of [0, 1234, 5678, 9999]) {
  const animation = descriptor('ember-drift', {density: 0.5});
  const frame = context.frameCells(1920, 1080, state(animation, time, {canvasWidth: 1920, canvasHeight: 1080}));
  const {cols, rows} = frame.metrics;
  const cell = (col, row) => frame.frame[2 * (row * cols + col)];
  let heads = 0, tails = 0;
  for (let col = 0; col < cols; col++) for (let row = 0; row < rows; row++) {
    const glyph = cell(col, row);
    if (glyph === '*' || glyph === '.') {
      heads++;
      if (row + 1 < rows) {
        const below = cell(col, row + 1);
        assert(below !== '*' && below !== '.', `ember-drift t=${time}: stacked heads at ${col},${row}`);
      }
    } else if (glyph === "'") tails++;
  }
  assert(heads > 100 && tails > 0, `ember-drift t=${time}: heads ${heads}, tails ${tails}`);
}

const pulse = descriptor('plasma', {density: 0});
const click = {x: 320, y: 180, kind: 'click', timeMs: 100};
const interactive = {level: 'playful', click: 'burst', cursor: 'none',
  strength: 1, radius: 100, decay_ms: 500};
const active = context.frameCells(640, 360, state(pulse, 0,
  {effectTimeMs: 150, interaction: interactive, impulses: [click]}));
const expired = context.frameCells(640, 360, state(pulse, 0,
  {effectTimeMs: 700, interaction: interactive, impulses: [click]}));
assert(visible(active) > visible(expired), 'effect time must decay without advancing base time');

// The passive Plasma fast path must encode the same frame as the generic
// interaction path when that path has no active cursor or impulse effect.
for (const pattern of context.plasmaPatternNames) {
  for (const grid of [undefined, {mode: 'auto'}]) {
    const options = {palette: 'goose', seed: 42, speed: 1.1, density: 0.5,
      font_px: 20, pattern, contrast: 1.4};
    if (grid) options.grid = grid;
    const animation = {kind: 'ascii-preset', id: 'plasma', options};
    const passive = context.frameCells(640, 360, state(animation, 1350));
    const inertInteraction = context.frameCells(640, 360, state(animation, 1350,
      {interaction: {level: 'playful', cursor: 'none', click: 'none', drag: 'none', strength: 0}}));
    assert.equal(passive.frame, inertInteraction.frame,
      `${pattern}: passive Plasma glyphs and tones must match the generic path`);
  }
}
// Sparse scenes draw over a built-in still; dense ones, other kinds and a scene
// with its own background colour keep the flat backdrop.
assert.equal(context.backdropStill(descriptor('ember-drift', {}), {}), 'goose-ember.svg');
assert.equal(context.backdropStill(descriptor('starfield', {}), {}), 'dark-aurora.svg');
for (const id of ['plasma', 'flow-field', 'character-rain'])
  assert.equal(context.backdropStill(descriptor(id, {}), {}), '', `${id} keeps its backdrop`);
assert.equal(context.backdropStill(descriptor('ember-drift', {background: '#102030'}), {}), '');
assert.equal(context.backdropStill(descriptor('ember-drift', {}), {background: '#102030'}), '');
assert.equal(context.backdropStill({kind: 'ascii-file', path: '/x.json'}, {}), '');
assert.equal(context.backdropStill(null, {}), '');
console.log('PASS renderer v3: independent grid/font, modes, coverage, motion, Flow, effect time, single-row embers, backdrop stills');
