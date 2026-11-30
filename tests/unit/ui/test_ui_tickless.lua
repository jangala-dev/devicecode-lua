-- Tickless simulation: virtual time advances at scheduled events or explicit input,
-- never because an unrelated wall-clock polling loop happened to run.
local scheduler = require 'services.ui_mockup.scheduler'
local runtime = require 'services.ui_mockup.runtime'
local config = require 'services.ui_mockup.config'
local M = {}

local function bare_scenario()
    return {
        schema='devicecode.ui.scenario/1', id='tickless', product='bigbox', seed=99,
        clock={mode='virtual', start='2026-11-18T00:00:00Z'},
        model={wan_failover_ms=3000}, actors={}, authority={epochs={},grants={}},
        resources={
            ['product/demo']={state={health='healthy',internet='available'}},
            ['internet-connection/wan']={state={availability='available'}},
        }, schedule={}, variation={}, assertions={},
    }
end

function M.test_no_simulation_tick_when_clock_moves_without_events()
    local e=runtime.new(bare_scenario())
    assert(e:next_event_at()==nil)
    local trace,rows=#e.trace,#e._connectivity_history
    e:advance(30000)
    assert(e:next_event_at()==nil)
    assert(e.now_ms==30000 and #e.trace==trace and #e._connectivity_history==rows)
    local rate='internet-connection/wan'
    e:inject({kind='environment.traffic.set',resource=rate,down_bps=8000000,up_bps=1000000})
    assert(e:next_event_at()==30000)
    e:advance(0)
    assert(#e._connectivity_history==rows+1)
    assert(e.trace[#e.trace].kind=='measurement.traffic.observed')
    assert(e:next_event_at()==nil,'no recurring traffic event')
end

function M.test_scheduled_domain_events_preempt_traffic_changes()
    local e=runtime.new(bare_scenario())
    local wan='internet-connection/wan'
    e:inject({at_ms=1750,kind='environment.traffic.set',resource=wan,down_bps=10000000,up_bps=1000000})
    e:inject({at_ms=1200,kind='environment.uplink.set',resource=wan,status='unavailable'})
    assert(e:next_event_at()==1200)
    e:advance(1200)
    assert(#e._connectivity_history==2)
    assert(e._connectivity_history[2].at_ms==1200)
    e:advance(550)
    assert(#e._connectivity_history==2,'standby traffic rate is not visible as carried traffic')
end

function M.test_pause_does_not_schedule_wakeup()
    local engine=runtime.new(bare_scenario())
    local controller={running=false,engine=engine}
    assert(scheduler.next_deadline(controller,15000)==nil)
    controller.running=true
    assert(scheduler.next_deadline(controller,15000)==15000)
    engine:inject({at_ms=3500,kind='environment.traffic.set',resource='internet-connection/wan',down_bps=1000000,up_bps=100000})
    assert(scheduler.next_deadline(controller,15000)==3500)
    assert(scheduler.next_deadline(controller,3200)==3200)
    assert(scheduler.next_deadline(controller,0)==nil)
end

function M.test_rpc_does_not_reset_absolute_deadline()
    assert(scheduler.virtual_at(0,10,10.2,1,5000)==200)
    -- An unrelated snapshot at wall time 10.25 leaves the original absolute
    -- deadline unchanged, rather than delaying the event by another second.
    local before=scheduler.delay_s(1000,0,10,10.25,1)
    local after=scheduler.delay_s(1000,0,10,10.5,1)
    assert(math.abs(before-0.75)<0.00001)
    assert(math.abs(after-0.5)<0.00001)
    assert(scheduler.virtual_at(0,10,13,2,5000)==5000)
    assert(scheduler.virtual_at(0,10,9,1,5000)==0)
end

function M.test_scenario_horizon_and_config_have_no_global_tick()
    local s=bare_scenario()
    s.schedule={{at_ms=1234,kind='environment.uplink.set',
        resource='internet-connection/wan',status='unavailable'}}
    s.assertions={{at_ms=9876,path='product/demo.state.health',equals='healthy'}}
    assert(scheduler.horizon(s)==9876)
    local cfg=assert(config.normalise({scenario='clinic-bandwidth',auto_play=false}))
    assert(cfg.tick_ms==nil)
    assert(config.normalise({tick_ms=250})==nil)
end


function M.test_paused_scenario_time_zero_event_does_not_run_with_live_start()
    local scenario=bare_scenario()
    scenario.schedule={{at_ms=0,kind='environment.uplink.set',
        resource='internet-connection/wan',status='unavailable'}}
    local e=runtime.new(scenario,{live=true})
    assert(e.resources['internet-connection/wan'].state.availability=='available')
    e:advance_live(1500)
    assert(e.resources['internet-connection/wan'].state.availability=='available')
    assert(e.scenario_ms==0)
    e:advance(0)
    assert(e.resources['internet-connection/wan'].state.availability=='unavailable')
end

function M.test_live_sources_start_immediately_without_scenario_playback()
    local scenario=bare_scenario()
    scenario.schedule={{at_ms=1000,kind='environment.uplink.set',
        resource='internet-connection/wan',status='unavailable'}}
    local e=runtime.new(scenario,{live=true})
    assert(e.scenario_ms==0 and e.now_ms==0)
    assert(e._traffic_rates['internet-connection/wan'].observed==true)
    assert(e._connectivity_history[#e._connectivity_history].down_bps>0)
    assert(e:next_event_at('live')==160)
    assert(e:next_event_at('scenario')==1000)
    local initial=#e._connectivity_history
    e:advance_live(640)
    assert(e.scenario_ms==0 and e.now_ms==640)
    assert(e.resources['internet-connection/wan'].state.availability=='available',
        'paused script must not execute its scheduled fault')
    assert(e:next_event_at('scenario')==1640,
        'paused script retains its remaining deadline')
    assert(#e._connectivity_history>initial,
        'live instrumentation must publish meaningful variations')
    e:advance(1000)
    assert(e.scenario_ms==1000)
    assert(e.resources['internet-connection/wan'].state.availability=='unavailable')
end

function M.test_live_sources_filter_subthreshold_changes_and_keep_radio_bursts()
    local live=require 'services.ui_mockup.live_measurements'
    assert(not live.changed_rate(12000000,12010000))
    assert(not live.changed_rate(12000000,12400000))
    assert(live.changed_rate(12000000,12500000))
    assert(not live.changed_signal(-93,-92.3))
    assert(live.changed_signal(-93,-91.9))
    local scenario=bare_scenario()
    scenario.resources['internet-connection/modem']={state={availability='available',media='cellular',
        signal={rsrp_dbm=-96}}}
    local a,b=runtime.new(scenario,{live=true}),runtime.new(scenario,{live=true})
    a:advance_live(850);b:advance_live(850)
    assert(require('shared.table').deep_equal(a._signal_history,b._signal_history))
    local observations=a._signal_history['internet-connection/modem']
    assert(#observations>2,'high-frequency radio readings should survive meaningfulness filtering')
    assert(observations[1].at_ms==0)
    for i=2,#observations do
        assert(observations[i].at_ms>observations[i-1].at_ms)
        assert(observations[i].at_ms-observations[i-1].at_ms<=510)
    end
end

return M
