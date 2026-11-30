-- Compile only a finite vocabulary of composition, headings and media facts.
local M={}
local defaults=require 'services.ui.description.internet_source_card'
local chart_compiler=require 'services.ui.description.charts_compiler'
local media_names={cellular=true,wired=true,satellite=true,wifi=true,fabric=true}
local field_names={['modem-state']=true,['access-tech']=true,signal=true,subscription=true,isp=true,['access-type']=true}
local palette={sky=true,purple=true,mint=true,coral=true}
local icon_names={['modem-state']='radio-tower',['access-tech']='radio-tech',signal='signal-bars',subscription='sim',
    ['access-type']='connection',isp='provider'}
local function check(ok,where) if not ok then error('internet source card: '..where,0) end end
local function only(t,allowed,where)
    check(type(t)=='table' and getmetatable(t)==nil,where..' expected a plain table')
    for k in pairs(t) do check(allowed[k],where..' unknown key '..tostring(k)) end
end
local function array(t,n,where)
    check(type(t)=='table' and getmetatable(t)==nil and #t==n,where..' invalid count')
    for k in pairs(t) do check(type(k)=='number' and k%1==0 and k>0 and k<=n,where..' non-array key') end
end
function M.compile(source,charts)
    source=source or defaults
    charts=charts or chart_compiler.compile()
    only(source,{schema=true,header=true,headings=true,composition=true,display=true,
        performance=true,download=true,identity=true,media=true,modem=true,signal=true,naming=true},'root')
    check(source.schema=='devicecode.ui.internet-source-card/3','schema')
    only(source.header,{online=true,in_use=true},'header')
    check(source.header.online=='net-reachability' and source.header.in_use=='observed-traffic','header semantics')
    only(source.headings,{content=true},'headings')
    only(source.headings.content,{performance=true,identity=true},'headings.content')
    check(source.headings.content.performance=='internet.card.performance' and
        source.headings.content.identity=='internet.card.identity','heading semantics')
    only(source.naming,{defaults=true,demo_operators=true,physical_slot=true,esim_profile=true,
        unspecified_sim=true,unspecified_esim=true},'naming')
    local default_keys={ethernet_wan='internet.default.ethernet_wan',
        mobile_data='internet.default.mobile_data',mobile_primary='internet.default.mobile_primary',
        mobile_secondary='internet.default.mobile_secondary',wired_wan='internet.default.wired_wan',
        provider_a_sim='internet.default.provider_a_sim',backup_esim='internet.default.backup_esim',
        example_sim='internet.default.example_sim',example_esim='internet.default.example_esim'}
    only(source.naming.defaults,default_keys,'naming.defaults')
    for token,key in pairs(default_keys) do check(source.naming.defaults[token]==key,'naming defaults '..token) end
    only(source.naming.demo_operators,{provider_a=true},'naming.demo_operators')
    check(source.naming.demo_operators.provider_a=='internet.demo.provider_a','naming demo operator')
    for field,key in pairs({physical_slot='internet.location.physical_slot',
        esim_profile='internet.location.esim_profile',
        unspecified_sim='internet.location.sim_unspecified',
        unspecified_esim='internet.location.esim_unspecified'}) do
        check(source.naming[field]==key,'naming '..field)
    end
    require('services.ui.description.toolkit.card_composition').compile(source.composition,{performance=true,identity=true})
    local columns={name=true,health=true,activity=true,access=true,provider=true,capacity=true,usage=true,
        ['modem-state']=true,['access-tech']=true,signal=true,subscription=true}
    for _,column in ipairs(source.composition.collection.columns) do
        check(columns[column.id],'unknown source column')
    end
    only(source.display,{speed_unit=true,speed_decimals=true,utilisation=true,utilisation_decimals=true},'display')
    check(source.display.speed_unit=='Mbit/s' and source.display.utilisation=='percent-of-measured-capacity','display units')
    check(type(source.display.speed_decimals)=='number' and source.display.speed_decimals%1==0
        and source.display.speed_decimals>=0 and source.display.speed_decimals<=2,'display speed decimals')
    check(type(source.display.utilisation_decimals)=='number' and source.display.utilisation_decimals%1==0
        and source.display.utilisation_decimals>=0 and source.display.utilisation_decimals<=1,'display utilisation decimals')
    only(source.performance,{presentation=true,chart=true,chart_share_percent=true,chart_height_px=true},'performance')
    check(source.performance.presentation=='stacked-figures-inline-chart','performance presentation')
    check(source.performance.chart=='internet.source.performance.glance' and
        charts.placements[source.performance.chart]=='internet.source.performance','performance chart')
    local share=source.performance.chart_share_percent
    local height=source.performance.chart_height_px
    check(type(share)=='number' and share%1==0 and share>=40 and share<=70,'performance share')
    check(type(height)=='number' and height%1==0 and height>=110 and height<=240,'performance height')
    array(source.download,2,'download')
    for i,item in ipairs(source.download) do
        only(item,{id=true,label=true,fact=true,colour=true},'download['..i..']')
        local expected=i==1 and 'capacity' or 'usage'
        check(item.id==expected and item.label=='internet.card.'..expected and
            item.fact==(i==1 and 'capacity.download' or 'traffic.download') and palette[item.colour] and
            charts.definitions['internet.source.performance'].series[i].metric==item.fact and
            charts.definitions['internet.source.performance'].series[i].colour==item.colour,
            'download['..i..'] meaning and colour')
    end
    only(source.identity,{presentation=true,icons=true,sim_icons=true},'identity')
    check(source.identity.presentation=='inline-modules','identity presentation')
    only(source.identity.icons,field_names,'identity.icons')
    for field,icon in pairs(icon_names) do check(source.identity.icons[field]==icon,'identity icon '..field) end
    local sim_icons={sim_inserted='physical',esim_profile='esim',no_sim='absent',
        sim_locked='locked',sim_disabled='disabled',esim_disabled='disabled',not_reported='unknown'}
    only(source.identity.sim_icons,sim_icons,'identity.sim_icons')
    for status,icon in pairs(sim_icons) do check(source.identity.sim_icons[status]==icon,'SIM icon '..status) end
    only(source.media,media_names,'media')
    for media in pairs(media_names) do
        local fields=source.media[media]
        local expected=media=='cellular' and {'modem-state','access-tech','signal','subscription'} or {'access-type','isp'}
        array(fields,#expected,'media.'..media)
        for i,v in ipairs(expected) do check(fields[i]==v,'media.'..media..' fields') end
    end
    local modem_states={'failed','unknown','initializing','locked','disabled','disabling',
        'enabling','enabled','searching','registered','disconnecting','connecting','connected'}
    only(source.modem,{fact=true,icon=true,states=true,warning=true},'modem')
    check(source.modem.fact=='device.modem_state' and source.modem.icon=='radio-tower','modem fact/icon')
    array(source.modem.states,#modem_states,'modem.states')
    for i,state in ipairs(modem_states) do check(source.modem.states[i]==state,'modem state '..state) end
    array(source.modem.warning,2,'modem.warning')
    check(source.modem.warning[1]=='failed' and source.modem.warning[2]=='locked','modem warnings')
    only(source.signal,{metric=true,bars=true,thresholds_dbm=true,labels=true},'signal')
    check(source.signal.metric=='signal.rsrp' and source.signal.bars==4,'signal metric/bars')
    array(source.signal.thresholds_dbm,4,'signal.thresholds_dbm')
    array(source.signal.labels,5,'signal.labels')
    local previous=-170
    for _,n in ipairs(source.signal.thresholds_dbm) do
        check(type(n)=='number' and n%1==0 and n>previous and n<=-30,'signal thresholds')
        previous=n
    end
    for i,v in ipairs({'very_weak','poor','fair','good','excellent'}) do
        check(source.signal.labels[i]=='internet.card.'..v,'signal label')
    end
    return source
end
return M
