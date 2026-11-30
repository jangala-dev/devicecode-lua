import van from '../vendor/van-1.6.2.min.js';
import {assertModel, networkItems, selectComposition} from './semantics.js';
import * as live from './live.js';
import {createState} from './state.js';
import {negotiateLanguage, setLocale, t} from './i18n.js';
import {renderRegion} from './views.js';
import {transition, focusHeading} from './transitions.js';
import {renderAppShell} from './shell.js';
import {validateShell, defaultDestination, entryDescription, ENTRY_VARIANTS} from './shell-model.js';
import {renderWorkbench} from './workbench.js';
import {createLiveInternetPage} from './live-internet-page.js';
import {workbenchPath,destinationAt,workbenchPanel,uplinkPath,uplinkAt} from './router.js';
import {validateManifest,applyDraft} from './bandwidth-model.js';
import {routingDraft as copyRouting} from './internet-model.js';
import {routingDraftValid} from './internet-policy-view.js';
import {projectInternetSources} from './internet-model.js';
import {configureChartCatalogue} from './chart-catalogue.js';
import {configureSourceCard} from './internet-source-card-catalogue.js';
import {clearChartInstances} from './bbx-chart.js';
import {createTextContext} from './ui-text.js';

const {a, button, details, div, form, h1, h2, input, label, nav, option, p, section, select, small,
  span, strong, summary} = van.tags;

async function json(url) {
  const response = await fetch(url, {cache:'no-store'});
  if (!response.ok) throw Error(`Model unavailable: ${url} (${response.status})`);
  return response.json();
}
// The shell manifest is validated and compiled by Lua at Devicecode UI startup.
// It is not a static copy maintained independently in browser source.
const [catalogue,ui,manifest] = await Promise.all([
  json('/model/resources.json'),json('/model/bandwidth.ui.json'),json('/api/ui/description'),
]);
validateShell(manifest);
configureChartCatalogue(manifest.charts);
configureSourceCard(manifest.internet_source_card);
assertModel(catalogue,ui,{});

const state=createState();
function receiveProjection(data){
  // A new virtual Product scenario is not continuity of the previous history.
  const previous=state.simulation.rawVal?.scenario_name;
  if(previous&&previous!==data.scenario_name)clearChartInstances();
  state.receive(data);
}
const renderer=van.state('auto');
const presenting=van.state(false);
const selectedRoute=van.state(uplinkAt(location.pathname)?'internet':destinationAt(manifest,location.pathname));
const selectedUplink=van.state(uplinkAt(location.pathname));
const workbench=van.state(workbenchPanel(location.pathname));
const previewContext=van.state('information-and-sign-in');
const entryFocus=van.state(false);
const detail=state.detail;
state.bandwidthBundle=validateManifest(manifest.network_bandwidth);
state.toolkit=manifest.toolkit;
state.text=createTextContext(state);
// Language is a presentation choice, never a policy edit. Keep the native
// bandwidth controls mounted and update only their displayed number locale.
van.derive(()=>{
  const language=state.locale.val,draft=state.bandwidthDraft.val;
  if(draft&&draft.view.locale!==language)
    state.bandwidthDraft.val=applyDraft(state.bandwidthBundle,draft,'set-locale',{value:language});
});
state.bandwidthRelated={eligibleUpstreams:[]};
let stopStream=null;
let activeProductPage=null;
function disposeProductPage(){activeProductPage?.dispose();activeProductPage=null;}

const stored=(()=>{try{return localStorage.getItem('jangala-demo-locale');}catch(_){return null;}})();
await setLocale(state,stored||negotiateLanguage(navigator.languages||[navigator.language]),{persist:false});
function tt(key){return t(state.messages.val,key);}
function responsiveSpace(){return window.matchMedia(`(min-width: ${manifest.shell.breakpoint_px}px)`).matches?'wide':'narrow';}
function currentContext(){
  return workbench.val ? 'development' :
    state.connection.val==='connected'||state.connection.val==='reconnecting' ? 'authenticated' :
    state.connection.val==='loading' ? 'minimal' : 'information-and-sign-in';
}
// Reconnection and telemetry can update state without changing the structural
// shell. Only a genuine context transition may replace the outer frame.
const shellContext=van.derive(currentContext);
function selection(context){return defaultDestination(manifest,context,selectedRoute.val);}
function navigate(id){
  transition(()=>{
    workbench.val=null;
    selectedUplink.val=null;
    selectedRoute.val=id;
    const dest=manifest.navigation.destinations.find(item=>item.id===id);
    if(dest) history.pushState({route:id},'',dest.route);
  });
  if(state.connection.rawVal==='loading'||state.connection.rawVal==='unavailable')startLive().catch(err=>{state.connection.val=err.status===401||err.status===403?'unauthorised':'unavailable';state.requestError.val=err.message;});
  focusHeading();
}
window.addEventListener('popstate',()=>{
  workbench.val=workbenchPanel(location.pathname);
  selectedUplink.val=uplinkAt(location.pathname);
  selectedRoute.val=selectedUplink.val?'internet':destinationAt(manifest,location.pathname);
  if(!workbench.rawVal && state.connection.rawVal==='loading')startLive().catch(()=>{state.connection.val='unavailable';});
});
function openUplink(id){
  // A policy is a shared resource. An uplink must exist in the authorised view.
  if(id!=='policy'&&!state.resources.rawVal[`internet-connection/${id}`])return;
  transition(()=>{
    workbench.val=null;selectedRoute.val='internet';selectedUplink.val=id;
    history.pushState({uplink:id},'',uplinkPath(id));
  });
  focusHeading();
}
function closeUplink(){
  transition(()=>{selectedUplink.val=null;history.pushState({route:'internet'},'','/internet');});
  focusHeading();
}
function editRouting(next){
  const current=state.routingDraft.rawVal;
  if(!current)return;
  state.routingDraft.val={...current,routing:copyRouting(next),dirty:true};
  state.routingError.val='';
}
function discardRouting(){state.resetRouting(state.resources.rawVal,state.revisions.rawVal);}
async function applyRouting(next){
  const current=state.routingDraft.rawVal;
  if(!current||!current.dirty||state.routingBusy.rawVal)return;
  const m=projectInternetSources(state.resources.rawVal,{selectedUplink:state.simulation.rawVal?.selected_uplink});
  if(!routingDraftValid(next,m)){state.routingError.val=tt('routing.policy_invalid');return;}
  if(state.revisions.rawVal['internet-routing-policy/default']!==current.revision){
    state.routingError.val=tt('routing.policy_changed');return;
  }
  state.routingBusy.val=true;state.routingError.val='';
  try{
    const response=await live.submitRouting(current.revision,copyRouting(next));
    state.routingDraft.val={...current,dirty:false};
    receiveProjection(live.checkProjection(response.snapshot));
    state.resetRouting(state.resources.rawVal,state.revisions.rawVal);
    state.routingNotice.val=tt('routing.intent_queued');
  }catch(err){state.routingError.val=err.message;}
  finally{state.routingBusy.val=false;}
}
function openWorkbench(panel){
  workbench.val=panel;
  history.pushState({workbench:panel},'',workbenchPath(panel));
  focusHeading();
}
function updateSpace(){if(renderer.rawVal==='auto')state.space.val=responsiveSpace();}
state.space.val=responsiveSpace();
window.addEventListener('resize',updateSpace);
// On-screen keyboards must not obscure focused inputs behind the footer.
const viewport=window.visualViewport;
viewport?.addEventListener('resize',()=>{
  document.querySelector('.shell-root')?.classList.toggle('keyboard-open',
    window.innerHeight - viewport.height > 150);
});
window.addEventListener('keydown',e=>{if(e.key==='Escape'&&presenting.val)presenting.val=false;});
window.addEventListener('fullscreenchange',()=>{if(!document.fullscreenElement)presenting.val=false;});

function applyRenderer(value){
  transition(()=>{
    renderer.val=value;presenting.val=false;
    state.mode.val=value==='wallboard'?'monitor':'manage';
    state.space.val=value==='phone'?'narrow':value==='laptop'?'wide':value==='wallboard'?'wallboard':responsiveSpace();
    if(state.space.val==='narrow')state.stage.val='picker';
  });focusHeading();
}

async function startLive(){
  const data=live.checkProjection(await live.snapshot());
  receiveProjection(data);
  if(stopStream)stopStream();
  stopStream=live.liveStream({
    onSnapshot:data=>receiveProjection(data),
    onLost:err=>{state.connection.val='reconnecting';state.requestError.val=err.message;},
    onDenied:()=>{disposeProductPage();clearChartInstances();state.clearPrivate();state.connection.val='unauthorised';state.requestError.val=tt('demo.session_expired');selectedRoute.val=null;entryFocus.val=false;},
  });
  if(!workbench.rawVal && !selectedRoute.rawVal)selectedRoute.val='overview';
}
async function sendControl(payload){
  try{const data=live.checkProjection(await live.control(payload));receiveProjection(data);state.requestError.val='';}
  catch(err){state.requestError.val=err.message;}
}
state.submitCanonical=async(resource,policy)=>{
  const response=await live.submitCanonical(resource,state.revisions.rawVal[resource],policy);
  receiveProjection(live.checkProjection(response.snapshot));
  state.resetBandwidth(state.resources.rawVal[resource]);
  return response;
};
async function logout(){
  if(stopStream)stopStream();
  disposeProductPage();clearChartInstances();await live.logout();state.clearPrivate();state.connection.val='unauthorised';
  state.requestError.val='';selectedRoute.val=null;entryFocus.val=false;
}
function loginForm(){
  if(workbench.val)return section({class:'shell-entry-example'},
    p({class:'shell-preview-note'},tt('shell.preview_auth_only')),
    form({onsubmit:e=>e.preventDefault()},
      label({for:'preview-password'},tt('demo.password')),
      input({id:'preview-password',type:'password',autoComplete:'off',disabled:true}),
      button({type:'submit',class:'primary',disabled:true},tt('demo.login'))));
  return form({onsubmit:async e=>{
    e.preventDefault();const field=e.target.elements.namedItem('password');
    try{await live.login(field.value);field.value='';await startLive();entryFocus.val=false;state.requestError.val='';}
    catch(err){state.requestError.val=err.message;}
  }},
    label({for:'demo-password'},tt('demo.password')),
    input({id:'demo-password',name:'password',type:'password',required:true,autoComplete:'current-password',minLength:12}),
    button({type:'submit',class:'primary'},tt('demo.login')),
    p({class:'muted smaller'},tt('demo.password_help')),
    div({role:'alert','aria-live':'polite'},()=>state.requestError.val));
}
// Entry is ONE document, without primary navigation. The synthetic workshop
// variants do not identify ingress or confer access to privileged resources.
function entryPage(context){
  const description=entryDescription(manifest,context);
  const signingIn=description.sign_in && (context==='sign-in-only' || entryFocus.val);
  if(signingIn)return section({class:'shell-entry shell-entry-sign-in'},
    h1({tabindex:'-1','data-view-heading':''},tt('shell.manage_title')),
    section({class:'entry-panel'},
      p(tt('shell.manage_explain')),loginForm(),
      description.information.length ? button({type:'button',class:'quiet shell-back-to-information',
        onclick:()=>{entryFocus.val=false;focusHeading();}},tt('shell.back_to_information')) : null));
  if(!description.information.length)return section({class:'shell-entry shell-entry-minimal','aria-label':tt('shell.empty_title')});
  return section({class:'shell-entry shell-entry-information'},
    h1({tabindex:'-1','data-view-heading':''},tt('nav.network_information')),
    ...description.information.map(part=>{
      if(part==='network-information')return section({class:'entry-panel'},
        h2(tt('shell.network_heading')),
        p(tt('shell.network_example')));
      if(part==='help')return section({class:'entry-panel'},
        h2(tt('shell.help_title')),
        p(tt('shell.help_text')),
        p({class:'muted smaller'},tt('shell.help_demo_notice')));
      throw Error(`Unknown entry section: ${part}`);
    }),
    p({class:'shell-preview-note'},tt('shell.preview_notice')));
}
function signedInPage(id){
  // Language and telemetry update text/measurements inside the mounted page;
  // only route, detail and authority changes create a different page.
  disposeProductPage();
  if(id==='overview'||id==='internet'){
    const page=createLiveInternetPage({state,overview:id==='overview',
      focus:id==='internet'?selectedUplink.val:null,
      onSelect:openUplink,onBack:closeUplink,onManage:id==='overview'?()=>navigate('internet'):()=>openUplink('policy'),
      onPolicyChange:editRouting,onApplyPolicy:applyRouting,onDiscardPolicy:discardRouting,
      detail:state.detail.val});
    activeProductPage=page;
    return page.node;
  }
  if(id==='local-networks')return renderMain();
  if(id==='help')return section({class:'shell-entry'},
    h1({tabindex:'-1','data-view-heading':''},tt('shell.help_title')),
    section({class:'entry-panel'},p(tt('shell.help_text')),
      p({class:'muted smaller'},tt('shell.help_demo_notice'))));
  return section({class:'shell-entry'},
    h1({tabindex:'-1','data-view-heading':''},tt(manifest.navigation.destinations.find(d=>d.id===id)?.label||'shell.empty_title')),
    p({class:'shell-placeholder'},tt('shell.not_implemented')));
}
function modeButtons(){return div({class:'mode-controls',role:'group','aria-label':tt('demo.layout')},
  ...['auto','phone','laptop','wallboard'].map(key=>
    button({type:'button',class:()=>`mode-option ${renderer.val===key?'active':''}`,
      'aria-pressed':()=>String(renderer.val===key),onclick:()=>applyRenderer(key)},tt('demo.mode.'+key))));}
function scenarioConsole(){return section({class:'scenario-console','aria-label':tt('demo.console')},
  div({class:'console-title'},strong(tt('demo.console')),small(tt('demo.dev_only'))),
  div({class:'console-grid'},
    label(tt('demo.scenario'),select({onchange:e=>sendControl({action:'scenario',name:e.target.value})},
      ...['clinic-bandwidth','authority-guards','public-offline','internet-sources']
      .map(id=>option({value:id,selected:()=>state.simulation.val?.scenario_name===id},tt('demo.scenario.'+id))))),
    label(tt('demo.actor'),select({onchange:e=>sendControl({action:'actor',actor:e.target.value}),
      value:()=>state.simulation.val?.actor||''},
      ...(state.simulation.rawVal?.actors||[]).map(id=>option({value:id},id)))),
    label(tt('demo.fault'),select({id:'fault-resource'},
      ...Object.keys(state.resources.rawVal).filter(k=>k.startsWith('internet-connection/'))
        .map(k=>option({value:k},state.resources.rawVal[k].identity?.name||k)))),
    div({class:'console-actions'},
      ...[['pause','demo.pause'],['play','demo.play'],['step','demo.step'],['reset','demo.reset']].map(([action,key])=>
        button({type:'button',class:'quiet',onclick:()=>sendControl(action==='step'?{action,ms:1000}:{action})},tt(key))),
      button({type:'button',class:'quiet',onclick:()=>{
        const resource=document.getElementById('fault-resource')?.value;
        if(resource)sendControl({action:'inject',resource,status:'unavailable'});
      }},tt('demo.inject_failure')))),
  div({role:'alert','aria-live':'polite'},()=>state.requestError.val));}
function devTools(){
  // Only changes to the available scenario controls reconstruct this panel.
  // Ordinary measurement snapshots must not close it mid-interaction.
  state.scenarioStructure.val;
  return details({class:'shell-dev-panel'},
  summary(tt('shell.development_tools')),
  p({class:'shell-preview-note'},tt('shell.dev_warning')),
  button({type:'button',class:'quiet bw-workshop-launch',onclick:()=>openWorkbench('bandwidth')},tt('bandwidth.workshop.open')),
  div({class:'shell-workshop-controls'},
    workbench.val ? label(tt('shell.entry_example'),select({value:previewContext.val,onchange:e=>{
      previewContext.val=e.target.value;selectedRoute.val=null;entryFocus.val=false;
    }},...ENTRY_VARIANTS.map(id=>option({value:id},tt(`shell.example.${id}`))))) : null,
    modeButtons()),
  state.connection.val==='connected'&&!workbench.val ? scenarioConsole() : null);
}
function regionOf(comp,name){
  const region=comp.regions.find(r=>r.id===name);
  if(!region)throw Error(`${comp.id}: absent region ${name}`);
  return region;
}
function renderMain() {
  // Treat resource identity and scenario replacement as structural, not live
  // measurement changes. Reactive field bindings in views.js use VanX.
  state.networkStructure.val;
  state.selected.val;
  state.detail.val;
  const mode = state.mode.val;
  const space = state.space.val;
  const surface = 'management'; // v1 renderer never claims server-verified ingress
  const comp = selectComposition(ui, {mode, space, surface});
  const layout = comp.navigation;
  if (layout === 'wallboard') {
    const region = comp.regions[0];
    return section({class:'wallboard', 'aria-label':()=>tt('ui.wallboard')},
      div({class:'wallboard-heading'},
        h2({tabindex:'-1','data-view-heading':''}, state.text.message('ui.networks',{role:'heading'})),
        button({type:'button', class:'present-control', onclick: () => {
          if (presenting.val) {
            presenting.val = false;
            if (document.fullscreenElement) document.exitFullscreen?.().catch(()=>{});
          } else {
            presenting.val = true;
            document.documentElement.requestFullscreen?.().catch(()=>{});
          }
        }}, () => presenting.val ? tt('ui.exit_presentation') : tt('ui.present'))),
      div({class:'tile-grid'}, ...networkItems(state.resources.rawVal)
        .map(network => renderRegion(ui, region, state, catalogue, network))));
  }
  if (layout === 'focus-stack') {
    const stages = ['picker','network','editor'];
    const step = state.stage.val;
    const region = regionOf(comp, step);
    return div({class:'focus-canvas'},
      nav({class:'crumbs', 'aria-label':()=>tt('ui.task_progress')},
        ...stages.map((s,i) => button({type:'button',class:`step-pill ${s===step?'here':''}`,
          disabled:i>stages.indexOf(step), onclick:()=> {transition(() => state.stage.val=s);focusHeading();}},
          ()=>`${i+1} · ${s === 'picker' ? tt('ui.choose_network') : s === 'network' ? tt('network.details') : tt('ui.editor')}`))),
      div({class:step === 'editor' ? 'mobile-pane mobile-pane--editor' : 'mobile-pane'},
        renderRegion(ui,region,state,catalogue,{focused:true}),
        step === 'editor' ? section({class:'context-reveal'},
          button({type:'button',class:'quiet context-reveal-toggle',
            'aria-expanded':()=>String(state.showContext.val),
            'aria-controls':'focused-policy-context',
            onclick:()=>{state.showContext.val=!state.showContext.rawVal;}},
            ()=>tt(state.showContext.val?'ui.hide_context':'ui.show_context')),
          div({id:'focused-policy-context',
            class:()=>`context-reveal-content${state.showContext.val?' is-open':''}`},
            renderRegion(ui,regionOf(comp,'context'),state,catalogue,{focused:false}))) : null),
      );
  }
  if (layout === 'persistent-context') {
    return div({class:'workspace'},
      section({class:'workspace-title'},
        h2({tabindex:'-1', 'data-view-heading':''},
          () => `${state.resources.val[state.selected.val]?.identity?.name || ''} · ${tt('ui.editor')}`)),
      div({class:'workspace-columns'},
        div({class:'pane list-pane'}, renderRegion(ui,regionOf(comp,'network-picker'),state,catalogue)),
        div({class:'pane main-pane'}, renderRegion(ui,regionOf(comp,'editor'),state,catalogue)),
        div({class:'pane side-pane'},renderRegion(ui,regionOf(comp,'context'),state,catalogue))),
      div({class:'workspace-compare'}, renderRegion(ui,regionOf(comp,'comparison'),state,catalogue)),
      section({class:'simulation-status'},
        span(() => `${tt('demo.reconciliation')}: ${state.resources.val[state.selected.val]?.state?.reconciliation||'—'}`),
        span(() => `${tt('demo.virtual_time')}: ${(state.simulation.val?.scenario_at_ms??state.simulation.val?.at_ms??0)} ms`)));

  }
  return p(state.text.message('ui.composition_unknown'));
}


const root=document.getElementById('app');
root.replaceChildren();
van.add(root,()=>{
  // The workbench is a route in the same shell; it does not claim a Product session.
  // A workshop preview is a client-side visual fixture; it never supplies
  // session, Grants, ingress or privileged Product resources.
  const context=shellContext.val;
  return renderAppShell({
    manifest,context,route:{get val(){return workbench.val?'workbench':selection(shellContext.val);}},
    onRoute:next=>navigate(next),state,
    language:state.locale,detail:state.detail,
    onLanguage:locale=>setLocale(state,locale).catch(console.error),
    onDetail:value=>{state.detail.val=value;},
    onLogout:logout,
    onSignIn:()=>{entryFocus.val=true;focusHeading();},
    presenting,
    translate:tt,
    productName:()=>context==='development'?tt('demo.workbench_product'):context==='authenticated'?'Big Box · Devicecode':tt('shell.product'),
    mainContent:()=>context==='development' ? renderWorkbench({manifest,state,panel:workbench.val,onPanel:openWorkbench,onExit:()=>navigate('local-networks')}) :
      context==='authenticated' ? signedInPage(selection(shellContext.val)) : entryPage(context),
    devTools:context==='authenticated' ? ()=>devTools() : null,
  });
});
if(!workbench.rawVal){
  try{await startLive();}catch(err){
    state.connection.val=err.status===401||err.status===403?'unauthorised':'unavailable';
    state.requestError.val=err.status===401||err.status===403?'':err.message;
  }
}
