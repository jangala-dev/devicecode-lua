/** Join independent source observations for a two-line LOCF display.
 * The output is a presentation projection, never another Devicecode reading.
 * `reported` identifies which quantities genuinely had a source observation
 * at each time; all other plotted values are held from earlier evidence.
 */
export function sourcePerformanceHistory(source){
  const events=[];
  for(const row of source?.measurements?.capacityHistory||[]){
    if(Number.isSafeInteger(row.atMs)&&row.atMs>=0&&Number.isSafeInteger(row.capacityDownBps))
      events.push({atMs:row.atMs,kind:'capacity',value:row.capacityDownBps});
  }
  for(const row of source?.measurements?.history||[]){
    if(Number.isSafeInteger(row.atMs)&&row.atMs>=0)
      events.push({atMs:row.atMs,kind:'usage',value:Number.isSafeInteger(row.downBps)&&row.downBps>=0&&row.downBps<=1e12?row.downBps:null});
  }
  events.sort((a,b)=>a.atMs-b.atMs||(a.kind===b.kind?0:a.kind==='capacity'?-1:1));
  let capacity=null,usage=null;
  const output=[];
  for(const event of events){
    const current=output.at(-1);
    if(event.kind==='capacity')capacity=event.value;
    else usage=event.value;
    if(current?.atMs===event.atMs){
      current.capacityDownBps=capacity;current.downBps=usage;
      current.reported[event.kind]=true;
    }else output.push({atMs:event.atMs,capacityDownBps:capacity,downBps:usage,
      reported:{[event.kind]:true}});
  }
  return output;
}
