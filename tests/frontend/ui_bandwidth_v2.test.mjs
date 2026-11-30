import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {fileURLToPath} from 'node:url';
import path from 'node:path';
import {validateManifest,expandPreset,newDraft,applyDraft,matchPreset,rateFromDisplay,rateToDisplay,
  toSlider,fromSlider,sliderKeyRate,displaySliderPosition,visibleControl,presentationControls,evaluateReferences,validatePolicy} from
  '../../src/services/ui/www-demo/app/bandwidth-model.js';
const root=path.dirname(fileURLToPath(import.meta.url));
const shell=JSON.parse(readFileSync(path.join(root,'fixtures/compiled-shell.json'),'utf8'));
const bundle=validateManifest(shell.network_bandwidth);
const draftFor=(preset='normal-hd')=>newDraft(bundle,expandPreset(bundle,preset));
const apply=(draft,op,args,context={canWrite:true})=>applyDraft(bundle,draft,op,args,context);
test('fixture is produced from Lua v2 descriptions and compiler',()=>{
  assert.equal(bundle.schema,'devicecode.ui.network-bandwidth-manifest/4');
  assert.deepEqual(bundle.capabilities.presets.map(x=>x.id),['text-voice','basic-sd','normal-hd','fast-4k']);
  assert.equal(bundle.editor.presentations.expert.extends,'normal');
});
test('all preset policies have the agreed rates, 4x down peak, excess 1-second budget and no upload burst',()=>{
  for(const [id,down,up] of [['text-voice',125000,125000],['basic-sd',500000,250000],['normal-hd',2000000,500000],['fast-4k',16000000,2000000]]){
    const p=expandPreset(bundle,id);assert.equal(validatePolicy(bundle,p),true);
    assert.equal(p.download.sustained_bps,down);assert.equal(p.upload.sustained_bps,up);
    assert.equal(p.download.peak_bps,down*4);
    assert.equal(p.download.burst_budget_bytes,(down*3)/8);
    assert.equal(p.upload.peak_bps,up);assert.equal(p.upload.speed_burst,false);
    assert.equal(matchPreset(bundle,p),id);
  }
});
test('preset replacement retains aggregate limits but replaces custom per-client shaping',()=>{
  let d=draftFor();d=apply(d,'set-aggregate-limit',{direction:'download',bps:20000000});
  d=apply(d,'set-custom-burst',{direction:'download',peak_bps:9000000,burst_budget_bytes:123456});
  assert.equal(matchPreset(bundle,d.policy),'custom');
  d=apply(d,'select-preset',{preset:'text-voice'});
  assert.equal(d.policy.aggregate.download.limit_bps,20000000);
  assert.equal(d.policy.download.peak_bps,500000);
  assert.equal(matchPreset(bundle,d.policy),'text-voice');
});
test('changing sustained download preserves standard 4x burst and explicit budget derivation',()=>{
  const d=apply(draftFor(),'set-sustained-rate',{direction:'download',bps:3000000});
  assert.equal(d.policy.download.peak_bps,12000000);
  assert.equal(d.policy.download.burst_budget_bytes,1125000);
  assert.equal(matchPreset(bundle,d.policy),'custom');
});
test('disabled burst has no peak multiplier, but retains technical token budget',()=>{
  const d=apply(draftFor(),'set-burst-mode',{direction:'download',mode:'disabled'});
  assert.equal(d.policy.download.peak_bps,2000000);
  assert.equal(d.policy.download.burst_budget_bytes,5000);
  assert.equal(d.policy.download.excess_budget_bits,undefined);
});
test('custom burst persists through sustained rate change and presentation switches',()=>{
  let d=apply(draftFor(),'set-custom-burst',{direction:'download',peak_bps:9000000,burst_budget_bytes:123456});
  d=apply(d,'set-detail',{value:'essential'});
  d=apply(d,'set-locale',{value:'fr'});
  d=apply(d,'set-layout',{value:'laptop'});
  d=apply(d,'set-unit',{direction:'download',value:'Mbit/s'});
  d=apply(d,'set-sustained-rate',{direction:'download',bps:3000000});
  assert.equal(d.policy.download.burst_mode,'custom');assert.equal(d.policy.download.peak_bps,9000000);
  assert.equal(d.policy.download.burst_budget_bytes,123456);
  assert.equal(d.view.detail,'essential');assert.equal(d.view.locale,'fr');
  assert.equal(d.view.units.download,'Mbit/s');
});
test('invalid custom sustained rate preserves prior draft without mutation',()=>{
  const d=apply(draftFor(),'set-custom-burst',{direction:'download',peak_bps:3000000,burst_budget_bytes:5000});
  const snapshot=structuredClone(d);
  assert.throws(()=>apply(d,'set-sustained-rate',{direction:'download',bps:4000000}),/custom peak/);
  assert.deepEqual(d,snapshot);
});
test('uploads never develop a speed burst',()=>{
  const d=apply(draftFor(),'set-sustained-rate',{direction:'upload',bps:1000000});
  assert.equal(d.policy.upload.peak_bps,1000000);assert.equal(d.policy.upload.burst_budget_bytes,2500);
  assert.throws(()=>apply(d,'set-burst-mode',{direction:'upload',mode:'standard'}),/download/);
});
test('exact rate display converts at most three decimals, and changing units is non-destructive',()=>{
  assert.equal(rateFromDisplay('2.048','Mbit/s',bundle),2048000);
  assert.equal(rateToDisplay(2048000,'Mbit/s',bundle),'2.048');
  assert.equal(rateToDisplay(128000,'Mbit/s',bundle),'0.128');
  assert.equal(rateToDisplay(2048000,'kbit/s',bundle),'2048');
  assert.equal(rateFromDisplay('2.0481','Mbit/s',bundle),2048100);
  assert.equal(rateFromDisplay('52.5','kbit/s',bundle),52500);
});
test('logarithmic slider is bounded and monotonic',()=>{
  let last=0;for(let n=0;n<=10000;n++){
    const value=fromSlider(n,bundle);
    assert.ok(value>=last);last=value;
  }
  assert.equal(fromSlider(0,bundle),50000);assert.equal(fromSlider(10000,bundle),1000000000);
  for(const rate of [50000,128000,512000,2048000,16384000,1000000000]){
    const step=toSlider(rate,bundle);assert.ok(step>=0&&step<=10000);
  }
});
test('horizontal slider keyboard values mirror in RTL while vertical and bounds retain meaning',()=>{
  const rate=6921000;
  const rtl={inlineDirection:'rtl'};
  assert.equal(sliderKeyRate(rate,'ArrowLeft',bundle,rtl),
    sliderKeyRate(rate,'ArrowRight',bundle));
  assert.equal(sliderKeyRate(rate,'ArrowRight',bundle,rtl),
    sliderKeyRate(rate,'ArrowLeft',bundle));
  assert.equal(sliderKeyRate(rate,'ArrowUp',bundle,rtl),
    sliderKeyRate(rate,'ArrowUp',bundle));
  assert.equal(sliderKeyRate(rate,'PageDown',bundle,rtl),
    sliderKeyRate(rate,'PageDown',bundle));
  assert.equal(sliderKeyRate(rate,'Home',bundle,rtl),bundle.capabilities.rate_control.min_bps);
  assert.equal(sliderKeyRate(rate,'End',bundle,rtl),bundle.capabilities.rate_control.max_bps);
  assert.throws(()=>sliderKeyRate(rate,'ArrowLeft',bundle,{inlineDirection:'vertical-rl'}),
    /direction/);
});
test('draft identity is derived from full per-client policy, not stale preset_id',()=>{
  const d=draftFor();d.policy.preset_id='fast-4k';assert.equal(matchPreset(bundle,d.policy),'normal-hd');
  d.policy.queue.parameters.flows=2048;assert.throws(()=>matchPreset(bundle,d.policy),/unsupported queue/);
});
test('unsupported mode or unauthorised draft mutation is rejected',()=>{
  assert.throws(()=>apply(draftFor(),'set-burst-mode',{direction:'download',mode:'cake'}),/standard or disabled/);
  assert.throws(()=>apply(draftFor(),'set-sustained-rate',{direction:'download',bps:3000000},{canWrite:false}),/permission/);
  assert.throws(()=>apply(draftFor(),'submit',{network_id:'jan'}),/unregistered/);
});
test('conditional controls hide the binary burst checkbox for custom expert settings',()=>{
  const normal=bundle.editor.presentations.normal.controls;
  const toggle=normal.find(x=>x.id==='speed-burst');
  const summary=normal.find(x=>x.id==='custom-burst-summary');
  const d=draftFor();
  assert.equal(visibleControl(toggle,d,bundle),true);assert.equal(visibleControl(summary,d,bundle),false);
  const custom=apply(d,'set-custom-burst',{direction:'download',peak_bps:5000000,burst_budget_bytes:350000});
  assert.equal(visibleControl(toggle,custom,bundle),false);assert.equal(visibleControl(summary,custom,bundle),true);
});
test('Expert inherits Normal controls; all three descriptions use registered renderer primitives',()=>{
  assert.equal(presentationControls(bundle,'essential')[0].type,'preset-choice');
  assert.equal(presentationControls(bundle,'normal')[0].type,'preset-compact');
  assert.ok(presentationControls(bundle,'expert').some(x=>x.type==='policy-evidence'));
  assert.ok(presentationControls(bundle,'expert').some(x=>x.type==='aggregate-rate'));
});
test('WAN constraints are conditional and do not block a valid draft',()=>{
  let d=draftFor('fast-4k');
  d=apply(d,'set-aggregate-limit',{direction:'download',bps:20000000});
  const related={eligibleUpstreams:[{id:'wan/mobile',limit_kbit:10000,name:'Mobile data'}]};
  const warning=evaluateReferences(bundle,d,related).find(x=>x.id==='wan-capacity');
  assert.equal(warning.severity,'warning');assert.equal(warning.items[0].name,'Mobile data');
  assert.equal(validatePolicy(bundle,d.policy),true);
  const noCap=evaluateReferences(bundle,draftFor(),related).find(x=>x.id==='wan-capacity');
  assert.equal(noCap.severity,'none');
});
test('English and French contain all declared editor and workshop labels',()=>{
  const sources=['en-GB','fr'].map(locale=>JSON.parse(readFileSync(path.join(root,`../../src/services/ui/www-demo/model/locales/${locale}.json`))));
  const keys=new Set();
  for(const preset of bundle.capabilities.presets){keys.add(preset.name_key);keys.add(preset.description_key);}
  for(const view of Object.values(bundle.editor.presentations)){
    for(const section of view.sections||[]){keys.add(section.label);
      for(const control of section.controls||[])if(control.label)keys.add(control.label);}
    for(const control of view.controls||[])if(control.label)keys.add(control.label);
  }
  for(const ref of bundle.editor.references)keys.add(ref.label);
  for(const source of sources)for(const key of keys)assert.equal(typeof source[key],'string',`missing ${key}`);
});


test('v4 canonical bit/s accepts decimal kbit/s and exact Mbit/s values',()=>{
  assert.equal(rateFromDisplay('512.5','kbit/s',bundle),512500);
  assert.equal(rateFromDisplay('6.921','Mbit/s',bundle),6921000);
  assert.equal(rateToDisplay(512500,'kbit/s',bundle),'512.5');
  assert.equal(rateToDisplay(6921000,'Mbit/s',bundle),'6.921');
  assert.throws(()=>rateFromDisplay('512.1234','kbit/s',bundle),/decimal places/);
  assert.throws(()=>rateFromDisplay('1001','Mbit/s',bundle),/range/);
  let d=draftFor(); d=apply(d,'set-sustained-rate',{direction:'download',bps:6921000});
  assert.equal(d.policy.download.sustained_bps,6921000);
  assert.equal(d.policy.download.peak_bps,27684000);
});

test('v4 piecewise scale anchors and slider-only snapping',()=>{
  const r=bundle.capabilities.rate_control;
  assert.equal(r.min_bps,50000);assert.equal(r.max_bps,1000000000);
  assert.equal(toSlider(25000000,bundle),5000);
  for(const a of r.anchors){
    assert.equal(toSlider(a.rate_bps,bundle),a.position);
    assert.equal(fromSlider(a.position,bundle),a.rate_bps);
  }
  const bands=[[125000,25000],[725000,50000],[5000000,100000],[12000000,1000000],[80000000,5000000],[250000000,10000000]];
  for(const [target,step] of bands){
    const snapped=fromSlider(toSlider(target,bundle),bundle);
    assert.equal(snapped%step,0,`slider snapping at ${target}`);
  }
  const exact=6921000;
  assert.notEqual(fromSlider(toSlider(exact,bundle),bundle),exact);
  const d=apply(draftFor(),'set-sustained-rate',{direction:'upload',bps:exact});
  assert.equal(d.policy.upload.sustained_bps,exact);
});

test('v4 field feedback grows without compressing controls; rule comes from Lua',()=>{
  const controls=[...bundle.editor.presentations.normal.controls,...bundle.editor.presentations.expert.sections.flatMap(s=>s.controls)];
  for(const control of controls.filter(c=>['log-rate','aggregate-rate'].includes(c.type))){
    assert.deepEqual(control.feedback,{placement:'below-field',reserve_lines:1,growth:'intrinsic',compress_controls:false});
    assert.deepEqual(control.slider,{scale:'network.bandwidth.rate_control',snap:'slider-only'});
  }
  const css=readFileSync(path.join(root,'../../src/services/ui/www-demo/app/styles.css'),'utf8');
  assert.match(css,/\.ui-field-feedback\{min-height:/);
  assert.match(css,/grid-auto-rows:max-content/);
});


test('v4 keyboard steps use sensible rate increments, not raw slider pixels',()=>{
  assert.equal(sliderKeyRate(6921000,'ArrowUp',bundle),7000000);
  assert.equal(sliderKeyRate(6921000,'ArrowDown',bundle),6900000);
  assert.equal(sliderKeyRate(500000,'ArrowDown',bundle),475000);
  assert.equal(sliderKeyRate(500000,'ArrowUp',bundle),550000);
  assert.equal(sliderKeyRate(50000,'ArrowDown',bundle),50000);
  assert.equal(sliderKeyRate(6921000,'Home',bundle),50000);
  assert.equal(sliderKeyRate(6921000,'End',bundle),1000000000);
  assert.equal(sliderKeyRate(6921000,'Tab',bundle),null);
});

test('dragging keeps the native thumb position even when policy rates snap to larger increments',()=>{
  const initial=expandPreset(bundle,'normal-hd');
  for(const direction of ['download','upload']){
    const committed=initial[direction].sustained_bps;
    const start=toSlider(committed,bundle);
    // At these sample rates, small physical movements snap to the same rate,
    // sometimes even a rate whose inverse position lies behind the pointer.
    for(const movement of [1,2,5,10,20]){
      const pointer=start+movement;
      const snapped=fromSlider(pointer,bundle);
      assert.equal(displaySliderPosition(snapped,pointer,bundle),pointer);
      assert.equal(displaySliderPosition(snapped,null,bundle),toSlider(snapped,bundle));
      assert.equal(displaySliderPosition(snapped,undefined,bundle),toSlider(snapped,bundle));
    }
  }
  assert.throws(()=>displaySliderPosition(2048000,-1,bundle),/pending slider position/);
});
