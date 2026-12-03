import { test } from 'node:test';
import assert from 'node:assert/strict';
import { runTask } from '../src/processors.js';

test('cpu task returns a digest', async () => {
  const r = await runTask({ type: 'cpu', payload: { rounds: 10 } });
  assert.equal(r.rounds, 10);
  assert.equal(r.digest.length, 16);
});

test('report task aggregates numbers', async () => {
  const r = await runTask({ type: 'report', payload: { items: [1, 2, 3, 'x'] } });
  assert.deepEqual(r, { count: 3, sum: 6, avg: 2 });
});

test('unknown task type throws', async () => {
  await assert.rejects(runTask({ type: 'nope' }), /unknown task type/);
});
