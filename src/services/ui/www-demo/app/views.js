import van from '../vendor/van-1.6.2.min.js';
import {
  atPath, networkItems, fieldDefinition, formatField,
} from './semantics.js';
import {t} from './i18n.js';
import {transition, focusHeading} from './transitions.js';
import {renderBandwidthEditor} from './bandwidth-editor.js';
import {canonicalIntent} from './bandwidth-session.js';

const {article, bdi, button, dd, div, dl, dt, fieldset, form, h2, h3, input, label,
  legend, li, option, p, section, select, small, span, strong, table, tbody,
  td, th, thead, tr, ul} = van.tags;

function title(text, major = false) {
  return major ? h2({tabindex: '-1', 'data-view-heading': '', class: 'section-title'}, text)
    : h3({class: 'panel-title'}, text);
}
function text(state,key){return t(state.messages,key);}
function messageNode(state,key,role='body'){
  return state.text?.message(key,{role})??(()=>text(state,key));
}
function value(state, def, val) {
  return formatField(val, def, state.messages.val, state.locale.val);
}
function translatedField(state, catalogue, type, path, resource) {
  const def = fieldDefinition(catalogue, type, path);
  return div({class: 'field-row'},
    dt(()=>text(state, def.label)),
    dd(bdi({dir:'auto'},()=>value(state, def, atPath(state.resourceGraph[state.selected.val], path)))));
}
// Only use the aggregate snapshot to determine structure on navigation.
// Reactive leaf facts use VanX below; otherwise a live telemetry projection
// replaces the whole network picker/editor and steals pointer interactions.
function selectedNetwork(state) { return state.resources.rawVal[state.selected.rawVal]; }
function currentName(state) { return state.resourceGraph[state.selected.val]?.identity?.name || state.selected.val; }
function changeStage(state, next) {
  transition(() => {state.stage.val = next; state.notice.val = '';});
  focusHeading();
}
function selectNetwork(state, key, focused) {
  transition(() => {state.choose(key); if (focused) state.stage.val = 'network';});
  focusHeading();
}

export function networkList(view, state, catalogue, {focused = false} = {}) {
  const items = networkItems(state.resources.rawVal);
  return section({class: 'network-list', 'aria-label':()=>text(state, view.title_key)},
    title(messageNode(state, view.title_key,'heading'), focused),
    ul({class: 'network-choices'}, ...items.map(network => {
      const healthDef = fieldDefinition(catalogue, 'local-network', 'state.health');
      return li(button({type: 'button', class: () => `network-choice ${network.key === state.selected.val ? 'selected' : ''}`,
        'aria-current': () => network.key === state.selected.val ? 'true' : 'false',
        onclick: () => selectNetwork(state, network.key, focused)},
        span({class: 'network-choice-main'},
          strong(bdi({dir:'auto'},()=>state.resourceGraph[network.key]?.identity?.name||network.identity.name)),
          small(()=>{
            const observation=state.resourceGraph[network.key]?.state;
            const health=value(state,healthDef,observation?.health);
            return state.detail.val==='essential'?health:
              `${health} · ${observation?.connected_clients ?? '—'} ${text(state, 'ui.device_count')}`;
          })),
        span({class: 'chevron', 'aria-hidden': 'true'}, '›')));
    })));
}

export function networkDetail(view, state, catalogue, {focused = false} = {}) {
  const network = selectedNetwork(state);
  if (!network) return p(messageNode(state,'ui.not_available'));
  const def = fieldDefinition(catalogue, 'local-network', 'state.health');
  return section({class: 'view-pane'},
    focused ? button({class: 'back-link', type: 'button', onclick: () => changeStage(state, 'picker')}, span({class:'ui-back-copy'},span({class:'ui-direction-arrow','aria-hidden':'true'},'‹'),' ',messageNode(state,'ui.back'))) : null,
    title(bdi({dir:'auto'},()=>currentName(state)), focused),
    div({class: 'panel-summary'},
      span({class:()=>{
        const health=state.resourceGraph[state.selected.val]?.state?.health;
        return `pill ${health==='healthy'||health==='available'?'pill-good':health==='unavailable'||health==='failed'?'pill-alert':'pill-neutral'}`;
      }},()=>value(state,def,state.resourceGraph[state.selected.val]?.state?.health)),
      p({class:'muted'}, messageNode(state,'resource.local_network.description'))),
    dl({class: 'key-values'}, ...view.fields.filter(f => {
      if (f === 'identity.name') return false;
      if (state.detail.val === 'essential') return f === 'state.health';
      if (state.detail.val === 'standard') return f !== 'state.attachments';
      return true;
    }).map(f => translatedField(state, catalogue, view.resource, f, network))),
    div(()=>state.permissions.val[state.selected.val]?.bandwidth_manage
      ? button({type:'button', class:'primary action', onclick: () => changeStage(state, 'editor')}, messageNode(state,'ui.edit_policy'))
      : p({class:'muted'}, messageNode(state,'demo.not_authorised'))));

}

export function bandwidthEditor(view, state, catalogue, {focused = false} = {}) {
  const resource = selectedNetwork(state);
  if (!resource) return p(messageNode(state,'ui.not_available'));
  const canWrite=()=>Boolean(state.permissions.val[state.selected.val]?.bandwidth_manage);
  const preview=van.state(null),submitting=van.state(false),notice=van.state('');
  const scope=`network-${String(state.selected.val).replace(/[^a-z0-9-]/gi,'-')}`;
  const draft=state.bandwidthDraft;
  if(!draft?.rawVal) return p(messageNode(state,'ui.bandwidth_editor_unavailable'));
  return section({class:'view-pane editor-pane shared-bandwidth-editor'},
    focused ? button({type:'button',class:'back-link',onclick:()=>changeStage(state,'network')},span({class:'ui-back-copy'},span({class:'ui-direction-arrow','aria-hidden':'true'},'‹'),' ',messageNode(state,'ui.back'))) : null,
    h2({tabindex:'-1','data-view-heading':''},messageNode(state,view.title_key,'heading')),
    renderBandwidthEditor({bundle:state.bandwidthBundle,toolkit:state.toolkit,
      draft,messages:state.messages,scope,
      writeAllowed:canWrite,related:state.bandwidthRelated||{}}),
    div({class:'form-actions'},
      button({type:'button',class:'quiet',onclick:()=>{preview.val=canonicalIntent(state.bandwidthBundle,draft.rawVal);notice.val='';}},
        messageNode(state,'ui.review_proposed_policy')),
      button({type:'button',class:'primary',disabled:()=>!canWrite()||submitting.val||!preview.val||
        JSON.stringify(preview.val)!==JSON.stringify(draft.val.policy),
        onclick:async()=>{
          if(!preview.rawVal||submitting.rawVal)return;
          submitting.val=true;
          try {
            await state.submitCanonical(state.selected.rawVal,canonicalIntent(state.bandwidthBundle,draft.rawVal));
            notice.val=text(state,'demo.intent_submitted');preview.val=null;
          } catch(err){notice.val=`${text(state,'demo.rejected')}: ${err.message}`;}
          finally{submitting.val=false;}
        }},messageNode(state,'demo.submit_intent'))),
    div({role:'status','aria-live':'polite'},()=>notice.val),
    p({class:'policy-phase',role:'status'},()=>{
      const r=state.resources.val[state.selected.val];
      return `${text(state,'demo.reconciliation')}: ${r?.state?.reconciliation||'—'}`;
    }));
}

function policyFacts(state, getData) {
  // Accept a getter instead of a snapshot. The individual values then update
  // without remounting their containing policy panels or interactive editor.
  const read=typeof getData==='function'?getData:()=>getData;
  const fields = [
    ['policy.download.sustained',data=>data?.download?.sustained_bps,' bit/s'],
    ['policy.download.peak',data=>data?.download?.peak_bps,' bit/s'],
    ['policy.upload.sustained',data=>data?.upload?.sustained_bps,' bit/s'],
    ['policy.upload.peak',data=>data?.upload?.peak_bps,' bit/s'],
  ];
  return dl({class:'key-values compact'}, ...fields.map(([key,val,unit]) => div({class:'field-row'},
    dt(()=>text(state,key)),dd(bdi({dir:'ltr'},()=>{
      const data=read(),current=val(data);
      return current==null?'—':new Intl.NumberFormat('en-GB').format(current)+unit;
    })))));
}

export function policyContext(view, state, catalogue, {focused = false} = {}) {
  const resource = selectedNetwork(state);
  return section({class:'context-pane'},
    title(messageNode(state, view.title_key,'heading'), focused),
    div({class:'context-status'},
      ...view.fields.filter(f => f.startsWith('state.')).map(f => translatedField(state, catalogue, view.resource, f, resource))),
    div({class:'policy-pair'},
      div({class:'policy-block'}, h3(messageNode(state,'ui.effective')),
        policyFacts(state,()=>atPath(state.resourceGraph[state.selected.val],'effective.bandwidth'))),
      div({class:'policy-block'}, h3(messageNode(state,'ui.applied')),
        policyFacts(state,()=>atPath(state.resourceGraph[state.selected.val],'applied.bandwidth')))));
}

export function policyComparison(view, state, catalogue) {
  const resource=selectedNetwork(state);
  if(!resource)return null;
  return section({class:'comparison-pane'},
    title(messageNode(state,view.title_key,'heading')),
    div({class:'workspace-compare-pair'},
      section(h3(messageNode(state,'ui.current')),
        policyFacts(state,()=>state.resourceGraph[state.selected.val]?.intent?.bandwidth)),
      section(h3(messageNode(state,'ui.proposed')),
        policyFacts(state,()=>state.bandwidthDraft?.val?.policy))));
}

export function statusTile(view, state, catalogue, resource) {
  const fields = view.fields;
  const def = fieldDefinition(catalogue, view.resource, 'state.health');
  const source=()=>state.resourceGraph[resource.key]||resource;
  const isWall = state.mode.val === 'monitor';
  return article({class:()=>`status-tile ${isWall ? 'large-tile' : ''} ${source()?.state?.health === 'healthy' ? 'good' : 'attention'}`,
    'aria-label':()=>`${source()?.identity?.name}: ${value(state, def, source()?.state?.health)}`},
    div({class:'tile-head'}, span({class:'tile-name'},bdi({dir:'auto'},()=>source()?.identity?.name)), span({class:'tile-symbol','aria-hidden':'true'}, '◉')),
    strong({class:'tile-status'},()=>value(state, def, source()?.state?.health)),
    fields.includes('state.connected_clients') ? div({class:'tile-count'},
      strong(()=>String(source()?.state?.connected_clients ?? '—')),
      span(messageNode(state,'ui.device_count','supporting'))) : null,
    fields.includes('state.internet_access') ? p({class:'tile-sub'},
      ()=>source()?.state?.internet_access === 'available' ? text(state,'ui.internet_working') : text(state,'ui.internet_unavailable')) : null);
}

export const viewRenderers = {
  collection: networkList,
  detail: networkDetail,
  editor: bandwidthEditor,
  context: policyContext,
  comparison: policyComparison,
  'status-tile': statusTile,
};

export function renderRegion(ui, region, state, catalogue, opts = {}) {
  const view = ui.views[region.view];
  const renderer = viewRenderers[view.kind];
  if (!renderer) throw Error(`Unsupported semantic view: ${view.kind}`);
  return renderer(view, state, catalogue, opts);
}
