local parse = require 'services.hal.backends.wired.dsa_observation'
local provider = require 'services.hal.backends.wired.providers.openwrt_dsa'
local fibers = require 'fibers'
local run = require 'tests.support.run_virtual_fibers'
local json = require 'cjson.safe'
local T = {}

function T.hardware_statistics_do_not_use_the_four_dsa_software_counters()
	local rec = assert(parse.counters([[
tx_bytes: 999999
rx_bytes: 999999
RxBytes: 1000
TxBytes: 2000
RxUnicast: 10
RxMulticast: 2
RxBroadcast: 3
RxCrcErr: 1
RxAlignErr: 2
RxFragErr: 3
RxJabberErr: 4
RxOverSzErr: 90
TxPktSz64: 5
RxPktSz64: 6
Tx1024ToMax: 8
]]))
	assert(rec.rx.bytes == 1000 and rec.tx.bytes == 2000)
	assert(rec.rx.packets == 15 and rec.rx.errors == 10)
	assert(rec.rmon.crc_align_errors == 3 and rec.rx.errors_hard == 10)
	assert(rec.rmon.oversize_packets == 90 and rec.rmon.fragments == 3)
	assert(rec.rx.oversize_packets == 90, 'oversize is not a hard-error total')
	assert(rec.size_buckets.tx.frames_64 == 5 and rec.size_buckets.rx.frames_64 == 6)
	assert(rec.size_buckets.tx.frames_over_1024 == 8)
	assert(not parse.counters('rx_bytes: 10\ntx_bytes: 20'))
	assert(not parse.counters('RxBytes: 9007199254740992\nTxBytes: 1'))
end

function T.kernel_vlan_readback_detects_leaks_wrong_tagging_and_wrong_bridge()
	local rows = assert(parse.vlans('[{"ifname":"lan3","vlans":[' ..
		'{"vlan":8},{"vlan":32},{"vlan":100,"flags":["PVID","Egress Untagged"]}]}]'))
	rows['br-ports'] = { vlans = { 8, 32, 100 } }
	local links = { ['br-ports'] = { linkinfo = { info_data = { vlan_filtering = 1 } } },
		lan3 = { master = 'br-ports' } }
	local sw = { bridge = 'br-ports', ports = { 'lan3' },
		vlans = { [8] = { 'lan3:t' }, [32] = { 'lan3:t' }, [100] = { 'lan3:u*' } } }
	assert(parse.verify(sw, rows, links))
	rows.lan3.tagged_vlans[#rows.lan3.tagged_vlans + 1] = 1
	assert(not parse.verify(sw, rows, links), 'default VLAN leak must fail readback')
	rows.lan3.tagged_vlans[3] = nil; rows.lan3.pvid = 8
	assert(not parse.verify(sw, rows, links))
	rows.lan3.pvid = 100; links.lan3.master = 'other'
	assert(not parse.verify(sw, rows, links))
end

function T.group_observations_clear_failed_counters_and_expired_neighbors_without_faking_poe()
	run.run_auto(function()
		local failed, neighbor = false, true
		local p = assert(provider.new({ provider = 'openwrt_dsa', bridge = 'br-ports', ports = { 'lan1' } }, {
			provider_id = 'switch-main', run_command = function(argv)
				if argv[1] == 'ethtool' then
					if failed then return nil, 'missing_ethtool' end
					return 'RxBytes: 100\nTxBytes: 200\nRxDrop: 0\n'
				elseif argv[1] == 'ubus' then
					return '{"present":true,"carrier":true,"speed":"1000F","autoneg":true}'
				elseif argv[1] == 'lldpcli' then
					return assert(json.encode({ lldp = { interface = neighbor and { lan1 = { chassis = 'AP' } } or {} } }))
				end
				return '[]'
			end }))
		local one = fibers.perform(p:observe_groups_op({ groups = { 'panel', 'counters', 'lldp' } }))
		assert(one.ok and one.counters.lan1.rx.bytes == 100)
		assert(one.surfaces.lan1.link.speed_mbps == 1000)
		assert(one.topology.lldp_neighbor.lan1)
		assert(not one.power and not one.identity and not one.runtime)
		failed, neighbor = true, false
		local two = fibers.perform(p:observe_groups_op({ groups = { 'counters', 'lldp' } }))
		assert(two.status.state == 'degraded' and not two.counters.lan1)
		assert(next(two.topology.lldp_neighbor) == nil)
		assert(two.replace_fields.counters and two.replace_fields.topology)
		assert(fibers.perform(p:set_poe_op()).code == 'read_only')
	end)
end

function T.rejects_unsafe_provider_configuration_and_unknown_groups()
	for _, dev in ipairs({ 'eth0', 'wwan', 'lan1;reboot' }) do
		assert(not provider.new({ bridge = 'br-ports', ports = { dev } }, { provider_id = 'p' }))
	end
	run.run_auto(function()
		local p = assert(provider.new({ bridge = 'br-ports', ports = { 'lan1' } }, { provider_id = 'p' }))
		assert(fibers.perform(p:observe_groups_op({ groups = { 'set_poe' } })).ok == false)
	end)
end

function T.readback_rejects_unexpected_wan_bridge_slave()
	local rows = assert(parse.vlans('[{"ifname":"br-ports","vlans":[{"vlan":32}]},' ..
		'{"ifname":"lan1","vlans":[{"vlan":32,"flags":["PVID","Egress Untagged"]}]}]'))
	local links = { ['br-ports'] = { linkinfo = { info_data = { vlan_filtering = 1 } } },
		lan1 = { master = 'br-ports' }, eth1 = { master = 'br-ports' } }
	assert(not parse.verify({ bridge = 'br-ports', ports = { 'lan1' }, vlans = { [32] = { 'lan1:u*' } } },
		rows, links), 'unexpected WAN bridge slave must be rejected')
end
function T.malformed_vlan_rows_return_errors_and_do_not_resurrect_old_membership()
	for _, text in ipairs({ '[1]', '[{"ifname":"lan1","vlans":[{"vlan":32,"vlanEnd":"bad"}]}]' }) do
		local ran, value = pcall(parse.vlans, text)
		assert(ran and value == nil, 'malformed observations must return an error without throwing')
	end
	run.run_auto(function()
		local bad = false
		local p = assert(provider.new({ bridge = 'br-ports', ports = { 'lan1' } }, {
			provider_id = 'p', run_command = function(argv)
				if argv[1] == 'bridge' then
					return bad and '[1]' or '[{"ifname":"lan1","vlans":[{"vlan":32,"flags":["PVID","Egress Untagged"]}]}]'
				elseif argv[1] == 'ip' then
					return '[{"ifname":"br-ports","linkinfo":{"info_data":{"vlan_filtering":1}}},' ..
						'{"ifname":"lan1","master":"br-ports"}]'
				else return '{"present":true,"carrier":true}' end
			end }))
		fibers.perform(p:observe_groups_op({ groups = { 'vlan' } }))
		bad = true
		fibers.perform(p:observe_groups_op({ groups = { 'vlan' } }))
		local recovered = fibers.perform(p:observe_groups_op({ groups = { 'panel' } }))
		assert(recovered.status.state == 'degraded')
		assert(not recovered.surfaces.lan1.attachment.pvid)
	end)
end
function T.single_tagged_vlan_is_a_trunk()
	local rows = assert(parse.vlans('[{"ifname":"lan3","vlans":[{"vlan":8}]}]'))
	assert(rows.lan3.mode == 'trunk', 'single tagged VLAN still has trunk behavior')
end
function T.direct_mac_maps_its_hardware_drops_errors_pause_and_collisions()
	local rec = assert(parse.counters([[
rx_bytes: 100
rx_packets: 10
rx_overflow: 3
rx_fcs_errors: 2
rx_checksum_errors: 3
rx_short_errors: 7
rx_long_errors: 11
rx_flow_control_packets: 6
tx_bytes: 200
tx_packets: 20
tx_skip: 4
tx_collisions: 5
]], true))
	assert(rec.rx.bytes == 100 and rec.rx.packets == 10 and rec.rx.drops == 3)
	assert(rec.rx.errors_hard == 5 and rec.rx.oversize_packets == 11)
	assert(rec.rx.pause_frames == 6 and rec.tx.drops == 4 and rec.tx.collisions == 5)
	assert(rec.widths['rx.packets'] == 64 and rec.widths['tx.collisions'] == 64)
	assert(not rec.rx.multicast_packets, 'unsupported MAC fields must remain absent')
end
return T
