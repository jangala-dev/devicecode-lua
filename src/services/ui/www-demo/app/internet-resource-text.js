/** Devicecode-owned default names and typed locations, not translated user labels.
 * The Lua source-card catalogue is the finite authority for tokens and
 * message keys; unknown tokens cannot become arbitrary translation lookups.
 */
import {t,formatMessage,localeOf} from './i18n.js';

export function sourceDisplayName(source,messages,naming){
  const token=source?.nameOrigin==='device-default'?source.nameToken:null;
  const key=token&&Object.hasOwn(naming.defaults,token)?naming.defaults[token]:null;
  return key?t(messages,key):source?.name??'';
}
export function operatorDisplayName(source,messages,naming){
  const token=source?.connection?.operatorOrigin==='demo-fixture'?source.connection.operatorToken:null;
  const key=token&&Object.hasOwn(naming.demo_operators,token)?naming.demo_operators[token]:null;
  return key?t(messages,key):source?.connection?.operatorName||t(messages,'internet.card.not_reported');
}
export function subscriptionLocation(source,messages,naming){
  const sub=source?.subscription;
  if(!sub)return t(messages,'internet.card.not_reported');
  const location=sub.location;
  if(location?.kind==='physical-slot'){
    const index=new Intl.NumberFormat(localeOf(messages),{useGrouping:false}).format(location.index);
    return formatMessage(messages,naming.physical_slot,{slot:index});
  }
  if(location?.kind==='esim-profile'&&location.profileName){
    return formatMessage(messages,naming.esim_profile,{profile:location.profileName});
  }
  return t(messages,sub.kind==='esim-profile'?naming.unspecified_esim:naming.unspecified_sim);
}
