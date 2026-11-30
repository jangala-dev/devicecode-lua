-- devicecode/profile.lua
--
-- Optional device-profile loader. A profile only chooses services and, for
-- devhost runs, may provide initial retained cfg/* and service options.
-- Production service selection via DEVICECODE_SERVICES is unchanged.

local M = {}

local function valid_name(name)
    return type(name) == 'string' and name:match('^[%w][%w_%-]*$') ~= nil
end

local function contains(list, wanted)
    for _, value in ipairs(list) do
        if value == wanted then return true end
    end
    return false
end

local function check_service_list(services)
    if type(services) ~= 'table' or #services == 0 then
        return nil, 'profile.services must be a non-empty array'
    end
    local seen = {}
    for i, name in ipairs(services) do
        if not valid_name(name) then
            return nil, ('profile.services[%d] must be a service name'):format(i)
        end
        if seen[name] then return nil, 'profile.services contains duplicate: ' .. name end
        seen[name] = true
    end
    for k in pairs(services) do
        if type(k) ~= 'number' or k < 1 or k > #services or k % 1 ~= 0 then
            return nil, 'profile.services must be an array'
        end
    end
    return true
end

function M.validate(profile, env)
    if type(profile) ~= 'table' then return nil, 'device profile must return a table' end
    local ok, err = check_service_list(profile.services)
    if not ok then return nil, err end
    if profile.development_only == true and env ~= 'dev' then
        return nil, 'development-only profile cannot run outside dev environment'
    end
    for _, field in ipairs({ 'bootstrap_config', 'service_opts' }) do
        local entries = profile[field]
        if entries ~= nil then
            if type(entries) ~= 'table' then return nil, 'profile.' .. field .. ' must be a table' end
            for name, data in pairs(entries) do
                if not valid_name(name) or not contains(profile.services, name) then
                    return nil, 'profile.' .. field .. ' contains a non-selected service: ' .. tostring(name)
                end
                if type(data) ~= 'table' then
                    return nil, 'profile.' .. field .. '.' .. name .. ' must be a table'
                end
            end
        end
    end
    if profile.bootstrap_config ~= nil then
        if env ~= 'dev' then return nil, 'profile bootstrap configuration requires dev environment' end
        if contains(profile.services, 'config') then
            return nil, 'profile bootstrap configuration must not coexist with config service'
        end
    end
    return profile
end

function M.load(name, env, loader)
    if not valid_name(name) then return nil, 'invalid device profile name' end
    loader = loader or function(profile_name) return require('devices.' .. profile_name) end
    local ok, result = pcall(loader, name)
    if not ok then return nil, 'cannot load device profile ' .. name .. ': ' .. tostring(result) end
    return M.validate(result, env)
end

return M
