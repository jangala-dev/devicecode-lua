import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {fileURLToPath} from 'node:url';
import path from 'node:path';
import {validateToolkit,cardAttributes} from '../../src/services/ui/www-demo/app/ui-layout.js';
import {expandPreset,newDraft,applyDraft,rateFromDisplay,toSlider,validateManifest} from '../../src/services/ui/www-demo/app/bandwidth-model.js';
import {createQuantityEntryController} from '../../src/services/ui/www-demo/app/ui-controls.js';
import {directionOf} from '../../src/services/ui/www-demo/app/writing-context.js';
const root=path.dirname(fileURLToPath(import.meta.url));
const manifest=JSON.parse(readFileSync(path.join(root,'fixtures/compiled-shell.json'),'utf8'));
const t=manifest.toolkit,editor=manifest.network_bandwidth.editor;
const src=relative=>readFileSync(path.resolve(root,'../../',relative),'utf8');

test('Lua startup manifest defines the bounded toolkit and geometry tokens',()=>{
  const tokens=validateToolkit(t);
  assert.equal(t.schema,'devicecode.ui.toolkit/2');
  assert.equal(tokens['--ui-card-comfortable'],'300px');
  assert.equal(tokens['--ui-card-bounded-max'],'640px');
  assert.equal(tokens['--ui-control-min-height'],'44px');
  assert.deepEqual(t.primitives,['stack','inline','cluster','responsive-grid','split','scrollable-rail','surface','field-group']);
  assert.equal(t.controls['quantity-field'].unit_changes,'reinterpret-visible-number');
  assert.equal(t.controls['quantity-field'].read_only_unit_changes,'convert-display');
  assert.equal(t.controls['native-select'].chevron_inset_px,16);
  assert.equal(tokens['--ui-select-padding-end'],'44px');
  assert.equal(t.controls['segmented-choice'].accessibility,'native-radio-group');
  assert.equal(t.writing.horizontal_sliders,'min-at-inline-start');
});

test('writing direction applies to controls, never the technical number entry',()=>{
  const css=src('src/services/ui/www-demo/app/styles.css');
  assert.match(css,/\.bw-log-slider\{direction:inherit;/);
  assert.doesNotMatch(css,/\.ui-quantity-number,\.bw-technical-list,\.bw-log-slider\{direction:ltr/);
  assert.equal(directionOf({closest:()=>({getAttribute:()=> 'rtl'})}),'rtl');
  assert.equal(directionOf({closest:()=>null},{dir:'ltr'}),'ltr');
  assert.equal(directionOf({closest:()=>null},{dir:'rtl'}),'rtl');
});

test('Lua defines two peer rate cards and explicit Expert inheritance',()=>{
  const root=editor.presentations.normal.layout;
  assert.equal(root.type,'stack');
  const grid=root.children.find(node=>node.type==='responsive-grid');
  assert.equal(grid.min_width,'comfortable');
  assert.equal(grid.max_columns,2);
  assert.deepEqual(grid.children.map(n=>n.children[0].id),['download','upload']);
  assert.equal(editor.presentations.expert.layout.children[0].ref,'normal');
  assert.deepEqual(editor.presentations.expert.layout.children[0].exclude,['expert']);
  for(const direction of ['download','upload']){
    const field=editor.presentations.normal.controls.find(c=>c.id===direction);
    assert.equal(field.quantity_control,'quantity-field');
    assert.equal(field.unit_selector,'segmented-choice');
    assert.deepEqual(field.units,['kbit/s','Mbit/s']);
  }
});

test('untrusted toolkit strings cannot inject arbitrary CSS',()=>{
  for(const value of ['20px;position:fixed','url(javascript:bad)','calc(1px + 9px)']){
    const bad=structuredClone(t);bad.css_variables['--ui-control-min-height']=value;
    assert.throws(()=>validateToolkit(bad),/Unsafe toolkit token/);
  }
  const bad=structuredClone(t);bad.primitives[0]='html';
  assert.throws(()=>validateToolkit(bad),/Unregistered/);
});

test('visual layout and units do not mutate the canonical policy',()=>{
  const bundle=validateManifest(manifest.network_bandwidth);
  const original=newDraft(bundle,expandPreset(bundle,'normal-hd'));
  const snapshot=structuredClone(original.policy);
  let d=applyDraft(bundle,original,'set-layout',{value:'phone'});
  d=applyDraft(bundle,d,'set-unit',{direction:'download',value:'Mbit/s'});
  d=applyDraft(bundle,d,'set-locale',{value:'fr'});
  d=applyDraft(bundle,d,'set-detail',{value:'expert'});
  assert.deepEqual(d.policy,snapshot);
  assert.equal(d.dirty,false);
});

test('compound control uses native grouped radios and remains available when write is denied',()=>{
  const js=src('src/services/ui/www-demo/app/ui-controls.js');
  assert.match(js,/type:'radio'/);
  assert.match(js,/name:id/);
  assert.match(js,/onChange:newUnit=>entry.selectUnit/);
  assert.match(js,/onkeydown:e=>/);
  assert.match(js,/onSelectUnit\(number,newUnit\)/);
  assert.doesNotMatch(js,/innerHTML|eval\(|Function\(/);
});

test('layout is container-responsive and quantity values and units stay grouped',()=>{
  const css=src('src/services/ui/www-demo/app/styles.css');
  assert.match(css,/\.ui-responsive-grid\{display:grid/);
  assert.match(css,/\.ui-quantity-main\{display:flex;flex-wrap:wrap/);
  assert.match(css,/\.ui-quantity-number\{flex:1 1 90px/);
  assert.match(css,/\.ui-segment-input:focus-visible\+\.ui-segment-label/);
  const editorSource=src('src/services/ui/www-demo/app/bandwidth-editor.js');
  assert.match(editorSource,/renderLayout\(layout/);
  assert.match(editorSource,/quantityField\(\{/);
  assert.doesNotMatch(editorSource,/\bselect\(\{id:unitId/);
});

test('English and French include the new workshop size controls',()=>{
  const base='src/services/ui/www-demo/model/locales';
  for(const locale of ['en-GB','fr']){
    const messages=JSON.parse(src(`${base}/${locale}.json`));
    for(const k of ['bandwidth.toolkit.width','bandwidth.toolkit.width.auto',
      'bandwidth.toolkit.width.narrow','bandwidth.toolkit.width.phone',
      'bandwidth.toolkit.width.tablet','bandwidth.toolkit.width.wide','bandwidth.toolkit.zoom'])
      assert.ok(messages[k],`${locale}: missing ${k}`);
  }
});


test('optional toolkit gallery exercises each declared composition primitive',()=>{
  const sample=t.showcase;
  const discovered=new Set();
  const controls=new Set();
  function walk(node){
    discovered.add(node.type);
    if(node.type==='control')controls.add(node.id);
    for(const item of node.children||[])walk(item);
  }
  walk(sample.layout);
  for(const kind of ['stack','inline','cluster','split','scrollable-rail','surface','field-group'])
    assert.ok(discovered.has(kind),`gallery did not exercise ${kind}`);
  assert.deepEqual([...controls].sort(),sample.controls.map(item=>item.id).sort());
  const source=src('src/services/ui/www-demo/app/toolkit-showcase.js');
  assert.match(source,/renderLayout\(source\.layout/);
});

test('gallery translations are present in English and French',()=>{
  for(const locale of ['en-GB','fr']){
    const messages=JSON.parse(src(`src/services/ui/www-demo/model/locales/${locale}.json`));
    assert.ok(messages[t.showcase.label]);
    for(const item of t.showcase.controls)assert.ok(messages[item.label],`${locale}: ${item.label}`);
    assert.ok(messages['bandwidth.toolkit.rail']);
    assert.ok(messages['bandwidth.toolkit.field_group']);
  }
});


test('read-only viewers can change display units without receiving write authority',()=>{
  const bundle=validateManifest(manifest.network_bandwidth);
  const starting=newDraft(bundle,expandPreset(bundle,'normal-hd'));
  const altered=applyDraft(bundle,starting,'set-unit',{direction:'download',value:'Mbit/s'},{canWrite:false});
  assert.deepEqual(altered.policy,starting.policy);
  assert.equal(altered.view.units.download,'Mbit/s');
  assert.throws(()=>applyDraft(bundle,starting,'set-sustained-rate',{direction:'download',bps:4000000},{canWrite:false}),
    /permission|authoris|write|denied/i);
});

test('preview width and zoom are presentation-only and do not go through Control',()=>{
  const workshop=src('src/services/ui/www-demo/app/bandwidth-workshop.js');
  assert.match(workshop,/previewWidth=van\.state\('auto'\)/);
  assert.match(workshop,/previewZoom=van\.state\('1'\)/);
  assert.match(src('src/services/ui/www-demo/app/styles.css'),/\.bw-workshop-viewport\{width:100%;container-type:inline-size/);
  assert.doesNotMatch(workshop,/fetch\([^)]*control|local-network\.bandwidth\.set/);
});


test('Independent workspace detail never alters the bandwidth policy',()=>{
  const bundle=validateManifest(manifest.network_bandwidth);
  let draft=newDraft(bundle,expandPreset(bundle,'normal-hd'));
  const initial=structuredClone(draft.policy);
  draft=applyDraft(bundle,draft,'set-section-detail',{section:'whole-network',value:'normal'});
  draft=applyDraft(bundle,draft,'set-section-advanced',{section:'per-client',value:true});
  assert.equal(draft.view.section_advanced['per-client'],true);
  draft=applyDraft(bundle,draft,'set-section-detail',{section:'per-client',value:'essential'});
  assert.equal(draft.view.section_details['whole-network'],'normal');
  assert.equal(draft.view.section_details['per-client'],'essential');
  assert.equal(draft.view.section_advanced['per-client'],false);
  assert.throws(()=>applyDraft(bundle,draft,'set-section-advanced',
    {section:'per-client',value:true}),/advanced/);
  assert.deepEqual(draft.policy,initial);
  assert.equal(draft.dirty,false);
  assert.throws(()=>applyDraft(bundle,draft,'set-section-advanced',
    {section:'whole-network',value:true}),/advanced/);
});

test('Changing units always reinterprets the visible number, including committed values',()=>{
  const bundle=validateManifest(manifest.network_bandwidth);
  let draft=newDraft(bundle,expandPreset(bundle,'normal-hd'));
  let visible='4';
  const controller=createQuantityEntryController({
    onCommit:(text,unit)=>{
      try{draft=applyDraft(bundle,draft,'set-sustained-rate',
        {direction:'upload',bps:rateFromDisplay(text,unit,bundle)},{canWrite:true});return true;}catch{return false;}
    },
    onSelectUnit:(text,unit)=>{
      try{draft=applyDraft(bundle,draft,'reinterpret-rate-unit',
        {direction:'upload',text,unit},{canWrite:true});return true;}catch{return false;}
    },
    onUnitChange:unit=>{draft=applyDraft(bundle,draft,'set-unit',{direction:'upload',value:unit});return true;},
  });
  controller.type('4');
  controller.selectUnit('Mbit/s',visible);
  assert.equal(draft.policy.upload.sustained_bps,4000000);
  assert.equal(draft.policy.upload.peak_bps,4000000);
  assert.equal(draft.view.units.upload,'Mbit/s');
  // The next unit choice still means the number currently visible (4),
  // even though there is no pending keyboard input.
  assert.equal(controller.selectUnit('kbit/s','4'),false); // 4 kbit/s is below the 32 kbit/s minimum.
  assert.equal(draft.policy.upload.sustained_bps,4000000);
  assert.equal(draft.view.units.upload,'Mbit/s');
  assert.equal(controller.selectUnit('kbit/s','50'),true);
  assert.equal(draft.policy.upload.sustained_bps,50000);
  assert.equal(draft.view.units.upload,'kbit/s');
  assert.equal(draft.dirty,true);
});

test('A read-only observer can convert display units without changing policy',()=>{
  const bundle=validateManifest(manifest.network_bandwidth);
  let draft=newDraft(bundle,expandPreset(bundle,'normal-hd'));
  const baseline=structuredClone(draft.policy);
  const controller=createQuantityEntryController({
    onCommit:()=>false,
    onSelectUnit:()=>{throw Error('read-only unit selection must not edit policy');},
    onUnitChange:unit=>{draft=applyDraft(bundle,draft,'set-unit',{direction:'upload',value:unit});return true;},
  });
  controller.selectUnit('Mbit/s','512',{readOnly:true});
  assert.equal(draft.view.units.upload,'Mbit/s');
  assert.deepEqual(draft.policy,baseline);
  assert.equal(draft.dirty,false);
});

test('Unit reinterpretation is atomic, validated, and changes the slider position',()=>{
  const bundle=validateManifest(manifest.network_bandwidth);
  const before=newDraft(bundle,expandPreset(bundle,'normal-hd'));
  const after=applyDraft(bundle,before,'reinterpret-rate-unit',
    {direction:'download',text:'4',unit:'Mbit/s'},{canWrite:true});
  assert.equal(after.policy.download.sustained_bps,4000000);
  assert.equal(after.policy.download.peak_bps,16000000);
  assert.equal(after.view.units.download,'Mbit/s');
  assert.notEqual(after.policy.download.sustained_bps,before.policy.download.sustained_bps);
  assert.notEqual(toSlider(after.policy.download.sustained_bps,bundle),
    toSlider(before.policy.download.sustained_bps,bundle));
  assert.throws(()=>applyDraft(bundle,before,'reinterpret-rate-unit',
    {direction:'download',text:'1001',unit:'Mbit/s'},{canWrite:true}),/range/);
  assert.throws(()=>applyDraft(bundle,before,'reinterpret-rate-unit',
    {direction:'download',text:'4',unit:'Mbit/s'},{canWrite:false}),/permission/);
  assert.equal(before.policy.download.sustained_bps,2000000);
  assert.equal(before.view.units.download,'kbit/s');
  const aggregate=applyDraft(bundle,before,'set-aggregate-limit',
    {direction:'upload',bps:4000000},{canWrite:true});
  const adjusted=applyDraft(bundle,aggregate,'reinterpret-rate-unit',
    {direction:'aggregate-upload',text:'5',unit:'Mbit/s'},{canWrite:true});
  assert.equal(adjusted.policy.aggregate.upload.limit_bps,5000000);
  assert.equal(adjusted.view.units['aggregate-upload'],'Mbit/s');
});

test('The sibling workspaces and available Expert controls originate in Lua',()=>{
  const w=editor.workspaces;
  assert.equal(w.layout,'stack');
  assert.equal(w.gap,'section');
  assert.deepEqual(w.sections.map(s=>s.id),['per-client','whole-network']);
  assert.equal(w.sections[0].advanced.disclosure,'independent');
  assert.equal(w.sections[1].advanced,undefined);
  assert.deepEqual(w.sections[1].normal.children.map(n=>n.id),
    ['expert.aggregate-download','expert.aggregate-upload']);
  assert.ok(w.sections.every(section=>section.card.role==='primary-workspace'));
  for(const section of w.sections)for(const level of ['essential','normal'])
    assert.equal(section[level].type, section.id==='whole-network'&&level==='normal'?'responsive-grid':'stack');
});

test('Card characteristics are declared in Lua and drive explicit own-row composition',()=>{
  assert.equal(t.cards['primary-workspace'].placement,'own-row');
  assert.equal(t.cards['resource-summary'].placement,'share-row');
  assert.equal(t.cards['collection-item'].overflow,'scroll-peers');
  const props=cardAttributes(editor.workspaces.sections[0].card,t);
  assert.equal(props['data-ui-card-placement'],'own-row');
  assert.equal(props['data-ui-card-growth'],'fill');
  assert.throws(()=>cardAttributes({role:'unknown'},t),/Unregistered/);
  const css=src('src/services/ui/www-demo/app/styles.css');
  assert.match(css,/\.bw-workspaces\{display:flex;flex-direction:column/);
  assert.match(css,/data-ui-card-placement="own-row"/);
  assert.match(src('src/services/ui/www-demo/app/bandwidth-editor.js'),/cardAttributes\(spec.card,toolkit\)/);
});

test('Native select uses Lua-provided logical padding and inset chevron',()=>{
  const css=src('src/services/ui/www-demo/app/styles.css');
  assert.match(css,/padding-inline-end:var\(--ui-select-padding-end,44px\)/);
  assert.match(css,/background-position:right var\(--ui-select-chevron-inset,16px\)/);
  assert.match(css,/\[dir="rtl"\] select:not\(\[multiple\]\)/);
  const shell=src('src/services/ui/www-demo/app/shell.js');
  assert.match(shell,/validateToolkit\(manifest.toolkit\)/);
});

test('Swahili, Arabic RTL and Simplified Chinese are selectable samples',()=>{
  const base='src/services/ui/www-demo/model/locales';
  for(const locale of ['sw','ar','zh-Hans']){
    const words=JSON.parse(src(`${base}/${locale}.json`));
    for(const key of ['ui.language','bandwidth.workshop.essential',
      'bandwidth.workshop.normal','bandwidth.expert.aggregate',
      'bandwidth.workshop.aggregate_summary'])assert.ok(words[key],`${locale} missing ${key}`);
  }
  const intl=src('src/services/ui/www-demo/app/i18n.js');
  assert.match(intl,/applyWritingContext\(document\.documentElement,state\.toolkit\.writing,locale\)/);
  assert.match(intl,/\.\.\.fallback,\.\.\.data/);
});
