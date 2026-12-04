-- ModemManager owns AT framing, serialisation with its own operations, and
-- terminal responses. Devicecode only submits a scoped mmcli D-Bus request.
local scope = require 'fibers.scope'
local exec = require 'fibers.io.exec'
local flags = require 'services.hal.backends.modem.process_flags'
local M = {}

---@alias ATCommand string
---@alias ATResponseLine string

---@class ATSendOpts
---@field on_dispatch fun()? Called before attempting submission to ModemManager, not proof of a serial write.
---@field timeout_s number? AT command deadline in seconds (default 10).
---@field queue_timeout_s number? Proxy queue wait deadline (default 30).
---@field on_admitted fun()? Proxy hook after queue admission.

function M.address(value)
	if type(value) ~= 'string' then return nil end
	local id = value:match('^/org/freedesktop/ModemManager1/Modem/(%d+)$') or value:match('^(%d+)$')
	if not id then return nil end
	-- Numeric aliases identify the same object without converting through a
	-- floating-point number or selecting "any" modem after re-enumeration.
	id = id:gsub('^0+', '')
	return '/org/freedesktop/ModemManager1/Modem/' .. (id ~= '' and id or '0')
end

local function failure(output)
	local domain = output:match('GDBus%.Error:org%.freedesktop%.ModemManager1%.Error%.([%w_.]+):')
	if domain == 'Core.Unauthorized' and output:find('only allowed in debug mode', 1, true) then
		return nil, 'at_mm_debug_required'
	elseif domain == 'Serial.ResponseTimeout' or domain == 'Core.Timeout'
		or output:find('org.freedesktop.DBus.Error.NoReply:', 1, true) then
		return nil, 'at_command_timeout'
	elseif domain == 'Core.NotFound' or output:find('org.freedesktop.DBus.Error.UnknownObject:', 1, true)
		or output:find("couldn't find modem", 1, true) then
		return nil, 'at_mm_modem_unavailable'
	end
	local rejection = domain and (domain:match('^MobileEquipment%.([%w_]+)$') or domain:match('^Message%.([%w_]+)$'))
	if rejection then return {}, rejection end
	-- Diagnostics can contain APNs and complete setting commands. Return only
	-- the typed error, never raw output/argv, to callers and service logs.
	return nil, domain and 'at_mm_error:' .. domain or 'at_mm_command_failed'
end

function M.send_op(address, command, opts)
	opts = opts or {}
	return scope.run_op(function(s)
		address = M.address(address)
		if not address then return nil, 'ModemManager object address required' end
		if type(command) ~= 'string' or command == '' or command:find('[\r\n%z]') then
			return nil, 'AT command must be a nonempty single line'
		end
		local timeout = opts.timeout_s or 10
		if type(timeout) ~= 'number' or timeout <= 0 or timeout ~= timeout or timeout >= math.huge then
			return nil, 'AT timeout must be finite and positive'
		end
		-- mmcli 1.22 subtracts one second from the D-Bus client timeout to
		-- obtain the AT timeout. The proxy separately bounds local waiting.
		local cmd = exec.command {
			'mmcli', '-m', address, '--timeout=' .. tostring(math.ceil(timeout) + 1), '--command=' .. command,
			stdin = 'null', stdout = 'pipe', stderr = 'stdout',
			flags = flags.owned_monitor_flags(), shutdown_grace = 0.1,
		}
		if opts.on_dispatch then opts.on_dispatch() end
		local output, status, code = s:perform(cmd:combined_output_op())
		if status ~= 'exited' or code ~= 0 then return failure(output or '') end
		-- --command uses this framing even with -J in mmcli 1.22. Capture
		-- greedily to preserve embedded apostrophes and multiline responses.
		local payload = output:match("^response: '(.*)'[\r\n]*$")
		if payload == nil then return nil, 'at_mm_invalid_response' end
		local lines = {}
		for line in payload:gmatch('[^\r\n]+') do
			line = line:gsub('^[%c%s%z]+', ''):gsub('[%c%s%z]+$', '')
			if line ~= '' then lines[#lines + 1] = line end
		end
		return lines, nil
	end):wrap(function(status, _, lines, err)
		if status == 'cancelled' then return nil, 'cancelled' end
		if status ~= 'ok' then return nil, 'at_mm_command_failed' end
		return lines, err
	end)
end

return M
