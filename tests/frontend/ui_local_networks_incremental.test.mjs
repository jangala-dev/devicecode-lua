import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';

// Minimal DOM used by the other no-build renderer tests. The reactive VanJS
// bindings must have connected nodes so they can update in place.
class Node {
  constructor(tag='div'){
    this.tag=tag;this.nodeType=1;this.isConnected=true;this.attributes={};this.children=[];this.listeners={};
  }
  append(...children){
    for(const child of children.flat(Infinity)){
      if(child===null||child===undefined||child===false)continue;
      this.children.push(typeof child==='string'||typeof child==='number'?new TextNode(child):child);
    }
  }
  setAttribute(name,value){this.attributes[name]=String(value);}
  removeAttribute(name){delete this.attributes[name];}
  addEventListener(type,listener){this.listeners[type]=listener;}
  removeEventListener(type){delete this.listeners[type];}
  dispatchChange(){this.listeners.change?.({target:{checked:true,value:this.attributes.value}});}
  replaceWith(replacement){this.replacedWith=replacement;}
  remove(){this.removed=true;}
  get textContent(){return this.children.map(child=>child?.textContent??'').join('');}
}
class TextNode {
  constructor(value){this.nodeType=3;this.isConnected=true;this.textContent=String(value);}
  replaceWith(replacement){this.replacedWith=replacement;this.textContent=replacement?.textContent??'';}
  remove(){this.removed=true;}
}
globalThis.document={createElement:tag=>new Node(tag),createElementNS:(ns,tag)=>new Node(tag)};
globalThis.Text=TextNode;

const [{default:van},{createState},{renderRegion},{validateManifest}]=await Promise.all([
  import('../../src/services/ui/www-demo/vendor/van-1.6.2.min.js'),
  import('../../src/services/ui/www-demo/app/state.js'),
  import('../../src/services/ui/www-demo/app/views.js'),
  import('../../src/services/ui/www-demo/app/bandwidth-model.js'),
]);
const load=relative=>JSON.parse(readFileSync(new URL(relative,import.meta.url),'utf8'));
const compiled=load('fixtures/compiled-shell.json');
const ui=load('../../src/services/ui/www-demo/model/bandwidth.ui.json');
const catalogue=load('../../src/services/ui/www-demo/model/resources.json');
const scenario=load('../../src/services/ui_mockup/scenarios/clinic-bandwidth.scenario.json');
const region=id=>ui.compositions.find(c=>c.id==='bandwidth-workspace').regions.find(r=>r.id===id);
const flush=()=>new Promise(resolve=>setTimeout(resolve,12));
function findAll(root,predicate){
  const result=[];
  function visit(node){if(!node||node.nodeType!==1)return;
    if(predicate(node))result.push(node);
    for(const child of node.children)visit(child);
  }
  visit(root);return result;
}

function fixture(){
  const state=createState({},'local-network/jan');
  state.bandwidthBundle=validateManifest(compiled.network_bandwidth);
  state.toolkit=compiled.toolkit;
  state.bandwidthRelated={eligibleUpstreams:[]};
  state.space.val='wide';
  const resources=structuredClone(scenario.resources);
  const update=(seq,scenarioName='clinic-bandwidth')=>state.receive({
    resources,revisions:{},permissions:{'local-network/jan':{bandwidth_manage:true}},
    scenario_name:scenarioName,actors:['admin'],actor:'admin',at_ms:seq*160,simulated:true,
  });
  update(0);
  return {state,resources,update};
}

test('live telemetry does not reconstruct Local Networks network choices or editor',async()=>{
  const {state,resources,update}=fixture();
  let builds=0;
  // The same structural subscriptions used by main.js. All other reads must
  // be confined to reactive leaves, not this route-level render function.
  const page=van.derive(()=>{
    state.networkStructure.val;state.selected.val;state.detail.val;state.locale.val;
    builds++;
    // This actually constructs the four Local Networks regions as the route
    // does, rather than testing only an empty parent function.
    return van.tags.div({class:'local-network-test-page'},
      ...['network-picker','editor','context','comparison'].map(id=>
        renderRegion(ui,region(id),state,catalogue)));
  });
  const [picker,editor,context,comparison]=page.rawVal.children;
  const choice=picker.children.find(child=>child.tag==='ul')?.children[0]?.children[0];
  assert.ok(choice,'a native network choice is present');
  assert.equal(editor.tag,'section');
  assert.equal(builds,1);
  const originalEditor=editor;
  for(let n=1;n<=12;n++){
    resources['local-network/jan'].state.connected_clients=10+n;
    resources['local-network/jan'].state.internet_access=n%2?'available':'unavailable';
    update(n);
    await flush();
    assert.equal(builds,1,`telemetry update ${n} reconstructed the route`);
    assert.equal(page.rawVal.children[1],originalEditor);
    assert.equal(choice.tag,'button');
  }
  const presetRadios=findAll(editor,node=>node.tag==='input'&&
    node.attributes.type==='radio'&&String(node.attributes.name||'').includes('preset'));
  assert.ok(presetRadios.length>=2,'native preset radios are present');
  const previousPolicy=state.bandwidthDraft.rawVal.policy;
  const chosen=presetRadios.find(node=>node.attributes.value!==previousPolicy.preset_id);
  assert.ok(chosen,'an unselected preset is available');
  chosen.dispatchChange();
  await flush();
  assert.notDeepEqual(state.bandwidthDraft.rawVal.policy,previousPolicy,
    'a single change event updates the policy draft');
  assert.equal(builds,1,'editing a bandwidth option must not reconstruct the page');
  assert.equal(page.rawVal.children[1],editor,'the input remains within the same mounted editor');
  assert.equal(context.tag,'section');
  assert.equal(comparison.tag,'section');
  assert.equal(page.rawVal?.tag,'div');
});

test('structural changes invalidate route once; identical snapshots do not reset permission state',async()=>{
  const {state,resources,update}=fixture();
  const permissionIdentity=state.permissions.rawVal;
  update(1);
  assert.equal(state.permissions.rawVal,permissionIdentity,'unchanged permissions retain their state identity');
  const before=state.networkStructure.rawVal;
  resources['local-network/another']={identity:{name:'Another'},state:{health:'healthy'}};
  update(2);
  assert.notEqual(state.networkStructure.rawVal,before);
  state.selected.val='local-network/another';
  assert.equal(state.selected.rawVal,'local-network/another');
  update(3,'another-scenario');
  assert.match(state.networkStructure.rawVal,/another-scenario/);
});

test('no snapshot dependency remains in network route construction',()=>{
  const main=readFileSync(new URL('../../src/services/ui/www-demo/app/main.js',import.meta.url),'utf8');
  const views=readFileSync(new URL('../../src/services/ui/www-demo/app/views.js',import.meta.url),'utf8');
  const mainBody=main.slice(main.indexOf('function renderMain()'),main.indexOf("const root=document.getElementById('app')"));
  assert.doesNotMatch(mainBody,/networkItems\(state\.resources\.val\)/);
  assert.doesNotMatch(views,/networkItems\(state\.resources\.val\)/);
  assert.doesNotMatch(views,/policyFacts\(state,state\.bandwidthDraft\?\.val\?\.policy\)/);
  assert.match(views,/state\.resourceGraph\[network\.key\]/);
});

test('changing language updates bandwidth labels without replacing native policy controls',async()=>{
  const {createTextContext}=await import('../../src/services/ui/www-demo/app/ui-text.js');
  const {state}=fixture();
  const chinese=load('../../src/services/ui/www-demo/model/locales/zh-Hans.json');
  const english=load('../../src/services/ui/www-demo/model/locales/en-GB.json');
  state.messages.val=english;
  state.text=createTextContext(state);
  const editor=renderRegion(ui,region('editor'),state,catalogue);
  const inputs=findAll(editor,node=>node.tag==='input');
  const firstRadio=inputs.find(n=>n.attributes.type==='radio');
  assert.ok(firstRadio);
  assert.match(editor.textContent,/Bandwidth/);
  state.messages.val=chinese;
  state.locale.val='zh-Hans';
  await flush();
  assert.ok(findAll(editor,node=>node===firstRadio).includes(firstRadio),
    'a translation change cannot detach the preset radio');
  assert.equal(findAll(editor,node=>node===firstRadio)[0],firstRadio);
  assert.match(editor.textContent,/带宽|速率|下载/);
  assert.equal(state.bandwidthDraft.val.policy.download.sustained_bps,500000);
});
