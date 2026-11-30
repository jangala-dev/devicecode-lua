package.path='src/?.lua;src/?/init.lua;'..package.path
local gate=require 'services.ui.http.demo'
local dev={demo={enabled=true,env='dev',loopback=true},session_cookie_secure=false}
local trusted={kind='development',id='ui-demo-controller'}
local outsider={kind='development',id='visitor'}
local function check(v,name)assert(v,name)end
check(gate.allowed(dev,trusted),'development session allowed')
check(not gate.allowed(dev,outsider),'visitor rejected')
check(not gate.allowed({demo={enabled=true,env='prod',loopback=true}},trusted),'production rejected')
check(not gate.allowed({demo={enabled=true,env='dev',loopback=false}},trusted),'non-loopback rejected')
check(not gate.allowed({demo={enabled=false,env='dev',loopback=true}},trusted),'disabled rejected')
local good={headers={origin='http://127.0.0.1:18089',host='127.0.0.1:18089'}}
check(gate.mutation_allowed(good,dev,trusted),'same origin POST')
local bad={headers={origin='http://evil.example',host='127.0.0.1:18089'}}
check(not gate.mutation_allowed(bad,dev,trusted),'cross-origin POST rejected')
check(not gate.mutation_allowed({headers={host='127.0.0.1:18089'}},dev,trusted),'missing origin rejected')
local expected={'snapshot','submit','control'}
for _,method in ipairs(expected)do
 local topic=gate.topic(method)
 check(table.concat(topic,'/')=='cap/ui-mockup/main/rpc/'..method,'private endpoint contract')
end
print('PASS Stage 3 development HTTP session/origin guards (10 cases)')
