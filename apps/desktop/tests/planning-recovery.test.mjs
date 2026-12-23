import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { recoveryPresentation } from '../src/planning-recovery.ts';
// The recovery gate and the workspace append their dialogs to <body>; an id
// selector with a display declaration outranks `dialog:not([open])` and would
// keep a closed dialog in flow under the page.
test('a closed database or settings dialog never renders in flow',()=>{
  const css=readFileSync(fileURLToPath(new URL('../../../design/prototype/planning.css',import.meta.url)),'utf8');
  assert.match(css,/\.planning dialog:not\(\[open\]\)\s*\{\s*display:\s*none;/);
  for(const rule of css.matchAll(/([^{}]+)\{([^{}]*)\}/g)){
    if(!/#settingsDialog|#databaseDialog/.test(rule[1])||!/display\s*:/.test(rule[2]))continue;
    assert.match(rule[1],/\[open\]|:not\(\[hidden\]\)/,rule[1].trim());
  }
});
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
