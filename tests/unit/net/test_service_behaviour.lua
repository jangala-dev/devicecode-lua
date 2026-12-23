local run_virtual_fibers = require 'tests.support.run_virtual_fibers'
-- tests/unit/net/test_service_behaviour.lua

local fibers = require 'fibers'
local sleep = require 'fibers.sleep'
local op = require 'fibers.op'
local busmod = require 'bus'

local service = require 'services.net.service'
local cfg_mod = require 'services.net.config'
local topics = require 'services.net.topics'
local probe = require 'tests.support.bus_probe'

local tests = {}

local function fail(msg) error(msg or 'assertion failed', 2) end
local function ok(v, msg) if not v then fail(msg) end return v end
local function eq(a, b, msg) if a ~= b then fail((msg or 'assertion failed') .. ': expected ' .. tostring(b) .. ', got ' .. tostring(a)) end end
local function contains(s, needle, msg) if type(s) ~= 'string' or not s:find(needle, 1, true) then fail(msg or ('expected ' .. tostring(s) .. ' to contain ' .. tostring(needle))) end end

local function cfg()
	return {
		schema = cfg_mod.SCHEMA,
		version = 1,
		segments = {
			lan = { kind = 'lan', vlan = 10, addressing = { ipv4 = { mode = 'static', cidr = '172.28.10.1/24' } } },
		},
		interfaces = {
			lan_bridge = { kind = 'bridge', role = 'lan', segment = 'lan', members = { 'eth0' } },
		},
		wan = { members = {} },
	}
end

local function success_hal(calls)
	return {
		available = function () return true end,
		apply_intent_op = function (_, intent, opts)
			calls[#calls + 1] = { intent = intent, opts = opts }
			return op.always({
				ok = true,
				applied = true,
				changed = true,
				backend = 'test',
				intent_rev = intent.rev,
			})
		end,
		set_interface_state_op = function (_, req)
			return op.always({ ok = true, backend = 'test', interface = req and req.interface })
		end,
	}
end


local function network_config_status_topic()
	return { 'cap', 'network-config', 'main', 'status' }
end

local function network_config_apply_topic()
	return { 'cap', 'network-config', 'main', 'rpc', 'apply' }
end

local function network_state_status_topic()
	return { 'cap', 'network-state', 'main', 'status' }
end

local function network_state_watch_topic()
	return { 'cap', 'network-state', 'main', 'rpc', 'watch' }
end

local function retain_network_config_status_payload(conn, payload)
	return conn:retain(network_config_status_topic(), payload)
end

local function retain_network_state_status_payload(conn, payload)
	return conn:retain(network_state_status_topic(), payload)
end

local function retain_network_config_status(conn, status)
	return conn:retain(network_config_status_topic(), {
		schema = 'devicecode.cap.status/1',
		state = status,
		available = status == 'available' or status == 'running',
	})
end

local function bind_network_config_apply(scope, conn, calls, reply_fn)
	local ep = assert(conn:bind(network_config_apply_topic(), { queue_len = 8 }))
	local spawned, err = scope:spawn(function ()
		while true do
			local req = fibers.perform(ep:recv_op())
			if not req then return end
			local payload = req.payload or {}
			calls[#calls + 1] = payload
			local reply = reply_fn and reply_fn(req, payload) or {
				ok = true,
				reason = {
					ok = true,
					applied = true,
					changed = true,
					backend = 'test-cap',
					intent_rev = payload.intent and payload.intent.rev,
				},
			}
			req:reply(reply)
		end
	end)
	ok(spawned, err)
	return ep
end

local function bind_network_state_watch(scope, conn, calls, reply_fn)
	local ep = assert(conn:bind(network_state_watch_topic(), { queue_len = 8 }))
	local spawned, err = scope:spawn(function ()
		while true do
			local req = fibers.perform(ep:recv_op())
			if not req then return end
			local payload = req.payload or {}
			calls[#calls + 1] = payload
			local reply = reply_fn and reply_fn(req, payload) or {
				ok = true,
				reason = { ok = true, watching = true, backend = 'test-cap' },
			}
			req:reply(reply)
		end
	end)
	ok(spawned, err)
	return ep
end

local function start_service(scope, conn, params)
	local child = ok(scope:child())
	local spawned, err = child:spawn(function ()
		service.run(child, params)
	end)
	ok(spawned, err)
	return child
end

function tests.test_initial_config_starts_apply_and_publishes_running_state()
	run_virtual_fibers.run_auto(function (scope)
		local b = busmod.new()
		local conn = b:connect()
		local reader = b:connect()
		local calls = {}

		retain_network_config_status(conn, 'available')

		local child = start_service(scope, conn, {
			conn = conn,
			config = cfg(),
			rev = 17,
			hal = success_hal(calls),
		})

		local view = reader:retained_view(topics.summary())
		local summary = probe.wait_versioned_until('net running summary',
			function () return view:version() end,
			function (seen) return view:changed_op(seen) end,
			function ()
				local msg = view:get(topics.summary())
				return msg and msg.payload and msg.payload.state == 'running' and msg.payload or nil
			end,
			{ timeout = 0.5 })
		eq(summary.service, 'net')
		eq(summary.state, 'running')
		eq(summary.ready, true)
		eq(summary.generation, 1)
		eq(summary.apply.state, 'applied')
		eq(summary.apply.last_applied_rev, 17)
		eq(summary.dependencies.network_config.status, 'available')
		eq(summary.counts.segments, 1)
		eq(#calls, 1)
		eq(calls[1].intent.rev, 17)
		eq(calls[1].opts.generation, 1)
		eq(calls[1].opts.apply_id, 1)

		local seg_msg = view:get(topics.segment('lan'))
		local seg = seg_msg and seg_msg.payload or probe.wait_retained_payload(reader, topics.segment('lan'), { timeout = 0.2 })
		eq(seg.kind, 'lan')
		view:close()

		child:cancel('test complete')
		fibers.perform(child:join_op())
	end)
end



function tests.test_backhaul_publishes_configured_gsm_members_even_when_unrealised()
	run_virtual_fibers.run_auto(function (scope)
		local b = busmod.new()
		local conn = b:connect()
		local reader = b:connect()
		local calls = {}

		local c = cfg()
		c.segments.wan = { kind = 'wan', vlan = { id = 4 }, firewall = { zone = 'wan' }, addressing = { ipv4 = { mode = 'dhcp' } } }
		c.wan = {
			members = {
				wan = { interface = 'wan', weight = 1 },
				modem_primary = { interface = 'modem_primary', source = { kind = 'gsm-uplink', id = 'primary' }, weight = 1 },
				modem_secondary = { interface = 'modem_secondary', source = { kind = 'gsm-uplink', id = 'secondary' }, weight = 1 },
			},
		}

		retain_network_config_status(conn, 'available')
		local child = start_service(scope, conn, {
			conn = conn,
			config = c,
			rev = 32,
			hal = success_hal(calls),
			observe = false,
		})

		local summary_view = reader:retained_view(topics.summary())
		probe.wait_versioned_until('net running summary with configured gsm wan members',
			function () return summary_view:version() end,
			function (seen) return summary_view:changed_op(seen) end,
			function ()
				local msg = summary_view:get(topics.summary())
				return msg and msg.payload and msg.payload.state == 'running' and msg.payload or nil
			end,
			{ timeout = 0.5 })

		local wan_domain = probe.wait_retained_payload(reader, topics.domain('wan'), { timeout = 0.2 })
		ok(wan_domain.configured_members and wan_domain.configured_members.wan, 'configured WAN catalogue expected')
		ok(wan_domain.configured_members.modem_primary, 'configured primary modem member expected in NET model')
		ok(wan_domain.realised_members and wan_domain.realised_members.wan, 'realised wired WAN member expected')
		eq(wan_domain.realised_members.modem_primary, nil)
		eq(wan_domain.members, nil)

		local backhaul = probe.wait_retained_payload(reader, topics.domain('backhaul'), { timeout = 0.2 })
		ok(backhaul.uplinks.wan, 'wired WAN member expected')
		ok(backhaul.uplinks.modem_primary, 'configured primary modem WAN member expected')
		ok(backhaul.uplinks.modem_secondary, 'configured secondary modem WAN member expected')
		eq(backhaul.uplinks.modem_primary.state, 'unknown')
		eq(backhaul.uplinks.modem_primary.observed, false)
		eq(backhaul.uplinks.modem_primary.source.kind, 'gsm-uplink')
		eq(backhaul.uplinks.modem_primary.source.id, 'primary')
		-- HAL apply still receives only the realised member set: without GSM ifnames,
		-- modem interfaces are not written to OpenWrt.
		eq(calls[1].intent.wan.members.modem_primary, nil)
		eq(calls[1].intent.wan.members.modem_secondary, nil)

		summary_view:close()
		child:cancel('test complete')
		fibers.perform(child:join_op())
	end)
end

function tests.test_gsm_reconnect_restarts_member_interface()
	run_virtual_fibers.run_auto(function (scope)
		local b = busmod.new()
		local conn = b:connect()
		local reader = b:connect()
		local calls = {}
		local restarts = {}

		local hal = success_hal(calls)
		hal.restart_interface_op = function (_, req)
			restarts[#restarts + 1] = req
			return op.always({ ok = true, backend = 'test', interface = req.interface })
		end

		local c = cfg()
		c.wan = {
			members = {
				modem_primary = { interface = 'modem_primary', source = { kind = 'gsm-uplink', id = 'primary' } },
			},
		}

		local function uplink(role, connected, ifname)
			conn:retain(topics.gsm_uplink(role), { connected = connected, available = connected, linux = { ifname = ifname } })
		end
		local function wait_restarts(n, timeout)
			local deadline = fibers.now() + timeout
			while #restarts < n and fibers.now() < deadline do fibers.perform(sleep.sleep_op(0.01)) end
		end

		uplink('primary', true, 'wwan0')
		retain_network_config_status(conn, 'available')
		local child = start_service(scope, conn, {
			conn = conn,
			config = c,
			rev = 33,
			hal = hal,
			observe = false,
		})

		local view = reader:retained_view(topics.summary())
		probe.wait_versioned_until('net running summary with primary modem member',
			function () return view:version() end,
			function (seen) return view:changed_op(seen) end,
			function ()
				local msg = view:get(topics.summary())
				return msg and msg.payload and msg.payload.state == 'running' and msg.payload or nil
			end,
			{ timeout = 0.5 })
		view:close()

		-- Already connected at startup, or staying connected: no restart.
		uplink('primary', true, 'wwan0')
		wait_restarts(1, 0.1)
		eq(#restarts, 0, 'no restart without a reconnect')

		-- Reconnect on the same wwan device: restart the member interface once.
		uplink('primary', false, 'wwan0')
		uplink('primary', true, 'wwan0')
		wait_restarts(1, 0.5)
		eq(#restarts, 1, 'one restart expected after reconnect')
		eq(restarts[1].interface, 'modem_primary')

		-- A role with no WAN member: nothing to restart.
		uplink('secondary', true, 'wwan1')
		uplink('secondary', false, 'wwan1')
		uplink('secondary', true, 'wwan1')
		wait_restarts(2, 0.1)
		eq(#restarts, 1, 'no restart for a role without a WAN member')

		-- Modem drops its wwan device and returns on the same one: the structural
		-- applies may leave the config unchanged, so the restart is still needed.
		uplink('primary', false, nil)
		uplink('primary', true, 'wwan0')
		wait_restarts(2, 0.5)
		eq(#restarts, 2, 'restart expected when the reconnect also rebinds the device')
		eq(restarts[2].interface, 'modem_primary')

		child:cancel('test complete')
		fibers.perform(child:join_op())
	end)
end

-- A modem reset drops the uplink record, then the modem reports again, first
-- without its port. Returns the HAL applies made while the modem came back on
-- the same port, then on another port.
local function applies_across_modem_resets(member_shaping)
	local same_port, other_port
	run_virtual_fibers.run_auto(function (scope)
		local b = busmod.new()
		local conn = b:connect()
		local reader = b:connect()
		local calls = {}
		local hal = success_hal(calls)
		hal.restart_interface_op = function (_, req)
			return op.always({ ok = true, backend = 'test', interface = req.interface })
		end

		local c = cfg()
		c.wan = {
			members = {
				modem_primary = {
					interface = 'modem_primary',
					source = { kind = 'gsm-uplink', id = 'primary' },
					shaping = member_shaping,
				},
			},
		}
		local function uplink(connected, ifname)
			conn:retain(topics.gsm_uplink('primary'),
				{ connected = connected, available = connected, linux = { ifname = ifname } })
		end
		local function settle() fibers.perform(sleep.sleep_op(0.3)) end

		uplink(true, 'wwan0')
		retain_network_config_status(conn, 'available')
		local child = start_service(scope, conn, { conn = conn, config = c, rev = 34, hal = hal, observe = false })

		local view = reader:retained_view(topics.summary())
		probe.wait_versioned_until('net running summary with primary modem member',
			function () return view:version() end,
			function (seen) return view:changed_op(seen) end,
			function ()
				local msg = view:get(topics.summary())
				return msg and msg.payload and msg.payload.state == 'running' and msg.payload or nil
			end,
			{ timeout = 0.5 })
		view:close()
		settle()
		local applies = #calls
		eq(calls[applies].intent.interfaces.modem_primary.endpoint.ifname, 'wwan0')

		uplink(false, 'wwan0')
		conn:unretain(topics.gsm_uplink('primary'))
		settle()
		uplink(false, nil)
		uplink(false, 'wwan0')
		uplink(true, 'wwan0')
		settle()
		same_port = #calls - applies
		eq(calls[#calls].intent.interfaces.modem_primary.endpoint.ifname, 'wwan0')

		applies = #calls
		conn:unretain(topics.gsm_uplink('primary'))
		uplink(true, 'wwan1')
		settle()
		other_port = #calls - applies
		eq(calls[#calls].intent.interfaces.modem_primary.endpoint.ifname, 'wwan1')

		child:cancel('test complete')
		fibers.perform(child:join_op())
	end)
	return same_port, other_port
end

function tests.test_gsm_modem_reset_on_same_port_does_not_reapply()
	local same_port, other_port = applies_across_modem_resets(nil)
	eq(same_port, 0, 'no apply when the modem comes back on the same port')
	eq(other_port, 1, 'one apply when the modem comes back on another port')
end

-- Both modems drop out, the secondary comes back on the primary's old port, and
-- the primary reports before it knows its port: it must not be bound to the
-- secondary's port.
function tests.test_gsm_last_port_is_dropped_when_another_modem_takes_it()
	run_virtual_fibers.run_auto(function (scope)
		local b = busmod.new()
		local conn = b:connect()
		local reader = b:connect()
		local calls = {}
		local hal = success_hal(calls)
		hal.restart_interface_op = function (_, req)
			return op.always({ ok = true, backend = 'test', interface = req.interface })
		end

		local c = cfg()
		c.wan = {
			members = {
				modem_primary = { interface = 'modem_primary', source = { kind = 'gsm-uplink', id = 'primary' } },
				modem_secondary = { interface = 'modem_secondary', source = { kind = 'gsm-uplink', id = 'secondary' } },
			},
		}
		local function uplink(role, connected, ifname)
			conn:retain(topics.gsm_uplink(role),
				{ connected = connected, available = connected, linux = { ifname = ifname } })
		end
		local function settle() fibers.perform(sleep.sleep_op(0.3)) end

		uplink('primary', true, 'wwan0')
		uplink('secondary', true, 'wwan1')
		retain_network_config_status(conn, 'available')
		local child = start_service(scope, conn, { conn = conn, config = c, rev = 35, hal = hal, observe = false })

		local view = reader:retained_view(topics.summary())
		probe.wait_versioned_until('net running summary with both modem members',
			function () return view:version() end,
			function (seen) return view:changed_op(seen) end,
			function ()
				local msg = view:get(topics.summary())
				return msg and msg.payload and msg.payload.state == 'running' and msg.payload or nil
			end,
			{ timeout = 0.5 })
		view:close()
		settle()

		conn:unretain(topics.gsm_uplink('primary'))
		conn:unretain(topics.gsm_uplink('secondary'))
		settle()
		uplink('secondary', true, 'wwan0')
		uplink('primary', true, nil)
		settle()

		local ifaces = calls[#calls].intent.interfaces
		eq(ifaces.modem_secondary.endpoint.ifname, 'wwan0')
		eq(ifaces.modem_primary, nil, 'primary must not be realised on the secondary port')

		child:cancel('test complete')
		fibers.perform(child:join_op())
	end)
end

-- A shaped member's qdiscs go with the device, so its return must re-apply.
function tests.test_gsm_modem_reset_reapplies_a_shaped_member()
	local same_port = applies_across_modem_resets({ upload = { limit = '5mbit' } })
	ok(same_port >= 1, 'apply expected when a shaped member comes back: ' .. tostring(same_port))
end

-- net starts with the uplink disconnected, then the modem connects. Returns
-- the restarts seen after the first connect, and after a drop and reconnect.
local function first_connect_restarts(boot_window_s, start_marker)
	local restarts = {}
	local after_first
	run_virtual_fibers.run_auto(function (scope)
		local b = busmod.new()
		local conn = b:connect()
		local reader = b:connect()
		local calls = {}

		local hal = success_hal(calls)
		hal.restart_interface_op = function (_, req)
			restarts[#restarts + 1] = req
			return op.always({ ok = true, backend = 'test', interface = req.interface })
		end

		local c = cfg()
		c.wan = {
			members = {
				modem_primary = { interface = 'modem_primary', source = { kind = 'gsm-uplink', id = 'primary' } },
			},
		}

		local function uplink(connected, ifname)
			conn:retain(topics.gsm_uplink('primary'), {
				connected = connected, available = connected, linux = { ifname = ifname },
			})
		end
		local function wait_restarts(n, timeout)
			local deadline = fibers.now() + timeout
			while #restarts < n and fibers.now() < deadline do fibers.perform(sleep.sleep_op(0.01)) end
		end

		uplink(false, nil)
		retain_network_config_status(conn, 'available')
		local child = start_service(scope, conn, {
			conn = conn,
			config = c,
			rev = 35,
			hal = hal,
			observe = false,
			boot_window_s = boot_window_s,
			start_marker = start_marker,
		})

		local view = reader:retained_view(topics.summary())
		probe.wait_versioned_until('net running summary before the first modem connect',
			function () return view:version() end,
			function (seen) return view:changed_op(seen) end,
			function ()
				local msg = view:get(topics.summary())
				return msg and msg.payload and msg.payload.state == 'running' and msg.payload or nil
			end,
			{ timeout = 0.5 })
		view:close()

		uplink(true, 'wwan0')
		wait_restarts(1, 0.2)
		after_first = #restarts

		uplink(false, 'wwan0')
		uplink(true, 'wwan0')
		wait_restarts(after_first + 1, 0.5)

		child:cancel('test complete')
		fibers.perform(child:join_op())
	end)
	return after_first, restarts
end

-- A path for net's start marker that does not exist yet.
local function fresh_marker()
	local path = os.tmpname()
	os.remove(path)
	return path
end

function tests.test_gsm_first_connect_after_boot_does_not_restart_member_interface()
	-- net's first start since boot: the first connect gives the interface its
	-- first lease, so there is no old address to replace and no restart.
	local marker = fresh_marker()
	local after_first, restarts = first_connect_restarts(math.huge, marker)
	eq(after_first, 0, 'no restart on the first connect after boot')
	-- A later drop and reconnect is a real reconnect: restart once.
	eq(#restarts, 1, 'one restart expected after a reconnect')
	eq(restarts[1].interface, 'modem_primary')
	ok(io.open(marker, 'r'), 'start recorded for later starts')
	os.remove(marker)
end

function tests.test_gsm_first_connect_after_an_early_net_restart_restarts_member_interface()
	-- net restarts soon after boot, after the modem had connected and dropped:
	-- the interface may still hold the lease from before.
	local marker = fresh_marker()
	first_connect_restarts(math.huge, marker)
	local after_first, restarts = first_connect_restarts(math.huge, marker)
	eq(after_first, 1, 'restart on the first connect after an early net restart')
	eq(#restarts, 2, 'and again after a reconnect')
	os.remove(marker)
end

function tests.test_gsm_first_connect_after_a_late_net_start_restarts_member_interface()
	local marker = fresh_marker()
	local after_first = first_connect_restarts(0, marker)
	eq(after_first, 1, 'restart on the first connect when net starts long after boot')
	eq(io.open(marker, 'r'), nil, 'no marker written outside the boot window')
end

function tests.test_gsm_first_connect_restarts_when_the_start_cannot_be_recorded()
	local after_first = first_connect_restarts(math.huge, '/nonexistent-dir/devicecode-net-started')
	eq(after_first, 1, 'restart is the safe default')
end

function tests.test_gsm_reconnect_restart_retries_until_success_while_connected()
	run_virtual_fibers.run_auto(function (scope)
		local b = busmod.new()
		local conn = b:connect()
		local reader = b:connect()
		local calls = {}
		local restarts = {}
		local fail_next = 0

		local hal = success_hal(calls)
		hal.restart_interface_op = function (_, req)
			restarts[#restarts + 1] = req
			if fail_next > 0 then
				fail_next = fail_next - 1
				return op.always({ ok = false, err = 'timeout' })
			end
			return op.always({ ok = true, backend = 'test', interface = req.interface })
		end

		local c = cfg()
		c.wan = {
			members = {
				modem_primary = { interface = 'modem_primary', source = { kind = 'gsm-uplink', id = 'primary' } },
			},
		}

		local function uplink(connected)
			conn:retain(topics.gsm_uplink('primary'), { connected = connected, available = connected, linux = { ifname = 'wwan0' } })
		end
		local function wait_restarts(n, timeout)
			local deadline = fibers.now() + timeout
			while #restarts < n and fibers.now() < deadline do fibers.perform(sleep.sleep_op(0.01)) end
		end

		uplink(true)
		retain_network_config_status(conn, 'available')
		local child = start_service(scope, conn, {
			conn = conn,
			config = c,
			rev = 34,
			hal = hal,
			observe = false,
			interface_restart_retry_s = 0.02,
		})

		local view = reader:retained_view(topics.summary())
		probe.wait_versioned_until('net running summary for restart retry',
			function () return view:version() end,
			function (seen) return view:changed_op(seen) end,
			function ()
				local msg = view:get(topics.summary())
				return msg and msg.payload and msg.payload.state == 'running' and msg.payload or nil
			end,
			{ timeout = 0.5 })
		view:close()

		-- First attempt fails (e.g. HAL dispatch timeout behind an apply); the retry succeeds.
		fail_next = 1
		uplink(false)
		uplink(true)
		wait_restarts(2, 0.5)
		eq(#restarts, 2, 'failed restart should be retried')
		wait_restarts(3, 0.1)
		eq(#restarts, 2, 'no further restarts after success')

		-- Modem disconnects before the retry is due: the repair is dropped.
		fail_next = 1
		uplink(false)
		uplink(true)
		wait_restarts(3, 0.5)
		uplink(false)
		wait_restarts(4, 0.1)
		eq(#restarts, 3, 'no retry once the modem is disconnected')

		child:cancel('test complete')
		fibers.perform(child:join_op())
	end)
end

function tests.test_gsm_restart_retry_dropped_when_config_removes_member()
	run_virtual_fibers.run_auto(function (scope)
		local b = busmod.new()
		local conn = b:connect()
		local writer = b:connect()
		local reader = b:connect()
		local calls = {}
		local restarts = {}

		local hal = success_hal(calls)
		hal.restart_interface_op = function (_, req)
			restarts[#restarts + 1] = req
			return op.always({ ok = false, err = 'timeout' })
		end

		local c = cfg()
		c.wan = {
			members = {
				modem_primary = { interface = 'modem_primary', source = { kind = 'gsm-uplink', id = 'primary' } },
			},
		}
		local function uplink(connected)
			conn:retain(topics.gsm_uplink('primary'), { connected = connected, available = connected, linux = { ifname = 'wwan0' } })
		end
		local function wait_running(rev)
			local view = reader:retained_view(topics.summary())
			probe.wait_versioned_until('net running config rev ' .. rev,
				function () return view:version() end,
				function (seen) return view:changed_op(seen) end,
				function ()
					local msg = view:get(topics.summary())
					local payload = msg and msg.payload
					return payload and payload.state == 'running' and payload.config and payload.config.rev == rev
						and payload or nil
				end,
				{ timeout = 0.5 })
			view:close()
		end

		uplink(true)
		retain_network_config_status(conn, 'available')
		local child = start_service(scope, conn, { conn = conn, hal = hal, observe = false, interface_restart_retry_s = 0.2 })
		writer:retain(topics.config(), { rev = 1, data = c })
		wait_running(1)

		uplink(false)
		uplink(true)
		local deadline = fibers.now() + 0.5
		while #restarts < 1 and fibers.now() < deadline do fibers.perform(sleep.sleep_op(0.01)) end
		eq(#restarts, 1, 'reconnect should attempt a restart')

		-- Before the retry is due, config drops the cellular WAN member.
		writer:retain(topics.config(), { rev = 2, data = cfg() })
		wait_running(2)
		fibers.perform(sleep.sleep_op(0.3))
		eq(#restarts, 1, 'retry must not run once the interface is no longer the role member')

		child:cancel('test complete')
		fibers.perform(child:join_op())
	end)
end

-- netifd doesn't start the cellular WAN interface itself: net starts it while
-- its modem is connected, and stops it otherwise, so no DHCP runs on a modem
-- port that can't carry anything.
function tests.test_gsm_member_interface_runs_only_while_connected()
	local marker = fresh_marker()
	run_virtual_fibers.run_auto(function (scope)
		local b = busmod.new()
		local conn = b:connect()
		local writer = b:connect()
		local reader = b:connect()
		local calls, actions = {}, {}

		local hal = success_hal(calls)
		hal.restart_interface_op = function (_, req)
			actions[#actions + 1] = 'restart ' .. req.interface
			return op.always({ ok = true, backend = 'test', interface = req.interface })
		end
		hal.set_interface_state_op = function (_, req)
			actions[#actions + 1] = req.state .. ' ' .. req.interface
			return op.always({ ok = true, backend = 'test', interface = req.interface })
		end

		local function config(extra_segment)
			local c = cfg()
			c.wan = {
				members = {
					modem_primary = { interface = 'modem_primary', source = { kind = 'gsm-uplink', id = 'primary' } },
				},
			}
			if extra_segment then
				c.segments.guest = { kind = 'lan', vlan = 20, addressing = { ipv4 = { mode = 'static', cidr = '172.28.20.1/24' } } }
			end
			return c
		end
		local function uplink(connected)
			conn:retain(topics.gsm_uplink('primary'), { connected = connected, available = true, linux = { ifname = 'wwan0' } })
		end
		local function settle() fibers.perform(sleep.sleep_op(0.3)) end
		local function since(n)
			local out = {}
			for i = n + 1, #actions do out[#out + 1] = actions[i] end
			return table.concat(out, ',')
		end
		local function wait_running(rev)
			local view = reader:retained_view(topics.summary())
			probe.wait_versioned_until('net running config rev ' .. rev,
				function () return view:version() end,
				function (seen) return view:changed_op(seen) end,
				function ()
					local msg = view:get(topics.summary())
					local payload = msg and msg.payload
					return payload and payload.state == 'running' and payload.config and payload.config.rev == rev
						and payload or nil
				end,
				{ timeout = 0.5 })
			view:close()
		end

		uplink(false)
		retain_network_config_status(conn, 'available')
		local child = start_service(scope, conn, {
			conn = conn,
			hal = hal,
			observe = false,
			boot_window_s = math.huge,
			start_marker = marker,
		})
		writer:retain(topics.config(), { rev = 1, data = config() })
		wait_running(1)
		settle()

		local applied = calls[#calls].intent.interfaces.modem_primary
		ok(applied, 'modem interface realised while disconnected')
		eq(applied.autostart, false, 'netifd must not start it')
		local seen = since(0)
		ok(not seen:find('up', 1, true) and not seen:find('restart', 1, true), 'no start while disconnected: ' .. seen)
		ok(seen:find('down modem_primary', 1, true), 'stopped while disconnected: ' .. seen)

		-- First connect since boot: start it, without the restart that races mwan3.
		local n = #actions
		uplink(true)
		settle()
		eq(since(n), 'up modem_primary')

		n = #actions
		uplink(false)
		settle()
		eq(since(n), 'down modem_primary')

		-- Reconnect: restart, so DHCP takes a new lease.
		n = #actions
		uplink(true)
		settle()
		eq(since(n), 'restart modem_primary')

		-- An apply while connected starts it again (nothing if it is up), never stops it.
		n = #actions
		writer:retain(topics.config(), { rev = 2, data = config(true) })
		wait_running(2)
		settle()
		eq(since(n), 'up modem_primary')

		-- An apply while disconnected leaves it stopped.
		uplink(false)
		settle()
		n = #actions
		writer:retain(topics.config(), { rev = 3, data = config() })
		wait_running(3)
		settle()
		eq(since(n), 'down modem_primary')

		child:cancel('test complete')
		fibers.perform(child:join_op())
	end)
	os.remove(marker)
end

-- HAL takes restart and up/down through separate endpoints, so net must not
-- send the next action for an interface until the last one has finished.
function tests.test_gsm_member_interface_actions_run_one_at_a_time()
	local marker = fresh_marker()
	run_virtual_fibers.run_auto(function (scope)
		local b = busmod.new()
		local conn = b:connect()
		local reader = b:connect()
		local calls, log = {}, {}
		local delay = { down = 0.2 }

		local function action_op(name, req)
			log[#log + 1] = 'begin ' .. name
			return sleep.sleep_op(delay[name] or 0):wrap(function ()
				log[#log + 1] = 'end ' .. name
				return { ok = true, backend = 'test', interface = req.interface }
			end)
		end
		local hal = success_hal(calls)
		hal.restart_interface_op = function (_, req) return action_op('restart', req) end
		hal.set_interface_state_op = function (_, req) return action_op(req.state, req) end

		local c = cfg()
		c.wan = {
			members = {
				modem_primary = { interface = 'modem_primary', source = { kind = 'gsm-uplink', id = 'primary' } },
			},
		}
		local function uplink(connected)
			conn:retain(topics.gsm_uplink('primary'), { connected = connected, available = true, linux = { ifname = 'wwan0' } })
		end

		uplink(true)
		retain_network_config_status(conn, 'available')
		local child = start_service(scope, conn, {
			conn = conn,
			config = c,
			rev = 36,
			hal = hal,
			observe = false,
			boot_window_s = math.huge,
			start_marker = marker,
		})
		local view = reader:retained_view(topics.summary())
		probe.wait_versioned_until('net running summary for ordered interface actions',
			function () return view:version() end,
			function (seen) return view:changed_op(seen) end,
			function ()
				local msg = view:get(topics.summary())
				return msg and msg.payload and msg.payload.state == 'running' and msg.payload or nil
			end,
			{ timeout = 0.5 })
		view:close()
		fibers.perform(sleep.sleep_op(0.5))

		-- A slow stop, then at once a reconnect and a report that changes nothing.
		local n = #log
		uplink(false)
		uplink(true)
		uplink(true)
		fibers.perform(sleep.sleep_op(1))
		local seen = {}
		for i = n + 1, #log do seen[#seen + 1] = log[i] end
		eq(table.concat(seen, ','), 'begin down,end down,begin restart,end restart')

		child:cancel('test complete')
		fibers.perform(child:join_op())
	end)
	os.remove(marker)
end

function tests.test_counter_metrics_publish_generic_topics_with_member_namespaces()
	run_virtual_fibers.run_auto(function (scope)
		local b = busmod.new()
		local conn = b:connect()
		local sub_conn = b:connect()
		local calls = {}
		local counter_calls = {}
		local sub = sub_conn:subscribe({ 'obs', 'v1', 'net', 'metric', '+' }, { queue_len = 256, full = 'drop_oldest' })

		local hal = success_hal(calls)
		hal.read_counters_op = function (_, req)
			counter_calls[#counter_calls + 1] = req
			local counters = {}
			local bases = { adm = 1000, jan = 2000, wan = 3000, modem_primary = 4000, modem_secondary = 5000 }
			for _, iface in ipairs(req.interfaces or {}) do
				local stats = {}
				local base = bases[iface] or 0
				for i, stat in ipairs(req.stats or {}) do stats[stat] = base + i end
				counters[iface] = { statistics = stats }
			end
			return op.always({ ok = true, backend = 'test', counters = counters })
		end

		local c = cfg()
		c.segments.adm = { kind = 'lan', addressing = { ipv4 = { mode = 'static', cidr = '172.28.8.1/24' } } }
		c.segments.jan = { kind = 'lan', addressing = { ipv4 = { mode = 'static', cidr = '172.28.32.1/24' } } }
		c.segments.wan = { kind = 'wan', addressing = { ipv4 = { mode = 'dhcp' } }, dhcp = { enabled = false } }
		c.wan = {
			members = {
				modem_primary = { interface = 'modem_primary', source = { kind = 'gsm-uplink', id = 'primary' } },
				modem_secondary = { interface = 'modem_secondary', source = { kind = 'gsm-uplink', id = 'secondary' } },
			},
		}

		conn:retain(topics.gsm_uplink('primary'), { connected = true, available = true, linux = { ifname = 'wwan0' } })
		conn:retain(topics.gsm_uplink('secondary'), { connected = true, available = true, linux = { ifname = 'wwan1' } })
		retain_network_config_status(conn, 'available')
		local child = start_service(scope, conn, {
			conn = conn,
			config = c,
			rev = 31,
			hal = hal,
			observe = false,
			counter_poll_interval_s = 0.05,
		})

		local view = sub_conn:retained_view(topics.summary())
		probe.wait_versioned_until('net counter metrics running summary',
			function () return view:version() end,
			function (seen) return view:changed_op(seen) end,
			function ()
				local msg = view:get(topics.summary())
				return msg and msg.payload and msg.payload.state == 'running' and msg.payload or nil
			end,
			{ timeout = 0.5 })
		view:close()

		local expected = {
			['net.adm.rx_bytes'] = 1001,
			['net.jan.tx_errors'] = 2008,
			['net.wan.rx_packets'] = 3002,
			['net.modem_primary.rx_dropped'] = 4003,
			['net.modem_secondary.tx_packets'] = 5006,
		}
		local seen = {}
		local deadline = fibers.now() + 2.0
		while fibers.now() < deadline do
			local which, msg = fibers.perform(op.named_choice({
				msg = sub:recv_op(),
				timeout = sleep.sleep_op(0.05),
			}))
			if which == 'msg' and msg and msg.payload then
				local payload = msg.payload
				local key = table.concat(payload.namespace or {}, '.')
				if expected[key] ~= nil then
					local fields = 0
					for _ in pairs(payload) do fields = fields + 1 end
					eq(fields, 2, 'metric payload must only contain value and namespace')
					eq(msg.topic[5], payload.namespace[3], 'generic metric topic should match stat class')
					seen[key] = payload.value
				end
				local complete = true
				for key in pairs(expected) do if seen[key] == nil then complete = false end end
				if complete then break end
			end
		end
		local requested = counter_calls[1] and table.concat(counter_calls[1].interfaces or {}, ',') or 'none'
		for key, value in pairs(expected) do eq(seen[key], value, 'missing counter metric ' .. key .. ' requested=' .. requested) end
		ok(#counter_calls >= 1, 'counter poll expected')

		sub:unsubscribe()
		child:cancel('test complete')
		fibers.perform(child:join_op())
	end)
end

function tests.test_config_waits_for_network_config_capability()
	run_virtual_fibers.run_auto(function (scope)
		local b = busmod.new()
		local conn = b:connect()
		local reader = b:connect()

		local child = start_service(scope, conn, {
			conn = conn,
			config = cfg(),
			rev = 18,
			observe = false,
		})

		local view = reader:retained_view(topics.summary())
		local summary = probe.wait_versioned_until('net waiting for network-config capability',
			function () return view:version() end,
			function (seen) return view:changed_op(seen) end,
			function ()
				local msg = view:get(topics.summary())
				local payload = msg and msg.payload
				return payload and payload.state == 'waiting_for_hal' and payload or nil
			end,
			{ timeout = 0.5 })
		eq(summary.service, 'net')
		eq(summary.state, 'waiting_for_hal')
		eq(summary.ready, false)
		eq(summary.reason, 'network_config_unavailable')
		eq(summary.apply.state, 'waiting_for_hal')
		eq(summary.stats.apply_started, 0)
		ok(summary.dependencies and summary.dependencies.network_config, 'network_config dependency expected')
		eq(summary.dependencies.network_config.status, 'configured')
		eq(summary.dependencies.network_config.available, false)
		view:close()

		child:cancel('test complete')
		fibers.perform(child:join_op())
	end)
end

function tests.test_network_config_available_false_does_not_start_apply()
	run_virtual_fibers.run_auto(function (scope)
		local b = busmod.new()
		local conn = b:connect()
		local reader = b:connect()
		local calls = {}

		local apply_ep = bind_network_config_apply(scope, conn, calls)
		retain_network_config_status_payload(conn, {
			schema = 'devicecode.cap.status/1',
			state = 'available',
			available = false,
		})

		local child = start_service(scope, conn, {
			conn = conn,
			config = cfg(),
			rev = 24,
			observe = false,
		})

		local view = reader:retained_view(topics.summary())
		local summary = probe.wait_versioned_until('net does not apply when network-config is not effectively available',
			function () return view:version() end,
			function (seen) return view:changed_op(seen) end,
			function ()
				local msg = view:get(topics.summary())
				local payload = msg and msg.payload
				return payload and payload.state == 'waiting_for_hal'
					and payload.stats.apply_started == 0
					and payload or nil
			end,
			{ timeout = 0.5 })
		eq(summary.reason, 'network_config_unavailable')
		eq(#calls, 0)
		fibers.perform(sleep.sleep_op(0.05))
		eq(#calls, 0)
		view:close()

		apply_ep:close()
		child:cancel('test complete')
		fibers.perform(child:join_op())
	end)
end

function tests.test_network_state_running_available_false_does_not_start_observer()
	run_virtual_fibers.run_auto(function (scope)
		local b = busmod.new()
		local conn = b:connect()
		local reader = b:connect()
		local calls = {}

		local watch_ep = bind_network_state_watch(scope, conn, calls)
		retain_network_state_status_payload(conn, {
			schema = 'devicecode.cap.status/1',
			state = 'running',
			available = false,
		})

		local child = start_service(scope, conn, {
			conn = conn,
			observe = true,
		})

		local view = reader:retained_view(topics.summary())
		local summary = probe.wait_versioned_until('net records network-state status without starting observer',
			function () return view:version() end,
			function (seen) return view:changed_op(seen) end,
			function ()
				local msg = view:get(topics.summary())
				local payload = msg and msg.payload
				local dep = payload and payload.dependencies and payload.dependencies.network_state
				return dep and dep.status == 'running' and payload or nil
			end,
			{ timeout = 0.5 })
		eq(summary.dependencies.network_state.status, 'running')
		eq(#calls, 0)
		fibers.perform(sleep.sleep_op(0.05))
		eq(#calls, 0)
		view:close()

		watch_ep:close()
		child:cancel('test complete')
		fibers.perform(child:join_op())
	end)
end

function tests.test_network_config_available_starts_pending_apply()
	run_virtual_fibers.run_auto(function (scope)
		local b = busmod.new()
		local conn = b:connect()
		local reader = b:connect()
		local calls = {}

		local child = start_service(scope, conn, {
			conn = conn,
			config = cfg(),
			rev = 21,
			observe = false,
		})

		local view = reader:retained_view(topics.summary())
		probe.wait_versioned_until('net pending apply before capability is available',
			function () return view:version() end,
			function (seen) return view:changed_op(seen) end,
			function ()
				local msg = view:get(topics.summary())
				local payload = msg and msg.payload
				return payload and payload.state == 'waiting_for_hal' and payload or nil
			end,
			{ timeout = 0.5 })

		local apply_ep = bind_network_config_apply(scope, conn, calls)
		retain_network_config_status(conn, 'available')

		local summary = probe.wait_versioned_until('net apply after network-config becomes available',
			function () return view:version() end,
			function (seen) return view:changed_op(seen) end,
			function ()
				local msg = view:get(topics.summary())
				local payload = msg and msg.payload
				return payload and payload.state == 'running' and payload.apply.state == 'applied' and payload or nil
			end,
			{ timeout = 0.5 })
		eq(#calls, 1)
		eq(calls[1].intent.rev, 21)
		eq(calls[1].opts.generation, 1)
		eq(calls[1].opts.apply_id, 1)
		eq(summary.apply.last_applied_rev, 21)
		eq(summary.dependencies.network_config.status, 'available')
		ok(summary.dependencies and summary.dependencies.network_config, 'network_config dependency expected')
		eq(summary.dependencies.network_config.available, true)
		view:close()

		apply_ep:close()
		child:cancel('test complete')
		fibers.perform(child:join_op())
	end)
end

function tests.test_newer_pending_config_wins_when_capability_arrives()
	run_virtual_fibers.run_auto(function (scope)
		local b = busmod.new()
		local conn = b:connect()
		local writer = b:connect()
		local reader = b:connect()
		local calls = {}

		local child = start_service(scope, conn, { conn = conn, observe = false })
		local view = reader:retained_view(topics.summary())
		probe.wait_versioned_until('net ready to receive config',
			function () return view:version() end,
			function (seen) return view:changed_op(seen) end,
			function ()
				local msg = view:get(topics.summary())
				local payload = msg and msg.payload
				return payload and payload.state == 'waiting_for_config' and payload or nil
			end,
			{ timeout = 0.5 })

		writer:retain(topics.config(), { rev = 31, data = cfg() })
		local c2 = cfg()
		c2.segments.lan.vlan = 20
		writer:retain(topics.config(), { rev = 32, data = c2 })

		probe.wait_versioned_until('net records newest pending config before capability is available',
			function () return view:version() end,
			function (seen) return view:changed_op(seen) end,
			function ()
				local msg = view:get(topics.summary())
				local payload = msg and msg.payload
				return payload and payload.state == 'waiting_for_hal'
					and payload.config and payload.config.rev == 32
					and payload.stats.apply_started == 0
					and payload or nil
			end,
			{ timeout = 0.5 })

		local apply_ep = bind_network_config_apply(scope, conn, calls)
		retain_network_config_status(conn, 'available')

		local summary = probe.wait_versioned_until('net applies newest pending config',
			function () return view:version() end,
			function (seen) return view:changed_op(seen) end,
			function ()
				local msg = view:get(topics.summary())
				local payload = msg and msg.payload
				return payload and payload.state == 'running' and payload.apply.state == 'applied' and payload or nil
			end,
			{ timeout = 0.5 })
		eq(#calls, 1)
		eq(calls[1].intent.rev, 32)
		eq(calls[1].opts.generation, 2)
		eq(summary.generation, 2)
		eq(summary.apply.last_applied_rev, 32)
		view:close()

		apply_ep:close()
		child:cancel('test complete')
		fibers.perform(child:join_op())
	end)
end

function tests.test_no_route_apply_returns_to_pending_not_degraded()
	run_virtual_fibers.run_auto(function (scope)
		local b = busmod.new()
		local conn = b:connect()
		local reader = b:connect()
		local calls = {}

		retain_network_config_status(conn, 'available')
		local child = start_service(scope, conn, {
			conn = conn,
			config = cfg(),
			rev = 22,
			observe = false,
		})

		local view = reader:retained_view(topics.summary())
		local pending = probe.wait_versioned_until('net returns no_route apply to pending',
			function () return view:version() end,
			function (seen) return view:changed_op(seen) end,
			function ()
				local msg = view:get(topics.summary())
				local payload = msg and msg.payload
				return payload and payload.state == 'waiting_for_hal'
					and payload.apply.state == 'waiting_for_hal'
					and payload.stats.apply_started == 1
					and payload or nil
			end,
			{ timeout = 0.5 })
		eq(pending.ready, false)
		eq(pending.reason, 'network_config_unavailable')

		local apply_ep = bind_network_config_apply(scope, conn, calls)
		retain_network_config_status(conn, 'available')

		local summary = probe.wait_versioned_until('net retries pending apply after route returns',
			function () return view:version() end,
			function (seen) return view:changed_op(seen) end,
			function ()
				local msg = view:get(topics.summary())
				local payload = msg and msg.payload
				return payload and payload.state == 'running' and payload.apply.state == 'applied' and payload or nil
			end,
			{ timeout = 0.5 })
		eq(#calls, 1)
		eq(calls[1].intent.rev, 22)
		eq(summary.apply.last_applied_rev, 22)
		view:close()

		apply_ep:close()
		child:cancel('test complete')
		fibers.perform(child:join_op())
	end)
end

-- Applies fail while fails() is true. Returns a wait for the nth apply call.
local function start_with_failing_applies(scope, fails, partial)
	local b = busmod.new()
	local conn = b:connect()
	local calls = {}
	bind_network_config_apply(scope, conn, calls, function ()
		if fails() then
			return { ok = false, code = 500, reason = { ok = false, err = 'test failure', partial = partial } }
		end
		return { ok = true, reason = { ok = true, applied = true, changed = true } }
	end)
	retain_network_config_status(conn, 'available')
	local child = start_service(scope, conn, { conn = conn, observe = false, apply_retry_s = 0.01 })
	conn:retain(topics.config(), { rev = 1, data = cfg() })
	local function wait_calls(n, timeout)
		local deadline = fibers.now() + timeout
		while #calls < n and fibers.now() < deadline do fibers.perform(sleep.sleep_op(0.001)) end
		return #calls
	end
	return { conn = conn, child = child, wait_calls = wait_calls }
end

function tests.test_failed_first_apply_is_retried_until_it_works()
	run_virtual_fibers.run_auto(function (scope)
		local failing = true
		local h = start_with_failing_applies(scope, function () return failing end)
		-- 10+20+40+80+160 ms: past the limit that holds once an apply has worked.
		eq(h.wait_calls(6, 1), 6, 'a box with no working network keeps trying')
		failing = false
		eq(h.wait_calls(7, 1), 7, 'the next retry applies')
		eq(h.wait_calls(8, 2), 7, 'nothing to retry after success')
		h.child:cancel('test complete')
	end)
end

function tests.test_failed_apply_over_a_working_network_stops_retrying()
	run_virtual_fibers.run_auto(function (scope)
		local failing = false
		local h = start_with_failing_applies(scope, function () return failing end)
		eq(h.wait_calls(1, 1), 1)
		fibers.perform(sleep.sleep_op(0.005))
		failing = true
		h.conn:retain(topics.config(), { rev = 2, data = cfg() })
		eq(h.wait_calls(6, 2), 5, 'one apply and three retries')
		h.conn:retain(topics.config(), { rev = 3, data = cfg() })
		eq(h.wait_calls(10, 2), 9, 'a new config gets its own retries')
		h.child:cancel('test complete')
	end)
end

function tests.test_failed_shaping_on_an_activated_network_stops_retrying()
	run_virtual_fibers.run_auto(function (scope)
		local h = start_with_failing_applies(scope, function () return true end, true)
		eq(h.wait_calls(5, 2), 4, 'one apply and three retries')
		h.child:cancel('test complete')
	end)
end

function tests.test_new_config_replaces_a_waiting_apply_retry()
	run_virtual_fibers.run_auto(function (scope)
		local failing = true
		local h = start_with_failing_applies(scope, function () return failing end)
		eq(h.wait_calls(1, 1), 1)
		fibers.perform(sleep.sleep_op(0.005))
		failing = false
		h.conn:retain(topics.config(), { rev = 2, data = cfg() })
		eq(h.wait_calls(2, 0.004), 2)
		eq(h.wait_calls(3, 1), 2, 'the stale retry does nothing')
		h.child:cancel('test complete')
	end)
end

function tests.test_network_config_backend_failure_still_degrades()
	run_virtual_fibers.run_auto(function (scope)
		local b = busmod.new()
		local conn = b:connect()
		local reader = b:connect()
		local calls = {}

		local apply_ep = bind_network_config_apply(scope, conn, calls, function ()
			return {
				ok = false,
				code = 500,
				reason = { code = 'backend_failed', err = 'nft apply failed' },
			}
		end)
		retain_network_config_status(conn, 'available')

		local child = start_service(scope, conn, {
			conn = conn,
			config = cfg(),
			rev = 23,
			observe = false,
		})

		local view = reader:retained_view(topics.summary())
		local summary = probe.wait_versioned_until('net degrades on real network-config failure',
			function () return view:version() end,
			function (seen) return view:changed_op(seen) end,
			function ()
				local msg = view:get(topics.summary())
				local payload = msg and msg.payload
				return payload and payload.state == 'degraded' and payload or nil
			end,
			{ timeout = 0.5 })
		eq(summary.ready, false)
		eq(summary.apply.state, 'failed')
		contains(summary.reason, 'nft apply failed')
		eq(#calls, 1)
		view:close()

		apply_ep:close()
		child:cancel('test complete')
		fibers.perform(child:join_op())
	end)
end

function tests.test_observed_state_updates_model_and_drift()
	run_virtual_fibers.run_auto(function (scope)
		local mailbox = require 'fibers.mailbox'
		local b = busmod.new()
		local conn = b:connect()
		local reader = b:connect()
		local calls = {}
		local obs_tx, obs_rx = mailbox.new(8, { full = 'drop_oldest' })

		local hal = success_hal(calls)
		hal.open_observed_subscription = function () return obs_rx end
		hal.start_observation_op = function () return op.always({ ok = true, backend = 'test', watching = true }) end

		retain_network_config_status(conn, 'available')
		retain_network_state_status_payload(conn, {
			schema = 'devicecode.cap.status/1',
			state = 'running',
			available = true,
		})

		local child = start_service(scope, conn, {
			conn = conn,
			config = cfg(),
			rev = 19,
			hal = hal,
		})

		local observed = {
			schema = 'devicecode.net.observation/1',
			kind = 'snapshot_done',
			source = 'test',
			subject = 'network',
			observed = {
				schema = 'devicecode.net.observed/1',
				interfaces = {
					lan_bridge = { id = 'lan_bridge', enabled = true },
				},
				segments = {
					lan = { id = 'lan', interfaces = { 'lan_bridge' } },
				},
			},
		}
		obs_tx:send({ payload = observed })

		local view = reader:retained_view(topics.summary())
		local summary = probe.wait_versioned_until('net observed summary',
			function () return view:version() end,
			function (seen) return view:changed_op(seen) end,
			function ()
				local msg = view:get(topics.summary())
				return msg and msg.payload and msg.payload.stats and msg.payload.stats.observations == 1 and msg.payload or nil
			end,
			{ timeout = 0.5 })
		eq(summary.dependencies.network_state.status, 'running')
			eq(summary.dependencies.network_state.available, true)
		eq(summary.observed.last_subject, 'network')
		eq(summary.drift.converged, true)
		view:close()

		child:cancel('test complete')
		fibers.perform(child:join_op())
	end)
end


function tests.test_wan_speedtests_wait_for_multiwan_observation()
	run_virtual_fibers.run_auto(function (scope)
		local mailbox = require 'fibers.mailbox'
		local b = busmod.new()
		local conn = b:connect()
		local reader = b:connect()
		local calls = {}
		local speedtests = {}
		local obs_tx, obs_rx = mailbox.new(8, { full = 'drop_oldest' })
		local hal = success_hal(calls)
		hal.speedtest_op = function (_, req)
			speedtests[#speedtests + 1] = req
			return op.always({ ok = true, interface = req.interface, peak_mbps = 10 })
		end
		hal.open_observed_subscription = function () return obs_rx end
		hal.start_observation_op = function () return op.always({ ok = true, backend = 'test', watching = true }) end

		local c = cfg()
		c.wan = {
			load_balancing = { policy = 'balanced', speedtests = true },
			members = {
				wan_a = { interface = 'wan_a', mwan_metric = 1, weight = 1 },
			},
		}
		c.interfaces.wan_a = { kind = 'ethernet', role = 'wan', segment = 'wan', endpoint = { ifname = 'eth1' }, addressing = { ipv4 = { mode = 'dhcp' } } }
		c.segments.wan = { kind = 'wan', firewall = { zone = 'wan' } }

		retain_network_config_status(conn, 'available')
		retain_network_state_status_payload(conn, {
			schema = 'devicecode.cap.status/1',
			state = 'running',
			available = true,
		})
		local skipped_sub = reader:subscribe({ 'obs', 'v1', 'net', 'event', 'speedtest_skipped' }, { queue_len = 8, full = 'drop_oldest' })

		local child = start_service(scope, conn, { conn = conn, config = c, rev = 21, hal = hal })
		local which, msg = fibers.perform(op.named_choice({
			event = skipped_sub:recv_op(),
			timeout = sleep.sleep_op(0.5),
		}))
		ok(which == 'event' and msg and msg.payload, 'expected speedtest skip event')
		eq(msg.payload.reason, 'waiting_for_observation')
		eq(msg.payload.backhaul_status, 'missing')
		eq(#speedtests, 0, 'speedtest should wait for observed multiwan status')

		obs_tx:send({ payload = {
			schema = 'devicecode.net.observation/1',
			kind = 'snapshot_done',
			source = 'test',
			subject = 'network',
			observed = {
				multiwan = {
					interfaces_by_semantic = {
						wan_a = { interface = 'wan_a', state = 'online', online = true, usable = true },
					},
				},
				live = { interfaces = {
					wan_a = { ipv4 = { { address = '203.0.113.10' } } },
				} },
			},
		} })

		ok(probe.wait_until(function () return #speedtests == 1 end, { timeout = 0.5 }), 'speedtest should start after observation')
		skipped_sub:unsubscribe()
		child:cancel('test complete')
		fibers.perform(child:join_op())
	end)
end


function tests.test_wan_members_trigger_speedtests_and_live_weights()
	run_virtual_fibers.run_auto(function (scope)
		local mailbox = require 'fibers.mailbox'
		local b = busmod.new()
		local conn = b:connect()
		local reader = b:connect()
		local calls = {}
		local speedtests = {}
		local weights = {}
		local obs_tx, obs_rx = mailbox.new(8, { full = 'drop_oldest' })
		local hal = success_hal(calls)
		hal.speedtest_op = function (_, req)
			speedtests[#speedtests + 1] = req
			local mbps = req.interface == 'wan_a' and 80 or 20
			return op.always({ ok = true, interface = req.interface, device = req.device, peak_mbps = mbps, data_mib = 1, duration_s = 0.1 })
		end
		hal.apply_live_weights_op = function (_, req)
			weights[#weights + 1] = req
			return op.always({ ok = true, changed = true, applied = true })
		end
		hal.open_observed_subscription = function () return obs_rx end
		hal.start_observation_op = function () return op.always({ ok = true, backend = 'test', watching = true }) end

		local c = cfg()
		c.wan = {
			load_balancing = { policy = 'balanced', speedtests = true },
			members = {
				wan_a = { interface = 'wan_a', mwan_metric = 1, weight = 1 },
				wan_b = { interface = 'wan_b', mwan_metric = 1, weight = 1 },
			},
		}
		c.interfaces.wan_a = { kind = 'ethernet', role = 'wan', segment = 'wan', endpoint = { ifname = 'eth1' }, addressing = { ipv4 = { mode = 'dhcp' } } }
		c.interfaces.wan_b = { kind = 'cellular', role = 'wan', segment = 'wan', endpoint = { ifname = 'wwan1' }, addressing = { ipv4 = { mode = 'dhcp' } } }
		c.segments.wan = { kind = 'wan', firewall = { zone = 'wan' } }

		retain_network_config_status(conn, 'available')
		retain_network_state_status_payload(conn, {
			schema = 'devicecode.cap.status/1',
			state = 'running',
			available = true,
		})
		local metric_sub = reader:subscribe({ 'obs', 'v1', 'net', 'metric', 'speedtest' }, { queue_len = 8, full = 'drop_oldest' })

		local child = start_service(scope, conn, { conn = conn, config = c, rev = 20, hal = hal })
		obs_tx:send({ payload = {
			schema = 'devicecode.net.observation/1',
			kind = 'snapshot_done',
			source = 'test',
			subject = 'network',
			observed = {
				multiwan = {
					interfaces_by_semantic = {
						wan_a = { interface = 'wan_a', state = 'online', online = true, usable = true },
						wan_b = { interface = 'wan_b', state = 'online', online = true, usable = true },
					},
				},
				live = { interfaces = {
					wan_a = { ipv4 = { { address = '203.0.113.10' } } },
					wan_b = { ipv4 = { { address = '10.1.2.3' } } },
				} },
			},
		} })

		local view = reader:retained_view(topics.domain('wan_runtime'))
		local runtime = probe.wait_versioned_until('net wan runtime weights',
			function () return view:version() end,
			function (seen) return view:changed_op(seen) end,
			function ()
				local msg = view:get(topics.domain('wan_runtime'))
				local payload = msg and msg.payload
				return payload and payload.live_weights and payload.live_weights.state == 'applied' and payload or nil
			end,
			{ timeout = 1.0 })
		ok(#speedtests >= 2, 'expected every WAN member to be speed-tested')
		ok(#weights >= 1, 'expected live weight apply')
		local members = runtime.live_weights.members
		ok(type(members) == 'table' and #members >= 2, 'members expected')
		local seen = {}
		for _ = 1, 2 do
			local which, msg = fibers.perform(op.named_choice({
				metric = metric_sub:recv_op(),
				timeout = sleep.sleep_op(0.2),
			}))
			ok(which == 'metric' and msg and msg.payload, 'expected speedtest metric')
			local ns = msg.payload.namespace
			ok(type(ns) == 'table', 'speedtest metric namespace expected')
			eq(ns[1], 'net')
			eq(ns[3], 'speedtest')
			seen[ns[2]] = msg.payload.value
		end
		eq(seen.wan_a, 80)
		eq(seen.wan_b, 20)
		metric_sub:unsubscribe()
		view:close()
		child:cancel('test complete')
		fibers.perform(child:join_op())
	end)
end


local function active_scope_cfg(speedtest_opts, members)
	local c = cfg()
	-- These tests drive re-tests seconds apart, so the hourly cap is off unless set.
	local sp = { enabled = true, scope = 'active', min_interval_s = 0 }
	for k, v in pairs(speedtest_opts or {}) do sp[k] = v end
	c.wan = {
		load_balancing = { policy = 'balanced', speedtests = sp },
		members = members or {
			wan_a = { interface = 'wan_a', mwan_metric = 1, weight = 1 },
			wan_b = { interface = 'wan_b', mwan_metric = 2, weight = 1 },
		},
	}
	local dhcp = { ipv4 = { mode = 'dhcp' } }
	c.interfaces.wan_a = { kind = 'ethernet', role = 'wan', segment = 'wan',
		endpoint = { ifname = 'eth1' }, addressing = dhcp }
	c.interfaces.wan_b = { kind = 'cellular', role = 'wan', segment = 'wan',
		endpoint = { ifname = 'wwan1' }, addressing = dhcp }
	c.segments.wan = { kind = 'wan', firewall = { zone = 'wan' } }
	return c
end

local function start_active_scope_service(scope, speedtest_opts, service_params)
	local mailbox = require 'fibers.mailbox'
	local b = busmod.new()
	local conn = b:connect()
	local h = { speedtests = {}, weights = {}, reader = b:connect(), fail_next = false, rev = 22,
		addresses = { wan_a = '203.0.113.10', wan_b = '10.1.2.3' },
		-- Like the OpenWrt HAL, results may name the generated interface.
		hal_names = {} }
	local obs_tx, obs_rx = mailbox.new(8, { full = 'drop_oldest' })
	local hal = success_hal({})
	hal.speedtest_op = function (_, req)
		h.speedtests[#h.speedtests + 1] = { interface = req.interface, at = fibers.now() }
		if h.fail_next then
			h.fail_next = false
			return op.always({ ok = false, err = 'test_failure', interface = req.interface })
		end
		return op.always({ ok = true, interface = h.hal_names[req.interface] or req.interface, device = req.device,
			peak_mbps = 10, data_mib = 1, duration_s = 0.1 })
	end
	hal.apply_live_weights_op = function (_, req)
		h.weights[#h.weights + 1] = req
		return op.always({ ok = true, changed = true, applied = true })
	end
	hal.open_observed_subscription = function () return obs_rx end
	hal.start_observation_op = function () return op.always({ ok = true, backend = 'test', watching = true }) end
	retain_network_config_status(conn, 'available')
	retain_network_state_status_payload(conn, { schema = 'devicecode.cap.status/1', state = 'running', available = true })
	local params = { conn = conn, config = active_scope_cfg(speedtest_opts), rev = h.rev, hal = hal }
	for k, v in pairs(service_params or {}) do params[k] = v end
	h.child = start_service(scope, conn, params)
	function h.reconfigure(opts, members)
		h.rev = h.rev + 1
		conn:retain(topics.config(), { rev = h.rev, data = active_scope_cfg(opts, members) })
	end
	function h.observe(a_online, b_online)
		obs_tx:send({ payload = {
			schema = 'devicecode.net.observation/1',
			kind = 'snapshot_done', source = 'test', subject = 'network',
			observed = {
				multiwan = { interfaces_by_semantic = {
					wan_a = { interface = 'wan_a', state = a_online and 'online' or 'offline', online = a_online, usable = a_online },
					wan_b = { interface = 'wan_b', state = b_online and 'online' or 'offline', online = b_online, usable = b_online },
				} },
				live = { interfaces = {
					wan_a = { ipv4 = { { address = h.addresses.wan_a } } },
					wan_b = { ipv4 = { { address = h.addresses.wan_b } } },
				} },
			},
		} })
	end
	function h.tested(n, timeout)
		return probe.wait_until(function () return #h.speedtests >= n end, { timeout = timeout or 0.5 })
	end
	function h.stop()
		h.child:cancel('test complete')
		fibers.perform(h.child:join_op())
	end
	return h
end

function tests.test_active_scope_speedtests_follow_failover_without_weights()
	run_virtual_fibers.run_auto(function (scope)
		local h = start_active_scope_service(scope, { interval_s = 1 })
		local reader = h.reader
		local sub_opts = { queue_len = 8, full = 'drop_oldest' }
		local metric_sub = reader:subscribe({ 'obs', 'v1', 'net', 'metric', 'speedtest' }, sub_opts)
		local changed_sub = reader:subscribe({ 'obs', 'v1', 'net', 'event', 'active_uplink_changed' }, sub_opts)
		local backhaul_view = reader:retained_view(topics.domain('backhaul'))
		local function wait_active(id)
			return probe.wait_versioned_until('net active uplink ' .. id,
				function () return backhaul_view:version() end,
				function (seen) return backhaul_view:changed_op(seen) end,
				function ()
					local msg = backhaul_view:get(topics.domain('backhaul'))
					local a = msg and msg.payload and msg.payload.active_uplink
					return a and a.uplink_id == id and a or nil
				end,
				{ timeout = 1.0 })
		end

		h.observe(true, true)
		local active = wait_active('wan_a')
		eq(active.status, 'uplink')
		ok(h.tested(1), 'active uplink should be tested')
		eq(h.speedtests[1].interface, 'wan_a')
		local which, msg = fibers.perform(op.named_choice({ metric = metric_sub:recv_op(), timeout = sleep.sleep_op(0.5) }))
		ok(which == 'metric' and msg and msg.payload, 'speedtest telemetry expected')
		eq(msg.payload.namespace[2], 'wan_a')
		eq(msg.payload.value, 10)

		-- WAN fails over to the modem: the modem is now tested.
		h.observe(false, true)
		wait_active('wan_b')
		ok(h.tested(2), 'failover should re-test')
		eq(h.speedtests[2].interface, 'wan_b')
		local seen_change = false
		for _ = 1, 3 do
			local cwhich, cmsg = fibers.perform(op.named_choice({ ev = changed_sub:recv_op(), timeout = sleep.sleep_op(0.3) }))
			if cwhich ~= 'ev' then break end
			if cmsg.payload and cmsg.payload.uplink_id == 'wan_b' and cmsg.payload.previous_uplink_id == 'wan_a' then
				seen_change = true
			end
		end
		ok(seen_change, 'active_uplink_changed event from wan_a to wan_b expected')

		-- interval_s re-tests the uplink still carrying traffic, with no new observation.
		ok(h.tested(3, 2.5), 'interval should re-test')
		eq(h.speedtests[3].interface, 'wan_b')
		for i = 2, #h.speedtests do
			if h.speedtests[i].interface == 'wan_a' then fail('standby WAN must not be tested after failover') end
		end
		eq(#h.weights, 0, 'active scope must never apply live weights')

		metric_sub:unsubscribe()
		changed_sub:unsubscribe()
		backhaul_view:close()
		h.stop()
	end)
end

function tests.test_active_scope_interval_timer_follows_the_latest_result()
	run_virtual_fibers.run_auto(function (scope)
		-- Re-test on every change of active uplink, so a failback re-test lands
		-- while the first interval timer is still pending.
		local h = start_active_scope_service(scope, { interval_s = 1, failover_retest_min_s = 0 })
		h.observe(true, true)
		ok(h.tested(1), 'active WAN tested')
		sleep.sleep(0.3)
		h.observe(false, true)
		ok(h.tested(2), 'failover re-test')
		sleep.sleep(0.3)
		h.observe(true, true)
		ok(h.tested(3), 'failback re-test')
		eq(h.speedtests[3].interface, 'wan_a')
		-- The interval runs from the failback result, not the first one.
		ok(h.tested(4, 2.0), 'interval re-test after the latest result')
		eq(h.speedtests[4].interface, 'wan_a')
		local gap = h.speedtests[4].at - h.speedtests[3].at
		ok(gap >= 0.9, 'interval measured from the latest result, got ' .. tostring(gap))
		eq(#h.weights, 0)
		h.stop()
	end)
end


function tests.test_switching_to_active_scope_with_a_fresh_result_still_retests_on_interval()
	run_virtual_fibers.run_auto(function (scope)
		local h = start_active_scope_service(scope, { scope = 'all', interval_s = 1 })
		h.observe(true, true)
		ok(h.tested(2), 'scope all tests both uplinks')
		h.reconfigure({ interval_s = 1 })
		h.observe(true, true)
		ok(h.tested(3, 2.5), 'the cached result must still expire into an interval re-test')
		eq(h.speedtests[3].interface, 'wan_a')
		h.stop()
	end)
end

function tests.test_raising_interval_rearms_the_timer_for_the_cached_result()
	run_virtual_fibers.run_auto(function (scope)
		local h = start_active_scope_service(scope, { interval_s = 1 })
		h.observe(true, true)
		ok(h.tested(1), 'active WAN tested')
		sleep.sleep(0.3)
		h.reconfigure({ interval_s = 2 })
		h.observe(true, true)
		sleep.sleep(1.2)
		eq(#h.speedtests, 1, 'the old one-second timer must not re-test a result that is still fresh')
		ok(h.tested(2, 1.5), 'the timer must be re-armed for the new interval')
		eq(h.speedtests[2].interface, 'wan_a')
		h.stop()
	end)
end

function tests.test_failure_retry_is_not_held_back_by_a_later_interval_timer()
	run_virtual_fibers.run_auto(function (scope)
		local h = start_active_scope_service(scope, { interval_s = 3, retry_after_s = 1 })
		h.observe(true, true)
		ok(h.tested(1), 'active WAN tested')
		-- A new address re-tests the path; that test fails.
		h.fail_next = true
		h.addresses.wan_a = '198.51.100.7'
		h.observe(true, true)
		ok(h.tested(2), 'path change re-test')
		ok(h.tested(3, 2.0), 'failure retry must not wait for the interval timer')
		local gap = h.speedtests[3].at - h.speedtests[2].at
		ok(gap < 1.8, 'retry should follow retry_after_s, waited ' .. tostring(gap))
		h.stop()
	end)
end

function tests.test_address_change_retest_waits_for_the_minimum_interval()
	run_virtual_fibers.run_auto(function (scope)
		local h = start_active_scope_service(scope, { interval_s = 60, min_interval_s = 2 })
		h.observe(true, true)
		ok(h.tested(1), 'active WAN tested')
		h.addresses.wan_a = '198.51.100.7'
		h.observe(true, true)
		ok(not h.tested(2, 1.0), 'a new address within min_interval_s must not re-test')
		ok(h.tested(2, 2.0), 'the held-back re-test runs once min_interval_s has passed')
		local gap = h.speedtests[2].at - h.speedtests[1].at
		ok(gap >= 2, 're-test came after ' .. tostring(gap) .. ' s')
		h.stop()
	end)
end

function tests.test_reenabling_an_uplink_does_not_bypass_the_minimum_interval()
	run_virtual_fibers.run_auto(function (scope)
		local opts = { interval_s = 60, min_interval_s = 3600 }
		local h = start_active_scope_service(scope, opts)
		h.observe(true, true)
		ok(h.tested(1), 'active WAN tested')
		eq(h.speedtests[1].interface, 'wan_a')
		h.reconfigure(opts, {
			wan_a = { interface = 'wan_a', mwan_metric = 1, weight = 1, enabled = false },
			wan_b = { interface = 'wan_b', mwan_metric = 2, weight = 1 },
		})
		h.observe(true, true)
		ok(h.tested(2, 1.0), 'traffic moves to wan_b, which is tested')
		eq(h.speedtests[2].interface, 'wan_b')
		h.reconfigure(opts)
		h.observe(true, true)
		ok(not h.tested(3, 1.0), 'wan_a re-enabled within the hour must not be re-tested')
		h.stop()
	end)
end

function tests.test_failover_within_the_minimum_interval_keeps_the_fresh_result()
	run_virtual_fibers.run_auto(function (scope)
		local h = start_active_scope_service(scope,
			{ interval_s = 60, min_interval_s = 3, failover_retest_min_s = 0 })
		h.observe(true, true)
		ok(h.tested(1), 'active WAN tested')
		eq(h.speedtests[1].interface, 'wan_a')
		h.observe(false, true)
		ok(h.tested(2, 1.0), 'failover to wan_b is tested')
		eq(h.speedtests[2].interface, 'wan_b')
		h.observe(true, true)
		h.observe(false, true)
		h.observe(true, true)
		ok(not h.tested(3, 5.0), 'flapping within the window keeps the fresh results')
		h.stop()
	end)
end

function tests.test_apply_that_moves_the_active_uplink_reports_the_change()
	run_virtual_fibers.run_auto(function (scope)
		local h = start_active_scope_service(scope, { interval_s = 60 })
		local sub = h.reader:subscribe({ 'obs', 'v1', 'net', 'event', 'active_uplink_changed' },
			{ queue_len = 8, full = 'drop_oldest' })
		h.observe(true, true)
		ok(h.tested(1), 'active WAN tested')
		h.reconfigure({ interval_s = 60 }, {
			wan_a = { interface = 'wan_a', mwan_metric = 1, weight = 1, enabled = false },
			wan_b = { interface = 'wan_b', mwan_metric = 2, weight = 1 },
		})
		local seen = false
		for _ = 1, 6 do
			local which, msg = fibers.perform(op.named_choice({ ev = sub:recv_op(), timeout = sleep.sleep_op(0.4) }))
			if which ~= 'ev' then break end
			if msg.payload and msg.payload.uplink_id == 'wan_b' then seen = true; break end
		end
		ok(seen, 'disabling the active member must report the move to wan_b')
		sub:unsubscribe()
		h.stop()
	end)
end


function tests.test_failure_retry_is_not_lost_behind_an_earlier_interval_timer()
	run_virtual_fibers.run_auto(function (scope)
		local h = start_active_scope_service(scope, { interval_s = 1, retry_after_s = 2 })
		h.observe(true, true)
		ok(h.tested(1), 'active WAN tested')
		sleep.sleep(0.3)
		h.fail_next = true
		h.addresses.wan_a = '198.51.100.7'
		h.observe(true, true)
		ok(h.tested(2), 'path change re-test fails')
		-- The interval timer fires first and finds the retry not yet due; the
		-- retry must still run once retry_after_s has passed.
		ok(h.tested(3, 3.5), 'failure retry must survive an earlier interval wake-up')
		local gap = h.speedtests[3].at - h.speedtests[2].at
		ok(gap >= 1.5, 'retry must still honour retry_after_s, ran after ' .. tostring(gap))
		h.stop()
	end)
end


function tests.test_every_backhaul_mode_retests_each_backhaul_on_its_interval_without_weights()
	run_virtual_fibers.run_auto(function (scope)
		local h = start_active_scope_service(scope, { scope = 'all', live_weights = false, interval_s = 1 })
		local function times(iface)
			local out = {}
			for _, t in ipairs(h.speedtests) do if t.interface == iface then out[#out + 1] = t.at end end
			return out
		end
		h.observe(true, false)
		ok(h.tested(1), 'the active backhaul is tested')
		eq(h.speedtests[1].interface, 'wan_a')
		-- The standby comes online half a second later, so its result expires on
		-- its own schedule rather than alongside the active backhaul's.
		sleep.sleep(0.5)
		h.observe(true, true)
		ok(h.tested(2), 'the standby backhaul is tested')
		eq(h.speedtests[2].interface, 'wan_b')
		-- No further observations: each backhaul's own timer must bring it back.
		ok(probe.wait_until(function () return #times('wan_b') >= 2 end, { timeout = 2.5 }), 'standby re-tested')
		local b = times('wan_b')
		ok(b[2] - b[1] < 1.4, 'standby re-tested on its own interval, took ' .. tostring(b[2] - b[1]))
		ok(#times('wan_a') >= 2, 'active re-tested')
		eq(#h.weights, 0, 'weights are never applied')
		h.stop()
	end)
end

function tests.test_active_uplink_and_speedtest_in_use_telemetry()
	run_virtual_fibers.run_auto(function (scope)
		local h = start_active_scope_service(scope, { scope = 'all', live_weights = false, interval_s = 60 })
		local sub_opts = { queue_len = 16, full = 'drop_oldest' }
		local active_sub = h.reader:subscribe({ 'obs', 'v1', 'net', 'metric', 'active_uplink' }, sub_opts)
		local in_use_sub = h.reader:subscribe({ 'obs', 'v1', 'net', 'metric', 'speedtest_in_use' }, sub_opts)
		local function next_payload(sub)
			local which, msg = fibers.perform(op.named_choice({ ev = sub:recv_op(), timeout = sleep.sleep_op(0.5) }))
			return which == 'ev' and msg and msg.payload or nil
		end

		h.observe(true, true)
		local active = ok(next_payload(active_sub), 'active_uplink metric expected')
		eq(active.value, 'wan_a')
		eq(active.namespace[1], 'net')
		eq(active.namespace[2], 'active_uplink')
		ok(h.tested(2), 'both backhauls tested')
		local tags = {}
		for _ = 1, 2 do
			local p = ok(next_payload(in_use_sub), 'speedtest_in_use metric expected')
			eq(p.namespace[1], 'net')
			eq(p.namespace[3], 'speedtest_in_use')
			tags[p.namespace[2]] = p.value
		end
		eq(tags.wan_a, true, 'the active backhaul was tested in use')
		eq(tags.wan_b, false, 'the standby backhaul was tested on standby')

		-- The value is also re-sent with each speedtest; skip those repeats.
		local function next_change(from)
			for _ = 1, 10 do
				local p = next_payload(active_sub)
				if not p then return nil end
				if p.value ~= from then return p end
			end
		end
		h.observe(false, true)
		local moved = ok(next_change('wan_a'), 'active_uplink metric on failover')
		eq(moved.value, 'wan_b')
		h.observe(false, false)
		local none = ok(next_change('wan_b'), 'active_uplink metric when nothing is online')
		eq(none.value, 'last_resort')

		active_sub:unsubscribe()
		in_use_sub:unsubscribe()
		h.stop()
	end)
end


function tests.test_speedtest_and_active_uplink_telemetry_share_product_interface_names()
	run_virtual_fibers.run_auto(function (scope)
		local h = start_active_scope_service(scope, { scope = 'all', live_weights = false, interval_s = 60 })
		h.hal_names.wan_b = 'genb1234'
		local sub_opts = { queue_len = 16, full = 'drop_oldest' }
		local speed_sub = h.reader:subscribe({ 'obs', 'v1', 'net', 'metric', 'speedtest' }, sub_opts)
		local active_sub = h.reader:subscribe({ 'obs', 'v1', 'net', 'metric', 'active_uplink' }, sub_opts)
		local function drain(sub)
			local out = {}
			while true do
				local which, msg = fibers.perform(op.named_choice({ ev = sub:recv_op(), timeout = sleep.sleep_op(0.3) }))
				if which ~= 'ev' then return out end
				out[#out + 1] = msg.payload
			end
		end
		h.observe(false, true)
		ok(h.tested(1), 'the modem is tested')
		local names = {}
		for _, p in ipairs(drain(speed_sub)) do names[p.namespace[2]] = true end
		ok(names.wan_b, 'speedtest namespace uses the product interface')
		eq(names.genb1234, nil, 'not the generated OpenWrt name')
		local actives = drain(active_sub)
		ok(#actives >= 1 and actives[#actives].value == 'wan_b', 'active_uplink names the same interface')
		speed_sub:unsubscribe()
		active_sub:unsubscribe()
		h.stop()
	end)
end

function tests.test_active_uplink_telemetry_is_refreshed_with_each_speedtest()
	run_virtual_fibers.run_auto(function (scope)
		-- The metrics service drops samples that arrive before it is configured,
		-- so a value sent only on change could be lost until the next failover.
		local h = start_active_scope_service(scope, { scope = 'all', live_weights = false, interval_s = 60 })
		local active_sub = h.reader:subscribe({ 'obs', 'v1', 'net', 'metric', 'active_uplink' },
			{ queue_len = 16, full = 'drop_oldest' })
		h.observe(true, true)
		ok(h.tested(2), 'both backhauls tested')
		local values = {}
		while true do
			local which, msg = fibers.perform(op.named_choice({ ev = active_sub:recv_op(), timeout = sleep.sleep_op(0.3) }))
			if which ~= 'ev' then break end
			values[#values + 1] = msg.payload.value
		end
		ok(#values >= 3, 'sent on change and again with each speedtest, got ' .. #values)
		for _, v in ipairs(values) do eq(v, 'wan_a') end
		active_sub:unsubscribe()
		h.stop()
	end)
end


function tests.test_active_uplink_telemetry_is_refreshed_without_speedtests()
	run_virtual_fibers.run_auto(function (scope)
		-- Every backhaul offline: no speedtest runs, so the value must still be
		-- re-sent on its own in case metrics dropped the first one at startup.
		local h = start_active_scope_service(scope, { scope = 'all', live_weights = false, interval_s = 60 },
			{ active_uplink_refresh_s = 0.2 })
		local active_sub = h.reader:subscribe({ 'obs', 'v1', 'net', 'metric', 'active_uplink' },
			{ queue_len = 16, full = 'drop_oldest' })
		h.observe(false, false)
		local values = {}
		local deadline = fibers.now() + 1.0
		while fibers.now() < deadline do
			local which, msg = fibers.perform(op.named_choice({ ev = active_sub:recv_op(), timeout = sleep.sleep_op(0.3) }))
			if which == 'ev' then values[#values + 1] = msg.payload.value end
		end
		eq(#h.speedtests, 0, 'nothing is online to test')
		ok(#values >= 3, 'refreshed without speedtests, got ' .. #values)
		for _, v in ipairs(values) do eq(v, 'last_resort') end
		active_sub:unsubscribe()
		h.stop()
	end)
end

return tests
