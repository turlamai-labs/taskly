/* Interactive fixture only. No native data, network, sync or notifications. */
'use strict';
const $ = id => document.getElementById(id);
const key = 'taskly.planning.prototype.v1';
const day = (n=0) => { const d=new Date(); d.setDate(d.getDate()+n); return [d.getFullYear(),String(d.getMonth()+1).padStart(2,'0'),String(d.getDate()).padStart(2,'0')].join('-'); };
let today = day();
const views = [['inbox','收件箱'],['today','今天'],['upcoming','计划中'],['anytime','随时'],['someday','某天'],['logbook','已完成']];
const sample = () => ({projects:[{id:1,area:'工作',name:'产品开发'},{id:2,area:'生活',name:'日常事务'}],tasks:[
{id:1,title:'整理产品发布计划',project:1,schedule:'dated',start:today,deadline:day(5),done:false,notes:'明确三个平台的交付范围。'},
{id:2,title:'阅读技术文档',project:1,schedule:'anytime',start:'',deadline:'',done:false},
{id:3,title:'准备架构评审',project:1,schedule:'dated',start:day(2),deadline:day(7),done:false},
{id:4,title:'记录新的产品想法',project:0,schedule:'inbox',start:'',deadline:'',done:false},
{id:5,title:'整理家庭照片',project:2,schedule:'someday',start:'',deadline:'',done:false},
{id:6,title:'检查待办清单',project:2,schedule:'dated',start:day(-1),deadline:today,done:false,repeat:'weekly'},
{id:7,title:'完成上次回顾',project:1,schedule:'anytime',start:'',deadline:'',done:true,completedAt:today}
],next:8,nextProject:3});
let data=sample(); try{const saved=JSON.parse(localStorage.getItem(key));if(saved&&Array.isArray(saved.tasks)&&Array.isArray(saved.projects)&&Number.isInteger(saved.next)&&Number.isInteger(saved.nextProject))data=saved;}catch{}
let view='today', editing=null, deleted=null, search='', showDone=false, projectEditing=null;
let order='auto';
let databaseFixture='selected',databaseAction=null;
const persist=()=>{try{localStorage.setItem(key,JSON.stringify(data));return true;}catch{return false;}};
function status(message){$('status').textContent=message;}
function changed(message){const saved=persist();render();status(saved?message:message+'（仅当前页面，浏览器存储不可用）');}
const projectName=id=>data.projects.find(p=>p.id===id)?.name||'';
const belongs=(t,v)=>PlanningRules.belongs(t,v,today);
function navButton(id,name,count){const b=document.createElement('button');b.className='nav-button';b.dataset.view=id;b.setAttribute('aria-current',view===id?'page':'false');const label=document.createElement('span');label.textContent=name;b.append(label);if(count!==undefined){const c=document.createElement('span');c.className='count';c.textContent=count?String(count):'';b.append(c);}return b;}
function navContents(target,projectTarget){target.replaceChildren(...views.map(([id,name])=>navButton(id,name,data.tasks.filter(t=>belongs(t,id)&&(id==='logbook'||!t.done)).length)));projectTarget.replaceChildren();for(const area of [...new Set(data.projects.map(p=>p.area))]){const h=document.createElement('div');h.className='area-name';h.textContent=area;projectTarget.append(h);for(const p of data.projects.filter(x=>x.area===area)){const b=navButton('project:'+p.id,p.name,data.tasks.filter(t=>t.project===p.id&&!t.done).length);b.classList.add('project-link');projectTarget.append(b);}}}
function render(){if(databaseFixture!=='selected'){renderDatabaseFixture();return;}today=day();const daily=!search&&view==='today';const focus=PlanningRules.focusIds(data,today);const review=PlanningRules.review(data,today);$('daily').hidden=!daily;$('dailyDate').textContent=new Intl.DateTimeFormat('zh-CN',{month:'long',day:'numeric',weekday:'long'}).format(new Date());$('dailyProgress').textContent='今日完成 '+review.completed.length+' 项 · 待办 '+review.remaining.length+' 项';$('focusHint').textContent=focus.length?'今日重点 '+focus.length+'/3 · 点击星标调整':'从今天的任务中选出最多三项重点，不必填满。';navContents($('views'),$('projects'));navContents($('browseViews'),$('browseProjects'));document.querySelectorAll('.compact-nav [data-view]').forEach(b=>b.setAttribute('aria-current',b.dataset.view===view?'page':'false'));const name=views.find(([id])=>id===view)?.[1]||projectName(Number(view.slice(8)));$('heading').textContent=search?'搜索':name;$('editProject').hidden=!!search||!view.startsWith('project:');$('order').value=order;
 const needle=search.toLocaleLowerCase();let items=data.tasks.filter(t=>search?[t.title,t.notes||'',...(t.tags||[])].join(' ').toLocaleLowerCase().includes(needle):belongs(t,view)).filter(t=>search||view==='logbook'||showDone||!t.done);
 $('summary').textContent=items.filter(t=>!t.done).length+' 个待办任务';$('completed').checked=showDone;$('filter').hidden=view==='logbook'||!!search;
 items.sort((a,b)=>Number(a.done)-Number(b.done)||(order==='manual'?0:order==='priority'?Number(b.priority||0)-Number(a.priority||0):0)||(order==='manual'?0:view==='logbook'?(b.completedAt||'').localeCompare(a.completedAt||''):view==='upcoming'?PlanningRules.futureDate(a,today).localeCompare(PlanningRules.futureDate(b,today)):((a.deadline||a.start||'9999').localeCompare(b.deadline||b.start||'9999')))||(order==='manual'?0:b.id-a.id));
 const groups=new Map();for(const t of items){const label=t.done?'已完成':!search&&view==='today'&&t.deadline&&t.deadline<today?'已逾期':!search&&view==='today'&&focus.includes(t.id)?'今日重点':view==='upcoming'?PlanningRules.futureDate(t,today):view==='today'&&t.deadline===today?'今日截止':view==='today'?'今日安排':'任务';if(!groups.has(label))groups.set(label,[]);groups.get(label).push(t);}
 $('tasks').replaceChildren();for(const [label,rows] of (daily?[...groups].sort((a,b)=>['已逾期','今日重点','今日截止','今日安排','已完成'].indexOf(a[0])-['已逾期','今日重点','今日截止','今日安排','已完成'].indexOf(b[0])):groups)){const sec=document.createElement('section');sec.className='task-section';const h=document.createElement('h2');h.textContent=label;sec.append(h);for(const t of rows){const row=document.createElement('div');row.className='task-line'+(t.done?' done':'');const check=document.createElement('button');check.className='check-task';check.setAttribute('role','checkbox');check.setAttribute('aria-checked',String(t.done));check.setAttribute('aria-label',(t.done?'恢复任务：':'完成任务：')+t.title);check.dataset.complete=t.id;const circle=document.createElement('span');circle.textContent=t.done?'✓':'';check.append(circle);const open=document.createElement('button');open.className='task-open';open.dataset.task=t.id;const title=document.createElement('span');title.className='task-name';title.textContent=t.title;open.append(title);const meta=document.createElement('span');meta.className='meta-text';const parts=[projectName(t.project),t.start?'开始 '+t.start:'',t.deadline?'截止 '+t.deadline:'',t.repeat?'重复':'',t.done&&t.completedAt?'完成 '+t.completedAt:'',...(t.tags||[]).map(x=>'#'+x)].filter(Boolean);if(parts.length){meta.textContent=parts.join(' · ');if(!t.done&&t.deadline&&t.deadline<today)meta.classList.add('overdue');open.append(meta);}row.append(check,open);if(daily&&!t.done){const star=document.createElement('button');star.type='button';star.className='focus-toggle';star.dataset.focus=t.id;star.setAttribute('aria-pressed',String(focus.includes(t.id)));star.setAttribute('aria-label',(focus.includes(t.id)?'取消今日重点：':'设为今日重点：')+t.title);star.textContent=focus.includes(t.id)?'★':'☆';row.append(star);}if(order==='manual'&&!search&&!t.done&&view!=='logbook'){const controls=document.createElement('div');controls.className='reorder';for(const [delta,label] of [[-1,'上移'],[1,'下移']]){const b=document.createElement('button');b.type='button';b.textContent=delta<0?'↑':'↓';b.setAttribute('aria-label',label+'：'+t.title);b.dataset.move=t.id;b.dataset.delta=delta;b.dataset.group=JSON.stringify(rows.filter(x=>!x.done).map(x=>x.id));b.disabled=rows.filter(x=>!x.done).findIndex(x=>x.id===t.id)+delta<0||rows.filter(x=>!x.done).findIndex(x=>x.id===t.id)+delta>=rows.filter(x=>!x.done).length;controls.append(b);}row.append(controls);}sec.append(row);} $('tasks').append(sec);}
 $('empty').hidden=items.length>0;$('empty').textContent=search?'没有匹配任务。':view==='today'?'今天没有待办任务。可以从收件箱安排一项任务。':'这里还没有任务。';$('undo').hidden=!deleted;
}
function selectView(id){view=id;search='';$('query').value='';$('searchBox').hidden=true;$('browseDialog').close();render();}
function openTask(id){const t=data.tasks.find(x=>x.id===id);if(!t)return;editing=id;const f=$('editForm');f.elements.project.replaceChildren(new Option('无项目','0'),...data.projects.map(p=>new Option(p.area+' / '+p.name,p.id)));for(const k of ['title','notes','project','schedule','start','deadline','repeat','priority','reminder','url'])f.elements[k].value=t[k]??(k==='priority'?0:'');f.elements.tags.value=(t.tags||[]).join(', ');f.elements.subtasks.value=(t.subtasks||[]).join('\n');$('editError').hidden=true;syncSchedule();$('detail').showModal();}
function syncSchedule(){const e=$('editForm').elements;e.start.disabled=e.schedule.value!=='dated';}
function error(message){$('editError').textContent=message;$('editError').hidden=false;}
$('editForm').elements.schedule.addEventListener('change',syncSchedule);
$('editForm').addEventListener('submit',e=>{e.preventDefault();const t=data.tasks.find(x=>x.id===editing);if(!t)return;const f=e.target.elements;const title=f.title.value.trim(),schedule=f.schedule.value,start=schedule==='dated'?f.start.value:'',deadline=f.deadline.value;
 const invalid=PlanningRules.validate({title,schedule,start,deadline,repeat:f.repeat.value});if(invalid)return error(invalid);
 const repeatAnchor=t.start===start&&t.repeat===f.repeat.value?t.repeatAnchor:undefined;
 Object.assign(t,{title,notes:f.notes.value,project:Number(f.project.value),schedule,start,deadline,repeat:f.repeat.value,repeatAnchor,priority:Number(f.priority.value),tags:f.tags.value.split(',').map(x=>x.trim()).filter(Boolean),reminder:f.reminder.value,subtasks:f.subtasks.value.split('\n').filter(Boolean),url:f.url.value});$('detail').close();changed('任务已保存');});
$('quickForm').addEventListener('submit',e=>{e.preventDefault();const title=$('quick').value.trim();if(!title)return;if(title.length>1000){status('任务标题不能超过 1000 字符');return;}const project=!search&&view.startsWith('project:')?Number(view.slice(8)):0;let schedule=search?'inbox':project?'anytime':view==='today'?'dated':view==='anytime'?'anytime':view==='someday'?'someday':'inbox';data.tasks.push({id:data.next++,title,project,schedule,start:schedule==='dated'?today:'',deadline:'',done:false});$('quick').value='';changed(schedule==='inbox'?'已添加到收件箱':'任务已添加');});
function complete(id){const result=PlanningRules.complete(data,id,day());if(result==='missing')return;if(result==='locked'){status('重复任务的完成记录保留，下一次任务已独立生成。');return;}changed(result==='completed'?'任务已完成':'任务已恢复');}
document.addEventListener('click',e=>{const b=e.target.closest('button');if(!b)return;if(b.dataset.focus){const result=PlanningRules.toggleFocus(data,Number(b.dataset.focus),day());if(result==='full')status('今日重点最多三项，请先取消一项。');else if(result==='added'||result==='removed'){changed(result==='added'?'已设为今日重点':'已取消今日重点');document.querySelector('[data-focus="'+b.dataset.focus+'"]')?.focus();}}if(b.dataset.view)selectView(b.dataset.view);if(b.dataset.task)openTask(Number(b.dataset.task));if(b.dataset.complete)complete(Number(b.dataset.complete));if(b.dataset.close)$(b.dataset.close).close();if(b.dataset.move){if(PlanningRules.move(data,JSON.parse(b.dataset.group),Number(b.dataset.move),Number(b.dataset.delta))){changed('任务顺序已调整');document.querySelector('[data-move="'+b.dataset.move+'"][data-delta="'+b.dataset.delta+'"]:not(:disabled)')?.focus();}}if(b.dataset.plan){const f=$('editForm').elements;const plan=b.dataset.plan;f.schedule.value=['today','tomorrow'].includes(plan)?'dated':plan;f.start.value=plan==='today'?day():plan==='tomorrow'?day(1):'';syncSchedule();}});
$('deleteTask').addEventListener('click',()=>{const i=data.tasks.findIndex(t=>t.id===editing);if(i<0)return;deleted={task:data.tasks[i],index:i};data.tasks.splice(i,1);$('detail').close();changed('任务已删除');});
$('undo').addEventListener('click',()=>{if(!deleted)return;data.tasks.splice(deleted.index,0,deleted.task);deleted=null;changed('已撤销删除');});
$('closeEdit').addEventListener('click',()=>$('detail').close());$('completed').addEventListener('change',()=>{showDone=$('completed').checked;render();});
$('searchToggle').addEventListener('click',()=>{$('searchBox').hidden=!$('searchBox').hidden;if(!$('searchBox').hidden)$('query').focus();else{search='';$('query').value='';render();}});
$('query').addEventListener('input',()=>{search=$('query').value.trim();render();});
$('browse').addEventListener('click',()=>$('browseDialog').showModal());
function newProject(id=null){$('browseDialog').close();projectEditing=typeof id==='number'?id:null;const p=data.projects.find(p=>p.id===projectEditing);$('projectForm').reset();$('projectTitle').textContent=p?'编辑项目':'新建项目';$('projectSave').textContent=p?'保存':'创建';$('removeProject').hidden=!p;$('projectError').hidden=true;if(p){$('projectForm').elements.area.value=p.area;$('projectForm').elements.name.value=p.name;}$('projectDialog').showModal();} $('newProject').addEventListener('click',newProject);$('browseNew').addEventListener('click',newProject);
$('projectForm').addEventListener('submit',e=>{e.preventDefault();const area=e.target.elements.area.value.trim(),name=e.target.elements.name.value.trim();if(!area||!name)return;if(data.projects.some(p=>p.id!==projectEditing&&p.area===area&&p.name===name)){$('projectError').textContent='此领域中已有同名项目。';$('projectError').hidden=false;return;}const existing=data.projects.find(p=>p.id===projectEditing);const id=existing?existing.id:data.nextProject++;if(existing)Object.assign(existing,{area,name});else data.projects.push({id,area,name});$('projectDialog').close();selectView('project:'+id);changed(existing?'项目已更新':'项目已创建');});
$('editProject').addEventListener('click',()=>newProject(Number(view.slice(8))));$('removeProject').addEventListener('click',()=>{if(!confirm('删除项目？任务将保留在原安排中，并解除项目归属。'))return;if(PlanningRules.removeProject(data,projectEditing)){if(deleted?.task.project===projectEditing)deleted.task.project=0;$('projectDialog').close();selectView('anytime');changed('项目已删除，任务已保留');}});$('order').addEventListener('change',()=>{order=$('order').value;render();});
$('reviewOpen').addEventListener('click',()=>{const review=PlanningRules.review(data,day());const body=$('reviewBody');body.replaceChildren();for(const [label,items] of [['今天完成',review.completed],['尚未完成',review.remaining],['待整理收件箱',review.inbox]]){const section=document.createElement('section');const heading=document.createElement('h3');heading.textContent=label+' · '+items.length;section.append(heading);if(!items.length){const p=document.createElement('p');p.textContent='暂无任务';section.append(p);}for(const task of items){const b=document.createElement('button');b.type='button';b.className='review-task';b.textContent=task.title;b.addEventListener('click',()=>{$('reviewDialog').close();openTask(task.id);});section.append(b);}body.append(section);}$('reviewDialog').showModal();});
function settings(){$('browseDialog').close();$('settingsDatabase').disabled=databaseFixture==='invalid'||databaseFixture==='unavailable';$('settingsDialog').showModal();} $('settings').addEventListener('click',settings);$('browseSettings').addEventListener('click',settings);
function theme(mode){try{localStorage.setItem(key+'.theme',mode);}catch{}const actual=mode==='system'?(matchMedia('(prefers-color-scheme: dark)').matches?'dark':'light'):mode;document.documentElement.dataset.tasklyTheme=actual;$('appearance').value=mode;}
$('theme').addEventListener('click',()=>theme(document.documentElement.dataset.tasklyTheme==='dark'?'light':'dark'));$('appearance').addEventListener('change',()=>theme($('appearance').value));
$('planningLanguage').addEventListener('change',()=>{$('planningSettingsOutcome').textContent='语言已保存（模拟），下次启动生效。';});
$('reset').addEventListener('click',()=>{if(!confirm('重置原型演示数据？'))return;data=sample();deleted=null;view='today';search='';$('settingsDialog').close();changed('演示数据已重置');});try{theme(localStorage.getItem(key+'.theme')||'system');}catch{theme('system');}matchMedia('(prefers-color-scheme: dark)').addEventListener('change',()=>{if($('appearance').value==='system')theme('system');});document.addEventListener('visibilitychange',()=>{if(!document.hidden)render();});render();

/* Database lifecycle design fixture. No filesystem or native dialogs. */
const databaseActions={
  new:['创建新数据库','原生保存对话框 → 验证并生成空 V6 数据库。不会覆盖文件或自动切换，打开后可直接使用收件箱。'],
  select:['打开已有 V6 数据库','原生文件选择 → 验证 V6 → 记录选择并打开。失败时保留当前状态。'],
  export:['导出完整数据库备份','原生保存对话框 → 验证完整 SQLite 备份。已有文件不会被覆盖。'],
  recover:['从备份恢复为新数据库','选择独立备份 → 选择新目标 → 验证并保存。原备份与当前数据库保持不变。'],
  upgrade:['将 V5 升级为新副本','选择已关闭的 V5 数据库 → 选择新目标 → 验证升级副本。原文件保留，不自动打开新副本。']
};
const startupFixtures={
  empty:['首次使用','创建新数据库，或打开已有 V6 数据库。','创建新数据库','new'],
  legacy:['发现旧版数据库','请将已关闭的 V5 数据库升级为独立副本，原文件保留。','升级旧版数据库','upgrade'],
  'legacy-missing':['找不到旧版数据库','请找回旧文件或恢复备份。不会自动创建替代数据库。','管理数据库','select'],
  'legacy-invalid':['旧版配置异常','请检查旧版配置，或明确选择有效数据库。','管理数据库','select'],
  missing:['找不到上次的数据库','请打开有效数据库或恢复备份。不会自动创建替代数据库。','管理数据库','select'],
  invalid:['数据库选择记录异常','请在应用外修复选择记录，再重新检查。不会覆盖该记录。','重新检查','retry'],
  'restore-error':['数据库验证失败','原文件保留。请选择有效数据库或恢复备份。','管理数据库','select'],
  unavailable:['数据库管理不可用','请重新检查。不会自动创建数据库。','重新检查','retry']
};
function renderDatabaseFixture(){
  const selected=databaseFixture==='selected';
  const fixture=startupFixtures[databaseFixture]||startupFixtures.empty;
  $('databaseState').textContent=selected?'已连接 · 示例数据库':fixture[0];
  $('dbExport').disabled=!selected;
  const blocked=databaseFixture==='invalid'||databaseFixture==='unavailable';
  for(const id of ['dbSelect','dbNew','dbRecover','dbUpgrade'])$(id).disabled=blocked;
  $('databaseGate').hidden=selected;
  $('databaseGateTitle').textContent=fixture[0];
  $('databaseGateText').textContent=fixture[1];
  $('databaseGateOpen').textContent=fixture[2];
  $('databaseGateOpen').hidden=fixture[3]==='retry';
  $('databaseGateRetry').hidden=fixture[3]!=='retry';
  for(const id of ['quickForm','daily','filter','tasks','empty','searchToggle','searchBox','editProject','summary','workspaceFoot']){
    const node=$(id);
    if(!selected)node.hidden=true;
  }
  $('nav').inert=!selected;
  // The startup canvas retains its own Settings action while task
  // navigation is inert.
  document.querySelector('.compact-nav').inert=!selected;
  $('heading').textContent=selected?$('heading').textContent:'数据库';
  if(selected){for(const id of ['quickForm','filter','tasks','searchToggle','summary','workspaceFoot'])$(id).hidden=false;render();}
}
function openDatabaseFixture(){
  databaseAction=null;$('databasePreview').hidden=true;$('databaseOutcome').textContent='';
  renderDatabaseFixture();$('databaseDialog').showModal();
}
$('databaseOpen').addEventListener('click',openDatabaseFixture);
$('databaseGateOpen').addEventListener('click',()=>{
  openDatabaseFixture();
  const action=(startupFixtures[databaseFixture]||startupFixtures.empty)[3];
  $(action==='new'?'dbNew':action==='upgrade'?'dbUpgrade':'dbSelect').focus();
});
$('databaseGateRetry').addEventListener('click',()=>{renderDatabaseFixture();$('databaseGateText').textContent+='（模拟重新检查）';});
$('databaseGateSettings').addEventListener('click',settings);
$('settingsDatabase').addEventListener('click',()=>{$('settingsDialog').close();openDatabaseFixture();});
$('databaseFixture').addEventListener('change',()=>{
  databaseFixture=$('databaseFixture').value;
  editing=null;deleted=null;projectEditing=null;search='';view='today';
  $('quick').value='';$('query').value='';$('searchBox').hidden=true;
  $('detail').close();$('projectDialog').close();$('reviewDialog').close();
  $('undo').hidden=true;status('');
  renderDatabaseFixture();
});
for(const [id,kind] of [['dbSelect','select'],['dbNew','new'],['dbExport','export'],['dbRecover','recover'],['dbUpgrade','upgrade']]){
  $(id).addEventListener('click',()=>{
    databaseAction=kind;$('databaseOutcome').textContent='';
    $('databasePreviewTitle').textContent=databaseActions[kind][0];
    $('databasePreviewText').textContent=databaseActions[kind][1];
    $('databasePreview').hidden=false;$('dbCancel').focus();
  });
}
$('dbCancel').addEventListener('click',()=>{databaseAction=null;$('databasePreview').hidden=true;$('databaseOutcome').textContent='已取消（模拟），未修改任何文件。';$('dbSelect').focus();});
$('dbFailure').addEventListener('click',()=>{
  if(!databaseAction)return;
  databaseAction=null;$('databasePreview').hidden=true;
  $('databaseOutcome').textContent='操作失败（模拟）。原文件与当前选择均未改变，请重试。';
  $('dbSelect').focus();
});
$('dbComplete').addEventListener('click',()=>{
  if(!databaseAction)return;
  const action=databaseAction;databaseAction=null;$('databasePreview').hidden=true;
  if(action==='select'){
    // A newly selected fixture discards the previous task workspace state.
    databaseFixture='selected';$('databaseFixture').value='selected';
    editing=null;deleted=null;projectEditing=null;search='';view='today';
    $('quick').value='';$('query').value='';$('searchBox').hidden=true;
    $('detail').close();$('projectDialog').close();$('reviewDialog').close();
    status('');renderDatabaseFixture();
  }
  $('databaseOutcome').textContent=action==='select'?'数据库已打开（模拟）。':action==='export'?'备份已导出（模拟）。':action==='new'?'新数据库已创建（模拟）。请选择打开数据库，才会切换。':'新副本已准备（模拟）。请选择打开数据库，才会切换。';
  $('dbSelect').focus();
});

 // About/update prototype: demonstration only, no network or browser handoff.
 $('planningAutoUpdate').addEventListener('change',()=>{
   $('planningUpdateStatus').textContent='自动检查设置已保存（模拟）。';
 });
 $('planningCheckUpdate').addEventListener('click',()=>{
   $('planningUpdateStatus').textContent='发现新版本（模拟）。请前往下载页。';
   $('planningDownloadUpdate').hidden=false;
 });
 $('planningDownloadUpdate').addEventListener('click',()=>{
   $('planningUpdateStatus').textContent='打开下载页（模拟，不访问网络）。';
 });

 // Desktop preferences prototype only: never touches OS registration.
 for(const id of ['planningCloseTray','planningAutostart']){
   $(id).addEventListener('change',()=>{$('planningHostStatus').textContent='设置已保存（模拟）。';});
 }
 let shortcutRecording=false,shortcutFocusFrame;
 function stopShortcutRecording(){
   if(!shortcutRecording)return;
   shortcutRecording=false;
   if(shortcutFocusFrame!==undefined){cancelAnimationFrame(shortcutFocusFrame);shortcutFocusFrame=undefined;}
   $('planningShortcutRecord').textContent='录制快捷键';
   $('planningHostStatus').textContent='已取消（模拟）。';
 }
 function checkShortcutFocus(){
   shortcutFocusFrame=undefined;
   if(!shortcutRecording)return;
   if(document.activeElement!==$('planningShortcutRecord')){stopShortcutRecording();return;}
   shortcutFocusFrame=requestAnimationFrame(checkShortcutFocus);
 }
 $('planningShortcutRecord').addEventListener('click',()=>{
   if(shortcutRecording){stopShortcutRecording();return;}
   $('planningShortcutRecord').focus();
   if(document.activeElement!==$('planningShortcutRecord'))return;
   shortcutRecording=true;
   shortcutFocusFrame=requestAnimationFrame(checkShortcutFocus);
   $('planningShortcutRecord').textContent='请按组合键，Esc 取消';
   $('planningHostStatus').textContent='请按组合键（模拟）。';
 });
 $('planningShortcutRecord').addEventListener('blur',stopShortcutRecording);
 $('settingsDialog').addEventListener('close',stopShortcutRecording);
 $('planningShortcutRecord').addEventListener('keydown',e=>{
   if(!shortcutRecording)return;
   if(document.activeElement!==$('planningShortcutRecord')){stopShortcutRecording();return;}
   if(e.key==='Tab'){stopShortcutRecording();return;}
   if(e.key==='Escape'){e.preventDefault();e.stopPropagation();stopShortcutRecording();return;}
   if(e.isComposing||e.repeat)return;
   if((e.ctrlKey||e.altKey||e.metaKey)&&e.key.length===1){
     e.preventDefault();e.stopPropagation();
     shortcutRecording=false;
     if(shortcutFocusFrame!==undefined){cancelAnimationFrame(shortcutFocusFrame);shortcutFocusFrame=undefined;}
     $('planningShortcutRecord').textContent='录制快捷键';
     $('planningShortcutValue').textContent='已保存的全局快捷键：'+[e.ctrlKey?'Ctrl':'',e.altKey?'Alt':'',e.shiftKey?'Shift':'',e.metaKey?'Cmd':'',e.key.toUpperCase()].filter(Boolean).join('+')+'（模拟）';
     $('planningHostStatus').textContent='设置已保存（模拟）。';
   }
 });
 $('planningShortcutReset').addEventListener('click',()=>{$('planningShortcutValue').textContent='已保存的全局快捷键：Ctrl+Alt+Space（模拟）';});
 $('planningShortcutClear').addEventListener('click',()=>{$('planningShortcutValue').textContent='已保存的全局快捷键：已禁用（模拟）';});
