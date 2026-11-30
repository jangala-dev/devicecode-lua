-- Development-only reference authority, deliberately separate from actors.
-- The fixture is not a trusted login source and this module is NOT Product Control.
local copy = require('shared.table').deep_copy
local M = {}

local ACTIONS = {
    ['local-network.bandwidth.set'] = 'network.bandwidth.manage',
    ['internet.routing.configure'] = 'internet.routing.manage',
    ['authority.epoch.retire'] = 'authority.epoch.retire',
}

function M.new(scenario)
    local actors = {}
    local epochs = {}
    for _, actor in ipairs(scenario.actors or {}) do actors[actor.id] = copy(actor) end
    for _, epoch in ipairs((scenario.authority or {}).epochs or {}) do epochs[epoch.id] = copy(epoch) end
    local grants = copy((scenario.authority or {}).grants or {})
    local self = {}

    function self:check(actor_id, operation, resource)
        local actor = actors[actor_id]
        if not actor or actor.authn_method ~= 'mock' or actor.principal == 'anonymous' then
            return nil, 'not_authenticated'
        end
        local grant_name = ACTIONS[operation]
        if not grant_name then return nil, 'unsupported_operation' end
        for _, grant in ipairs(grants) do
            local epoch = epochs[grant.epoch]
            if grant.principal == actor.principal and grant.operation == grant_name
                and grant.resource == resource and epoch and epoch.status == 'active'
                and epoch.principal == actor.principal then
                return { principal = actor.principal, epoch = grant.epoch }
            end
        end
        return nil, 'not_authorised'
    end

    function self:epoch_active(id)
        return epochs[id] ~= nil and epochs[id].status == 'active'
    end

    function self:retire(actor_id, target, product_resource)
        local credential, err = self:check(actor_id, 'authority.epoch.retire', product_resource)
        if not credential then return false, err end
        if not epochs[target] then return false, 'unknown_epoch' end
        if epochs[target].status ~= 'active' then return false, 'already_retired' end
        epochs[target].status = 'retired'
        return true, credential
    end

    function self:snapshot()
        return { epochs = copy(epochs), grants = copy(grants) }
    end
    return self
end
return M
