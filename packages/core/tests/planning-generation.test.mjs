import test from 'node:test';
import assert from 'node:assert/strict';
import { bindPlanningGeneration } from '../src/planning-generation.ts';

test('old workspace and deferred callbacks never adopt a new generation', async () => {
  let active = 1;
  const requests = [];
  const post = async (path, body) => {
    requests.push({ path, body });
    if (body.args.generation !== active) throw new Error('Stale planning database generation.');
    return { ok: true };
  };
  const first = bindPlanningGeneration(post, 1);
  const lateDelete = () => first('delete', { id: 42 });
  await first('detail', { id: 42 });
  active = 2;
  const second = bindPlanningGeneration(post, 2);
  await second('detail', { id: 42 });
  await assert.rejects(lateDelete, /Stale/);
  await assert.rejects(() => first('save', { id: 42, draft: {} }), /Stale/);
  await second('delete', { id: 42 });
  assert.deepEqual(requests.map(r => r.body.args.generation), [1, 2, 1, 1, 2]);
  assert.ok(requests.every(r => r.path === 'api/host/planning_candidate'));
  assert.deepEqual(requests[2].body, { method: 'delete', args: { generation: 1, payload: { id: 42 } } });
});

test('invalid generation cannot construct a task client', () => {
  for (const bad of [undefined, null, -1, 1.5, NaN, Infinity, Number.MAX_SAFE_INTEGER + 1, '2']) {
    assert.throws(() => bindPlanningGeneration(async () => {}, bad), /Invalid/);
  }
  assert.doesNotThrow(() => bindPlanningGeneration(async () => {}, 0));
});
