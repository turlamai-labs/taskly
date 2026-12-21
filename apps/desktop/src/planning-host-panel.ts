// Thin settings presentation; native capabilities stay in the host.
import { getSetting, setSetting, apiPost } from '@taskly/core';
type Translate=(zh:string,en:string)=>string;
const defaultShortcut='Ctrl+Alt+Space';
const el=<K extends keyof HTMLElementTagNameMap>(tag:K,text?:string):HTMLElementTagNameMap[K]=>{
  const node=document.createElement(tag);if(text!==undefined)node.textContent=text;return node;
};
const keyNames:Record<string,string>={' ':'Space',Spacebar:'Space',ArrowUp:'Up',ArrowDown:'Down',ArrowLeft:'Left',ArrowRight:'Right'};
type Autostart={enabled:boolean|string;installed:boolean};
type ShortcutResult={ok:boolean;accelerator:string};
const applyShortcut=(accelerator:string)=>apiPost<ShortcutResult>('api/host/shortcut',{accelerator});
export function createPlanningHostPanel(tr:Translate){
  const section=el('section');section.setAttribute('aria-labelledby','planningHostTitle');
  const title=el('h3',tr('桌面行为','Desktop behavior'));title.id='planningHostTitle';
  function select(id:string,caption:string,choices:readonly (readonly [string,string])[]){
    const control=el('select');control.id=id;
    for(const [value,label] of choices){const option=el('option',label);option.value=value;control.append(option);}
    const label=el('label',caption);label.append(control);return {control,label};
  }
  const tray=select('planningCloseTray',tr('关闭窗口','Close window'),[['1',tr('驻留托盘（可用时）','Keep in tray (when available)')],['0',tr('退出应用','Quit application')]]);
  const auto=select('planningAutostart',tr('登录时启动','Launch at login'),[['0',tr('关闭','Off')],['1',tr('开启','On')]]);
  const value=el('p');value.id='planningShortcutValue';value.className='meta-text';
  function button(id:string,label:string){const b=el('button',label);b.id=id;b.type='button';return b;}
  const record=button('planningShortcutRecord',tr('录制快捷键','Record shortcut'));
  const reset=button('planningShortcutReset',tr('恢复默认','Restore default'));
  const clear=button('planningShortcutClear',tr('禁用','Disable'));
  const status=el('p');status.id='planningHostStatus';status.className='meta-text';status.setAttribute('role','status');
  section.append(title,tray.label,auto.label,value,record,reset,clear,status);
  let busy=false,recording=false,ready=false,installed=false,autoValue='0',trayValue='1',saved='';
  let focusFrame:number|undefined;
  function render(){
    if(!recording&&focusFrame!==undefined){cancelAnimationFrame(focusFrame);focusFrame=undefined;}
    tray.control.value=trayValue;auto.control.value=autoValue;
    tray.control.disabled=busy||!ready;auto.control.disabled=busy||!installed;
    record.disabled=reset.disabled=clear.disabled=busy||!ready;
    record.textContent=recording?tr('请按组合键，Esc 取消','Press shortcut, Esc to cancel'):tr('录制快捷键','Record shortcut');
    value.textContent=tr('已保存的全局快捷键：','Saved global shortcut: ')+(saved&&saved!=='disabled'?saved:tr('未启用','Not enabled'));
  }
  function stopRecording(){if(recording){recording=false;render();}}
  // Embedded WebViews may update activeElement without a synchronous blur.
  // Monitor only during an active recording; normal rendering cancels it.
  function checkRecordingFocus(){
    focusFrame=undefined;
    if(!recording)return;
    if(!record.isConnected||document.activeElement!==record){stopRecording();return;}
    focusFrame=requestAnimationFrame(checkRecordingFocus);
  }
  async function refresh(){
    if(busy)return;
    recording=false;busy=true;ready=false;installed=false;status.textContent='';render();
    try{
      const [trayPref,shortcut]=await Promise.all([getSetting('close-to-tray'),getSetting('global-quick-add')]);
      trayValue=trayPref==='0'?'0':'1';saved=shortcut;ready=true;
    }catch{status.textContent=tr('无法读取桌面设置。','Could not read desktop preferences.');}
    try{
      const state=await apiPost<Autostart>('api/host/autostart',{});
      installed=state.installed===true&&typeof state.enabled==='boolean';
      autoValue=state.enabled===true?'1':'0';
      if(!installed&&!status.textContent)status.textContent=tr('自启动仅在支持的安装版中可用。','Launch at login is available only in supported installed builds.');
    }catch{if(!status.textContent)status.textContent=tr('自启动状态不可用。','Login launch status unavailable.');}
    finally{busy=false;render();}
  }
  async function saveTray(){
    if(busy||!ready){render();return;}
    const desired=tray.control.value==='0'?'0':'1';
    busy=true;recording=false;render();
    try{await setSetting('close-to-tray',desired);trayValue=desired;status.textContent=tr('设置已保存。','Preference saved.');}
    catch{status.textContent=tr('保存失败，请重试。','Save failed. Retry.');}
    finally{busy=false;render();}
  }
  async function saveAuto(){
    if(busy||!installed){render();return;}
    const desired=auto.control.value==='1';
    busy=true;recording=false;render();
    try{
      const state=await apiPost<Autostart>('api/host/autostart_set',{enabled:desired});
      if(state.installed!==true||typeof state.enabled!=='boolean')throw Error('Autostart unavailable');
      autoValue=state.enabled?'1':'0';
      status.textContent=state.enabled===desired?tr('设置已保存。','Preference saved.'):tr('系统未应用该设置。','The system did not apply the preference.');
    }catch{
      status.textContent=tr('自启动设置失败，请重新打开设置确认状态。','Login launch failed. Reopen settings to confirm its state.');
      installed=false;
    }finally{busy=false;render();}
  }
  async function saveShortcut(desired:string){
    if(busy||!ready){stopRecording();return;}
    busy=true;recording=false;render();
    const previous=saved;
    let applied=false;
    try{
      const result=await applyShortcut(desired);
      if(result.ok!==true||typeof result.accelerator!=='string'||(desired!==''&&!result.accelerator))throw Error('Shortcut unavailable');
      applied=true;
      await setSetting('global-quick-add',result.accelerator||'disabled');
      saved=result.accelerator||'disabled';
      status.textContent=tr('快捷键已保存。','Shortcut saved.');
    }catch{
      let restored=!applied;
      if(applied){
        try{restored=(await applyShortcut(previous==='disabled'?'':previous)).ok===true;}catch{restored=false;}
      }
      status.textContent=restored?tr('快捷键未保存，保留原设置。','Shortcut not saved; previous preference retained.'):tr('快捷键状态未确认，请重新启动后检查。','Shortcut state uncertain. Restart and check.');
      if(!restored)ready=false;
    }finally{busy=false;render();}
  }
  tray.control.addEventListener('change',()=>void saveTray());
  auto.control.addEventListener('change',()=>void saveAuto());
  record.addEventListener('click',()=>{
    if(busy||!ready)return;
    if(recording){stopRecording();return;}
    record.focus();
    if(document.activeElement!==record)return;
    recording=true;render();
    focusFrame=requestAnimationFrame(checkRecordingFocus);
  });
  record.addEventListener('blur',stopRecording);
  record.addEventListener('keydown',e=>{
    if(!recording)return;
    if(document.activeElement!==record){stopRecording();return;}
    // Tab and Shift+Tab must remain normal keyboard navigation.
    if(e.key==='Tab'){stopRecording();return;}
    e.preventDefault();e.stopPropagation();
    if(e.key==='Escape'){stopRecording();return;}
    if(e.isComposing||e.repeat||['Control','Alt','Shift','Meta','CapsLock','Process'].includes(e.key))return;
    if(!e.ctrlKey&&!e.altKey&&!e.metaKey){status.textContent=tr('请至少使用 Ctrl、Alt 或 Cmd。','Use Ctrl, Alt or Cmd.');return;}
    const key=keyNames[e.key]??(e.key.length===1?e.key.toUpperCase():e.key);
    void saveShortcut([e.ctrlKey?'Ctrl':'',e.altKey?'Alt':'',e.shiftKey?'Shift':'',e.metaKey?'Cmd':'',key].filter(Boolean).join('+'));
  });
  reset.addEventListener('click',()=>void saveShortcut(defaultShortcut));
  clear.addEventListener('click',()=>void saveShortcut(''));
  render();
  return {element:section,refresh,stopRecording};
}
