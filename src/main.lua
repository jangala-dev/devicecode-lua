-- main.lua
--
-- Bootstrap entrypoint.
--
-- Required env:
--   DEVICECODE_SERVICES   comma-separated service module names (e.g. "hal,config,monitor")
--   DEVICECODE_STATE_DIR  persisted state root directory
--
-- Optional env:
--   DEVICECODE_ENV        "dev" | "prod" (default: dev)
--   DEVICECODE_GC_PAUSE   Lua GC pause, percent (default: LuaJIT's 200). A lower
--                         value keeps the heap smaller for some CPU: 110 took
--                         devicecode on a Get Box V2 from ~44 MB to ~28 MB.

local gc_pause = tonumber(os.getenv('DEVICECODE_GC_PAUSE') or '')
if gc_pause then collectgarbage('setpause', gc_pause) end

local function add_path(prefix)
	package.path = prefix .. '?.lua;' .. prefix .. '?/init.lua;' .. package.path
end

local env = os.getenv('DEVICECODE_ENV') or 'dev'
add_path('/usr/lib/lua/')
add_path('./')
if env == 'prod' then
	add_path('./lib/')
else
	add_path('../vendor/lua-fibers/src/')
	add_path('../vendor/lua-bus/src/')
	add_path('../vendor/lua-trie/src/')
end

local fibers = require 'fibers'
local mainmod = require 'devicecode.main'
local signal_bridge = require 'devicecode.signal_bridge'
local crash_record = require 'devicecode.crash_record'

local crash_store = crash_record.new()

local ok, err = xpcall(function()
	return fibers.run(function(scope)
		crash_store:begin_run()

		local sig_ok, sig_err = signal_bridge.install(scope, {
			TERM = true,
			INT = true,
		})
		if not sig_ok then
			io.stderr:write('devicecode: signal bridge disabled: ' .. tostring(sig_err) .. '\n')
		end

		return mainmod.run(scope, {
			env = env,
			crash_store = crash_store,
		})
	end)
end, tostring)

if not ok then
	if tostring(err):match('signal:TERM') or tostring(err):match('signal:INT') then
		crash_store:record_signal(tostring(err):match('signal:%u+'))
		os.exit(0)
	end
	crash_store:record_error(err)
	error(err, 0)
end
