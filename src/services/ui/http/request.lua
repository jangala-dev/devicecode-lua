-- services/ui/http/request.lua
--
-- One HTTP request lifetime.

local fibers        = require 'fibers'
local response_mod  = require 'services.ui.http.response'
local routes        = require 'services.ui.http.routes'
local static        = require 'services.ui.http.static'
local sse           = require 'services.ui.http.sse'
local ws            = require 'services.ui.http.ws'
local demo_ws       = require 'services.ui.http.demo_ws'
local demo          = require 'services.ui.http.demo'
local security      = require 'services.ui.http.security'
local queries       = require 'services.ui.queries'
local local_model   = require 'services.ui.local_model'
local auth          = require 'services.ui.auth'
local user_operation = require 'services.ui.user_operation'
local upload        = require 'services.ui.update.upload'
local resource      = require 'devicecode.support.resource'
local safe          = require 'coxpcall'

local ok_cjson, cjson = pcall(require, 'cjson.safe')
if not ok_cjson then cjson = require 'cjson' end

local ok_http_headers, http_headers = pcall(require, 'services.http.headers')
if not ok_http_headers then http_headers = nil end

local M = {}

local UPDATE_COMMIT_TOPIC = { 'cap', 'update-manager', 'main', 'rpc', 'commit-job' }
local function monitor_rpc_topic(method) return { 'cap', 'monitor', 'main', 'rpc', method } end

local function default_encode_json(value)
	local encoded, err = cjson.encode(value)
	if encoded == nil then error(err or 'json_encode_failed', 0) end
	return encoded
end

local function header_one(headers, name)
	if not headers then return nil end
	if http_headers and type(http_headers.get_one) == 'function' then
		local v = http_headers.get_one(headers, name)
		if v ~= nil then return v end
	end
	if type(headers.get) == 'function' then
		local ok, v = safe.pcall(function () return headers:get(string.lower(name)) end)
		if ok and v ~= nil then return v end
	end
	if type(headers) == 'table' then
		return headers[name] or headers[string.lower(name)] or headers[string.upper(name)]
	end
	return nil
end

local function ensure_request_metadata(ctx)
	if type(ctx) ~= 'table' then return ctx end
	if type(ctx.get_headers_op) ~= 'function' then return ctx end

	local h, err = ctx.headers, nil
	if h == nil then h, err = fibers.perform(ctx:get_headers_op()) end
	if not h then error(err or 'request headers unavailable', 0) end
	ctx.headers = ctx.headers or h
	ctx.method = ctx.method or header_one(h, ':method') or header_one(h, 'method') or 'GET'
	ctx.path = header_one(h, ':path') or ctx.path or ctx.uri or '/'
	return ctx
end


local function ctx_header(ctx, name)
	return ctx and header_one(ctx.headers, name)
end


local function perform_response(ev)
	-- HTTP response writes may yield through the transport bridge.  They are
	-- performed only inside the HTTP request scope, where that wait is visible.
	local ok, err = fibers.perform(ev)
	if ok ~= true then
		error(err or 'response write failed', 0)
	end
	return true
end

local function content_type_is_json(v)
	v = tostring(v or ''):lower()
	if v == '' then return false end
	local mime = v:match('^%s*([^;%s]+)') or v
	return mime == 'application/json' or mime:match('%+json$') ~= nil
end

local function body_table(ctx)
	-- Compatibility path for unit tests and internal harnesses which hand a
	-- pre-parsed request body to the UI request boundary.  Real HTTP contexts
	-- must use json_body_table below so parsing and validation remain explicit.
	if type(ctx.body) == 'table' then return ctx.body end
	if type(ctx.json) == 'table' then return ctx.json end
	return {}
end

local function json_body_table(ctx, deps, opts)
	opts = opts or {}
	if type(ctx.body) == 'table' then return ctx.body, nil end
	if type(ctx.json) == 'table' then return ctx.json, nil end
	if type(ctx._ui_json_body) == 'table' then return ctx._ui_json_body, nil end

	local ct = ctx_header(ctx, 'content-type') or ctx_header(ctx, 'Content-Type')
	if opts.require_json_content_type ~= false and not content_type_is_json(ct) then
		return nil, 'unsupported_media_type'
	end

	local raw
	if type(ctx.body_string) == 'string' then
		raw = ctx.body_string
	elseif type(ctx.read_body_as_string_op) == 'function' then
		raw = fibers.perform(ctx:read_body_as_string_op())
	elseif type(ctx.read_chars_op) == 'function' then
		-- Fallback for older HTTP contexts.  This is still one visible wait at the
		-- request boundary; command handlers must not hide further body reads.
		raw = fibers.perform(ctx:read_chars_op((deps and deps.max_json_body_bytes) or 1024 * 1024))
	else
		return nil, 'invalid_body'
	end

	if raw == nil then return nil, 'invalid_body' end
	raw = tostring(raw or '')
	local limit = opts.max_bytes or (deps and deps.max_json_body_bytes) or 1024 * 1024
	if #raw > limit then return nil, 'request_body_too_large' end
	if raw == '' then return {}, nil end

	local obj, derr = cjson.decode(raw)
	if obj == nil then return nil, 'invalid_json' end
	if obj == cjson.null or type(obj) ~= 'table' then return nil, 'invalid_body' end
	ctx._ui_json_body = obj
	return obj, nil
end

local function session_id_from(ctx)
	return security.session_id(ctx) or ctx_header(ctx, 'x-session-id')
end

local function principal_from(ctx, deps)
	local sid = session_id_from(ctx)
	if sid and deps.sessions then
		local sess = deps.sessions:get(sid)
		if sess then return sess.principal, sess end
	end
	return nil, nil
end

local function handle_read(owner, route, deps)
	local model = assert(deps.model, 'HTTP read requires model')
	local snap = model:snapshot()
	local result
	if route.query == 'all' then
		result = queries.all(snap)
	elseif route.query == 'services' then
		result = queries.services_snapshot(snap)
	elseif route.query == 'fabric' then
		result = queries.fabric_status(snap)
	elseif route.query == 'update_status' then
		result = queries.update_status(snap)
	elseif route.query == 'topic' then
		result = queries.topic(snap, route.topic)
	else
		result = queries.all(snap)
	end
	perform_response(owner:reply_json_op(200, result))
	return { status = 'ok', route = 'read' }
end


local function handle_local_ui_bootstrap(owner, deps)
	local model = assert(deps.model, 'local UI bootstrap requires model')
	local result = local_model.bootstrap(model:snapshot())
	perform_response(owner:reply_json_op(200, result))
	return { status = 'ok', route = 'local_ui_bootstrap' }
end

local function handle_ui_bootstrap(owner, ctx, deps)
	if not principal_from(ctx, deps) then
		perform_response(owner:reply_error_op(401, 'unauthenticated'))
		return { status = 'unauthenticated' }
	end
	local model = assert(deps.model, 'UI bootstrap requires read model')
	perform_response(owner:reply_json_op(200, local_model.bootstrap(model:snapshot()), {
		['cache-control'] = 'no-store',
	}))
	return { status = 'ok', route = 'ui_bootstrap' }
end

local function call_local_rpc(scope, topic, payload, deps, timeout)
	return user_operation.run_op {
		principal = { kind = 'service', id = 'ui-local', roles = { 'admin' } },
		conn = deps.conn,
		connect = deps.connect,
		bus = deps.bus,
		disconnect_borrowed = false,
		timeout = timeout or deps.command_timeout or 5.0,
		run_op = function (_, conn)
			return conn:call_op(topic, payload or {}, { timeout = false })
				:wrap(function (reply, call_err)
					if reply == nil then return nil, call_err or 'upstream_failed' end
					if type(reply) == 'table' and type(reply.ok) == 'boolean' then
						if reply.ok then return { value = reply.reason }, nil end
						return nil, tostring(reply.reason or call_err or 'upstream_failed')
					end
					return { value = reply }, nil
				end)
		end,
	}
end

local function handle_gsm_apns_get(scope, owner, deps)
	local st, _rep, result_or_primary = fibers.perform(call_local_rpc(
		scope,
		{ 'cap', 'gsm', 'main', 'rpc', 'list-custom-apns' },
		{},
		deps,
		deps.apn_timeout or 5.0
	))
	if st ~= 'ok' then
		perform_response(owner:reply_error_op(503, result_or_primary or 'gsm_apns_unavailable'))
		return { status = 'failed', err = result_or_primary }
	end
	perform_response(owner:reply_json_op(200, result_or_primary.value or {}))
	return { status = 'ok', route = 'gsm_apns_get' }
end

local function handle_gsm_apns_put(scope, owner, ctx, deps)
	local body, berr = json_body_table(ctx, deps, { require_json_content_type = true })
	if not body then
		perform_response(owner:reply_error_op(nil, berr))
		return { status = 'bad_request', err = berr }
	end
	local st, _rep, result_or_primary = fibers.perform(call_local_rpc(
		scope,
		{ 'cap', 'gsm', 'main', 'rpc', 'replace-custom-apns' },
		body,
		deps,
		deps.apn_timeout or 5.0
	))
	if st ~= 'ok' then
		local detail = tostring(result_or_primary or 'gsm_apns_update_failed')
		perform_response(owner:reply_json_op(400, {
			error = detail,
			code = 'gsm_apns_update_failed',
			detail = detail,
		}))
		return { status = 'failed', err = result_or_primary }
	end
	perform_response(owner:reply_json_op(200, { ok = true, apns = result_or_primary.value or {} }))
	return { status = 'ok', route = 'gsm_apns_put' }
end

local function handle_diagnostics_stub(owner)
	perform_response(owner:reply_json_op(200, {
		schema = 'devicecode.diagnostics.stub/1',
		stub = true,
		diagnostics = {
			bootstrap_installed = { expected = 0, installed = 0, missing = {} },
			modems_installed = { expected = 0, installed = 0, missing = {} },
			packages_installed = { expected = 0, installed = 0, missing = {} },
			packages_running = { expected = 0, installed = 0, missing = {} },
			services_running = { expected = 0, installed = 0, missing = {} },
		},
		diagnostics_logs = { 'Diagnostics service is not implemented in this build.' },
	}))
	return { status = 'ok', route = 'diagnostics_stub' }
end

local function handle_login(owner, ctx, deps)
	if deps.demo and deps.demo.enabled and not security.same_origin(ctx,deps.session_cookie_secure) then
        perform_response(owner:reply_error_op(403,'invalid_origin'))
        return { status='denied' }
    end
    local body, berr = json_body_table(ctx, deps, { require_json_content_type = false })
	if not body then
		perform_response(owner:reply_error_op(nil, berr))
		return { status = 'bad_request', err = berr }
	end
	local principal, err = auth.verify(deps.auth, body)
	if not principal then
		perform_response(owner:reply_error_op(401, err or 'unauthenticated'))
		return { status = 'unauthenticated' }
	end
	local sess = assert(deps.sessions, 'login requires sessions'):create(principal, {
		data = { user_agent = ctx_header(ctx, 'user-agent') },
	})
	local cookie, cerr = security.session_cookie(sess.id, deps.session_cookie_secure ~= false)
	if not cookie then error(cerr or 'session_cookie_failed', 0) end
	perform_response(owner:reply_json_op(200, { session = sess }, {
		['set-cookie'] = cookie,
		['cache-control'] = 'no-store',
	}))
	return { status = 'ok', session_id = sess.id }
end

local function handle_logout(owner, ctx, deps)
	local sid = session_id_from(ctx)
	if sid and deps.sessions then deps.sessions:delete(sid) end
	perform_response(owner:reply_json_op(200, { ok = true }, {
		['set-cookie'] = security.clear_cookie(deps.session_cookie_secure ~= false),
		['cache-control'] = 'no-store',
	}))
	return { status = 'ok' }
end

local function handle_session_get(owner, ctx, deps)
	local sid = session_id_from(ctx)
	local sess = sid and deps.sessions and deps.sessions:get(sid) or nil
	if not sess then
		perform_response(owner:reply_error_op(401, 'unauthenticated'))
		return { status = 'unauthenticated' }
	end
	perform_response(owner:reply_json_op(200, { session = sess }, { ['cache-control'] = 'no-store' }))
	return { status = 'ok' }
end

local function handle_update_commit(scope, owner, ctx, deps)
	local update_deps = deps.update or deps
	local principal = nil
	if update_deps.commit_require_auth == true then
		principal = principal_from(ctx, deps)
		if principal == nil then
			perform_response(owner:reply_error_op(401, 'unauthenticated'))
			return { status = 'unauthenticated' }
		end
	end

	local payload, perr = json_body_table(ctx, deps, { require_json_content_type = true })
	if not payload then
		perform_response(owner:reply_error_op(nil, perr))
		return { status = 'bad_request', err = perr }
	end
	if type(payload.job_id) ~= 'string' or payload.job_id == '' then
		perform_response(owner:reply_error_op(400, 'missing_job_id'))
		return { status = 'bad_request', err = 'missing_job_id' }
	end

	local op_spec = {
		timeout = update_deps.commit_timeout or deps.command_timeout or 5.0,
		run_op = function (_, conn)
			return conn:call_op(UPDATE_COMMIT_TOPIC, payload, { timeout = false })
				:wrap(function (value, call_err)
					if value == nil then return nil, call_err or 'upstream_failed' end
					return { value = value }, nil
				end)
		end,
	}
	if principal ~= nil then
		op_spec.principal = principal
		op_spec.connect = update_deps.connect or deps.connect
		op_spec.bus = update_deps.bus or deps.bus
		if op_spec.connect == nil and op_spec.bus == nil then
			op_spec.conn = update_deps.conn or deps.conn
		end
	else
		-- Public prototype update commits are HTTP-public but not bus-anonymous:
		-- they borrow the UI service connection supplied by services.ui.service.
		op_spec.conn = update_deps.conn or deps.conn
		if op_spec.conn == nil then
			op_spec.principal = update_deps.principal or deps.principal
			op_spec.connect = update_deps.connect or deps.connect
			op_spec.bus = update_deps.bus or deps.bus
		end
	end

	local st, _rep, result_or_primary = fibers.perform(user_operation.run_op(op_spec))
	if st ~= 'ok' then
		perform_response(owner:reply_error_op(nil, result_or_primary))
		return { status = 'failed', err = result_or_primary }
	end
	local result = result_or_primary
	perform_response(owner:reply_json_op(200, result))
	return { status = 'ok', route = 'update_commit' }
end


local function call_monitor_op(deps, method, payload, timeout)
	local conn = assert(deps.conn, 'monitor UI endpoint requires bus connection')
	return conn:call_op(monitor_rpc_topic(method), payload or {}, { timeout = timeout or deps.command_timeout or 5.0 })
end

local function handle_logs_query(route, owner, deps)
	local payload = { limit = 200, min_level = 'info' }
	if route and route.boot == true then payload.boot = true end
	local reply, err = fibers.perform(call_monitor_op(deps, 'query-logs', payload))
	if reply == nil then
		perform_response(owner:reply_error_op(503, err or 'monitor_unavailable'))
		return { status = 'failed', err = err or 'monitor_unavailable' }
	end
	perform_response(owner:reply_json_op(200, reply))
	return { status = 'ok', route = 'logs_query' }
end

local function handle_logs_follow(scope, owner, deps)
	local reply, err = fibers.perform(call_monitor_op(
		deps,
		'follow-logs',
		{ limit = 200, min_level = 'info', replay = true },
		false
	))
	if reply == nil or reply.ok ~= true or reply.feed == nil then
		perform_response(owner:reply_error_op(503, err or (reply and reply.err) or 'monitor_follow_unavailable'))
		return { status = 'failed', err = err or (reply and reply.err) or 'monitor_follow_unavailable' }
	end
	local feed = reply.feed
	scope:finally(function (_, status, primary)
		if feed and type(feed.close) == 'function' then feed:close(primary or status or 'ui_log_follow_closed') end
	end)
	perform_response(owner:write_headers_op(200, {
		['content-type'] = 'text/event-stream',
		['cache-control'] = 'no-cache',
		['connection'] = 'keep-alive',
	}))
	local encode = deps.encode_json or default_encode_json
	while true do
		local ev, rerr = fibers.perform(feed:recv_op())
		if ev == nil then return { status = 'closed', err = rerr } end
		perform_response(owner:write_chunk_op(sse.frame_event(ev, encode)))
	end
end

local function handle_monitor_profile(scope, owner, ctx, deps)
	local principal = principal_from(ctx, deps)
	if principal == nil then
		perform_response(owner:reply_error_op(401, 'unauthenticated'))
		return { status = 'unauthenticated' }
	end
	local payload, perr = json_body_table(ctx, deps, { require_json_content_type = true })
	if not payload then
		perform_response(owner:reply_error_op(nil, perr))
		return { status = 'bad_request', err = perr }
	end
	local st, _rep, result_or_primary = fibers.perform(user_operation.run_op {
		principal = principal,
		connect = deps.connect,
		bus = deps.bus,
		conn = deps.conn,
		timeout = deps.command_timeout or 5.0,
		run_op = function (_, conn)
			return conn:call_op(monitor_rpc_topic('set-profile'), payload, { timeout = false })
				:wrap(function (value, call_err)
					if value == nil then return nil, call_err or 'upstream_failed' end
					return { value = value }, nil
				end)
		end,
	})
	if st ~= 'ok' then
		perform_response(owner:reply_error_op(nil, result_or_primary))
		return { status = 'failed', err = result_or_primary }
	end
	perform_response(owner:reply_json_op(200, result_or_primary))
	return { status = 'ok', route = 'monitor_profile' }
end

local function handle_command(scope, owner, ctx, route, deps)
	if type(route.topic) ~= 'table' or #route.topic == 0 then
		perform_response(owner:reply_error_op(400, 'bad_request'))
		return { status = 'bad_request', err = 'missing_command_topic' }
	end
	local principal = principal_from(ctx, deps)
	if principal == nil then
		perform_response(owner:reply_error_op(401, 'unauthenticated'))
		return { status = 'unauthenticated' }
	end
	local payload, perr = json_body_table(ctx, deps, { require_json_content_type = true })
	if not payload then
		perform_response(owner:reply_error_op(nil, perr))
		return { status = 'bad_request', err = perr }
	end
	local st, _rep, result_or_primary = fibers.perform(user_operation.run_op {
		principal = principal,
		connect = deps.connect,
		bus = deps.bus,
		conn = deps.conn,
		timeout = deps.command_timeout or 5.0,
		run_op = function (_, conn)
			return conn:call_op(route.topic, payload, { timeout = false })
				:wrap(function (value, call_err)
					if value == nil then return nil, call_err or 'upstream_failed' end
					return { value = value }, nil
				end)
		end,
	})
	if st ~= 'ok' then
		perform_response(owner:reply_error_op(nil, result_or_primary))
		return { status = 'failed', err = result_or_primary }
	end
	local result = result_or_primary
	perform_response(owner:reply_json_op(200, result))
	return { status = 'ok' }
end

local function handle_demo(scope, owner, ctx, route, deps)
    local principal = principal_from(ctx,deps)
    local mutation = route.kind=='demo_submit' or route.kind=='demo_control'
    if not demo.allowed(deps,principal) then
        perform_response(owner:reply_error_op(403,'demo_access_denied'))
        return {status='denied'}
    end
    if mutation and not demo.mutation_allowed(ctx,deps,principal) then
        perform_response(owner:reply_error_op(403,'invalid_origin'))
        return {status='denied'}
    end
    local method = route.kind=='demo_snapshot' and 'snapshot' or
        route.kind=='demo_submit' and 'submit' or 'control'
    local payload={}
    if mutation then
        local err
        payload,err=json_body_table(ctx,deps,{require_json_content_type=true,max_bytes=16384})
        if not payload then
            perform_response(owner:reply_error_op(400,err))
            return {status='invalid_request'}
        end
    end
    local reply,err=fibers.perform(deps.conn:call_op(demo.topic(method),payload,{timeout=5}))
    if not reply then
        perform_response(owner:reply_error_op(503,err or 'demo_service_unavailable'))
        return {status='unavailable'}
    end
    if reply.ok~=true then
        perform_response(owner:reply_json_op(400,{ok=false,error=reply.err or 'demo_request_rejected'},{['cache-control']='no-store'}))
        return {status='rejected'}
    end
    perform_response(owner:reply_json_op(200,{ok=true,result=reply.result},{['cache-control']='no-store'}))
    return {status='ok',route=route.kind}
end

function M.run(scope, ctx, deps)
	deps = deps or {}
	local owner = response_mod.new(ctx, { encode = deps.encode_json or default_encode_json })

	scope:finally(function (_, status, primary)
		resource.terminate_checked(owner, primary or status or 'request_closed', 'HTTP response termination')
	end)

	ensure_request_metadata(ctx)
	local route = routes.decode(ctx)
	local update_disabled = deps.update ~= nil and deps.update.enabled == false
	local update_route = route.kind == 'upload'
		or route.kind == 'update_commit'
		or (route.kind == 'read' and route.query == 'update_status')
	if update_disabled and update_route then
		perform_response(owner:reply_error_op(404, 'not_found'))
		return { status = 'not_found' }
	end

	if route.kind == 'ui_description' then
        if not (deps.demo and deps.demo.enabled == true and deps.demo.loopback == true and deps.ui_description) then
            perform_response(owner:reply_error_op(404, 'not_found'))
            return { status = 'not_found' }
        end
        perform_response(owner:reply_json_op(200, deps.ui_description, { ['cache-control']='no-store' }))
        return { status = 'ok', route = 'ui_description' }
    elseif route.kind=='demo_stream' then
        return demo_ws.run(scope,owner,ctx,deps)
    elseif route.kind=='demo_snapshot' or route.kind=='demo_submit' or route.kind=='demo_control' then
        return handle_demo(scope,owner,ctx,route,deps)
    elseif route.kind == 'read' then
		return handle_read(owner, route, deps)
	elseif route.kind == 'ui_bootstrap' then
		return handle_ui_bootstrap(owner, ctx, deps)
	elseif route.kind == 'ui_stream' then
		return ws.run(scope, owner, ctx, deps)
	elseif route.kind == 'local_ui_bootstrap' then
		return handle_local_ui_bootstrap(owner, deps)
	elseif route.kind == 'gsm_apns_get' then
		return handle_gsm_apns_get(scope, owner, deps)
	elseif route.kind == 'gsm_apns_put' then
		return handle_gsm_apns_put(scope, owner, ctx, deps)
	elseif route.kind == 'diagnostics_stub' then
		return handle_diagnostics_stub(owner)
	elseif route.kind == 'login' then
		return handle_login(owner, ctx, deps)
	elseif route.kind == 'logout' then
		return handle_logout(owner, ctx, deps)
	elseif route.kind == 'session_get' then
		return handle_session_get(owner, ctx, deps)
	elseif route.kind == 'logs_query' then
		return handle_logs_query(route, owner, deps)
	elseif route.kind == 'logs_follow' then
		return handle_logs_follow(scope, owner, deps)
	elseif route.kind == 'monitor_profile' then
		return handle_monitor_profile(scope, owner, ctx, deps)
	elseif route.kind == 'command' then
		return handle_command(scope, owner, ctx, route, deps)
	elseif route.kind == 'update_commit' then
		return handle_update_commit(scope, owner, ctx, deps)
	elseif route.kind == 'upload' then
		local update_deps = deps.update or deps
		if update_deps.require_auth == true then
			local principal = principal_from(ctx, deps)
			if principal == nil then
				perform_response(owner:reply_error_op(401, 'unauthenticated'))
				return { status = 'unauthenticated' }
			end
		end
		return upload.run(scope, owner, ctx, update_deps)
	elseif route.kind == 'sse' then
		return sse.run(scope, owner, route, deps)
	elseif route.kind == 'static' then
		return static.run(scope, owner, route, deps)
	else
		perform_response(owner:reply_error_op(404, 'not_found'))
		return { status = 'not_found' }
	end
end

return M
