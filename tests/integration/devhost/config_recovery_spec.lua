local cjson          = require 'cjson.safe'
local busmod         = require 'bus'

local runfibers      = require 'tests.support.run_virtual_fibers'
local probe          = require 'tests.support.bus_probe'
local fake_hal_mod   = require 'tests.support.fake_hal'
local test_diag      = require 'tests.support.test_diag'

local config_service = require 'services.config'
local fibers         = require 'fibers'
local time_harness   = require 'tests.support.time_harness'

local T = {}

local function decode_json(s)
	local v, err = cjson.decode(s)
	assert(v ~= nil, tostring(err))
	return v
end

local function config_timings()
	return {
		hal_wait_timeout_s       = 0.25,
		heartbeat_s              = 60.0,
		persist_debounce_s       = 0.02,
		persist_max_delay_s      = 0.05,
		persist_retry_initial_s  = 0.02,
		persist_retry_max_s      = 0.05,
	}
end

function T.devhost_config_recovers_after_failed_persist_retry()
	runfibers.run_auto(function(scope)
		local bus = busmod.new()
		local fake_hal = fake_hal_mod.new({
			backend = 'fakehal',
			caps = { read_state = true, write_state = true },
			scripted = {
				read_state = { { ok = true, found = false } },
				write_state = {
					{ ok = false, err = 'disk full' },
					{ ok = true },
				},
			},
		})
		fake_hal:start(bus:connect(), { name = 'hal' })

		local status_events = {}
		local diag = test_diag.for_stack(scope, bus, { config = true, obs = true, max_records = 300, fake_hal = fake_hal })
		test_diag.add_calls(diag, 'status_events', status_events)
		test_diag.add_subsystem(diag, 'device', {
			summary_fn = test_diag.retained_fn(bus:connect(), { 'state', 'device' }),
		})

		local conn = bus:connect()
		local sub = conn:subscribe({ 'svc', 'config', 'status' }, { queue_len = 32 })
		local ok_collector, cerr = scope:spawn(function()
			while true do
				local msg = sub:recv()
				if not msg then return end
				status_events[#status_events + 1] = msg.payload
			end
		end)
		assert(ok_collector, tostring(cerr))

		local ok_spawn, err = scope:spawn(function()
			config_service.start(bus:connect(), { name = 'config', env = 'dev', timings = config_timings() })
		end)
		assert(ok_spawn, tostring(err))

		local ready = probe.wait_until(function()
			for i = 1, #status_events do
				local p = status_events[i]
				if type(p) == 'table' and p.state == 'running' then return true end
			end
			return false
		end, { timeout = 0.75, interval = 0.01 })
		if not ready then diag:fail('expected config to reach running') end

		local req_conn = bus:connect()
		local reply, rerr = req_conn:call({ 'cmd', 'config', 'set' }, {
			service = 'net',
			data = { schema = 'devicecode.net/1', answer = 42 },
		}, { timeout = 0.25 })
		assert(reply ~= nil, tostring(rerr))
		assert(reply.ok == true)

		local degraded_index = nil
		local saw_degraded = probe.wait_until(function()
			for i = 1, #status_events do
				local p = status_events[i]
				if type(p) == 'table' and p.state == 'degraded' and tostring(p.reason) == 'persist_failed' then
					degraded_index = i
					return true
				end
			end
			return false
		end, { timeout = 0.75, interval = 0.01 })
		if not saw_degraded then diag:fail('expected degraded after failed persist') end

		local saw_recovered = probe.wait_until(function()
			if degraded_index == nil then return false end
			for i = degraded_index + 1, #status_events do
				local p = status_events[i]
				if type(p) == 'table' and p.state == 'running' then return true end
			end
			return false
		end, { timeout = 0.75, interval = 0.01 })
		if not saw_recovered then diag:fail('expected recovery to running after retry') end

		local writes = {}
		for i = 1, #fake_hal.calls do
			local c = fake_hal.calls[i]
			if c.method == 'write_state' then writes[#writes + 1] = c end
		end
		assert(#writes >= 2, 'expected at least two write_state attempts')

		local blob1 = decode_json(writes[1].req.data)
		local blob2 = decode_json(writes[2].req.data)
		assert(blob1.net.rev == 1)
		assert(blob2.net.rev == 1)
		assert(blob1.net.data.answer == 42)
		assert(blob2.net.data.answer == 42)
	end, { timeout = 1.5 })
end

function T.devhost_config_missing_write_route_keeps_backoff_after_flush_deadline()
	runfibers.run_auto(function(scope, clock)
		local bus = busmod.new()
		local hal_conn = bus:connect()
		local write_ep
		local bind = hal_conn.bind
		function hal_conn:bind(topic, opts)
			local ep = bind(self, topic, opts)
			if table.concat(topic, '/') == 'cap/fs/state/rpc/write' then write_ep = ep end
			return ep
		end
		local fake_hal = fake_hal_mod.new({
			caps = { read_state = true, write_state = true },
			scripted = {
				read_state = { { ok = true, found = false } },
				write_state = { { ok = true } },
			},
		})
		fake_hal:start(hal_conn)

		local conn = bus:connect()
		local attempts = {}
		local call_op = conn.call_op
		function conn:call_op(topic, payload, opts)
			if table.concat(topic, '/') == 'cap/fs/state/rpc/write' then
				attempts[#attempts + 1] = fibers.now()
				-- A scheduler timeout cannot interrupt the old synchronous retry loop.
				assert(#attempts <= 8, 'persistence retry spun without yielding')
			end
			return call_op(self, topic, payload, opts)
		end
		assert(scope:spawn(function()
			config_service.start(conn, { timings = {
				hal_wait_timeout_s = 1,
				heartbeat_s = 60,
				persist_debounce_s = 0.25,
				persist_max_delay_s = 1,
				persist_retry_initial_s = 0.5,
				persist_retry_max_s = 2,
			} })
		end))
		time_harness.flush_ticks(20)
		local request_conn = bus:connect()
		local status_view = request_conn:retained_view({ 'svc', 'config', 'status' })
		local status = status_view:get({ 'svc', 'config', 'status' })
		assert(status and status.payload.state == 'running', 'config did not start')
		assert(write_ep, 'state write endpoint was not bound')
		hal_conn:unbind(write_ep)
		local reply, err = request_conn:call({ 'cmd', 'config', 'set' }, {
			service = 'net', data = { schema = 'devicecode.net/1', answer = 42 },
		}, { timeout = 1 })
		assert(reply and reply.ok, tostring(err))
		local started = fibers.now()
		local function advance(dt)
			clock:advance(dt)
			time_harness.flush_ticks(5)
		end
		advance(0.25)
		assert(#attempts == 1 and attempts[1] == started + 0.25)
		advance(0.5)
		assert(#attempts == 2 and attempts[2] == started + 0.75)
		advance(0.25) -- The original coalescing deadline has now expired.
		assert(#attempts == 2, 'flush deadline bypassed retry backoff')
		advance(0.75)
		assert(#attempts == 3 and attempts[3] == started + 1.75)
		advance(0.5)
		assert(#attempts == 3, 'retry did not retain its exponential backoff')
		fake_hal:_start_capability_rpc(hal_conn, 'fs', 'state', 'write', 'write_state')
		advance(1.5)
		assert(#attempts == 4 and attempts[4] == started + 3.75)
		local writes = 0
		for _, call in ipairs(fake_hal.calls) do
			if call.method == 'write_state' then
				writes = writes + 1
				assert(decode_json(call.req.data).net.data.answer == 42)
			end
		end
		assert(writes == 1, 'pending configuration did not recover when the route returned')
		advance(2)
		assert(#attempts == 4, 'successful persistence did not clear dirty state')
	end, { monotonic = 100 })
end

return T
