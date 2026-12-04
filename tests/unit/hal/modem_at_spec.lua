local fibers = require 'fibers'
local op = require 'fibers.op'
local sleep = require 'fibers.sleep'
local exec = require 'fibers.io.exec'
local safe = require 'coxpcall'
local stat = require 'posix.sys.stat'
local stdlib = require 'posix.stdlib'
local run = require 'tests.support.run_fibers'
local transport = require 'services.hal.backends.modem.at_transport'
local T = {}
local ADDRESS = '/org/freedesktop/ModemManager1/Modem/7'

local function with_exec(output, code, body)
	local original = exec.command
	local args
	local ok, err = safe.pcall(function()
		exec.command = function(value)
			args = value
			return { combined_output_op = function() return op.always(output, 'exited', code) end }
		end
		run.run(function(owner) body(owner, function() return args end) end)
	end)
	exec.command = original
	assert(ok, err)
end

function T.mmcli_response_preserves_multiline_payload_and_apostrophes_without_needing_ok()
	with_exec([[response: '+CGDCONT: 1,"IP","o'neil","",0,0
+CGDCONT: 2,"IPV4V6","","",0,0'
]], 0, function(_, arguments)
		local command = 'AT+CGDCONT?'
		local dispatched = false
		local lines, err = fibers.perform(transport.send_op(ADDRESS, command, {
			timeout_s = 3, on_dispatch = function() dispatched = true end,
		}))
		assert(lines, err)
		assert(#lines == 2 and lines[1] == [[+CGDCONT: 1,"IP","o'neil","",0,0]])
		assert(dispatched)
		local args = arguments()
		assert(args[1] == 'mmcli' and args[2] == '-m' and args[3] == ADDRESS)
		-- mmcli 1.22 subtracts one second to obtain the AT wire timeout.
		assert(args[4] == '--timeout=4' and args[5] == '--command=' .. command)
		assert(args.stdin == 'null' and args.stdout == 'pipe' and args.stderr == 'stdout')
		assert(args.flags.process_group == true)
	end)
end

function T.mmcli_accepts_empty_success_payload_for_at_and_setters()
	with_exec("response: ''\n", 0, function()
		local lines, err = fibers.perform(transport.send_op(ADDRESS, 'AT'))
		assert(type(lines) == 'table' and #lines == 0 and err == nil, tostring(err))
	end)
end

function T.mmcli_rejects_missing_or_malformed_response_without_exposing_payload()
	for _, text in ipairs({ '', 'SECRET_PAYLOAD', "response: 'SECRET_PAYLOAD", "response: 'ok'\nSECRET_PAYLOAD" }) do
		with_exec(text, 0, function()
			local lines, err = fibers.perform(transport.send_op(ADDRESS, 'AT+CGACT?'))
			assert(lines == nil and err == 'at_mm_invalid_response', tostring(err))
		end)
	end
end

function T.mmcli_errors_are_classified_without_leaking_diagnostics_or_command_arguments()
	for _, case in ipairs({
		{ 'Core.Unauthorized: Operation only allowed in debug mode', 'at_mm_debug_required', false },
		{ 'Serial.ResponseTimeout: Serial command timed out', 'at_command_timeout', false },
		{ 'Core.Timeout: operation timed out', 'at_command_timeout', false },
		{ 'Core.NotFound: no modem', 'at_mm_modem_unavailable', false },
		{ 'MobileEquipment.SimBusy: SIM busy', 'SimBusy', true },
		{ 'Message.SimFailure: SIM failure', 'SimFailure', true },
		{ 'Core.Failed: SECRET_APN', 'at_mm_error:Core.Failed', false },
	}) do
		with_exec("error: command failed: 'GDBus.Error:org.freedesktop.ModemManager1.Error." .. case[1]
			.. " SECRET_PAYLOAD'\n", 1, function()
			local lines, err = fibers.perform(transport.send_op(ADDRESS, 'AT+CGDCONT=1,"IP","SECRET_APN"'))
			assert(err == case[2], tostring(err))
			assert((type(lines) == 'table') == case[3])
		end)
	end
	with_exec('SECRET_PAYLOAD and command arguments', 1, function()
		local lines, err = fibers.perform(transport.send_op(ADDRESS, 'AT'))
		assert(lines == nil and err == 'at_mm_command_failed', tostring(err))
	end)
end

function T.mmcli_arguments_are_passed_without_shell_expansion()
	with_exec("response: ''\n", 0, function(_, arguments)
		local command = [[AT+CGDCONT=1,"IP","a'$(not-a-shell);literal"]]
		assert(fibers.perform(transport.send_op(ADDRESS, command)))
		assert(arguments()[5] == '--command=' .. command)
	end)
end

function T.mmcli_transport_refuses_serial_paths_and_invalid_commands_before_dispatch()
	with_exec("response: ''\n", 0, function(_, arguments)
		for _, args in ipairs({ { '/dev/ttyUSB7', 'AT' }, { ADDRESS, 'AT\rAT' },
			{ ADDRESS, 'AT', { timeout_s = 0 } }, { ADDRESS, 'AT', { timeout_s = math.huge } } }) do
			local lines, err = fibers.perform(transport.send_op(unpack(args)))
			assert(not lines and err)
		end
		assert(arguments() == nil, 'Invalid requests reached mmcli')
	end)
end

function T.mmcli_real_subprocess_is_reaped_when_the_exchange_is_cancelled()
	local original = exec.command
	local ok, err = safe.pcall(function()
		run.run(function(owner)
			local dir = assert(stdlib.mkdtemp('/tmp/modem-at-mm-test-XXXXXX'))
			owner:finally(function() os.remove(dir .. '/mmcli'); os.remove(dir) end)
			local f = assert(io.open(dir .. '/mmcli', 'w'))
			f:write('#!/bin/sh\nexec sleep 30\n'); f:close()
			assert(stat.chmod(dir .. '/mmcli', 448))
			local process
			exec.command = function(args)
				assert(args[1] == 'mmcli'); args[1] = dir .. '/mmcli'
				process = original(args)
				return process
			end
			local which = fibers.perform(op.named_choice({
				command = transport.send_op(ADDRESS, 'AT'), timeout = sleep.sleep_op(0.03),
			}))
			assert(which == 'timeout')
			assert(process and process._done and process._cleaned, 'mmcli child survived cancellation')
		end)
	end)
	exec.command = original
	assert(ok, err)
end

return T
