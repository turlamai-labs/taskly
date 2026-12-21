import test from 'node:test';
import assert from 'node:assert/strict';
import { createCaptureFlow } from '../src/capture-flow.ts';

function deferred() {
  let resolve;
  const promise = new Promise(done => { resolve = done; });
  return { promise, resolve };
}

test('repeated Enter and Escape cannot race a pending save', async () => {
  const gate = deferred();
  const calls = [];
  const flow = createCaptureFlow({
    save: async text => { calls.push(text); await gate.promise; return true; },
    close: async () => { calls.push('close'); },
    committed: () => calls.push('clear'),
    changed: locked => calls.push(locked),
  });
  const first = flow.submit('task');
  assert.equal(flow.busy(), true);
  await flow.submit('duplicate');
  await flow.dismiss();
  assert.deepEqual(calls, [true, 'task']);
  gate.resolve();
  await first;
  await flow.submit('again');
  assert.deepEqual(calls, [true, 'task', 'clear', 'close', true]);
});

test('failed save preserves text; explicit retry is possible', async () => {
  let saves = 0, clears = 0, closes = 0;
  const locks = [];
  const flow = createCaptureFlow({
    save: async () => { if (++saves === 1) throw new Error('save failed'); return true; },
    committed: () => { clears++; },
    close: async () => { closes++; },
    changed: locked => locks.push(locked),
  });
  await assert.rejects(flow.submit('task'), /save failed/);
  assert.equal(clears, 0);
  assert.equal(closes, 0);
  assert.equal(flow.busy(), false);
  assert.deepEqual(locks, [true, false]);
  await flow.submit('task');
  assert.equal(saves, 2);
  assert.equal(clears, 1);
  assert.equal(closes, 1);
});

test('acknowledged write is not repeated when closing fails', async () => {
  let saves = 0, clears = 0, closes = 0;
  const locks = [];
  const flow = createCaptureFlow({
    save: async () => { saves++; return true; },
    committed: () => { clears++; },
    close: async () => { if (++closes === 1) throw new Error('close failed'); },
    changed: locked => locks.push(locked),
  });
  await assert.rejects(flow.submit('task'), /close failed/);
  assert.deepEqual(locks, [true, true]);
  await flow.submit('');
  await flow.dismiss();
  assert.equal(saves, 1);
  assert.equal(clears, 1);
  assert.equal(closes, 2);
});

test('blank or null legacy result does not clear or close', async () => {
  let saves = 0, clears = 0, closes = 0;
  const flow = createCaptureFlow({
    save: async () => { saves++; return false; },
    committed: () => { clears++; },
    close: async () => { closes++; },
    changed: () => {},
  });
  await flow.submit('  ');
  await flow.submit('not created');
  assert.equal(saves, 1);
  assert.equal(clears, 0);
  assert.equal(closes, 0);
  await flow.dismiss();
  assert.equal(closes, 1);
});

test('Escape retries only closing after a failed close', async () => {
  let saves = 0, closes = 0;
  const flow = createCaptureFlow({
    save: async () => { saves++; return true; },
    committed: () => {},
    close: async () => { if (++closes === 1) throw new Error('close failed'); },
    changed: () => {},
  });
  await assert.rejects(flow.submit('task'), /close failed/);
  await flow.dismiss();
  assert.equal(saves, 1);
  assert.equal(closes, 2);
});
