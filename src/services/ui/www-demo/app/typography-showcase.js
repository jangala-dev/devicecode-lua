/** Workshop-only sample: each text role comes from the Lua description. */
import van from '../vendor/van-1.6.2.min.js';
import {messageLocale} from './ui-typography.js';
import {writingContext} from './writing-context.js';
const {div,section,span,small}=van.tags;

export function renderTypographyShowcase({typography,state}){
  const source=typography.workshop.sample_keys;
  const localized=(role,key)=>span({
    'data-ui-text-role':role,
    lang:()=>messageLocale(state.locale.val,state.translationKeys?.val,key),
    dir:()=>writingContext(state.toolkit.writing,
      messageLocale(state.locale.val,state.translationKeys?.val,key)).direction,
  },()=>state.messages.val[key]??key);
  return section({class:'ui-typography-examples','aria-label':()=>state.messages.val['bandwidth.typography.heading']||'Typography comparison'},
    ...typography.roles.map(role=>div({class:'ui-typography-example-row'},localized(role,source[role]))),
    small({class:'ui-typography-fallback'},localized('supporting',source.fallback)));
}
