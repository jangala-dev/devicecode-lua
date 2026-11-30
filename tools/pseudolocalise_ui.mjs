/** Visual QA fixture generator, deliberately not shipped as a user locale.
 * Usage: node tools/pseudolocalise_ui.mjs expanded|rtl > pseudo.json
 */
import {readFileSync} from 'node:fs';
const accents={a:'á',b:'ƀ',c:'ç',d:'ď',e:'ë',f:'ƒ',g:'ĝ',h:'ħ',i:'ï',j:'ĵ',k:'ķ',l:'ľ',m:'ṁ',n:'ñ',o:'ö',p:'ƥ',q:'ʠ',r:'ř',s:'š',t:'ŧ',u:'ü',v:'ṽ',w:'ŵ',x:'ẋ',y:'ÿ',z:'ž'};
export function pseudolocalise(input,{mode='expanded'}={}){
  if(!['expanded','rtl'].includes(mode))throw Error('Unsupported pseudolocale');
  // Protect interpolated values; preserve their exact names for validation.
  const fragments=String(input).split(/(\{[a-zA-Z][a-zA-Z0-9_]*\})/g);
  const text=fragments.map(fragment=>/^\{[a-zA-Z][a-zA-Z0-9_]*\}$/.test(fragment)?fragment:
    fragment.replace(/[a-z]/gi,char=>{
      const next=accents[char.toLowerCase()]??char;
      return char===char.toUpperCase()?next.toUpperCase():next;
    })).join('');
  const decorated=`⟦${text} ${'ː'.repeat(Math.ceil(text.length*.3))}⟧`;
  return mode==='rtl'?`\u2067${decorated}\u2069`:decorated;
}
export function pseudoCatalogue(english,options){
  return Object.fromEntries(Object.entries(english).map(([key,value])=>[key,
    typeof value==='string'?pseudolocalise(value,options):
      {plural:value.plural,forms:Object.fromEntries(Object.entries(value.forms)
        .map(([category,text])=>[category,pseudolocalise(text,options)]))}]));
}
if(process.argv[1]&&import.meta.url===new URL(`file://${process.argv[1]}`).href){
  const input=JSON.parse(readFileSync(new URL('../src/services/ui/www-demo/model/locales/en-GB.json',import.meta.url),'utf8'));
  process.stdout.write(JSON.stringify(pseudoCatalogue(input,{mode:process.argv[2]||'expanded'}),null,2)+'\n');
}
