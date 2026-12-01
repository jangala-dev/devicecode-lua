local busmod = require 'bus'
local fibers = require 'fibers'
local metrics = require 'services.metrics'
local closed_source = require 'tests.support.closed_source'
local runfibers = require 'tests.support.run_virtual_fibers'
local time_harness = require 'tests.support.time_harness'

local T = {}

local function check_closed_source(source, matches)
	runfibers.run_auto(function (scope)
		local bus = busmod.new()
		bus:connect():retain({ 'cap', 'fs', 'credentials', 'state' }, 'added')
		local conn = bus:connect()
		local state = closed_source.unsubscribe_on_subscribe(conn, matches)
		local status, _, reason = fibers.run_scope(function ()
			metrics.start(conn, { env = 'test', crash_store = {} })
		end)
		assert(status == 'failed', tostring(status))
		assert(tostring(reason):find('metrics ' .. source .. ' subscription closed', 1, true), tostring(reason))
		assert(state().closes == 1)
		local sibling_ran = false
		assert(scope:spawn(function () sibling_ran = true end))
		time_harness.flush_ticks(2)
		assert(sibling_ran, 'metrics failure starved a sibling fiber')
	end)
end

function T.closed_metric_subscription_fails_metrics()
	check_closed_source('metric', function (t) return t[1] == 'obs' and t[4] == 'metric' end)
end

function T.closed_timesync_subscription_fails_metrics()
	check_closed_source('timesync', function (t) return t[1] == 'state' and t[2] == 'time' end)
end

return T
