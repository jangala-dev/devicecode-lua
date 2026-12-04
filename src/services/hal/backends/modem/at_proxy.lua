-- One FIFO worker per serial port, owned by an explicit lifetime scope.
-- Caller cancellation withdraws queued work. Active exchanges remain owned by
-- the worker until a terminal response or bounded stream recovery completes.
local fibers = require 'fibers'
local scope = require 'fibers.scope'
local op = require 'fibers.op'
local sleep = require 'fibers.sleep'
local mailbox = require 'fibers.mailbox'
local queue = require 'devicecode.support.queue'
local tablex = require 'shared.table'
local stdlib = require 'posix.stdlib'
local transport = require 'services.hal.backends.modem.at_transport'
local recovery = require 'services.hal.backends.modem.at_recovery'

local M = {}
local Proxy = {}
Proxy.__index = Proxy

local function reply(request, lines, err)
	if request.completed then return end
	request.completed = true
	queue.try_admit_now(request.reply, { lines = lines, err = err })
end

local function positive(value)
	return type(value) == 'number' and value > 0 and value < math.huge and value == value
end

function M.new(opts)
	opts = opts or {}
	local capacity = opts.queue_len or 16
	assert(type(capacity) == 'number' and capacity > 0 and capacity < math.huge
		and capacity % 1 == 0, 'queue_len must be a positive integer')
	local recover = tablex.deep_copy(opts.recovery or {})
	recover.timeout_s = recover.timeout_s or 10
	recover.probe_timeout_s = recover.probe_timeout_s or 1
	recover.quiet_s = recover.quiet_s or 0.5
	for _, value in pairs(recover) do assert(positive(value), 'Invalid AT recovery duration') end
	local drain_timeout = opts.drain_timeout_s or 0.1
	assert(positive(drain_timeout), 'Invalid AT drain duration')
	return setmetatable({ ports = {}, capacity = capacity, send = opts.send_op or transport.send_op,
		recovery = recover, drain_timeout_s = drain_timeout, log = opts.log }, Proxy)
end

function Proxy:start(owner)
	if self.closed then return nil, 'AT proxy closed' end
	if self.scope then return true end
	if not owner then return nil, 'AT proxy owner scope required' end
	local child, err = owner:child()
	if not child then return nil, err end
	self.scope = child
	child:finally(function()
		self:terminate('AT proxy owner closed')
		self.stopped = true
	end)
	return true
end

function Proxy:terminate(reason)
	if self.closed then return end
	self.closed = true
	for _, port in pairs(self.ports) do
		port.tx:close(reason or 'AT proxy closed')
		for request in pairs(port.pending) do
			request.completed = true
			request.reply:close('AT proxy closed')
		end
	end
	if self.scope then self.scope:cancel(reason or 'AT proxy closed') end
end

function Proxy:shutdown_op(reason)
	return op.guard(function()
		self:terminate(reason)
		if not self.scope then return op.always(true) end
		return self.scope:join_op():wrap(function() return true end)
	end)
end

function Proxy:_recover(port)
	if self.log then self.log:warn({ what = 'at_recovery_started', port = port.path }) end
	local ok, err = fibers.perform(recovery.run_op(port.path, self.recovery))
	port.unhealthy = not ok
	if self.log then
		self.log[ok and 'info' or 'warn'](self.log, {
			what = ok and 'at_recovery_completed' or 'at_recovery_failed', port = port.path, err = err,
		})
	end
	if not ok then
		for request in pairs(port.pending) do
			request.abandoned = true
			reply(request, nil, 'at_recovery_failed')
		end
	end
	return ok
end

function Proxy:_exchange(worker, port, request)
	request.started = true
	local done_tx, done_rx = mailbox.new(1, { full = 'reject_newest' })
	local child = assert(worker:child())
	assert(child:spawn(function()
		local status, _, lines, err = scope.run(function()
			return fibers.perform(self.send(port.path, request.command, request.opts))
		end)
		if status ~= 'ok' then lines, err = nil, 'AT exchange failed: ' .. tostring(lines or status) end
		queue.try_admit_now(done_tx, { lines = lines, err = err })
	end))
	local which, result = fibers.perform(op.named_choice({
		response = done_rx:recv_op(), timeout = sleep.sleep_op(request.timeout_s),
	}))
	if which == 'timeout' then
		if self.log then self.log:warn({ what = 'at_command_timeout', port = port.path,
			command = request.command:match('^[%w%+%?]+') }) end
		reply(request, nil, 'at_command_timeout')
		-- Allow a short bounded drain for a late terminal before taking over
		-- the stream. A missing OK must never hold this worker indefinitely.
		which, result = fibers.perform(op.named_choice({
			response = done_rx:recv_op(), timeout = sleep.sleep_op(self.drain_timeout_s),
		}))
	end
	child:cancel('AT exchange complete')
	fibers.perform(child:join_op())
	if which == 'timeout' then
		self:_recover(port)
	else
		reply(request, result.lines, result.err)
		-- I/O failures do not establish a terminal boundary either.
		port.unhealthy = result.lines == nil
	end
end

function Proxy:_port(path)
	local key = stdlib.realpath(path) or path
	if self.ports[key] then return self.ports[key] end
	local tx, rx = mailbox.new(self.capacity, { full = 'reject_newest' })
	local port = { tx = tx, path = key, pending = {} }
	self.ports[key] = port
	local ok, err = self.scope:spawn(function(worker)
		while not self.closed do
			local request = fibers.perform(rx:recv_op())
			if not request then break end
			if not request.abandoned and fibers.now() < request.queue_deadline then
				if port.unhealthy then self:_recover(port) end
				if not request.abandoned and fibers.now() < request.queue_deadline then
					self:_exchange(worker, port, request)
				end
			end
			if not request.completed then reply(request, nil, 'at_queue_timeout') end
			port.pending[request] = nil
		end
	end)
	if not ok then
		self.ports[key] = nil
		tx:close(err)
		return nil, err
	end
	return port
end

function Proxy:send_op(path, command, opts)
	opts = opts or {}
	return scope.run_op(function(waiter)
		if self.closed or not self.scope then return nil, 'AT proxy is not running' end
		if type(path) ~= 'string' or path == '' then return nil, 'AT port required' end
		if type(command) ~= 'string' or command == '' or command:find('[\r\n]') then
			return nil, 'AT command must be a nonempty single line'
		end
		local timeout_s = opts.timeout_s or 10
		local queue_timeout_s = opts.queue_timeout_s or 30
		if not positive(queue_timeout_s) then return nil, 'AT queue timeout must be finite and positive' end
		if type(timeout_s) ~= 'number' or timeout_s <= 0 or timeout_s >= math.huge or timeout_s ~= timeout_s then
			return nil, 'AT timeout must be a finite positive number'
		end
		local port, err = self:_port(path)
		if not port then return nil, err end
		local tx, rx = mailbox.new(1, { full = 'reject_newest' })
		local request = { command = command, opts = tablex.deep_copy(opts), timeout_s = timeout_s, reply = tx,
			queue_deadline = fibers.now() + queue_timeout_s }
		waiter:finally(function() request.abandoned = true end)
		local admitted, admit_err = queue.try_admit_now(port.tx, request)
		if not admitted then
			return nil, 'AT proxy busy: ' .. tostring(admit_err)
		end
		port.pending[request] = true
		if opts.on_admitted then opts.on_admitted() end
		local which, result = fibers.perform(op.named_choice({
			response = rx:recv_op(), timeout = sleep.sleep_op(queue_timeout_s),
		}))
		if which == 'timeout' then
			if not request.started then return nil, 'at_queue_timeout' end
			result = fibers.perform(rx:recv_op())
		end
		if not result then return nil, 'AT proxy closed' end
		return result.lines, result.err
	end):wrap(function(status, _, lines, err)
		if status == 'cancelled' then return nil, 'cancelled' end
		if status ~= 'ok' then return nil, 'AT request failed: ' .. tostring(lines or status) end
		return lines, err
	end)
end

return M
