-- Privileged development-only WebSocket: no unauthenticated fixture streaming.
local fibers=require 'fibers'
local sleep=require 'fibers.sleep'
local demo=require 'services.ui.http.demo'
local security=require 'services.ui.http.security'
local cjson=require 'cjson.safe'
local M={}
local function reply_error(owner,status,message)
    fibers.perform(owner:reply_error_op(status,message))
    return {status='rejected',reason=message}
end
local function project(conn)
    local reply,err=fibers.perform(conn:call_op(demo.topic('snapshot'),{},{timeout=5}))
    if not reply or reply.ok~=true then return nil,(reply and reply.err) or err or 'demo_service_unavailable' end
    return reply.result
end
function M.run(scope,owner,ctx,deps)
    local sessions=deps.sessions
    local sid=security.session_id(ctx)
    local session=sid and sessions and sessions:get(sid)
    if not demo.allowed(deps,session and session.principal) then return reply_error(owner,403,'demo_access_denied') end
    if not security.same_origin(ctx,deps.session_cookie_secure) then return reply_error(owner,403,'invalid_origin') end
    if type(ctx.upgrade_websocket_op)~='function' then return reply_error(owner,501,'websocket_unavailable') end
    local watch,err=deps.watch_owner:watch_open({'state','ui-mockup','simulation'},
        { replay=false,queue_len=64,full='reject_newest' })
    if not watch then return reply_error(owner,503,err or 'watch_open_failed') end
    scope:finally(function(_,status,reason) watch:terminate(reason or status or 'demo_ws_closed') end)
    local snapshot,snapshot_err=project(deps.conn)
    if not snapshot then return reply_error(owner,503,snapshot_err) end
    local ws,werr=fibers.perform(ctx:upgrade_websocket_op(ctx.headers))
    if not ws then error(werr or 'websocket_upgrade_failed',0) end
    scope:finally(function(_,status,reason) ws:terminate(reason or status or 'demo_ws_closed') end)
    local accepted,aerr=fibers.perform(ws:accept_op())
    if accepted~=true then error(aerr or 'websocket_accept_failed',0) end
    local function send(value)
        local data,jerr=cjson.encode({protocol='devicecode.ui-mockup.stream/1',type='snapshot',value=value})
        if not data then error(jerr or 'encode_failed',0) end
        local ok,serr=fibers.perform(ws:send_op(data))
        if ok~=true then error(serr or 'demo_ws_send_failed',0) end
    end
    send(snapshot)
    local last_version=snapshot.version
    while true do
        local s=sessions:get(sid)
        if not demo.allowed(deps,s and s.principal) then return {status='closed',reason='session_revoked'} end
        local seen=type(sessions.version)=='function' and sessions:version() or nil
        local ops={watch:recv_op()}
        if type(sessions.changed_op)=='function' then ops[#ops+1]=sessions:changed_op(seen) end
        ops[#ops+1]=sleep.sleep_op(10)
        local idx,ev,event_err=fibers.perform(fibers.first_ready(ops))
        if idx==1 and ev==nil then return {status='closed',reason=event_err or 'watch_closed'} end
        local current,cerr=project(deps.conn)
        if not current then return {status='closed',reason=cerr} end
        s=sessions:get(sid)
        if not demo.allowed(deps,s and s.principal) then return {status='closed',reason='session_revoked'} end
        if current.version~=last_version then
            send(current)
            last_version=current.version
        else
            local ok,perr=fibers.perform(ws:send_ping_op('demo'))
            if ok~=true then return {status='closed',reason=perr or 'ping_failed'} end
        end
    end
end
return M
