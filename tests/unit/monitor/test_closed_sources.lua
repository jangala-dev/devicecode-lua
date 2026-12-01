local busmod = require 'bus'
local fibers = require 'fibers'
local monitor = require 'services.monitor'
local closed_source = require 'tests.support.closed_source'
local runfibers = require 'tests.support.run_virtual_fibers'
local time_harness = require 'tests.support.time_harness'

local T = {}

function T.closed_config_watch_fails_monitor()
	runfibers.run_auto(function (scope)
		local conn = busmod.new():connect()
		local state = closed_source.unsubscribe_on_subscribe(conn, function (t)
			return t[1] == 'cfg' and t[2] == 'monitor'
		end)
		local status, _, reason = fibers.run_scope(function () monitor.start(conn, { env = 'test' }) end)
		assert(status == 'failed', tostring(status))
		assert(tostring(reason):find('monitor config watch closed', 1, true), tostring(reason))
		assert(state().closes == 1)
		local sibling_ran = false
		assert(scope:spawn(function () sibling_ran = true end))
		time_harness.flush_ticks(2)
		assert(sibling_ran, 'monitor failure starved a sibling fiber')
	end)
end

return T
