local fibers = require 'fibers'
local pulse = require 'fibers.pulse'
local mailbox = require 'fibers.mailbox'
local op = require 'fibers.op'
local sleep = require 'fibers.sleep'
local scope = require 'fibers.scope'
local run = require 'tests.support.run_fibers'
local proxy_mod = require 'services.hal.backends.modem.at_proxy'
local at = require 'services.hal.backends.modem.at'
local quectel = require 'services.hal.backends.modem.models.quectel'
local T = {}
local A = '/org/freedesktop/ModemManager1/Modem/7'
local B = '/org/freedesktop/ModemManager1/Modem/8'

local function signal()
	local value = pulse.new()
	local version = value:version()
	return function() value:signal() end, function() value:changed(version) end
end

local function with_proxy(send_op, body, opts)
	run.run(function(owner)
		opts = opts or {}; opts.send_op = send_op
		local proxy = proxy_mod.new(opts)
		assert(proxy:start(owner)); assert(at.bind_proxy(proxy))
		owner:finally(function() at.clear_bound_proxy(proxy) end)
		body(owner, proxy)
	end)
end

local function send(owner, address, command, opts)
	local tx, rx = mailbox.new(1, { full = 'reject_newest' })
	assert(owner:spawn(function()
		local lines, err = fibers.perform(at.send_op(address, command, opts))
		assert(tx:send({ lines = lines, err = err }))
	end))
	return rx
end

local function result(rx, expected)
	local value = fibers.perform(rx:recv_op())
	assert(value and not value.err, value and value.err or 'No result')
	assert(value.lines[1] == expected, 'Response went to the wrong caller')
end

function T.numeric_and_object_aliases_share_one_fifo_without_consuming_command_timeout_while_queued()
	local started, wait_started = signal()
	local release, wait_release = signal()
	local count = 0
	with_proxy(function(address, command)
		return scope.run_op(function()
			assert(address == A); count = count + 1
			if command == 'AT+ONE' then started(); wait_release(); return { 'first' } end
			assert(count == 2 and command == 'AT+TWO'); return { 'second' }
		end):wrap(function(_, _, lines) return lines end)
	end, function(owner)
		local first = send(owner, '007', 'AT+ONE')
		wait_started()
		local second = send(owner, A, 'AT+TWO', { timeout_s = 0.01 })
		sleep.sleep(0.03); assert(count == 1)
		release(); result(first, 'first'); result(second, 'second')
	end)
end

function T.different_modems_make_progress_concurrently()
	local both, wait_both = signal()
	local count = 0
	with_proxy(function(address)
		return scope.run_op(function()
			count = count + 1; if count == 2 then both() end
			wait_both(); return { address }
		end):wrap(function(_, _, lines) return lines end)
	end, function(owner)
		local first, second = send(owner, A, 'AT'), send(owner, B, 'AT')
		result(first, A); result(second, B)
	end)
end

function T.cancelling_an_active_caller_retains_submission_ownership_until_completion()
	local started, wait_started = signal()
	local release, wait_release = signal()
	local count = 0
	with_proxy(function(_, command)
		return scope.run_op(function()
			count = count + 1
			if command == 'AT+ONE' then started(); wait_release() end
			return { command }
		end):wrap(function(_, _, lines) return lines end)
	end, function(owner)
		local caller = assert(owner:child())
		send(caller, A, 'AT+ONE'); wait_started()
		caller:cancel('caller left'); fibers.perform(caller:join_op())
		local second = send(owner, A, 'AT+TWO')
		sleep.sleep(0.02); assert(count == 1)
		release(); result(second, 'AT+TWO')
	end)
end

function T.timed_out_mmcli_is_closed_before_next_submission_without_raw_recovery_probes()
	local closed, count = false, 0
	with_proxy(function(_, command)
		return scope.run_op(function(s)
			count = count + 1
			if command == 'AT+SILENT' then
				s:finally(function() closed = true end)
				return fibers.perform(op.never())
			end
			assert(closed and command == 'AT+NEXT' and count == 2)
			return { 'next' }
		end):wrap(function(_, _, lines) return lines end)
	end, function(owner)
		local first = send(owner, A, 'AT+SILENT', { timeout_s = 0.02 })
		local second = send(owner, A, 'AT+NEXT')
		assert(fibers.perform(first:recv_op()).err == 'at_command_timeout')
		result(second, 'next')
	end)
end

function T.queued_cancellation_and_capacity_never_dispatch_rejected_or_abandoned_work()
	local started, wait_started = signal()
	local queued, wait_queued = signal()
	local release, wait_release = signal()
	local count = 0
	with_proxy(function(_, command)
		return scope.run_op(function()
			count = count + 1
			assert(command == 'AT+ONE')
			started(); wait_release(); return { 'first' }
		end):wrap(function(_, _, lines) return lines end)
	end, function(owner)
		local first = send(owner, A, 'AT+ONE'); wait_started()
		local caller = assert(owner:child())
		send(caller, A, 'AT+ABANDON', { on_admitted = queued }); wait_queued()
		local lines, err = fibers.perform(at.send_op(A, 'AT+REJECT'))
		assert(not lines and err:find('AT proxy busy', 1, true))
		caller:cancel('left'); fibers.perform(caller:join_op())
		release(); result(first, 'first'); sleep.sleep(0.01)
		assert(count == 1)
	end, { queue_len = 1 })
end

function T.queued_request_deadline_prevents_later_dispatch()
	local started, wait_started = signal()
	local release, wait_release = signal()
	with_proxy(function(_, command)
		return scope.run_op(function()
			assert(command == 'AT+ONE'); started(); wait_release(); return { 'first' }
		end):wrap(function(_, _, lines) return lines end)
	end, function(owner)
		local first = send(owner, A, 'AT+ONE'); wait_started()
		local second = send(owner, A, 'AT+EXPIRED', { queue_timeout_s = 0.01 })
		assert(fibers.perform(second:recv_op()).err == 'at_queue_timeout')
		release(); result(first, 'first'); sleep.sleep(0.01)
	end)
end

function T.owner_shutdown_closes_active_submissions_and_wakes_queued_waiters()
	local started, wait_started = signal()
	local queued, wait_queued = signal()
	local closed, count = false, 0
	with_proxy(function()
		return scope.run_op(function(s)
			count = count + 1; s:finally(function() closed = true end)
			started(); return fibers.perform(op.never())
		end):wrap(function(_, _, lines) return lines end)
	end, function(owner, proxy)
		local first = send(owner, A, 'AT+ONE'); wait_started()
		local second = send(owner, A, 'AT+TWO', { on_admitted = queued }); wait_queued()
		fibers.perform(proxy:shutdown_op())
		for _, rx in ipairs({ first, second }) do assert(fibers.perform(rx:recv_op()).err == 'AT proxy closed') end
		assert(closed and count == 1)
	end)
end

function T.errors_and_missing_modems_release_the_local_queue_without_retargeting()
	local count = 0
	with_proxy(function(address)
		assert(address == A); count = count + 1
		if count == 1 then return op.always(nil, 'at_mm_modem_unavailable') end
		return op.always({ 'second' })
	end, function(owner)
		local first, second = send(owner, A, 'AT'), send(owner, A, 'AT')
		assert(fibers.perform(first:recv_op()).err == 'at_mm_modem_unavailable')
		result(second, 'second')
	end)
end

function T.firmware_and_pdp_callers_submit_current_modem_object_and_consume_payload_lines()
	local commands = {}
	with_proxy(function(address, command, opts)
		assert(address == A)
		if opts.on_dispatch then opts.on_dispatch() end
		commands[#commands + 1] = command
		if command == 'AT+QGMR' then return op.always({ 'RM520N_01.203.01.203' }) end
		if command == 'AT+CGDCONT?' then return op.always({ '+CGDCONT: 1,"IP","","",0,0' }) end
		if command == 'AT+CGACT?' then return op.always({ '+CGACT: 1,1' }) end
		error('Unexpected modem command')
	end, function()
		local backend = { identity = { address = A, at_port = '/dev/must-not-open' } }
		quectel.add_model_funcs(backend, { model = 'rm520n' })
		local firmware, err = backend._read_firmware(backend.identity)
		assert(firmware == 'RM520N_01.203.01.203' and err == '')
		local info, info_err = backend:read_pdp_info()
		assert(info and info_err == '' and info.pdp_contexts[1].active)
		assert(#commands == 3)
	end)
end

function T.validation_and_unbound_facade_never_submit_commands()
	run.run(function(owner)
		at.clear_bound_proxy()
		assert(select(2, fibers.perform(at.send_op(A, 'AT'))) == 'AT proxy is not bound')
		local proxy = proxy_mod.new({ send_op = function() error('Invalid request dispatched') end })
		assert(proxy:start(owner)); assert(at.bind_proxy(proxy))
		owner:finally(function() at.clear_bound_proxy(proxy) end)
		for _, args in ipairs({ { '/dev/ttyUSB7', 'AT' }, { 'any', 'AT' }, { A, 'AT\rAT' },
			{ A, 'AT\000' }, { A, 'AT', { timeout_s = -1 } }, { A, 'AT', { queue_timeout_s = 0 } } }) do
			local lines, err = fibers.perform(at.send_op(unpack(args)))
			assert(lines == nil and err)
		end
	end)
end

function T.external_waiters_are_closed_when_the_owner_exits_and_rebinding_waits_for_cleanup()
	run.run(function(root)
		local owner = assert(root:child())
		local started, wait_started = signal()
		local proxy = proxy_mod.new({ send_op = function() started(); return op.never() end })
		assert(proxy:start(owner)); assert(at.bind_proxy(proxy))
		root:finally(function() at.clear_bound_proxy() end)
		local first = send(root, A, 'AT'); wait_started()
		owner:cancel('manager exited')
		local replacement = proxy_mod.new(); assert(replacement:start(root))
		assert(not at.bind_proxy(replacement))
		fibers.perform(owner:join_op())
		assert(proxy.closed and proxy.stopped)
		assert(fibers.perform(first:recv_op()).err == 'AT proxy closed')
		assert(at.bind_proxy(replacement)); fibers.perform(replacement:shutdown_op())
	end)
end

function T.idle_modem_queues_retire_so_repeated_reenumeration_does_not_accumulate_workers()
	with_proxy(function(_, command) return op.always({ command }) end, function(owner, proxy)
		for id = 1, 5 do
			result(send(owner, tostring(id), 'AT'), 'AT')
			assert(next(proxy.modems or proxy.ports) == nil, 'Completed modem object retained an idle worker')
		end
	end)
end

function T.queued_request_options_are_frozen_at_admission()
	local started, wait_started = signal()
	local queued, wait_queued = signal()
	local release, wait_release = signal()
	with_proxy(function(_, command, opts)
		return scope.run_op(function()
			if command == 'AT+ONE' then started(); wait_release()
			else assert(opts.timeout_s == 0.05 and opts.extra.value == 'original') end
			return { command }
		end):wrap(function(_, _, lines) return lines end)
	end, function(owner)
		local first = send(owner, A, 'AT+ONE'); wait_started()
		local opts = { timeout_s = 0.05, extra = { value = 'original' }, on_admitted = queued }
		local second = send(owner, A, 'AT+TWO', opts); wait_queued()
		opts.timeout_s = 0.001; opts.extra.value = 'changed'
		release(); result(first, 'AT+ONE'); result(second, 'AT+TWO')
	end)
end

return T
