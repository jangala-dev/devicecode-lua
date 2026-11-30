import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync,statSync} from 'node:fs';
import {createHash} from 'node:crypto';

const vendorRoot = '../../src/services/ui/www-demo/vendor/chartist-2.2.1/';
const file = name => new URL(`${vendorRoot}${name}`,import.meta.url);

test('Chartist 2.2.1 bundle is committed, importable and locally referenced', async () => {
  for (const name of ['index.js','index.css','LICENSE-MIT','LICENSE-WTFPL','README.md']) {
    assert.ok(statSync(file(name)).size > 0, `${name} is missing`);
  }
  const lib=await import(file('index.js').href);
  assert.equal(typeof lib.lineChart,'function');
  assert.equal(typeof lib.lineChartConfig,'function');
  const html=readFileSync(new URL('../../src/services/ui/www-demo/index.html',import.meta.url),'utf8');
  const component=readFileSync(new URL('../../src/services/ui/www-demo/app/bbx-chart.js',import.meta.url),'utf8');
  assert.match(html,/\/vendor\/chartist-2\.2\.1\/index\.css/);
  assert.match(component,/\.\.\/vendor\/chartist-2\.2\.1\/index\.js/);
  assert.doesNotMatch(html+component,/chartist-2\.2\.0|https?:\/\/.*chartist|chartist.*fallback/i);
});
