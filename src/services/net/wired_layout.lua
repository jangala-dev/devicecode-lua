-- Pure join of NET segment intent and Wired's desired physical layout.
local tablex = require 'shared.table'
local M = {}

local function linux_name(s)
	return type(s) == 'string' and #s > 0 and #s <= 15 and s:match('^[%w][%w_.%-]*$') ~= nil
end

function M.normalise(value)
	if value == nil then return nil end
	if type(value) ~= 'table' then return nil, 'net.wired must be a table' end
	for k in pairs(value) do
		if k ~= 'bridge' then return nil, 'unknown net.wired field: ' .. tostring(k) end
	end
	if not linux_name(value.bridge) or #value.bridge > 9 or value.bridge == 'eth0' or value.bridge == 'wwan' then
		return nil, 'net.wired.bridge must be a Linux name of at most 9 characters (room for VLAN suffix)'
	end
	return { bridge = value.bridge }
end

function M.compile(intent, layout)
	if not intent.wired then return tablex.deep_copy(intent) end
	if type(layout) ~= 'table' or layout.schema ~= 'devicecode.wired.layout/1' then
		return nil, 'wired_layout_missing'
	end
	local cfg, cfg_err = M.normalise(intent.wired)
	if not cfg then return nil, cfg_err end
	local out = tablex.deep_copy(intent)
	local switch = { bridge = intent.wired.bridge, ports = {}, vlans = {}, segments = {}, layout_rev = layout.rev }
	local devices, vids = {}, {}
	local endpoints = {}
	for id, iface in pairs(intent.interfaces or {}) do
		local dev = iface.endpoint and (iface.endpoint.ifname or iface.endpoint.device or iface.endpoint.name)
		if dev then endpoints[dev] = id end
	end
	if endpoints[switch.bridge] then return nil, 'switch_bridge_conflicts_with_endpoint' end
	for _, id in ipairs(tablex.sorted_keys(layout.ports or {})) do
		local port = layout.ports[id]
		local dev, a = port.device, port.attachment or {}
		if not linux_name(dev) or dev == 'eth0' or dev == 'wwan' or dev == switch.bridge then
			return nil, 'invalid_or_reserved_wired_device:' .. tostring(dev)
		end
		if devices[dev] then return nil, 'duplicate_wired_device:' .. dev end
		devices[dev] = true
		local access = a.segment and out.segments[a.segment]
		if access and access.kind == 'wan' then
			local iface = out.interfaces[a.segment]
			if port.enabled == false or not iface or not iface.endpoint or iface.endpoint.ifname ~= dev then
				return nil, 'wired_wan_binding_mismatch:' .. id
			end
		else
			if endpoints[dev] then return nil, 'wired_port_used_by_endpoint:' .. dev end
			switch.ports[#switch.ports + 1] = dev
			local members, native = {}, a.mode == 'access' and a.segment or a.native_segment
			if port.enabled ~= false and a.mode ~= 'none' then
				if a.mode ~= 'access' and a.mode ~= 'trunk' then return nil, 'invalid_attachment_mode:' .. id end
				if native then members[native] = true end
				for _, field in ipairs({ 'segments', 'required_segments' }) do
					for _, seg in ipairs(a[field] or {}) do members[seg] = true end
				end
				if a.user_segments == 'all-realised-user-segments' then
					for seg, rec in pairs(out.segments) do
						if rec.enabled ~= false and (rec.kind == 'user' or rec.kind == 'guest') then members[seg] = true end
					end
				elseif type(a.user_segments) == 'table' then
					for _, seg in ipairs(a.user_segments) do members[seg] = true end
				end
				if next(members) == nil then return nil, 'empty_wired_attachment:' .. id end
			end
			for _, seg in ipairs(tablex.sorted_keys(members)) do
				local rec = out.segments[seg]
				local vid = rec and rec.vlan and (type(rec.vlan) == 'table' and rec.vlan.id or rec.vlan)
				if not rec or rec.enabled == false or rec.kind == 'wan'
					or type(vid) ~= 'number' or vid % 1 ~= 0 or vid < 1 or vid > 4094 then
					return nil, 'wired_segment_vlan_missing:' .. seg
				end
				if vids[vid] and vids[vid] ~= seg then return nil, 'duplicate_wired_vlan:' .. tostring(vid) end
				vids[vid] = seg
				switch.segments[seg] = vid
				switch.vlans[vid] = switch.vlans[vid] or {}
				table.insert(switch.vlans[vid], dev .. (seg == native and ':u*' or ':t'))
			end
		end
	end
	if #switch.ports == 0 then return nil, 'empty_wired_switch' end
	table.sort(switch.ports)
	for id, iface in pairs(out.interfaces or {}) do
		for _, dev in ipairs(iface.members or {}) do
			if devices[dev] then return nil, 'wired_port_already_bridged:' .. id .. ':' .. dev end
		end
	end
	for seg, vid in pairs(switch.segments) do
		local child = switch.bridge .. '.' .. vid
		for id, existing in pairs(out.interfaces) do
			if endpoints[child] then return nil, 'wired_vlan_used_by_endpoint:' .. child end
			for _, dev in ipairs(existing.members or {}) do
				if dev == child then return nil, 'wired_vlan_already_bridged:' .. id end
			end
		end
		local iface = out.interfaces[seg] or { kind = 'bridge', role = 'lan', segment = seg }
		if iface.kind ~= 'bridge' then return nil, 'wired_segment_requires_bridge:' .. seg end
		iface.members = tablex.deep_copy(iface.members or {})
		table.insert(iface.members, switch.bridge .. '.' .. vid)
		out.interfaces[seg] = iface
	end
	out.switch = switch
	return out
end

return M
