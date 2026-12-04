local op = require 'fibers.op'
local run = require 'tests.support.run_virtual_fibers'
local runner = require 'services.hal.managers.wired.provider_runner'
local metrics = require 'services.wired.metrics'
local T = {}
function T.unrelated_success_does_not_resurrect_failed_legacy_groups()
	run.run_auto(function(scope)
		local bad, status = false, nil
		local r = assert(runner.new({ provider_id = 'switch', provider_name = 'rtl8380m_http',
			parent_scope = scope, poll_plan = {}, backend = {
				observe_groups_op = function(_, req)
					if bad then return op.always({ ok = false, err = 'HTTP unavailable' }) end
					return op.always({ ok = true, groups = req.groups, status = { available = true, state = 'available' } })
				end }, emit_state = function(_, key, value) if key == 'status' then status = value end; return true end }))
		local function observe(groups) r:handle_request({ verb = 'observe_groups', opts = { groups = groups } }) end
		observe({ 'panel', 'poe', 'counters' })
		bad = true; observe({ 'panel', 'poe', 'counters' })
		bad = false; observe({ 'vlan' })
		assert(status.errors and status.errors.counters and status.errors.poe, 'unrelated success must preserve errors')
		observe({ 'panel' })
		assert(status.available and status.errors.counters and not status.errors.panel)
		local values = {}
		local svc = { obs_metric = function(_, _, payload) values[table.concat(payload.namespace, '.')] = payload.value end }
		metrics.emit(svc, { surfaces = { p = { source = { component = 'switch' },
			availability = { state = 'available' }, poe = { power_mw = 3000 } } },
			counters = { p = { counters = { rx = { bytes = 100 }, sampled_at = 1 } } },
			observations = { switch = { status = status, power = { poe = { temperature_c = 40 } },
				topology = { lldp_neighbor = {} } } } }, metrics.new(), 500)
		assert(values['wired.p.counters.available'] == false)
		assert(values['wired.p.poe.power_mw'] == nil and values['wired.switch.power.poe.temperature_c'] == nil)
		observe({ 'counters', 'poe' })
		assert(next(status.errors or {}) == nil, 'only successful groups clear their errors')
		r:terminate('done')
	end)
end
return T
