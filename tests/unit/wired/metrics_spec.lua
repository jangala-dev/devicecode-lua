local metrics = require 'services.wired.metrics'
local T = {}

function T.counter_baselines_wraps_resets_and_missing_samples()
	local a, rate = metrics.step(nil, 4294967290, 32, 1)
	assert(a.total == 0 and rate == nil)
	a, rate = metrics.step(a, 5, 32, 6)
	assert(a.total == 11 and rate == 11 / 5)
	a = metrics.step(a, 1, 32, 11)
	assert(a.total == 11, 'reset must not become a huge wrap')
	a.stale = true
	a, rate = metrics.step(a, 5000, 32, 16)
	assert(a.total == 11 and rate == nil, 'missing samples require a fresh baseline')
	a = metrics.step(a, 5010, 32, 21)
	assert(a.total == 21)
	local long_gap = { raw = 4294967290, total = 0, at = 0 }
	assert(metrics.step(long_gap, 5, 32, 120).total == 0, 'ambiguous wrap must not invent traffic')
end

local function capture()
	local values = {}
	return { obs_metric = function(_, name, payload)
		values[table.concat(payload.namespace, '.')] = { name = name, value = payload.value }
	end }, values
end
local function snapshot()
	return {
		surfaces = { p = { source = { component = 'switch', observed_surface = 'lan1' },
			availability = { state = 'available' }, link = { state = 'up', speed_mbps = 1000,
				flow_control = { rx = true, tx = false }, admin_enabled = false },
			observed = { attachment = { mode = 'access', pvid = 32, vlans = { 32 } } } } },
		counters = { p = { counters = { rx = { bytes = 100 }, sampled_at = 1, widths = { ['rx.bytes'] = 64 } } } },
		observations = { switch = { status = { available = true }, topology = { lldp_neighbor = { lan1 = 'AP' } } } },
	}
end
function T.scalar_observations_reach_common_names_without_inventing_switch_sensors()
	local svc, values = capture()
	local snap, state = snapshot(), metrics.new()
	metrics.emit(svc, snap, state, 1)
	assert(values['wired.p.rx.bytes'].name == 'wired_counter' and values['wired.p.rx.bytes'].value == 0)
	assert(values['wired.p.link.speed_mbps'].value == 1000)
	assert(values['wired.p.link.flow_control.rx'].value == true)
	assert(values['wired.p.link.flow_control.tx'].value == false)
	assert(values['wired.p.link.admin_enabled'].value == false)
	assert(values['wired.p.vlan.pvid'].value == 32)
	assert(values['wired.switch.lldp_neighbors'].value:find('AP'))
	assert(not values['wired.switch.power.poe.temperature_c'])
	assert(not values['wired.p.widths.rx.bytes'] and not values['wired.p.sampled_at'])
	snap.counters.p.counters.rx.bytes, snap.counters.p.counters.sampled_at = 150, 6
	metrics.emit(svc, snap, state, 6)
	assert(values['wired.p.rx.bytes'].value == 50)
	assert(values['wired.p.rx.bytes_per_second'].value == 10)
	snap.counters = {}
	metrics.emit(svc, snap, state, 11)
	assert(values['wired.p.counters.available'].value == false)
	snap.counters = { p = { counters = { rx = { bytes = 9000 }, sampled_at = 16 } } }
	metrics.emit(svc, snap, state, 16)
	assert(values['wired.p.rx.bytes'].value == 50, 'recovery must preserve producer totals and skip unknown gap')
	snap.observations.switch.topology.lldp_neighbor = {}
	metrics.emit(svc, snap, state, 17)
	assert(values['wired.switch.lldp_neighbors'].value == '{}', 'expired neighbors must clear')
	snap.surfaces = {}; metrics.emit(svc, snap, state, 18)
	assert(next(state.counters) == nil)
end
function T.bigbox_sensor_and_poe_observations_are_preserved()
	local svc, values = capture()
	local snap = snapshot()
	snap.surfaces.p.poe = { enabled = true, power_mw = 5000 }
	snap.observations.switch.runtime = { cpu = { utilisation_pct = 12 }, memory = { utilisation_pct = 35 } }
	snap.observations.switch.power = { poe = { temperature_c = 41, total_power_w = 5 } }
	snap.observations.switch.identity = { model = 'RTL8380M' }
	metrics.emit(svc, snap, metrics.new(), 1)
	assert(values['wired.p.poe.power_mw'].value == 5000)
	assert(values['wired.switch.runtime.cpu.utilisation_pct'].value == 12)
	assert(values['wired.switch.runtime.memory.utilisation_pct'].value == 35)
	assert(values['wired.switch.power.poe.temperature_c'].value == 41)
	assert(values['wired.switch.identity.model'].value == 'RTL8380M')
end
return T
