-- One FIFO worker per serial port, owned by an explicit lifetime scope.
-- Caller cancellation withdraws queued work. Once started, the proxy owns the
-- exchange through its final response; abandoning a wait never releases a port.
local fibers = require 'fibers'
local scope = require 'fibers.scope'
local op = require 'fibers.op'
local sleep = require 'fibers.sleep'
local mailbox = require 'fibers.mailbox'
local queue = require 'devicecode.support.queue'
local tablex = require 'shared.table'
local stdlib = require 'posix.stdlib'
local transport = require 'services.hal.backends.modem.at_transport'

local M = {}
local Proxy = {}
Proxy.__index = Proxy

local function reply(request, lines, err)
	if request.completed then return end
	request.completed = true
	queue.try_admit_now(request.reply, { lines = lines, err = err })
end

function M.new(opts)
	opts = opts or {}
	local capacity = opts.queue_len or 16
	assert(type(capacity) == 'number' and capacity > 0 and capacity < math.huge
		and capacity % 1 == 0, 'queue_len must be a positive integer')
	return setmetatable({ ports = {}, capacity = capacity, send = opts.send_op or transport.send_op }, Proxy)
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

function Proxy:_exchange(worker, port, request)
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
		reply(request, nil, 'at_command_timeout')
		-- Keep the original reader alive. Sending another command before its
		-- final response would allow a late OK to complete the wrong request.
		result = fibers.perform(done_rx:recv_op())
	end
	child:cancel('AT exchange complete')
	fibers.perform(child:join_op())
	reply(request, result.lines, result.err)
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
			if not request.abandoned then self:_exchange(worker, port, request) end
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
		if type(timeout_s) ~= 'number' or timeout_s <= 0 or timeout_s >= math.huge or timeout_s ~= timeout_s then
			return nil, 'AT timeout must be a finite positive number'
		end
		local port, err = self:_port(path)
		if not port then return nil, err end
		local tx, rx = mailbox.new(1, { full = 'reject_newest' })
		local request = { command = command, opts = tablex.deep_copy(opts), timeout_s = timeout_s, reply = tx }
		waiter:finally(function() request.abandoned = true end)
		local admitted, admit_err = queue.try_admit_now(port.tx, request)
		if not admitted then
			return nil, 'AT proxy busy: ' .. tostring(admit_err)
		end
		port.pending[request] = true
		if opts.on_admitted then opts.on_admitted() end
		local result = fibers.perform(rx:recv_op())
		if not result then return nil, 'AT proxy closed' end
		return result.lines, result.err
	end):wrap(function(status, _, lines, err)
		if status == 'cancelled' then return nil, 'cancelled' end
		if status ~= 'ok' then return nil, 'AT request failed: ' .. tostring(lines or status) end
		return lines, err
	end)
end

return M
