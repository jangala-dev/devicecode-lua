/** Accessible presentation of projected resources. No authority, bus calls or mutations. */
import van from '../vendor/van-1.6.2.min.js';
import {networkGlance} from './facets.js';
import {renderTrafficChart,renderObservationChart} from './internet-visuals.js';
import {createLiveSourceCard} from './live-source-card.js';
import {sourceCardTemplate} from './internet-source-card-catalogue.js';
import {sourceDisplayName,subscriptionLocation} from './internet-resource-text.js';
import {t,formatMessage} from './i18n.js';
const {article,bdi,button,div,dl,dt,dd,h2,h3,li,ol,p,section,small,span,strong,ul}=van.tags;
// English fallback is provided by i18n.js from the canonical locale catalogue.
export const infoText=(messages,key)=>t(messages,key);
const flag=(v,tr)=>v===true?tr('internet.yes'):v===false?tr('internet.no'):tr('internet.unknown_value');
function fact(name,value,attrs={}){return div(dt(name),dd(attrs,value??'—'));}
const formatThroughput=(bps,tr)=>bps===null?tr('chart.not_measured'):`${(bps/1e6).toFixed(1)} Mbit/s`;
const formatSignalDbm=(dbm,tr)=>dbm===null?tr('internet.unknown'):`${Math.round(dbm)} dBm`;
const preciseSignalDbm=dbm=>`${dbm.toFixed(1)} dBm (RSRP)`;
function validity(source,tr){
  if(source.availability==='available')return tr('internet.working');
  if(source.availability==='degraded')return tr('internet.degraded');
  if(source.availability==='unavailable'&&source.reason==='subscription_not_enabled')return tr('internet.subscription_not_enabled');
  return tr(`internet.${source.availability}`);
}
function routingLabel(source,tr){
  if(source.routing.eligible===false)return tr('internet.excluded');
  return source.routing.selected?tr('internet.selected'):tr('internet.not_selected');
}
function trafficLabel(source,tr){return source.routing.carryingTraffic===null?tr('internet.traffic_unknown'):
  source.routing.carryingTraffic?tr('internet.carrying'):tr('internet.not_carrying');}

/** All Internet Source cards use the same Lua-selected semantics and composition. */
export function renderUplinkSummary(source,{compact=false,onOpen,messages}={}) {
  return createLiveSourceCard(source,{onOpen,messages}).node;
}

/** Visual form is a semantic path list, not an assertion of packet flow. */
export function renderConnectionFlow(model,{compact=false,onOpen,messages}={}){
  const tr=key=>infoText(messages,key);
  const naming=sourceCardTemplate().naming;
  return section({class:'connection-flow','aria-label':tr('internet.connection_flow')},
    div({class:'connection-flow-head'},
      strong(`${model.summary.usable} / ${model.summary.total} ${tr('internet.usable')}`),
      small(model.summary.usable?tr('internet.working'):tr('internet.none'))),
    ul({class:'connection-flow-paths'},...model.uplinks.map(source=>li({class:`connection-path ${source.routing.selected?'is-selected':''}`},
      span({class:'connection-path-icon','aria-hidden':'true'},source.media==='cellular'?'◔':source.media==='wired'?'◇':'○'),
      div({class:'connection-path-copy'},strong(bdi({dir:'auto'},sourceDisplayName(source,messages,naming))),span(tr(`internet.${source.availability}`)),
        !compact?small(routingLabel(source,tr)):null),
      span({class:'connection-path-line','aria-hidden':'true'},source.routing.selected?'●':'○'),
      onOpen?button({type:'button',class:'info-open',onclick:()=>onOpen(source.id),
        'aria-label':`${tr('internet.view_source')}: ${sourceDisplayName(source,messages,naming)}`},'›'):null))),
    div({class:'connection-flow-hub'},
      span({class:'connection-flow-hub-mark','aria-hidden':'true'},'◎'),
      div(strong(tr('internet.product_routing')),
        span(model.selected?sourceDisplayName(model.selected,messages,naming):tr('internet.no_selected')))),
    small({class:'info-note'},tr('internet.role_note')));
}

/** One workspace used by the Product route and workbench fixtures. */
export function renderUplinkWorkspace(source,model,{onBack,onManage,messages,detail='normal'}={}) {
  const tr=key=>infoText(messages,key);
  const naming=sourceCardTemplate().naming;
  const displayName=sourceDisplayName(source,messages,naming);
  const isCellular=source.media==='cellular';
  return section({class:'uplink-workspace'},
    onBack?button({type:'button',class:'back-link',onclick:onBack},`‹ ${tr('internet.back')}`):null,
    div({class:'uplink-workspace-title'},
      h2({tabindex:'-1','data-view-heading':''},bdi({dir:'auto'},displayName)),
      span({class:`info-state info-state-${source.availability}`},tr(`internet.${source.availability}`))),
    p({class:'info-meaning'},validity(source,tr)),
    div({class:'internet-uplink-workspace-actions'},
      onManage?button({type:'button',class:'primary',onclick:onManage},tr('internet.manage_routing')):null,
      p({class:'muted smaller'},tr('internet.routing_policy_note'))),
    div({class:'uplink-workspace-layout'},
      section({class:'info-panel'},h3(tr('internet.connection')),
        dl({class:'info-facts'},fact(tr('internet.media'),tr(`internet.medium.${source.media}`)===`internet.medium.${source.media}`?source.media:tr(`internet.medium.${source.media}`)),
          isCellular?fact(tr('internet.technology'),source.connection.technology?.toUpperCase()||tr('internet.unknown_value')):null,
          source.connection.sessionId?fact(tr('internet.reg'),flag(source.connection.registered,tr)):null,
          source.connection.sessionId?fact(tr('internet.session'),flag(source.connection.connected,tr)):null,
          fact(tr('internet.reachability'),flag(source.connection.internetReachable,tr)))),
      section({class:'info-panel'},h3(tr('internet.routing')),
        dl({class:'info-facts'},fact(tr('internet.role'),routingLabel(source,tr)),
          fact(tr('internet.eligible_label'),source.routing.eligible===null?tr('internet.eligibility_unknown'):
            source.routing.eligible?tr('internet.eligible'):tr('internet.excluded')),
          fact(tr('internet.path_status'),trafficLabel(source,tr)),
          fact(tr('internet.preference'),source.routing.rank??tr('internet.unknown_value'))),
        p({class:'info-note'},tr('internet.role_note')),
        p({class:'info-note'},tr('internet.unsupported_control'))),
      isCellular?section({class:'info-panel'},h3(tr('internet.subscription')),
        source.subscription?dl({class:'info-facts'},
          fact(tr('internet.subscription'),sourceDisplayName(source.subscription,messages,naming)),
          fact(tr('internet.subscription_kind'),tr(`internet.subscription.${source.subscription.kind}`)),
          fact(tr('internet.subscription_enabled'),flag(source.subscription.enabled,tr)),
          source.subscription.location?fact(tr('internet.slot'),subscriptionLocation(source,messages,naming)):null,
          source.subscription.maskedIccid?fact(tr('internet.iccid'),source.subscription.maskedIccid):null):
          p(tr('internet.no_subscription')),
        source.subscription?.history?.length?div({class:'info-history'},
          strong(tr('internet.subscription_history')),
          ol(...source.subscription.history.map(e=>li(`${tr(e.kind==='profile_installed'?'internet.event.installed':'internet.event.assigned')} · +${e.atMs} ms`)))):null):null,
      section({class:'info-panel'},h3(tr('internet.equipment')),
        source.equipment?dl({class:'info-facts'},fact(tr('internet.equipment'),source.equipment.name),
          fact(tr('internet.device_status'),source.equipment.status??tr('internet.unknown_value'))):p(tr('internet.no_equipment'))),
      section({class:'info-panel'},h3(tr('internet.card.performance')),
        div({class:'source-focused-charts'},
          div(h3(tr('internet.card.capacity')),
            source.measurements.capacityHistory.length?
              renderTrafficChart(source.measurements.capacityHistory,{
                title:`${displayName}: ${tr('internet.card.capacity')}`,key:source.key+':capacity:focused',
                placement:'internet.source.capacity.glance',detail,messages,nowMs:source.evidence.atMs}):
              p({class:'info-note'},tr('internet.card.no_speedtest'))),
          div(h3(tr('internet.card.usage')),
            renderTrafficChart(source.measurements.history,{
              title:`${displayName}: ${tr('internet.card.usage')}`,key:source.key+':usage:focused',
              placement:'internet.source.usage.glance',detail,messages,nowMs:source.evidence.atMs}))),
        (detail==='expert'||detail==='detailed')?section({class:'source-advanced-traffic'},
          h3(tr('internet.card.upload_advanced')),
          renderTrafficChart(source.measurements.history,{title:`${displayName} traffic`,key:source.key+':upload',
            placement:'internet.source.workspace',detail,messages,nowMs:source.evidence.atMs})):null,
        h3(tr('internet.card.networks')),
        source.networks.length?ul(...source.networks.map(n=>li(n.name))):p(tr('internet.no_networks'))),
      section({class:'info-panel'},h3(tr('internet.evidence')),
        dl({class:'info-facts'},fact(tr('internet.data_source'),source.evidence.origin),
          fact(tr('internet.scenario_time'),source.evidence.atMs===null?tr('internet.unknown_value'):`+${source.evidence.atMs} ms`)),
        (detail==='expert'||detail==='detailed')&&source.connection.signalRsrpDbm!==null?dl({class:'info-facts'},
          fact(tr('internet.signal_rsrp'),`${source.connection.signalRsrpDbm} dBm`)):null,
        isCellular&&(detail==='expert'||detail==='detailed')&&source.measurements.signalHistory.length>=2?
          renderObservationChart(source.measurements.signalHistory,{
            title:tr('chart.internet.source_signal'),
            key:source.key+':signal',placement:'internet.source.signal',detail,messages,nowMs:source.evidence.atMs}):null)));
}
export function renderFacetInspector(facet,{messages={}}={}){
  const tr=key=>infoText(messages,key);
  return section({class:'facet-inspector','aria-label':facet.label},
    h2(facet.label),
    p(tr('internet.facet_description')),
    dl({class:'info-facts'},
      fact(tr('internet.facet.resource'),facet.resource),fact(tr('internet.facet.information'),facet.information.join(' · ')),
      fact(tr('internet.facet.proposed_controls'),facet.control.join(' · ')),fact(tr('internet.facet.related'),facet.related.join(' · ')),
      fact(tr('internet.facet.glance'),facet.glance.visual),fact(tr('internet.facet.sections'),facet.workspace.sections.join(' · '))));
}
export function renderNetworkSummary(resource,{compact=false,messages}={}) {
  const info=networkGlance(resource);
  const tr=key=>infoText(messages,key);
  const health=tr(({healthy:'internet.network_operating',degraded:'ui.status_bad',unavailable:'internet.unavailable',unknown:'internet.unknown'})[info.health]||'internet.unknown');
  return article({class:'info-summary','aria-label':`${info.name}: ${health}`},
    div({class:'info-summary-heading'},strong(info.name),span({class:'info-state'},health)),
    compact?null:dl({class:'info-facts'},
      fact(tr('network.clients'),info.clients==null?tr('internet.unknown'):String(info.clients)),
      fact(tr('network.internet'),tr('enum.network.internet.'+info.internet))));
}
