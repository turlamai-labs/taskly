import test from 'node:test';
import assert from 'node:assert/strict';
import { createPlanningStartup } from '../src/planning-startup.ts';

function fixture(...responses) {
  const calls = [];
  const client = createPlanningStartup(async (path, body) => {
    calls.push({ path, body });
    assert.equal(path, 'api/host/planning_candidate');
    assert.deepEqual(body.args, {});
    assert.ok(responses.length, 'unexpected extra request');
    const response = responses.shift();
    if (response instanceof Error) throw response;
    return response;
  });
  return { client, calls };
}

test('planning activation returns the exact validated immutable generation', async () => {
  const response = { mode: 'active', generation: 3 };
  const { client, calls } = fixture(response);
  const activation = await client.activate();
  response.generation = 99;
  assert.deepEqual(activation, { mode: 'active', generation: 3 });
  assert.ok(Object.isFrozen(activation));
  assert.deepEqual(calls.map(c => c.body.method), ['startup-activate']);
});

test('all recovery outcomes are reported as they are', async () => {
  for (const mode of ['selection-unavailable', 'selection-missing', 'selection-invalid', 'legacy-present', 'legacy-missing', 'legacy-invalid', 'fresh']) {
    const { client, calls } = fixture({ mode, generation: 0 });
    assert.deepEqual(await client.activate(), { mode, generation: 0 });
    assert.equal(calls.length, 1);
  }
});

test('invalid activation or transport failure is rejected, never converted to active', async () => {
  for (const response of [null, [], {}, {}, new Error('busy transport'),
    { mode: 'selection-present', generation: 1 },
    { mode: 'active', generation: 0 }, { mode: 'active', generation: '1' },
    { mode: 'active', generation: -1 }, { mode: 'active', generation: 1.5 },
    { mode: 'active', generation: Number.MAX_SAFE_INTEGER + 1 },
    { mode: 'fresh', generation: NaN }, { mode: 'fresh', generation: Infinity },
    { mode: 'active', generation: 1, path: 'secret' }]) {
    const { client, calls } = fixture(response);
    await assert.rejects(() => client.activate());
    assert.equal(calls.length, 1);
  }
});

test('retry is explicit and cannot mutate a prior startup outcome', async () => {
  const { client, calls } = fixture({ mode: 'selection-unavailable', generation: 0 }, { mode: 'active', generation: 1 });
  const initial = await client.activate();
  assert.equal(calls.length, 1);
  const next = await client.activate();
  assert.deepEqual(initial, { mode: 'selection-unavailable', generation: 0 });
  assert.deepEqual(next, { mode: 'active', generation: 1 });
  assert.deepEqual(calls.map(c => c.body.method), ['startup-activate', 'startup-activate']);
});
