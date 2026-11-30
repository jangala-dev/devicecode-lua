-- devicecode/main.lua
--
-- Main runtime entrypoint logic.

local fibers = require 'fibers'
local op     = require 'fibers.op'
local sleep  = require 'fibers.sleep'
local authz  = require 'devicecode.authz'
local profiles = require 'devicecode.profile'
local busmod = require 'bus'

local safe   = require 'coxpcall'

local EXIT_GRACE_PERIOD = 60.0

local M      = {}

local function require_env(name)
    local v = os.getenv(name)
    if not v or v == '' then
        error(('missing required environment variable %s'):format(name), 2)
    end
    return v
end

local function parse_csv(s)
    local out = {}
    for part in tostring(s):gmatch('[^,%s]+') do
        out[#out + 1] = part
    end
    return out
end

local function assert_unique_services(names)
    local seen = {}
    for i = 1, #names do
        local name = names[i]
        if seen[name] then
            error(('DEVICECODE_SERVICES contains duplicate service name %s'):format(tostring(name)), 2)
        end
        seen[name] = true
    end
end

local function move_to_front(list, wanted)
    local out = {}
    for i = 1, #list do
        if list[i] == wanted then
            out[#out + 1] = list[i]
        end
    end
    for i = 1, #list do
        if list[i] ~= wanted then
            out[#out + 1] = list[i]
        end
    end
    return out
end

local function cleanup_child_scope(child, reason)
    if not child then return end
    child:cancel(reason or 'cleanup')
end

-- Keep the service option hand-off explicit. Do not drop development
-- authentication or bridge settings supplied by a validated device profile.
local function service_start_options(name, env, connect_as, extra_opts)
    return {
        name         = name,
        env          = env,
        connect      = connect_as,
        services     = extra_opts and extra_opts.services or nil,
        run_http     = extra_opts and extra_opts.run_http or nil,
        verify_login = extra_opts and extra_opts.verify_login or nil,
        config       = extra_opts and extra_opts.config or nil,
        auth_opts    = extra_opts and extra_opts.auth_opts or nil,
        demo         = extra_opts and extra_opts.demo or nil,
    }
end

local function spawn_service(child, bus, name, mod, env, extra_opts)
    return child:spawn(function()
        local conn = bus:connect({
            principal = authz.service_principal(name),
        })

        local function connect_as(principal)
            return bus:connect({ principal = principal })
        end

        mod.start(conn, service_start_options(name, env, connect_as, extra_opts))

        error(('service returned unexpectedly: %s'):format(tostring(name)), 0)
    end)
end

local function build_bus()
    return busmod.new({
        q_length   = 10,
        full       = 'drop_oldest',
        s_wild     = '+',
        m_wild     = '#',
        authoriser = authz.new(),
    })
end

local function now()
    return fibers.now()
end

local function retain_main_state(conn, status, fields)
    local payload = {
        status = status,
        t      = now(),
    }
    if fields then
        for k, v in pairs(fields) do
            payload[k] = v
        end
    end
    conn:retain({ 'obs', 'state', 'main' }, payload)
end

local function retain_service_state(conn, name, status, fields)
    local payload = {
        service = name,
        status  = status,
        t       = now(),
    }
    if fields then
        for k, v in pairs(fields) do
            payload[k] = v
        end
    end
    conn:retain({ 'obs', 'state', 'service', name }, payload)
end

local function load_service(service_loader, name)
    local ok, mod = safe.pcall(service_loader, name)
    if not ok then
        return nil, mod
    end
    if type(mod) ~= 'table' or type(mod.start) ~= 'function' then
        return nil, 'service module must export start(conn, opts)'
    end
    return mod, nil
end

local function fail_boot(main_conn, service_name, what, err, extra)
    if service_name then
        retain_service_state(main_conn, service_name, 'failed', {
            what = what,
            err  = tostring(err),
        })
    end

    local payload = {
        what = what,
        err  = tostring(err),
    }
    if service_name then
        payload.service = service_name
    end
    if extra then
        for k, v in pairs(extra) do
            payload[k] = v
        end
    end

    retain_main_state(main_conn, 'failed', payload)
    main_conn:publish({ 'obs', 'log', 'main', 'error' }, payload)

    if service_name then
        error(('boot failed for service %s: %s'):format(tostring(service_name), tostring(err)), 0)
    else
        error(('boot failed: %s'):format(tostring(err)), 0)
    end
end

function M.run(scope, params)
    params = params or {}

    local env = params.env or (os.getenv('DEVICECODE_ENV') or 'dev')
    local exit_grace_period = params.exit_grace_period or EXIT_GRACE_PERIOD

    -- Explicit CSV and device profiles are alternative ways to select services.
    -- Existing DEVICECODE_SERVICES deployments remain unchanged.
    local profile_name = params.profile or os.getenv('DEVICECODE_PROFILE')
    local services_csv = params.services_csv or os.getenv('DEVICECODE_SERVICES')
    if profile_name == '' then profile_name = nil end
    if services_csv == '' then services_csv = nil end
    if profile_name and services_csv then
        error('DEVICECODE_PROFILE and DEVICECODE_SERVICES are mutually exclusive', 2)
    end

    local profile = nil
    if profile_name then
        local loaded, perr = profiles.load(profile_name, env, params.profile_loader)
        if not loaded then error(perr, 2) end
        profile = loaded
    end

    local service_names
    if profile then
        service_names = {}
        for i, name in ipairs(profile.services) do service_names[i] = name end
    else
        service_names = parse_csv(services_csv or require_env('DEVICECODE_SERVICES'))
    end
    if #service_names == 0 then
        error('DEVICECODE_SERVICES must contain at least one service name', 2)
    end

    assert_unique_services(service_names)

    -- Start monitor first if it is present.
    service_names = move_to_front(service_names, 'monitor')

    local bus = params.bus or build_bus()
    local service_loader = params.service_loader or function(name)
        return require('services.' .. name)
    end
    local service_opts = params.service_opts or (profile and profile.service_opts) or {}

    local main_conn = bus:connect({
        principal = authz.service_principal('main'),
    })

    -- The devhost profile may seed cfg topics without a HAL or config service.
    -- Retain before spawning: config_watch replays retained configuration.
    if profile and profile.bootstrap_config then
        local names = {}
        for name in pairs(profile.bootstrap_config) do names[#names + 1] = name end
        table.sort(names)
        for _, name in ipairs(names) do
            main_conn:retain({ 'cfg', name }, {
                rev = 1,
                data = profile.bootstrap_config[name],
            })
        end
    end

    retain_main_state(main_conn, 'starting', {
        env      = env,
        services = service_names,
    })

    main_conn:publish({ 'obs', 'log', 'main', 'info' }, {
        what = 'starting',
        env  = env,
    })

    local services = {}

    for i = 1, #service_names do
        local name = service_names[i]

        retain_service_state(main_conn, name, 'starting')
        main_conn:publish({ 'obs', 'event', 'main', 'spawn' }, { service = name, t = now() })

        local mod, lerr = load_service(service_loader, name)
        if not mod then
            fail_boot(main_conn, name, 'load_failed', lerr)
        end

        local child, cerr = scope:child()
        if not child then
            fail_boot(main_conn, name, 'child_scope_failed', cerr)
        end

        local ok_spawn, serr = spawn_service(child, bus, name, mod, env, service_opts[name])
        if not ok_spawn then
            cleanup_child_scope(child, 'spawn_failed')
            fail_boot(main_conn, name, 'spawn_failed', serr)
        end

        retain_service_state(main_conn, name, 'running')
        services[#services + 1] = { name = name, scope = child }
    end

    retain_main_state(main_conn, 'running', {
        env      = env,
        services = service_names,
    })

    scope:spawn(function()
        local ev = nil

        for i = 1, #services do
            local rec = services[i]
            local one = rec.scope:not_ok_op():wrap(function(st, primary)
                return rec, st, primary
            end)
            ev = ev and op.choice(ev, one) or one
        end

        if not ev then
            retain_main_state(main_conn, 'failed', {
                what = 'no_services_started',
            })
            scope:cancel('no_services_started')
            return
        end

        local rec, _, _ = fibers.perform(ev)
        local svc = rec.name

        local jst, report, jprimary = fibers.perform(rec.scope:join_op())

        retain_service_state(main_conn, svc, jst, {
            primary = tostring(jprimary),
            report  = report,
        })

        retain_main_state(main_conn, 'failed', {
            what    = 'service_not_ok',
            service = svc,
            status  = jst,
            primary = tostring(jprimary),
        })

        main_conn:publish({ 'obs', 'event', 'main', 'service_exit' }, {
            service = svc,
            status  = jst,
            primary = tostring(jprimary),
            report  = report,
            t       = now(),
        })

        main_conn:publish({ 'obs', 'log', 'main', (jst == 'failed') and 'error' or 'warn' }, {
            what    = 'service_not_ok',
            service = svc,
            status  = jst,
            primary = tostring(jprimary),
        })

        sleep.sleep(exit_grace_period)

		scope:cancel(('service_not_ok:%s'):format(tostring(svc)))
    end)

    main_conn:publish({ 'obs', 'log', 'main', 'info' }, {
        what = 'services_spawned',
        n    = #services,
    })

    local n = 0
    while true do
        n = n + 1
        main_conn:publish({ 'obs', 'event', 'main', 'tick' }, {
            n = n,
            t = now(),
        })
        sleep.sleep(10.0)
    end
end

M._test = { service_start_options = service_start_options }

return M
