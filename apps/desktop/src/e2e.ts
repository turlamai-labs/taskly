// In-page acceptance harness (issue #141 slice 5). glaze exposes no JS
// injection into the webview, so the PRODUCT-SPEC §6 lifecycle journeys run
// INSIDE the real window: real DOM events → the production handlers →
// store → typed RPC → unchanged engine. Inert unless BOTH the URL hash is
// #e2e AND the host gate (TASKLY_E2E=1) answers enabled=true; results are
// posted to api/host/e2e_report and collected by verify.rkt.
//
// Native OS dialogs (folder/file pickers) cannot be clicked headlessly;
// journeys feed the same store APIs the dialog's apply() calls, with the
// dialog's own error surface asserted where the flow owns one (§6 gate
// collision). Declared in the issue backfill.
//
// Waits are condition polls, not fixed sleeps: CI macOS VMs (especially
// Intel) round-trip RPCs slower than a dev box, and a fixed sleep turned
// that into false journey failures (slice 6).
import * as store from './store';
import * as rpc from '@taskly/core';
import { t } from './i18n';
import { silentUpdateCheck, updateAttempts, updateView } from './settings';
import { setGateMode, openDbDialog, refreshDatabaseUI } from './database-flow';

const $ = <T extends HTMLElement = HTMLElement>(s: string) => document.querySelector(s) as T | null;
const id = <T extends HTMLElement = HTMLElement>(s: string) => document.getElementById(s) as T | null;
const wait = (ms: number) => new Promise<void>((r) => window.setTimeout(r, ms));
async function until(cond: () => boolean, label: string, ms = 6000): Promise<void> {
  const end = Date.now() + ms;
  while (!cond()) {
    if (Date.now() > end) throw new Error('timeout waiting for ' + label);
    await wait(60);
  }
}
const click = (el: Element | null) => el?.dispatchEvent(new MouseEvent('click', { bubbles: true }));
const key = (el: Element | null, k: string) => el?.dispatchEvent(new KeyboardEvent('keydown', { key: k, bubbles: true }));
function setInput(el: HTMLInputElement | HTMLTextAreaElement | null, v: string): void {
  if (!el) throw new Error('missing input');
  el.value = v;
  el.dispatchEvent(new Event('input', { bubbles: true }));
}
function change(el: HTMLInputElement | HTMLTextAreaElement | HTMLSelectElement | null, v: string): void {
  if (!el) throw new Error('missing field');
  el.value = v;
  el.dispatchEvent(new Event('change', { bubbles: true }));
}
function setChecked(el: HTMLInputElement | null, on: boolean): void {
  if (!el) throw new Error('missing checkbox');
  el.checked = on;
  el.dispatchEvent(new Event('change', { bubbles: true }));
}
// Poll an async reader (engine setting round-trips) until it settles.
async function untilStr(read: () => Promise<string>, want: string, label: string, ms = 6000): Promise<void> {
  const end = Date.now() + ms;
  while ((await read()) !== want) {
    if (Date.now() > end) throw new Error('timeout waiting for ' + label);
    await wait(60);
  }
}
const live = () => (id('live')?.textContent || '').trim();
function assert(ok: boolean, msg: string): void { if (!ok) throw new Error(msg); }
// Native pickers cannot be clicked headlessly: stage the path the OS modal
// would return, then drive the dialog's own Choose button (declared gap).
async function stagePick(path: string): Promise<void> {
  await store.host.e2eFs('stage_pick', path);
  click(id('databaseChoose'));
  await until(() => (id('databasePathText')?.textContent || '') === path, 'staged pick ' + path);
}

const row = (tid: number) => $('.row[data-id="' + tid + '"]');
const openEdit = (tid: number) => click(row(tid)?.querySelector('[data-act="edit"]') || null);
const openDetail = (tid: number) => click(row(tid)?.querySelector('[data-act="info"]') || null);
const closeDetail = () => click($('#dpop [data-act="close-detail"]'));
async function deleteViaDetail(tid: number): Promise<void> {
  openDetail(tid);
  await until(() => id('dpop')?.hidden === false, 'detail open for delete');
  click(id('fDelete')); // arm
  await wait(40);
  click(id('fDelete')); // confirm
  await until(() => !store.taskById(tid), 'staged delete hid row ' + tid);
}
async function quickAddViaUI(raw: string): Promise<number> {
  setInput(id<HTMLInputElement>('quickAdd'), raw);
  key(id('quickAdd'), 'Enter');
  await until(() => !!store.snapshot.tasks.find((x) => x.text === raw), 'quick add "' + raw + '"');
  return store.snapshot.tasks.find((x) => x.text === raw)!.id;
}

export async function bootE2E(): Promise<void> {
  let ctx: { enabled: boolean; home: string };
  try {
    ctx = await store.host.e2e();
  } catch {
    return; // gate closed: production page, harness stays inert
  }
  if (!ctx.enabled) return;
  const home = ctx.home;
  const report = (jid: string, ok: boolean, detail: string) =>
    store.host.e2eReport(jid, ok, detail).catch(() => undefined);
  const run = async (jid: string, fn: () => Promise<void>) => {
    try {
      await fn();
      await report(jid, true, '');
    } catch (e) {
      await report(jid, false, e instanceof Error ? e.message : String(e));
    }
  };

  const dbA = home + '/dbA/taskly.sqlite';
  const dbB = home + '/dbB/taskly.sqlite';
  let t1 = 0; let t2 = 0; let t3 = 0; let listB = 0;

  await run('setup', async () => {
    await store.createDb(home + '/dbA', 'e2eA');
    assert(store.dbOpen, 'createDb did not open');
    const l = await store.createList('Beta', '📚', -16745729);
    listB = l.id;
    t1 = await quickAddViaUI('alpha task');
    assert(t1 > 0, 'quick add via UI produced no task');
    click($('.lrow[data-list="' + listB + '"]'));
    await until(() => store.state.view === 'list' && store.state.listId === listB,
      'setup Beta list selected');
    t2 = await quickAddViaUI('beta needle');
    assert(t2 > 0, 'second list quick add failed');
    await until(() => store.taskById(t2)?.listId === listB,
      'setup beta task committed to the selected list');
    click($('[data-view="all"]'));
    await until(() => store.state.view === 'all' && store.state.listId === null,
      'setup All view selected');
    t3 = await quickAddViaUI('gamma doomed');
    assert(t3 > 0, 'third quick add failed');
  });

  await run('j01-quick-edit-escape', async () => {
    openEdit(t1);
    await until(() => !!$('.row.editing'), 'j01 editor open');
    setInput(id<HTMLInputElement>('etitle'), 'CHANGED-BY-DRAFT');
    key(id('etitle'), 'Escape');
    await until(() => !$('.row.editing'), 'j01 editor closed after Escape');
    assert(store.taskById(t1)?.text === 'alpha task', 'Escape leaked the draft');
  });

  await run('j02-quick-edit-return', async () => {
    openEdit(t1);
    await until(() => !!$('.row.editing'), 'j02 editor open');
    setInput(id<HTMLInputElement>('etitle'), 'alpha renamed');
    key(id('etitle'), 'Enter');
    await until(() => store.taskById(t1)?.text === 'alpha renamed' && !$('.row.editing'), 'j02 Return commit and editor closed');
    await store.refresh();
    assert(store.taskById(t1)?.text === 'alpha renamed', 'refresh lost the commit');
    // click-away commits the draft too (document pointerdown seam)
    openEdit(t1);
    await until(() => !!$('.row.editing'), 'j02 editor reopen');
    setInput(id<HTMLInputElement>('etitle'), 'alpha clicked');
    document.querySelector('.pane')?.dispatchEvent(new MouseEvent('pointerdown', { bubbles: true }));
    await until(() => !$('.row.editing'), 'j02 click-away closed editor');
    await until(() => store.taskById(t1)?.text === 'alpha clicked', 'j02 click-away commit');
    await store.refresh();
    assert(store.taskById(t1)?.text === 'alpha clicked', 'refresh lost click-away commit');
  });

  await run('j03-quick-edit-save', async () => {
    openEdit(t1);
    await until(() => !!$('.row.editing'), 'j03 editor open');
    assert(!!id('etitle'), 'j03 etitle missing');
    assert(!!$('.enotes'), 'j03 enotes missing');
    setInput(id<HTMLInputElement>('etitle'), 'alpha saved');
    setInput($('.enotes') as HTMLTextAreaElement | null, 'note via save');
    const composingInput = id<HTMLInputElement>('etitle')!;
    composingInput.dispatchEvent(new Event('compositionstart', { bubbles: true }));
    await store.refresh();
    assert(id('etitle') === composingInput && composingInput.isConnected, 'j03 refresh detached composing input');
    composingInput.dispatchEvent(new Event('compositionend', { bubbles: true }));
    assert(id<HTMLInputElement>('etitle')?.value === 'alpha saved', 'j03 refresh discarded title draft');
    assert(($('.enotes') as HTMLTextAreaElement | null)?.value === 'note via save', 'j03 refresh discarded notes draft');
    click($('.row.editing [data-act="save"]'));
    await until(() => !$('.row.editing'), 'j03 Save closed editor');
    openEdit(t1);
    await until(() => !!$('.row.editing'), 'j03 editor reopen');
    assert(id<HTMLInputElement>('etitle')?.value === 'alpha saved', 'reopen lost title');
    assert(($('.enotes') as HTMLTextAreaElement | null)?.value === 'note via save', 'reopen lost notes');
    key(id('etitle'), 'Escape');
    await until(() => !$('.row.editing'), 'j03 escape closed reopen');
  });

  await run('j04-quick-edit-save-failure', async () => {
    openEdit(t1);
    await until(() => !!$('.row.editing'), 'j04 editor open');
    setInput(id<HTMLInputElement>('etitle'), 'x'.repeat(1001));
    const previousAnnouncement = live();
    click($('.row.editing [data-act="save"]'));
    await until(() => live().length > 0 && live() !== previousAnnouncement, 'j04 failure announced');
    assert($('.row.editing') != null, 'draft discarded on save failure');
    assert(id<HTMLInputElement>('etitle')?.value.length === 1001, 'draft fields lost');
    assert(store.taskById(t1)?.text === 'alpha saved', 'stored record mutated on failure');
    const beforeView = store.state.view;
    click($('[data-view="planned"]'));
    await wait(250);
    assert(store.state.view === beforeView, 'j04 failed draft allowed navigation');
    assert(id<HTMLInputElement>('etitle')?.value.length === 1001, 'j04 navigation discarded draft');
    click(id('dbMenuBtn'));
    const switchAction = $('#dbMenu [data-db-action="open"]');
    assert(!!switchAction, 'j04 missing database open action');
    click(switchAction);
    await wait(250);
    assert(!id<HTMLDialogElement>('databaseDialog')?.open, 'j04 failed draft allowed database switch');
    assert(id<HTMLInputElement>('etitle')?.value.length === 1001, 'j04 database action discarded draft');
    setInput(id<HTMLInputElement>('etitle'), 'alpha saved');
    key(id('etitle'), 'Escape');
    await until(() => !$('.row.editing'), 'j04 escape closed editor');
  });

  await run('j05-quick-edit-cancel', async () => {
    openEdit(t1);
    await until(() => !!$('.row.editing'), 'j05 editor open');
    setInput(id<HTMLInputElement>('etitle'), 'DISCARD-ME');
    click($('.row.editing [data-act="cancel"]'));
    await until(() => !$('.row.editing'), 'j05 Cancel closed editor');
    assert(store.taskById(t1)?.text === 'alpha saved', 'Cancel committed the draft');
  });

  await run('j06-detail-field-change', async () => {
    openDetail(t1);
    await until(() => id('dpop')?.hidden === false, 'j06 detail open');
    change(id<HTMLTextAreaElement>('fNote'), 'detail note');
    // Two field edits before either RPC returns must compose, not overwrite.
    change(id<HTMLInputElement>('fUrl'), 'https://example.org/task');
    await until(() => store.taskById(t1)?.notes === 'detail note' &&
      store.taskById(t1)?.url === 'https://example.org/task', 'j06 concurrent field autosaves');
    await store.refresh();
    assert(store.taskById(t1)?.notes === 'detail note', 'refresh lost autosave');
    closeDetail();
    await until(() => id('dpop')?.hidden === true, 'j06 detail closed');
    openDetail(t1);
    await until(() => id('dpop')?.hidden === false, 'j06 detail reopen');
    assert(id<HTMLTextAreaElement>('fNote')?.value === 'detail note', 'reopen lost notes');
  });

  await run('j07-detail-persist-failure', async () => {
    change(id<HTMLInputElement>('fTitle'), 'x'.repeat(1001));
    await until(() => id('detail-error-fTitle') != null, 'j07 visible field error');
    assert(id('fTitle')?.getAttribute('aria-invalid') === 'true', 'j07 missing invalid state');
    closeDetail();
    assert(id('dpop')?.hidden === false, 'j07 rejected field lost on close');
    assert((id('fTitle')?.getAttribute('aria-describedby') || '').includes('detail-error-fTitle'), 'j07 error not associated');
    assert(id('dpop')?.hidden === false, 'popover closed on persist failure');
    assert(!store.taskById(t1)?.dueDate, 'invalid date persisted');
    assert(id<HTMLTextAreaElement>('fNote')?.value === 'detail note', 'other field disturbed');
    assert(store.taskById(t1)?.text === 'alpha saved', 'j07 rejected title persisted');
    change(id<HTMLInputElement>('fTitle'), 'alpha saved');
    await until(() => id('detail-error-fTitle') == null && !id('fTitle')?.hasAttribute('aria-invalid'), 'j07 corrected field cleared error');
    change(id<HTMLInputElement>('fTitle'), 'y'.repeat(1001));
    await until(() => id('detail-error-fTitle') != null, 'j07 second rejection');
    click($('#detail-error-fTitle [data-discard-field]'));
    await until(() => id('detail-error-fTitle') == null, 'j07 discarded rejected field');
    assert(id<HTMLInputElement>('fTitle')?.value === 'alpha saved', 'j07 discard did not restore saved title');
    assert(store.taskById(t1)?.notes === 'detail note', 'j07 discard changed saved notes');
    closeDetail();
    await until(() => id('dpop')?.hidden === true, 'j07 detail closed');
  });

  await run('j08-detail-close-persisted', async () => {
    openDetail(t1);
    await until(() => id('dpop')?.hidden === false, 'j08 detail open');
    click($('#fPrio [data-prio="2"]'));
    await until(() => store.taskById(t1)?.priority === 2, 'j08 priority autosave');
    closeDetail();
    await until(() => id('dpop')?.hidden === true, 'j08 detail closed');
    assert(store.taskById(t1)?.priority === 2, 'priority not persisted before close');
    openDetail(t1);
    await until(() => id('dpop')?.hidden === false, 'j08 detail reopen');
    assert($('#fPrio [data-prio="2"]')?.getAttribute('aria-pressed') === 'true', 'reopen lost priority');
    closeDetail();
    await until(() => id('dpop')?.hidden === true, 'j08 detail closed again');
  });

  await run('j09-delete-undo', async () => {
    await deleteViaDetail(t1);
    assert(!store.taskById(t1), 'delete did not hide the row');
    assert(id('undoBanner')?.hidden === false, 'undo banner missing');
    click(id('undoBtn'));
    await until(() => !!store.taskById(t1), 'j09 undo restored');
    const back = store.taskById(t1);
    assert(!!back, 'undo did not restore');
    assert(back?.notes === 'detail note' && back?.priority === 2, 'undo lost metadata');
    assert(id('undoBanner')?.hidden === true, 'undo banner stayed');
  });

  await run('j10-delete-timeout', async () => {
    await deleteViaDetail(t3);
    assert(!store.taskById(t3), 'delete did not hide the row');
    await wait(6500);
    await store.refresh();
    assert(!store.taskById(t3), 'expired delete came back');
  });

  await run('j11-search-refresh', async () => {
    setInput(id<HTMLInputElement>('q'), 'needle');
    await until(() => store.state.q === 'needle', 'j11 search owner');
    // Poll the final observable (owner text), not a proxy: on slow macOS
    // VMs the row node can exist a tick before its meta text settles.
    try {
      await until(() => store.visible().some((x) => x.id === t2) &&
        (row(t2)?.querySelector('.owner')?.textContent || '').includes('Beta'),
        'j11 owner label rendered');
    } catch {
      throw new Error('owner label lost: row=' + (row(t2)?.outerHTML || 'none').slice(0, 300) +
        ' lists=' + JSON.stringify(store.snapshot.lists.map((l) => [l.id, l.name])) +
        ' q=' + store.state.q);
    }
    await rpc.addTask('needle two', listB, null, null, null);
    // engine `changed` → store refresh (push or SSE fallback)
    await until(() => store.visible().some((x) => x.text === 'needle two'),
      'j11 changed event reflected: events=' + store.changedEvents, 9000);
    assert(store.state.q === 'needle', 'refresh stole search ownership');
    setInput(id<HTMLInputElement>('q'), '');
    await until(() => store.state.q === '', 'j11 search cleared');
  });

  await run('j12-database-switch', async () => {
    openDetail(t1);
    await until(() => id('dpop')?.hidden === false, 'j12 detail open');
    // Queue a database switch followed immediately by a write captured
    // in A. Even if B reuses the task ID, the stale write must be rejected.
    const switching = store.createDb(home + '/dbB', 'e2eB');
    const stale = store.saveTaskText(t1, 'MUST-NOT-CROSS-DATABASE').then(() => false, () => true);
    await switching;
    assert(await stale, 'j12 stale write was not rejected');
    assert(!store.snapshot.tasks.some(task => task.text === 'MUST-NOT-CROSS-DATABASE'), 'j12 cross-database write');
    await until(() => store.dbOpen, 'j12 switch opened B');
    assert(store.state.q === '' && store.state.listId === null, 'view state not cleared');
    assert(id('dpop')?.hidden === true, 'detail popover survived switch');
    assert(id('undoBanner')?.hidden === true, 'undo state survived switch');
    await store.openDb(dbA);
    await until(() => !!store.taskById(t1), 'j12 A tasks after switch back');
  });

  await run('j13-gate-create-collision', async () => {
    await store.closeDb();
    await until(() => id('databaseGate')?.hidden === false, 'j13 canvas shown after close');
    assert(!$('.app')?.hidden, 'main shell hidden without database');
    assert($('.sidebar')?.getBoundingClientRect().width !== 0, 'sidebar missing without database');
    assert($('.phead')?.getBoundingClientRect().height === 0, 'task header visible without database');
    assert(id('dbMenuWrap')?.hidden === true, 'database menu exposed without database');
    assert($('.sidebar-settings')?.getClientRects().length !== 0, 'settings unavailable without database');
    assert($('.sidebar .tiles')?.inert === true, 'database navigation not inert');
    openDbDialog('create');
    await wait(60);
    await stagePick(home + '/dbA');
    setInput(id<HTMLInputElement>('databaseName'), 'e2eA');
    click(id('databaseApply'));
    await until(() => id('databaseError')?.hidden === false, 'j13 collision error surfaced');
    assert(id<HTMLDialogElement>('databaseDialog')?.open === true, 'dialog closed on collision');
    assert(!store.dbOpen, 'collision opened a database');
    click(id('databaseCancel'));
    await wait(60);
    // gate → create success: empty folder + name opens and is recorded
    openDbDialog('create');
    await wait(60);
    await stagePick(home + '/dbC');
    setInput(id<HTMLInputElement>('databaseName'), 'e2eC');
    click(id('databaseApply'));
    await until(() => store.dbOpen, 'j13 gate create opened');
    assert(store.snapshot.lists.length > 0, 'created database lacks default list');
    assert(id<HTMLDialogElement>('databaseDialog')?.open === false, 'create dialog stayed open');
    await until(() => document.activeElement === id('quickAdd'), 'create focus returns to quick add');
    const reboot = await store.boot();
    assert(reboot.mode === 'ok', 'relaunch did not reopen the created database');
    await store.openDb(dbA);
    await until(() => !!store.taskById(t1), 'j13 back on A');
    click(id('dbMenuBtn'));
    assert(id('dbMenu')?.hidden === false, 'database menu did not open');
    const menuItems = Array.from(id('dbMenu')!.querySelectorAll<HTMLButtonElement>('button:not(:disabled)'));
    assert(menuItems.length > 1, 'database menu missing actions');
    assert(document.activeElement === menuItems[0], 'menu did not focus first action');
    key(menuItems[0]!, 'End');
    assert(document.activeElement === menuItems[menuItems.length - 1], 'End did not focus last action');
    key(menuItems[menuItems.length - 1]!, 'ArrowDown');
    assert(document.activeElement === menuItems[0], 'ArrowDown did not wrap');
    key(menuItems[0]!, 'Escape');
    assert(id('dbMenu')?.hidden === true, 'Escape did not close database menu');
    assert(document.activeElement === id('dbMenuBtn'), 'database menu focus not restored');
    click(id('dbMenuBtn'));
    // Pointer dismissal is deterministic across native WebViews; focusin
    // remains supported for actual keyboard navigation.
    click(id('quickAdd'));
    await until(() => id('dbMenu')?.hidden === true, 'menu closed after outside click');
  });

  await run('j14-recovery-missing-retry-relocate', async () => {
    await store.openDb(dbA);
    await until(() => !!store.taskById(t1), 'j14 open A');
    await store.migrateDb(home + '/copy'); // source left in place
    await until(() => (store.settings.databasePath || '').replace(/\\/g, '/').includes('/copy/'), 'j14 migrate recorded copy');
    const copy = home + '/copy/taskly.sqlite'; // now the recorded path
    // Windows keeps an open SQLite handle: close before unlinking.
    await store.closeDb();
    await wait(80);
    await store.host.e2eFs('unlink', copy);
    const boot1 = await store.boot();
    setGateMode(boot1.mode === 'ok' ? 'gate' : boot1.mode, boot1.mode === 'ok' ? '' : boot1.error);
    refreshDatabaseUI();
    await wait(80);
    assert(boot1.mode === 'recovery', 'boot1 mode=' + boot1.mode + ' err=' + (boot1.mode === 'ok' ? '' : boot1.error));
    assert(id('databaseRecovery')?.hidden === false, 'recovery actions hidden');
    assert(id('databaseEmptyActions')?.hidden === true, 'create exposed in recovery state');
    assert((id('databaseMissingPath')?.textContent || '').includes('copy'), 'recorded path not shown');
    // retry after the recorded file is restored in place (source copy)
    await store.host.e2eFs('copy', dbA, copy);
    click($('[data-db-action="retry"]'));
    await until(() => store.dbOpen && !!store.taskById(t1), 'j14 retry reopened restored db');
    // relocate to the untouched source while the recorded path is missing
    await store.closeDb();
    assert(id('databaseRecovery')?.hidden === true, 'stale recovery after successful retry and close');
    await wait(80);
    await store.host.e2eFs('unlink', copy);
    const boot2 = await store.boot();
    setGateMode(boot2.mode === 'ok' ? 'gate' : boot2.mode, boot2.mode === 'ok' ? '' : boot2.error);
    refreshDatabaseUI();
    await wait(80);
    assert(boot2.mode === 'recovery', 'second missing file did not enter recovery');
    openDbDialog('relocate');
    await wait(60);
    await stagePick(dbA);
    click(id('databaseApply'));
    await until(() => store.dbOpen, 'j14 relocate open', 6000).catch(() => undefined);
    assert(store.dbOpen, 'relocate did not open; err=' + (id('databaseError')?.textContent || '') +
      ' path=' + (id('databasePathText')?.textContent || '') +
      ' dlgOpen=' + String(id<HTMLDialogElement>('databaseDialog')?.open));
    assert(!!store.taskById(t1), 'relocate lost tasks');
    assert(id<HTMLDialogElement>('databaseDialog')?.open === false, 'relocate dialog stayed open');
  });

  await run('j15-migrate-success-collision-failure', async () => {
    const n = store.snapshot.tasks.length;
    await store.migrateDb(home + '/mig');
    await until(() => (store.settings.databasePath || '').replace(/\\/g, '/').includes('/mig/'), 'j15 migrate recorded');
    assert(store.snapshot.tasks.length === n, 'migrate lost tasks');
    assert((await store.host.e2eFs('exists', dbA)).exists, 'source removed by migrate');
    let threw = false;
    try { await store.migrateDb(home + '/mig'); } catch { threw = true; }
    assert(threw, 'migrate collision not rejected');
    await store.host.e2eFs('write', home + '/occupied/taskly.sqlite', 'not a database');
    threw = false;
    try { await store.migrateDb(home + '/occupied'); } catch { threw = true; }
    assert(threw, 'migrate onto a file not rejected');
    assert(store.dbOpen && store.snapshot.tasks.length === n, 'failed migrate disturbed the open db');
  });

  await run('j16-backup-export-restore-refused', async () => {
    const bp = home + '/backup.json';
    const count = await store.exportBackup(bp);
    assert(count > 0, 'export reported no tasks');
    const prev = await store.previewBackup(bp);
    assert(prev.taskCount === count, 'preview counts differ from export');
    await rpc.addTask('changed since preview', null, null, null, null);
    await until(() => store.snapshot.tasks.some((x) => x.text === 'changed since preview'),
      'j16 changed push bumped generation', 9000);
    let threw = false;
    try { await store.restoreBackup(bp); } catch { threw = true; }
    assert(threw, 'stale-preview restore not refused');
    await store.previewBackup(bp);
    await store.restoreBackup(bp);
    await store.refresh();
    assert(!store.snapshot.tasks.some((x) => x.text === 'changed since preview'), 'restore did not replace');
    // restore replaces rows in one transaction; identities are re-minted
    // by the engine (DATA-FORMAT §9), so assert content, not old ids.
    assert(store.snapshot.tasks.some((x) => x.text === 'alpha saved'), 'restore lost original tasks');
    assert(store.snapshot.tasks.length === prev.taskCount, 'restore count differs from preview');
    const bad = home + '/bad.json';
    await store.host.e2eFs('write', bad, '{not a backup');
    threw = false;
    try { await store.previewBackup(bad); } catch { threw = true; }
    assert(threw, 'invalid backup not refused');
  });

  await run('j17-new-task-default-list', async () => {
    const beta = store.snapshot.lists.find((l) => l.name === 'Beta');
    assert(!!beta, 'Beta list missing after restore');
    await store.setSetting('default-list-id', String(beta!.id));
    const tid = await quickAddViaUI('default list target');
    const t = store.taskById(tid);
    assert(!!t && t.listId === beta!.id, 'quick add ignored the default list');
    await store.setSetting('default-list-id', '0');
  });

  // #157: the check state machine is driven with engine-owned inputs only.
  // verify.rkt pins the update feed to a closed port, so every real attempt
  // ends in the error state; a dev run against the live feed may land on
  // up-to-date / available instead, and the outcome assertions branch.
  await run('j18-about-update-check', async () => {
    click($('.sidebar-settings'));
    await until(() => id('settingsSheetWrap')?.hidden === false, 'j18 settings open');
    const info = await rpc.appInfo();
    assert(!!info.version, 'j18 app_info returned no version');
    await until(() => id('aboutVer')?.textContent === info.version, 'j18 version filled');
    const diag = id('diagPre')?.textContent || '';
    assert(diag.includes(info.version) && diag.includes(info.platform) && diag.includes(info.databasePath),
      'j18 diagnostics lack release identity or data location: ' + diag.slice(0, 160));
    await store.setSetting('last-update-check', '0');
    const before = updateAttempts();
    setChecked(id<HTMLInputElement>('updAutoChk'), false);
    await untilStr(() => rpc.getSetting('auto-check-updates'), '0', 'j18 auto-check off persisted');
    await silentUpdateCheck();
    await wait(200);
    assert(updateAttempts() === before, 'j18 silent check ran with auto-check off');
    assert((await rpc.getSetting('last-update-check')) === '0', 'j18 stamp moved on a skipped check');
    setChecked(id<HTMLInputElement>('updAutoChk'), true);
    await untilStr(() => rpc.getSetting('auto-check-updates'), '1', 'j18 auto-check on persisted');
    await silentUpdateCheck();
    await until(() => updateAttempts() === before + 1, 'j18 unthrottled silent check ran');
    await until(() => updateView().state !== 'checking', 'j18 silent check settled', 20000);
    const stamp = await rpc.getSetting('last-update-check');
    assert(/^\d+$/.test(stamp) && Number(stamp) > 0, 'j18 stamp not written after a real attempt: ' + stamp);
    await silentUpdateCheck();
    await wait(200);
    assert(updateAttempts() === before + 1, 'j18 4-hour throttle did not hold');
    click(id('updBtn'));
    await until(() => updateAttempts() === before + 2, 'j18 manual check ran');
    await until(() => updateView().state !== 'checking' && id<HTMLButtonElement>('updBtn')?.disabled === false,
      'j18 manual check settled', 20000);
    assert((await rpc.getSetting('last-update-check')) === stamp, 'j18 manual check moved the stamp');
    const view = updateView();
    const help = id('updHelp');
    const label = id<HTMLButtonElement>('updBtn')?.textContent;
    if (view.state === 'error') {
      assert(help?.classList.contains('err') === true, 'j18 error not styled as error');
      assert(!!view.error && (help?.textContent || '').includes(view.error), 'j18 error reason missing from help');
      assert(label === t('updRetry'), 'j18 retry label missing: ' + label);
      assert(id('updPill')?.hidden === true, 'j18 pill shown on error');
    } else if (view.state === 'up-to-date') {
      assert(help?.classList.contains('ok') === true && help?.textContent === t('updUpToDate'),
        'j18 up-to-date message wrong: ' + help?.textContent);
      assert(id('updPill')?.hidden === true, 'j18 pill shown when up to date');
    } else if (view.state === 'available') {
      assert(id('updPill')?.hidden === false, 'j18 pill hidden on available');
      assert(label === t('updGoDownload'), 'j18 download label missing: ' + label);
      assert(!!view.version && (help?.textContent || '').includes(view.version), 'j18 available text lacks version');
    } else {
      throw new Error('j18 unexpected state ' + view.state);
    }
    click(id('settingsBack'));
    await until(() => id('settingsSheetWrap')?.hidden === true, 'j18 settings closed');
  });

  await report('done', true, '');
}