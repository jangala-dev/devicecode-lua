import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {validateWritingContexts,writingContext,directionOf,applyWritingContext} from
  '../../src/services/ui/www-demo/app/writing-context.js';
import {sliderKeyRate,validateManifest} from '../../src/services/ui/www-demo/app/bandwidth-model.js';

const load=file=>readFileSync(new URL(`../../${file}`,import.meta.url),'utf8');
const toolkit=JSON.parse(load('tests/frontend/fixtures/compiled-shell.json')).toolkit;
const writing=validateWritingContexts(toolkit.writing);
const policy=validateManifest(JSON.parse(load('tests/frontend/fixtures/compiled-shell.json')).network_bandwidth);

test('compiled Lua policy defines logical horizontal writing for every supported language',()=>{
  assert.deepEqual(Object.keys(writing.locales).sort(),['ar','en-GB','fr','sw','zh-Hans']);
  assert.equal(writingContext(writing,'ar').direction,'rtl');
  for(const locale of ['en-GB','fr','sw','zh-Hans'])
    assert.equal(writingContext(writing,locale).direction,'ltr');
  assert.equal(writingContext(writing,'ar').writing_mode,'horizontal-tb');
  const root={lang:'',dir:'',style:{}};
  applyWritingContext(root,writing,'ar');
  assert.deepEqual([root.lang,root.dir,root.style.writingMode],['ar','rtl','horizontal-tb']);
  applyWritingContext(root,writing,'fr');
  assert.deepEqual([root.lang,root.dir,root.style.writingMode],['fr','ltr','horizontal-tb']);
});

test('a component resolves the nearest inline context, including a forced RTL preview',()=>{
  assert.equal(directionOf({closest:()=>({getAttribute:()=> 'rtl'})},{dir:'ltr'}),'rtl');
  assert.equal(directionOf({closest:()=>({getAttribute:()=> 'ltr'})},{dir:'rtl'}),'ltr');
  assert.equal(directionOf({closest:()=>null},{dir:'rtl'}),'rtl');
});

test('both rate slider families use the same direction-aware keyboard policy',()=>{
  const source=load('src/services/ui/www-demo/app/bandwidth-editor.js');
  assert.equal((source.match(/inlineDirection:directionOf\(e.currentTarget\)/g)||[]).length,2);
  for(const key of ['ArrowLeft','ArrowRight']){
    const reverse=key==='ArrowLeft'?'ArrowRight':'ArrowLeft';
    assert.equal(sliderKeyRate(6921000,key,policy,{inlineDirection:'rtl'}),
      sliderKeyRate(6921000,reverse,policy,{inlineDirection:'ltr'}));
  }
  for(const key of ['Home','End','ArrowUp','ArrowDown','PageUp','PageDown'])
    assert.equal(sliderKeyRate(6921000,key,policy,{inlineDirection:'rtl'}),
      sliderKeyRate(6921000,key,policy,{inlineDirection:'ltr'}));
});

test('shell and shared toolkit use logical geometry and preserve technical value direction',()=>{
  const css=load('src/services/ui/www-demo/app/styles.css');
  const workshop=load('src/services/ui/www-demo/app/workbench.css');
  assert.match(css,/\.shell-header-panel\s*\{[^}]*inset-inline-end:0/);
  assert.match(css,/\.shell-sidebar\s*\{[^}]*border-inline-end/);
  assert.match(css,/\.bw-log-slider\{direction:inherit/);
  assert.match(css,/\.ui-quantity-number,\.bw-technical-list\{direction:ltr;unicode-bidi:isolate/);
  assert.match(css,/\.compare-table th,\.compare-table td\s*\{[^}]*text-align:start/);
  assert.match(workshop,/\.product-banner\s*\{[^}]*border-inline-start/);
  assert.doesNotMatch(css,/\.shell-header-panel\s*\{[^}]*(?:right:|left:)/);
  assert.doesNotMatch(css,/\.bw-log-slider\{direction:ltr/);
});

test('mixed-direction names are isolated, and the workbench previews direction without locale changes',()=>{
  const views=load('src/services/ui/www-demo/app/views.js');
  const workbench=load('src/services/ui/www-demo/app/workbench.js');
  const bandwidth=load('src/services/ui/www-demo/app/bandwidth-workshop.js');
  const chart=load('src/services/ui/www-demo/app/bbx-chart.js');
  assert.match(views,/bdi\(\{dir:'auto'\}/);
  assert.match(workbench,/workbench\.layout_direction/);
  assert.match(bandwidth,/workbench\.layout_direction/);
  assert.match(bandwidth,/bw-preview-direction/);
  assert.match(chart,/directionOf\(this\)/);
  assert.doesNotMatch(workbench,/state\.locale\.val==='ar'/);
});
