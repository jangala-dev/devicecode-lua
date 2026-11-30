import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import van from '../../src/services/ui/www-demo/vendor/van-1.6.2.min.js';
import {reactive,replace} from '../../src/services/ui/www-demo/vendor/van-x-0.6.4.js';
import {createState} from '../../src/services/ui/www-demo/app/state.js';
import {configureChartCatalogue} from '../../src/services/ui/www-demo/app/chart-catalogue.js';
import {configureSourceCard} from '../../src/services/ui/www-demo/app/internet-source-card-catalogue.js';
import {projectInternetSources} from '../../src/services/ui/www-demo/app/internet-model.js';
import {syntheticInternet} from '../../src/services/ui/www-demo/app/workbench-fixtures.js';

const read=path=>JSON.parse(readFileSync(new URL(path,import.meta.url),'utf8'));
configureChartCatalogue(read('./fixtures/charts.json'));
configureSourceCard(read('./fixtures/internet-source-card.json'));
const translations=read('../../src/services/ui/www-demo/model/locales/en-GB.json');
const flush=()=>new Promise(resolve=>setTimeout(resolve,30));

class TextNode {
  constructor(value){this.nodeType=3;this.isConnected=true;this._content=String(value);}
  get textContent(){return this._content;}
  set textContent(value){this._content=String(value);}
  replaceWith(node){
    const i=this._parent?.children.indexOf(this);
    if(i>=0){this._parent.children[i]=node;node._parent=this._parent;}
  }
}
class Node {
  constructor(tag='div'){
    this.nodeType=1;this.tagName=tag;this.isConnected=true;
    this.children=[];this.attributes={};this.style={setProperty(){}};
  }
  append(...nodes){
    for(const node of nodes.flat(Infinity)){
      if(node===null||node===undefined||node===false)continue;
      const child=typeof node==='string'||typeof node==='number'?new TextNode(node):node;
      child._parent=this;this.children.push(child);
    }
  }
  replaceChildren(...nodes){this.children=[];this.append(...nodes);}
  replaceWith(node){
    if(!this._parent)return;
    const i=this._parent.children.indexOf(this);
    if(i>=0){this._parent.children[i]=node;node._parent=this._parent;}
  }
  remove(){
    const i=this._parent?.children.indexOf(this);
    if(i>=0)this._parent.children.splice(i,1);
  }
  setAttribute(key,value){this.attributes[key]=String(value);}
  removeAttribute(key){delete this.attributes[key];}
  addEventListener(){}
  removeEventListener(){}
  get textContent(){return this._text??this.children.map(child=>child?.textContent??'').join('');}
  set textContent(value){this._text=String(value);this.children=[];}
}
globalThis.Text=TextNode;
globalThis.document={createElement:tag=>new Node(tag),createElementNS:(_ns,tag)=>new Node(tag)};
const {createLiveSourceCard}=await import('../../src/services/ui/www-demo/app/live-source-card.js');
const {createLiveInternetPage}=await import('../../src/services/ui/www-demo/app/live-internet-page.js');
function descendants(node){
  const result=[];
  function visit(child){if(!child||child.nodeType!==1)return;result.push(child);for(const next of child.children)visit(next);}
  visit(node);return result;
}
function fixtureState(fixture){
  const state=createState();
  state.messages.val=translations;
  state.receive({resources:fixture.resources,selected_uplink:fixture.selectedUplink,at_ms:fixture.atMs,
    connectivity_history:fixture.history,signal_history:fixture.signalHistory||{},
    revisions:{},permissions:{},simulated:true,scenario_name:'regression-test'});
  return state;
}

test('VanX replaces changed leaf facts without invalidating an unrelated field',async()=>{
  const facts=reactive({network:{operator:'Operator A',rsrp:-93}});
  const original=facts.network;
  let calls=0;
  const label=van.derive(()=>{calls++;return facts.network.operator;});
  replace(facts,{network:{operator:'Operator A',rsrp:-95}});
  await flush();
  assert.equal(facts.network,original);
  assert.equal(calls,1);
  assert.equal(label.val,'Operator A');
  replace(facts,{network:{operator:'Operator B',rsrp:-95}});
  await flush();
  assert.equal(calls,2);
  assert.equal(label.val,'Operator B');
});

test('authorised resource model retains identities and deletes revoked fields',()=>{
  const state=createState();
  state.receive({resources:{'internet-connection/wan':{state:{availability:'available',secret:'temporary'}}},
    scenario_name:'same',revisions:{},permissions:{}});
  const path=state.resourceGraph['internet-connection/wan'];
  const sourceState=path.state;
  state.receive({resources:{'internet-connection/wan':{state:{availability:'degraded'}}},
    scenario_name:'same',revisions:{},permissions:{}});
  assert.equal(state.resourceGraph['internet-connection/wan'],path);
  assert.equal(state.resourceGraph['internet-connection/wan'].state,sourceState);
  assert.equal('secret' in sourceState,false);
  state.clearPrivate();
  assert.equal('internet-connection/wan' in state.resourceGraph,false);
});

test('Internet Source card retains its two surfaces and shared Chartist node across telemetry',async()=>{
  const fixture=syntheticInternet('working');
  const initial=projectInternetSources(fixture.resources,fixture).uplinks.find(s=>s.media==='wired');
  const card=createLiveSourceCard(initial,{messages:translations,onOpen:()=>{}});
  const charts=descendants(card.node).filter(node=>node.tagName==='bbx-chart');
  assert.equal(charts.length,1);
  const performance=card.performance,identity=card.identity;
  const next=structuredClone(initial);
  next.measurements.downBps=20000000;
  next.measurements.history.push({atMs:next.evidence.atMs+1000,downBps:20000000,upBps:1500000});
  next.evidence.atMs+=1000;
  card.update(next);
  await flush();
  assert.equal(descendants(card.node).filter(node=>node.tagName==='bbx-chart')[0],charts[0]);
  assert.equal(card.performance,performance);
  assert.equal(card.identity,identity);
  assert.equal(descendants(card.node).filter(node=>node.tagName==='bbx-chart').length,1);
  assert.match(card.node.textContent,/20\.0 Mbit\/s/);
  card.dispose();
});

test('ModemManager, signal and SIM symbols update in place without remounting the identity modules',async()=>{
  const scenario=read('../../src/services/ui_mockup/scenarios/clinic-bandwidth.scenario.json');
  const initial=projectInternetSources(scenario.resources,{atMs:0,simulated:true})
    .uplinks.find(s=>s.media==='cellular');
  const card=createLiveSourceCard(initial,{messages:translations,only:'identity'});
  const children=descendants(card.node);
  const module=field=>descendants(card.node).find(n=>
    n.attributes.class?.split(' ').includes('source-identity-'+field));
  const modem=module('modem-state'),signal=module('signal'),sim=module('subscription');
  const bars=descendants(signal).find(n=>n.attributes.class?.includes('source-signal-bars'));
  const icon=descendants(sim).find(n=>n.attributes.class?.includes('source-sim-symbol'));
  const modemIcon=descendants(modem).find(n=>n.attributes.class?.includes('source-modem-symbol'));
  assert.ok(modem&&bars&&icon&&modemIcon);
  assert.match(modem.textContent,/Connected/);
  assert.match(signal.textContent,/Good/);
  assert.match(sim.textContent,/Provider A/);
  assert.match(icon.attributes.class,/is-physical/);
  const next=structuredClone(initial);
  next.equipment.modemState='searching';
  next.measurements.signalRsrpDbm=-103;
  next.subscription.kind='esim-profile';
  card.update(next);
  await flush();
  assert.equal(module('modem-state'),modem);
  assert.equal(module('signal'),signal);
  assert.equal(module('subscription'),sim);
  assert.equal(descendants(sim).find(n=>n.attributes.class?.includes('source-sim-symbol')),icon);
  assert.equal(descendants(modem).find(n=>n.attributes.class?.includes('source-modem-symbol')),modemIcon);
  assert.match(modem.textContent,/Searching/);
  assert.match(signal.textContent,/Fair/);
  assert.match(icon.attributes.class,/is-esim/);
  const absent=structuredClone(next);
  absent.subscription=null;
  absent.connection.simPresent=false;
  card.update(absent);
  await flush();
  assert.match(icon.attributes.class,/is-absent/);
  assert.match(sim.textContent,/No SIM/);
  const locked=structuredClone(next);
  locked.subscription.locked=true;
  locked.equipment.modemState='locked';
  card.update(locked);
  await flush();
  assert.match(icon.attributes.class,/is-locked/);
  assert.match(modem.textContent,/Locked/);
  assert.match(sim.textContent,/SIM locked/);
  assert.equal(descendants(signal).find(n=>n.attributes.class?.includes('source-signal-bars')),bars);
  card.dispose();
});

test('language changes update default names, operator and SIM location without remounting',async()=>{
  const scenario=read('../../src/services/ui_mockup/scenarios/clinic-bandwidth.scenario.json');
  const initial=projectInternetSources(scenario.resources,{atMs:0,simulated:true})
    .uplinks.find(item=>item.media==='cellular');
  const messages=van.state(translations);
  const card=createLiveSourceCard(initial,{messages,onOpen:()=>{}});
  const plot=descendants(card.node).find(n=>n.tagName==='bbx-chart');
  const identity=card.identity;
  assert.match(card.node.textContent,/Mobile data/);
  assert.match(card.node.textContent,/Provider A/);
  assert.match(card.node.textContent,/SIM · Slot/);
  messages.val=read('../../src/services/ui/www-demo/model/locales/zh-Hans.json');
  await flush();
  assert.equal(card.identity,identity);
  assert.equal(descendants(card.node).find(n=>n.tagName==='bbx-chart'),plot);
  assert.match(card.node.textContent,/移动数据/);
  assert.match(card.node.textContent,/示例运营商 A/);
  assert.match(card.node.textContent,/SIM 卡槽/);
  card.dispose();
});

test('standalone cards resolve full, partial and hidden headings without remounting charts',async()=>{
  const fixture=syntheticInternet('working');
  const initial=projectInternetSources(fixture.resources,fixture).uplinks.find(s=>s.media==='cellular');
  const full=createLiveSourceCard(initial,{messages:translations,only:'performance'});
  const partial=createLiveSourceCard(initial,{messages:translations,only:'identity',heading:'partial'});
  const hidden=createLiveSourceCard(initial,{messages:translations,only:'performance',heading:'hidden'});
  assert.equal(full.node,full.performance);
  assert.equal(partial.node,partial.identity);
  assert.match(full.node.textContent,/Mobile Primary.*Download performance/);
  assert.match(partial.node.textContent,/Connection details/);
  assert.doesNotMatch(partial.node.textContent,/Mobile Primary/);
  assert.ok(descendants(hidden.node).some(n=>n.tagName==='h3'&&
    n.attributes.class?.includes('is-visually-hidden')));
  const nodes=[...descendants(full.node),...descendants(hidden.node)];
  assert.equal(nodes.filter(n=>n.tagName==='bbx-chart').length,2,
    'independent presentations must have separate Chartist instances');
  const independentCharts=nodes.filter(n=>n.tagName==='bbx-chart');
  assert.notEqual(independentCharts[0],independentCharts[1],
    'pinned and nested cards must never share a Chartist DOM node');
  for(const c of [full,partial,hidden])c.dispose();
});

test('live Internet page retains keyed source cards while receiving a revised projection',async()=>{
  const fixture=syntheticInternet('working');
  const state=fixtureState(fixture);
  const page=createLiveInternetPage({state,messages:translations,onSelect:()=>{},onManage:()=>{}});
  const cards=descendants(page.node).filter(node=>node.attributes['data-source-key']);
  assert.equal(cards.length,3);
  const initial=cards.map(node=>node);
  const changed=structuredClone(fixture.resources);
  changed['internet-connection/wan'].state.availability='degraded';
  state.receive({resources:changed,selected_uplink:fixture.selectedUplink,at_ms:fixture.atMs+1000,
    connectivity_history:fixture.history,scenario_name:'regression-test',revisions:{},permissions:{},simulated:true});
  await flush();
  const after=descendants(page.node).filter(node=>node.attributes['data-source-key']);
  assert.deepEqual(after,initial,'telemetry must not replace the resource card or its controls');
  assert.match(after[0].textContent,/Online|Degraded|Offline/);
  page.dispose();
});

test('default clinic fixture contains independent recorded capacity evidence',()=>{
  const scenario=read('../../src/services/ui_mockup/scenarios/clinic-bandwidth.scenario.json');
  for(const resource of ['internet-connection/wan','internet-connection/modem-primary']){
    const tests=scenario.resources[resource].state.speed_tests;
    assert.equal(tests[0].method,'speedtest');
    assert.ok(tests[0].down_bps>0);
  }
  assert.ok(scenario.schedule.some(e=>e.kind==='environment.capacity.observe'));
});

test('shell lifecycle is keyed by a derived context, not raw transport transitions',async()=>{
  const main=readFileSync(new URL('../../src/services/ui/www-demo/app/main.js',import.meta.url),'utf8');
  const shell=readFileSync(new URL('../../src/services/ui/www-demo/app/shell.js',import.meta.url),'utf8');
  assert.match(main,/const shellContext=van\.derive\(currentContext\)/);
  assert.match(main,/const context=shellContext\.val/);
  assert.doesNotMatch(shell,/const connected\s*=\s*context==='authenticated'\s*&&/);
  const connection=van.state('connected');
  const context=van.derive(()=>['connected','reconnecting'].includes(connection.val)?'authenticated':'minimal');
  let shellUpdates=0;
  const bound=van.derive(()=>{shellUpdates++;return context.val;});
  connection.val='reconnecting';await flush();
  assert.equal(bound.val,'authenticated');
  assert.equal(shellUpdates,1,'a reconnect must not invalidate the shell');
  connection.val='loading';await flush();
  assert.equal(bound.val,'minimal');
  assert.equal(shellUpdates,2,'a genuine context transition may change the shell');
});

test('switching UI language updates retained Internet cards without remounting Chartist',async()=>{
  const {setLocale}=await import('../../src/services/ui/www-demo/app/i18n.js');
  const {createTextContext}=await import('../../src/services/ui/www-demo/app/ui-text.js');
  const manifest=read('./fixtures/compiled-shell.json');
  const chinese=read('../../src/services/ui/www-demo/model/locales/zh-Hans.json');
  const fixture=syntheticInternet('working'),state=fixtureState(fixture);
  state.toolkit=manifest.toolkit;
  state.text=createTextContext(state);
  const previous={fetch:globalThis.fetch,documentElement:document.documentElement};
  document.documentElement={lang:'en-GB',dir:'ltr',style:{}};
  globalThis.fetch=async url=>({ok:true,json:async()=>String(url).includes('zh-Hans')?chinese:translations});
  try{
    let builds=0;
    const page=van.derive(()=>{
      builds++;
      return createLiveInternetPage({state,overview:false,onSelect:()=>{}}).node;
    });
    const root=page.val;
    const card=descendants(root).find(n=>n.attributes.class?.includes('source-summary'));
    const chart=descendants(card).find(n=>n.tagName==='bbx-chart');
    assert.ok(card&&chart);
    assert.match(root.textContent,/Internet Sources/);
    await setLocale(state,'zh-Hans',{persist:false});
    await flush();
    assert.equal(page.val,root,'the parent must not rebuild for language');
    assert.equal(builds,1,'the reactive parent must not subscribe to messages');
    assert.equal(descendants(root).find(n=>n.attributes.class?.includes('source-summary')),card);
    assert.equal(descendants(card).find(n=>n.tagName==='bbx-chart'),chart);
    assert.match(root.textContent,new RegExp(chinese['internet.page_title']));
    assert.ok(root.textContent.includes(chinese['internet.card.capacity']));
  }finally{
    globalThis.fetch=previous.fetch;
    if(previous.documentElement===undefined)delete document.documentElement;
    else document.documentElement=previous.documentElement;
  }
});

test('Overview text updates on language change without recreating its hero chart',async()=>{
  const {setLocale}=await import('../../src/services/ui/www-demo/app/i18n.js');
  const {createTextContext}=await import('../../src/services/ui/www-demo/app/ui-text.js');
  const manifest=read('./fixtures/compiled-shell.json');
  const french=read('../../src/services/ui/www-demo/model/locales/fr.json');
  const fixture=syntheticInternet('working'),state=fixtureState(fixture);
  state.toolkit=manifest.toolkit;state.text=createTextContext(state);
  const previous={fetch:globalThis.fetch,documentElement:document.documentElement};
  document.documentElement={lang:'en-GB',dir:'ltr',style:{}};
  globalThis.fetch=async url=>({ok:true,json:async()=>String(url).includes('/fr.json')?french:translations});
  try{
    let builds=0;
    const page=van.derive(()=>{builds++;return createLiveInternetPage({state,overview:true}).node;});
    const root=page.val,chart=descendants(root).find(n=>n.tagName==='bbx-chart');
    assert.ok(chart);
    await setLocale(state,'fr',{persist:false});await flush();
    assert.equal(page.val,root);
    assert.equal(builds,1);
    assert.equal(descendants(root).find(n=>n.tagName==='bbx-chart'),chart);
    assert.ok(root.textContent.includes(french['nav.overview']));
  }finally{
    globalThis.fetch=previous.fetch;
    if(previous.documentElement===undefined)delete document.documentElement;
    else document.documentElement=previous.documentElement;
  }
});

test('unified and grouped presentations reuse semantic leaves, while standalone leaves own a surface',()=>{
  const f=syntheticInternet('working');
  const source=projectInternetSources(f.resources,f).uplinks.find(s=>s.media==='cellular');
  const unified=createLiveSourceCard(source,{messages:translations});
  const grouped=createLiveSourceCard(source,{messages:translations,presentation:'grouped'});
  const standalone=createLiveSourceCard(source,{messages:translations,only:'identity'});
  const surface=n=>n.attributes['data-ui-card-surface'];
  assert.equal(surface(unified.node),'independent');
  assert.equal(surface(unified.performance),'integrated');assert.equal(surface(unified.identity),'integrated');
  assert.equal(surface(grouped.node),'bare');
  assert.equal(surface(grouped.performance),'independent');assert.equal(surface(grouped.identity),'independent');
  assert.equal(surface(standalone.node),'independent');
  assert.equal(descendants(standalone.node).filter(n=>n.tagName==='bbx-chart').length,0);
  for(const card of [unified,grouped,standalone])card.dispose();
});

test('collection switches layouts across 32 connections without replacing resource cards or chart elements',async()=>{
  const f=syntheticInternet('working');
  const wan=f.resources['internet-connection/wan'];
  const other=Object.keys(f.resources).filter(k=>k.startsWith('internet-connection/'));
  for(let i=other.length;i<32;i++){
    f.resources['internet-connection/extra-'+i]=structuredClone(wan);
    f.resources['internet-connection/extra-'+i].identity={name:'Extra '+i,id:'extra-'+i};
  }
  const state=fixtureState(f),page=createLiveInternetPage({state,onSelect:()=>{},onManage:()=>{}});
  const host=page.collection.host,children=[...host.children];
  const plots=children.map(n=>descendants(n).find(c=>c.tagName==='bbx-chart'));
  assert.equal(children.length,32);assert.equal(new Set(plots).size,32);
  assert.match(host.attributes.style,/--ui-collection-peek:72px/);
  assert.ok(descendants(children[0]).some(n=>n.attributes.style?.includes('--ui-composition-gap:var(--ui-space-section,24px)')));
  for(const [mode,layout] of [['browse','horizontal-scroll'],['inspect','list'],['browse','horizontal-scroll']]){
    page.collection.setMode(mode);await flush();
    assert.equal(host.attributes['data-ui-collection-layout'],layout);
    assert.deepEqual(host.children,children);
    assert.deepEqual(children.map(n=>descendants(n).find(c=>c.tagName==='bbx-chart')),plots);
  }
  page.dispose();
});

test('a deeply nested source can reuse the same leaf definition as separate live instances',async()=>{
  const original=read('./fixtures/internet-source-card.json');
  const edited=structuredClone(original),defs=edited.composition.definitions;
  defs.inner={...structuredClone(defs.source),surface:'auto',heading:'auto',children:[
    {ref:'performance',heading:'hidden',surface:'auto'},
    {ref:'identity',heading:'partial',surface:'separated'}]};
  defs.middle={...structuredClone(defs.source),surface:'auto',heading:'auto',children:[
    {ref:'inner',heading:'hidden',surface:'auto'},
    {ref:'performance',heading:'full',surface:'independent'}]};
  defs.source.children=[{ref:'middle',heading:'hidden',surface:'auto'}];
  configureSourceCard(edited);
  let card;
  try{
    const f=syntheticInternet('working');
    const s=projectInternetSources(f.resources,f).uplinks.find(x=>x.media==='cellular');
    card=createLiveSourceCard(s,{messages:translations});
    const nodes=descendants(card.node),charts=nodes.filter(n=>n.tagName==='bbx-chart');
    assert.equal(charts.length,2);assert.notEqual(charts[0],charts[1]);
    assert.equal(nodes.filter(n=>n.attributes['data-ui-card-surface']==='independent').length,2);
    assert.equal(nodes.filter(n=>n.attributes.class?.includes('ui-card-composition-group')).length,2);
    const changed=structuredClone(s);changed.measurements.downBps=1000000;card.update(changed);await flush();
    assert.deepEqual(descendants(card.node).filter(n=>n.tagName==='bbx-chart'),charts);
  }finally{card?.dispose();configureSourceCard(original);}
});


test('compact collection rows use two metric sparklines and retain identity and explicit sort across telemetry',async()=>{
  const {createInternetSourceCollection}=await import('../../src/services/ui/www-demo/app/internet-source-collection.js');
  const f=syntheticInternet('working'),sources=projectInternetSources(f.resources,f).uplinks;
  const collection=createInternetSourceCollection(sources,{messages:translations,onOpen:()=>{}});
  try{
    assert.equal(collection.body.children.length,0,'list allocated lazily');
    collection.setMode('inspect');await flush();
    assert.equal(collection.body.children.length,sources.length);
    const rowKey=n=>n.attributes['data-source-key'];
    assert.ok(collection.body.children.every(n=>descendants(n).filter(c=>c.tagName==='bbx-chart').length===2));
    for(const row of collection.body.children){
      for(const id of ['capacity','usage']){
        const cell=descendants(row).find(n=>n.attributes['data-column']===id);
        assert.ok(cell&&descendants(cell).filter(n=>n.tagName==='bbx-chart').length===1);
      }
    }
    const cellular=collection.body.children.find(n=>rowKey(n).endsWith('/modem-primary'));
    const wired=collection.body.children.find(n=>rowKey(n).endsWith('/wan'));
    const cell=(row,id)=>descendants(row).find(n=>n.attributes['data-column']===id).textContent;
    assert.match(cell(cellular,'modem-state'),/Connected/);
    assert.match(cell(cellular,'access-tech'),/LTE/);
    assert.match(cell(cellular,'signal'),/Good/);
    assert.match(cell(cellular,'subscription'),/Provider A/);
    assert.match(cell(cellular,'subscription'),/SIM · Slot/);
    assert.match(cell(wired,'signal'),/Not applicable/);
    assert.throws(()=>collection.setMode('compare'),/unknown collection mode/);
    collection.sortBy('capacity');await flush();
    const initialOrder=[...collection.body.children];
    const capacity=key=>sources.find(s=>s.key===key).measurements.capacityDownBps;
    const measured=initialOrder.map(rowKey).map(capacity).filter(v=>v!==null);
    assert.deepEqual(measured,[...measured].sort((a,b)=>a-b));
    const changed=structuredClone(sources);
    changed.forEach((s,i)=>{s.measurements.capacityDownBps=(changed.length-i)*100000000;});
    collection.update(changed);await flush();
    assert.deepEqual(collection.body.children,initialOrder,'telemetry must not move the sorted rows');
    collection.setMode('browse');collection.setMode('inspect');await flush();
    assert.deepEqual(collection.body.children,initialOrder,'returning to List retains row identity');
    const removed=changed[0].key;collection.update(changed.slice(1));await flush();
    assert.ok(collection.body.children.every(n=>rowKey(n)!==removed));
    assert.ok(collection.host.children.every(n=>rowKey(n)!==removed));
    collection.sortBy('capacity');await flush();
    const values=collection.body.children.map(rowKey).map(k=>changed.find(s=>s.key===k).measurements.capacityDownBps);
    assert.deepEqual(values,[...values].sort((a,b)=>b-a));
  }finally{collection.dispose();}
});

test('rail navigation uses physical edges and logical steps in both writing directions',async()=>{
  const {railEdges,stepRail}=await import('../../src/services/ui/www-demo/app/ui-card-composition.js');
  const box=(left,right)=>({getBoundingClientRect:()=>({left,right})});
  const moves=[];
  const host={clientWidth:300,getBoundingClientRect:()=>({left:0,right:300}),
    children:[box(4,230),box(246,472)],closest:()=>({dir:'ltr'}),scrollBy:options=>moves.push(options.left)};
  assert.deepEqual(railEdges(host),{previous:false,next:true});stepRail(host,1);
  host.children=[box(70,296),box(-172,54)];host.closest=()=>({dir:'rtl'});
  assert.deepEqual(railEdges(host),{previous:false,next:true});stepRail(host,1);
  host.children=[box(242,468),box(0,226)];
  assert.deepEqual(railEdges(host),{previous:true,next:false});stepRail(host,-1);
  assert.deepEqual(moves,[240,-240,240]);
});

// Mount through the same VanJS binding used by shell.mainContent, rather
// than calling createLiveInternetPage outside dependency collection. This
// catches accidental reads of VanX fields during route construction.
for(const overview of [false,true])test(`${overview?'Overview':'Internet'} route binding survives telemetry, preserving controls and charts`,async()=>{
  const fixture=syntheticInternet('working'),state=fixtureState(fixture);
  const host=new Node('main');
  let page,builds=0;
  van.add(host,()=>{
    builds++;
    page?.dispose();
    page=createLiveInternetPage({state,overview,onSelect:()=>{},onManage:()=>{}});
    return page.node;
  });
  const root=page.node,hero=descendants(root).find(n=>n.tagName==='bbx-chart');
  const collection=page.collection;
  const originalCards=collection?[...collection.host.children]:[];
  const controls=descendants(root).find(n=>n.attributes.class==='ui-card-collection-controls');
  if(collection)collection.setMode('inspect');
  await flush();
  for(let i=1;i<=4;i++){
    const at=fixture.atMs+i*1000;
    const history=structuredClone(fixture.history);
    history.push({...structuredClone(history.at(-1)),at_ms:at,down_bps:20000000+i*1000000});
    history.at(-1).uplinks['internet-connection/wan'].down_bps=20000000+i*1000000;
    const next=structuredClone(fixture.resources);
    next['product/demo'].state.health=i%2?'degraded':'healthy';
    state.receive({resources:next,selected_uplink:fixture.selectedUplink,at_ms:at,
      connectivity_history:history,scenario_name:'regression-test',revisions:{},permissions:{},simulated:true});
    await flush();
    assert.equal(builds,1,'telemetry must not rebuild the enclosing route binding');
    assert.equal(page.node,root);
    assert.equal(descendants(root).find(n=>n.tagName==='bbx-chart'),hero);
    if(collection){
      assert.equal(page.collection,collection);
      assert.equal(collection.mode.rawVal,'inspect','List selection must survive live snapshots');
      assert.equal(descendants(root).find(n=>n.attributes.class==='ui-card-collection-controls'),controls);
      assert.deepEqual([...collection.host.children],originalCards);
    }
  }
  if(collection){
    assert.match(root.textContent,/24\.0 Mbit\/s/,'retaining the route must not freeze telemetry');
    collection.setMode('browse');await flush();
    assert.equal(collection.mode.rawVal,'browse');
  }
  page.dispose();
});
