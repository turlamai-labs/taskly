import { apiPost } from './bridge';
import { createPlanningStartup } from './planning-startup';

export type { PlanningActivation, PlanningActivationMode } from './planning-startup';
export const planningStartup = createPlanningStartup(apiPost);
