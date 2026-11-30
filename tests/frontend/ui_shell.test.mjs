import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {fileURLToPath} from 'node:url';
import path from 'node:path';
import {validateShell, destinations, defaultDestination, entryDescription, headerActions, cssTheme, ENTRY_VARIANTS} from '../../src/services/ui/www-demo/app/shell-model.js';
import {setLocale} from '../../src/services/ui/www-demo/app/i18n.js';
import {validateWritingContexts,writingContext} from '../../src/services/ui/www-demo/app/writing-context.js';
const compiled=JSON.parse(readFileSync(new URL('./fixtures/compiled-shell.json',import.meta.url),'utf8'));

const root=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'../../src/services/ui/www-demo');
const sample={
 schema:'devicecode.ui.shell-manifest/2',
 shell:{schema:'devicecode.ui.application-shell/2',navigation:'jangala.primary',
   header:{actions:['language-entry','notification-entry','account-entry']},
   entry:{navigation:'none',layout:'single-scroll',sign_in_behavior:'focused-view',
     header:{without_sign_in:['language-entry'],with_sign_in:['language-entry','sign-in-entry']},
     examples:{'information-and-sign-in':{sign_in:true,information:['network-information','help']},
       'information-only':{sign_in:false,information:['network-information','help']},
       'sign-in-only':{sign_in:true,information:[]},minimal:{sign_in:false,information:[]}}}},
 navigation:{schema:'devicecode.ui.primary-navigation/2',id:'jangala.primary',
   destinations:[
     {id:'overview',label:'nav.overview',icon:'house',route:'/overview'},
     {id:'help',label:'nav.help',icon:'help',route:'/help'},
   ],examples:{authenticated:['overview','help']}},
 theme:{schema:'devicecode.ui.theme/1',css_variables:{'--purple':'#513D8B','--shell-nav-height':'72px'}},
};
test('four entry compositions have no primary navigation before sign-in',()=>{
  validateShell(sample);
  assert.deepEqual(ENTRY_VARIANTS,['information-and-sign-in','information-only','sign-in-only','minimal']);
  for(const context of ENTRY_VARIANTS){
    assert.deepEqual(destinations(sample,context),[]);
    assert.equal(defaultDestination(sample,context,'overview'),null);
    assert.equal(headerActions(sample,context).includes('notification-entry'),false);
    assert.equal(headerActions(sample,context).includes('account-entry'),false);
  }
  assert.deepEqual(headerActions(sample,'information-only'),['language-entry']);
  assert.deepEqual(headerActions(sample,'minimal'),['language-entry']);
  assert.deepEqual(headerActions(sample,'information-and-sign-in'),['language-entry','sign-in-entry']);
  assert.deepEqual(headerActions(sample,'sign-in-only'),['language-entry','sign-in-entry']);
  assert.deepEqual(destinations(sample,'authenticated').map(x=>x.id),['overview','help']);
  assert.deepEqual(headerActions(sample,'authenticated'),['language-entry','notification-entry','account-entry']);
});
test('entry information and authentication are independently described',()=>{
  assert.deepEqual(entryDescription(sample,'information-only').information,['network-information','help']);
  assert.equal(entryDescription(sample,'information-only').sign_in,false);
  assert.equal(entryDescription(sample,'sign-in-only').sign_in,true);
  assert.deepEqual(entryDescription(sample,'sign-in-only').information,[]);
  assert.deepEqual(entryDescription(sample,'minimal').information,[]);
  const invalid=structuredClone(sample);
  invalid.shell.entry.navigation='bottom';
  assert.throws(()=>validateShell(invalid),/entry contract/);
  const noLogin=structuredClone(sample);
  noLogin.shell.entry.examples['information-only'].sign_in=true;
  assert.throws(()=>validateShell(noLogin),/Invalid entry example/);
});
test('language is accessible before authentication, profile and notifications only after',()=>{
  validateShell(sample);
  assert.deepEqual(sample.shell.header.actions,['language-entry','notification-entry','account-entry']);
  const missing=structuredClone(sample);
  missing.shell.entry.header.without_sign_in=[];
  assert.throws(()=>validateShell(missing),/Invalid unauthenticated entry contract/);
  const unknown=structuredClone(sample);
  unknown.shell.header.actions[0]='run-script';
  assert.throws(()=>validateShell(unknown),/Invalid authenticated header action/);
});
test('route selection applies to authenticated destinations only',()=>{
  assert.equal(defaultDestination(sample,'minimal','overview'),null);
  assert.equal(defaultDestination(sample,'authenticated','overview'),'overview');
  assert.equal(defaultDestination(sample,'authenticated','ghost'),'overview');
});
test('rejects unknown or duplicate items and arbitrary CSS',()=>{
  const bad=structuredClone(sample);bad.navigation.examples.authenticated=['overview','ghost'];
  assert.throws(()=>validateShell(bad),/Invalid authenticated destinations/);
  const theme=structuredClone(sample);theme.theme.css_variables['--purple']='red;position:fixed';
  assert.throws(()=>cssTheme(theme),/Unsafe theme token/);
});
test('English and French contain all shell labels',()=>{
  const en=JSON.parse(readFileSync(path.join(root,'model/locales/en-GB.json')));
  const fr=JSON.parse(readFileSync(path.join(root,'model/locales/fr.json')));
  for(const key of ['shell.primary_nav','shell.profile','shell.notifications','shell.manage_title',
      'shell.entry_example','nav.local_networks','nav.internet_connections','nav.help','nav.manage']) {
    assert(en[key],`missing en-GB ${key}`); assert(fr[key],`missing fr ${key}`);
  }
});
test('shell content is served from the runtime manifest endpoint',()=>{
  const app=readFileSync(path.join(root,'app/main.js'),'utf8');
  assert.match(app,/json\('\/api\/ui\/description'\)/);
  assert.doesNotMatch(app,/const\s+NAVIGATION\s*=/);
});


test('language changes round-trip between English and French', async()=>{
  const previous={fetch:globalThis.fetch,document:globalThis.document,localStorage:globalThis.localStorage};
  const data={
    'en-GB':JSON.parse(readFileSync(path.join(root,'model/locales/en-GB.json'))),
    fr:JSON.parse(readFileSync(path.join(root,'model/locales/fr.json'))),
  };
  const saved=[];
  const state={locale:{val:'en-GB'},messages:{val:data['en-GB']},toolkit:compiled.toolkit};
  globalThis.document={documentElement:{lang:'en-GB',dir:'ltr',style:{}}};
  globalThis.localStorage={setItem:(key,value)=>saved.push([key,value])};
  globalThis.fetch=async url=>{
    const match=String(url).match(/\/(en-GB|fr)\.json$/);
    assert.ok(match,`unexpected locale URL: ${url}`);
    return {ok:true,json:async()=>data[match[1]]};
  };
  try {
    await setLocale(state,'fr');
    assert.equal(state.locale.val,'fr');
    assert.equal(document.documentElement.lang,'fr');
    assert.equal(state.messages.val['nav.help'],data.fr['nav.help']);
    await setLocale(state,'en-GB');
    assert.equal(state.locale.val,'en-GB');
    assert.equal(document.documentElement.lang,'en-GB');
    assert.equal(state.messages.val['nav.help'],data['en-GB']['nav.help']);
    assert.deepEqual(saved,[['jangala-demo-locale','fr'],['jangala-demo-locale','en-GB']]);
  } finally {
    for (const [name,value] of Object.entries(previous)) {
      if (value === undefined) delete globalThis[name]; else globalThis[name]=value;
    }
  }
});

test('Lua writing contexts resolve the inline direction independently of typography',()=>{
  const writing=validateWritingContexts(compiled.toolkit.writing);
  assert.equal(writingContext(writing,'ar').direction,'rtl');
  assert.equal(writingContext(writing,'en-GB').direction,'ltr');
  assert.equal(writingContext(writing,'zh-Hans').writing_mode,'horizontal-tb');
  const invalid=structuredClone(writing);
  invalid.locales.ar.writing_mode='vertical-rl';
  assert.throws(()=>validateWritingContexts(invalid),/writing context/);
  const altered=structuredClone(writing);
  altered.locales.fr.direction='rtl';
  assert.throws(()=>validateWritingContexts(altered),/writing context/);
});

test('mobile navigation height does not depend on window height',()=>{
  const css=readFileSync(path.join(root,'app/styles.css'),'utf8');
  assert.doesNotMatch(css,/@media\s*\(\s*max-height\s*:/i);
  assert.match(css,/\.shell-bottom \.shell-nav-link\s*\{[^}]*min-height:var\(--shell-nav-height/);
  assert.match(css,/\.shell-root\.keyboard-open \.shell-bottom\s*\{display:none/);
});

test('translation updates are leaf bindings and preserve the Profile element',()=>{
  const shell=readFileSync(path.join(root,'app/shell.js'),'utf8');
  const main=readFileSync(path.join(root,'app/main.js'),'utf8');
  assert.match(shell,/span\(\{class:'shell-nav-label'\},localisedNode\(item.label\)\)/);
  assert.match(shell,/function languageEntry\(\)/);
  assert.match(shell,/label\(\{for:'shell-language'\},localisedNode\('ui.language'\)\)/);
  assert.match(shell,/availableHeaderActions\(manifest,context\)\.map/);
  assert.match(shell,/entry \? null : aside/);
  assert.match(shell,/entry \? null : div\(\{class:'shell-bottom'/);
  assert.match(shell,/shell-sign-in/);
  assert.match(main,/entryDescription\(manifest,context\)/);
  assert.match(main,/entryFocus\.val/);
  assert.ok(shell.indexOf('function languageEntry()') < shell.indexOf('function profile()'));
  const profile=shell.substring(shell.indexOf('function profile()'),shell.indexOf('function notificationEntry()'));
  assert.doesNotMatch(profile,/shell-language/);
  assert.match(main,/productName:\(\)=>/);
});

test('compiled Lua empty entry information is normalised without creating navigation',()=>{
  const encoded=structuredClone(sample);
  encoded.shell.entry.examples.minimal.information={};
  delete encoded.shell.entry.examples['sign-in-only'].information;
  validateShell(encoded);
  assert.deepEqual(entryDescription(encoded,'minimal').information,[]);
  assert.deepEqual(entryDescription(encoded,'sign-in-only').information,[]);
  assert.deepEqual(destinations(encoded,'minimal'),[]);
  const malformed=structuredClone(sample);
  malformed.shell.entry.examples.minimal.information={unexpected:'content'};
  assert.throws(()=>validateShell(malformed),/Invalid entry example/);
});

test('mobile shell keeps a bounded scroll container rather than clipping the page',()=>{
  const css=readFileSync(path.join(root,'app/styles.css'),'utf8');
  const mobile=css.match(/@media\(max-width:939px\)\{([\s\S]*?)\n\}/)?.[1];
  assert.ok(mobile,'narrow-layout rules exist');
  assert.match(mobile,/\.shell-layout\s*\{[^}]*display:flex;flex-direction:column;min-height:0;overflow:hidden;/);
  assert.match(mobile,/\.shell-content\s*\{[^}]*flex:1 1 auto;min-height:0;overflow-y:auto;/);
  assert.match(css,/\.shell-root\.shell-unauth \.shell-layout\s*\{display:flex;/);
});
