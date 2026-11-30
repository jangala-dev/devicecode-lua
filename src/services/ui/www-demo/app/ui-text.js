/** Finite text/formatting primitive for Lua-described UI surfaces.
 *
 * A text node depends on the active catalogue, not on the resource snapshot or
 * its enclosing card. Language switching never needs to remount a control.
 */
import van from '../vendor/van-1.6.2.min.js';
import {t,formatMessage,sourceLocale,sourceDirection} from './i18n.js';
const {bdi,span}=van.tags;
const ROLES=['heading','body','label','supporting'];
const KINDS=['message','resource','identifier','quantity'];
export function validateTextContract(spec){
  if(!spec||spec.schema!=='devicecode.ui.text/1'||
    JSON.stringify(spec.roles)!==JSON.stringify(ROLES)||
    JSON.stringify(spec.kinds)!==JSON.stringify(KINDS)||
    spec.interpolation!=='isolate-parameters'||spec.plural_rules!=='cldr-cardinal'||
    spec.fallback!=='annotated-en-GB'||spec.lifecycle!=='reactive-text-only'||
    spec.quantity?.format!=='intl-number'||spec.quantity?.isolation!=='ltr'||
    !Number.isInteger(spec.quantity?.max_fraction_digits)||spec.quantity.max_fraction_digits<0||
    spec.quantity.max_fraction_digits>12||Object.keys(spec.quantity).length!==3||
    Object.keys(spec).length!==8)throw Error('Unsupported UI text contract');
  return spec;
}
export function quantityText(value,{locale='en-GB',digits=1,unit='',maxDigits=6}={}){
  if(value==null||!Number.isFinite(value))return null;
  if(!Number.isInteger(digits)||digits<0||digits>maxDigits||maxDigits>12)throw Error('Invalid quantity precision');
  const number=new Intl.NumberFormat(locale,{minimumFractionDigits:digits,maximumFractionDigits:digits}).format(value);
  return unit?`${number}\u00a0${unit}`:number;
}
export function createTextContext(state){
  if(state.toolkit?.text)validateTextContract(state.toolkit.text);
  const catalog=()=>state.messages.val;
  const locale=()=>state.locale.val;
  const maxDigits=()=>state.toolkit?.text?.quantity.max_fraction_digits??6;
  const translated=(key,values)=>values?formatMessage(catalog(),key,typeof values==='function'?values():values):t(catalog(),key);
  /** The value/heading can move with its language, but the wrapper survives. */
  function message(key,{role='body',values}={}){
    if(!ROLES.includes(role)||typeof key!=='string')throw Error('Unsupported UI text role/key');
    return bdi({class:()=>`ui-localised-text ui-text-${role}${sourceLocale(catalog(),key,locale())!==locale()?' is-fallback':''}`,
      lang:()=>sourceLocale(catalog(),key,locale()),
      dir:()=>sourceDirection(catalog(),key,locale())},()=>translated(key,values));
  }
  function resource(value,{role='body'}={}){
    if(!ROLES.includes(role))throw Error('Unsupported UI text role');
    return bdi({class:`ui-resource-text ui-text-${role}`,dir:'auto'},typeof value==='function'?value:value??'');
  }
  function identifier(value,{role='body'}={}){
    if(!ROLES.includes(role))throw Error('Unsupported UI text role');
    return bdi({class:`ui-technical-text ui-text-${role}`,dir:'ltr',lang:'en'},typeof value==='function'?value:value??'');
  }
  function quantity(value,{role='body',digits=1,unit='',fallback='chart.not_measured'}={}){
    if(!ROLES.includes(role))throw Error('Unsupported UI text role');
    return bdi({class:`ui-technical-text ui-text-${role}`,dir:'ltr'},()=>{
      const formatted=quantityText(typeof value==='function'?value():value,
        {locale:locale(),digits,unit,maxDigits:maxDigits()});
      return formatted??translated(fallback);
    });
  }
  return {message,resource,identifier,quantity,translate:(key,values)=>translated(key,values),locale};
}
