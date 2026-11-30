-- Portable harness: canonical JSON is decoded with Devicecode's lua-cjson.
-- No generated Lua source or dynamic execution of scenario data.
package.path = './?.lua;src/?.lua;src/?/init.lua;' .. package.path
local json = require 'tools.lua.json_io'
local runtime = require 'services.ui_mockup.runtime'
local copy = require('shared.table').deep_copy
local deep_equal = require('shared.table').deep_equal

local function check(ok, message)
    if not ok then error(message or 'test failed', 2) end
end

local function run(scenario)
local checkpoints = {0, 10000, 10100, 10500, 13000, 30000, 45000, 46000, 48000, 70000, 95000, 100000}
local engine = runtime.new(scenario)
local snapshots = {}
local prior = 0
for _, at in ipairs(checkpoints) do
    engine:advance(at - prior)
    prior = at
    local snap = engine:snapshot()
    snapshots[#snapshots + 1] = {
        at_ms = at, selected_uplink = snap.selected_uplink,
        net = snap.resources['local-network/jan'] and snap.resources['local-network/jan'].state,
        internet = snap.resources['product/clinic-bigbox'] and snap.resources['product/clinic-bigbox'].state.internet,
    }
end
local snap = engine:snapshot()
for _, a in ipairs(snap.assertions) do
    check(a.passed, scenario.id .. ': assertion failed at ' .. a.at_ms .. ': ' .. a.path)
end
for _, a in ipairs(snap.decision_assertions) do
    check(a.passed, scenario.id .. ': unexpected actor decision at ' .. a.at_ms .. ': ' .. a.actor)
end
check(#snap.assertions == #scenario.assertions, 'not all assertions executed')

-- Independent of how advance() is partitioned into calls.
local single = runtime.new(scenario)
single:advance(100000)
check(deep_equal(single:snapshot(), snap), 'chunked advance changed final snapshot')
check(deep_equal(single:trace_snapshot(), engine:trace_snapshot()), 'chunked advance changed trace')

-- No input mutation from runtime construction or actions.
local untouched = copy(scenario)
local mutate = runtime.new(scenario)
mutate:advance(100000)
check(deep_equal(scenario, untouched), 'scenario mutated')

if scenario.id == 'bigbox-clinic-bandwidth-and-failover' then
    local net = snap.resources['local-network/jan']
    check(net.intent.bandwidth.download.sustained_kbit == 800, 'accepted Intent not retained')
    check(net.applied.bandwidth.download.sustained_kbit == 800, 'applied policy was destroyed by Epoch retirement')
    check(net.effective == nil, 'ineligible effective policy was not withdrawn')
    check(net.state.health == 'healthy', 'WAN fault changed LAN health')
    check(snap.selected_uplink == 'internet-connection/modem-primary', 'mobile failover did not complete')
    check(snap.authority.epochs['partner-a/epoch-7'].status == 'retired', 'Epoch not retired')

    local delayed = runtime.new(scenario)
    delayed:advance(10100)
    local intermediate = delayed:snapshot().resources['local-network/jan']
    check(intermediate.intent.bandwidth.download.sustained_kbit == 800, 'Intent was not accepted')
    check(intermediate.effective.bandwidth.download.sustained_kbit == 500, 'effective policy changed before resolver')
    check(intermediate.applied.bandwidth.download.sustained_kbit == 500, 'applied policy changed before reconciliation')
    delayed:advance(400)
    check(delayed:snapshot().resources['local-network/jan'].state.reconciliation == 'applying', 'resolution not visible')
    delayed:advance(2500)
    check(delayed:snapshot().resources['local-network/jan'].state.reconciliation == 'applied', 'domain apply not visible')
    delayed:advance(32000)
    check(delayed:snapshot().resources['product/clinic-bigbox'].state.internet == 'unavailable', 'failover gap not observed')
    delayed:advance(3000)
    check(delayed:snapshot().resources['product/clinic-bigbox'].state.internet == 'available', 'failover not restored')

    local denied = runtime.new(scenario)
    denied:inject({ kind='actor.intent.submit', at_ms=1, actor='visitor', resource='local-network/jan',
        operation='local-network.bandwidth.set', payload={ expected_revision=1, bandwidth=copy(net.intent.bandwidth) } })
    denied:advance(200)
    local found_deny = false
    for _, t in ipairs(denied:trace_snapshot()) do
        if t.kind == 'intent.rejected' and t.data.reason == 'not_authenticated' then found_deny = true end
    end
    check(found_deny, 'unauthenticated submit was not rejected')

    local conflict = runtime.new(scenario)
    conflict:inject({ kind='actor.intent.submit', at_ms=1, actor='partner-operator', resource='local-network/jan',
        operation='local-network.bandwidth.set', payload={ expected_revision=99, bandwidth=copy(net.intent.bandwidth) } })
    conflict:advance(200)
    local found_conflict = false
    for _, t in ipairs(conflict:trace_snapshot()) do
        if t.kind == 'intent.rejected' and t.data.reason == 'revision_conflict' then found_conflict = true end
    end
    check(found_conflict, 'revision conflict was not rejected')

    -- Retiring an epoch before a pending apply must suppress its effect.
    local retire_first = runtime.new(scenario)
    retire_first:advance(10600)
    retire_first:inject({kind='authority.epoch.retire', at_ms=10601, actor='product-owner', target_epoch='partner-a/epoch-7'})
    retire_first:advance(4000)
    local withdrawn = retire_first:snapshot().resources['local-network/jan']
    check(withdrawn.applied.bandwidth.download.sustained_kbit == 500, 'ineligible Intent was applied after retirement')
    check(withdrawn.state.intent_eligibility == 'ineligible', 'revocation not reported')

    local public = assert(engine:public_projection('jan'))
    local r = public.resources['local-network/jan']
    check(r and r.identity.name == 'Jangala' and r.state.internet_access == 'available', 'public status not projected')
    check(r.intent == nil and r.effective == nil and r.applied == nil and public.authority == nil,
        'privileged fields leaked to public view')
    check(r.state.connected_clients == nil, 'public visitor count not approved')

    -- Independent random streams: adding an unrelated variable does not
    -- change the original series (including at intermediate timestamps).
    local extended = copy(scenario)
    extended.resources['product/clinic-bigbox'].state.demo_temperature = 60
    extended.variation[#extended.variation + 1] = {
        target='product/clinic-bigbox.state.demo_temperature', stream='temperature:independent',
        distribution='bounded-random-walk', min=40, max=75, step=2, every_ms=1000,
    }
    local extra = runtime.new(extended)
    extra:advance(100000)
    for key, value in pairs(snap.resources) do
        if key ~= 'product/clinic-bigbox' then
            check(deep_equal(extra:snapshot().resources[key], value), 'new PRNG stream perturbed ' .. key)
        end
    end
end

return { schema='devicecode.ui-mockup.replay/1', scenario=scenario.id, simulated=true,
    end_at_ms=snap.at_ms, assertions=snap.assertions, decision_assertions=snap.decision_assertions,
    snapshots=snapshots, trace=engine:trace_snapshot() }
end

if ... == 'tests.simulation.replay' then return run end
local scenario, err = json.load(assert(arg[1], 'scenario JSON file required'))
assert(scenario, err)
print(assert(json.encode(run(scenario))))
