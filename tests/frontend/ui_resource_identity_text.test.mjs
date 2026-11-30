import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {configureChartCatalogue} from '../../src/services/ui/www-demo/app/chart-catalogue.js';
import {configureSourceCard,sourceCardTemplate} from '../../src/services/ui/www-demo/app/internet-source-card-catalogue.js';
import {projectInternetSources,projectSubscriptionLocation} from '../../src/services/ui/www-demo/app/internet-model.js';
import {sourceDisplayName,operatorDisplayName,subscriptionLocation} from '../../src/services/ui/www-demo/app/internet-resource-text.js';
const read=path=>JSON.parse(readFileSync(new URL(path,import.meta.url),'utf8'));
configureChartCatalogue(read('./fixtures/charts.json'));
configureSourceCard(read('./fixtures/internet-source-card.json'));
const namePolicy=sourceCardTemplate().naming;
const en=read('../../src/services/ui/www-demo/model/locales/en-GB.json');
const zh=read('../../src/services/ui/www-demo/model/locales/zh-Hans.json');
const ar=read('../../src/services/ui/www-demo/model/locales/ar.json');
const clinic=read('../../src/services/ui_mockup/scenarios/clinic-bandwidth.scenario.json');
function sources(){return projectInternetSources(clinic.resources,{atMs:0,simulated:true}).uplinks;}

test('Devicecode defaults translate, user-assigned identities and brands do not',()=>{
  const wired=sources().find(s=>s.media==='wired');
  const mobile=sources().find(s=>s.media==='cellular');
  assert.equal(sourceDisplayName(wired,zh,namePolicy),'以太网 WAN');
  assert.equal(sourceDisplayName(mobile,zh,namePolicy),'移动数据');
  assert.equal(operatorDisplayName(mobile,zh,namePolicy),'示例运营商 A');
  assert.equal(sourceDisplayName(wired,ar,namePolicy),ar['internet.default.ethernet_wan']);
  const custom={...wired,name:'Clinic WAN',nameOrigin:'user',nameToken:'ethernet_wan'};
  assert.equal(sourceDisplayName(custom,zh,namePolicy),'Clinic WAN');
  assert.equal(sourceDisplayName({...wired,nameToken:'arbitrary.js'},zh,namePolicy),'Ethernet WAN');
  assert.equal(wired.provider.name,'Starlink','the provider brand is unchanged');
  assert.equal(wired.access.type,'satellite','access class must differ from provider');
  const unlabelled={...mobile,connection:{...mobile.connection,operatorOrigin:null}};
  assert.equal(operatorDisplayName(unlabelled,zh,namePolicy),'Provider A');
});

test('structured SIM slot is formatted by language, not pieced together in English',()=>{
  const mobile=sources().find(s=>s.media==='cellular');
  assert.deepEqual(mobile.subscription.location,{kind:'physical-slot',index:1});
  assert.equal(subscriptionLocation(mobile,en,namePolicy),'SIM · Slot \u20681\u2069');
  assert.equal(subscriptionLocation(mobile,zh,namePolicy),'SIM 卡槽 \u20681\u2069');
  assert.match(subscriptionLocation(mobile,ar,namePolicy),/الفتحة/);
  assert.deepEqual(projectSubscriptionLocation({slot:'physical-3'}),{kind:'physical-slot',index:3});
  assert.equal(projectSubscriptionLocation({slot:'Slot 0'}),null);
  assert.equal(projectSubscriptionLocation({slot:'custom device label'}),null);
});

test('eSIM location preserves profile names; invalid locations are never guessed',()=>{
  const mobile=sources().find(s=>s.media==='cellular');
  const esim={...mobile,subscription:{...mobile.subscription,kind:'esim-profile',
    location:{kind:'esim-profile',profileName:'Field backup'}}};
  assert.equal(subscriptionLocation(esim,zh,namePolicy),'eSIM · \u2068Field backup\u2069');
  assert.equal(subscriptionLocation({...esim,subscription:{...esim.subscription,location:null}},zh,namePolicy),
    zh['internet.location.esim_unspecified']);
  assert.equal(projectSubscriptionLocation({location:{kind:'physical-slot',index:-2}}),null);
  assert.equal(projectSubscriptionLocation({location:{kind:'esim-profile',profile_name:'X'.repeat(81)}}),null);
  assert.deepEqual(projectSubscriptionLocation({location:{kind:'esim-profile',profile_name:'现场备用'}}),
    {kind:'esim-profile',profileName:'现场备用'});
});

test('Lua card configuration rejects unrecognised identity label mappings',async()=>{
  const {validateSourceCard}=await import('../../src/services/ui/www-demo/app/internet-source-card-catalogue.js');
  const bad=structuredClone(sourceCardTemplate());bad.naming.defaults.ethernet_wan='script:malicious';
  assert.throws(()=>validateSourceCard(bad),/Invalid source card/);
});
