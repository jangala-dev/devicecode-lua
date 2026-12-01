#!/usr/bin/env luajit
local stdlib = require 'posix.stdlib'
local path = assert(stdlib.realpath(arg[0]))
local here = assert(path:match('^(.*)/[^/]+$'))
local repo = assert(here:match('^(.*)/tests/integration/onbox/init_search_band$'))
package.path = repo .. '/tests/integration/?.lua;' .. repo .. '/src/?.lua;' .. package.path
require('onbox.support.fiber_runtime').configure(repo)
local runner = require 'onbox.init_search_band.runner'
local util = require 'onbox.support.util'
local tablex = require 'shared.table'

local primary = { imei = '123456', state = 'connected' }
local missing_sim = { imei = '999999', state = 'failed', failed_reason = 'sim-missing' }
local all_inventory = { ['123456'] = primary, ['999999'] = missing_sim }
local selected = runner.wait_targets(all_inventory, '123456')
assert(selected['123456'] == primary and selected['999999'] == nil,
	'An unselected SIM-missing modem must not block the selected connected modem')
assert(runner.wait_targets(all_inventory) == all_inventory, 'Default comparison must still wait for all modems')
assert(not pcall(runner.wait_targets, all_inventory, '000000'), 'Absent selected modem must fail clearly')
assert(all_inventory['999999'] == missing_sim, 'Selection must not mutate inventory')
print('PASS selected-modem readiness ignores unrelated SIM-missing modems')

local config = { gsm = { data = { modems = { default = { init_search_band = '3g', pdp_type = 'IP',
	cellular_modes = { preferred = '5g', allowed = { '3g', '4g', '5g' } } },
	known = { { name = 'primary', init_search_band = false }, { name = 'secondary', init_search_band = '4g' } },
} } }, net = { data = { unchanged = true } } }
local before = tablex.deep_copy(config)
local enabled, absent = runner.phase_config(config, true), runner.phase_config(config, false)
assert(enabled.gsm.data.modems.default.init_search_band == '4g')
assert(absent.gsm.data.modems.default.init_search_band == nil)
for _, entry in ipairs(enabled.gsm.data.modems.known) do assert(entry.init_search_band == '4g') end
for _, entry in ipairs(absent.gsm.data.modems.known) do assert(entry.init_search_band == nil) end
assert(tablex.deep_equal(config, before), 'Phase config mutated snapshot')
assert(tablex.deep_equal(runner.phase_config(enabled, false), absent))
assert(tablex.deep_equal(absent.net, before.net) and absent.gsm.data.modems.default.pdp_type == 'IP')
print('PASS phase configs change only init_search_band at every inheritance layer')

local legacy = tablex.deep_copy(config)
legacy.gsm.data.modems.default.cellular_modes = nil
legacy.gsm.data.modems.known = {
	{ id_field = 'device', device = '/usb/1-1', name = 'primary', autoconnect = true },
	{ id_field = 'imei', imei = '999999', name = 'secondary', cellular_modes = {
		preferred = '3g', allowed = { '3g', '4g' } } },
}
local legacy_before = tablex.deep_copy(legacy)
local hardware = { preferred = '4g', allowed = { '3g', '4g' } }
local inventory = { ['123456'] = { imei = '123456', device = '/usb/1-1' },
	['999999'] = { imei = '999999', device = '/usb/1-2' } }
local seeded, sources = runner.with_mode_defaults(legacy, inventory, { ['123456'] = hardware })
local effective = require('onbox.cellular_modes.runner').effective_config
assert(tablex.deep_equal(effective(seeded, inventory['123456']).cellular_modes, hardware))
assert(effective(seeded, inventory['123456']).name == 'primary')
assert(effective(seeded, inventory['123456']).autoconnect)
assert(effective(seeded, inventory['999999']).cellular_modes.preferred == '3g', 'Must preserve explicit user policy')
assert(sources['123456'] == 'hardware' and sources['999999'] == 'config')
assert(tablex.deep_equal(legacy, legacy_before), 'Must preserve the original snapshot')
hardware.allowed[1] = '5g'
assert(effective(seeded, inventory['123456']).cellular_modes.allowed[1] == '3g', 'Frozen policy must be independent')
assert(tablex.deep_equal(runner.phase_config(runner.phase_config(seeded, true), false),
	runner.phase_config(seeded, false)))
assert(not pcall(runner.with_mode_defaults, legacy, inventory, {}), 'Missing snapshot must fail early')
print('PASS legacy mode policies freeze current hardware without overriding configured policies')

local original_restore_modes = runner.restore_modes
for _, case in ipairs({ { failed = false }, { failed = true }, { failed = true, interrupted = true },
	{ failed = true, mode_error = true }, { changed = false } }) do
	local calls, restored, restore_error = {}, false, nil
	local instance = { original_modes = { captured = true }, runtime = {
		changed = case.changed ~= false, service = function(_, action) calls[#calls + 1] = action end,
	}, box = {} }
	instance.box.run = function(_, body, hooks)
		local ok = pcall(body)
		local cleanup_ok, err = pcall(hooks.restore, not ok)
		restored, restore_error = cleanup_ok, err
	end
	runner.restore_modes = function(subject)
		assert(subject == instance and calls[1] == 'stop', 'Candidate must stop before hardware rollback')
		calls[#calls + 1] = 'modes'
		if case.mode_error then error('mode verification failed') end
	end
	runner.protect_restore(instance)
	instance.box:run(function()
		if case.failed then error(case.interrupted and 'Interrupted' or 'acquisition failed') end
	end, { restore = function(failed)
		assert(failed == (case.failed == true))
		calls[#calls + 1] = 'files'
	end })
	assert(calls[#calls] == 'files', 'File rollback must run even when modem rollback fails')
	assert(restored == not case.mode_error)
	if case.mode_error then assert(tostring(restore_error):find('mode verification failed', 1, true)) end
	if case.changed == false then assert(#calls == 1, 'Read-only preparation must not write hardware')
	else assert(table.concat(calls, ',') == 'stop,modes,files') end
end
runner.restore_modes = original_restore_modes
print('PASS hardware rollback runs while candidate stopped on success/failure/interruption; file rollback always runs')

local hardware_state = { allowed = '4g', preferred = 'none', writes = 0 }
local restore_instance = {
	original_modes = { ['123456'] = { device = '/usb/1-1', pair = { allowed = { '3g', '4g' }, preferred = '4g' } } },
	box = { args = { timeout = 2 }, ssh = { run = function(_, command)
		assert(command:find("-m '17'", 1, true), 'Restore must address the replacement object')
		if command:find('--set-allowed-modes=', 1, true) then
			assert(command:find("'3g|4g'", 1, true) and command:find("--set-preferred-mode='4g'", 1, true))
			hardware_state.writes = hardware_state.writes + 1
			hardware_state.allowed, hardware_state.preferred = '3g,4g', '4g'
			return { stdout = '' }
		end
		return { stdout = util.encode({ modem = { generic = {
			['equipment-identifier'] = '123456', device = '/usb/1-1',
			['current-modes'] = 'allowed: ' .. hardware_state.allowed .. '; preferred: ' .. hardware_state.preferred,
		} } }) }
	end } },
	modems = { inventory = function() return { ['123456'] = { id = '17', device = '/usb/1-1' } } end },
	now = function() return 1 end,
}
runner.restore_modes(restore_instance)
assert(hardware_state.writes == 1 and hardware_state.allowed == '3g,4g')
runner.restore_modes(restore_instance)
assert(hardware_state.writes == 1, 'Already restored pairs must not be rewritten')
local ticks = 0
restore_instance.now = function() ticks = ticks + 1; return ticks end
hardware_state.allowed, hardware_state.preferred = '4g', 'none'
local good_run = restore_instance.box.ssh.run
restore_instance.box.ssh.run = function(self, command)
	if command:find('--set-allowed-modes=', 1, true) then return { stdout = '' } end
	return good_run(self, command)
end
local restored, restore_error = pcall(runner.restore_modes, restore_instance)
assert(not restored and tostring(restore_error):find('hardware modes differ', 1, true),
	'Write success without matching readback must fail restoration')
print('PASS mode rollback uses current object identity and verifies hardware readback')

for _, name in ipairs({ 'bigbox-ss', 'bigbox-v1-cm', 'bigbox-v1-cm-2' }) do
	local modems = util.decode(util.read(repo .. '/src/configs/' .. name .. '.json')).gsm.data.modems
	assert(modems.default.init_search_band == '4g')
	for _, entry in ipairs(modems.known) do assert(entry.init_search_band == '4g') end
end
print('PASS every shipped GSM target and known modem enables 4G initial search')

local target = { imei_suffix = '3456', device = '1-1', full_allowed = '3g,4g,5g', full_preferred = '5g',
	recovery = { label = 'primary …3456' } }
local begin = 'checkpoint BEGIN tested modem reset …3456 on 1-1\n'
local finish = 'checkpoint END tested modem reset …3456 on 1-1\n'
local start = 'LOG gsm info cellular_modes_startup_started primary …3456 '
	.. 'allowed=4g preferred=none reason=initial_search\n'
local done = 'LOG gsm info cellular_modes_startup_finished primary …3456 reason=connected\n'
local expand = 'LOG gsm info cellular_modes_applied primary …3456 allowed=3g,4g,5g preferred=5g reason=-\n'
assert(runner.policy_evidence(begin .. start .. done .. expand .. finish, target, true).expanded)
local padded_done = 'Mon Nov 30 14:41:17 2026 daemon.info sh[31367]: '
	.. '2026-11-30 14:41:17 (mono=1277.312) (event_mono=1277.298290) '
	.. ' LOG  gsm        info   cellular_modes_startup_finished  primary …3456 reason=connected\n'
assert(runner.policy_evidence(begin .. start .. padded_done .. expand .. finish, target, true).finished,
	'Monitor column padding must not hide the real finish event')
assert(not pcall(runner.policy_evidence, start .. done .. expand .. begin .. finish, target, true))
assert(not pcall(runner.policy_evidence, begin .. start .. done .. expand, target, true))
assert(not pcall(runner.policy_evidence, begin .. start .. done .. expand .. finish, target, false))
assert(not pcall(runner.policy_evidence, begin .. start .. done .. finish .. expand, target, true))
assert(not pcall(runner.policy_evidence, begin .. start:gsub('3456','9999') .. done .. expand .. finish, target, true))
assert(runner.policy_evidence(start .. begin .. expand .. finish, target, false))
print('PASS policy evidence is bounded to the selected modem reset and rejects missing expansion')

local function results(connected, online)
	return { modems = { ['123456'] = { device = '1-1', recovery = { label = 'primary …3456',
		reappearance_to_connected_ms = connected, reappearance_to_online_ms = online } } } }
end
local rows = runner.compare(results(4000, 16000), results(30000, 35000))
assert(#rows == 1 and rows[1].connected_saved_ms == 26000 and rows[1].online_saved_ms == 19000)
assert(not pcall(runner.compare, results(1, 2), { modems = {} }))
local changed = results(1, 2); changed.modems['123456'].device = '9-1'
assert(not pcall(runner.compare, results(1, 2), changed))
print('PASS timings compare the same modem and physical port, including NET readiness')
