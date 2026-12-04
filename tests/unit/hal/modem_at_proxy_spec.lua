local fibers = require 'fibers'
local pulse = require 'fibers.pulse'
local sleep = require 'fibers.sleep'
local mailbox = require 'fibers.mailbox'
local queue = require 'devicecode.support.queue'
local run = require 'tests.support.run_fibers'
local pty = require 'tests.support.pty'
local proxy_mod = require 'services.hal.backends.modem.at_proxy'
local at = require 'services.hal.backends.modem.at'
local quectel = require 'services.hal.backends.modem.models.quectel'
local recovery_mod = require 'services.hal.backends.modem.at_recovery'
local file = require 'fibers.io.file'
local op = require 'fibers.op'
local T = {}

local function with_proxy(body, opts)
	run.run(function(owner)
		local proxy = proxy_mod.new(opts)
		assert(proxy:start(owner))
		assert(at.bind_proxy(proxy))
		owner:finally(function() at.clear_bound_proxy(proxy) end)
		body(owner, proxy)
	end)
end

local function port(owner)
	local value = pty.open()
	owner:finally(function()
		value.master:terminate('test complete')
		value:close()
	end)
	return value
end

local function signal()
	local value = pulse.new()
	local version = value:version()
	return function() value:signal() end, function() value:changed(version) end
end

local function async(owner, body)
	local tx, rx = mailbox.new(1, { full = 'reject_newest' })
	assert(owner:spawn(function()
		local lines, err = body()
		assert(tx:send({ lines = lines, err = err }))
	end))
	return rx
end

local function send(owner, path, command, opts)
	return async(owner, function() return fibers.perform(at.send_op(path, command, opts)) end)
end

local function expect(port_value, command)
	assert(port_value:expect_exact(#command + 1) == command .. '\r', 'Wrong command or FIFO order')
end

local function respond(port_value, text)
	assert(port_value:write('\r\n' .. text .. '\r\nOK\r\n'))
end

local function result(rx, expected)
	local value = fibers.perform(rx:recv_op())
	assert(value and not value.err, value and value.err or 'No result')
	assert(value.lines[1] == expected, 'Response went to the wrong caller')
end

function T.same_port_is_fifo_even_through_an_alias_and_queue_wait_does_not_consume_command_timeout()
	with_proxy(function(owner)
		local serial = port(owner)
		local ready, wait_ready = signal()
		local queued, wait_queued = signal()
		assert(owner:spawn(function()
			expect(serial, 'AT+ONE'); ready()
			wait_queued()
			serial:expect_no_data(0.04, 'second command before first response')
			respond(serial, 'first')
			expect(serial, 'AT+TWO'); respond(serial, 'second')
		end))
		local first = send(owner, serial.slave_name, 'AT+ONE')
		wait_ready()
		local alias = serial.slave_name:gsub('/([^/]+)$', '/./%1')
		local second = send(owner, alias, 'AT+TWO', { timeout_s = 0.02, on_admitted = queued })
		result(first, 'first'); result(second, 'second')
	end)
end

function T.different_ports_make_progress_concurrently()
	with_proxy(function(owner)
		local a, b = port(owner), port(owner)
		assert(owner:spawn(function()
			expect(a, 'AT+A')
			-- Neither request is answered until both physical ports dispatch.
			expect(b, 'AT+B')
			respond(a, 'a'); respond(b, 'b')
		end))
		local first = send(owner, a.slave_name, 'AT+A')
		local second = send(owner, b.slave_name, 'AT+B')
		result(first, 'a'); result(second, 'b')
	end)
end

function T.abandoning_an_active_caller_keeps_its_reader_until_the_final_response()
	with_proxy(function(owner)
		local serial = port(owner)
		local started, wait_started = signal()
		local queued, wait_queued = signal()
		assert(owner:spawn(function()
			expect(serial, 'AT+ONE'); started()
			wait_queued()
			serial:expect_no_data(0.03, 'command after cancelled active caller')
			respond(serial, 'abandoned')
			expect(serial, 'AT+TWO'); respond(serial, 'second')
		end))
		local caller = assert(owner:child())
		send(caller, serial.slave_name, 'AT+ONE')
		wait_started(); caller:cancel('caller left')
		fibers.perform(caller:join_op())
		local second = send(owner, serial.slave_name, 'AT+TWO', { on_admitted = queued })
		result(second, 'second')
	end)
end

function T.command_timeout_reports_to_caller_but_does_not_release_the_wire()
	with_proxy(function(owner)
		local serial = port(owner)
		local queued, wait_queued = signal()
		assert(owner:spawn(function()
			expect(serial, 'AT+ONE')
			wait_queued()
			serial:expect_no_data(0.03, 'command before timed-out reply drained')
			respond(serial, 'late first response')
			expect(serial, 'AT+TWO'); respond(serial, 'second')
		end))
		local first = send(owner, serial.slave_name, 'AT+ONE', { timeout_s = 0.02 })
		local timed_out = fibers.perform(first:recv_op())
		assert(timed_out.lines == nil and timed_out.err == 'at_command_timeout')
		local second = send(owner, serial.slave_name, 'AT+TWO', { on_admitted = queued })
		result(second, 'second')
	end)
end

function T.cancelled_queued_work_never_dispatches_and_a_full_queue_rejects_without_io()
	with_proxy(function(owner)
		local serial = port(owner)
		local started, wait_started = signal()
		local queued, wait_queued = signal()
		local release, wait_release = signal()
		local abandoned_dispatched = false
		assert(owner:spawn(function()
			expect(serial, 'AT+ONE'); started()
			wait_release(); respond(serial, 'first')
			expect(serial, 'AT+THREE'); respond(serial, 'third')
		end))
		local first = send(owner, serial.slave_name, 'AT+ONE')
		wait_started()
		local caller = assert(owner:child())
		send(caller, serial.slave_name, 'AT+ABANDON', {
			on_admitted = queued, on_dispatch = function() abandoned_dispatched = true end,
		})
		wait_queued()
		local lines, err = fibers.perform(at.send_op(serial.slave_name, 'AT+REJECT'))
		assert(lines == nil and err:find('AT proxy busy', 1, true), err)
		caller:cancel('queued caller left'); fibers.perform(caller:join_op())
		release(); result(first, 'first')
		local third = send(owner, serial.slave_name, 'AT+THREE')
		result(third, 'third')
		assert(not abandoned_dispatched, 'A withdrawn write must not reach the modem')
	end, { queue_len = 1 })
end

function T.termination_wakes_active_and_queued_waiters_without_dispatching_queued_work()
	with_proxy(function(owner, proxy)
		local serial = port(owner)
		local started, wait_started = signal()
		local queued, wait_queued = signal()
		local dispatched = false
		assert(owner:spawn(function() expect(serial, 'AT+ONE'); started() end))
		local first = send(owner, serial.slave_name, 'AT+ONE')
		wait_started()
		local second = send(owner, serial.slave_name, 'AT+TWO', {
			on_admitted = queued, on_dispatch = function() dispatched = true end,
		})
		wait_queued(); proxy:terminate('owner shutdown')
		for _, rx in ipairs({ first, second }) do
			local value = fibers.perform(rx:recv_op())
			assert(value.lines == nil and value.err == 'AT proxy closed', value.err)
		end
		fibers.perform(proxy:shutdown_op('test shutdown'))
		assert(not dispatched)
	end)
end

function T.firmware_read_consumes_final_ok_before_pdp_can_dispatch()
	with_proxy(function(owner)
		local serial = port(owner)
		local version, wait_version = signal()
		local check, wait_check = signal()
		assert(owner:spawn(function()
			expect(serial, 'AT+QGMR')
			assert(serial:write('\r\nRM520N_01.203.01.203\r\n+CEREG: 1\r\n')); version()
			wait_check()
			serial:expect_no_data(0.03, 'PDP query before firmware final OK')
			assert(serial:write('\r\nOK\r\n'))
			expect(serial, 'AT+CGDCONT?'); respond(serial, '+CGDCONT: 1,"IP","","",0,0')
			expect(serial, 'AT+CGACT?'); respond(serial, '+CGACT: 1,1')
		end))
		local backend = { identity = { at_port = serial.slave_name } }
		quectel.add_model_funcs(backend, { model = 'rm520n' })
		local firmware = async(owner, function() return backend._read_firmware(backend.identity) end)
		wait_version()
		assert(queue.try_recv_now(firmware) == nil, 'Firmware must wait for its final result code')
		local pdp = async(owner, function() return backend:read_pdp_info() end)
		check()
		local fw = fibers.perform(firmware:recv_op())
		assert(fw.lines == 'RM520N_01.203.01.203' and fw.err == '', fw.err)
		local info = fibers.perform(pdp:recv_op())
		assert(info.lines and info.lines.pdp_contexts[1].active and info.err == '', info.err)
	end)
end

function T.errors_do_not_stall_following_commands_and_request_options_are_copied()
	with_proxy(function(owner)
		local serial = port(owner)
		local queued, wait_queued = signal()
		local release, wait_release = signal()
		assert(owner:spawn(function()
			expect(serial, 'AT+ONE'); wait_release()
			assert(serial:write('\r\n+CME ERROR: operation not supported\r\n'))
			expect(serial, 'AT+TWO'); respond(serial, 'second')
		end))
		local first = send(owner, serial.slave_name, 'AT+ONE')
		local opts = { on_admitted = queued, terminal_patterns = {} }
		local second = send(owner, serial.slave_name, 'AT+TWO', opts)
		wait_queued()
		opts.terminal_patterns[1] = { pattern = '^second$', is_error = true }
		release()
		local failed = fibers.perform(first:recv_op())
		assert(failed.err == 'operation not supported')
		result(second, 'second')
	end)
end

function T.facade_requires_explicit_owner_and_validation_never_reaches_transport()
	run.run(function(owner)
		at.clear_bound_proxy()
		local _, err = fibers.perform(at.send_op('/dev/missing', 'AT'))
		assert(err == 'AT proxy is not bound')
		local proxy = proxy_mod.new({ send_op = function() error('invalid request dispatched') end })
		assert(proxy:start(owner))
		assert(at.bind_proxy(proxy))
		owner:finally(function() at.clear_bound_proxy(proxy) end)
		for _, case in ipairs({ { '', 'AT' }, { '/dev/test', '' }, { '/dev/test', 'AT\rAT' },
			{ '/dev/test', 'AT', { timeout_s = -1 } } }) do
			local lines, reason = fibers.perform(at.send_op(case[1], case[2], case[3]))
			assert(lines == nil and type(reason) == 'string')
		end
	end)
end

function T.owner_cancellation_closes_requests_from_outside_the_owner_scope()
	run.run(function(root)
		local lifetime = assert(root:child())
		local proxy = proxy_mod.new()
		assert(proxy:start(lifetime))
		assert(at.bind_proxy(proxy))
		root:finally(function() at.clear_bound_proxy(proxy) end)
		local serial = port(root)
		local started, wait_started = signal()
		local queued, wait_queued = signal()
		assert(root:spawn(function() expect(serial, 'AT+ONE'); started() end))
		local first = send(root, serial.slave_name, 'AT+ONE')
		wait_started()
		local second = send(root, serial.slave_name, 'AT+TWO', { on_admitted = queued })
		wait_queued()
		lifetime:cancel('owner exited')
		fibers.perform(lifetime:join_op())
		assert(proxy.closed and proxy.stopped)
		for _, rx in ipairs({ first, second }) do
			local value = fibers.perform(rx:recv_op())
			assert(value.lines == nil and value.err == 'AT proxy closed', value.err)
		end
	end)
end

function T.rebinding_requires_the_old_proxy_to_finish_closing_its_readers()
	with_proxy(function(owner, proxy)
		local serial = port(owner)
		local started, wait_started = signal()
		assert(owner:spawn(function() expect(serial, 'AT+ONE'); started() end))
		send(owner, serial.slave_name, 'AT+ONE')
		wait_started()
		proxy:terminate('replace proxy')
		local replacement = proxy_mod.new()
		assert(replacement:start(owner))
		assert(not at.bind_proxy(replacement), 'Cannot replace a proxy while old readers may still run')
		assert(fibers.perform(proxy:shutdown_op()))
		assert(at.bind_proxy(replacement))
		owner:finally(function() at.clear_bound_proxy(replacement) end)
		assert(fibers.perform(replacement:shutdown_op()))
	end)
end


local recovery_options = {
	drain_timeout_s = 0.01,
	recovery = { timeout_s = 0.4, probe_timeout_s = 0.05, quiet_s = 0.02 },
}

function T.missing_ok_recovers_with_probes_confirmation_and_quiet_before_queued_work()
	with_proxy(function(owner)
		local serial = port(owner)
		assert(owner:spawn(function()
			expect(serial, 'AT+QGMR')
			assert(serial:write('\r\nRM520N_01.203.01.203\r\n')) -- No final OK.
			expect(serial, 'AT') -- First probe also receives no OK.
			expect(serial, 'AT')
			assert(serial:write('\r\nOK\r\n'))
			sleep.sleep(0.01)
			assert(serial:write('\r\nlate original payload\r\n'))
			serial:expect_no_data(0.012, 'confirmation before response stream quiet')
			expect(serial, 'AT') -- Confirm after draining the first response.
			assert(serial:write('\r\nOK\r\n'))
			sleep.sleep(0.01)
			assert(serial:write('\r\nOK\r\n')) -- Delayed terminal must be drained too.
			serial:expect_no_data(0.012, 'queued command before final debounce')
			expect(serial, 'AT+NEXT'); respond(serial, 'next response')
		end))
		local first = send(owner, serial.slave_name, 'AT+QGMR', { timeout_s = 0.02 })
		local second = send(owner, serial.slave_name, 'AT+NEXT')
		local timed_out = fibers.perform(first:recv_op())
		assert(timed_out.err == 'at_command_timeout')
		result(second, 'next response')
	end, recovery_options)
end

function T.recovery_has_a_hard_deadline_and_fails_queued_work_without_dispatch()
	with_proxy(function(owner)
		local serial = port(owner)
		local dispatched = false
		local first = send(owner, serial.slave_name, 'AT+SILENT', { timeout_s = 0.01 })
		local second = send(owner, serial.slave_name, 'AT+NEXT', {
			on_dispatch = function() dispatched = true end,
		})
		local started = fibers.now()
		assert(fibers.perform(first:recv_op()).err == 'at_command_timeout')
		local failed = fibers.perform(second:recv_op())
		assert(failed.err == 'at_recovery_failed', tostring(failed.err))
		assert(fibers.now() - started < 0.6, 'Recovery exceeded its bounded budget')
		assert(not dispatched, 'Normal command reached an unsynchronised port')
	end, { drain_timeout_s = 0.01, recovery = { timeout_s = 0.12, probe_timeout_s = 0.03, quiet_s = 0.01 } })
end

function T.queued_requests_expire_and_never_dispatch_after_their_deadline()
	with_proxy(function(owner)
		local serial = port(owner)
		local started, wait_started = signal()
		local dispatched = false
		assert(owner:spawn(function()
			expect(serial, 'AT+ONE'); started()
			sleep.sleep(0.08); respond(serial, 'first')
			serial:expect_no_data(0.03, 'expired queued request dispatched')
		end))
		local first = send(owner, serial.slave_name, 'AT+ONE')
		wait_started()
		local second = send(owner, serial.slave_name, 'AT+EXPIRED', {
			queue_timeout_s = 0.02, on_dispatch = function() dispatched = true end,
		})
		local failed = fibers.perform(second:recv_op())
		assert(failed.err == 'at_queue_timeout', tostring(failed.err))
		result(first, 'first')
		sleep.sleep(0.04)
		assert(not dispatched)
	end)
end

function T.owner_shutdown_interrupts_recovery_and_wakes_queued_callers()
	with_proxy(function(owner, proxy)
		local serial = port(owner)
		local probing, wait_probing = signal()
		assert(owner:spawn(function()
			expect(serial, 'AT+SILENT')
			expect(serial, 'AT'); probing()
		end))
		local first = send(owner, serial.slave_name, 'AT+SILENT', { timeout_s = 0.01 })
		local second = send(owner, serial.slave_name, 'AT+NEXT')
		assert(fibers.perform(first:recv_op()).err == 'at_command_timeout')
		wait_probing()
		fibers.perform(proxy:shutdown_op('test recovery shutdown'))
		assert(fibers.perform(second:recv_op()).err == 'AT proxy closed')
	end, recovery_options)
end


function T.failed_recovery_can_be_retried_by_a_later_request()
	with_proxy(function(owner)
		local serial = port(owner)
		local responsive = false
		assert(owner:spawn(function()
			expect(serial, 'AT+SILENT')
			repeat expect(serial, 'AT') until responsive
			assert(serial:write('\r\nOK\r\n'))
			expect(serial, 'AT'); assert(serial:write('\r\nOK\r\n'))
			expect(serial, 'AT+LATER'); respond(serial, 'later')
		end))
		local first = send(owner, serial.slave_name, 'AT+SILENT', { timeout_s = 0.01 })
		local failed = send(owner, serial.slave_name, 'AT+QUEUED')
		assert(fibers.perform(first:recv_op()).err == 'at_command_timeout')
		assert(fibers.perform(failed:recv_op()).err == 'at_recovery_failed')
		responsive = true
		result(send(owner, serial.slave_name, 'AT+LATER'), 'later')
	end, { drain_timeout_s = 0.01, recovery = { timeout_s = 0.15, probe_timeout_s = 0.03, quiet_s = 0.01 } })
end

function T.recovery_quiet_period_ignores_periodic_known_unsolicited_notifications()
	with_proxy(function(owner)
		local serial = port(owner)
		assert(owner:spawn(function()
			expect(serial, 'AT+SILENT')
			for _ = 1, 2 do
				expect(serial, 'AT')
				assert(serial:write('\r\nOK\r\n'))
				for _ = 1, 3 do
					sleep.sleep(0.005)
					assert(serial:write('\r\n+CEREG: 1\r\n'))
				end
			end
			expect(serial, 'AT+NEXT'); respond(serial, 'next')
		end))
		local first = send(owner, serial.slave_name, 'AT+SILENT', { timeout_s = 0.01 })
		local next_request = send(owner, serial.slave_name, 'AT+NEXT')
		assert(fibers.perform(first:recv_op()).err == 'at_command_timeout')
		result(next_request, 'next')
	end, recovery_options)
end

function T.recovery_deadline_also_bounds_a_blocked_writer()
	run.run(function(owner)
		local original = file.open
		owner:finally(function() file.open = original end)
		local closed = 0
		file.open = function(_, mode)
			return {
				terminate = function() closed = closed + 1 end,
				setvbuf = function() end,
				write = function() assert(mode == 'w'); return fibers.perform(op.never()) end,
			}
		end
		local started = fibers.now()
		local ok, err = fibers.perform(recovery_mod.run_op('/test/blocked-write', {
			timeout_s = 0.03, probe_timeout_s = 0.01, quiet_s = 0.01,
		}))
		assert(not ok and err == 'AT recovery deadline exceeded', tostring(err))
		assert(fibers.now() - started < 0.15)
		assert(closed == 2, 'Both recovery streams must close before returning')
	end)
end

return T
