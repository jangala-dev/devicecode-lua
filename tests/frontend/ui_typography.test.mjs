import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {fileURLToPath} from 'node:url';
import path from 'node:path';
import {validateTypography,resolveTypography,messageLocale} from '../../src/services/ui/www-demo/app/ui-typography.js';
import {validateManifest,expandPreset,newDraft,applyDraft} from '../../src/services/ui/www-demo/app/bandwidth-model.js';
const root=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'../..');
const read=name=>readFileSync(path.join(root,name),'utf8');
const manifest=JSON.parse(read('tests/frontend/fixtures/compiled-shell.json'));
const t=manifest.toolkit.typography;

test('startup-compiled Lua profile drives script selection and fixed font stacks',()=>{
  assert.equal(validateTypography(t),t);
  for(const [locale,profile] of Object.entries({fr:'latin',sw:'latin','zh-Hans':'han',ar:'arabic'})){
    const result=resolveTypography(t,locale);
    assert.equal(result.profile,profile);
    assert.ok(result.css['--ui-typography-font-stack'].includes('sans-serif'));
  }
  assert.equal(resolveTypography(t,'xx').profile,'latin');
});

test('candidate Han typography is distinct from production baseline and role-specific',()=>{
  const baseline=resolveTypography(t,'zh-Hans',{mode:'baseline'}).css;
  const candidate=resolveTypography(t,'zh-Hans',{mode:'candidate'}).css;
  assert.equal(baseline['--ui-type-body-scale'],'1');
  assert.equal(candidate['--ui-type-body-scale'],'1.08');
  assert.equal(candidate['--ui-type-label-scale'],'1.05');
  assert.equal(candidate['--ui-type-heading-scale'],'1.03');
  assert.equal(resolveTypography(t,'en-GB',{mode:'candidate'}).css['--ui-type-body-scale'],'1');
  assert.notEqual(baseline['--ui-type-body-leading'],resolveTypography(t,'ar').css['--ui-type-body-leading']);
});

test('user enlargement is independent of script profile and cannot be silently reduced',()=>{
  const baseline=resolveTypography(t,'zh-Hans',{mode:'candidate',textSizePercent:100});
  const large=resolveTypography(t,'zh-Hans',{mode:'candidate',textSizePercent:200});
  assert.equal(baseline.css['--ui-type-body-scale'],large.css['--ui-type-body-scale']);
  assert.equal(large.css['--ui-text-size-scale'],'2');
  assert.throws(()=>resolveTypography(t,'zh-Hans',{textSizePercent:30}),/Unsupported text enlargement/);
  assert.throws(()=>resolveTypography(t,'zh-Hans',{mode:'custom'}),/Unsupported typography experiment/);
});

test('invalid script descriptors and remote font attempts are rejected',()=>{
  const remote=structuredClone(t);remote.profiles.han.font='url(https://example.com/font.woff2)';
  assert.throws(()=>validateTypography(remote),/Invalid typography font/);
  const oversized=structuredClone(t);oversized.candidate_size_percent.han.body=900;
  assert.throws(()=>validateTypography(oversized),/Invalid typography/);
  const extra=structuredClone(t);extra.profiles.han.roles.body.css='position:fixed';
  assert.throws(()=>validateTypography(extra),/Invalid typography/);
});

test('complete catalogues retain locale metadata and future English fallbacks are isolated',()=>{
  const key=t.workshop.sample_keys.fallback;
  const english=JSON.parse(read('src/services/ui/www-demo/model/locales/en-GB.json'));
  for(const locale of ['zh-Hans','ar','fr','sw']){
    const messages=JSON.parse(read(`src/services/ui/www-demo/model/locales/${locale}.json`));
    assert.deepEqual(Object.keys(messages).sort(),Object.keys(english).sort());
    assert.ok(messages[key]);
    assert.equal(messageLocale(locale,Object.keys(messages),key),locale);
    assert.equal(messageLocale(locale,Object.keys(messages),'future.ui.key'),'en-GB');
    assert.equal(messageLocale(locale,Object.keys(messages),t.workshop.sample_keys.body),locale);
  }
});

test('workshop uses a stable canonical draft when typography settings change',()=>{
  const bundle=validateManifest(manifest.network_bandwidth);
  const draft=newDraft(bundle,expandPreset(bundle,'normal-hd'));
  const snapshot=structuredClone(draft.policy);
  resolveTypography(t,'ar',{mode:'candidate',textSizePercent:200});
  resolveTypography(t,'zh-Hans',{mode:'baseline',textSizePercent:150});
  const next=applyDraft(bundle,draft,'set-locale',{value:'ar'});
  assert.deepEqual(next.policy,snapshot);
  assert.equal(next.dirty,false);
  const source=read('src/services/ui/www-demo/app/bandwidth-workshop.js');
  assert.match(source,/typographyMode=van\.state\('candidate'\)/);
  assert.match(source,/renderTypographyShowcase/);
  assert.match(source,/style:\(\)=>Object\.entries\(resolveTypography/);
  assert.match(source,/style:cssText\(toolkitTokens\)/);
  assert.doesNotMatch(source,/set-sustained-rate.*typographyMode/);
});

test('typography CSS applies independently to text roles and respects inline language',()=>{
  const css=read('src/services/ui/www-demo/app/styles.css');
  assert.match(css,/\[data-ui-text-role="body"\]/);
  assert.match(css,/--ui-type-body-scale/);
  assert.match(css,/--ui-text-size-scale/);
  assert.match(css,/:lang\(en-GB\)/);
  const shell=read('src/services/ui/www-demo/app/shell.js');
  assert.match(shell,/mode:'baseline'/);
  assert.match(shell,/resolveTypography/);
  const source=read('src/services/ui/www-demo/app/typography-showcase.js');
  assert.match(source,/messageLocale/);
  assert.match(source,/'data-ui-text-role'/);
});
