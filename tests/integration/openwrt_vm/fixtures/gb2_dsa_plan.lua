-- Run on the host from the repository root. Produces only a network device plan.
package.path = './src/?.lua;./src/?/init.lua;./vendor/lua-fibers/src/?.lua;' ..
	'./vendor/lua-bus/src/?.lua;./vendor/lua-trie/src/?.lua;' .. package.path
local json = require 'cjson.safe'
local fibers = require 'fibers'
local doc = assert(json.decode(assert(io.open('src/configs/getbox-v2.json')):read('*a')))
local intent = assert(require('services.net.config').normalise(doc.net))
intent = require('services.net.intent_realiser').realise(intent, {})
-- Exercise the optional VLAN compiler explicitly; the product uses a plain bridge.
intent.wired = { bridge = 'br-ports' }
intent.segments.jng.vlan = { id = 32 }
intent.interfaces.jng.members = {}
local wired = assert(require('services.wired.config').normalise(doc.wired))
local assembly = assert(require('services.device.config').to_catalogue(doc.device)).assembly
if arg[1] == 'reassign' then
	-- Test-only destination: the product has only the Jangala LAN.
	intent.segments.probe = { kind = 'user', vlan = { id = 8 } }
	wired.surfaces['lan-1'].attachment.segment = 'probe'
end
if arg[1] == 'disable' then wired.surfaces['lan-1'].enabled = false end
local layout = assert(require('services.wired.layout').bind(wired, assembly))
intent = assert(require('services.net.wired_layout').compile(intent, layout))
fibers.run(function()
	local provider = assert(require('services.hal.backends.network.provider').new({
		provider = 'openwrt', allow_fake_uci = true }, {}))
	local plan = fibers.perform(provider:plan_op({ intent = intent }))
	assert(plan.ok, plan.err)
	local changes = {}
	for _, change in ipairs(plan.plan.raw_changes.network) do
		local s = change.section
		if s == 'dev_wired_switch' or s:match('^wired_vlan_') or s:match('^dev_bridge_') then
			changes[#changes + 1] = change
		end
	end
	local vlans = {}; for vid, members in pairs(intent.switch.vlans) do vlans[tostring(vid)] = members end
	intent.switch.vlans = vlans
	assert(io.open(assert(arg[2]), 'w')):write(assert(json.encode({ switch = intent.switch, changes = changes })))
	provider:terminate('test done')
end)
