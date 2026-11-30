/** One semantic resource graph, composed into Overview, Internet and workspaces. */
import van from '../vendor/van-1.6.2.min.js';
import {createInternetSourceCollection} from './internet-source-collection.js';
import {projectInternetSources,internetWorkspace} from './internet-model.js';
import {renderConnectionFlow,renderUplinkWorkspace,renderNetworkSummary,infoText} from './information.js';
import {renderInternetHero} from './internet-visuals.js';
import {renderRoutingPolicyWorkspace} from './internet-policy-view.js';
import {t,formatMessage} from './i18n.js';
const {button,div,h1,h2,p,section,small,strong,ul,li,bdi,span}=van.tags;
const entries=(resources,prefix)=>Object.entries(resources||{}).filter(([key])=>key.startsWith(prefix));
function modelFor(state){return projectInternetSources(state.resources.val,{
  selectedUplink:state.simulation.val?.selected_uplink,atMs:state.simulation.val?.at_ms,
  simulated:state.simulation.val?.simulated===true,
  history:state.simulation.val?.connectivity_history||[],
  signalHistory:state.simulation.val?.signal_history||{}});}
function banner(state){
  const product=entries(state.resources.val,'product/')[0]?.[1];
  const internet=product?.state?.internet;
  const health=product?.state?.health;
  const tr=key=>t(state.messages.val,key);
  return section({class:'product-banner'},
    h2(tr(health==='healthy'?'overview.product_healthy':health==='degraded'?'overview.product_degraded':'overview.product_unknown')),
    p(tr(internet==='available'?'overview.internet_available':internet==='unavailable'?
      'overview.internet_unavailable':'overview.internet_unknown')));
}
export function renderOverview({state,onSelect,onSeeAll}){
  const model=modelFor(state);
  const tr=key=>t(state.messages.val,key);
  return section({class:'product-overview'},
    h1({tabindex:'-1','data-view-heading':''},tr('nav.overview')),banner(state),
    renderInternetHero(model,{compact:true,onOpen:onSeeAll,messages:state.messages.val}),
    section({class:'product-section'},h2(tr('nav.local_networks')),
      div({class:'info-collection'},...entries(state.resources.val,'local-network/').map(([,r])=>renderNetworkSummary(r,{
        compact:false,messages:state.messages.val})))),
    section({class:'product-section'},h2(tr('overview.help_and_support')),
      p(tr('overview.help_guidance'))));
}
export function renderInternetSources({state,focus=null,onSelect,onBack,onManage,onPolicyChange,onApplyPolicy,onDiscardPolicy,detail='normal'}){
  const model=modelFor(state),messages=state.messages.val,tr=key=>t(messages,key);
  if(focus==='policy'){
    return section({class:'product-overview'},renderRoutingPolicyWorkspace(model,{
      messages, draft:state.routingDraft.val?.routing,dirty:state.routingDraft.val?.dirty===true,
      canEdit:state.permissions.val['internet-routing-policy/default']?.routing_manage===true,
      onChange:onPolicyChange,onApply:onApplyPolicy,onDiscard:onDiscardPolicy,
      submitting:state.routingBusy.val,error:state.routingError.val,notice:state.routingNotice.val,onBack}));
  }
  if(focus){
    const source=internetWorkspace(model,focus);
    return section({class:'product-overview'},source?
      renderUplinkWorkspace(source,model,{onBack,onManage,messages,detail}):
      section(h1({tabindex:'-1','data-view-heading':''},tr('internet.no_connection')),
        p(tr('internet.not_in_projection')),
        onBack?button({type:'button',class:'back-link',onclick:onBack},tr('internet.back')):null));
  }
  return section({class:'product-overview internet-sources-page'},
    h1({tabindex:'-1','data-view-heading':''},tr('internet.page_title')),
    p({class:'muted'},tr('internet.page_description')),
    renderInternetHero(model,{messages}),
    section({class:'product-section'},h2(tr('internet.current_connections')),
      model.uplinks.length?createInternetSourceCollection(model.uplinks,{messages,onOpen:onSelect}).node:p(infoText(messages,'internet.empty'))),
    section({class:'product-section internet-subscription-summary'},h2(tr('internet.remembered_subscriptions')),
      model.subscriptions.length?ul(...model.subscriptions.map(s=>
        li(strong(s.name),
          small(tr(s.kind==='physical'?'internet.subscription.physical':'internet.subscription.esim-profile'),' · ',
            tr(s.enabled===false?'internet.subscription_disabled':s.available===true?'internet.available':s.available===false?'internet.unavailable':'internet.subscription_unknown_status'),' · ',
            s.uplink?bdi({dir:'auto'},s.uplink):tr('internet.not_assigned')),
          s.history.length?small(formatMessage(messages,'internet.recorded_events',{count:s.history.length})):null))):
        p(tr('internet.no_subscriptions'))),
    section({class:'product-section info-policy-summary'},h2(tr('internet.multiwan_title')),
      model.policy?div({class:'info-panel'},
        p(formatMessage(messages,'internet.selection_count',{strategy:tr('routing.strategy.'+model.policy.strategy),count:model.policy.order.length})),
        p(formatMessage(messages,'internet.policy_status',{status:tr('enum.policy.reconciliation.'+model.policy.reconciliation),source:model.selected?.name||tr('internet.none_selected')})),
        onManage?button({class:'primary',type:'button',onclick:onManage},tr('internet.manage_routing')):null):p(infoText(messages,'internet.no_policy'))),
    section({class:'product-section'},h2(tr('internet.vpn_title')),
      p(tr('internet.vpn_absent'))));
}
