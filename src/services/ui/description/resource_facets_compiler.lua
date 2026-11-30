-- Strict finite compiler for semantic resource facets; never evaluates UI code.
local M = {}
local defaults = require 'services.ui.description.resource_facets'
local allowed_ids = {
    ['internet.uplink.connectivity']=true,['internet.uplink.routing']=true,
    ['internet.uplink.subscription']=true,['local-network.bandwidth']=true,
}
local allowed_visual={['connection-flow']=true,['subscription-status']=true,['capacity-gauge']=true}
local allowed_resources={['internet-connection']=true,['local-network']=true}
local allowed_headline={availability=true,routing=true,subscription=true,bandwidth=true}
local allowed_sections={connection=true,routing=true,['mobile-service']=true,relationships=true,evidence=true}
local function check(ok,msg) if not ok then error('resource facets: '..msg,0) end end
local function only(t,fields,where)
    check(type(t)=='table' and getmetatable(t)==nil,where..' expected table')
    for k in pairs(t) do check(fields[k]==true,where..' unknown field '..tostring(k)) end
end
local function list(t,where,allow_empty,allow)
    check(type(t)=='table' and #t<=(allow_empty and 8 or 12) and (allow_empty or #t>0),where..' invalid list')
    local seen={}
    for i,v in ipairs(t) do
        check(type(v)=='string' and #v<120 and v:match('^[%l][%l%d%-%._]*$'),where..' invalid reference')
        check(not seen[v] and (not allow or allow[v]),where..' duplicate or unsupported reference')
        seen[v]=true
    end
    for k in pairs(t) do check(type(k)=='number' and k>0 and k<=#t and k%1==0,where..' non-array key') end
end
function M.compile(source)
    source=source or defaults
    only(source,{schema=true,facets=true},'root')
    check(source.schema=='devicecode.ui.resource-facets/2','unsupported schema')
    only(source.facets,allowed_ids,'facets')
    for id in pairs(allowed_ids) do
        local f=source.facets[id]
        check(f~=nil,'missing '..id)
        only(f,{resource=true,label=true,information=true,control=true,related=true,glance=true,workspace=true},id)
        check(allowed_resources[f.resource],id..' resource')
        check(type(f.label)=='string' and #f.label>0 and #f.label<=100,id..' label')
        for _,name in ipairs({'information','control','related'}) do list(f[name],id..'.'..name) end
        only(f.glance,{visual=true,headline=true,facts=true},id..'.glance')
        check(allowed_visual[f.glance.visual] and allowed_headline[f.glance.headline],id..' glance')
        list(f.glance.facts,id..'.glance.facts')
        for _,fact in ipairs(f.glance.facts) do
            local known=false
            for _,field in ipairs(f.information) do if fact==field then known=true;break end end
            check(known,id..' glance fact not in information')
        end
        only(f.workspace,{sections=true},id..'.workspace')
        list(f.workspace.sections,id..'.workspace.sections',false,allowed_sections)
    end
    return source
end
return M
