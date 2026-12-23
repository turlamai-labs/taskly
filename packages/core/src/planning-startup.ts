// Host-owned startup negotiation. No database paths, fallback, or UI policy.
import type { PlanningPost } from './planning-generation';

const modes = [
  'active', 'selection-unavailable', 'selection-missing', 'selection-invalid',
  'legacy-present', 'legacy-missing', 'legacy-invalid', 'fresh',
] as const;
export type PlanningActivationMode = typeof modes[number];
export type PlanningActivation = Readonly<{
  mode: PlanningActivationMode;
  generation: number;
}>;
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
  return { activate };
}
