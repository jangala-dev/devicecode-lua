local config = require 'services.ui_mockup.config'
local topics = require 'services.ui_mockup.topics'
local loader = require 'services.ui_mockup.scenario_loader'
local M = {}

function M.test_mockup_config_is_strict_and_scenario_based()
    local c = assert(config.normalise({ scenario='clinic-bandwidth', product='bigbox' }))
    assert(c.schema == config.SCHEMA)
    assert(config.DEFAULTS.scenario == 'clinic-bandwidth')
    assert(not config.normalise({ scenario='healthy' }))
    assert(not config.normalise({ scenario='moved-site' }))
    assert(not config.normalise({ injected=true }))
    assert(loader.available(c.scenario))
end

function M.test_mockup_topics_are_namespaced_and_non_authoritative()
    assert(topics.preview == nil)
    assert(table.concat(topics.simulation(), '/') == 'state/ui-mockup/simulation')
    assert(table.concat(topics.resource('local-network','jan'), '/') == 'state/ui-mockup/resource/local-network/jan')
end

return M
