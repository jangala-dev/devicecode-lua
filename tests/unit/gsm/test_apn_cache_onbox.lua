local runner = require 'onbox.apn_cache.runner'
local util = require 'onbox.support.util'
local process = require 'onbox.support.process'
local tablex = require 'shared.table'
local stdlib = require 'posix.stdlib'
local T = {}

local function rejects(fn)
	assert(not pcall(fn), 'Expected rejection')
end

function T.arguments_validate_before_box_access()
	local args = runner.parse_args({ '--ssh-key-auth', '--imei', '123', '--rounds', '3' }, '/repo', '/tests')
	assert(args.rounds == 3 and args.imei == '123')
	for _, rounds in ipairs({ '0', '-1', '1.5', '21', 'bad' }) do
		rejects(function() runner.parse_args({ '--rounds', rounds }, '/repo', '/tests') end)
	end
	rejects(function() runner.parse_args({ '--imei', '123;exit' }, '/repo', '/tests') end)
end

function T.phase_config_targets_only_selected_modems_and_preserves_false_overrides()
	local base = { gsm = { rev = 5, data = { modems = { default = { apn_cache = true, signal_freq = 10 },
		known = { { id_field = 'device', device = '/dev/modem', name = 'primary', autoconnect = true },
			{ imei = 'other', apn_cache = false } } } } } }
	local target = { ['123'] = { info = { imei = '123', device = '/dev/modem' }, name = 'primary' } }
	local disabled = runner.phase_config(base, target, false, 2)
	local entry = disabled.gsm.data.modems.known[1]
	assert(entry.apn_cache == false and entry.id_field == 'imei' and entry.imei == '123' and not entry.device)
	assert(entry.autoconnect and entry.signal_freq == 10 and disabled.gsm.rev == 7)
	assert(disabled.gsm.data.modems.known[3].apn_cache == false)
	assert(base.gsm.rev == 5 and #base.gsm.data.modems.known == 2)
	assert(runner.phase_config(base, target, true, 1).gsm.data.modems.known[1].apn_cache == true)
end

local function record(id, mono, what, payload)
	return { id = id, mono = mono, service = 'gsm', what = what, payload = payload or {} }
end

function T.monotonic_timing_ignores_stale_other_modem_and_post_connection_attempts()
	local records = {
		record(6, 135, 'modem_state_changed', { modem = 'primary', state = 'connected' }),
		record(1, 90, 'apn_connect_attempt', { modem = 'primary', apn = 'old' }),
		record(2, 110, 'modem_state_changed', { modem = 'primary', state = 'registered' }),
		record(3, 115, 'apn_connect_attempt', { modem = 'primary', apn = 'a' }),
		record(4, 130, 'apn_connect_attempt', { modem = 'primary', apn = 'b' }),
		record(5, 134, 'apn_cache_recorded', { modem = 'primary', apn = 'b', version = 1 }),
		record(7, 140, 'apn_connect_attempt', { modem = 'primary', apn = 'later' }),
		record(8, 112, 'apn_connect_attempt', { modem = 'secondary', apn = 'other' }),
	}
	local result = runner.analyze(records, 'primary', 100)
	assert(result.service_to_connected_s == 35 and result.registered_to_connected_s == 25)
	assert(result.apn_to_connected_s == 20 and result.attempt_count == 2 and result.successful_apn == 'b')
	assert(result.learned.version == 1 and result.cache_hits == 0)
	assert(not runner.analyze({ records[1] }, 'primary', 100).service_to_connected_s,
		'Already-connected state without a fresh APN attempt is not a trial')
end

function T.comparison_excludes_warmup_and_reports_negative_savings_honestly()
	local phases = {}
	for _, spec in ipairs({ { true, true, 500 }, { false, false, 10 }, { true, false, 12 },
		{ true, false, 14 }, { false, false, 12 } }) do
		phases[#phases + 1] = { enabled = spec[1], warmup = spec[2], modems = {
			['123'] = { service_to_connected_s = spec[3], apn_to_connected_s = spec[3], attempt_count = 1 },
		} }
	end
	local result = runner.compare(phases)['123']
	assert(result.enabled.service_to_connected_s.count == 2)
	assert(result.enabled.service_to_connected_s.mean == 13 and result.enabled.service_to_connected_s.median == 13)
	assert(result.disabled.service_to_connected_s.mean == 11 and result.saved_seconds.service_to_connected_s == -2)
end

local function fixture(body, options)
	options = options or {}
	local root = assert(stdlib.mkdtemp('/tmp/apn-cache-onbox-XXXXXX'))
	local state = { pid = '100', phase = 0, now = 0, builds = 0, resets = 0, queries = 0, starts = 0 }
	local base = { gsm = { rev = 1, data = { modems = { default = { enabled = true, apn_cache = true },
		known = { { id_field = 'device', device = '/dev/modem', name = 'primary', autoconnect = true } } } } },
		ui = { data = { http = { port = 80 } } } }
	local info = { imei = '123', device = '/dev/modem', id = '1', state = 'connected' }
	local box = { args = { service = '/etc/init.d/devicecode', timeout = 3, rounds = 2 }, artifacts = root }
	box.phase = function(_, _, fn) fn() end
	box.logs = { diagnostics = function() state.diagnostics = true end }
	box.run = function(_, fn, hooks)
		local ok, err = pcall(fn)
		if not ok then state.error = tostring(err); hooks.diagnostics(); hooks.rollback() end
		return ok and 0 or 1
	end
	local function event_list()
		local start, enabled = state.started, state.config.gsm.data.modems.known[1].apn_cache
		local rank = options.custom and 1 or 3
		local cached = enabled and state.phase > 1 and not options.custom
		local records = { record(1, start + 1, 'apn_cache_loaded', { version = 0 }),
			record(2, start + 10, 'modem_state_changed', { modem = 'primary', state = 'registered' }) }
		local at = start + 11
		if not cached then
			records[#records + 1] = record(3, at, 'apn_connect_attempt', { modem = 'primary', apn = 'bad' })
			at = at + 10
		end
		if cached and not options.missing_hit then
			records[#records + 1] = record(4, start + 10.5, 'apn_cache_hit', { modem = 'primary', apn = 'good' })
		end
		records[#records + 1] = record(5, at, 'apn_connect_attempt', { modem = 'primary', apn = 'good' })
		if enabled then
			records[#records + 1] = record(6, at + 1, 'apn_cache_recorded', { modem = 'primary', apn = 'good',
				rank = rank, version = 1, persisted = state.phase > 1 })
		end
		records[#records + 1] = record(7, at + 2, 'modem_state_changed', { modem = 'primary', state = 'connected' })
		if not options.unpersisted then records[#records + 1] = record(8, at + 3, 'apn_cache_persisted', { version = 1 }) end
		return records
	end
	box.ssh = { run = function(_, command)
		if command:find('ubus call service list', 1, true) then
			return { code = 0, stdout = util.encode({ devicecode = { instances = {
				main = { pid = state.pid, running = state.pid ~= nil },
			} } }) }
		elseif command:find('luajit -e', 1, true) then return { code = 0, stdout = '100\n' }
		elseif command:find('/proc/', 1, true) then
			return { code = 0, stdout = state.pid .. ' (dc lua) S ' .. string.rep('0 ', 18) .. state.started * 100 }
		elseif command:find('curl ', 1, true) then
			assert(command:find('min_level=debug&service=gsm', 1, true), 'Query debug GSM evidence explicitly')
			state.queries = state.queries + 1
			local records = event_list()
			if options.process_changes then state.pid = '999' end
			return { code = 0, stdout = util.encode({ ok = true, records = records }) }
		end
		error('Unexpected SSH command: ' .. command)
	end }
	local instance = runner.from_session(box)
	instance.now = function() return state.now end
	instance.pause = function(seconds) state.now = state.now + seconds end
	instance.modems = { inventory = function() return { ['123'] = info } end,
		clean_boot = function(_, targets, at)
			assert(not state.pid and targets['123'] == info and at == false)
			state.resets = state.resets + 1
		end, diagnostic_commands = function() return {} end }
	instance.runtime = { original = base, prepare = function() end, changed = false,
		ensure_dependencies = function() end,
		backup = function() state.backed_up = true end,
		build = function() assert(state.backed_up); state.builds = state.builds + 1; return 'build.tar.gz' end,
		deploy = function(self, archive)
			assert(state.backed_up and (archive == nil or archive == 'build.tar.gz'))
			state.pid, self.changed = nil, true
		end,
		write_config = function(_, config) state.config = tablex.deep_copy(config) end,
		service = function(_, action)
			if action == 'restart' then state.pid = '900'; state.restarted = true; return end
			assert(action == 'start')
			state.phase, state.starts = state.phase + 1, state.starts + 1
			state.pid, state.started = tostring(100 + state.phase), 1000 + state.phase * 100
		end,
		restore_runtime = function(self) state.pid, self.changed, state.restored = nil, false, true end,
		diagnostic_commands = function() return {} end }
	local ok, err = pcall(body, instance, state, root)
	os.execute('rm -rf ' .. process.quote(root))
	assert(ok, err)
end

function T.full_scenario_warms_once_alternates_pairs_and_restores_runtime()
	fixture(function(instance, state, root)
		assert(instance:run() == 0, state.error)
		assert(state.builds == 1 and state.starts == 5 and state.resets == 5)
		assert(state.restored and state.restarted)
		local phases = instance.phases
		assert(phases[1].warmup and phases[1].enabled)
		assert(not phases[2].enabled and phases[3].enabled and phases[4].enabled and not phases[5].enabled)
		assert(phases[2].modems['123'].attempt_count == 2 and phases[3].modems['123'].attempt_count == 1)
		local report = util.decode(util.read(root .. '/results.json'))
		assert(report.comparison['123'].saved_seconds.service_to_connected_s == 10)
		assert(report.comparison['123'].enabled.service_to_connected_s.count == 2)
	end)
end

function T.missing_persisted_cache_hit_fails_instead_of_reporting_false_success()
	fixture(function(instance, state)
		assert(instance:run() == 1)
		assert(state.error:find('No persisted cache hit', 1, true))
		assert(state.restored and state.diagnostics and #instance.phases == 2)
	end, { missing_hit = true })
end

function T.warmup_must_finish_persisting_before_any_comparison()
	fixture(function(instance, state)
		assert(instance:run() == 1)
		assert(state.error:find('Waiting for durable APN snapshot', 1, true))
		assert(state.phase == 1 and state.restored and state.diagnostics)
	end, { unpersisted = true })
end

function T.process_replacement_invalidates_timing_and_restores_runtime()
	fixture(function(instance, state)
		assert(instance:run() == 1)
		assert(state.error:find('process changed', 1, true))
		assert(state.restored and state.diagnostics)
	end, { process_changes = true })
end

function T.explicit_custom_order_is_reported_without_requiring_a_cache_hit()
	fixture(function(instance, state)
		assert(instance:run() == 0, state.error)
		assert(instance.phases[3].modems['123'].cache_hits == 0)
		assert(instance.phases[3].modems['123'].learned.rank == 1)
	end, { custom = true })
end

return T
