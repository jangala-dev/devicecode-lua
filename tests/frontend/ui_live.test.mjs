import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {submitCanonical, checkProjection} from '../../src/services/ui/www-demo/app/live.js';

function projection(){return {schema:'devicecode.ui-mockup.authorised-view/1',simulated:true,version:0,resources:{'local-network/jan':{}}};}

test('accepts a correctly labelled live simulation projection',()=>{
  assert.equal(checkProjection(projection()).version,0);
});
test('rejects unlabelled or production-looking data',()=>{
  for(const change of [{schema:'production'},{simulated:false},{resources:null},{version:'0'}]){
    assert.throws(()=>checkProjection({...projection(),...change}));
  }
});
test('canonical submit path uses a policy object unchanged',()=>{
  assert.equal(typeof submitCanonical,'function');
  assert.doesNotMatch(readFileSync(new URL('../../src/services/ui/www-demo/app/live.js',import.meta.url),'utf8'),/sustained_kbit/);
});
