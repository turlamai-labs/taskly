// Development-only real database dialog. Layout/tokens are shared with
// the existing planning prototype; no browser-supplied filesystem paths.
import { planningSelection, type PlanningCandidateClient } from '@taskly/core';

type Binding = { api: PlanningCandidateClient; generation: number };
type State = Awaited<ReturnType<typeof planningSelection.status>>;
type Action = 'select' | 'new' | 'export' | 'recover' | 'upgrade';
import { planningTr as tr } from './planning-preferences';
const el = <K extends keyof HTMLElementTagNameMap>(tag: K, text?: string): HTMLElementTagNameMap[K] => {
  const node = document.createElement(tag);
  if (text !== undefined) node.textContent = text;
  return node;
};
const btn = (id: string, text: string) => {
  const node = el('button', text);
  node.id = id; node.type = 'button';
  return node;
};
export function createDatabaseDialog(binding?: Binding) {
  const dialog = el('dialog'); dialog.id = 'databaseDialog';
  const title = el('h2', tr('数据库','Database')); title.id = 'databaseTitle';
  dialog.setAttribute('aria-labelledby',title.id);
  const done = btn('databaseDone',tr('完成','Done'));
  const header = el('header'); header.append(title,done);
  const stateText = el('p'); stateText.id = 'databaseState';
  const hint = el('p',tr('新建、恢复和升级不会覆盖原文件，也不会自动切换数据库。','Creation, recovery and upgrade never overwrite existing files or switch databases automatically.'));
  hint.className = 'meta-text';
  const actions = el('div'); actions.className = 'database-actions';
  const select = btn('dbSelect',tr('打开已有数据库','Open existing database')); select.className='primary-action';
  const create = btn('dbNew',tr('创建新数据库','Create new database'));
  const backup = btn('dbExport',tr('导出完整数据库备份','Export complete database snapshot'));
  const recover = btn('dbRecover',tr('从备份恢复为新数据库','Restore to a new database'));
  const upgrade = btn('dbUpgrade',tr('升级 0.1–0.3 版数据库为新副本','Upgrade a 0.1–0.3 database to a new copy'));
  const restart = btn('dbRestart',tr('重新加载工作台','Reload workspace')); restart.hidden=true;
  const outcome = el('p'); outcome.id='databaseOutcome'; outcome.setAttribute('role','status'); outcome.setAttribute('aria-live','polite');
  actions.append(select,create,backup,recover,upgrade,restart);
  dialog.append(header,stateText,hint,actions,outcome);
  let observed:State|undefined, pending=false, changed=false, restarting=false;
  const outcomeText = (result:string,message:string) => {
    outcome.dataset.result=result; outcome.textContent=message;
  };
  const update = () => {
    const interactive=observed?.available===true&&!changed;
    const usable=interactive&&binding!==undefined;
    select.disabled=pending||!interactive;
    create.disabled=pending||!interactive;
    backup.disabled=pending||!usable;
    recover.disabled=pending||!(interactive||usable);
    upgrade.disabled=pending||!(interactive||usable);
    restart.hidden=!changed;
    restart.disabled=pending;
    done.disabled=pending||changed;
    if(pending) dialog.setAttribute('aria-busy','true'); else dialog.removeAttribute('aria-busy');
  };
  const reload = () => {
    // Discard all DOM, drafts, callbacks and bound clients. Do not run the
    // acceptance journey again just because the user selected a database.
    const url=new URL(location.href);
    for(const key of ['planning-e2e','exclusive-e2e','planning-db-e2e','planning-startup-e2e'])url.searchParams.delete(key);
    // The separate host-gated recovery verifier deliberately retains its
    // recovery-e2e query: host reports select the next phase after reload.
    restarting=true;
    try {
      // A same-URL hash navigation is not a reliable document restart.
      // Reload explicitly so no previous workspace handlers survive.
      if(url.href===location.href)location.reload();
      else location.replace(url.href);
    }catch{restarting=false;pending=false;changed=true;outcomeText('error',tr('请重新加载工作台。','Please reload the workspace.'));update();}
  };
  restart.addEventListener('click',reload);
  done.addEventListener('click',()=>{if(!pending&&!changed)dialog.close();});
  dialog.addEventListener('cancel',e=>{if(pending||changed)e.preventDefault();});
  async function open(preferred?:'new'|'upgrade'|'select') {
    if(dialog.open||pending)return;
    observed=undefined; changed=false; pending=true;
    stateText.textContent=tr('正在读取数据库状态…','Reading database state…');
    outcomeText('pending',''); update(); dialog.showModal();
    try{
      observed=await planningSelection.status();
      if(observed.available){
        const startup=await planningSelection.startupStatus();
        if(!startup.available||startup.mode==='selection-invalid'){
          changed=true;
          stateText.textContent=tr('数据库选择记录无法确认，请重新检查。','Database selection cannot be confirmed. Retry the check.');
          return;
        }
      }
      if(observed.available){
        changed=!Number.isSafeInteger(observed.generation)||observed.generation<0||
          (binding ? !observed.selected||observed.generation!==binding.generation : observed.selected);
      }
      stateText.textContent=changed?tr('数据库状态已改变。请重新加载工作台。','Database state changed. Reload the workspace.'):
        binding?tr('已连接数据库','Database connected'):
        observed.available?tr('尚未连接数据库','No database connected'):tr('数据库管理不可用','Database management is unavailable');
    }catch{changed=true;stateText.textContent=tr('无法确认数据库状态','Could not confirm database state');outcomeText('error',tr('请重新检查。','Retry the check.'));}
    finally{
      pending=false;update();
      const focus=preferred==='new'?create:preferred==='upgrade'?upgrade:preferred==='select'?select:null;
      if(focus&&!focus.disabled)focus.focus();
    }
  }
  async function run(action:Action) {
    if(pending||changed)return;
    const state=observed;
    if((action==='select'||action==='new')&&!state?.available)return;
    if(!state?.available)return;
    if(action==='export'&&!binding)return;
    pending=true;update();outcomeText('pending',tr('等待文件操作完成…','Waiting for file operation…'));
    try{
      // Recheck metadata before any file action; the host also checks
      // generation before and after the native picker.
      const startup=await planningSelection.startupStatus();
      if(!startup.available||startup.mode==='selection-invalid'){
        changed=true;outcomeText('error',tr('数据库选择记录异常，请重新检查。','Invalid selection record. Retry the check.'));return;
      }
      if(action==='select'&&state?.available){
        const result=await planningSelection.select(state.generation);
        if(result.status==='selected'){changed=true;reload();return;}
        outcomeText('cancelled',tr('已取消，未更改数据库。','Cancelled. Database unchanged.'));
      }else if(action==='new'&&state?.available){
        const result=await planningSelection.prepareNew(state.generation);
        outcomeText(result.status,result.status==='prepared'?tr('新数据库已创建。请选择打开数据库以开始使用。','New database created. Use Open to start using it.'):tr('已取消，未更改数据库。','Cancelled. Database unchanged.'));
      }else if(action==='export'&&binding){
        const result=await binding.api.exportSnapshot();
        outcomeText(result.status,result.status==='exported'?tr('完整备份已导出。','Complete snapshot exported.'):tr('已取消，未更改数据库。','Cancelled. Database unchanged.'));
      }else if(action==='recover'||action==='upgrade'){
        const result=state?.available
          ? await (action==='recover'?planningSelection.recoverCopy(state.generation):planningSelection.upgradeCopy(state.generation))
          : await (action==='recover'?binding!.api.recoverCopy():binding!.api.upgradeCopy());
        outcomeText(result.status,result.status==='prepared'?(action==='upgrade'?tr('升级副本已准备。请选择打开数据库以切换。','Upgraded copy prepared. Use Open to switch.'):tr('新副本已准备。请选择打开数据库以切换。','New copy prepared. Use Open to switch.')):tr('已取消，未更改数据库。','Cancelled. Database unchanged.'));
      }
    }catch(e){outcomeText('error',e instanceof Error?e.message:String(e));}
    finally{if(!restarting){pending=false;update();}}
  }
  select.addEventListener('click',()=>void run('select'));
  create.addEventListener('click',()=>void run('new'));
  backup.addEventListener('click',()=>void run('export'));
  recover.addEventListener('click',()=>void run('recover'));
  upgrade.addEventListener('click',()=>void run('upgrade'));
  update();
  return {element:dialog,open};
}
