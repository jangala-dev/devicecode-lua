-- Cross-reference and semantic invariant validation for UI model v1.
-- Independent of a Devicecode runtime; suitable for texlua and LuaJIT.
local json=require 'tools.lua.json_io'
local schema=require 'tools.lua.json_schema'
local M={}
local function keys(t) local k={};for name in pairs(t or {}) do k[#k+1]=name end;table.sort(k);return k end
local function contains(t,value) for _,v in ipairs(t or {}) do if v==value then return true end end;return false end
local function count(t) local n=0;for _ in pairs(t or {}) do n=n+1 end;return n end
local function same(a,b)
    if type(a)~=type(b) then return false end
    if type(a)~='table' then return a==b end
    for k,v in pairs(a) do if not same(v,b[k]) then return false end end
    for k in pairs(b) do if a[k]==nil then return false end end
    return true
end
local function path_value(tree,path)
    local value=tree
    for part in path:gmatch('[^.]+') do
        if type(value)~='table' then return nil end
        value=value[part]
    end
    return value
end
local function array_shape(value)
    if type(value)~='table' or value==json.null then return false end
    local n=0
    for k in pairs(value) do
        if type(k)~='number' or k<1 or k%1~=0 then return false end
        n=n+1
    end
    return n==#value
end
local function field_matches(value,field)
    if value==nil then return true end
    if value==json.null then return field.nullable==true end
    local kind=field.type
    if kind=='string' or kind=='enum' or kind=='timestamp' then
        return type(value)=='string' and (kind~='enum' or contains(field.values,value))
    elseif kind=='integer' then return type(value)=='number' and value%1==0 and (not field.min or value>=field.min) and (not field.max or value<=field.max)
    elseif kind=='number' then return type(value)=='number'
    elseif kind=='boolean' then return type(value)=='boolean'
    elseif kind=='list' then return array_shape(value)
    elseif kind=='object' then return type(value)=='table' and (next(value)==nil or not array_shape(value)) end
    return false
end
-- A declared semantic object is a typed boundary: assertions may address
-- fields inside it without reintroducing obsolete per-input UI field paths.
local function supports_assertion_path(fields, path)
    if fields[path] then return true end
    for name, field in pairs(fields or {}) do
        if field.type == 'object' and path:sub(1, #name + 1) == name .. '.' then
            return true
        end
    end
    return false
end
local function resource_path(target)
    return target:match('^([^%.]+)%.(.+)$')
end
function M.validate_data(data)
    local errors={}
    local function fail(msg) errors[#errors+1]=msg end
    local catalogue=data.catalogue
    local ui=data.ui
    local scenarios=data.scenarios
    local locales=data.locales
    local types=catalogue.types or {}
    local translation_keys={}
    local function key(k) if k then translation_keys[k]=true end end
    for _,name in ipairs(keys(types)) do
        local def=types[name];local fields=def.fields or {}
        key(def.label);key(def.description_key)
        if not fields[def.identity_field] then fail(name..': identity_field undefined') end
        for _,fname in ipairs(keys(fields)) do
            local f=fields[fname];key(f.label);key(f.description_key)
            if f.type=='enum' then
                local labels=f.value_label_keys or {}
                if count(labels)~=#(f.values or {}) then fail(name..'.'..fname..': incomplete enum value labels') end
                for _,value in ipairs(f.values or {}) do
                    if not labels[value] then fail(name..'.'..fname..': incomplete enum value labels') end
                    key(labels[value])
                end
            end
            if fname:match('^[^.]+')~=f.source then fail(name..'.'..fname..': field source mismatch') end
        end
        for opname,op in pairs(def.operations or {}) do
            key(op.description_key)
            for _,path in ipairs(op.inputs or {}) do
                if not fields[path] or fields[path].source~='intent' then fail(name..'.'..opname..': input '..path..' must be a declared Intent field') end
            end
            if op.kind=='intent' and not contains(op.guards,'expected-revision') then
                fail(name..'.'..opname..': missing revision protection')
            end
        end
    end
    for _,name in ipairs(keys(ui.views)) do
        local view=ui.views[name]
        local typ=types[view.resource]
        if not typ then fail('view '..name..': unknown resource type '..tostring(view.resource))
        else
            local fields=typ.fields
            key(view.title_key);key(view.description_key);key(view.accessible_summary_key)
            for _,fname in ipairs(view.fields or {}) do
                if not fields[fname] then fail('view '..name..': unknown field '..fname) end
            end
            local seen={}
            for _,section in ipairs(view.sections or {}) do
                key(section.title_key);key(section.hint_key)
                for _,fname in ipairs(section.fields or {}) do
                    if not contains(view.fields,fname) then fail('view '..name..': section references field absent from view: '..fname) end
                    if seen[fname] then fail('view '..name..': field in multiple sections: '..fname) end
                    seen[fname]=true
                end
            end
            for _,constraint in ipairs(view.constraints or {}) do
                key(constraint.message_key)
                for _,side in ipairs({'left','right'}) do
                    local field=constraint[side]
                    if not contains(view.fields,field) then fail('view '..name..': constraint references unknown input '..tostring(field))
                    elseif fields[field] and fields[field].type~='integer' and fields[field].type~='number' then
                        fail('view '..name..': numeric constraint requires numeric fields')
                    end
                end
            end
            local operation=view.operation
            if view.kind=='editor' and not operation then fail('view '..name..': editor must name a semantic operation') end
            if operation then
                local op=typ.operations[operation]
                if not op then fail('view '..name..': unknown semantic operation '..operation)
                else
                    for _,input in ipairs(view.inputs or {}) do
                        if not contains(op.inputs,input) then fail('view '..name..': editor input is not in operation inputs') end
                    end
                end
            end
        end
    end
    local comp_seen={}
    for _,comp in ipairs(ui.compositions or {}) do
        if comp_seen[comp.id] then fail('composition ids must be unique') end
        comp_seen[comp.id]=true
        local regions={}
        for _,region in ipairs(comp.regions or {}) do
            if regions[region.id] then fail('composition '..comp.id..': duplicate region id') end
            regions[region.id]=true
            local view=ui.views[region.view]
            if not view then fail('composition '..comp.id..': missing view '..tostring(region.view))
            else
                if comp.when.mode=='monitor' and view.kind=='editor' then
                    fail('composition '..comp.id..': monitoring must not contain editor')
                end
                if comp.when.surface=='public-network' then
                    if view.operation then fail('composition '..comp.id..': public surface may not expose operations') end
                    for _,fname in ipairs(view.fields or {}) do
                        local f=types[view.resource].fields[fname]
                        if f and f.exposure~='public-candidate' then
                            fail('composition '..comp.id..': field '..fname..' not public-candidate')
                        end
                    end
                end
            end
        end
    end
    if not locales['en-GB'] or count(locales)<2 then fail('Provide English and one complete additional test locale') end
    for loc,translations in pairs(locales) do
        for k in pairs(translation_keys) do
            if translations[k]==nil then fail('locale '..loc..': missing '..k) end
        end
        for k,v in pairs(translations) do
            if type(v)~='string' or v:match('^%s*$') then fail('locale '..loc..': blank/invalid translation '..k) end
        end
    end
    for _,scenario in ipairs(scenarios) do
        local sid=scenario.id
        local actors,epochs={},{}
        for _,a in ipairs(scenario.actors or {}) do actors[a.id]=a end
        for _,e in ipairs(scenario.authority.epochs or {}) do epochs[e.id]=e end
        local grants=scenario.authority.grants or {}
        for _,grant in ipairs(grants) do
            local epoch=epochs[grant.epoch]
            if not epoch or epoch.principal~=grant.principal then fail(sid..': Grant has invalid Principal/Epoch association') end
        end
        local resources=scenario.resources
        if scenario.catalogue~='resources.json' then fail(sid..': catalogue must reference examples/resources.json') end
        if not actors[scenario.entry.actor] then fail(sid..': entry actor does not exist') end
        for _,resid in ipairs(keys(resources)) do
            local instance=resources[resid]
            local kind,id=resid:match('^([^/]+)/(.+)$')
            local def=types[kind]
            if not def then fail(sid..': unknown resource type '..tostring(kind))
            else
                local fields=def.fields
                if instance.identity.id~=id then fail(sid..': resource '..resid..' id mismatch') end
                for _,fname in ipairs(keys(fields)) do
                    local val=path_value(instance,fname)
                    if val~=nil and not field_matches(val,fields[fname]) then
                        fail(sid..': invalid value in '..resid..'.'..fname)
                    end
                end
                local function scan(obj,prefix)
                    if type(obj)~='table' or (fields[prefix] and (fields[prefix].type=='object' or fields[prefix].type=='list')) then return end
                    for k,child in pairs(obj) do
                        local p=prefix=='' and k or (prefix..'.'..k)
                        local known=fields[p]~=nil
                        local parent=false
                        if not known then
                            for fname in pairs(fields) do
                                if fname:sub(1,#p+1)==p..'.' then parent=true;break end
                            end
                        end
                        if not known and not parent then fail(sid..': unknown field '..resid..'.'..p)
                        elseif not (known and (fields[p].type=='object' or fields[p].type=='list')) then scan(child,p) end
                    end
                end
                for _,group in ipairs({'identity','state','intent','effective','applied'}) do scan(instance[group] or {},group) end
            end
        end
        local last=-1
        for _,event in ipairs(scenario.schedule or {}) do
            if event.at_ms<last then fail(sid..': schedule must be ordered by virtual time') end
            last=event.at_ms
            local kind,actor,resid=event.kind,actors[event.actor],event.resource
            if event.actor and not actor then fail(sid..': unknown event actor '..event.actor) end
            if resid and not resources[resid] then fail(sid..': unknown event resource '..resid) end
            if kind=='actor.intent.submit' or kind=='actor.capability.invoke' then
                if not actor or not resources[resid] then fail(sid..': actor operation requires actor and resource')
                else
                    local def=types[resid:match('^[^/]+')]
                    local op=def and def.operations[event.operation]
                    if not op then fail(sid..': undefined semantic operation '..tostring(event.operation))
                    else
                        local expected=kind=='actor.intent.submit' and 'intent' or 'capability'
                        if op.kind~=expected then fail(sid..': operation kind differs from event') end
                        local authorised=false
                        for _,g in ipairs(grants) do
                            local e=epochs[g.epoch]
                            if e and g.principal==actor.principal and g.operation==op.grant and g.resource==resid and e.status=='active' then
                                authorised=true
                            end
                        end
                        if not authorised and event.expect_decision~='rejected' then
                            fail(sid..': missing scoped grant for '..event.actor..' (unless testing rejection)')
                        end
                        if not event.payload then fail(sid..': operation missing payload')
                        elseif contains(op.guards,'expected-revision') and event.payload.expected_revision==nil then
                            fail(sid..': operation missing expected_revision')
                        end
                    end
                end
            elseif kind=='authority.epoch.retire' then
                local authorised=false
                for _,g in ipairs(grants) do
                    local e=epochs[g.epoch]
                    if actor and e and g.principal==actor.principal and g.operation=='authority.epoch.retire'
                        and g.resource:match('^product/') and e.status=='active' then authorised=true end
                end
                if not authorised then fail(sid..': Epoch retirement requires an authorised actor') end
                if not epochs[event.target_epoch] then fail(sid..': Epoch retirement needs a known target Epoch') end
            elseif kind=='environment.uplink.set' then
                if not resid or not resid:match('^internet%-connection/') then fail(sid..': uplink change must refer to an internet connection') end
                if not contains({'available','degraded','unavailable'},event.status) then fail(sid..': unknown uplink status') end
            end
        end
        local streams={}
        for _,variation in ipairs(scenario.variation or {}) do
            if streams[variation.stream] then fail(sid..': duplicate variation stream') end
            streams[variation.stream]=true
            local resid,path=resource_path(variation.target)
            local kind=resid and resid:match('^[^/]+')
            local f=kind and types[kind] and types[kind].fields[path]
            if not resources[resid] or not f then fail(sid..': invalid variation target '..variation.target)
            else
                if f.source~='state' or (f.type~='integer' and f.type~='number') then fail(sid..': variation can only affect numeric State') end
                if variation.min>variation.max then fail(sid..': inverted variation bounds') end
                local init=path_value(resources[resid],path)
                if init==nil then fail(sid..': variation target does not exist in initial state')
                elseif init<variation.min or init>variation.max then fail(sid..': initial value outside variation bounds') end
            end
        end
        for _,assertion in ipairs(scenario.assertions or {}) do
            local resid,path=resource_path(assertion.path)
            local kind=resid and resid:match('^[^/]+')
            if not resources[resid] or not types[kind] or not supports_assertion_path(types[kind].fields, path) then
                fail(sid..': unknown assertion path '..tostring(assertion.path))
            elseif assertion.at_ms==0 then
                local actual=path_value(resources[resid],path)
                if actual==nil then fail(sid..': initial assertion path absent: '..assertion.path)
                elseif not same(actual,assertion.equals) then fail(sid..': initial assertion failed at '..assertion.path) end
            end
        end
    end
    table.sort(errors)
    return errors
end
function M.load(base)
    base=base or 'docs/specs/ui-model/v1'
    local function get(filename)
        local value,err=json.load(base..'/'..filename)
        assert(value,base..'/'..filename..': '..tostring(err))
        return value
    end
    local data={catalogue=get('examples/resources.json'),ui=get('examples/bandwidth.ui.json'),scenarios={},locales={},schemas={}}
    for _,name in ipairs({'resource-catalogue','ui-description','scenario'}) do
        data.schemas[name]=get(name..'.schema.json')
    end
    for _,name in ipairs({'authority-guards','clinic-bandwidth','public-offline','internet-sources'}) do
        data.scenarios[#data.scenarios+1]=get('examples/'..name..'.scenario.json')
    end
    for _,name in ipairs({'en-GB','fr'}) do data.locales[name]=get('examples/locales/'..name..'.json') end
    return data
end
function M.validate(base)
    local data=M.load(base)
    local errors={}
    for _,entry in ipairs({
        {'resource-catalogue',data.catalogue}, {'ui-description',data.ui}
    }) do
        local e=schema.validate(data.schemas[entry[1]],entry[2]);for _,msg in ipairs(e) do errors[#errors+1]=entry[1]..': '..msg end
    end
    for i,scenario in ipairs(data.scenarios) do
        local e=schema.validate(data.schemas.scenario,scenario)
        for _,msg in ipairs(e) do errors[#errors+1]=scenario.id..': '..msg end
    end
    local semantic=M.validate_data(data)
    for _,msg in ipairs(semantic) do errors[#errors+1]=msg end
    table.sort(errors)
    return errors
end
return M
