local fibers = require 'fibers'
local op = require 'fibers.op'
local busmod = require 'bus'
local sleep = require 'fibers.sleep'
local run = require 'tests.support.run_virtual_fibers'
local probe = require 'tests.support.bus_probe'
local T = {}

function T.net_waits_for_layout_applies_once_and_preserves_last_good_on_invalid_layout()
	run.run_auto(function(scope)
		local bus = busmod.new()
		local conn = bus:connect()
		local calls = {}
		conn:retain({ 'cap', 'network-config', 'main', 'status' }, { state = 'available', available = true })
		local cfg = { schema = 'devicecode.config/net/1', wired = { bridge = 'br-ports' },
			segments = { jng = { kind = 'user', vlan = 32 } }, interfaces = {} }
		local service_scope = assert(scope:child())
		assert(service_scope:spawn(function()
			require('services.net.service').run(service_scope, { conn = bus:connect(), config = cfg, observe = false,
				counter_metrics = false, hal = { available = function() return true end,
					apply_intent_op = function(_, intent)
						calls[#calls + 1] = intent
						return op.always({ ok = true, applied = true })
					end } })
		end))
		sleep.sleep(0.02)
		assert(#calls == 0, 'no partial network apply before physical layout')
		local layout = { schema = 'devicecode.wired.layout/1', rev = 1,
			ports = { p = { device = 'lan1', attachment = { mode = 'access', segment = 'jng' } } } }
		conn:retain({ 'state', 'wired', 'layout' }, layout)
		assert(probe.wait_until(function() return #calls == 1 end))
		assert(calls[1].switch.vlans[32][1] == 'lan1:u*')
		conn:retain({ 'state', 'wired', 'layout' }, layout)
		sleep.sleep(0.02)
		assert(#calls == 1, 'identical layout must not reapply')
		layout.ports.p.device = 'eth0'
		conn:retain({ 'state', 'wired', 'layout' }, layout)
		sleep.sleep(0.02)
		assert(#calls == 1, 'invalid layout must not replace active network')
		service_scope:cancel('test done')
	end)
end

function T.openwrt_plan_contains_native_and_tagged_membership_in_one_network_plan()
	run.run_auto(function()
		local intent = { schema = 'devicecode.net.intent/1', segments = { adm = { vlan = { id = 8 } } },
			interfaces = { adm = { kind = 'bridge', segment = 'adm', members = {} } }, wired = { bridge = 'br-ports' } }
		local compiled = assert(require('services.net.wired_layout').compile(intent, {
			schema = 'devicecode.wired.layout/1', ports = {
				p = { device = 'lan2', attachment = { mode = 'access', segment = 'adm' } },
				ap = { device = 'lan3', attachment = { mode = 'trunk', segments = { 'adm' } } },
			} }))
		local provider = assert(require('services.hal.backends.network.provider').new({
			provider = 'openwrt', allow_fake_uci = true }, {}))
		local plan = fibers.perform(provider:plan_op({ intent = compiled }))
		assert(plan.ok, plan.err)
		local found = {}
		for _, ch in ipairs(plan.plan.raw_changes.network) do
			if ch.section == 'wired_vlan_8' then found[ch.option or '_type'] = ch.value or ch.stype end
		end
		assert(found.device == 'br-ports' and found.vlan == '8')
		assert(table.concat(found.ports, ',') == 'lan3:t,lan2:u*')
		provider:terminate('test done')
	end)
end

return T
