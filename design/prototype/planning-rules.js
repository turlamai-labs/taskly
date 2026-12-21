/* Pure fixture rules; production rules belong in Racket. */
(function(root){
'use strict';
const civil=s=>new Date(s+'T00:00:00Z');
const fmt=d=>d.toISOString().slice(0,10);
const addDays=(s,n)=>{const d=civil(s);d.setUTCDate(d.getUTCDate()+n);return fmt(d);};
function belongs(t,v,today){
 if(v==='logbook')return t.done;
 if(v.startsWith('project:'))return t.project===Number(v.slice(8));
 if(v==='inbox')return t.schedule==='inbox';
 if(v==='someday')return t.schedule==='someday';
 if(t.schedule==='inbox'||t.schedule==='someday')return false;
 if(v==='today')return Boolean((t.deadline&&t.deadline<=today)||(t.schedule==='dated'&&t.start&&t.start<=today));
 if(v==='upcoming')return Boolean((t.start&&t.start>today)||(t.deadline&&t.deadline>today));
 return v==='anytime'&&t.schedule==='anytime';
}
function futureDate(t,today){return [t.start,t.deadline].filter(d=>d&&d>today).sort()[0]||'';}
function advance(date,repeat,anchor){
 if(repeat==='daily'||repeat==='weekly')return addDays(date,repeat==='daily'?1:7);
 if(repeat!=='monthly')throw Error('unsupported recurrence');
 const d=civil(date);d.setUTCDate(1);d.setUTCMonth(d.getUTCMonth()+1);
 const end=new Date(Date.UTC(d.getUTCFullYear(),d.getUTCMonth()+1,0)).getUTCDate();
 d.setUTCDate(Math.min(anchor,end));return fmt(d);
}
function validate(t){
 if(!t.title.trim()||Array.from(t.title).length>1000)return '请输入 1–1000 字符的任务标题。';
 if(t.schedule==='dated'&&!t.start)return '指定日期需要开始日期。';
 if(t.start&&t.deadline&&t.start>t.deadline)return '截止日期不能早于开始日期。';
 if(['inbox','someday'].includes(t.schedule)&&(t.deadline||t.repeat))return '请先安排任务，再设置截止日期或重复。';
 if(t.repeat&&!t.start)return '重复任务需要开始日期。';
 return '';
}
function complete(data,id,today){
 const t=data.tasks.find(x=>x.id===id);if(!t)return 'missing';
 if(t.done&&t.successor)return 'locked';
 if(t.done){t.done=false;t.completedAt='';return 'restored';}
 if(t.repeat&&t.start&&!t.successor){
  const anchor=t.repeatAnchor||Number(t.start.slice(8,10));
  let next=advance(t.start,t.repeat,anchor);
  while(next<=today)next=advance(next,t.repeat,anchor);
  const gap=t.deadline?Math.round((civil(t.deadline)-civil(t.start))/86400000):0;
  const id=data.next++;
  data.tasks.push({...t,id,done:false,completedAt:'',start:next,deadline:t.deadline?addDays(next,gap):'',successor:null,repeatAnchor:anchor});
  t.successor=id;t.repeatAnchor=anchor;
 }
 t.done=true;t.completedAt=today;return 'completed';
}
// Reorder only the visible group; unrelated task positions remain intact.
function move(data,ids,id,delta){
 const i=ids.indexOf(id),j=i+delta;
 if(i<0||j<0||j>=ids.length)return false;
 const a=data.tasks.findIndex(t=>t.id===ids[i]),b=data.tasks.findIndex(t=>t.id===ids[j]);
 if(a<0||b<0)return false;
 [data.tasks[a],data.tasks[b]]=[data.tasks[b],data.tasks[a]];return true;
}
function removeProject(data,id){
 if(!data.projects.some(p=>p.id===id))return false;
 data.projects=data.projects.filter(p=>p.id!==id);
 for(const t of data.tasks)if(t.project===id)t.project=0;
 return true;
}
// Focus is an explicit daily choice, not priority or a deadline.
function focusIds(data,today){
 return (data.focus?.[today]||[]).filter(id=>data.tasks.some(t=>t.id===id&&belongs(t,'today',today)));
}
function toggleFocus(data,id,today){
 const ids=focusIds(data,today);
 if(ids.includes(id)){data.focus={...data.focus,[today]:ids.filter(x=>x!==id)};return 'removed';}
 const task=data.tasks.find(t=>t.id===id);
 if(!task||task.done||!belongs(task,'today',today))return 'ineligible';
 if(ids.length>=3)return 'full';
 data.focus={...data.focus,[today]:[...ids,id]};return 'added';
}
function review(data,today){
 return {completed:data.tasks.filter(t=>t.done&&t.completedAt===today),
  remaining:data.tasks.filter(t=>!t.done&&belongs(t,'today',today)),
  inbox:data.tasks.filter(t=>!t.done&&t.schedule==='inbox')};
}
const api={belongs,futureDate,advance,validate,complete,move,removeProject,focusIds,toggleFocus,review};
if(typeof module==='object'&&module.exports)module.exports=api;else root.PlanningRules=api;
})(globalThis);
