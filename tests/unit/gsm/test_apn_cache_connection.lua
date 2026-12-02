local op = require 'fibers.op'
local channel = require 'fibers.channel'
local pulse = require 'fibers.pulse'
local safe = require 'coxpcall'
local binser = require 'shared.binser'
local gsm = require 'services.gsm'
local model = require 'services.gsm.apn_cache'
local run = require 'tests.support.run_virtual_fibers'
local harness = require 'tests.support.time_harness'
local T = {}

local function fixture(fn)
	local original = binser.r
	binser.r = function() return { { ['234'] = { ['10'] = {
		a = { apn = 'first' }, b = { apn = 'working', password = 'test-secret' },
	} } } } end
	local success, err = safe.xpcall(function()
		run.run(function(scope, clock)
			local cache = model.new()
			local state = { attempts = {}, failures = { first = true } }
			local values = { mcc = '234', mnc = '10', imsi = '23410000001', spn = 'Demo', gid1 = 'ab', iccid = '89440001' }
			local current_sub
			local svc = { successful_apn_cache = cache, obs_log = function() end }
			local modem = setmetatable({ cfg = {}, svc = svc, name = 'primary',
				config_pulse = pulse.new(), info_values = { iccid = values.iccid } }, gsm._test.GsmModem)
			modem.cap = {
				get_state_sub = function()
					local events = channel.new(4)
					events:put({ payload = { to = 'registered' } })
					current_sub = events
					return { recv = function() return events:get() end, recv_op = function() return events:get_op() end,
						unsubscribe = function() end }
				end,
				call_control_op = function(_, method, args)
					if method == 'get' then
						if args.field == 'iccid' then assert(args.timescale == math.huge, 'Reuse the refreshed SIM snapshot') end
						return op.always({ ok = true, reason = values[args.field] })
					end
					assert(method == 'connect')
					local apn = args.connection_string:match('apn=([^,]+)')
					state.attempts[#state.attempts + 1] = apn
					if state.on_connect then state.on_connect(modem, apn, current_sub) end
					if state.throttled then return op.always({ ok = false, reason = 'pdn-ipv4-call-throttled' }) end
					if state.failures[apn] then
						current_sub:put({ payload = { to = 'connecting' } })
						if not state.hold_connecting then current_sub:put({ payload = { to = 'registered' } }) end
						return op.always({ ok = false, reason = 'APN rejected' })
					end
					return op.always({ ok = true, reason = '' })
				end,
			}
			local context = assert(model.context(values.iccid, values.mcc, values.mnc, values.imsi, values.spn, values.gid1))
			local function confirm()
				modem.current_state = 'connected'
				modem:_accept_card_state('connected')
				modem:_remember_successful_apn()
			end
			fn(modem, cache, state, context, confirm, scope, clock)
		end)
	end, debug.traceback)
	binser.r = original
	if not success then error(err, 0) end
end

function T.first_success_is_learned_after_connected_and_skips_failed_peer_after_reload()
	fixture(function(modem, cache, state, _, confirm)
		local apn, err = modem:_apn_connect()
		assert(err == '' and apn.apn == 'working', tostring(err) .. ':' .. table.concat(state.attempts, ','))
		assert(table.concat(state.attempts, ',') == 'first,working')
		assert(#cache.records == 0, 'RPC success alone must not persist a preference')
		confirm()
		assert(#cache.records == 1 and cache.records[1].apn == 'working')
		local reloaded = model.new(); reloaded:merge(assert(model.decode(cache:encode())))
		modem.svc.successful_apn_cache = reloaded
		state.attempts = {}
		apn, err = modem:_apn_connect()
		assert(err == '' and apn.apn == 'working' and #state.attempts == 1)
		confirm()
		assert(reloaded.version == 0, 'Unchanged cached success must not write again')
	end)
end

function T.failed_cached_apn_is_evicted_and_normal_candidates_continue_once_each()
	fixture(function(modem, cache, state, context, confirm)
		cache:remember(context, { name = 'builtin-b', rank = 3 }, { apn = 'working' })
		state.failures = { working = true }
		local apn, err = modem:_apn_connect()
		assert(err == '' and apn.apn == 'first', tostring(err) .. ':' .. table.concat(state.attempts, ','))
		assert(table.concat(state.attempts, ',') == 'working,first')
		assert(#cache.records == 0)
		confirm()
		assert(cache.records[1].apn == 'first')
	end)
end

function T.unsettled_attempt_does_not_evict_or_advance_and_cannot_teach_the_following_apn()
	fixture(function(modem, cache, state, context, confirm, scope, clock)
		cache:remember(context, { name = 'builtin-b', rank = 3 }, { apn = 'working' })
		local version = cache.version
		state.failures, state.hold_connecting = { working = true, first = true }, true
		state.on_connect = function(_, apn, events)
			-- If GSM advances prematurely, the original bearer finishes while
			-- the fallback RPC fails: that event must not teach the fallback APN.
			if apn == 'first' then events:put({ payload = { to = 'connected' } }) end
		end
		local result
		assert(scope:spawn(function() result = { modem:_apn_connect() } end))
		harness.flush_ticks(20)
		assert(result == nil, 'Wait for the in-flight bearer to settle')
		clock:advance(3.1)
		harness.flush_ticks(30)
		assert(result and result[1] == nil and result[4] == 'connecting',
			'An unresolved connection must return its last known state instead of advancing APNs')
		assert(table.concat(state.attempts, ',') == 'working')
		assert(cache.version == version and cache.records[1].apn == 'working')
		confirm()
		assert(cache.version == version and cache.records[1].apn == 'working',
			'A late connection must not create a preference for another candidate')
	end)
end

function T.throttling_keeps_six_minute_backoff_and_does_not_discard_working_preference()
	fixture(function(modem, cache, state, context, confirm)
		cache:remember(context, { name = 'builtin-b', rank = 3 }, { apn = 'working' })
		state.throttled = true
		local apn, _, retry = modem:_apn_connect()
		assert(apn == nil and retry == 360 and #state.attempts == 1)
		local version = cache.version
		confirm()
		assert(#cache.records == 1 and cache.version == version)
	end)
end

function T.sim_or_config_changes_during_or_after_connection_cannot_teach_stale_preferences()
	for _, change in ipairs({
		function(m) m:_accept_sim_state('absent') end,
		function(m) m:apply_config({ roaming_allow = true }) end,
		function(m) m.svc.custom_apns = {} end,
		function(m) m.info_values.iccid = '89449999' end,
	}) do
		fixture(function(modem, cache, state, _, confirm)
			state.failures = {}
			state.on_connect = change
			assert(select(2, modem:_apn_connect()) == '')
			confirm()
			assert(#cache.records == 0)
		end)
		fixture(function(modem, cache, state, _, confirm)
			state.failures = {}
			assert(select(2, modem:_apn_connect()) == '')
			change(modem)
			confirm()
			assert(#cache.records == 0)
		end)
	end
end
function T.stale_failure_after_sim_change_does_not_evict_that_sims_working_apn()
	fixture(function(modem, cache, state, context, confirm)
		cache:remember(context, { name = 'builtin-b', rank = 3 }, { apn = 'working' })
		state.failures = { working = true }
		state.on_connect = function(m) m:_accept_sim_state('absent') end
		assert(select(2, modem:_apn_connect()) == '')
		confirm()
		assert(#cache.records == 1 and cache.records[1].apn == 'working', 'Stale work must not modify another SIM epoch')
	end)
end

function T.disabled_modem_uses_normal_order_without_reading_or_modifying_cache()
	fixture(function(modem, cache, state, context, confirm)
		cache:remember(context, { name = 'builtin-b', rank = 3 }, { apn = 'working' })
		local version = cache.version
		local get = modem.cap.call_control_op
		modem.cap.call_control_op = function(cap, method, args)
			assert(method ~= 'get' or args.field ~= 'iccid', 'Disabled caching must not request cache identity')
			return get(cap, method, args)
		end
		modem:apply_config({ apn_cache = false })
		assert(select(2, modem:_apn_connect()) == '')
		assert(table.concat(state.attempts, ',') == 'first,working')
		confirm()
		assert(cache.version == version and cache.records[1].apn == 'working')
		-- The same shared cache is still usable by an enabled modem/configuration.
		modem.cap.call_control_op = get
		modem:apply_config({ apn_cache = true })
		state.attempts = {}
		assert(select(2, modem:_apn_connect()) == '')
		assert(table.concat(state.attempts, ',') == 'working')
	end)
end

function T.disabled_modem_cannot_learn_or_evict_successful_apns()
	fixture(function(modem, cache, state, context, confirm)
		modem:apply_config({ apn_cache = false })
		assert(select(2, modem:_apn_connect()) == '')
		confirm()
		assert(#cache.records == 0)
		cache:remember(context, { name = 'builtin-a', rank = 3 }, { apn = 'first' })
		state.failures = { first = true }
		local version = cache.version
		assert(select(2, modem:_apn_connect()) == '')
		confirm()
		assert(cache.version == version and cache.records[1].apn == 'first')
	end)
end

function T.apn_cache_config_validates_booleans_and_inherits_per_modem()
	local function config(default, known)
		return { schema = 'devicecode.config/gsm/1', modems = { default = default, known = known } }
	end
	local raw = config({ apn_cache = false }, { { imei = 'enabled', apn_cache = true },
		{ id_field = 'device', device = '/dev/modem', apn_cache = false } })
	local cfg, err = gsm._test.normalize_config(raw)
	assert(err == '')
	assert(gsm._test.get_modem_config(cfg, 'enabled', '').apn_cache == true)
	assert(gsm._test.get_modem_config(cfg, 'other', '').apn_cache == false)
	assert(gsm._test.get_modem_config(cfg, 'other', '/dev/modem').apn_cache == false)
	assert(raw.modems.known[1].apn_cache == true)
	local absent = gsm._test.normalize_config(config({}))
	assert(gsm._test.get_modem_config(absent, 'unknown', '').apn_cache ~= false)
	for _, bad in ipairs({ 'false', 0, {} }) do
		assert(select(2, gsm._test.normalize_config(config({ apn_cache = bad })))
			== 'config.modems.default.apn_cache must be a boolean')
		assert(select(2, gsm._test.normalize_config(config({}, { { apn_cache = bad } })))
			== 'config.modems.known[1].apn_cache must be a boolean')
	end
end

return T
