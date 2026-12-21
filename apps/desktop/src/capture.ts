// Quick-capture popup (#141 slice 3) — the second, small web window the
// global hotkey opens (index.html#capture). Same backend, same engine:
// Enter commits through the same quick-add pipeline as the main pane
// (PRODUCT-SPEC §4), then the host closes the popup and pushes `changed`
// so the main window refetches. Esc closes without writing.
import * as rpc from '@taskly/core';
import { t, setLang, resolveLang } from './i18n';
import * as store from './store';
import { initTheme, applyTheme } from './theme';
import { createCaptureFlow } from './capture-flow';

export async function bootCapture(): Promise<void> {
  document.body.classList.add('capture-mode');
  document.body.innerHTML =
    '<div class="window capture-window"><div class="capture">' +
    '<input id="capInput" type="text" autocomplete="off">' +
    '<div class="cap-hint" id="capHint"></div>' +
    '<div class="cap-err" id="capErr" hidden></div>' +
    '</div></div>';
  const input = document.getElementById('capInput') as HTMLInputElement;
  const hint = document.getElementById('capHint') as HTMLElement;
  const err = document.getElementById('capErr') as HTMLElement;

  try { store.setSettings(await rpc.getSettings()); } catch { /* gate-less defaults */ }
  setLang(resolveLang(store.settings.language));
  initTheme();
  applyTheme();
  input.placeholder = t('capturePlaceholder');
  input.setAttribute('aria-label', t('capturePlaceholder'));
  hint.textContent = t('captureHint');

  // The popup never opens or creates a database: it only writes when the
  // engine already has one open (the main window owns the lifecycle).
  let save: ((text: string) => Promise<boolean>) | null = null;
  try {
    const owner = await rpc.planningStartup.owner();
    if (owner === 'planning') {
      const generation = await rpc.planningStartup.boundGeneration();
      if (generation !== null) {
        const api = rpc.createPlanningCandidate(generation);
        save = async text => { await api.quickCapture(text); return true; };
      }
    } else {
      await rpc.loadSnapshot('all', null, true);
      store.setDbOpen(true);
      save = async text => (await store.quickAdd(text)) !== null;
    }
  } catch {
    // Never infer legacy ownership from transport or binding failure.
  }
  if (!save) {
    input.disabled = true;
    hint.textContent = t('captureNoDb');
  }
  input.focus();
  // Page-load signal for the real-window verifier (no eval on webviews).
  document.title = 'Taskly Capture Ready';

  const fail = (e: unknown): void => {
    err.hidden = false;
    err.textContent = t('detailSaveFailed', e instanceof Error ? e.message : String(e));
  };

  const flow = createCaptureFlow({
    save: save ?? (async () => false),
    close: async () => {
      if (!await store.host.captureDone()) throw new Error(t('detailSaveFailed', ''));
    },
    committed: () => { input.value = ''; },
    changed: locked => { input.readOnly = locked; },
  });
  input.addEventListener('keydown', (e) => {
    if (e.isComposing) return;
    if (e.key === 'Escape') {
      e.preventDefault();
      void flow.dismiss().catch(fail);
      return;
    }
    if (e.key !== 'Enter' || !save) return;
    e.preventDefault();
    if (flow.busy()) return;
    err.hidden = true;
    void flow.submit(input.value).catch(fail);
  });
  if(new URLSearchParams(location.search).get('exclusive-e2e')==='1'){
    const { runExclusiveCaptureE2E }=await import('./planning-exclusive-e2e');
    void runExclusiveCaptureE2E(input);
  }
}