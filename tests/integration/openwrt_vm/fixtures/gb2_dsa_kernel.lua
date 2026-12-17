-- Runs only in the disposable local VM, never through the onbox runner.
package.path = './src/?.lua;' .. package.path
local json = require 'cjson.safe'
local parse = require 'services.hal.backends.wired.dsa_observation'
local phase = assert(arg[1])
local plan = assert(json.decode(assert(io.open(phase .. '.json')):read('*a')))
-- JSON object keys are strings; verification expects numeric VLAN keys.
local vlans = {}; for vid, members in pairs(plan.switch.vlans) do vlans[tonumber(vid)] = members end
plan.switch.vlans = vlans
local function read(cmd)
	local p = assert(io.popen(cmd)); local text = p:read('*a'); assert(p:close()); return text
end
if arg[2] == 'apply' then
	local c = require('uci').cursor()
	local remove = {}
	c:foreach('network', nil, function(s)
		if s['.name'] == 'dev_wired_switch' or s['.name']:match('^wired_vlan_')
			or s['.name']:match('^dev_bridge_') or s['.name'] == 'gb2_probe'
			or s['.name'] == 'gb2_cpu_probe' then remove[#remove + 1] = s['.name'] end
	end)
	for _, name in ipairs(remove) do c:delete('network', name) end
	for _, ch in ipairs(plan.changes) do
		assert(ch.op == 'set')
		if ch.value == nil then assert(c:set('network', ch.section, ch.option))
		else assert(c:set('network', ch.section, ch.option, ch.value)) end
	end
	-- Keep the separate br-lan management plane; activate the tested switch.
	assert(c:set('network', 'gb2_probe', 'interface'))
	assert(c:set('network', 'gb2_probe', 'proto', 'none'))
	assert(c:set('network', 'gb2_probe', 'device', 'br-ports'))
	if phase == 'reassign' then
		-- Activate a CPU-facing test destination for the reassigned port.
		assert(c:set('network', 'gb2_cpu_probe', 'interface'))
		assert(c:set('network', 'gb2_cpu_probe', 'proto', 'none'))
		assert(c:set('network', 'gb2_cpu_probe', 'device', 'br-ports.8'))
	end
	assert(c:commit('network'))
	return
end
local rows = assert(parse.vlans(read('bridge -j vlan show')))
local links = assert(parse.links(read('ip -j -d link show')))
assert(parse.verify(plan.switch, rows, links))
assert(not links.eth1.master, 'WAN must stay separate')
assert(not rows.lan1 or not rows.lan1.pvid or rows.lan1.pvid ~= 1, 'no default VLAN leakage')
print('GetBox DSA kernel readback: ' .. phase .. ' passed')
