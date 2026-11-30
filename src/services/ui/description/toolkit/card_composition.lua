-- Recursive card compositions are data, not templates containing executable
-- code. A domain registers the finite set of leaf renderers it can supply.
local M={}
local function check(ok,why) if not ok then error('card composition: '..why,0) end end
local function fields(t,allowed)
    check(type(t)=='table' and getmetatable(t)==nil,'expected plain table')
    for k in pairs(t) do check(allowed[k], 'unknown field '..tostring(k)) end
end
local function member(v,choices) for _,x in ipairs(choices) do if v==x then return true end end return false end
local function integer(v,lo,hi) return type(v)=='number' and v%1==0 and v>=lo and v<=hi end
local function name(v) return type(v)=='string' and #v<=96 and v:match('^[a-z][a-z0-9_.%-]*$') end
local function list(t,lo,hi)
    check(type(t)=='table' and getmetatable(t)==nil and #t>=lo and #t<=hi,'invalid list length')
    for k in pairs(t) do check(integer(k,1,#t),'non-list field') end
end
local headings={'auto','full','partial','hidden'}
local surfaces={'auto','independent','integrated','separated','bare'}
local function policy(n)
    check(member(n.heading,headings),'invalid heading')
    check(member(n.surface,surfaces),'invalid surface')
end
function M.compile(c,renderers)
    fields(c,{schema=true,default=true,presentations=true,definitions=true,collection=true})
    check(c.schema=='devicecode.ui.card-composition/1','schema')
    check(type(c.definitions)=='table' and getmetatable(c.definitions)==nil,'definitions')
    local count=0
    for id,d in pairs(c.definitions) do
        count=count+1;check(count<=64 and name(id),'definition identifier/count')
        fields(d,{kind=true,renderer=true,heading=true,surface=true,heading_key=true,layout=true,gap=true,min_width_px=true,max_columns=true,children=true})
        policy(d)
        if d.kind=='leaf' then
            check(renderers[d.renderer]==true and d.children==nil and d.layout==nil and d.gap==nil and d.min_width_px==nil and d.max_columns==nil and d.heading_key==nil,'invalid leaf')
        else
            check(d.kind=='group' and d.renderer==nil and name(d.heading_key),'invalid group')
            check(member(d.layout,{'stack','adaptive'}) and member(d.gap,{'tight','normal','section'}),'layout/gap')
            check(integer(d.min_width_px,180,1000) and integer(d.max_columns,1,4),'group geometry')
            list(d.children,1,16)
            for _,child in ipairs(d.children) do
                fields(child,{ref=true,heading=true,surface=true})
                check(name(child.ref) and c.definitions[child.ref]~=nil,'unknown child reference')
                policy(child)
            end
        end
    end
    check(count>0,'empty definitions')
    -- Check every definition, even one not reachable from today's default.
    -- Bound both recursion and expansion (shared definitions can be reused).
    local function visit(id,active,depth,budget)
        check(depth<=12 and not active[id],'cycle or excessive depth')
        budget.n=budget.n+1;check(budget.n<=256,'excessive expanded size')
        active[id]=true
        for _,child in ipairs(c.definitions[id].children or {}) do visit(child.ref,active,depth+1,budget) end
        active[id]=nil
    end
    for id in pairs(c.definitions) do visit(id,{},1,{n=0}) end
    check(type(c.presentations)=='table' and getmetatable(c.presentations)==nil,'presentations')
    local n=0
    for id,ref in pairs(c.presentations) do
        n=n+1;check(n<=16 and name(id) and name(ref) and c.definitions[ref] and c.definitions[ref].kind=='group','presentation reference')
    end
    check(name(c.default) and c.presentations[c.default]~=nil,'default presentation')
    local col=c.collection
    fields(col,{default=true,modes=true,rail_min_width_px=true,rail_width_px=true,rail_peek_px=true,grid_min_width_px=true,rail_max_width_px=true,gap=true,columns=true})
    list(col.modes,1,3)
    local seen={}
    for _,mode in ipairs(col.modes) do
        fields(mode,{id=true,layout=true,label=true,item_presentation=true,chart_scale=true})
        check(name(mode.id) and not seen[mode.id] and name(mode.label) and member(mode.layout,{'horizontal-scroll','responsive-grid','list'}),'collection mode')
        check(mode.item_presentation==(mode.layout=='list' and 'compact-row' or 'card'),'item presentation')
        check(member(mode.chart_scale,{'independent','shared'}),'chart scale')
        seen[mode.id]=true
    end
    check(seen[col.default] and integer(col.rail_width_px,260,800) and integer(col.rail_peek_px,40,120) and integer(col.grid_min_width_px,260,1200) and member(col.gap,{'tight','normal','section'}),'collection geometry/default')
    check(integer(col.rail_min_width_px,260,col.rail_width_px),'rail minimum')
    check(integer(col.rail_max_width_px,col.rail_width_px,1000),'rail maximum')
    list(col.columns,1,16)
    local columns={}
    for _,column in ipairs(col.columns) do
        fields(column,{id=true,label=true,sortable=true})
        check(name(column.id) and not columns[column.id] and name(column.label) and type(column.sortable)=='boolean','column')
        columns[column.id]=true
    end
    return c
end
return M
