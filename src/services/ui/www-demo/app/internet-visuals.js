/** Reusable, evidence-bound connectivity graphics. No invented measurements.
 * The SVG has an accessible summary and a collapsible numeric table.
 */
import van from '../vendor/van-1.6.2.min.js';
const {article,button,div,h2,p,small,span,strong}=van.tags;
import {renderChart} from './bbx-chart.js';
import {chartPlacement} from './chart-catalogue.js';
import {t,formatMessage} from './i18n.js';
const fmt=(n,messages)=>Number.isSafeInteger(n)?new Intl.NumberFormat('en-GB',{maximumFractionDigits:1}).format(n/1e6)+' Mbit/s':t(messages,'chart.not_measured');
export function renderObservationChart(rows,{compact=false,title='Traffic history',placement='internet.source.glance',detail,messages,key,nowMs=null}={}){
  // Both glance and focused charts are mandatory Chartist v2 renderings.
  return div({class:`internet-chart${compact?' is-compact':''}`},
    renderChart(chartPlacement(placement),rows,{detail:detail||(compact?'glance':'normal'),title,
      translate:key=>messages?.[key]??key,key:key??placement,nowMs}));
}
export const renderTrafficChart=renderObservationChart;
export function renderInternetHero(model,{compact=false,onOpen,messages}={}){
  const {summary:status}=model;
  const tr=key=>t(messages,key);
  const active=status.inUse===null?tr('chart.not_measured'):formatMessage(messages,'internet.in_use_count',{count:status.inUse});
  const liveStatus=tr(status.internet==='unknown'?'internet.status_not_confirmed':`internet.${status.internet}`);
  return article({class:`internet-hero${compact?' internet-hero-compact':''}`},
    div({class:'internet-hero-heading'},
      div(h2(tr(compact?'internet.page_title':'internet.hero_title')),
        p({class:'internet-hero-explanation'},status.internet==='unavailable'&&status.usable>0?
          formatMessage(messages,'internet.path_unavailable',{usable:status.usable}):
          formatMessage(messages,'internet.path_count',{usable:status.usable,total:status.total}))),
      span({class:`internet-hero-status is-${status.internet}`},liveStatus)),
    div({class:'internet-hero-metrics'},
      div(strong(active),small(tr('internet.routing_activity'))),
      div(strong({dir:'ltr'},fmt(status.downBps,messages)),small(tr('internet.download_current'))),
      div(strong({dir:'ltr'},fmt(status.upBps,messages)),small(tr('internet.upload_current')))),
    renderTrafficChart(model.history,{compact,title:tr('chart.internet.aggregate_traffic'),placement:'internet.hero',messages,nowMs:model.atMs}),
    compact&&onOpen?button({type:'button',class:'info-open',onclick:onOpen},tr('internet.hero_explore'),span({class:'ui-direction-arrow','aria-hidden':'true'},' ›')):null);
}
