local runtime = require 'fibers.runtime'
local runfibers = require 'tests.support.run_virtual_fibers'
local driver_mod = require 'services.http.transport.cqueues_driver'
local lua_http = require 'services.http.transport.lua_http'

local M = {}

local function check_pump(kind)
	local pollable = {
		steps = 0,
		wrap = function (self) return self end,
		pollfd = function () return nil end,
		events = function () return '' end,
		timeout = function () return 0 end,
		step = function (self, timeout)
			assert(timeout == 0)
			self.steps = self.steps + 1
			return true
		end,
		close = function () return true end,
	}
	local pump
	if kind == 'controller' then
		pump = assert(driver_mod.new { controller = pollable })
	else
		pump = assert(lua_http.listen {
			server = pollable,
			driver = assert(driver_mod.new { create_controller = false }),
			condition_factory = function () return {} end,
		})
	end
	runfibers.run_auto(function (scope)
		assert(pump:start(scope))
		for _ = 1, 50 do runtime.yield() end
		assert(pollable.steps >= 10, 'pump must continue to step runnable work')
		pump:terminate('done')
	end)
end

for _, kind in ipairs({ 'controller', 'listener' }) do
	local payload = 'http_ready_pump_payload_' .. kind
	M[payload] = function ()
		if os.getenv('TEST_FILTER') == payload then check_pump(kind) end
	end
	M['test_ready_' .. kind .. '_pump_allows_other_fibers_to_run'] = function ()
		local a, _, code = os.execute('timeout --signal=KILL 3s env TEST_FILTER=' .. payload .. ' luajit run.lua')
		local status = type(a) == 'number' and (a >= 256 and math.floor(a / 256) or a) or (a == true and 0 or code)
		assert(status == 0, 'ready-pump regression child failed: ' .. tostring(status))
	end
end

return M
