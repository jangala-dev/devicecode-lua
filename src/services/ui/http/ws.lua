-- services/ui/http/ws.lua
-- Request-owned UI WebSocket. The HTTP service owns transport and upgrades.
-- This opt-in first cut streams only the existing redacted local-model subset.
-- It is NOT a replacement for Control/Grant-authorised projection.

local fibers = require 'fibers'
local sleep = require 'fibers.sleep'
local sse = require 'services.ui.http.sse'
local local_model = require 'services.ui.local_model'
local security = require 'services.ui.http.security'

local ok_cjson, cjson = pcall(require, 'cjson.safe')
if not ok_cjson then cjson = require 'cjson' end

local M = {}

local function encode(v)
	local text, err = cjson.encode(v)
	if text == nil then error(err or 'ui_ws_encode_failed', 0) end
	return text
end

local function respond(owner, status, err)
	local ok, reason = fibers.perform(owner:reply_error_op(status, err))
	if ok ~= true then error(reason or 'ui_ws_response_failed', 0) end
	return { status = 'failed', err = err }
end

local function terminate_watches(watches, reason)
	for _, watch in ipairs(watches) do
		watch:terminate(reason or 'ui_ws_closed')
	end
end

-- Subscribe before making the synchronous snapshot. No yielding occurs between
-- creating these watches and taking the snapshot; later changes queue up.
local function open_watches(owner, patterns, queue_len)
	local watches = {}
	for _, pattern in ipairs(patterns) do
		local watch, err = owner:watch_open(pattern, {
			replay = false,
			queue_len = queue_len,
			full = 'reject_newest',
		})
		if not watch then
			terminate_watches(watches, err or 'watch_open_failed')
			return nil, err or 'watch_open_failed'
		end
		watches[#watches + 1] = watch
	end
	return watches, nil
end

-- The current HTTP transport serialises stream operations. Do NOT race an
-- active receive_op against watch receives: cancellation of an active stream
-- command terminates the HTTP context. This first cut is send-only, with ping
-- heartbeats and send failures used to detect dead clients.
local function next_event_op(watches, sessions, seen, delay)
	local ops = {}
	for _, watch in ipairs(watches) do ops[#ops + 1] = watch:recv_op() end
	if sessions and type(sessions.changed_op) == 'function' then
		ops[#ops + 1] = sessions:changed_op(seen)
	end
	ops[#ops + 1] = sleep.sleep_op(delay)
	return fibers.first_ready(ops)
end

function M.run(scope, owner, ctx, deps)
	deps = deps or {}
	local cfg = deps.websocket or {}
	if cfg.enabled ~= true then return respond(owner, 404, 'not_found') end
	if not (ctx and type(ctx.upgrade_websocket_op) == 'function') then
		return respond(owner, 501, 'websocket_unavailable')
	end
	if not security.same_origin(ctx, deps.session_cookie_secure) then return respond(owner, 403, 'invalid_origin') end
	local sid = security.session_id(ctx)
	local sessions = deps.sessions
	local session = sid and sessions and sessions:get(sid) or nil
	if not session then return respond(owner, 401, 'unauthenticated') end
	local model = assert(deps.model, 'ui ws requires model')
	local watch_owner = assert(deps.watch_owner, 'ui ws requires watch owner')
	local patterns = sse.default_patterns()
	local watches, werr = open_watches(watch_owner, patterns, cfg.queue_len or 64)
	if not watches then return respond(owner, 503, werr) end
	scope:finally(function (_, status, primary)
		terminate_watches(watches, primary or status or 'ui_ws_closed')
	end)

	local snap = local_model.bootstrap(model:snapshot())
	local body = (deps.encode_json or encode)({
		protocol = 'devicecode.ui.stream/1',
		type = 'snapshot',
		sequence = 0,
		version = snap.version,
		items = snap.items,
	})
	if #body > (cfg.max_snapshot_bytes or 512 * 1024) then
		return respond(owner, 503, 'snapshot_too_large')
	end

	local ws, err = fibers.perform(ctx:upgrade_websocket_op(ctx.headers))
	if ws == nil then error(err or 'websocket_upgrade_failed', 0) end
	scope:finally(function (_, status, primary)
		ws:terminate(primary or status or 'ui_ws_closed')
	end)
	local accepted, aerr = fibers.perform(ws:accept_op())
	if accepted ~= true then error(aerr or 'websocket_accept_failed', 0) end
	local sent, serr = fibers.perform(ws:send_op(body))
	if sent ~= true then error(serr or 'ui_ws_snapshot_send_failed', 0) end

	local sequence = 0
	local last_check = fibers.now()
	while true do
		if not sessions:get(sid) then return { status = 'closed', reason = 'session_expired' } end
		local delay = math.max(0.001, (cfg.session_recheck_s or 15) - (fibers.now() - last_check))
		local seen = type(sessions.version) == 'function' and sessions:version() or nil
		local idx, event, event_err = fibers.perform(next_event_op(watches, sessions, seen, delay))
		if idx and idx <= #watches then
			if event == nil then return { status = 'closed', reason = event_err or 'watch_closed' } end
			local projected = local_model.project_event(event)
			if projected then
				sequence = sequence + 1
				local ok, send_err = fibers.perform(ws:send_op((deps.encode_json or encode)({
					protocol = 'devicecode.ui.stream/1',
					type = 'change',
					sequence = sequence,
					op = projected.op,
					topic = projected.topic,
					payload = projected.payload,
					origin = projected.origin,
				})))
				if ok ~= true then return { status = 'closed', reason = send_err or 'send_failed' } end
			end
		else
			-- Revalidate on session changes and on the heartbeat timer. The
			-- future Control service must also check Grant/Epoch invalidation.
			if not sessions:get(sid) then return { status = 'closed', reason = 'session_expired' } end
			if idx == #watches + 2 or type(sessions.changed_op) ~= 'function' then
				local ok, perr = fibers.perform(ws:send_ping_op('bbx'))
				if ok ~= true then return { status = 'closed', reason = perr or 'ping_failed' } end
				last_check = fibers.now()
			end
		end
	end
end

M.open_watches = open_watches
return M
