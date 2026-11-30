/** Persistent, Lua-described pair of independently portable Internet Source cards.
 * VanX updates facts in place; one Chartist element owns the shared-axis
 * capacity/usage history. No snapshot or animation replaces these controls.
 */
import van from '../vendor/van-1.6.2.min.js';
import {reactive,replace} from '../vendor/van-x-0.6.4.js';
import {sourceCardTemplate} from './internet-source-card-catalogue.js';
import {onlineOf,useOf,signalLevel,simIconKind} from './internet-source-card-view.js';
import {sourceInfo,sourceIdentityFact} from './source-identity.js';
export {sourceInfo} from './source-identity.js';
import {sourcePerformanceHistory} from './source-performance-history.js';
import {sourceDisplayName} from './internet-resource-text.js';
import {chartPlacement} from './chart-catalogue.js';
import {renderChart,releaseChartInstance} from './bbx-chart.js';
import {t,localeOf} from './i18n.js';
import {compositionPlan,renderCardComposition,cardSurfaceAttributes} from './ui-card-composition.js';
const {article,bdi,button,div,h3,h4,h5,h6,small,span,strong}=van.tags;
const svg=van.tags('http://www.w3.org/2000/svg');
const valid=v=>Number.isSafeInteger(v)&&v>=0;
let headingSerial=0;
let cardSerial=0;

function portableHeading(text,mode,level=4){
  const id=`source-heading-${++headingSerial}`;
  const tag=({3:h3,4:h4,5:h5,6:h6})[level]||h4;
  return {id,node:tag({id,class:`source-card-title${mode==='hidden'?' is-visually-hidden':''}`},text)};
}
const metricValue=(source,id)=>id==='capacity'?source.measurements.capacityDownBps:source.measurements.downBps;
// The four identity instruments use one local, finite SVG vocabulary. These
// graphics are decorative; the translated live text remains the accessible fact.
function modemSymbol(){
  return svg.svg({class:'source-identity-symbol source-modem-symbol',viewBox:'0 0 40 40',
    fill:'none',stroke:'currentColor','stroke-width':'2','stroke-linejoin':'round',
    'stroke-linecap':'round','aria-hidden':'true'},
    svg.circle({cx:20,cy:14,r:3,fill:'currentColor',stroke:'none'}),
    svg.path({d:'M20 17 11 36 M20 17 29 36 M15 28H25 M16 22H24'}),
    svg.path({d:'M12 7Q5 14 12 21 M28 7Q35 14 28 21'}),
    svg.path({d:'M8 3Q-2 14 8 25 M32 3Q42 14 32 25'}));
}
function simSymbol(src,template){
  return svg.svg({class:()=>`source-identity-symbol source-sim-symbol is-${simIconKind(src(),template)}`,
    viewBox:'0 0 40 40',fill:'none',stroke:'currentColor',
    'stroke-width':'2','stroke-linejoin':'round','stroke-linecap':'round','aria-hidden':'true'},
    svg.path({d:'M10 3H26L33 10V37H10Z M26 3V10H33'}),
    svg.rect({x:15,y:20,width:13,height:10,rx:2,class:'source-sim-chip-shape'}),
    svg.path({class:'source-sim-esim-mark',d:'M16 16Q21 11 26 16 M19 17Q21 15 23 17'}),
    svg.path({class:'source-sim-absent-mark',d:'M5 5 35 37'}),
    svg.path({class:'source-sim-lock-mark',d:'M23 24V22A4 4 0 0 1 31 22V24 M22 24H32V34H22Z'}),
    svg.path({class:'source-sim-unknown-mark',d:'M18 15Q20 11 24 15Q27 19 22 22 M22 27V28'}));
}
function iconFor(field,src,template,tr){
  switch(template.identity.icons[field]){
    case 'radio-tower': return modemSymbol();
    case 'radio-tech': return span({class:()=>`source-radio-tech${typeof src().connection?.technology==='string'&&src().connection.technology.trim()?'':' is-unreported'}`,'aria-hidden':'true',dir:'auto'},
      ()=>sourceInfo(src(),'access-tech',tr));
    case 'signal-bars': return span({class:'source-signal-bars source-signal-bars-large','aria-hidden':'true'},
      ...Array.from({length:template.signal.bars},(_,i)=>span({
        class:()=>`source-signal-bar${signalLevel(src().measurements?.signalRsrpDbm,template.signal.thresholds_dbm)!==null&&
          i<signalLevel(src().measurements?.signalRsrpDbm,template.signal.thresholds_dbm)?' is-lit':''}`})));
    case 'sim': return simSymbol(src,template);
    case 'connection': return span({class:'source-identity-icon','aria-hidden':'true'},'WAN');
    case 'provider': return span({class:'source-identity-icon','aria-hidden':'true'},'ISP');
    default: throw Error('Unsupported identity icon '+field);
  }
}
function moduleFor(field,src,template,tr,messages){
  const fact=()=>sourceIdentityFact(src(),field,template,messages);
  const label=()=>fact().label;
  const primary=()=>fact().value;
  const hint=()=>fact().hint||label();
  const warning=()=>fact().warning;
  const symbol=iconFor(field,src,template,tr);
  return div({class:()=>`source-identity-module source-identity-${field}${warning()?' is-warning':''}`,
    role:'group','aria-label':()=>`${label()}: ${primary()}${field==='subscription'?', '+hint():''}`},
    div({class:'source-identity-core'},
      symbol,
      div({class:'source-identity-copy'},
        field==='access-tech'?null:strong({class:'source-identity-reading'},bdi({dir:'auto'},primary)),
        small({class:'source-identity-hint'},hint))));
}

/** `only` makes either card independently mountable on a monitoring display.
 * `heading` overrides its Lua default for that context, independently of size
 * or information detail. Hidden headings stay in the accessibility tree.
 */
export function createLiveSourceCard(initial,{messages={},textContext=null,onOpen,only=null,heading='auto',surface='auto',presentation,yMax=null}={}){
  const tr=key=>t(messages,key);
  const template=sourceCardTemplate();
  if(only!==null&&only!=='performance'&&only!=='identity')throw Error('Unknown card component');
  const data=reactive(initial),src=()=>data;
  const displayName=()=>sourceDisplayName(src(),messages,template.naming);
  const plan=compositionPlan(template.composition,{presentation, ...(only?{ref:only}:{}),
    ...(heading==='auto'?{}:{heading}),...(surface==='auto'?{}:{surface})});
  const headingText=(kind,mode)=>()=>{
    const resource=bdi({dir:'auto'},displayName);
    if(kind==='group')return resource;
    const content=tr(template.headings.content[kind]);
    return mode==='full'||(only&&mode==='hidden')?span(resource,' · ',content):content;
  };
  const formatRate=v=>valid(v)?`${new Intl.NumberFormat(localeOf(messages),{minimumFractionDigits:template.display.speed_decimals,maximumFractionDigits:template.display.speed_decimals}).format(v/1e6)} ${template.display.speed_unit}`:
    tr('internet.card.not_measured');
  const chartId=chartPlacement(template.performance.chart);
  const plots=[],instances={};
  function leaf(kind,context){
    const title=portableHeading(headingText(kind,context.heading),context.heading,context.level);
    const attrs={...cardSurfaceAttributes(context.surface),'aria-labelledby':title.id,'data-card-instance':context.path};
    let node;
    if(kind==='performance'){
      const metrics=template.download.map(entry=>div({class:'source-performance-number','data-metric':entry.id,
        style:`--source-figure-colour:var(--chart-${entry.colour});`},
        small({class:'source-performance-label'},textContext?.message(entry.label,{role:'label'})??(()=>tr(entry.label))),
        strong({class:'source-performance-value',title:()=>formatRate(metricValue(src(),entry.id))},
          bdi({dir:'ltr'},()=>formatRate(metricValue(src(),entry.id))))));
      const chartKey=initial.key+':performance:'+ (++cardSerial);
      const plot=renderChart(chartId,sourcePerformanceHistory(initial),{
        detail:'glance',title:()=>`${displayName()}: ${tr(template.headings.content.performance)}`,
        translate:tr,key:chartKey,nowMs:initial.evidence.atMs,yMax});
      plots.push({plot,key:chartKey});
      node=article({class:'source-performance-card',...attrs,
        style:`--source-chart-share:${template.performance.chart_share_percent}%;--source-chart-height:${template.performance.chart_height_px}px;`},
        title.node,div({class:'source-performance-content'},
          div({class:'source-performance-numbers'},...metrics),
          div({class:'source-performance-plot'},plot)));
    }else{
      const footer=template.media[initial.media]||template.media.wired;
      node=article({class:'source-identity-card',...attrs},title.node,
        div({class:'source-identity-modules'},...footer.map(field=>moduleFor(field,src,template,tr,messages))));
    }
    instances[kind]??=node;
    return node;
  }
  const root=renderCardComposition(plan,{leaf,translate:tr,resourceName:displayName,group(context,body){
    if(context.depth!==0)return null;
    const groupHeading=portableHeading(headingText('group',context.heading),context.heading,context.level);
    return article({class:()=>`source-summary info-${src().availability}`,...cardSurfaceAttributes(context.surface),
      'data-source-key':initial.key,'aria-label':()=>`${displayName()}: ${tr('internet.card.'+onlineOf(src()))}; ${tr('internet.card.'+useOf(src()))}`},
      div({class:'source-summary-heading'},groupHeading.node,
        div({class:'source-summary-badges'},
          span({class:()=>`source-badge source-badge-${onlineOf(src())}`},()=>tr('internet.card.'+onlineOf(src()))),
          span({class:()=>`source-badge source-badge-${useOf(src())}`},()=>tr('internet.card.'+useOf(src()))))),
      body,
      onOpen?div({class:'source-card-footer'},
        button({class:'info-open source-card-open',type:'button',onclick:()=>onOpen(src().id)},
        textContext?.message('internet.view_source',{role:'label'})??(()=>tr('internet.view_source')),span({class:'ui-direction-arrow','aria-hidden':'true'},'›'))):null);
  }});
  let lastHistory=JSON.stringify(sourcePerformanceHistory(initial));
  let lastClock=initial.evidence.atMs,lastScale=yMax;
  return {
    key:initial.key,media:initial.media,node:root,performance:instances.performance,identity:instances.identity,
    update(next,scale=yMax){
      yMax=scale;
      if(next.key!==initial.key||next.media!==initial.media)throw Error('Card identity changed');
      replace(data,next);
      if(!plots.length)return;
      const rows=sourcePerformanceHistory(next),fingerprint=JSON.stringify(rows);
      if(fingerprint!==lastHistory||next.evidence.atMs!==lastClock||lastScale!==yMax){
        for(const {plot} of plots)plot.setChart?.({id:chartId,rows,detail:'glance',
          title:()=>`${displayName()}: ${tr(template.headings.content.performance)}`,translate:tr,nowMs:next.evidence.atMs,yMax});
        lastHistory=fingerprint;lastClock=next.evidence.atMs;lastScale=yMax;
      }
    },
    setSuspended(value){for(const {plot} of plots)plot.setSuspended?.(value);},
    dispose(){for(const {key} of plots)releaseChartInstance(chartId,key);},
  };
}
