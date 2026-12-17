-- Fixed five-socket GetBox layout; fixtures never execute host commands.
local json = require 'cjson.safe'
local M = {}
local function vlan(vid, native)
	return { vlan = vid, flags = native and { 'PVID', 'Egress Untagged' } or {} }
end
M.vlans = {
	{ ifname = 'br-ports', vlans = { vlan(32) } },
	{ ifname = 'lan1', vlans = { vlan(32, true) } },
	{ ifname = 'lan2', vlans = { vlan(32, true) } },
	{ ifname = 'lan3', vlans = { vlan(32, true) } },
	{ ifname = 'lan4', vlans = { vlan(32, true) } },
}
M.links = { { ifname = 'br-ports', linkinfo = { info_kind = 'bridge', info_data = { vlan_filtering = 1 } } },
	{ ifname = 'lan1', master = 'br-ports' }, { ifname = 'lan2', master = 'br-ports' },
	{ ifname = 'lan3', master = 'br-ports' }, { ifname = 'lan4', master = 'br-ports' }, { ifname = 'eth1' } }
function M.run_command(argv)
	if argv[1] == 'bridge' then return assert(json.encode(M.vlans)) end
	if argv[1] == 'ip' then return assert(json.encode(M.links)) end
	if argv[1] == 'ubus' then return '{"present":true,"carrier":true,"speed":"1000F","autoneg":true}' end
	error('unexpected fixture command: ' .. table.concat(argv, ' '))
end
-- Plain-bridge product layout; VLAN fixtures above exercise the optional compiler.
M.plain_links = {
	{ ifname = 'br-jng', linkinfo = { info_kind = 'bridge', info_data = { vlan_filtering = 0 } } },
	{ ifname = 'lan1', master = 'br-jng' }, { ifname = 'lan2', master = 'br-jng' },
	{ ifname = 'lan3', master = 'br-jng' }, { ifname = 'lan4', master = 'br-jng' },
	{ ifname = 'eth1' }, { ifname = 'radio0_i0', master = 'br-jng' },
}
function M.run_plain_command(argv)
	if argv[1] == 'ip' then return assert(json.encode(M.plain_links)) end
	if argv[1] == 'ubus' then return M.run_command(argv) end
	error('unexpected plain bridge command: ' .. table.concat(argv, ' '))
end
return M
