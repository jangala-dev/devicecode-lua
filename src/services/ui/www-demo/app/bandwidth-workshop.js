/** Development-only bandwidth editor fixture, embedded in the shared application shell. */
import van from '../vendor/van-1.6.2.min.js';
import {validateManifest,expandPreset,newDraft,applyDraft} from './bandwidth-model.js';
import {renderBandwidthEditor} from './bandwidth-editor.js';
import {validateToolkit} from './ui-layout.js';
import {renderToolkitShowcase} from './toolkit-showcase.js';
import {setLocale} from './i18n.js';
import {resolveTypography} from './ui-typography.js';
import {writingContext,notifyDirectionChange} from './writing-context.js';
import {renderTypographyShowcase} from './typography-showcase.js';
const {a,aside,div,h1,label,option,p,section,select,small,span,strong} = van.tags;

export function renderBandwidthWorkshop(manifest,state){
  const bundle=validateManifest(manifest.network_bandwidth);
  const toolkitTokens=validateToolkit(manifest.toolkit);
  const fixture=van.state('normal-hd');
  // Interaction mode does not impose a width: the preview-width control owns it.
  const device=van.state('laptop');
  const previewWidth=van.state('auto');
  const previewZoom=van.state('1');
  const previewDirection=van.state('auto');
  const typographyMode=van.state('candidate'); // workshop experiment, not the product default
  const textSizePercent=van.state(100);
  const widths={auto:null,narrow:320,phone:390,tablet:760,wide:1100};
  const readonly=van.state(false);
  const tx=key=>()=>state.messages.val[key]||key;
  function fixturePolicy(id){
    const preset=id==='text-voice'||id==='fast-4k'?id:'normal-hd';
    let draft=newDraft(bundle,expandPreset(bundle,preset),{
      detail:'normal',locale:state.locale.rawVal,layout:device.rawVal});
    if(id==='custom-burst')draft=applyDraft(bundle,draft,'set-custom-burst',
      {direction:'download',peak_bps:5000000,burst_budget_bytes:350000},{canWrite:true});
    if(id==='wan-constrained')draft=applyDraft(bundle,draft,'set-aggregate-limit',
      {direction:'download',bps:20000000},{canWrite:true});
    draft.dirty=false;
    return draft;
  }
  const draft=van.state(fixturePolicy(fixture.rawVal));
  const related={eligibleUpstreams:[{id:'internet-connection/mobile-demo',name:'Mobile data (fixture)',limit_kbit:10000}],
    radios:[{id:'device/radio-demo',name:'Radio 1 (fixture)',description:'2.4 GHz'}]};
  function changeFixture(id){
    fixture.val=id;readonly.val=id==='read-only';
    draft.val=fixturePolicy(id);
  }
  const cssText=tokens=>Object.entries(tokens).map(([key,value])=>`${key}:${value}`).join(';');
  return div({class:'bw-workshop-root',style:cssText(toolkitTokens)},
    section({class:'bw-workshop-main'},
      h1(tx('bandwidth.workshop.page_title')),
      p({class:'bw-workshop-disclaimer'},tx('bandwidth.workshop.disclaimer')),
      section({class:'bw-workshop-fixtures','aria-label':tx('bandwidth.workshop.fixtures')},
        label({for:'bw-fixture'},tx('bandwidth.workshop.fixture')),
        select({class:'ui-native-select',id:'bw-fixture',value:()=>fixture.val,onchange:e=>changeFixture(e.target.value)},
          ...['normal-hd','text-voice','fast-4k','custom-burst','wan-constrained','read-only'].map(id=>
            option({value:id},tx(`bandwidth.workshop.fixture.${id}`)))),
        label({for:'bw-preview-device'},tx('bandwidth.workshop.preview_layout')),
        select({class:'ui-native-select',id:'bw-preview-device',value:()=>device.val,onchange:e=>{
          device.val=e.target.value;
          draft.val=applyDraft(bundle,draft.rawVal,'set-layout',{value:e.target.value});
        }},option({value:'phone',selected:()=>device.val==='phone'},tx('bandwidth.workshop.phone')),
        option({value:'laptop',selected:()=>device.val==='laptop'},tx('bandwidth.workshop.laptop'))),
        label({for:'bw-preview-width'},tx('bandwidth.toolkit.width')),
        select({class:'ui-native-select',id:'bw-preview-width',value:()=>previewWidth.val,onchange:e=>previewWidth.val=e.target.value},
          ...Object.keys(widths).map(id=>option({value:id},tx(`bandwidth.toolkit.width.${id}`)))),
        label({for:'bw-preview-direction'},tx('workbench.layout_direction')),
        select({class:'ui-native-select',id:'bw-preview-direction',value:()=>previewDirection.val,
          onchange:e=>{previewDirection.val=e.target.value;notifyDirectionChange();}},
          option({value:'auto'},tx('workbench.language_default')),option({value:'ltr'},tx('workbench.ltr')),
          option({value:'rtl'},tx('workbench.rtl'))),
        label({for:'bw-preview-zoom'},tx('bandwidth.toolkit.zoom')),
        select({class:'ui-native-select',id:'bw-preview-zoom',value:()=>previewZoom.val,onchange:e=>previewZoom.val=e.target.value},
          ...['1','1.5','2'].map(value=>option({value},`${Number(value)*100}%`))),
        label({for:'bw-typography-mode'},tx('bandwidth.typography.mode')),
        select({class:'ui-native-select',id:'bw-typography-mode',value:()=>typographyMode.val,
          onchange:e=>typographyMode.val=e.target.value},
          ...manifest.toolkit.typography.workshop.modes.map(mode=>
            option({value:mode},tx(`bandwidth.typography.mode.${mode}`)))),
        label({for:'bw-typography-text-size'},tx('bandwidth.typography.text_size')),
        select({class:'ui-native-select',id:'bw-typography-text-size',value:()=>String(textSizePercent.val),
          onchange:e=>textSizePercent.val=Number(e.target.value)},
          ...manifest.toolkit.typography.workshop.text_size_percent.map(value=>option({value:String(value)},`${value}%`))),
        span({class:'bw-workshop-badge'},()=>readonly.val?state.messages.val['bandwidth.workshop.read_only']||'Read-only':state.messages.val['bandwidth.workshop.local_draft']||'Local draft')),
      div({class:'bw-workshop-viewport',style:()=>
          `max-width:${widths[previewWidth.val]?`${widths[previewWidth.val]}px`:'none'};zoom:${Number(previewZoom.val)};`},
        div({class:()=>`bw-workshop-preview bw-preview-${device.val} ui-typography-scope`,
          style:()=>Object.entries(resolveTypography(manifest.toolkit.typography,state.locale.val,
            {mode:typographyMode.val,textSizePercent:textSizePercent.val}).css).map(([key,value])=>`${key}:${value}`).join(';'),
          lang:()=>state.locale.val,dir:()=>previewDirection.val==='auto'?
            writingContext(manifest.toolkit.writing,state.locale.val).direction:previewDirection.val},
          div({class:'bw-preview-extras'},
            section({class:'bw-preview-context'},
              small(tx('bandwidth.workshop.breadcrumb')),
              strong(tx('bandwidth.workshop.network_name')),
              p(tx('bandwidth.workshop.demo_description'))),
            renderTypographyShowcase({typography:manifest.toolkit.typography,state})),
          ()=>{fixture.val;return renderBandwidthEditor({bundle,toolkit:manifest.toolkit,draft,messages:state.messages,writeAllowed:()=>!readonly.val,related});}),
        renderToolkitShowcase({toolkit:manifest.toolkit,messages:state.messages}))));
}
