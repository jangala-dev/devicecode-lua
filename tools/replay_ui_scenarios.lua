-- Replay all canonical scenarios inside this Lua process using the reference engine.
-- Uses lua-cjson for loading and saving; requires no Python or code generation.
-- Run: texlua tools/replay_ui_scenarios.lua [--trace-dir DIR]
package.path='./?.lua;src/?.lua;src/?/init.lua;'..package.path
local json=require 'tools.lua.json_io'
local replay=require 'tests.simulation.replay'
local names={'authority-guards','clinic-bandwidth','public-offline'}
local base='docs/specs/ui-model/v1/examples/'
local trace_dir
if #arg>0 then
    if #arg~=2 or arg[1]~='--trace-dir' then
        error('usage: texlua tools/replay_ui_scenarios.lua [--trace-dir DIR]')
    end
    trace_dir=arg[2]
    assert(trace_dir~='' and not trace_dir:find('%z'),'invalid trace directory')
    local quote="'"..trace_dir:gsub("'", "'\\''").."'"
    local status=os.execute('mkdir -p -- '..quote)
    assert(status==true or status==0, 'unable to create trace directory')
end
for _,name in ipairs(names) do
    local scenario,err=json.load(base..name..'.scenario.json')
    assert(scenario,err)
    assert(scenario.schema=='devicecode.ui.scenario/1', 'incorrect scenario schema')
    local result=replay(scenario)
    if trace_dir then
        local ok,write_err=json.save(trace_dir..'/'..name..'.scenario.trace.json',result)
        assert(ok,write_err)
    end
    print(string.format('PASS %s  assertions=%d  trace_events=%d  virtual_ms=%d',
        result.scenario, #(result.assertions or {})+#(result.decision_assertions or {}),
        #(result.trace or {}),result.end_at_ms))
end
