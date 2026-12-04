-- Compatibility entry point. Production binds a HAL-manager-owned queue;
-- standalone programs must explicitly start and bind their own scoped proxy.
local op = require 'fibers.op'
local M = {}
local proxy

function M.bind_proxy(value)
	if type(value) ~= 'table' or type(value.send_op) ~= 'function' then return nil, 'invalid AT proxy' end
	if proxy and proxy ~= value and not proxy.stopped then return nil, 'AT proxy already bound' end
	proxy = value
	return true
end

function M.clear_bound_proxy(value)
	if value == nil or proxy == value then proxy = nil end
end

function M.send_op(address, command, opts)
	if not proxy then return op.always(nil, 'AT proxy is not bound') end
	return proxy:send_op(address, command, opts)
end

return M
