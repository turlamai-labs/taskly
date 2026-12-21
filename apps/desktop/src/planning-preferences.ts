// Candidate preferences share the application's existing validated
// settings RPCs. Nothing here opens or selects a database.
import { getSetting, setSetting } from '@taskly/core';
import { createPlanningUpdatePanel } from './planning-update-panel';
import { createPlanningHostPanel } from './planning-host-panel';
type Language='zh'|'en';
type Appearance='system'|'light'|'dark';
let language:Language='zh', appearance:Appearance='system';
const system=window.matchMedia('(prefers-color-scheme: dark)');
const validLanguage=(v:string):Language=>v==='en'?'en':'zh';
const validAppearance=(v:string):Appearance=>v==='dark'||v==='light'?v:'system';
export const planningIsZh=()=>language==='zh';
export const planningTr=(zh:string,en:string)=>planningIsZh()?zh:en;
const tr=planningTr;
function apply(){
  document.documentElement.dataset.tasklyTheme=appearance==='system'?(system.matches?'dark':'light'):appearance;
}
system.addEventListener('change',()=>{if(appearance==='system')apply();});
export async function loadPlanningPreferences(){
  try{language=validLanguage(await getSetting('language'));}catch{language=navigator.language.toLowerCase().startsWith('zh')?'zh':'en';}
  try{appearance=validAppearance(await getSetting('theme'));}catch{appearance='system';}
  apply();
}
const el=<K extends keyof HTMLElementTagNameMap>(tag:K,text?:string):HTMLElementTagNameMap[K]=>{
  const node=document.createElement(tag);if(text!==undefined)node.textContent=text;return node;
};
const option=(value:string,text:string)=>{const o=el('option',text);o.value=value;return o;};
export function createPlanningSettings(manage?:()=>void,onOffer?:(available:boolean)=>void){
  const dialog=el('dialog');dialog.id='settingsDialog';dialog.setAttribute('aria-labelledby','settingsTitle');
  const header=el('header'),title=el('h2',tr('设置','Settings'));title.id='settingsTitle';
  const done=el('button',tr('完成','Done'));done.id='planningSettingsDone';done.type='button';header.append(title,done);
  const theme=el('select');theme.id='appearance';theme.append(option('system',tr('跟随系统','System')),option('light',tr('浅色','Light')),option('dark',tr('深色','Dark')));
  const lang=el('select');lang.id='planningLanguage';lang.append(option('zh','简体中文'),option('en','English'));
  const themeLabel=el('label',tr('外观','Appearance'));themeLabel.append(theme);
  const langLabel=el('label',tr('语言','Language'));langLabel.append(lang);
  const note=el('p',tr('语言在下次启动工作台时生效。','Language takes effect the next time the workspace starts.'));note.className='meta-text';
  const outcome=el('p');outcome.id='planningSettingsOutcome';outcome.setAttribute('role','status');
  const db=el('button',tr('管理数据库','Manage database'));db.id='settingsDatabase';db.type='button';db.hidden=!manage;
  const updatePanel=createPlanningUpdatePanel(tr,onOffer);
  const hostPanel=createPlanningHostPanel(tr);
  dialog.append(header,themeLabel,langLabel,note,db,outcome,hostPanel.element,updatePanel.element);
  let pending=false,ready=false,savedLanguage:Language=language,savedTheme:Appearance=appearance;
  const update=()=>{theme.disabled=lang.disabled=pending||!ready;done.disabled=pending;db.disabled=pending||!manage;};
  const show=()=>{theme.value=savedTheme;lang.value=savedLanguage;};
  async function open(){
    if(dialog.open||pending)return;
    ready=false;pending=true;outcome.textContent=tr('正在读取设置…','Reading preferences…');update();dialog.showModal();
    void updatePanel.refresh();
    void hostPanel.refresh();
    try{
      savedLanguage=validLanguage(await getSetting('language'));savedTheme=validAppearance(await getSetting('theme'));
      appearance=savedTheme;apply();show();ready=true;outcome.textContent='';
    }catch{outcome.textContent=tr('无法读取设置，请重试。','Could not read preferences. Retry.');}
    finally{pending=false;update();}
  }
  async function save(key:'language'|'theme',value:string){
    if(pending||!ready){show();return;}
    pending=true;update();
    try{
      await setSetting(key,value);
      if(key==='theme'){savedTheme=validAppearance(value);appearance=savedTheme;apply();}
      else savedLanguage=validLanguage(value);
      outcome.textContent=key==='language'?tr('语言已保存，下次启动生效。','Language saved for next startup.'):tr('外观已保存。','Appearance saved.');
    }catch{outcome.textContent=tr('保存失败，保留原设置。','Save failed; previous preference retained.');}
    finally{show();pending=false;update();}
  }
  theme.addEventListener('change',()=>void save('theme',theme.value));
  lang.addEventListener('change',()=>void save('language',lang.value));
  done.addEventListener('click',()=>{if(!pending)dialog.close();});
  dialog.addEventListener('cancel',e=>{if(pending)e.preventDefault();});
  dialog.addEventListener('close',hostPanel.stopRecording);
  db.addEventListener('click',()=>{if(!pending&&manage){dialog.close();manage();}});
  update();
  return {element:dialog,open,checkSilently:updatePanel.checkSilently};
}
