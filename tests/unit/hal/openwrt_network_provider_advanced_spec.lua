local run_virtual_fibers = require 'tests.support.run_virtual_fibers'
-- tests/unit/hal/openwrt_network_provider_advanced_spec.lua

local fibers = require 'fibers'
local provider_loader = require 'services.hal.backends.network.provider'
local openwrt_provider = require 'services.hal.backends.network.providers.openwrt.init'
local names = require 'services.hal.backends.network.providers.openwrt.names'
local net_config = require 'services.net.config'

local tests = {}

local function fail(msg) error(msg or 'assertion failed', 2) end
local function ok(v, msg) if not v then fail(msg) end return v end
local function eq(a, b, msg) if a ~= b then fail((msg or 'assertion failed') .. ': expected ' .. tostring(b) .. ', got ' .. tostring(a), 2) end end
local function contains(s, needle, msg) if type(s) ~= 'string' or not s:find(needle, 1, true) then fail(msg or ('expected ' .. tostring(s) .. ' to contain ' .. tostring(needle))) end end


local MWAN_RULESET = [[
*mangle
:mwan3_iface_in_wan - [0:0]
:mwan3_iface_in_wanb - [0:0]
:mwan3_iface_in_wanc - [0:0]
:mwan3_policy_balanced - [0:0]
-A mwan3_iface_in_wan -i eth1 -m mark --mark 0x0/0x3f00 -m comment --comment wan -j MARK --set-xmark 0x100/0x3f00
-A mwan3_iface_in_wanb -i eth2 -m mark --mark 0x0/0x3f00 -m comment --comment wanb -j MARK --set-xmark 0x300/0x3f00
-A mwan3_iface_in_wanc -i eth3 -m mark --mark 0x0/0x3f00 -m comment --comment wanc -j MARK --set-xmark 0x500/0x3f00
-A mwan3_policy_balanced -m mark --mark 0x0/0x3f00 -m statistic --mode random --probability 0.50000000000 -m comment --comment "wanb 3 6" -j MARK --set-xmark 0x300/0x3f00
-A mwan3_policy_balanced -m mark --mark 0x0/0x3f00 -m comment --comment "wan 3 3" -j MARK --set-xmark 0x100/0x3f00
COMMIT
]]

local function argv_s(argv)
	return table.concat(argv or {}, ' ')
end

local function intent()
	return {
		schema = 'devicecode.net.intent/1',
		rev = 200,
		segments = {
			lan = { kind = 'lan', vlan = { id = 10 }, addressing = { ipv4 = { mode = 'static', cidr = '192.168.10.1/24' } }, dhcp = { enabled = true }, firewall = { zone = 'lan' } },
			guest = { kind = 'guest', vlan = 30, firewall = { zone = 'guest' } },
			wan = { kind = 'wan', firewall = { zone = 'wan' } },
		},
		interfaces = {
			lan = { kind = 'bridge', role = 'lan', segment = 'lan', members = { 'eth0' }, addressing = { ipv4 = { mode = 'static', cidr = '192.168.10.1/24' } } },
			wan_a = { kind = 'cellular', role = 'wan', segment = 'wan', endpoint = { ifname = 'wwan0' }, addressing = { ipv4 = { mode = 'dhcp' } } },
			wan_b = { kind = 'cellular', role = 'wan', segment = 'wan', endpoint = { ifname = 'wwan1' }, addressing = { ipv4 = { mode = 'dhcp' } } },
		},
		firewall = { zones = { lan = {}, guest = {}, wan = { masq = true } }, policies = { guest_to_wan = { from = 'guest', to = 'wan' } } },
		routing = {}, dns = {}, dhcp = {},
		wan = {
			enabled = true,
			load_balancing = { speedtests = true, policy = 'balanced' },
			rules = { https = { family = 'ipv4', proto = 'tcp', dest_port = '443', policy = 'balanced', sticky = true } },
			health = { track_ip = { '1.1.1.1', '8.8.8.8' }, reliability = 1 },
			members = {
				gsm_a = { interface = 'wan_a', mwan_metric = 1, weight = 1, shaping = { download = { limit = '5mbit' }, upload = { limit = '2mbit' } } },
				gsm_b = { interface = 'wan_b', mwan_metric = 1, weight = 1 },
			},
		},
		vpn = {}, diagnostics = {},
	}
end

function tests.test_plan_reports_vlan_mwan3_and_shaping_domains()
	fibers.run(function()
		local provider = ok(provider_loader.new({ provider = 'openwrt', allow_fake_uci = true }, {}))
		local plan = fibers.perform(provider:plan_op({ intent = intent() }))
		eq(plan.ok, true)
		eq(plan.plan.domains.vlan.status, 'implemented')
		eq(plan.plan.domains.multiwan.status, 'implemented')
		eq(plan.plan.domains.shaping.status, 'implemented')
		ok(plan.plan.packages.mwan3.changes > 0, 'mwan3 should have UCI changes')
		provider:terminate('test complete')
	end)
end

function tests.test_mwan_status_keeps_link_up_separate_from_online_health()
	local before = os.time()
	local observed = openwrt_provider._test.normalise_mwan3_status({
		interfaces = {
			wan = {
				status = 'offline',
				enabled = true,
				running = true,
				tracking = 'active',
				up = true,
				uptime = 123,
				online = 4,
				offline = 1,
			},
		},
	})
	local wan = observed.interfaces_by_semantic.wan
	ok(wan, 'wan status expected')
	eq(wan.state, 'offline')
	eq(wan.mwan3_status, 'offline')
	eq(wan.up, true)
	eq(wan.online, false)
	eq(wan.usable, false)
	eq(wan.online_for, 4)
	eq(wan.online_since, nil)
	eq(wan.online_count, 4)
	eq(wan.offline_for, 1)
	ok(wan.offline_since >= before - 1 and wan.offline_since <= os.time(), 'offline_since should be epoch seconds')
end


function tests.test_mwan_uplinks_get_distinct_network_route_metrics_and_default_routes()
	fibers.run(function()
		local provider = ok(provider_loader.new({ provider = 'openwrt', allow_fake_uci = true }, {}))
		local plan = fibers.perform(provider:plan_op({ intent = intent() }))
		eq(plan.ok, true)
		local names = plan.openwrt_names or {}
		local seen = {}
		local metrics = {}
		for _, ch in ipairs(plan.plan and plan.plan.raw_changes and plan.plan.raw_changes.network or {}) do
			if ch.op == 'set' and ch.config == 'network' and ch.option == 'metric' then
				metrics[ch.section] = tostring(ch.value)
			elseif ch.op == 'set' and ch.config == 'network' and ch.option == 'defaultroute' and ch.value == '0' then
				fail('mwan uplink must not emit defaultroute 0 on ' .. tostring(ch.section))
			end
		end
		local ctx = require('services.hal.backends.network.providers.openwrt.names').allocate(intent())
		for _, semantic in ipairs({ 'wan_a', 'wan_b' }) do
			local sec = ctx:iface(semantic)
			ok(metrics[sec], 'route metric expected on ' .. semantic)
			if seen[metrics[sec]] then fail('duplicate route metric ' .. tostring(metrics[sec])) end
			seen[metrics[sec]] = true
		end
		provider:terminate('test complete')
	end)
end


function tests.test_mwan_rules_flow_from_config_to_mwan3_uci()
	fibers.run(function()
		local provider = ok(provider_loader.new({ provider = 'openwrt', allow_fake_uci = true }, {}))
		local plan = fibers.perform(provider:plan_op({ intent = intent() }))
		eq(plan.ok, true)
		local ctx = require('services.hal.backends.network.providers.openwrt.names').allocate(intent())
		local rule = ctx:mwan_rule('https')
		local seen = {}
		for _, ch in ipairs(plan.plan and plan.plan.raw_changes and plan.plan.raw_changes.mwan3 or {}) do
			if ch.config == 'mwan3' and ch.section == rule then seen[ch.option] = tostring(ch.value) end
		end
		eq(seen.proto, 'tcp', 'https sticky proto')
		eq(seen.dest_port, '443', 'https sticky dest port')
		eq(seen.family, 'ipv4', 'https sticky family')
		eq(seen.sticky, '1', 'https sticky flag')
		eq(seen.use_policy, ctx:mwan_policy('balanced'), 'https sticky policy')
		provider:terminate('test complete')
	end)
end


function tests.test_read_counters_reads_requested_device_stats_and_reports_missing()
	fibers.run(function()
		local calls = {}
		local values = {
			['br-adm'] = { rx_bytes = 12345, tx_packets = 77 },
		}
		local provider = ok(provider_loader.new({
			provider = 'openwrt',
			counter_reader = function(device, stat)
				calls[#calls + 1] = { device = device, stat = stat }
				local v = values[device] and values[device][stat]
				if v == nil then return nil, 'missing counter' end
				return v, nil
			end,
		}, {}))
		local result = fibers.perform(provider:read_counters_op({
			interfaces = { 'adm' },
			devices = { adm = 'br-adm' },
			stats = { 'rx_bytes', 'tx_packets', 'rx_errors' },
		}))
		eq(result.ok, true)
		eq(result.counters.adm.device, 'br-adm')
		eq(result.counters.adm.statistics.rx_bytes, 12345)
		eq(result.counters.adm.statistics.tx_packets, 77)
		eq(result.errors.adm.device, 'br-adm')
		contains(result.errors.adm.rx_errors, 'missing counter')
		eq(#calls, 3)
		provider:terminate('test complete')
	end)
end

function tests.test_apply_uses_shaper_and_schedules_structural_mwan3_activation()
	fibers.run(function(scope)
		local restart_cmds = {}
		local shaper_cmds = {}
		local provider = ok(provider_loader.new({
			provider = 'openwrt',
			allow_fake_uci = true,
			debounce_s = 0.01,
			run_cmd = function(argv) restart_cmds[#restart_cmds + 1] = table.concat(argv, ' '); return true, nil end,
			shaper_run_cmd = function(argv) shaper_cmds[#shaper_cmds + 1] = table.concat(argv, ' '); return true, nil end,
			shaper_run_restore = function(_) return true, nil, '' end,
		}, {}))
		local result = fibers.perform(provider:apply_op({ intent = intent() }))
		eq(result.ok, true)
		ok(result.multiwan and result.multiwan.enabled == true, 'multiwan plan expected')
		ok(result.shaping and result.shaping.ok == true, 'shaping result expected')
		ok(#shaper_cmds > 0, 'tc shaper commands expected')
		provider:terminate('test complete')
	end)
end

function tests.test_segment_shaping_targets_segment_data_device()
	fibers.run(function()
		local shaper_cmds = {}
		local segment_intent = {
			schema = 'devicecode.net.intent/1',
			rev = 1,
			segments = {
				jan = {
					kind = 'user',
					vlan = { id = 32 },
					addressing = { ipv4 = { mode = 'static', cidr = '172.28.32.1/30' } },
					shaping = {
						download = { limit = '10mbit' },
						upload = { limit = '10mbit' },
						host_default = {
							mode = 'budgeted_peak',
							all_hosts = true,
							download = { sustained_rate = '1mbit', peak_rate = '2mbit', burst_budget = '100k' },
							upload = { sustained_rate = '1mbit', peak_rate = '2mbit', burst_budget = '100k' },
						},
					},
				},
				direct = {
					kind = 'user',
					l2 = { mode = 'direct' },
					vlan = { id = 40 },
					addressing = { ipv4 = { mode = 'static', cidr = '172.28.40.1/30' } },
					shaping = {
						download = { limit = '10mbit' },
						upload = { limit = '10mbit' },
						host_default = {
							mode = 'budgeted_peak',
							all_hosts = true,
							download = { sustained_rate = '1mbit', peak_rate = '2mbit', burst_budget = '100k' },
							upload = { sustained_rate = '1mbit', peak_rate = '2mbit', burst_budget = '100k' },
						},
					},
				},
			},
			interfaces = {},
			dns = {}, dhcp = {}, firewall = { zones = {}, policies = {}, rules = {} },
			routing = {}, wan = {}, vpn = {}, diagnostics = {},
		}
		local provider = ok(provider_loader.new({
			provider = 'openwrt',
			allow_fake_uci = true,
			platform = { segment_trunk = { ifname = 'eth0' } },
			shaper_run_cmd = function(argv) shaper_cmds[#shaper_cmds + 1] = table.concat(argv, ' '); return true, nil end,
			shaper_run_restore = function(_) return true, nil, '' end,
		}, {}))
		local result = fibers.perform(provider:apply_op({ intent = segment_intent }))
		eq(result.ok, true)
		ok(result.shaping and result.shaping.ok == true, 'segment shaping should be applied')
		eq(result.shaping.links.jan.iface, 'br-jan', 'bridged segment shaping should target the bridge data device')
		eq(result.shaping.links.direct.iface, 'vl-direct', 'direct segment shaping should target the VLAN data device')
		ok(#shaper_cmds > 0, 'segment shaping should emit tc commands')
		provider:terminate('test complete')
	end)
end

function tests.test_live_weight_update_uses_iptables_restore_and_persists_without_restart()
	fibers.run(function()
		local restores, restart_cmds = {}, {}
		local provider = ok(provider_loader.new({
			provider = 'openwrt',
			allow_fake_uci = true,
			debounce_s = 0.01,
			run_cmd = function(argv) restart_cmds[#restart_cmds + 1] = argv_s(argv); return true, nil end,
			mwan_run_cmd_capture = function(argv)
				eq(argv_s(argv), 'iptables-save -t mangle')
				return true, MWAN_RULESET, nil
			end,
			mwan_run_restore = function(content) restores[#restores + 1] = content; return true, nil end,
			mwan_run_cmd = function(_argv) fail('live weights must not use sequential iptables commands') end,
		}, {}))
		local result = fibers.perform(provider:apply_live_weights_op({
			policy = 'balanced',
			members = {
				{ interface = 'wan', metric = 1, weight = 70 },
				{ interface = 'wanb', metric = 1, weight = 30 },
			},
			persist = true,
		}))
		eq(result.ok, true)
		eq(result.persisted, true)
		eq(#restores, 1, 'one iptables-restore payload expected')
		contains(restores[1], '*mangle')
		contains(restores[1], '-F mwan3_policy_balanced')
		contains(restores[1], '--probability 0.70000000000')
		contains(restores[1], '--set-xmark 0x100/0x3f00')
		contains(restores[1], '--comment "wanb 30 30"')
		contains(restores[1], '--set-xmark 0x300/0x3f00')
		contains(restores[1], 'COMMIT')
		if table.concat(restart_cmds, '\n'):find('mwan3', 1, true) then fail('live weights must not restart mwan3') end
		provider:terminate('test complete')
	end)
end

function tests.test_live_weight_three_member_conditional_probabilities()
	local mwan3 = require 'services.hal.backends.network.providers.openwrt.mwan3'
	local restore, err = mwan3.build_live_weight_restore({
		policy = 'balanced',
		members = {
			{ interface = 'wan', weight = 50 },
			{ interface = 'wanb', weight = 30 },
			{ interface = 'wanc', weight = 20 },
		},
	}, MWAN_RULESET)
	ok(restore, err)
	contains(restore, '--probability 0.50000000000') -- 50 / 100
	contains(restore, '--set-xmark 0x100/0x3f00')
	contains(restore, '--probability 0.60000000000') -- 30 / remaining 50
	contains(restore, '--set-xmark 0x300/0x3f00')
	contains(restore, '--comment "wanc 20 20"')
	contains(restore, '--set-xmark 0x500/0x3f00')
end

function tests.test_live_weight_negative_cases()
	local mwan3 = require 'services.hal.backends.network.providers.openwrt.mwan3'
	local restore, err = mwan3.build_live_weight_restore({ policy = 'balanced', members = { { interface = 'missing', weight = 1 } } }, MWAN_RULESET)
	eq(restore, nil)
	contains(err, 'no MWAN3 firewall mark found')

	restore, err = mwan3.build_live_weight_restore({ policy = 'absent', members = { { interface = 'wan', weight = 1 } } }, MWAN_RULESET)
	eq(restore, nil)
	contains(err, 'MWAN3 policy chain not found')

	restore, err = mwan3.build_live_weight_restore({ policy = 'balanced', members = { { interface = 'wan', weight = 1, enabled = false } } }, MWAN_RULESET)
	eq(restore, nil)
	contains(err, 'no enabled positive-weight')

	restore, err = mwan3.build_live_weight_restore({ policy = 'balanced', members = { { interface = 'wan', weight = 1 } } }, MWAN_RULESET)
	ok(restore, err)
	if restore:find('%-%-probability', 1, true) then fail('single-member policy must not include random probability') end
	contains(restore, '--comment "wan 1 1"')
end

function tests.test_speedtest_uses_mwan3_use_boundary()
	fibers.run(function()
		local argv_seen
		local provider = ok(provider_loader.new({
			provider = 'openwrt',
			allow_fake_uci = true,
			speedtest_run_cmd = function(argv)
				argv_seen = argv
				return true, '42', nil
			end,
		}, {}))
		local result = fibers.perform(provider:speedtest_op({ interface = 'wan_a', device = 'wwan0' }))
		eq(result.ok, true)
		eq(result.peak_mbps, 42)
		eq(argv_seen[1], 'mwan3')
		eq(argv_seen[2], 'use')
		eq(argv_seen[3], 'wan_a')
		provider:terminate('test complete')
	end)
end

function tests.test_speedtest_translates_semantic_device_to_linux_counter_device()
	fibers.run(function()
		local seen_req
		local provider = ok(provider_loader.new({
			provider = 'openwrt',
			allow_fake_uci = true,
			speedtest_run_cmd = function()
				return true, '42', nil
			end,
		}, {}))
		provider._last_name_ctx = ok(names.allocate({
			segments = { wan = { kind = 'wan', vlan = 10 } },
			interfaces = { wan = { kind = 'ethernet', role = 'wan', segment = 'wan' } },
			wan = { members = { wan = { interface = 'wan' } } },
		}))
		provider.speedtest_run_cmd = function(_argv)
			return true, '42', nil
		end
		local speedtest = require 'services.hal.backends.network.providers.openwrt.speedtest'
		local original = speedtest.run_op
		speedtest.run_op = function(req, opts)
			seen_req = req
			return original(req, opts)
		end
		local result = fibers.perform(provider:speedtest_op({ interface = 'wan' }))
		speedtest.run_op = original
		eq(result.ok, true)
		eq(seen_req.interface, 'wan')
		eq(seen_req.device, 'vl-wan')
		provider:terminate('test complete')
	end)
end

function tests.test_restart_interface_runs_ifup_on_generated_interface_name()
	fibers.run(function()
		local argv_seen
		local provider = ok(provider_loader.new({ provider = 'openwrt', allow_fake_uci = true }, {}))
		provider.shaper_run_cmd = function(argv)
			argv_seen = argv
			return true, nil
		end

		local result = fibers.perform(provider:restart_interface_op({ interface = 'modem_primary' }))
		eq(result.ok, false)
		eq(argv_seen, nil, 'no command without a name context')

		provider._last_name_ctx = ok(names.allocate({
			interfaces = { modem_primary = { kind = 'direct', role = 'wan', endpoint = { ifname = 'wwan0' } } },
			wan = { members = { modem_primary = { interface = 'modem_primary' } } },
		}))
		result = fibers.perform(provider:restart_interface_op({ interface = 'modem_primary' }))
		eq(result.ok, true)
		eq(result.interface, 'mopri79e')
		eq(argv_s(argv_seen), 'ifup mopri79e')

		argv_seen = nil
		result = fibers.perform(provider:restart_interface_op({ interface = 'modem_secondary' }))
		eq(result.ok, false)
		eq(argv_seen, nil, 'unknown interface must not run a command')
		provider:terminate('test complete')
	end)
end

function tests.test_set_interface_state_starts_or_stops_without_a_restart()
	fibers.run(function()
		local argv_seen
		local provider = ok(provider_loader.new({
			provider = 'openwrt', allow_fake_uci = true, mwan3_hotplug_guard = false,
		}, {}))
		provider.shaper_run_cmd = function(argv)
			argv_seen = argv
			return true, nil
		end

		local result = fibers.perform(provider:set_interface_state_op({ interface = 'modem_primary', state = 'up' }))
		eq(result.ok, false)
		eq(argv_seen, nil, 'no command without a name context')

		provider._last_name_ctx = ok(names.allocate({
			interfaces = { modem_primary = { kind = 'direct', role = 'wan', endpoint = { ifname = 'wwan0' } } },
			wan = { members = { modem_primary = { interface = 'modem_primary' } } },
		}))
		result = fibers.perform(provider:set_interface_state_op({ interface = 'modem_primary', state = 'up' }))
		eq(result.ok, true)
		eq(result.interface, 'mopri79e')
		eq(argv_s(argv_seen), 'ubus call network.interface.mopri79e up')

		result = fibers.perform(provider:set_interface_state_op({ interface = 'modem_primary', state = 'down' }))
		eq(result.ok, true)
		eq(argv_s(argv_seen), 'ubus call network.interface.mopri79e down')

		argv_seen = nil
		result = fibers.perform(provider:set_interface_state_op({ interface = 'modem_primary', state = 'restart' }))
		eq(result.ok, false)
		eq(argv_seen, nil, 'only up and down are accepted')
		result = fibers.perform(provider:set_interface_state_op({ interface = 'modem_secondary', state = 'up' }))
		eq(result.ok, false)
		eq(argv_seen, nil, 'unknown interface must not run a command')
		provider:terminate('test complete')
	end)
end

-- Runs a restart with mwan3's state files given by `states` (changed by `step`
-- after each check). Returns the repair commands run and the provider's log.
local function restart_with_mwan3_states(states, opts)
	opts = opts or {}
	local repairs, logs = {}, {}
	local logger = {}
	for _, level in ipairs({ 'debug', 'info', 'warn', 'error' }) do
		logger[level] = function(_, payload)
			logs[#logs + 1] = { level = level, what = payload.what, outcome = payload.outcome }
		end
	end
	run_virtual_fibers.run_auto(function()
		local provider = ok(provider_loader.new({
			provider = 'openwrt',
			allow_fake_uci = true,
			mwan3_guard_interval_s = 0.01,
			mwan3_guard_checks = opts.checks or 6,
			mwan3_hotplug_guard = opts.guard,
		}, { logger = logger }))
		local ifups = 0
		provider.shaper_run_cmd = function(argv)
			eq(argv_s(argv), 'ifup mopri79e')
			ifups = ifups + 1
			return true, nil
		end
		local reads = 0
		provider.mwan3_guard_read = function(path)
			if path:find('/mwan3track/', 1, true) then
				reads = reads + 1
				if opts.step then opts.step(states, reads) end
				return states.tracker and (states.tracker .. '\n') or nil
			end
			return states.hotplug and (states.hotplug .. '\n') or nil
		end
		provider.mwan3_guard_device = function(_, name)
			eq(name, 'mopri79e')
			return 'wwan0'
		end
		provider.mwan3_guard_run = function(argv)
			repairs[#repairs + 1] = argv
			if opts.restarts_during_run and #repairs == 1 then
				ok(provider._mwan3_guards.mopri79e.repairing, 'marked as repairing')
				eq(fibers.perform(provider:restart_interface_op({ interface = 'modem_primary' })).ok, true)
			end
			if opts.on_run then return opts.on_run(states, argv) end
			states.hotplug = 'online'
			return 0, nil
		end
		provider._last_name_ctx = ok(names.allocate({
			interfaces = { modem_primary = { kind = 'direct', role = 'wan', endpoint = { ifname = 'wwan0' } } },
			wan = { members = { modem_primary = { interface = 'modem_primary' } } },
		}))
		for i = 1, opts.restarts or 1 do
			local result = fibers.perform(provider:restart_interface_op({ interface = 'modem_primary' }))
			eq(result.ok, true, 'restart result does not wait for the mwan3 check')
			eq(ifups, i)
		end
		fibers.perform(require('fibers.sleep').sleep_op(0.2))
		eq(next(provider._mwan3_guards or {}), nil, 'finished checks release their token')
		provider:terminate('test complete')
	end)
	return repairs, logs
end

local function logged(logs, what)
	for i = 1, #logs do if logs[i].what == what then return logs[i] end end
	return nil
end

function tests.test_restart_interface_resends_connected_when_mwan3_hotplug_state_is_stale()
	-- A stale `disconnected` handler finished last: tracker online, hotplug offline.
	local repairs, logs = restart_with_mwan3_states({ tracker = 'online', hotplug = 'offline' })
	eq(#repairs, 1, 'one repair expected')
	eq(table.concat(repairs[1], ' ', 1, 2), 'sh -c')
	eq(table.concat(repairs[1], ' ', 4), 'mwan3-hotplug-repair mopri79e wwan0 /var/run/mwan3track /var/run/mwan3'
		.. ' /etc/hotplug.d/iface/15-mwan3 /lib/functions.sh /var/lock/procd_mwan3.lock')
	eq(ok(logged(logs, 'mwan3_hotplug_state_repaired')).level, 'warn')

	-- No hotplug state file at all also reads as offline in mwan3.
	repairs = restart_with_mwan3_states({ tracker = 'online' })
	eq(#repairs, 1, 'missing hotplug state is offline')

	-- A second restart supersedes the first one's check: still one repair.
	repairs = restart_with_mwan3_states({ tracker = 'online', hotplug = 'offline' }, { restarts = 2 })
	eq(#repairs, 1, 'one repair after back-to-back restarts')
end

function tests.test_restart_interface_repairs_again_after_a_late_stale_event()
	-- A delayed stale `disconnected` handler runs after the first repair.
	local repaired_at
	local repairs = restart_with_mwan3_states({ tracker = 'online', hotplug = 'offline' }, {
		step = function(states, reads)
			if repaired_at and reads == repaired_at + 1 then states.hotplug = 'offline' end
		end,
		on_run = function(states)
			states.hotplug = 'online'
			repaired_at = repaired_at or 2
			return 0, nil
		end,
	})
	eq(#repairs, 2, 'the check keeps watching after a repair')

	-- A state that never settles: stop after a few attempts (12 checks would
	-- otherwise allow 6).
	repairs = restart_with_mwan3_states({ tracker = 'online', hotplug = 'offline' }, {
		checks = 12,
		on_run = function() return 0, nil end,
	})
	eq(#repairs, 3, 'repairs are capped')
end

function tests.test_restart_interface_repair_yields_to_a_disconnect_seen_under_the_lock()
	-- The uplink really goes down between the check and the repair: the locked
	-- re-check sees the tracker offline and sends nothing (exit 10).
	local repairs, logs = restart_with_mwan3_states({ tracker = 'online', hotplug = 'offline' }, {
		on_run = function(states)
			states.tracker = 'offline'
			return 10, nil
		end,
	})
	eq(#repairs, 1, 'no further attempts')
	eq(logged(logs, 'mwan3_hotplug_state_repaired'), nil)
	local entry = ok(logged(logs, 'mwan3_hotplug_state_not_repaired'))
	eq(entry.level, 'info')
	eq(entry.outcome, 'tracker went offline')
end

function tests.test_restart_interface_leaves_consistent_mwan3_state_alone()
	eq(#restart_with_mwan3_states({ tracker = 'online', hotplug = 'online' }), 0, 'both online')
	eq(#restart_with_mwan3_states({ tracker = 'offline', hotplug = 'offline' }), 0, 'both offline')
	eq(#restart_with_mwan3_states({ tracker = 'connecting', hotplug = 'offline' }), 0, 'tracker not yet online')

	-- A mismatch seen on one check only is an event still in flight.
	local repairs = restart_with_mwan3_states({ tracker = 'online', hotplug = 'offline' }, {
		step = function(states, reads) if reads >= 2 then states.hotplug = 'online' end end,
	})
	eq(#repairs, 0, 'a mismatch that clears by the next check is left alone')

	repairs = restart_with_mwan3_states({ tracker = 'online', hotplug = 'offline' }, { guard = false })
	eq(#repairs, 0, 'check disabled by config')
end

-- Runs the real repair script against temporary mwan3 state files and a fake
-- mwan3 handler that records what it was given.
function tests.test_mwan3_repair_script_rechecks_under_the_lock()
	local t = openwrt_provider._test
	local dir = os.tmpname()
	os.remove(dir)
	assert(os.execute('mkdir -p ' .. dir .. '/track/mopri79e ' .. dir .. '/status/iface_state') == 0)
	local function write(path, text)
		local f = assert(io.open(dir .. '/' .. path, 'w'))
		f:write(text)
		f:close()
	end
	local function read(path)
		local f = io.open(dir .. '/' .. path, 'r')
		if not f then return nil end
		local text = f:read('*a')
		f:close()
		return text
	end
	write('functions.sh', 'FUNCTIONS_LOADED=1\n')
	-- Sourced like a hotplug.d hook. Records its env, and whether the repair
	-- still holds the lock while it runs.
	write('handler', table.concat({
		'echo "$HOTPLUG_TYPE $ACTION $INTERFACE $DEVICE $FUNCTIONS_LOADED $PATH" > "' .. dir .. '/called"',
		-- mwan3's handler takes the lock with procd_lock: `flock -n 1000` on the inherited fd.
		'( flock -n 1000 && echo reentrant || echo blocked ) >> "' .. dir .. '/called"',
		'( flock -n 9 && echo free || echo held ) 9>"' .. dir .. '/lock" >> "' .. dir .. '/called"',
		'',
	}, '\n'))
	local cfg = {
		mwan3track_status_dir = dir .. '/track',
		mwan3_status_dir = dir .. '/status',
		mwan3_hotplug_handler = dir .. '/handler',
		mwan3_functions = dir .. '/functions.sh',
		mwan3_lock = dir .. '/lock',
		-- dash, a common /bin/sh on dev hosts, can't redirect fd 1000.
		mwan3_repair_shell = 'bash',
	}
	fibers.run(function()
		local argv = t.mwan3_repair_argv(cfg, 'mopri79e', 'wwan0')

		write('track/mopri79e/STATUS', 'offline\n')
		write('status/iface_state/mopri79e', 'offline\n')
		eq(t.run_for_exit_code(argv), 10, 'tracker offline')
		eq(read('called'), nil, 'no hotplug event when the tracker is offline')

		write('track/mopri79e/STATUS', 'online\n')
		write('status/iface_state/mopri79e', 'online\n')
		eq(t.run_for_exit_code(argv), 11, 'hotplug state already online')
		eq(read('called'), nil, 'no hotplug event when already consistent')

		write('status/iface_state/mopri79e', 'offline\n')
		eq(t.run_for_exit_code(argv), 0, 'stale state repaired')
		eq(read('called'), 'iface connected mopri79e wwan0 1 /usr/sbin:/usr/bin:/sbin:/bin\nreentrant\nheld\n')
		os.remove(dir .. '/called')

		-- A disconnect handler holds the lock when the repair starts, and the
		-- tracker goes offline before it lets go: the repair waits, then sees it.
		write('status/iface_state/mopri79e', 'offline\n')
		assert(os.execute('bash -c \'exec 9>"' .. dir .. '/lock"; flock 9; touch "' .. dir .. '/holding"; sleep 0.3;'
			.. ' echo offline > "' .. dir .. '/track/mopri79e/STATUS"\' &') == 0)
		local deadline = fibers.now() + 2
		while not read('holding') and fibers.now() < deadline do fibers.perform(require('fibers.sleep').sleep_op(0.01)) end
		ok(read('holding'), 'competing handler took the lock')
		eq(t.run_for_exit_code(argv), 10, 'repair saw the disconnect made under the lock')
		eq(read('called'), nil, 'no connected event after a disconnect')
	end)
	os.execute('rm -rf ' .. dir)
end

-- A hook started by the repair must not outlive it: it would keep the mwan3 lock.
function tests.test_mwan3_repair_command_stops_its_descendants()
	local t = openwrt_provider._test
	local dir = os.tmpname()
	os.remove(dir)
	assert(os.execute('mkdir -p ' .. dir) == 0)
	local function alive(pidfile)
		local f = io.open(pidfile, 'r')
		if not f then return nil end
		local pid = f:read('*l')
		f:close()
		return os.execute('kill -0 ' .. pid .. ' 2>/dev/null') == 0
	end
	-- The script exits on TERM, but its descendant ignores TERM, as a stuck hook
	-- might: exec's shutdown then sees the direct child exit and stops there.
	local function argv(name)
		return { 'bash', '-c', '(trap "" TERM; exec sleep 30) & echo $! > "' .. dir .. '/' .. name .. '"; wait' }
	end
	fibers.run(function()
		local sleep = require 'fibers.sleep'
		-- Timeout.
		local code, err = t.run_for_exit_code(argv('timeout.pid'), 0.3)
		eq(code, nil)
		contains(err, 'timed out')
		fibers.perform(sleep.sleep_op(0.1))
		eq(alive(dir .. '/timeout.pid'), false, 'descendant stopped after a timeout')

		-- Cancellation of the scope running it.
		local st = fibers.perform(fibers.run_scope_op(function(scope)
			scope:spawn(function()
				fibers.perform(sleep.sleep_op(0.3))
				scope:cancel('test cancel')
			end)
			t.run_for_exit_code(argv('cancel.pid'), 30)
		end))
		eq(st, 'cancelled')
		fibers.perform(sleep.sleep_op(0.1))
		eq(alive(dir .. '/cancel.pid'), false, 'descendant stopped after cancellation')
	end)
	os.execute('rm -rf ' .. dir)
end

function tests.test_mwan3_repair_does_not_start_without_process_group_cleanup()
	local t = openwrt_provider._test
	local saved = package.loaded['posix.signal']
	package.loaded['posix.signal'] = {}  -- no kill()
	local code, err
	fibers.run(function()
		code, err = t.run_for_exit_code({ 'sh', '-c', 'exit 0' }, 5)
	end)
	package.loaded['posix.signal'] = saved
	eq(code, nil)
	contains(err, 'posix.signal unavailable')
end

function tests.test_terminate_stops_a_superseded_repair()
	local finished, cancelled = 0, 0
	run_virtual_fibers.run_auto(function()
		local sleep = require 'fibers.sleep'
		local provider = ok(provider_loader.new({
			provider = 'openwrt', allow_fake_uci = true, mwan3_guard_interval_s = 0.01, mwan3_guard_checks = 6,
		}, {}))
		provider.shaper_run_cmd = function() return true, nil end
		provider.mwan3_guard_read = function(path)
			return path:find('/mwan3track/', 1, true) and 'online\n' or 'offline\n'
		end
		provider.mwan3_guard_device = function() return 'wwan0' end
		local runs = 0
		provider.mwan3_guard_run = function()
			runs = runs + 1
			local first = runs == 1
			if first then
				-- A newer restart arrives mid-repair, then the provider goes away.
				eq(fibers.perform(provider:restart_interface_op({ interface = 'modem_primary' })).ok, true)
				provider:terminate('test terminate')
			end
			local ok_sleep = pcall(fibers.perform, sleep.sleep_op(0.5))
			if not ok_sleep then cancelled = cancelled + 1; error('cancelled', 0) end
			finished = finished + 1
			return 0, nil
		end
		provider._last_name_ctx = ok(names.allocate({
			interfaces = { modem_primary = { kind = 'direct', role = 'wan', endpoint = { ifname = 'wwan0' } } },
			wan = { members = { modem_primary = { interface = 'modem_primary' } } },
		}))
		eq(fibers.perform(provider:restart_interface_op({ interface = 'modem_primary' })).ok, true)
		fibers.perform(sleep.sleep_op(0.3))
		eq(runs, 1, 'no repair after terminate')
		eq(next(provider._mwan3_checks), nil, 'no live checks after terminate')
	end)
	eq(finished, 0, 'the superseded repair was stopped by terminate')
end

function tests.test_restart_during_a_repair_lets_the_repair_finish()
	local finished = 0
	local repairs = restart_with_mwan3_states({ tracker = 'online', hotplug = 'offline' }, {
		restarts_during_run = true,
		on_run = function(states)
			fibers.perform(require('fibers.sleep').sleep_op(0.05))
			finished = finished + 1
			states.hotplug = 'online'
			return 0, nil
		end,
	})
	-- The newer check may repair too (on a box the lock serialises them and the
	-- second sees exit 11), but no repair is cut off part way.
	ok(#repairs >= 1)
	eq(finished, #repairs, 'every repair ran to the end')
end


function tests.test_segment_trunk_realises_segments_without_cfg_net_interfaces()
	fibers.run(function()
		local provider = ok(provider_loader.new({
			provider = 'openwrt',
			allow_fake_uci = true,
			platform = { segment_trunk = { ifname = 'eth0', protected = true } },
		}, {}))
		local plan = fibers.perform(provider:plan_op({ intent = {
			schema = 'devicecode.net.intent/1',
			rev = 1,
			segments = {
				mgmt = { kind = 'system', protected = true, vlan = { id = 10 }, addressing = { ipv4 = { mode = 'static', cidr = '192.168.8.1/24' } } },
				guest = { kind = 'guest', vlan = { id = 101 }, addressing = { ipv4 = { mode = 'static', cidr = '192.168.101.1/24' } } },
			},
			interfaces = {},
			firewall = { zones = { mgmt = {}, guest = {} }, policies = {} },
			routing = {}, dns = {}, dhcp = {}, wan = {}, vpn = {}, diagnostics = {},
		} }))
		eq(plan.ok, true)
		ok(plan.plan.packages.network.sections >= 5, 'segment trunk should create globals plus interface/device sections')
		provider:terminate('test complete')
	end)
end


local function read_project_file(rel)
	local candidates = { rel, '../' .. rel }
	for i = 1, #candidates do
		local f = io.open(candidates[i], 'rb')
		if f then local data = f:read('*a'); f:close(); return data end
	end
	return nil, 'unable to read ' .. rel
end

function tests.test_bigbox_clean_config_plans_dns_rules_routes_and_segment_shaping()
	fibers.run(function()
		local cjson = require 'cjson.safe'
		local cfg_mod = require 'services.net.config'
		local text = ok(read_project_file('src/configs/bigbox-v1-cm-2.json'))
		local doc = ok(cjson.decode(text), 'bigbox config must decode')
		local intent = ok(cfg_mod.normalise(doc.net, { generation = 1 }))
		local shaper_cmds = {}
		local provider = ok(provider_loader.new({
			provider = 'openwrt',
			allow_fake_uci = true,
			platform = { segment_trunk = { ifname = 'eth0' } },
			shaper_run_cmd = function(argv) shaper_cmds[#shaper_cmds + 1] = table.concat(argv, ' '); return true, nil end,
			shaper_run_restore = function(_) return true, nil, '' end,
		}, {}))
		local plan = fibers.perform(provider:plan_op({ intent = intent }))
		eq(plan.ok, true)
		ok(plan.plan.packages.dhcp.changes > 0, 'dns/dhcp changes expected')
		ok(plan.plan.packages.firewall.changes > 0, 'firewall changes expected')
		ok(plan.plan.packages.network.changes > 0, 'network changes expected')
		local result = fibers.perform(provider:apply_op({ intent = intent }))
		eq(result.ok, true)
		ok(result.shaping and result.shaping.ok == true, 'segment shaping should be applied')
		ok(result.shaping.links and result.shaping.links.jan, 'jan shaping link should be reported')
		eq(result.shaping.links.jan.iface, 'br-jan', 'jan shaping should target the bridge data device')
		ok(#shaper_cmds > 0, 'segment shaping should emit tc commands')
		provider:terminate('test complete')
	end)
end



function tests.test_bigbox_starlink_admin_route_is_explicit_host_route()
	fibers.run(function()
		local cjson = require 'cjson.safe'
		local cfg_mod = require 'services.net.config'
		local text = ok(read_project_file('src/configs/bigbox-v1-cm-2.json'))
		local doc = ok(cjson.decode(text), 'bigbox config must decode')
		local intent = ok(cfg_mod.normalise(doc.net, { generation = 1 }))
		local provider = ok(provider_loader.new({
			provider = 'openwrt',
			allow_fake_uci = true,
			platform = { segment_trunk = { ifname = 'eth0' } },
		}, {}))
		local plan = fibers.perform(provider:plan_op({ intent = intent }))
		eq(plan.ok, true)
		local route = {}
		for _, ch in ipairs(plan.plan and plan.plan.raw_changes and plan.plan.raw_changes.network or {}) do
			if ch.config == 'network' and ch.section == 'route_starlink_admin' then route[ch.option] = tostring(ch.value) end
		end
		eq(route.interface, 'wan', 'Starlink route interface')
		eq(route.target, '192.168.100.1', 'Starlink route target')
		eq(route.netmask, '255.255.255.255', 'Starlink host route netmask')
		provider:terminate('test complete')
	end)
end

function tests.test_mwan3_builder_uses_distinct_section_names_for_same_interface_and_member_ids()
	local names = require 'services.hal.backends.network.providers.openwrt.names'
	local mwan3 = require 'services.hal.backends.network.providers.openwrt.mwan3'
	local intent_doc = {
		wan = {
			enabled = true,
			health = { track_ip = { '1.1.1.1' } },
			members = {
				wan = { interface = 'wan', mwan_metric = 1, weight = 1 },
				modem_primary = { interface = 'modem_primary', mwan_metric = 1, weight = 1 },
				modem_secondary = { interface = 'modem_secondary', mwan_metric = 1, weight = 1 },
			},
		},
	}
	local ctx = ok(names.allocate(intent_doc))
	local changes = ok(mwan3.build_changes(intent_doc, ctx))
	local sections = {}
	local policy = ctx:mwan_policy('balanced')
	local use_members = {}
	for _, ch in ipairs(changes) do
		if ch.op == 'set' and ch.config == 'mwan3' and ch.value == nil then
			if sections[ch.section] then fail('duplicate mwan3 section name generated: ' .. tostring(ch.section)) end
			sections[ch.section] = ch.option
		elseif ch.config == 'mwan3' and ch.section == policy and ch.option == 'use_member' then
			if ch.op == 'delete' then fail('full mwan3 package replacement should not delete use_member before it exists') end
			if ch.op == 'add_list' then use_members[tostring(ch.value)] = (use_members[tostring(ch.value)] or 0) + 1 end
		end
	end
	ok(sections[ctx:mwan_iface('wan')], 'wan interface section expected')
	ok(sections[ctx:mwan_member('wan')], 'wan member section expected')
	eq(ctx:mwan_iface('wan') == ctx:mwan_member('wan'), false, 'interface/member names must differ')
	for _, mid in ipairs({ 'wan', 'modem_primary', 'modem_secondary' }) do
		eq(use_members[ctx:mwan_member(mid)], 1, 'use_member should contain each intended member exactly once')
	end

	local weight_changes = ok(mwan3.build_weight_only_changes({ members = {
		{ id = 'wan', interface = 'wan', metric = 2, weight = 70 },
		{ id = 'modem_primary', interface = 'modem_primary', metric = 1, weight = 30 },
	} }, ctx))
	local seen = {}
	for _, ch in ipairs(weight_changes) do
		eq(ch.config, 'mwan3')
		eq(ch.op, 'set')
		ok(ch.option == 'weight' or ch.option == 'metric', 'weight-only persistence must only set member weight/metric')
		ok(ch.section == ctx:mwan_member('wan') or ch.section == ctx:mwan_member('modem_primary'), 'weight-only persistence must target member sections')
		seen[ch.section .. '.' .. ch.option] = ch.value
	end
	eq(seen[ctx:mwan_member('wan') .. '.weight'], 70)
	eq(seen[ctx:mwan_member('wan') .. '.metric'], 2)
	eq(seen[ctx:mwan_member('modem_primary') .. '.weight'], 30)
	eq(seen[ctx:mwan_member('modem_primary') .. '.metric'], 1)

	fibers.run(function()
		local op = require 'fibers.op'
		local submitted
		local mgr = {
			submit_op = function(_, record)
				submitted = record
				return op.always(true, nil, true)
			end,
		}
		local ok_persist, err, admitted = fibers.perform(mwan3.persist_weights_op(mgr, { members = {
			{ id = 'wan', interface = 'wan', metric = 3, weight = 44 },
		} }, ctx))
		eq(ok_persist, true, tostring(err))
		eq(admitted, true)
		eq(submitted.config, 'mwan3')
		eq(#submitted.restart_cmds, 0, 'weight persistence must not restart mwan3')
		for _, ch in ipairs(submitted.changes or {}) do
			eq(ch.op, 'set')
			ok(ch.option == 'weight' or ch.option == 'metric', 'persist_weights_op must only set weight/metric')
		end
	end)
end


local function find_change(changes, fields)
	for _, ch in ipairs(changes or {}) do
		local ok = true
		for k, v in pairs(fields or {}) do
			if ch[k] ~= v then ok = false; break end
		end
		if ok then return ch end
	end
	return nil
end

function tests.test_cellular_wan_interface_renders_with_autostart_off()
	fibers.run(function()
		local modem_intent = {
			rev = 1,
			generation = 1,
			segments = {},
			interfaces = {
				modem_primary = {
					kind = 'direct', role = 'wan', enabled = true, autostart = false,
					endpoint = { ifname = 'wwan0' },
					addressing = { ipv4 = { mode = 'dhcp', peerdns = false, metric = 12 } },
					firewall = { zone = 'wan' }, dhcp = { enabled = false },
				},
			},
			firewall = { zones = { wan = { masq = true } }, policies = {}, rules = {} },
			routing = {}, dns = {}, dhcp = {}, vpn = {}, diagnostics = {},
			wan = { enabled = true, members = { modem_primary = { interface = 'modem_primary', mwan_metric = 1, weight = 1 } } },
		}
		local provider = ok(provider_loader.new({ provider = 'openwrt', allow_fake_uci = true }, {}))
		local plan = fibers.perform(provider:plan_op({ intent = modem_intent }))
		eq(plan.ok, true)
		local changes = plan.plan and plan.plan.raw_changes and plan.plan.raw_changes.network or {}
		ok(find_change(changes, { section = 'mopri79e', option = 'auto', value = '0' }), 'netifd must not start it')
		ok(find_change(changes, { section = 'mopri79e', option = 'disabled', value = '0' }), 'ifup must still work')
		provider:terminate('test complete')
	end)
end

function tests.test_bigbox_net_intent_still_renders_openwrt_segment_trunk_independent_of_wired_assembly()
	fibers.run(function()
		local intent, ierr = net_config.normalise({
			schema = net_config.SCHEMA,
			version = 1,
			segments = {
				adm = { kind = 'system', protected = true, vlan = { id = 8 }, addressing = { ipv4 = { mode = 'static', cidr = '172.28.8.1/24' } }, firewall = { zone = 'lan' } },
				jan = { kind = 'user', vlan = { id = 32 }, addressing = { ipv4 = { mode = 'static', cidr = '172.28.32.1/24' } }, firewall = { zone = 'lan_rst' } },
				int = { kind = 'system', protected = true, vlan = { id = 100 }, addressing = { ipv4 = { mode = 'static', cidr = '172.28.100.1/24' } }, firewall = { zone = 'lan' } },
				wan = { kind = 'wan', vlan = { id = 4 }, addressing = { ipv4 = { mode = 'dhcp', peerdns = false } }, firewall = { zone = 'wan' } },
			},
			interfaces = {},
			dns = {}, dhcp = {}, firewall = { zones = { lan = {}, lan_rst = {}, wan = { masq = true } }, policies = {}, rules = {} },
			routing = { routes = { starlink_admin = { kind = 'host', target = '192.168.100.1', interface = 'wan' } } },
			wan = { enabled = true, members = { wan = { interface = 'wan', weight = 1, mwan_metric = 1 } } },
			vpn = {}, diagnostics = {},
		}, { rev = 1 })
		ok(intent, ierr)
		local provider = ok(provider_loader.new({
			provider = 'openwrt',
			allow_fake_uci = true,
			platform = { segment_trunk = { ifname = 'eth0', protected = true } },
		}, {}))
		local plan = fibers.perform(provider:plan_op({ intent = intent }))
		eq(plan.ok, true)
		local changes = plan.plan and plan.plan.raw_changes and plan.plan.raw_changes.network or {}

		for _, rec in ipairs({
			{ id = 'adm', vid = 8, vlan = 'vl-adm', bridge = 'br-adm', proto = 'static', ipaddr = '172.28.8.1' },
			{ id = 'jan', vid = 32, vlan = 'vl-jan', bridge = 'br-jan', proto = 'static', ipaddr = '172.28.32.1' },
			{ id = 'int', vid = 100, vlan = 'vl-int', bridge = 'br-int', proto = 'static', ipaddr = '172.28.100.1' },
		}) do
			local vlan_sec = 'dev_vlan_' .. rec.id
			local bridge_sec = 'dev_bridge_' .. rec.id
			ok(find_change(changes, { section = vlan_sec, option = 'ifname', value = 'eth0' }), rec.id .. ' VLAN should use eth0 trunk')
			ok(find_change(changes, { section = vlan_sec, option = 'vid', value = rec.vid }), rec.id .. ' VLAN id should render')
			ok(find_change(changes, { section = vlan_sec, option = 'name', value = rec.vlan }), rec.id .. ' VLAN device should render')
			ok(find_change(changes, { section = bridge_sec, option = 'name', value = rec.bridge }), rec.id .. ' bridge should render')
			ok(find_change(changes, { section = rec.id, option = 'device', value = rec.bridge }), rec.id .. ' interface should use bridge')
			ok(find_change(changes, { section = rec.id, option = 'proto', value = rec.proto }), rec.id .. ' proto should render')
			ok(find_change(changes, { section = rec.id, option = 'ipaddr', value = rec.ipaddr }), rec.id .. ' IP address should render')
		end

		ok(find_change(changes, { section = 'dev_vlan_wan', option = 'ifname', value = 'eth0' }), 'wan VLAN should use eth0 trunk')
		ok(find_change(changes, { section = 'dev_vlan_wan', option = 'vid', value = 4 }), 'wan VLAN id should render')
		ok(find_change(changes, { section = 'wan', option = 'device', value = 'vl-wan' }), 'wan interface should use WAN VLAN device')
		ok(find_change(changes, { section = 'wan', option = 'proto', value = 'dhcp' }), 'wan interface should remain DHCP')
		ok(find_change(changes, { section = 'wan', option = 'peerdns', value = '0' }), 'wan peerdns false should render')
		ok(find_change(changes, { section = 'route_starlink_admin', option = 'interface', value = 'wan' }), 'Starlink route should remain on semantic wan interface')
		ok(find_change(changes, { section = 'route_starlink_admin', option = 'target', value = '192.168.100.1' }), 'Starlink route target should render')
		provider:terminate('test complete')
	end)
end

function tests.test_segment_shaping_compiles_budgeted_peak_layout()
	fibers.run(function()
		local batch_text = {}
		local segment_intent = {
			schema = 'devicecode.net.intent/1', rev = 1,
			segments = {
				bpagg = { kind = 'user', vlan = { id = 232 }, addressing = { ipv4 = { mode = 'static', cidr = '172.28.32.1/30' } }, shaping = { download = { limit = '40mbit' }, upload = { limit = '10mbit' }, host_default = { mode = 'budgeted_peak', download = { sustained_rate = '2mbit', peak_rate = '8mbit', burst_budget = '500k' }, upload = { sustained_rate = '1500kbit', peak_rate = '6mbit', burst_budget = '225k' } } } },
			},
			interfaces = {}, dns = {}, dhcp = {}, firewall = { zones = {}, policies = {}, rules = {} }, routing = {}, wan = {}, vpn = {}, diagnostics = {},
		}
		local provider = ok(provider_loader.new({
			provider = 'openwrt', allow_fake_uci = true, platform = { segment_trunk = { ifname = 'eth0' } },
			shaper_run_cmd = function(argv)
				if argv[1] == 'tc' and argv[2] == '-batch' and type(argv[3]) == 'string' then
					local f = io.open(argv[3], 'rb')
					if f then batch_text[#batch_text + 1] = f:read('*a') or ''; f:close() end
				end
				return true, '', nil
			end,
		}, {}))
		local result = fibers.perform(provider:apply_op({ intent = segment_intent }))
		eq(result.ok, true)
		eq(result.shaping.links.bpagg.iface, 'br-bpagg')
		local all = table.concat(batch_text, '\n')
		contains(all, 'qdisc add dev br-bpagg root handle 1: htb default 1', 'aggregate budgeted_peak should keep unmatched root traffic on root default class')
		contains(all, 'class replace dev br-bpagg parent 20: classid 20:1002 htb rate 2mbit burst 500k ceil 8mbit\n',
			'download host should enforce both buckets without borrowing')
		contains(all, 'class replace dev ifb_br_bpagg parent 20: classid 20:1002 htb rate 1500kbit burst 225k ceil 6mbit\n',
			'upload host should enforce both buckets without borrowing')
		contains(all, 'qdisc add dev br-bpagg parent 20:1002 fq_codel', 'fq_codel should attach directly to the host')
		eq(all:find('handle 1002:', 1, true), nil, 'host should not own a peak HTB qdisc')
		eq(all:find('classid 1002:1', 1, true), nil, 'host should not need a peak class')
		contains(all, 'filter add dev br-bpagg parent 20: protocol ip prio 99 handle 1: u32 divisor 256', 'aggregate budgeted_peak should classify hosts under the segment aggregate qdisc')
		contains(all, 'qdisc add dev br-bpagg parent 1:20 handle 20: htb default 100', 'aggregate budgeted_peak should install an inner HTB under the segment aggregate')
		provider:terminate('test complete')
	end)
end


function tests.test_segment_shaping_without_aggregate_keeps_hosts_parentless()
	fibers.run(function()
		local batch_text = {}
		local segment_intent = {
			schema = 'devicecode.net.intent/1', rev = 1,
			segments = {
				inlinebp = {
					kind = 'user', vlan = { id = 233 }, addressing = { ipv4 = { mode = 'static', cidr = '172.28.32.1/30' } },
					shaping = {
						host_default = {
							mode = 'budgeted_peak',
							download = { sustained_rate = '2mbit', peak_rate = '8mbit', burst_budget = '500k' },
							upload = { sustained_rate = '1500kbit', peak_rate = '6mbit', burst_budget = '225k' },
						},
					},
				},
			},
			interfaces = {}, dns = {}, dhcp = {}, firewall = { zones = {}, policies = {}, rules = {} }, routing = {}, wan = {}, vpn = {}, diagnostics = {},
			}
		local provider = ok(provider_loader.new({
			provider = 'openwrt', allow_fake_uci = true, platform = { segment_trunk = { ifname = 'eth0' } },
			shaper_run_cmd = function(argv)
				if argv[1] == 'tc' and argv[2] == '-batch' and type(argv[3]) == 'string' then
					local f = io.open(argv[3], 'rb')
					if f then batch_text[#batch_text + 1] = f:read('*a') or ''; f:close() end
				end
				return true, '', nil
			end,
		}, {}))
		local result = fibers.perform(provider:apply_op({ intent = segment_intent }))
		eq(result.ok, true)
		eq(result.shaping.links.inlinebp.iface, 'br-inlinebp')
		local all = table.concat(batch_text, '\n')
		contains(all, 'class replace dev br-inlinebp parent 1: classid 1:1002 htb rate 2mbit burst 500k ceil 8mbit\n',
			'download host should attach directly to the root qdisc')
		contains(all, 'class replace dev ifb_br_inlinebp parent 1: classid 1:1002 htb rate 1500kbit burst 225k ceil 6mbit\n',
			'upload host should attach directly to the root qdisc')
		contains(all, 'qdisc add dev br-inlinebp parent 1:1002 fq_codel', 'fq_codel should attach directly to the host')
		eq(all:find('handle 20: htb', 1, true), nil, 'no segment aggregate qdisc should be installed')
		eq(all:find('handle 1002:', 1, true), nil, 'no per-host peak qdisc should be installed')
		provider:terminate('test complete')
	end)
end

local function capture_normalised_segment_shaping(id, shaping)
	local output
	fibers.run(function()
		local batches = {}
		local apply_intent = ok(net_config.normalise({
			schema = 'devicecode.config/net/1',
			segments = {
				[id] = {
					kind = 'user', vlan = { id = 234 },
					addressing = { ipv4 = { mode = 'static', cidr = '172.28.32.1/30' } }, shaping = shaping,
				},
			},
		}))
		local provider = ok(provider_loader.new({
			provider = 'openwrt', allow_fake_uci = true, platform = { segment_trunk = { ifname = 'eth0' } },
			run_cmd = function() return true, '', nil end,
			shaper_run_cmd = function(argv)
				if argv[1] == 'tc' and argv[2] == '-batch' then
					local f = ok(io.open(argv[3], 'rb'))
					batches[#batches + 1] = f:read('*a')
					f:close()
				end
				return true, '', nil
			end,
		}, {}))
		local result = fibers.perform(provider:apply_op({ intent = apply_intent }))
		eq(result.ok, true, result.err)
		provider:terminate('test complete')
		output = table.concat(batches, '\n')
	end)
	return output
end

local function host_shaping(fq)
	return {
		host_default = {
			mode = 'budgeted_peak',
			download = { sustained_rate = '2mbit', peak_rate = '8mbit', burst_budget = '500k' },
			upload = { sustained_rate = '1500kbit', peak_rate = '6mbit', burst_budget = '225k' },
			fq_codel = fq,
		},
	}
end

function tests.test_segment_shaping_preserves_normalised_host_fq_codel()
	local all = capture_normalised_segment_shaping('fqhost', host_shaping({
		flows = 32, limit = 1000, memory_limit = '256Kb', ecn = false,
	}))
	local count = 0
	for line in all:gmatch('[^\n]+') do
		if line:find('fq_codel', 1, true) then
			contains(line, 'fq_codel limit 1000 flows 32', 'every host and direction should use the requested small queues')
			contains(line, 'memory_limit 256Kb', 'memory cap should survive normalisation')
			contains(line, 'noecn', 'false options should survive precedence resolution')
			count = count + 1
		end
	end
	eq(count, 4, 'two hosts should have one fq_codel leaf in each direction')
end

function tests.test_segment_fq_codel_overrides_host_options_and_retains_other_defaults()
	local shaping = host_shaping({ flows = 32, memory_limit = '256Kb', ecn = true })
	shaping.fq_codel = { flows = 64, ecn = false }
	local all = capture_normalised_segment_shaping('fqsegment', shaping)
	contains(all, 'fq_codel limit 10240 flows 64',
		'segment options should override host options and inherit queue defaults')
	contains(all, 'target 5ms interval 100ms memory_limit 256Kb noecn',
		'unspecified host settings and defaults should survive segment overrides')
end

function tests.test_segment_shaping_uses_explicit_fq_codel_defaults_when_options_are_omitted()
	local all = capture_normalised_segment_shaping('fqdefault', host_shaping())
	contains(all, 'fq_codel limit 10240 flows 1024 target 5ms interval 100ms memory_limit 16Mb',
		'empty normalised tables should inherit backend defaults')
end

function tests.test_wan_member_shaping_renders_router_exemption_marks_and_wan_mark_link()
	fibers.run(function()
		local restores = {}
		local cmds = {}
		local i = intent()
		i.wan.members.wired = {
			interface = 'wan_a', mwan_metric = 1, weight = 1,
			shaping = { download = { limit = '80mbit' }, upload = { limit = '20mbit' } },
		}
		local provider = ok(provider_loader.new({
			provider = 'openwrt', allow_fake_uci = true, platform = { shaping = { marks = { mask = '0x00f00000', control = '0x00100000', client = '0x00200000' } } },
			shaper_run_cmd = function(argv) cmds[#cmds + 1] = table.concat(argv, ' '); return true, '', nil end,
			shaper_run_restore = function(payload) restores[#restores + 1] = payload; return true, nil, '' end,
		}, {}))
		local result = fibers.perform(provider:apply_op({ intent = i }))
		eq(result.ok, true)
		ok(result.shaping.links.backhaul_wired, 'backhaul shaping link should be reported')
		eq(result.shaping.links.backhaul_wired.kind, 'wan_mark')
		eq(#restores, 1, 'one shaping mangle restore expected')
		local r = restores[1]
		contains(r, ':DEVICECODE_SHAPING_OUTPUT', 'router-output chain expected')
		contains(r, ':DEVICECODE_SHAPING_FORWARD', 'forwarded-client chain expected')
		contains(r, '-A DEVICECODE_SHAPING_OUTPUT -o wwan0', 'router traffic should be marked on the WAN device')
		contains(r, 'devicecode-shaping router exempt', 'router exemption comment expected')
		contains(r, 'CONNMARK --save-mark --mask 0x00f00000', 'router/client marks should be saved to conntrack')
		contains(r, '-A DEVICECODE_SHAPING_FORWARD -o wwan0', 'forwarded traffic should be marked client')
		local all_cmds = table.concat(cmds, '\n')
		contains(all_cmds, 'tc class replace dev wwan0 parent 1:1 classid 1:20 htb rate 20mbit ceil 20mbit', 'WAN upload client class should use upload limit')
		contains(all_cmds, 'tc filter add dev wwan0 parent ffff: protocol ip prio 1 u32 match u32 0 0 action ctinfo cpmark 0x00f00000 action mirred egress redirect dev ifb_wwan0', 'WAN download should restore connmark before IFB redirect')
		contains(all_cmds, 'tc class replace dev ifb_wwan0 parent 1:1 classid 1:20 htb rate 80mbit ceil 80mbit', 'WAN download client class should use download limit')
		provider:terminate('test complete')
	end)
end


function tests.test_shaping_mark_namespace_does_not_overlap_mwan_default_mask()
	local marks = require 'services.hal.backends.network.providers.openwrt.shaping_marks'
	local spec, err = marks.validate_marks({ marks = marks.default_marks() }, '0x3f00')
	ok(spec, tostring(err))
	eq(spec.mask, '0x00f00000')
	local bad, berr = marks.validate_marks({ marks = { mask = '0x00003f00', control = '0x00000100', client = '0x00000200' } }, '0x3f00')
	eq(bad, nil)
	contains(tostring(berr), 'overlaps MWAN mask')
end

-- BigBox WAN is strict failover: wan, then modem_primary, then modem_secondary.
-- Speed tests stay off: live weights (applied only after them) would replace
-- mwan3's metric order with a weighted split across every member. HTTPS is not
-- sticky: a sticky entry made while on a modem is checked before the policy and
-- would keep that client on cellular after the WAN recovers.
-- When every uplink looks dead, traffic uses the normal route rather than being refused.
-- Tracking only pings, so a network that blocks pings can look dead when it isn't.
function tests.test_bigbox_configs_fall_back_to_the_normal_route()
	local cjson = require 'cjson.safe'
	local mwan3 = require 'services.hal.backends.network.providers.openwrt.mwan3'
	for _, target in ipairs({ 'bigbox-ss', 'bigbox-v1-cm', 'bigbox-v1-cm-2', 'getbox-v2-beta' }) do
		local doc = ok(cjson.decode(ok(read_project_file('src/configs/' .. target .. '.json'))))
		local net_intent = ok(net_config.normalise(doc.net, { rev = 1 }))
		local ctx = ok(names.allocate(net_intent))
		local changes = ok(mwan3.build_changes(net_intent, ctx))
		ok(find_change(changes, { config = 'mwan3', option = 'last_resort', value = 'default' }),
			target .. ' should render last_resort default')
	end
end

function tests.test_last_resort_can_be_set_in_config()
	local cjson = require 'cjson.safe'
	local mwan3 = require 'services.hal.backends.network.providers.openwrt.mwan3'
	local doc = ok(cjson.decode(ok(read_project_file('src/configs/bigbox-ss.json'))))
	doc.net.data.wan.last_resort = 'unreachable'
	local net_intent = ok(net_config.normalise(doc.net, { rev = 1 }))
	local ctx = ok(names.allocate(net_intent))
	local changes = ok(mwan3.build_changes(net_intent, ctx))
	ok(find_change(changes, { config = 'mwan3', option = 'last_resort', value = 'unreachable' }),
		'a configured last_resort should be rendered')
end

function tests.test_last_resort_rejects_an_unknown_value()
	local cjson = require 'cjson.safe'
	local doc = ok(cjson.decode(ok(read_project_file('src/configs/bigbox-ss.json'))))
	doc.net.data.wan.last_resort = 'somewhere'
	local net_intent, err = net_config.normalise(doc.net, { rev = 1 })
	if net_intent ~= nil then fail('expected an unknown last_resort to be rejected') end
	if not tostring(err):match('last_resort') then fail('expected the error to name last_resort: ' .. tostring(err)) end
end

function tests.test_bigbox_configs_render_strict_wan_modem_failover()
	local cjson = require 'cjson.safe'
	local mwan3 = require 'services.hal.backends.network.providers.openwrt.mwan3'
	local wan_policy = require 'services.net.wan_policy'
	local order = { wan = 1, modem_primary = 2, modem_secondary = 3 }

	for _, target in ipairs({ 'bigbox-v1-cm', 'bigbox-v1-cm-2', 'bigbox-ss' }) do
		local doc = ok(cjson.decode(ok(read_project_file('src/configs/' .. target .. '.json'))), target .. ' must decode')
		local net_intent = ok(net_config.normalise(doc.net, { rev = 1 }))

		-- Speedtests may run on every backhaul, but their results must never feed
		-- live weights: those rewrite mwan3's chain across all members, ignoring
		-- metric, and would load-balance across the failover tiers.
		eq(wan_policy.live_weights_enabled({ wan = net_intent.wan }), false, target .. ' live weights')
		local ctx = ok(names.allocate(net_intent))
		local changes = ok(mwan3.build_changes(net_intent, ctx))
		for mid, metric in pairs(order) do
			eq(net_intent.wan.members[mid].metric, metric, target .. ' ' .. mid .. ' metric')
			ok(find_change(changes, { config = 'mwan3', section = ctx:mwan_member(mid), option = 'metric', value = metric }),
				target .. ' ' .. mid .. ' mwan3 member should render metric ' .. metric)
		end
		for rule_id in pairs(net_intent.wan.rules or {}) do
			ok(not find_change(changes, { config = 'mwan3', section = ctx:mwan_rule(rule_id), option = 'sticky', value = '1' }),
				target .. ' mwan3 rule ' .. rule_id .. ' must not be sticky')
		end
		ok(find_change(changes, { config = 'mwan3', section = ctx:mwan_rule('https'), option = 'sticky', value = '0' }),
			target .. ' https rule should render sticky 0')
	end
end

-- Every BigBox (and Get Box V2) uses v0.9's health check: a ping every 5 s, and a 1 s probe once an uplink
-- starts failing. It saves SIM data, and rides out short drops on single-uplink boxes.
function tests.test_bigbox_targets_render_v09_uplink_health_timing()
	local cjson = require 'cjson.safe'
	local mwan3 = require 'services.hal.backends.network.providers.openwrt.mwan3'
	local want = { interval = 5, down = 3, up = 3, timeout = 2, failure_interval = 1, recovery_interval = 1 }
	for _, target in ipairs({ 'bigbox-ss', 'bigbox-v1-cm', 'bigbox-v1-cm-2', 'getbox-v2-beta' }) do
		local doc = ok(cjson.decode(ok(read_project_file('src/configs/' .. target .. '.json'))))
		local net_intent = ok(net_config.normalise(doc.net, { rev = 1 }))
		local ctx = ok(names.allocate(net_intent))
		local changes = ok(mwan3.build_changes(net_intent, ctx))
		for mid, member in pairs(net_intent.wan.members) do
			local sem = member.interface or mid
			for option, value in pairs(want) do
				ok(find_change(changes, { config = 'mwan3', section = ctx:mwan_iface(sem), option = option, value = value }),
					target .. ' ' .. mid .. ' should render ' .. option .. ' ' .. value)
			end
		end
	end
end

-- A member can override the fast-probe options, as it can the other health options.
function tests.test_member_can_override_fast_probe_intervals()
	local cjson = require 'cjson.safe'
	local mwan3 = require 'services.hal.backends.network.providers.openwrt.mwan3'
	local doc = ok(cjson.decode(ok(read_project_file('src/configs/bigbox-ss.json'))))
	doc.net.data.wan.members.wan.failure_interval = 2
	doc.net.data.wan.members.wan.recovery_interval = 4
	local net_intent = ok(net_config.normalise(doc.net, { rev = 1 }))
	local ctx = ok(names.allocate(net_intent))
	local changes = ok(mwan3.build_changes(net_intent, ctx))
	local wan = ctx:mwan_iface(net_intent.wan.members.wan.interface)
	ok(find_change(changes, { config = 'mwan3', section = wan, option = 'failure_interval', value = 2 }))
	ok(find_change(changes, { config = 'mwan3', section = wan, option = 'recovery_interval', value = 4 }))
	local modem = ctx:mwan_iface(net_intent.wan.members.modem_primary.interface)
	ok(find_change(changes, { config = 'mwan3', section = modem, option = 'failure_interval', value = 1 }))
end

function tests.test_mwan3_interfaces_start_online_unless_configured()
	local mwan3 = require 'services.hal.backends.network.providers.openwrt.mwan3'
	local function initial_states(wan)
		local intent_doc = { wan = wan }
		local ctx = ok(names.allocate(intent_doc))
		local changes = ok(mwan3.build_changes(intent_doc, ctx))
		local out = {}
		for mid in pairs(wan.members) do
			local ch = find_change(changes, { config = 'mwan3', section = ctx:mwan_iface(mid), option = 'initial_state' })
			out[mid] = ch and ch.value
		end
		return out
	end

	local states = initial_states({
		enabled = true,
		health = { track_ip = { '1.1.1.1' } },
		members = {
			wan = { interface = 'wan', mwan_metric = 1 },
			modem_primary = { interface = 'modem_primary', mwan_metric = 2, initial_state = 'offline' },
		},
	})
	eq(states.wan, 'online', 'default initial_state')
	eq(states.modem_primary, 'offline', 'HAL member override kept')

	states = initial_states({
		enabled = true,
		health = { track_ip = { '1.1.1.1' }, initial_state = 'offline' },
		members = { wan = { interface = 'wan', mwan_metric = 1 } },
	})
	eq(states.wan, 'offline', 'health-level override kept')
end


function tests.test_mwan_status_maps_live_policies_back_to_semantic_names()
	local ctx = ok(names.allocate({
		interfaces = { wan = {}, modem_primary = {}, modem_secondary = {} },
		wan = { members = {
			wan = { interface = 'wan' },
			modem_primary = { interface = 'modem_primary' },
			modem_secondary = { interface = 'modem_secondary' },
		} },
	}))
	local wan_if = ctx:mwan_iface('wan')
	local pri_if = ctx:mwan_iface('modem_primary')
	local sec_if = ctx:mwan_iface('modem_secondary')
	local policy = ctx:mwan_policy('balanced')
	ok(pri_if ~= 'modem_primary', 'long member names are shortened for mwan3')
	local observed = openwrt_provider._test.normalise_mwan3_status({
		interfaces = {
			[wan_if] = { status = 'offline', enabled = true },
			[pri_if] = { status = 'online', enabled = true },
			[sec_if] = { status = 'online', enabled = true },
		},
		policies = {
			ipv4 = { [policy] = { { interface = pri_if, percent = 100 } } },
			ipv6 = { [policy] = { { interface = 'unreachable' } } },
		},
	}, ctx)
	local v4 = ok(observed.policies_by_semantic and observed.policies_by_semantic.ipv4
		and observed.policies_by_semantic.ipv4.balanced, 'semantic ipv4 balanced policy expected')
	eq(#v4, 1)
	eq(v4[1].interface, 'modem_primary')
	eq(v4[1].percent, 100)
	local v6 = observed.policies_by_semantic.ipv6.balanced
	eq(v6[1].interface, 'unreachable', 'routing fallbacks keep their mwan3 name')
	eq(v6[1].percent, nil)
	eq(observed.policies.ipv4[policy][1].interface, pri_if, 'raw policies are kept')
end

function tests.test_mwan_status_without_name_context_keeps_policy_names()
	local observed = openwrt_provider._test.normalise_mwan3_status({
		interfaces = { wan = { status = 'online' } },
		policies = { ipv4 = { balanced = { { interface = 'wan', percent = '100' } }, odd = 'text' }, bad = 7 },
	})
	eq(observed.policies_by_semantic.ipv4.balanced[1].interface, 'wan')
	eq(observed.policies_by_semantic.ipv4.balanced[1].percent, 100)
	eq(observed.policies_by_semantic.ipv4.odd, nil, 'non-list policies are dropped')
	eq(observed.policies_by_semantic.bad, nil)
end

function tests.test_interface_status_reads_netifd_ipv4_address_field()
	-- netifd reports IPv4 as "ipv4-address" (as `ifstatus wan` shows on a box).
	local live = openwrt_provider._test.normalise_interface_status('wan', {
		up = true, l3_device = 'eth1',
		['ipv4-address'] = { { address = '203.0.113.10', mask = 24 } },
		['ipv6-address'] = {},
	})
	eq(#live.ipv4, 1)
	eq(live.ipv4[1].address, '203.0.113.10')
	eq(live.ipv4[1].mask, 24)

	local legacy = openwrt_provider._test.normalise_interface_status('wan', { address = { { address = '198.51.100.1' } } })
	eq(legacy.ipv4[1].address, '198.51.100.1', 'the older field is still accepted')
end

function tests.test_live_interfaces_are_indexed_by_product_interface()
	local ctx = ok(names.allocate({
		interfaces = { wan = {}, modem_primary = {} },
		wan = { members = { wan = { interface = 'wan' }, modem_primary = { interface = 'modem_primary' } } },
	}))
	local generated = ctx:iface('modem_primary')
	ok(generated ~= 'modem_primary', 'long ids are shortened for OpenWrt')
	local by_sem = openwrt_provider._test.live_interfaces_by_semantic({
		wan = { id = 'wan' },
		[generated] = { id = generated },
	}, ctx)
	eq(by_sem.modem_primary.id, generated)
	eq(by_sem.wan.id, 'wan')
	eq(by_sem[generated], nil)
end

function tests.test_live_snapshot_carries_netifd_addresses_to_backhaul_under_product_ids()
	-- Drive the real snapshot path against a fake `ubus` on PATH that answers
	-- `ubus call network.interface.<name> status` with netifd-shaped JSON.
	local stdlib = require 'posix.stdlib'
	local dir = os.tmpname(); os.remove(dir); assert(os.execute('mkdir -p ' .. dir))
	local script = assert(io.open(dir .. '/ubus', 'w'))
	script:write('#!/bin/sh\n[ -f "' .. dir .. '/$4.json" ] && cat "' .. dir .. '/$4.json" || echo "{}"\n')
	script:close()
	assert(os.execute('chmod +x ' .. dir .. '/ubus'))
	local function reply(object, address)
		local f = assert(io.open(dir .. '/' .. object .. '.json', 'w'))
		f:write('{"up":true,"l3_device":"wwan0","ipv4-address":[{"address":"' .. address
			.. '","mask":30}],"ipv6-address":[]}')
		f:close()
	end
	local old_path = os.getenv('PATH')
	stdlib.setenv('PATH', dir .. ':' .. old_path)

	local ctx = ok(names.allocate({
		interfaces = { modem_primary = {} },
		wan = { members = { modem_primary = { interface = 'modem_primary' } } },
	}))
	local generated = ctx:iface('modem_primary')
	local backhaul = require 'services.net.backhaul_model'
	local function snapshot_address()
		local observed = { interfaces = { [generated] = {} } }
		fibers.run(function()
			openwrt_provider._test.augment_with_live_snapshot({}, observed, {}, 'network', nil, ctx)
		end)
		local model = backhaul.reduce({
			wan = { configured_members = { modem_primary = { interface = 'modem_primary', metric = 2 } } },
			observed = { snapshot = {
				multiwan = { interfaces_by_semantic = {
					modem_primary = { interface = generated, state = 'online', usable = true },
				} },
				live = observed.live,
			} },
		}, { now = 1 })
		return model.uplinks.modem_primary.path_address
	end

	local ok_run, err = pcall(function()
		reply('network.interface.' .. generated, '10.1.2.3')
		local first = snapshot_address()
		eq(first and first.address, '10.1.2.3', 'live address under generated name ' .. generated)
		eq(first.source, 'hal-network-live')
		reply('network.interface.' .. generated, '10.9.8.7')
		eq(snapshot_address().address, '10.9.8.7', 'a new address is picked up by the next snapshot')
	end)
	stdlib.setenv('PATH', old_path)
	os.execute('rm -rf ' .. dir)
	if not ok_run then error(err, 0) end
end

-- Explicit (non-trunk) interfaces: a bridge with no wired members, such as a
-- Wi-Fi-only segment, must not render an empty UCI list for ports.
local function explicit_lan_intent()
	return ok(net_config.normalise({
		schema = net_config.SCHEMA,
		version = 1,
		segments = {
			adm = { kind = 'system', addressing = { ipv4 = { mode = 'static', cidr = '172.28.8.1/24' } },
				dhcp = { enabled = true }, dns = { local_server = true }, firewall = { zone = 'lan' } },
			jan = { kind = 'user', addressing = { ipv4 = { mode = 'static', cidr = '172.28.32.1/24' } },
				dhcp = { enabled = true }, dns = { local_server = true, domain = 'guest.home' }, firewall = { zone = 'lan_rst' } },
		},
		interfaces = {
			adm = { kind = 'bridge', role = 'lan', segment = 'adm', members = { 'lan1', 'lan2' } },
			jan = { kind = 'bridge', role = 'lan', segment = 'jan' },
		},
		dns = { enabled = true, domain = 'box.home' },
		firewall = { zones = { lan = {}, lan_rst = {} } },
	}, { rev = 1 }))
end

local function plan_network_changes(intent_doc)
	local changes
	fibers.run(function()
		local provider = ok(provider_loader.new({ provider = 'openwrt', allow_fake_uci = true }, {}))
		local plan = fibers.perform(provider:plan_op({ intent = intent_doc }))
		eq(plan.ok, true, 'plan should succeed: ' .. tostring(plan.err))
		changes = plan.plan.raw_changes
		provider:terminate('test complete')
	end)
	return changes
end

function tests.test_explicit_bridge_without_members_renders_no_empty_ports_list()
	local changes = plan_network_changes(explicit_lan_intent())
	local adm_ports = find_change(changes.network, { section = 'dev_bridge_adm', option = 'ports' })
	ok(adm_ports, 'member bridge should render ports')
	eq(table.concat(adm_ports.value, ','), 'lan1,lan2')
	ok(find_change(changes.network, { section = 'dev_bridge_jan', option = 'type', value = 'bridge' }),
		'memberless bridge should still be a bridge device')
	ok(find_change(changes.network, { section = 'dev_bridge_jan', option = 'bridge_empty', value = '1' }),
		'memberless bridge must come up empty')
	eq(find_change(changes.network, { section = 'dev_bridge_jan', option = 'ports' }), nil,
		'memberless bridge must not render an empty ports list')
end

-- Without the BigBox int segment, no dnsmasq instance answers on loopback
-- unless the config names one with dns.loopback_segment.
function tests.test_dns_loopback_segment_owns_loopback_without_int_segment()
	local function instance_for(changes, seg_id)
		local dhcp_sec = find_change(changes.dhcp, { section = 'dhcp_' .. seg_id, option = 'instance' })
		return ok(dhcp_sec, seg_id .. ' should be bound to a dnsmasq instance').value
	end
	local function excludes_lo(changes, instance)
		local ch = find_change(changes.dhcp, { section = instance, option = 'notinterface' })
		return ch ~= nil and ch.value[1] == 'lo'
	end

	local changes = plan_network_changes(explicit_lan_intent())
	eq(excludes_lo(changes, instance_for(changes, 'adm')), true, 'default: no int, so adm excludes lo')
	eq(excludes_lo(changes, instance_for(changes, 'jan')), true, 'default: no int, so jan excludes lo')

	local intent_doc = explicit_lan_intent()
	intent_doc.dns.loopback_segment = 'adm'
	changes = plan_network_changes(intent_doc)
	ok(instance_for(changes, 'adm') ~= instance_for(changes, 'jan'), 'distinct DNS policies need distinct instances')
	eq(excludes_lo(changes, instance_for(changes, 'adm')), false, 'adm instance should own loopback')
	eq(excludes_lo(changes, instance_for(changes, 'jan')), true, 'jan instance should still exclude lo')
end


-- Without a VLAN trunk, segment shaping targets the explicit interface that
-- realises the segment (through `segment` or `segments`); a segment with no
-- interface is not shaped.
function tests.test_segment_shaping_targets_explicit_bridge_without_trunk()
	local host_default = {
		mode = 'budgeted_peak',
		download = { sustained_rate = '2mbit', peak_rate = '8mbit', burst_budget = '500k' },
		upload = { sustained_rate = '1.5mbit', peak_rate = '6mbit', burst_budget = '225k' },
	}
	local function shaping_for(intent_doc)
		local result
		fibers.run(function()
			local shaper_cmds = {}
			local provider = ok(provider_loader.new({
				provider = 'openwrt',
				allow_fake_uci = true,
				shaper_run_cmd = function(argv) shaper_cmds[#shaper_cmds + 1] = table.concat(argv, ' '); return true, nil end,
				shaper_run_restore = function(_) return true, nil, '' end,
			}, {}))
			local plan = fibers.perform(provider:plan_op({ intent = intent_doc }))
			eq(plan.plan.domains.shaping.status, 'implemented')
			result = fibers.perform(provider:apply_op({ intent = intent_doc }))
			eq(result.ok, true, 'apply: ' .. tostring(result.err))
			ok(#shaper_cmds > 0, 'segment shaping should emit tc commands')
			provider:terminate('test complete')
		end)
		ok(result.shaping and result.shaping.ok == true, 'segment shaping should be applied')
		return result.shaping.links
	end

	local intent_doc = explicit_lan_intent()
	intent_doc.segments.adm.shaping = { host_default = host_default }
	intent_doc.segments.jan.shaping = { host_default = host_default }
	intent_doc.interfaces.jan = nil
	local links = shaping_for(intent_doc)
	eq(links.adm.iface, 'br-adm', 'shaping should target the explicit bridge')
	eq(links.adm.subnet, '172.28.8.1/24')
	eq(links.jan, nil, 'a segment with no interface is not shaped')

	intent_doc = explicit_lan_intent()
	intent_doc.segments.adm.shaping = { host_default = host_default }
	intent_doc.interfaces.adm.segment = nil
	intent_doc.interfaces.adm.segments = { 'adm' }
	eq(shaping_for(intent_doc).adm.iface, 'br-adm', 'segments list form is shaped too')
end

return tests
