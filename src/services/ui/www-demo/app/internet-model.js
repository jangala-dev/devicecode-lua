/** Pure, conservative projections of the authenticated Product resource graph.
 * A route selected by the simulated NET resolver is not proof of traffic flow.
 * Missing observations stay unknown. No unmasked SIM identity is projected. */
const UPLINK='internet-connection/';
const POLICY='internet-routing-policy/default';
const enumOf=(value,values,fallback='unknown')=>values.includes(value)?value:fallback;
const isObject=v=>v!==null&&typeof v==='object'&&!Array.isArray(v);
const resourceRef=(resources,ref,prefix)=>typeof ref==='string'&&ref.startsWith(prefix)&&isObject(resources[ref])?resources[ref]:null;
const scalar=(value,otherwise=null)=>typeof value==='string'||typeof value==='number'||typeof value==='boolean'?value:otherwise;
const safeBps=n=>Number.isSafeInteger(n)&&n>=0&&n<=1e12?n:null;
const boundedName=n=>typeof n==='string'&&n.length>0&&n.length<=80?n:null;
// Backward-compatible ingestion of known legacy physical-slot identifiers.
// Unknown strings are not presented as an invented physical location.
export function projectSubscriptionLocation(state={}){
  const loc=state.location;
  if(isObject(loc)){
    if(loc.kind==='physical-slot'&&Number.isInteger(loc.index)&&loc.index>=1&&loc.index<=32)
      return {kind:'physical-slot',index:loc.index};
    if(loc.kind==='esim-profile'&&boundedName(loc.profile_name))
      return {kind:'esim-profile',profileName:loc.profile_name};
    return null;
  }
  const legacy=typeof state.slot==='string'?state.slot.match(/^(?:Slot |physical-)([1-9][0-9]?)$/):null;
  if(legacy&&Number(legacy[1])<=32)return {kind:'physical-slot',index:Number(legacy[1])};
  return null;
}
// MMModemState is owned by the physical modem. Do not derive it from
// the cellular data session or from NET reachability.
const modemStates=new Set(['failed','unknown','initializing','locked','disabled','disabling',
  'enabling','enabled','searching','registered','disconnecting','connecting','connected']);
const modemState=v=>typeof v==='string'&&modemStates.has(v)?v:null;
const speedTests=(rows,atMs)=>Array.isArray(rows)?rows.slice(-32).flatMap(r=>{
  const time=r?.at_ms,download=safeBps(r?.down_bps);
  if(!Number.isSafeInteger(time)||time<0||download===null||
     (atMs!==null&&time>atMs)||r.method!=='speedtest')return [];
  return [{atMs:time,capacityDownBps:download,method:'speedtest'}];
}).sort((a,b)=>a.atMs-b.atMs).filter((r,i,all)=>i===0||r.atMs!==all[i-1].atMs):[];

export function projectConnectivityHistory(history,resources={}){
  if(!Array.isArray(history))return [];
  let last=-1;
  return history.slice(-256).flatMap(row=>{
    if(!isObject(row)||!Number.isSafeInteger(row.at_ms)||row.at_ms<0||row.at_ms<last)return [];
    last=row.at_ms;
    const uplinks={};
    for(const key of Object.keys(resources).filter(k=>k.startsWith(UPLINK))){
      const sample=isObject(row.uplinks?.[key])?row.uplinks[key]:{};
      uplinks[key]={availability:enumOf(sample.availability,['available','degraded','unavailable','unknown']),
        inUse:typeof sample.in_use==='boolean'?sample.in_use:null,
        downBps:safeBps(sample.down_bps),upBps:safeBps(sample.up_bps),
        capacityDownBps:safeBps(sample.capacity_down_bps)};
    }
    return [{atMs:row.at_ms,downBps:safeBps(row.down_bps),upBps:safeBps(row.up_bps),uplinks}];
  });
}
export function routingDraft(policy){return policy&&isObject(policy.eligibility)&&Array.isArray(policy.priority)?{
  strategy:policy.strategy,priority:[...policy.priority],eligibility:{...policy.eligibility}}:null;}
export function projectPolicyImpact(model,policy){
  if(!policy||!Array.isArray(policy.priority))return {candidate:null,code:'no_draft',warning:'No policy draft'};
  const eligible=(name)=>policy.eligibility?.[name]===true;
  const next=['available','degraded'].flatMap(health=>policy.priority.filter(key=>eligible(key)&&model.uplinks.some(u=>u.key===key&&u.availability===health)))[0]||null;
  const current=model.selected?.key||null;
  return {candidate:next,changesPath:next!==current,
    code:!next?'no_path':next===current?'unchanged':'changed',
    warning:next?next===current?'The currently selected path would remain preferred under current conditions.':
      'The selected path could change if the proposal is applied.':'No usable eligible path under current observations.'};
}


export function projectInternetSources(resources={}, {selectedUplink=null,atMs=null,simulated=false,history=[],signalHistory={}}={}) {
  if(!isObject(resources))throw Error('Internet resources must be an object');
  const samples=projectConnectivityHistory(history,resources);
  const latest=samples[samples.length-1]||null;
  const product=Object.entries(resources).find(([key])=>key.startsWith('product/'))?.[1];
  const internet=enumOf(product?.state?.internet,['available','degraded','unavailable','unknown']);
  const policyResource=resources[POLICY];
  const routing=isObject(policyResource?.effective?.routing)?policyResource.effective.routing:null;
  const order=Array.isArray(routing?.priority)?routing.priority.filter(x=>typeof x==='string'&&x.startsWith(UPLINK)):[];
  const eligibility=isObject(routing?.eligibility)?routing.eligibility:null;
  const uplinks=Object.entries(resources).filter(([key,v])=>key.startsWith(UPLINK)&&isObject(v)).map(([key,source])=>{
    const state=isObject(source.state)?source.state:{};
    const availability=enumOf(state.availability,['available','degraded','unavailable','unknown']);
    const media=enumOf(state.media,['cellular','wired','satellite','wifi','fabric']);
    const isSelected=selectedUplink===key;
    const allowed=eligibility&&typeof eligibility[key]==='boolean'?eligibility[key]:null;
    const sample=latest?.uplinks?.[key];
    const sourceHistory=samples.map(r=>({atMs:r.atMs,...r.uplinks[key]}));
    const capacityHistory=speedTests(state.speed_tests,Number.isSafeInteger(atMs)?atMs:null);
    const capacity=capacityHistory.at(-1)||null;

    const session=resourceRef(resources,state.session,'connection-session/');
    const sub=resourceRef(resources,state.subscription,'mobile-subscription/');
    const equipment=resourceRef(resources,state.equipment,'device/');
    const linkedNetworks=Array.isArray(state.used_by)?state.used_by
      .filter(ref=>typeof ref==='string'&&ref.startsWith('local-network/')&&resources[ref])
      .map(ref=>({id:ref,name:scalar(resources[ref]?.identity?.name,ref.split('/')[1])})):[];
    // Provider identifiers are deliberately limited to locally assigned names
    // and already-masked ICCIDs. Never pass IMSI, EID, raw ICCID or APN secrets.
    return {
      key,id:key.slice(UPLINK.length),name:scalar(source.identity?.name,key.slice(UPLINK.length)),
      nameOrigin:source.identity?.name_source==='device-default'?'device-default':null,
      nameToken:typeof source.identity?.name_token==='string'?source.identity.name_token:null,
      media,availability,reason:scalar(state.reason),
      internetReachable:typeof state.internet_reachable==='boolean'?state.internet_reachable:null,
      provider:{name:boundedName(state.isp?.name),evidence:['configured','observed','inferred'].includes(state.isp?.evidence)?state.isp.evidence:null},
      access:{type:['starlink','vsat','fibre','cable','dsl','ethernet','satellite','unknown'].includes(state.access?.type)?state.access.type:'unknown',
        evidence:['configured','observed','inferred'].includes(state.access?.evidence)?state.access.evidence:null},

      routing:{selected:isSelected,eligible:allowed,rank:order.indexOf(key)===-1?null:order.indexOf(key)+1,
        // Separate the observed carrying-traffic evidence from NET selection.
        carryingTraffic:typeof state.carrying_traffic==='boolean'?state.carrying_traffic:
          typeof sample?.inUse==='boolean'?sample.inUse:null,
        reportedRole:enumOf(state.operational_role,['active','standby','selected','excluded','unknown'])},
      connection:{sessionId:session?state.session:null,
        registered:typeof session?.state?.registered==='boolean'?session.state.registered:null,
        connected:typeof session?.state?.connected==='boolean'?session.state.connected:null,
        internetReachable:typeof session?.state?.internet_reachable==='boolean'?session.state.internet_reachable:null,
        technology:scalar(session?.state?.technology),
        operatorName:boundedName(session?.state?.operator_name)||boundedName(state.operator_name),
        operatorOrigin:session?.state?.operator_source==='demo-fixture'?'demo-fixture':null,
        operatorToken:typeof session?.state?.operator_token==='string'?session.state.operator_token:null,
        simPresent:typeof state.sim_present==='boolean'?state.sim_present:null,
        signalRsrpDbm:typeof state.signal?.rsrp_dbm==='number'?state.signal.rsrp_dbm:null},
      subscription:sub?{
        ref:state.subscription,name:scalar(sub.identity?.name,'Subscription'),
        kind:enumOf(sub.identity?.kind,['physical','esim-profile']),
        nameOrigin:sub.identity?.name_source==='device-default'?'device-default':null,
        nameToken:typeof sub.identity?.name_token==='string'?sub.identity.name_token:null,
        available:typeof sub.state?.available==='boolean'?sub.state.available:null,
        enabled:typeof sub.state?.enabled==='boolean'?sub.state.enabled:null,
        locked:sub.state?.locked===true||sub.state?.pin_required===true,
        maskedIccid:typeof sub.state?.masked_iccid==='string'&&/^[•*]{2,}[ \u00a0-]*[0-9]{2,6}$/.test(sub.state.masked_iccid)?sub.state.masked_iccid:null,
        slot:scalar(sub.state?.slot),location:projectSubscriptionLocation(sub.state),
        history:Array.isArray(sub.history)?sub.history.filter(e=>isObject(e)&&Number.isSafeInteger(e.at_ms)&&['profile_installed','subscription_assigned','profile_enabled','profile_disabled'].includes(e.kind))
          .slice(-12).map(e=>({atMs:e.at_ms,kind:e.kind})):[],
      }:null,
      equipment:equipment?{ref:state.equipment,name:scalar(equipment.identity?.name,equipment.identity?.id),
        status:scalar(equipment.state?.status),
        modemState:modemState(equipment.state?.modem_state)}:null,
      networks:linkedNetworks,
      measurements:{downBps:sample?.downBps??null,upBps:sample?.upBps??null,
        capacityDownBps:capacity?.capacityDownBps??null,
        capacityMeasuredAtMs:capacity?.atMs??null,
        capacityHistory,

        signalRsrpDbm:typeof state.signal?.rsrp_dbm==='number'&&Number.isFinite(state.signal.rsrp_dbm)?state.signal.rsrp_dbm:null,
        history:sourceHistory,
        signalHistory:(Array.isArray(signalHistory[key])?signalHistory[key]:[]).slice(-1024)
          .filter(r=>Number.isSafeInteger(r?.at_ms)&&r.at_ms>=0&&
            Number.isFinite(r.rsrp_dbm)&&r.rsrp_dbm>=-170&&r.rsrp_dbm<=-30)
          .map(r=>({atMs:r.at_ms,rsrpDbm:r.rsrp_dbm})),},
      evidence:{simulated:Boolean(simulated),atMs:Number.isSafeInteger(atMs)?atMs:null,
        origin:scalar(source.origin,'unknown')},
    };
  });
  uplinks.sort((a,b)=>(a.routing.rank??999)-(b.routing.rank??999)||a.name.localeCompare(b.name));
  // Remembered SIMs and eSIM profiles exist independently of uplink attachment.
  const subscriptions=Object.entries(resources).filter(([key,r])=>key.startsWith('mobile-subscription/')&&isObject(r))
    .map(([key,r])=>({key,name:scalar(r.identity?.name,'Subscription'),
      kind:enumOf(r.identity?.kind,['physical','esim-profile']),
      nameOrigin:r.identity?.name_source==='device-default'?'device-default':null,
      nameToken:typeof r.identity?.name_token==='string'?r.identity.name_token:null,
      available:typeof r.state?.available==='boolean'?r.state.available:null,
      enabled:typeof r.state?.enabled==='boolean'?r.state.enabled:null,
      slot:scalar(r.state?.slot),location:projectSubscriptionLocation(r.state),
      uplink:uplinks.find(s=>s.subscription?.ref===key)?.name||null,
      uplinkNameOrigin:uplinks.find(s=>s.subscription?.ref===key)?.nameOrigin||null,
      uplinkNameToken:uplinks.find(s=>s.subscription?.ref===key)?.nameToken||null,
      history:Array.isArray(r.history)?r.history.filter(e=>isObject(e)&&Number.isSafeInteger(e.at_ms)&&e.at_ms>=0&&
        ['profile_installed','subscription_assigned','profile_enabled','profile_disabled'].includes(e.kind))
        .slice(-12).map(e=>({atMs:e.at_ms,kind:e.kind})):[]}));
  const usable=uplinks.filter(s=>(s.availability==='available'||s.availability==='degraded')&&s.routing.eligible!==false);
  const selected=uplinks.find(s=>s.routing.selected)||null;
  const inUse=latest&&(!selected||latest.uplinks[selected.key]?.inUse!==null)?
    uplinks.filter(s=>latest.uplinks[s.key]?.inUse===true).length:null;
  return {
    uplinks,subscriptions,selected,history:samples,summary:{internet,total:uplinks.length,usable:usable.length,inUse,
      downBps:latest?.downBps??null,upBps:latest?.upBps??null,
      degraded:uplinks.filter(s=>s.availability==='degraded').length,selectedName:selected?.name||null},
    policy:routing?{strategy:enumOf(routing.strategy,['prefer-first','balanced','failover-only']),
      order:order.filter(ref=>uplinks.some(s=>s.key===ref)),
      routing:routingDraft(routing),requested:routingDraft(policyResource?.intent?.routing),
      appliedRouting:routingDraft(policyResource?.applied?.routing),
      eligibility:routingDraft(routing)?.eligibility||{},
      reconciliation:policyResource?.state?.reconciliation||'unknown',
      source:'effective',applied:policyResource?.state?.reconciliation==='applied'}:null,
    simulated:Boolean(simulated),atMs:Number.isSafeInteger(atMs)?atMs:null,
  };
}
export function internetWorkspace(model,id) {
  if(!model||typeof id!=='string')return null;
  return model.uplinks.find(item=>item.id===id)||null;
}
