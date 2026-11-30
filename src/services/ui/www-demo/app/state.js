import van from '../vendor/van-1.6.2.min.js';
import {reactive,replace} from '../vendor/van-x-0.6.4.js';
import {clone,networkItems} from './semantics.js';
import {initialBandwidthDraft} from './bandwidth-session.js';

export function createState(data={},selectedId='local-network/jan') {
  const resources=van.state(clone(data)),selected=van.state(selectedId);
  const detail=van.state('standard'),space=van.state('narrow'),mode=van.state('manage');
  const stage=van.state('picker'),showContext=van.state(false);
  const notice=van.state(''),locale=van.state('en-GB'),messages=van.state({}),translationKeys=van.state([]);
  const revisions=van.state({}),permissions=van.state({});
  const simulation=van.state(null),connection=van.state('loading'),requestError=van.state('');
  // Structural revisions change only when the set of resources/controls
  // changes. Telemetry values must not invalidate route-level DOM subtrees.
  const networkStructure=van.state(''),scenarioStructure=van.state('');
  const bandwidthDraft=van.state(null);
  const routingDraft=van.state(null),routingBusy=van.state(false),routingError=van.state(''),routingNotice=van.state('');
  // VanX retains resource identities while replacing only changed leaf facts.
  // Keep the legacy VanJS whole-snapshot state for the existing policy editor;
  // Internet cards use scoped VanX models and do not bind to that snapshot.
  const resourceGraph=reactive(clone(data));
  const projectionListeners=new Set();
  function onProjection(listener){
    projectionListeners.add(listener);
    return ()=>projectionListeners.delete(listener);
  }
  const POLICY='internet-routing-policy/default';
  function resetRouting(next,revisions){
    const policy=next[POLICY]?.intent?.routing||next[POLICY]?.effective?.routing;
    routingDraft.val=policy?{routing:clone(policy),revision:revisions?.[POLICY]??0,dirty:false}:null;
    routingError.val='';
  }
  function resetBandwidth(resource){
    if(!self.bandwidthBundle){bandwidthDraft.val=null;return;}
    // Other networks can be read-only and have no shaping policy yet.
    bandwidthDraft.val=resource?.intent?.bandwidth
      ? initialBandwidthDraft(self.bandwidthBundle,resource,{locale:locale.rawVal,layout:space.rawVal==='narrow'?'phone':'laptop'})
      : null;
  }
  function choose(key){
    if(!resources.rawVal[key])return;
    selected.val=key;notice.val='';resetBandwidth(resources.rawVal[key]);
  }
  function receive(payload){
    const next=clone(payload.resources);
    const target=next[selected.rawVal] ? selected.rawVal : networkItems(next)[0]?.key;
    const newScenario=simulation.rawVal?.scenario_name!==payload.scenario_name;
    const networkSignature=JSON.stringify({scenario:payload.scenario_name,
      networks:Object.keys(next).filter(k=>k.startsWith('local-network/')).sort()});
    if(networkStructure.rawVal!==networkSignature)networkStructure.val=networkSignature;
    const consoleSignature=JSON.stringify({scenario:payload.scenario_name,actors:payload.actors||[],
      uplinks:Object.keys(next).filter(k=>k.startsWith('internet-connection/')).sort()
        .map(k=>[k,next[k]?.identity?.name])});
    if(scenarioStructure.rawVal!==consoleSignature)scenarioStructure.val=consoleSignature;
    resources.val=next;
    replace(resourceGraph,next);
    if(target){
      const previous=bandwidthDraft.rawVal?.policy;
      const incoming=next[target]?.intent?.bandwidth;
      const changed=selected.rawVal!==target;
      selected.val=target;
      // Preserve an unsaved draft when fresh observations arrive.
      if(newScenario||changed||!bandwidthDraft.rawVal||(!bandwidthDraft.rawVal.dirty&&JSON.stringify(previous)!==JSON.stringify(incoming)))
        resetBandwidth(next[target]);
    }else{selected.val=null;bandwidthDraft.val=null;}
    const incomingRevision=payload.revisions?.[POLICY]??0;
    if(newScenario){routingNotice.val='';}
    if(newScenario||!routingDraft.rawVal||(!routingDraft.rawVal.dirty&&routingDraft.rawVal.revision!==incomingRevision))
      resetRouting(next,payload.revisions);
    if(routingNotice.rawVal&&!newScenario){
      const phase=next[POLICY]?.state?.reconciliation;
      if(phase==='accepted')routingNotice.val='Intent accepted by simulated Control; awaiting resolution.';
      else if(phase==='applying')routingNotice.val='Effective routing policy resolved; awaiting simulated application.';
      else if(phase==='applied'&&routingNotice.rawVal!=='Intent queued for simulated admission.')routingNotice.val='Simulated routing policy applied. Observe the selected path above.';
    }
    const nextRevisions=payload.revisions||{},nextPermissions=payload.permissions||{};
    if(JSON.stringify(revisions.rawVal)!==JSON.stringify(nextRevisions))revisions.val=clone(nextRevisions);
    if(JSON.stringify(permissions.rawVal)!==JSON.stringify(nextPermissions))permissions.val=clone(nextPermissions);
    simulation.val={...payload,resources:undefined};
    connection.val='connected';
    for(const listener of [...projectionListeners])listener(payload,{scenarioChanged:newScenario});
  }
  function clearPrivate(){
    resources.val={};replace(resourceGraph,{});revisions.val={};permissions.val={};simulation.val=null;
    networkStructure.val='';scenarioStructure.val='';
    for(const listener of [...projectionListeners])listener(null,{revoked:true});
    bandwidthDraft.val=null;routingDraft.val=null;routingError.val='';routingNotice.val='';routingBusy.val=false;notice.val='';
  }
  const self={resources,selected,detail,space,mode,stage,showContext,notice,locale,messages,translationKeys,
    revisions,permissions,simulation,networkStructure,scenarioStructure,connection,requestError,bandwidthDraft,routingDraft,routingBusy,routingError,routingNotice,
    resetRouting,resetBandwidth,choose,receive,clearPrivate,resourceGraph,onProjection};
  return self;
}
