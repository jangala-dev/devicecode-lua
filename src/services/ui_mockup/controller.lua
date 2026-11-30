-- Development-only orchestrator: never real Control, user authentication or NET.
-- Only the loopback, session-protected UI demo gateway may call these RPCs.
local runtime = require 'services.ui_mockup.runtime'
local projection = require 'services.ui_mockup.projection'
local loader = require 'services.ui_mockup.scenario_loader'
local copy = require('shared.table').deep_copy
local bandwidth_draft = require 'services.ui.description.network.bandwidth.draft'
local bandwidth_caps = require 'services.ui.description.network.bandwidth.capabilities'
local routing_policy = require 'services.ui_mockup.routing_policy'
local M = {}
local VALID = { ['clinic-bandwidth']=true, ['authority-guards']=true, ['public-offline']=true, ['internet-sources']=true }
local function valid_ms(v, maximum)
    return type(v)=='number' and v==math.floor(v) and v>=0 and v<=maximum
end
local function load(name)
    if not VALID[name] then return nil, 'unknown_scenario' end
    return loader.load(name)
end
local function bandwidth_valid(policy)
    if type(policy) ~= 'table' then return false end
    return pcall(bandwidth_draft.validate_policy, policy, bandwidth_caps)
end

function M.new(name, opts)
    opts=opts or {}
    local scenario,err=load(name)
    assert(scenario,err)
    local self = { scenario_name=name, scenario=scenario, engine=runtime.new(scenario,{live=opts.live}),
        running=opts.auto_play==true, speed=1, version=0,
        actor=(scenario.entry and scenario.entry.actor) or (scenario.actors[1] and scenario.actors[1].id),
        last_action=nil }
    function self:rebuild(name2)
        local s,e=load(name2)
        if not s then return nil,e end
        self.scenario=s; self.scenario_name=name2; self.engine=runtime.new(s,{live=opts.live})
        self.actor=(s.entry and s.entry.actor) or (s.actors[1] and s.actors[1].id)
        self.running=false; self.version=self.version+1
        self.last_action='scenario_reset'
        return true
    end
    function self:project()
        local snap=self.engine:snapshot()
        -- This *privileged* projection never goes on publicly readable retained topics.
        local permissions={}
        local revisions={}
        for key,resource in pairs(snap.resources) do
            if key:match('^internet%-routing%-policy/') then
                local auth=self.engine.authority:check(self.actor,'internet.routing.configure',key)
                permissions[key]={routing_manage=auth~=nil}
                revisions[key]=self.engine._revision[key] or 0
            elseif key:match('^local%-network/') then
                local auth=self.engine.authority:check(self.actor,'local-network.bandwidth.set',key)
                permissions[key]={bandwidth_manage=auth~=nil}
                revisions[key]=self.engine._revision[key] or 0
            end
        end
        return {
            schema='devicecode.ui-mockup.authorised-view/1', simulated=true,
            scenario=snap.scenario, scenario_name=self.scenario_name,
            title=self.scenario.title, at_ms=snap.at_ms, scenario_at_ms=snap.scenario_at_ms,
            live=self.engine.live_enabled, version=self.version,
            running=self.running, speed=self.speed, actor=self.actor,
            actors=(function() local out={} for _, a in ipairs(self.scenario.actors or {}) do out[#out+1]=a.id end return out end)(),
            resources=projection.authorised_resources(snap.resources), revisions=revisions, permissions=permissions,
            selected_uplink=snap.selected_uplink,
            connectivity_history=snap.connectivity_history, signal_history=snap.signal_history,
            traffic_totals=snap.traffic_totals, decisions=snap.decisions,
            trace_count=snap.trace_count, last_action=self.last_action,
            assertions=snap.assertions, decision_assertions=snap.decision_assertions,
        }
    end
    function self:advance(ms)
        if not valid_ms(ms,60000) then return nil,'invalid_advance' end
        self.engine:advance(ms); self.version=self.version+1
        return self:project()
    end
    function self:submit(req)
        if type(req)~='table' or type(req.resource)~='string' or
            not valid_ms(req.expected_revision,10000000) then return nil,'invalid_request' end
        local operation
        local value
        if req.operation=='internet.routing.configure' and req.resource=='internet-routing-policy/default' then
            value=routing_policy.validate(req.routing,self.engine.resources)
            if not value then return nil,'invalid_routing' end
            operation='internet.routing.configure'
        elseif req.operation==nil and req.resource:match('^local%-network/[a-z][a-z0-9%-]*$')
            and bandwidth_valid(req.bandwidth) then
            operation='local-network.bandwidth.set'
            value=copy(req.bandwidth)
        else return nil,'invalid_request' end
        -- The actor is chosen on the *protected console*, never accepted from this payload.
        local actor=self.actor
        local _,why=self.engine.authority:check(actor,operation,req.resource)
        if why then return nil,why end
        local current=self.engine._revision[req.resource] or 0
        if req.expected_revision~=current then return nil,'revision_conflict' end
        self.engine:inject({kind='actor.intent.submit', actor=actor,
            resource=req.resource, operation=operation,
            payload={expected_revision=req.expected_revision,
                bandwidth=operation=='local-network.bandwidth.set' and value or nil,
                routing=operation=='internet.routing.configure' and value or nil}})
        self.engine:advance(0)
        self.version=self.version+1; self.last_action='intent_submitted'
        return {accepted_for_processing=true, revision_before=current, actor=actor, snapshot=self:project()}
    end
    function self:control(req)
        if type(req)~='table' then return nil,'invalid_request' end
        local action=req.action
        if action=='pause' then self.running=false
        elseif action=='play' then self.running=true
        elseif action=='step' then
            self.running=false
            local result,err=self:advance(req.ms)
            if not result then return nil,err end
        elseif action=='reset' then
            local ok,err=self:rebuild(self.scenario_name); if not ok then return nil,err end
        elseif action=='scenario' then
            local ok,err=self:rebuild(req.name); if not ok then return nil,err end
        elseif action=='actor' then
            local found=false
            for _,a in ipairs(self.scenario.actors or {}) do if a.id==req.actor then found=true end end
            if not found then return nil,'unknown_actor' end
            self.actor=req.actor
        elseif action=='inject' then
            -- Deliberately narrow environmental fault injection. Never arbitrary Lua or event path.
            if type(req.resource)~='string' or not req.resource:match('^internet%-connection/[a-z0-9%-]+$') or
                not ({available=true,degraded=true,unavailable=true})[req.status] then return nil,'invalid_injection' end
            if not self.engine.resources[req.resource] then return nil,'unknown_uplink' end
            self.engine:inject({kind='environment.uplink.set',resource=req.resource,status=req.status})
            self.engine:advance(0)
        elseif action=='replay' then
            if not valid_ms(req.to_ms,3600000) then return nil,'invalid_replay_time' end
            local ok,err=self:rebuild(self.scenario_name); if not ok then return nil,err end
            self.engine:advance(req.to_ms)
        else return nil,'unknown_action' end
        self.version=self.version+1; self.last_action=action
        return self:project()
    end
    return self
end
return M
