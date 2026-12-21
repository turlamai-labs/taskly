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

test('only explicit legacy owner permits legacy boot; never activates', async () => {
  const { client, calls } = fixture({ owner: 'legacy' });
  assert.deepEqual(await client.resolve(), { owner: 'legacy' });
  assert.deepEqual(calls.map(c => c.body.method), ['owner-status']);
});

test('planning activation returns the exact validated immutable generation', async () => {
  const response = { mode: 'active', generation: 3 };
  const { client, calls } = fixture({ owner: 'planning' }, response);
  const boot = await client.resolve();
  response.generation = 99;
  assert.deepEqual(boot, { owner: 'planning', activation: { mode: 'active', generation: 3 } });
  assert.ok(Object.isFrozen(boot));
  assert.ok(Object.isFrozen(boot.activation));
  assert.deepEqual(calls.map(c => c.body.method), ['owner-status', 'startup-activate']);
});

test('all recovery outcomes remain planning, without opening legacy', async () => {
  for (const mode of ['selection-unavailable', 'selection-missing', 'selection-invalid',
    'legacy-present', 'legacy-missing', 'legacy-invalid', 'fresh']) {
    const { client, calls } = fixture({ owner: 'planning' }, { mode, generation: 0 });
    assert.deepEqual(await client.resolve(), { owner: 'planning', activation: { mode, generation: 0 } });
    assert.equal(calls.length, 2);
  }
});

test('invalid owner or transport failure cannot fall back or activate', async () => {
  for (const response of [null, [], {}, { owner: 'v5' }, { owner: 'legacy', path: 'secret' }, new Error('offline')]) {
    const { client, calls } = fixture(response);
    await assert.rejects(() => client.resolve());
    assert.equal(calls.length, 1);
  }
});

test('invalid activation is rejected, not converted to legacy or active', async () => {
  for (const response of [null, [], {}, { mode: 'selection-present', generation: 1 },
    { mode: 'active', generation: 0 }, { mode: 'active', generation: '1' },
    { mode: 'active', generation: -1 }, { mode: 'active', generation: 1.5 },
    { mode: 'active', generation: Number.MAX_SAFE_INTEGER + 1 },
    { mode: 'fresh', generation: NaN }, { mode: 'fresh', generation: Infinity },
    { mode: 'active', generation: 1, path: 'secret' }, new Error('busy transport')]) {
    const { client, calls } = fixture({ owner: 'planning' }, response);
    await assert.rejects(() => client.resolve());
    assert.equal(calls.length, 2);
  }
});

test('retry is explicit and cannot mutate prior startup outcome', async () => {
  const { client, calls } = fixture({ owner: 'planning' },
    { mode: 'selection-unavailable', generation: 0 },
    { mode: 'active', generation: 1 });
  const initial = await client.resolve();
  assert.equal(calls.length, 2);
  const next = await client.activate();
  assert.deepEqual(initial.activation, { mode: 'selection-unavailable', generation: 0 });
  assert.deepEqual(next, { mode: 'active', generation: 1 });
  assert.deepEqual(calls.map(c => c.body.method), ['owner-status', 'startup-activate', 'startup-activate']);
});

test('popup binding reads status only and never activates', async () => {
  for (const [response, expected] of [[{ enabled: false }, null], [{ enabled: true, generation: 7 }, 7]]) {
    const { client, calls } = fixture({ owner: 'planning' }, response);
    assert.equal(await client.owner(), 'planning');
    assert.equal(await client.boundGeneration(), expected);
    assert.deepEqual(calls.map(c => c.body.method), ['owner-status', 'status']);
  }
});
test('invalid popup binding fails closed', async () => {
  for (const response of [null, {}, { enabled: false, generation: 1 }, { enabled: true },
    { enabled: true, generation: 0 }, { enabled: true, generation: '1' },
    { enabled: true, generation: 1.5 }, { enabled: true, generation: Number.MAX_SAFE_INTEGER + 1 },
    { enabled: true, generation: 1, path: 'hidden' }, new Error('offline')]) {
    const { client, calls } = fixture(response);
    await assert.rejects(() => client.boundGeneration());
    assert.deepEqual(calls.map(c => c.body.method), ['status']);
  }
});
