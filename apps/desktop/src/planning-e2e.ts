// Runs only in the explicit verifier page, after the host's candidate gate.
// Drive real DOM controls; use RPC reads only to independently verify state.
import { apiPost, type PlanningCandidateClient } from '@taskly/core';
const pause=(ms:number)=>new Promise<void>(r=>setTimeout(r,ms));
function assert(ok:unknown, message:string):asserts ok {if(!ok)throw new Error(message);}
async function until(test:()=>boolean|Promise<boolean>, label:string){
  const end=Date.now()+12000;
  while(Date.now()<end){if(await test())return;await pause(100);}
  throw new Error('Timed out: '+label);
}
function get<T extends HTMLElement>(selector:string):T {
  const e=document.querySelector<T>(selector);assert(e,'Missing '+selector);return e;
}
const idle=()=>!document.querySelector('.planning-shell[aria-busy="true"]');
const report=(id:string,ok:boolean,detail:string)=>apiPost<boolean>('api/host/e2e_report',{id:'planning-'+id,ok,detail});
export async function runPlanningE2E(day:string,api:PlanningCandidateClient){
  // Additional host gate prevents normal pages from running the harness.
  try{await apiPost('api/host/e2e',{});}catch{return;}
  let stage='capture';
  const title='Planning verifier task';
  const renamed='Planning verifier recurring task';
  try{
    await until(()=>idle(),'initial workspace');
    const capture=get<HTMLInputElement>('#planningCapture');
    capture.value=title;get<HTMLButtonElement>('#planningAdd').click();
    let id=0;
    await until(async()=>{if(!idle())return false;const s=await api.snapshot(day,'today');id=s.tasks.find(t=>t.title===title)?.id??0;return id>0&&!!document.querySelector('[data-task-id="'+id+'"]');},'capture persisted');
    await report(stage,true,'created by real quick-add handler');
    stage='date-command';
    const dated='Planning verifier dated';
    capture.value=dated+' @10am tomorrow';get<HTMLButtonElement>('#planningAdd').click();
    let datedId=0;
    await until(async()=>{if(!idle())return false;const s=await api.snapshot(day,'all');datedId=s.tasks.find(t=>t.title===dated)?.id??0;return datedId>0;},'dated capture persisted');
    const datedDetail=await api.detail(datedId);
    assert(!!datedDetail.plan.deadline&&datedDetail.plan.deadline>day&&datedDetail.dueTime==='10:00','date command not parsed: '+JSON.stringify(datedDetail.plan)+' '+datedDetail.dueTime);
    assert((await api.snapshot(day,'upcoming')).tasks.some(t=>t.id===datedId),'dated capture must appear in Upcoming');
    await report(stage,true,'@10am tomorrow parsed by the core quick-capture parser');
    // The dated capture switched the workspace to Upcoming; go back to Today.
    get<HTMLButtonElement>('#nav [data-view=today]').click();
    await until(()=>idle()&&!!document.querySelector('[data-task-id="'+id+'"]'),'back on Today');
    const row=()=>get<HTMLElement>('[data-task-id="'+id+'"]');
    stage='detail';
    row().querySelector<HTMLButtonElement>('.task-open')!.click();
    await until(()=>idle()&&get<HTMLDialogElement>('#detail').open,'open detail');
    get<HTMLInputElement>('#detail [name=title]').value=renamed;
    get<HTMLTextAreaElement>('#detail [name=notes]').value='verified note';
    get<HTMLSelectElement>('#detail [name=repeat]').value='weekly';
    get<HTMLButtonElement>('#detail button[type=submit]').click();
    await until(async()=>idle()&&!get<HTMLDialogElement>('#detail').open&&(await api.detail(id)).title===renamed,'save detail');
    const saved=await api.detail(id);assert(saved.notes==='verified note'&&saved.plan.recurrence==='weekly','detail mismatch');
    await report(stage,true,'atomic detail saved');
    stage='focus';
    row().querySelector<HTMLButtonElement>('.focus-toggle')!.click();
    await until(async()=>idle()&&(await api.snapshot(day,'today')).focus.includes(id),'focus persisted');
    await report(stage,true,'focus stored');
    stage='undo';
    row().querySelector<HTMLButtonElement>('.task-open')!.click();
    await until(()=>idle()&&get<HTMLDialogElement>('#detail').open,'reopen detail');
    get<HTMLButtonElement>('#planningDelete').click();
    await until(async()=>idle()&&!(await api.snapshot(day,'all')).tasks.some(t=>t.id===id),'delete persisted');
    get<HTMLButtonElement>('#planningUndo').click();
    await until(async()=>idle()&&(await api.snapshot(day,'all')).tasks.some(t=>t.id===id),'undo persisted');
    assert((await api.detail(id)).title===renamed,'undo lost identity');
    await report(stage,true,'original ID restored');
    stage='repeat';
    row().querySelector<HTMLButtonElement>('.check-task')!.click();
    await until(async()=>idle()&&(await api.detail(id)).completed,'complete persisted');
    const all=await api.snapshot(day,'all');
    assert(all.tasks.filter(t=>t.title===renamed&&!t.completed).length===1,'expected one successor');
    await report(stage,true,'exactly one recurring successor');
    stage='search';
    // Search is a header toggle; typing filters live through the host.
    get<HTMLButtonElement>('#searchToggle').click();
    const search=get<HTMLInputElement>('#planningSearch');
    search.value='verified note';search.dispatchEvent(new Event('input',{bubbles:true}));
    await until(()=>idle()&&!!document.querySelector('[data-task-id="'+id+'"]'),'search completed history');
    assert(document.querySelectorAll('[data-task-id]').length===2,'search must include history and successor');
    get<HTMLButtonElement>('#searchToggle').click();
    await until(()=>idle()&&!document.querySelector('[data-task-id="'+id+'"]'),'clear search');
    await report(stage,true,'notes search includes completed history; closing search restores Today');
    stage='order';
    const aTitle='Planning order A',bTitle='Planning order B';
    for(const title of [aTitle,bTitle]){
      capture.value=title;get<HTMLButtonElement>('#planningAdd').click();
      await until(async()=>idle()&&(await api.snapshot(day,'today')).tasks.some(t=>t.title===title),'create '+title);
    }
    const today=await api.snapshot(day,'today');
    const a=today.tasks.find(t=>t.title===aTitle),b=today.tasks.find(t=>t.title===bTitle);
    assert(a&&b,'missing order fixtures');
    const sort=get<HTMLSelectElement>('#planningSort');sort.value='manual';sort.dispatchEvent(new Event('change',{bubbles:true}));
    get<HTMLButtonElement>('[data-task-id="'+b.id+'"] [data-move=up]').click();
    await until(async()=>{if(!idle())return false;const snap=await api.snapshot(day,'today');const ar=snap.tasks.find(t=>t.id===a.id)?.rank,br=snap.tasks.find(t=>t.id===b.id)?.rank;return ar!=null&&br!=null&&br<ar;},'manual order persisted');
    const ids=Array.from(document.querySelectorAll<HTMLElement>('[data-task-id]')).map(x=>Number(x.dataset.taskId));
    assert(ids.indexOf(b.id)<ids.indexOf(a.id),'manual order not rendered');
    await report(stage,true,'manual order persisted and rendered');
    stage='cancel';
    get<HTMLButtonElement>('[data-task-id="'+a.id+'"] .task-open').click();
    await until(()=>idle()&&get<HTMLDialogElement>('#detail').open,'open cancel draft');
    get<HTMLInputElement>('#detail [name=title]').value='Unsaved draft';
    get<HTMLButtonElement>('#planningCancel').click();
    await until(()=>!get<HTMLDialogElement>('#detail').open,'cancel draft');
    assert((await api.detail(a.id)).title===aTitle,'cancel persisted draft');
    await report(stage,true,'cancel does not persist draft');
    await report('done',true,'candidate DOM journey completed');
  }catch(e){const msg=e instanceof Error?e.message:String(e);await report(stage,false,msg);await report('done',false,msg);}
}
