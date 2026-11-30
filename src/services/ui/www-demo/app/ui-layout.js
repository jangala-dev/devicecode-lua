/** Bounded, reusable VanJS composition engine for Lua UI layout trees.
 *  No product-specific layout, arbitrary HTML or user-supplied CSS.
 */
import van from '../vendor/van-1.6.2.min.js';
import {validateWritingContexts} from './writing-context.js';
import {validateTextContract} from './ui-text.js';
const {div,fieldset,legend,section}=van.tags;
const GAPS=new Set(['tight','normal','section']);
const WIDTHS=new Set(['compact','comfortable']);
const SURFACES=new Set(['plain','card','inset']);
const PRIMITIVES=['stack','inline','cluster','responsive-grid','split','scrollable-rail','surface','field-group'];
const PIXEL=/^\d{1,3}px$/;

export function validateToolkit(toolkit){
  if(toolkit?.schema!=='devicecode.ui.toolkit/2' || toolkit.id!=='jangala.core')
    throw Error('Unsupported UI toolkit manifest');
  if(JSON.stringify(toolkit.primitives)!==JSON.stringify(PRIMITIVES))
    throw Error('Unregistered UI layout primitive');
  validateWritingContexts(toolkit.writing);
  validateTextContract(toolkit.text);
  const tokens=toolkit.tokens;
  if(!tokens || !toolkit.controls || toolkit.controls['quantity-field']?.unit_selector!=='segmented-radio' ||
     toolkit.controls['quantity-field']?.unit_changes!=='reinterpret-visible-number' ||
     toolkit.controls['quantity-field']?.read_only_unit_changes!=='convert-display' ||
     toolkit.controls['native-select']?.logical_position!=='inline-end' ||
     toolkit.controls['segmented-choice']?.accessibility!=='native-radio-group')
    throw Error('Unsupported compound control contract');
  const roles=['primary-workspace','resource-summary','contextual-information',
    'observation','collection-item','focused-action'];
  const allowed={placement:['own-row','share-row','collection'],preferred_width:['fill','bounded'],
    minimum_width:['compact','comfortable'],growth:['fill','natural'],overflow:['reflow','scroll-peers']};
  if(!toolkit.cards||Object.keys(toolkit.cards).length!==roles.length)
    throw Error('Invalid card role catalogue');
  for(const role of roles){
    const card=toolkit.cards[role];
    if(!card||JSON.stringify(Object.keys(card).sort())!==JSON.stringify(Object.keys(allowed).sort()) ||
      Object.entries(allowed).some(([key,values])=>!values.includes(card[key])) ||
      (card.overflow==='scroll-peers'&&card.placement!=='collection'))
      throw Error(`Invalid card role: ${role}`);
  }
  const values={...tokens.spacing_px,...tokens.card_min_width_px,
    card_bounded_max_width_px:tokens.card_bounded_max_width_px,
    control_min_height_px:tokens.control_min_height_px,
    surface_radius_px:tokens.surface_radius_px,focus_width_px:tokens.focus_width_px};
  if(Object.entries(values).some(([key,n])=>!Number.isInteger(n)||n<0||(key==='card_bounded_max_width_px'?n>1280:n>720)))
    throw Error('Invalid toolkit geometry');
  const css={};
  for(const [name,value] of Object.entries(toolkit.css_variables||{})){
    if(!/^--ui-[a-z][a-z0-9-]*$/.test(name)||!PIXEL.test(value))
      throw Error(`Unsafe toolkit token: ${name}`);
    css[name]=value;
  }
  return css;
}

/** Card placement comes from a bounded Lua role, never a screen-specific
 *  CSS override. Consumers can use this on section/article/card containers.
 */
export function cardAttributes(spec,toolkit){
  const role=spec?.role,profile=toolkit?.cards?.[role];
  if(!profile || Object.keys(spec).length!==1)throw Error('Unregistered card description');
  const names=['placement','preferred_width','minimum_width','growth','overflow'];
  if(names.some(name=>typeof profile[name]!=='string')||Object.keys(profile).length!==names.length)
    throw Error('Invalid card characteristics');
  return {class:'ui-card',
    'data-ui-card-role':role,
    'data-ui-card-placement':profile.placement,
    'data-ui-card-width':profile.preferred_width,
    'data-ui-card-minimum':profile.minimum_width,
    'data-ui-card-growth':profile.growth,
    'data-ui-card-overflow':profile.overflow};
}

/** Render a validated layout tree using the caller's semantic control registry. */
export function renderLayout(node,{control,section:renderSection,presentation,translate=key=>key,excluded=[],toolkit}={}){
  if(!node || typeof node!=='object')throw Error('Missing layout node');
  const kind=node.type;
  if(kind==='control')return excluded.includes(node.id)?null:control(node.id);
  if(kind==='section')return renderSection(node.id);
  if(kind==='presentation'){
    if(node.ref!=='normal'||!presentation)throw Error('Unsupported included presentation');
    return presentation(node.ref,node.exclude||[]);
  }
  if(!PRIMITIVES.includes(kind))throw Error(`Unknown composition primitive: ${kind}`);
  if(node.gap && !GAPS.has(node.gap))throw Error('Unsupported spacing token');
  const children=(node.children||[]).map(child=>renderLayout(child,
    {control,section:renderSection,presentation,translate,excluded,toolkit}));
  const attributes={class:`ui-${kind}`};
  if(node.gap)attributes.style=`--ui-layout-gap:var(--ui-space-${node.gap})`;
  if(kind==='responsive-grid'){
    if(!WIDTHS.has(node.min_width)||!Number.isInteger(node.max_columns)||node.max_columns<1||node.max_columns>4)
      throw Error('Invalid responsive-grid geometry');
    const gapCount=node.max_columns-1;
    const deductions=gapCount?` - ${Array(gapCount).fill('var(--ui-layout-gap)').join(' - ')}`:'';
    const columnFloor=`calc((100%${deductions}) / ${node.max_columns})`;
    attributes.style=`--ui-layout-gap:var(--ui-space-${node.gap||'normal'});`+
      `--ui-layout-card-min:var(--ui-card-${node.min_width});`+
      `--ui-layout-column-floor:${columnFloor}`;
  }
  if(kind==='surface'){
    if(!SURFACES.has(node.variant))throw Error('Unknown surface variant');
    attributes.class+=` ui-surface-${node.variant}`;
    if(node.card){
      if(node.variant!=='card')throw Error('Card role needs a card surface');
      const traits=cardAttributes(node.card,toolkit);
      Object.assign(attributes,traits,{class:`${attributes.class} ${traits.class}`});
    }
  }
  if(kind==='scrollable-rail'){
    attributes.tabindex='0'; attributes.role='region';
    attributes['aria-label']=()=>translate(node.label);
    attributes.class+=' ui-scrollable';
  }
  if(kind==='field-group')return fieldset(attributes,legend(()=>translate(node.label)),...children);
  return div(attributes,...children);
}
