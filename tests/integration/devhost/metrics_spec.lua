-- tests/integration/metrics/service_spec.lua
--
-- Service-level integration tests for the metrics service.
-- Each test spins up the full metrics service in a child fiber scope,
-- interacts with it via bus messages, and asserts on the output.
--
-- Virtual time is installed inside each runfibers.run callback so that the
-- real-clock timeout guard in run_fibers.lua still functions correctly.

local fibers       = require 'fibers'
local perform      = fibers.perform
local op           = require 'fibers.op'
local busmod       = require 'bus'
local json         = require 'cjson.safe'
local crash_record = require 'devicecode.crash_record'
local virtual_time = require 'tests.support.virtual_time'
local time_harness = require 'tests.support.time_harness'
local runfibers    = require 'tests.support.run_fibers'

-------------------------------------------------------------------------------
-- Module-level constants
-------------------------------------------------------------------------------

-- Sample mainflux.cfg the mock HAL returns for every read request.
local MAINFLUX_CFG = json.encode({
	thing_key = 'test-thing-key',
	channels  = {
		{ id = 'ch-data',    name = 'test_data',    metadata = { channel_type = 'data' } },
		{ id = 'ch-control', name = 'test_control', metadata = { channel_type = 'control' } },
	},
})

-------------------------------------------------------------------------------
-- Helpers (shared across all tests in this file)
-------------------------------------------------------------------------------

local function make_bus()
	return busmod.new({ q_length = 100, s_wild = '+', m_wild = '#' })
end

local function new_test_clock()
	return virtual_time.install({ monotonic = 0, realtime = 1700000000 })
end

local function flush_ticks(max_ticks)
	time_harness.flush_ticks(max_ticks or 20)
end

-- Subscribe to obs/v1/metrics/output/# and wait for the next message,
-- advancing the virtual clock in steps until one arrives or timeout lapses.
local function recv_metric(clock, sub, timeout_s)
	local step     = 0.05
	local max_ticks = 20
	local elapsed  = 0
	while true do
		local ok, msg = time_harness.try_op_now(function() return sub:recv_op() end)
		if ok then return msg end
		if elapsed >= timeout_s then return nil end
		local advance = math.min(step, timeout_s - elapsed)
		clock:advance(advance)
		time_harness.flush_ticks(max_ticks)
		elapsed = elapsed + advance
	end
end

-- Drain all currently-available messages without advancing time.
local function drain_non_status(sub, max_ticks)
	max_ticks = max_ticks or 20
	local messages = {}
	for tick = 1, max_ticks do
		local saw_any = false
		while true do
			local ok, msg = time_harness.try_op_now(function() return sub:recv_op() end)
			if not ok then break end
			saw_any = true
			messages[#messages + 1] = msg
		end
		if not saw_any or tick == max_ticks then break end
		time_harness.flush_ticks(1)
	end
	return messages
end

-- Bind cap/fs/configs/rpc/read and respond with MAINFLUX_CFG forever.
-- The metrics service uses the plural 'configs' path which fake_hal does not cover.
local function start_mock_hal(conn, root_scope)
	local ep = conn:bind(
		{ 'cap', 'fs', 'credentials', 'rpc', 'read' },
		{ queue_len = 5 })

	root_scope:spawn(function()
		while true do
			local req, _ = perform(ep:recv_op())
			if not req then break end
			req:reply({ ok = true, reason = MAINFLUX_CFG })
		end
	end)
end

-- Start the metrics service in a fresh child scope.
-- Clears package.loaded so each test gets a clean module-level State.
local function start_metrics(bus, root_scope, opts)
	local svc_scope = root_scope:child()
	svc_scope:spawn(function()
		package.loaded['services.metrics'] = nil
		local metrics  = require 'services.metrics'
		local svc_conn = bus:connect()
		metrics.start(svc_conn, opts or { name = 'metrics' })
	end)
	return svc_scope
end

local function stop_scope(svc_scope)
	svc_scope:cancel('test done')
	perform(svc_scope:join_op())
end

local METRICS_SCHEMA = 'devicecode.config/metrics/1'

local function bus_pipeline_config(metric_name, publish_period, process)
	return {
		data = {
			schema         = METRICS_SCHEMA,
			publish_period = publish_period or 0.1,
			pipelines = {
				[metric_name] = {
					protocol = 'bus',
					process  = process or {},
				},
			},
		},
	}
end

-------------------------------------------------------------------------------
-- Tests
-------------------------------------------------------------------------------

local T = {}

function T.cloud_heartbeat_remains_fresh_across_idle_publish_windows()
	runfibers.run(function(scope)
		local clock = new_test_clock()
		scope:finally(function() clock:restore() end)
		local bus = make_bus()
		local conn = bus:connect()
		conn:retain({ 'cap', 'fs', 'credentials', 'state' }, 'added')
		start_mock_hal(conn, scope)
		conn:retain({ 'state', 'time', 'synced' }, true)

		local file = assert(io.open('../src/configs/bigbox-v1-cm-2.json', 'r'))
		local cfg = assert(json.decode(file:read('*a'))).metrics
		file:close()
		-- Exercise shipped processors through the normal publisher without real HTTP.
		for _, entry in pairs(cfg.data.pipelines) do entry.protocol = 'bus' end
		conn:retain({ 'cfg', 'metrics' }, cfg)
		local result_sub = conn:subscribe(
			{ 'obs', 'v1', 'metrics', 'output', 'system', 'heartbeat' }, { queue_len = 10 })
		local metrics_scope = start_metrics(bus, scope)
		flush_ticks()

		-- Start just after the publisher so a full-period-old heartbeat is exposed.
		clock:advance(0.1)
		local base = require 'devicecode.service_base'
		local system = require 'services.system'
		local producer_scope = scope:child()
		producer_scope:spawn(system._test.cloud_heartbeat_fiber, base.new(conn, { name = 'system' }))
		flush_ticks()
		for tick = 1, 2 do
			clock:advance(30)
			flush_ticks()
			clock:advance(29.9)
			flush_ticks()
			local ready, msg = time_harness.try_op_now(function() return result_sub:recv_op() end)
			assert(ready and msg, 'idle heartbeat must be published in every one-minute window')
			assert(msg.payload.value == 1)
			local age_ms = clock:realtime() * 1000 - msg.payload.time
			assert(age_ms <= 30001, 'heartbeat must retain freshness margin inside the online window')
			if tick == 1 then clock:advance(0.1); flush_ticks() end
		end
		stop_scope(producer_scope)
		stop_scope(metrics_scope)
		clock:restore()
	end, { timeout = 180 })
end

-- Publish a metric and verify the processed value is re-published on the bus.
function T.metric_published_via_bus()
	runfibers.run(function(scope)
		local clock     = new_test_clock()
		scope:finally(function() clock:restore() end)
		local bus       = make_bus()
		local test_conn = bus:connect()

		test_conn:retain({ 'cap', 'fs', 'credentials', 'state' }, 'added')
		start_mock_hal(test_conn, scope)
		test_conn:retain({ 'state', 'time', 'synced' }, true)

		local result_sub = test_conn:subscribe(
			{ 'obs', 'v1', 'metrics', 'output', '#' },
			{ queue_len = 10, full = 'drop_oldest' })

		test_conn:retain({ 'cfg', 'metrics' }, bus_pipeline_config('sim', 0.1))

		local svc_scope = start_metrics(bus, scope)
		flush_ticks()

		test_conn:publish(
			{ 'obs', 'v1', 'modem', 'metric', 'sim' },
			{ value = 'present', namespace = { 'modem', 1, 'sim' } })

		local msg = recv_metric(clock, result_sub, 0.5)

		assert(msg ~= nil, 'expected bus publish of sim metric')
		assert(msg.payload.value == 'present',
			'expected value=present, got ' .. tostring(msg.payload.value))

		stop_scope(svc_scope)
		clock:restore()
	end, { timeout = 3.0 })
end

-- A namespace field in the payload overrides the output bus topic segments.
function T.namespace_overrides_topic_key()
	runfibers.run(function(scope)
		local clock     = new_test_clock()
		scope:finally(function() clock:restore() end)
		local bus       = make_bus()
		local test_conn = bus:connect()

		test_conn:retain({ 'cap', 'fs', 'credentials', 'state' }, 'added')
		start_mock_hal(test_conn, scope)
		test_conn:retain({ 'state', 'time', 'synced' }, true)

		local result_sub = test_conn:subscribe(
			{ 'obs', 'v1', 'metrics', 'output', '#' },
			{ queue_len = 10, full = 'drop_oldest' })

		test_conn:retain({ 'cfg', 'metrics' }, bus_pipeline_config('rx_bytes', 0.1))
		local svc_scope = start_metrics(bus, scope)
		flush_ticks()

		test_conn:publish(
			{ 'obs', 'v1', 'network', 'metric', 'rx_bytes' },
			{ value = 1024, namespace = { 'wan', 'rx_bytes' } })

		local msg = recv_metric(clock, result_sub, 0.5)

		assert(msg ~= nil, 'expected bus publish with namespace key')
		assert(msg.topic[5] == 'wan',
			'expected topic[5]=wan, got ' .. tostring(msg.topic[5]))
		assert(msg.topic[6] == 'rx_bytes',
			'expected topic[6]=rx_bytes, got ' .. tostring(msg.topic[6]))
		assert(msg.payload.value == 1024,
			'expected value=1024, got ' .. tostring(msg.payload.value))

		stop_scope(svc_scope)
		clock:restore()
	end, { timeout = 3.0 })
end

-- A metric with no matching pipeline is silently dropped.
function T.unknown_metric_dropped()
	runfibers.run(function(scope)
		local clock     = new_test_clock()
		scope:finally(function() clock:restore() end)
		local bus       = make_bus()
		local test_conn = bus:connect()

		test_conn:retain({ 'cap', 'fs', 'credentials', 'state' }, 'added')
		start_mock_hal(test_conn, scope)
		test_conn:retain({ 'state', 'time', 'synced' }, true)

		local result_sub = test_conn:subscribe(
			{ 'obs', 'v1', 'metrics', 'output', '#' },
			{ queue_len = 10, full = 'drop_oldest' })

		-- Config only knows about 'sim'; we will publish 'rx_bytes'.
		test_conn:retain({ 'cfg', 'metrics' }, bus_pipeline_config('sim', 0.1))
		local svc_scope = start_metrics(bus, scope)
		flush_ticks()

		test_conn:publish(
			{ 'obs', 'v1', 'network', 'metric', 'rx_bytes' },
			{ value = 9999 })

		clock:advance(0.25)
		time_harness.flush_ticks(20)
		local messages = drain_non_status(result_sub)

		assert(#messages == 0,
			'expected 0 messages for unknown metric, got ' .. tostring(#messages))

		stop_scope(svc_scope)
		clock:restore()
	end, { timeout = 3.0 })
end

-- DiffTrigger with any-change suppresses the second publish when value is unchanged.
function T.difftrigger_suppresses_unchanged_value()
	runfibers.run(function(scope)
		local clock     = new_test_clock()
		scope:finally(function() clock:restore() end)
		local bus       = make_bus()
		local test_conn = bus:connect()

		test_conn:retain({ 'cap', 'fs', 'credentials', 'state' }, 'added')
		start_mock_hal(test_conn, scope)
		test_conn:retain({ 'state', 'time', 'synced' }, true)

		local result_sub = test_conn:subscribe(
			{ 'obs', 'v1', 'metrics', 'output', '#' },
			{ queue_len = 10, full = 'drop_oldest' })

		test_conn:retain({ 'cfg', 'metrics' }, bus_pipeline_config('sim', 0.1, {
			{ type = 'DiffTrigger', diff_method = 'any-change' },
		}))
		local svc_scope = start_metrics(bus, scope)
		flush_ticks()

		-- First publish: new value — should pass DiffTrigger.
		test_conn:publish(
			{ 'obs', 'v1', 'modem', 'metric', 'sim' },
			{ value = 'present' })

		local msg1 = recv_metric(clock, result_sub, 0.4)
		assert(msg1 ~= nil, 'expected first publish to pass DiffTrigger')
		assert(msg1.payload.value == 'present',
			'unexpected value: ' .. tostring(msg1.payload.value))

		-- Second publish: same value — DiffTrigger must suppress it.
		test_conn:publish(
			{ 'obs', 'v1', 'modem', 'metric', 'sim' },
			{ value = 'present' })

		clock:advance(0.25)
		time_harness.flush_ticks(20)

		local ok, m = time_harness.try_op_now(function() return result_sub:recv_op() end)
		assert(not ok or m == nil, 'second publish should be suppressed by DiffTrigger')

		stop_scope(svc_scope)
		clock:restore()
	end, { timeout = 3.0 })
end

-- DeltaValue transforms a cumulative counter into a per-period delta.
function T.delta_value_pipeline()
	runfibers.run(function(scope)
		local clock     = new_test_clock()
		scope:finally(function() clock:restore() end)
		local bus       = make_bus()
		local test_conn = bus:connect()

		test_conn:retain({ 'cap', 'fs', 'credentials', 'state' }, 'added')
		start_mock_hal(test_conn, scope)
		test_conn:retain({ 'state', 'time', 'synced' }, true)

		local result_sub = test_conn:subscribe(
			{ 'obs', 'v1', 'metrics', 'output', '#' },
			{ queue_len = 10, full = 'drop_oldest' })

		test_conn:retain({ 'cfg', 'metrics' }, bus_pipeline_config('rx_bytes', 0.1, {
			{ type = 'DeltaValue', initial_val = 0 },
		}))
		local svc_scope = start_metrics(bus, scope)
		flush_ticks()

		-- First reading: 1000 bytes; delta from initial 0 = 1000.
		test_conn:publish(
			{ 'obs', 'v1', 'network', 'metric', 'rx_bytes' },
			{ value = 1000 })

		local msg1 = recv_metric(clock, result_sub, 0.4)
		assert(msg1 ~= nil, 'expected first delta publish')
		assert(msg1.payload.value == 1000,
			'expected delta=1000, got ' .. tostring(msg1.payload.value))

		-- Second reading: 1500 bytes; delta from 1000 = 500.
		test_conn:publish(
			{ 'obs', 'v1', 'network', 'metric', 'rx_bytes' },
			{ value = 1500 })

		local msg2 = recv_metric(clock, result_sub, 0.4)
		assert(msg2 ~= nil, 'expected second delta publish')
		assert(msg2.payload.value == 500,
			'expected delta=500, got ' .. tostring(msg2.payload.value))

		stop_scope(svc_scope)
		clock:restore()
	end, { timeout = 3.0 })
end

-- Runs metrics with a stubbed HTTP publisher and a crash record already on file.
local function with_pending_crash(synced, body, opts)
	opts = opts or {}
	local original_http_mod = package.loaded['services.metrics.http']
	local sent = {}
	package.loaded['services.metrics.http'] = {
		start_http_publisher = function()
			local channel = { should_report = function() return false end }
			channel.put_op = function(_, data)
				data.channel = channel
				sent[#sent + 1] = data
				return op.always(nil) -- as the real channel does when there's room
			end
			return channel
		end,
	}

	local path = os.tmpname()
	os.remove(path)
	local function new_store(mono)
		return crash_record.new({
			path = path, boot_id = 'boot-1',
			monotonic = function() return mono end,
			read_system_log = function() return '' end,
		})
	end
	local earlier = new_store(500)
	earlier:begin_run()
	earlier:record_failure({ service = 'gsm', status = 'failed', primary = 'gsm.lua:1: boom' })
	if opts.file then
		local f = assert(io.open(path, 'w'))
		f:write(opts.file)
		f:close()
	end
	for i = 2, opts.records or 1 do
		local later = new_store(500 + i)
		later:begin_run()
		later:record_failure({ service = 'gsm', status = 'failed', primary = 'gsm.lua:1: boom' })
	end

	local ok_run, run_err = pcall(function()
		runfibers.run(function(scope)
			local clock = new_test_clock()
			scope:finally(function() clock:restore() end)
			local bus       = make_bus()
			local test_conn = bus:connect()

			test_conn:retain({ 'cap', 'fs', 'credentials', 'state' }, 'added')
			start_mock_hal(test_conn, scope)
			test_conn:retain({ 'state', 'time', 'synced' }, synced)
			test_conn:retain({ 'cfg', 'metrics' }, {
				data = {
					schema = METRICS_SCHEMA, publish_period = opts.publish_period or 0.1,
					cloud_url = 'http://localhost:18080',
					pipelines = { sim = { protocol = 'http', process = {} } },
				},
			})

			local store = new_store(600)
			store:begin_run()
			local svc_scope = start_metrics(bus, scope, { name = 'metrics', crash_store = store })
			flush_ticks()
			clock:advance(0.3)
			time_harness.flush_ticks(20)

			body(sent, store, clock, test_conn)

			stop_scope(svc_scope)
			clock:restore()
		end, { timeout = opts.timeout or 3.0 })
	end)

	package.loaded['services.metrics.http'] = original_http_mod
	os.remove(path)
	if not ok_run then error(run_err, 0) end
end

local function senml_field(data, name)
	for _, rec in ipairs(json.decode(data.body)) do
		if rec.n == 'system.crash.' .. name then return rec end
	end
	return nil
end

function T.crash_record_is_sent_with_the_time_it_happened()
	with_pending_crash(true, function(sent)
		assert(#sent >= 1, 'expected the crash record to be sent')
		local data = sent[1]
		assert(data.uri == 'http://localhost:18080/http/channels/ch-data/messages', 'uri: ' .. tostring(data.uri))
		assert(senml_field(data, 'kind').vs == 'service_failed', 'kind')
		assert(senml_field(data, 'service').vs == 'gsm', 'service')
		assert(senml_field(data, 'reason').vs == 'gsm.lua:1: boom', 'reason')
		assert(senml_field(data, 'uptime_s').v == 500, 'uptime')
		-- The virtual clock started at monotonic 0, realtime 1700000000.
		local t = senml_field(data, 'reason').t
		assert(math.abs(t - 1700000500000) < 2000, 'expected the time of the crash, got ' .. tostring(t))
	end)
end

function T.crash_record_is_sent_once_when_accepted()
	with_pending_crash(true, function(sent, store, clock)
		assert(#sent == 1, 'expected one send, got ' .. #sent)
		clock:advance(0.3)
		time_harness.flush_ticks(20)
		assert(#sent == 1, 'should not resend while waiting for an answer, got ' .. #sent)

		sent[1].on_result(true)
		assert(store:next_pending(math.huge) == nil, 'accepted record should be gone')
		clock:advance(0.3)
		time_harness.flush_ticks(20)
		assert(#sent == 1, 'should not send again, got ' .. #sent)
	end)
end

function T.crash_record_is_kept_when_the_cloud_refuses_it()
	with_pending_crash(true, function(sent, store, clock)
		sent[1].on_result(false)
		assert(store:next_pending(math.huge) ~= nil, 'refused record should stay on file')
		clock:advance(0.3)
		time_harness.flush_ticks(20)
		assert(#sent == 1, 'should wait before retrying, got ' .. #sent)
	end)
end

local function advance_crash_clock(clock, seconds)
	clock:advance(seconds)
	time_harness.flush_ticks(20)
end

-- /tmp is cleared by a reboot, so a retry can't wait for a long publish period.
function T.crash_retry_does_not_wait_for_the_publish_tick()
	with_pending_crash(true, function(sent, _, clock)
		assert(#sent == 1, 'expected the first send, got ' .. #sent)
		sent[1].on_result(false)

		advance_crash_clock(clock, 29)
		assert(#sent == 1, 'should wait out the retry delay, got ' .. #sent)

		advance_crash_clock(clock, 2)
		assert(#sent == 2, 'expected a retry at the crash deadline, got ' .. #sent)
	end, { timeout = 3000, publish_period = 3600 })
end

function T.next_crash_record_does_not_wait_for_the_publish_tick()
	with_pending_crash(true, function(sent, _, clock)
		assert(#sent == 1, 'expected the first send, got ' .. #sent)
		sent[1].on_result(true)

		advance_crash_clock(clock, 6)
		assert(#sent == 2, 'expected the second record, got ' .. #sent)
	end, { timeout = 3000, publish_period = 3600, records = 2 })
end

-- Past the first crashes, records are paced to keep the data use down.
function T.crash_send_interval_does_not_wait_for_the_publish_tick()
	with_pending_crash(true, function(sent, _, clock)
		for i = 1, 4 do
			assert(#sent == i, 'expected send ' .. i .. ', got ' .. #sent)
			sent[i].on_result(true)
			if i < 4 then advance_crash_clock(clock, 6) end
		end

		advance_crash_clock(clock, 599)
		assert(#sent == 4, 'should wait out the send interval, got ' .. #sent)

		advance_crash_clock(clock, 2)
		assert(#sent == 5, 'expected the paced send, got ' .. #sent)
	end, { timeout = 3000, publish_period = 3600, records = 5 })
end

-- The publisher sends one payload at a time, and retries ordinary telemetry for ever
-- when the network fails. A crash record behind that wouldn't go out until it got through.
function T.crash_record_does_not_queue_behind_ordinary_telemetry()
	with_pending_crash(true, function(sent, _, clock, test_conn)
		test_conn:publish({ 'obs', 'v1', 'modem', 'metric', 'sim' }, { value = 'x' })
		advance_crash_clock(clock, 0.3)

		local crash, ordinary
		for _, data in ipairs(sent) do
			if data.one_shot then crash = data else ordinary = data end
		end
		assert(crash, 'expected a crash send')
		assert(ordinary, 'expected an ordinary send')
		assert(crash.channel ~= ordinary.channel, 'expected a crash send to have its own publisher')
	end)
end

-- A full /tmp means the wait can't be saved, which mustn't turn into a tight loop.
function T.crash_sends_stay_spaced_when_the_store_cannot_save()
	with_pending_crash(true, function(sent, store, clock)
		store.mark_failed = function() end
		local answered = 0
		for _ = 1, 21 do
			if #sent > answered then
				answered = #sent
				sent[answered].on_result(false)
			end
			advance_crash_clock(clock, 1)
		end
		assert(#sent >= 2, 'expected it to keep trying, got ' .. #sent)
		assert(#sent <= 5, 'expected sends at least 5s apart, got ' .. #sent)
	end, { timeout = 3000, publish_period = 3600 })
end

-- Valid JSON with records of the wrong shape mustn't stop metrics.
function T.a_damaged_crash_file_does_not_stop_metrics()
	with_pending_crash(true, function(sent)
		assert(#sent == 1, 'expected the good record to be sent, got ' .. #sent)
		assert(senml_field(sent[1], 'seq').v == 5, 'expected the good record')
		assert(senml_field(sent[1], 'kind').vs == 'service_failed', 'kind')
	end, {
		file = '{"boot_id":"boot-1","seq":5,"crashes":1,"next_send":0,'
			.. '"pending":[true,{"seq":4},{"seq":5,"mono":550,"kind":"service_failed"}]}',
	})
end

-- Numbering starts again after a damaged file, so an answer for an older record
-- mustn't remove a newer one with the same seq.
function T.an_answer_after_renumbering_keeps_the_new_record()
	with_pending_crash(true, function(sent, store)
		assert(#sent == 1, 'expected the old record to be sent, got ' .. #sent)
		store:record_failure({ service = 'net', status = 'failed', primary = 'x' })
		sent[1].on_result(true)
		local rec = store:next_pending(math.huge)
		assert(rec, 'the new record should still be pending')
		assert(rec.mono == 600, 'expected the new record, got mono ' .. tostring(rec.mono))
	end, {
		file = '{"boot_id":"boot-1","seq":2147483647,"crashes":1,"next_send":0,'
			.. '"pending":[{"seq":1,"mono":550,"kind":"service_failed"}]}',
	})
end

function T.crash_record_waits_for_time_sync()
	with_pending_crash(false, function(sent)
		assert(#sent == 0, 'should not send before the clock is synced, got ' .. #sent)
	end)
end

-- Shared set-up for the restart baseline specs: metrics starts with the box
-- already `uptime_s` seconds into its boot.
local function with_delta_metrics(uptime_s, body)
	runfibers.run(function(scope)
		local clock = virtual_time.install({ monotonic = uptime_s, realtime = 1700000000 })
		scope:finally(function() clock:restore() end)
		local bus       = make_bus()
		local test_conn = bus:connect()

		test_conn:retain({ 'cap', 'fs', 'credentials', 'state' }, 'added')
		start_mock_hal(test_conn, scope)
		test_conn:retain({ 'state', 'time', 'synced' }, true)

		local result_sub = test_conn:subscribe(
			{ 'obs', 'v1', 'metrics', 'output', '#' },
			{ queue_len = 10, full = 'drop_oldest' })

		test_conn:retain({ 'cfg', 'metrics' }, bus_pipeline_config('rx_bytes', 0.1, {
			{ type = 'DeltaValue', initial_val = 0 },
		}))
		local svc_scope = start_metrics(bus, scope)
		flush_ticks()

		local function send(value)
			test_conn:publish({ 'obs', 'v1', 'network', 'metric', 'rx_bytes' }, { value = value })
		end
		local function reapply_config(publish_period, process)
			test_conn:retain({ 'cfg', 'metrics' }, bus_pipeline_config('rx_bytes', publish_period or 0.1, process or {
				{ type = 'DeltaValue', initial_val = 0 },
			}))
			flush_ticks()
		end
		body(clock, send, result_sub, reapply_config)

		stop_scope(svc_scope)
		clock:restore()
	end, { timeout = 3.0 })
end

-- A restart late in a boot must not report the whole kernel counter again.
function T.restart_late_in_boot_takes_first_sample_as_baseline()
	with_delta_metrics(3600, function(clock, send, result_sub)
		send(20000000000)
		local spike = recv_metric(clock, result_sub, 0.4)
		assert(spike == nil, 'first sample after a restart must not publish, got '
			.. tostring(spike and spike.payload.value))

		send(20000000500)
		local msg = recv_metric(clock, result_sub, 0.4)
		assert(msg ~= nil, 'expected a publish after the baseline')
		assert(msg.payload.value == 500, 'expected delta=500, got ' .. tostring(msg.payload.value))
	end)
end

-- A fresh boot starts the counter near zero, so its first sample is real traffic.
function T.fresh_boot_still_counts_first_sample()
	with_delta_metrics(60, function(clock, send, result_sub)
		send(1000)
		local msg = recv_metric(clock, result_sub, 0.4)
		assert(msg ~= nil, 'expected the first sample to publish on a fresh boot')
		assert(msg.payload.value == 1000, 'expected delta=1000, got ' .. tostring(msg.payload.value))
	end)
end

-- Reapplying config isn't a restart: nothing is swallowed and nothing is repeated.
function T.config_reapplied_after_a_restart_keeps_counting()
	with_delta_metrics(3600, function(clock, send, result_sub, reapply_config)
		send(100000) -- baseline
		assert(recv_metric(clock, result_sub, 0.4) == nil, 'baseline should not publish')

		send(110000)
		local msg = recv_metric(clock, result_sub, 0.4)
		assert(msg and msg.payload.value == 10000, 'expected delta=10000 before the config change')

		reapply_config()

		send(120000)
		msg = recv_metric(clock, result_sub, 0.4)
		assert(msg, 'the sample after a config change must not be swallowed')
		assert(msg.payload.value == 10000, 'expected delta=10000, got ' .. tostring(msg.payload.value))
	end)
end

-- A sample queued but not yet published must survive the same config being applied.
function T.config_reapplied_before_publishing_keeps_the_queued_traffic()
	with_delta_metrics(3600, function(clock, send, result_sub, reapply_config)
		send(100000) -- baseline
		flush_ticks()
		send(110000)
		flush_ticks()
		reapply_config()
		reapply_config()
		send(120000)
		flush_ticks()

		local msg = recv_metric(clock, result_sub, 0.4)
		assert(msg, 'expected a publish')
		assert(msg.payload.value == 20000, 'expected all the growth, got ' .. tostring(msg.payload.value))
	end)
end

-- Changing something else in the config doesn't touch a counter.
function T.config_change_elsewhere_keeps_counting()
	with_delta_metrics(3600, function(clock, send, result_sub, reapply_config)
		send(100000) -- baseline
		assert(recv_metric(clock, result_sub, 0.4) == nil, 'baseline should not publish')
		send(110000)
		assert(recv_metric(clock, result_sub, 0.4), 'expected a publish before the config change')

		reapply_config(0.2)

		send(120000)
		local msg = recv_metric(clock, result_sub, 0.6)
		assert(msg, 'the sample after a config change must not be swallowed')
		assert(msg.payload.value == 10000, 'expected delta=10000, got ' .. tostring(msg.payload.value))
	end)
end

-- A pipeline whose logic changed starts again, as it always has.
function T.config_change_to_the_pipeline_starts_it_again()
	with_delta_metrics(60, function(clock, send, result_sub, reapply_config)
		send(100000)
		assert(recv_metric(clock, result_sub, 0.4), 'expected the first sample to publish')

		reapply_config(0.1, { { type = 'DeltaValue', initial_val = 50000 } })

		send(110000)
		local msg = recv_metric(clock, result_sub, 0.4)
		assert(msg and msg.payload.value == 60000,
			'expected a delta from the new initial value, got ' .. tostring(msg and msg.payload.value))
	end)
end

-- Likewise on a fresh boot, where the whole counter used to be reported again.
function T.config_reapplied_on_a_fresh_boot_does_not_repeat_the_counter()
	with_delta_metrics(60, function(clock, send, result_sub, reapply_config)
		send(100000)
		local msg = recv_metric(clock, result_sub, 0.4)
		assert(msg and msg.payload.value == 100000, 'expected the first sample to count')

		reapply_config()

		send(110000)
		msg = recv_metric(clock, result_sub, 0.4)
		assert(msg and msg.payload.value == 10000,
			'expected only the growth, got ' .. tostring(msg and msg.payload.value))
	end)
end

-- Telemetry is how we'd see a box that has lost NTP, so losing sync must not stop it.
function T.publishing_continues_after_sync_is_lost()
	runfibers.run(function(scope)
		local clock = new_test_clock()
		scope:finally(function() clock:restore() end)
		local bus       = make_bus()
		local test_conn = bus:connect()

		test_conn:retain({ 'cap', 'fs', 'credentials', 'state' }, 'added')
		start_mock_hal(test_conn, scope)
		test_conn:retain({ 'state', 'time', 'synced' }, true)

		local result_sub = test_conn:subscribe(
			{ 'obs', 'v1', 'metrics', 'output', '#' },
			{ queue_len = 10, full = 'drop_oldest' })

		test_conn:retain({ 'cfg', 'metrics' }, bus_pipeline_config('sim', 0.1, {}))
		local svc_scope = start_metrics(bus, scope)
		flush_ticks()

		test_conn:publish({ 'obs', 'v1', 'modem', 'metric', 'sim' }, { value = 'before' })
		local first = recv_metric(clock, result_sub, 0.4)
		assert(first and first.payload.value == 'before', 'expected a publish while synced')

		test_conn:retain({ 'state', 'time', 'synced' }, false)
		flush_ticks()

		test_conn:publish({ 'obs', 'v1', 'modem', 'metric', 'sim' }, { value = 'after' })
		local second = recv_metric(clock, result_sub, 0.4)
		assert(second and second.payload.value == 'after', 'expected publishing to carry on after losing sync')
		assert(second.payload.time > first.payload.time, 'expected timestamps to keep moving forward')

		stop_scope(svc_scope)
		clock:restore()
	end, { timeout = 3.0 })
end

function T.nothing_publishes_before_the_first_sync()
	runfibers.run(function(scope)
		local clock = new_test_clock()
		scope:finally(function() clock:restore() end)
		local bus       = make_bus()
		local test_conn = bus:connect()

		test_conn:retain({ 'cap', 'fs', 'credentials', 'state' }, 'added')
		start_mock_hal(test_conn, scope)
		test_conn:retain({ 'state', 'time', 'synced' }, false)

		local result_sub = test_conn:subscribe(
			{ 'obs', 'v1', 'metrics', 'output', '#' },
			{ queue_len = 10, full = 'drop_oldest' })

		test_conn:retain({ 'cfg', 'metrics' }, bus_pipeline_config('sim', 0.1, {}))
		local svc_scope = start_metrics(bus, scope)
		flush_ticks()

		test_conn:publish({ 'obs', 'v1', 'modem', 'metric', 'sim' }, { value = 'x' })
		assert(recv_metric(clock, result_sub, 0.4) == nil, 'timestamps would be wrong before the first sync')

		stop_scope(svc_scope)
		clock:restore()
	end, { timeout = 3.0 })
end

-- HTTP pipelines should enqueue a well-formed Mainflux request payload.
function T.http_pipeline_enqueues_request_payload()
	-- Save originals so we can restore after the test.
	local original_http_mod = package.loaded['services.metrics.http']

	local captured = nil

	-- Stub the HTTP publisher so we can inspect what gets enqueued.
	package.loaded['services.metrics.http'] = {
		start_http_publisher = function()
			return {
				should_report = function() return false end,
				put_op = function(_, data)
					captured = data
					return op.always(true)
				end,
			}
		end,
	}

	local ok_run, run_err = pcall(function()
		runfibers.run(function(scope)
			local clock     = new_test_clock()
			scope:finally(function() clock:restore() end)
			local bus       = make_bus()
			local test_conn = bus:connect()

			test_conn:retain({ 'cap', 'fs', 'credentials', 'state' }, 'added')
			start_mock_hal(test_conn, scope)
			test_conn:retain({ 'state', 'time', 'synced' }, true)

			test_conn:retain({ 'cfg', 'metrics' }, {
				data = {
					schema         = METRICS_SCHEMA,
					publish_period = 0.1,
					cloud_url      = 'http://localhost:18080',
					pipelines = {
						sim = {
							protocol = 'http',
							process  = {},
						},
					},
				},
			})

			local svc_scope = start_metrics(bus, scope)
			flush_ticks()

			test_conn:publish(
				{ 'obs', 'v1', 'modem', 'metric', 'sim' },
				{ value = 'present', namespace = { 'modem', 1, 'sim' } })

			clock:advance(0.3)
			time_harness.flush_ticks(20)

			assert(captured ~= nil, 'expected HTTP payload to be enqueued')
			assert(captured.uri == 'http://localhost:18080/http/channels/ch-data/messages',
				'unexpected uri: ' .. tostring(captured.uri))
			assert(captured.auth == 'Thing test-thing-key',
				'unexpected auth: ' .. tostring(captured.auth))
			assert(captured.body ~= nil, 'expected non-nil body')

			local recs, decode_err = json.decode(captured.body)
			assert(decode_err == nil, 'JSON decode error: ' .. tostring(decode_err))
			assert(type(recs) == 'table', 'expected table of records')
			assert(#recs == 1, 'expected 1 record, got ' .. tostring(#recs))
			assert(recs[1].n == 'modem.1.sim',
				'expected n=modem.1.sim, got ' .. tostring(recs[1].n))
			assert(recs[1].vs == 'present',
				'expected vs=present, got ' .. tostring(recs[1].vs))

			stop_scope(svc_scope)
			clock:restore()
		end, { timeout = 3.0 })
	end)

	-- Always restore the stub.
	package.loaded['services.metrics.http'] = original_http_mod

	assert(ok_run, tostring(run_err))
end

function T.ui_visits_are_batched_in_http_payload()
	-- Save originals so we can restore after the test.
	local original_http_mod = package.loaded['services.metrics.http']

	local captured = nil

	-- Stub the HTTP publisher so we can inspect what gets enqueued.
	package.loaded['services.metrics.http'] = {
		start_http_publisher = function()
			return {
				should_report = function() return false end,
				put_op = function(_, data)
					captured = data
					return op.always(true)
				end,
			}
		end,
	}

	local ok_run, run_err = pcall(function()
		runfibers.run(function(scope)
			local clock     = new_test_clock()
			scope:finally(function() clock:restore() end)
			local bus       = make_bus()
			local test_conn = bus:connect()

			test_conn:retain({ 'cap', 'fs', 'credentials', 'state' }, 'added')
			start_mock_hal(test_conn, scope)
			test_conn:retain({ 'state', 'time', 'synced' }, true)

			test_conn:retain({ 'cfg', 'metrics' }, {
				data = {
					schema         = METRICS_SCHEMA,
					publish_period = 0.1,
					cloud_url      = 'http://localhost:18080',
					pipelines = {
						local_ui_visits = {
							protocol = 'http',
							process  = {},
						},
					},
				},
			})

			local svc_scope = start_metrics(bus, scope)
			flush_ticks()

			for _, id in ipairs({ 'a', 'b', 'a' }) do
				test_conn:publish({ 'obs', 'v1', 'ui', 'metric', 'local_ui_visits' }, {
					value = { visitor_id = string.rep(id, 32), visit_id = string.rep(id, 32) },
				})
			end
			flush_ticks()

			clock:advance(0.3)
			time_harness.flush_ticks(20)

			assert(captured ~= nil, 'expected HTTP payload to be enqueued')
			assert(captured.uri == 'http://localhost:18080/http/channels/ch-data/messages',
				'unexpected uri: ' .. tostring(captured.uri))
			assert(captured.auth == 'Thing test-thing-key',
				'unexpected auth: ' .. tostring(captured.auth))
			assert(captured.body ~= nil, 'expected non-nil body')

			local recs, decode_err = json.decode(captured.body)
			assert(decode_err == nil, 'JSON decode error: ' .. tostring(decode_err))
			assert(type(recs) == 'table', 'expected table of records')
			assert(#recs == 1, 'expected 1 record, got ' .. tostring(#recs))
			assert(recs[1].n == 'obs.v1.ui.metric.local_ui_visits')
			local batch = assert(json.decode(recs[1].vs))
			assert(#batch.visits == 2, 'all distinct visits must survive one publish interval')
			assert(batch.visits[1].visitor_id == string.rep('a', 32))
			assert(batch.visits[2].visitor_id == string.rep('b', 32))
			assert(batch.visits[1].visited_at_ms == 1700000000000)


			stop_scope(svc_scope)
			clock:restore()
		end, { timeout = 3.0 })
	end)

	-- Always restore the stub.
	package.loaded['services.metrics.http'] = original_http_mod

	assert(ok_run, tostring(run_err))
end

function T.delivery_diagnostics_survive_queue_overflow_and_report_only_changes()
	local sdk = require('services.http').sdk
	local original_new_ref = sdk.new_ref
	local attempts = {}
	local responses = { '503', '202' }
	local ref = {}
	function ref:exchange_op(args)
		local status = responses[#attempts + 1] or '202'
		local records = assert(json.decode((perform(args.body_source:read_chunk_op()))))
		local by_name = {}
		for _, record in ipairs(records) do
			assert(not by_name[record.n], 'duplicate record ' .. record.n)
			by_name[record.n] = record
		end
		attempts[#attempts + 1] = by_name
		return op.always({ result = { status = status, headers = status == '503'
			and { ['retry-after'] = '20' } or {} } })
	end
	sdk.new_ref = function() return ref end

	local ok, err = pcall(function()
		runfibers.run(function(scope)
			local clock = new_test_clock()
			scope:finally(function() clock:restore() end)
			local bus = make_bus()
			local conn = bus:connect()
			conn:retain({ 'cap', 'fs', 'credentials', 'state' }, 'added')
			start_mock_hal(conn, scope)
			conn:retain({ 'state', 'time', 'synced' }, true)
			local cfg = bus_pipeline_config('sim', 1)
			cfg.data.cloud_url = 'http://localhost:18080'
			cfg.data.pipelines.sim.protocol = 'http'
			conn:retain({ 'cfg', 'metrics' }, cfg)
			local svc_scope = start_metrics(bus, scope, { crash_store = {
				next_send_at = function() return nil end,
				next_pending = function() return nil end,
			} })
			flush_ticks()

			local function tick(value)
				if value ~= nil then
					conn:publish({ 'obs', 'v1', 'modem', 'metric', 'sim' }, { value = value })
					flush_ticks()
				end
				clock:advance(1)
				flush_ticks()
			end

			for i = 1, 13 do tick(i) end
			assert(#attempts == 1, 'expected one delivery attempt, got ' .. #attempts)
			assert(attempts[1]['metrics.http.queue_depth'].v == 0)
			for _ = 1, 8 do tick() end

			local recovered = assert(attempts[2])
			assert(recovered['obs.v1.modem.metric.sim'].v == 1)
			assert(recovered['obs.v1.modem.metric.sim'].t == attempts[1]['obs.v1.modem.metric.sim'].t)
			assert(recovered['metrics.http.dropped_queue_full'].v == 2)
			assert(recovered['metrics.http.retries'].v == 1)
			assert(recovered['metrics.http.queue_depth'].v == 10)
			assert(recovered['metrics.http.started_at'].v == attempts[1]['metrics.http.started_at'].v)
			assert(recovered['metrics.http.rejected.503'] == nil)
			assert(#attempts == 12 and attempts[12]['metrics.http.queue_depth'].v == 0)

			conn:retain({ 'cfg', 'metrics' }, cfg)
			flush_ticks()
			tick()
			assert(#attempts == 12, 'unchanged diagnostics should not send an idle POST')
			conn:publish({ 'obs', 'v1', 'modem', 'metric', 'sim' }, {
				value = 999, namespace = { 'metrics', 'http', 'retries' },
			})
			tick(14)
			assert(#attempts == 13 and attempts[13]['obs.v1.modem.metric.sim'].v == 14)
			assert(attempts[13]['metrics.http.retries'] == nil, 'pipeline cannot write reserved delivery metrics')

			responses[14] = '401'
			tick(15)
			assert(attempts[14]['metrics.http.rejected.401'] == nil)
			tick()
			assert(attempts[15]['metrics.http.rejected.401'].v == 1)
			assert(attempts[15]['obs.v1.modem.metric.sim'] == nil)
			tick()
			assert(#attempts == 15)

			for i = 16, 19 do responses[i] = '400' end
			tick(16)
			for _ = 1, 7 do tick() end
			assert(attempts[19]['metrics.http.retries'].v == 4)
			assert(attempts[19]['metrics.http.rejected.400'] == nil)
			if not attempts[20] then tick() end
			assert(attempts[20]['metrics.http.rejected.400'].v == 1)
			assert(attempts[20]['metrics.http.rejected.401'].v == 1)
			stop_scope(svc_scope)
		end, { timeout = 60 })
	end)
	sdk.new_ref = original_new_ref
	assert(ok, tostring(err))
end

-- Receiving a new config replaces existing pipelines; old metric names are dropped.
function T.config_update_replaces_pipelines()
	runfibers.run(function(scope)
		local clock     = new_test_clock()
		scope:finally(function() clock:restore() end)
		local bus       = make_bus()
		local test_conn = bus:connect()

		test_conn:retain({ 'cap', 'fs', 'credentials', 'state' }, 'added')
		start_mock_hal(test_conn, scope)
		test_conn:retain({ 'state', 'time', 'synced' }, true)

		local result_sub = test_conn:subscribe(
			{ 'obs', 'v1', 'metrics', 'output', '#' },
			{ queue_len = 20, full = 'drop_oldest' })

		-- Initial config: pipeline for 'sim'.
		test_conn:retain({ 'cfg', 'metrics' }, bus_pipeline_config('sim', 0.1))
		local svc_scope = start_metrics(bus, scope)
		flush_ticks()

		-- Confirm 'sim' publishes under the initial config.
		test_conn:publish(
			{ 'obs', 'v1', 'modem', 'metric', 'sim' },
			{ value = 'present' })

		local msg1 = recv_metric(clock, result_sub, 0.4)
		assert(msg1 ~= nil, 'expected sim metric before config update')

		-- Update config: replace 'sim' pipeline with 'rx_bytes'.
		test_conn:retain({ 'cfg', 'metrics' }, bus_pipeline_config('rx_bytes', 0.1))
		flush_ticks()

		-- 'rx_bytes' must publish after the config update.
		test_conn:publish(
			{ 'obs', 'v1', 'network', 'metric', 'rx_bytes' },
			{ value = 42 })

		local msg2 = recv_metric(clock, result_sub, 0.4)
		assert(msg2 ~= nil, 'expected rx_bytes metric after config update')
		assert(msg2.payload.value == 42,
			'expected value=42, got ' .. tostring(msg2.payload.value))

		stop_scope(svc_scope)
		clock:restore()
	end, { timeout = 3.0 })
end

-- Two endpoints sharing the same pipeline name maintain isolated processing state.
function T.per_endpoint_state_isolation()
	runfibers.run(function(scope)
		local clock     = new_test_clock()
		scope:finally(function() clock:restore() end)
		local bus       = make_bus()
		local test_conn = bus:connect()

		test_conn:retain({ 'cap', 'fs', 'credentials', 'state' }, 'added')
		start_mock_hal(test_conn, scope)
		test_conn:retain({ 'state', 'time', 'synced' }, true)

		local result_sub = test_conn:subscribe(
			{ 'obs', 'v1', 'metrics', 'output', '#' },
			{ queue_len = 20, full = 'drop_oldest' })

		test_conn:retain({ 'cfg', 'metrics' }, bus_pipeline_config('rx_bytes', 0.1, {
			{ type = 'DeltaValue', initial_val = 0 },
		}))
		local svc_scope = start_metrics(bus, scope)
		flush_ticks()

		-- WAN endpoint: 500 bytes → delta = 500 (from initial 0).
		test_conn:publish(
			{ 'obs', 'v1', 'network', 'metric', 'rx_bytes' },
			{ value = 500, namespace = { 'wan', 'rx_bytes' } })

		-- LAN endpoint: 200 bytes → delta = 200 (independent state from WAN).
		test_conn:publish(
			{ 'obs', 'v1', 'network', 'metric', 'rx_bytes' },
			{ value = 200, namespace = { 'lan', 'rx_bytes' } })

		-- Collect both publishes within one tick window.
		local received = {}
		for _ = 1, 2 do
			local msg = recv_metric(clock, result_sub, 0.4)
			if msg then
				local key = table.concat(msg.topic, '.')
				received[key] = msg.payload.value
			end
		end

		assert(received['obs.v1.metrics.output.wan.rx_bytes'] == 500,
			'expected wan delta=500, got ' .. tostring(received['obs.v1.metrics.output.wan.rx_bytes']))
		assert(received['obs.v1.metrics.output.lan.rx_bytes'] == 200,
			'expected lan delta=200, got ' .. tostring(received['obs.v1.metrics.output.lan.rx_bytes']))

		stop_scope(svc_scope)
		clock:restore()
	end, { timeout = 3.0 })
end

function T.wired_counter_uses_scalar_namespace_and_delta_pipeline()
	runfibers.run(function(scope)
		local clock = new_test_clock()
		scope:finally(function() clock:restore() end)
		local bus = make_bus()
		local conn = bus:connect()
		conn:retain({ 'cap', 'fs', 'credentials', 'state' }, 'added')
		start_mock_hal(conn, scope)
		conn:retain({ 'state', 'time', 'synced' }, true)
		local sub = conn:subscribe({ 'obs', 'v1', 'metrics', 'output', '#' }, { queue_len = 100 })
		conn:retain({ 'cfg', 'metrics' }, bus_pipeline_config('wired_counter', 0.1, { { type = 'DeltaValue' } }))
		local running = start_metrics(bus, scope)
		flush_ticks()
		local emitter = require 'services.wired.metrics'
		local state = emitter.new()
		local svc = { obs_metric = function(_, name, payload)
			conn:publish({ 'obs', 'v1', 'wired', 'metric', name }, payload)
		end }
		local snap = { surfaces = { p = { source = { component = 'sw', observed_surface = 'lan1' },
			availability = { state = 'available' } } },
			counters = { p = { counters = { rx = { bytes = 100 }, sampled_at = 1 } } } }
		emitter.emit(svc, snap, state, 1)
		local first = assert(recv_metric(clock, sub, 0.5), 'wired baseline must reach Metrics')
		assert(first.payload.value == 0)
		snap.counters.p.counters.rx.bytes, snap.counters.p.counters.sampled_at = 600, 6
		emitter.emit(svc, snap, state, 6)
		local second = assert(recv_metric(clock, sub, 0.5), 'wired delta must reach Metrics')
		assert(second.payload.value == 500)
		assert(second.topic[5] == 'wired' and second.topic[6] == 'p'
			and second.topic[7] == 'rx' and second.topic[8] == 'bytes')
		stop_scope(running)
	end, { timeout = 3 })
end

function T.wired_rich_switch_sample_reaches_metrics_for_every_port()
	runfibers.run(function(scope)
		local clock = new_test_clock()
		scope:finally(function() clock:restore() end)
		local bus = make_bus()
		local conn = bus:connect()
		conn:retain({ 'cap', 'fs', 'credentials', 'state' }, 'added')
		start_mock_hal(conn, scope)
		conn:retain({ 'state', 'time', 'synced' }, true)
		local sub = conn:subscribe({ 'obs', 'v1', 'metrics', 'output', '#' }, { queue_len = 2000 })
		conn:retain({ 'cfg', 'metrics' }, bus_pipeline_config('wired_counter', 0.1, { { type = 'DeltaValue' } }))
		local running = start_metrics(bus, scope)
		flush_ticks()
		local emitter = require 'services.wired.metrics'
		local svc = require('devicecode.service_base').new(bus:connect(), { name = 'wired' })
		local snap = { surfaces = {}, counters = {} }
		for n = 1, 10 do
			local id = 'port' .. n
			snap.surfaces[id] = { source = { component = 'sw', observed_surface = id },
				availability = { state = 'available' } }
			local values = {}; for field = 1, 60 do values['counter' .. field] = 100 end
			snap.counters[id] = { counters = { rx = values, sampled_at = 1 } }
		end
		emitter.emit(svc, snap, emitter.new(), 1)
		local seen, count = {}, 0
		for _ = 1, 20 do
			clock:advance(0.05); flush_ticks(100)
			for _, message in ipairs(drain_non_status(sub, 2000)) do
				local key = table.concat(message.topic, '.')
				if not seen[key] then seen[key], count = true, count + 1 end
			end
			if count == 600 then break end
		end
		assert(count == 600, 'all 600 per-port counter endpoints must survive ingress; got ' .. count)
		stop_scope(running)
	end, { timeout = 3 })
end

return T
