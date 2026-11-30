-- Keep canonical UI descriptions and development fixtures byte-for-byte aligned.
-- Run from repository root: texlua tools/sync_ui_demo.lua [--check]
local root = 'docs/specs/ui-model/v1/examples/'
local web = 'src/services/ui/www-demo/model/'
local mock = 'src/services/ui_mockup/scenarios/'
local public_files = {'resources.json', 'bandwidth.ui.json', 'locales/en-GB.json', 'locales/fr.json'}
local private_files = {
    'authority-guards.scenario.json', 'clinic-bandwidth.scenario.json',
    'public-offline.scenario.json', 'internet-sources.scenario.json',
}
local check = arg[1] == '--check'
if arg[1] and not check then error('usage: texlua tools/sync_ui_demo.lua [--check]') end
local stale = {}
local function read(path)
    local f, err = io.open(path,'rb')
    if not f then return nil, err end
    local body = f:read('*a');f:close();return body
end
local function copy_file(name, destination)
    local source = assert(read(root..name))
    local current = read(destination..name)
    if check then
        if current ~= source then stale[#stale+1] = destination..name end
    elseif current ~= source then
        local f, err=io.open(destination..name, 'wb')
        assert(f, (destination..name)..': '..tostring(err))
        assert(f:write(source));f:close()
    end
end
for _,name in ipairs(public_files) do copy_file(name,web) end
for _,name in ipairs(private_files) do
    -- Scenario definitions include simulated identities and Grants: never web assets.
    local exposed=web..name
    if read(exposed) then
        if check then stale[#stale+1]=exposed..' (must not be web-served)'
        else assert(os.remove(exposed)) end
    end
    copy_file(name,mock)
end
if #stale>0 then
    io.stderr:write('UI fixtures are stale; run texlua tools/sync_ui_demo.lua:\n')
    for _,file in ipairs(stale) do io.stderr:write(' - ',file,'\n') end
    os.exit(1)
end
print(check and 'UI demo fixture copies are current.' or 'UI demo fixtures synchronised.')
