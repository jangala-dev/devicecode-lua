import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {projectInternetSources,internetWorkspace} from '../../src/services/ui/www-demo/app/internet-model.js';
import {SCENARIO_STATES,syntheticInternet} from '../../src/services/ui/www-demo/app/workbench-fixtures.js';
import {infoText} from '../../src/services/ui/www-demo/app/information.js';
const fixturePath=new URL('../../docs/specs/ui-model/v1/examples/internet-sources.scenario.json',import.meta.url);
const source=JSON.parse(readFileSync(fixturePath,'utf8'));
function project(resources=source.resources,options={}){
  return projectInternetSources(resources,{selectedUplink:'internet-connection/wan',atMs:0,simulated:true,...options});
}
test('real packaged scenario projects equipment, subscription and session separately',()=>{
  const m=project();
  assert.deepEqual(m.uplinks.map(x=>x.id),['wan','modem-primary','modem-secondary']);
  assert.equal(m.policy.strategy,'prefer-first');
  assert.equal(m.policy.applied,true);
  assert.equal(m.selected.name,'Ethernet WAN');
  assert.equal(internetWorkspace(m,'modem-primary').subscription.name,'Provider A SIM');
  assert.equal(internetWorkspace(m,'modem-primary').subscription.slot,'physical-3');
  assert.equal(internetWorkspace(m,'modem-primary').connection.internetReachable,true);
  assert.equal(internetWorkspace(m,'modem-secondary').connection.internetReachable,null);
  assert.equal(internetWorkspace(m,'modem-secondary').equipment.status,'available');
  assert.equal(internetWorkspace(m,'modem-secondary').availability,'unavailable');
  assert.equal(internetWorkspace(m,'wan').connection.internetReachable,null);
  assert.equal(m.summary.usable,2);
});
test('reported operational role, selected routing path and observed traffic do not conflate',()=>{
  const m=project();
  assert.equal(m.selected.routing.selected,true);
  assert.equal(m.selected.routing.carryingTraffic,null);
  assert.equal(internetWorkspace(m,'modem-primary').routing.selected,false);
  assert.equal(internetWorkspace(m,'modem-primary').routing.reportedRole,'standby');
  const absent=project(source.resources,{selectedUplink:null});
  assert.equal(absent.selected,null);
  assert.equal(absent.summary.usable,2);
});
test('policy eligibility is independent of measured availability',()=>{
  const resources=structuredClone(source.resources);
  resources['internet-routing-policy/default'].effective.routing.eligibility['internet-connection/wan']=false;
  const m=project(resources,{selectedUplink:null});
  assert.equal(internetWorkspace(m,'wan').availability,'available');
  assert.equal(internetWorkspace(m,'wan').routing.eligible,false);
  assert.equal(m.summary.usable,1);
});
test('unknown or missing observations remain unknown and never invent a working connection',()=>{
  const r={'internet-connection/a':{identity:{id:'a',name:'A'},state:{media:'cellular',availability:'unknown',session:'connection-session/nope'}}};
  const m=project(r,{selectedUplink:null});
  assert.equal(m.summary.usable,0);
  assert.equal(m.selected,null);
  assert.equal(m.uplinks[0].routing.eligible,null);
  assert.equal(m.uplinks[0].connection.internetReachable,null);
  assert.equal(m.uplinks[0].subscription,null);
  assert.equal(m.uplinks[0].evidence.atMs,0);
});
test('subscriber secrets cannot be projected, even when present in resources',()=>{
  const resources=structuredClone(source.resources);
  const sim=resources['mobile-subscription/sim-three'];
  sim.state.imsi='234150000000000';sim.state.iccid='8944000000001234567';sim.state.eid='980000000000';sim.state.apn_password='secret';
  const m=project(resources);
  const display=JSON.stringify(m);
  for(const secret of ['234150000000000','8944000000001234567','980000000000','secret'])
    assert.equal(display.includes(secret),false,`Leaked ${secret}`);
  assert.equal(internetWorkspace(m,'modem-primary').subscription.maskedIccid,'•••• 3214');
});
test('a full ICCID falsely labelled masked is never rendered',()=>{
  const resources=structuredClone(source.resources);
  resources['mobile-subscription/sim-three'].state.masked_iccid='894420000000111';
  const m=project(resources);
  assert.equal(internetWorkspace(m,'modem-primary').subscription.maskedIccid,null);
});
test('all workshop scenarios use one view model and do not mutate their input',()=>{
  for(const scenario of SCENARIO_STATES){
    const s=syntheticInternet(scenario),before=structuredClone(s.resources);
    const m=projectInternetSources(s.resources,s);
    assert.equal(m.summary.total,3);
    assert.deepEqual(s.resources,before);
    if(scenario==='offline')assert.equal(m.selected,null);
    if(scenario==='unknown')assert.equal(m.summary.usable,0);
  }
});
test('English and French have full translation coverage for the information views',()=>{
  const en=JSON.parse(readFileSync(new URL('../../docs/specs/ui-model/v1/examples/locales/en-GB.json',import.meta.url)));
  const fr=JSON.parse(readFileSync(new URL('../../docs/specs/ui-model/v1/examples/locales/fr.json',import.meta.url)));
  const keys=Object.keys(en).filter(x=>x.startsWith('internet.'));
  assert.ok(keys.length>=50);
  for(const key of keys){assert.ok(typeof fr[key]==='string'&&fr[key]!==en[key] ||
    ['internet.signal_rsrp','internet.no','internet.simulated','internet.medium.satellite','internet.medium.wired','internet.medium.wifi','internet.subscription.esim-profile',
    'internet.card.signal','internet.card.excellent','internet.card.access_starlink',
    'internet.card.access_vsat','internet.card.access_fibre','internet.card.access_dsl',
    'internet.card.access_ethernet','internet.card.access_satellite','internet.location.esim_profile'].includes(key),`Missing French translation of ${key}`);}
  assert.equal(infoText(en,'internet.available'),'Available');
  assert.equal(infoText(fr,'internet.available'),'Disponible');
});
