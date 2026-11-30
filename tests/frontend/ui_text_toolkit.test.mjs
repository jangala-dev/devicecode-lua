import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import van from '../../src/services/ui/www-demo/vendor/van-1.6.2.min.js';
import {validateTextContract,createTextContext,quantityText} from '../../src/services/ui/www-demo/app/ui-text.js';
import {t,formatMessage,setLocale,validateCatalogues} from '../../src/services/ui/www-demo/app/i18n.js';
import {pseudolocalise,pseudoCatalogue} from '../../tools/pseudolocalise_ui.mjs';
const load=path=>JSON.parse(readFileSync(new URL(path,import.meta.url),'utf8'));
const manifest=load('./fixtures/compiled-shell.json');
const en=load('../../src/services/ui/www-demo/model/locales/en-GB.json');
const ar=load('../../src/services/ui/www-demo/model/locales/ar.json');

class TextNode{
  constructor(s){this.nodeType=3;this.isConnected=true;this.textContent=String(s);}
  replaceWith(next){if(this.parent){const i=this.parent.children.indexOf(this);this.parent.children[i]=next;next.parent=this.parent;}}
}
class Element{
  constructor(tag){this.tagName=tag;this.nodeType=1;this.isConnected=true;this.attributes={};this.children=[];}
  append(...children){for(const item of children.flat(Infinity)){
    if(item==null||item===false)continue;
    const child=typeof item==='string'||typeof item==='number'?new TextNode(item):item;
    this.children.push(child);child.parent=this;
  }}
  replaceWith(next){if(this.parent){const i=this.parent.children.indexOf(this);this.parent.children[i]=next;next.parent=this.parent;}}
  setAttribute(key,value){this.attributes[key]=String(value);}
  removeAttribute(key){delete this.attributes[key];}
  addEventListener(){}
  get textContent(){return this.children.map(n=>n.textContent??'').join('');}
}
const flush=()=>new Promise(done=>setTimeout(done,25));

test('Lua text contract rejects arbitrary browser configuration',()=>{
  assert.equal(validateTextContract(manifest.toolkit.text).schema,'devicecode.ui.text/1');
  assert.throws(()=>validateTextContract({...manifest.toolkit.text,script:'eval()'}),/contract/);
  assert.throws(()=>validateTextContract({...manifest.toolkit.text,quantity:{...manifest.toolkit.text.quantity,max_fraction_digits:20}}),/contract/);
});

test('all shipped catalogues pass strict parameter and CLDR validation',()=>{
  const locales=['en-GB','fr','sw','ar','zh-Hans'];
  const all=Object.fromEntries(locales.map(locale=>[locale,load(`../../src/services/ui/www-demo/model/locales/${locale}.json`)]));
  assert.equal(validateCatalogues(en,all),true);
  const wrong={...ar,'internet.path_count':'{total} paths'};
  assert.throws(()=>validateCatalogues(en,{ar:wrong}),/parameters differ/);
});

test('named interpolation and CLDR plural forms are validated and isolated',()=>{
  const english={count:{plural:'count',forms:{one:'{count} event',other:'{count} events'}}};
  const arabic={count:{plural:'count',forms:{zero:'{count} أحداث',one:'{count} حدث',two:'{count} حدثان',few:'{count} أحداث',many:'{count} حدثاً',other:'{count} حدث'}}};
  assert.ok(validateCatalogues(english,{'en-GB':english,ar:arabic}));
  assert.equal(formatMessage(arabic,'count',{count:2},{locale:'ar'}), '\u20682\u2069 حدثان');
  assert.throws(()=>validateCatalogues(english,{ar:{count:{plural:'count',forms:{other:'{count} حدث'}}}}),/missing CLDR/);
  const ref={...en,'internet.path_count':'{usable} out of {total}'};
  assert.equal(t(ref,'internet.path_count'),'{usable} out of {total}');
});

test('language loading is atomic and the last requested locale wins',async()=>{
  const previous={fetch:globalThis.fetch,document:globalThis.document,localStorage:globalThis.localStorage};
  let releaseFrench;
  const blockedFrench=new Promise(resolve=>{releaseFrench=resolve;});
  const french=load('../../src/services/ui/www-demo/model/locales/fr.json');
  globalThis.document={documentElement:{lang:'en-GB',dir:'ltr',style:{}}};
  globalThis.fetch=async url=>({ok:true,json:async()=>String(url).includes('/fr.json')?blockedFrench:
    String(url).includes('/ar.json')?ar:en});
  const state={locale:van.state('en-GB'),messages:van.state(en),toolkit:manifest.toolkit};
  try{
    const first=setLocale(state,'fr',{persist:false});
    const second=setLocale(state,'ar',{persist:false});
    await second;
    assert.equal(state.locale.val,'ar');
    assert.equal(state.messages.val['nav.overview'],ar['nav.overview']);
    assert.equal(globalThis.document.documentElement.dir,'rtl');
    releaseFrench(french);
    assert.equal(await first,false);
    assert.equal(state.locale.val,'ar');
    assert.equal(globalThis.document.documentElement.lang,'ar');
  }finally{for(const [key,value]of Object.entries(previous)){
    if(value===undefined)delete globalThis[key];else globalThis[key]=value;
  }}
});

test('text primitives update content, direction and locale without replacing their wrapper',async()=>{
  const previous={document:globalThis.document,Text:globalThis.Text,fetch:globalThis.fetch};
  globalThis.document={createElement:tag=>new Element(tag),createElementNS:(_ns,tag)=>new Element(tag),
    documentElement:{lang:'en-GB',dir:'ltr',style:{}}};
  globalThis.Text=TextNode;
  globalThis.fetch=async url=>({ok:true,json:async()=>String(url).includes('/ar.json')?ar:en});
  const state={locale:van.state('en-GB'),messages:van.state(en),toolkit:manifest.toolkit};
  try{
    const text=createTextContext(state);
    const node=text.message('internet.current_connections',{role:'heading'});
    const identifier=text.identifier('2001:db8::1');
    const numeric=text.quantity(()=>31.56,{digits:1,unit:'Mbit/s'});
    const wrapper=new Element('article');wrapper.append(node,identifier,numeric);
    assert.match(node.textContent,/Current connections/);
    await setLocale(state,'ar',{persist:false});await flush();
    assert.equal(wrapper.children[0],node);
    assert.equal(wrapper.children[1],identifier);
    assert.equal(node.attributes.lang,'ar');
    assert.equal(node.attributes.dir,'rtl');
    assert.equal(identifier.attributes.dir,'ltr');
    assert.equal(identifier.textContent,'2001:db8::1');
    assert.equal(node.textContent,ar['internet.current_connections']);
    assert.match(numeric.textContent,/Mbit\/s/);
    assert.equal(quantityText(1234.5,{locale:'fr',digits:1}),new Intl.NumberFormat('fr',{minimumFractionDigits:1,maximumFractionDigits:1}).format(1234.5));
  }finally{for(const [key,value]of Object.entries(previous)){
    if(value===undefined)delete globalThis[key];else globalThis[key]=value;
  }}
});

test('pseudolocales expand without changing placeholders or leaked technical syntax',()=>{
  const source='Internet access for {network} at {rate}';
  const expanded=pseudolocalise(source);
  const rtl=pseudolocalise(source,{mode:'rtl'});
  assert.ok(expanded.length>source.length*1.25);
  assert.match(expanded,/\{network\}/);assert.match(expanded,/\{rate\}/);
  assert.ok(rtl.startsWith('\u2067')&&rtl.endsWith('\u2069'));
  const pseudo=pseudoCatalogue(en,{mode:'expanded'});
  assert.ok(validateCatalogues(en,{'en-GB':pseudo}));
});

test('missing translations remain annotated English LTR spans inside Arabic UI',async()=>{
  const previous={document:globalThis.document,Text:globalThis.Text,fetch:globalThis.fetch};
  globalThis.document={createElement:tag=>new Element(tag),createElementNS:(_ns,tag)=>new Element(tag),
    documentElement:{lang:'en-GB',dir:'ltr',style:{}}};
  globalThis.Text=TextNode;
  const incomplete={...ar};delete incomplete['internet.vpn_absent'];
  globalThis.fetch=async url=>({ok:true,json:async()=>String(url).includes('/ar.json')?incomplete:en});
  const state={locale:van.state('en-GB'),messages:van.state(en),toolkit:manifest.toolkit};
  try{
    const node=createTextContext(state).message('internet.vpn_absent');
    await setLocale(state,'ar',{persist:false});await flush();
    assert.equal(node.attributes.lang,'en-GB');
    assert.equal(node.attributes.dir,'ltr');
    assert.match(node.attributes.class,/is-fallback/);
    assert.equal(node.textContent,`\u2068${en['internet.vpn_absent']}\u2069`);
  }finally{for(const [key,value]of Object.entries(previous)){
    if(value===undefined)delete globalThis[key];else globalThis[key]=value;
  }}
});
