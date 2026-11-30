/** Routing-policy control workspace. Information remains alongside editing.
 * The caller owns drafts and operation submission; no bus calls or authority here. */
import van from '../vendor/van-1.6.2.min.js';
import {projectPolicyImpact,routingDraft} from './internet-model.js';
import {renderTrafficChart} from './internet-visuals.js';
import {t,formatMessage} from './i18n.js';
const {button,div,fieldset,h2,h3,input,label,legend,li,p,section,select,option,small,strong,ul}=van.tags;
export function updateRoutingDraft(draft,update){
  if(!draft)return null;
  const next=routingDraft(draft);
  if(update.strategy)next.strategy=update.strategy;
  if(update.eligible){next.eligibility[update.eligible.key]=update.eligible.value;}
  if(update.promote){
    if(!next.priority.includes(update.promote))return next;
    next.priority=[update.promote,...next.priority.filter(k=>k!==update.promote)];
  }
  return next;
}
export function routingDraftValid(draft,model){
  if(!draft||!['prefer-first','balanced','failover-only'].includes(draft.strategy))return false;
  if(draft.priority.length!==model.uplinks.length||new Set(draft.priority).size!==model.uplinks.length)return false;
  return model.uplinks.every(s=>draft.priority.includes(s.key)&&typeof draft.eligibility[s.key]==='boolean')&&
    model.uplinks.some(s=>draft.eligibility[s.key]===true);
}
export function renderRoutingPolicyWorkspace(model,{draft,dirty=false,canEdit=false,onChange,onApply,onDiscard,submitting=false,error='',notice='',onBack,preview=false,messages={}}={}){
  const tr=key=>t(messages,key),fmt=(key,values)=>formatMessage(messages,key,values);
  const current=model.policy;
  if(!current)return section({class:'info-panel'},h2(tr('resource.internet_routing_policy')),p(tr('routing.missing')));
  const policy=draft||routingDraft(current.requested||current.routing);
  const impact=projectPolicyImpact(model,policy);
  const proposed=model.uplinks.find(s=>s.key===impact.candidate);
  const safe=routingDraftValid(policy,model);
  const currentName=model.selected?.name||tr('internet.none_selected');
  return section({class:'internet-policy-workspace'},
    onBack?button({type:'button',class:'back-link',onclick:onBack},tr('internet.back')):null,
    div({class:'internet-policy-heading'},
      div(h2({tabindex:'-1','data-view-heading':''},tr('routing.title')),
        p(tr('routing.explain'))),
      small({class:'internet-policy-phase'},fmt('routing.reconciliation',{value:tr('enum.policy.reconciliation.'+current.reconciliation)}))),
    div({class:'internet-policy-grid'},
      section({class:'info-panel internet-policy-editor'},h3(tr('routing.proposed')),
        p({class:'info-note'},tr('routing.draft_hint')),
        fieldset({disabled:!canEdit||submitting,class:'internet-policy-fields'},
          legend(tr('routing.behaviour')),
          label(tr('routing.selection_method'),select({value:policy.strategy,onchange:e=>onChange?.(updateRoutingDraft(policy,{strategy:e.target.value}))},
            option({value:'prefer-first',selected:policy.strategy==='prefer-first'},tr('routing.prefer_first')),
            option({value:'failover-only',selected:policy.strategy==='failover-only'},tr('routing.failover')),
            option({value:'balanced',selected:policy.strategy==='balanced'},tr('routing.balanced')))),
          div({class:'internet-policy-source-list'},strong(tr('routing.allowed_paths')),
            ...policy.priority.map((key,i)=>{
              const source=model.uplinks.find(s=>s.key===key);if(!source)return null;
              const itemId=`routing-${source.id}`;
              return div({class:'internet-policy-source'},
                label({for:itemId},input({id:itemId,type:'checkbox',checked:policy.eligibility[key]===true,
                  onchange:e=>onChange?.(updateRoutingDraft(policy,{eligible:{key,value:e.target.checked}}))}),
                  strong(source.name),small(`${tr('internet.'+source.availability)} · ${tr(source.routing.selected?'routing.currently_selected':'routing.not_selected')}`)),
                button({type:'button',class:'quiet',disabled:i===0,
                  onclick:()=>onChange?.(updateRoutingDraft(policy,{promote:key}))},i===0?tr('routing.preferred'):tr('routing.prefer_this')));
            }))),
        preview?p({class:'internet-control-disclaimer'},tr('routing.preview_notice')):null,
        !canEdit&&!preview?p({class:'internet-control-disclaimer'},
          tr('routing.no_grant')):null,
        !safe?p({class:'internet-control-warning',role:'alert'},tr('routing.invalid')):null,
        dirty?p({class:'internet-control-warning'},tr('routing.unsaved')):null,
        notice?p({class:'internet-control-notice',role:'status'},notice):null,
        error?p({class:'internet-control-warning',role:'alert'},error):null,
        div({class:'internet-policy-actions'},
          button({type:'button',class:'primary',disabled:!canEdit||!safe||!dirty||submitting||!onApply,
            onclick:()=>onApply?.(policy)},tr(submitting?'routing.submitting':'routing.review_submit')),
          button({type:'button',class:'quiet',disabled:!dirty||submitting,onclick:()=>onDiscard?.()},tr('routing.discard')))),
      section({class:'internet-policy-context'},
        section({class:'info-panel'},h3(tr('routing.conditions')),
          ul({class:'internet-policy-context-list'},...model.uplinks.map(s=>li(
            strong(s.name),small(`${tr('internet.'+s.availability)} · ${tr(s.routing.eligible===false?'routing.status.excluded':s.routing.selected?'routing.status.selected':'routing.status.standby')}`)))),
          renderTrafficChart(model.history,{compact:true,title:tr('internet.chart_traffic'),placement:'internet.hero',nowMs:model.atMs})),
        section({class:'info-panel'},h3(tr('routing.impact')),
          p({class:'info-note'},fmt('routing.selected_now',{source:currentName})),
          p({class:'info-note'},fmt('routing.selected_under_proposal',{source:proposed?.name||tr('routing.no_usable')})),
          p({class:'info-note'},tr('routing.impact.'+impact.code)),
          p({class:'internet-control-disclaimer'},tr('routing.prediction_disclaimer'))),
        section({class:'info-panel'},h3(tr('routing.states')),
          p({class:'info-note'},fmt('routing.requested',{value:current.requested?.strategy?tr('routing.strategy.'+current.requested.strategy):tr('internet.not_recorded')})),
          p({class:'info-note'},fmt('routing.effective',{value:current.routing?.strategy?tr('routing.strategy.'+current.routing.strategy):tr('internet.unknown')})),
          p({class:'info-note'},fmt('routing.applied',{value:current.appliedRouting?.strategy?tr('routing.strategy.'+current.appliedRouting.strategy):tr('internet.status_not_confirmed')})),
          p({class:'info-note'},fmt('routing.observed',{source:currentName})),
          p({class:'info-fixture'},tr('routing.current_observation'))))));
}
