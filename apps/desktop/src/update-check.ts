// Pure desktop check coordination; the backend owns signature verification.
import type { UpdateCheck } from '@taskly/core';
export type UpdateState = 'idle' | 'checking' | 'up-to-date' | 'available' | 'error';
export interface UpdateView {
  state: UpdateState;
  error: string | null;
  version: string | null;
  publishedAt: string | null;
}
type Dependencies = {
  getSetting: (key: string) => Promise<string>;
  setSetting: (key: string, value: string) => Promise<unknown>;
  check: () => Promise<UpdateCheck>;
  now: () => number;
  changed: () => void;
};
const throttle = 4 * 60 * 60;
const viewOf = (state: UpdateState, error: string | null = null,
  version: string | null = null, publishedAt: string | null = null): Readonly<UpdateView> =>
  Object.freeze({ state, error, version, publishedAt });
export function createUpdateCheck(deps: Dependencies) {
  let current = viewOf('idle');
  let phase: 'idle' | 'preferences' | 'network' = 'idle';
  let requestId = 0, count = 0, lastAttempt = 0;
  const publish = (next: Readonly<UpdateView>) => {
    current = next;
    deps.changed();
  };
  async function check(reason: 'manual' | 'silent'): Promise<'checked' | 'skipped'> {
    // A manual click can supersede a silent preference read, but never
    // a network request already started. The superseded read cannot publish
    // or clear the new request's slot when its RPC finally returns.
    if (phase === 'network' || (phase === 'preferences' && reason === 'silent')) return 'skipped';
    const id = ++requestId;
    phase = reason === 'silent' ? 'preferences' : 'network';
    try {
      if (reason === 'silent') {
        try {
          const enabled = await deps.getSetting('auto-check-updates');
          if (id !== requestId || enabled === '0') return 'skipped';
          const last = Number(await deps.getSetting('last-update-check')) || 0;
          if (id !== requestId || deps.now() - last < throttle) return 'skipped';
        } catch { return 'skipped'; }
      }
      phase = 'network';
      count++;
      publish(viewOf('checking'));
      let result: Readonly<UpdateView>;
      try {
        const r = await deps.check();
        if (r.status === 'available' && typeof r.availableVersion === 'string' && r.availableVersion) {
          result = viewOf('available', null, r.availableVersion, r.publishedAt);
        } else if (r.status === 'up-to-date') {
          result = viewOf('up-to-date');
        } else {
          result = viewOf('error', r.error || r.status || 'Invalid update response');
        }
      } catch (error) {
        result = viewOf('error', error instanceof Error ? error.message : String(error));
      }
      lastAttempt = deps.now();
      if (reason === 'silent') {
        try { await deps.setSetting('last-update-check', String(lastAttempt)); }
        catch { /* Best effort; result still usable. */ }
      }
      publish(result);
      return 'checked';
    } finally {
      if (id === requestId) phase = 'idle';
    }
  }
  return { check, view: () => current, attempts: () => count, lastAttempt: () => lastAttempt };
}
