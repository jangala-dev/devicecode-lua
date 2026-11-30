-- Finite validation of the Lua-owned chart catalogue. Never accepts executable
-- render functions, SVG instructions, Chartist options or arbitrary CSS.
local M = {}
local defaults = require 'services.ui.description.charts'
local ids = {
    ['internet.aggregate.traffic']='product',
    ['internet.source.traffic']='internet-connection',
    ['internet.source.performance']='internet-connection',
    ['internet.source.capacity']='internet-connection',
    ['internet.source.usage']='internet-connection',
    ['internet.source.signal']='internet-connection',
}
local metrics = {['traffic.download']=true,['traffic.upload']=true,['capacity.download']=true,['signal.rsrp']=true}
local colours = {sky=true,purple=true,mint=true,coral=true}
local presentation_modes = {glance=true,normal=true,expert=true}
local heights = {compact=true,medium=true,large=true}
local axes = {none=true,minimal=true,full=true}
local function check(ok,where) if not ok then error('ui charts: '..where,0) end end
local function only(t,keys,where)
    check(type(t)=='table' and getmetatable(t)==nil,where..' must be a plain table')
    for k in pairs(t) do check(keys[k],where..' has unsupported key '..tostring(k)) end
end
local function array(t,max,where)
    check(type(t)=='table' and getmetatable(t)==nil and #t>0 and #t<=max,where..' must be non-empty array')
    for k in pairs(t) do
        check(type(k)=='number' and k%1==0 and k>0 and k<=#t,where..' has non-array key')
    end
end
function M.compile(source)
    source=source or defaults
    only(source,{schema=true,definitions=true,presentations=true,placements=true},'root')
    check(source.schema=='devicecode.ui.charts/1','unsupported schema')
    only(source.definitions,ids,'definitions')
    for id,resource in pairs(ids) do
        local d=source.definitions[id]
        check(d~=nil,'missing definition '..id)
        only(d,{title=true,kind=true,resource=true,unit=true,series=true,rendering=true},id)
        check(d.kind=='timeseries' and d.resource==resource and (d.unit=='Mbit/s' or (id=='internet.source.signal' and d.unit=='dBm')),id..' kind, resource or unit')
        check(type(d.title)=='string' and d.title:match('^chart%.[a-z_.]+$'),id..' title key')
        array(d.series,3,id..'.series')
        local used={}
        for n,series in ipairs(d.series) do
            local where=id..'.series['..n..']'
            only(series,{metric=true,label=true,colour=true},where)
            check(metrics[series.metric] and not used[series.metric],where..' metric')
            used[series.metric]=true
            check(type(series.label)=='string' and series.label:match('^chart%.[a-z_]+$'),where..' label')
            check(colours[series.colour],where..' colour')
        end
        check(#d.series==((id=='internet.source.signal' or id=='internet.source.capacity' or id=='internet.source.usage') and 1 or 2),id..' invalid series count')
        if id=='internet.source.capacity' then check(d.series[1].metric=='capacity.download',id..' metric') end
        if id=='internet.source.usage' then check(d.series[1].metric=='traffic.download',id..' metric') end
        if d.rendering then
            check(id=='internet.source.signal' or id=='internet.source.performance',id..' unsupported rendering override')
            if id=='internet.source.signal' then
                only(d.rendering,{curve=true,blend_ms=true,window_ms=true},id..'.rendering')
                check(d.rendering.curve=='rounded-step' and d.rendering.blend_ms==0
                    and d.rendering.window_ms==30000,id..' instrument rendering')
            else
                only(d.rendering,{time_flow=true,area=true,area_opacity_percent=true,extrema=true},id..'.rendering')
                check(d.rendering.time_flow=='away-from-figures' and d.rendering.area=='subtle'
                    and d.rendering.extrema=='visible-high-low'
                    and type(d.rendering.area_opacity_percent)=='number'
                    and d.rendering.area_opacity_percent%1==0
                    and d.rendering.area_opacity_percent>=3
                    and d.rendering.area_opacity_percent<=18,id..' performance rendering')
            end
        end
    end
    local slots={['internet.hero']='product',['internet.source.glance']='internet-connection',
        ['internet.source.workspace']='internet-connection',
        ['internet.source.measured_capacity']='internet-connection',
        ['internet.source.performance.glance']='internet-connection',
        ['internet.source.capacity.glance']='internet-connection',
        ['internet.source.usage.glance']='internet-connection',
        ['internet.source.signal']='internet-connection'}
    only(source.placements,slots,'placements')
    for slot,resource in pairs(slots) do
        local id=source.placements[slot]
        check(type(id)=='string' and ids[id]==resource,'invalid placement '..slot)
    end
    only(source.presentations,presentation_modes,'presentations')
    for mode in pairs(presentation_modes) do
        local p=source.presentations[mode]
        check(p~=nil,'missing presentation '..mode)
        only(p,{height=true,axes=true,legend=true,table=true,points=true,curve=true,blend_ms=true,window_ms=true},'presentations.'..mode)
        check(heights[p.height] and axes[p.axes],'presentations.'..mode..' axes or height')
        check(type(p.legend)=='boolean' and type(p.table)=='boolean' and type(p.points)=='boolean','presentations.'..mode..' flags')
        check(p.curve=='rounded-step','presentations.'..mode..' curve')
        check(type(p.window_ms)=='number' and p.window_ms%1==0
            and p.window_ms>=10000 and p.window_ms<=3600000,'presentations.'..mode..' window_ms')
        check(type(p.blend_ms)=='number' and p.blend_ms%1==0 and p.blend_ms>=0
            and p.blend_ms<=1200,'presentations.'..mode..' blend_ms')
    end
    return source
end
return M
