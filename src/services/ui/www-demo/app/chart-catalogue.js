/** Finite browser verification of the Lua-compiled chart catalogue. */
const DEFS={
  'internet.aggregate.traffic':'product',
  'internet.source.traffic':'internet-connection',
  'internet.source.performance':'internet-connection',
  'internet.source.capacity':'internet-connection',
  'internet.source.usage':'internet-connection',
  'internet.source.signal':'internet-connection',
};
const METRICS=new Set(['traffic.download','traffic.upload','capacity.download','signal.rsrp']);
const COLOURS=new Set(['sky','purple','mint','coral']);
const MODES=['glance','normal','expert'];
const SLOTS={'internet.hero':'product','internet.source.glance':'internet-connection',
  'internet.source.workspace':'internet-connection',
  'internet.source.measured_capacity':'internet-connection',
  'internet.source.performance.glance':'internet-connection',
  'internet.source.capacity.glance':'internet-connection',
  'internet.source.usage.glance':'internet-connection',
  'internet.source.signal':'internet-connection'};
const PRESENTATIONS={height:new Set(['compact','medium','large']),axes:new Set(['none','minimal','full'])};
function keys(obj,allow,where){
  if(!obj||typeof obj!=='object'||Array.isArray(obj)||
      Object.keys(obj).some(key=>!allow.has(key)))throw Error(`Invalid chart ${where}`);
}
const keyset=(...values)=>new Set(values);
export function validateChartCatalogue(catalogue){
  keys(catalogue,keyset('schema','definitions','presentations','placements'),'catalogue');
  if(catalogue.schema!=='devicecode.ui.charts/1')throw Error('Unsupported chart catalogue schema');
  keys(catalogue.definitions,new Set(Object.keys(DEFS)),'definitions');
  for(const [id,resource] of Object.entries(DEFS)){
    const d=catalogue.definitions[id];
    keys(d,keyset('title','kind','resource','unit','series','rendering'),id);
    if(d.kind!=='timeseries'||d.resource!==resource||!(d.unit==='Mbit/s'||(id==='internet.source.signal'&&d.unit==='dBm'))||
       !/^chart\.[a-z_.]+$/.test(d.title)||!Array.isArray(d.series)||d.series.length!==(['internet.source.signal','internet.source.capacity','internet.source.usage'].includes(id)?1:2))throw Error(`Invalid chart ${id}`);
    if(d.rendering){
      if(id==='internet.source.signal'){
        keys(d.rendering,keyset('curve','blend_ms','window_ms'),id+'.rendering');
        if(d.rendering.curve!=='rounded-step'||d.rendering.blend_ms!==0||d.rendering.window_ms!==30000)
          throw Error(`Invalid instrument chart rendering ${id}`);
      }else if(id==='internet.source.performance'){
        keys(d.rendering,keyset('time_flow','area','area_opacity_percent','extrema'),id+'.rendering');
        if(d.rendering.time_flow!=='away-from-figures'||d.rendering.area!=='subtle'||
           d.rendering.extrema!=='visible-high-low'||
           !Number.isInteger(d.rendering.area_opacity_percent)||d.rendering.area_opacity_percent<3||
           d.rendering.area_opacity_percent>18)throw Error('Invalid performance rendering policy');
      }else throw Error(`Invalid rendering override ${id}`);
    }
    if(id==='internet.source.capacity'&&d.series[0].metric!=='capacity.download')throw Error('Invalid capacity metric');
    if(id==='internet.source.usage'&&d.series[0].metric!=='traffic.download')throw Error('Invalid usage metric');
    const used=new Set();
    for(const s of d.series){
      keys(s,keyset('metric','label','colour'),id+'.series');
      if(!METRICS.has(s.metric)||used.has(s.metric)||!COLOURS.has(s.colour)||
         !/^chart\.[a-z_]+$/.test(s.label))throw Error(`Invalid chart series ${id}`);
      used.add(s.metric);
    }
  }
  keys(catalogue.placements,new Set(Object.keys(SLOTS)),'placements');
  for(const [slot,resource] of Object.entries(SLOTS)){
    if(DEFS[catalogue.placements[slot]]!==resource)throw Error('Invalid Lua chart placement '+slot);
  }
  keys(catalogue.presentations,new Set(MODES),'presentations');
  for(const mode of MODES){
    const p=catalogue.presentations[mode];
    keys(p,keyset('height','axes','legend','table','points','curve','blend_ms','window_ms'),'presentation '+mode);
    if(!PRESENTATIONS.height.has(p.height)||!PRESENTATIONS.axes.has(p.axes)||
       typeof p.legend!=='boolean'||typeof p.table!=='boolean'||typeof p.points!=='boolean'||
       p.curve!=='rounded-step'||!Number.isInteger(p.window_ms)||p.window_ms<10000||p.window_ms>3600000||!Number.isInteger(p.blend_ms)||
       p.blend_ms<0||p.blend_ms>1200)
      throw Error('Invalid chart presentation '+mode);
  }
  return catalogue;
}
let active=null;
export function configureChartCatalogue(catalogue){active=validateChartCatalogue(catalogue);}
export function chartDefinition(id){
  if(!active)throw Error('Lua chart catalogue not configured');
  const definition=active.definitions[id];
  if(!definition)throw Error('Unknown Lua chart: '+id);
  return definition;
}
export function chartPresentation(detail){
  if(!active)throw Error('Lua chart catalogue not configured');
  const mode=detail==='standard'?'normal':detail==='detailed'?'expert':detail;
  const result=active.presentations[mode];
  if(!result)throw Error('Unsupported chart presentation '+detail);
  return {mode,...result};
}

export function chartPlacement(slot){
  if(!active)throw Error('Lua chart catalogue not configured');
  const id=active.placements[slot];
  if(!id)throw Error('Unknown Lua chart placement '+slot);
  return id;
}
