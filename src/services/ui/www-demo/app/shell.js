/** Stable frame for both unauthenticated and authenticated compositions.
 *  Descriptions contain identities, semantics and tokens; renderers own DOM.
 */
import van from '../vendor/van-1.6.2.min.js';
import {destinations, headerActions as availableHeaderActions, cssTheme} from './shell-model.js';
import {validateToolkit} from './ui-layout.js';
import {resolveTypography} from './ui-typography.js';
import {sourceLocale,sourceDirection} from './i18n.js';
const {a, aside, bdi, button, details, div, header, label, li, main, nav, option, p, section,
  select, small, span, strong, summary, ul} = van.tags;

const ICONS = {
  house: ['M3 10 12 3l9 7', 'M5 9v12h14V9', 'M9 21v-7h6v7'],
  wifi: ['M2 8.8a15 15 0 0 1 20 0','M5.5 12.8a10 10 0 0 1 13 0', 'M9 16.7a5 5 0 0 1 6 0','M12 20h.01'],
  globe:['M12 2a10 10 0 1 0 0 20 10 10 0 0 0 0-20','M2 12h20','M12 2a15 15 0 0 1 0 20','M12 2a15 15 0 0 0 0 20'],
  languages:['M2 5h12','M7 2v3','M5 8l6 6','M4 14l6-6 2-3','M22 22l-5-10-5 10','M14 18h6'],
  server:['M4 3h16v7H4z','M4 14h16v7H4z','M8 6.5h.01','M8 17.5h.01'],
  help:['M9.1 9a3 3 0 0 1 5.7 1.1c-.5 1.7-2.8 2.1-2.8 4','M12 17h.01','M12 2a10 10 0 1 0 0 20 10 10 0 0 0 0-20'],
  lock:['M5 11h14v10H5z','M8 11V7a4 4 0 0 1 8 0v4'],
  bell:['M18 8a6 6 0 0 0-12 0c0 7-3 7-3 9h18c0-2-3-2-3-9','M10 21h4'],
  user:['M12 12a4 4 0 1 0 0-8 4 4 0 0 0 0 8','M5 20a7 7 0 0 1 14 0','M12 2a10 10 0 1 0 0 20 10 10 0 0 0 0-20'],
};
const svg=van.tags('http://www.w3.org/2000/svg');
function iconNode(name) {
  return svg.svg({viewBox:'0 0 24 24',width:'24',height:'24',fill:'none',stroke:'currentColor',
    'stroke-width':'1.8','stroke-linecap':'round','stroke-linejoin':'round','aria-hidden':'true'},
    ...(ICONS[name] || ICONS.help).map(d=>svg.path({d})));
}
const fallback = key => key;

export function renderAppShell({manifest, context, route, onRoute, state, language, detail,
  onLanguage, onDetail, onLogout, onSignIn, mainContent, devTools, presenting, translate=fallback, productName='Big Box'}) {
  const entry = context !== 'authenticated' && context !== 'development';
  const navItems = destinations(manifest, context);
  // An authenticated shell persists during a transient WebSocket reconnect.
  // Connectivity belongs to its leaf indicators, not the shell's identity.
  const connected = context==='authenticated';
  const noticeOpen = van.state(false);
  const rootStyle={...cssTheme(manifest),...validateToolkit(manifest.toolkit)};
  rootStyle['--shell-nav-count'] = String(navItems.length);
  const isMonitor = state.mode.val === 'monitor' && connected;
  // Keep translations inside leaf bindings. Reading translation state while
  // constructing the shell would remount the whole frame and close Profile.
  const localised = key => () => translate(key);
  // A fallback passage is a distinct LTR language run, even on an RTL page.
  // The wrapper remains mounted while the locale changes.
  const localisedNode = key => state.text?.message(key,{role:'label'})??bdi({
    lang:()=>sourceLocale(state.messages?.val,key,language.val),
    dir:()=>sourceDirection(state.messages?.val,key,language.val),
    class:()=>sourceLocale(state.messages?.val,key,language.val)==='en-GB'&&language.val!=='en-GB'
      ?'ui-localised-text is-fallback':'ui-localised-text',
  },localised(key));
  function links(kind) {
    return nav({class:`shell-navigation ${kind}`,'aria-label':localised('shell.primary_nav')},
      ul(...navItems.map(item => li(
        a({href:item.route,
          class:() => `shell-nav-link ${route.val === item.id ? 'active' : ''}`,
          'aria-current':() => route.val === item.id ? 'page' : null,
          onclick:e=>{e.preventDefault();onRoute(item.id);}},
          span({class:'shell-nav-icon','aria-hidden':'true'},iconNode(item.icon)),
          span({class:'shell-nav-label'},localisedNode(item.label)))))));
  }
  // Open only one header menu at a time, without remounting the shell.
  function onMenuToggle(event) {
    const menu=event.currentTarget;
    if (!menu.open) return;
    noticeOpen.val=false;
    for (const other of menu.parentElement.querySelectorAll('details[open]')) {
      if (other!==menu) other.open=false;
    }
  }
  function languageEntry() {
    return details({class:'shell-header-menu shell-language',ontoggle:onMenuToggle},
      summary({'aria-label':localised('ui.language'),title:localised('ui.language')},
        iconNode('languages'),
        span({class:'visually-hidden'},localisedNode('ui.language'))),
      div({class:'shell-header-panel'},
        label({for:'shell-language'},localisedNode('ui.language')),
        select({class:'ui-native-select',id:'shell-language',value:()=>language.val,onchange:e=>onLanguage(e.target.value)},
          option({value:'en-GB'},'English'),option({value:'fr'},'Français'),option({value:'sw'},'Kiswahili'),option({value:'ar'},'العربية'),option({value:'zh-Hans'},'简体中文'))));
  }
  function profile() {
    return details({class:'shell-header-menu shell-profile',ontoggle:onMenuToggle},
      summary({'aria-label':localised('shell.profile')},
        iconNode('user'),
        span({class:'visually-hidden'},localisedNode('shell.profile'))),
      div({class:'shell-header-panel shell-profile-panel'},
        strong(localisedNode(connected ? 'shell.demo_account' : 'shell.preferences')),
        label({for:'shell-detail'},localisedNode('ui.detail_label')),
        select({class:'ui-native-select',id:'shell-detail',value:()=>detail.val,onchange:e=>onDetail(e.target.value)},
          option({value:'essential'},localised('ui.essential')),
          option({value:'standard'},localised('ui.standard')),
          option({value:'detailed'},localised('ui.detailed'))),
        connected ? button({class:'quiet',type:'button',onclick:onLogout},localised('demo.logout')) : null));
  }
  function signInEntry() {
    return button({type:'button',class:'shell-sign-in',onclick:onSignIn},
      localised('demo.login'));
  }
  function notificationEntry() {
    return button({type:'button',class:'shell-icon-button',
      'aria-label':localised('shell.notifications'),
      'aria-expanded':()=>String(noticeOpen.val),
      onclick:event=>{
        for(const menu of event.currentTarget.parentElement.querySelectorAll('details[open]')) menu.open=false;
        noticeOpen.val=!noticeOpen.val;
      }},iconNode('bell'));
  }
  // Devicecode's compiled Lua manifest decides which actions appear and in
  // which order. Each supported action has a fixed, tested VanJS renderer.
  const headerRenderers={
    'language-entry':languageEntry,
    'notification-entry':notificationEntry,
    'account-entry':profile,
    'sign-in-entry':signInEntry,
  };
  const headerActions=availableHeaderActions(manifest,context).map(id=>{
    if (!headerRenderers[id]) throw Error(`Unknown header action: ${id}`);
    return headerRenderers[id]();
  });
  return div({class:() => `shell-root ${entry ? 'shell-unauth' : 'shell-auth'} ${context==='development' ? 'shell-development' : ''} ${isMonitor ? 'shell-monitor' : ''} ${presenting?.val ? 'shell-presenting' : ''}`,
    style:()=>Object.entries({...rootStyle,...resolveTypography(manifest.toolkit.typography,language.val,
      {mode:'baseline'}).css}).map(([name,value])=>`${name}:${value}`).join(';')},
    a({href:'#main',class:'skip-link'},localised('ui.skip')),
    header({class:'shell-header'},
      div({class:'shell-identity'},strong('Jangala'),small(productName)),
      div({class:'shell-header-actions'},...headerActions)),
    () => noticeOpen.val ? section({class:'shell-notification','aria-label':localised('shell.notifications')},
      p(localised('shell.no_notifications'))) : null,
    div({class:'shell-layout'},
      entry ? null : aside({class:'shell-sidebar'},links('sidebar')),
      main({id:'main',tabindex:'-1',class:'shell-content'},
        div({class:'shell-body'},() => {
          try { return mainContent(); }
          catch (error) {
            // VanJS normally logs a reactive render failure and retains the
            // previous (sometimes empty) DOM. Never leave an operational
            // page silently blank when a view throws.
            console.error('Devicecode view rendering failed', error);
            return section({class:'shell-render-failure',role:'alert'},
              strong(localisedNode('shell.error_title')),
              p(localisedNode('shell.error_description')),
              button({type:'button',class:'quiet',onclick:()=>location.reload()},localisedNode('shell.error_reload')));
          }
        }),
        devTools ? section({class:'shell-devtools'},()=>devTools()) : null)),
    entry ? null : div({class:'shell-bottom'},links('bottom')));
}
