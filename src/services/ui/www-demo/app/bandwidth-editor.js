/**
 * Generic VanJS renderer registry for the compiled Lua bandwidth editor.
 * This component creates local workshop drafts only. No Control submission.
 */
import van from '../vendor/van-1.6.2.min.js';
import {t} from './i18n.js';
import {applyDraft,expandPreset,matchPreset,rateFromDisplay,rateToDisplay,toSlider,fromSlider,sliderKeyRate,displaySliderPosition,
  visibleControl,evaluateReferences} from './bandwidth-model.js';
import {renderLayout,cardAttributes} from './ui-layout.js';
import {quantityField,segmentedChoice,fieldFeedback} from './ui-controls.js';
import {directionOf} from './writing-context.js';
const {a,article,button,dd,details,div,dl,dt,fieldset,form,h2,h3,input,label,legend,li,option,p,section,select,
  small,span,strong,summary,ul} = van.tags;
const textFrom=(messages,key)=>t(messages,key);
const number = (n,locale)=>new Intl.NumberFormat(locale).format(n);
const preciseNumber=(n,locale)=>new Intl.NumberFormat(locale,{maximumFractionDigits:6}).format(n);
const labelFor = (scope,id) => `bw-${scope}-${id}`;

/** The editor's controls, actions and grouping come from the manifest, never a screen template. */
export function renderBandwidthEditor({bundle,toolkit,draft,messages,writeAllowed=()=>true,related={},scope='workshop'}){
  const detail=van.state(draft.rawVal.view.detail);
  const sectionDetail={
    'per-client':van.state(draft.rawVal.view.section_details?.['per-client']||'normal'),
    'whole-network':van.state(draft.rawVal.view.section_details?.['whole-network']||'essential'),
  };
  const advancedOpen=van.state(draft.rawVal.view.section_advanced?.['per-client']||false);
  const notice=van.state(''), review=van.state(false);
  const initial=structuredClone(draft.rawVal.policy);
  const tx=key=>()=>textFrom(messages,key);
  const canWrite=()=>typeof writeAllowed==='function'?writeAllowed():Boolean(writeAllowed);
  function invoke(control,operation,args={}){
    try{
      const change=control?.on_change?.operation||operation;
      if(!change)throw Error('No registered action');
      const next=applyDraft(bundle,draft.rawVal,change,args,{canWrite:canWrite()});
      draft.val=next;
      detail.val=next.view.detail;
      for(const id of Object.keys(sectionDetail))sectionDetail[id].val=next.view.section_details[id];
      advancedOpen.val=next.view.section_advanced['per-client'];
      notice.val='';review.val=false;
      return true;
    }catch(err){notice.val=err.message;return false;}
  }
  function dispatch(operation,args={}){
    return invoke({on_change:{operation}},operation,args);
  }
  function formattedRate(bps){const unit=bps>=1000000?'Mbit/s':'kbit/s';return `${preciseNumber(bps/bundle.capabilities.rate_control.unit_bps[unit],draft.val.view.locale)} ${unit}`;}
  function presetSelector(control){
    const extended=control.type==='preset-choice';
    return fieldset({class:`bw-presets ${extended?'bw-presets-extended':'bw-presets-compact'}`},
      legend(tx(control.label)),
      div({class:'bw-presets-grid'},...bundle.capabilities.presets.map(preset=>{
        const id=labelFor(scope,`preset-${preset.id}-${control.type}`);
        return label({for:id,class:()=>`bw-preset ${matchPreset(bundle,draft.val.policy)===preset.id?'is-selected':''}`},
          input({id,name:`${scope}-preset`,type:'radio',value:preset.id,
            checked:()=>matchPreset(bundle,draft.val.policy)===preset.id,
            disabled:()=>!canWrite(),onchange:()=>invoke(control,null,{preset:preset.id})}),
          span({class:'bw-preset-copy'},
            strong(tx(preset.name_key)),
            extended?p({class:'bw-preset-description'},tx(preset.description_key)):null,
            small(()=>`${formattedRate(preset.download_kbit*1000)} ↓ · ${formattedRate(preset.upload_kbit*1000)} ↑`)));
      })));
  }
  function customSummary(control){
    return div({class:'bw-custom-summary',role:'status'},
      strong(tx(control.label)),
      p(()=>`${formattedRate(draft.val.policy.download.sustained_bps)} ↓ · ${formattedRate(draft.val.policy.upload.sustained_bps)} ↑`));
  }
  function rateEditor(control){
    const direction=control.on_change.direction,
      sliderId=labelFor(scope,`${direction}-slider`),
      errorId=labelFor(scope,`${direction}-error`),error=van.state(''),
      // Preserve the position the user is actually dragging. The committed
      // rate is snapped and must not pull the thumb backwards on each event.
      pendingPosition=van.state(null),
      r=bundle.capabilities.rate_control;
    function enter(value,unit){
      try{
        const bps=rateFromDisplay(value,unit,bundle);
        if(invoke(control,null,{direction,bps})){error.val='';return true;}
      }catch(e){error.val=textFrom(messages,'bandwidth.workshop.rate_error');}
      return false;
    }
    if(control.quantity_control!=='quantity-field'||control.unit_selector!=='segmented-choice')
      throw Error('Unsupported declared rate field composition');
    return fieldset({class:'bw-rate-editor'},
      legend(tx(control.label)),
      div({class:'bw-rate-value'},strong(()=>formattedRate(draft.val.policy[direction].sustained_bps)),
        small(tx('bandwidth.workshop.sustained'))),
      label({for:sliderId,class:'bw-sr-only'},tx(control.label)),
      input({id:sliderId,type:'range',class:'bw-log-slider',min:0,max:r.slider_steps,step:1,
        value:()=>displaySliderPosition(draft.val.policy[direction].sustained_bps,pendingPosition.val,bundle),
        disabled:()=>!canWrite(),
        'aria-valuetext':()=>formattedRate(draft.val.policy[direction].sustained_bps),
        oninput:e=>{
          const position=Number(e.target.value);
          pendingPosition.val=position;
          if(!invoke(control,null,{direction,bps:fromSlider(position,bundle)}))pendingPosition.val=null;
        },
        onchange:()=>{pendingPosition.val=null;},
        onpointercancel:()=>{pendingPosition.val=null;},
        onblur:()=>{pendingPosition.val=null;},
        onkeydown:e=>{const bps=sliderKeyRate(draft.val.policy[direction].sustained_bps,e.key,bundle,
          {inlineDirection:directionOf(e.currentTarget)});
          if(bps!==null){e.preventDefault();invoke(control,null,{direction,bps});}}}),
      quantityField({
        id:labelFor(scope,`${direction}-quantity`),
        label:tx('bandwidth.workshop.precise_rate'),
        unitLabel:tx('bandwidth.workshop.unit'),
        units:control.units,
        value:()=>rateToDisplay(draft.val.policy[direction].sustained_bps,draft.val.view.units[direction],bundle),
        unit:()=>draft.val.view.units[direction],
        disabled:()=>!canWrite(),invalid:()=>Boolean(error.val),describedBy:errorId,
        onCommit:enter,
        unitEntry:control.unit_entry,
        onUnitChange:value=>dispatch(control.unit_action.read_only_operation,{direction,value}),
        onSelectUnit:(text,unit)=>{
          const ok=dispatch(control.unit_action.operation,{direction,text,unit});
          error.val=ok?'':textFrom(messages,'bandwidth.workshop.rate_error');
          return ok;
        },
      }),
      fieldFeedback({id:errorId,message:()=>error.val,contract:control.feedback}));
  }
  function burstToggle(control){
    const id=labelFor(scope,'burst-standard');
    return label({class:'bw-check',for:id},
      input({id,type:'checkbox',checked:()=>draft.val.policy.download.burst_mode==='standard',
        disabled:()=>!canWrite(),onchange:e=>invoke(control,null,{direction:'download',mode:e.target.checked?'standard':'disabled'})}),
      span(tx(control.label)));
  }
  function customBurstSummary(control){
    return section({class:'bw-custom-burst'},
      strong(tx(control.label)),
      p(()=>`${textFrom(messages,'bandwidth.workshop.peak')}: ${formattedRate(draft.val.policy.download.peak_bps)} · ${textFrom(messages,'bandwidth.workshop.allowance')}: ${number(draft.val.policy.download.burst_budget_bytes,draft.val.view.locale)} bytes`),
      button({type:'button',class:'quiet',disabled:()=>!canWrite(),onclick:()=>invoke(control,null,{direction:'download',mode:'standard'})},
        tx('bandwidth.workshop.restore_standard')));
  }
  function customBurstFields(control){
    const peakId=labelFor(scope,'custom-peak'),budgetId=labelFor(scope,'custom-budget');
    const err=van.state('');
    return section({class:'bw-expert-controls'},
      h3(tx(control.label)),
      p({class:'bw-hint'},tx('bandwidth.workshop.custom_burst_note')),
      form({class:'bw-custom-burst-form',onsubmit:e=>{
        e.preventDefault();
        const peak=e.target.elements.namedItem('peak'),budget=e.target.elements.namedItem('budget');
        const ok=invoke(control,null,{direction:'download',peak_bps:Number(peak.value),burst_budget_bytes:Number(budget.value)});
        err.val=ok?'':notice.rawVal;
      }},
        div(label({for:peakId},tx('bandwidth.workshop.peak_bps')),
          input({id:peakId,name:'peak',type:'number',min:()=>draft.val.policy.download.sustained_bps,
            max:bundle.capabilities.rate_control.max_peak_bps,step:1,required:true,
            value:()=>draft.val.policy.download.peak_bps,disabled:()=>!canWrite()})),
        div(label({for:budgetId},tx('bandwidth.workshop.budget_bytes')),
          input({id:budgetId,name:'budget',type:'number',min:1,max:999999999,step:1,required:true,
            value:()=>draft.val.policy.download.burst_budget_bytes,disabled:()=>!canWrite()})),
        button({type:'submit',class:'quiet',disabled:()=>!canWrite()},tx('bandwidth.workshop.apply_custom'))),
      p({class:'bw-inline-error',role:'alert'},()=>err.val));
  }
  // Forward-looking contract preview. These fields belong to the proposed
  // shaping facet, not to a fixed list of operations exported by today's NET.
  // Do not present a fake save control until ui-mockup validates the matching
  // Intent operation and can reconcile it independently of the renderer.
  function technicalPreview(control){
    const policy=()=>draft.val.policy;
    if(control.type==='queue-discipline')return section({class:'bw-technical-preview'},
      h3(tx(control.label)),p(()=>policy().queue.discipline),
      small(tx('bandwidth.workshop.proposed_technical')));
    if(control.type==='htb-parameters')return section({class:'bw-technical-preview'},
      h3(tx(control.label)),
      dl({class:'bw-facts'},
        ...[['rate',()=>formattedRate(policy().download.sustained_bps)],
          ['ceil',()=>formattedRate(policy().download.peak_bps)],
          ['burst',()=>`${number(policy().download.burst_budget_bytes,draft.val.view.locale)} bytes`]]
          .map(([name,value])=>div(dt(name),dd(value)))),
      small(tx('bandwidth.workshop.proposed_technical')));
    const parameters=()=>policy().queue.parameters;
    return section({class:'bw-technical-preview'},h3(tx(control.label)),
      dl({class:'bw-facts'},...Object.keys(bundle.capabilities.default_fq_codel).map(key=>
        div(dt(key),dd(()=>String(parameters()[key]))))),
      small(tx('bandwidth.workshop.proposed_technical')));
  }
  function aggregateSummary(control){
    return div({class:'bw-aggregate-summary'},
      p({class:'bw-hint'},tx('bandwidth.workshop.aggregate_explain')),
      ...['download','upload'].map(direction=>div({class:'bw-aggregate-summary-line'},
        strong(tx(`bandwidth.${direction}`)),
        span(()=>draft.val.policy.aggregate?.[direction]?.limit_bps!=null
          ?formattedRate(draft.val.policy.aggregate[direction].limit_bps)
          :textFrom(messages,'bandwidth.workshop.unlimited')))));
  }
  function aggregateRate(control){
    const direction=control.on_change.direction,
      scoped=`aggregate-${direction}`,
      checkId=labelFor(scope,`aggregate-${direction}-enabled`),error=van.state(''),
      pendingPosition=van.state(null);
    const enabled=()=>draft.val.policy.aggregate?.[direction]?.limit_bps!=null;
    const current=()=>draft.val.policy.aggregate?.[direction]?.limit_bps;
    const suggested=()=>current()??Math.max(bundle.capabilities.rate_control.min_bps,
      draft.val.policy[direction].sustained_bps);
    const r=bundle.capabilities.rate_control;
    function commit(value,unit){
      try{
        const bps=rateFromDisplay(value,unit,bundle);
        if(invoke(control,null,{direction,bps})){error.val='';return true;}
      }catch(e){error.val=textFrom(messages,'bandwidth.workshop.rate_error');}
      return false;
    }
    return fieldset({class:'bw-aggregate'},
      legend(tx(control.label)),
      label({class:'bw-check',for:checkId},
        input({id:checkId,type:'checkbox',checked:enabled,disabled:()=>!canWrite(),onchange:e=>{
          invoke(control,null,{direction,bps:e.target.checked?suggested():null});
        }}),span(tx('bandwidth.workshop.aggregate_enabled'))),
      div({class:'bw-aggregate-rate',hidden:()=>!enabled()},
        label({class:'bw-sr-only',for:labelFor(scope,`${scoped}-slider`)},tx(control.label)),
        input({id:labelFor(scope,`${scoped}-slider`),type:'range',class:'bw-log-slider',
          min:0,max:r.slider_steps,step:1,disabled:()=>!canWrite()||!enabled(),
          value:()=>displaySliderPosition(current()||r.min_bps,pendingPosition.val,bundle),
          'aria-valuetext':()=>enabled()?formattedRate(current()):'',
          oninput:e=>{
            const position=Number(e.target.value);
            pendingPosition.val=position;
            if(!invoke(control,null,{direction,bps:fromSlider(position,bundle)}))pendingPosition.val=null;
          },
          onchange:()=>{pendingPosition.val=null;},
          onpointercancel:()=>{pendingPosition.val=null;},
          onblur:()=>{pendingPosition.val=null;},
          onkeydown:e=>{const bps=sliderKeyRate(current()||r.min_bps,e.key,bundle,
            {inlineDirection:directionOf(e.currentTarget)});
          if(bps!==null){e.preventDefault();invoke(control,null,{direction,bps});}}}),
        quantityField({id:labelFor(scope,`${scoped}-quantity`),
          label:tx('bandwidth.workshop.precise_rate'),unitLabel:tx('bandwidth.workshop.unit'),
          units:control.units,unitEntry:control.unit_entry,
          value:()=>rateToDisplay(current()||r.min_bps,draft.val.view.units[scoped],bundle),
          unit:()=>draft.val.view.units[scoped],disabled:()=>!canWrite()||!enabled(),
          invalid:()=>Boolean(error.val),onCommit:commit,
          onUnitChange:value=>dispatch(control.unit_action.read_only_operation,{direction:scoped,value}),
          onSelectUnit:(text,unit)=>{
            const ok=dispatch(control.unit_action.operation,{direction:scoped,text,unit});
            error.val=ok?'':textFrom(messages,'bandwidth.workshop.rate_error');
            return ok;
          }})),
      fieldFeedback({message:()=>error.val,contract:control.feedback}));
  }
  function evidence(control){
    return section({class:'bw-evidence'},h3(tx(control.label)),
      dl({class:'bw-facts'},
        ...control.sources.map(source=>div(
          dt(tx(`bandwidth.workshop.evidence.${source}`)),
          dd(source==='draft'?()=>`${formattedRate(draft.val.policy.download.sustained_bps)} ↓ · ${formattedRate(draft.val.policy.upload.sustained_bps)} ↑`:
            tx('bandwidth.workshop.no_evidence'))))));
  }
  function transitionControl(control){
    return button({type:'button',class:'quiet bw-open-detail',onclick:()=>{
      if(invoke(control,null,{value:control.target})){
        queueMicrotask(()=>document.querySelector(`#${labelFor(scope,'detail-switch')}`)?.focus());
      }
    }},tx(control.label));
  }
  const types={
    'preset-choice':presetSelector,'preset-compact':presetSelector,'custom-summary':customSummary,
    'detail-transition':transitionControl,'log-rate':rateEditor,
    'standard-burst-toggle':burstToggle,'custom-burst-summary':customBurstSummary,
    'custom-burst-fields':customBurstFields,'htb-parameters':technicalPreview,'queue-discipline':technicalPreview,
    'fq-codel-parameters':technicalPreview,'aggregate-rate':aggregateRate,'aggregate-summary':aggregateSummary,'policy-evidence':evidence,
  };
  function renderControl(control){
    const renderer=types[control.type];if(!renderer)throw Error(`Unsupported declared bandwidth control: ${control.type}`);
    if(control.when)return div({class:'bw-conditional'},()=>visibleControl(control,draft.val,bundle)?renderer(control):null);
    if(control.requires&&!bundle.capabilities.supported[control.requires]&&
      !['read-only','preview'].includes(control.otherwise))return null;
    return renderer(control);
  }
  function contextLinks(level){
    return section({class:'bw-context','aria-label':tx('bandwidth.workshop.context')},
      ()=>{
        const refs=evaluateReferences(bundle,draft.val,related);
        return div(...refs.filter(x=>x.id==='wan-capacity'||level==='expert').map(result=>{
          if(!result.items.length)return null;
          return article({class:`bw-reference ${result.severity==='warning'?'bw-reference-warning':''}`},
            strong(tx(result.ref.label)),
            ...result.items.map(item=>p({class:'bw-ref-item'},
              `${item.name}: ${item.limit_kbit!=null?formattedRate(item.limit_kbit*1000):item.description||''}`)),
            small(tx('bandwidth.workshop.cross_link_notice')));
        }));
      });
  }
  function bodyForLevel(level){
    const presentation=bundle.editor.presentations[level];
    const controls=new Map((presentation.extends==='normal'
      ?bundle.editor.presentations.normal.controls:presentation.controls||[])
      .map(control=>[control.id,control]));
    const sections=new Map((presentation.sections||[]).map(group=>[group.id,group]));
    const composition=(layout,excluded=[])=>renderLayout(layout,{
      control:id=>{
        const declared=controls.get(id);
        if(!declared)throw Error(`Undeclared control reference: ${id}`);
        return renderControl(declared);
      },
      section:id=>{
        const group=sections.get(id);
        if(!group)throw Error(`Undeclared section reference: ${id}`);
        return fieldset({class:'bw-expert-section'},legend(tx(group.label)),...group.controls.map(renderControl));
      },
      presentation:(ref,exclude)=>{
        if(ref!=='normal')throw Error(`Undeclared composition: ${ref}`);
        return composition(bundle.editor.presentations.normal.layout,exclude);
      },
      translate:key=>textFrom(messages,key),excluded,toolkit,
    });
    return section({class:`bw-view bw-view-${level}`,'aria-label':tx(`bandwidth.workshop.${level}`)},
      composition(presentation.layout),contextLinks(level));
  }
  function reviewSection(){
    return section({class:'bw-review',role:'region','aria-label':tx('bandwidth.workshop.review')},
      h3(tx('bandwidth.workshop.review')),
      p(tx('bandwidth.workshop.review_note')),
      dl({class:'bw-facts'},
        div(dt(tx('bandwidth.workshop.original')),dd(`${number(initial.download.sustained_bps/1000,draft.val.view.locale)} / ${number(initial.upload.sustained_bps/1000,draft.val.view.locale)} kbit/s`)),
        div(dt(tx('bandwidth.workshop.proposed')),dd(()=>`${formattedRate(draft.val.policy.download.sustained_bps)} / ${formattedRate(draft.val.policy.upload.sustained_bps)}`)),
        div(dt(tx('bandwidth.workshop.burst_mode')),dd(()=>textFrom(messages,`bandwidth.workshop.burst.${draft.val.policy.download.burst_mode}`))),
        div(dt(tx('bandwidth.workshop.total_rate')),dd(()=>{
          const aggregate=draft.val.policy.aggregate;
          return ['download','upload'].map(d=>`${d}: ${aggregate?.[d]?.limit_bps!=null?formattedRate(aggregate[d].limit_bps):'—'}`).join(' · ');
        }))),
      p({class:'bw-preview-only'},tx('bandwidth.workshop.not_submitted')));
  }
  function renderWorkspace(spec){
    const selected=sectionDetail[spec.id];
    const controls=new Map();
    for(const level of ['essential','normal'])for(const control of bundle.editor.presentations[level].controls)
      controls.set(`${level}.${control.id}`,control);
    for(const group of bundle.editor.presentations.expert.sections)
      for(const control of group.controls)controls.set(`expert.${control.id}`,control);
    function workspaceBody(level){
      return renderLayout(spec[level],{toolkit,control:id=>{
        const control=controls.get(id);
        if(!control)throw Error(`Undeclared workspace control: ${id}`);
        return renderControl(control);
      }});
    }
    const advanced=bundle.editor.presentations.expert.sections.find(s=>s.id===spec.advanced?.section);
    const options=['essential','normal'];
    return section({...cardAttributes(spec.card,toolkit),class:'bw-workspace ui-card','aria-label':tx(spec.label)},
      div({class:'bw-workspace-head'},h3(tx(spec.label)),
        div({class:'bw-scope-detail'},
          segmentedChoice({id:labelFor(scope,`${spec.id}-detail`),
            label:tx('bandwidth.workshop.detail_level'),
            values:options,labels:options.map(level=>tx(`bandwidth.workshop.${level}`)),
            value:()=>selected.val,onChange:value=>dispatch('set-section-detail',{section:spec.id,value})}))),
      div({class:'bw-workspace-body'},()=>workspaceBody(selected.val)),
      // Advanced shaping belongs to Normal, never the Essential presentation.
      // It remains the same editor state and does not mutate the policy.
      advanced?div({class:'bw-advanced-disclosure',hidden:()=>selected.val!=='normal'},
        button({type:'button',class:'quiet',
          'aria-expanded':()=>String(advancedOpen.val),
          onclick:()=>dispatch('set-section-advanced',{section:spec.id,value:!advancedOpen.val})},
          tx(spec.advanced.label),span({class:'bw-disclosure-indicator'},()=>advancedOpen.val?'−':'+')),
        div({class:'bw-advanced-content',hidden:()=>!advancedOpen.val},
          fieldset({class:'bw-expert-section'},legend(tx(advanced.label)),
            ...advanced.controls.map(renderControl)))):null);
  }
  return section({class:'bw-editor', 'data-bandwidth-editor':'v4'},
    div({class:'bw-editor-top'},
      h2(tx('bandwidth.workshop.title')),
      span({class:'bw-draft-status',role:'status'},()=>draft.val.dirty?textFrom(messages,'bandwidth.workshop.unsaved'):textFrom(messages,'bandwidth.workshop.unchanged'))),
    p({class:'bw-hint'},tx('bandwidth.workshop.scope_description')),
    div({class:`bw-workspaces ui-${bundle.editor.workspaces.layout}`,
      style:`--ui-layout-gap:var(--ui-space-${bundle.editor.workspaces.gap})`},
      ...bundle.editor.workspaces.sections.map(renderWorkspace)),
    contextLinks('normal'),
    div({class:'bw-workshop-actions'},
      button({type:'button',class:'primary',onclick:()=>review.val=!review.rawVal},
        ()=>review.val?textFrom(messages,'bandwidth.workshop.close_review'):textFrom(messages,'bandwidth.workshop.review')),
      button({type:'button',class:'quiet',onclick:()=>{
        draft.val={...draft.rawVal,policy:structuredClone(initial),dirty:false};review.val=false;notice.val='';
      }},tx('bandwidth.workshop.reset'))),
    div({class:'bw-inline-error',role:'alert','aria-live':'polite'},()=>notice.val),
    div(()=>review.val?reviewSection():null));
}
