local fibers = require 'fibers'
local channel = require 'fibers.channel'
local run_fibers = require 'tests.support.run_fibers'
local model_mod = require 'services.ui.read_model'
local sessions_mod = require 'services.ui.sessions'
local security = require 'services.ui.http.security'
local request = require 'services.ui.http.request'
local routes = require 'services.ui.http.routes'

local ok_cjson, cjson = pcall(require, 'cjson.safe')
if not ok_cjson then cjson = require 'cjson' end

local M = {}
local function eq(a, b) assert(a == b, tostring(a) .. ' ~= ' .. tostring(b)) end

local function ctx(cookie)
	local out = {
		method = 'GET',
		path = '/api/ui/stream',
		headers = {
			origin = 'http://box.local',
			host = 'box.local',
			cookie = cookie and ('ui_session=' .. cookie) or nil,
		},
		replies = {},
	}
	function out:write_headers_op(status, headers, opts)
		return fibers.always(function()
			self.replies[#self.replies + 1] = { status = status, headers = headers }
			return true
		end):wrap(function(fn) return fn() end)
	end
	function out:write_chunk_op()
		return fibers.always(true)
	end
	function out:terminate(reason)
		self.terminated = reason
		return true
	end
	return out
end

function M.test_route_and_same_origin_rules()
	eq(routes.decode({ method = 'GET', path = '/api/ui/stream' }).kind, 'ui_stream')
	eq(routes.decode({ method = 'POST', path = '/api/ui/stream' }).kind, 'not_found')
	eq(routes.decode({ method = 'GET', path = '/api/ui/bootstrap' }).kind, 'ui_bootstrap')
	local c = ctx()
	assert(security.same_origin(c))
	assert(security.same_origin(c, false))
	assert(not security.same_origin(c, true))
	c.headers.origin = 'https://other.local'
	assert(not security.same_origin(c))
	c.headers.origin = 'null'
	assert(not security.same_origin(c))
	c.headers.origin = 'http://box.local'
	c.headers[':scheme'] = 'https'
	assert(not security.same_origin(c))
	c.headers[':scheme'] = nil
	c.headers.origin = nil
	assert(not security.same_origin(c))
	local cookie = assert(security.session_cookie('sess-ABC_123', true))
	assert(cookie:find('HttpOnly', 1, true))
	assert(cookie:find('; Secure', 1, true))
	assert(not security.session_cookie('bad;foo=bar', true))
	eq(security.cookie({ cookie = 'x=y; ui_session=sess-ABC_123' }, 'ui_session'), 'sess-ABC_123')
end

function M.test_stream_is_disabled_by_default_and_denies_anonymous_before_upgrade()
	run_fibers.run(function(scope)
		local c = ctx()
		local r = request.run(scope, c, { websocket = { enabled = false } })
		eq(r.status, 'failed')
		eq(c.replies[1].status, 404)
		c = ctx()
		-- Supply the upgrade method but no credential; no upgrade is allowed.
		c.upgrade_websocket_op = function() error('unexpected upgrade') end
		r = request.run(scope, c, { websocket = { enabled = true }, sessions = sessions_mod.new() })
		eq(r.status, 'failed')
		eq(c.replies[1].status, 401)
	end)
end

function M.test_snapshot_deltas_and_session_revocation_close_stream()
	run_fibers.run(function(scope)
		local sessions = sessions_mod.new()
		local sid = sessions:create('partner-a').id
		local model = model_mod.new()
		model:set({ 'state', 'net', 'summary' }, { connected = true, raw = { secret = 1 } })
		model:set({ 'raw', 'secrets' }, { private = true })
		local watch_owner = model_mod.new_watches(model)
		local received = channel.new(8)
		local c = ctx(sid)
		local ws = {
			accept_op = function() return fibers.always(true, nil) end,
			send_op = function(_, data)
				return fibers.always(function()
					received:put(cjson.decode(data))
					return true, nil
				end):wrap(function(fn) return fn() end)
			end,
			send_ping_op = function() return fibers.always(true, nil) end,
			terminate = function(self, reason) self.terminated = reason; return true end,
		}
		c.upgrade_websocket_op = function(_, headers)
			assert(headers == c.headers)
			return fibers.always(ws, nil)
		end
		local ended = channel.new(1)
		assert(scope:spawn(function()
			local result = request.run(scope, c, {
				websocket = { enabled = true, queue_len = 32, max_snapshot_bytes = 10240, session_recheck_s = 0.1 },
				model = model, watch_owner = watch_owner, sessions = sessions,
			})
			ended:put(result)
		end))
		local snap = received:get()
		eq(snap.type, 'snapshot')
		eq(snap.sequence, 0)
		assert(snap.items['state/net/summary'])
		assert(not snap.items['raw/secrets'])
		assert(not snap.items['state/net/summary'].payload.raw)
		watch_owner:set({ 'state', 'net', 'summary' }, { connected = false })
		local delta = received:get()
		eq(delta.type, 'change')
		eq(delta.sequence, 1)
		eq(delta.payload.connected, false)
		watch_owner:set({ 'raw', 'secrets' }, { private = 'still hidden' })
		sessions:delete(sid)
		local result = ended:get()
		eq(result.status, 'closed')
		assert(ws.terminated or watch_owner:watch_count() > 0) -- scope finaliser runs on cancellation
	end)
end

return M
