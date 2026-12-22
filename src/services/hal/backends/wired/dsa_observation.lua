local cjson = require 'cjson.safe'
local M = {}

function M.vlans(text)
	local rows, err = cjson.decode(text)
	if type(rows) ~= 'table' or (#rows == 0 and next(rows) ~= nil) then
		return nil, 'invalid_bridge_vlan_json:' .. tostring(err)
	end
	local out = {}
	for _, row in ipairs(rows) do
		if type(row) ~= 'table' or type(row.ifname) ~= 'string' or type(row.vlans) ~= 'table' then
			return nil, 'invalid_bridge_vlan_row'
		end
		local rec = { vlans = {}, tagged_vlans = {}, untagged_vlans = {} }
		for _, vlan in ipairs(row.vlans) do
			if type(vlan) ~= 'table' or (vlan.flags ~= nil and type(vlan.flags) ~= 'table') then
				return nil, 'invalid_bridge_vlan_record'
			end
			local first, last = tonumber(vlan.vlan), tonumber(vlan.vlanEnd or vlan.vlan)
			if not first or not last or first % 1 ~= 0 or last % 1 ~= 0
				or first < 1 or last > 4094 or last < first then return nil, 'invalid_bridge_vlan_id' end
			local pvid, untagged = false, false
			for _, flag in ipairs(vlan.flags or {}) do
				if flag == 'PVID' then pvid = true end
				if flag == 'Egress Untagged' then untagged = true end
			end
			if pvid and (first ~= last or rec.pvid) then return nil, 'invalid_bridge_pvid' end
			if pvid then rec.pvid = first end
			for vid = first, last do
				rec.vlans[#rec.vlans + 1] = vid
				local list = untagged and rec.untagged_vlans or rec.tagged_vlans
				list[#list + 1] = vid
			end
		end
		for _, field in ipairs({ 'vlans', 'tagged_vlans', 'untagged_vlans' }) do table.sort(rec[field]) end
		rec.mode = (#rec.tagged_vlans > 0 or #rec.vlans > 1) and 'trunk' or (#rec.vlans == 1 and 'access' or 'none')
		rec.accept_frame_type = rec.pvid and 'all' or 'tag_only'
		out[row.ifname] = rec
	end
	return out
end

function M.links(text)
	local rows = cjson.decode(text)
	if type(rows) ~= 'table' then return nil, 'invalid_link_json' end
	local out = {}
	for _, row in ipairs(rows) do
		if type(row) ~= 'table' or type(row.ifname) ~= 'string' then return nil, 'invalid_link_row' end
		out[row.ifname] = row
	end
	return out
end

function M.verify(switch, vlan_rows, links)
	local expected = {}
	for vid, members in pairs(switch.vlans) do
		for _, member in ipairs(members) do
			local dev, flags = member:match('^([^:]+):(.+)$')
			expected[dev] = expected[dev] or { tagged = {}, untagged = {} }
			local rec = expected[dev]
			rec[flags:find('u', 1, true) and 'untagged' or 'tagged'][tonumber(vid)] = true
			if flags:find('*', 1, true) then rec.pvid = tonumber(vid) end
		end
	end
	local allowed = {}
	for _, dev in ipairs(switch.ports) do allowed[dev] = true end
	for dev, link in pairs(links) do
		if link.master == switch.bridge and not allowed[dev] then
			return nil, 'unexpected_bridge_port:' .. dev
		end
	end
	local bridge = links[switch.bridge]
	local info = bridge and bridge.linkinfo or {}
	if not info.info_data or info.info_data.vlan_filtering ~= 1 then return nil, 'bridge_vlan_filtering_disabled' end
	local host_vlans = {}
	for _, vid in ipairs((vlan_rows[switch.bridge] or {}).vlans or {}) do host_vlans[vid] = true end
	for vid in pairs(switch.vlans) do
		if not host_vlans[tonumber(vid)] then return nil, 'host_vlan_missing:' .. tostring(vid) end
	end
	for vid in pairs(host_vlans) do
		if not switch.vlans[vid] and not switch.vlans[tostring(vid)] then
			return nil, 'unexpected_host_vlan:' .. tostring(vid)
		end
	end
	for _, dev in ipairs(switch.ports) do
		local row, want = vlan_rows[dev], expected[dev] or { tagged = {}, untagged = {} }
		if not links[dev] or links[dev].master ~= switch.bridge then return nil, 'bridge_port_missing:' .. dev end
		if not row and not want.pvid and next(want.tagged) == nil and next(want.untagged) == nil then
			row = { tagged_vlans = {}, untagged_vlans = {} }
		end
		if not row or row.pvid ~= want.pvid then return nil, 'pvid_mismatch:' .. dev end
		for _, pair in ipairs({ { 'tagged_vlans', 'tagged' }, { 'untagged_vlans', 'untagged' } }) do
			local seen = {}
			for _, vid in ipairs(row[pair[1]]) do
				if not want[pair[2]][vid] then return nil, 'unexpected_vlan:' .. dev .. ':' .. vid end
				seen[vid] = true
			end
			for vid in pairs(want[pair[2]]) do if not seen[vid] then return nil, 'missing_vlan:' .. dev .. ':' .. vid end end
		end
	end
	return true
end

return M
