import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {configureChartCatalogue} from '../../src/services/ui/www-demo/app/chart-catalogue.js';
import {configureSourceCard,validateSourceCard,sourceCardTemplate} from '../../src/services/ui/www-demo/app/internet-source-card-catalogue.js';
import {projectInternetSources} from '../../src/services/ui/www-demo/app/internet-model.js';
import {syntheticInternet} from '../../src/services/ui/www-demo/app/workbench-fixtures.js';
import {onlineOf,useOf,signalLevel,simStatus,modemState,simIconKind} from '../../src/services/ui/www-demo/app/internet-source-card-view.js';
import {chartSeries} from '../../src/services/ui/www-demo/app/chart-series.js';
const json=path=>JSON.parse(readFileSync(new URL(path,import.meta.url),'utf8'));
configureChartCatalogue(json('./fixtures/charts.json'));
const schema=json('./fixtures/internet-source-card.json');
configureSourceCard(schema);
const model=(fixture)=>projectInternetSources(fixture.resources,fixture);

test('Lua source card orders capacity and usage and rejects arbitrary CSS/chart swaps',()=>{
  assert.deepEqual(sourceCardTemplate().download.map(x=>x.id),['capacity','usage']);
  assert.equal(schema.composition.definitions.source.children[0].heading,'hidden');
  assert.equal(schema.composition.definitions.performance.heading,'full');
  assert.equal(schema.composition.default,'unified');
  assert.equal(schema.composition.definitions.source.max_columns,2);
  assert.equal(schema.performance.chart,'internet.source.performance.glance');
  assert.deepEqual(schema.media.cellular,['modem-state','access-tech','signal','subscription']);
  assert.equal('chart_offset_px' in schema.performance,false);
  assert.equal(json('./fixtures/charts.json').definitions['internet.source.performance'].rendering.time_flow,'away-from-figures');
  assert.equal(schema.modem.fact,'device.modem_state');
  for(const edited of [
    card=>{card.performance.chart='internet.source.usage.glance';},
    card=>{card.media.wired=['isp','script'];},
    card=>{card.composition.definitions.source.children[1].heading='surprise';},
    card=>{card.performance.chart_share_percent=96;},
    card=>{card.performance.chart_offset_px=70;},
    card=>{card.identity.sim_icons.sim_inserted='generic';},
    card=>{card.modem.states[12]='arbitrary';},
    card=>{card.signal.thresholds_dbm=[-100,-105,-95,-85];},
    card=>{card.javascript='alert(1)';},
  ]){
    const copy=structuredClone(schema); edited(copy);
    assert.throws(()=>validateSourceCard(copy),/Invalid/);
  }
});

test('Online and In use have independent observations and never infer traffic from route selection',()=>{
  const s=syntheticInternet('working');
  const m=model(s);
  assert.equal(onlineOf(m.uplinks.find(x=>x.media==='wired')),'online');
  assert.equal(onlineOf(m.uplinks.find(x=>x.id==='modem-secondary')),'offline');
  assert.equal(useOf(m.uplinks.find(x=>x.id==='wan')),'in_use');
  const primary=m.uplinks.find(x=>x.id==='modem-primary');
  assert.equal(useOf(primary),'not_in_use');
  const withUnknown={...primary,routing:{...primary.routing,selected:true,carryingTraffic:null}};
  assert.equal(useOf(withUnknown),'unknown_use');
  assert.equal(onlineOf({...primary,availability:'unavailable'}),'offline');
});

test('capacity is only an admissible speed-test result and never a derived usage maximum',()=>{
  const s=syntheticInternet('working');
  const wan='internet-connection/wan';
  s.resources[wan].state.speed_tests=[
    {at_ms:0,down_bps:44000000,method:'speedtest'},
    {at_ms:10000,down_bps:50000000,method:'other'},
    {at_ms:40000,down_bps:42000000,method:'speedtest'},
  ];
  const w=model(s).uplinks.find(x=>x.key===wan);
  assert.equal(w.measurements.capacityDownBps,44000000);
  assert.deepEqual(w.measurements.capacityHistory.map(x=>x.atMs),[0]);
  const c=json('./fixtures/charts.json').definitions['internet.source.capacity'];
  assert.equal(chartSeries(w.measurements.capacityHistory,c).columns[0][0],44);
  delete s.resources[wan].state.speed_tests;
  const unknown=model(s).uplinks.find(x=>x.key===wan);
  assert.equal(unknown.measurements.capacityDownBps,null);
  assert.equal(unknown.measurements.capacityHistory.length,0);
});

test('performance projection joins independent capacity and traffic events without forging observations',async()=>{
  const {sourcePerformanceHistory}=await import('../../src/services/ui/www-demo/app/source-performance-history.js');
  const combined=sourcePerformanceHistory({measurements:{
    capacityHistory:[{atMs:1000,capacityDownBps:31000000},{atMs:9000,capacityDownBps:27000000}],
    history:[{atMs:2000,downBps:3000000},{atMs:5000,downBps:6000000}],
  }});
  assert.deepEqual(combined.map(r=>r.atMs),[1000,2000,5000,9000]);
  assert.deepEqual(combined.map(r=>r.capacityDownBps),[31000000,31000000,31000000,27000000]);
  assert.deepEqual(combined.map(r=>r.downBps),[null,3000000,6000000,6000000]);
  assert.deepEqual(combined.map(r=>r.reported),[
    {capacity:true},{usage:true},{usage:true},{capacity:true}]);
  const chart=chartSeries(combined,json('./fixtures/charts.json').definitions['internet.source.performance']);
  assert.equal(chart.data.series.length,2);
  assert.deepEqual(chart.data.series[0].data.map(p=>p.y),[31,31,31,27]);
  assert.deepEqual(chart.data.series[1].data.map(p=>p.y),[null,3,6,6]);
});

test('Lua-described paired layout has stacked metric figures and no glance speed-test age',()=>{
  const css=readFileSync(new URL('../../src/services/ui/www-demo/app/workbench.css',import.meta.url),'utf8');
  const source=readFileSync(new URL('../../src/services/ui/www-demo/app/live-source-card.js',import.meta.url),'utf8');
  const shared=readFileSync(new URL('../../src/services/ui/www-demo/app/styles.css',import.meta.url),'utf8');
  assert.match(shared,/data-ui-card-layout="adaptive"[^}]*repeat\(auto-fit/,
    'wide cards use the shared adaptive composition layout');
  assert.match(css,/\.source-performance-content\{display:grid/);
  assert.match(css,/\.source-performance-numbers\{display:flex;flex-direction:column/);
  assert.match(css,/\.source-identity-modules\{display:grid;grid-template-columns:repeat\(4/);
  assert.match(css,/\.source-identity-core\{[^}]*flex-direction:column;align-items:flex-start/,
    'supporting text remains below the icon at narrow module widths');
  assert.match(css,/@container identity-module \(min-width:200px\)/,
    'supporting text moves alongside the icon when the module has room');
  assert.doesNotMatch(css,/\.source-identity-core\{[^}]*flex-wrap:wrap/,
    'generic wrapping must not move the signal label alongside the bars');
  assert.doesNotMatch(css,/\.source-performance-plot\{[^}]*mask-image/);
  assert.match(css,/:root\{--chart-sky:#5DABD2;--chart-purple:#7864AD/);
  assert.doesNotMatch(css,/--source-chart-offset/);
  assert.doesNotMatch(source,/speedtest_age|of_capacity/);
});

test('default demo sources explicitly report operator, technology, SIM and wired access',()=>{
  const scenario=json('../../src/services/ui_mockup/scenarios/clinic-bandwidth.scenario.json');
  const sources=projectInternetSources(scenario.resources,{selectedUplink:'internet-connection/wan',
    atMs:0,simulated:true});
  const mobile=sources.uplinks.find(source=>source.media==='cellular');
  const wired=sources.uplinks.find(source=>source.media==='wired');
  assert.equal(mobile.connection.technology,'5g');
  assert.equal(mobile.equipment.modemState,'connected');
  assert.equal(modemState(mobile,schema),'connected');
  assert.equal(mobile.connection.operatorName,'Provider A');
  assert.equal(mobile.subscription.kind,'physical');
  assert.equal(mobile.subscription.slot,'Slot 1');
  assert.equal(simStatus(mobile),'sim_inserted');
  assert.equal(mobile.measurements.capacityDownBps,31000000);
  assert.equal(wired.provider.name,'Starlink');
  assert.equal(wired.provider.evidence,'configured');
  assert.equal(wired.access.type,'satellite');
  assert.equal(wired.access.evidence,'configured');
});

test('radio bars and SIM states distinguish unknown, locked, physical and eSIM',()=>{
  const s=syntheticInternet('working');
  const primary=model(s).uplinks.find(x=>x.id==='modem-primary');
  assert.equal(signalLevel(-92,schema.signal.thresholds_dbm),3);
  assert.equal(signalLevel(null,schema.signal.thresholds_dbm),null);
  assert.equal(simStatus(primary),'sim_inserted');
  assert.equal(simIconKind(primary,schema),'physical');
  assert.equal(simStatus({...primary,subscription:{...primary.subscription,locked:true}}),'sim_locked');
  assert.equal(simIconKind({...primary,subscription:{...primary.subscription,locked:true}},schema),'locked');
  assert.equal(simStatus({...primary,subscription:null,connection:{...primary.connection,simPresent:false}}),'no_sim');
  assert.equal(simIconKind({...primary,subscription:null,connection:{...primary.connection,simPresent:false}},schema),'absent');
  assert.equal(simStatus(model(s).uplinks.find(x=>x.id==='modem-secondary')),'esim_disabled');
  assert.equal(modemState(model(s).uplinks.find(x=>x.id==='modem-secondary'),schema),'disabled');
});

test('ISP and access type require explicit evidence, not gateway guessing',()=>{
  const s=syntheticInternet('working');
  const wan=model(s).uplinks.find(x=>x.id==='wan');
  assert.equal(wan.provider.name,'Starlink');
  assert.equal(wan.access.type,'satellite');
  delete s.resources['internet-connection/wan'].state.isp;
  delete s.resources['internet-connection/wan'].state.access;
  const unconfirmed=model(s).uplinks.find(x=>x.id==='wan');
  assert.equal(unconfirmed.provider.name,null);
  assert.equal(unconfirmed.access.type,'unknown');
});

test('ModemManager state is owned by the linked physical modem, never inferred from the session',()=>{
  const s=syntheticInternet('working');
  const key='internet-connection/modem-primary';
  const hardware='device/modem-primary';
  let source=model(s).uplinks.find(x=>x.key===key);
  assert.equal(modemState(source,schema),'connected');
  s.resources[hardware].state.modem_state='searching';
  source=model(s).uplinks.find(x=>x.key===key);
  assert.equal(modemState(source,schema),'searching');
  assert.equal(source.connection.connected,true,'session state and ModemManager state remain distinct');
  s.resources[hardware].state.modem_state='made_up';
  source=model(s).uplinks.find(x=>x.key===key);
  assert.equal(modemState(source,schema),null,'unrecognised state is not a known state');
  delete s.resources[hardware];
  source=model(s).uplinks.find(x=>x.key===key);
  assert.equal(modemState(source,schema),null,'a session cannot substitute for absent modem evidence');
});

test('recursive card compositions resolve heading and surface independently and reject invalid graphs',async()=>{
  const {validateCardComposition,compositionPlan}=await import('../../src/services/ui/www-demo/app/ui-card-composition.js');
  const c=structuredClone(schema.composition);
  const group=c.definitions.source;
  assert.equal(group.gap,'section');
  assert.equal(c.collection.rail_peek_px,72);
  assert.equal(c.collection.rail_min_width_px,360);
  c.definitions.subgroup={...structuredClone(group),heading:'auto',surface:'auto',children:[
    {ref:'performance',heading:'auto',surface:'auto'},
    {ref:'identity',heading:'full',surface:'separated'}]};
  group.children=[{ref:'subgroup',heading:'hidden',surface:'auto'}];
  assert.equal(validateCardComposition(c,['performance','identity']),c);
  const plan=compositionPlan(c);
  assert.equal(plan.surface,'independent');
  assert.equal(plan.children[0].heading,'hidden');
  assert.equal(plan.children[0].surface,'integrated');
  assert.equal(plan.children[0].children[0].surface,'integrated','auto resolves from the occurrence context');
  assert.equal(plan.children[0].children[1].surface,'separated');
  c.definitions.performance.surface='auto';c.definitions.performance.heading='auto';
  const auto=compositionPlan(c).children[0].children[0];
  assert.equal(auto.surface,'integrated');assert.equal(auto.heading,'partial');
  assert.equal(compositionPlan(c,{ref:'performance'}).surface,'independent');
  assert.equal(compositionPlan(c,{ref:'performance'}).heading,'full');
  for(const mutate of [x=>x.definitions.subgroup.children.push({ref:'source',heading:'auto',surface:'auto'}),
    x=>x.definitions.source.children[0].ref='missing',x=>x.definitions.identity.renderer='script',
    x=>x.definitions.source.min_width_px=99999,x=>x.collection.default='missing',
    x=>x.definitions.identity.surface='css:background:red',
    x=>x.collection.rail_peek_px=0,x=>x.collection.rail_peek_px=121,x=>x.collection.rail_peek_px=72.5]){
    const bad=structuredClone(c);mutate(bad);
    assert.throws(()=>validateCardComposition(bad,['performance','identity']),/Invalid card composition/);
  }
});


test('collection contract separates layout, presentation and typed columns',async()=>{
  const {validateCardComposition,sortCollectionRows}=await import('../../src/services/ui/www-demo/app/ui-card-composition.js');
  const {sharedDownloadScale,sourceColumnValue}=await import('../../src/services/ui/www-demo/app/internet-source-collection.js');
  const c=schema.composition.collection;
  assert.equal(c.rail_max_width_px,480);assert.equal(c.grid_min_width_px,400);
  assert.deepEqual(c.modes.map(m=>m.id),['browse','inspect']);
  assert.equal(c.default,'browse');
  assert.equal(c.modes.find(m=>m.id==='inspect').chart_scale,'shared');
  assert.deepEqual(c.columns.map(x=>x.id),['name','health','activity','capacity','usage','access','provider','modem-state','access-tech','signal','subscription']);
  assert.equal(c.modes.find(m=>m.id==='inspect').item_presentation,'compact-row');
  for(const mutate of [x=>x.collection.rail_min_width_px=441,x=>x.collection.rail_min_width_px=259,x=>delete x.collection.rail_min_width_px,x=>x.collection.rail_max_width_px=200,x=>x.collection.columns.push(x.collection.columns[0]),
    x=>x.collection.modes[0].item_presentation='compact-row',x=>x.collection.modes[1].chart_scale='unknown']){
    const bad=structuredClone(schema.composition);mutate(bad);assert.throws(()=>validateCardComposition(bad,['performance','identity']));
  }
  const bad=structuredClone(schema);bad.composition.collection.columns[0].id='unregistered';
  assert.throws(()=>validateSourceCard(bad));
  const rows=[null,0,2000000,10000000].map((value,i)=>({key:i,sortValue:()=>value}));
  assert.deepEqual(sortCollectionRows(rows,'usage','ascending').map(r=>r.key),[1,2,3,0]);
  assert.deepEqual(sortCollectionRows(rows,'usage','descending').map(r=>r.key),[3,2,1,0]);
  const sources=model(syntheticInternet('working')).uplinks;
  assert.ok(sharedDownloadScale(sources)>0);
  const known=structuredClone(sources[0]);known.measurements.capacityHistory=[{atMs:0,capacityDownBps:100000000}];
  assert.ok(sharedDownloadScale([known])>=100);
  known.measurements.downBps=0;assert.equal(sourceColumnValue(known,'usage',{},schema),0);
  known.measurements.downBps=null;assert.equal(sourceColumnValue(known,'usage',{},schema),null);
});


test('card and list identity semantics distinguish inapplicable, unreported and actual mobile facts',async()=>{
  const {sourceIdentityFact}=await import('../../src/services/ui/www-demo/app/source-identity.js');
  const {sourceColumnValue}=await import('../../src/services/ui/www-demo/app/internet-source-collection.js');
  const messages=json('../../src/services/ui/www-demo/model/locales/en-GB.json');
  const sources=model(syntheticInternet('working')).uplinks;
  const wired=sources.find(s=>s.media==='wired'),mobile=structuredClone(sources.find(s=>s.media==='cellular'));
  const fact=(s,field)=>sourceIdentityFact(s,field,schema,messages);
  assert.equal(fact(wired,'signal').applicable,false);
  assert.equal(fact(wired,'signal').sortValue,null);
  assert.equal(fact(mobile,'signal').value,'Good');
  assert.equal(sourceColumnValue(mobile,'signal',messages,schema),-92);
  mobile.measurements.signalRsrpDbm=null;
  assert.equal(fact(mobile,'signal').applicable,true);
  assert.equal(fact(mobile,'signal').value,'Not reported');
  assert.equal(fact(mobile,'signal').sortValue,null);
  mobile.subscription.locked=true;
  assert.equal(fact(mobile,'subscription').value,'SIM locked');
  assert.equal(fact(mobile,'subscription').warning,true);
  assert.match(fact(mobile,'subscription').hint,/SIM · Slot/);
});

test('combined performance history does not hold a known usage value over a missing observation',async()=>{
  const {sourcePerformanceHistory}=await import('../../src/services/ui/www-demo/app/source-performance-history.js');
  const history=sourcePerformanceHistory({measurements:{capacityHistory:[{atMs:0,capacityDownBps:40000000}],history:[
    {atMs:0,downBps:10000000},{atMs:1000,downBps:null},{atMs:2000,downBps:0}]}});
  assert.deepEqual(history.map(r=>r.capacityDownBps),[40000000,40000000,40000000]);
  assert.deepEqual(history.map(r=>r.downBps),[10000000,null,0]);
});


test('rail fits all cards before introducing scroll, with bounded equal widths',async()=>{
  const {railCardWidth}=await import('../../src/services/ui/www-demo/app/ui-card-composition.js');
  const spec=schema.composition.collection,gap=16;
  assert.equal(railCardWidth(0,860,gap,spec),null);
  assert.equal(railCardWidth(2,0,gap,spec),null);
  assert.equal(railCardWidth(1,280,gap,spec),280);
  assert.equal(railCardWidth(2,860,gap,spec),422);
  assert.equal(railCardWidth(2,736,gap,spec),360);
  assert.equal(railCardWidth(2,1600,gap,spec),440);
  assert.equal(railCardWidth(2,375,gap,spec),375);
  assert.equal(railCardWidth(3,500,gap,spec),412,'useful preview instead of sliver');
  for(const count of [1,2,3,4,8,32])for(const gap of [8,16,24])for(let width=280;width<=2000;width++){
    const card=railCardWidth(count,width,gap,spec),total=card*count+gap*(count-1);
    assert.ok(card>0&&card<=Math.min(width,spec.rail_max_width_px));
    if(width>=spec.rail_min_width_px)assert.ok(card>=spec.rail_min_width_px-1/64);
    if(count===1||width>=(spec.rail_min_width_px*count+gap*(count-1)))assert.ok(total<=width,'collection could fit but scrolls');
    else assert.ok(total>width,'collection should scroll rather than compress all cards below minimum');
  }
});
