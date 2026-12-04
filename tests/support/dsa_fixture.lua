-- Fixed five-socket GetBox layout; fixtures never execute host commands.
local json = require 'cjson.safe'
local M = {}
local function vlan(vid, native)
	return { vlan = vid, flags = native and { 'PVID', 'Egress Untagged' } or {} }
end
M.vlans = {
	{ ifname = 'br-ports', vlans = { vlan(8), vlan(32), vlan(100) } },
	{ ifname = 'lan1', vlans = { vlan(32, true) } },
	{ ifname = 'lan2', vlans = { vlan(8, true) } },
	{ ifname = 'lan3', vlans = { vlan(8), vlan(32), vlan(100, true) } },
	{ ifname = 'lan4', vlans = { vlan(8), vlan(32), vlan(100, true) } },
}
M.links = { { ifname = 'br-ports', linkinfo = { info_kind = 'bridge', info_data = { vlan_filtering = 1 } } },
	{ ifname = 'lan1', master = 'br-ports' }, { ifname = 'lan2', master = 'br-ports' },
	{ ifname = 'lan3', master = 'br-ports' }, { ifname = 'lan4', master = 'br-ports' }, { ifname = 'eth1' } }
function M.run_command(argv)
	if argv[1] == 'bridge' then return assert(json.encode(M.vlans)) end
	if argv[1] == 'ip' then return assert(json.encode(M.links)) end
	if argv[1] == 'lldpcli' then return '{"lldp":{}}' end
	if argv[1] == 'ubus' then return '{"present":true,"carrier":true,"speed":"1000F","autoneg":true}' end
	if argv[1] == 'ethtool' then
		if argv[3] == 'eth1' then return 'rx_bytes: 100\ntx_bytes: 200\nrx_packets: 1\ntx_packets: 2\n' end
		return 'rx_bytes: 999\ntx_bytes: 999\nRxBytes: 100\nTxBytes: 200\nRxDrop: 0\nTxDrop: 0\n'
	end
	error('unexpected fixture command: ' .. table.concat(argv, ' '))
end
return M
