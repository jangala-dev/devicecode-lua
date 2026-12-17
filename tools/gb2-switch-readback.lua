-- Opt-in read-only smoke test. Copy/run manually on a recoverable bench box.
-- This file has no SSH, upload, UCI write, restart or switch-control path.
assert(os.getenv('GB2_SAFE_BENCH') == '1', 'set GB2_SAFE_BENCH=1 only on a recoverable bench box')
local marker = assert(io.open('/tmp/gb2-safe-bench', 'r'), 'bench marker /tmp/gb2-safe-bench is required')
marker:close()
package.path = './src/?.lua;./src/?/init.lua;./?.lua;./lib/?.lua;' ..
	'./vendor/lua-fibers/src/?.lua;./vendor/lua-bus/src/?.lua;./vendor/lua-trie/src/?.lua;' .. package.path
local fibers = require 'fibers'
local json = require 'cjson.safe'
local parse = require 'services.hal.backends.wired.dsa_observation'
local command = require 'services.hal.backends.wired.command'
local path = assert(arg[1], 'usage: GB2_SAFE_BENCH=1 luajit tools/gb2-switch-readback.lua <effective-config.json>')
local file = assert(io.open(path, 'r')); local doc = assert(json.decode(file:read('*a'))); file:close()
local intent = assert(require('services.net.config').normalise(doc.net))
intent = require('services.net.intent_realiser').realise(intent, {})
local wired = assert(require('services.wired.config').normalise(doc.wired))
local assembly = assert(require('services.device.config').to_catalogue(doc.device)).assembly
local layout = assert(require('services.wired.layout').bind(wired, assembly))
intent = assert(require('services.net.wired_layout').compile(intent, layout))
fibers.run(function()
	local cfg = assert(doc.hal.data.wired.providers['gbv2-local-wired'])
	local provider = assert(require('services.hal.backends.wired.providers.openwrt_dsa').new({
		bridge = cfg.bridge, ports = cfg.ports, timeout_s = cfg.timeout_s, vlan_filtering = cfg.vlan_filtering,
	}, { provider_id = 'gbv2-local-wired' }))
	local snapshot = fibers.perform(provider:snapshot_op())
	if intent.switch then
		local rows = assert(parse.vlans(assert(command.run({ 'bridge', '-j', 'vlan', 'show' }))))
		local links = assert(parse.links(assert(command.run({ 'ip', '-j', '-d', 'link', 'show' }))))
		assert(parse.verify(intent.switch, rows, links))
	end
	io.write(assert(json.encode(snapshot)), '\n')
	assert(snapshot.ok and next(snapshot.status.errors or {}) == nil, 'one or more observation groups failed')
	assert(not snapshot.power and not snapshot.runtime and not snapshot.identity, 'unsupported sensors must be absent')
	assert(not snapshot.counters and not snapshot.topology, 'per-port telemetry is outside cloud parity')
	provider:terminate('smoke test complete')
end)
