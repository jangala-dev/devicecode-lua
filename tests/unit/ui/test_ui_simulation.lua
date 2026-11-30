-- Devicecode-native pure Lua regression tests; no wall time, disk, UI or bus.
local runtime = require('services.ui_mockup.runtime')
local prng = require('services.ui_mockup.random')
local authority = require('services.ui_mockup.authority')
local projection = require('services.ui_mockup.projection')
local tablex = require('shared.table')
local bandwidth_draft = require('services.ui.description.network.bandwidth.draft')
local M = {}

local function sample()
    local bw = bandwidth_draft.expand_preset('normal-hd')
    return {
        schema='devicecode.ui.scenario/1', id='unit', product='bigbox', seed=7,
        clock={start='2026-11-10T09:00:00Z', mode='virtual'},
        model={intent_accept_ms=100, intent_resolve_ms=400, domain_apply_ms=2500, wan_failover_ms=3000},
        actors={{id='admin', principal='admin', authn_method='mock'},
            {id='visitor', principal='anonymous', authn_method='anonymous'}},
        authority={epochs={{id='epoch-1', principal='admin', status='active'}},
            grants={{principal='admin', epoch='epoch-1', operation='network.bandwidth.manage', resource='local-network/jan'}}},
        resources={['local-network/jan']={identity={id='jan',name='Jangala'},
            state={health='healthy',reconciliation='applied',intent_eligibility='eligible',internet_access='available'},
            intent={bandwidth=tablex.deep_copy(bw)},effective={bandwidth=tablex.deep_copy(bw)},
            applied={bandwidth=tablex.deep_copy(bw)}},
            ['internet-connection/wan']={state={availability='available'}},
            ['internet-connection/modem-primary']={state={availability='available'}},
            ['product/demo']={state={health='healthy',internet='available'}}},
        schedule={},variation={},assertions={{at_ms=0,path='local-network/jan.state.health', equals='healthy'}},
    }
end

function M.test_connectivity_history_follows_observations_not_virtual_clock_ticks()
    local r=runtime.new(sample())
    assert(#r:snapshot().connectivity_history==1)
    assert(r:snapshot().connectivity_history[1].down_bps==nil,
        'initial active path has no traffic measurement, not a fabricated zero')
    r:advance(5000)
    assert(#r:snapshot().connectivity_history==1)
    r:inject({at_ms=5080,kind='environment.traffic.set',
        resource='internet-connection/wan',down_bps=8000000,up_bps=1000000})
    r:advance(80)
    local history=r:snapshot().connectivity_history
    assert(#history==2 and history[2].at_ms==5080)
    r:inject({at_ms=5200,kind='environment.uplink.set',
        resource='internet-connection/wan',status='unavailable'})
    r:advance(120)
    history=r:snapshot().connectivity_history
    assert(#history==3 and history[3].at_ms==5200)
    assert(history[3].uplinks['internet-connection/wan'].availability=='unavailable')
    local totals=r:snapshot().traffic_totals['internet-connection/wan']
    assert(math.abs(totals.down-120000)<.001,'8 Mbit/s for 120 ms is 120 kB')
    r:advance(2000)
    assert(#r:snapshot().connectivity_history==3,'no sampling or chart observation on time advance')
    assert(math.abs(r:snapshot().traffic_totals['internet-connection/wan'].down-120000)<.001)
end

function M.test_high_frequency_signal_bursts_are_preserved_without_polling()
    local s=sample()
    s.resources['internet-connection/modem-primary'].state.media='cellular'
    s.resources['internet-connection/modem-primary'].state.signal={rsrp_dbm=-99}
    local r=runtime.new(s)
    assert(r:next_event_at()==nil)
    local key='internet-connection/modem-primary'
    for _,item in ipairs({{at=100,dbm=-105},{at=125,dbm=-82},{at=152,dbm=-113},{at=171,dbm=-90}}) do
        r:inject({kind='environment.signal.observe',at_ms=item.at,resource=key,rsrp_dbm=item.dbm})
    end
    r:advance(171)
    local rows=r:snapshot().signal_history[key]
    assert(#rows==5)
    assert(rows[2].at_ms==100 and rows[3].at_ms==125 and rows[4].at_ms==152)
    assert(rows[4].rsrp_dbm==-113)
    assert(r:next_event_at()==nil)
    r:advance(10000)
    assert(#r:snapshot().signal_history[key]==5,'time alone does not emit repeated radio observations')
end

function M.test_uplink_transition_invalidates_previous_rate_until_new_observation()
    local r=runtime.new(sample())
    local wan='internet-connection/wan'
    local mobile='internet-connection/modem-primary'
    r:inject({kind='environment.traffic.set',at_ms=100,resource=wan,
        down_bps=5000000,up_bps=1000000})
    r:advance(100)
    assert(r:snapshot().connectivity_history[#r._connectivity_history].down_bps==5000000)
    r:inject({kind='environment.uplink.set',at_ms=200,resource=wan,status='unavailable'})
    r:advance(100)
    r:advance(3000)
    local status=r:snapshot()
    assert(status.selected_uplink==mobile)
    assert(status.connectivity_history[#status.connectivity_history].uplinks[mobile].down_bps==nil,
        'selected replacement path must not inherit a stale throughput rate')
    r:inject({kind='environment.traffic.set',at_ms=r.now_ms,resource=mobile,
        down_bps=9000000,up_bps=2000000})
    r:advance(0)
    assert(r:snapshot().connectivity_history[#r._connectivity_history].uplinks[mobile].down_bps==9000000)
end

function M.test_obsolete_bandwidth_shapes_are_rejected_at_initialisation()
    local scenario=sample()
    scenario.resources['local-network/jan'].intent.bandwidth={scope='per-host'}
    local ok,err=pcall(runtime.new,scenario)
    assert(ok==false and tostring(err):find('invalid canonical intent bandwidth',1,true))
end

function M.test_random_streams_are_deterministic_and_independent()
    local a, b, c = prng.new(42, 'modem'), prng.new(42, 'modem'), prng.new(42, 'users')
    for _=1,20 do assert(a:next_int(1,100000) == b:next_int(1,100000)) end
    assert(c:next_int(1,100000) ~= prng.new(42,'modem'):next_int(1,100000))
end

function M.test_reference_authority_rejects_visitor()
    local auth = authority.new(sample())
    assert(auth:check('admin', 'local-network.bandwidth.set', 'local-network/jan').epoch == 'epoch-1')
    local grant, reason = auth:check('visitor', 'local-network.bandwidth.set', 'local-network/jan')
    assert(grant == nil and reason == 'not_authenticated')
    assert(auth:check('admin', 'authority.epoch.retire', 'product/demo') == nil)
end

function M.test_control_resolution_and_apply_are_distinct()
    local s=sample()
    local new_bw=tablex.deep_copy(s.resources['local-network/jan'].intent.bandwidth)
    new_bw.download.sustained_bps=3000000
    new_bw.download.peak_bps=12000000
    new_bw.download.burst_budget_bytes=1125000
    new_bw.download.excess_budget_bits=9000000
    s.schedule={{at_ms=10,kind='actor.intent.submit',actor='admin', resource='local-network/jan',
        operation='local-network.bandwidth.set',payload={expected_revision=1, bandwidth=new_bw}}}
    local r=runtime.new(s)
    r:advance(109)
    assert(r:snapshot().resources['local-network/jan'].applied.bandwidth.download.sustained_bps == 2000000)
    r:advance(1)
    assert(r:snapshot().resources['local-network/jan'].state.reconciliation == 'accepted')
    r:advance(400)
    assert(r:snapshot().resources['local-network/jan'].state.reconciliation == 'applying')
    r:advance(2500)
    assert(r:snapshot().resources['local-network/jan'].applied.bandwidth.download.sustained_bps == 3000000)
    assert(r:snapshot().resources['local-network/jan'].state.reconciliation == 'applied')
end

function M.test_routing_policy_intent_is_authorised_validated_and_applied()
    local policy=require('services.ui_mockup.routing_policy')
    local s=sample()
    local wan='internet-connection/wan'
    local mobile='internet-connection/modem-primary'
    local p={strategy='prefer-first',priority={wan,mobile},eligibility={[wan]=true,[mobile]=true}}
    s.resources['internet-routing-policy/default']={
        identity={name='Connectivity policy'},state={reconciliation='applied'},
        intent={routing=tablex.deep_copy(p)},effective={routing=tablex.deep_copy(p)},
        applied={routing=tablex.deep_copy(p)},
    }
    s.authority.grants[#s.authority.grants+1]={principal='admin',epoch='epoch-1',
        operation='internet.routing.manage',resource='internet-routing-policy/default'}
    local bad=tablex.deep_copy(p)
    bad.eligibility[wan]=false;bad.eligibility[mobile]=false
    assert(policy.validate(bad,s.resources)==nil)
    local unknown=tablex.deep_copy(p)
    unknown.extra='write_anything'
    assert(policy.validate(unknown,s.resources)==nil)
    local next=tablex.deep_copy(p)
    next.priority={mobile,wan}
    local r=runtime.new(s)
    assert(r:snapshot().selected_uplink==wan)
    assert(#r:snapshot().connectivity_history==1)
    r:inject({kind='actor.intent.submit',actor='visitor',resource='internet-routing-policy/default',
        operation='internet.routing.configure',payload={expected_revision=1,routing=next}})
    r:advance(100)
    assert(r:snapshot().resources['internet-routing-policy/default'].state.reconciliation=='applied')
    r:inject({kind='actor.intent.submit',actor='admin',resource='internet-routing-policy/default',
        operation='internet.routing.configure',payload={expected_revision=1,routing=next}})
    r:advance(100)
    local interim=r:snapshot().resources['internet-routing-policy/default']
    assert(interim.state.reconciliation=='accepted')
    assert(interim.effective.routing.priority[1]==wan)
    r:advance(400)
    assert(r:snapshot().resources['internet-routing-policy/default'].state.reconciliation=='applying')
    assert(r:snapshot().selected_uplink==wan)
    r:advance(2500)
    local snapshot=r:snapshot()
    assert(snapshot.resources['internet-routing-policy/default'].state.reconciliation=='applied')
    assert(snapshot.resources['internet-routing-policy/default'].applied.routing.priority[1]==mobile)
    assert(snapshot.selected_uplink==mobile)
    assert(snapshot.connectivity_history[#snapshot.connectivity_history].uplinks[mobile].in_use==nil)
    assert(snapshot.selected_uplink==mobile) -- selected is not proof of carrying traffic
end

function M.test_failover_is_causal_and_lan_stays_healthy()
    local r=runtime.new(sample())
    r:inject({at_ms=1000, kind='environment.uplink.set',resource='internet-connection/wan',status='unavailable'})
    r:advance(1000)
    assert(r:snapshot().resources['product/demo'].state.internet == 'unavailable')
    assert(r:snapshot().resources['local-network/jan'].state.health == 'healthy')
    r:advance(3000)
    assert(r:snapshot().selected_uplink == 'internet-connection/modem-primary')
    assert(r:snapshot().resources['local-network/jan'].state.internet_access == 'available')
end

function M.test_privileged_demo_projection_does_not_export_mobile_secrets()
    local resource={
        origin='fixture', identity={id='sim-one',name='SIM',kind='physical'},
        state={available=true,masked_iccid='•••• 3214',iccid='894420000000111',
            imsi='234100000000001',eid='98000000',euicc='8901234567890',activation_code='secret',apn_password='secret'},
        history={{kind='subscription_assigned',at_ms=0,target='device/modem-one',private_note='secret'},
            {kind='secrets_exported',at_ms=1}},
    }
    local all=projection.authorised_resources({['mobile-subscription/sim-one']=resource})
    local masked=all['mobile-subscription/sim-one']
    assert(masked.state.masked_iccid=='•••• 3214')
    for _,name in ipairs({'iccid','imsi','eid','euicc','activation_code','apn_password'}) do
        assert(masked.state[name]==nil)
        assert(resource.state[name]~=nil) -- The projection must not mutate source State.
    end
    assert(masked.history[1].kind=='subscription_assigned')
    assert(masked.history[1].private_note==nil)
    assert(masked.history[2]==nil)
    resource.state.masked_iccid='894420000000111'
    assert(projection.authorised_resources({['mobile-subscription/sim-one']=resource})
        ['mobile-subscription/sim-one'].state.masked_iccid==nil)
end

function M.test_public_projection_does_not_include_privileged_fields()
    local r=runtime.new(sample())
    local surface = r:public_projection('jan')
    assert(surface.resources['local-network/jan'].identity.name == 'Jangala')
    assert(surface.resources['local-network/jan'].intent == nil)
    assert(surface.authority == nil)
end


function M.test_degraded_upstream_is_not_an_offline_lan()
    local r=runtime.new(sample())
    r:inject({at_ms=1000, kind='environment.uplink.set',resource='internet-connection/wan',status='degraded'})
    r:advance(1000)
    local s=r:snapshot()
    assert(s.resources['local-network/jan'].state.health == 'healthy')
    assert(s.resources['local-network/jan'].state.internet_access == 'limited')
    assert(s.resources['product/demo'].state.internet == 'degraded')
    r:advance(3000)
    assert(r:snapshot().selected_uplink == 'internet-connection/modem-primary')
    assert(r:snapshot().resources['product/demo'].state.internet == 'available')
end

function M.test_packaged_scenario_loader_has_name_allowlist()
    local loader = require('services.ui_mockup.scenario_loader')
    assert(loader.available('clinic-bandwidth'))
    assert(not loader.available('../arbitrary'))
    local scenario, err = loader.load('clinic-bandwidth')
    assert(scenario, err)
    assert(scenario.schema == 'devicecode.ui.scenario/1')
    assert(scenario.resources['local-network/jan'])
    local bad = loader.load('../arbitrary')
    assert(bad == nil)
end

return M
