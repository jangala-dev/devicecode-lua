local busmod = require 'bus'
local fibers = require 'fibers'
local wifi = require 'services.wifi'
local closed_source = require 'tests.support.closed_source'
local runfibers = require 'tests.support.run_virtual_fibers'
local time_harness = require 'tests.support.time_harness'

local T = {}

local function check_closed_source(source, matches)
	runfibers.run_auto(function (scope)
		local conn = busmod.new():connect()
		local state = closed_source.unsubscribe_on_subscribe(conn, matches)
		local status, _, reason = fibers.run_scope(function () wifi.start(conn, { env = 'test' }) end)
		assert(status == 'failed', tostring(status))
		assert(tostring(reason):find('wifi ' .. source .. ' subscription closed', 1, true), tostring(reason))
		assert(state().closes == 1)
		local sibling_ran = false
		assert(scope:spawn(function () sibling_ran = true end))
		time_harness.flush_ticks(2)
		assert(sibling_ran, 'WiFi failure starved a sibling fiber')
	end)
end

function T.closed_config_subscription_fails_wifi()
	check_closed_source('cfg', function (t) return t[1] == 'cfg' end)
end

for _, class in ipairs({ 'radio', 'band', 'fs' }) do
	local source = class
	T['closed_' .. source .. '_subscription_fails_wifi'] = function ()
		check_closed_source(source, function (t) return t[1] == 'cap' and t[2] == source end)
	end
end

function T.cancelling_wifi_with_open_subscriptions_stays_cancelled()
	runfibers.run_auto(function (scope)
		local child = assert(scope:child())
		local conn = busmod.new():connect()
		assert(child:spawn(function () wifi.start(conn, { env = 'test' }) end))
		time_harness.flush_ticks(5)
		child:cancel('test cancellation')
		local status, _, reason = fibers.perform(child:join_op())
		assert(status == 'cancelled', tostring(reason))
	end)
end

return T
