/** Evidence-bound semantic interpretations shared by the live and static views. */
export function onlineOf(source){
  // NET reachability beats the generic resource availability. A selected
  // route is not evidence of successful Internet connectivity.
  if(source.availability==='unavailable'||source.internetReachable===false||source.connection?.internetReachable===false)return 'offline';
  if(source.internetReachable===true||source.connection?.internetReachable===true)return 'online';
  if(source.availability==='available'||source.availability==='degraded')return 'online';
  if(source.availability==='unavailable')return 'offline';
  return 'unknown';
}
export function useOf(source){
  if(source.routing?.carryingTraffic===true)return 'in_use';
  if(source.routing?.carryingTraffic===false)return 'not_in_use';
  if(!source.routing?.selected)return 'not_in_use';
  return 'unknown_use';
}
export function signalLevel(rsrp,thresholds){
  if(!Number.isFinite(rsrp)||rsrp< -170||rsrp> -30)return null;
  return thresholds.reduce((n,threshold)=>n+(rsrp>=threshold?1:0),0);
}
export function simStatus(source){
  const sub=source.subscription;
  if(sub?.locked===true)return 'sim_locked';
  if(!sub)return source.connection?.simPresent===false?'no_sim':'not_reported';
  if(sub.kind==='esim-profile')return sub.enabled===false?'esim_disabled':'esim_profile';
  if(sub.enabled===false)return 'sim_disabled';
  return sub.available===true?'sim_inserted':'not_reported';
}

/** Canonical, finite ModemManager physical-modem state (not Internet reachability). */
export function modemState(source,template){
  const value=source.equipment?.modemState;
  return typeof value==='string'&&template.modem.states.includes(value)?value:null;
}

/** Icon identity is independent of operator copy and changes with SIM evidence. */
export function simIconKind(source,template){
  return template.identity.sim_icons[simStatus(source)];
}
