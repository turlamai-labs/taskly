import test from 'node:test';
import assert from 'node:assert/strict';
import { createRefreshQueue } from '../src/planning-refresh.ts';

const settle = () => new Promise(resolve => setImmediate(resolve));
function deferred() {
  let resolve;
  const promise = new Promise(done => { resolve = done; });
  return { promise, resolve };
}

test('synchronous invalidation bursts coalesce into one read', async () => {
  let reads = 0;
  const queue = createRefreshQueue({ blocked: () => false,
    refresh: async () => { reads++; }, onError: assert.fail });
  for (let i = 0; i < 20; i++) queue.invalidate();
  assert.equal(reads, 0);
  await settle();
  assert.equal(reads, 1);
});

test('operation, open editor and hidden state defer without losing change', async () => {
  let busy = true, editor = true, hidden = true, reads = 0;
  const queue = createRefreshQueue({ blocked: () => busy || editor || hidden,
    refresh: async () => { reads++; }, onError: assert.fail });
  queue.invalidate();
  busy = false; queue.resume(); await settle();
  assert.equal(reads, 0);
  editor = false; queue.resume(); await settle();
  assert.equal(reads, 0);
  hidden = false; queue.resume(); await settle();
  assert.equal(reads, 1);
  queue.resume(); await settle();
  assert.equal(reads, 1);
});

test('block is rechecked before the scheduled read begins', async () => {
  let blocked = false, reads = 0;
  const queue = createRefreshQueue({ blocked: () => blocked,
    refresh: async () => { reads++; }, onError: assert.fail });
  queue.invalidate();
  blocked = true;
  await settle();
  assert.equal(reads, 0);
  blocked = false;
  queue.resume(); await settle();
  assert.equal(reads, 1);
});

test('changes during an in-flight read cause one follow-up, never overlap', async () => {
  const gate = deferred();
  let reads = 0, active = 0;
  const queue = createRefreshQueue({ blocked: () => false,
    refresh: async () => {
      assert.equal(++active, 1);
      if (++reads === 1) await gate.promise;
      active--;
    }, onError: assert.fail });
  queue.invalidate(); await settle();
  assert.equal(reads, 1);
  for (let i = 0; i < 10; i++) queue.invalidate();
  await settle(); assert.equal(reads, 1);
  gate.resolve(); await settle();
  assert.equal(reads, 2); assert.equal(active, 0);
});

test('failure reports once, waits for fresh invalidation', async () => {
  let reads = 0;
  const errors = [];
  const queue = createRefreshQueue({ blocked: () => false,
    refresh: async () => { if (++reads === 1) throw new Error('stale generation'); },
    onError: error => errors.push(error.message) });
  queue.invalidate(); await settle();
  queue.resume(); await settle();
  assert.equal(reads, 1); assert.deepEqual(errors, ['stale generation']);
  queue.invalidate(); await settle();
  assert.equal(reads, 2);
});

test('disposed queue ignores scheduled and late notifications', async () => {
  let reads = 0;
  const queue = createRefreshQueue({ blocked: () => false,
    refresh: async () => { reads++; }, onError: assert.fail });
  queue.invalidate(); queue.dispose(); queue.invalidate(); queue.resume();
  await settle(); assert.equal(reads, 0);
});

test('disposing during a read discards pending follow-up', async () => {
  const gate = deferred();
  let reads = 0;
  const queue = createRefreshQueue({ blocked: () => false,
    refresh: async () => { reads++; await gate.promise; }, onError: assert.fail });
  queue.invalidate(); await settle();
  queue.invalidate(); queue.dispose(); gate.resolve();
  await settle(); assert.equal(reads, 1);
});
