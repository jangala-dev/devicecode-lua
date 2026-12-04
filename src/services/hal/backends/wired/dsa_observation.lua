local cjson = require 'cjson.safe'
local M = {}

local RX = {
	bytes = 'RxBytes', drops = 'RxDrop', crc_errors = 'RxCrcErr', alignment_errors = 'RxAlignErr',
	undersize_packets = 'RxUnderSizeErr', oversize_packets = 'RxOverSzErr', fragments = 'RxFragErr',
	jabbers = 'RxJabberErr', pause_frames = 'RxPause', unicast_packets = 'RxUnicast',
	multicast_packets = 'RxMulticast', broadcast_packets = 'RxBroadcast',
	filtering_drops = 'RxFiltering', control_drops = 'RxCtrlDrop',
	ingress_drops = 'RxIngressDrop', arl_drops = 'RxArlDrop',
}
local TX = {
	bytes = 'TxBytes', drops = 'TxDrop', crc_errors = 'TxCrcErr', collisions = 'TxCollision',
	single_collisions = 'TxSingleCollision', multiple_collisions = 'TxMultipleCollision',
	late_collisions = 'TxLateCollision', excessive_collisions = 'TxExcessiveCollistion',
	deferred = 'TxDeferred', pause_frames = 'TxPause', unicast_packets = 'TxUnicast',
	multicast_packets = 'TxMulticast', broadcast_packets = 'TxBroadcast',
}
local BUCKETS = { '64', '65To127', '128To255', '256To511', '512To1023', '1024ToMax' }
local BUCKET_NAMES = { 'frames_64', 'frames_65_127', 'frames_128_255', 'frames_256_511',
	'frames_512_1023', 'frames_over_1024' }

function M.counters(text, direct)
	local raw, count = {}, 0
	for key, value in tostring(text):gmatch('([%w_]+):%s*(%d+)') do
		local n = tonumber(value)
		if n > 9007199254740991 then return nil, 'counter_precision_limit' end
		raw[key], count = n, count + 1
	end
	if count == 0 then return nil, 'invalid_ethtool_statistics' end
	local out = { rx = {}, tx = {}, size_buckets = { rx = {}, tx = {} }, widths = {} }
	for direction, names in pairs({ rx = RX, tx = TX }) do
		local dst = out[direction]
		for field, key in pairs(names) do
			if raw[key] ~= nil then
				dst[field] = raw[key]
				out.widths[direction .. '.' .. field] = field == 'bytes' and 64 or 32
			end
		end
		if direct then
			-- The separate MT7981 WAN MAC has different hardware statistic names.
			dst.bytes, dst.packets = raw[direction .. '_bytes'], raw[direction .. '_packets']
			if direction == 'rx' then
				dst.drops, dst.crc_errors = raw.rx_overflow, raw.rx_fcs_errors
				dst.checksum_errors = raw.rx_checksum_errors
				dst.undersize_packets, dst.oversize_packets = raw.rx_short_errors, raw.rx_long_errors
				dst.pause_frames = raw.rx_flow_control_packets
				if dst.crc_errors or dst.checksum_errors then
					dst.errors = (dst.crc_errors or 0) + (dst.checksum_errors or 0)
					dst.errors_hard = dst.errors
				end
			else dst.drops, dst.collisions = raw.tx_skip, raw.tx_collisions end
			-- mtk_eth_soc extends its hardware registers into u64 driver totals.
			for field in pairs(dst) do out.widths[direction .. '.' .. field] = 64 end
		end
		if dst.unicast_packets and dst.multicast_packets and dst.broadcast_packets then
			dst.packets = (dst.unicast_packets + dst.multicast_packets + dst.broadcast_packets) % 4294967296
			out.widths[direction .. '.packets'] = 32
		end
		if not direct and dst.crc_errors ~= nil then
			dst.errors = dst.crc_errors + (dst.alignment_errors or 0) + (dst.fragments or 0) + (dst.jabbers or 0)
		end
		for i, suffix in ipairs(BUCKETS) do
			local prefix = direction == 'rx' and 'Rx' or 'Tx'
			local key = prefix .. 'PktSz' .. suffix
			if direction == 'tx' and i == 6 then key = 'Tx1024ToMax' end
			out.size_buckets[direction][BUCKET_NAMES[i]] = raw[key]
			if raw[key] ~= nil then out.widths['size_buckets.' .. direction .. '.' .. BUCKET_NAMES[i]] = 32 end
		end
	end
	-- Common RMON names retained for consumers shared with the RTL8380 provider.
	if not direct then
		out.rx.errors_hard = out.rx.errors
		out.rmon = {
			crc_align_errors = out.rx.crc_errors and (out.rx.crc_errors + (out.rx.alignment_errors or 0)) % 4294967296,
			undersize_packets = out.rx.undersize_packets, oversize_packets = out.rx.oversize_packets,
			fragments = out.rx.fragments, jabbers = out.rx.jabbers,
			collisions = out.tx.collisions, drop_events = out.rx.drops,
		}
		for key in pairs(out.rmon) do out.widths['rmon.' .. key] = 32 end
		if out.rx.errors then
			out.rx.errors = out.rx.errors % 4294967296
			out.rx.errors_hard = out.rx.errors
			out.widths['rx.errors'], out.widths['rx.errors_hard'] = 32, 32
		end
	end
	if out.rx.bytes == nil or out.tx.bytes == nil then return nil, 'hardware_byte_counters_missing' end
	return out
end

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
