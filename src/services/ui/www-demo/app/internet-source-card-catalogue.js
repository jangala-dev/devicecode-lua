/** Finite browser validation of Lua-owned card semantics and presentations. */
import {validateCardComposition} from './ui-card-composition.js';
import {chartPlacement,chartDefinition} from './chart-catalogue.js';
const FIELDS={cellular:['modem-state','access-tech','signal','subscription'],
  wired:['access-type','isp'],satellite:['access-type','isp'],
  wifi:['access-type','isp'],fabric:['access-type','isp']};
const ICONS={'modem-state':'radio-tower','access-tech':'radio-tech',signal:'signal-bars',subscription:'sim',
  'access-type':'connection',isp:'provider'};
const SIM_ICONS={sim_inserted:'physical',esim_profile:'esim',no_sim:'absent',
  sim_locked:'locked',sim_disabled:'disabled',esim_disabled:'disabled',not_reported:'unknown'};
const MODEM_STATES=['failed','unknown','initializing','locked','disabled','disabling',
  'enabling','enabled','searching','registered','disconnecting','connecting','connected'];
const NAMES={ethernet_wan:'internet.default.ethernet_wan',mobile_data:'internet.default.mobile_data',
  mobile_primary:'internet.default.mobile_primary',mobile_secondary:'internet.default.mobile_secondary',
  wired_wan:'internet.default.wired_wan',provider_a_sim:'internet.default.provider_a_sim',
  backup_esim:'internet.default.backup_esim',example_sim:'internet.default.example_sim',
  example_esim:'internet.default.example_esim'};
const NAMING={physical_slot:'internet.location.physical_slot',esim_profile:'internet.location.esim_profile',
  unspecified_sim:'internet.location.sim_unspecified',unspecified_esim:'internet.location.esim_unspecified'};
const PALETTE=new Set(['sky','purple','mint','coral']);
function only(obj,allowed,where){
  if(!obj||typeof obj!=='object'||Array.isArray(obj)||Object.keys(obj).some(k=>!allowed.includes(k)))
    throw Error(`Invalid source card ${where}`);
}
const eq=(a,b)=>JSON.stringify(a)===JSON.stringify(b);
export function validateSourceCard(card){
  only(card,['schema','header','headings','composition','display','performance','download','identity','media','modem','signal','naming'],'root');
  if(card.schema!=='devicecode.ui.internet-source-card/3')throw Error('Invalid source card schema');
  only(card.header,['online','in_use'],'header');
  if(card.header.online!=='net-reachability'||card.header.in_use!=='observed-traffic')throw Error('Invalid source card status policy');
  only(card.headings,['content'],'headings');
  only(card.headings.content,['performance','identity'],'headings.content');
  if(card.headings.content.performance!=='internet.card.performance'||
      card.headings.content.identity!=='internet.card.identity')throw Error('Invalid source card heading meaning');
  only(card.naming,['defaults','demo_operators',...Object.keys(NAMING)],'naming');
  only(card.naming.defaults,Object.keys(NAMES),'naming.defaults');
  if(Object.keys(NAMES).some(key=>card.naming.defaults[key]!==NAMES[key]))
    throw Error('Invalid source card default names');
  only(card.naming.demo_operators,['provider_a'],'naming.demo_operators');
  if(!eq(card.naming.demo_operators,{provider_a:'internet.demo.provider_a'})||
      Object.keys(NAMING).some(k=>card.naming[k]!==NAMING[k]))
    throw Error('Invalid source card identity text');
  validateCardComposition(card.composition,['performance','identity']);
  for(const c of card.composition.collection.columns)if(!['name','health','activity','access','provider','capacity','usage','modem-state','access-tech','signal','subscription'].includes(c.id))throw Error('Invalid source collection column');
  only(card.display,['speed_unit','speed_decimals','utilisation','utilisation_decimals'],'display');
  if(card.display.speed_unit!=='Mbit/s'||card.display.utilisation!=='percent-of-measured-capacity'||
      !Number.isInteger(card.display.speed_decimals)||card.display.speed_decimals<0||card.display.speed_decimals>2||
      !Number.isInteger(card.display.utilisation_decimals)||card.display.utilisation_decimals<0||
      card.display.utilisation_decimals>1)throw Error('Invalid source card display');
  only(card.performance,['presentation','chart','chart_share_percent','chart_height_px'],'performance');
  if(card.performance.presentation!=='stacked-figures-inline-chart'||
      card.performance.chart!=='internet.source.performance.glance'||
      chartPlacement(card.performance.chart)!=='internet.source.performance'||
      !Number.isInteger(card.performance.chart_share_percent)||card.performance.chart_share_percent<40||
      card.performance.chart_share_percent>70||!Number.isInteger(card.performance.chart_height_px)||
      card.performance.chart_height_px<110||card.performance.chart_height_px>240)
    throw Error('Invalid source card performance');
  if(!Array.isArray(card.download)||card.download.length!==2)throw Error('Invalid source card download');
  for(const [i,id] of ['capacity','usage'].entries()){
    const metric=card.download[i];
    only(metric,['id','label','fact','colour'],'download');
    if(metric.id!==id||metric.label!=='internet.card.'+id||
        metric.fact!==(i===0?'capacity.download':'traffic.download')||
        !PALETTE.has(metric.colour))throw Error('Invalid source card metric');
  }
  const chart=chartDefinition('internet.source.performance');
  if(!eq(chart.series.map(s=>[s.metric,s.colour]),card.download.map(d=>[d.fact,d.colour])))
    throw Error('Invalid source card metric/chart colour alignment');
  only(card.identity,['presentation','icons','sim_icons'],'identity');
  if(card.identity.presentation!=='inline-modules')throw Error('Invalid source card identity');
  only(card.identity.icons,Object.keys(ICONS),'identity.icons');
  if(Object.keys(ICONS).some(k=>card.identity.icons[k]!==ICONS[k]))throw Error('Invalid source card identity icons');
  only(card.identity.sim_icons,Object.keys(SIM_ICONS),'identity.sim_icons');
  if(Object.keys(SIM_ICONS).some(key=>card.identity.sim_icons[key]!==SIM_ICONS[key]))
    throw Error('Invalid source card SIM icon mapping');
  only(card.media,Object.keys(FIELDS),'media');
  for(const [media,fields] of Object.entries(FIELDS))if(!eq(card.media[media],fields))
    throw Error('Invalid source card media '+media);
  only(card.modem,['fact','icon','states','warning'],'modem');
  if(card.modem.fact!=='device.modem_state'||card.modem.icon!=='radio-tower'||
     !eq(card.modem.states,MODEM_STATES)||!eq(card.modem.warning,['failed','locked']))
    throw Error('Invalid source card modem states');
  only(card.signal,['metric','bars','thresholds_dbm','labels'],'signal');
  if(card.signal.metric!=='signal.rsrp'||card.signal.bars!==4||
      !Array.isArray(card.signal.thresholds_dbm)||card.signal.thresholds_dbm.length!==4||
      card.signal.thresholds_dbm.some((v,i)=>!Number.isInteger(v)||v<=-170||v>-30||
        (i>0&&v<=card.signal.thresholds_dbm[i-1]))||
      !eq(card.signal.labels,['very_weak','poor','fair','good','excellent'].map(x=>'internet.card.'+x)))
    throw Error('Invalid source card signal');
  return card;
}
let active=null;
export function configureSourceCard(card){active=validateSourceCard(card);}
export function sourceCardTemplate(){if(!active)throw Error('Lua source card description not configured');return active;}
