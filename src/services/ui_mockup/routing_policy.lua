-- Development-only semantic routing policy contract. This is not the real NET
-- configuration format. Explicit resource keys, no arbitrary paths or scripts.
local copy = require('shared.table').deep_copy
local M = {}
local KEY = '^internet%-connection/[a-z][a-z0-9%-]*$'
local STRATEGIES = { ['prefer-first']=true, ['failover-only']=true, balanced=true }

function M.validate(routing, resources)
    if type(routing)~='table' or type(resources)~='table' then return nil,'invalid_routing' end
    for field in pairs(routing) do
        if field~='strategy' and field~='priority' and field~='eligibility' then return nil,'unknown_routing_field' end
    end
    if not STRATEGIES[routing.strategy] or type(routing.priority)~='table'
        or type(routing.eligibility)~='table' then return nil,'invalid_routing' end
    local count,seen=0,{}
    for key in pairs(resources) do if type(key)=='string' and key:match(KEY) then count=count+1 end end
    if count==0 or count>12 or #routing.priority~=count then return nil,'invalid_priority' end
    for i,key in ipairs(routing.priority) do
        if type(i)~='number' or type(key)~='string' or not key:match(KEY)
            or not resources[key] or seen[key] then return nil,'invalid_priority' end
        seen[key]=true
    end
    for k in pairs(routing.priority) do
        if type(k)~='number' or k<1 or k>#routing.priority or k%1~=0 then return nil,'invalid_priority' end
    end
    local enabled=0
    for key,value in pairs(routing.eligibility) do
        if not seen[key] or type(value)~='boolean' then return nil,'invalid_eligibility' end
        if value then enabled=enabled+1 end
    end
    for key in pairs(seen) do if routing.eligibility[key]==nil then return nil,'missing_eligibility' end end
    if enabled==0 then return nil,'no_eligible_uplink' end
    return copy(routing)
end
return M
