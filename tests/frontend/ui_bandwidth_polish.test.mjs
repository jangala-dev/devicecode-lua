import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {validateManifest,expandPreset,newDraft,applyDraft,matchPreset} from '../../src/services/ui/www-demo/app/bandwidth-model.js';
const root=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'../..');
const read=p=>readFileSync(path.join(root,p),'utf8');
const bundle=validateManifest(JSON.parse(read('tests/frontend/fixtures/compiled-shell.json')).network_bandwidth);

test('decimal-friendly presets remain exact bit/s values with derived standard bursts',()=>{
  for(const [id,down,up] of [
    ['text-voice',125000,125000],['basic-sd',500000,250000],
    ['normal-hd',2000000,500000],['fast-4k',16000000,2000000],
  ]){
    const policy=expandPreset(bundle,id);
    assert.equal(policy.download.sustained_bps,down);
    assert.equal(policy.upload.sustained_bps,up);
    assert.equal(policy.download.peak_bps,down*4);
    assert.equal(policy.download.burst_budget_bytes,(down*3)/8);
    assert.equal(matchPreset(bundle,policy),id);
  }
});
test('normal scenario starts with standard burst, but custom burst is still supported',()=>{
  for(const file of ['clinic-bandwidth','internet-sources','authority-guards','public-offline']){
    const scenario=JSON.parse(read(`docs/specs/ui-model/v1/examples/${file}.scenario.json`));
    const resource=scenario.resources['local-network/jan'];
    for(const stage of ['intent','effective','applied']){
      const policy=resource[stage].bandwidth;
      assert.equal(policy.download.burst_mode,'standard');
      assert.equal(matchPreset(bundle,policy),'basic-sd');
    }
  }
  let draft=newDraft(bundle,expandPreset(bundle,'normal-hd'));
  draft=applyDraft(bundle,draft,'set-custom-burst',{direction:'download',peak_bps:5000000,burst_budget_bytes:350000},{canWrite:true});
  assert.equal(draft.policy.download.burst_mode,'custom');
});
test('Advanced is permitted only in Normal, closes on Essential, and does not mutate policy',()=>{
  let draft=newDraft(bundle,expandPreset(bundle,'normal-hd'));
  const original=structuredClone(draft.policy);
  draft=applyDraft(bundle,draft,'set-section-advanced',{section:'per-client',value:true});
  assert.equal(draft.view.section_advanced['per-client'],true);
  draft=applyDraft(bundle,draft,'set-section-detail',{section:'per-client',value:'essential'});
  assert.equal(draft.view.section_advanced['per-client'],false);
  assert.throws(()=>applyDraft(bundle,draft,'set-section-advanced',{section:'per-client',value:true}),/unsupported advanced/);
  assert.deepEqual(draft.policy,original);
  const css=read('src/services/ui/www-demo/app/styles.css');
  const editor=read('src/services/ui/www-demo/app/bandwidth-editor.js');
  assert.match(css,/\.bw-advanced-disclosure\[hidden\]\{display:none;\}/);
  assert.match(editor,/hidden:\(\)=>selected\.val!==\'normal\'/);
});
test('technical previews use policy fields, not a current-NET restriction warning',()=>{
  const editor=read('src/services/ui/www-demo/app/bandwidth-editor.js');
  assert.match(editor,/function technicalPreview\(/);
  assert.match(editor,/policy\(\)\.queue\.parameters/);
  const translations=JSON.parse(read('docs/specs/ui-model/v1/examples/locales/en-GB.json'));
  assert.doesNotMatch(translations['bandwidth.workshop.readonly_technical'],/NET does not yet expose/);
});
