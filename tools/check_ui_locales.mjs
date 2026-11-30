/** Deployment check: message keys, named parameters and CLDR plural categories. */
import {readFileSync} from 'node:fs';
import {validateCatalogues,supported} from '../src/services/ui/www-demo/app/i18n.js';
const load=locale=>JSON.parse(readFileSync(new URL(`../src/services/ui/www-demo/model/locales/${locale}.json`,import.meta.url),'utf8'));
const english=load('en-GB');
const catalogues=Object.fromEntries(supported.map(locale=>[locale,load(locale)]));
validateCatalogues(english,catalogues);
console.log(`Validated ${supported.length} catalogues; ${Object.keys(english).length} message keys each`);
