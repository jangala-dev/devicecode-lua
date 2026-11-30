import test from 'node:test';
import assert from 'node:assert/strict';
import {configureChartCatalogue} from '../../src/services/ui/www-demo/app/chart-catalogue.js';
import {configureSourceCard} from '../../src/services/ui/www-demo/app/internet-source-card-catalogue.js';
import {readFileSync} from 'node:fs';
configureChartCatalogue(JSON.parse(readFileSync(new URL('./fixtures/charts.json',import.meta.url),'utf8')));
const english=JSON.parse(readFileSync(new URL('../../src/services/ui/www-demo/model/locales/en-GB.json',import.meta.url),'utf8'));
configureSourceCard(JSON.parse(readFileSync(new URL('./fixtures/internet-source-card.json',import.meta.url),'utf8')));

// The project's no-build VanJS renderer can be exercised in Node without
// bringing in a browser or an additional DOM dependency. Element construction
// is enough to catch undeclared tag helpers and render-time exceptions.
class TestElement {
  constructor(tag,namespace=null) {
    this.tag=tag;
    this.namespace=namespace;
    this.nodeType=1;
    this.isConnected=true;
    this.children=[];
    this.attributes={};
  }
  append(...children) {
    for (const child of children) {
      if (child===null || child===undefined || child===false) continue;
      if (Array.isArray(child)) this.append(...child);
      else this.children.push(typeof child==='string'||typeof child==='number'?new TestText(String(child)):child);
    }
  }
  replaceChildren(...nodes) {this.children=[];this.append(...nodes);}
  setAttribute(key,value) {this.attributes[key]=String(value);}
  removeAttribute(key) {delete this.attributes[key];}
  addEventListener() {}
  removeEventListener() {}
  get textContent(){return this.children.map(child=>child?.textContent??'').join('');}
}
class TestText {
  constructor(value){this.nodeType=3;this.isConnected=true;this.textContent=String(value);}
}
globalThis.Text=TestText;
globalThis.document={
  createElement:(tag)=>new TestElement(tag),
  createElementNS:(ns,tag)=>new TestElement(tag,ns),
};

const [{renderInternetSources,renderOverview},{syntheticInternet}]=await Promise.all([
  import('../../src/services/ui/www-demo/app/product-views.js'),
  import('../../src/services/ui/www-demo/app/workbench-fixtures.js'),
]);
const {renderUplinkSummary}=await import('../../src/services/ui/www-demo/app/information.js');
const {projectInternetSources}=await import('../../src/services/ui/www-demo/app/internet-model.js');
function previewState(fixture){
  return {
    resources:{val:fixture.resources},
    simulation:{val:{selected_uplink:fixture.selectedUplink,at_ms:fixture.atMs,
      simulated:true,connectivity_history:fixture.history}},
    messages:{val:english},
    permissions:{val:{'internet-routing-policy/default':{routing_manage:true}}},
    routingDraft:{val:{routing:fixture.resources['internet-routing-policy/default'].effective.routing,
      dirty:false}},
    routingBusy:{val:false},routingError:{val:''},routingNotice:{val:''},
  };
}
function renderInternet(fixture,focus=null){
  return renderInternetSources({state:previewState(fixture),focus,
    onSelect:()=>{},onBack:()=>{},onManage:()=>{},onPolicyChange:()=>{},
    onApplyPolicy:()=>{},onDiscardPolicy:()=>{},detail:'normal'});
}

test('Internet Sources renders real subscription entries and charts, not a blank page',()=>{
  const view=renderInternet(syntheticInternet('working'));
  assert.equal(view.tag,'section');
  assert.match(view.textContent,/Internet Sources/);
  assert.match(view.textContent,/Current connections/);
  assert.match(view.textContent,/Remembered mobile subscriptions/);
  assert.match(view.textContent,/Example SIM/);
  assert.match(view.textContent,/Example eSIM/);
  assert.match(view.textContent,/Multi-WAN connectivity policy/);
});
test('Internet connectivity hero has no availability heatmap; traffic chart remains',()=>{
  const view=renderInternet(syntheticInternet('working'));
  const all=[];
  function visit(node){
    if(!node || node.nodeType!==1)return;
    all.push(node);
    for(const child of node.children)visit(child);
  }
  visit(view);
  const classes=all.map(n=>n.attributes.class||'');
  assert.ok(classes.some(c=>c.split(' ').includes('internet-hero')));
  assert.ok(classes.some(c=>c.split(' ').includes('internet-chart')));
  assert.ok(!classes.some(c=>/internet-heat(map|-row|-cell|-cells|-label)/.test(c)));
  assert.doesNotMatch(view.textContent,/Sampled connection availability|Read connection observations/);
});
test('Internet Sources handles missing subscriptions and unknown observations',()=>{
  const fixture=syntheticInternet('unknown');
  for(const key of Object.keys(fixture.resources)) if(key.startsWith('mobile-subscription/'))delete fixture.resources[key];
  const view=renderInternet(fixture);
  assert.match(view.textContent,/No subscription data/);
  assert.match(view.textContent,/Current connections/);
});
test('connection summary keeps the signal metric single-line friendly and short',()=>{
  const fixture=syntheticInternet('working');
  const model=projectInternetSources(fixture.resources,fixture);
  const mobile=model.uplinks.find(item=>item.media==='cellular');
  const messages=JSON.parse(readFileSync(new URL('../../src/services/ui/www-demo/model/locales/en-GB.json',import.meta.url),'utf8'));
  const card=renderUplinkSummary(mobile,{messages});
  assert.match(card.textContent,/Mobile Primary/);
  assert.match(card.textContent,/Capacity/);
  assert.match(card.textContent,/Usage/);
  assert.doesNotMatch(card.textContent,/DownloadUpload/);
  const all=[];
  const visit=node=>{if(node?.nodeType!==1)return;all.push(node);node.children?.forEach(visit);};
  visit(card);
  assert.equal(all.filter(el=>el.tag==='bbx-chart').length,1,
    'capacity and usage must share one Chartist axis');
  assert.equal(all.filter(el=>(el.attributes.class||'').includes('source-performance-card')).length,1);
  assert.equal(all.filter(el=>(el.attributes.class||'').includes('source-identity-card')).length,1);
  assert.equal(all.filter(el=>(el.attributes.class||'').split(' ').includes('source-signal-bar')).length,4,
    'four signal bars form the middle cellular module');
  assert.doesNotMatch(card.textContent,/Current upload/);
  const renderer=readFileSync(new URL('../../src/services/ui/www-demo/app/live-source-card.js',import.meta.url),'utf8');
  assert.match(renderer,/sourceInfo\(src\(\),'access-tech',tr\)/,
    'reactive access-technology icon must read the current source, not its accessor function');
  assert.match(renderer,/sourceIdentityFact\(src\(\),field,template,messages\)/);
});
test('Overview, uplink workspace and routing policy workspace render through shared components',()=>{
  const fixture=syntheticInternet('working');
  const state=previewState(fixture);
  const overview=renderOverview({state,onSelect:()=>{},onSeeAll:()=>{}});
  assert.match(overview.textContent,/Internet Sources/);
  assert.match(renderInternet(fixture,'modem-primary').textContent,/Mobile Primary/);
  assert.match(renderInternet(fixture,'policy').textContent,/Manage internet routing/);
});

test('the shared shell presents a visible error instead of a blank main view when rendering fails',async()=>{
  const [{renderAppShell},{readFileSync}]=await Promise.all([
    import('../../src/services/ui/www-demo/app/shell.js'),import('node:fs'),
  ]);
  const manifest=JSON.parse(readFileSync(new URL('./fixtures/compiled-shell.json',import.meta.url),'utf8'));
  const prior=console.error;
  let reported='';
  console.error=(...args)=>{reported=args.join(' ');};
  try{
    const shell=renderAppShell({manifest,context:'authenticated',route:{val:'internet'},
      onRoute:()=>{},state:{connection:{val:'connected'},mode:{val:'manage'}},
      language:{val:'en-GB'},detail:{val:'standard'},onLanguage:()=>{},onDetail:()=>{},
      onLogout:()=>{},onSignIn:()=>{},mainContent:()=>{throw Error('render-test-exception');},
      presenting:{val:false},translate:k=>english[k]??k,productName:'Big Box · Devicecode'});
    assert.match(shell.textContent,/This view could not be displayed/);
    assert.match(shell.textContent,/Reload view/);
    assert.match(reported,/Devicecode view rendering failed/);
  } finally {console.error=prior;}
});


test('product status views do not repeat simulation disclaimers',()=>{
  const fixture=syntheticInternet('working');
  for(const view of [renderInternet(fixture),renderInternet(fixture,'wan'),renderOverview({state:previewState(fixture)})]){
    for(const key of ['internet.simulated','overview.simulated','internet.hero_simulation','ui.demo']){
      const notice=english[key];if(notice)assert.ok(!view.textContent.includes(notice),key+' repeated in product view');
    }
  }
});
