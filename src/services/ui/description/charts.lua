-- Semantic time-series descriptions. Lua owns the choice of facts, labels,
-- units, colour tokens and detail presentations. No Chartist API or CSS here.
return {
    schema = 'devicecode.ui.charts/1',
    definitions = {
        ['internet.aggregate.traffic'] = {
            title='chart.internet.aggregate_traffic', kind='timeseries',
            resource='product', unit='Mbit/s',
            series={
                {metric='traffic.download',label='chart.download',colour='sky'},
                {metric='traffic.upload',label='chart.upload',colour='purple'},
            },
        },
        ['internet.source.traffic'] = {
            title='chart.internet.source_traffic', kind='timeseries',
            resource='internet-connection', unit='Mbit/s',
            series={
                {metric='traffic.download',label='chart.download',colour='sky'},
                {metric='traffic.upload',label='chart.upload',colour='purple'},
            },
        },
        -- Use only when a measured capacity reference is actually present.
        -- This is NOT a claim that the internet capacity is continuously sampled.
        ['internet.source.performance'] = {
            title='chart.internet.source_performance', kind='timeseries',
            resource='internet-connection', unit='Mbit/s',
            -- Motion moves history away from the adjacent figures, respecting
            -- the reading direction. These are presentation-only policies.
            rendering={time_flow='away-from-figures',area='subtle',area_opacity_percent=10,
                extrema='visible-high-low'},
            -- Same physical axis, two independently observed LOCF quantities.
            -- Capacity comes from speed tests, never from traffic peaks.
            series={
                {metric='capacity.download',label='chart.measured_capacity',colour='purple'},
                {metric='traffic.download',label='chart.current_download',colour='sky'},
            },
        },
        -- Independent glance plots: capacity is occasional speed-test evidence;
        -- usage is a much faster observed throughput stream. The renderer may
        -- select a common physical rate scale for comparable presentations.
        ['internet.source.capacity'] = {
            title='chart.internet.source_capacity', kind='timeseries',
            resource='internet-connection', unit='Mbit/s',
            series={{metric='capacity.download',label='chart.measured_capacity',colour='purple'}},
        },
        ['internet.source.usage'] = {
            title='chart.internet.source_usage', kind='timeseries',
            resource='internet-connection', unit='Mbit/s',
            series={{metric='traffic.download',label='chart.current_download',colour='sky'}},
        },
        ['internet.source.signal'] = {
            title='chart.internet.source_signal', kind='timeseries',
            resource='internet-connection', unit='dBm',
            -- The observation acquisition frequency is owned by the source,
            -- not the chart. Straight lines/no blend reveal actual changes.
            rendering={curve='rounded-step',blend_ms=0,window_ms=30000},
            series={
                {metric='signal.rsrp',label='chart.signal_rsrp',colour='coral'},
            },
        },
    },
    -- The UI names placements, but Lua determines which chart appears there.
    placements = {
        ['internet.hero']='internet.aggregate.traffic',
        ['internet.source.glance']='internet.source.traffic',
        ['internet.source.capacity.glance']='internet.source.capacity',
        ['internet.source.usage.glance']='internet.source.usage',
        ['internet.source.workspace']='internet.source.traffic',
        ['internet.source.measured_capacity']='internet.source.performance',
        ['internet.source.performance.glance']='internet.source.performance',
        ['internet.source.signal']='internet.source.signal',
    },
    presentations = {
        glance={height='compact',axes='none',legend=false,table=false,points=false,curve='rounded-step',blend_ms=0,window_ms=30000},
        normal={height='medium',axes='minimal',legend=true,table=true,points=false,curve='rounded-step',blend_ms=0,window_ms=60000},
        expert={height='large',axes='full',legend=true,table=true,points=true,curve='rounded-step',blend_ms=0,window_ms=120000},
    },
}
