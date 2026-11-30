-- Deterministic virtual-time scenario runtime; no fibers, I/O, bus or wall clock.
-- THIS IS A REFERENCE DEMO, NOT Control, NET or production authorisation.
local tablex = require('shared.table')
local random = require('services.ui_mockup.random')
local authority_mod = require('services.ui_mockup.authority')
local projection = require('services.ui_mockup.projection')
local net_domain = require('services.ui_mockup.domains.net')
local live = require('services.ui_mockup.live_measurements')

local copy, equal = tablex.deep_copy, tablex.deep_equal
local bandwidth_draft = require 'services.ui.description.network.bandwidth.draft'
local bandwidth_caps = require 'services.ui.description.network.bandwidth.capabilities'
local routing_policy = require 'services.ui_mockup.routing_policy'
local M = {}
local PHASE = { input = 10, accepted = 20, resolved = 30, domain = 40, variation = 50, measurement = 60, assertion = 90 }
local KINDS = {
    ['actor.intent.submit'] = true,
    ['actor.capability.invoke'] = true,
    ['environment.uplink.set'] = true,
    ['environment.controller.set'] = true,
    ['environment.traffic.set'] = true,
    ['environment.signal.observe'] = true,
    ['environment.capacity.observe'] = true,
    ['authority.epoch.retire'] = true,
}

local function keys_sorted(tbl)
    local out = {}
    for k in pairs(tbl or {}) do out[#out + 1] = k end
    table.sort(out)
    return out
end

local function get_path(root, path)
    local resource, remainder = tostring(path):match('^([^%.]+)%.(.+)$')
    local value = root[resource]
    if not value then return nil end
    for part in remainder:gmatch('[^%.]+') do
        if type(value) ~= 'table' then return nil end
        value = value[part]
    end
    return value
end

local function set_path(root, path, value)
    local resource, remainder = tostring(path):match('^([^%.]+)%.(.+)$')
    assert(root[resource], 'unknown target resource: ' .. tostring(resource))
    local parts = {}
    for part in remainder:gmatch('[^%.]+') do parts[#parts + 1] = part end
    assert(#parts >= 2, 'variation requires state path')
    assert(parts[1] == 'state', 'variation cannot mutate Intent or authority')
    local cur = root[resource]
    for i = 1, #parts - 1 do
        cur = assert(cur[parts[i]], 'unknown observation path: ' .. tostring(path))
    end
    assert(type(cur[parts[#parts]]) == 'number', 'variation target must be numeric')
    cur[parts[#parts]] = value
end

local function bandwidth_valid(policy)
    if type(policy) ~= 'table' then return false end
    return pcall(bandwidth_draft.validate_policy, policy, bandwidth_caps)
end

function M.new(scenario, opts)
    opts=opts or {}
    assert(type(scenario) == 'table' and scenario.schema == 'devicecode.ui.scenario/1', 'unsupported scenario')
    assert(scenario.clock and scenario.clock.mode == 'virtual', 'virtual clock required')
    local self = {
        scenario = copy(scenario),
        resources = copy(scenario.resources),
        authority = authority_mod.new(scenario),
        now_ms = 0, scenario_ms = 0, live_enabled = opts.live == true,
        trace = {},
        assertions = {},
        decision_assertions = {},
        decisions = {},
        _queue = {}, _serial = 0, _order = 0, _revision = {},
        _intent = {}, _streams = {}, _failover_generation = 0, _connectivity_history = {},
        _traffic_rates = {}, _traffic_bytes = {}, _traffic_accounted_at = 0,
        _signal_history = {}, _live_baselines = {}, _live_signal_centres = {},
        _live_traffic_armed=false, _live_signal_armed=false,
    }
    for _, key in ipairs(keys_sorted(self.resources)) do
        local r = self.resources[key]
        for _, field in ipairs({ 'intent', 'effective', 'applied' }) do
            local b = r[field] and r[field].bandwidth
            if b then assert(bandwidth_valid(b), 'invalid canonical ' .. field .. ' bandwidth in ' .. key) end
        end
        if type(r.intent) == 'table' then
            self._revision[key] = 1
            self._intent[key] = { revision = 1, epoch = nil, generation = 0 }
        end
    end
    self.active_uplink = net_domain.choose_uplink(self.resources)
    -- LOCF: an observation exists only when the fixture provides it or a
    -- domain/scenario event changes the measured reality. Virtual time alone
    -- never generates new observations. Counters are integrated analytically.
    for _,key in ipairs(keys_sorted(self.resources)) do
        if key:match('^internet%-connection/') then
            self._traffic_rates[key] = { down_bps=0, up_bps=0, observed=false }
            self._traffic_bytes[key] = { down=0, up=0 }
            local down,up=live.default_rates(self.resources[key].state.media)
            self._live_baselines[key]={down=down,up=up,phase=live.phase(key)}
            local resource=self.resources[key]
            if resource.state and resource.state.media=='cellular'
                and type(resource.state.signal)=='table'
                and type(resource.state.signal.rsrp_dbm)=='number' then
                self._signal_history[key] = {{at_ms=0,rsrp_dbm=resource.state.signal.rsrp_dbm}}
                self._live_signal_centres[key]=resource.state.signal.rsrp_dbm
            end
        end
    end

    function self:_integrate_traffic(at_ms)
        local seconds=(at_ms-self._traffic_accounted_at)/1000
        assert(seconds>=0,'traffic accounting moved backwards')
        for key,totals in pairs(self._traffic_bytes) do
            local rates=self._traffic_rates[key]
            local source=self.resources[key]
            local active=self.active_uplink==key
                and (source.state.availability=='available' or source.state.availability=='degraded')
            if active then
                totals.down=totals.down + rates.down_bps * seconds / 8
                totals.up=totals.up + rates.up_bps * seconds / 8
            end
        end
        self._traffic_accounted_at=at_ms
    end

    function self:_observe_connectivity()
        local row={at_ms=self.now_ms, uplinks={}, down_bps=0, up_bps=0}
        for _,key in ipairs(keys_sorted(self.resources)) do
            if key:match('^internet%-connection/') then
                local source=self.resources[key]
                local availability=source.state.availability or 'unknown'
                local selected=self.active_uplink==key and (availability=='available' or availability=='degraded')
                local rate=self._traffic_rates[key]
                local known=selected and rate.observed
                local down,up,in_use
                if not selected then
                    down,up,in_use=0,0,false
                elseif known then
                    down,up=rate.down_bps,rate.up_bps
                    in_use=down>0 or up>0
                end
                -- A selected path without an observation remains unknown,
                -- not a fabricated zero. An unselected path carries none.
                source.state.carrying_traffic=in_use
                row.uplinks[key]={availability=availability,in_use=in_use,down_bps=down,up_bps=up}
                if down==nil then row.down_bps=nil
                elseif row.down_bps~=nil then row.down_bps=row.down_bps+down end
                if up==nil then row.up_bps=nil
                elseif row.up_bps~=nil then row.up_bps=row.up_bps+up end
            end
        end
        local last=self._connectivity_history[#self._connectivity_history]
        if last then
            local changed=last.down_bps~=row.down_bps or last.up_bps~=row.up_bps
            for key,entry in pairs(row.uplinks) do
                local prior=last.uplinks[key]
                if not prior or prior.availability~=entry.availability
                    or prior.in_use~=entry.in_use or prior.down_bps~=entry.down_bps
                    or prior.up_bps~=entry.up_bps then changed=true;break end
            end
            if not changed then return end
            if last.at_ms==row.at_ms then
                self._connectivity_history[#self._connectivity_history]=row
                return
            end
        end
        self._connectivity_history[#self._connectivity_history+1]=row
        if #self._connectivity_history>256 then table.remove(self._connectivity_history,1) end
    end
    self:_observe_connectivity()

    function self:_select_uplink(next_uplink)
        if self.active_uplink==next_uplink then return end
        -- A routing transition invalidates any held throughput sample for
        -- the old and new path. A new observation is required to establish
        -- traffic on the newly selected connection.
        for _,key in ipairs({self.active_uplink,next_uplink}) do
            if key and self._traffic_rates[key] then
                self._traffic_rates[key].observed=false
            end
        end
        self.active_uplink=next_uplink
        if self._arm_live_traffic then self:_arm_live_traffic() end
    end

    function self:_traffic_event(data)
        local resource=self.resources[data.resource]
        local rate=self._traffic_rates[data.resource]
        if not resource or not rate or type(data.down_bps)~='number'
            or type(data.up_bps)~='number' or data.down_bps<0 or data.up_bps<0
            or data.down_bps>1e12 or data.up_bps>1e12
            or data.down_bps~=math.floor(data.down_bps)
            or data.up_bps~=math.floor(data.up_bps) then
            self:_record('measurement.traffic.rejected',{resource=data.resource,reason='invalid_rate'})
            return
        end
        -- Accounting to now is done before this event is dispatched.
        if data.kind=='environment.traffic.set' and self._live_baselines[data.resource] then
            self._live_baselines[data.resource].down=data.down_bps
            self._live_baselines[data.resource].up=data.up_bps
        end
        if rate.observed and rate.down_bps==data.down_bps and rate.up_bps==data.up_bps then return end
        rate.down_bps,rate.up_bps=data.down_bps,data.up_bps
        rate.observed=true
        self:_observe_connectivity()
        self:_record('measurement.traffic.observed',{resource=data.resource})
    end

    -- Simulated speed-test completion is an explicit source event. It must not
    -- be inferred from traffic throughput or generated on a periodic clock.
    function self:_capacity_event(data)
        local r=self.resources[data.resource]
        if not r or type(data.resource)~='string' or
            not data.resource:match('^internet%-connection/') or
            type(data.down_bps)~='number' or data.down_bps~=math.floor(data.down_bps) or
            data.down_bps<0 or data.down_bps>1e12 then
            self:_record('measurement.capacity.rejected',{resource=data.resource,reason='invalid_speedtest'})
            return
        end
        local observations=r.state.speed_tests or {}
        -- A single result per timestamp, independently of traffic events.
        if #observations>0 and observations[#observations].at_ms==self.now_ms then
            observations[#observations]={at_ms=self.now_ms,down_bps=data.down_bps,method='speedtest'}
        else
            observations[#observations+1]={at_ms=self.now_ms,down_bps=data.down_bps,method='speedtest'}
        end
        if #observations>32 then table.remove(observations,1) end
        r.state.speed_tests=observations
        self:_record('measurement.capacity.observed',{resource=data.resource})
    end

    function self:_signal_event(data)
        local resource=self.resources[data.resource]
        if not resource or type(data.resource)~='string' or not data.resource:match('^internet%-connection/')
            or resource.state.media~='cellular' then
            self:_record('measurement.signal.rejected',{reason='invalid_source'})
            return
        end
        local accepted,changed=0,false
        local fields={rsrp_dbm={-170,-30},rsrq_db={-40,30},sinr_db={-30,60}}
        for key in pairs(data) do
            if key~='kind' and key~='at_ms' and key~='resource' and not fields[key] then
                self:_record('measurement.signal.rejected',{reason='invalid_field'})
                return
            end
        end
        for key,limits in pairs(fields) do
            local n=data[key]
            if n~=nil then
                if type(n)~='number' or n~=n or n<limits[1] or n>limits[2] then
                    self:_record('measurement.signal.rejected',{reason='invalid_measurement'})
                    return
                end
                accepted=accepted+1
                if not resource.state.signal or resource.state.signal[key]~=n then changed=true end
            end
        end
        if accepted==0 then return end
        -- Preserve raw observation events even if a value happens to repeat:
        -- two distinct source reports are separate evidence, not a clock tick.
        if data.kind=='environment.signal.observe' and data.rsrp_dbm~=nil then
            self._live_signal_centres[data.resource]=data.rsrp_dbm
            if self._arm_live_signal then self:_arm_live_signal() end
        end
        resource.state.signal=resource.state.signal or {}
        for key in pairs(fields) do
            if data[key]~=nil then resource.state.signal[key]=data[key] end
        end
        local history=self._signal_history[data.resource] or {}
        local sample={at_ms=self.now_ms}
        for key in pairs(fields) do sample[key]=resource.state.signal[key] end
        if #history>0 and history[#history].at_ms==self.now_ms then
            history[#history]=sample
        else
            history[#history+1]=sample
        end
        if #history>1024 then table.remove(history,1) end
        self._signal_history[data.resource]=history
        self:_record('measurement.signal.observed',{resource=data.resource,changed=changed})
    end

    function self:_record(kind, data)
        self._serial = self._serial + 1
        self.trace[#self.trace + 1] = { seq = self._serial, at_ms = self.now_ms, kind = kind, data = copy(data or {}) }
        if self.live_enabled and #self.trace>2048 then table.remove(self.trace,1) end
    end

    function self:_enqueue(at, phase, kind, data, lane)
        assert(type(at) == 'number' and at >= self.now_ms and at == math.floor(at), 'invalid scheduled time')
        self._order = self._order + 1
        self._queue[#self._queue + 1] = { at_ms = at, phase = PHASE[phase], order = self._order, kind = kind, data = copy(data), lane=lane or 'scenario' }
    end

    -- Expose the next event deadline without advancing virtual time. This
    -- allows the service to sleep exactly until meaningful scheduled work.
    function self:next_event_at(lane)
        local next_at
        for _, item in ipairs(self._queue) do
            if (not lane or item.lane==lane) and (not next_at or item.at_ms < next_at) then next_at=item.at_ms end
        end
        return next_at
    end

    function self:_arm_live_traffic()
        if self.live_enabled and self.active_uplink and not self._live_traffic_armed then
            self._live_traffic_armed=true
            self:_enqueue(self.now_ms,'measurement','live.traffic.sample',{},'live')
        end
    end
    function self:_arm_live_signal()
        if self.live_enabled and next(self._live_signal_centres) and not self._live_signal_armed then
            self._live_signal_armed=true
            self:_enqueue(self.now_ms,'measurement','live.signal.sample',{},'live')
        end
    end

    -- Each sensor requests its own next sample. This is not a service-wide
    -- poll; no sample is published unless it passes its meaning threshold.
    function self:_live_sample(kind)
        if kind=='live.traffic.sample' then
            local key=self.active_uplink
            if key then
                local resource=self.resources[key]
                local baseline=self._live_baselines[key]
                local rate=self._traffic_rates[key]
                if baseline and (resource.state.availability=='available' or resource.state.availability=='degraded') then
                    local down,up=live.traffic(self.now_ms,baseline.down,baseline.up,baseline.phase)
                    if not rate.observed or live.changed_rate(rate.down_bps,down)
                        or live.changed_rate(rate.up_bps,up) then
                        self:_traffic_event({resource=key,down_bps=down,up_bps=up})
                    end
                end
            end
            if key and self.active_uplink and self.resources[key].state.availability~='unavailable' then
                self:_enqueue(self.now_ms+160,'measurement',kind,{},'live')
            else
                self._live_traffic_armed=false
            end
        elseif kind=='live.signal.sample' then
            for _,key in ipairs(keys_sorted(self._live_signal_centres)) do
                local resource=self.resources[key]
                if resource then
                    local centre=self._live_signal_centres[key]
                    local reading=live.signal(self.now_ms,centre,live.phase(key))
                    local prior=resource.state.signal and resource.state.signal.rsrp_dbm
                    if live.changed_signal(prior,reading) then
                        self:_signal_event({resource=key,rsrp_dbm=reading})
                    end
                end
            end
            self:_enqueue(self.now_ms+85,'measurement',kind,{},'live')
        end
    end

    function self:_derive_internet(uplink_status)
        net_domain.derive_internet(self.resources, uplink_status)
    end

    function self:_decision(data, decision, reason, revision)
        local rec = { at_ms = self.now_ms, actor = data.actor,
            resource = data.resource, decision = decision, reason = reason, revision = revision }
        self.decisions[#self.decisions + 1] = rec
        if decision == 'rejected' then self:_record('intent.rejected', rec) end
        if data.expect_decision then
            local result = { at_ms = self.now_ms, actor = data.actor,
                expected = data.expect_decision, actual = decision,
                passed = (data.expect_decision == decision) }
            self.decision_assertions[#self.decision_assertions + 1] = result
            self:_record(result.passed and 'decision.assertion.passed' or 'decision.assertion.failed', result)
        end
    end

    function self:_accept(data)
        local key = data.resource
        local r = self.resources[key]
        if not r then return self:_decision(data, 'rejected', 'unknown_resource') end
        local credentials, err = self.authority:check(data.actor, data.operation, key)
        if not credentials then return self:_decision(data, 'rejected', err) end
        local payload = data.payload or {}
        if data.operation=='local-network.bandwidth.set' then
            if not bandwidth_valid(payload.bandwidth) then
                return self:_decision(data,'rejected','invalid_or_unsupported_payload') end
        elseif data.operation=='internet.routing.configure' and key=='internet-routing-policy/default' then
            if not routing_policy.validate(payload.routing,self.resources) then
                return self:_decision(data,'rejected','invalid_or_unsupported_payload') end
        else return self:_decision(data,'rejected','unsupported_operation') end
        if type(payload.expected_revision) ~= 'number' or payload.expected_revision ~= (self._revision[key] or 0) then
            return self:_decision(data, 'rejected', 'revision_conflict')
        end
        local latest = self._intent[key] or { generation = 0 }
        local generation = latest.generation + 1
        local revision = (self._revision[key] or 0) + 1
        self._revision[key] = revision
        self._intent[key] = { epoch = credentials.epoch, principal = credentials.principal, generation = generation, revision = revision }
        r.intent = r.intent or {}
        if data.operation=='internet.routing.configure' then
            r.intent.routing=copy(payload.routing)
        else r.intent.bandwidth=copy(payload.bandwidth) end
        r.state.reconciliation = 'accepted'
        r.state.intent_eligibility = 'eligible'
        local ctx = { resource = key, operation=data.operation, epoch = credentials.epoch, generation = generation, revision = revision }
        self:_decision(data, 'accepted', nil, revision)
        self:_record('intent.accepted', ctx)
        self:_enqueue(self.now_ms + (self.scenario.model.intent_resolve_ms or 0), 'resolved', 'intent.resolve', ctx)
    end

    function self:_resolve(ctx)
        local current = self._intent[ctx.resource]
        if not current or current.generation ~= ctx.generation then
            self:_record('intent.stale', ctx)
            return
        end
        local r = self.resources[ctx.resource]
        if not self.authority:epoch_active(ctx.epoch) then
            r.state.intent_eligibility = 'ineligible'
            r.state.reconciliation = 'ineligible'
            r.effective = nil
            self:_record('intent.ineligible', ctx)
            return
        end
        r.effective = r.effective or {}
        if ctx.operation=='internet.routing.configure' then
            r.effective.routing=copy(r.intent.routing)
        else r.effective.bandwidth=copy(r.intent.bandwidth) end
        r.state.intent_eligibility = 'eligible'
        r.state.reconciliation = 'applying'
        self:_record('intent.resolved', ctx)
        self:_enqueue(self.now_ms + (self.scenario.model.domain_apply_ms or 0), 'domain', 'domain.apply', ctx)
    end

    function self:_apply(ctx)
        local current = self._intent[ctx.resource]
        local r = self.resources[ctx.resource]
        if not current or current.generation ~= ctx.generation or not self.authority:epoch_active(ctx.epoch) then
            self:_record('domain.apply.skipped', { resource = ctx.resource, reason = 'superseded_or_ineligible' })
            return
        end
        if ctx.operation=='internet.routing.configure' then
            r.applied=r.applied or {}
            r.applied.routing=copy(r.effective.routing)
            r.state.reconciliation='applied'
            self:_select_uplink(net_domain.choose_uplink(self.resources))
            local selected=self.active_uplink and self.resources[self.active_uplink]
            self:_derive_internet(selected and selected.state.availability or 'unavailable')
            self:_observe_connectivity()
            self:_record('routing.policy.applied',{resource=ctx.resource,selected=self.active_uplink,revision=ctx.revision})
        else net_domain.confirm_bandwidth(r, r.effective.bandwidth) end
        self:_record('domain.applied', ctx)
    end

    function self:_uplink(data)
        local r = self.resources[data.resource]
        if not r or not data.resource:match('^internet%-connection/') then
            self:_record('environment.rejected', { reason = 'unknown_uplink', resource = data.resource })
            return
        end
        if data.status ~= 'available' and data.status ~= 'degraded' and data.status ~= 'unavailable' then
            self:_record('environment.rejected', { reason = 'invalid_status', resource = data.resource })
            return
        end
        r.state.availability = data.status
        self:_record('environment.uplink.changed', { resource = data.resource, status = data.status })
        if self.active_uplink then
            local current = self.resources[self.active_uplink].state.availability
            if current == 'available' then
                self:_derive_internet('available')
                self:_observe_connectivity()
                return
            end
            if current == 'degraded' then
                self:_derive_internet('degraded')
                -- Stay on the degraded path until the modelled switchover.
            else
                self:_select_uplink(nil)
                self:_derive_internet('unavailable')
            end
        else
            self:_derive_internet('unavailable')
        end
        self._failover_generation = self._failover_generation + 1
        local alternative = net_domain.choose_uplink(self.resources)
        self:_observe_connectivity()
        if alternative and alternative ~= self.active_uplink then
            self:_record('wan.failover.started', { candidate = alternative })
            self:_enqueue(self.now_ms + (self.scenario.model.wan_failover_ms or 0), 'domain', 'wan.failover', { generation = self._failover_generation })
        end
    end

    function self:_retire(data)
        local product_key
        for _, key in ipairs(keys_sorted(self.resources)) do
            if key:match('^product/') then product_key = key; break end
        end
        local ok, why = self.authority:retire(data.actor, data.target_epoch, product_key)
        if not ok then
            self:_record('epoch.retire.rejected', { target_epoch = data.target_epoch, reason = why })
            return
        end
        self:_record('epoch.retired', { target_epoch = data.target_epoch, by = why.principal })
        for _, key in ipairs(keys_sorted(self._intent)) do
            local rec = self._intent[key]
            if rec.epoch == data.target_epoch then
                local r = self.resources[key]
                r.state.intent_eligibility = 'ineligible'
                r.state.reconciliation = 'ineligible'
                r.effective = nil
                self:_record('intent.ineligible', { resource = key, revision = rec.revision, epoch = rec.epoch })
            end
        end
        -- Last confirmed applied configuration is intentionally preserved.
    end

    function self:_vary(v)
        local previous = get_path(self.resources, v.target)
        if type(previous) ~= 'number' then return self:_record('variation.skipped', { target = v.target }) end
        local stream = self._streams[v.stream]
        local step = v.step
        assert(step == math.floor(step), 'v1 variations have integral steps')
        local delta = stream:next_int(-step, step)
        local next_value = math.max(v.min, math.min(v.max, previous + delta))
        if v.distribution == 'bounded-arrivals' then next_value = math.floor(next_value) end
        if next_value ~= previous then
            set_path(self.resources, v.target, next_value)
            self:_record('variation.changed', { target = v.target, from = previous, to = next_value, stream = v.stream })
        end
        self:_enqueue(self.now_ms + v.every_ms, 'variation', 'variation.tick', v)
    end

    function self:_assert(a)
        local actual = get_path(self.resources, a.path)
        local passed = equal(actual, a.equals)
        local result = { at_ms = self.now_ms, path = a.path, passed = passed, expected = copy(a.equals), actual = copy(actual) }
        self.assertions[#self.assertions + 1] = result
        self:_record(passed and 'assertion.passed' or 'assertion.failed', result)
    end

    function self:_dispatch(item)
        local kind, data = item.kind, item.data
        if kind == 'actor.intent.submit' then
            local credential, reason = self.authority:check(data.actor, data.operation, data.resource)
            if not credential then
                self:_decision(data, 'rejected', reason)
            else
                self:_record('intent.submitted', { actor = data.actor, resource = data.resource })
                self:_enqueue(self.now_ms + (self.scenario.model.intent_accept_ms or 0), 'accepted', 'intent.accept', data)
            end
        elseif kind == 'intent.accept' then self:_accept(data)
        elseif kind == 'intent.resolve' then self:_resolve(data)
        elseif kind == 'domain.apply' then self:_apply(data)
        elseif kind == 'environment.uplink.set' then self:_uplink(data)
        elseif kind == 'authority.epoch.retire' then self:_retire(data)
        elseif kind == 'wan.failover' then
            if data.generation == self._failover_generation then
                self.active_uplink = net_domain.choose_uplink(self.resources)
                local selected = self.active_uplink and self.resources[self.active_uplink]
                self:_derive_internet(selected and selected.state.availability or 'unavailable')
                self:_observe_connectivity()
                self:_record('wan.failover.completed', { active_uplink = self.active_uplink })
            end
        elseif kind == 'environment.controller.set' then
            -- A currently unreachable controller does not confirm application.
            local r = self.resources[data.resource]
            if r and (data.status == 'reachable' or data.status == 'unreachable') then
                r.state.controller_reachability = data.status
                self:_record('controller.reachability.changed', { resource = data.resource, status = data.status })
            else self:_record('environment.rejected', { reason = 'unknown_controller', resource = data.resource }) end
        elseif kind == 'actor.capability.invoke' then
            -- No reference capabilities have been modelled yet. Reject rather
            -- than faking a successfully authorised capability execution.
            self:_record('capability.rejected', { actor = data.actor, operation = data.operation, reason = 'not_implemented' })
        elseif kind == 'variation.tick' then self:_vary(data)
        elseif kind == 'environment.traffic.set' then self:_traffic_event(data)
        elseif kind == 'environment.signal.observe' then self:_signal_event(data)
        elseif kind == 'environment.capacity.observe' then self:_capacity_event(data)
        elseif kind == 'live.traffic.sample' or kind=='live.signal.sample' then self:_live_sample(kind)
        elseif kind == 'assertion.check' then self:_assert(data)
        else error('unhandled simulated event: ' .. tostring(kind)) end
    end

    local function next_item(queue, target, lane)
        local pos, winner
        for i, item in ipairs(queue) do
            if (not lane or item.lane==lane) and item.at_ms <= target
                and (not winner or item.at_ms < winner.at_ms
                or (item.at_ms == winner.at_ms and (item.phase < winner.phase
                or (item.phase == winner.phase and item.order < winner.order)))) then
                pos, winner = i, item
            end
        end
        if pos then table.remove(queue, pos) end
        return winner
    end

    function self:advance(delta_ms, ambient_only)
        assert(type(delta_ms) == 'number' and delta_ms == math.floor(delta_ms) and delta_ms >= 0, 'nonnegative integer virtual advance required')
        -- A paused script retains its remaining event deadlines while real
        -- simulated instruments continue to deliver measurements.
        if ambient_only and delta_ms>0 then
            for _,item in ipairs(self._queue) do
                if item.lane~='live' then item.at_ms=item.at_ms+delta_ms end
            end
        else
            self.scenario_ms=self.scenario_ms+delta_ms
        end
        local target = self.now_ms + delta_ms
        local count = 0
        while true do
            local item = next_item(self._queue, target, ambient_only and 'live' or nil)
            if not item then break end
            self:_integrate_traffic(item.at_ms)
            self.now_ms = item.at_ms
            self:_dispatch(item)
            count = count + 1
            if count > 100000 then error('simulation event limit exceeded; check zero-delay loops') end
        end
        self:_integrate_traffic(target)
        self.now_ms = target
        -- Only explicit instrument deadlines or scripted events observe changes.
        return self:snapshot()
    end

    function self:advance_live(delta_ms)
        return self:advance(delta_ms, true)
    end

    function self:inject(input)
        assert(type(input) == 'table' and KINDS[input.kind], 'unsupported injected event kind')
        local at = input.at_ms or self.now_ms
        assert(at >= self.now_ms, 'cannot inject an event in the past')
        self:_enqueue(at, 'input', input.kind, input)
    end

    function self:snapshot()
        return {
            schema = 'devicecode.ui-mockup.simulation/1', simulated = true,
            scenario = self.scenario.id, at_ms = self.now_ms, scenario_at_ms=self.scenario_ms,
            resources = copy(self.resources),
            selected_uplink = self.active_uplink,
            connectivity_history = copy(self._connectivity_history),
            signal_history = copy(self._signal_history),
            traffic_totals = copy(self._traffic_bytes),
            decisions = copy(self.decisions), assertions = copy(self.assertions),
            decision_assertions = copy(self.decision_assertions),
            authority = self.authority:snapshot(),
            trace_count = self._serial,
        }
    end

    function self:public_projection(network_id)
        return projection.public_network(self.resources, network_id)
    end

    function self:trace_snapshot()
        return copy(self.trace)
    end

    -- Time-zero assertions deliberately run against initial fixture, before
    -- any scheduled or randomly varied events.
    for _, a in ipairs(scenario.assertions or {}) do
        if a.at_ms == 0 then self:_assert(a)
        else self:_enqueue(a.at_ms, 'assertion', 'assertion.check', a) end
    end
    for _, event in ipairs(scenario.schedule or {}) do
        assert(KINDS[event.kind], 'unsupported scheduled event')
        self:_enqueue(event.at_ms, 'input', event.kind, event)
    end
    for _, v in ipairs(scenario.variation or {}) do
        assert(not self._streams[v.stream], 'duplicate variation stream')
        self._streams[v.stream] = random.new(scenario.seed, v.stream)
        self:_enqueue(v.every_ms, 'variation', 'variation.tick', v)
    end
    -- Optional dev-only instruments are independent of scenario playback.
    -- Each has its own acquisition deadline; subthreshold samples have no trace
    -- or published observation. Script fixtures remain deterministic without it.
    if self.live_enabled then
        self:_arm_live_traffic()
        self:_arm_live_signal()
        self:advance(0,true)
    end
    return self
end
return M
