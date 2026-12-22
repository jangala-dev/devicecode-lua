local busmod = require 'bus'
local fibers = require 'fibers'
local pulse = require 'fibers.pulse'
local gsm = require 'services.gsm'
local closed_source = require 'tests.support.closed_source'
local runfibers = require 'tests.support.run_virtual_fibers'
local time_harness = require 'tests.support.time_harness'

local T = {}

local function check_closed_source(field)
	runfibers.run_auto(function (scope)
		local conn = busmod.new():connect()
		local closed
		local modem = setmetatable({
			name = 'primary',
			cfg = { autoconnect = false },
			config_pulse = pulse.new(),
			svc = { obs_log = function () end },
			cap = { get_state_sub = function (_, name, opts)
				local sub = conn:subscribe({ 'test', name }, opts)
				if name == field then
					closed = closed_source.guard(sub)
					sub:unsubscribe()
				end
				return sub
			end },
		}, gsm._test.GsmModem)
		local status, _, reason = fibers.run_scope(function () modem:_autoconnect_loop() end)
		assert(status == 'failed', tostring(status))
		assert(tostring(reason):find('gsm ' .. field .. ' subscription closed', 1, true), tostring(reason))
		assert(closed.closes == 1)
		local sibling_ran = false
		assert(scope:spawn(function () sibling_ran = true end))
		time_harness.flush_ticks(2)
		assert(sibling_ran, 'modem failure starved a sibling fiber')
	end)
end

function T.closed_card_subscription_stops_autoconnect()
	check_closed_source('card')
end

function T.closed_sim_subscription_stops_autoconnect()
	check_closed_source('sim_state')
end

return T
