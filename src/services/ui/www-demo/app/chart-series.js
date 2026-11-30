/** Timestamp-true Chartist data. No synthetic samples or silent interpolation. */
const FIELD={
  'traffic.download':['downBps',1e6],
  'traffic.upload':['upBps',1e6],
  'capacity.download':['capacityDownBps',1e6],
  'signal.rsrp':['rsrpDbm',1],
};
const valid=(n,metric)=>Number.isFinite(n)&&
  (metric==='signal.rsrp'?n>=-170&&n<=-30:Number.isSafeInteger(n)&&n>=0&&n<=1e12);
export function chartSeries(rows,definition){
  if(!Array.isArray(rows))throw Error('Invalid chart observations');
  const points=[];
  let previous=-1;
  for(const row of rows){
    if(!Number.isSafeInteger(row?.atMs)||row.atMs<0||row.atMs<=previous)continue;
    previous=row.atMs;
    points.push(row);
  }
  const columns=definition.series.map(s=>{
    const field=FIELD[s.metric];
    if(!field)throw Error('Unsupported chart metric '+s.metric);
    return points.map(row=>valid(row[field[0]],s.metric)?row[field[0]]/field[1]:null);
  });
  const hasData=columns.some(series=>series.filter(Number.isFinite).length >= (definition.series.length===1?1:2));
  const data={series:columns.map((column,i)=>({
    name:`series-${i}`,
    data:column.map((y,j)=>({x:points[j].atMs/1000,y})),
  }))};
  return {hasData,points,columns,data,last:columns.map(col=>col.at(-1)??null)};
}

/** A display-only frame. The final value is carried to the current time;
 * it is NOT inserted into the observations or accessible measurements table.
 * No interpolation between changes is performed by this function.
 */
export function heldChartFrame(series,nowMs,windowMs){
  if(!Number.isSafeInteger(nowMs)||nowMs<0||!Number.isInteger(windowMs)||windowMs<1000)
    throw Error('Invalid LOCF display clock');
  const at=Math.max(nowMs,series.points.at(-1)?.atMs??0);
  const start=Math.max(0,at-windowMs);
  const plotted=series.columns.map((values,i)=>{
    const samples=[];
    let before=null;
    for(let j=0;j<series.points.length;j++){
      const t=series.points[j].atMs;
      const y=values[j];
      if(t<start){before={x:t/1000,y};continue;}
      if(t>at)break;
      samples.push({x:t/1000,y});
    }
    if(before){samples.unshift({x:start/1000,y:before.y});}
    const latest=samples.at(-1);
    if(latest&&latest.y!==null&&at>latest.x*1000)
      samples.push({x:at/1000,y:latest.y,held:true});
    return {name:`series-${i}`,data:samples.map(({x,y})=>({x,y}))};
  });
  return {data:{series:plotted},startMs:start,endMs:at,
    hasData:plotted.some(row=>row.data.some(point=>Number.isFinite(point.y)))};
}

/** Presentation-only mirror of the x coordinate. In LTR the chart is to the
 * right of its figures, so recent samples enter on the LEFT and older ones
 * travel rightwards. RTL reverses both the card's physical order and the
 * direction of travel. Original timestamps and the observation table do not
 * change, and LOCF still holds between accepted readings. */
export function orientChartFrame(frame,{awayFromFigures=false,rtl=false}={}){
  if(!awayFromFigures||rtl)return frame;
  const lo=frame.startMs/1000,hi=frame.endMs/1000;
  return {...frame,data:{series:frame.data.series.map(s=>({...s,
    data:[...s.data].reverse().map(p=>({...p,x:lo+hi-p.x}))}))}};
}

/** Extrema of visible carried values, not new observations. A constant series
 * has just one label, since its high and low are identical. */
export function visibleChartExtrema(frame){
  if(!Number.isFinite(frame.startMs)||!Number.isFinite(frame.endMs))return [];
  const lo=frame.startMs/1000,hi=frame.endMs/1000;
  const width=Math.max(hi-lo,.001);
  const results=[];
  for(const [i,series] of frame.data.series.entries()){
    const valid=series.data.filter(p=>Number.isFinite(p.x)&&Number.isFinite(p.y));
    if(!valid.length)continue;
    const high=valid.reduce((a,p)=>p.y>a.y?p:a);
    const low=valid.reduce((a,p)=>p.y<a.y?p:a);
    for(const [kind,p] of [['high',high],['low',low]]){
      if(kind==='low'&&high.y===low.y)continue;
      results.push({series:i,kind,x:p.x,y:p.y,position:Math.max(.08,Math.min(.92,(p.x-lo)/width))});
    }
  }
  return results;
}
