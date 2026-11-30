local compiler=require 'services.ui.description.charts_compiler'
local defaults=require 'services.ui.description.charts'
local M={}
local function deepcopy(v)
    if type(v)~='table' then return v end
    local out={};for k,val in pairs(v)do out[k]=deepcopy(val)end;return out
end
function M.test_catalogue_compiles()
    local catalog=compiler.compile()
    assert(catalog.schema=='devicecode.ui.charts/1')
    assert(catalog.placements['internet.hero']=='internet.aggregate.traffic')
    assert(catalog.placements['internet.source.capacity.glance']=='internet.source.capacity')
    assert(catalog.placements['internet.source.usage.glance']=='internet.source.usage')
    assert(catalog.presentations.glance.axes=='none')
    assert(catalog.definitions['internet.source.performance'].rendering.time_flow=='away-from-figures')
    assert(catalog.definitions['internet.source.performance'].rendering.extrema=='visible-high-low')
end
function M.test_rejects_chartist_options_and_unknown_css()
    local copy=deepcopy(defaults)
    copy.definitions['internet.source.traffic'].options={arbitrary=true}
    assert(not pcall(compiler.compile,copy))
    copy=deepcopy(defaults)
    copy.definitions['internet.source.traffic'].series[1].colour='url(script)'
    assert(not pcall(compiler.compile,copy))
end
function M.test_visual_motion_is_lua_owned_and_bounded()
    local copy=deepcopy(defaults)
    assert(copy.presentations.normal.curve=='rounded-step')
    assert(copy.presentations.normal.blend_ms==0)
    assert(copy.presentations.normal.window_ms==60000)
    copy.definitions['internet.source.performance'].rendering.area_opacity_percent=100
    assert(not pcall(compiler.compile,copy))
    copy=deepcopy(defaults)
    copy.definitions['internet.source.performance'].rendering.time_flow='clockwise'
    assert(not pcall(compiler.compile,copy))
    copy=deepcopy(defaults)
    copy.presentations.normal.curve='animate_everything'
    assert(not pcall(compiler.compile,copy))
    copy=deepcopy(defaults)
    copy.presentations.normal.blend_ms=999999
    assert(not pcall(compiler.compile,copy))
    copy=deepcopy(defaults)
    copy.presentations.normal.window_ms=99999999
    assert(not pcall(compiler.compile,copy))
end
function M.test_rejects_cross_domain_placements()
    local copy=deepcopy(defaults)
    copy.placements['internet.source.glance']='internet.aggregate.traffic'
    assert(not pcall(compiler.compile,copy))
end
return M
