-- Pure tickless scheduling helpers; real timer operations remain in service.lua.
-- Virtual event ordering is owned by runtime.lua; wall time only drives deadlines.
local M = {}

function M.horizon(scenario)
    local last=0
    for _, a in ipairs(scenario.assertions or {}) do last=math.max(last,a.at_ms) end
    for _, e in ipairs(scenario.schedule or {}) do last=math.max(last,e.at_ms) end
    return last
end

function M.next_deadline(controller, stop_at)
    local engine=controller.engine
    local due=engine:next_event_at('live')
    if controller.running and engine.scenario_ms<stop_at then
        local script=engine:next_event_at('scenario')
        local horizon=engine.now_ms+(stop_at-engine.scenario_ms)
        local candidate=script and math.min(script,horizon) or horizon
        if not due or candidate<due then due=candidate end
    end
    return due
end

-- Monotonic wall time anchored on the most recent explicit play/seek.
-- An intervening snapshot/RPC must not restart the next event's timer.
function M.virtual_at(anchor_virtual, anchor_wall, wall_now, speed, stop_at)
    assert(speed>0, 'simulation speed must be positive')
    local elapsed=math.max(0,wall_now-anchor_wall)
    local virtual=anchor_virtual+math.floor(elapsed*1000*speed+1e-7)
    return math.min(stop_at,virtual)
end

function M.delay_s(deadline, anchor_virtual, anchor_wall, wall_now, speed)
    assert(speed>0, 'simulation speed must be positive')
    return math.max(0,(deadline-anchor_virtual)/(1000*speed)-(wall_now-anchor_wall))
end

return M
