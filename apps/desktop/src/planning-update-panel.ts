// Planning view adapter for the shared check controller. No path, manifest,
// download or installation operation originates from this panel.
import { appInfo, getSetting, setSetting, checkUpdates, apiPost } from '@taskly/core';
import { createUpdateCheck } from './update-check';
type Translate=(zh:string,en:string)=>string;
const releases='https://github.com/turlamai-labs/taskly/releases/latest';
const el=<K extends keyof HTMLElementTagNameMap>(tag:K,text?:string):HTMLElementTagNameMap[K]=>{
  const node=document.createElement(tag);if(text!==undefined)node.textContent=text;return node;
};
export function createPlanningUpdatePanel(tr:Translate,onOffer?:(available:boolean)=>void){
  const section=el('section');section.setAttribute('aria-labelledby','planningAboutTitle');
  const title=el('h3',tr('关于 Taskly','About Taskly'));title.id='planningAboutTitle';
  const version=el('p',tr('版本读取中…','Reading version…'));version.id='planningVersion';version.className='meta-text';
  const auto=el('select');auto.id='planningAutoUpdate';
  for(const [value,label] of [['1',tr('开启','On')],['0',tr('关闭','Off')]] as const){
    const option=el('option',label);option.value=value;auto.append(option);
  }
  const label=el('label',tr('自动检查更新','Automatically check for updates'));label.append(auto);
  const check=el('button',tr('检查更新','Check for updates'));check.id='planningCheckUpdate';check.type='button';
  const download=el('button',tr('前往下载页','Go to downloads'));download.id='planningDownloadUpdate';download.type='button';download.hidden=true;
  const status=el('p');status.id='planningUpdateStatus';status.className='meta-text';status.setAttribute('role','status');
  const preferenceStatus=el('p');preferenceStatus.className='meta-text';preferenceStatus.setAttribute('role','status');
  section.append(title,version,label,preferenceStatus,check,download,status);
  let preferenceBusy=false,preferenceReady=false,confirmed='1',checking=false,manual=false,opening=false;
  const updates=createUpdateCheck({getSetting,setSetting,check:checkUpdates,
    now:()=>Math.floor(Date.now()/1000),changed:()=>render()});
  function render(){
    const view=updates.view();
    auto.value=confirmed;auto.disabled=preferenceBusy||!preferenceReady||checking;
    check.disabled=checking||preferenceBusy||opening;
    download.hidden=view.state!=='available';download.disabled=checking||opening;
    check.textContent=view.state==='error'&&manual?tr('重试检查','Retry check'):tr('检查更新','Check for updates');
    switch(view.state){
      case 'checking':status.textContent=tr('正在检查…','Checking…');break;
      case 'available':status.textContent=tr('发现新版本：','New version available: ')+(view.version??'');break;
      case 'up-to-date':status.textContent=tr('当前已是最新版本。','You are up to date.');break;
      case 'error':status.textContent=manual?tr('无法检查更新，请重试。','Could not check for updates. Retry.'):'';break;
      default:status.textContent='';
    }
    onOffer?.(view.state==='available');
  }
  async function refresh(){
    if(preferenceBusy)return;
    preferenceBusy=true;render();
    try{
      confirmed=(await getSetting('auto-check-updates'))==='0'?'0':'1';
      preferenceReady=true;preferenceStatus.textContent='';
    }catch{
      preferenceReady=false;
      preferenceStatus.textContent=tr('无法读取自动检查设置。','Could not read auto-check preference.');
    }finally{preferenceBusy=false;render();}
    try{
      const info=await appInfo();
      version.textContent=tr('版本 ','Version ')+info.version+' · '+info.platform+' '+info.architecture;
    }catch{version.textContent=tr('版本信息不可用。','Version information unavailable.');}
  }
  auto.addEventListener('change',()=>void (async()=>{
    if(preferenceBusy||checking||!preferenceReady){render();return;}
    const desired=auto.value==='0'?'0':'1';
    preferenceBusy=true;render();
    try{
      await setSetting('auto-check-updates',desired);
      confirmed=desired;
      preferenceStatus.textContent=tr('设置已保存。','Preference saved.');
    }catch{preferenceStatus.textContent=tr('保存失败，保留原设置。','Save failed; previous preference retained.');}
    finally{preferenceBusy=false;render();}
  })());
  async function run(reason:'manual'|'silent'){
    if(checking||opening||preferenceBusy)return;
    manual=reason==='manual';checking=true;render();
    try{await updates.check(reason);}finally{checking=false;render();}
  }
  check.addEventListener('click',()=>void run('manual'));
  download.addEventListener('click',()=>void (async()=>{
    if(opening||checking||updates.view().state!=='available')return;
    opening=true;render();
    let ok=false;
    try{ok=await apiPost<boolean>('api/host/open_url',{url:releases});}catch{/* no browser fallback */}
    finally{opening=false;render();}
    if(!ok)status.textContent=tr('无法打开下载页，请重试。','Could not open the downloads page. Retry.');
  })());
  // Initial render occurs only after the caller has created its Settings
  // button; no network or preference mutation is performed here.
  render();
  return {element:section,refresh,checkSilently:()=>run('silent')};
}
