// Only the explicit verifier URL plus the existing host gate and exclusive
// owner permit these DOM journeys. They use the real window handlers.
import { apiPost, planningStartup, type PlanningCandidateClient } from '@taskly/core';
const pause=(ms:number)=>new Promise<void>(resolve=>setTimeout(resolve,ms));
function assert(ok:unknown,message:string):asserts ok {if(!ok)throw new Error(message);}
async function until(test:()=>boolean|Promise<boolean>,label:string){
  const end=Date.now()+30000;
  while(Date.now()<end){if(await test())return;await pause(100);}
  throw new Error('Timed out: '+label);
}
function get<T extends HTMLElement>(selector:string):T {
  const element=document.querySelector<T>(selector);
  assert(element,'Missing '+selector);return element;
}
const report=(id:string,ok:boolean,detail:string)=>apiPost<boolean>('api/host/e2e_report',{id:'exclusive-'+id,ok,detail});
type Report={id:string;ok:boolean};
async function reports(){
  return (await apiPost<{enabled:boolean;reports:Report[]}>('api/host/e2e',{})).reports;
}
async function enabled(){
  try{
    const gate=await apiPost<{enabled:boolean}>('api/host/e2e',{});
    return gate.enabled===true&&await planningStartup.owner()==='planning';
  }catch{return false;}
}
const idle=()=>!document.querySelector('.planning-shell[aria-busy="true"]');
const row=(id:number)=>document.querySelector<HTMLElement>('[data-task-id="'+id+'"]');
const fixture='Exclusive editor fixture';
const external='Exclusive external mutation';
const captured='Exclusive popup capture';

export async function runExclusiveWorkspaceE2E(day:string,api:PlanningCandidateClient){
  if(!await enabled())return;
  let stage='fixture';
  try{
    await until(idle,'workspace initial read');
    get<HTMLButtonElement>('#nav [data-view=inbox]').click();
    await until(()=>idle()&&get('#nav [data-view=inbox]').getAttribute('aria-current')==='page','Inbox view');
    get<HTMLInputElement>('#planningCapture').value=fixture;
    get<HTMLButtonElement>('#planningAdd').click();
    let id=0;
    await until(async()=>{
      id=(await api.snapshot(day,'inbox')).tasks.find(t=>t.title===fixture)?.id??0;
      return idle()&&id>0&&!!row(id);
    },'fixture persisted');
    await report(stage,true,'created through workspace DOM');
    stage='external-refresh';
    let other=0;
    await until(async()=>{
      other=(await api.snapshot(day,'inbox')).tasks.find(t=>t.title===external)?.id??0;
      return other>0&&!!row(other)&&idle();
    },'independent mutation rendered without a navigation action');
    await report(stage,true,'changed invalidation refetched Inbox');
    stage='editor-ready';
    get<HTMLButtonElement>('[data-task-id="'+id+'"] .task-open').click();
    await until(()=>idle()&&get<HTMLDialogElement>('#detail').open,'detail opened');
    get<HTMLInputElement>('#detail [name=title]').value='Unsaved exclusive draft';
    await report(stage,true,'editor open; unsaved draft');
    stage='draft-preserved';
    let captureId=0;
    await until(async()=>{
      captureId=(await api.snapshot(day,'inbox')).tasks.find(t=>t.title===captured)?.id??0;
      return captureId>0;
    },'popup task persisted');
    // Wait for the verifier to observe the closed popup. Its close also
    // emits changed; the open editor must still prevent a rerender.
    await until(async()=>(await reports()).some(r=>r.id==='exclusive-popup-closed'&&r.ok),'popup closed');
    assert(get<HTMLDialogElement>('#detail').open,'editor disappeared');
    assert(get<HTMLInputElement>('#detail [name=title]').value==='Unsaved exclusive draft','draft overwritten');
    assert(!row(captureId),'workspace refreshed while editor was open');
    await report(stage,true,'draft preserved while popup committed');
    stage='cancel-refresh';
    get<HTMLButtonElement>('#planningCancel').click();
    await until(()=>idle()&&!get<HTMLDialogElement>('#detail').open&&!!row(captureId),'deferred refresh after Cancel');
    assert((await api.detail(id)).title===fixture,'cancel persisted draft');
    const snap=await api.snapshot(day,'inbox');
    assert(snap.tasks.filter(t=>t.title===captured).length===1,'duplicate or missing popup task');
    await report(stage,true,'one capture, cancel preserved original, Inbox refreshed');
    await report('done',true,'exclusive cross-window journey complete');
  }catch(error){
    const msg=error instanceof Error?error.message:String(error);
    await report(stage,false,msg);
    await report('done',false,msg);
  }
}

export async function runExclusiveCaptureE2E(input:HTMLInputElement){
  if(!await enabled())return;
  try{
    assert(!input.disabled,'capture is disabled despite active binding');
    await report('popup-ready',true,'real popup bound to V6');
    await until(async()=>(await reports()).some(r=>r.id==='exclusive-popup-submit'&&r.ok),'verifier submit signal');
    input.value=captured;
    input.dispatchEvent(new KeyboardEvent('keydown',{key:'Enter',bubbles:true,cancelable:true}));
    input.dispatchEvent(new KeyboardEvent('keydown',{key:'Enter',bubbles:true,cancelable:true}));
  }catch(error){
    await report('popup-ready',false,error instanceof Error?error.message:String(error));
  }
}
