/** Development-only workbench inside the actual application; previews cannot submit. */
import van from '../vendor/van-1.6.2.min.js';
import {createInternetSourceCollection} from './internet-source-collection.js';
import {WORKBENCH_PANELS} from './router.js';
import {renderBandwidthWorkshop} from './bandwidth-workshop.js';
import {renderToolkitShowcase} from './toolkit-showcase.js';
import {renderTypographyShowcase} from './typography-showcase.js';
import {resolveTypography} from './ui-typography.js';
import {writingContext,notifyDirectionChange} from './writing-context.js';
import {validateFacets} from './facets.js';
import {SCENARIO_STATES,syntheticInternet} from './workbench-fixtures.js';
import {projectInternetSources,internetWorkspace,routingDraft as copyRouting} from './internet-model.js';
import {renderInternetHero} from './internet-visuals.js';
import {renderRoutingPolicyWorkspace} from './internet-policy-view.js';
import {renderConnectionFlow,renderUplinkWorkspace,renderFacetInspector} from './information.js';
import {t} from './i18n.js';
const {button,div,h1,h2,label,nav,option,p,section,select}=van.tags;
const NAMES={bandwidth:'workbench.bandwidth',components:'workbench.components',resources:'workbench.resources',appearance:'workbench.appearance'};
export function renderWorkbench({manifest,state,panel='bandwidth',onPanel,onExit}){
  if(!WORKBENCH_PANELS.includes(panel))throw Error(`Unsupported workbench panel: ${panel}`);
  const FACETS=validateFacets(manifest.resource_facets);
  const tr=key=>t(state.messages.val,key);
  const fixture=van.state('working'),width=van.state('phone'),detail=van.state('normal');
  const appearance=van.state('light'),typographyMode=van.state('baseline'),textSize=van.state(100);
  // Test layout direction independently of translation language. Never
  // replace the preview merely because direction changes.
  const previewDirection=van.state('auto');
  const focused=van.state('modem-primary'),previewRouting=van.state(null);
  const widths={phone:390,tablet:760,laptop:1100};
  const controls=div({class:'workbench-controls'},
    label(tr('workbench.preview_width'),select({value:()=>width.val,onchange:e=>width.val=e.target.value},
      ...Object.keys(widths).map(k=>option({value:k},k)))),
    label(tr('workbench.detail'),select({value:()=>detail.val,onchange:e=>detail.val=e.target.value},
      ...['essential','normal','expert'].map(k=>option({value:k},tr(k==='essential'?'ui.essential':'bandwidth.workshop.'+k))))),
    label(tr('workbench.state'),select({value:()=>fixture.val,onchange:e=>{fixture.val=e.target.value;previewRouting.val=null;}},
      ...SCENARIO_STATES.map(k=>option({value:k},tr('workbench.fixtures.'+k))))),
    label(tr('workbench.appearance_label'),select({value:()=>appearance.val,onchange:e=>appearance.val=e.target.value},
      option({value:'light'},tr('workbench.light')),option({value:'dark'},tr('workbench.dark')))),
    label(tr('workbench.typography'),select({value:()=>typographyMode.val,onchange:e=>typographyMode.val=e.target.value},
      ...manifest.toolkit.typography.workshop.modes.map(k=>option({value:k},k)))),
    label(tr('workbench.text_size'),select({value:()=>String(textSize.val),onchange:e=>textSize.val=Number(e.target.value)},
      ...manifest.toolkit.typography.workshop.text_size_percent.map(n=>option({value:String(n)},`${n}%`)))),
    label(tr('workbench.layout_direction'),select({value:()=>previewDirection.val,onchange:e=>{
      previewDirection.val=e.target.value;notifyDirectionChange();}},
      option({value:'auto'},tr('workbench.language_default')),option({value:'ltr'},tr('workbench.ltr')),
      option({value:'rtl'},tr('workbench.rtl')))));
  function semanticPreview({workspace=true}={}){
    const s=syntheticInternet(fixture.val),model=projectInternetSources(s.resources,s);
    return div({class:'workbench-preview-content'},
      renderInternetHero(model,{compact:detail.val==='essential',messages:state.messages.val}),
      renderConnectionFlow(model,{onOpen:id=>focused.val=id,messages:state.messages.val}),
      createInternetSourceCollection(model.uplinks,{messages:state.messages.val,onOpen:id=>focused.val=id}).node,
      workspace?renderUplinkWorkspace(internetWorkspace(model,focused.val)||model.uplinks[0],model,{
        messages:state.messages.val,detail:detail.val}):null,
      workspace?renderRoutingPolicyWorkspace(model,{
        messages:state.messages.val,draft:previewRouting.val||copyRouting(model.policy?.routing),
        dirty:previewRouting.val!==null,canEdit:true,preview:true,
        onChange:next=>previewRouting.val=next,onDiscard:()=>previewRouting.val=null
      }):null);
  }
  const body=()=>{
    if(panel==='bandwidth')return renderBandwidthWorkshop(manifest,state);
    if(panel==='components')return section({class:'workbench-gallery'},
      h2(tr('workbench.gallery')),semanticPreview({workspace:false}),
      renderToolkitShowcase({toolkit:manifest.toolkit,messages:state.messages}));
    if(panel==='resources')return section({class:'workbench-gallery'},
      h2(tr('workbench.facets')),
      ...['internet.uplink.connectivity','internet.uplink.routing','internet.uplink.subscription','local-network.bandwidth']
        .map(id=>renderFacetInspector(FACETS[id],{messages:state.messages.val})),semanticPreview());
    return section({class:'workbench-gallery'},h2(tr('workbench.typography_heading')),
      renderTypographyShowcase({typography:manifest.toolkit.typography,state}),semanticPreview());
  };
  return section({class:'workbench-page'},
    div({class:'workbench-page-heading'},
      h1({tabindex:'-1','data-view-heading':''},tr('workbench.name')),
      p(tr('workbench.description')),
      button({type:'button',class:'quiet',onclick:onExit},tr('workbench.return'))),
    nav({class:'workbench-tabs','aria-label':tr('workbench.areas')},
      ...WORKBENCH_PANELS.map(id=>button({type:'button',class:panel===id?'selected':'',
        'aria-current':panel===id?'page':null,onclick:()=>onPanel(id)},tr(NAMES[id])))),
    panel==='bandwidth'?null:controls,
    panel==='bandwidth'?body():div({class:()=>`workbench-preview workbench-${appearance.val}`,
      style:()=>`max-width:${widths[width.val]}px;${Object.entries(resolveTypography(manifest.toolkit.typography,state.locale.val,
        {mode:typographyMode.val,textSizePercent:textSize.val}).css).map(([k,v])=>`${k}:${v}`).join(';')}`,
      lang:()=>state.locale.val,dir:()=>previewDirection.val==='auto'?
        writingContext(manifest.toolkit.writing,state.locale.val).direction:previewDirection.val},body));
}
