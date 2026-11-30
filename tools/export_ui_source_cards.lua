-- Reproducible browser fixture from the validated Lua source card composition (no npm/build).
-- From repo root: texlua tools/export_ui_source_cards.lua > tests/frontend/fixtures/internet-source-card.json
package.path='src/?.lua;'..package.path
local model=require('services.ui.description.internet_source_card_compiler').compile()
local function json_string(str)
    return '"'..str:gsub('\\','\\\\'):gsub('"','\\"'):gsub('\n','\\n')..'"'
end
local function encode(value)
    if type(value)=='string' then return json_string(value) end
    if type(value)=='boolean' then return value and 'true' or 'false' end
    if type(value)=='number' then return tostring(value) end
    assert(type(value)=='table','non-serialisable chart contract')
    local array=#value>0
    if array then
        local out={}
        for i=1,#value do out[i]=encode(value[i]) end
        return '['..table.concat(out,',')..']'
    end
    local keys={};for k in pairs(value)do keys[#keys+1]=k end
    table.sort(keys)
    local out={}
    for _,k in ipairs(keys)do out[#out+1]=json_string(k)..':'..encode(value[k]) end
    return '{'..table.concat(out,',')..'}'
end
print(encode(model))
