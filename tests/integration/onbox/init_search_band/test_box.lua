#!/usr/bin/env luajit
local stdlib = require 'posix.stdlib'
local path = assert(stdlib.realpath(arg[0]))
local here = assert(path:match('^(.*)/[^/]+$'))
local repo = assert(here:match('^(.*)/tests/integration/onbox/init_search_band$'))
package.path = repo .. '/tests/integration/?.lua;' .. repo .. '/src/?.lua;' .. package.path
require('onbox.support.fiber_runtime').configure(repo)
local runner = require 'onbox.init_search_band.runner'
local support = require 'onbox.support.runner'
local ok, code = pcall(function()
	local args = runner.parse_args(arg, repo, here)
	if args.help then
		print('Usage: luajit tests/integration/onbox/init_search_band/test_box.lua [options]')
		print('Compare the same build with init_search_band=4g, then absent; reset each modem in each phase.')
		print(support.help)
		print('  --imei IMEI               Test one modem instead of every connected modem')
		print('  --known-hosts FILE        Preload trusted SSH host keys for the first connection')
		return 0
	end
	io.stdout:setvbuf('no')
	return runner.run(args)
end)
if not ok then io.stderr:write('FAIL: ', tostring(code), '\n') end
os.exit(ok and code or 1)
