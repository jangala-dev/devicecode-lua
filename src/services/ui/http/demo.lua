-- Development-only HTTP -> ui-mockup bus bridge. Session gate is mandatory.
local security = require 'services.ui.http.security'
local M = {}
M.TOPIC_PREFIX={'cap','ui-mockup','main','rpc'}
function M.allowed(deps,principal)
    return deps and deps.demo and deps.demo.enabled==true
        and deps.demo.env=='dev' and deps.demo.loopback==true
        and type(principal)=='table' and principal.kind=='development'
        and principal.id=='ui-demo-controller'
end
function M.mutation_allowed(ctx,deps,principal)
    return M.allowed(deps,principal) and security.same_origin(ctx, deps.session_cookie_secure)
end
function M.topic(method)
    assert(method=='snapshot' or method=='submit' or method=='control','unknown demo method')
    return {'cap','ui-mockup','main','rpc',method}
end
return M
