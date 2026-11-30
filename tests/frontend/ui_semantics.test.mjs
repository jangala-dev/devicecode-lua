import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {fileURLToPath} from 'node:url';
import path from 'node:path';
import {
  assertModel, atPath, networkItems, selectComposition, sectionsFor,
  formatField,
} from '../../src/services/ui/www-demo/app/semantics.js';
import {validateManifest,validatePolicy,newDraft} from '../../src/services/ui/www-demo/app/bandwidth-model.js';
import {negotiateLanguage} from '../../src/services/ui/www-demo/app/i18n.js';

const root=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'../../docs/specs/ui-model/v1/examples');
const read=name=>JSON.parse(readFileSync(path.join(root,name),'utf8'));
const cat=read('resources.json'),ui=read('bandwidth.ui.json');
const clinic=read('clinic-bandwidth.scenario.json'),publicFixture=read('public-offline.scenario.json');
const fr=read('locales/fr.json');

 test('catalogue/UI/scenarios agree',()=>{
  assertModel(cat,ui,clinic.resources);
  assertModel(cat,ui,publicFixture.resources);
});
test('desktop workspace maintains selection, editor, context and comparison',()=>{
  const comp=selectComposition(ui,{space:'wide',mode:'manage',surface:'management'});
  assert.equal(comp.id,'bandwidth-workspace');
  assert.deepEqual(comp.regions.map(x=>x.view),[
    'network-list','bandwidth-editor','policy-context','policy-compare']);
  assert(comp.regions.every(x=>x.behaviour!=='focused'));
});
test('mobile is a focused task and not a shrunken desktop',()=>{
  const comp=selectComposition(ui,{space:'narrow',mode:'manage',surface:'management'});
  assert.equal(comp.id,'bandwidth-phone');
  assert.deepEqual(comp.regions.slice(0,3).map(x=>x.behaviour),['focused','focused','focused']);
});
test('wallboard deliberately chooses glance information for a large canvas',()=>{
  const comp=selectComposition(ui,{space:'wallboard',mode:'monitor',surface:'management'});
  assert.equal(comp.regions.length,1);
  assert.equal(ui.views[comp.regions[0].view].kind,'status-tile');
  assert.equal(comp.when.detail,'essential');
});
test('public composition never uses privileged catalogue fields',()=>{
  const comp=selectComposition(ui,{space:'narrow',mode:'browse',surface:'public-network'});
  for(const region of comp.regions){
   const view=ui.views[region.view];
   const fields=cat.types[view.resource].fields;
   for(const name of view.fields)assert.equal(fields[name].exposure,'public-candidate');
  }
});
test('semantic field values are shared across views',()=>{
  const jan=clinic.resources['local-network/jan'];
  assert.equal(atPath(jan,'state.connected_clients'),18);
  assert.equal(networkItems(clinic.resources).length,2);
  assert.equal(atPath(jan,'intent.bandwidth.download.peak_bps'),2000000);
});
test('editor describes one canonical bandwidth field',()=>{
  const view=ui.views['bandwidth-editor'];
  assert.deepEqual(view.inputs,['intent.bandwidth']);
  assert.deepEqual(view.fields,['intent.bandwidth','state.reconciliation','state.intent_eligibility']);
});
test('canonical draft is separate from Intent and applied state',()=>{
  const jan=clinic.resources['local-network/jan'];
  const bundle=validateManifest(JSON.parse(readFileSync(new URL('./fixtures/compiled-shell.json',import.meta.url))).network_bandwidth);
  const draft=newDraft(bundle,jan.intent.bandwidth);
  draft.policy.download.sustained_bps=750000;
  draft.policy.download.peak_bps=100;
  assert.equal(atPath(jan,'intent.bandwidth.download.sustained_bps'),500000);
  assert.equal(atPath(jan,'applied.bandwidth.download.sustained_bps'),500000);
  assert.throws(()=>validatePolicy(bundle,draft.policy),/peak outside permitted range/);
});
test('localisation preserves semantic enum keys',()=>{
  const field=cat.types['local-network'].fields['state.health'];
  assert.equal(formatField('healthy',field,fr,'fr'), 'Fonctionne');
  assert.equal(negotiateLanguage(['fr-CA','en-GB']),'fr');
  assert.equal(negotiateLanguage(['de-DE','en-US']),'en-GB');
});
test('invalid description field fails early, not during rendering',()=>{
  const mutated=structuredClone(ui);
  mutated.views['network-glance'].fields.push('state.secret');
  assert.throws(()=>assertModel(cat,mutated,clinic.resources),/unknown field/);
});
