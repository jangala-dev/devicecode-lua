#!/usr/bin/env luajit
local posix = require 'posix'
local path = assert(posix.realpath(arg[0]))
local here = assert(path:match('^(.*)/[^/]+$'))
local repo = assert(here:match('^(.*)/tests/integration/onbox/apn_cache$'))
package.path = repo .. '/tests/integration/?.lua;' .. repo .. '/src/?.lua;' .. package.path
local runner = require 'onbox.apn_cache.runner'
local support = require 'onbox.support.runner'
local ok, code = pcall(function()
	local args = runner.parse_args(arg, repo, here)
	if args.help then
		print('Usage: luajit tests/integration/onbox/apn_cache/test_box.lua [options]')
		print('Build once, warm persisted APNs, then time alternating cache-disabled/enabled connections.')
		print(support.help)
		print([[
  --imei IMEI               Test one modem; default all enabled autoconnect modems
  --rounds N                1..20 paired trials; default 2 (disabled/enabled then enabled/disabled)
  --ui-url URL              Box-local UI base URL; default http://127.0.0.1:PORT
Each phase restarts Devicecode and resets selected modems with identical radio settings.
Warmup waits for durable APN data. Enabled trials require a cache hit for eligible builtin APNs.
Custom APNs retain their explicit order and are reported without a required cache hit.
Original runtime/configuration and service running state are restored on success or failure.
Learned APN artifacts remain on the data partition.]])
		return 0
	end
	io.stdout:setvbuf('no')
	return runner.new(args):run()
end)
if not ok then io.stderr:write('FAIL: ', tostring(code), '\n') end
os.exit(ok and code or 1)
