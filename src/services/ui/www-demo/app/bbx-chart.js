/** Chartist-only semantic charts. One stable element per resource placement.
 *
 * Devicecode publishes observations on its own clock (LOCF). The browser never
 * adds simulated measurements: Chartist draws only accepted observation rows.
 * Reusing the node prevents live reactive parent renders from resetting <details>
 * or repeatedly tearing down the graph; updated SVGs may briefly cross-fade.
 */
import {chartDefinition,chartPresentation} from './chart-catalogue.js';
import {chartSeries,heldChartFrame,orientChartFrame,visibleChartExtrema} from './chart-series.js';
import {roundedLocf} from './chart-locf.js';
import {directionOf} from './writing-context.js';

let loadChartist=()=>import('../vendor/chartist-2.2.1/index.js');
let chartistPromise=null;
export function setChartistLoaderForTests(loader){loadChartist=loader;chartistPromise=null;}
function chartist(){return chartistPromise??=(Promise.resolve().then(loadChartist));}
const colours={sky:'var(--chart-sky)',purple:'var(--chart-purple)',mint:'var(--chart-mint)',coral:'var(--chart-coral)'};
const text=(value)=>String(value??'');
const chartNodes=new Map();
const MAX_CHART_NODES=48;

/** Release chart DOM and measurements on logout, revocation or scenario reset. */
export function clearChartInstances(){
  for(const element of chartNodes.values())element.release();
  chartNodes.clear();
}

function reducedMotion(){
  return typeof matchMedia==='function' && matchMedia('(prefers-reduced-motion: reduce)').matches;
}
function performanceScale(frame){
  const maximum=Math.max(1,...frame.data.series.flatMap(s=>s.data.map(p=>Number.isFinite(p.y)?p.y:0)));
  // The same stable scale is used by Chartist and the extrema labels.
  return Math.max(5,Math.ceil(maximum*1.12/5)*5);
}
function chartOptions(presentation,definition,library,frame,rtl=false,yMax=null){
  const glance=presentation.mode==='glance';
  const performance=definition.rendering?.area==='subtle';
  return {
    showPoint:presentation.points,showLine:true,showArea:performance,areaBase:0,
    fullWidth:true,lineSmooth:roundedLocf(library.SvgPath,{reverseHold:performance&&!rtl}),
    ...(definition.unit==='Mbit/s'?{low:0}:{}),
    chartPadding:glance?{top:3,right:3,bottom:3,left:3}:{top:10,right:12,bottom:6,left:8},
    axisX:{type:library.fixedScaleAxis(),
      ...(frame?{low:frame.startMs/1000,high:Math.max(frame.endMs/1000,frame.startMs/1000+1),divisor:4}:{}),
      showGrid:false,showLabel:presentation.axes==='full',...(presentation.axes!=='full'?{offset:0}:{})},
    axisY:{...(performance||yMax!==null?{type:library.fixedScaleAxis(),low:0,high:yMax??performanceScale(frame),divisor:4}:{}),
      showGrid:!performance&&presentation.axes==='full',
      showLabel:!performance&&presentation.axes!=='none',...(performance||presentation.axes==='none'?{offset:0}:{}),onlyInteger:false},
  };
}
function populateTable(body,series,definition,translate){
  body.replaceChildren();
  const shown=series.points.slice(-36);
  const offset=series.points.length-shown.length;
  for(const [index,row] of shown.entries()){
    const tr=document.createElement('tr');
    const th=document.createElement('th');th.scope='row';
    th.textContent=`+${Number((row.atMs/1000).toFixed(3))} s`;
    tr.append(th);
    for(const [seriesIndex,values] of series.columns.entries()){
      const td=document.createElement('td');
      const value=values[offset+index];
      const metric=definition.series[seriesIndex]?.metric;
      const kind=metric==='capacity.download'?'capacity':metric==='traffic.download'?'usage':null;
      const held=kind&&row.reported&&row.reported[kind]!==true;
      td.textContent=value===null?text(translate('chart.not_measured')):
        `${value.toFixed(1)} ${definition.unit}${held?' (held)':''}`;
      tr.append(td);
    }
    body.append(tr);
  }
}
/** Dispose only charts associated with a revoked/removed resource identity. */
export function releaseResourceCharts(resourceKey){
  for(const [identity,chart] of chartNodes){
    let key;
    try{[,key]=JSON.parse(identity);}catch{continue;}
    if(key===resourceKey||key.startsWith(resourceKey+':')){
      chart.release();chartNodes.delete(identity);
    }
  }
}
/** Release one mounted presentation without invalidating sibling/pinned cards. */
export function releaseChartInstance(id,key){
  const identity=JSON.stringify([id,key]);
  const element=chartNodes.get(identity);
  if(element){element.release();chartNodes.delete(identity);}
}
function getChartElement(key){return chartNodes.get(key);}

export class BbxChart extends (globalThis.HTMLElement||class {}) {
  constructor(){
    super();this._chart=null;this._generation=0;this._config=null;
    this._dom=null;this._structure=null;this._fingerprint=null;this._series=null;this._library=null;this._extremaLabels=new Map();
    this._frame=null;this._clock=null;this._observationKey=null;this._lastPaint=0;this._disconnectToken=0;this._ghost=null;this._released=false;this._labelKey=null;this._loading=false;
    this._inViewport=true;this._intersection=null;
    this._onVisible=()=>this._syncVisibility();
    this._onDirectionChange=()=>{if(this._chart&&this.isConnected&&this._canPaint())this._updateExisting();};
    this._onLocaleChange=()=>{if(this.isConnected)this._refreshText();};
  }
  setChart({id,rows,detail='normal',title,translate=(key)=>key,nowMs=null,yMax=null,sparkline=false}){
    const definition=chartDefinition(id);
    const presentation={...chartPresentation(detail),...definition.rendering,
      ...(sparkline?{axes:'none',legend:false,table:false,points:false,height:'compact',blend_ms:0}:{}),sparkline};
    if(yMax!==null&&(!Number.isFinite(yMax)||yMax<=0))throw Error('Invalid shared chart scale');
    const series=chartSeries(rows,definition);
    // The observation timestamp anchors the display-only wall clock. A
    // repeated snapshot at the same source time must not restart scrolling.
    if(Number.isSafeInteger(nowMs)&&nowMs>=0){
      if(!this._clock||this._clock.at!==nowMs){
        const wall=typeof performance!=='undefined'?performance.now():Date.now();
        this._clock={at:nowMs,wall};
      }
    }else this._clock=null;
    this._chartId=id;
    this._config={definition,presentation,series,title:title||translate(definition.title),translate,yMax};
    this._released=false;
    if(!this._dom)this.className='bbx-chart bbx-chart-'+presentation.height+(presentation.sparkline?' bbx-chart-sparkline':'');
    if(this.isConnected&&this._canPaint())this._render();
  }
  connectedCallback(){
    this._everConnected=true;
    ++this._disconnectToken;
    document?.addEventListener?.('visibilitychange',this._onVisible);
    document?.addEventListener?.('devicecode:directionchange',this._onDirectionChange);
    document?.addEventListener?.('devicecode:locale-changed',this._onLocaleChange);
    if(!this._intersection&&typeof IntersectionObserver==='function'){
      this._inViewport=false;
      this._intersection=new IntersectionObserver(entries=>{
        const entry=entries.find(e=>e.target===this);
        if(entry){this._inViewport=entry.isIntersecting;this._syncVisibility();}
      });
      this._intersection.observe(this);
    }
    if(this._config&&this._canPaint())this._render();
  }
  _canPaint(){return this._inViewport&&!this._suspended&&(typeof document==='undefined'||document.visibilityState!=='hidden');}
  setSuspended(value){if(this._suspended===value)return;this._suspended=value;this._syncVisibility();}
  _syncVisibility(){
    if(!this._canPaint()){
      if(this._frame!==null&&typeof cancelAnimationFrame==='function')cancelAnimationFrame(this._frame);
      this._frame=null;return;
    }
    if(!this.isConnected||this._released||!this._config)return;
    if(this._chart&&this._frameData().hasData)this._updateExisting();else this._render();
    if(this._shouldAnimate())this._scheduleUpdate();
  }
  _stopObserving(){this._intersection?.disconnect();this._intersection=null;this._inViewport=true;}
  disconnectedCallback(){
    const token=++this._disconnectToken;
    // VanJS sometimes detaches/reparents a retained element synchronously.
    // Postpone teardown until it is clear that the element was really removed.
    queueMicrotask(()=>{
      if(token===this._disconnectToken&&!this.isConnected){
        document?.removeEventListener?.('visibilitychange',this._onVisible);
        document?.removeEventListener?.('devicecode:directionchange',this._onDirectionChange);
        document?.removeEventListener?.('devicecode:locale-changed',this._onLocaleChange);
        this._stopObserving();this._generation++;this._destroy();
      }
    });
  }
  release(){
    document?.removeEventListener?.('visibilitychange',this._onVisible);
    document?.removeEventListener?.('devicecode:directionchange',this._onDirectionChange);
    document?.removeEventListener?.('devicecode:locale-changed',this._onLocaleChange);
    this._stopObserving();this._released=true;this._generation++;this._destroy();
    this._config=null;this._series=null;this._fingerprint=null;this._loading=false;this._library=null;
    this._dom=null;this._empty=null;this._structure=null;this._labelKey=null;this._clock=null;this._observationKey=null;this._extremaLabels.clear();
    if(!this.isConnected)this.replaceChildren();
  }
  _removeGhost(){
    if(this._ghost){this._ghost.remove?.();this._ghost=null;}
  }
  _destroy(){if(this._frame!==null&&typeof cancelAnimationFrame==='function')cancelAnimationFrame(this._frame);this._frame=null;this._removeGhost();if(this._chart){this._chart.destroy();this._chart=null;}}
  _frameData(){
    const series=this._config.series;
    const frame=(()=>{
      if(!this._clock)return {data:series.data,hasData:series.hasData};
      const wall=typeof performance!=='undefined'?performance.now():Date.now();
      const cursor=Math.max(this._clock.at,
        this._clock.at+Math.max(0,Math.floor(wall-this._clock.wall)));
      return heldChartFrame(series,cursor,this._config.presentation.window_ms);
    })();
    const policy=this._config.definition.rendering;
    if(!policy||policy.time_flow!=='away-from-figures'||!Number.isFinite(frame.startMs))return frame;
    return orientChartFrame(frame,{awayFromFigures:true,rtl:directionOf(this)==='rtl'});
  }
  _shouldAnimate(){
    return !!(this._clock&&this._chart&&this.isConnected&&!this._released&&
      this._canPaint());
  }
  _resolvedTitle(){
    const title=this._config?.title;
    return typeof title==='function'?title():title;
  }
  /** Translate existing DOM text without recreating Chartist or an open details. */
  _refreshText(){
    if(!this._config)return;
    if(!this._dom){this._render();return;}
    const {definition,translate}=this._config;
    if(this._dom.legendItems)this._dom.legendItems.forEach((item,i)=>{
      item.textContent=text(translate(definition.series[i].label));
    });
    if(this._dom.summary)this._dom.summary.textContent=text(translate('chart.read_data'));
    if(this._dom.caption)this._dom.caption.textContent=text(this._resolvedTitle());
    if(this._dom.headers)this._dom.headers.forEach((node,i)=>{
      node.textContent=text(translate(i===0?'chart.time':definition.series[i-1].label));
    });
    this._describe();
    this._labelKey=this._labels();
    if(this._chart&&this._canPaint())this._showExtrema(this._frameData());
  }
  _describe(){
    const {definition,series,translate}=this._config;
    const title=this._resolvedTitle();
    const suffix=series.last.map((v,i)=>v===null?`${translate(definition.series[i].label)}: ${translate('chart.not_measured')}`:
      `${translate(definition.series[i].label)}: ${v.toFixed(1)} ${definition.unit}`).join('; ');
    this._ariaBase=`${title}. ${suffix}.`;
    this._dom.plot.setAttribute('aria-label',this._ariaBase);
    if(this._dom.body)populateTable(this._dom.body,series,definition,translate);
    this._observationKey=JSON.stringify(series.data);
  }
  _fadePrevious(){
    this._removeGhost();
    if(reducedMotion()||this._config?.presentation?.blend_ms===0||typeof this._dom?.plot?.querySelector!=='function')return null;
    const svg=this._dom.plot.querySelector('svg');
    if(!svg||typeof svg.cloneNode!=='function')return null;
    const old=svg.cloneNode(true);
    old.setAttribute('aria-hidden','true');old.setAttribute('focusable','false');
    old.classList?.add('bbx-chart-ghost');
    return old;
  }
  _animatePrevious(old){
    if(!old)return;
    const plot=this._dom?.plot;
    if(!plot||typeof old.animate!=='function')return;
    plot.append(old);this._ghost=old;
    const anim=old.animate([{opacity:1},{opacity:0}],{
      duration:this._config.presentation.blend_ms,easing:'cubic-bezier(.22,.61,.36,1)',fill:'forwards'
    });
    anim.onfinish=()=>{if(this._ghost===old)this._removeGhost();};
    anim.oncancel=()=>{if(this._ghost===old)this._removeGhost();};
  }
  _scheduleUpdate(){
    if(this._frame!==null||!this._canPaint())return;
    if(typeof requestAnimationFrame!=='function'){this._updateExisting();return;}
    this._frame=requestAnimationFrame((timestamp)=>{
      this._frame=null;
      if(!this.isConnected||this._released||!this._chart||!this._canPaint())return;
      // Micro-instruments need not redraw at the same rate as full charts.
      const interval=this._config.presentation.sparkline?250:reducedMotion()?200:(this._config.presentation.mode==='glance'?80:40);
      if(!this._clock||timestamp-this._lastPaint>=interval){
        this._lastPaint=timestamp;
        this._updateExisting();
      }
      if(this._shouldAnimate())this._scheduleUpdate();
    });
  }
  _showExtrema(frame){
    const layer=this._dom?.extrema;
    if(!layer)return;
    const definition=this._config.definition;
    const maximum=this._config.yMax??performanceScale(frame);
    const desired=visibleChartExtrema(frame);
    const used=new Set();
    const descriptions=[],occupied=[];
    for(const point of desired){
      const id=`${point.series}:${point.kind}`;
      used.add(id);
      let label=this._extremaLabels.get(id);
      if(!label){
        label=document.createElement('span');
        label.className=`bbx-chart-extremum bbx-chart-extremum-${point.kind}`;
        label.setAttribute('aria-hidden','true');
        label.style.setProperty('--extremum-colour',colours[definition.series[point.series].colour]);
        layer.append(label);this._extremaLabels.set(id,label);
      }
      const val=point.y.toFixed(1);
      const labelKey=point.kind==='high'?'chart.high':'chart.low';
      const translated=this._config.translate(labelKey);
      const copy=translated===labelKey?(point.kind==='high'?'High':'Low'):translated;
      const text=`${copy} ${val}`;
      descriptions.push(`${this._config.translate(definition.series[point.series].label)}: ${text} ${definition.unit}`);
      if(label.textContent!==text)label.textContent=text;
      label.title=`${this._config.translate(definition.series[point.series].label)}: ${text} ${definition.unit}`;
      // Position in the SVG's physical x coordinates; the frame is already
      // orientation-adjusted. Never mirror this a second time through CSS.
      label.style.visibility='visible';
      const width=layer.clientWidth,height=layer.clientHeight;
      if(width>0&&height>0&&label.offsetWidth>0&&label.offsetHeight>0){
        const w=label.offsetWidth,h=label.offsetHeight;
        const clamp=(v,max)=>Math.max(0,Math.min(max,v));
        const x=clamp(point.position*width-w/2,width-w);
        const y=clamp((1-point.y/maximum)*height+(point.kind==='high'?-h-3:3),height-h);
        // Prefer the point's vicinity, but keep every visible label in bounds
        // and avoid covering another label. The accessible description always
        // retains all extrema even if a very small chart cannot fit them.
        const candidates=[y];
        for(let i=1;i<=4;i++)candidates.push(clamp(y+i*(h+2),height-h),clamp(y-i*(h+2),height-h));
        const top=candidates.find(t=>w<=width&&h<=height&&!occupied.some(r=>x<r.x+r.w+2&&x+w+2>r.x&&t<r.y+r.h+2&&t+h+2>r.y));
        if(top===undefined)label.style.visibility='hidden';
        else{occupied.push({x,y:top,w,h});label.style.left=`${x}px`;label.style.top=`${top}px`;label.style.transform='none';}
      }else{
        label.style.left=`${(point.position*100).toFixed(2)}%`;
        label.style.top=`${Math.max(.09,Math.min(.91,1-point.y/maximum))*100}%`;
      }
    }
    for(const [id,label] of this._extremaLabels){
      if(!used.has(id)){label.remove?.();this._extremaLabels.delete(id);}
    }
    // The extrema are accessible on the chart itself, without a live region.
    this._dom.plot.setAttribute('aria-label',
      `${this._ariaBase} ${descriptions.join('; ')}.`);
  }
  _updateExisting(){
    const {definition,presentation}=this._config;
    const frame=this._frameData();
    const next=JSON.stringify([frame.data,frame.startMs,frame.endMs,this._config.yMax]);
    const labelKey=this._labels();
    if(next===this._fingerprint&&labelKey===this._labelKey)return;
    if(labelKey!==this._labelKey||JSON.stringify(this._config.series.data)!==this._observationKey)this._describe();
    if(this._chart&&this._fingerprint!==next){
      // The held endpoint belongs to display geometry, not recorded evidence.
      // Avoid fading an entire plot over fresh high-frequency readings.
      const prior=this._clock?null:this._fadePrevious();
      // Chartist v2's handle.update() accepts ONE compiled chart
      // configuration, not the older (data, options) positional API.
      // Recompile the x-axis as well so the held LOCF window scrolls.
      this._chart.update(this._library.lineChartConfig(frame.data,
        chartOptions(presentation,definition,this._library,frame,directionOf(this)==='rtl',this._config.yMax)));
      this._animatePrevious(prior);
    }
    this._showExtrema(frame);
    this._fingerprint=next;
    this._labelKey=labelKey;
  }
  _labels(){
    const {definition,translate}=this._config;
    return JSON.stringify([this._resolvedTitle(),translate('chart.time'),translate('chart.read_data'),
      translate('chart.not_measured'),translate('chart.high'),translate('chart.low'),
      ...definition.series.map(s=>translate(s.label))]);
  }
  async _render(){
    if(!this._config||this._released||!this.isConnected||!this._canPaint())return;
    const {definition,presentation,series,translate}=this._config;
    const structure=JSON.stringify([this._chartId,presentation.mode,presentation.height,
      presentation.axes,presentation.legend,presentation.table,presentation.points,
      presentation.curve,presentation.blend_ms,presentation.window_ms,presentation.sparkline]);
    const frame=this._frameData();
    if(this._dom&&this._structure===structure&&frame.hasData){
      if(this._labels()!==this._labelKey)this._refreshText();
      if(this._chart)this._scheduleUpdate();
      else if(this._loading){this._describe();this._fingerprint=JSON.stringify([frame.data,frame.startMs,frame.endMs,this._config.yMax]);}
      if(this._chart||this._loading)return;
    }
    if(!frame.hasData&&this._structure===structure&&this._empty){
      const message=translate('chart.no_history')||'No measured history is available.';
      if(this._empty.textContent!==message)this._empty.textContent=message;
      return;
    }
    const generation=++this._generation;
    this._empty=null;
    const wasOpen=this._dom?.details?.open===true;
    this._destroy();this.replaceChildren();this._dom=null;this._extremaLabels.clear();this._structure=structure;
    this.className='bbx-chart bbx-chart-'+presentation.height+(presentation.sparkline?' bbx-chart-sparkline':'');
    this.setAttribute('data-chart-id',this._chartId);
    // Lua selects approved colour tokens. The DOM component owns CSS mapping.
    for(const [i,entry] of definition.series.entries()){
      this.style.setProperty(`--ct-series-${'abcd'[i]}`,colours[entry.colour]);
    }
    this.style.setProperty('--bbx-area-opacity',String((definition.rendering?.area_opacity_percent??0)/100));
    if(!frame.hasData){
      const message=document.createElement('p');
      // Inline charts supplement the neighbouring measurement. Do not repeat
      // the missing-history message visually; retain it for assistive tech.
      // Standalone instruments still explain absent history in full.
      message.className='bbx-chart-empty'+(presentation.sparkline?' visually-hidden':'');message.textContent=translate('chart.no_history')||'No measured history is available.';
      this.append(message);this._empty=message;return;
    }
    const plot=document.createElement('div');plot.className='bbx-chart-plot';
    plot.setAttribute('role','img');this.append(plot);
    let extrema=null;
    if(!presentation.sparkline&&definition.rendering?.extrema==='visible-high-low'){
      extrema=document.createElement('div');extrema.className='bbx-chart-extrema';
      extrema.setAttribute('aria-hidden','true');this.append(extrema);
    }
    let body=null,details=null,summary=null,caption=null,headers=null,legendItems=null;
    if(presentation.legend){
      const legend=document.createElement('ul');legend.className='bbx-chart-legend';
      legendItems=[];
      for(const s of definition.series){
        const item=document.createElement('li');
        item.style.setProperty('--series-colour',colours[s.colour]);
        item.textContent=text(translate(s.label));legend.append(item);legendItems.push(item);
      }
      this.append(legend);
    }
    if(presentation.table){
      details=document.createElement('details');details.className='bbx-chart-data';
      summary=document.createElement('summary');summary.textContent=text(translate('chart.read_data'));
      const table=document.createElement('table');
      caption=document.createElement('caption');caption.textContent=text(this._resolvedTitle());
      const header=document.createElement('thead'),tr=document.createElement('tr');headers=[];
      for(const key of ['chart.time',...definition.series.map(s=>s.label)]){
        const th=document.createElement('th');th.scope='col';th.textContent=text(translate(key));tr.append(th);headers.push(th);
      }
      header.append(tr);table.append(caption,header);
      body=document.createElement('tbody');table.append(body);details.append(summary,table);
      if(wasOpen)details.open=true;
      this.append(details);
    }
    this._dom={plot,details,body,extrema,summary,caption,headers,legendItems};
    this._describe();
    this._fingerprint=JSON.stringify([frame.data,frame.startMs,frame.endMs,this._config.yMax]);
    this._labelKey=this._labels();
    this._loading=true;
    try{
      const library=await chartist();
      if(generation!==this._generation||!this.isConnected||this._released||!this._canPaint())return;
      if(typeof library.lineChart!=='function'||typeof library.SvgPath!=='function'||typeof library.fixedScaleAxis!=='function'||typeof library.lineChartConfig!=='function')
        throw Error('Required Chartist v2 LOCF exports are missing');
      // Recheck the latest observation set after asynchronous loading.
      this._library=library;
      const display=this._frameData();
      this._chart=library.lineChart(plot,display.data,chartOptions(presentation,definition,library,display,
        directionOf(this)==='rtl',this._config.yMax));
      this._showExtrema(display);
      this._fingerprint=JSON.stringify([display.data,display.startMs,display.endMs,this._config.yMax]);
      if(this._shouldAnimate())this._scheduleUpdate();
    }catch(err){
      if(generation!==this._generation||!this.isConnected||this._released||!this._canPaint())return;
      plot.replaceChildren();
      const error=document.createElement('p');error.setAttribute('role','alert');
      error.className='bbx-chart-error';error.textContent='Chartist v2 could not be loaded; chart unavailable.';
      plot.append(error);console.error('Required Chartist v2 dependency failed',err);
    }finally{
      if(generation===this._generation)this._loading=false;
    }
  }
}
if(typeof customElements!=='undefined'&&!customElements.get('bbx-chart')){
  customElements.define('bbx-chart',BbxChart);
}

/** Reuse the real Web Component across reactive page rebuilds, where possible. */
export function renderChart(id,rows,{detail='normal',title,translate,key,nowMs=null,yMax=null,sparkline=false}={}){
  chartDefinition(id);chartPresentation(detail);
  const identity=JSON.stringify([id,key??title??'']);
  let element=getChartElement(identity);
  if(!element){
    element=document.createElement('bbx-chart');
    // In test DOM shims customElements do not upgrade. Never fake Chartist.
    if(element instanceof BbxChart){
      chartNodes.set(identity,element);
      // A large mounted collection may legitimately exceed the cache target.
      // Never evict live nodes (or nodes awaiting their first insertion).
      if(chartNodes.size>MAX_CHART_NODES){
        for(const [oldKey,old] of chartNodes){
          if(oldKey!==identity&&old._everConnected&&!old.isConnected){
            chartNodes.delete(oldKey);old.release();
            if(chartNodes.size<=MAX_CHART_NODES)break;
          }
        }
      }
    }
  }
  if(!(element instanceof BbxChart))element.className='bbx-chart';
  element.setChart?.({id,rows,detail,title,translate,nowMs,yMax,sparkline});
  return element;
}
