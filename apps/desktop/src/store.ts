// Engine-backed data layer for the single web UI (#141).
//
// The Racket engine owns all state: every mutation is a typed RPC from
// glaze-schema.json, followed by a snapshot refetch. The adapter bus pushes
// `changed` for engine-side mutations (other windows, capture popup), so
// views refetch without polling. Views filter the full snapshot client-side
// exactly like the prototype; search rides search_tasks.
import * as rpc from '@taskly/core';
import { apiPost, onEngineChanged } from '@taskly/core';
import type { Settings, Snapshot, Task, TodoList } from '@taskly/core';
import { bucket, extractTags, TODAY } from './shared';

export type ViewKind = 'today' | 'planned' | 'all' | 'completed' | 'list';

export interface ViewState {
  view: ViewKind;
  listId: number | null;
  tag: string | null;
  q: string;
  doneOpen: boolean;
}

export const state: ViewState = { view: 'today', listId: null, tag: null, q: '', doneOpen: true };

export const EMPTY_SNAPSHOT: Snapshot = {
  counts: { today: 0, planned: 0, all: 0, completed: 0 },
  lists: [],
  tasks: [],
};

export const DEFAULT_SETTINGS: Settings = {
  language: 'system',
  theme: 'system',
  closeToTray: '1',
  lastSelectedListId: 0,
  databasePath: '',
  databaseName: '',
  defaultListId: 0,
};

export let snapshot: Snapshot = EMPTY_SNAPSHOT;
export let settings: Settings = DEFAULT_SETTINGS;
export let dbOpen = false;
export function setDbOpen(v: boolean): void { dbOpen = v; }
export function setSettings(s: Settings): void { settings = s; }
export let searchResults: Task[] | null = null;

/* ---- staged delete (PRODUCT-SPEC §6 delete → undo / timeout) ----
   The row hides immediately; the engine delete commits after ~6 s unless
   undo cancels it, so undo returns the ORIGINAL id and metadata. A database
   switch/disconnect abandons the batch without applying it to another db. */
const pendingDeletes = new Map<number, { task: Task; timer: number; epoch: number }>();
const DELETE_WINDOW_MS = 6000;

function clearPendingDeletes(): void {
  for (const entry of pendingDeletes.values()) window.clearTimeout(entry.timer);
  pendingDeletes.clear();
}

async function commitDelete(id: number): Promise<void> {
  const entry = pendingDeletes.get(id);
  if (!entry) return;
  await serialize(async () => {
    if (entry.epoch !== databaseEpoch || pendingDeletes.get(id) !== entry || !dbOpen) return;
    pendingDeletes.delete(id);
    try {
      await rpc.deleteTask(id);
      generation++;
    } catch {
      /* engine refused: the row returns on the refetch below */
    }
    await refresh();
  });
}

/* ---- preview/restore staleness (PRODUCT-SPEC §6 restore refused) ----
   Any mutation after the preview — here or in another window via `changed`
   — invalidates the confirmed replacement until the user previews again. */
let generation = 0;
let databaseEpoch = 0;
let refreshSequence = 0;
let searchSequence = 0;
let mutationTail: Promise<void> = Promise.resolve();

// All queued task patches are evaluated against the newest stored record.
// A database transition is enqueued on the same lane; a patch captured
// before that transition cannot be applied to a reused ID in another DB.
function serialize<T>(operation: () => Promise<T>): Promise<T> {
  const result = mutationTail.then(operation);
  mutationTail = result.then(() => undefined, () => undefined);
  return result;
}
export function currentDatabaseEpoch(): number { return databaseEpoch; }
function inDatabase<T>(operation: () => Promise<T>): Promise<T> {
  const epoch = databaseEpoch;
  return serialize(async () => {
    if (epoch !== databaseEpoch || !dbOpen) throw new Error('database session changed');
    return operation();
  });
}
function invalidateDatabaseReads(): void {
  databaseEpoch++;
  refreshSequence++;
  searchSequence++;
}

let previewGeneration: number | null = null;
let previewPath = '';

const listeners = new Set<() => void>();
export function onChange(fn: () => void): () => void {
  listeners.add(fn);
  return () => listeners.delete(fn);
}
export function emit(): void {
  listeners.forEach((fn) => fn());
}

export function taskById(id: number): Task | undefined {
  if (pendingDeletes.has(id)) return undefined;
  return snapshot.tasks.find((t) => t.id === id);
}
export function listById(id: number | null): TodoList | undefined {
  return snapshot.lists.find((l) => l.id === id);
}

export function inView(t: Task): boolean {
  if (state.tag && !t.tags.includes(state.tag)) return false;
  if (state.view === 'today') { const b = bucket(t); return b === 'today' || b === 'over'; }
  if (state.view === 'planned') return !!t.dueDate;
  if (state.view === 'completed') return t.completed;
  if (state.view === 'list') return t.listId === state.listId;
  return true;
}

/** Rows for the current view: engine search results, or filtered snapshot. */
export function visible(): Task[] {
  const live = (t: Task) => !pendingDeletes.has(t.id);
  if (state.q && searchResults) return searchResults.filter((t) => live(t) && (!state.tag || t.tags.includes(state.tag)));
  return snapshot.tasks.filter((t) => live(t) && inView(t));
}

export function tagCounts(): Map<string, number> {
  const m = new Map<string, number>();
  for (const t of snapshot.tasks) {
    if (t.completed || pendingDeletes.has(t.id)) continue;
    for (const g of t.tags) m.set(g, (m.get(g) || 0) + 1);
  }
  return m;
}

/** Refetch everything the UI renders. Called after every mutation. */
export async function refresh(): Promise<void> {
  const epoch = databaseEpoch;
  const sequence = ++refreshSequence;
  const nextSnapshot = await rpc.loadSnapshot('all', null, true);
  const nextSettings = await rpc.getSettings();
  const query = state.q;
  const searchVersion = searchSequence;
  const results = query ? await rpc.searchTasks(query) : null;
  if (epoch !== databaseEpoch || sequence !== refreshSequence) return;
  snapshot = nextSnapshot;
  settings = nextSettings;
  if (query === state.q && searchVersion === searchSequence) searchResults = results;
  emit();
}

export type BootResult = { mode: 'ok' } | { mode: 'gate' | 'recovery'; error: string };

/** Startup gate (PRODUCT-SPEC §2a): open the remembered database, or gate. */
export async function boot(): Promise<BootResult> {
  const path = await rpc.defaultDatabase();
  try {
    snapshot = await rpc.openDatabase(path);
    settings = await rpc.getSettings();
    dbOpen = true;
    clearPendingDeletes();
    previewGeneration = null;
    emit();
    return { mode: 'ok' };
  } catch (e) {
    dbOpen = false;
    try { settings = await rpc.getSettings(); } catch { settings = DEFAULT_SETTINGS; }
    emit();
    const error = e instanceof Error ? e.message : String(e);
    const missing = /not found|no such file|不存在/i.test(error);
    // settings.databasePath is always the resolved default; only the
    // config's remembered last-db-path proves a previous connection.
    let remembered = '';
    try { remembered = await rpc.getSetting('last-db-path'); } catch { /* fresh config */ }
    if (missing && remembered) return { mode: 'recovery', error: '' };
    return { mode: 'gate', error: missing ? '' : error };
  }
}

/* ---- mutations: RPC → refetch → render; errors surface to the caller ---- */

export async function toggleTask(id: number, completed: boolean): Promise<void> {
  return inDatabase(async () => {
    await rpc.setCompleted(id, completed);
    generation++;
    await refresh();
  });
}

export async function saveTask(task: Task): Promise<void> {
  return patchTask(task.id, () => task);
}

export function patchTask(id: number, patch: (current: Task) => Task): Promise<void> {
  const epoch = databaseEpoch;
  return serialize(async () => {
    if (epoch !== databaseEpoch || !dbOpen) throw new Error('database session changed');
    const current = taskById(id);
    if (!current) throw new Error('task no longer exists');
    const saved = await rpc.updateTask(patch(current));
    // Keep the returned authoritative record even if a push refresh races.
    snapshot = { ...snapshot, tasks: snapshot.tasks.map(item => item.id === id ? saved : item) };
    generation++;
    await refresh();
  });
}

export async function saveTaskText(id: number, text: string): Promise<void> {
  return inDatabase(async () => {
    await rpc.updateTaskText(id, text);
    generation++;
    await refresh();
  });
}

/** Stage the delete: hide now, commit to the engine after the undo window. */
export async function removeTask(id: number): Promise<Task | undefined> {
  const gone = taskById(id);
  if (!gone) return undefined;
  const timer = window.setTimeout(() => void commitDelete(id), DELETE_WINDOW_MS);
  pendingDeletes.set(id, { task: gone, timer, epoch: databaseEpoch });
  emit();
  return gone;
}

/** Undo inside the window cancels the staged delete: original id survives. */
export async function undoRemove(t: Task): Promise<void> {
  const entry = pendingDeletes.get(t.id);
  if (entry) {
    window.clearTimeout(entry.timer);
    pendingDeletes.delete(t.id);
    emit();
    return;
  }
  // An expired or abandoned undo must never recreate a record in a new DB.
  // The banner is intentionally limited to the staged-delete window.
  return;
}

export async function quickAdd(raw: string): Promise<Task | null> {
  // Capture the target before the async parser yields. A user may switch
  // lists while parsing; the task must belong to the list they submitted in.
  const listId = state.view === 'list' ? state.listId : settings.defaultListId || null;
  const tag = state.tag;
  const epoch = databaseEpoch;
  return serialize(async () => {
    if (epoch !== databaseEpoch || !dbOpen) return null;
    const parsed = await rpc.parseQuickAdd(raw);
    const fromRaw = extractTags(raw);
    const clean = extractTags(parsed.text);
    const title = clean.title || fromRaw.title;
    if (!title) return null;
    const tags = fromRaw.tags;
    if (tag && !tags.includes(tag)) tags.push(tag);
    let created = await rpc.addTask(title, listId, parsed.dueDate, parsed.dueTime, null);
    if (tags.length) created = await rpc.updateTask({ ...created, tags });
    generation++;
    await refresh();
    return created;
  });
}

export async function createList(name: string, icon: string, color: number): Promise<TodoList> {
  return inDatabase(async () => {
    const l = await rpc.createList(name, icon, color);
    generation++;
    await refresh();
    return l;
  });
}

export async function saveList(item: TodoList): Promise<void> {
  return inDatabase(async () => {
    await rpc.updateList(item);
    generation++;
    await refresh();
  });
}

export async function removeList(id: number): Promise<void> {
  return inDatabase(async () => {
    await rpc.deleteList(id);
    generation++;
    if (state.view === 'list' && state.listId === id) { state.view = 'all'; state.listId = null; }
    await refresh();
  });
}

export async function setSetting(key: string, value: string): Promise<void> {
  settings = await rpc.setSetting(key, value);
  emit();
}

/* ---- database lifecycle ---- */

export async function createDb(folder: string, name: string): Promise<void> {
  return serialize(async () => {
    snapshot = await rpc.createDatabase(folder, name);
    invalidateDatabaseReads();
    settings = await rpc.getSettings();
    dbOpen = true;
    clearPendingDeletes();
    previewGeneration = null;
    resetView();
    emit();
  });
}

export async function openDb(path: string): Promise<void> {
  return serialize(async () => {
    snapshot = await rpc.openDatabase(path);
    invalidateDatabaseReads();
    settings = await rpc.getSettings();
    dbOpen = true;
    clearPendingDeletes();
    previewGeneration = null;
    resetView();
    emit();
  });
}

export async function migrateDb(folder: string): Promise<void> {
  return serialize(async () => {
    snapshot = await rpc.migrateDatabase(folder);
    invalidateDatabaseReads();
    settings = await rpc.getSettings();
    clearPendingDeletes();
    previewGeneration = null;
    emit();
  });
}

export async function closeDb(): Promise<void> {
  return serialize(async () => {
    await rpc.closeDatabase();
    invalidateDatabaseReads();
    dbOpen = false;
    snapshot = EMPTY_SNAPSHOT;
    clearPendingDeletes();
    previewGeneration = null;
    resetView();
    emit();
  });
}

export function resetView(): void {
  state.view = 'today'; state.listId = null; state.tag = null; state.q = '';
  searchResults = null;
}

export async function setSearch(q: string): Promise<void> {
  const epoch = databaseEpoch;
  const sequence = ++searchSequence;
  state.q = q;
  const results = q ? await rpc.searchTasks(q) : null;
  if (epoch !== databaseEpoch || sequence !== searchSequence || state.q !== q) return;
  searchResults = results;
  emit();
}

/* ---- backup / restore ---- */

export async function exportBackup(path: string): Promise<number> {
  return rpc.exportBackup(path);
}
export async function previewBackup(path: string): Promise<rpc.BackupPreview> {
  return inDatabase(async () => {
    const before = generation;
    const preview = await rpc.previewBackup(path);
    previewGeneration = generation === before ? before : null;
    previewPath = path;
    return preview;
  });
}
export async function restoreBackup(path: string): Promise<void> {
  return serialize(async () => {
    // §6 restore refused: a preview confirms THIS file against THIS database
    // state; any mutation since (any window) forces a fresh preview.
    if (previewGeneration === null || previewGeneration !== generation || previewPath !== path) {
      throw new Error('stale-preview');
    }
    snapshot = await rpc.restoreBackup(path);
    invalidateDatabaseReads();
    settings = await rpc.getSettings();
    generation++;
    previewGeneration = null;
    clearPendingDeletes();
    resetView();
    emit();
  });
}

/* ---- engine push: another window (quick capture) mutated the DB ---- */

export function watchEngine(): void {
  onEngineChanged(() => {
    changedEvents++;
    generation++;
    if (dbOpen) void refresh().catch(() => { /* connection may be closing */ });
  });
}

/** Acceptance diagnostics: how many engine pushes this page received. */
export let changedEvents = 0;

/* ---- host capabilities (native pickers / reveal; not engine RPCs) ---- */

export const host = {
  pickFolder(title?: string): Promise<string | null> {
    return apiPost('/api/host/pick_folder', { title: title ?? null });
  },
  pickFile(title?: string, filters?: string[][]): Promise<string | null> {
    return apiPost('/api/host/pick_file', { title: title ?? null, filters: filters ?? [] });
  },
  saveFile(title?: string, defaultName?: string, filters?: string[][]): Promise<string | null> {
    return apiPost('/api/host/save_file', { title: title ?? null, defaultName: defaultName ?? null, filters: filters ?? [] });
  },
  reveal(path: string): Promise<boolean> {
    return apiPost('/api/host/reveal', { path });
  },
  /** Open a Taskly link in the system browser; false when refused or unavailable. */
  openUrl(url: string): Promise<boolean> {
    return apiPost('/api/host/open_url', { url });
  },
  shortcut(accelerator: string): Promise<{ ok: boolean; accelerator: string }> {
    return apiPost('/api/host/shortcut', { accelerator });
  },
  autostart(): Promise<{ enabled: boolean | string; installed: boolean }> {
    return apiPost('/api/host/autostart', {});
  },
  setAutostart(enabled: boolean): Promise<{ enabled: boolean | string; installed: boolean }> {
    return apiPost('/api/host/autostart_set', { enabled });
  },
  captureDone(): Promise<boolean> {
    return apiPost('/api/host/capture_done', {});
  },
  /* Acceptance harness gate (#141 slice 5): inert unless TASKLY_E2E=1. */
  e2e(): Promise<{ enabled: boolean; home: string; reports: E2eReport[] }> {
    return apiPost('/api/host/e2e', {});
  },
  e2eReport(id: string, ok: boolean, detail: string): Promise<boolean> {
    return apiPost('/api/host/e2e_report', { id, ok, detail });
  },
  e2eFs(op: string, path: string, data?: string): Promise<{ exists: boolean }> {
    return apiPost('/api/host/e2e_fs', { op, path, data: data ?? '' });
  },
};

export interface E2eReport { id: string; ok: boolean; detail: string }

export const DB_FILTERS = [['Taskly database', '*.sqlite', '*.sqlite3', '*.db']];
export const JSON_FILTERS = [['JSON backup', '*.json']];

export { TODAY };