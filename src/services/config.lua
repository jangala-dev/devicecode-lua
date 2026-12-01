-- services/config.lua
--
-- Config service (strict protocol):
--  - discovers HAL via retained svc/hal/announce
--  - reads a single JSON blob from HAL (string) in strict shape:
--        { <svc>: { rev: int, data: table }, ... }
--  - publishes retained cfg/<svc> with { rev=int, data=table }
--  - accepts updates only on:
--        cmd/config/set with payload { service = <svc>, data = table }
--
-- Persisted state location (within HAL):
--   ns  = "config"
--   key = "services"

-- services/config.lua

local fibers       = require 'fibers'
local sleep        = require 'fibers.sleep'
local pulse        = require 'fibers.pulse'

local perform      = fibers.perform
local named_choice = fibers.named_choice

local base         = require 'devicecode.service_base'
local codec        = require 'services.config.codec'
local state        = require 'services.config.state'

local cap_sdk      = require 'services.hal.sdk.cap'

local M            = {}

function M.start(conn, opts)
	opts = opts or {}
	local svc = base.new(conn, { name = opts.name or 'config', env = opts.env })

	local timings = opts.timings or {}

	local function numopt(name, default)
		local v = timings[name]
		return (type(v) == 'number') and v or default
	end

	local hal_wait_timeout_s      = numopt('hal_wait_timeout_s', 60)
	local heartbeat_s             = numopt('heartbeat_s', 30.0)

	local persist_debounce_s      = numopt('persist_debounce_s', 0.25)
	local persist_max_delay_s     = numopt('persist_max_delay_s', 5.0)
	local persist_retry_initial_s = numopt('persist_retry_initial_s', 1.0)
	local persist_retry_max_s     = numopt('persist_retry_max_s', 30.0)

	svc:obs_state('boot', { at = svc:wall(), ts = svc:now(), state = 'entered' })
	svc:obs_log('debug', 'service start() entered')
	svc:status('starting')

	svc:spawn_heartbeat(heartbeat_s, 'tick')

	local config_cap_monitor = cap_sdk.new_cap_listener(svc.conn, 'fs', 'config')
	local config_cap, ferr = config_cap_monitor:wait_for_cap({
		timeout = hal_wait_timeout_s
	})

	if ferr ~= "" then
		svc:status('failed', { reason = 'fs cap monitor: ' .. ferr })
		svc:obs_log('error', { what = 'start_failed', err = 'fs cap monitor: ' .. tostring(ferr) })
		error('config: failed to discover fs capability: ' .. tostring(ferr), 0)
	end

	if not config_cap then
		svc:status('failed', { reason = 'fs cap not found' })
		svc:obs_log('error', { what = 'start_failed', err = 'fs cap not found' })
		error('config: failed to discover fs capability', 0)
	end

	local STATE_KEY = os.getenv('CONFIG_TARGET') or error('CONFIG_TARGET env var must be set to load inital config')

	-- current[svc] = { rev=int, data=table }
	local current   = {}

	local function count_current()
		local n = 0
		local keys = {}
		for k in pairs(current or {}) do n = n + 1; keys[#keys + 1] = tostring(k) end
		table.sort(keys)
		return n, table.concat(keys, ',')
	end

	local function log_config_summary(reason)
		local n, keys = count_current()
		if reason == 'loaded' then
			svc:info('config_loaded', {
				summary = string.format('config loaded target=%s services=%d', tostring(STATE_KEY), n),
				reason = reason,
				target = STATE_KEY,
				services = n,
			})
		else
			svc:info('config_summary', {
				summary = string.format('config summary target=%s services=%d', tostring(STATE_KEY), n),
				reason = reason,
				target = STATE_KEY,
				services = n,
				keys = keys ~= '' and keys or nil,
			})
		end
	end

	local function publish_all_retained()
		return state.publish_all_retained(conn, svc, current)
	end

	local function load_from_hal()
		svc:obs_event('load_begin', { key = STATE_KEY })

		local reply, read_err = config_cap:call_control(
			'read',
			cap_sdk.args.new.FilesystemReadOpts(STATE_KEY .. '.json')
		)
		if not reply then
			svc:obs_log('error', { what = 'load_failed', err = tostring(read_err) })
			current = {}
			publish_all_retained()
			svc:obs_event('load_end', { ok = false, reason = 'call_failed' })
			return true
		end
		if reply.ok ~= true then
			svc:obs_log('error', { what = 'load_failed', err = tostring(reply.reason or 'hal read failed') })
			current = {}
			publish_all_retained()
			svc:obs_event('load_end', { ok = false, reason = 'hal_error' })
			return true
		end

		local blob = reply.reason
		local decoded, derr = codec.decode_blob_strict(blob or '')
		if not decoded then
			svc:status('degraded', { reason = 'invalid config JSON', err = tostring(derr) })
			svc:obs_log('error', { what = 'decode_failed', err = tostring(derr) })
			current = {}
			publish_all_retained()
			svc:obs_event('load_end', { ok = false, reason = tostring(derr) })
			return true
		end

		current = decoded
		publish_all_retained()
		log_config_summary('loaded')
		svc:obs_event('load_end', { ok = true })
		return true
	end

	load_from_hal()

	local state_cap_monitor = cap_sdk.new_cap_listener(svc.conn, 'fs', 'state')
	local state_cap, serr = state_cap_monitor:wait_for_cap({
		timeout = hal_wait_timeout_s
	})

	if serr ~= "" then
		svc:status('failed', { reason = 'state cap monitor: ' .. serr })
		svc:obs_log('error', { what = 'start_failed', err = 'state cap monitor: ' .. tostring(serr) })
		error('config: failed to discover state fs capability: ' .. tostring(serr), 0)
	end

	if not state_cap then
		svc:status('failed', { reason = 'state cap not found' })
		svc:obs_log('error', { what = 'start_failed', err = 'state cap not found' })
		error('config: failed to discover state fs capability', 0)
	end

	-- Debounced persistence worker (coalesces writes).
	local p              = pulse.new()
	local dirty          = false
	local flush_at       = math.huge
	local flush_deadline = math.huge

	local debounce_s     = persist_debounce_s
	local max_delay_s    = persist_max_delay_s

	local retry_s        = persist_retry_initial_s
	local retry_max_s    = persist_retry_max_s

	local function mark_dirty(reason)
		local n = svc:now()
		dirty = true
		flush_at = n + debounce_s
		if flush_deadline == math.huge then
			flush_deadline = n + max_delay_s
		end
		p:signal()
		svc:obs_event('persist_dirty', { reason = reason, at = svc:wall(), ts = svc:now() })
	end

	local function persist_snapshot(reason)
		local blob, berr = codec.encode_blob(current)
		if not blob then
			svc:obs_log('error', { what = 'persist_encode_failed', err = tostring(berr) })
			svc:obs_event('persist_end', { ok = false, err = tostring(berr), phase = 'encode' })
			return nil, berr
		end

		svc:obs_event('persist_begin', { key = STATE_KEY, reason = reason, bytes = #blob })

		local reply, wr_err = state_cap:call_control(
			'write',
			cap_sdk.args.new.FilesystemWriteOpts(STATE_KEY .. '.json', blob)
		)
		if not reply then
			svc:obs_log('error', { what = 'persist_failed', err = tostring(wr_err) })
			svc:obs_event('persist_end', { ok = false, err = tostring(wr_err) })
			return nil, wr_err
		end
		if reply.ok ~= true then
			local e = tostring(reply.reason or 'hal write failed')
			svc:obs_log('error', { what = 'persist_failed', err = e })
			svc:obs_event('persist_end', { ok = false, err = e })
			return nil, e
		end

		svc:obs_event('persist_end', { ok = true })
		log_config_summary('persisted')
		return true, nil
	end

	fibers.spawn(function()
		local seen = p:version()
		while true do
			if dirty then
				local due = math.min(flush_at, flush_deadline)
				local dt = due - svc:now()
				if dt <= 0 then
					local ok, err = persist_snapshot('debounced_flush')
					if ok then
						dirty = false
						flush_at = math.huge
						flush_deadline = math.huge
						retry_s = 1.0
						svc:status('running')
					else
						local n = svc:now()
						flush_at = n + retry_s
						-- The deadline bounds coalescing before a write attempt. Once
						-- attempted, an expired deadline must not bypass retry backoff.
						flush_deadline = math.huge
						retry_s = math.min(retry_s * 2, retry_max_s)
						svc:status('degraded', { reason = 'persist_failed', err = tostring(err) })
					end
				else
					local which, a, b = perform(named_choice {
						changed = p:changed_op(seen),
						timer   = sleep.sleep_op(dt):wrap(function() return true end),
					})
					if which == 'changed' then
						local v, r = a, b
						if v == nil and r ~= nil then return end
						seen = v or seen
					end
				end
			else
				local v, r = perform(p:changed_op(seen))
				if v == nil and r ~= nil then return end
				seen = v or seen
			end
		end
	end)

	local set_ep = conn:bind({ 'cmd', 'config', 'set' }, { queue_len = 50 })
	svc:obs_log('debug', 'bound cmd/config/set')

	svc:status('running')
	svc:obs_log('debug', 'service running')

	while true do
		local req, err = perform(set_ep:recv_op())
		if not req then
			svc:status('stopped', { reason = err })
			svc:obs_log('warn', { what = 'endpoint_ended', err = tostring(err) })
			return
		end

		local payload = req.payload
		local service = type(payload) == 'table' and payload.service or nil
		local ok, uerr = state.set_service(current, conn, svc, mark_dirty, service, payload, req)

		if ok then
			req:reply({ ok = true, persisted = false })
		else
			req:fail(tostring(uerr))
			svc:obs_log('warn', { what = 'set_rejected', service = tostring(service), err = tostring(uerr) })
		end
	end
end

return M
