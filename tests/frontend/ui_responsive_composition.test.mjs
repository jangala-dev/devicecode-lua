import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {fileURLToPath} from 'node:url';
import path from 'node:path';

const root=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'../..');
const read=p=>readFileSync(path.join(root,p),'utf8');
const css=read('src/services/ui/www-demo/app/styles.css');
const main=read('src/services/ui/www-demo/app/main.js');
const workshop=read('src/services/ui/www-demo/app/bandwidth-workshop.js');

// These are source-level regression checks for layout intent. They complement,
// but do not replace, real pointer/keyboard and viewport browser tests.
test('focused task fills its containing region without a phone-sized width cap',()=>{
  assert.match(css,/\.focus-canvas\s*\{[^}]*width:100%[^}]*container:focus-canvas\s*\/\s*inline-size/);
  assert.doesNotMatch(css,/\.focus-canvas\s*\{[^}]*max-width/);
  assert.match(main,/class:'focus-canvas'/);
  assert.match(css,/\.crumbs\s*\{[^}]*flex-wrap:wrap/);
});
test('focus editor places real policy context alongside it when the container permits',()=>{
  assert.match(css,/@container\s+focus-canvas\s*\(min-width:1050px\)/);
  assert.match(css,/\.mobile-pane--editor\s*\{[^}]*grid-template-columns:minmax\(0,1\.85fr\)\s+minmax\(270px,\.75fr\)/);
  assert.match(css,/\.context-reveal-content,\.context-reveal-content\.is-open\s*\{display:block/);
  assert.match(main,/state\.showContext\.val=!state\.showContext\.rawVal/);
  assert.match(main,/'aria-expanded':\(\)=>String\(state\.showContext\.val\)/);
  assert.match(main,/'aria-controls':'focused-policy-context'/);
  assert.match(main,/renderRegion\(ui,regionOf\(comp,'context'\),state,catalogue/);
});
test('desktop workspace columns follow their container width, not the viewport',()=>{
  assert.match(css,/\.workspace\s*\{container:workspace-content\s*\/\s*inline-size/);
  assert.match(css,/@container\s+workspace-content\s*\(max-width:1100px\)/);
  assert.match(css,/@container\s+workspace-content\s*\(max-width:720px\)/);
  assert.match(css,/@supports not \(container-type: inline-size\)/);
});
test('workshop interaction mode and preview width have independent controls',()=>{
  assert.match(workshop,/const device=van\.state\('laptop'\)/);
  assert.match(workshop,/const previewWidth=van\.state\('auto'\)/);
  assert.match(workshop,/max-width:\$\{widths\[previewWidth\.val\]/);
  assert.match(css,/\.bw-workshop-preview\.bw-preview-phone\{grid-template-columns:minmax\(0,1fr\);width:100%;\}/);
  assert.doesNotMatch(css,/\.bw-workshop-preview\.bw-preview-phone\{[^}]*max-width/);
  assert.match(css,/\.bw-presets-compact \.bw-presets-grid\{grid-template-columns:repeat\(auto-fit/);
  assert.match(css,/\.ui-responsive-grid\{display:grid/);
});

test('collection scrollers are bounded and pass vertical gestures to the main shell',()=>{
  assert.match(css,/\.shell-layout\s*\{[^}]*grid-template-rows:minmax\(0,1fr\)/);
  assert.match(css,/\.ui-card-collection-shell\{[^}]*grid-template-columns:minmax\(0,1fr\)/);
  assert.match(css,/\.ui-card-collection\[data-ui-collection-layout="horizontal-scroll"\]\{[^}]*overflow-x:auto;overflow-y:hidden;overscroll-behavior-x:contain;overscroll-behavior-y:auto/);
  assert.match(css,/\.ui-collection-table-scroll\{[^}]*overflow-x:auto;overflow-y:hidden;overscroll-behavior-x:contain;overscroll-behavior-y:auto/);
});
