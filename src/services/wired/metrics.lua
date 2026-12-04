-- Scalar observation messages consumed by the existing Metrics/SenML pipeline.
-- Counter totals start at zero for this producer lifetime, not at chip uptime.
local json = require 'cjson.safe'
local runtime = require 'fibers.runtime'
local M = {}

function M.new() return { counters = {}, gauges = {} } end

function M.step(previous, value, width, sampled_at)
	if not previous then return { raw = value, total = 0, at = sampled_at }, nil end
	if previous.stale then return { raw = value, total = previous.total, at = sampled_at }, nil end
	local delta = value - previous.raw
	if delta < 0 then
		if width == 32 and previous.raw > 0.9 * 4294967296 and value < 0.1 * 4294967296
			and sampled_at > previous.at and sampled_at - previous.at < 60 then
			delta = 4294967296 - previous.raw + value
		else delta = 0 end -- reset/rebind: establish a new baseline
	end
	local rate
	if sampled_at > previous.at then rate = delta / (sampled_at - previous.at) end
	return { raw = value, total = previous.total + delta, at = sampled_at }, rate
end

function M.emit(svc, snapshot, state, now)
	if not svc or type(svc.obs_metric) ~= 'function' then return end
	local live_gauges = {}
	local emitted = 0
	local function emit(name, payload)
		svc:obs_metric(name, payload)
		emitted = emitted + 1
		-- Let Metrics drain its bounded ingress before another per-port burst.
		if emitted % 16 == 0 and runtime.current_fiber() then runtime.yield() end
	end
	local function gauge(id, path, value)
		if value == nil or (type(value) ~= 'number' and type(value) ~= 'boolean' and type(value) ~= 'string') then return end
		local key = id .. '.' .. path
		live_gauges[key] = true
		local old = state.gauges[key]
		if not old or old.value ~= value or now - old.at >= 60 then
			emit('wired_state', { value = value, namespace = { 'wired', id, path } })
			state.gauges[key] = { value = value, at = now }
		end
	end
	local seen, active = {}, {}
	local function gauge_tree(id, values, path)
		for field, value in pairs(values or {}) do
			local name = path .. '.' .. field
			if type(value) == 'table' then gauge_tree(id, value, name)
			else gauge(id, name, value) end
		end
	end
	for id, surface in pairs(snapshot.surfaces or {}) do
		active[id] = true
		local source = surface.source or {}
		local observation = snapshot.observations and snapshot.observations[source.component] or {}
		local status = observation and observation.status or {}
		local available = surface.availability and surface.availability.state == 'available'
		gauge(id, 'available', available == true)
		local errors = status.errors or {}
		if available then
			if not errors.poe then gauge_tree(id, surface.poe, 'poe') end
			local link = surface.link or {}
			for _, field in ipairs({ 'state', 'speed_mbps', 'duplex', 'auto_negotiation', 'media', 'admin_enabled' }) do
				gauge(id, 'link.' .. field, link[field])
			end
			if type(link.flow_control) == 'table' then gauge_tree(id, link.flow_control, 'link.flow_control')
			else gauge(id, 'link.flow_control', link.flow_control) end
			local a = not errors.vlan and surface.observed and surface.observed.attachment or {}
			gauge(id, 'vlan.mode', a.mode); gauge(id, 'vlan.pvid', a.pvid)
			gauge(id, 'vlan.ingress_filter', a.ingress_filter)
			gauge(id, 'vlan.accept_frame_type', a.accept_frame_type)
			for _, field in ipairs({ 'vlans', 'tagged_vlans', 'untagged_vlans' }) do
				if a[field] then gauge(id, 'vlan.' .. field, json.encode(a[field])) end
			end
		end
		local counters = snapshot.counters and snapshot.counters[id]
		local rec = counters and counters.counters
		local counter_ok = available and rec ~= nil and not (status.errors and status.errors.counters)
		gauge(id, 'counters.available', counter_ok == true)
		if counter_ok then
			local sample_at = rec.sampled_at or now
			gauge(id, 'counter_sample_age_s', math.max(0, now - sample_at))
			local function walk(values, path)
				for field, value in pairs(values) do
					if field ~= 'widths' and field ~= 'sampled_at' then
						local name = path == '' and field or path .. '.' .. field
						if type(value) == 'table' then walk(value, name)
						elseif type(value) == 'number' and value >= 0 and value < math.huge then
							local key = id .. '.' .. name
							seen[key] = true
							local previous = state.counters[key]
							local source_key = tostring(source.component) .. '/' .. tostring(source.observed_surface)
							if previous and previous.source ~= source_key then previous = nil end
							if not previous or previous.at ~= sample_at or previous.raw ~= value then
								local next_value, rate = M.step(previous, value, (rec.widths or {})[name], sample_at)
								next_value.source, next_value.id = source_key, id
								state.counters[key] = next_value
								emit('wired_counter', {
									value = next_value.total, namespace = { 'wired', id, name },
								})
								if rate and (name == 'rx.bytes' or name == 'tx.bytes') then
									gauge(id, name .. '_per_second', rate)
								end
							end
						end
					end
				end
			end
			walk(rec, '')
		end
	end
	for key, previous in pairs(state.counters) do
		if not seen[key] then
			if active[previous.id] then previous.stale = true else state.counters[key] = nil end
		end
	end
	for provider, observation in pairs(snapshot.observations or {}) do
		local errors = observation.status and observation.status.errors or {}
		if observation.status and observation.status.available ~= false then
			for _, field in ipairs({ 'identity', 'runtime', 'power' }) do
				if not errors[field == 'power' and 'poe' or field] then gauge_tree(provider, observation[field], field) end
			end
		end
		local topology = observation.topology or {}
		if topology.lldp_neighbor and not errors.lldp and observation.status and observation.status.available ~= false then
			local text = json.encode(topology.lldp_neighbor)
			if text and #text < 16384 then gauge(provider, 'lldp_neighbors', text) end
		end
	end
	for key in pairs(state.gauges) do if not live_gauges[key] then state.gauges[key] = nil end end
end

return M
