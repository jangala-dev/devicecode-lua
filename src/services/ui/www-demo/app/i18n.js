/** Devicecode text catalogue and atomic language selection.
 * Catalogue provenance accompanies every message. Persistent components may
 * pass the VanJS messages state itself, not a frozen .rawVal snapshot.
 */
import {applyWritingContext,notifyDirectionChange} from './writing-context.js';
export const supported=['en-GB','fr','sw','ar','zh-Hans'];
export function negotiateLanguage(languages=[]){
  for(const item of languages){
    const primary=String(item).toLowerCase().split('-')[0];
    if(primary==='sw')return 'sw';
    if(primary==='ar')return 'ar';
    if(primary==='zh'&&!/zh-(tw|hk|mo|hant)/i.test(String(item)))return 'zh-Hans';
    if(primary==='fr')return 'fr';
    if(primary==='en')return 'en-GB';
  }
  return 'en-GB';
}
const META=Symbol('devicecode.localisation.provenance');
const pending=new WeakMap();
const isolate=value=>`\u2068${String(value)}\u2069`;
const parameters=text=>[...String(text).matchAll(/\{([a-zA-Z][a-zA-Z0-9_]*)\}/g)].map(x=>x[1]).sort();
const pluralCategories=new Set(['zero','one','two','few','many','other']);
function descriptor(entry){
  if(typeof entry==='string'&&entry.trim())return {kind:'text',forms:[entry]};
  if(!entry||typeof entry!=='object'||Array.isArray(entry)||
    Object.keys(entry).sort().join(',')!=='forms,plural')throw Error('Invalid translation message descriptor');
  if(typeof entry.plural!=='string'||!/^[a-zA-Z][a-zA-Z0-9_]*$/.test(entry.plural)||
    !entry.forms||typeof entry.forms!=='object'||Array.isArray(entry.forms)||
    !Object.hasOwn(entry.forms,'other'))throw Error('Invalid plural message');
  const keys=Object.keys(entry.forms);
  if(keys.some(key=>!pluralCategories.has(key))||
     keys.some(key=>typeof entry.forms[key]!=='string'||!entry.forms[key].trim()))throw Error('Invalid plural categories');
  // Every variant must receive the same parameters, including the count.
  const base=parameters(entry.forms.other).join(',');
  if(!parameters(entry.forms.other).includes(entry.plural)||
     keys.some(key=>parameters(entry.forms[key]).join(',')!==base))throw Error('Plural parameters must agree');
  return {kind:'plural',plural:entry.plural,forms:entry.forms};
}
export function validateCatalogues(english,catalogues,{complete=true}={}){
  if(!english||typeof english!=='object'||Array.isArray(english))throw Error('Missing English catalogue');
  const keys=Object.keys(english).sort();
  for(const key of keys)descriptor(english[key]);
  for(const [locale,cat] of Object.entries(catalogues)){
    if(!supported.includes(locale)||!cat||typeof cat!=='object'||Array.isArray(cat))throw Error('Invalid locale catalogue');
    const theirs=Object.keys(cat).sort();
    if((complete&&JSON.stringify(theirs)!==JSON.stringify(keys))||
      theirs.some(key=>!Object.hasOwn(english,key)))throw Error(`${locale}: translation keys differ`);
    for(const key of theirs){
      const base=descriptor(english[key]),next=descriptor(cat[key]);
      if(base.kind!==next.kind||
        (base.kind==='plural'&&base.plural!==next.plural)||
        (base.kind==='text'&&parameters(base.forms[0]).join(',')!==parameters(next.forms[0]).join(',')))
        throw Error(`${locale}.${key}: message parameters differ`);
      if(base.kind==='plural'){
        const expected=parameters(base.forms.other).join(',');
        if(parameters(next.forms.other).join(',')!==expected)throw Error(`${locale}.${key}: plural parameters differ`);
        const required=new Intl.PluralRules(locale).resolvedOptions().pluralCategories;
        if(required.some(category=>!Object.hasOwn(next.forms,category)))
          throw Error(`${locale}.${key}: missing CLDR plural category`);
      }
    }
  }
  return true;
}
// Accept a catalogue, an accessor, or a VanJS state. Reading .val in a leaf
// binding registers a dependency, without making its enclosing card reactive.
export function messagesOf(messages){
  if(typeof messages==='function')return messages();
  if(messages&&typeof messages==='object'&&'rawVal'in messages&&'val'in messages)return messages.val;
  return messages;
}
function read(messages,key){
  const current=messagesOf(messages);
  const meta=current?.[META];
  const entry=current?.[key]??key;
  return {entry,meta,untranslated:!!(meta&&!meta.translated.has(key))};
}
function selected(entry,locale,values){
  const d=descriptor(entry);
  if(d.kind==='text')return d.forms[0];
  const count=Number(values?.[d.plural]);
  if(!Number.isFinite(count))throw Error(`Missing plural quantity: ${d.plural}`);
  const category=new Intl.PluralRules(locale).select(count);
  return d.forms[category]??d.forms.other;
}
export function t(messages,key){
  const {entry,meta,untranslated}=read(messages,key);
  const value=selected(entry,untranslated?'en-GB':meta?.locale??'en-GB',{});
  return untranslated?isolate(value):value;
}
export function formatMessage(messages,key,values={},options={}){
  const {entry,meta,untranslated}=read(messages,key);
  let value=selected(entry,options.locale??(untranslated?'en-GB':meta?.locale??'en-GB'),values);
  value=value.replace(/\{([a-zA-Z][a-zA-Z0-9_]*)\}/g,(whole,name)=>
    Object.hasOwn(values,name)?isolate(values[name]):whole);
  return untranslated?isolate(value):value;
}
export function localeOf(messages){return messagesOf(messages)?.[META]?.locale??'en-GB';}
export function sourceLocale(messages,key,locale){
  const current=messagesOf(messages);
  return current?.[META]?.translated.has(key)?locale:'en-GB';
}
export function sourceDirection(messages,key,locale){
  const current=messagesOf(messages);
  return sourceLocale(messages,key,locale)===locale?
    current?.[META]?.direction??(locale==='ar'?'rtl':'ltr'):'ltr';
}
async function catalogue(locale){
  const response=await fetch(`/model/locales/${locale}.json`,{cache:'no-store'});
  if(!response.ok)throw Error(`Translation catalogue unavailable: ${locale}`);
  return response.json();
}
export async function setLocale(state,locale,{persist=true}={}){
  if(!supported.includes(locale))locale='en-GB';
  const request=(pending.get(state)||0)+1;
  pending.set(state,request);
  const data=await catalogue(locale);
  // Prefer a complete local catalogue. Retain an isolated English fallback for
  // future extensions whose translations have not yet been supplied.
  const fallback=locale==='en-GB'?data:await catalogue('en-GB');
  validateCatalogues(fallback,{[locale]:data},{complete:false});
  if(pending.get(state)!==request)return false; // stale async selection
  const merged={...fallback,...data};
  Object.defineProperty(merged,META,{value:{locale,translated:new Set(Object.keys(data)),
    direction:state.toolkit.writing.locales[locale].direction}});
  // VanJS batches dependent DOM bindings. Commit only after every catalogue
  // has loaded and passed validation; never leave mixed-language UI on failure.
  state.messages.val=merged;
  if(state.translationKeys)state.translationKeys.val=Object.keys(data);
  state.locale.val=locale;
  if(typeof document!=='undefined'){
    applyWritingContext(document.documentElement,state.toolkit.writing,locale);
    notifyDirectionChange();
    // Chartist is imperative: notify retained instances to refresh their labels.
    document.dispatchEvent?.(new Event('devicecode:locale-changed'));
  }
  if(persist)try{localStorage.setItem('jangala-demo-locale',locale);}catch(_){/* optional */}
  return true;
}
