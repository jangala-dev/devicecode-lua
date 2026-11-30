local M={}
local compile=require 'services.ui.description.internet_source_card_compiler'
local source=require 'services.ui.description.internet_source_card'
local charts=require 'services.ui.description.charts_compiler'
local copy=require('shared.table').deep_copy
function M.test_card_compiles_with_portable_headings_and_shared_chart()
  local d=compile.compile()
  local chart=charts.compile()
  assert(d.schema=='devicecode.ui.internet-source-card/3')
  assert(d.composition.default=='unified' and d.composition.definitions.source.layout=='adaptive')
  assert(d.composition.definitions.source.max_columns==2)
  assert(d.composition.definitions.source.gap=='section')
  assert(d.composition.collection.rail_peek_px==72)
  assert(d.composition.collection.rail_min_width_px==360)
  assert(chart.placements[d.performance.chart]=='internet.source.performance')
  assert(d.media.cellular[1]=='modem-state' and d.media.cellular[3]=='signal'
      and d.media.cellular[4]=='subscription')
  assert(d.composition.definitions.source.children[1].heading=='hidden' and d.composition.definitions.performance.heading=='full')
  assert(d.signal.thresholds_dbm[4]==-85 and d.modem.fact=='device.modem_state')
  assert(d.performance.chart_offset_px==nil)
  assert(d.composition.collection.default=='browse' and #d.composition.collection.modes==2)
  assert(d.composition.collection.modes[2].chart_scale=='shared')
  assert(d.identity.sim_icons.esim_profile=='esim' and d.identity.sim_icons.no_sim=='absent')
  assert(d.naming.defaults.mobile_data=='internet.default.mobile_data')
  assert(d.naming.physical_slot=='internet.location.physical_slot')
  assert(d.display.speed_decimals==1 and d.display.utilisation_decimals==0)
  assert(#chart.definitions['internet.source.performance'].series==2)
end
function M.test_rejects_unsafe_semantic_and_visual_extensions()
  local bad=copy(source);bad.html='<script>alert(1)</script>'
  assert(not pcall(compile.compile,bad))
  bad=copy(source);bad.download[1].fact='traffic.upload'
  assert(not pcall(compile.compile,bad))
  bad=copy(source);bad.performance.chart='internet.source.usage.glance'
  assert(not pcall(compile.compile,bad))
  bad=copy(source);bad.media.cellular={'isp','access-tech','subscription'}
  assert(not pcall(compile.compile,bad))
  bad=copy(source);bad.display.speed_decimals=8
  assert(not pcall(compile.compile,bad))
  bad=copy(source);bad.signal.thresholds_dbm[3]=-120
  assert(not pcall(compile.compile,bad))
  bad=copy(source);bad.composition.definitions.source.children[2].heading='arbitrary-markup'
  assert(not pcall(compile.compile,bad))
  bad=copy(source);bad.performance.chart_offset_px=90
  assert(not pcall(compile.compile,bad))
  bad=copy(source);bad.identity.sim_icons.sim_inserted='generic'
  assert(not pcall(compile.compile,bad))
  bad=copy(source);bad.modem.states[1]='arbitrary'
  assert(not pcall(compile.compile,bad))
  bad=copy(source);bad.naming.defaults.mobile_data='eval(x)'
  assert(not pcall(compile.compile,bad))
  bad=copy(source);bad.performance.chart_share_percent=90
  assert(not pcall(compile.compile,bad))
end
function M.test_capacity_speedtest_events_are_explicit_and_cannot_be_forged_from_traffic()
  local engine=require 'services.ui_mockup.runtime'
  local s={schema='devicecode.ui.scenario/1',id='capacity',product='bigbox',seed=8,
    clock={mode='virtual',start='2026-11-18T00:00:00Z'},model={},actors={},
    authority={epochs={},grants={}},resources={
      ['product/box']={state={internet='available'}},
      ['internet-connection/wan']={state={availability='available',media='wired'}},
    },schedule={},variation={},assertions={}}
  local r=engine.new(s)
  assert(r.resources['internet-connection/wan'].state.speed_tests==nil)
  r:inject({kind='environment.traffic.set',resource='internet-connection/wan',down_bps=10000000,up_bps=1000000})
  r:advance(0)
  assert(r.resources['internet-connection/wan'].state.speed_tests==nil)
  r:inject({at_ms=1000,kind='environment.capacity.observe',resource='internet-connection/wan',down_bps=38000000})
  r:advance(1000)
  local tests=r.resources['internet-connection/wan'].state.speed_tests
  assert(#tests==1 and tests[1].method=='speedtest' and tests[1].at_ms==1000)
  assert(tests[1].down_bps==38000000)
  r:inject({at_ms=1200,kind='environment.capacity.observe',resource='internet-connection/wan',down_bps=-1})
  r:advance(200)
  assert(#r.resources['internet-connection/wan'].state.speed_tests==1)
end
function M.test_recursive_composition_rejects_cycles_unknown_renderers_and_excessive_depth()
  local c=copy(source.composition)
  local compiler=require 'services.ui.description.toolkit.card_composition'
  local leaves={performance=true,identity=true}
  c.definitions.nested=copy(c.definitions.source)
  c.definitions.nested.heading='auto';c.definitions.nested.surface='auto'
  c.definitions.source.children={{ref='nested',heading='hidden',surface='integrated'}}
  assert(compiler.compile(c,leaves)==c)
  local bad=copy(c);bad.definitions.nested.children[1].ref='source'
  assert(not pcall(compiler.compile,bad,leaves))
  bad=copy(c);bad.definitions.identity.renderer='unregistered'
  assert(not pcall(compiler.compile,bad,leaves))
  bad=copy(c);bad.definitions.source.children[1].surface='css'
  assert(not pcall(compiler.compile,bad,leaves))
  bad=copy(c);bad.collection.rail_max_width_px=300
  assert(not pcall(compiler.compile,bad,leaves))
  bad=copy(c);bad.collection.columns[2].id=bad.collection.columns[1].id
  assert(not pcall(compiler.compile,bad,leaves))
  bad=copy(c);bad.collection.modes[1].item_presentation='compact-row'
  assert(not pcall(compiler.compile,bad,leaves))
  bad=copy(c);bad.collection.rail_min_width_px=441
  assert(not pcall(compiler.compile,bad,leaves))
  bad=copy(c);bad.collection.rail_min_width_px=259
  assert(not pcall(compiler.compile,bad,leaves))
  bad=copy(c);bad.collection.rail_min_width_px=nil
  assert(not pcall(compiler.compile,bad,leaves))
  bad=copy(c);bad.collection.rail_width_px=9000
  assert(not pcall(compiler.compile,bad,leaves))
  for _,peek in ipairs({0,39,121,72.5}) do
    bad=copy(c);bad.collection.rail_peek_px=peek
    assert(not pcall(compiler.compile,bad,leaves))
  end
  bad=copy(c)
  for i=1,13 do
    local node=copy(bad.definitions.source)
    node.children={{ref=i==13 and 'performance' or 'group'..(i+1),heading='auto',surface='auto'}}
    bad.definitions['group'..i]=node
  end
  assert(not pcall(compiler.compile,bad,leaves))
end
return M
