/** Incremental Product pages. Scenario projections never replace the card DOM.
 * The page's lifecycle follows navigation/authority, while observations only
 * change text states and Chartist data. The canonical model remains read-only.
 */
import van from '../vendor/van-1.6.2.min.js';
import {reactive,replace} from '../vendor/van-x-0.6.4.js';
import {projectInternetSources} from './internet-model.js';
import {sourceCardTemplate} from './internet-source-card-catalogue.js';
import {sourceDisplayName,subscriptionLocation} from './internet-resource-text.js';
import {createInternetSourceCollection} from './internet-source-collection.js';
import {renderNetworkSummary,renderUplinkWorkspace} from './information.js';
import {renderRoutingPolicyWorkspace} from './internet-policy-view.js';
import {chartPlacement} from './chart-catalogue.js';
import {renderChart,releaseResourceCharts} from './bbx-chart.js';
import {t,formatMessage,localeOf} from './i18n.js';
import {quantityText} from './ui-text.js';
const {article,bdi,button,div,dl,dt,dd,h1,h2,h3,li,p,section,small,span,strong,ul}=van.tags;
const eq=(a,b)=>JSON.stringify(a)===JSON.stringify(b);
const message=(catalogue,key)=>t(catalogue,key);
const format=(catalogue,key,params)=>formatMessage(catalogue,key,params);
const fmt=(value,messages)=>Number.isSafeInteger(value)?`${quantityText(value/1e6,{locale:localeOf(messages),digits:1})} Mbit/s`:message(messages,'chart.not_measured');


function modelFromState(state){
  // Raw snapshot access is intentional: page lifetime must not be subscribed to
  // the aggregate resources or simulation state.
  const simulation=state.simulation.rawVal||{};
  return projectInternetSources(state.resources.rawVal,{
    selectedUplink:simulation.selected_uplink,atMs:simulation.at_ms,
    simulated:simulation.simulated===true,
    history:simulation.connectivity_history||[],
    signalHistory:simulation.signal_history||{},
  });
}
function persistentHero(initial,{compact=false,onOpen,messages={}}={}){
  const signal=reactive(initial.summary);
  const data=()=>({summary:signal});
  const connected=()=>message(messages,data().summary.internet==='unknown'?'internet.status_not_confirmed':`internet.${data().summary.internet}`);
  const chart=renderChart(chartPlacement('internet.hero'),initial.history,{
    detail:compact?'glance':'normal',key:'internet:aggregate',title:()=>message(messages,'chart.internet.aggregate_traffic'),
    translate:key=>message(messages,key),nowMs:initial.atMs});
  const node=article({class:`internet-hero${compact?' internet-hero-compact':''}`},
    div({class:'internet-hero-heading'},
      div(h2(()=>message(messages,compact?'internet.page_title':'internet.hero_title')),
        p({class:'internet-hero-explanation'},()=>format(messages,'internet.path_count',{usable:data().summary.usable,total:data().summary.total}))),
      span({class:()=>`internet-hero-status is-${data().summary.internet}`},connected)),
    div({class:'internet-hero-metrics'},
      div(strong(()=>data().summary.inUse===null?message(messages,'chart.not_measured'):format(messages,'internet.in_use_count',{count:data().summary.inUse})),small(()=>message(messages,'internet.routing_activity'))),
      div(strong(bdi({dir:'ltr'},()=>fmt(data().summary.downBps,messages))),small(()=>message(messages,'internet.download_current'))),
      div(strong(bdi({dir:'ltr'},()=>fmt(data().summary.upBps,messages))),small(()=>message(messages,'internet.upload_current')))),
    div({class:'internet-chart'},chart),
    compact&&onOpen?button({type:'button',class:'info-open',onclick:onOpen},()=>message(messages,'internet.hero_explore'),span({class:'ui-direction-arrow','aria-hidden':'true'},' ›')):null);
  let fingerprint=JSON.stringify(initial.history),now=initial.atMs;
  return {node,update(next){
    replace(signal,next.summary);
    const updated=JSON.stringify(next.history);
    if(updated!==fingerprint||next.atMs!==now){
      chart.setChart?.({id:chartPlacement('internet.hero'),rows:next.history,
        detail:compact?'glance':'normal',title:()=>message(messages,'chart.internet.aggregate_traffic'),
        translate:key=>message(messages,key),nowMs:next.atMs});
      fingerprint=updated;now=next.atMs;
    }
  }};
}
function subscriptionList(model,messages){
  const tr=key=>message(messages,key);
  const naming=sourceCardTemplate().naming;
  return model.subscriptions.length?ul(...model.subscriptions.map(s=>li(
    strong(bdi({dir:'auto'},sourceDisplayName(s,messages,naming))),
    small(tr(s.kind==='physical'?'internet.subscription.physical':'internet.subscription.esim-profile'),
      ' · ',tr(s.enabled===false?'internet.subscription_disabled':s.available===true?'internet.available':
        s.available===false?'internet.unavailable':'internet.subscription_unknown_status'),
      ' · ',s.uplink?bdi({dir:'auto'},sourceDisplayName({name:s.uplink,nameOrigin:s.uplinkNameOrigin,nameToken:s.uplinkNameToken},messages,naming)):tr('internet.not_assigned')),
    s.history.length?small(format(messages,'internet.recorded_events',{count:s.history.length})):null))):
    p(tr('internet.no_subscriptions'));
}
function policySummary(model,onManage,messages){
  const tr=key=>message(messages,key);
  return model.policy?div({class:'info-panel'},
    p(format(messages,'internet.selection_count',{strategy:tr(`routing.strategy.${model.policy.strategy}`),count:model.policy.order.length})),
    p(format(messages,'internet.policy_status',{status:tr(`enum.policy.reconciliation.${model.policy.reconciliation}`),
      source:model.selected?sourceDisplayName(model.selected,messages,sourceCardTemplate().naming):tr('internet.none_selected')})),
    onManage?button({class:'primary',type:'button',onclick:onManage},()=>tr('internet.manage_routing')):null):
    p(tr('internet.policy_none'));
}
function createLiveOverview(initial,{state,onSeeAll,messages}={}){
  const hero=persistentHero(initial,{compact:true,onOpen:onSeeAll,messages});
  const readProduct=()=>Object.entries(state.resources.rawVal).find(([key])=>key.startsWith('product/'))?.[1];
  const readNetworks=()=>Object.entries(state.resources.rawVal).filter(([key])=>key.startsWith('local-network/'));
  const product=readProduct(),initialNetworks=readNetworks();
  const health=van.state(product?.state?.health??'unknown'),internet=van.state(product?.state?.internet??'unknown');
  const netBox=div({class:'info-collection'});
  const networks=van.state(initialNetworks.map(([,resource])=>resource));
  van.add(netBox,()=>div(...networks.val.map(resource=>renderNetworkSummary(resource,{messages}))));
  let networkKey=JSON.stringify(initialNetworks);
  function updateNetworks(){
    const entries=readNetworks();
    const fingerprint=JSON.stringify(entries);
    if(fingerprint===networkKey)return;
    networkKey=fingerprint;
    networks.val=entries.map(([,resource])=>resource);
  }
  const node=section({class:'product-overview'},
    h1({tabindex:'-1','data-view-heading':''},()=>message(messages,'nav.overview')),
    section({class:'product-banner'},
      h2(()=>message(messages,health.val==='healthy'?'overview.product_healthy':health.val==='degraded'?'overview.product_degraded':'overview.product_unknown')),
      p(()=>message(messages,internet.val==='available'?'overview.internet_available':internet.val==='unavailable'?
        'overview.internet_unavailable':'overview.internet_unknown'))),
    hero.node,
    section({class:'product-section'},h2(()=>message(messages,'nav.local_networks')),netBox),
    section({class:'product-section'},h2(()=>message(messages,'overview.help_and_support')),
      p(()=>message(messages,'overview.help_guidance'))));
  function update(next){
    hero.update(next);
    const product=readProduct();
    health.val=product?.state?.health??'unknown';internet.val=product?.state?.internet??'unknown';
    updateNetworks();
  }
  // Initialise directly from plain State above, not by running a live VanX
  // update inside the enclosing route render binding.
  return {node,update};
}
function fact(label,value){return div(dt(label),dd(bdi({dir:'auto'},value)));}
function createLiveWorkspace(initial,{messages,onBack,onManage,detail='normal'}={}){
  const state=reactive(initial),src=()=>state;
  const tr=key=>message(messages,key);
  const sourceName=()=>sourceDisplayName(src(),messages,sourceCardTemplate().naming);
  const yes=v=>v===true?tr('internet.yes'):v===false?tr('internet.no'):tr('internet.unknown_value');
  const charts=[
    ['capacity','internet.source.capacity.glance','capacityHistory','internet.card.capacity'],
    ['usage','internet.source.usage.glance','history','internet.card.usage'],
  ].map(([id,placement,history,titleKey])=>{
    const title=()=>`${sourceName()}: ${tr(titleKey)}`;
    const graph=renderChart(chartPlacement(placement),initial.measurements[history],{
      detail,title,key:initial.key+':'+id+':focused',
      nowMs:initial.evidence.atMs,translate:tr});
    return {id,placement,history,title,graph};
  });
  if(detail==='expert'||detail==='detailed'){
    charts.push({id:'upload',placement:'internet.source.workspace',history:'history',title:()=>`${sourceName()}: ${tr('internet.card.upload_advanced')}`,
      graph:renderChart(chartPlacement('internet.source.workspace'),initial.measurements.history,{
        detail,title:()=>`${sourceName()}: ${tr('internet.card.upload_advanced')}`,key:initial.key+':upload',
        nowMs:initial.evidence.atMs,translate:tr})});
    if(initial.media==='cellular')charts.push({id:'signal',placement:'internet.source.signal',history:'signalHistory',title:()=>tr('chart.internet.source_signal'),
      graph:renderChart(chartPlacement('internet.source.signal'),initial.measurements.signalHistory,{
        detail,title:()=>tr('chart.internet.source_signal'),key:initial.key+':signal',
        nowMs:initial.evidence.atMs,translate:tr})});
  }
  const field=(name,value)=>fact(()=>tr(name),value);
  const node=section({class:'product-overview'},section({class:'uplink-workspace'},
    onBack?button({type:'button',class:'back-link',onclick:onBack},
      span({class:'ui-direction-arrow','aria-hidden':'true'},'‹'),' ',()=>tr('internet.back')):null,
    div({class:'uplink-workspace-title'},h2({tabindex:'-1','data-view-heading':''},
      bdi({dir:'auto'},sourceName)),
      span({class:()=>`info-state info-state-${src().availability}`},()=>tr('internet.'+src().availability))),
    div({class:'internet-uplink-workspace-actions'},
      onManage?button({type:'button',class:'primary',onclick:onManage},()=>tr('internet.manage_routing')):null,
      p({class:'muted smaller'},()=>tr('internet.routing_preference_note'))),
    div({class:'uplink-workspace-layout'},
      section({class:'info-panel'},h3(()=>tr('internet.connection')),dl({class:'info-facts'},
        field('internet.media',()=>tr('internet.medium.'+src().media)),
        initial.media==='cellular'?field('internet.technology',()=>src().connection.technology?.toUpperCase()||tr('internet.unknown_value')):null,
        field('internet.reachability',()=>yes(src().connection.internetReachable)))),
      section({class:'info-panel'},h3(()=>tr('internet.routing')),dl({class:'info-facts'},
        field('internet.role',()=>src().routing.selected?tr('internet.selected'):tr('internet.not_selected')),
        field('internet.path_status',()=>src().routing.carryingTraffic===null?tr('internet.traffic_unknown'):
          src().routing.carryingTraffic?tr('internet.carrying'):tr('internet.not_carrying')),
        field('internet.preference',()=>src().routing.rank??tr('internet.unknown_value')))),
      initial.media==='cellular'?section({class:'info-panel'},h3(()=>tr('internet.subscription')),dl({class:'info-facts'},
        field('internet.subscription',()=>src().subscription?
          sourceDisplayName(src().subscription,messages,sourceCardTemplate().naming):tr('internet.no_subscription')),
        field('internet.subscription_enabled',()=>yes(src().subscription?.enabled)),
        field('internet.slot',()=>src().subscription?
          subscriptionLocation(src(),messages,sourceCardTemplate().naming):tr('internet.unknown_value')),
        field('internet.signal_rsrp',()=>src().measurements.signalRsrpDbm===null?tr('internet.unknown_value'):
          `${src().measurements.signalRsrpDbm} dBm`))):null,
      section({class:'info-panel'},h3(()=>tr('internet.equipment')),dl({class:'info-facts'},
        field('internet.equipment',()=>src().equipment?.name||tr('internet.no_equipment')),
        field('internet.device_status',()=>src().equipment?.status||tr('internet.unknown_value')))),
      section({class:'info-panel'},h3(()=>tr('internet.card.performance')),
        ...charts.filter(c=>c.id!=='signal').map(c=>div(h3(c.title),c.graph)),
        h3(()=>tr('internet.card.networks')),
        p(bdi({dir:'auto'},()=>src().networks.map(n=>n.name).join(', ')||tr('internet.no_networks')))),
      section({class:'info-panel'},h3(()=>tr('internet.evidence')),
        dl({class:'info-facts'},field('internet.data_source',()=>src().evidence.origin),
          field('internet.scenario_time',()=>src().evidence.atMs===null?tr('internet.unknown_value'):`+${src().evidence.atMs} ms`)),
        ...charts.filter(c=>c.id==='signal').map(c=>div(h3(c.title),c.graph))))));
  let lastClock=initial.evidence.atMs;
  const fingerprints=charts.map(c=>JSON.stringify(initial.measurements[c.history]));
  return {node,update(next){
    if(next.key!==initial.key)throw Error('Workspace identity changed');
    replace(state,next);
    charts.forEach((c,i)=>{
      const rows=next.measurements[c.history],fp=JSON.stringify(rows);
      if(fp===fingerprints[i]&&lastClock===next.evidence.atMs)return;
      fingerprints[i]=fp;
      c.graph.setChart?.({id:chartPlacement(c.placement),rows,detail,
        title:c.title,translate:tr,nowMs:next.evidence.atMs});
    });
    lastClock=next.evidence.atMs;
  }};
}

/** Build once per route; subscribe to snapshots rather than making the entire
 * DOM a reactive function of the monolithic snapshot state. */
export function createLiveInternetPage({state,focus=null,onSelect,onBack,onManage,
  onPolicyChange,onApplyPolicy,onDiscardPolicy,detail='normal',overview=false}={}){
  const messages=state.messages;
  const textNode=(key,role='body')=>state.text?.message(key,{role})??(()=>message(messages,key));
  const initial=modelFromState(state);
  if(focus==='policy'){
    const model=van.state(initial);
    const node=section({class:'product-overview'},()=>renderRoutingPolicyWorkspace(model.val,{
      messages:state.messages.val,
      draft:state.routingDraft.val?.routing,dirty:state.routingDraft.val?.dirty===true,
      canEdit:state.permissions.val['internet-routing-policy/default']?.routing_manage===true,
      onChange:onPolicyChange,onApply:onApplyPolicy,onDiscard:onDiscardPolicy,
      submitting:state.routingBusy.val,error:state.routingError.val,notice:state.routingNotice.val,onBack}));
    let old=JSON.stringify([initial.policy,initial.selected?.key]);
    const unsubscribe=state.onProjection(payload=>{
      if(!payload)return;
      const next=modelFromState(state),newKey=JSON.stringify([next.policy,next.selected?.key]);
      if(newKey!==old){model.val=next;old=newKey;}
    });
    return {node,dispose:unsubscribe};
  }
  if(focus){
    const selected=initial.uplinks.find(s=>s.id===focus);
    if(!selected)return {node:section(h1(()=>message(messages,'internet.no_connection')),
      onBack?button({type:'button',onclick:onBack},()=>message(messages,'internet.back')):null),dispose:()=>{}};
    const workspace=createLiveWorkspace(selected,{messages,onBack,onManage,detail});
    const unsubscribe=state.onProjection(payload=>{
      if(!payload)return;
      const next=modelFromState(state).uplinks.find(s=>s.id===focus);
      if(next)workspace.update(next);
    });
    return {node:workspace.node,dispose:unsubscribe};
  }
  if(overview){
    const view=createLiveOverview(initial,{state,onSeeAll:onManage,messages});
    const unsubscribe=state.onProjection(payload=>{if(payload)view.update(modelFromState(state));});
    return {node:view.node,dispose:unsubscribe};
  }
  const hero=persistentHero(initial,{messages});
  const collection=createInternetSourceCollection(initial.uplinks,{messages,textContext:state.text,onOpen:onSelect});
  const subscriptions=div(),policy=div();
  const subModel=van.state(initial.subscriptions),policyModel=van.state(initial);
  van.add(subscriptions,()=>subscriptionList({subscriptions:subModel.val},messages));
  van.add(policy,()=>policySummary(policyModel.val,onManage,messages));
  let subFingerprint=JSON.stringify(initial.subscriptions),policyFingerprint=JSON.stringify([initial.policy,initial.selected?.name]);
  function update(model){
    hero.update(model);
    collection.update(model.uplinks);
    const subs=JSON.stringify(model.subscriptions);
    if(subs!==subFingerprint){subFingerprint=subs;subModel.val=model.subscriptions;}
    const policyState=JSON.stringify([model.policy,model.selected?.name]);
    if(policyState!==policyFingerprint){policyFingerprint=policyState;policyModel.val=model;}
  }
  const node=section({class:'product-overview internet-sources-page'},
    h1({tabindex:'-1','data-view-heading':''},textNode('internet.page_title','heading')),
    p({class:'muted'},textNode('internet.page_description')),
    hero.node,
    section({class:'product-section'},h2(textNode('internet.current_connections','heading')),collection.node),
    section({class:'product-section internet-subscription-summary'},h2(textNode('internet.remembered_subscriptions','heading')),subscriptions),
    section({class:'product-section info-policy-summary'},h2(textNode('internet.multiwan_title','heading')),policy),
    section({class:'product-section'},h2(textNode('internet.vpn_title','heading')),
      p(textNode('internet.vpn_absent'))));
  // All children are already initialised from the first plain snapshot. Do not
  // call update(initial) here: VanX replace() reads reactive fields and would
  // subscribe the enclosing shell mainContent binding to telemetry. Subsequent
  // projections arrive via the explicitly owned, non-render callback below.
  const unsubscribe=state.onProjection(payload=>{if(payload)update(modelFromState(state));});
  return {node,collection,dispose(){unsubscribe();collection.dispose();}};
}
