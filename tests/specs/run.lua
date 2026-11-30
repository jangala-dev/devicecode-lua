-- UI model v1 regression tests: pure Lua plus Devicecode's existing lua-cjson.
-- Run from repository root: texlua tests/specs/run.lua
package.path='./?.lua;src/?.lua;src/?/init.lua;'..package.path
local json=require 'tools.lua.json_io'
local verify=require 'tools.lua.model_validation'
local base='docs/specs/ui-model/v1/'
local tests={}
local function add(name,fn) tests[#tests+1]={name=name,fn=fn} end
local function invalid(data,expected)
    local errors=verify.validate_data(data)
    for _,err in ipairs(errors) do
        if err:find(expected,1,true) then return end
    end
    error('expected '..expected..' but got: '..table.concat(errors,'; '),2)
end
local function fixture() return verify.load(base) end
add('canonical JSON Schemas and references validate',function()
    local errors=verify.validate(base)
    assert(#errors==0, table.concat(errors,'; '))
end)
add('stock NET config remains separate from canonical bandwidth Intent',function()
    local actual=assert(json.load('src/configs/bigbox-v1-cm-2.json'))
    local shaping=actual.net.data.segments.jan.shaping.host_default
    local bandwidth=fixture().scenarios[2].resources['local-network/jan'].intent.bandwidth
    assert(shaping.mode=='budgeted_peak' and shaping.all_hosts==true)
    assert(bandwidth.schema=='devicecode.network.bandwidth-policy/3')
    assert(bandwidth.scope=='ip-host' and bandwidth.mode=='budgeted_peak')
    assert(type(bandwidth.download.sustained_bps)=='number')
    assert(type(bandwidth.download.burst_budget_bytes)=='number')
    assert(bandwidth.upload.peak_bps==bandwidth.upload.sustained_bps)
    -- Stock NET strings are implementation facts, not a v1 UI form contract.
    assert(type(shaping.download.sustained_rate)=='string')
end)
add('public views cannot expose privileged fields',function()
    local d=fixture()
    d.ui.views['network-public-glance'].fields[#d.ui.views['network-public-glance'].fields+1]='intent.bandwidth'
    invalid(d,'not public-candidate')
end)
add('editor must reference a semantic operation',function()
    local d=fixture()
    d.ui.views['bandwidth-editor'].operation='raw.cfg/net.write'
    invalid(d,'unknown semantic operation')
end)
add('Grants refer to a matching Principal and Epoch',function()
    local d=fixture()
    d.scenarios[2].authority.grants[1].epoch='missing-epoch'
    invalid(d,'invalid Principal/Epoch association')
end)
add('unauthorised Intent requires an expected rejection',function()
    local d=fixture()
    d.scenarios[2].schedule[1].actor='visitor'
    invalid(d,'missing scoped grant')
end)
add('incorrect initial-state assertion is rejected',function()
    local d=fixture()
    d.scenarios[2].assertions[1].equals=99999
    invalid(d,'initial assertion failed')
end)
add('locale catalogues must contain all translation keys',function()
    local d=fixture()
    d.locales.fr['network.health']=nil
    invalid(d,'locale fr: missing')
end)
add('wallboard is low detail on a large canvas',function()
    local compositions={}
    for _,comp in ipairs(fixture().ui.compositions) do compositions[comp.id]=comp end
    assert(compositions['network-wallboard'].when.space=='wallboard')
    assert(compositions['network-wallboard'].when.detail=='essential')
    assert(compositions['bandwidth-workspace'].navigation=='persistent-context')
    assert(compositions['bandwidth-phone'].navigation=='focus-stack')
end)
add('JSON schema validator rejects an invalid resource type',function()
    local d=fixture()
    d.ui.views['network-glance'].fields='not-a-list'
    local failures=require('tools.lua.json_schema').validate(d.schemas['ui-description'],d.ui)
    assert(#failures>0)
end)
add('development profile serves only the explicit mock static root',function()
    local f=assert(io.open('src/devices/ui-mockup.lua','rb'))
    local content=f:read('*a');f:close()
    assert(content:find('development_only = true',1,true))
    assert(content:find("static = { root = 'services/ui/www-demo' }",1,true))
    local f=assert(io.open('src/services/ui/www-demo/index.html','rb'));f:close()
end)
add('semantic frontend files are shipped',function()
    for _,name in ipairs({'app/main.js','app/semantics.js','app/views.js','app/state.js','app/i18n.js','app/styles.css','vendor/van-1.6.2.min.js'}) do
        local f=io.open('src/services/ui/www-demo/'..name,'rb')
        assert(f,'missing browser file: '..name)
        f:close()
    end
end)
add('dev launcher forwards the selected service config',function()
    local function contents(path)
        local f=assert(io.open(path,'rb')); local out=f:read('*a');f:close();return out
    end
    assert(contents('src/devicecode/main.lua'):find('config       = extra_opts and extra_opts.config or nil',1,true))
    assert(contents('src/devices/ui-mockup.lua'):find("scenario = 'clinic-bandwidth'",1,true))
    assert(contents('src/services/ui_mockup/service.lua'):find("if opts.env ~= 'dev'",1,true))
end)
local passed=0
for _,test in ipairs(tests) do
    local ok,err=pcall(test.fn)
    if not ok then io.stderr:write('FAIL ',test.name,': ',tostring(err),'\n');os.exit(1) end
    print('PASS '..test.name)
    passed=passed+1
end
print('PASSED '..passed..' Lua specification and asset tests')
