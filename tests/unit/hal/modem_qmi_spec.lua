local modem_types = require 'services.hal.types.modem'
local qmi = require 'services.hal.backends.modem.modes.qmi'
local exec = require 'fibers.io.exec'
local op = require 'fibers.op'
local runfibers = require 'tests.support.run_fibers'
local virtual = require 'tests.support.run_virtual_fibers'
local harness = require 'tests.support.time_harness'
local sleep = require 'fibers.sleep'
local fibers = require 'fibers'
local safe = require 'coxpcall'
local driver = require 'services.hal.drivers.modem'
local args = require 'services.hal.types.capability_args'
local cache = require 'shared.cache'

local tests = {}

local function fail(msg) error(msg or 'assertion failed', 2) end
local function eq(a, b, msg)
	if a ~= b then fail(msg or ('expected ' .. tostring(b) .. ', got ' .. tostring(a))) end
end
local function ok(v, msg) if not v then fail(msg or 'expected truthy') end end

local function network_backend()
	local Backend = {}
	function Backend:read_network_info()
		return modem_types.new.ModemNetworkInfo('O2', { 'lte' }, nil, nil)
	end
	function Backend:read_sim_info()
		return nil, 'unused'
	end
	qmi.add_mode_funcs(Backend)
	return setmetatable({ identity = { mode_port = '/dev/cdc-wdm0' } }, { __index = Backend })
end

local function with_qmi_results(results, fn)
	local original_command = exec.command
	local next_result, commands = 1, {}
	exec.command = function(argv)
		commands[#commands + 1] = argv
		local result = assert(results[next_result], 'unexpected qmicli command')
		next_result = next_result + 1
		return {
			combined_output_op = function()
				return op.always(
					result.output or '', result.status or 'exited', result.code or 0, nil, result.err)
			end,
		}
	end
	local success, err = xpcall(function() runfibers.run(function() fn(commands) end) end, debug.traceback)
	exec.command = original_command
	if not success then error(err, 0) end
end

function tests.test_qmi_preserves_sim_fields_when_gid1_read_fails()
	local info, err = modem_types.new.ModemSimInfo(
		'/org/freedesktop/ModemManager1/SIM/2',
		'8944',
		'23415',
		nil,
		'sim-pin',
		{ ['sim-pin'] = 3, ['sim-puk'] = 10 },
		'locked'
	)
	ok(info, err)

	local enriched, enrich_err = qmi._test.sim_info_with_qmi_fields(
		info, 'giffgaff', '', nil, 'locked SIM cannot read gid1')
	ok(enriched, enrich_err)
	eq(enriched.spn, 'giffgaff')
	eq(enriched.gid1, nil)
	eq(enriched.sim_lock, 'sim-pin')
	eq(enriched.sim_lock_retries['sim-pin'], 3)
	eq(enriched.modem_state, 'locked')
end

function tests.test_qmi_parses_service_provider_name_for_mvno_apns()
	local spn, err = qmi._test.parse_spn([[
[/dev/cdc-wdm0] Successfully got operator name data
Service Provider Name
	Display Condition: 'display-condition-0'
	Name             : 'giffgaff'
Operator Name: 'O2 - UK'
]])
	eq(err, '')
	eq(spn, 'giffgaff')
end

function tests.test_qmi_spn_parser_does_not_use_network_operator_name()
	local spn, err = qmi._test.parse_spn([[
[/dev/cdc-wdm0] Successfully got operator name data
Operator Name: 'O2 - UK'
NITZ information:
	Long Name:  'O2 - UK'
]])
	eq(spn, nil)
	ok(err:find('Service Provider Name', 1, true), err)
end

function tests.test_qmi_keeps_home_network_when_rf_band_command_fails()
	local info, err, radio, radio_err
	with_qmi_results({
		{ output = "MCC: '234'\nMNC: '10'\n" },
		{ output = 'error', code = 1, err = 'radio unavailable' },
	}, function()
		local backend = network_backend()
		info, err = backend:read_network_info()
		radio, radio_err = backend:read_radio_info()
	end)
	eq(radio, nil)
	ok(radio_err and radio_err ~= '')
	ok(info, err)
	eq(err, '')
	eq(info.mcc, '234')
	eq(info.mnc, '10')
	eq(info.active_band_class, nil)
end

function tests.test_qmi_keeps_home_network_when_rf_band_is_absent_from_output()
	local info, err, radio, radio_err
	with_qmi_results({
		{ output = "MCC: '234'\nMNC: '10'\n" },
		{ output = 'Successfully got RF band info, but no active band' },
	}, function()
		local backend = network_backend()
		info, err = backend:read_network_info()
		radio, radio_err = backend:read_radio_info()
	end)
	eq(radio, nil)
	ok(radio_err and radio_err ~= '')
	ok(info, err)
	eq(err, '')
	eq(info.mcc, '234')
	eq(info.mnc, '10')
	eq(info.active_band_class, nil)
end

function tests.test_qmi_home_network_failure_remains_fatal()
	local info, err
	with_qmi_results({
		{ output = 'error', code = 1, err = 'modem unavailable' },
	}, function()
		info, err = network_backend():read_network_info()
	end)
	eq(info, nil)
	ok(err and err ~= '', 'home-network failure must still be returned')
end

function tests.test_network_identifiers_do_not_launch_an_rf_band_query()
	with_qmi_results({ { output = "MCC: '234'\nMNC: '10'\n" } }, function(commands)
		local info, err = network_backend():read_network_info()
		ok(info, err)
		eq(info.mcc, '234')
		eq(info.mnc, '10')
		eq(#commands, 1, 'APN identifiers must not request optional RF telemetry')
		eq(commands[1][5], '--nas-get-home-network')
	end)
end

function tests.test_radio_snapshot_preserves_the_public_active_band_field()
	with_qmi_results({ { output = "Active Band Class: 'eutran-20'\n" } }, function(commands)
		local info, err = network_backend():read_radio_info()
		ok(info, err)
		eq(getmetatable(info), modem_types.ModemRadioInfo)
		eq(info.active_band_class, 'eutran-20')
		eq(#commands, 1)
		eq(commands[1][5], '--nas-get-rf-band-info')
		local modem = setmetatable({ backend = network_backend(), cache = cache.new() }, driver._test.Modem)
		modem:_cache_group('radio', info)
		local get_ok, band = modem:get(assert(args.new.ModemGetOpts('active_band_class', math.huge)))
		ok(get_ok)
		eq(band, 'eutran-20')
	end)
end

function tests.test_hung_radio_query_cannot_delay_mcc_mnc_and_has_a_deadline()
	local original_command = exec.command
	local success, err = safe.xpcall(function()
		virtual.run(function(scope, clock)
			local radio_done, radio_err, started = false, nil, false
			exec.command = function(argv)
				local radio = argv[5] == '--nas-get-rf-band-info'
				if radio then started = true end
				return { combined_output_op = function()
					if radio then return sleep.sleep_op(60):wrap(function() return '', 'exited', 0 end) end
					return op.always("MCC: '234'\nMNC: '10'\n", 'exited', 0)
				end }
			end
			local backend = network_backend()
			local modem = setmetatable({ backend = backend, cache = cache.new() }, driver._test.Modem)
			assert(scope:spawn(function()
				local radio
				radio, radio_err = modem:_get_group('radio', 0)
				eq(radio, nil)
				radio_done = true
			end))
			harness.flush_ticks(20)
			ok(started and not radio_done)
			local now = fibers.now()
			local mcc_ok, mcc = modem:get(assert(args.new.ModemGetOpts('mcc', 0)))
			local mnc_ok, mnc = modem:get(assert(args.new.ModemGetOpts('mnc')))
			ok(mcc_ok); ok(mnc_ok)
			eq(mcc, '234'); eq(mnc, '10')
			eq(fibers.now(), now, 'Essential fields must complete while radio telemetry is still pending')
			ok(not radio_done)
			clock:advance(5.1)
			harness.flush_ticks(30)
			ok(radio_done, 'Optional radio query must time out')
			ok(radio_err:find('timeout', 1, true), radio_err)
			eq(modem.group_observed_at.radio, nil, 'Failed radio reads must not publish fresh observations')
		end)
	end, debug.traceback)
	exec.command = original_command
	if not success then error(err, 0) end
end

local function assert_native_query_timeout(spec)
	local original_command, original_sleep_op = exec.command, sleep.sleep_op
	local command
	local success, err = safe.xpcall(function()
		runfibers.run(function()
			exec.command = function(argv)
				eq(argv[5], '--nas-get-rf-band-info')
				command = original_command(spec)
				return command
			end
			-- The virtual-clock test checks the actual five-second deadline. Here
			-- shorten that timer to exercise native process cleanup without waiting.
			sleep.sleep_op = function(seconds)
				return original_sleep_op(seconds == 5 and 0.02 or seconds)
			end
			local radio, radio_err = network_backend():read_radio_info()
			eq(radio, nil)
			ok(radio_err:find('rf_band_timeout', 1, true), radio_err)
			ok(type(command:pid()) == 'number', 'Must exercise a real spawned child')
			local status = command:status()
			ok(status == 'exited' or status == 'signalled', 'Timed-out child must be reaped, got ' .. status)
		end)
	end, debug.traceback)
	exec.command, sleep.sleep_op = original_command, original_sleep_op
	if not success then error(err, 0) end
end

function tests.test_radio_timeout_reaps_the_owned_query_process()
	assert_native_query_timeout { 'sleep', '60', stdin = 'null', stdout = 'pipe', stderr = 'stdout' }
end

function tests.test_radio_deadline_covers_process_exit_after_stdout_eof()
	assert_native_query_timeout { 'sh', '-c', [[
printf "Active Band Class: 'eutran-20'\n"
exec 1>&- 2>&-
exec sleep 0.3
]], stdin = 'null', stdout = 'pipe', stderr = 'stdout' }
end

return tests
