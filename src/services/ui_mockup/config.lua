-- Strict development-only simulation config. Scenario names are allowlisted.
local M = {}
M.SCHEMA = 'devicecode.config/ui-mockup/1'
M.DEFAULTS = { schema = M.SCHEMA, scenario = 'clinic-bandwidth', product = 'bigbox', auto_play = true }
local PRODUCTS = { bigbox = true, getbox = true }
local SCENARIOS = {
    ['authority-guards'] = true, ['clinic-bandwidth'] = true, ['public-offline'] = true,
    ['internet-sources'] = true,
}

function M.normalise(raw)
    if raw == nil then raw = {} end
    if type(raw) ~= 'table' then return nil, 'ui-mockup config must be a table' end
    for key in pairs(raw) do
        if M.DEFAULTS[key] == nil then return nil, 'ui-mockup config has unknown field: ' .. tostring(key) end
    end
    if raw.schema ~= nil and raw.schema ~= M.SCHEMA then return nil, 'invalid ui-mockup schema' end
    local scenario = raw.scenario or M.DEFAULTS.scenario
    local product = raw.product or M.DEFAULTS.product
    if not SCENARIOS[scenario] then return nil, 'invalid ui-mockup scenario' end
    if not PRODUCTS[product] then return nil, 'invalid ui-mockup product' end
    local auto_play = raw.auto_play
    if auto_play == nil then auto_play = M.DEFAULTS.auto_play end
    if type(auto_play) ~= 'boolean' then return nil, 'invalid ui-mockup auto_play' end
    return { schema = M.SCHEMA, scenario = scenario, product = product, auto_play = auto_play }, nil
end
return M
