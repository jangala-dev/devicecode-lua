-- Unit coverage for the optional devhost device profile loader.
local profiles = require 'devicecode.profile'
local ui_config = require 'services.ui.config'
local http_config = require 'services.http.config'
local main = require 'devicecode.main'

local T = {}

function T.ui_mockup_profile_starts_monitor_and_demo_services()
    local profile = assert(profiles.load('ui-mockup', 'dev'))
    assert(#profile.services == 4)
    assert(profile.services[1] == 'monitor')
    assert(profile.services[2] == 'http')
    assert(profile.services[3] == 'ui-mockup')
    assert(profile.services[4] == 'ui')
    assert(profile.development_only == true)
    assert(profile.service_opts['ui-mockup'].config.scenario == 'clinic-bandwidth')
    assert(profile.service_opts['ui-mockup'].config.product == 'bigbox')
end

function T.ui_mockup_profile_bootstrap_configs_normalise()
    local profile = assert(profiles.load('ui-mockup', 'dev'))
    local http_cfg, http_err = http_config.normalise(profile.bootstrap_config.http)
    assert(http_cfg ~= nil, tostring(http_err))
    local ui_cfg, ui_err = ui_config.normalise(profile.bootstrap_config.ui)
    assert(ui_cfg ~= nil, tostring(ui_err))
    assert(ui_cfg.http.host == '127.0.0.1')
    assert(ui_cfg.http.port == 18089)
    assert(ui_cfg.websocket.enabled == true)
end

function T.demo_profile_passes_authentication_and_bridge_options_to_ui()
    local profile = assert(profiles.load('ui-mockup', 'dev'))
    local opts = main._test.service_start_options('ui', 'dev', function() end, profile.service_opts.ui)
    assert(opts.demo and opts.demo.enabled == true)
    assert(opts.auth_opts and type(opts.auth_opts.verify) == 'function')
    assert(opts.env == 'dev')
    local mock = main._test.service_start_options('ui-mockup', 'dev', function() end, profile.service_opts['ui-mockup'])
    assert(mock.config and mock.config.scenario == 'clinic-bandwidth')
    -- These development settings must not appear on an unrelated service.
    local http = main._test.service_start_options('http', 'dev', function() end, profile.service_opts.http)
    assert(http.demo == nil and http.auth_opts == nil)
end

function T.rejects_profile_in_production()
    local profile, err = profiles.load('ui-mockup', 'prod')
    assert(profile == nil)
    assert(err:match('development%-only'))
end

function T.rejects_unsafe_names_and_unknown_services()
    assert(profiles.load('../ui-mockup', 'dev') == nil)
    assert(profiles.load('ui.mockup', 'dev') == nil)
    local profile, err = profiles.validate({
        services = { 'http', 'ui' },
        bootstrap_config = { wifi = {} },
    }, 'dev')
    assert(profile == nil)
    assert(err:match('non%-selected service'))
end

function T.rejects_competing_config_service()
    local profile, err = profiles.validate({
        services = { 'config', 'http' },
        bootstrap_config = { http = {} },
    }, 'dev')
    assert(profile == nil)
    assert(err:match('coexist'))
end

function T.legacy_service_only_profiles_still_validate()
    local profile = assert(profiles.load('bigbox-ss', 'prod'))
    assert(profile.services[1] == 'log')
    assert(profile.bootstrap_config == nil)
end

return T
