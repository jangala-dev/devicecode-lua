/** Bounded recursive cards: semantic children are independent of their surfaces.
 * Only trusted registered renderers construct DOM. Lua provides data and policy.
 */
import van from '../vendor/van-1.6.2.min.js';
import {directionOf} from './writing-context.js';
const {article,button,div,section,h2,h3,h4,h5,h6,bdi,table,thead,tbody,tr,th,td,span,p}=van.tags;
const headings=['auto','full','partial','hidden'];
const surfaces=['auto','independent','integrated','separated','bare'];
const gaps=['tight','normal','section'];
const layouts=['horizontal-scroll','responsive-grid','list'];
const name=v=>typeof v==='string'&&v.length<=96&&/^[a-z][a-z0-9_.-]*$/.test(v);
const integer=(v,min,max)=>Number.isInteger(v)&&v>=min&&v<=max;
const check=(ok,why)=>{if(!ok)throw Error('Invalid card composition: '+why);};
const object=v=>v!==null&&typeof v==='object'&&!Array.isArray(v);
function only(o,keys){check(object(o)&&Object.keys(o).every(k=>keys.includes(k)),'unexpected fields');}
function policy(o){check(headings.includes(o.heading)&&surfaces.includes(o.surface),'heading/surface');}
export function validateCardComposition(c,renderers){
  only(c,['schema','default','presentations','definitions','collection']);
  check(c.schema==='devicecode.ui.card-composition/1','schema');
  check(object(c.definitions)&&Object.keys(c.definitions).length>0&&Object.keys(c.definitions).length<=64,'definitions');
  for(const [id,d] of Object.entries(c.definitions)){
    check(name(id),'id');
    only(d,['kind','renderer','heading','surface','heading_key','layout','gap','min_width_px','max_columns','children']);policy(d);
    if(d.kind==='leaf')check(renderers.includes(d.renderer)&&['children','layout','gap','min_width_px','max_columns','heading_key'].every(k=>!(k in d)),'leaf');
    else{
      check(d.kind==='group'&&!('renderer' in d)&&name(d.heading_key)&&['stack','adaptive'].includes(d.layout)&&gaps.includes(d.gap)&&integer(d.min_width_px,180,1000)&&integer(d.max_columns,1,4),'group');
      check(Array.isArray(d.children)&&d.children.length>=1&&d.children.length<=16,'children');
      for(const child of d.children){only(child,['ref','heading','surface']);policy(child);check(name(child.ref)&&Object.hasOwn(c.definitions,child.ref),'reference');}
    }
  }
  function visit(id,active,depth,budget){
    check(depth<=12&&!active.has(id)&&++budget.n<=256,'cycle, depth or expansion');active.add(id);
    for(const child of c.definitions[id].children||[])visit(child.ref,active,depth+1,budget);
    active.delete(id);
  }
  for(const id of Object.keys(c.definitions))visit(id,new Set(),1,{n:0});
  check(object(c.presentations)&&Object.keys(c.presentations).length<=16,'presentations');
  for(const [id,ref] of Object.entries(c.presentations))check(name(id)&&name(ref)&&Object.hasOwn(c.definitions,ref)&&c.definitions[ref].kind==='group','presentation');
  check(name(c.default)&&Object.hasOwn(c.presentations,c.default),'default');
  const col=c.collection;only(col,['default','modes','rail_min_width_px','rail_width_px','rail_peek_px','grid_min_width_px','rail_max_width_px','gap','columns']);
  check(Array.isArray(col.modes)&&col.modes.length>=1&&col.modes.length<=3,'collection modes');
  const seen=new Set();
  for(const mode of col.modes){only(mode,['id','layout','label','item_presentation','chart_scale']);check(mode.item_presentation===(mode.layout==='list'?'compact-row':'card')&&['independent','shared'].includes(mode.chart_scale),'item presentation/chart scale');check(name(mode.id)&&!seen.has(mode.id)&&name(mode.label)&&layouts.includes(mode.layout),'collection mode');seen.add(mode.id);}
  check(seen.has(col.default)&&integer(col.rail_width_px,260,800)&&integer(col.rail_peek_px,40,120)&&integer(col.grid_min_width_px,260,1200)&&gaps.includes(col.gap),'collection geometry');
  check(integer(col.rail_min_width_px,260,col.rail_width_px),'rail minimum');
  check(integer(col.rail_max_width_px,col.rail_width_px,1000),'rail maximum');
  check(Array.isArray(col.columns)&&col.columns.length>=1&&col.columns.length<=16,'columns');
  const columnIds=new Set();
  for(const column of col.columns){only(column,['id','label','sortable']);check(name(column.id)&&name(column.label)&&typeof column.sortable==='boolean'&&!columnIds.has(column.id),'column');columnIds.add(column.id);}
  return c;
}
export function cardSurfaceAttributes(surface){
  check(surfaces.includes(surface)&&surface!=='auto','resolved surface');
  return {'data-ui-card-surface':surface};
}
/** Context is resolved per occurrence, not per definition. A reused leaf can
 * be independent in one branch and integrated in another. */
export function compositionPlan(c,{presentation=c.default,ref=c.presentations[presentation],heading,surface,level=3}={}){
  check(Object.hasOwn(c.definitions,ref),'root reference');
  check((heading===undefined||headings.includes(heading))&&(surface===undefined||surfaces.includes(surface)),'root policy');
  function expand(id,overrides,parent,path,depth){
    const d=c.definitions[id];
    const requestedHeading=overrides.heading??d.heading;
    const requestedSurface=overrides.surface??d.surface;
    const resolvedHeading=requestedHeading==='auto'?(parent?'partial':'full'):requestedHeading;
    const resolvedSurface=requestedSurface==='auto'?(parent?.hasSurface?'integrated':'independent'):requestedSurface;
    const context={id,path,depth,level:Math.min(6,level+depth),heading:resolvedHeading,surface:resolvedSurface,
      hasSurface:resolvedSurface==='independent'||Boolean(parent?.hasSurface)};
    return {...context,definition:d,children:(d.children||[]).map((child,i)=>expand(child.ref,child,context,`${path}/${i}:${child.ref}`,depth+1))};
  }
  return expand(ref,{heading,surface},null,ref,0);
}
let serial=0;
export function renderCardComposition(plan,{leaf,group,translate=key=>key,resourceName}={}){
  if(plan.definition.kind==='leaf')return leaf(plan.definition.renderer,plan);
  const {definition:d}=plan;
  const gap=`var(--ui-space-${d.gap},${{tight:8,normal:16,section:24}[d.gap]}px)`;
  const floor=`calc((100%${Array.from({length:d.max_columns-1},()=>` - ${gap}`).join('')}) / ${d.max_columns})`;
  const body=div({class:'ui-card-composition-layout','data-ui-card-layout':d.layout,
    style:`--ui-composition-gap:${gap};--ui-composition-min:${d.min_width_px}px;--ui-composition-floor:${floor}`},
    ...plan.children.map(child=>renderCardComposition(child,{leaf,group,translate,resourceName})));
  const custom=group?.(plan,body);
  if(custom)return custom;
  const id=`ui-composition-heading-${++serial}`;
  const tag=({2:h2,3:h3,4:h4,5:h5,6:h6})[plan.level]||h3;
  return section({class:'ui-card-composition-group',...cardSurfaceAttributes(plan.surface),'aria-labelledby':id},
    tag({id,class:plan.heading==='hidden'?'is-visually-hidden':''},
      resourceName&&plan.heading==='full'?bdi({dir:'auto'},resourceName):null,
      resourceName&&plan.heading==='full'?' · ':null,()=>translate(d.heading_key)),body);
}
/** Stable resource order. Missing values sort last in both directions. */
export function sortCollectionRows(rows,column,direction,locale='en-GB'){
  const collator=new Intl.Collator(locale,{numeric:true,sensitivity:'base'});
  const missing=v=>v===null||v===undefined||(typeof v==='number'&&!Number.isFinite(v));
  return [...rows].sort((a,b)=>{
    const x=a.sortValue(column),y=b.sortValue(column);
    if(missing(x)||missing(y))return Number(missing(x))-Number(missing(y));
    const cmp=typeof x==='number'&&typeof y==='number'?x-y:collator.compare(String(x),String(y));
    return direction==='descending'?-cmp:cmp;
  });
}
export function syncCollectionChildren(host,nodes){
  if(nodes.length===host.children.length&&nodes.every((n,i)=>host.children[i]===n))return;
  if(typeof host.insertBefore!=='function'){host.replaceChildren(...nodes);return;}
  const retained=new Set(nodes);
  for(const child of Array.from(host.children))if(!retained.has(child))child.remove();
  nodes.forEach((node,i)=>{if(host.children[i]!==node)host.insertBefore(node,host.children[i]||null);});
  host.refreshRail?.();
}
/** Resolve equal-width cards from the actual inner rail width. Fit the whole
 * collection before considering a preview. Below the comfortable minimum, a
 * single card can occupy the available width rather than forcing page overflow.
 * In a scrolling rail, remove incidental slivers at rest where the bounds allow. */
export function railCardWidth(count,width,gap,spec){
  if(count<1||!Number.isFinite(width)||width<=0)return null;
  const min=spec.rail_min_width_px,preferred=spec.rail_width_px,max=spec.rail_max_width_px;
  const floor=v=>Math.floor(Math.max(0,v)*64)/64;
  const fit=(width-(count-1)*gap)/count;
  if(count===1||fit>=min)return floor(Math.min(preferred,max,fit));
  if(width<min)return floor(width);
  let card=Math.min(preferred,max,width);
  const peek=Math.min(spec.rail_peek_px,width*.2);
  // k complete cards, followed by the gap and (possibly) a visible neighbour.
  const k=Math.max(1,Math.floor((width+gap)/(card+gap)));
  const preview=width-k*(card+gap);
  if(k<count&&preview>0&&preview<peek){
    // Prefer a useful preview; otherwise fill the viewport with complete cards.
    const withPreview=(width-peek)/k-gap;
    const withoutPreview=(width-(k-1)*gap)/k;
    if(withPreview>=min)card=withPreview;
    else if(withoutPreview<=max)card=withoutPreview;
  }else if(k+1<count&&preview>card-peek&&((width-k*gap)/(k+1))>=min){
    // A nearly complete next card is better presented as a complete card.
    card=(width-k*gap)/(k+1);
  }
  return floor(card);
}
/** Read physical edges instead of browser-specific RTL scrollLeft values. */
export function railEdges(host){
  if(!host.children.length||!host.clientWidth||typeof host.getBoundingClientRect!=='function')return {previous:false,next:false};
  const r=host.getBoundingClientRect(),first=host.children[0].getBoundingClientRect(),last=host.children[host.children.length-1].getBoundingClientRect();
  return directionOf(host)==='rtl'?{previous:first.right>r.right+1,next:last.left<r.left-1}:
    {previous:first.left<r.left-1,next:last.right>r.right+1};
}
export function stepRail(host,step){
  if(typeof host.scrollBy!=='function')return;
  const direction=directionOf(host)==='rtl'?-1:1;
  // Move one viewport minus the neighbour preview. Never scroll an ancestor.
  host.scrollBy({left:direction*step*Math.max(1,host.clientWidth*.8),behavior:'auto'});
}
/** A small native lifecycle boundary for scroll affordances. It observes only
 * the current rail, and disconnects when a workbench or page is removed. */
class CollectionRail extends (globalThis.HTMLElement||class {}){
  connectedCallback(){
    this._railResize?.disconnect();
    if(typeof ResizeObserver==='function'){
      this._railResize=new ResizeObserver(()=>this.refreshRail?.());
      this._railResize.observe(this);
    }
    this._railDirection??=()=>this.refreshRail?.();
    if(!this._railResize)this.ownerDocument?.defaultView?.addEventListener('resize',this._railDirection);
    this.ownerDocument?.addEventListener('devicecode:directionchange',this._railDirection);
    this.refreshRail?.();
  }
  disconnectedCallback(){
    this._railResize?.disconnect();this._railResize=null;
    this.ownerDocument?.removeEventListener('devicecode:directionchange',this._railDirection);
    this.ownerDocument?.defaultView?.removeEventListener('resize',this._railDirection);
  }
}
if(typeof customElements!=='undefined'&&!customElements.get('ui-collection-rail'))
  customElements.define('ui-collection-rail',CollectionRail);
/** Browse and List retain their own mounted presentations. Hidden surfaces
 * are suspended, not destroyed. */
export function createCardCollection(spec,{translate=key=>key,label=()=>'',items=[],locale=()=> 'en-GB',onModeChange=()=>{},listNote=null}={}){
  const mode=van.state(spec.default),sort=van.state(null);
  const selected=()=>spec.modes.find(m=>m.id===mode.val);
  const isList=()=>selected().item_presentation==='compact-row';
  let rows=[];
  const headers=new Map();
  const body=tbody({role:'rowgroup'});
  const setRows=next=>{
    const incoming=new Map(next.map(row=>[row.key,row]));
    // Keep an explicit sort stable while observations change. Append new items.
    rows=sort.rawVal?[...rows.filter(r=>incoming.has(r.key)).map(r=>{const n=incoming.get(r.key);incoming.delete(r.key);return n;}),...incoming.values()]:next;
    syncCollectionChildren(body,rows.map(r=>r.node));
  };
  function sortBy(column){
    check(spec.columns.some(c=>c.id===column&&c.sortable),'unknown sortable column');
    const direction=sort.rawVal?.column===column&&sort.rawVal.direction==='ascending'?'descending':'ascending';
    sort.val={column,direction};
    for(const [id,header] of headers){if(id===column)header.setAttribute('aria-sort',direction);else header.removeAttribute('aria-sort');}
    rows=sortCollectionRows(rows,column,direction,locale());
    syncCollectionChildren(body,rows.map(r=>r.node));
  }
  const setMode=id=>{check(spec.modes.some(m=>m.id===id),'unknown collection mode');if(mode.rawVal===id)return;mode.val=id;onModeChange(spec.modes.find(m=>m.id===id));};
  const railState=van.state({previous:false,next:false});
  const host=van.tags['ui-collection-rail']({class:'ui-card-collection',role:'region','aria-label':label,
    hidden:isList,'data-ui-collection-layout':()=>selected().layout,
    tabindex:()=>selected().layout==='horizontal-scroll'&&(railState.val.previous||railState.val.next)?'0':'-1',
    style:`--ui-collection-gap:var(--ui-space-${spec.gap},${{tight:8,normal:16,section:24}[spec.gap]}px);--ui-collection-rail:${spec.rail_width_px}px;--ui-collection-max:${spec.rail_max_width_px}px;--ui-collection-peek:${spec.rail_peek_px}px;--ui-collection-grid:${spec.grid_min_width_px}px`},...items);
  const refreshEdges=()=>{
    const edges=railEdges(host),old=railState.rawVal;
    if(edges.previous!==old.previous||edges.next!==old.next)railState.val=edges;
  };
  const refreshRail=()=>{
    if(host.getAttribute?.('data-ui-collection-layout')==='horizontal-scroll'&&host.clientWidth&&typeof getComputedStyle==='function'){
      const css=getComputedStyle(host);
      const px=value=>parseFloat(value)||0;
      const width=host.clientWidth-px(css.paddingLeft)-px(css.paddingRight);
      const basis=railCardWidth(host.children.length,width,px(css.columnGap),spec);
      const value=basis===null?'':`${basis}px`;
      // No DOM mutation on an unchanged geometry or on incoming telemetry.
      if(host.style.getPropertyValue('--ui-rail-item-width')!==value){
        if(value)host.style.setProperty('--ui-rail-item-width',value);
        else host.style.removeProperty('--ui-rail-item-width');
      }
    }
    refreshEdges();
  };
  host.refreshRail=refreshRail;
  host.onscroll=refreshEdges;
  host.onfocusin=refreshRail;
  host.onpointerenter=refreshRail;
  const railButtons=div({class:'ui-card-rail-navigation',role:'group','aria-label':()=>translate('ui.collection.scroll'),
    hidden:()=>selected().layout!=='horizontal-scroll'||(!railState.val.previous&&!railState.val.next)},
    button({type:'button',disabled:()=>!railState.val.previous,onclick:()=>{stepRail(host,-1);refreshRail();}},()=>translate('ui.collection.previous')),
    button({type:'button',disabled:()=>!railState.val.next,onclick:()=>{stepRail(host,1);refreshRail();}},()=>translate('ui.collection.next')));
  const headerNodes=spec.columns.map(c=>{
    const header=th({scope:'col',role:'columnheader'},c.sortable?
      button({type:'button',onclick:()=>sortBy(c.id)},()=>translate(c.label),span({'aria-hidden':'true'},()=>sort.val?.column===c.id?(sort.val.direction==='ascending'?' ↑':' ↓'):' ↕')):()=>translate(c.label));
    headers.set(c.id,header);return header;
  });
  const tableHost=div({class:'ui-collection-table-host',hidden:()=>!isList()},
    p({class:'ui-collection-sort-note'},()=>translate('ui.collection.sort_note'),listNote?' · ':null,listNote),
    div({class:'ui-collection-table-scroll',role:'region','aria-label':label,tabindex:'0'},
      table({class:'ui-collection-table',role:'table','aria-label':label},
        thead({role:'rowgroup'},tr({role:'row'},...headerNodes)),body)));
  const controls=div({class:'ui-card-collection-controls',role:'group','aria-label':()=>translate('ui.collection.presentation')},
    ...spec.modes.map(m=>button({type:'button','aria-pressed':()=>String(mode.val===m.id),onclick:()=>setMode(m.id)},()=>translate(m.label))));
  return {node:div({class:'ui-card-collection-shell'},controls,host,railButtons,tableHost),host,tableHost,body,setRows,sortBy,setMode,mode};
}
