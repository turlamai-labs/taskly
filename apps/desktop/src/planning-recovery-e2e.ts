// Separate recovery journey. URL alone cannot enable these actions.
// Host reports coordinate staged native picker results across real reloads.
import { apiPost, planningStartup, appInfo, getSetting, type PlanningCandidateClient } from '@taskly/core';
const pause=(ms:number)=>new Promise<void>(resolve=>setTimeout(resolve,ms));
function assert(ok:unknown,message:string):asserts ok {if(!ok)throw new Error(message);}
async function until(test:()=>boolean|Promise<boolean>,label:string){
  const end=Date.now()+40000;
  while(Date.now()<end){if(await test())return;await pause(100);}
  throw new Error('Timed out: '+label);
}
function get<T extends HTMLElement>(selector:string):T {
  const node=document.querySelector<T>(selector);assert(node,'Missing '+selector);return node;
}
type Report={id:string;ok:boolean};
const prefix='recovery-';
const report=(id:string,ok:boolean,detail:string)=>apiPost<boolean>('api/host/e2e_report',{id:prefix+id,ok,detail});
const state=()=>apiPost<{enabled:boolean;reports:Report[]}>('api/host/e2e',{});
const seen=(reports:Report[],id:string)=>reports.some(r=>r.id===prefix+id&&r.ok);
const waitSignal=(id:string)=>until(async()=>seen((await state()).reports,id),id);
const idle=()=>!document.querySelector('.planning-shell[aria-busy="true"]');
const fixture='Recovery snapshot task',later='Recovery later task';
async function openDialog(selector:string){
  get<HTMLButtonElement>(selector).click();
  await until(()=>get<HTMLDialogElement>('#databaseDialog').open&&!get('#databaseDialog').hasAttribute('aria-busy'),'management dialog ready');
}
async function step(signal:string,button:string,result:string){
  await waitSignal(signal);
  const control=get<HTMLButtonElement>(button);assert(!control.disabled,'Disabled '+button);
  control.click();
  await until(()=>!get('#databaseDialog').hasAttribute('aria-busy')&&get('#databaseOutcome').dataset.result===result,signal+' '+result);
  await report(signal+'-done',true,result);
}
async function select(signal:string){
  await waitSignal(signal);
  const control=get<HTMLButtonElement>('#dbSelect');assert(!control.disabled,'Select disabled');
  control.click();
  // The next phase is entered only by the new document, not this handler.
}
async function addTask(day:string,api:PlanningCandidateClient,title:string){
  const input=get<HTMLInputElement>('#planningCapture');
  input.value=title;get<HTMLButtonElement>('#planningAdd').click();
  await until(async()=>idle()&&(await api.snapshot(day,'inbox')).tasks.some(t=>t.title===title),'persist '+title);
}
async function inbox(){
  get<HTMLButtonElement>('#nav [data-view=inbox]').click();
  await until(()=>idle()&&get('#nav [data-view=inbox]').getAttribute('aria-current')==='page','Inbox view');
}
export async function runRecoveryE2E(day:string,api?:PlanningCandidateClient){
  let gate;
  try{gate=await state();if(gate.enabled!==true)return;}
  catch{return;}
  let stage='entry';
  try{
    if(!api){
      assert(!document.querySelector('.planning-shell,#planningCapture'),'Unbound task controls exposed');
      const mode=get('#databaseGate').dataset.mode;
      if(!seen(gate.reports,'repair')){
        stage='invalid';
        assert(mode==='selection-invalid','Expected malformed selection');
        assert(!document.querySelector('#databaseGateOpen'),'Malformed selection permits management');
        assert(!!document.querySelector('#planningSettingsOpen'),'Settings unavailable while unbound');
        // Exercise the real settings controls even while the selection is
        // malformed; use the same preference RPC as ordinary users.
        get<HTMLButtonElement>('#planningSettingsOpen').click();
        const version=(await appInfo()).version;
        const auto=get<HTMLSelectElement>('#planningAutoUpdate');
        await until(()=>!auto.disabled&&get('#planningVersion').textContent?.includes(version)===true,'unbound About and auto-check');
        const previous=await getSetting('auto-check-updates');
        const original=previous==='0'?'0':'1';
        for(const value of [original==='1'?'0':'1',original]){
          auto.value=value;auto.dispatchEvent(new Event('change',{bubbles:true}));
          await until(async()=>!auto.disabled&&auto.value===value&&await getSetting('auto-check-updates')===value,'persist auto-check preference');
        }
        const closeTray=get<HTMLSelectElement>('#planningCloseTray');
        const autostart=get<HTMLSelectElement>('#planningAutostart');
        const record=get<HTMLButtonElement>('#planningShortcutRecord');
        await until(()=>!closeTray.disabled&&!record.disabled,'desktop preferences ready');
        assert(autostart.disabled,'Development interpreter must not enable login launch');
        const originalTray=(await getSetting('close-to-tray'))==='0'?'0':'1';
        for(const value of [originalTray==='1'?'0':'1',originalTray]){
          closeTray.value=value;closeTray.dispatchEvent(new Event('change',{bubbles:true}));
          await until(async()=>!closeTray.disabled&&closeTray.value===value&&await getSetting('close-to-tray')===value,'persist close behavior');
        }
        const originalShortcut=await getSetting('global-quick-add');
        const idleLabel=record.textContent;
        async function beginRecording(){
          record.focus();
          await until(()=>document.activeElement===record,'recorder received focus');
          record.click();
          assert(record.textContent!==idleLabel,'Recorder did not enter recording state');
        }
        await beginRecording();
        const escapeKey=new KeyboardEvent('keydown',{key:'Escape',bubbles:true,cancelable:true});
        record.dispatchEvent(escapeKey);
        assert(escapeKey.defaultPrevented&&record.textContent===idleLabel,'Escape did not cancel recording');
        for(const shiftKey of [false,true]){
          await beginRecording();
          const tabKey=new KeyboardEvent('keydown',{key:'Tab',shiftKey,bubbles:true,cancelable:true});
          record.dispatchEvent(tabKey);
          assert(!tabKey.defaultPrevented&&record.textContent===idleLabel,'Tab navigation trapped by recorder');
        }
        await beginRecording();
        // Use the adjacent enabled button, and prove actual focus movement
        // before checking cancellation (some WebViews deliver blur later).
        const nextControl=get<HTMLButtonElement>('#planningShortcutReset');
        nextControl.focus();
        await until(()=>document.activeElement===nextControl,'focus moved away from recorder');
        await until(()=>record.textContent===idleLabel,'Focus loss did not cancel recording');
        assert(await getSetting('global-quick-add')===originalShortcut,'Cancelled recording changed preference');
        await beginRecording();
        get<HTMLButtonElement>('#planningSettingsDone').click();
        await until(()=>!get<HTMLDialogElement>('#settingsDialog').open&&record.textContent===idleLabel,'settings closed and recording cancelled');
        assert(await getSetting('global-quick-add')===originalShortcut,'Closing settings changed shortcut');
        assert(!document.querySelector('.planning-shell,#planningCapture'),'Settings activated a database');
        await report('invalid-ready',true,'retry-only malformed selection, About and update preference verified');
        await waitSignal('repair');
        get<HTMLButtonElement>('#databaseGateRetry').click();
        return;
      }
      stage='legacy';
      // A 0.1–0.3 installation is offered an upgrade copy before anything
      // else; the offer itself creates nothing.
      if(mode==='legacy-present'&&!seen(gate.reports,'legacy-clear')){
        assert(!!document.querySelector('#databaseGateOpen'),'Previous database offer missing');
        assert(!document.querySelector('.planning-shell,#planningCapture'),'Previous offer activated a database');
        await openDialog('#databaseGateOpen');
        assert(!get<HTMLButtonElement>('#dbUpgrade').disabled,'Upgrade disabled');
        await report('legacy-ready',true,'previous database offered for upgrade');
        await waitSignal('legacy-clear');
        get<HTMLButtonElement>('#databaseGateRetry').click();
        return;
      }
      stage='fresh';
      assert(mode==='fresh','Expected fresh startup after external repair');
      await openDialog('#databaseGateOpen');
      assert(get<HTMLButtonElement>('#dbExport').disabled,'Unbound export enabled');
      await report('fresh-ready',true,'explicit unbound creation');
      await step('new-cancel','#dbNew','cancelled');
      await step('new-prepare','#dbNew','prepared');
      await select('select-first');
      return;
    }
    if(seen(gate.reports,'select-restored')){
      stage='restored';
      await until(idle,'reloaded workspace');
      const snap=await api.snapshot(day,'all');
      assert(snap.tasks.filter(t=>t.title===fixture).length===1,'restored fixture missing or duplicated');
      assert(!snap.tasks.some(t=>t.title===later),'post-backup task leaked into restored snapshot');
      assert(get<HTMLInputElement>('#planningCapture').value==='','old input survived reload');
      assert(!get<HTMLDialogElement>('#databaseDialog').open,'old dialog survived reload');
      await inbox();
      const task=snap.tasks.find(t=>t.title===fixture)!;
      await until(()=>!!document.querySelector('[data-task-id="'+task.id+'"]'),'restored fixture rendered');
      await report('done',true,'restored database rendered in new document');
      return;
    }
    stage='first-selected';
    assert(seen(gate.reports,'select-first'),'Unexpected bound workspace');
    await until(idle,'first workspace');
    assert((await api.snapshot(day,'all')).tasks.length===0,'new file not empty');
    await inbox();
    await addTask(day,api,fixture);
    await openDialog('#databaseOpen');
    await report('first-ready',true,'new database active and task committed');
    stage='copies';
    await step('export','#dbExport','exported');
    await step('collision','#dbExport','error');
    await step('restore','#dbRecover','prepared');
    // A database written by 0.1–0.3 becomes a separate copy the same way.
    await step('upgrade','#dbUpgrade','prepared');
    get<HTMLButtonElement>('#databaseDone').click();
    await until(()=>!get<HTMLDialogElement>('#databaseDialog').open&&idle(),'dialog closed');
    await addTask(day,api,later);
    await openDialog('#databaseOpen');
    await report('switch-ready',true,'later task in original only');
    await select('select-restored');
  }catch(error){
    const msg=error instanceof Error?error.message:String(error);
    await report(stage,false,msg);
  }
}
