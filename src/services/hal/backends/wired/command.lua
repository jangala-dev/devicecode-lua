-- Bounded, cancellable argv-only reads. No shell and no configuration writes.
local fibers = require 'fibers'
local op = require 'fibers.op'
local sleep = require 'fibers.sleep'
local exec = require 'fibers.io.exec'
local M = {}
M.MAX_OUTPUT = 262144

function M.run(argv, opts)
	opts = opts or {}
	if opts.run_command then
		local out, err = opts.run_command(argv)
		if type(out) ~= 'string' then return nil, err or 'command_failed' end
		if #out >= M.MAX_OUTPUT then return nil, 'command_output_limit' end
		return out
	end
	local deadline = fibers.now() + (opts.timeout_s or 3)
	local flags = { process_group = true }
	if exec.supports('parent_death_signal') then flags.parent_death_signal = 'TERM' end
	local spec = { stdin = 'null', stdout = 'pipe', stderr = 'null', flags = flags, shutdown_grace = 0.1 }
	for i, arg in ipairs(argv) do spec[i] = arg end
	local cmd = exec.command(spec)
	local stream, err = cmd:stdout_stream()
	if not stream then return nil, err end
	local function wait(work)
		return fibers.perform(op.named_choice({
			work = work, timeout = sleep.sleep_op(math.max(0, deadline - fibers.now())),
		}))
	end
	local which, out, count, read_err = wait(stream:core_read_op({
		min = M.MAX_OUTPUT, max = M.MAX_OUTPUT, eof_ok = true,
	}))
	local status, code
	if which == 'work' and not read_err and (count or 0) < M.MAX_OUTPUT then
		which, status, code = wait(cmd:run_op())
	end
	fibers.perform(cmd:shutdown_op(0.1))
	if which ~= 'work' then return nil, 'command_timeout' end
	if read_err or (count or 0) >= M.MAX_OUTPUT then return nil, read_err or 'command_output_limit' end
	if status ~= 'exited' or code ~= 0 then return nil, 'command_failed:' .. tostring(argv[1]) end
	return out or ''
end

return M
