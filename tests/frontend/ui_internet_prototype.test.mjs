import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {projectInternetSources,projectConnectivityHistory,projectPolicyImpact,routingDraft} from '../../src/services/ui/www-demo/app/internet-model.js';
import {updateRoutingDraft,routingDraftValid} from '../../src/services/ui/www-demo/app/internet-policy-view.js';
import {syntheticInternet} from '../../src/services/ui/www-demo/app/workbench-fixtures.js';
const read=p=>readFileSync(new URL(`../../${p}`,import.meta.url),'utf8');
const modelFor=(name='working')=>{const s=syntheticInternet(name);return projectInternetSources(s.resources,s);};

test('overview and Internet Sources derive their condition from the same Product State, not from a count of usable backups',()=>{
  const s=syntheticInternet('working');
  s.resources['product/demo'].state.internet='unavailable';
  const model=projectInternetSources(s.resources,s);
  assert.equal(model.summary.internet,'unavailable');
  assert.equal(model.summary.usable,2);
  assert.equal(model.summary.inUse,1);
  assert.equal(model.summary.downBps,14e6);
});

test('history projection only accepts bounded, named, observed fields and does not create traffic readings',()=>{
  const s=syntheticInternet('working');
  const bad=[{at_ms:0,uplinks:{'internet-connection/wan':{availability:'available',in_use:true,down_bps:-3,up_bps:12},
    'mobile-subscription/secret':{imsi:'987654321'}}},
    {at_ms:20,down_bps:1000,up_bps:2000,uplinks:{'internet-connection/wan':{availability:'unknown',in_use:null}}},
    {at_ms:10,down_bps:44444,uplinks:{}}];
  const h=projectConnectivityHistory(bad,s.resources);
  assert.equal(h.length,2);
  assert.equal(h[0].uplinks['internet-connection/wan'].downBps,null);
  assert.equal(h[0].uplinks['internet-connection/wan'].upBps,12);
  assert.equal(h[1].uplinks['internet-connection/wan'].availability,'unknown');
  assert.equal(JSON.stringify(h).includes('987654321'),false);
  assert.equal(projectInternetSources(s.resources,{history:[]}).summary.downBps,null);
});

test('the resource card has independent operational use, eligibility, access and radio-signal evidence',()=>{
  const m=modelFor();
  const mobile=m.uplinks.find(s=>s.id==='modem-primary');
  assert.equal(mobile.availability,'available');
  assert.equal(mobile.routing.selected,false);
  assert.equal(mobile.routing.eligible,true);
  assert.equal(mobile.measurements.downBps,0);
  assert.equal(mobile.measurements.signalRsrpDbm,-92);
  assert.equal(mobile.connection.registered,true);
  assert.equal(mobile.connection.internetReachable,true);
});

test('remembered subscriptions remain visible independently of whether a modem is carrying traffic',()=>{
  const m=modelFor();
  assert.equal(m.subscriptions.length,2);
  assert.ok(m.subscriptions.some(s=>s.kind==='esim-profile'&&s.enabled===false));
  const s=syntheticInternet();
  s.resources['mobile-subscription/spare']={identity:{name:'Spare SIM',kind:'physical'},state:{available:true},history:[]};
  const extended=projectInternetSources(s.resources,s);
  assert.ok(extended.subscriptions.some(x=>x.name==='Spare SIM'&&x.uplink===null));
});

test('routing changes are draft-only until submitted; model and requested policy remain unchanged',()=>{
  const m=modelFor();
  const original=routingDraft(m.policy.routing);
  let draft=updateRoutingDraft(original,{promote:'internet-connection/modem-primary'});
  draft=updateRoutingDraft(draft,{eligible:{key:'internet-connection/wan',value:false}});
  assert.equal(routingDraftValid(draft,m),true);
  assert.equal(draft.priority[0],'internet-connection/modem-primary');
  assert.equal(draft.eligibility['internet-connection/wan'],false);
  assert.equal(original.priority[0],'internet-connection/wan');
  assert.equal(original.eligibility['internet-connection/wan'],true);
  assert.equal(projectPolicyImpact(m,draft).candidate,'internet-connection/modem-primary');
});

test('no eligible path is an invalid draft, even when the controls are individually well formed',()=>{
  const m=modelFor();
  let d=routingDraft(m.policy.routing);
  for(const s of m.uplinks)d=updateRoutingDraft(d,{eligible:{key:s.key,value:false}});
  assert.equal(routingDraftValid(d,m),false);
  assert.equal(projectPolicyImpact(m,d).candidate,null);
});

test('the same summary, chart and policy workspace are imported into Product views and workbench',()=>{
  const ui=read('src/services/ui/www-demo/app/product-views.js');
  const workshop=read('src/services/ui/www-demo/app/workbench.js');
  for(const name of ['renderInternetHero','createInternetSourceCollection','renderUplinkWorkspace','renderRoutingPolicyWorkspace']){
    assert.match(ui,new RegExp(name));assert.match(workshop,new RegExp(name));
  }
  assert.match(read('src/services/ui/www-demo/app/main.js'),/live\.submitRouting/);
  assert.match(read('src/services/ui/www-demo/app/bbx-chart.js'),/aria-label/);
});

test('responsive policy editor is container-led, native and independent of the bandwidth workshop',()=>{
  const css=read('src/services/ui/www-demo/app/workbench.css');
  const editor=read('src/services/ui/www-demo/app/internet-policy-view.js');
  assert.match(css,/\.internet-policy-workspace\{[^}]*container-type:inline-size/);
  assert.match(css,/@container \(max-width:780px\)/);
  assert.match(editor,/fieldset\(\{disabled:!canEdit\|\|submitting/);
  assert.doesNotMatch(editor,/window\.innerWidth/);
});

test('uplink metric values are clipped on one line instead of reflowing the card',()=>{
  const css=read('src/services/ui/www-demo/app/workbench.css');
  assert.match(css,/\.internet-uplink-metrics dd\{[^}]*white-space:nowrap/);
  assert.match(css,/\.internet-uplink-metrics dd\{[^}]*font-variant-numeric:tabular-nums/);
  assert.match(css,/@supports \(\(-webkit-mask-image:linear-gradient\(90deg,#000,#000\)\) or \(mask-image:linear-gradient\(90deg,#000,#000\)\)\)/);
});
