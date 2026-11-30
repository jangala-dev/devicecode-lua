/** Internet resource adapters for the generic collection toolkit. No transport
 * or authorisation logic: only the current authorised projection is consumed. */
import van from '../vendor/van-1.6.2.min.js';
import {reactive,replace} from '../vendor/van-x-0.6.4.js';
import {createCardCollection,syncCollectionChildren} from './ui-card-composition.js';
import {createLiveSourceCard} from './live-source-card.js';
import {sourceCardTemplate} from './internet-source-card-catalogue.js';
import {sourceDisplayName} from './internet-resource-text.js';
import {onlineOf,useOf} from './internet-source-card-view.js';
import {sourcePerformanceHistory} from './source-performance-history.js';
import {sourceIdentityFact} from './source-identity.js';
import {chartPlacement} from './chart-catalogue.js';
import {renderChart,releaseChartInstance} from './bbx-chart.js';
import {t,localeOf} from './i18n.js';
const {tr,th,td,button,bdi,span,div}=van.tags;
const rate=v=>Number.isSafeInteger(v)&&v>=0&&v<=1e12?v:null;
let rowSerial=0;
// A common scale covers all retained comparable download observations, not
// just the latest sample. Keeping it until the next projection prevents
// individual charts from choosing different scales as their windows scroll.
export function sharedDownloadScale(sources){
  let maximum=1;
  for(const s of sources){
    for(const value of [s.measurements.capacityDownBps,s.measurements.downBps])if(rate(value)!==null)maximum=Math.max(maximum,value/1e6);
    for(const row of sourcePerformanceHistory(s)){
      for(const value of [row.capacityDownBps,row.downBps])if(rate(value)!==null)maximum=Math.max(maximum,value/1e6);
    }
  }
  return Math.max(5,Math.ceil(maximum*1.12/5)*5);
}
export function sourceColumnValue(s,id,messages,template){
  switch(id){
    case 'name':return sourceDisplayName(s,messages,template.naming);
    case 'health':return ({offline:0,unknown:1,online:2})[onlineOf(s)];
    case 'activity':return ({not_in_use:0,unknown_use:1,in_use:2})[useOf(s)];
    case 'access':return sourceIdentityFact(s,'access-type',template,messages).sortValue;
    case 'provider':return sourceIdentityFact(s,'isp',template,messages).sortValue;
    case 'modem-state':case 'access-tech':case 'signal':case 'subscription':return sourceIdentityFact(s,id,template,messages).sortValue;
    case 'capacity':return rate(s.measurements.capacityDownBps);
    case 'usage':return rate(s.measurements.downBps);
    default:return null;
  }
}
export function createLiveSourceRow(initial,{messages={},onOpen,columns,template=sourceCardTemplate(),yMax=null}={}){
  const data=reactive(initial),translate=key=>t(messages,key);
  let latest=initial,scale=yMax;
  const plots=[];
  const value=id=>sourceColumnValue(data,id,messages,template);
  const name=()=>value('name');
  const format=v=>v===null?translate('internet.card.not_measured'):`${new Intl.NumberFormat(localeOf(messages),{minimumFractionDigits:template.display.speed_decimals,maximumFractionDigits:template.display.speed_decimals}).format(v/1e6)} ${template.display.speed_unit}`;
  const histories={capacity:'capacityHistory',usage:'history'};
  function cell(c){
    if(c.id==='name')return th({scope:'row',role:'rowheader'},onOpen?button({type:'button',onclick:()=>onOpen(initial.id)},bdi({dir:'auto'},name)):bdi({dir:'auto'},name));
    let content;
    if(c.id==='health')content=span({class:()=>`source-badge source-badge-${onlineOf(data)}`},()=>translate('internet.card.'+onlineOf(data)));
    else if(c.id==='activity')content=span({class:()=>`source-badge source-badge-${useOf(data)}`},()=>translate('internet.card.'+useOf(data)));
    else if(Object.hasOwn(histories,c.id)){
      const history=histories[c.id],metric=template.download.find(m=>m.id===c.id);
      const chartId=chartPlacement(`internet.source.${c.id}.glance`);
      const key=initial.key+':collection-'+c.id+':'+ ++rowSerial;
      const title=()=>`${name()}: ${translate(c.label)}`;
      const config=source=>({id:chartId,rows:source.measurements[history],detail:'glance',sparkline:true,title,translate,nowMs:source.evidence.atMs,yMax:scale});
      const options=config(initial);
      const plot=renderChart(chartId,options.rows,{...options,key});
      plots.push({plot,chartId,key,config,signature:JSON.stringify([options.rows,options.nowMs,scale])});
      content=div({class:'ui-collection-metric','data-metric':c.id,style:`--source-figure-colour:var(--chart-${metric.colour})`},
        bdi({dir:'ltr',class:'ui-collection-rate'},()=>format(value(c.id))),plot);
    }else{
      const field=({access:'access-type',provider:'isp'})[c.id]||c.id;
      const fact=()=>sourceIdentityFact(data,field,template,messages);
      content=div({class:()=>`ui-collection-identity${fact().warning?' is-warning':''}`},
        ()=>fact().applicable?bdi({dir:'auto'},fact().value):span({class:'ui-collection-not-applicable',title:fact().value},span({'aria-hidden':'true'},'—'),span({class:'visually-hidden'},fact().value)),
        ()=>fact().hint?span({class:'ui-collection-secondary'},bdi({dir:'auto'},fact().hint)):null);
    }
    return td({role:'cell','data-column':c.id},content);
  }
  const node=tr({role:'row','data-source-key':initial.key},...columns.map(cell));
  return {key:initial.key,node,sortValue:id=>sourceColumnValue(latest,id,messages,template),update(next,yMax=scale){
    latest=next;scale=yMax;replace(data,next);
    for(const entry of plots){
      const options=entry.config(next),signature=JSON.stringify([options.rows,options.nowMs,scale]);
      if(signature!==entry.signature){entry.plot.setChart?.(options);entry.signature=signature;}
    }
  },setSuspended(value){for(const {plot} of plots)plot.setSuspended?.(value);},dispose(){for(const {chartId,key} of plots)releaseChartInstance(chartId,key);}};
}
/** All production-bound and workbench collections use this adapter. Card and
 * row instances are retained independently; rows are created only on first
 * use of List. Invisible charts remain mounted but defer painting. */
export function createInternetSourceCollection(initial,{messages={},textContext,onOpen}={}){
  const template=sourceCardTemplate(),spec=template.composition.collection;
  const cards=new Map(),rows=new Map();let sources=initial,listCreated=false;
  const collection=createCardCollection(spec,{translate:key=>t(messages,key),label:()=>t(messages,'internet.current_connections'),locale:()=>localeOf(messages),listNote:()=>t(messages,'internet.collection.rate_note'),onModeChange:()=>update(sources)});
  function update(next){
    sources=next;
    const mode=spec.modes.find(m=>m.id===collection.mode.rawVal);
    if(mode.item_presentation==='compact-row')listCreated=true;
    const cardScale=mode.item_presentation==='card'&&mode.chart_scale==='shared'?sharedDownloadScale(next):null;
    const rowScale=listCreated&&spec.modes.find(m=>m.item_presentation==='compact-row')?.chart_scale==='shared'?sharedDownloadScale(next):null;
    const keys=new Set(next.map(s=>s.key));
    for(const map of [cards,rows])for(const [key,view] of map)if(!keys.has(key)){view.dispose();map.delete(key);}
    for(const source of next){
      let card=cards.get(source.key);
      if(card&&card.media!==source.media){card.dispose();cards.delete(source.key);card=null;}
      if(!card){card=createLiveSourceCard(source,{messages,textContext,onOpen,yMax:cardScale});cards.set(source.key,card);}
      else card.update(source,cardScale);
      card.setSuspended(mode.item_presentation==='compact-row');
      if(listCreated){
        let row=rows.get(source.key);
        if(!row){row=createLiveSourceRow(source,{messages,onOpen,columns:spec.columns,template,yMax:rowScale});rows.set(source.key,row);}
        else row.update(source,rowScale);
        row.setSuspended(mode.item_presentation!=='compact-row');
      }
    }
    syncCollectionChildren(collection.host,next.map(s=>cards.get(s.key).node));
    if(listCreated)collection.setRows(next.map(s=>rows.get(s.key)));
  }
  update(initial);
  return {...collection,update,dispose(){for(const map of [cards,rows]){for(const view of map.values())view.dispose();map.clear();}}};
}
