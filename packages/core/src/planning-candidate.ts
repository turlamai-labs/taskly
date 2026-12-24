// Development-only planning client; the existing production RPC client is
// generated from glaze-schema.json and remains unchanged.
import { apiPost } from './bridge';
import { bindPlanningGeneration } from './planning-generation';

export type Plan = {
  schedule: 'inbox' | 'anytime' | 'someday' | 'dated';
  start: string | null;
  deadline: string | null;
  recurrence: 'none' | 'daily' | 'weekly' | 'monthly';
  anchor: number | null;
};
export type PlanningRow = {
  id: number; project: number | null; title: string;
  completed: boolean; plan: Plan; completedOn: string | null; priority: number; rank: number | null;
};
export type DetailDraft = {
  title: string; project: number | null; plan: Plan;
  notes: string | null; priority: number; tags: string[];
  subtasks: { text: string; done: boolean }[];
  url: string | null; dueTime: string | null;
};
export type PlanningDetail = Omit<PlanningRow, 'rank'> & DetailDraft & { createdAt: string };
export type PlanningSnapshot = {
  day: string; tasks: PlanningRow[];
  projects: { id: number; name: string; icon: string | null; color: number | null; area: string | null }[];
  focus: number[];
  review: { completed: number[]; remaining: number[]; inbox: number[] };
};
export type PlanningView = 'all' | 'inbox' | 'today' | 'upcoming' | 'anytime' | 'someday' | 'logbook' | 'project';
export type PlanningCounts = {
  views: Partial<Record<PlanningView, number>>;
  projects: { id: number; count: number }[];
};
// Reading startup state never mutates an existing client's generation.
type CandidateStatus = { enabled: false } | { enabled: true; generation: number };
export const planningCandidateStatus = () =>
  apiPost<CandidateStatus>('api/host/planning_candidate', { method: 'status', args: {} });
export type PlanningReminder = { token: string; kind: 'summary' | 'task'; count: number; task: { id: number; title: string; deadline: string; dueTime: string | null } | null };
// Management calls do not change the task client's bound generation.
// After selecting, discard the old workspace and boot anew.
type SelectionStatus = { available: false } | { available: true; selected: boolean; generation: number };
const managementCall = <T>(method: string, observed: number): Promise<T> =>
  apiPost<T>('api/host/planning_candidate', { method, args: { generation: observed, payload: {} } });
export type PlanningStartupMode = 'selection-present' | 'selection-missing' | 'selection-invalid'
  | 'legacy-present' | 'legacy-missing' | 'legacy-invalid' | 'fresh';
export const planningSelection = {
  startupStatus: () => apiPost<{ available: false } | { available: true; mode: PlanningStartupMode }>('api/host/planning_candidate', { method: 'startup-status', args: {} }),
  status: () => apiPost<SelectionStatus>('api/host/planning_candidate', { method: 'selection-status', args: {} }),
  prepareNew: (observed: number) => managementCall<{ status: 'prepared' | 'cancelled' }>('prepare-new', observed),
  select: (observed: number) => managementCall<{ status: 'cancelled' } | { status: 'selected'; generation: number }>('select-database', observed),
  recoverCopy: (observed: number) => managementCall<{ status: 'prepared' | 'cancelled' }>('recover-copy', observed),
  upgradeCopy: (observed: number) => managementCall<{ status: 'prepared' | 'cancelled' }>('upgrade-copy', observed),
};
export function createPlanningCandidate(generation: number) {
  const call = bindPlanningGeneration(apiPost, generation);
  return {
  reminders: (startup: boolean) => call<PlanningReminder[]>('reminders', { startup }),
  acknowledgeReminder: (token: string, phase: 'attempted' | 'delivered' | 'failed') => call<{ ok: boolean }>('reminder-ack', { token, phase }),
  exportSnapshot: () => call<{ status: 'exported' | 'cancelled' }>('export-snapshot', {}),
  recoverCopy: () => call<{ status: 'prepared' | 'cancelled' }>('recover-copy', {}),
  upgradeCopy: () => call<{ status: 'prepared' | 'cancelled' }>('upgrade-copy', {}),
  snapshot: (day: string, view: PlanningView, project: number | null = null, completed = false) =>
    call<PlanningSnapshot>('snapshot', { day, view, project, completed }),
  // Open-task badges for the navigation; same view rules as the snapshot.
  counts: (day: string) => call<PlanningCounts>('counts', { day }),
  search: (day: string, keyword: string) => call<PlanningSnapshot>('search', { day, keyword }),
  detail: (id: number) => call<PlanningDetail>('detail', { id }),
  create: (title: string, plan: Plan, project: number | null = null) =>
    call<PlanningDetail>('create', { title, plan, project }),
  quickCapture: (text: string) => call<PlanningDetail>('quick-capture', { text }),
  save: (id: number, draft: DetailDraft) => call<PlanningDetail>('save', { id, draft }),
  complete: (id: number, day: string) => call<{ successorId: number | null }>('complete', { id, day }),
  reopen: (id: number) => call<{ status: string }>('reopen', { id }),
  focus: (id: number, day: string) => call<{ status: string }>('focus', { id, day }),
  createProject: (name: string, area: string | null) => call<{ id: number }>('create-project', { name, area }),
  updateProject: (id: number, name: string, area: string | null) => call<{ ok: boolean }>('update-project', { id, name, area }),
  deleteProject: (id: number) => call<{ ok: boolean }>('delete-project', { id }),
  reorder: (id: number, neighbor: number) => call<{ ok: boolean }>('reorder', { id, neighbor }),
  deleteWithUndo: (id: number) => call<{ token: number | null }>('delete-with-undo', { id }),
  undoDelete: (token: number) => call<{ status: string }>('undo-delete', { token }),
  delete: (id: number) => call<{ deleted: boolean }>('delete', { id }),
  };
}
export type PlanningCandidateClient = ReturnType<typeof createPlanningCandidate>;
