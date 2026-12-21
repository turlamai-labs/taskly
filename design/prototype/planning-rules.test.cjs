const test=require('node:test');
const assert=require('node:assert/strict');
const R=require('./planning-rules.js');
test('deferred and inbox never leak into active views',()=>{
 for(const schedule of ['inbox','someday'])for(const v of ['today','upcoming','anytime'])assert.equal(R.belongs({schedule,deadline:'2026-01-01'},v,'2026-02-01'),false);
});
test('started tasks and future deadline can overlap',()=>{
 const t={schedule:'dated',start:'2026-01-01',deadline:'2026-01-10'};
 assert.equal(R.belongs(t,'today','2026-01-05'),true);assert.equal(R.belongs(t,'upcoming','2026-01-05'),true);
 assert.equal(R.futureDate(t,'2026-01-05'),'2026-01-10');
 assert.equal(R.belongs(t,'today','2025-12-31'),false);
});
test('next occurrence preserves monthly anchor and deadline offset',()=>{
 const data={next:2,tasks:[{id:1,title:'Month end',schedule:'dated',start:'2024-01-31',deadline:'2024-02-02',repeat:'monthly',done:false}]};
 assert.equal(R.complete(data,1,'2024-01-31'),'completed');
 assert.equal(data.tasks[1].start,'2024-02-29');assert.equal(data.tasks[1].deadline,'2024-03-02');
 assert.equal(R.complete(data,1,'2024-01-31'),'locked');assert.equal(data.tasks.length,2);
 assert.equal(R.complete(data,2,'2024-02-29'),'completed');assert.equal(data.tasks[2].start,'2024-03-31');
});
test('missed weekly dates skipped and ordinary task reopening allowed',()=>{
 const data={next:3,tasks:[{id:1,start:'2026-01-01',repeat:'weekly',done:false},{id:2,done:true}]};
 R.complete(data,1,'2026-01-20');assert.equal(data.tasks[2].start,'2026-01-22');
 assert.equal(R.complete(data,2,'2026-01-20'),'restored');assert.equal(data.tasks[1].done,false);
});
test('date and recurrence validation',()=>{
 const base={title:'Task',schedule:'dated',start:'2026-01-10',deadline:'2026-01-09'};
 assert.notEqual(R.validate(base),'');assert.notEqual(R.validate({...base,schedule:'someday',start:''}),'');
 assert.equal(R.validate({...base,deadline:'2026-01-12',repeat:'daily'}),'');
});

test('manual reorder leaves unrelated tasks in their positions',()=>{const data={tasks:[{id:1},{id:2},{id:3},{id:4}]};assert.equal(R.move(data,[1,3],3,-1),true);assert.deepEqual(data.tasks.map(t=>t.id),[3,2,1,4]);assert.equal(R.move(data,[3,1],3,-1),false);});
test('project removal preserves every task and its schedule',()=>{const data={projects:[{id:1},{id:2}],tasks:[{id:1,project:1,schedule:'dated',deadline:'2026-12-31'},{id:2,project:1,done:true},{id:3,project:2}]};assert.equal(R.removeProject(data,1),true);assert.deepEqual(data.projects,[{id:2}]);assert.deepEqual(data.tasks,[{id:1,project:0,schedule:'dated',deadline:'2026-12-31'},{id:2,project:0,done:true},{id:3,project:2}]);});

test('daily focus is explicit, capped, day-scoped and retains completed choices',()=>{const day='2026-12-03';const data={tasks:[1,2,3,4].map(id=>({id,schedule:'dated',start:day,done:false})).concat({id:5,schedule:'inbox',done:false})};for(const id of [1,2,3])assert.equal(R.toggleFocus(data,id,day),'added');assert.equal(R.toggleFocus(data,4,day),'full');assert.equal(R.toggleFocus(data,5,day),'ineligible');data.tasks[0].done=true;assert.deepEqual(R.focusIds(data,day),[1,2,3]);assert.deepEqual(R.focusIds(data,'2026-12-04'),[]);assert.equal(R.toggleFocus(data,2,day),'removed');assert.equal(R.toggleFocus(data,4,day),'added');});
test('review reads real completion dates, leaves all schedules unchanged',()=>{const day='2026-12-03';const data={tasks:[{id:1,done:true,completedAt:day},{id:2,done:true,completedAt:'2026-12-02'},{id:3,schedule:'dated',start:day,done:false},{id:4,schedule:'inbox',done:false}]};const before=JSON.stringify(data);const result=R.review(data,day);assert.deepEqual(result.completed.map(t=>t.id),[1]);assert.deepEqual(result.remaining.map(t=>t.id),[3]);assert.deepEqual(result.inbox.map(t=>t.id),[4]);assert.equal(JSON.stringify(data),before);});
