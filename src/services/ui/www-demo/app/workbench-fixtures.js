/** Isolated development fixtures. Never admitted as Product State or Intent. */
const sources={
  'product/demo':{identity:{id:'demo',kind:'bigbox'},state:{health:'healthy',internet:'available'}},
  'internet-connection/wan':{origin:'illustrative-fixture',identity:{id:'wan',name:'Wired WAN',name_source:'device-default',name_token:'wired_wan'},state:{availability:'available',media:'wired',equipment:'device/wan-port',carrying_traffic:null,
    isp:{name:'Starlink',evidence:'configured'},access:{type:'satellite',evidence:'configured'},
    speed_tests:[{at_ms:0,down_bps:44000000,method:'speedtest'},{at_ms:18000,down_bps:42000000,method:'speedtest'}]}},
  'internet-connection/modem-primary':{origin:'illustrative-fixture',identity:{id:'modem-primary',name:'Mobile Primary',name_source:'device-default',name_token:'mobile_primary'},state:{availability:'available',media:'cellular',equipment:'device/modem-primary',
    subscription:'mobile-subscription/demo-sim',session:'connection-session/demo-lte',signal:{rsrp_dbm:-92},used_by:['local-network/jan'],
    speed_tests:[{at_ms:0,down_bps:30000000,method:'speedtest'},{at_ms:14000,down_bps:35000000,method:'speedtest'}]}},
  'internet-connection/modem-secondary':{origin:'illustrative-fixture',identity:{id:'modem-secondary',name:'Mobile Secondary',name_source:'device-default',name_token:'mobile_secondary'},state:{availability:'unavailable',media:'cellular',reason:'subscription_not_enabled',
    equipment:'device/modem-secondary',subscription:'mobile-subscription/demo-esim'}},
  'device/wan-port':{identity:{id:'wan-port',name:'WAN Ethernet port'},state:{status:'available'}},
  'device/modem-primary':{identity:{id:'modem-primary',name:'Primary modem'},state:{status:'available',modem_state:'connected'}},
  'device/modem-secondary':{identity:{id:'modem-secondary',name:'Secondary modem'},state:{status:'available',modem_state:'disabled'}},
  'local-network/jan':{identity:{id:'jan',name:'Jangala'},state:{health:'healthy'}},
  'mobile-subscription/demo-sim':{identity:{id:'demo-sim',name:'Example SIM',name_source:'device-default',name_token:'example_sim',kind:'physical'},state:{available:true,slot:'physical-3',location:{kind:'physical-slot',index:3},masked_iccid:'•••• 3214'},
    history:[{at_ms:0,kind:'subscription_assigned'}]},
  'mobile-subscription/demo-esim':{identity:{id:'demo-esim',name:'Example eSIM',name_source:'device-default',name_token:'example_esim',kind:'esim-profile'},state:{available:true,enabled:false,masked_iccid:'•••• 1120'},
    history:[{at_ms:0,kind:'profile_installed'}]},
  'connection-session/demo-lte':{identity:{id:'demo-lte'},state:{registered:true,connected:true,internet_reachable:true,technology:'lte',operator_name:'Provider A',operator_source:'demo-fixture',operator_token:'provider_a'}},
  'internet-routing-policy/default':{state:{reconciliation:'applied'},effective:{routing:{strategy:'prefer-first',
    priority:['internet-connection/wan','internet-connection/modem-primary','internet-connection/modem-secondary'],
    eligibility:{'internet-connection/wan':true,'internet-connection/modem-primary':true,'internet-connection/modem-secondary':true}}}},
};
const JSONclone=x=>JSON.parse(JSON.stringify(x));
export const SCENARIO_STATES=Object.freeze(['working','degraded','offline','unknown','sim-disabled']);
export function syntheticInternet(state='working'){
  if(!SCENARIO_STATES.includes(state))throw Error('Unknown workbench scenario');
  const resources=JSONclone(sources);
  let selectedUplink='internet-connection/wan';
  const a=resources['internet-connection/wan'].state;
  const b=resources['internet-connection/modem-primary'].state;
  const c=resources['internet-connection/modem-secondary'].state;
  if(state==='degraded'){a.availability='degraded';selectedUplink='internet-connection/modem-primary';resources['product/demo'].state.internet='degraded';}
  if(state==='offline'){a.availability='unavailable';b.availability='unavailable';selectedUplink=null;resources['product/demo'].state.internet='unavailable';}
  if(state==='unknown'){
    a.availability=b.availability=c.availability='unknown';selectedUplink=null;resources['product/demo'].state.internet='unknown';
    resources['connection-session/demo-lte'].state={};
  }
  if(state==='sim-disabled'){
    b.availability='unavailable';b.reason='subscription_not_enabled';
    resources['mobile-subscription/demo-sim'].state.enabled=false;
  }
  const history=[0,1700,6300,8400,13250,21400,30000].map((at_ms,i)=>{
    const row={at_ms,down_bps:0,up_bps:0,uplinks:{}};
    for(const [key,resource] of Object.entries(resources).filter(([k])=>k.startsWith('internet-connection/'))){
      const in_use=selectedUplink===key&&['available','degraded'].includes(resource.state.availability);
      const down_bps=in_use?(2+i*2)*1000000:0,up_bps=in_use?(1+i)*250000:0;
      row.uplinks[key]={availability:resource.state.availability,in_use,down_bps,up_bps};
      row.down_bps+=down_bps;row.up_bps+=up_bps;
    }
    return row;
  });
  return {resources,selectedUplink,atMs:30000,simulated:true,history};
}
