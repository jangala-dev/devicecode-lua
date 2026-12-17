local op = require 'fibers.op'
local run = require 'tests.support.run_virtual_fibers'
local runner = require 'services.hal.managers.wired.provider_runner'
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
		observe({ 'counters', 'poe' })
		assert(next(status.errors or {}) == nil, 'only successful groups clear their errors')
		r:terminate('done')
	end)
end
function T.initial_legacy_failure_recovers_with_complete_observation()
	run.run_auto(function(scope)
		local bad, emitted = true, {}
		local r = assert(runner.new({ provider_id = 'switch', provider_name = 'rtl8380m_http',
			parent_scope = scope, poll_plan = {}, backend = {
				observe_groups_op = function()
					if bad then return op.always({ ok = false, err = 'startup failure' }) end
					return op.always({ ok = true, status = { available = true, state = 'available' },
						identity = { model = 'RTL8380M' }, runtime = { uptime = 10 },
						power = { available = true }, counters = { GE1 = { rx_bytes = 42 } },
						topology = { neighbours = {} }, surfaces = { GE1 = { link = { state = 'up' } } } })
				end }, emit_state = function(_, key, value) emitted[key] = value; return true end }))
		r:handle_request({ verb = 'observe_groups', opts = { groups = { 'snapshot' } } })
		assert(emitted.status.available == false)
		bad = false
		r:handle_request({ verb = 'observe_groups', opts = { groups = { 'snapshot' } } })
		assert(emitted.status.available and next(emitted.status.errors) == nil)
		assert(emitted.surfaces.surfaces.GE1.link.state == 'up')
		assert(emitted.identity.model == 'RTL8380M')
		assert(emitted.runtime.uptime == 10 and emitted.power.available)
		assert(emitted.counters.counters.GE1.rx_bytes == 42 and emitted.topology.neighbours)
		r:terminate('done')
	end)
end
return T
