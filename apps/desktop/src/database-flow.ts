// Database lifecycle gate + dialog, ported from design/prototype/
// database-flow.js onto the engine RPCs (create/open/migrate) and the
// native pickers (glaze dialogs via host routes). PRODUCT-SPEC §2a:
// startup gate, exclusive create, two-step migrate, no silent overwrite.
import { t } from './i18n';
import * as store from './store';
import { announce, esc, ICONS } from './shared';

type Mode = 'create' | 'open' | 'migrate' | 'relocate';

let mode: Mode = 'create';
let confirmMigration = false;
let gateMode: 'gate' | 'recovery' = 'gate';
let gateError = '';
let chosenPath = '';
let trigger: HTMLElement | null = null;
let applying = false;
let picking = false;
let retrying = false;

const $ = <T extends HTMLElement = HTMLElement>(id: string) => document.getElementById(id) as T;

function dialog(): HTMLDialogElement { return $<HTMLDialogElement>('databaseDialog'); }

function fail(text: string): void {
  const err = $('databaseError');
  err.hidden = false;
  err.textContent = text;
  $('databaseChoose').setAttribute('aria-invalid', 'true');
}
function clearError(): void {
  const err = $('databaseError');
  err.hidden = true;
  err.textContent = '';
  $('databaseChoose').removeAttribute('aria-invalid');
}

export function setGateMode(m: 'gate' | 'recovery', error = ''): void {
  gateMode = m;
  gateError = error;
  refreshDatabaseUI();
}

export function refreshDatabaseUI(): void {
  const root = $('app');
  if (store.dbOpen) { gateMode = 'gate'; gateError = ''; }
  const gate = $('databaseGate');
  gate.hidden = store.dbOpen;
  root.classList.toggle('no-database', !store.dbOpen);
  $('dbMenuWrap').hidden = !store.dbOpen;
  if (!store.dbOpen) closeMenu();
  const recovery = gateMode === 'recovery';
  $('databaseRecovery').hidden = !recovery;
  $('databaseEmptyActions').hidden = recovery;
  $('databaseMissingPath').hidden = !recovery;
  $('databaseMissingPath').textContent = recovery ? store.settings.databasePath || t('dbMissingPathFallback') : '';
  $('databaseWelcomeTitle').textContent = recovery ? t('dbRecoveryTitle') : t('dbGateTitle');
  $('databaseStateBody').textContent = recovery ? t('dbRecoveryBody') : t('dbGateBody');
  root.querySelectorAll<HTMLElement>('.sidebar .tiles, .sidebar .sect, .sidebar #lists, .sidebar #tags, .sidebar .database-identity, .pane .phead, .pane #filterBar, .pane .quickadd, .pane .rows, .pane .undo-banner, .pane .statusbar, .pane .dpop').forEach(n => { n.inert = !store.dbOpen; });
  const gateErr = $('databaseGateError');
  gateErr.hidden = !gateError;
  gateErr.textContent = gateError;
  document.querySelectorAll<HTMLElement>('[data-db-name]').forEach((n) => {
    n.textContent = store.dbOpen ? store.settings.databaseName || store.settings.databasePath : t('dbCurrentNone');
  });
  document.querySelectorAll<HTMLElement>('[data-db-path]').forEach((n) => {
    n.textContent = store.dbOpen ? store.settings.databasePath : t('dbPathNone');
  });
  document.querySelectorAll<HTMLButtonElement>('[data-db-requires-open]').forEach((n) => {
    n.disabled = !store.dbOpen;
  });
}

export function openDbDialog(next: Mode, button?: HTMLElement | null): void {
  if (dialog().open || applying || picking || retrying) return;
  trigger = button || (document.activeElement as HTMLElement | null);
  mode = next;
  confirmMigration = false;
  chosenPath = next === 'relocate' ? store.settings.databasePath : '';
  const titles: Record<Mode, string> = {
    create: t('dbCreateTitle'), open: t('dbOpenTitle'), migrate: t('dbMigrateTitle'), relocate: t('dbRelocateTitle'),
  };
  $('databaseDialogTitle').textContent = titles[mode];
  const desc = $('databaseDialogDescription');
  desc.textContent = mode === 'migrate' ? t('dbMigrateDesc') : '';
  desc.hidden = mode !== 'migrate';
  $('databaseNameField').hidden = mode !== 'create';
  $<HTMLInputElement>('databaseName').value = t('dbNameDefault');
  $('databasePathLabel').textContent = mode === 'open' || mode === 'relocate' ? t('dbFileLabel') : t('dbFolderLabel');
  renderLocation();
  $('databaseConfirm').hidden = true;
  $('databaseApply').textContent =
    mode === 'create' ? t('dbApplyCreate') : mode === 'migrate' ? t('dbApplyMigrate') : t('dbApplyOpen');
  clearError();
  dialog().showModal();
  (mode === 'create' ? $('databaseName') : $('databaseChoose')).focus();
}

function renderLocation(): void {
  const text = $('databasePathText');
  $('databasePickIcon').innerHTML = (mode === 'open' || mode === 'relocate' ? ICONS.file : ICONS.folder) ?? '';
  $('databasePickChevron').innerHTML = ICONS.chevDown ?? '';
  text.textContent = chosenPath || (mode === 'open' || mode === 'relocate' ? t('dbFileLabel') + '…' : t('dbFolderChoose'));
  text.title = chosenPath;
  $('databaseChoose').classList.toggle('is-set', !!chosenPath);
}

function closeMenu(restoreFocus = false): void {
  if ($('dbMenu').hidden) return;
  $('dbMenu').hidden = true;
  $('dbMenuBtn').setAttribute('aria-expanded', 'false');
  if (restoreFocus) $('dbMenuBtn').focus();
}

async function choose(): Promise<void> {
  if (picking || applying) return;
  picking = true;
  try {
    clearError();
    const path = mode === 'open' || mode === 'relocate'
      ? await store.host.pickFile(t('dbChooseBackup'), store.DB_FILTERS)
      : await store.host.pickFolder(t('dbChooseFolder'));
    if (path) {
      chosenPath = path;
      renderLocation();
      $('databaseApply').focus();
    }
  } catch (error) { fail(error instanceof Error ? error.message : String(error)); }
  finally { picking = false; }
}

async function apply(): Promise<void> {
  if (applying || picking) return;
  applying = true;
  $<HTMLButtonElement>('databaseApply').disabled = true;
  try { await applyOnce(); }
  finally {
    applying = false;
    $<HTMLButtonElement>('databaseApply').disabled = false;
  }
}

async function applyOnce(): Promise<void> {
  clearError();
  const name = ($('databaseName') as HTMLInputElement).value.trim();
  if (!chosenPath) { fail(t('dbErrNoPath')); $('databaseChoose').focus(); return; }
  if (mode === 'create') {
    if (!name || /[\\/:*?"<>|]/.test(name)) { fail(t('dbErrBadName')); $('databaseName').focus(); return; }
    try {
      await store.createDb(chosenPath, name);
    } catch (e) { fail(t('dbErrCreateFailed', e instanceof Error ? e.message : String(e))); return; }
    trigger = null;
    dialog().close();
    announce(t('dbCreated', name));
    focusQuickAdd();
    return;
  }
  if (mode === 'open' || mode === 'relocate') {
    if (!/\.(sqlite|sqlite3|db)$/i.test(chosenPath)) { fail(t('dbErrBadExtension')); return; }
    try {
      await store.openDb(chosenPath);
    } catch (e) { fail(t('dbErrOpenFailed', e instanceof Error ? e.message : String(e))); return; }
    trigger = null;
    dialog().close();
    announce(mode === 'relocate' ? t('dbRelocated') : t('statusDatabaseConnected'));
    focusQuickAdd();
    return;
  }
  // migrate: two-step confirm; only switch on success.
  if (!confirmMigration) {
    confirmMigration = true;
    $('databaseFields').hidden = true;
    $('databaseConfirm').hidden = false;
    $('databaseConfirm').textContent = t('dbMigrateConfirmText', store.settings.databasePath, chosenPath + '/taskly.sqlite');
    $('databaseApply').textContent = t('dbConfirmMigrate');
    $('databaseCancel').focus();
    return;
  }
  try {
    await store.migrateDb(chosenPath);
  } catch (e) {
    $('databaseFields').hidden = false;
    $('databaseConfirm').hidden = true;
    confirmMigration = false;
    $('databaseApply').textContent = t('dbApplyMigrate');
    fail(t('dbErrMigrateFailed', e instanceof Error ? e.message : String(e)));
    return;
  }
  dialog().close();
  announce(t('dbMigrated'));
}

function focusQuickAdd(): void {
  const input = document.getElementById('quickAdd') as HTMLInputElement | null;
  if (input) input.focus();
}

export async function revealDatabase(): Promise<void> {
  const path = store.settings.databasePath;
  if (!path) return;
  const ok = await store.host.reveal(path);
  if (!ok) announce(t('revealUnavailable', path));
}

export function initDatabaseFlow(beforeSwitch: () => Promise<boolean>): void {
  document.addEventListener('click', async (e) => {
    const target = e.target as HTMLElement;
    if (target.closest('#dbMenuBtn')) {
      if (!store.dbOpen) return;
      if (!$('dbMenu').hidden) closeMenu(true);
      else {
        $('dbMenu').hidden = false;
        $('dbMenuBtn').setAttribute('aria-expanded', 'true');
        $('dbMenu').querySelector<HTMLButtonElement>('button')?.focus();
      }
      return;
    }
    const fromMenu = !!target.closest('#dbMenu');
    if (!fromMenu) closeMenu();
    const button = target.closest<HTMLElement>('[data-db-action]');
    if (!button) return;
    const action = button.dataset.dbAction || '';
    if (fromMenu) closeMenu(true);
    if (action === 'reveal') { void revealDatabase(); return; }
    if (action === 'retry') {
      if (retrying || applying || picking || dialog().open) return;
      retrying = true;
      const controls = Array.from($('databaseRecovery').querySelectorAll<HTMLButtonElement>('button'));
      controls.forEach(control => { control.disabled = true; });
      void store.openDb(store.settings.databasePath).then(() => {
        announce(t('statusDatabaseConnected'));
        focusQuickAdd();
      }).catch((err) => setGateMode('recovery', err instanceof Error ? err.message : String(err))).finally(() => {
        retrying = false;
        controls.forEach(control => { control.disabled = false; });
      });
      return;
    }
    if (action === 'create' || action === 'open' || action === 'migrate' || action === 'relocate') {
      if (!(await beforeSwitch())) return;
      openDbDialog(action, fromMenu ? $('dbMenuBtn') : button);
    }
  });
  document.addEventListener('keydown', (event) => {
    if ($('dbMenu').hidden) return;
    if (event.key === 'ArrowDown' || event.key === 'ArrowUp' || event.key === 'Home' || event.key === 'End') {
      const items = Array.from($('dbMenu').querySelectorAll<HTMLButtonElement>('button:not(:disabled)'));
      if (!items.length || !$('dbMenuWrap').contains(document.activeElement)) return;
      event.preventDefault();
      event.stopPropagation();
      const current = items.indexOf(document.activeElement as HTMLButtonElement);
      const next = event.key === 'Home' ? 0 : event.key === 'End' ? items.length - 1 :
        current < 0 ? (event.key === 'ArrowUp' ? items.length - 1 : 0) :
        (current + (event.key === 'ArrowDown' ? 1 : -1) + items.length) % items.length;
      items[next]?.focus();
      return;
    }
    if (event.key === 'Escape') {
      event.preventDefault();
      event.stopPropagation();
      closeMenu(true);
    }
  }, true);
  document.addEventListener('focusin', event => {
    if (event.target instanceof Node && !$('dbMenuWrap').contains(event.target)) closeMenu();
  });
  $('databaseChoose').addEventListener('click', () => { void choose(); });
  $('databaseCancel').addEventListener('click', () => { if (!applying && !picking) dialog().close(); });
  dialog().addEventListener('cancel', event => { if (applying || picking) event.preventDefault(); });
  $('databaseApply').addEventListener('click', () => { void apply(); });
  dialog().addEventListener('keydown', (event) => {
    if (event.key === 'Enter' && (event.target as HTMLElement).tagName === 'INPUT') {
      event.preventDefault();
      void apply();
    }
  });
  dialog().addEventListener('close', () => {
    clearError();
    $('databaseFields').hidden = false;
    const previous = trigger;
    trigger = null;
    if (previous && previous.isConnected && previous.getClientRects().length && !previous.closest('[inert]')) previous.focus();
  });
  store.onChange(refreshDatabaseUI);
  refreshDatabaseUI();
}

export { esc };