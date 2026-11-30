-- Positive field allowlist for unauthenticated public network projections.
-- These synthetic public fields can be read via the legacy local-ui bootstrap.
-- Privileged simulation state/Intent/Grant records stay inside the runtime.
local copy = require('shared.table').deep_copy
local M = {}

function M.bus_resource(key, resource)
    local kind = type(key) == 'string' and key:match('^([a-z][a-z0-9-]*)/')
    if not kind or type(resource) ~= 'table' then return nil end
    local identity, state = resource.identity or {}, resource.state or {}
    if kind == 'local-network' then
        return { identity = { id = identity.id, name = identity.name },
            state = { health = state.health, internet_access = state.internet_access } }
    elseif kind == 'product' then
        return { identity = { id = identity.id, kind = identity.kind },
            state = { health = state.health, internet = state.internet } }
    elseif kind == 'internet-connection' then
        -- This deliberately omits provider identity/IMSI, radio metrics, usage
        -- accounting and which user is attached. The displayed label is a
        -- fixture only, not a claim of real upstream policy.
        return { identity = { id = identity.id, name = identity.name },
            state = { availability = state.availability } }
    end
    return nil
end

function M.public_network(resources, network_id)
    local key = 'local-network/' .. tostring(network_id)
    local network = resources[key]
    if not network then return nil, 'unknown_network' end
    local out = {
        schema = 'devicecode.ui-mockup.public-projection/1',
        simulated = true,
        network = tostring(network_id),
        resources = { [key] = M.bus_resource(key, network) },
    }
    return copy(out)
end

-- Privileged development UI still needs field minimisation. Do not expose raw
-- ICCID/IMSI/EID, activation details or APN secrets by accident when a fixture
-- later grows. Production must additionally enforce per-Principal Grants.
local known_subscription_events = {
    subscription_assigned=true, profile_installed=true,
    profile_enabled=true, profile_disabled=true,
}
local function masked_iccid(value)
    if type(value) ~= 'string' or #value > 32 then return nil end
    local trailing = value:match('(%d+)$')
    if not trailing or #trailing<2 or #trailing>6 then return nil end
    local prefix = value:sub(1,#value-#trailing):gsub('[%s%-]',''):gsub('•','*')
    if #prefix<2 or not prefix:match('^%*+$') then return nil end
    return value
end
function M.authorised_resources(resources)
    local out = copy(resources)
    for key,resource in pairs(out) do
        if key:match('^mobile%-subscription/') then
            local identity, state = resource.identity or {}, resource.state or {}
            local history={}
            for _,item in ipairs(resource.history or {}) do
                if type(item)=='table' and known_subscription_events[item.kind]
                    and type(item.at_ms)=='number' and item.at_ms>=0
                    and item.at_ms==math.floor(item.at_ms) then
                    history[#history+1]={kind=item.kind,at_ms=item.at_ms}
                end
                if #history>=12 then break end
            end
            out[key]={
                origin=resource.origin,
                identity={id=identity.id,name=identity.name,kind=identity.kind,
                    name_source=identity.name_source,name_token=identity.name_token},
                state={available=state.available,enabled=state.enabled,
                    locked=state.locked==true,pin_required=state.pin_required==true,
                    assignment=state.assignment,slot=state.slot,
                    location=(type(state.location)=='table' and
                        ((state.location.kind=='physical-slot' and type(state.location.index)=='number' and
                          state.location.index>=1 and state.location.index<=32 and state.location.index==math.floor(state.location.index))
                          or (state.location.kind=='esim-profile' and type(state.location.profile_name)=='string' and
                          #state.location.profile_name<=80))) and copy(state.location) or nil,
                    masked_iccid=masked_iccid(state.masked_iccid)},
                history=history,
            }
        end
    end
    return out
end

-- In-memory only; NEVER expose via the unauthenticated local bootstrap.
function M.development_snapshot(resources)
    return { schema = 'devicecode.ui-mockup.development-resources/1', simulated = true, resources = copy(resources) }
end
return M
