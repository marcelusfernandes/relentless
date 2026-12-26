import assert from 'node:assert/strict';
import test from 'node:test';
import { durationText, stageTotals, stageVisits } from './stage_time.mjs';

test('accumulates a repeated stage without inflating the age of the current visit', () => {
  const history = [
    { to: 'review', at: '2026-12-25T09:00:00Z' },
    { to: 'in-progress', at: '2026-12-25T09:15:00Z' },
    { to: 'review', at: '2026-12-25T09:55:00Z' },
  ];
  const visits = stageVisits(history, 'review', Date.parse('2026-12-25T10:00:00Z'));
  const totals = stageTotals(visits);
  assert.equal(visits[2].durationMs, 5 * 60_000);
  assert.deepEqual(totals.get('review'), { durationMs: 20 * 60_000, current: true });
  assert.deepEqual(totals.get('in-progress'), { durationMs: 40 * 60_000, current: false });
});

test('formats short demo visits and long stays without rounding up', () => {
  assert.equal(durationText(0), '0 s');
  assert.equal(durationText(125), 'menos de 1 s');
  assert.equal(durationText(9000), '9 s');
  assert.equal(durationText(62_000), '1 min 2 s');
  assert.equal(durationText(3_600_000), '1 h');
  assert.equal(durationText(5_459_999), '1 h 30 min');
  assert.equal(durationText(95_000_000), '1 d 2 h');
  assert.equal(durationText(null), 'Indisponível');
});

test('keeps repeated stage visits in order with exact durations and leaves history untouched', () => {
  const history = Object.freeze([
    Object.freeze({ from: 'todo', to: 'review', at: '2026-03-01T10:00:00.001Z', actor: 'ana' }),
    Object.freeze({ from: 'review', to: 'in-progress', at: '2026-03-01T10:01:30.123Z', actor: 'rui' }),
    Object.freeze({ from: 'in-progress', to: 'review', at: '2026-03-01T10:03:30.456Z', actor: 'ana' }),
  ]);
  const now = Date.parse('2026-03-01T10:04:00.789Z');

  assert.deepEqual(stageVisits(history, 'review', now), [
    { ...history[0], durationMs: 90_122, current: false },
    { ...history[1], durationMs: 120_333, current: false },
    { ...history[2], durationMs: 30_333, current: true },
  ]);
});

test('returns no stage visits when there is no history', () => {
  assert.deepEqual(stageVisits([], 'todo', 0), []);
});

test('preserves zero durations for a closed visit and the current visit', () => {
  const at = '2026-03-01T10:00:00.000Z';
  const history = [
    { from: 'todo', to: 'in-progress', at, actor: 'ana' },
    { from: 'in-progress', to: 'review', at, actor: 'rui' },
  ];

  assert.deepEqual(stageVisits(history, 'review', Date.parse(at)), [
    { ...history[0], durationMs: 0, current: false },
    { ...history[1], durationMs: 0, current: true },
  ]);
});

test('measures elapsed time across a daylight saving offset change', () => {
  const history = [
    { from: 'todo', to: 'in-progress', at: '2026-03-08T01:59:59.000-05:00', actor: 'ana' },
    { from: 'in-progress', to: 'review', at: '2026-03-08T03:00:01.000-04:00', actor: 'rui' },
  ];
  const now = Date.parse('2026-03-08T07:00:04.000Z');

  assert.deepEqual(stageVisits(history, 'review', now), [
    { ...history[0], durationMs: 2_000, current: false },
    { ...history[1], durationMs: 3_000, current: true },
  ]);
});

test('leaves the last duration unknown when the snapshot has moved to another stage', () => {
  const history = [
    { from: 'todo', to: 'in-progress', at: '2026-03-01T10:00:00.000Z', actor: 'ana' },
    { from: 'in-progress', to: 'review', at: '2026-03-01T10:01:00.000Z', actor: 'rui' },
  ];
  const now = Date.parse('2026-03-01T10:02:00.000Z');

  assert.deepEqual(stageVisits(history, 'in-progress', now), [
    { ...history[0], durationMs: 60_000, current: false },
    { ...history[1], durationMs: null, current: false },
  ]);
});

test('uses null for intervals with an invalid timestamp and recovers for the next valid interval', () => {
  const history = [
    { from: 'todo', to: 'in-progress', at: '2026-03-01T10:00:00.000Z', actor: 'ana' },
    { from: 'in-progress', to: 'review', at: 'invalid', actor: 'rui' },
    { from: 'review', to: 'in-progress', at: '2026-03-01T10:02:00.000Z', actor: 'ana' },
  ];
  const now = Date.parse('2026-03-01T10:03:00.000Z');

  assert.deepEqual(stageVisits(history, 'in-progress', now), [
    { ...history[0], durationMs: null, current: false },
    { ...history[1], durationMs: null, current: false },
    { ...history[2], durationMs: 60_000, current: true },
  ]);
});

test('uses null when the clock is invalid or precedes the current visit', () => {
  const visit = { from: 'todo', to: 'in-progress', at: '2026-03-01T10:00:00.001Z', actor: 'ana' };
  const earlier = Date.parse('2026-03-01T10:00:00.000Z');
  const expected = [{ ...visit, durationMs: null, current: true }];

  assert.deepEqual(stageVisits([visit], 'in-progress', earlier), expected);
  assert.deepEqual(stageVisits([visit], 'in-progress', NaN), expected);
});
