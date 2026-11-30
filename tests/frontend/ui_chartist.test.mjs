import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {configureChartCatalogue,validateChartCatalogue,chartPlacement,chartPresentation} from '../../src/services/ui/www-demo/app/chart-catalogue.js';
import {chartSeries,heldChartFrame,orientChartFrame,visibleChartExtrema} from '../../src/services/ui/www-demo/app/chart-series.js';
import {roundedLocf} from '../../src/services/ui/www-demo/app/chart-locf.js';
import * as chartist from '../../src/services/ui/www-demo/vendor/chartist-2.2.1/index.js';
const asLibrary=lineChart=>({lineChart,lineChartConfig:chartist.lineChartConfig,
  SvgPath:chartist.SvgPath,fixedScaleAxis:chartist.fixedScaleAxis});

const descriptions=JSON.parse(readFileSync(new URL('./fixtures/charts.json',import.meta.url),'utf8'));
configureChartCatalogue(descriptions);

class Element {
  constructor(tag='bbx-chart'){
    this.tagName=tag;this.children=[];this.isConnected=false;
    this.attributes={};this.style={setProperty(){}};
  }
  setAttribute(name,value){this.attributes[name]=String(value);}
  append(...els){this.children.push(...els);}
  replaceChildren(...els){this.children=[...els];}
  get textContent(){return this._text??this.children.map(c=>c.textContent??'').join('');}
  set textContent(value){this._text=String(value);this.children=[];}
}
const defined=new Map();
globalThis.HTMLElement=Element;
globalThis.customElements={get:tag=>defined.get(tag),define:(tag,ctor)=>defined.set(tag,ctor)};
globalThis.document={createElement:tag=>new Element(tag)};
const {BbxChart,setChartistLoaderForTests}=await import('../../src/services/ui/www-demo/app/bbx-chart.js');

test('Lua chart placements and detail modes are finite',()=>{
  assert.equal(chartPlacement('internet.hero'),'internet.aggregate.traffic');
  assert.equal(chartPlacement('internet.source.glance'),'internet.source.traffic');
  assert.equal(chartPresentation('standard').mode,'normal');
  assert.equal(chartPresentation('detailed').mode,'expert');
  assert.equal(chartPresentation('normal').blend_ms,0);
  assert.equal(chartPresentation('normal').window_ms,60000);
  const tampered=structuredClone(descriptions);
  tampered.placements['internet.source.glance']='internet.aggregate.traffic';
  assert.throws(()=>validateChartCatalogue(tampered),/placement/);
  tampered.placements['internet.source.glance']='internet.source.traffic';
  tampered.definitions['internet.source.traffic'].series[0].colour='url(evil)';
  assert.throws(()=>validateChartCatalogue(tampered),/series/);
  const badMotion=structuredClone(descriptions);
  badMotion.presentations.normal.blend_ms=8000;
  assert.throws(()=>validateChartCatalogue(badMotion),/presentation/);
});

test('series retain missing samples and do not invent measured capacity',()=>{
  const d=descriptions.definitions['internet.source.performance'];
  const sample=chartSeries([
    {atMs:0,downBps:7000000},{atMs:5000,downBps:null},
    {atMs:10000,downBps:12000000,capacityDownBps:42000000},
    {atMs:15000,downBps:13000000,capacityDownBps:42000000},
  ],d);
  assert.deepEqual(sample.columns[0],[null,null,42,42]);
  assert.deepEqual(sample.columns[1],[7,null,12,13]);
  assert.equal(sample.hasData,true);
  assert.equal(chartSeries([{atMs:0,downBps:3}],d).hasData,false);
});

test('bundled Chartist v2 updates receive compiled data and moving-axis configuration',()=>{
  const first=chartist.lineChartConfig({series:[{name:'download',data:[{x:0,y:10},{x:1,y:12}]}]},
    {axisX:{type:chartist.fixedScaleAxis(),low:0,high:30,divisor:4}});
  const after=chartist.lineChartConfig({series:[{name:'download',data:[{x:1,y:12},{x:2,y:21}]}]},
    {axisX:{type:chartist.fixedScaleAxis(),low:1,high:31,divisor:4}});
  assert.deepEqual(first.data.series[0].data.map(p=>p.y),[10,12]);
  assert.deepEqual(after.data.series[0].data.map(p=>p.y),[12,21]);
  assert.equal(first.axes.config.x.low,0);
  assert.equal(after.axes.config.x.low,1);
  assert.equal(after.axes.config.x.high,31);
  assert.ok(Array.isArray(after.layers));
});

test('Chartist is the exclusive renderer and owns chart destruction',async()=>{
  const calls=[];
  setChartistLoaderForTests(async()=>asLibrary((mount,data,options)=>{
    calls.push({mount,data,options});
    return {destroy(){calls.push('destroy');}};
  }));
  const element=new BbxChart();
  element.setChart({id:'internet.source.traffic',detail:'glance',
    rows:[{atMs:0,downBps:8000000,upBps:200000},{atMs:5000,downBps:10000000,upBps:400000}],
    title:'Recent traffic',translate:key=>key});
  element.isConnected=true;
  element.connectedCallback();
  await new Promise(resolve=>setImmediate(resolve));
  assert.equal(calls.length,1);
  assert.equal(calls[0].mount.tagName,'div');
  assert.deepEqual(calls[0].data.series.map(s=>s.data),
    [[{x:0,y:8},{x:5,y:10}],[{x:0,y:.2},{x:5,y:.4}]]);
  assert.equal(calls[0].options.axisX.showLabel,false);
  assert.equal(element.children.some(node=>node.tagName==='svg'),false);
  element.isConnected=false;
  element.disconnectedCallback();
  await Promise.resolve();
  assert.equal(calls[1],'destroy');
});

test('failure to load Chartist is an explicit error, never a fallback chart',async()=>{
  const original=console.error;console.error=()=>{};
  try{
    setChartistLoaderForTests(async()=>{throw Error('required dependency absent');});
    const element=new BbxChart();
    element.setChart({id:'internet.source.traffic',detail:'expert',
      rows:[{atMs:0,downBps:4000000},{atMs:1000,downBps:6000000}],title:'Traffic',translate:k=>k});
    element.isConnected=true;element.connectedCallback();
    await new Promise(resolve=>setImmediate(resolve));
    const root=element.children[0];
    assert.equal(root.children[0].attributes.role,'alert');
    assert.match(root.textContent,/Chartist v2 could not be loaded/);
    assert.equal(element.children.some(n=>n.tagName==='svg'),false);
  } finally {console.error=original;}
});

test('chart updates in place, keeps the open data disclosure and avoids redraws on unchanged samples',async()=>{
  const calls=[];
  setChartistLoaderForTests(async()=>asLibrary((mount,data,options)=>{
    calls.push({kind:'create',data,options});
    return {update(next){calls.push({kind:'update',config:next});},destroy(){calls.push({kind:'destroy'});}};
  }));
  const first=[{atMs:0,downBps:7000000,upBps:1000000},{atMs:5000,downBps:11000000,upBps:1500000}];
  const element=new BbxChart();element.isConnected=true;
  element.setChart({id:'internet.source.traffic',detail:'expert',rows:first,title:'Primary modem traffic',translate:k=>k});
  await new Promise(resolve=>setImmediate(resolve));
  assert.equal(calls[0].kind,'create');
  assert.equal(typeof calls[0].options.lineSmooth,'function');
  const disclosure=element.children.find(c=>c.tagName==='details');
  assert.ok(disclosure);
  disclosure.open=true;
  const before=element.children[0];
  element.setChart({id:'internet.source.traffic',detail:'expert',rows:first,title:'Primary modem traffic',translate:k=>k});
  assert.equal(calls.length,1,'No redraw on a clock tick without a fresh observation');
  element.setChart({id:'internet.source.traffic',detail:'expert',rows:[...first,{atMs:10000,downBps:9000000,upBps:1400000}],title:'Primary modem traffic',translate:k=>k});
  assert.equal(calls[1].kind,'update');
  assert.deepEqual(calls[1].config.data.series[0].data.map(point=>point.y),[7,11,9]);
  assert.equal(calls[1].config.axes.config.x.type.kind,'fixedScale');
  assert.equal(element.children[0],before);
  assert.equal(element.children.find(c=>c.tagName==='details'),disclosure);
  assert.equal(disclosure.open,true);
  element.isConnected=false;element.disconnectedCallback();await Promise.resolve();
  assert.equal(calls.at(-1).kind,'destroy');
});

test('reactively reusing the same chart node preserves disclosure across parent replacement',async()=>{
  const prior=document.createElement;
  document.createElement=tag=>tag==='bbx-chart'?new BbxChart():prior(tag);
  try{
    const points=[{atMs:0,downBps:6000000,upBps:500000},{atMs:5000,downBps:7000000,upBps:700000}];
    const loader=[];
    setChartistLoaderForTests(async()=>asLibrary(()=>({update(d){loader.push('update');},destroy(){loader.push('destroy');}})));
    const spec={detail:'expert',key:'uplink:primary',title:'Primary',translate:k=>k};
    const {renderChart,clearChartInstances}=await import('../../src/services/ui/www-demo/app/bbx-chart.js');
    const first=renderChart('internet.source.traffic',points,spec);
    first.isConnected=true;first.connectedCallback();
    await new Promise(resolve=>setImmediate(resolve));
    const details=first.children.find(c=>c.tagName==='details');details.open=true;
    const again=renderChart('internet.source.traffic',points,spec);
    assert.equal(again,first);
    first.isConnected=false;first.disconnectedCallback();
    first.isConnected=true;first.connectedCallback();
    await Promise.resolve();
    assert.equal(details.open,true);
    assert.ok(!loader.includes('destroy'),'moving the chart must not destroy Chartist');
    assert.equal(first.children.find(c=>c.tagName==='details'),details);
    clearChartInstances();
    assert.ok(loader.includes('destroy'));
  } finally {document.createElement=prior;}
});

test('irregular timestamps use measured time, not evenly spaced categories',()=>{
  const def=descriptions.definitions['internet.source.traffic'];
  const x=chartSeries([{atMs:0,downBps:9000000,upBps:1000000},
    {atMs:95,downBps:11000000,upBps:900000},
    {atMs:2400,downBps:4000000,upBps:400000}],def);
  assert.deepEqual(x.data.series[0].data.map(p=>p.x),[0,.095,2.4]);
  assert.equal(x.points.length,3);
});

test('Lua-selected signal chart uses precise LOCF corners and retains real negative dBm',async()=>{
  const d=descriptions.definitions['internet.source.signal'];
  assert.equal(d.unit,'dBm');
  assert.equal(chartPlacement('internet.source.signal'),'internet.source.signal');
  const points=chartSeries([{atMs:125,rsrpDbm:-105},
    {atMs:270,rsrpDbm:-83},{atMs:355,rsrpDbm:-113}],d);
  assert.deepEqual(points.columns[0],[-105,-83,-113]);
  assert.deepEqual(points.data.series[0].data.map(x=>x.x),[.125,.27,.355]);
  const calls=[];
  setChartistLoaderForTests(async()=>asLibrary((_mount,_data,options)=>{
    calls.push(options);return {destroy(){},update(){}};
  }));
  const component=new BbxChart();component.isConnected=true;
  component.setChart({id:'internet.source.signal',detail:'expert',rows:[
    {atMs:125,rsrpDbm:-105},{atMs:270,rsrpDbm:-83}],title:'Signal',translate:k=>k});
  await new Promise(resolve=>setImmediate(resolve));
  assert.equal(calls.length,1);
  assert.equal(typeof calls[0].lineSmooth,'function');
  assert.equal('low' in calls[0],false,'negative dBm must not be constrained to zero');
  component.release();
});

test('Chartist updates are coalesced on animation frames without dropping data',async()=>{
  const original=globalThis.requestAnimationFrame;
  const originalCancel=globalThis.cancelAnimationFrame;
  let scheduled=null;
  globalThis.requestAnimationFrame=fn=>{scheduled=fn;return 7;};
  globalThis.cancelAnimationFrame=()=>{scheduled=null;};
  const calls=[];
  try{
    setChartistLoaderForTests(async()=>asLibrary(()=>({
      update:(value)=>calls.push(value),destroy(){}
    })));
    const comp=new BbxChart();comp.isConnected=true;
    const rows=[{atMs:100,downBps:12000000,upBps:1000000},
      {atMs:200,downBps:14000000,upBps:1500000}];
    comp.setChart({id:'internet.source.traffic',detail:'expert',rows,title:'Traffic',translate:k=>k});
    await new Promise(resolve=>setImmediate(resolve));
    comp.setChart({id:'internet.source.traffic',detail:'expert',rows:[...rows,{atMs:225,downBps:8000000,upBps:500000}],title:'Traffic',translate:k=>k});
    comp.setChart({id:'internet.source.traffic',detail:'expert',rows:[...rows,{atMs:225,downBps:8000000,upBps:500000},{atMs:245,downBps:16000000,upBps:1400000}],title:'Traffic',translate:k=>k});
    assert.equal(calls.length,0);
    assert.ok(scheduled);
    scheduled(100);
    assert.equal(calls.length,1);
    assert.deepEqual(calls[0].data.series[0].data.map(p=>p.x),[.1,.2,.225,.245]);
    comp.release();
  }finally{
    globalThis.requestAnimationFrame=original;
    globalThis.cancelAnimationFrame=originalCancel;
  }
});

test('held LOCF line advances in time without creating an observation',()=>{
  const d=descriptions.definitions['internet.source.traffic'];
  const original=[{atMs:0,downBps:6000000,upBps:500000},
    {atMs:1250,downBps:12000000,upBps:1200000}];
  const series=chartSeries(original,d);
  const first=heldChartFrame(series,2500,30000);
  const later=heldChartFrame(series,3800,30000);
  assert.deepEqual(first.data.series[0].data.map(p=>p.x),[0,1.25,2.5]);
  assert.deepEqual(first.data.series[0].data.map(p=>p.y),[6,12,12]);
  assert.deepEqual(later.data.series[0].data.map(p=>p.y),[6,12,12]);
  assert.equal(later.data.series[0].data.at(-1).x,3.8);
  assert.equal(series.points.length,2,'display endpoint must not enter observations');
  const missing=chartSeries([...original,{atMs:2000,downBps:null,upBps:null}],d);
  const gap=heldChartFrame(missing,3500,30000);
  assert.equal(gap.data.series[0].data.at(-1).y,null,
    'unknown values must not carry forward as valid measurements');
});

test('Chartist interpolation holds a value and rounds only transition corners',()=>{
  const interpolate=roundedLocf(chartist.SvgPath);
  const points=[{value:{x:0,y:8}},{value:{x:1,y:8}},
    {value:{x:2,y:20}},{value:{x:3,y:20}}];
  const path=interpolate([0,40,30,40,70,12,100,12],points);
  assert.deepEqual(path.pathElements.map(p=>p.command),['M','L','L','C','L']);
  assert.equal(path.pathElements.at(-1).x,100);
  assert.equal(path.pathElements.at(-1).y,12);
  assert.equal(path.pathElements.find(p=>p.command==='C').x,70);
  assert.equal(path.pathElements.find(p=>p.command==='C').y,12);
});

test('live Chartist scrolls the held endpoint; disclosure retains only real samples',async()=>{
  const originalPerformance=globalThis.performance;
  const originalRaf=globalThis.requestAnimationFrame;
  const originalCancel=globalThis.cancelAnimationFrame;
  let time=0,callback=null;
  globalThis.performance={now:()=>time};
  globalThis.requestAnimationFrame=fn=>{callback=fn;return 13;};
  globalThis.cancelAnimationFrame=()=>{callback=null;};
  const updates=[];
  try{
    setChartistLoaderForTests(async()=>asLibrary((mount,data,options)=>{
      updates.push({kind:'create',data,options});
      return {update(config){updates.push({kind:'update',config});},destroy(){}};
    }));
    const element=new BbxChart();element.isConnected=true;
    const rows=[{atMs:0,downBps:9000000,upBps:800000},
      {atMs:1000,downBps:11000000,upBps:900000}];
    element.setChart({id:'internet.source.traffic',detail:'expert',rows,nowMs:1000,
      title:'Live traffic',translate:k=>k});
    await new Promise(resolve=>setImmediate(resolve));
    assert.equal(updates[0].kind,'create');
    assert.ok(callback,'display clock requests another frame');
    const details=element.children.find(c=>c.tagName==='details');
    details.open=true;
    const rowCount=details.children.at(-1).children.at(-1).children.length;
    time=2400;const frame=callback;frame(2400);
    assert.equal(updates.at(-1).kind,'update');
    assert.equal(updates.at(-1).config.data.series[0].data.at(-1).x,3.4);
    assert.equal(updates.at(-1).config.data.series[0].data.at(-1).y,11);
    assert.equal(details.open,true);
    assert.equal(details.children.at(-1).children.at(-1).children.length,rowCount,
      'the held endpoint is never an observation table row');
    element.release();
  }finally{
    globalThis.performance=originalPerformance;
    globalThis.requestAnimationFrame=originalRaf;
    globalThis.cancelAnimationFrame=originalCancel;
  }
});

test('Lua performance policy uses Chartist areas and extrema without a y-axis',async()=>{
  const policy=descriptions.definitions['internet.source.performance'].rendering;
  assert.deepEqual(policy,{time_flow:'away-from-figures',area:'subtle',area_opacity_percent:10,
    extrema:'visible-high-low'});
  const captured=[];
  setChartistLoaderForTests(async()=>asLibrary((_mount,data,options)=>{
    captured.push({data,options});
    return {update:config=>captured.push({config}),destroy(){}};
  }));
  const old=document.documentElement;
  document.documentElement={dir:'ltr'};
  try{
    const element=new BbxChart();element.isConnected=true;
    element.setChart({id:'internet.source.performance',detail:'glance',
      rows:[{atMs:0,capacityDownBps:31000000,downBps:8000000},
        {atMs:10000,capacityDownBps:31000000,downBps:12000000},
        {atMs:20000,capacityDownBps:29000000,downBps:9000000}],
      title:'Download performance',translate:k=>k,nowMs:30000});
    await new Promise(resolve=>setImmediate(resolve));
    assert.equal(captured[0].options.showArea,true);
    assert.equal(captured[0].options.areaBase,0);
    assert.equal(captured[0].options.axisY.showLabel,false);
    assert.equal(captured[0].options.axisY.low,0);
    assert.ok(captured[0].data.series[1].data[0].x<captured[0].data.series[1].data.at(-1).x);
    assert.deepEqual(captured[0].data.series[1].data.slice(0,3).map(p=>p.y),[9,9,12]);
    const extrema=element.children.find(node=>node.className==='bbx-chart-extrema');
    assert.ok(extrema,'labels are layered above Chartist, not painted by a substitute');
    assert.ok(element._extremaLabels.size>=3);
    const before=extrema;
    document.documentElement.dir='rtl';
    element._onDirectionChange();
    assert.equal(element.children.find(node=>node.className==='bbx-chart-extrema'),before);
    assert.ok(captured.some(x=>x.config));
    assert.ok(captured.at(-1).config.data.series[1].data[0].y===8,
      'RTL retains original chronological sample order');
    element.release();
  }finally{document.documentElement=old;}
});

test('direction-aware LOCF keeps its exact transition timestamps and never adds observations',()=>{
  const definition=descriptions.definitions['internet.source.performance'];
  const rows=[{atMs:0,capacityDownBps:30000000,downBps:8000000},
    {atMs:10000,capacityDownBps:30000000,downBps:12000000},
    {atMs:20000,capacityDownBps:30000000,downBps:9000000}];
  const source=chartSeries(rows,definition);
  const frame=heldChartFrame(source,30000,30000);
  const ltr=orientChartFrame(frame,{awayFromFigures:true,rtl:false});
  const rtl=orientChartFrame(frame,{awayFromFigures:true,rtl:true});
  assert.deepEqual(ltr.data.series[1].data.map(p=>p.y),[9,9,12,8]);
  assert.deepEqual(ltr.data.series[1].data.map(p=>p.x),[0,10,20,30]);
  assert.deepEqual(rtl.data.series[1].data.map(p=>p.y),[8,12,9,9]);
  assert.equal(source.points.length,3,'held endpoint belongs to display only');
  const extrema=visibleChartExtrema(ltr);
  assert.ok(extrema.some(p=>p.series===1&&p.kind==='high'&&p.y===12));
  assert.ok(extrema.some(p=>p.series===1&&p.kind==='low'&&p.y===8));
  assert.equal(extrema.filter(p=>p.series===0).length,1,
    'a constant capacity line has one value label, not coincident high/low labels');
  const interpolate=roundedLocf(chartist.SvgPath,{reverseHold:true});
  const path=interpolate([0,8,10,8,20,4,30,12],ltr.data.series[1].data.map(p=>({value:p})));
  const commands=path.pathElements;
  assert.ok(commands.some(p=>p.command==='L'&&p.x===10&&p.y===4),
    'reverse LOCF changes at the newer timestamp, not the older one');
  assert.ok(commands.some(p=>p.command==='L'&&p.x===20&&p.y===12));
});

test('offscreen charts defer painting, keep incoming observations and resume the same chart instance',async()=>{
  const savedIO=globalThis.IntersectionObserver,savedRAF=globalThis.requestAnimationFrame,savedCancel=globalThis.cancelAnimationFrame;
  let observer,frame=null,disconnected=false;
  globalThis.IntersectionObserver=class {
    constructor(cb){this.cb=cb;observer=this;}
    observe(target){this.target=target;}
    disconnect(){disconnected=true;}
    emit(isIntersecting){this.cb([{target:this.target,isIntersecting}]);}
  };
  globalThis.requestAnimationFrame=cb=>{frame=cb;return 1;};globalThis.cancelAnimationFrame=()=>{frame=null;};
  const calls=[];
  setChartistLoaderForTests(async()=>asLibrary((_mount,data)=>{
    calls.push(['create',data]);return {update:c=>calls.push(['update',c.data]),destroy:()=>calls.push(['destroy'])};
  }));
  try{
    const element=new BbxChart();
    const rows=[{atMs:0,downBps:1000000,upBps:100000},{atMs:1000,downBps:2000000,upBps:100000}];
    const set=(rows,nowMs)=>element.setChart({id:'internet.source.traffic',detail:'expert',rows,nowMs,title:'Traffic',translate:k=>k});
    set(rows,1000);element.isConnected=true;element.connectedCallback();
    await new Promise(r=>setImmediate(r));assert.equal(calls.length,0);
    observer.emit(true);await new Promise(r=>setImmediate(r));
    assert.equal(calls[0][0],'create');const mounted=element._chart,details=element._dom.details;details.open=true;
    observer.emit(false);assert.equal(frame,null);
    set([...rows,{atMs:2000,downBps:9000000,upBps:200000}],2000);
    assert.equal(calls.length,1);assert.equal(element._config.series.points.length,3);
    observer.emit(true);assert.equal(element._chart,mounted);assert.equal(element._dom.details,details);assert.equal(details.open,true);
    assert.equal(calls.at(-1)[0],'update');assert.equal(calls.at(-1)[1].series[0].data.at(-1).y,9);
    element.release();assert.ok(disconnected);assert.equal(calls.at(-1)[0],'destroy');
  }finally{globalThis.IntersectionObserver=savedIO;globalThis.requestAnimationFrame=savedRAF;globalThis.cancelAnimationFrame=savedCancel;}
});


test('shared scale updates existing charts and single-series sparklines use identical physical axes',async()=>{
  const captured=[];
  setChartistLoaderForTests(async()=>asLibrary((_mount,data,options)=>{
    captured.push({data,options});return {update:config=>captured.push({config}),destroy(){}};
  }));
  const chart=new BbxChart();chart.isConnected=true;
  const rows=[{atMs:0,capacityDownBps:30000000,downBps:10000000},{atMs:1000,capacityDownBps:31000000,downBps:11000000}];
  chart.setChart({id:'internet.source.performance',rows,detail:'glance',yMax:80});
  await new Promise(resolve=>setImmediate(resolve));
  assert.equal(captured[0].options.axisY.high,80);
  const plot=chart.children[0];
  chart.setChart({id:'internet.source.performance',rows,detail:'glance',yMax:100});
  await new Promise(resolve=>setImmediate(resolve));
  assert.equal(chart.children[0],plot);assert.equal(captured.at(-1).config.axes.config.y.high,100);
  chart.release();
  const spark=new BbxChart();spark.isConnected=true;
  spark.setChart({id:'internet.source.usage',rows,detail:'glance',sparkline:true,yMax:80});
  await new Promise(resolve=>setImmediate(resolve));
  assert.match(spark.className,/bbx-chart-sparkline/);
  assert.equal(captured.at(-1).options.axisX.showLabel,false);
  assert.equal(captured.at(-1).options.axisY.showLabel,false);
  assert.equal(spark.children.length,1,'only the accessible plot, no axes, legend or table');
  assert.equal(captured.at(-1).options.axisY.high,80);
  assert.equal(captured.at(-1).options.axisY.low,0);
  assert.equal(captured.at(-1).options.axisY.offset,0);
  assert.equal(captured.at(-1).options.axisX.offset,0);
  const capacity=new BbxChart();capacity.isConnected=true;
  capacity.setChart({id:'internet.source.capacity',rows,detail:'glance',sparkline:true,yMax:80});
  await new Promise(resolve=>setImmediate(resolve));
  assert.equal(captured.at(-1).options.axisY.high,80);
  assert.equal(captured.at(-1).options.axisY.low,0);
  assert.deepEqual(captured.at(-1).data.series[0].data.map(p=>p.y),[30,31]);
  capacity.release();spark.release();
});

test('changing a chart title refreshes accessible text without replacing the plot',async()=>{
  const calls=[];
  setChartistLoaderForTests(async()=>asLibrary(()=>{
    calls.push('create');return {update(){calls.push('update');},destroy(){calls.push('destroy');}};
  }));
  const el=new BbxChart();el.isConnected=true;
  const rows=[{atMs:0,downBps:1000000,upBps:200000},{atMs:1000,downBps:2000000,upBps:200000}];
  const set=title=>el.setChart({id:'internet.source.traffic',rows,detail:'expert',title});
  set('Before');await new Promise(r=>setImmediate(r));
  const plot=el._dom.plot,details=el._dom.details;details.open=true;
  set('After');await new Promise(r=>setImmediate(r));
  assert.equal(el._dom.plot,plot);assert.equal(el._dom.details,details);assert.equal(details.open,true);
  assert.match(plot.attributes['aria-label'],/After/);
  assert.equal(calls.filter(c=>c==='create').length,1);
  el.release();
});

test('a repeated missing-history snapshot retains the same placeholder',()=>{
  const el=new BbxChart();el.isConnected=true;
  const set=()=>el.setChart({id:'internet.source.usage',rows:[],detail:'glance',sparkline:true});
  set();const placeholder=el.children[0];set();
  assert.equal(el.children[0],placeholder);
  assert.match(placeholder.className,/visually-hidden/);
  assert.ok(placeholder.textContent.length>0,'missing history remains accessible');
  el.release();
  const full=new BbxChart();full.isConnected=true;
  full.setChart({id:'internet.source.usage',rows:[],detail:'glance'});
  assert.equal(full.children[0].className,'bbx-chart-empty');
  full.release();
});
