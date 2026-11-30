/** One evidence-aware interpretation of identity facts for cards and rows.
 * Applicability, reported value, display text and sort value are separate. */
import {modemState,signalLevel,simStatus} from './internet-source-card-view.js';
import {operatorDisplayName,subscriptionLocation} from './internet-resource-text.js';
import {t} from './i18n.js';
const safeText=(v,fallback)=>typeof v==='string'&&v.trim()?v:fallback;
const accessTypes=new Set(['starlink','vsat','fibre','cable','dsl','ethernet','satellite']);
export function sourceInfo(source,field,tr){
  const unknown=tr('internet.card.not_reported');
  if(field==='access-tech'){
    const technology=safeText(source.connection?.technology,null);
    return technology===null?unknown:technology.toUpperCase();
  }
  if(field==='isp'){
    const {name,evidence}=source.provider||{};
    return name&&evidence?(evidence==='inferred'?tr('internet.card.possible')+' ':'')+name:
      tr('internet.card.not_identified');
  }
  if(field==='access-type'){
    const {type,evidence}=source.access||{};
    return evidence&&accessTypes.has(type)?(evidence==='inferred'?tr('internet.card.possible')+' ':'')+
      tr('internet.card.access_'+(type==='starlink'?'satellite':type)):unknown;
  }
  return unknown;
}

const mobileFields=new Set(['modem-state','access-tech','signal','subscription']);
const problemSim=new Set(['sim_locked','no_sim','sim_disabled','esim_disabled']);
export function sourceIdentityFact(source,field,template,messages){
  const tr=key=>t(messages,key);
  const label=tr('internet.card.'+field.replaceAll('-','_'));
  const unknown=tr('internet.card.not_reported');
  const fact=(value,sortValue=null,hint=null,warning=false)=>({label,value,sortValue,hint,warning,applicable:true});
  if(mobileFields.has(field)&&source.media!=='cellular')return {...fact(tr('ui.collection.not_applicable')),applicable:false};
  if(field==='modem-state'){
    const state=modemState(source,template);
    return fact(state===null?unknown:tr('internet.card.modem_'+state),state,null,template.modem.warning.includes(state));
  }
  if(field==='signal'){
    const level=signalLevel(source.measurements?.signalRsrpDbm,template.signal.thresholds_dbm);
    return fact(level===null?unknown:tr(template.signal.labels[level]),level===null?null:source.measurements.signalRsrpDbm);
  }
  if(field==='subscription'){
    const status=simStatus(source),problem=problemSim.has(status);
    const operator=operatorDisplayName(source,messages,template.naming);
    const location=subscriptionLocation(source,messages,template.naming);
    // Always retain SIM/eSIM location where actually known, even when locked.
    const hint=source.subscription?location:null;
    const value=problem?tr('internet.card.'+status):!source.subscription?unknown:operator;
    return fact(value,problem?tr('internet.card.'+status):source.subscription&&source.connection?.operatorName?operator:null,hint,problem);
  }
  if(field==='access-tech'){
    const value=sourceInfo(source,field,tr);
    return fact(value,typeof source.connection?.technology==='string'&&source.connection.technology.trim()?value:null);
  }
  if(field==='access-type'&&source.media==='cellular')return fact(tr('internet.medium.cellular'),tr('internet.medium.cellular'));
  if(field==='isp'&&source.media==='cellular'){
    const name=source.connection?.operatorName;
    return fact(name?operatorDisplayName(source,messages,template.naming):unknown,name?operatorDisplayName(source,messages,template.naming):null);
  }
  const value=sourceInfo(source,field,tr);
  const reported=field==='access-type'?source.access?.evidence&&accessTypes.has(source.access?.type):source.provider?.evidence&&source.provider?.name;
  return fact(value,reported?value:null);
}
