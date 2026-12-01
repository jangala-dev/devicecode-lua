local modes = require 'services.gsm.modes'
local values = require 'services.hal.types.modem_modes'
local gsm = require 'services.gsm'
local op = require 'fibers.op'
local pulse = require 'fibers.pulse'
local channel = require 'fibers.channel'
local sleep = require 'fibers.sleep'
local run_virtual_fibers = require 'tests.support.run_virtual_fibers'
local time_harness = require 'tests.support.time_harness'
local safe = require 'coxpcall'
local T = {}

local function advance(clock, seconds)
	clock:advance(seconds)
	time_harness.flush_ticks(20)
end

local function pair(preferred, allowed)
	local result = assert(values.normalize(preferred, allowed))
	return result
end

local function selected(request, supported, expected)
	local actual = assert(modes.select(request, supported))
	assert(values.equal(actual, expected), values.key(actual) .. ' ~= ' .. values.key(expected))
end

function T.exact_match_ignores_order_and_duplicates()
	local wanted = { preferred = '4g', allowed = { '4g', '3g', '4g' } }
	local exact = pair('4g', { '3g', '4g' })
	selected(wanted, { pair('4g', { '2g', '3g', '4g' }), exact }, exact)
end

function T.same_preference_with_different_allowed_generations_is_rejected()
	local narrow = pair('4g', { '4g' })
	local broad = pair('4g', { '2g', '3g', '4g' })
	assert(modes.select(pair('4g', { '3g', '4g' }), { broad, narrow }) == nil)
	assert(modes.select(pair('4g', { '3g', '4g' }), { narrow, broad }) == nil)
	assert(modes.select(pair('4g', { '4g', '5g' }), { broad }) == nil)
end

function T.same_allowed_generations_with_different_preference_is_rejected()
	local allowed = { '3g', '4g' }
	assert(modes.select(pair('4g', allowed), { pair('3g', allowed), pair('none', allowed) }) == nil)
	assert(modes.select(pair('none', allowed), { pair('4g', allowed) }) == nil)
	assert(modes.select(pair('4g', { '3g' }), { pair('4g', allowed) }) == nil)
end

function T.single_generation_accepts_equivalent_preference_but_never_changes_the_mask()
	local request = pair('5g', { '4g', '5g' })
	local automatic = pair('none', { '4g', '5g' })
	local single = pair('none', { '5g' })
	assert(modes.select(request, { automatic, single }) == nil)
	selected(pair('5g', { '5g' }), { single }, single)
	assert(modes.select(request, { automatic, pair('4g', { '4g', '5g' }) }) == nil)
	selected(pair('none', { '5g' }), { automatic, single }, single)
end

function T.config_inherits_fields_but_replaces_allowed_list_without_mutation()
	local cfg = { modems = {
		default = { cellular_modes = { preferred = '4g', allowed = { '2g', '3g', '4g' }, startup_timeout_s = 60 } },
		known = { { imei = 'one', cellular_modes = { allowed = { '4g' } } },
			{ imei = 'two', cellular_modes = { preferred = '3g', startup_timeout_s = 30 } } },
	} }
	local one = gsm._test.get_modem_config(cfg, 'one', '')
	assert(one.cellular_modes.preferred == '4g' and #one.cellular_modes.allowed == 1)
	assert(one.cellular_modes.startup_timeout_s == 60)
	one.cellular_modes.allowed[1] = '5g'
	local two = gsm._test.get_modem_config(cfg, 'two', '')
	assert(two.cellular_modes.preferred == '3g' and #two.cellular_modes.allowed == 3)
	assert(two.cellular_modes.startup_timeout_s == 30)
	local unknown = gsm._test.get_modem_config(cfg, 'other', '')
	unknown.cellular_modes.allowed[1] = '5g'
	assert(cfg.modems.default.cellular_modes.allowed[1] == '2g')
	assert(cfg.modems.known[1].cellular_modes.allowed[1] == '4g')
end

function T.initial_search_band_validates_and_inherits_per_modem()
	local cfg = { schema = 'devicecode.config/gsm/1', modems = {
		default = { init_search_band = '4g' },
		known = { { imei = 'one', init_search_band = false }, { imei = 'two', init_search_band = '3g' } },
	} }
	local normalized, err = gsm._test.normalize_config(cfg)
	assert(err == '', err)
	assert(gsm._test.get_modem_config(normalized, 'one', '').init_search_band == false)
	assert(gsm._test.get_modem_config(normalized, 'two', '').init_search_band == '3g')
	assert(gsm._test.get_modem_config(normalized, 'unknown', '').init_search_band == '4g')
	for _, invalid in ipairs({ true, 4, 'LTE', {} }) do
		cfg.modems.known[1].init_search_band = invalid
		local _, reason = gsm._test.normalize_config(cfg)
		assert(reason:find('init_search_band', 1, true))
	end
end

local function modem_fixture(request, current, supported)
	local state = { current = current, supported = supported, writes = 0, reads = 0, logs = {}, calls = {} }
	local modem = setmetatable({ name = 'primary', cfg = { cellular_modes = request },
		config_pulse = pulse.new(),
		svc = { obs_log = function(_, _, payload)
			if type(payload) == 'table' then state.logs[payload.what] = payload end
		end },
		cap = { call_control_op = function(_, method, opts)
			state.calls[#state.calls + 1] = method == 'get' and opts.field or method
			if method == 'set_signal_update_freq' then return op.always({ ok = true }) end
			if method == 'get' then
				state.reads = state.reads + 1
				if state.read_failure then return op.always({ ok = false, reason = 'read failed' }) end
				if opts.field == 'modem_state' and state.refresh_failure then
					return op.always({ ok = false, reason = 'state refresh failed' })
				end
				local result = ({ supported_modes = state.supported, current_modes = state.current,
					modem_state = state.modem_state or 'registered' })[opts.field]
				return op.always({ ok = true, reason = result })
			end
			assert(method == 'set_modes')
			state.writes = state.writes + 1
			if state.write_failure then return op.always({ ok = false, reason = 'write failed' }) end
			if not state.mismatch then state.current = pair(opts.preferred, opts.allowed) end
			return op.always({ ok = true })
		end },
	}, gsm._test.GsmModem)
	return modem, state
end

function T.reconcile_applies_exact_match_verifies_and_does_not_repeat_writes()
	run_virtual_fibers.run_auto(function()
		local target = pair('4g', { '4g' })
		local modem, state = modem_fixture(target, pair('none', { '3g' }), { target })
		local settled, wrote = modem:_reconcile_modes()
		assert(settled and wrote and state.writes == 1)
		assert(state.logs.cellular_modes_applied)
		settled, wrote = modem:_reconcile_modes()
		assert(settled and not wrote and state.writes == 1)
		modem:apply_config({})
		local reads = state.reads
		assert(modem:_reconcile_modes())
		assert(state.reads == reads and state.writes == 1)
	end)
end

function T.invalid_and_unsupported_settings_leave_modes_unchanged()
	run_virtual_fibers.run_auto(function()
		for _, request in ipairs({ false, {}, { preferred = 'lte', allowed = { '4g' } },
			{ preferred = '4g', allowed = {} }, pair('2g', { '2g' }),
			pair('4g', { '3g', '4g' }), pair('none', { '3g', '4g' }), pair('4g', { '3g' }) }) do
			local current = pair('none', { '3g', '4g' })
			local modem, state = modem_fixture(request, current,
				{ pair('4g', { '4g' }), pair('none', { '4g' }), pair('none', { '5g' }) })
			local settled, wrote = modem:_reconcile_modes()
			assert(settled and not wrote and state.writes == 0 and state.current == current)
			assert(state.logs.cellular_modes_invalid or state.logs.cellular_modes_unsupported)
		end
	end)
end

function T.read_write_and_verification_failures_remain_pending()
	run_virtual_fibers.run_auto(function()
		local target = pair('4g', { '3g', '4g' })
		for _, failure in ipairs({ 'read_failure', 'write_failure', 'mismatch' }) do
			local modem, state = modem_fixture(target, pair('none', { '3g', '4g' }), { target })
			state[failure] = true
			assert(not modem:_reconcile_modes())
			state[failure] = false
			assert(modem:_reconcile_modes())
			assert(values.equal(state.current, target))
		end
	end)
end

local function loop_fixture(scope, autoconnect)
	local target = pair('4g', { '4g' })
	local modem, state = modem_fixture(target, pair('none', { '3g', '4g' }), { target })
	-- These loop tests cover runtime policy updates and APN cooldowns after
	-- initial acquisition. Startup ordering/failures have their own fixture.
	modem.mode_startup = { complete = true }
	modem.cfg.autoconnect = autoconnect
	local events = channel.new(8)
	local connections = channel.new(8)
	modem.cap.get_state_sub = function(_, name)
		return {
			recv_op = function()
				if name == 'card' then return events:get_op() end
				return sleep.sleep_op(math.huge)
			end,
			unsubscribe = function() end,
		}
	end
	modem._emit_metric = function() end
	modem._publish_uplink_state = function() end
	modem._apn_connect = function()
		connections:put('connect')
		return nil, '', nil
	end
	modem.domain = { retain = function() end }
	modem.svc.obs_event = function() end
	modem.svc.custom_apns = {}
	scope:spawn(function() modem:_autoconnect_loop() end)
	return modem, state, events, connections
end

function T.control_loop_applies_without_autoconnect_and_handles_live_changes_and_recovery()
	run_virtual_fibers.run_auto(function(scope)
		local modem, state, events = loop_fixture(scope, false)
		state.modem_state = 'connected'
		events:put({ payload = { to = 'connected' } })
		sleep.sleep(0.01)
		assert(state.writes == 1)
		state.supported[#state.supported + 1] = pair('5g', { '5g' })
		modem:apply_config({ autoconnect = false, cellular_modes = pair('5g', { '5g' }) })
		sleep.sleep(0.01)
		assert(state.writes == 2 and state.current.allowed[1] == '5g')
		modem:apply_config({ autoconnect = false, cellular_modes = pair('5g', { '4g', '5g' }) })
		-- Unsupported allowed pair leaves the current setting unchanged.
		sleep.sleep(0.01)
		assert(state.writes == 2 and state.current.preferred == '5g' and #state.current.allowed == 1)
		assert(state.logs.cellular_modes_unsupported)
		modem:apply_config({ autoconnect = false, cellular_modes = pair('5g', { '5g' }) })
		sleep.sleep(0.01)
		assert(state.writes == 2)
		state.current = pair('none', { '3g', '4g' })
		events:put({ payload = { to = 'failed' } })
		events:put({ payload = { to = 'disabled' } })
		sleep.sleep(0.01)
		assert(state.writes == 3)
	end)
end

function T.control_loop_refreshes_state_before_connecting_and_defers_locked_modem()
	run_virtual_fibers.run_auto(function(scope)
		local _, state, events, connections = loop_fixture(scope, true)
		events:put({ payload = { to = 'initializing' } })
		sleep.sleep(0.01)
		assert(state.writes == 0)
		events:put({ payload = { to = 'locked' } })
		sleep.sleep(0.01)
		assert(state.writes == 0)
		state.modem_state = 'searching'
		events:put({ payload = { to = 'registered' } })
		sleep.sleep(0.01)
		assert(state.writes == 1)
		assert(state.calls[#state.calls] == 'modem_state')
		events:put({ payload = { to = 'registered' } })
		assert(connections:get() == 'connect')
	end)
end

function T.failed_state_refresh_prevents_connecting_from_a_queued_state_event()
	run_virtual_fibers.run_auto(function(scope)
		local modem, state, events = loop_fixture(scope, true)
		local connects = 0
		modem._apn_connect = function() connects = connects + 1; return nil, '', nil end
		state.refresh_failure = true
		events:put({ payload = { to = 'registered' } })
		sleep.sleep(0.01)
		assert(state.writes == 1 and state.logs.cellular_modes_state_refresh_failed)
		events:put({ payload = { to = 'registered' } })
		sleep.sleep(0.01)
		assert(connects == 0)
	end)
end

function T.state_refresh_recovery_connects_without_an_apn_retry_deadline()
	run_virtual_fibers.run(function(scope, clock)
		local modem, state, events = loop_fixture(scope, true)
		local connects = 0
		modem._apn_connect = function() connects = connects + 1; return nil, '', nil end
		state.refresh_failure = true
		events:put({ payload = { to = 'registered' } })
		advance(clock, 0.01)
		assert(state.writes == 1 and state.logs.cellular_modes_state_refresh_failed)
		events:put({ payload = { to = 'registered' } })
		advance(clock, 0.01)
		assert(connects == 0)

		-- No APN attempt has run, so there is no APN retry timer to rescue the loop.
		state.refresh_failure = false
		advance(clock, 20.05)
		assert(modem.current_state == 'registered')
		assert(connects == 1, 'state-read recovery must connect without another event or APN timer')
		assert(state.writes == 1, 'retry the state read without rewriting already-applied modes')
	end)
end

function T.state_refresh_recovery_preserves_a_future_apn_retry_deadline()
	run_virtual_fibers.run(function(scope, clock)
		local modem, state, events = loop_fixture(scope, true)
		local connects = 0
		modem._apn_connect = function()
			connects = connects + 1
			return nil, 'throttled', 360
		end
		state.write_failure = true
		events:put({ payload = { to = 'registered' } })
		advance(clock, 0.01)
		assert(connects == 1)
		local apn_deadline = clock:monotonic() + 360

		state.write_failure, state.refresh_failure = false, true
		advance(clock, 20.05)
		assert(state.writes == 2 and state.logs.cellular_modes_state_refresh_failed)
		assert(connects == 1)

		state.refresh_failure = false
		advance(clock, 20.05)
		assert(modem.current_state == 'registered')
		assert(connects == 1, 'state-read recovery must not shorten the APN backoff')
		assert(state.writes == 2, 'recovery should not rewrite already-applied modes')
		advance(clock, apn_deadline - clock:monotonic() - 0.01)
		assert(connects == 1, 'the original APN cooldown must still be active just before expiry')
		advance(clock, 0.02)
		assert(connects == 2, 'connecting must resume at the original APN deadline')
	end)
end

function T.state_event_recovery_preserves_and_resumes_the_apn_retry_deadline()
	local named_choice = op.named_choice
	local ok, err = safe.pcall(function()
		-- Force recovery to come from a state event, leaving the APN timer active.
		op.named_choice = function(choices)
			if choices.modes_retry then choices.modes_retry = sleep.sleep_op(math.huge) end
			return named_choice(choices)
		end
		run_virtual_fibers.run(function(scope, clock)
			local modem, state, events = loop_fixture(scope, true)
			local connects, refresh_reads = 0, 0
			modem._apn_connect = function()
				connects = connects + 1
				if connects == 1 then return nil, 'retry later', 50 end
				return nil, '', nil
			end
			local control = modem.cap.call_control_op
			modem.cap.call_control_op = function(self, method, opts)
				if method == 'get' and opts.field == 'modem_state' then refresh_reads = refresh_reads + 1 end
				return control(self, method, opts)
			end
			state.write_failure = true
			events:put({ payload = { to = 'registered' } })
			advance(clock, 0.01)
			assert(connects == 1 and state.writes == 1)
			local apn_deadline = clock:monotonic() + 50
			local initial_refresh_reads = refresh_reads

			state.write_failure, state.refresh_failure = false, true
			advance(clock, 20.05)
			events:put({ payload = { to = 'registered' } })
			advance(clock, 0.01)
			assert(state.writes == 2 and state.logs.cellular_modes_state_refresh_failed)
			assert(refresh_reads == initial_refresh_reads + 1)

			state.refresh_failure = false
			advance(clock, 20.05)
			events:put({ payload = { to = 'registered' } })
			advance(clock, 0.01)
			assert(refresh_reads == initial_refresh_reads + 2, 'the state event must recover the failed state read')
			assert(connects == 1, 'state-event recovery must not preempt the APN cooldown')
			assert(state.writes == 2, 'state recovery must not rewrite already-applied modes')

			advance(clock, apn_deadline - clock:monotonic() - 0.01)
			assert(connects == 1, 'state recovery must retain the original deadline right up to expiry')
			advance(clock, 0.02)
			assert(connects == 2, 'the original APN deadline must resume connecting without another event')
		end)
	end)
	op.named_choice = named_choice
	assert(ok, err)
end

function T.mode_retry_does_not_preempt_apn_backoff()
	run_virtual_fibers.run(function(scope, clock)
		local modem, state, events = loop_fixture(scope, true)
		local connects = 0
		modem._apn_connect = function()
			connects = connects + 1
			return nil, 'throttled', 360
		end
		state.write_failure = true
		events:put({ payload = { to = 'registered' } })
		advance(clock, 0.01)
		assert(state.writes == 1 and connects == 1)
		local apn_deadline = clock:monotonic() + 360
		state.write_failure = false
		advance(clock, 20.05)
		assert(state.writes == 2, 'mode settings should retry without a state event')
		assert(connects == 1, 'mode retry must preserve the APN backoff')
		assert(state.current.preferred == '4g')
		advance(clock, apn_deadline - clock:monotonic() - 0.01)
		assert(connects == 1, 'the original APN cooldown must still be active just before expiry')
		advance(clock, 0.02)
		assert(connects == 2, 'connecting must resume at the original APN deadline')
	end)
end

function T.expired_apn_retry_waits_for_failed_mode_state_refresh_to_recover()
	run_virtual_fibers.run(function(scope, clock)
		local modem, state, events = loop_fixture(scope, true)
		local connects = 0
		modem._apn_connect = function()
			connects = connects + 1
			if connects == 1 then return nil, 'retry later', 30 end
			return nil, '', nil
		end
		state.write_failure = true
		events:put({ payload = { to = 'registered' } })
		advance(clock, 0.01)
		assert(connects == 1)
		state.write_failure, state.refresh_failure = false, true
		-- Preserve the production ordering: the mode retry is due at 20 seconds,
		-- before the APN retry becomes due at 30 seconds.
		advance(clock, 20.05)
		advance(clock, 10)
		assert(connects == 1 and state.logs.cellular_modes_state_refresh_failed)
		state.refresh_failure = false
		advance(clock, 10.05)
		assert(connects == 2, 'APN retry should resume after fresh modem state is available')
	end)
end

return T
