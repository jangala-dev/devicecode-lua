local busmod = require 'bus'
local fibers = require 'fibers'
local safe = require 'coxpcall'
local hal = require 'services.hal'
local closed_source = require 'tests.support.closed_source'
local runfibers = require 'tests.support.run_virtual_fibers'
local time_harness = require 'tests.support.time_harness'

local T = {}

function T.closed_config_subscription_fails_hal()
	local module_name = 'services.hal.managers.filesystem'
	local original = package.loaded[module_name]
	local manager = {
		start = function () return '' end,
		apply_config = function () return true, nil end,
		stop = function () end,
	}
	package.loaded[module_name] = manager
	local ok, err = safe.pcall(function ()
		runfibers.run_auto(function (scope)
			local conn = busmod.new():connect()
			local state = closed_source.unsubscribe_on_subscribe(conn, function (t)
				return t[1] == 'cfg' and t[2] == 'hal'
			end)
			local status, _, reason = fibers.run_scope(function () hal.start(conn, { env = 'test' }) end)
			assert(status == 'failed', tostring(status))
			assert(tostring(reason):find('hal config subscription closed', 1, true), tostring(reason))
			assert(state().closes == 1)
			local sibling_ran = false
			assert(scope:spawn(function () sibling_ran = true end))
			time_harness.flush_ticks(2)
			assert(sibling_ran, 'HAL failure starved a sibling fiber')
		end)
	end)
	package.loaded[module_name] = original
	assert(ok, tostring(err))
end

return T
