/** Reusable compound controls. The consumer owns canonical conversion and
 *  validation; these controls manage pending entry, units and accessibility.
 */
import van from '../vendor/van-1.6.2.min.js';
const {div,input,label,span}=van.tags;

/** A unit click always reinterprets the VISIBLE number, including after a
 * previous commit. The consumer applies value+unit as one policy operation.
 * A read-only consumer may offer display-only unit conversion separately.
 */
export function createQuantityEntryController({onCommit,onSelectUnit,onUnitChange}){
  let pending=null;
  return {
    type(text){pending=String(text);},
    commit(text,unit){
      const chosen=pending===null?String(text):pending;
      const ok=onCommit(chosen,unit);
      if(ok!==false)pending=null;
      return ok!==false;
    },
    selectUnit(newUnit,visibleText,{readOnly=false}={}){
      if(readOnly)return onUnitChange(newUnit)!==false;
      if(typeof onSelectUnit!=='function')throw Error('Unit reinterpretation needs a registered operation');
      const number=pending===null?String(visibleText):pending;
      const ok=onSelectUnit(number,newUnit);
      if(ok!==false)pending=null;
      return ok!==false;
    },
    hasPending(){return pending!==null;},
    leave(){pending=null;},
  };
}

export function segmentedChoice({id,label:groupLabel,values,labels,value,onChange,disabled=()=>false}){
  if(!Array.isArray(values)||values.length<2||!values.every(v=>typeof v==='string'))
    throw Error('Segmented choice needs an enumerated set');
  const shown=typeof value==='function'?value:()=>value;
  const disabledNow=typeof disabled==='function'?disabled:()=>disabled;
  return div({class:'ui-segmented-choice',role:'group','aria-label':groupLabel},
    ...values.map((unit,i)=>{
      const inputId=`${id}-${i}`;
      return label({for:inputId,class:'ui-segment'},
        input({type:'radio',class:'ui-segment-input',name:id,id:inputId,value:unit,
          checked:()=>shown()===unit,disabled:()=>disabledNow(),onchange:e=>{
            if(e.target.checked){
              const accepted=onChange(unit);
              if(accepted===false){
                e.target.checked=false;
                const previous=e.target.closest('.ui-segmented-choice')?.querySelector(`input[value=\"${shown()}\"]`);
                if(previous)previous.checked=true;
              }
            }
          }}),
        span({class:'ui-segment-label'},labels?.[i]??unit));
    }));
}

export function quantityField({id,label:fieldLabel,unitLabel,units,value,unit,onCommit,onUnitChange,onSelectUnit,
  disabled=()=>false,invalid=()=>false,describedBy,unitEntry='reinterpret-visible-number'}){
  if(unitEntry!=='reinterpret-visible-number')throw Error('Unsupported quantity unit-entry semantics');
  const entry=createQuantityEntryController({onCommit,onUnitChange,onSelectUnit});
  const disabledNow=typeof disabled==='function'?disabled:()=>disabled;
  const valueNow=typeof value==='function'?value:()=>value;
  const unitNow=typeof unit==='function'?unit:()=>unit;
  const invalidNow=typeof invalid==='function'?invalid:()=>invalid;
  let textInput;
  return div({class:'ui-quantity-field',onfocusout:e=>{
      const group=e.currentTarget;
      // Native focusout on a quantity input precedes a click on the unit radio.
      // Do not commit in the old unit when focus stays within this group.
      queueMicrotask(()=>{
        if(!group.contains(document.activeElement) && entry.hasPending()){
          entry.commit(textInput.value,unitNow());
        }
      });
    }},
    label({for:`${id}-value`,class:'ui-quantity-label'},fieldLabel),
    div({class:'ui-quantity-main'},
      textInput=input({id:`${id}-value`,class:'ui-quantity-number',type:'text',inputMode:'decimal',required:true,
        value:()=>valueNow(),disabled:()=>disabledNow(),
        'aria-invalid':()=>invalidNow()?'true':'false',
        'aria-describedby':describedBy||null,
        oninput:e=>entry.type(e.target.value),
        onkeydown:e=>{if(e.key==='Enter'){
          e.preventDefault();entry.commit(e.target.value,unitNow());
        }}}),
      segmentedChoice({id:`${id}-unit`,label:unitLabel,values:units,value:unitNow,
        // Read-only policy observers can change DISPLAY units, not policy.
        onChange:newUnit=>entry.selectUnit(newUnit,textInput.value,{readOnly:disabledNow()})})));
}

/** Bounded declarative feedback placement. Feedback grows its own box;
 *  it never makes preceding slider, label or quantity controls compress. */
export function fieldFeedback({id,message,contract}){
  if(contract?.placement!=='below-field'||contract?.growth!=='intrinsic'||
    contract?.compress_controls!==false||contract?.reserve_lines!==1)
    throw Error('Unsupported FieldFeedback description');
  const shown=typeof message==='function'?message:()=>message;
  return div({id,class:'ui-field-feedback',role:'status','aria-live':'polite'},shown);
}
