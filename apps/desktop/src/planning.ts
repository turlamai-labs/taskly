// Candidate-only workspace. Real Racket state, no local demo fallback.
// Markup and interaction follow design/prototype/planning.html; the shared
// stylesheet only lays out what the prototype already defines.
import { createPlanningCandidate, planningSelection, planningStartup, onEngineChanged, type PlanningCandidateClient, type Plan, type PlanningView, type PlanningSnapshot, type PlanningRow, type PlanningDetail, type PlanningCounts, type DetailDraft } from '@taskly/core';
// Design tokens (colors, dark theme, focus rings) come from the shared
// prototype stylesheet; planning.css only layers layout on top of them.
import '../../../design/prototype/shared.css';
import '../../../design/prototype/planning.css';
import { createRefreshQueue } from './planning-refresh';
import { createDatabaseDialog } from './planning-database';
import { loadPlanningPreferences, createPlanningSettings, planningTr as tr, planningIsZh } from './planning-preferences';
import { recoveryPresentation, type RecoveryMode } from './planning-recovery';

const labels = {
  inbox:['收件箱','Inbox'], today:['今天','Today'], upcoming:['计划中','Upcoming'],
  anytime:['随时','Anytime'], someday:['某天','Someday'], logbook:['已完成','Logbook'],
  all:['全部','All'], project:['项目','Project'],
} as const;
const label = (v:PlanningView) => labels[v][planningIsZh()?0:1];
const el = <K extends keyof HTMLElementTagNameMap>(tag:K, text?:string, cls?:string):HTMLElementTagNameMap[K] => {
  const x=document.createElement(tag); if(text!==undefined)x.textContent=text; if(cls)x.className=cls; return x;
};
const day = () => {const d=new Date();return [d.getFullYear(),String(d.getMonth()+1).padStart(2,'0'),String(d.getDate()).padStart(2,'0')].join('-');};
// Where quick add puts a new task: the view the user is looking at.
const planFor=(view:PlanningView):Plan=>({schedule:view==='today'?'dated':view==='project'||view==='anytime'?'anytime':view==='someday'?'someday':'inbox',start:view==='today'?day():null,deadline:null,recurrence:'none',anchor:null});
const button=(text:string, action:()=>void, cls?:string)=>{const b=el('button',text,cls);b.type='button';b.addEventListener('click',action);return b;};
const input=(type:string,value:string)=>{const x=el('input');x.type=type;x.value=value;return x;};
const field=(name:string,x:HTMLElement)=>{const l=el('label',name);l.append(x);return l;};
const smartViews:PlanningView[]=['inbox','today','upcoming','anytime','someday','logbook'];
const hide=(node:HTMLElement,hidden:boolean)=>{node.hidden=hidden;};

export async function bootPlanning():Promise<void>{
  document.body.className='planning';
  document.body.replaceChildren();
  await loadPlanningPreferences();
  // Shell shared by the recovery gate and the bound workspace (prototype:
  // sidebar skeleton, workspace canvas, compact navigation, dialogs).
  const shell=el('main',undefined,'planning-shell'),nav=el('aside'),workspace=el('section',undefined,'workspace'),compact=el('nav',undefined,'compact-nav');
  nav.id='nav';nav.setAttribute('aria-label',tr('任务导航','Task navigation'));
  compact.setAttribute('aria-label',tr('底部导航','Bottom navigation'));
  workspace.setAttribute('aria-labelledby','heading');
  const navHeading=el('header',undefined,'nav-heading');navHeading.append(el('strong','Taskly'));
  const views=el('div');views.id='views';
  const projects=el('div');projects.id='projects';
  const navFoot=el('div',undefined,'nav-foot');
  let newProject=()=>{};let openSettings=()=>{if(!busy&&!database.element.open)void settings.open();};
  const newProjectButton=button(tr('＋ 新建项目','＋ New project'),()=>newProject(),'nav-button');newProjectButton.id='newProject';
  const navSettings=button(tr('设置','Settings'),()=>openSettings(),'nav-button');navSettings.id='settings';
  nav.append(navHeading,views,el('div',tr('领域与项目','Areas & projects'),'section-heading'),projects,newProjectButton,navFoot);
  navFoot.append(navSettings);
  const heading=el('h1');heading.id='heading';
  const summary=el('p');summary.id='summary';
  const header=el('header',undefined,'workspace-head'),headerText=el('div'),headerActions=el('div',undefined,'header-actions');
  headerText.append(heading,summary);header.append(headerText,headerActions);
  const editProject=button(tr('编辑项目','Edit project'),()=>{const p=state?.projects.find(x=>x.id===project);if(p&&!busy&&!database.element.open)showProject(p);});editProject.id='editProject';editProject.hidden=true;
  // Search is a toggle in the header; the box appears only while searching.
  const searchBox=el('div');searchBox.id='searchBox';searchBox.hidden=true;
  const search=input('search','');search.id='planningSearch';search.maxLength=200;search.placeholder=tr('标题、备注或标签','Title, notes or tags');
  searchBox.append(field(tr('搜索任务','Search tasks'),search));
  const searchToggle=button(tr('搜索','Search'),()=>{
    searchBox.hidden=!searchBox.hidden;
    if(!searchBox.hidden)search.focus();
    else{search.value='';if(query)void run(async()=>{query='';await refresh();});}
  });searchToggle.id='searchToggle';searchToggle.setAttribute('aria-label',tr('搜索任务','Search tasks'));
  let openDatabase=()=>{};
  const databaseOpen=button(tr('数据库','Database'),()=>openDatabase());databaseOpen.id='databaseOpen';
  headerActions.append(editProject,searchToggle,databaseOpen);
  // Startup gate lives inside the canvas, where tasks will appear later.
  const gate=el('section');gate.id='databaseGate';gate.hidden=true;gate.setAttribute('aria-labelledby','databaseGateTitle');
  const gateTitle=el('h2');gateTitle.id='databaseGateTitle';
  const gateText=el('p');gateText.id='databaseGateText';gateText.setAttribute('role','status');
  const gateActions=el('div',undefined,'header-actions');
  gate.append(gateTitle,gateText,gateActions);
  const quick=el('form',undefined,'quick-form'),capture=input('text','');
  quick.id='quickForm';capture.id='planningCapture';capture.placeholder=tr('＋ 添加任务…','＋ Add task…');capture.required=true;capture.maxLength=1000;capture.setAttribute('aria-label',tr('快速添加任务','Quick add'));
  const add=el('button',tr('添加','Add'));add.id='planningAdd';add.type='submit';quick.append(capture,add);
  const daily=el('section');daily.id='daily';daily.setAttribute('aria-label',tr('每日规划','Daily planning'));
  const dailyHead=el('div',undefined,'daily-head'),dailyText=el('div');
  const dailyDate=el('strong');dailyDate.id='dailyDate';
  const dailyProgress=el('p');dailyProgress.id='dailyProgress';
  const reviewOpen=button(tr('回顾今天','Review today'),()=>void run(openReview));reviewOpen.id='reviewOpen';
  const focusHint=el('p');focusHint.id='focusHint';
  dailyText.append(dailyDate,dailyProgress);dailyHead.append(dailyText,reviewOpen);daily.append(dailyHead,focusHint);
  const filters=el('div');filters.id='filter';
  const sorting=el('select');sorting.id='planningSort';
  for(const [v,name] of [['default',tr('默认','Default')],['manual',tr('手动','Manual')],['priority',tr('优先级','Priority')]] as const){const o=el('option',name);o.value=v;sorting.append(o);}
  const showCompleted=input('checkbox','');showCompleted.id='completed';
  const completedLabel=el('label');completedLabel.append(showCompleted,document.createTextNode(tr(' 显示已完成',' Show completed')));
  filters.append(field(tr('排序 ','Sort '),sorting),completedLabel);
  const tasks=el('div');tasks.id='tasks';
  const empty=el('p');empty.id='empty';empty.hidden=true;
  const error=el('p');error.setAttribute('role','alert');error.hidden=true;
  const status=el('p');status.id='status';status.setAttribute('role','status');status.setAttribute('aria-live','polite');
  let undoToken:number|null=null;
  const undo=button(tr('撤销删除','Undo deletion'),()=>void run(async()=>{if(undoToken===null)return;const result=await api.undoDelete(undoToken);undoToken=null;undo.hidden=true;status.textContent=result.status==='restored'?tr('任务已恢复','Task restored'):tr('撤销已失效','Undo expired');await refresh();}));undo.hidden=true;undo.id='planningUndo';
  const foot=el('footer',undefined,'workspace-foot');foot.id='workspaceFoot';foot.append(status,undo);
  workspace.append(header,gate,searchBox,quick,daily,filters,tasks,empty,error,foot);
  const detail=el('dialog');detail.id='detail';detail.setAttribute('aria-label',tr('任务详情','Task details'));
  const review=el('dialog');review.id='reviewDialog';review.setAttribute('aria-label',tr('回顾今天','Review today'));
  const projectDialog=el('dialog');projectDialog.setAttribute('aria-label',tr('项目管理','Manage project'));
  // Compact-width Browse sheet (spec §13): projects, the remaining smart
  // views and settings stay reachable when the sidebar is hidden.
  const browse=el('dialog');browse.id='browseDialog';browse.setAttribute('aria-labelledby','browseTitle');
  const browseTitle=el('h2',tr('浏览','Browse'));browseTitle.id='browseTitle';
  const browseHead=el('header');browseHead.append(browseTitle,button(tr('关闭','Close'),()=>browse.close()));
  const browseViews=el('div');browseViews.id='browseViews';
  const browseProjects=el('div');browseProjects.id='browseProjects';
  const browseNew=button(tr('＋ 新建项目','＋ New project'),()=>{browse.close();newProject();});browseNew.id='browseNew';
  const browseSettings=button(tr('设置','Settings'),()=>{browse.close();openSettings();});browseSettings.id='browseSettings';
  browse.append(browseHead,browseViews,browseProjects,browseNew,browseSettings);
  const browseOpen=button(tr('浏览','Browse'),()=>browse.showModal());browseOpen.id='browse';
  shell.append(nav,workspace,compact);
  // The gate needs the dialogs before any database exists; the bound
  // workspace rebinds them to the live generation below.
  let database:ReturnType<typeof createDatabaseDialog>=createDatabaseDialog();
  let settings:ReturnType<typeof createPlanningSettings>=createPlanningSettings(undefined,()=>{});
  let api:PlanningCandidateClient;
  let boundGeneration:number;
  let busy=false;
  let view:PlanningView='today',project:number|null=null,state:PlanningSnapshot|null=null,counts:PlanningCounts|null=null,query='',showDone=false;
  function message(e:unknown){error.textContent=e instanceof Error?e.message:String(e);error.hidden=false;}
  async function run(action:()=>Promise<void>){
    if(busy)return;busy=true;error.hidden=true;shell.setAttribute('aria-busy','true');
    try{await action();}catch(e){message(e);}
    finally{busy=false;shell.removeAttribute('aria-busy');updates.resume();}
  }
  async function refresh(){
    // Badges are read with the list so navigation never lags behind it.
    const [snap,badges]=query
      ?await Promise.all([api.search(day(),query),api.counts(day())])
      :await Promise.all([api.snapshot(day(),view,project,showDone),api.counts(day())]);
    state=snap;counts=badges;render();
  }
  function unavailable(mode:RecoveryMode){
    const info=recoveryPresentation(mode);
    gate.dataset.mode=mode;gate.hidden=false;
    gateTitle.textContent=tr(...info.title);
    gateText.textContent=tr(...info.message);
    heading.textContent=tr('数据库','Database');summary.textContent='';
    for(const node of [editProject,searchToggle,searchBox,quick,daily,filters,tasks,empty,foot] as HTMLElement[])hide(node,true);
    // The sidebar stays as an inert skeleton (view names, no counts: nothing
    // is open yet); the gate offers its own actions.
    views.replaceChildren(...smartViews.map(v=>{const b=el('button',label(v),'nav-button');b.type='button';return b;}));
    nav.inert=true;compact.inert=true;
    let manage:(()=>void)|undefined;
    if(info.action!=='retry'){
      const preferred=info.action;
      const dialog=createDatabaseDialog();
      const open=button(preferred==='new'?tr('创建新数据库','Create new database'):preferred==='upgrade'?tr('升级旧版数据库','Upgrade previous database'):tr('管理数据库','Manage database'),()=>void dialog.open(preferred),'primary-action');
      open.id='databaseGateOpen';gateActions.append(open);
      document.body.append(dialog.element);
      openDatabase=()=>void dialog.open();
      manage=()=>void dialog.open();
    }else hide(databaseOpen,true);
    const retry=button(tr('重新检查','Retry'),()=>location.reload());
    retry.id='databaseGateRetry';retry.hidden=info.action!=='retry';
    if(retry.hidden)retry.remove();else gateActions.append(retry);
    const settingsOpen=button(tr('设置','Settings'),()=>void settings.open());
    settingsOpen.id='planningSettingsOpen';
    const settings=createPlanningSettings(manage,available=>{settingsOpen.textContent=available?tr('设置 · 有更新','Settings · Update'):tr('设置','Settings');});
    gateActions.append(settingsOpen);
    document.body.append(shell,settings.element);
    if(new URLSearchParams(location.search).get('recovery-e2e')==='1'){
      void import('./planning-recovery-e2e').then(({runRecoveryE2E})=>runRecoveryE2E(day()));
    }
  }
  const updates=createRefreshQueue({
    blocked:()=>busy||document.hidden||detail.open||review.open||projectDialog.open||browse.open||database.element.open||settings.element.open,
    refresh:()=>run(refresh),
    onError:message,
  });
  try {
    // The host owns startup negotiation: activate the persisted selection
    // or report a recovery outcome. No page-side fallback.
    const activation=await planningStartup.activate();
    if(activation.mode!=='active'){unavailable(activation.mode);return;}
    boundGeneration=activation.generation;
    api=createPlanningCandidate(boundGeneration);
  }catch{unavailable('unavailable');return;}
  // Bound workspace: the same dialogs now carry the live session.
  database=createDatabaseDialog({api,generation:boundGeneration});
  openDatabase=()=>{if(!busy)void database.open();};
  settings=createPlanningSettings(()=>{if(!busy)void database.open();},available=>{navSettings.textContent=available?tr('设置 · 有更新','Settings · Update'):tr('设置','Settings');});
  document.body.append(shell,detail,review,projectDialog,browse,database.element,settings.element);
  const selectView=(next:PlanningView,id:number|null=null)=>void run(async()=>{
    const previous=view,old=project,oldQuery=query;view=next;project=id;query='';search.value='';searchBox.hidden=true;browse.close();
    try{await refresh();}catch(e){view=previous;project=old;query=oldQuery;throw e;}
  });
  function navButton(v:PlanningView,id:number|null=null,name:string=label(v),count?:number){
    const b=button(name,()=>selectView(v,id),'nav-button');b.dataset.view=v;if(id!==null)b.dataset.projectId=String(id);
    if(!query&&view===v&&project===id)b.setAttribute('aria-current','page');
    // Label and badge are separate spans so the count can right-align.
    b.replaceChildren(el('span',name));if(count!==undefined&&count>0)b.append(el('span',String(count),'count'));
    return b;
  }
  function renderNav(){
    const byProject=new Map((counts?.projects??[]).map(p=>[p.id,p.count]));
    for(const target of [views,browseViews])target.replaceChildren(...smartViews.map(v=>navButton(v,null,label(v),counts?.views[v])));
    for(const target of [projects,browseProjects]){
      target.replaceChildren();
      const areas=new Map<string,PlanningSnapshot['projects']>();
      for(const p of state?.projects??[]){const a=p.area??tr('未分组','Ungrouped');areas.set(a,[...(areas.get(a)??[]),p]);}
      for(const [a,ps] of areas){target.append(el('div',a,'area-name'));for(const p of ps){const b=navButton('project',p.id,p.name,byProject.get(p.id));b.classList.add('project-link');target.append(b);}}
    }
    compact.replaceChildren(...(['inbox','today','upcoming'] as PlanningView[]).map(v=>navButton(v)),browseOpen);
  }
  function render(){
    if(!state)return;
    const snap=state;
    renderNav();
    heading.textContent=query?tr('搜索','Search'):view==='project'?snap.projects.find(p=>p.id===project)?.name??label(view):label(view);
    editProject.hidden=!(view==='project'&&!query&&snap.projects.some(p=>p.id===project));
    filters.hidden=view==='logbook'||!!query;
    showCompleted.checked=showDone;
    // Today keeps its daily header: date, progress, review entry and focus hint.
    const dailyShown=!query&&view==='today';
    daily.hidden=!dailyShown;
    if(dailyShown){
      dailyDate.textContent=new Intl.DateTimeFormat(planningIsZh()?'zh-CN':'en-US',{month:'long',day:'numeric',weekday:'long'}).format(new Date());
      dailyProgress.textContent=tr('今日完成 ','Completed today: ')+snap.review.completed.length+tr(' 项 · 待办 ',' · Remaining: ')+snap.review.remaining.length+tr(' 项','');
      focusHint.textContent=snap.focus.length?tr('今日重点 ','Focus ')+snap.focus.length+'/3'+tr(' · 点击星标调整',' · tap a star to adjust'):tr('从今天的任务中选出最多三项重点，不必填满。','Pick up to three focus tasks for today; you don\'t have to.');
    }
    tasks.replaceChildren();
    // Completed rows stay hidden unless asked for (prototype show-completed).
    const items=snap.tasks.filter(t=>query||view==='logbook'||showDone||!t.completed);
    const future=(t:PlanningRow)=>[t.plan.start,t.plan.deadline].filter((x):x is string=>!!x&&x>snap.day).sort()[0]??'';
    const dateKey=(t:PlanningRow)=>t.plan.deadline??t.plan.start??'9999-12-31';
    const manual=sorting.value==='manual'&&!query&&view!=='logbook';
    items.sort((a,b)=>{
      if(manual)return (a.rank??Number.MAX_SAFE_INTEGER)-(b.rank??Number.MAX_SAFE_INTEGER)||a.id-b.id;
      return Number(a.completed)-Number(b.completed)
        ||(sorting.value==='priority'?b.priority-a.priority:0)
        ||(view==='logbook'?(b.completedOn??'').localeCompare(a.completedOn??''):view==='upcoming'?future(a).localeCompare(future(b)):dateKey(a).localeCompare(dateKey(b)))
        ||b.id-a.id;
    });
    const todayOrder=[tr('已逾期','Overdue'),tr('今日重点','Focus'),tr('今日截止','Due today'),tr('今日安排','Scheduled'),tr('已完成','Completed')];
    const groups=new Map<string,PlanningRow[]>();
    for(const t of items){
      const name=t.completed?tr('已完成','Completed')
        :dailyShown&&t.plan.deadline&&t.plan.deadline<snap.day?tr('已逾期','Overdue')
        :dailyShown&&snap.focus.includes(t.id)?tr('今日重点','Focus')
        :view==='upcoming'&&!query?future(t)
        :dailyShown&&t.plan.deadline===snap.day?tr('今日截止','Due today')
        :dailyShown?tr('今日安排','Scheduled')
        :tr('任务','Tasks');
      groups.set(name,[...(groups.get(name)??[]),t]);
    }
    const ordered=dailyShown?[...groups].sort((a,b)=>todayOrder.indexOf(a[0])-todayOrder.indexOf(b[0])):[...groups];
    for(const [name,rows] of ordered){
      const section=el('section',undefined,'task-section');section.append(el('h2',name));
      for(const [i,t] of rows.entries()){
        const row=el('div',undefined,'task-line'+(t.completed?' done':''));row.dataset.taskId=String(t.id);
        const check=button('',()=>void run(async()=>{
          if(t.completed){const result=await api.reopen(t.id);if(result.status==='locked')throw new Error(tr('重复记录不可恢复。','Recurring history cannot be reopened.'));}
          else await api.complete(t.id,day());
          await refresh();
        }),'check-task');
        check.setAttribute('role','checkbox');check.setAttribute('aria-checked',String(t.completed));
        check.setAttribute('aria-label',tr(t.completed?'恢复任务：':'完成任务：',t.completed?'Reopen task: ':'Complete task: ')+t.title);
        check.append(el('span',t.completed?'✓':''));
        const open=button('',()=>void run(async()=>showDetail(await api.detail(t.id))),'task-open');
        const projectName=snap.projects.find(p=>p.id===t.project)?.name;
        const meta=[projectName,t.plan.start?tr('开始 ','Start ')+t.plan.start:'',t.plan.deadline?tr('截止 ','Deadline ')+t.plan.deadline:'',t.plan.recurrence!=='none'?tr('重复','Repeats'):'',t.completed&&t.completedOn?tr('完成 ','Completed ')+t.completedOn:''].filter(Boolean).join(' · ');
        open.append(el('span',t.title,'task-name'));
        if(meta){const m=el('span',meta,'meta-text');if(!t.completed&&t.plan.deadline&&t.plan.deadline<snap.day)m.classList.add('overdue');open.append(m);}
        row.append(check,open);
        if((dailyShown&&!t.completed)||snap.focus.includes(t.id)){
          const focused=snap.focus.includes(t.id);
          const star=button(focused?'★':'☆',()=>void run(async()=>{
            const result=await api.focus(t.id,day());await refresh();
            if(result.status==='full')throw new Error(tr('今日重点最多三项，请先取消一项。','Up to three focus tasks; unstar one first.'));
            if(result.status==='ineligible')throw new Error(tr('任务不属于今天。','Task is not in Today.'));
          }),'focus-toggle');
          star.setAttribute('aria-pressed',String(focused));star.setAttribute('aria-label',tr(focused?'取消今日重点：':'设为今日重点：',focused?'Unfocus: ':'Focus: ')+t.title);
          row.append(star);
        }
        if(manual&&!t.completed){
          const reorder=el('div',undefined,'reorder');
          for(const [offset,glyph,name] of [[-1,'↑',tr('上移','Move up')],[1,'↓',tr('下移','Move down')]] as const){
            const other=rows[i+offset];const b=button(glyph,()=>void run(async()=>{if(other){await api.reorder(t.id,other.id);await refresh();}}));b.dataset.move=offset===-1?'up':'down';b.disabled=!other;b.setAttribute('aria-label',name+': '+t.title);reorder.append(b);
          }row.append(reorder);
        }
        section.append(row);
      }
      tasks.append(section);
    }
    const openCount=items.filter(t=>!t.completed).length;
    summary.textContent=openCount+(openCount===1?tr(' 个待办任务',' open task'):tr(' 个待办任务',' open tasks'));
    empty.hidden=items.length>0;
    empty.textContent=query?tr('没有匹配任务。','No matching tasks.'):dailyShown?tr('今天没有待办任务。可以从收件箱安排一项任务。','Nothing due today. Schedule a task from Inbox.'):tr('这里还没有任务。','No tasks here.');
    undo.hidden=undoToken===null;
  }
  let searchTimer=0;
  // Live search mirrors the prototype: each keystroke refilters through the host.
  search.addEventListener('input',()=>{clearTimeout(searchTimer);searchTimer=window.setTimeout(()=>void run(async()=>{
    const old=query;query=search.value.trim();
    try{await refresh();}catch(e){query=old;throw e;}
  }),250);});
  sorting.addEventListener('change',render);
  showCompleted.addEventListener('change',()=>{showDone=showCompleted.checked;void run(refresh);});
  // A trailing date command ("@9am", "+1d", "@5pm fri") goes through the
  // core's quick-capture parser into the Inbox with a deadline; plain text
  // captures into the current view. The hint mirrors the core's extractor.
  const dateCommand=/(?:^|\s)\+\d+[mhdwM](?:\s|$)|@(?:now|\d{1,2}(?::\d{2})?(?:am|pm)?)(?:\s+(?:tomorrow|tmw|mon|tue|wed|thu|fri|sat|sun))?$/i;
  quick.addEventListener('submit',e=>{e.preventDefault();const title=capture.value.trim();if(!title)return;void run(async()=>{
    if(dateCommand.test(title)){await api.quickCapture(title);view='upcoming';project=null;query='';search.value='';searchBox.hidden=true;}
    else await api.create(title,planFor(query?'inbox':view),!query&&view==='project'?project:null);
    capture.value='';await refresh();status.textContent=dateCommand.test(title)||!query&&view==='inbox'?tr('已添加到收件箱','Added to Inbox'):tr('任务已添加','Task added');capture.focus();
  });});
  function showDetail(t:PlanningDetail){
    detail.replaceChildren();const form=el('form');const title=input('text',t.title);title.required=true;title.maxLength=1000;
    title.name='title';const notes=el('textarea');notes.name='notes';notes.value=t.notes??'';
    const schedule=el('select');for(const v of ['inbox','anytime','someday','dated'] as const){const o=el('option',v==='dated'?tr('指定日期','Scheduled'):label(v));o.value=v;schedule.append(o);}schedule.value=t.plan.schedule;
    const start=input('date',t.plan.start??''),deadline=input('date',t.plan.deadline??'');
    // Quick schedule shortcuts only touch the draft; Save persists it.
    const tomorrow=()=>{const d=new Date();d.setDate(d.getDate()+1);return [d.getFullYear(),String(d.getMonth()+1).padStart(2,'0'),String(d.getDate()).padStart(2,'0')].join('-');};
    const shortcuts=el('div',undefined,'schedule-shortcuts');shortcuts.setAttribute('role','group');shortcuts.setAttribute('aria-label',tr('快速安排','Quick schedule'));
    for(const [v,name,date] of [['today',tr('今天','Today'),day()],['tomorrow',tr('明天','Tomorrow'),tomorrow()],['anytime',tr('随时','Anytime'),null],['someday',tr('某天','Someday'),null]] as const){
      shortcuts.append(button(name,()=>{schedule.value=date?'dated':v;start.value=date??'';if(v==='someday')deadline.value='';}));
    }
    const dates=el('div',undefined,'date-grid');dates.append(field(tr('开始日期','Start'),start),field(tr('截止日期','Deadline'),deadline));
    const repeatNames={none:tr('不重复','None'),daily:tr('每日','Daily'),weekly:tr('每周','Weekly'),monthly:tr('每月','Monthly')} as const;
    const repeat=el('select');for(const v of ['none','daily','weekly','monthly'] as const){const o=el('option',repeatNames[v]);o.value=v;repeat.append(o);}repeat.value=t.plan.recurrence;repeat.name='repeat';start.name='start';deadline.name='deadline';
    const projectInput=el('select');const none=el('option',tr('无项目','No project'));none.value='';projectInput.append(none);
    for(const p of state?.projects??[]){const o=el('option',p.name);o.value=String(p.id);projectInput.append(o);}projectInput.value=t.project===null?'':String(t.project);
    const priority=el('select');for(const [i,name] of [tr('无','None'),tr('低','Low'),tr('中','Medium'),tr('高','High')].entries()){const o=el('option',name);o.value=String(i);priority.append(o);}priority.value=String(t.priority);
    const tags=input('text',t.tags.join(', ')),url=input('text',t.url??''),time=input('time',t.dueTime??'');
    const subList=el('div');const subRows:{text:HTMLInputElement;done:HTMLInputElement;row:HTMLElement}[]=[];
    function addSub(value='',checked=false){const row=el('div',undefined,'task-line'),text=input('text',value),done=input('checkbox','');done.checked=checked;done.setAttribute('aria-label',tr('子任务完成','Subtask completed'));text.setAttribute('aria-label',tr('子任务标题','Subtask title'));text.maxLength=500;const entry={text,done,row};subRows.push(entry);row.append(done,text,button(tr('移除','Remove'),()=>{subRows.splice(subRows.indexOf(entry),1);row.remove();}));subList.append(row);}
    for(const sub of t.subtasks)addSub(sub.text,sub.done);
    const formError=el('p');formError.setAttribute('role','alert');formError.hidden=true;
    const cancel=button(tr('取消','Cancel'),()=>{if(!busy)detail.close();});cancel.id='planningCancel';
    const save=el('button',tr('保存','Save'),'primary-action');save.type='submit';
    const footer=el('footer');const remove=button(tr('删除','Delete'),()=>{if(busy)return;void run(async()=>{const result=await api.deleteWithUndo(t.id);if(result.token===null)throw new Error(tr('任务不存在','Task not found'));undoToken=result.token;undo.hidden=false;detail.close();status.textContent=tr('任务已删除，可撤销','Task deleted; undo available');await refresh();});},'destructive');remove.id='planningDelete';footer.append(remove,cancel,save);
    // Optional fields stay behind one disclosure until needed (spec §13).
    const more=el('details');more.className='more-options';
    more.append(el('summary',tr('更多选项','More options')),field(tr('重复','Repeat'),repeat),field(tr('优先级','Priority'),priority),field(tr('标签（逗号分隔）','Tags (comma separated)'),tags),field(tr('提醒时间','Reminder time'),time),el('h3',tr('子任务','Subtasks')),subList,button(tr('＋ 子任务','＋ Subtask'),()=>addSub()),field(tr('链接','Link'),url));
    form.append(el('h2',tr('任务详情','Task details')),field(tr('标题','Title'),title),field(tr('备注','Notes'),notes),field(tr('项目','Project'),projectInput),shortcuts,field(tr('安排','Schedule'),schedule),dates,more,formError,footer);
    form.addEventListener('submit',e=>{e.preventDefault();if(busy)return;void run(async()=>{
      formError.hidden=true;save.disabled=true;cancel.disabled=true;
      try{
        const p:Plan={schedule:schedule.value as Plan['schedule'],start:schedule.value==='dated'?start.value||null:null,deadline:deadline.value||null,recurrence:repeat.value as Plan['recurrence'],anchor:null};
        if(p.recurrence==='monthly'&&p.start)p.anchor=t.plan.start===p.start&&t.plan.recurrence==='monthly'?t.plan.anchor:Number(p.start.slice(8,10));
        const draft:DetailDraft={title:title.value,notes:notes.value||null,project:projectInput.value?Number(projectInput.value):null,plan:p,priority:Number(priority.value),tags:tags.value===t.tags.join(', ')?t.tags:tags.value.split(',').map(v=>v.trim()).filter(Boolean),subtasks:subRows.map(v=>({text:v.text.value,done:v.done.checked})),url:url.value||null,dueTime:time.value||null};
        await api.save(t.id,draft);detail.close();status.textContent=tr('已保存','Saved');
      }catch(e){formError.textContent=e instanceof Error?e.message:String(e);formError.hidden=false;}
      finally{save.disabled=false;cancel.disabled=false;}
      if(!detail.open)await refresh();
    });});
    detail.append(form);detail.showModal();title.focus();
  }
  function showProject(p?:PlanningSnapshot['projects'][number]){
    if(busy)return;projectDialog.replaceChildren();const form=el('form');const name=input('text',p?.name??''),area=input('text',p?.area??'');name.required=true;name.maxLength=100;area.maxLength=100;
    const err=el('p');err.setAttribute('role','alert');err.hidden=true;const save=el('button',tr('保存','Save'),'primary-action');save.type='submit';
    const cancel=button(tr('取消','Cancel'),()=>{if(!busy)projectDialog.close();});const footer=el('footer');footer.append(cancel,save);
    form.append(el('h2',p?tr('编辑项目','Edit project'):tr('新建项目','New project')),field(tr('名称','Name'),name),field(tr('领域','Area'),area),err,footer);
    if(p)footer.prepend(button(tr('删除项目','Delete project'),()=>{if(!confirm(tr('删除项目？任务将保留。','Delete project? Tasks will be retained.')))return;void run(async()=>{try{await api.deleteProject(p.id);if(project===p.id){view='inbox';project=null;}projectDialog.close();await refresh();}catch(e){err.textContent=String(e);err.hidden=false;}});},'destructive'));
    form.addEventListener('submit',e=>{e.preventDefault();void run(async()=>{try{if(p)await api.updateProject(p.id,name.value,area.value.trim()||null);else await api.createProject(name.value,area.value.trim()||null);projectDialog.close();await refresh();}catch(e){err.textContent=String(e);err.hidden=false;}});});projectDialog.append(form);projectDialog.showModal();name.focus();
  }
  newProject=()=>showProject();
  projectDialog.addEventListener('cancel',e=>{if(busy)e.preventDefault();});
  detail.addEventListener('cancel',e=>{if(busy)e.preventDefault();});
  async function openReview(){
    const snap=await api.snapshot(day(),'all');review.replaceChildren(el('h2',tr('回顾今天','Review today')));
    const body=el('div');body.id='reviewBody';
    const map=new Map(snap.tasks.map(t=>[t.id,t]));
    for(const [name,ids] of [[tr('今天完成','Completed today'),snap.review.completed],[tr('尚未完成','Remaining'),snap.review.remaining],[tr('待整理收件箱','Inbox'),snap.review.inbox]] as const){
      const section=el('section');section.append(el('h3',name+' · '+ids.length));
      if(!ids.length)section.append(el('p',tr('暂无任务','No tasks')));
      for(const id of ids){const t=map.get(id);if(t)section.append(button(t.title,()=>void run(async()=>{review.close();showDetail(await api.detail(id));}),'review-task'));}
      body.append(section);
    }
    review.append(body,button(tr('完成','Done'),()=>review.close()));review.showModal();
  }
  // Subscribe before the first read so an intervening mutation cannot be
  // lost. Native and HTTP use the same existing changed event.
  const unsubscribe=onEngineChanged(()=>updates.invalidate());
  const visible=()=>{if(!document.hidden)updates.invalidate();};
  const dialogClosed=()=>updates.resume();
  const dialogs=[detail,review,projectDialog,browse,database.element,settings.element];
  document.addEventListener('visibilitychange',visible);
  for(const dialog of dialogs)dialog.addEventListener('close',dialogClosed);
  window.addEventListener('pageshow',visible);
  const pageHide=(event:PageTransitionEvent)=>{
    // A cached page can resume with its existing bound generation.
    if(event.persisted)return;
    updates.dispose();unsubscribe();
    document.removeEventListener('visibilitychange',visible);
    for(const dialog of dialogs)dialog.removeEventListener('close',dialogClosed);
    window.removeEventListener('pageshow',visible);
    window.removeEventListener('pagehide',pageHide);
  };
  window.addEventListener('pagehide',pageHide);
  await run(refresh);
  // Ordinary bound planning documents only. Dedicated verifier journeys
  // exercise preferences without contacting the live signed feed.
  const startupQuery=new URLSearchParams(location.search);
  if(!['recovery-e2e','exclusive-e2e','planning-e2e'].some(key=>startupQuery.has(key))){
    void settings.checkSilently();
  }
  if(startupQuery.get('recovery-e2e')==='1'){
    const {runRecoveryE2E}=await import('./planning-recovery-e2e');void runRecoveryE2E(day(),api);
  }else if(new URLSearchParams(location.search).get('exclusive-e2e')==='1'){
    const { runExclusiveWorkspaceE2E }=await import('./planning-exclusive-e2e');void runExclusiveWorkspaceE2E(day(),api);
  }else if(new URLSearchParams(location.search).get('planning-e2e')==='1'){
    const { runPlanningE2E }=await import('./planning-e2e');void runPlanningE2E(day(),api);
  }
}
