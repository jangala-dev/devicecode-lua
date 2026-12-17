-- Desired physical bindings, independent of observations and realised NET state.
local tablex = require 'shared.table'
local M = {}
M.SCHEMA = 'devicecode.wired.layout/1'

function M.bind(intent, assembly)
	if not intent then return nil, 'wired_config_missing' end
	local out = { schema = M.SCHEMA, rev = intent.rev, ports = {} }
	local used = {}
	for _, id in ipairs(tablex.sorted_keys(intent.surfaces or {})) do
		local desired = intent.surfaces[id]
		local binding = assembly and assembly.surfaces and assembly.surfaces[id]
		if not binding or type(binding.component) ~= 'string' or type(binding.observed_surface) ~= 'string' then
			return nil, 'assembly_binding_missing:' .. id
		end
		-- Component and provider port together are the physical identity. Other
		-- backends (e.g. RTL8380M) legitimately use names such as GE1 here.
		local key = binding.component .. '/' .. binding.observed_surface
		if used[key] then return nil, 'duplicate_physical_port:' .. key end
		used[key] = true
		out.ports[id] = {
			component = binding.component, device = binding.observed_surface,
			enabled = desired.enabled, attachment = tablex.deep_copy(desired.attachment),
		}
	end
	return out
end

return M
