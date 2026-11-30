-- Reference NET behaviour for the demo. No device config, HAL or bus writes.
-- Swap this provider for the real NET service / fake HAL in a later stage.
local copy = require('shared.table').deep_copy
local M = {}

local function sorted_keys(tbl)
    local out = {}
    for k in pairs(tbl or {}) do out[#out + 1] = k end
    table.sort(out)
    return out
end

function M.choose_uplink(resources)
    -- A working path is preferred over a degraded path. This deterministic
    -- fixture priority is NOT the production balanced WAN policy.
    local resource = resources['internet-routing-policy/default']
    local routing = resource and resource.effective and resource.effective.routing
    local priority = routing and routing.priority or { 'internet-connection/wan', 'internet-connection/modem-primary' }
    local eligibility = routing and routing.eligibility
    local function eligible(key)
        return not eligibility or eligibility[key] ~= false
    end
    for _, state in ipairs({ 'available', 'degraded' }) do
        for _, preferred in ipairs(priority) do
            if eligible(preferred) and resources[preferred] and resources[preferred].state.availability == state then return preferred end
        end
        for _, key in ipairs(sorted_keys(resources)) do
            if key:match('^internet%-connection/') and eligible(key) and resources[key].state.availability == state then return key end
        end
    end
    return nil
end

function M.derive_internet(resources, uplink_status)
    local status = uplink_status or 'unavailable'
    local network_status = status == 'degraded' and 'limited' or status
    for _, key in ipairs(sorted_keys(resources)) do
        local r = resources[key]
        if key:match('^local%-network/') and r.state and r.state.internet_access ~= nil then
            r.state.internet_access = network_status
            -- Deliberately do not modify LAN health on upstream failure.
        elseif key:match('^product/') and r.state then
            r.state.internet = status
            if status ~= 'available' and r.state.health == 'healthy' then r.state.health = 'degraded' end
            if status == 'available' and r.state.health == 'degraded' then r.state.health = 'healthy' end
        end
    end
end

function M.confirm_bandwidth(resource, bandwidth)
    assert(type(resource) == 'table' and type(bandwidth) == 'table')
    resource.applied = resource.applied or {}
    resource.applied.bandwidth = copy(bandwidth)
    resource.state.reconciliation = 'applied'
end
return M
