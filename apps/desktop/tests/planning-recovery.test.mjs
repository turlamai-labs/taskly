import test from 'node:test';
import assert from 'node:assert/strict';
import { recoveryPresentation } from '../src/planning-recovery.ts';
test('every inactive outcome recommends only explicit recovery',()=>{
  const cases={'fresh':'new','legacy-present':'upgrade','legacy-missing':'select','legacy-invalid':'select','selection-missing':'select','selection-unavailable':'select','selection-invalid':'retry','unavailable':'retry'};
  for(const [mode,action] of Object.entries(cases)){
    const result=recoveryPresentation(mode);
    assert.equal(result.action,action);
    for(const field of [result.title,result.message]){
      assert.equal(field.length,2);
      assert.ok(field.every(x=>typeof x==='string'&&x.length>0));
    }
  }
});
test('invalid selection and unavailable host do not offer file mutation',()=>{
  for(const mode of ['selection-invalid','unavailable'])assert.equal(recoveryPresentation(mode).action,'retry');
});
