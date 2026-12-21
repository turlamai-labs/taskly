// Host-owned startup negotiation. No database paths, fallback, or UI policy.
import type { PlanningPost } from './planning-generation';

export type DatabaseOwner = 'legacy' | 'planning';
const modes = [
  'active', 'selection-unavailable', 'selection-missing', 'selection-invalid',
  'legacy-present', 'legacy-missing', 'legacy-invalid', 'fresh',
] as const;
export type PlanningActivationMode = typeof modes[number];
export type PlanningActivation = Readonly<{
  mode: PlanningActivationMode;
  generation: number;
}>;
export type PlanningBoot =
  | Readonly<{ owner: 'legacy' }>
  | Readonly<{ owner: 'planning'; activation: PlanningActivation }>;

const route = 'api/host/planning_candidate';

function record(value: unknown, keys: readonly string[]): Record<string, unknown> {
  if (typeof value !== 'object' || value === null || Array.isArray(value)
      || Object.keys(value).length !== keys.length
      || !keys.every(key => Object.prototype.hasOwnProperty.call(value, key))) {
    throw new Error('Invalid planning startup response.');
  }
  return value as Record<string, unknown>;
}

function isMode(value: unknown): value is PlanningActivationMode {
  return modes.some(mode => mode === value);
}

export function createPlanningStartup(post: PlanningPost) {
  const owner = async (): Promise<DatabaseOwner> => {
    const response = record(await post<unknown>(route, { method: 'owner-status', args: {} }), ['owner']);
    if (response.owner !== 'legacy' && response.owner !== 'planning') {
      throw new Error('Invalid planning database owner.');
    }
    return response.owner;
  };
  // Only call after owner() reports planning. The exclusive host's
  // status never activates a session; a popup must not call resolve().
  const boundGeneration = async (): Promise<number | null> => {
    const raw = await post<unknown>(route, { method: 'status', args: {} });
    if (typeof raw === 'object' && raw !== null && !Array.isArray(raw)
        && (raw as Record<string, unknown>).enabled === false) {
      record(raw, ['enabled']);
      return null;
    }
    const response = record(raw, ['enabled', 'generation']);
    const generation = response.generation;
    if (response.enabled !== true || typeof generation !== 'number'
        || !Number.isSafeInteger(generation) || generation <= 0) {
      throw new Error('Invalid planning binding.');
    }
    return generation;
  };
  const activate = async (): Promise<PlanningActivation> => {
    const response = record(await post<unknown>(route, { method: 'startup-activate', args: {} }), ['mode', 'generation']);
    const { mode, generation } = response;
    if (!isMode(mode) || typeof generation !== 'number'
        || !Number.isSafeInteger(generation) || generation < 0
        || (mode === 'active' && generation === 0)) {
      throw new Error('Invalid planning activation outcome.');
    }
    return Object.freeze({ mode, generation });
  };
  const resolve = async (): Promise<PlanningBoot> => {
    // Only an explicit legacy response permits the legacy boot path.
    // Never catch a transport error or a recovery outcome as legacy.
    const current = await owner();
    if (current === 'legacy') return Object.freeze({ owner: 'legacy' });
    return Object.freeze({ owner: 'planning', activation: await activate() });
  };
  return { owner, boundGeneration, activate, resolve };
}
