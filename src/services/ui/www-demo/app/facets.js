/** Finite browser validation for the Lua-compiled, description-only facet catalogue. */
const EXPECTED=['internet.uplink.connectivity','internet.uplink.routing','internet.uplink.subscription','local-network.bandwidth'];
const VISUALS=new Set(['connection-flow','subscription-status','capacity-gauge']);
const HEADLINES=new Set(['availability','routing','subscription','bandwidth']);
const SECTIONS=new Set(['connection','routing','mobile-service','relationships','evidence']);
const simpleList=(values)=>Array.isArray(values)&&values.length>0&&values.length<=12&&
  new Set(values).size===values.length&&values.every(s=>typeof s==='string'&&/^[a-z][a-z0-9_.-]*$/.test(s));
export function validateFacets(descriptor) {
  if(descriptor?.schema!=='devicecode.ui.resource-facets/2')throw Error('Unsupported resource facet catalogue');
  if(JSON.stringify(Object.keys(descriptor.facets||{}).sort())!==JSON.stringify([...EXPECTED].sort()))
    throw Error('Unexpected facet catalogue');
  for(const id of EXPECTED){
    const f=descriptor.facets[id];
    if(!f||!['internet-connection','local-network'].includes(f.resource)||typeof f.label!=='string'||!f.label||
      !['information','control','related'].every(key=>simpleList(f[key]))||
      !VISUALS.has(f.glance?.visual)||!HEADLINES.has(f.glance?.headline)||!simpleList(f.glance?.facts)||
      !f.glance.facts.every(x=>f.information.includes(x))||!simpleList(f.workspace?.sections)||
      !f.workspace.sections.every(x=>SECTIONS.has(x)))throw Error(`Invalid facet ${id}`);
  }
  return descriptor.facets;
}
export function networkGlance(resource) {
  if(!resource?.identity||!resource?.state)throw Error('Incomplete network');
  return {id:resource.identity.id,name:resource.identity.name,
    health:resource.state.health||'unknown',clients:resource.state.connected_clients??null,
    internet:resource.state.internet_access||'unknown',simulated:resource.simulated===true};
}
