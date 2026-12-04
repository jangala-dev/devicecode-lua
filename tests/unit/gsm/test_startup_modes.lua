local gsm = require 'services.gsm'
local fibers = require 'fibers'
local modes = require 'services.gsm.modes'
local values = require 'services.hal.types.modem_modes'
local op = require 'fibers.op'
local pulse = require 'fibers.pulse'
local channel = require 'fibers.channel'
local sleep = require 'fibers.sleep'
local runfibers = require 'tests.support.run_virtual_fibers'
local harness = require 'tests.support.time_harness'
local T = {}

local function pair(preferred, allowed)
	local result = assert(values.normalize(preferred, allowed))
	return result
end

local function advance(clock, seconds)
	clock:advance(seconds)
	harness.flush_ticks(40)
end

local function fixture(scope, opts)
	opts = opts or {}
	if opts.init_search_band == nil and not opts.absent then opts.init_search_band = '4g' end
	local full = opts.full or pair('5g', { '3g', '4g', '5g' })
	full.startup_timeout_s = opts.timeout or 2
	if opts.default_timeout then full.startup_timeout_s = nil end
	local state = {
		current = opts.current or full, modem_state = opts.state or 'disabled',
		fail_write = opts.fail_write,
		writes = {}, enables = 0, connects = 0, listens = 0, operations = {}, logs = {}, log_counts = {},
		supported = opts.supported or { full, pair('none', { '4g' }), pair('none', { '3g' }) },
	}
	local events = channel.new(16)
	local modem = setmetatable({ name = 'primary', current_state = nil,
		cfg = { autoconnect = opts.autoconnect == true, cellular_modes = full, init_search_band = opts.init_search_band },
		config_pulse = pulse.new(), domain = { retain = function() end },
		svc = { obs_log = function(_, _, entry)
			if type(entry) == 'table' then
				state.logs[entry.what] = entry
				state.log_counts[entry.what] = (state.log_counts[entry.what] or 0) + 1
			end
		end, obs_event = function() end },
	}, gsm._test.GsmModem)
	modem.cap = {
		get_state_sub = function(_, field)
			return {
				recv_op = function()
					return field == 'card' and events:get_op() or sleep.sleep_op(math.huge)
				end,
				unsubscribe = function() end,
			}
		end,
		call_control_op = function(_, method, args)
			state.operations[#state.operations + 1] = method
			if method == 'get' then
				if state.on_get then state.on_get(args.field, modem) end
				return op.always({ ok = true, reason = ({
					supported_modes = state.supported, current_modes = state.current,
					modem_state = state.modem_state,
				})[args.field] })
			elseif method == 'set_modes' then
				state.writes[#state.writes + 1] = pair(args.preferred, args.allowed)
				if state.fail_write then return op.always({ ok = false, reason = 'write failed' }) end
				state.current = pair(args.preferred, args.allowed)
				if state.on_write then state.on_write() end
			elseif method == 'enable' then state.enables = state.enables + 1
			elseif method == 'listen_for_sim' then
				state.listens = state.listens + 1
				if state.fail_listen then return op.always({ ok = false, reason = 'listen failed' }) end
			end
			return op.always({ ok = true })
		end,
	}
	modem._publish_uplink_state = function() end
	modem._emit_metric = function() end
	modem._configure_pdp = function() return false, 'pdp_not_supported' end
	modem._pdp_owner_active = function() return true end
	modem._apn_connect = function()
		state.connects = state.connects + 1
		return nil, 'retry later', 360
	end
	state.push = function(next_state)
		state.modem_state = next_state
		events:put({ payload = { to = next_state } })
	end
	assert(scope:spawn(function() modem:_autoconnect_loop() end))
	state.push(state.modem_state)
	harness.flush_ticks(40)
	return modem, state
end

function T.absent_or_false_search_band_applies_full_policy_without_a_window()
	for _, opts in ipairs({ { absent = true }, { init_search_band = false } }) do
		runfibers.run(function(scope, clock)
			opts.current = pair('none', { '3g' })
			opts.autoconnect = true
			local modem, state = fixture(scope, opts)
			assert(#state.current.allowed == 3 and state.current.preferred == '5g')
			assert(#state.writes == 1 and state.enables == 1 and modem.mode_startup.complete)
			advance(clock, 61)
			assert(#state.writes == 1 and not state.logs.cellular_modes_startup_started)
		end)
	end
end

function T.configured_3g_is_used_and_removing_the_flag_restores_full_modes()
	runfibers.run(function(scope, clock)
		local modem, state = fixture(scope, { init_search_band = '3g' })
		assert(#state.current.allowed == 1 and state.current.allowed[1] == '3g')
		assert(state.log_counts.cellular_modes_startup_started == 1)
		modem:apply_config({ cellular_modes = modem.cfg.cellular_modes })
		advance(clock, 0.01)
		assert(#state.current.allowed == 3 and modem.mode_startup.complete)
		advance(clock, 3)
		assert(#state.writes == 2)
	end)
end

function T.removing_flag_during_read_does_not_apply_stale_restriction()
	runfibers.run(function(scope, clock)
		local modem, state = fixture(scope)
		modem.mode_startup = nil
		state.current = pair('5g', { '3g', '4g', '5g' })
		state.writes = {}
		state.on_get = function(field)
			if field ~= 'current_modes' then return end
			state.on_get = nil
			modem:apply_config({ cellular_modes = modem.cfg.cellular_modes })
		end
		modem:apply_config({ init_search_band = '4g', cellular_modes = modem.cfg.cellular_modes })
		advance(clock, 0.01)
		assert(#state.writes == 0 and #state.current.allowed == 3)
	end)
end

function T.startup_selects_only_the_highest_allowed_generation_below_5g()
	local supported = {}
	for _, gen in ipairs({ '2g', '3g', '4g', '5g' }) do
		supported[#supported + 1] = pair('none', { gen })
	end
	for _, case in ipairs({
		{ { '2g', '3g', '4g', '5g' }, '4g' },
		{ { '3g', '5g' }, '3g' }, { { '2g', '5g' }, '2g' },
		{ { '2g', '3g' }, '3g' }, { { '4g' }, '4g' }, { { '5g' }, '5g' },
	}) do
		local selected = assert(modes.startup(pair('none', case[1]), supported))
		assert(#selected.allowed == 1 and selected.allowed[1] == case[2])
	end
	assert(modes.startup(pair('5g', { '4g', '5g' }), { pair('none', { '3g' }) }) == nil)
end

function T.startup_is_applied_before_enable_and_connection_restores_the_full_policy()
	runfibers.run(function(scope, clock)
		local _, state = fixture(scope, { autoconnect = true })
		assert(values.equal(state.current, pair('none', { '4g' })), 'startup must exclude 3G and 5G')
		assert(state.enables == 1)
		local write, enable
		for i, operation in ipairs(state.operations) do
			if operation == 'set_modes' then write = write or i end
			if operation == 'enable' then enable = enable or i end
		end
		assert(write < enable)
		state.push('connected')
		advance(clock, 0.01)
		assert(values.equal(state.current, pair('5g', { '3g', '4g', '5g' })))
		assert(#state.writes == 2)
		state.push('disabled')
		advance(clock, 0.01)
		assert(#state.writes == 2, 'ordinary recovery must retain the full policy')
	end)
end

function T.timeout_restores_full_modes_without_another_state_event()
	runfibers.run(function(scope, clock)
		local _, state = fixture(scope)
		advance(clock, 1.99)
		assert(#state.writes == 1 and state.current.allowed[1] == '4g')
		advance(clock, 0.02)
		assert(#state.writes == 2 and #state.current.allowed == 3)
		advance(clock, 10)
		assert(#state.writes == 2)
	end)
end

function T.startup_never_introduces_an_excluded_generation()
	runfibers.run(function(scope, clock)
		local full = pair('5g', { '3g', '5g' })
		local _, state = fixture(scope, { full = full })
		assert(values.equal(state.current, pair('none', { '3g' })))
		advance(clock, 2.01)
		assert(values.equal(state.current, full))
		for _, written in ipairs(state.writes) do
			assert(not values.includes(written, '4g') and not values.includes(written, '2g'))
		end
	end)
end

function T.only_5g_is_honoured_without_a_startup_restriction()
	runfibers.run(function(scope, clock)
		local _, state = fixture(scope, { full = pair('5g', { '5g' }),
			current = pair('none', { '4g' }), supported = { pair('none', { '5g' }) } })
		assert(values.equal(state.current, pair('none', { '5g' })))
		advance(clock, 3)
		assert(#state.writes == 1)
	end)
end

function T.only_5g_must_be_verified_before_enable_even_when_the_first_write_fails()
	runfibers.run(function(scope, clock)
		local _, state = fixture(scope, { autoconnect = true, fail_write = true,
			full = pair('5g', { '5g' }), current = pair('none', { '4g' }),
			supported = { pair('none', { '5g' }) } })
		assert(state.enables == 0, '5G-only must not enable a modem still configured for 4G')
		state.fail_write = false
		advance(clock, 20.01)
		assert(state.enables == 1 and values.equal(state.current, pair('none', { '5g' })))
	end)
end

function T.already_connected_modem_is_not_narrowed()
	runfibers.run(function(scope, clock)
		local _, state = fixture(scope, { state = 'connected' })
		advance(clock, 3)
		assert(#state.writes == 0)
	end)
end

function T.configuration_replay_does_not_restart_the_startup_deadline()
	runfibers.run(function(scope, clock)
		local modem, state = fixture(scope)
		advance(clock, 1)
		local request = pair('5g', { '3g', '4g', '5g' })
		request.startup_timeout_s = 2
		modem:apply_config({ init_search_band = '4g', cellular_modes = request, metrics_interval = 10 })
		advance(clock, 0.01)
		advance(clock, 1)
		assert(#state.writes == 2 and #state.current.allowed == 3)
	end)
end

function T.restarting_the_control_loop_preserves_the_original_window()
	runfibers.run(function(scope, clock)
		local child = assert(scope:child())
		local modem, state = fixture(child)
		advance(clock, 1)
		child:cancel('configuration replay')
		fibers.perform(child:join_op())
		modem:apply_config({ init_search_band = '4g', cellular_modes = modem.cfg.cellular_modes })
		assert(scope:spawn(function() modem:_autoconnect_loop() end))
		state.push('disabled')
		advance(clock, 0.01)
		assert(#state.writes == 1)
		advance(clock, 1)
		assert(#state.writes == 2 and #state.current.allowed == 3)
	end)
end

function T.failed_startup_write_defers_enable_and_retries_without_a_state_event()
	runfibers.run(function(scope, clock)
		local modem, state = fixture(scope, { autoconnect = false, timeout = 60 })
		-- Re-run from a fresh pending startup policy with a failed first write.
		modem.mode_startup = nil
		state.current = pair('5g', { '3g', '4g', '5g' })
		state.fail_write = true
		modem:apply_config({ init_search_band = '4g', autoconnect = true, cellular_modes = modem.cfg.cellular_modes })
		advance(clock, 0.01)
		assert(state.enables == 0, 'do not enable with the old broad modes after a failed restriction')
		state.fail_write = false
		advance(clock, 20.01)
		assert(state.enables == 1 and #state.current.allowed == 1)
	end)
end

function T.pending_startup_policy_allows_failed_modem_recovery_and_its_retries()
	runfibers.run(function(scope, clock)
		local _, state = fixture(scope, { autoconnect = true, fail_write = true, timeout = 60 })
		state.fail_listen = true
		state.push('failed')
		advance(clock, 0.01)
		assert(state.listens == 1, 'a pending mode restriction must not block SIM recovery')
		advance(clock, 20.01)
		assert(state.listens == 2, 'SIM recovery retries must remain active while modes are pending')
		state.fail_listen, state.fail_write = false, false
		state.push('disabled')
		advance(clock, 0.01)
		assert(state.enables == 1 and #state.current.allowed == 1)
	end)
end

function T.timeout_does_not_bypass_an_apn_throttle()
	runfibers.run(function(scope, clock)
		local _, state = fixture(scope, { autoconnect = true, state = 'registered' })
		assert(state.connects == 1)
		advance(clock, 2.01)
		assert(#state.current.allowed == 3)
		assert(state.connects == 1, 'mode expansion must preserve the APN cooldown')
	end)
end

function T.removing_configuration_restores_the_full_policy_before_releasing_control()
	runfibers.run(function(scope, clock)
		local modem, state = fixture(scope)
		modem:apply_config({})
		advance(clock, 0.01)
		assert(#state.current.allowed == 3 and #state.writes == 2)
		advance(clock, 3)
		assert(#state.writes == 2)
	end)
end

function T.configuration_change_during_a_read_prevents_a_stale_mode_write()
	runfibers.run(function(scope, clock)
		local modem, state = fixture(scope)
		modem.mode_startup = nil
		state.writes = {}
		state.current = pair('5g', { '3g', '4g', '5g' })
		state.on_get = function(field)
			if field ~= 'current_modes' then return end
			state.on_get = nil
			modem:apply_config({ init_search_band = '4g', cellular_modes = pair('none', { '3g' }) })
		end
		modem:apply_config({ init_search_band = '4g', cellular_modes = modem.cfg.cellular_modes })
		advance(clock, 0.01)
		assert(#state.writes == 1 and state.current.allowed[1] == '3g')
	end)
end

function T.default_window_is_60_seconds_and_zero_disables_it()
	runfibers.run(function(scope, clock)
		local _, state = fixture(scope, { default_timeout = true })
		advance(clock, 59.99)
		assert(#state.writes == 1)
		advance(clock, 0.02)
		assert(#state.writes == 2 and #state.current.allowed == 3)
		local _, disabled = fixture(scope, { timeout = 0 })
		advance(clock, 61)
		assert(#disabled.writes == 0 and #disabled.current.allowed == 3)
	end)
end

function T.invalid_timeout_does_not_write_modem_settings()
	runfibers.run(function(scope)
		for _, timeout in ipairs({ -1, math.huge, 0 / 0, '60' }) do
			local _, state = fixture(scope, { timeout = timeout })
			assert(#state.writes == 0 and state.logs.cellular_modes_invalid)
		end
	end)
end

function T.unsupported_single_mode_uses_full_policy_without_adding_generations()
	runfibers.run(function(scope, clock)
		local full = pair('5g', { '4g', '5g' })
		local _, state = fixture(scope, { full = full, supported = { full }, current = pair('none', { '3g' }) })
		assert(values.equal(state.current, full) and state.logs.cellular_modes_startup_unsupported)
		advance(clock, 3)
		assert(#state.writes == 1)
	end)
end

function T.unsupported_full_policy_is_not_temporarily_narrowed()
	runfibers.run(function(scope, clock)
		local _, state = fixture(scope, { supported = { pair('none', { '4g' }) } })
		advance(clock, 3)
		assert(#state.writes == 0 and state.logs.cellular_modes_unsupported)
	end)
end

function T.timeout_waits_for_a_usable_state_then_expands()
	runfibers.run(function(scope, clock)
		local _, state = fixture(scope)
		state.push('connecting')
		advance(clock, 2.01)
		assert(#state.writes == 1)
		advance(clock, 10)
		assert(#state.writes == 1)
		state.push('registered')
		advance(clock, 0.01)
		assert(#state.writes == 2 and #state.current.allowed == 3)
	end)
end

function T.expansion_failures_retry_without_another_state_event()
	runfibers.run(function(scope, clock)
		local _, state = fixture(scope)
		state.fail_write = true
		advance(clock, 2.01)
		assert(#state.writes == 2 and #state.current.allowed == 1)
		state.fail_write = false
		advance(clock, 20.01)
		assert(#state.writes == 3 and #state.current.allowed == 3)
	end)
end

function T.timeout_does_not_enable_old_modes_that_include_excluded_generations()
	runfibers.run(function(scope, clock)
		local _, state = fixture(scope, { autoconnect = true, fail_write = true,
			current = pair('5g', { '2g', '3g', '4g', '5g' }) })
		assert(state.enables == 0)
		advance(clock, 2.01)
		assert(state.enables == 0, 'expiry must still apply the full allowed mask before enabling')
		state.fail_write = false
		advance(clock, 20.01)
		assert(state.enables == 1 and #state.current.allowed == 3 and not values.includes(state.current, '2g'))
	end)
end

function T.connection_observed_by_post_write_refresh_expands_without_an_event()
	runfibers.run(function(scope, clock)
		local modem, state = fixture(scope)
		state.on_write = function() state.modem_state = 'connected' end
		state.current = pair('none', { '2g' })
		modem:apply_config({ init_search_band = '4g', cellular_modes = modem.cfg.cellular_modes })
		advance(clock, 0.01)
		assert(#state.writes == 3 and #state.current.allowed == 3)
	end)
end

function T.expiry_during_a_mode_read_does_not_write_an_expired_restriction()
	runfibers.run(function(scope, clock)
		local modem, state = fixture(scope)
		state.current = pair('none', { '2g' })
		state.writes = {}
		state.on_get = function(field)
			if field == 'current_modes' then
				state.on_get = nil
				clock:advance(3)
				harness.flush_ticks(1)
			end
		end
		modem:apply_config({ init_search_band = '4g', cellular_modes = modem.cfg.cellular_modes })
		advance(clock, 0.01)
		assert(#state.writes == 1 and #state.current.allowed == 3)
	end)
end

function T.pdp_restart_rechecks_modes_before_enable()
	runfibers.run(function(scope, clock)
		local modem, state = fixture(scope)
		local restarted = false
		modem._configure_pdp = function()
			if restarted then return false, 'pdp_not_supported' end
			restarted = true
			state.current = pair('5g', { '3g', '4g', '5g' })
			return true, '', 'disabled'
		end
		modem:apply_config({ init_search_band = '4g', autoconnect = true, cellular_modes = modem.cfg.cellular_modes })
		advance(clock, 0.01)
		assert(state.enables == 1 and #state.current.allowed == 1 and #state.writes == 2)
	end)
end

function T.failed_mode_recheck_after_pdp_restart_does_not_spin_on_the_expired_backoff()
	runfibers.run(function(scope, clock)
		local modem, state = fixture(scope)
		local restarted = false
		modem._configure_pdp = function()
			if restarted then return false, 'pdp_not_supported' end
			restarted = true
			state.fail_write = true
			state.current = pair('5g', { '2g', '3g', '4g', '5g' })
			return true, '', 'disabled'
		end
		modem:apply_config({ init_search_band = '4g', autoconnect = true, cellular_modes = modem.cfg.cellular_modes })
		advance(clock, 0.01)
		assert((state.log_counts.autoconnect_retry or 0) <= 2, 'pending startup policy must suspend APN backoff wakes')
		assert(state.enables == 0 and #state.writes == 2)
		advance(clock, 2.01)
		assert(state.enables == 0, 'reset invalidates the previously verified startup mask')
	end)
end

function T.pdp_restart_invalidates_verification_for_singleton_and_zero_timeout_policies()
	for _, case in ipairs({
		{ full = pair('5g', { '5g' }), supported = { pair('none', { '5g' }) } },
		{ full = pair('5g', { '3g', '4g', '5g' }), timeout = 0 },
	}) do
		runfibers.run(function(scope, clock)
			local modem, state = fixture(scope, case)
			local restarted = false
			modem._configure_pdp = function()
				if restarted then return false, 'pdp_not_supported' end
				restarted = true
				state.current = pair('none', { '2g' })
				state.fail_write = true
				return true, '', 'disabled'
			end
			modem:apply_config({ init_search_band = '4g', autoconnect = true, cellular_modes = modem.cfg.cellular_modes })
			advance(clock, 0.01)
			assert(state.enables == 0, 'PDP restart must invalidate every previously verified policy')
			state.fail_write = false
			advance(clock, 20.01)
			assert(state.enables == 1 and #state.current.allowed == #case.full.allowed)
			assert(not values.includes(state.current, '2g'))
		end)
	end
end

local function capture_enable_modes(modem, state)
	local enabled, call = {}, modem.cap.call_control_op
	modem.cap.call_control_op = function(self, method, args)
		if method == 'enable' then enabled[#enabled + 1] = pair(state.current.preferred, state.current.allowed) end
		return call(self, method, args)
	end
	return enabled
end

function T.expiry_during_a_mode_write_expands_before_enable()
	runfibers.run(function(scope, clock)
		local modem, state = fixture(scope)
		modem.mode_startup = nil
		state.current = pair('5g', { '3g', '4g', '5g' })
		local enabled = capture_enable_modes(modem, state)
		state.on_write = function()
			state.on_write = nil
			clock:advance(3)
			harness.flush_ticks(1)
		end
		modem:apply_config({ init_search_band = '4g', autoconnect = true, cellular_modes = modem.cfg.cellular_modes })
		advance(clock, 0.01)
		assert(#enabled > 0, 'Expired acquisition must still progress to enable')
		for _, modes_at_enable in ipairs(enabled) do
			assert(#modes_at_enable.allowed == 3, 'Expired restriction must expand before any enable RPC')
		end
	end)
end

function T.expiry_during_post_write_state_refresh_expands_before_enable()
	runfibers.run(function(scope, clock)
		local modem, state = fixture(scope)
		modem.mode_startup = nil
		state.current = pair('5g', { '3g', '4g', '5g' })
		local enabled = capture_enable_modes(modem, state)
		state.on_get = function(field)
			if field ~= 'modem_state' then return end
			state.on_get = nil
			clock:advance(3)
			harness.flush_ticks(1)
		end
		modem:apply_config({ init_search_band = '4g', autoconnect = true, cellular_modes = modem.cfg.cellular_modes })
		advance(clock, 0.01)
		assert(#enabled > 0)
		for _, modes_at_enable in ipairs(enabled) do
			assert(#modes_at_enable.allowed == 3, 'Expiry during state refresh must expand before enable')
		end
	end)
end

function T.expansion_registration_events_preserve_the_apn_cooldown()
	runfibers.run(function(scope, clock)
		local _, state = fixture(scope, { autoconnect = true, state = 'registered' })
		assert(state.connects == 1)
		state.on_write = function()
			state.on_write = nil
			state.push('searching')
			state.push('registered')
		end
		advance(clock, 2.01)
		assert(#state.current.allowed == 3, 'Expansion must complete during the APN cooldown')
		assert(state.connects == 1, 'Expansion registration events must not trigger an early APN retry')
		advance(clock, 358)
		assert(state.connects == 2, 'The original APN retry deadline must remain live')
	end)
end

function T.configuration_change_during_post_write_state_refresh_verifies_new_policy_before_enable()
	runfibers.run(function(scope, clock)
		local modem, state = fixture(scope)
		state.supported[#state.supported + 1] = pair('none', { '5g' })
		modem.mode_startup = nil
		state.current = pair('5g', { '3g', '4g', '5g' })
		local enabled = capture_enable_modes(modem, state)
		state.on_get = function(field)
			if field ~= 'modem_state' then return end
			state.on_get = nil
			modem:apply_config({ init_search_band = '4g', autoconnect = true,
				cellular_modes = pair('5g', { '5g' }) })
		end
		modem:apply_config({ init_search_band = '4g', autoconnect = true, cellular_modes = modem.cfg.cellular_modes })
		advance(clock, 0.01)
		assert(#enabled > 0)
		for _, modes_at_enable in ipairs(enabled) do
			assert(#modes_at_enable.allowed == 1 and modes_at_enable.allowed[1] == '5g',
				'Post-write configuration change must be verified before any enable RPC')
		end
	end)
end

function T.sim_recovery_during_mode_change_cooldown_does_not_spin_or_lose_the_apn_retry()
	runfibers.run(function(scope, clock)
		local modem, state = fixture(scope, { autoconnect = true, state = 'registered' })
		advance(clock, 2.01)
		assert(#state.current.allowed == 3 and state.connects == 1)
		local log = modem.svc.obs_log
		modem.svc.obs_log = function(self, level, entry)
			log(self, level, entry)
			if type(entry) == 'table' and entry.what == 'autoconnect_retry' then
				assert(state.log_counts.autoconnect_retry <= 4, 'Expired SIM retry must not spin during APN cooldown')
			end
		end
		state.fail_listen = true
		state.push('failed')
		advance(clock, 0.01)
		assert(state.listens == 1, 'SIM recovery must remain active during APN cooldown')
		state.push('registered')
		advance(clock, 20.01)
		assert(state.connects == 1, 'The earlier SIM retry must not bypass the APN cooldown')
		advance(clock, 338)
		assert(state.connects == 2, 'The APN retry must wake after SIM recovery')
	end)
end

return T
