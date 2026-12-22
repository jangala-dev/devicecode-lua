local fibers = require 'fibers'
local command = require 'services.hal.backends.wired.command'
local T = {}
function T.native_command_reader_preserves_literal_arguments_and_checks_exit_status()
	fibers.run(function()
		local literal = '$(false); do not interpret this'
		assert(command.run({ 'printf', '%s', literal }) == literal)
		local out, err = command.run({ 'false' })
		assert(not out and err:find('command_failed', 1, true))
	end)
end
function T.native_reader_bounds_output_and_reaps_timeout()
	fibers.run(function()
		local out, err = command.run({ 'head', '-c', tostring(command.MAX_OUTPUT), '/dev/zero' })
		assert(not out and err == 'command_output_limit', tostring(err))
		local start = fibers.now()
		out, err = command.run({ 'sleep', '5' }, { timeout_s = 0.02 })
		assert(not out and err == 'command_timeout', tostring(err))
		assert(fibers.now() - start < 2, 'timeout must bound the command lifetime')
	end)
end
return T
