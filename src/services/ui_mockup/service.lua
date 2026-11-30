-- Deterministic scenario runner in a supervised *development-only* service.
-- All published topics are clearly synthetic and never claim production
-- Control, NET, Wi-Fi, GSM, cfg, cap, or persistent Intent ownership.
local fibers = require 'fibers'
local sleep = require 'fibers.sleep'
local base = require 'devicecode.service_base'
local config_mod = require 'services.ui_mockup.config'
local loader = require 'services.ui_mockup.scenario_loader'
local runtime = require 'services.ui_mockup.runtime'
local controller_mod = require 'services.ui_mockup.controller'
local scheduler = require 'services.ui_mockup.scheduler'
local topics = require 'services.ui_mockup.topics'
local projection = require 'services.ui_mockup.projection'
local M = {}

local function publish_simulation(conn, engine, old_topics, version)
    local snap = engine:snapshot()
    -- Do not put the mock identity/Grant table onto the generally readable bus.
    local public_status = {
        schema = snap.schema, simulated = true, scenario = snap.scenario,
        at_ms = snap.at_ms, selected_uplink = snap.selected_uplink,
        assertion_count = #snap.assertions + #snap.decision_assertions, version = version or 0,
        failures = 0, trace_count = snap.trace_count,
    }
    for _, assertions in ipairs({ snap.assertions, snap.decision_assertions }) do
        for _, assertion in ipairs(assertions) do
            if not assertion.passed then public_status.failures = public_status.failures + 1 end
        end
    end
    local still_owned = {}
    conn:retain(topics.simulation(), public_status)
    still_owned['state/ui-mockup/simulation'] = true
    old_topics['state/ui-mockup/simulation'] = topics.simulation()
    for key, resource in pairs(snap.resources) do
        local safe_resource = projection.bus_resource(key, resource)
        if safe_resource then
            local kind, id = key:match('^([a-z][a-z0-9-]*)/([a-z][a-z0-9-]*)$')
            assert(kind and id, 'scenario resource key must be a canonical token pair')
            local topic = topics.resource(kind, id)
            -- Public-safe allowlist only; the legacy local-ui bootstrap can
            -- read this prefix without authentication. Full state is private.
            conn:retain(topic, { simulated = true, schema = 'devicecode.ui-mockup.resource/1',
                scenario = snap.scenario, at_ms = snap.at_ms, resource = key, value = safe_resource })
            old_topics[table.concat(topic, '/')] = topic
            still_owned[table.concat(topic, '/')] = true
        end
    end
    for key, topic in pairs(old_topics) do
        if not still_owned[key] then
            conn:unretain(topic)
            old_topics[key]=nil
        end
    end
end

function M.run(scope, conn, opts)
    opts = opts or {}
    if opts.env ~= 'dev' then error('ui-mockup requires development environment', 0) end
    local cfg, err = config_mod.normalise(opts.config)
    if not cfg then error(err, 0) end
    local svc = base.new(conn, {
        name = opts.name or 'ui-mockup', env = opts.env,
        meta = { description = 'Development-only deterministic simulated Product', simulated = true },
    })
    svc:starting()
    local owned = {}
    scope:finally(function (_, status, reason)
        for _, topic in pairs(owned) do conn:unretain(topic) end
        svc:stopped({ reason = reason or status or 'scope_closed' })
    end)

    local scenario, load_err = loader.load(cfg.scenario)
    if not scenario then error(load_err, 0) end
    if scenario.product ~= cfg.product then error('scenario product does not match profile', 0) end
    local controller = controller_mod.new(cfg.scenario, { auto_play = cfg.auto_play, live = true })
    local engine = controller.engine
    local endpoints = {}
    for _, verb in ipairs({ 'snapshot', 'submit', 'control' }) do
        local ep = conn:bind({ 'cap','ui-mockup','main','rpc',verb }, { queue_len=32, full='reject_newest' })
        assert(ep, 'ui-mockup rpc binding failed: ' .. verb)
        endpoints[#endpoints+1] = { verb=verb, ep=ep }
    end
    local stop_at = scheduler.horizon(controller.scenario)
    if engine.scenario_ms >= stop_at then controller.running = false end
    publish_simulation(conn, engine, owned, controller.version)
    svc:ready({ scenario = cfg.scenario, simulated = true, runtime = true, virtual_time = true })

    -- One timer only until the next scheduled virtual event. No fixed polling
    -- step, busy clock loop or background publication of unchanged State.
    local anchor_wall, anchor_virtual = fibers.now(), engine.now_ms

    local function reanchor()
        anchor_wall, anchor_virtual = fibers.now(), engine.now_ms
    end

    local function advance_to(target)
        local before_serial=engine._serial
        if target>engine.now_ms then
            local elapsed=target-engine.now_ms
            if controller.running then
                local scripted=math.min(elapsed,math.max(0,stop_at-engine.scenario_ms))
                if scripted>0 then engine:advance(scripted) end
                if scripted<elapsed then engine:advance_live(elapsed-scripted) end
            else
                engine:advance_live(elapsed)
            end
        else
            engine:advance(0,true)
        end
        local changed=engine._serial~=before_serial
        if controller.running and engine.scenario_ms>=stop_at then
            controller.running=false
            changed=true
        end
        if changed then
            controller.version=controller.version+1
            publish_simulation(conn,engine,owned,controller.version)
        end
    end

    local function sync_wall()
        -- The measurement clock continues while scenario playback is paused.
        local at=scheduler.virtual_at(anchor_virtual,anchor_wall,
            fibers.now(),controller.speed,math.huge)
        advance_to(math.max(at,engine.now_ms))
    end

    while true do
        local ops = {}
        for _, endpoint in ipairs(endpoints) do ops[#ops+1]=endpoint.ep:recv_op() end
        local next_due = scheduler.next_deadline(controller, stop_at)
        if next_due then
            local delay = scheduler.delay_s(next_due,anchor_virtual,anchor_wall,
                fibers.now(),controller.speed)
            ops[#ops+1]=sleep.sleep_op(delay)
        end
        -- Paused scenarios retain only their independent instrument deadlines.
        local idx, req, err = fibers.perform(fibers.first_ready(ops))
        if idx and idx <= #endpoints then
            if not req then error(err or 'ui-mockup rpc endpoint closed',0) end
            -- Apply any elapsed event deadlines BEFORE admitting this input.
            -- Snapshot RPCs do not reset the wall/virtual-time correspondence.
            sync_wall()
            local verb = endpoints[idx].verb
            local payload = type(req.payload)=='table' and req.payload or {}
            local value, reason
            if verb=='snapshot' then value=controller:project()
            elseif verb=='submit' then value,reason=controller:submit(payload)
            else value,reason=controller:control(payload) end
            engine=controller.engine
            stop_at=scheduler.horizon(controller.scenario)
            if controller.running and engine.scenario_ms >= stop_at then
                controller.running=false
                if verb == 'control' and value then value=controller:project() end
            end
            if verb=='control' and (payload.action=='play' or payload.action=='step'
                or payload.action=='reset' or payload.action=='scenario'
                or payload.action=='replay' or payload.action=='pause') then
                -- Explicitly seeking, resuming or changing scenario resets the
                -- scheduling origin; an ordinary RPC does not.
                reanchor()
            end
            req:reply({ok=value~=nil, result=value, err=reason})
            if verb~='snapshot' and value then
                publish_simulation(conn,engine,owned,controller.version)
            end
        elseif idx then
            -- Event deadline reached, including any overdue events after host
            -- scheduling jitter. The runtime still executes in phase/order.
            sync_wall()
        end
    end
end

function M.start(conn, opts)
    if conn == nil then error('ui-mockup.start: conn required', 2) end
    local scope = fibers.current_scope()
    if not scope then error('ui-mockup.start must run inside a fiber', 2) end
    return M.run(scope, conn, opts)
end
return M
