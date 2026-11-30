/** The browser enforces the bounded writing policy compiled from Lua.
 *  Direction belongs to content; component geometry uses logical axes.
 *  Vertical writing modes are intentionally not enabled for the present UI.
 */
const LOCALES=['en-GB','fr','sw','ar','zh-Hans'];
const DIRECTIONS={ 'en-GB':'ltr', fr:'ltr', sw:'ltr', ar:'rtl', 'zh-Hans':'ltr' };

export function validateWritingContexts(writing){
  if(writing?.schema!=='devicecode.ui.writing-contexts/1' || writing.default!=='en-GB' ||
    writing.layout!=='logical'||writing.technical_values!=='isolated-ltr'||
    writing.horizontal_sliders!=='min-at-inline-start'||
    writing.popovers!=='inline-end-viewport-contained'||writing.vertical_support!=='reserved'||
    !writing.locales||Object.keys(writing.locales).sort().join('|')!==[...LOCALES].sort().join('|'))
    throw Error('Unsupported UI writing context');
  for(const locale of LOCALES){
    const context=writing.locales[locale];
    if(!context || Object.keys(context).sort().join('|')!=='direction|writing_mode' ||
      context.direction!==DIRECTIONS[locale] || context.writing_mode!=='horizontal-tb')
      throw Error(`Unsupported UI writing context: ${locale}`);
  }
  return writing;
}

export function writingContext(writing,locale){
  return validateWritingContexts(writing).locales[locale] ?? writing.locales[writing.default];
}

/** Read the nearest semantic direction, not the direction of a numeric input.
 *  A range control inherits its inline direction from the surrounding editor.
 */
export function directionOf(element,documentRoot=globalThis.document?.documentElement){
  const ancestor=element?.closest?.('[dir]');
  const dir=ancestor?.getAttribute?.('dir')??ancestor?.dir??documentRoot?.dir;
  return dir==='rtl'?'rtl':'ltr';
}

export function applyWritingContext(root,writing,locale){
  const context=writingContext(writing,locale);
  root.lang=locale in writing.locales?locale:writing.default;
  root.dir=context.direction;
  root.style.writingMode=context.writing_mode;
  return context;
}

/** Used only for writing-context changes, never telemetry. Keep charts mounted
 *  while their time flow is recalculated after VanJS updates inherited dir.
 */
export function notifyDirectionChange(){
  const notify=()=>{
    const doc=globalThis.document;
    if(typeof Event==='function'&&typeof doc?.dispatchEvent==='function')
      doc.dispatchEvent(new Event('devicecode:directionchange'));
  };
  if(typeof requestAnimationFrame==='function')requestAnimationFrame(notify);
  else queueMicrotask(notify);
}
