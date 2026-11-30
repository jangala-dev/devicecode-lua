-- Development-only device profile for the local UI prototype.
--
-- Select with DEVICECODE_PROFILE=ui-mockup (and DEVICECODE_ENV=dev).
-- This deliberately runs no physical HAL, persistent config service, or
-- production domain service. The small cfg bootstrap is supplied by the
-- device profile itself, using the normal retained config bus topics.

return {
    development_only = true,

    services = {
        'monitor', -- capture startup, service errors and development diagnostics
        'http',
        'ui-mockup',
        'ui',
    },

    -- These are devhost bootstrap settings, not permanent Product Intent.
    -- No 'config' service is launched: nothing writes to host storage.
    bootstrap_config = {
        http = {
            schema = 'devicecode.config/http/1',
        },
        ui = {
            schema = 'devicecode.config/ui/1',
            http = { host = '127.0.0.1', port = 18089, tls = false },
            -- Static examples are intentionally isolated from any production UI.
            static = { root = 'services/ui/www-demo' },
            websocket = { enabled = true },
        },
    },

    service_opts = {
        ui = {
            demo = { enabled = true },
            -- Deliberately fail closed unless a strong, explicitly supplied
            -- development password is present. No built-in demo credentials.
            auth_opts = { verify = function(credentials)
                local secret = os.getenv('DEVICECODE_DEMO_PASSWORD')
                if not secret or #secret < 12 then return nil, 'demo_password_not_configured' end
                if type(credentials)=='table' and credentials.username=='demo'
                    and credentials.password==secret then
                    return { kind='development', id='ui-demo-controller' }
                end
                return nil, 'unauthenticated'
            end },
        },
        ['ui-mockup'] = {
            config = {
                schema = 'devicecode.config/ui-mockup/1',
                product = 'bigbox',
                scenario = 'clinic-bandwidth',
                auto_play = false,
            },
        },
    },
}
