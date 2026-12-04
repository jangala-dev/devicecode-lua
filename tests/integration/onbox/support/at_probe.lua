-- On-box helper: use the exact AT transport shipped in the deployed runtime.
local runtime, address = arg[1], arg[2]
assert(runtime and address and arg[3], 'usage: at_probe.lua RUNTIME MM_ADDRESS COMMAND...')
package.path = runtime .. '/?.lua;' .. runtime .. '/?/init.lua;'
	.. runtime .. '/lib/?.lua;' .. runtime .. '/lib/?/init.lua;/usr/lib/lua/?.lua;' .. package.path

local fibers = require 'fibers'
local op = require 'fibers.op'
local sleep = require 'fibers.sleep'
local json = require 'cjson.safe'
local at = require 'services.hal.backends.modem.at'

fibers.run(function(owner)
	local proxy = require("services.hal.backends.modem.at_proxy").new()
	assert(proxy:start(owner))
	assert(at.bind_proxy(proxy))
	owner:finally(function() at.clear_bound_proxy(proxy) end)
	---@type table<string, ATResponseLine[]>
	local response = {}
	for i = 3, #arg do
		local command = arg[i]
		local which, lines, err = fibers.perform(op.named_choice({
			response = at.send_op(address, command, { timeout_s = 3 }),
			timeout = sleep.sleep_op(4),
		}))
		assert(which == 'response', 'AT probe request timed out')
		assert(lines and not err, 'AT probe request failed: ' .. tostring(err))
		response[command] = lines
	end
	assert(fibers.perform(proxy:shutdown_op('AT probe complete')))
	print(assert(json.encode(response)))
end)
