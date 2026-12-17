local parse = require 'services.hal.backends.wired.dsa_observation'
local provider = require 'services.hal.backends.wired.providers.openwrt_dsa'
local fibers = require 'fibers'
local run = require 'tests.support.run_virtual_fibers'
local T = {}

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

function T.snapshot_uses_only_configuration_readback_tools_and_reports_link_recovery()
	run.run_auto(function()
		local failed, commands = false, {}
		local fixture = require 'tests.support.dsa_fixture'
		local p = assert(provider.new({ bridge = 'br-ports', ports = { 'lan1', 'eth1' } }, {
			provider_id = 'p', run_command = function(argv)
				commands[argv[1]] = true
				if failed and argv[1] == 'ubus' then return nil, 'device_unavailable' end
				return fixture.run_command(argv)
			end }))
		local snapshot = fibers.perform(p:snapshot_op())
		assert(snapshot.ok and snapshot.status.state == 'available')
		assert(snapshot.surfaces.lan1.link.speed_mbps == 1000)
		assert(snapshot.surfaces.lan1.attachment.pvid == 32)
		assert(snapshot.surfaces.eth1.attachment.mode == 'none')
		for name in pairs(commands) do
			assert(name == 'ubus' or name == 'bridge' or name == 'ip', 'unexpected dependency: ' .. name)
		end
		assert(not snapshot.counters and not snapshot.topology, 'per-port telemetry is outside cloud parity')
		assert(not snapshot.power and not snapshot.identity and not snapshot.runtime)
		failed = true
		local bad = fibers.perform(p:observe_groups_op({ groups = { 'panel' } }))
		assert(bad.status.errors.panel and bad.surfaces.lan1.availability.state == 'unavailable')
		failed = false
		local good = fibers.perform(p:observe_groups_op({ groups = { 'panel' } }))
		assert(not good.status.errors.panel and good.surfaces.lan1.link.state == 'up')
		assert(fibers.perform(p:set_poe_op()).code == 'read_only')
	end)
end
function T.plain_bridge_observes_membership_without_vlan_tools_or_invented_pvids()
	run.run_auto(function()
		local fixture = require 'tests.support.dsa_fixture'
		local p = assert(provider.new({ bridge = 'br-jng', vlan_filtering = false,
			ports = { 'lan1', 'lan2', 'lan3', 'lan4', 'eth1' } }, {
			provider_id = 'p', run_command = fixture.run_plain_command }))
		local snapshot = fibers.perform(p:snapshot_op())
		assert(snapshot.ok and snapshot.status.state == 'available')
		for n = 1, 4 do
			local port = snapshot.surfaces['lan' .. n]
			assert(port.link.speed_mbps == 1000 and port.attachment.mode == 'access')
			assert(port.attachment.ingress_filter == false)
			assert(not port.attachment.pvid and not port.attachment.vlans)
			assert(port.capabilities.trunk == false)
		end
		assert(snapshot.surfaces.eth1.attachment.mode == 'none')
	end)
end
function T.plain_bridge_rejects_wrong_membership_and_mode_then_recovers()
	run.run_auto(function()
		local json = require 'cjson.safe'
		local tablex = require 'shared.table'
		local fixture = require 'tests.support.dsa_fixture'
		local links = tablex.deep_copy(fixture.plain_links)
		local p = assert(provider.new({ bridge = 'br-jng', vlan_filtering = false, ports = { 'lan1', 'eth1' } }, {
			provider_id = 'p', run_command = function(argv)
				if argv[1] == 'ip' then return assert(json.encode(links)) end
				return fixture.run_plain_command(argv)
			end }))
		assert(fibers.perform(p:snapshot_op()).status.state == 'available')
		for _, bad in ipairs({ 'wrong_master', 'wan_bridged', 'filtering_enabled', 'bridge_missing' }) do
			links = tablex.deep_copy(fixture.plain_links)
			if bad == 'wrong_master' then links[2].master = 'br-other'
			elseif bad == 'wan_bridged' then links[6].master = 'br-jng'
			elseif bad == 'filtering_enabled' then links[1].linkinfo.info_data.vlan_filtering = 1
			else links[1].ifname = 'br-missing' end
			local snapshot = fibers.perform(p:observe_groups_op({ groups = { 'vlan' } }))
			assert(snapshot.status.state == 'degraded', bad)
			if bad ~= 'wan_bridged' then assert(not snapshot.surfaces.lan1.attachment.mode, bad) end
		end
		links = tablex.deep_copy(fixture.plain_links)
		assert(fibers.perform(p:snapshot_op()).status.state == 'available')
	end)
end
function T.vlan_filtering_configuration_requires_a_boolean()
	for _, value in ipairs({ 'false', 0, {} }) do
		assert(not provider.new({ bridge = 'br-jng', ports = { 'lan1' }, vlan_filtering = value }, { provider_id = 'p' }))
	end
end
return T
