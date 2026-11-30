/** Optional development gallery rendered entirely from the Lua toolkit's
 * example composition. These are labels, not product operations.
 */
import van from '../vendor/van-1.6.2.min.js';
import {renderLayout} from './ui-layout.js';
const {details,section,small,span,summary}=van.tags;
export function renderToolkitShowcase({toolkit,messages}){
  const source=toolkit.showcase;
  if(!source)throw Error('Missing Lua toolkit showcase');
  const labels=new Map(source.controls.map(item=>[item.id,item.label]));
  const tx=key=>()=>messages.val[key]||key;
  return details({class:'bw-toolkit-showcase'},
    summary(tx(source.label)),
    section({class:'bw-toolkit-showcase-body'},
      small(tx('bandwidth.toolkit.showcase_note')),
      renderLayout(source.layout,{
        control:id=>{
          if(!labels.has(id))throw Error('Unknown gallery control');
          return span({class:'ui-toolkit-sample'},tx(labels.get(id)));
        },
        translate:key=>messages.val[key]||key,
        toolkit,
      })));
}
