import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {workbenchPanel,workbenchPath,destinationAt,uplinkPath,uplinkAt} from '../../src/services/ui/www-demo/app/router.js';
import {validateFacets,networkGlance} from '../../src/services/ui/www-demo/app/facets.js';
import {syntheticInternet} from '../../src/services/ui/www-demo/app/workbench-fixtures.js';
import {projectInternetSources,internetWorkspace} from '../../src/services/ui/www-demo/app/internet-model.js';
import {initialBandwidthDraft,canonicalIntent} from '../../src/services/ui/www-demo/app/bandwidth-session.js';
import {validateManifest} from '../../src/services/ui/www-demo/app/bandwidth-model.js';
const root=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'../../src/services/ui/www-demo');
const compiled=JSON.parse(readFileSync(path.join(root,'../../../../tests/frontend/fixtures/compiled-shell.json'),'utf8'));
const bandwidth=validateManifest(compiled.network_bandwidth);
const FACET=(id,resource,visual,headline,info,control,related,facts,sections)=>({
  resource,label:id,information:info,control,related,
  glance:{visual,headline,facts},workspace:{sections},
});
const facets={schema:'devicecode.ui.resource-facets/2',facets:{
  'internet.uplink.connectivity':FACET('Connectivity','internet-connection','connection-flow','availability',
    ['state.availability'],['internet.uplink.diagnose'],['device'],['state.availability'],['connection','evidence']),
  'internet.uplink.routing':FACET('Routing','internet-connection','connection-flow','routing',
    ['routing.selected'],['routing.eligible'],['internet-routing-policy'],['routing.selected'],['routing']),
  'internet.uplink.subscription':FACET('Subscription','internet-connection','subscription-status','subscription',
    ['subscription.name'],['mobile-subscription.select'],['mobile-subscription'],['subscription.name'],['mobile-service']),
  'local-network.bandwidth':FACET('Bandwidth','local-network','capacity-gauge','bandwidth',
    ['state.reconciliation'],['intent.bandwidth'],['internet-connection'],['state.reconciliation'],['evidence']),
}};
test('one router supports focused uplink routes, back/forward and the workbench',()=>{
  assert.equal(workbenchPanel('/dev/workbench/bandwidth'),'bandwidth');
  assert.equal(workbenchPanel('/overview'),null);
  assert.equal(workbenchPath('resources'),'/dev/workbench/resources');
  assert.throws(()=>workbenchPath('../x'),/Unknown/);
  assert.equal(destinationAt(compiled,'/networks'),'local-networks');
  assert.equal(uplinkPath('modem-primary'),'/internet/modem-primary');
  assert.equal(uplinkAt('/internet/modem-primary'),'modem-primary');
  assert.equal(uplinkAt('/internet'),null);
  assert.equal(uplinkAt('/internet/%2e%2e'),null);
  assert.throws(()=>uplinkPath('../private'),/Invalid uplink/);
});
test('facet contract is finite, its glance facts are declared information',()=>{
  const found=validateFacets(facets);
  assert.equal(found['internet.uplink.routing'].glance.visual,'connection-flow');
  const unsafe=structuredClone(facets);unsafe.facets['local-network.bandwidth'].glance.visual='custom-css';
  assert.throws(()=>validateFacets(unsafe),/Invalid facet/);
  unsafe.facets['local-network.bandwidth'].glance.visual='capacity-gauge';
  unsafe.facets['local-network.bandwidth'].glance.facts=['state.undeclared'];
  assert.throws(()=>validateFacets(unsafe),/Invalid facet/);
  assert.equal(networkGlance({identity:{id:'jan',name:'Jangala'},state:{health:'healthy'}}).clients,null);
});
test('mocked Internet Sources project one semantic graph with separate selection and observation',()=>{
  const fixture=syntheticInternet('working');
  const model=projectInternetSources(fixture.resources,fixture);
  assert.equal(model.summary.total,3);
  assert.equal(model.summary.usable,2);
  assert.equal(model.selected.id,'wan');
  assert.equal(model.selected.routing.selected,true);
  assert.equal(model.selected.routing.carryingTraffic,true,'observed traffic, not route selection, establishes use');
  assert.equal(internetWorkspace(model,'modem-primary').connection.internetReachable,true);
  assert.equal(internetWorkspace(model,'modem-secondary').availability,'unavailable');
  assert.equal(internetWorkspace(model,'modem-secondary').equipment.status,'available');
  assert.equal(internetWorkspace(model,'modem-secondary').subscription.enabled,false);
});
test('canonical bandwidth has one draft shape and rejects obsolete records',()=>{
  const policy=JSON.parse(readFileSync(path.join(root,'../../../../docs/specs/ui-model/v1/examples/clinic-bandwidth.scenario.json'),'utf8'))
    .resources['local-network/jan'].intent.bandwidth;
  const draft=initialBandwidthDraft(bandwidth,{intent:{bandwidth:policy}});
  assert.equal(draft.policy.schema,'devicecode.network.bandwidth-policy/3');
  assert.deepEqual(canonicalIntent(bandwidth,draft),policy);
  const out=canonicalIntent(bandwidth,draft);out.download.sustained_bps=123;
  assert.equal(draft.policy.download.sustained_bps,500000);
  assert.throws(()=>initialBandwidthDraft(bandwidth,{intent:{bandwidth:{scope:'per-host'}}}),/canonical bandwidth policy/);
});
test('workbench and product use shared information views and the canonical bandwidth editor',()=>{
  const sources={
    main:readFileSync(path.join(root,'app/main.js'),'utf8'),
    workbench:readFileSync(path.join(root,'app/workbench.js'),'utf8'),
    product:readFileSync(path.join(root,'app/product-views.js'),'utf8'),
    views:readFileSync(path.join(root,'app/views.js'),'utf8'),
    workshop:readFileSync(path.join(root,'app/bandwidth-workshop.js'),'utf8'),
    runtime:readFileSync(path.join(root,'../../ui_mockup/runtime.lua'),'utf8'),
    controller:readFileSync(path.join(root,'../../ui_mockup/controller.lua'),'utf8'),
  };
  assert.match(sources.main,/renderWorkbench/);
  for(const source of [sources.product,sources.workbench]){
    assert.match(source,/projectInternetSources/);
    assert.match(source,/renderConnectionFlow/);
    assert.match(source,/renderUplinkWorkspace/);
  }
  assert.match(sources.workshop,/renderBandwidthEditor/);
  assert.match(sources.views,/renderBandwidthEditor/);
  assert.match(sources.views,/submitCanonical/);
  assert.match(sources.runtime,/bandwidth_draft\.validate_policy/);
  assert.match(sources.controller,/bandwidth_draft\.validate_policy/);
});
