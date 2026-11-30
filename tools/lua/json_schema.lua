-- Minimal strict JSON Schema draft 2020-12 subset for the three UI v1 schemas.
-- Fails closed on unsupported schema keywords instead of silently ignoring them.
local json=require 'tools.lua.json_io'
local M={}
local supported={
 ['$schema']=true,['$id']=true,['$defs']=true,title=true,description=true,
 type=true,properties=true,required=true,additionalProperties=true,patternProperties=true,
 minProperties=true,maxProperties=true,minItems=true,maxItems=true,uniqueItems=true,
 items=true,enum=true,['const']=true,minimum=true,maximum=true,
 minLength=true,maxLength=true,pattern=true,format=true,
 allOf=true,['if']=true,['then']=true,['else']=true,['$ref']=true,
}
local function count(t) local n=0;for _ in pairs(t) do n=n+1 end;return n end
-- lua-cjson decodes empty arrays and objects to the same empty table.
-- Accept that ambiguity only for empty values, and use the schema's expected
-- type to choose which validation branch to take.
local function is_array(v)
    if type(v)~='table' or v==json.null then return false end
    local n=0
    for k in pairs(v) do
        if type(k)~='number' or k<1 or k%1~=0 then return false end
        n=n+1
    end
    return n==#v
end
local function expects_object(spec)
    if spec.type=='object' then return true end
    if spec.type=='array' then return false end
    return spec.properties~=nil or spec.required~=nil or spec.patternProperties~=nil
end
local function same(a,b)
    if type(a)~=type(b) then return false end
    if type(a)~='table' then return a==b end
    if is_array(a)~=is_array(b) then return false end
    for k,v in pairs(a) do if not same(v,b[k]) then return false end end
    for k in pairs(b) do if a[k]==nil then return false end end
    return true
end
local function type_matches(value,kind)
    if kind=='null' then return value==json.null end
    if kind=='object' then return type(value)=='table' and value~=json.null and (next(value)==nil or not is_array(value)) end
    if kind=='array' then return is_array(value) end
    if kind=='integer' then return type(value)=='number' and value%1==0 end
    if kind=='number' then return type(value)=='number' end
    return type(value)==kind
end
local function regex_matches(value,pattern)
    if pattern == '^(identity|state|intent|effective|applied)(\\.[a-z][a-z0-9_]*)+$' then
        local prefix,rest=value:match('^([^.]+)%.(.+)$')
        if not ({identity=true,state=true,intent=true,effective=true,applied=true})[prefix] then return false end
        for part in rest:gmatch('[^.]+') do
            if not part:match('^[a-z][a-z0-9_]*$') then return false end
        end
        return not rest:find('%.%.',1) and rest:sub(-1)~='.'
    end
    if pattern:find('\\',1,true) or pattern:find('|',1,true) or pattern:find('(',1,true) then
        error('unsupported JSON Schema regular expression: '..pattern)
    end
    return value:match(pattern) ~= nil
end
local function check_schema(node)
    if type(node)=='boolean' then return end
    assert(type(node)=='table','schema must be an object or boolean')
    for key,value in pairs(node) do
        assert(supported[key], 'unsupported JSON Schema keyword: '..tostring(key))
        if key=='properties' or key=='patternProperties' or key=='$defs' then
            for _,sub in pairs(value) do check_schema(sub) end
        elseif key=='items' or key=='if' or key=='then' or key=='else' or key=='additionalProperties' then
            check_schema(value)
        elseif key=='allOf' then for _,sub in ipairs(value) do check_schema(sub) end end
    end
end
function M.validate(root,instance)
    check_schema(root)
    local errors={}
    local function add(path,msg) errors[#errors+1]=path..': '..msg end
    local function visit(spec,data,path,depth,record)
        if depth>100 then error('schema traversal too deep') end
        if spec==true then return end
        if spec==false then if record then add(path,'forbidden by schema') end;return end
        if spec['$ref'] then
            local ref=spec['$ref']
            assert(ref:sub(1,2)=='#/','only local JSON Schema references supported')
            local target=root
            for token in ref:sub(3):gmatch('[^/]+') do
                token=token:gsub('~1','/'):gsub('~0','~')
                assert(type(target)=='table' and target[token]~=nil,'unknown schema reference '..ref)
                target=target[token]
            end
            visit(target,data,path,depth+1,record)
        end
        if spec.type then
            local ok=false
            if type(spec.type)=='table' then
                for _,kind in ipairs(spec.type) do if type_matches(data,kind) then ok=true end end
            else ok=type_matches(data,spec.type) end
            if not ok then if record then add(path,'type mismatch: expected '..tostring(spec.type)) end;return end
        end
        if spec['const']~=nil and not same(data,spec['const']) and record then add(path,'constant mismatch') end
        if spec.enum then
            local found=false;for _,v in ipairs(spec.enum) do if same(data,v) then found=true;break end end
            if not found and record then add(path,'value is not in enum') end
        end
        if type(data)=='number' then
            if spec.minimum and data<spec.minimum and record then add(path,'below minimum') end
            if spec.maximum and data>spec.maximum and record then add(path,'above maximum') end
        elseif type(data)=='string' then
            if spec.minLength and #data<spec.minLength and record then add(path,'string too short') end
            if spec.maxLength and #data>spec.maxLength and record then add(path,'string too long') end
            if spec.pattern and not regex_matches(data,spec.pattern) and record then add(path,'pattern mismatch') end
            if spec.format=='date-time' and not data:match('^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%d') and record then add(path,'invalid date-time') end
            if spec.format and spec.format~='date-time' then error('unsupported format: '..tostring(spec.format)) end
        elseif is_array(data) and not (next(data)==nil and expects_object(spec)) then
            local n=#data
            if spec.minItems and n<spec.minItems and record then add(path,'too few items') end
            if spec.maxItems and n>spec.maxItems and record then add(path,'too many items') end
            if spec.uniqueItems then
                for i=1,n do for j=i+1,n do
                    if same(data[i],data[j]) and record then add(path,'duplicate array value');break end
                end end
            end
            if spec.items then for i,v in ipairs(data) do visit(spec.items,v,path..'/'..i,depth+1,record) end end
        elseif type(data)=='table' and data~=json.null then
            local n=count(data)
            if spec.minProperties and n<spec.minProperties and record then add(path,'too few properties') end
            if spec.maxProperties and n>spec.maxProperties and record then add(path,'too many properties') end
            if spec.required then
                for _,key in ipairs(spec.required) do
                    if data[key]==nil and record then add(path,'missing required field '..key) end
                end
            end
            for key,val in pairs(data) do
                local matched=false
                if spec.properties and spec.properties[key]~=nil then
                    matched=true;visit(spec.properties[key],val,path..'/'..key,depth+1,record)
                end
                if spec.patternProperties then
                    for pattern,sub in pairs(spec.patternProperties) do
                        if regex_matches(key,pattern) then
                            matched=true;visit(sub,val,path..'/'..key,depth+1,record)
                        end
                    end
                end
                if not matched and spec.additionalProperties~=nil then
                    visit(spec.additionalProperties,val,path..'/'..key,depth+1,record)
                end
            end
        end
        if spec.allOf then for _,sub in ipairs(spec.allOf) do visit(sub,data,path,depth+1,record) end end
        if spec['if'] then
            local before=#errors
            visit(spec['if'],data,path,depth+1,true)
            local matches=#errors==before
            while #errors>before do errors[#errors]=nil end
            local condition=matches and spec['then'] or spec['else']
            if condition then visit(condition,data,path,depth+1,record) end
        end
    end
    visit(root,instance,'$',0,true)
    return errors
end
return M
