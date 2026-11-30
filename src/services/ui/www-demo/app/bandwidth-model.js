/**
 * Browser interpretation of the Devicecode network-bandwidth v2 data contract.
 * This is a local draft model, NOT a Control authorisation or shaping service.
 * All operation names and policy presets come from the compiled Lua manifest.
 */
export const POLICY_SCHEMA = 'devicecode.network.bandwidth-policy/3';
const deepCopy = value => structuredClone(value);
const RATE_DIRECTIONS = ['download', 'upload'];
const VIEWS = ['essential', 'normal', 'expert'];
const UNITS = ['kbit/s', 'Mbit/s'];
const OP_NAMES = new Set(['select-preset','set-sustained-rate','set-burst-mode',
  'set-custom-burst','set-aggregate-limit','reinterpret-rate-unit','set-detail','set-section-detail','set-section-advanced','set-locale','set-layout','set-unit']);
const CONTROL_TYPES = new Set(['preset-choice','preset-compact','detail-transition',
  'log-rate','standard-burst-toggle','custom-summary','custom-burst-summary',
  'custom-burst-fields','htb-parameters','queue-discipline','fq-codel-parameters',
  'aggregate-rate','aggregate-summary','policy-evidence']);
const POLICY_OPS = new Set(['select-preset','set-sustained-rate','set-burst-mode',
  'set-custom-burst','set-aggregate-limit','reinterpret-rate-unit']);
function requireCondition(ok, message) {if (!ok) throw Error(`Bandwidth contract: ${message}`);}
function integer(value, low, high, name) {
  requireCondition(Number.isSafeInteger(value) && value>=low && value<=high,`${name} outside permitted range`);
  return value;
}
function onlyDirection(direction){requireCondition(RATE_DIRECTIONS.includes(direction),'invalid direction');}
function extraTokens(sustained,caps){const b=caps.standard_burst;return Math.max(b.minimum_htb_token_bytes,Math.ceil(sustained*b.upload_scheduler_window_ms/8000));}
function setStandard(download,caps){
  const b=caps.standard_burst;
  download.burst_mode='standard';download.peak_bps=download.sustained_bps*b.peak_multiplier;
  download.excess_budget_bits=(download.peak_bps-download.sustained_bps)*b.duration_ms/1000;
  download.burst_budget_bytes=Math.ceil(download.excess_budget_bits/8);
  download.target_peak_duration_ms=b.duration_ms;
}
function setDisabled(download,caps){
  download.burst_mode='disabled';download.peak_bps=download.sustained_bps;
  download.burst_budget_bytes=extraTokens(download.sustained_bps,caps);
  delete download.excess_budget_bits;delete download.target_peak_duration_ms;
}
function samePolicy(a,b){
  if(typeof a!==typeof b)return false;
  if(a===null||b===null||typeof a!=='object')return a===b;
  const ak=Object.keys(a).filter(k=>k!=='preset_id'&&k!=='aggregate').sort();
  const bk=Object.keys(b).filter(k=>k!=='preset_id'&&k!=='aggregate').sort();
  return ak.length===bk.length&&ak.every((key,index)=>key===bk[index]&&samePolicy(a[key],b[key]));
}
export function validateManifest(bundle){
  requireCondition(bundle?.schema==='devicecode.ui.network-bandwidth-manifest/4','unsupported manifest');
  const {editor,capabilities:c,expanded_presets:p}=bundle;
  requireCondition(editor?.schema==='devicecode.ui.network-bandwidth-editor/4','unsupported editor');
  requireCondition(c?.schema==='devicecode.ui.network-bandwidth-capabilities/3','unsupported capabilities');
  requireCondition(c?.policy_schema===POLICY_SCHEMA,'unsupported policy schema');
  requireCondition(Array.isArray(p)&&p.length===c.presets?.length&&p.length===4,'invalid expanded presets');
  requireCondition(p.every((x,i)=>x.preset_id===c.presets[i].id&&x.schema===POLICY_SCHEMA),'preset mismatch');
  requireCondition(Array.isArray(editor.operations)&&editor.operations.length===OP_NAMES.size,'invalid operations');
  for(const op of editor.operations)requireCondition(OP_NAMES.has(op.id),'unregistered operation');
  for(const level of VIEWS){
    const desc=editor.presentations?.[level];requireCondition(desc&&typeof desc==='object',`missing ${level}`);
    const controls=[...(desc.controls||[]),...(desc.sections||[]).flatMap(s=>s.controls||[])];
    for(const control of controls){
      requireCondition(CONTROL_TYPES.has(control.type),`unsupported control ${control.type}`);
      requireCondition(!control.on_change||OP_NAMES.has(control.on_change.operation),`unsupported handler in ${control.id}`);
      if(control.type==='log-rate'||control.type==='aggregate-rate'){
        requireCondition(control.unit_entry==='reinterpret-visible-number' &&
          control.unit_action?.operation==='reinterpret-rate-unit' &&
          control.unit_action?.read_only_operation==='set-unit',`unsupported unit action in ${control.id}`);
      }
    }
  }
  const workspaces=editor.workspaces;
  requireCondition(workspaces?.layout==='stack'&&workspaces?.gap==='section'&&
    workspaces?.sections?.length===2,'invalid peer workspaces');
  requireCondition(workspaces.sections[0].id==='per-client'&&
    workspaces.sections[1].id==='whole-network','unexpected scope order');
  for(const workspace of workspaces.sections){
    requireCondition(workspace.card?.role==='primary-workspace','unsupported workspace card');
    for(const level of ['essential','normal']){
      requireCondition(workspace[level]?.type === (workspace.id==='whole-network' && level==='normal' ? 'responsive-grid' : 'stack'),
        'missing workspace composition');
    }
    if(workspace.advanced)requireCondition(workspace.id==='per-client'&&
      workspace.advanced.section==='per-client','invalid expert disclosure');
  }
  requireCondition(c.rate_control?.scale==='piecewise-log'&&c.rate_control.slider_steps>0,'invalid slider configuration');
  const r=c.rate_control, anchors=r.anchors, bands=r.snapping?.bands;
  requireCondition(r.min_bps===50000&&r.max_bps===1000000000&&r.unit_bps?.['kbit/s']===1000&&r.unit_bps?.['Mbit/s']===1000000,'invalid rate units/range');
  requireCondition(Array.isArray(anchors)&&anchors.length>=2&&anchors[0].position===0&&anchors[0].rate_bps===r.min_bps&&
    anchors.at(-1).position===r.slider_steps&&anchors.at(-1).rate_bps===r.max_bps&&
    anchors.every((a,i)=>i===0||(a.position>anchors[i-1].position&&a.rate_bps>anchors[i-1].rate_bps)),'invalid scale anchors');
  requireCondition(r.snapping?.keyboard?.arrows==='adjacent-snap'&&r.snapping.keyboard.home_end==='bounds'&&
    Number.isSafeInteger(r.snapping.keyboard.page_steps)&&r.snapping.keyboard.page_steps>0&&r.snapping.keyboard.page_steps<=20,'invalid slider keyboard rules');
  requireCondition(r.snapping?.trigger==='slider-only'&&Array.isArray(bands)&&bands.length>0&&
    bands.at(-1).below_bps===undefined&&bands.every((b,i)=>Number.isSafeInteger(b.step_bps)&&b.step_bps>0&&
      (i===bands.length-1||Number.isSafeInteger(b.below_bps)&&b.below_bps<(bands[i+1].below_bps??Infinity))),'invalid slider snapping');
  for(const level of VIEWS)for(const ctl of [ ...(editor.presentations[level].controls||[]), ...(editor.presentations[level].sections||[]).flatMap(s=>s.controls||[])] ){
    if(['log-rate','aggregate-rate'].includes(ctl.type))requireCondition(ctl.slider?.scale==='network.bandwidth.rate_control'&&
      ctl.slider.snap==='slider-only'&&ctl.feedback?.growth==='intrinsic'&&ctl.feedback.reserve_lines===1&&
      ctl.feedback.compress_controls===false,'invalid rate field presentation');
  }
  return bundle;
}
export function expandPreset(bundle,id){
  const p=bundle.expanded_presets.find(x=>x.preset_id===id);
  requireCondition(!!p,`unknown preset ${id}`);
  return deepCopy(p);
}
export function matchPreset(bundle,policy){
  validatePolicy(bundle,policy);
  return bundle.expanded_presets.find(p=>samePolicy(policy,p))?.preset_id||'custom';
}
function refreshPreset(bundle,policy){const id=matchPreset(bundle,policy); if(id==='custom')delete policy.preset_id;else policy.preset_id=id;}
export function validatePolicy(bundle,p){
  const c=bundle.capabilities,r=c.rate_control;
  requireCondition(p?.schema===POLICY_SCHEMA&&p.scope==='ip-host'&&p.mode==='budgeted_peak','unsupported policy');
  requireCondition(p.queue?.discipline==='fq_codel'&&typeof p.queue.parameters==='object','unsupported queue');
  const defaults=c.default_fq_codel;
  requireCondition(Object.keys(defaults).every(k=>p.queue.parameters[k]===defaults[k])&&
    Object.keys(p.queue.parameters).length===Object.keys(defaults).length,'unsupported queue parameters');
  for(const dir of RATE_DIRECTIONS){
    const d=p[dir];requireCondition(!!d,`missing ${dir}`);
    integer(d.sustained_bps,r.min_bps,r.max_bps,`${dir} sustained`);
    integer(d.peak_bps,d.sustained_bps,r.max_peak_bps,`${dir} peak`);
    integer(d.burst_budget_bytes,1,999999999,`${dir} budget`);
  }
  const d=p.download;
  if(d.burst_mode==='standard'){
    const expect={sustained_bps:d.sustained_bps};setStandard(expect,c);
    requireCondition(['peak_bps','burst_budget_bytes','excess_budget_bits','target_peak_duration_ms']
      .every(k=>d[k]===expect[k]),'invalid standard burst');
  }else if(d.burst_mode==='disabled'){
    const expect={sustained_bps:d.sustained_bps};setDisabled(expect,c);
    requireCondition(d.peak_bps===expect.peak_bps&&d.burst_budget_bytes===expect.burst_budget_bytes,'invalid disabled burst');
  }else{
    requireCondition(d.burst_mode==='custom'&&c.supported.custom_burst_write,'unsupported burst mode');
    requireCondition(d.excess_budget_bits==null&&d.target_peak_duration_ms==null,'custom burst claims standard duration');
  }
  requireCondition(p.upload.speed_burst===false&&p.upload.peak_bps===p.upload.sustained_bps&&
    p.upload.burst_budget_bytes===extraTokens(p.upload.sustained_bps,c),'unsupported upload burst');
  for(const dir of RATE_DIRECTIONS)if(p.aggregate?.[dir])integer(p.aggregate[dir].limit_bps,r.min_bps,r.max_bps,`aggregate ${dir}`);
  return true;
}
export function newDraft(bundle,policy=expandPreset(bundle,bundle.capabilities.presets[2].id),view={}){
  validatePolicy(bundle,policy);
  const p=deepCopy(policy);refreshPreset(bundle,p);
  return {policy:p,view:{detail:view.detail||'normal',locale:view.locale||'en-GB',layout:view.layout||'phone',
    units:{download:'kbit/s',upload:'kbit/s','aggregate-download':'kbit/s','aggregate-upload':'kbit/s'},
    section_details:{'per-client':'normal','whole-network':'essential'},section_advanced:{'per-client':false}},dirty:false};
}
/** Immutable registered operation. canWrite is a workshop fixture only. */
export function applyDraft(bundle,draft,operation,args={},context={canWrite:false}){
  requireCondition(OP_NAMES.has(operation)&&bundle.editor.operations.some(op=>op.id===operation),'unregistered operation');
  if(operation==='reinterpret-rate-unit'){
    const direction=args.direction;
    requireCondition([...RATE_DIRECTIONS,'aggregate-download','aggregate-upload'].includes(direction),
      'invalid quantity scope');
    requireCondition(UNITS.includes(args.unit),'invalid unit');
    const bps=rateFromDisplay(args.text,args.unit,bundle);
    const op=direction.startsWith('aggregate-')?'set-aggregate-limit':'set-sustained-rate';
    const selected=direction.startsWith('aggregate-')?direction.slice('aggregate-'.length):direction;
    const changed=applyDraft(bundle,draft,op,{direction:selected,bps},context);
    changed.view.units[direction]=args.unit;
    return changed;
  }
  const next=deepCopy(draft),p=next.policy,c=bundle.capabilities;
  validatePolicy(bundle,p);
  if(POLICY_OPS.has(operation))requireCondition(context.canWrite===true,'write permission not established');
  if(operation==='select-preset'){
    const replacement=expandPreset(bundle,args.preset);if(p.aggregate)replacement.aggregate=deepCopy(p.aggregate);
    next.policy=replacement;
  }else if(operation==='set-sustained-rate'){
    onlyDirection(args.direction);
    integer(args.bps,c.rate_control.min_bps,c.rate_control.max_bps,'sustained rate');
    const d=p[args.direction];d.sustained_bps=args.bps;
    if(args.direction==='upload'){
      d.peak_bps=args.bps;d.burst_budget_bytes=extraTokens(args.bps,c);
    }else if(d.burst_mode==='standard')setStandard(d,c);
    else if(d.burst_mode==='disabled')setDisabled(d,c);
    else requireCondition(d.peak_bps>=d.sustained_bps,'custom peak is below new sustained rate');
  }else if(operation==='set-burst-mode'){
    requireCondition(args.direction==='download','only download supports burst');
    if(args.mode==='standard')setStandard(p.download,c);
    else if(args.mode==='disabled')setDisabled(p.download,c);
    else throw Error('Bandwidth contract: only standard or disabled may be chosen');
  }else if(operation==='set-custom-burst'){
    requireCondition(c.supported.custom_burst_write&&args.direction==='download','custom burst unsupported');
    const d=p.download;
    integer(args.peak_bps,d.sustained_bps,c.rate_control.max_peak_bps,'custom peak');
    integer(args.burst_budget_bytes,1,999999999,'custom budget');
    d.burst_mode='custom';d.peak_bps=args.peak_bps;d.burst_budget_bytes=args.burst_budget_bytes;
    delete d.excess_budget_bits;delete d.target_peak_duration_ms;
  }else if(operation==='set-aggregate-limit'){
    requireCondition(c.supported.aggregation,'aggregate shaping unsupported');onlyDirection(args.direction);
    p.aggregate ||= {};
    if(args.bps===null||args.bps===undefined)delete p.aggregate[args.direction];
    else {integer(args.bps,c.rate_control.min_bps,c.rate_control.max_bps,'aggregate limit');p.aggregate[args.direction]={limit_bps:args.bps};}
  }else if(operation==='set-detail'){
    requireCondition(VIEWS.includes(args.value),'unknown detail level');next.view.detail=args.value;
  }else if(operation==='set-section-detail'){
    requireCondition(['per-client','whole-network'].includes(args.section),'unknown policy scope');
    requireCondition(['essential','normal'].includes(args.value),'unknown section detail');
    next.view.section_details[args.section]=args.value;
    if(args.section==='per-client'&&args.value==='essential')next.view.section_advanced['per-client']=false;
  }else if(operation==='set-section-advanced'){
    requireCondition(args.section==='per-client'&&typeof args.value==='boolean'&&
      next.view.section_details['per-client']==='normal','unsupported advanced disclosure');
    next.view.section_advanced['per-client']=args.value;
  }else if(operation==='set-locale'){
    requireCondition(['en-GB','fr','sw','ar','zh-Hans'].includes(args.value),'unknown locale');next.view.locale=args.value;
  }else if(operation==='set-layout'){
    requireCondition(['phone','laptop','wallboard'].includes(args.value),'unknown layout');next.view.layout=args.value;
  }else if(operation==='set-unit'){
    requireCondition([...RATE_DIRECTIONS,'aggregate-download','aggregate-upload'].includes(args.direction),'invalid unit scope');requireCondition(UNITS.includes(args.value),'unknown unit');next.view.units[args.direction]=args.value;
  }
  validatePolicy(bundle,next.policy);
  if(POLICY_OPS.has(operation)){refreshPreset(bundle,next.policy);next.dirty=true;}
  return next;
}
/** Exact canonical integer bit/s. Decimal parsing never uses floating point. */
export function rateFromDisplay(text,unit,bundle){
  requireCondition(typeof text==='string','rate must be text');
  const factor=bundle.capabilities.rate_control.unit_bps[unit];
  requireCondition(Number.isSafeInteger(factor),'unsupported unit');
  const match=/^(\d+)(?:\.(\d+))?$/.exec(text);
  const places=unit==='kbit/s'?3:6;
  requireCondition(!!match && (match[2]||'').length<=places,'invalid rate or too many decimal places');
  const fraction=match[2]||'';
  const bps=Number(match[1])*factor+(fraction?Number(fraction)*10**(places-fraction.length):0);
  return integer(bps,bundle.capabilities.rate_control.min_bps,bundle.capabilities.rate_control.max_bps,'rate');
}
export function rateToDisplay(bps,unit,bundle){
  const r=bundle.capabilities.rate_control;
  integer(bps,r.min_bps,r.max_bps,'rate');
  const factor=r.unit_bps[unit];requireCondition(Number.isSafeInteger(factor),'unsupported unit');
  const major=Math.floor(bps/factor),minor=bps%factor;
  if(minor===0)return String(major);
  const places=unit==='kbit/s'?3:6;
  return `${major}.${String(minor).padStart(places,'0').replace(/0+$/,'')}`;
}
function findSegment(value,anchors,key){
  for(let i=0;i<anchors.length-1;i++)if(value<=anchors[i+1][key])return [anchors[i],anchors[i+1]];
  return anchors.slice(-2);
}
export function toSlider(bps,bundle){
  const r=bundle.capabilities.rate_control;
  integer(bps,r.min_bps,r.max_bps,'slider rate');
  const [a,b]=findSegment(bps,r.anchors,'rate_bps');
  const fraction=Math.log(bps/a.rate_bps)/Math.log(b.rate_bps/a.rate_bps);
  return Math.round(a.position+(b.position-a.position)*fraction);
}
/** A native slider must retain the user's physical thumb position throughout
 * a drag. The canonical rate may snap to coarser increments than the slider
 * track, so immediately deriving the thumb from that snapped rate makes it
 * jump backwards or appear immovable on touch screens. Only snap it back when
 * the interaction finishes (pendingPosition === null). */
export function displaySliderPosition(committedBps,pendingPosition,bundle){
  if(pendingPosition !== null && pendingPosition !== undefined){
    integer(pendingPosition,0,bundle.capabilities.rate_control.slider_steps,'pending slider position');
    return pendingPosition;
  }
  return toSlider(committedBps,bundle);
}
export function fromSlider(position,bundle){
  const r=bundle.capabilities.rate_control;
  integer(position,0,r.slider_steps,'slider position');
  if(position===0)return r.min_bps;
  if(position===r.slider_steps)return r.max_bps;
  const [a,b]=findSegment(position,r.anchors,'position');
  const raw=a.rate_bps*Math.exp(Math.log(b.rate_bps/a.rate_bps)*(position-a.position)/(b.position-a.position));
  const band=r.snapping.bands.find(b=>b.below_bps===undefined||raw<b.below_bps);
  const snapped=Math.round(raw/band.step_bps)*band.step_bps;
  return Math.max(r.min_bps,Math.min(r.max_bps,snapped));
}
/** Native slider keyboard semantics, but with declarative rate increments. */
export function sliderKeyRate(bps,key,bundle,{inlineDirection='ltr'}={}){
  const r=bundle.capabilities.rate_control;
  integer(bps,r.min_bps,r.max_bps,'slider keyboard rate');
  requireCondition(inlineDirection==='ltr'||inlineDirection==='rtl','invalid slider inline direction');
  if(key==='Home')return r.min_bps;
  if(key==='End')return r.max_bps;
  // The native range track mirrors in RTL: logical inline-start is the minimum.
  // Physical horizontal arrows must therefore mirror; vertical arrows and
  // Home/End retain their value semantics regardless of language.
  const direction=key==='ArrowRight'?(inlineDirection==='rtl'?-1:1):
    key==='ArrowLeft'?(inlineDirection==='rtl'?1:-1):
    ['ArrowUp','PageUp'].includes(key)?1:
    ['ArrowDown','PageDown'].includes(key)?-1:0;
  if(!direction)return null;
  const count=key.startsWith('Page')?r.snapping.keyboard.page_steps:1;
  let next=bps;
  for(let i=0;i<count;i++){
    const test=Math.max(r.min_bps,next+(direction<0?-1:0));
    const step=r.snapping.bands.find(b=>b.below_bps===undefined||test<b.below_bps).step_bps;
    next=direction>0?(Math.floor(next/step)+1)*step:
      Math.floor((next-1)/step)*step;
    next=Math.min(r.max_bps,Math.max(r.min_bps,next));
  }
  return next;
}
export function visibleControl(control,draft,bundle){
  const cond=control.when;if(!cond)return true;
  if(cond.op==='preset-is'&&cond.value==='custom')return matchPreset(bundle,draft.policy)==='custom';
  if(cond.path==='bandwidth.per_client.download.burst_mode'&&cond.value==='custom'){
    if(cond.op==='equals')return draft.policy.download.burst_mode==='custom';
    if(cond.op==='not-equals')return draft.policy.download.burst_mode!=='custom';
  }
  throw Error('Bandwidth contract: unregistered condition');
}
export function presentationControls(bundle,level){
  requireCondition(VIEWS.includes(level),'unknown presentation');
  const p=bundle.editor.presentations[level];
  return level==='expert'&&p.extends==='normal' ? [...bundle.editor.presentations.normal.controls,...p.sections.flatMap(s=>s.controls)] : p.controls;
}
export function evaluateReferences(bundle,draft,related={}){
  return bundle.editor.references.map(ref=>{
    if(ref.rule==='eligible-wan-capacity'){
      const aggregate=draft.policy.aggregate?.download?.limit_bps;
      const constraints=(related.eligibleUpstreams||[]).filter(w=>Number.isSafeInteger(w.limit_kbit)&&
        Number.isSafeInteger(aggregate)&&w.limit_kbit*1000<aggregate);
      return {id:ref.id,ref,items:constraints,severity:constraints.length?'warning':'none'};
    }
    if(ref.rule==='related-resource')return {id:ref.id,ref,items:related.radios||[],severity:'info'};
    throw Error('Bandwidth contract: unsupported reference rule');
  });
}
