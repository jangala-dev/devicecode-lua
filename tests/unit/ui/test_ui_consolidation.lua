-- Lua-backed facets and scenario routing are description-only; no production Control.
local facets = require 'services.ui.description.resource_facets_compiler'
local shell = require 'services.ui.description.compiler'
local net = require 'services.ui_mockup.domains.net'
local draft = require 'services.ui.description.network.bandwidth.draft'
local caps = require 'services.ui.description.network.bandwidth.capabilities'
local M = {}
local function copy(x)
    if type(x) ~= 'table' then return x end
    local r = {}; for k,v in pairs(x) do r[k]=copy(v) end
    return r
end
function M.test_facets_compile_from_lua_without_executable_presentation()
    local catalogue = facets.compile()
    assert(catalogue.schema == 'devicecode.ui.resource-facets/2')
    assert(catalogue.facets['internet.uplink.routing'].glance.visual == 'connection-flow')
    assert(catalogue.facets['internet.uplink.subscription'].workspace.sections[1] == 'mobile-service')
    assert(shell.compile().resource_facets.schema == catalogue.schema)
end
function M.test_facets_reject_unknown_visual_and_executable_values()
    local v = copy(facets.compile())
    v.facets['internet.uplink.routing'].glance.visual = 'custom-svg-script'
    assert(not pcall(facets.compile,v))
    v = copy(facets.compile())
    v.facets['internet.uplink.routing'].related = { function() return true end }
    assert(not pcall(facets.compile,v))
    v = copy(facets.compile())
    v.facets['internet.uplink.routing'].glance.facts={'state.not_in_information'}
    assert(not pcall(facets.compile,v))
    v = copy(facets.compile())
    v.facets['internet.uplink.routing'].workspace.sections={'arbitrary-html'}
    assert(not pcall(facets.compile,v))
end
function M.test_explicit_policy_controls_simulated_uplink_preference()
    local r={
       ['internet-connection/wan']={state={availability='available'}},
       ['internet-connection/mobile']={state={availability='available'}},
       ['internet-routing-policy/default']={effective={routing={
          priority={'internet-connection/mobile','internet-connection/wan'},
          eligibility={['internet-connection/mobile']=true,['internet-connection/wan']=true},
       }}},
    }
    assert(net.choose_uplink(r)=='internet-connection/mobile')
    r['internet-routing-policy/default'].effective.routing.eligibility['internet-connection/mobile']=false
    assert(net.choose_uplink(r)=='internet-connection/wan')
    r['internet-connection/wan'].state.availability='unavailable'
    assert(net.choose_uplink(r)==nil)
end
function M.test_mock_authority_boundary_validates_precise_canonical_policy()
    local p = draft.expand_preset('normal-hd')
    assert(draft.validate_policy(p,caps))
    p.download.sustained_bps = 6921000
    assert(not pcall(draft.validate_policy,p,caps))
end
return M
