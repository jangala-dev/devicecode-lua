local bind = require 'services.wired.layout'
local compiler = require 'services.net.wired_layout'
local tablex = require 'shared.table'
local T = {}
local function eq(a,b) assert(a == b, tostring(a) .. ' ~= ' .. tostring(b)) end
local function fixture()
	local intent = { wired = { bridge = 'br-ports' }, segments = {
		adm = { vlan = { id = 8 } }, jng = { kind = 'user', vlan = { id = 32 } },
		int = { vlan = { id = 100 } }, wan = { kind = 'wan' },
	}, interfaces = { wan = { segment = 'wan', endpoint = { ifname = 'eth1' } } } }
	local layout = { schema = bind.SCHEMA, rev = 1, ports = {} }
	for i, a in ipairs({ { mode = 'access', segment = 'jng' }, { mode = 'access', segment = 'adm' },
		{ mode = 'trunk', native_segment = 'int', segments = { 'adm','jng' } },
		{ mode = 'trunk', native_segment = 'int', segments = { 'adm','jng' } } }) do
		layout.ports['lan-' .. i] = { device = 'lan' .. i, attachment = a }
	end
	layout.ports.wan = { device = 'eth1', attachment = { mode = 'access', segment = 'wan' } }
	return intent, layout
end
function T.compiles_bigbox_equivalent_membership_without_mutating_inputs()
	local intent, layout = fixture()
	local before = tablex.deep_copy(intent)
	local out = assert(compiler.compile(intent, layout))
	eq(table.concat(out.switch.vlans[8], ','), 'lan2:u*,lan3:t,lan4:t')
	eq(table.concat(out.switch.vlans[32], ','), 'lan1:u*,lan3:t,lan4:t')
	eq(table.concat(out.switch.vlans[100], ','), 'lan3:u*,lan4:u*')
	eq(out.interfaces.jng.members[1], 'br-ports.32')
	eq(out.interfaces.wan.endpoint.ifname, 'eth1')
	assert(tablex.deep_equal(before, intent))
	assert(not out.switch.vlans[1] and not out.switch.vlans[4])
end
function T.requires_layout_only_for_opted_in_targets()
	local intent = fixture()
	eq(select(2, compiler.compile(intent)), 'wired_layout_missing')
	intent.wired = nil
	assert(compiler.compile(intent))
end
function T.rejects_reserved_duplicate_and_missing_vlan_bindings()
	for _, device in ipairs({ 'eth0', 'wwan', 'lan1;reboot', 'br-ports' }) do
		local intent, layout = fixture(); layout.ports['lan-1'].device = device
		assert(not compiler.compile(intent, layout))
	end
	local intent, layout = fixture(); layout.ports['lan-2'].device = 'lan1'
	assert(not compiler.compile(intent, layout))
	intent, layout = fixture(); intent.segments.adm.vlan = nil
	assert(not compiler.compile(intent, layout))
	intent, layout = fixture(); intent.segments.adm.vlan.id = 32
	assert(not compiler.compile(intent, layout))
	intent, layout = fixture(); intent.interfaces.legacy = { members = { 'lan1' } }
	assert(not compiler.compile(intent, layout))
end
function T.disabled_ports_have_no_membership_and_wan_cannot_be_disabled_accidentally()
	local intent, layout = fixture(); layout.ports['lan-1'].enabled = false
	local out = assert(compiler.compile(intent, layout))
	eq(table.concat(out.switch.vlans[32], ','), 'lan3:t,lan4:t')
	layout.ports.wan.enabled = false
	assert(not compiler.compile(intent, layout))
end
function T.binds_without_observed_network_state_and_rejects_missing_assembly()
	local intent = { rev = 3, surfaces = { p = { enabled = true, attachment = { mode = 'access', segment = 'jng' } } } }
	assert(not bind.bind(intent, {}))
	local out = assert(bind.bind(intent, { surfaces = { p = { component = 'switch-main', observed_surface = 'lan1' } } }))
	eq(out.rev, 3); eq(out.ports.p.device, 'lan1')
end
function T.rejects_direct_wan_as_switch_port()
	local intent, layout = fixture()
	layout.ports.wan.attachment = { mode = 'access', segment = 'jng' }
	assert(not compiler.compile(intent, layout), 'WAN must never become a switch slave')
end
function T.rejects_duplicate_generated_vlan_device_ownership()
	local intent, layout = fixture()
	intent.interfaces.legacy = { kind = 'bridge', members = { 'br-ports.32' } }
	assert(not compiler.compile(intent, layout), 'VLAN device must have one bridge owner')
end
function T.rejects_reserved_or_existing_endpoint_bridge_names()
	for _, name in ipairs({ 'eth0', 'wwan' }) do assert(not compiler.normalise({ bridge = name })) end
	local intent, layout = fixture()
	intent.wired.bridge = 'eth1'
	assert(not compiler.compile(intent, layout), 'bridge must not replace WAN endpoint')
end
function T.rejects_malformed_handoff_and_unsupported_raw_vlan_overrides()
	for _, bad in ipairs({ 42, 'port' }) do
		local intent, layout = fixture(); layout.ports['lan-1'] = bad
		local ok, result = pcall(compiler.compile, intent, layout)
		assert(ok and not result, 'malformed handoff must be rejected without throwing')
	end
	for _, field in ipairs({ 'tagged', 'untagged' }) do
		local intent, layout = fixture(); layout.ports['lan-1'].attachment[field] = { 8 }
		assert(not compiler.compile(intent, layout), 'raw VLAN overrides must not be silently ignored')
	end
	for _, name in ipairs({ 'lo', 'eth2', 'lan3' }) do
		assert(not compiler.normalise({ bridge = name }), 'bridge must use a dedicated bridge name')
	end
end
function T.resolves_bridge_by_segment_binding_and_preserves_existing_members()
	local intent, layout = fixture()
	intent.interfaces.lan = { kind = 'bridge', segment = 'jng', members = { 'wlan0' }, mtu = 1400 }
	local before = tablex.deep_copy(intent)
	local out = assert(compiler.compile(intent, layout))
	eq(out.interfaces.jng, nil)
	eq(table.concat(out.interfaces.lan.members, ','), 'wlan0,br-ports.32')
	eq(out.interfaces.lan.mtu, 1400)
	assert(tablex.deep_equal(before, intent))
end
function T.interface_id_can_name_another_segment_without_rebinding_it()
	local intent, layout = fixture()
	intent.interfaces.lan = { kind = 'bridge', segment = 'jng' }
	intent.interfaces.jng = { kind = 'bridge', segment = 'adm' }
	local out = assert(compiler.compile(intent, layout))
	eq(out.interfaces.lan.members[1], 'br-ports.32')
	eq(out.interfaces.jng.segment, 'adm')
	eq(out.interfaces.jng.members[1], 'br-ports.8')
	eq(out.interfaces.adm, nil)
end
function T.rejects_ambiguous_segment_bindings_and_bridge_name_collisions()
	local intent, layout = fixture()
	intent.interfaces.a = { kind = 'bridge', segment = 'jng' }
	intent.interfaces.b = { kind = 'bridge', segments = { 'jng' } }
	local out, err = compiler.compile(intent, layout)
	assert(not out and err == 'ambiguous_wired_segment_interface:jng')
	intent, layout = fixture()
	intent.interfaces.jng = { kind = 'bridge', segment = 'adm' }
	assert(not compiler.compile(intent, layout), 'must not overwrite an interface bound to another segment')
end
function T.rejects_renamed_nonbridge_binding_and_reuses_segment_list_bridge()
	local intent, layout = fixture()
	intent.interfaces.lan = { kind = 'direct', segment = 'jng', endpoint = { ifname = 'eth2' } }
	assert(not compiler.compile(intent, layout), 'must not create a duplicate bridge beside a direct binding')
	intent.interfaces.lan = { kind = 'bridge', segments = { 'jng' }, members = {} }
	local out = assert(compiler.compile(intent, layout))
	eq(out.interfaces.jng, nil)
	eq(out.interfaces.lan.members[1], 'br-ports.32')
end
function T.resolves_renamed_wan_and_rejects_ambiguous_wan_bindings()
	local intent, layout = fixture()
	intent.interfaces.uplink, intent.interfaces.wan = intent.interfaces.wan, nil
	local out = assert(compiler.compile(intent, layout))
	eq(out.interfaces.uplink.endpoint.ifname, 'eth1')
	eq(out.interfaces.wan, nil)
	intent.interfaces.other = { segment = 'wan', endpoint = { ifname = 'eth2' } }
	assert(not compiler.compile(intent, layout), 'direct WAN must have one unambiguous segment binding')
end
return T
