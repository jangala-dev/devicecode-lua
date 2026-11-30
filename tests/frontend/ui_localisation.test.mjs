import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {t,formatMessage,setLocale,sourceLocale,sourceDirection} from '../../src/services/ui/www-demo/app/i18n.js';

const load=path=>JSON.parse(readFileSync(new URL(`../../${path}`,import.meta.url),'utf8'));
const locales=['en-GB','ar','fr','sw','zh-Hans'];
const catalogues=Object.fromEntries(locales.map(locale=>[locale,
  load(`src/services/ui/www-demo/model/locales/${locale}.json`)]));
const manifest=load('tests/frontend/fixtures/compiled-shell.json');
const tokens=s=>[...s.matchAll(/\{([a-zA-Z][a-zA-Z0-9_]*)\}/g)].map(m=>m[1]).sort();

test('every shipped UI catalogue has the same non-empty keys and message parameters',()=>{
  const keys=Object.keys(catalogues['en-GB']).sort();
  assert.ok(keys.length>600,'all existing UI messages, including workbench, should be catalogued');
  for(const locale of locales){
    const entries=catalogues[locale];
    assert.deepEqual(Object.keys(entries).sort(),keys,`${locale}: keys differ from en-GB`);
    for(const key of keys){
      assert.equal(typeof entries[key],'string',`${locale}.${key}: expected text`);
      assert.ok(entries[key].trim(),`${locale}.${key}: empty translation`);
      assert.deepEqual(tokens(entries[key]),tokens(catalogues['en-GB'][key]),
        `${locale}.${key}: interpolation parameters differ`);
    }
  }
});

test('Arabic includes the actual shell, network editor, Internet and routing text',()=>{
  const ar=catalogues.ar;
  for(const key of ['nav.local_networks','nav.overview','nav.device','shell.help_title',
    'overview.help_guidance','internet.hero_title','internet.path_count',
    'internet.manage_routing','internet.card.capacity','internet.routing_preference_note',
    'ui.bandwidth_editor_unavailable','workbench.layout_direction','demo.console']){
    assert.match(ar[key],/[\u0600-\u06ff]/,`${key}: expected Arabic translation`);
  }
});

test('fallback English runs and interpolated technical values are isolated in RTL',async()=>{
  const documentBefore=globalThis.document;
  const fetchBefore=globalThis.fetch;
  const omitted='overview.help_guidance';
  const partial={...catalogues.ar};
  delete partial[omitted];
  globalThis.document={documentElement:{lang:'',dir:'',style:{}}};
  globalThis.fetch=async url=>({ok:true,json:async()=>url.includes('/ar.json')?partial:catalogues['en-GB']});
  const state={toolkit:{writing:manifest.toolkit.writing},
    locale:{val:'en-GB'},messages:{val:{}},translationKeys:{val:[]}};
  try{
    await setLocale(state,'ar',{persist:false});
    assert.equal(document.documentElement.dir,'rtl');
    assert.equal(document.documentElement.lang,'ar');
    assert.equal(sourceLocale(state.messages.val,omitted,'ar'),'en-GB');
    assert.equal(sourceDirection(state.messages.val,omitted,'ar'),'ltr');
    assert.equal(t(state.messages.val,omitted),`\u2068${catalogues['en-GB'][omitted]}\u2069`);
    assert.equal(sourceDirection(state.messages.val,'nav.local_networks','ar'),'rtl');
    assert.equal(t(state.messages.val,'nav.local_networks'),catalogues.ar['nav.local_networks']);
    const formatted=formatMessage(state.messages.val,'internet.policy_status',{
      status:'applied',source:'Ethernet WAN / 192.168.1.1'});
    assert.ok(formatted.includes('\u2068applied\u2069'));
    assert.ok(formatted.includes('\u2068Ethernet WAN / 192.168.1.1\u2069'));
    await setLocale(state,'en-GB',{persist:false});
    assert.equal(document.documentElement.dir,'ltr');
    assert.equal(t(state.messages.val,omitted),catalogues['en-GB'][omitted]);
  } finally {
    globalThis.document=documentBefore;
    globalThis.fetch=fetchBefore;
  }
});

test('resource names and technical figures are direction-isolated at persistent card boundaries',()=>{
  const card=readFileSync(new URL('../../src/services/ui/www-demo/app/live-source-card.js',import.meta.url),'utf8');
  const page=readFileSync(new URL('../../src/services/ui/www-demo/app/live-internet-page.js',import.meta.url),'utf8');
  const shell=readFileSync(new URL('../../src/services/ui/www-demo/app/shell.js',import.meta.url),'utf8');
  assert.match(card,/bdi\(\{dir:'auto'\},displayName\)/);
  assert.match(card,/bdi\(\{dir:'ltr'\}/);
  assert.match(page,/bdi\(\{dir:'auto'\},value\)/);
  assert.match(page,/bdi\(\{dir:'ltr'\}/);
  assert.match(shell,/sourceDirection\(state\.messages\?\.val,key,language\.val\)/);
});
