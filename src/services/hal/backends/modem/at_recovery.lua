-- Bounded, best-effort stream resynchronisation after a missing final result.
-- One reader drains late replies throughout both AT probes and quiet periods.
local fibers = require 'fibers'
local file = require 'fibers.io.file'
local scope = require 'fibers.scope'
local op = require 'fibers.op'
local sleep = require 'fibers.sleep'
local M = {}

-- These notifications are consumed by ModemManager's lifecycle monitors too.
-- Keep them separate from response activity so periodic URCs cannot prevent
-- the debounce from completing. Unknown traffic conservatively resets it.
local function unsolicited(line)
	return line:match('^%+CEREG:') or line:match('^%+CREG:') or line:match('^%+CGREG:')
		or line:match('^%+CGEV:') or line:match('^%+QIURC:') or line:match('^%+QIND:')
end

local function recover_op(path, opts)
	return scope.run_op(function(s)
		local reader, err = file.open(path, 'r')
		if not reader then return nil, err end
		s:finally(function() reader:terminate('AT recovery finished') end)
		local writer
		writer, err = file.open(path, 'w')
		if not writer then return nil, err end
		s:finally(function() writer:terminate('AT recovery finished') end)
		writer:setvbuf('no')

		local deadline = fibers.now() + opts.timeout_s
		local partial = ''
		local function receive(until_time)
			local which, data, read_err = s:perform(op.named_choice({
				data = reader:read_some_op(4096),
				timeout = sleep.sleep_op(math.max(0, math.min(deadline, until_time) - fibers.now())),
			}))
			if which == 'timeout' then return false, false end
			if not data then error(read_err or 'AT recovery stream closed') end
			partial = partial .. data
			local ok, activity = false, false
			while true do
				local line, rest = partial:match('^(.-)[\r\n]+(.*)$')
				if not line then break end
				partial = rest
				line = line:match('^%s*(.-)%s*$')
				if line ~= '' and not unsolicited(line) then activity = true end
				if line == 'OK' then ok = true end
			end
			-- Bound the buffer even if a broken stream never terminates a line.
			if #partial > 4096 then partial = partial:sub(-4096) end
			return ok, activity or partial ~= ''
		end
		local function quiet()
			local until_time = fibers.now() + opts.quiet_s
			while fibers.now() < deadline do
				local _, activity = receive(until_time)
				if activity then until_time = fibers.now() + opts.quiet_s end
				if fibers.now() >= until_time then partial = ''; return true end
			end
			return false
		end

		local confirmed = 0
		while fibers.now() < deadline do
			local written, write_err = writer:write('AT\r')
			if not written then return nil, write_err end
			local probe_deadline = math.min(deadline, fibers.now() + opts.probe_timeout_s)
			local acknowledged = false
			while fibers.now() < probe_deadline do
				local ok = receive(probe_deadline)
				if ok then acknowledged = true; break end
			end
			if acknowledged then
				if not quiet() then break end
				confirmed = confirmed + 1
				if confirmed == 2 then return true end
			else confirmed = 0 end
		end
		return nil, 'AT recovery deadline exceeded'
	end):wrap(function(status, _, ok, err)
		if status ~= 'ok' then return nil, tostring(ok or status) end
		return ok, err
	end)
end

function M.run_op(path, opts)
	return scope.run_op(function(s)
		-- Include open/write/flush and reader cleanup in the recovery race;
		-- receive-side deadlines alone cannot bound a stalled writer.
		local which, ok, err = s:perform(op.named_choice({
			recovery = recover_op(path, opts), timeout = sleep.sleep_op(opts.timeout_s),
		}))
		if which == 'timeout' then return nil, 'AT recovery deadline exceeded' end
		return ok, err
	end):wrap(function(status, _, ok, err)
		if status ~= 'ok' then return nil, tostring(ok or status) end
		return ok, err
	end)
end

return M
