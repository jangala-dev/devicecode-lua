local support = require 'onbox.support.runner'
local reset = require 'onbox.modem_reset.runner'
local auth = require 'onbox.support.auth'
local process = require 'onbox.support.process'
local util = require 'onbox.support.util'
local pairs_test = require 'onbox.cellular_modes.runner'
local values = require 'services.hal.types.modem_modes'
local tablex = require 'shared.table'
local stat = require 'posix.sys.stat'
local M = {}
local quote = process.quote

function M.parse_args(argv, repo, here)
	local args = support.parse_args(argv, repo, here, {
		prefix = 'init-search-band',
		values = { ['--imei'] = 'imei', ['--known-hosts'] = 'known_hosts' },
	})
	assert(not args.imei or args.imei:match('^%d+$'), 'IMEI must contain digits only')
	args.measure_recovery, args.phase = true, 'modem-recovery'
	return args
end

function M.wait_targets(inventory, imei)
	if not imei then return inventory end
	return { [imei] = assert(inventory[imei], 'Selected modem …' .. imei:sub(-4) .. ' is absent') }
end

-- Clear every inheritance layer for the absent phase; deleting only a known
-- entry would still inherit the default. Never mutate the box snapshot.
function M.phase_config(original, enabled)
	local config = tablex.deep_copy(original)
	local modems = assert(config.gsm and config.gsm.data and config.gsm.data.modems, 'Missing GSM config')
	modems.default = modems.default or {}
	modems.default.init_search_band = enabled and '4g' or nil
	for _, entry in ipairs(modems.known or {}) do entry.init_search_band = enabled and '4g' or nil end
	return config
end

-- Older installed configs may have no mode request. Freeze the hardware's
-- current full policy for those modems in BOTH phases, without inventing RATs
-- or replacing any explicit user policy. IMEI entries precede device entries.
function M.with_mode_defaults(original, inventory, current_modes)
	local config = tablex.deep_copy(original)
	local modems = assert(config.gsm and config.gsm.data and config.gsm.data.modems, 'Missing GSM config')
	local entries, sources = {}, {}
	for _, imei in ipairs(util.keys(inventory)) do
		local effective = pairs_test.effective_config(original, inventory[imei])
		if effective.cellular_modes == nil then
			local pair = assert(current_modes[imei], 'Missing current hardware modes for …' .. imei:sub(-4))
			effective.id_field, effective.imei, effective.device = 'imei', imei, nil
			effective.cellular_modes = tablex.deep_copy(pair)
			entries[#entries + 1] = effective
			sources[imei] = 'hardware'
		else sources[imei] = 'config' end
	end
	for _, entry in ipairs(modems.known or {}) do entries[#entries + 1] = entry end
	modems.known = entries
	return config, sources
end

-- Only accept evidence inside this modem's acknowledged reset boundaries.
function M.policy_evidence(text, target, enabled)
	local result, active, ended = {}, false, false
	local boundary = 'tested modem reset …' .. target.imei_suffix .. ' on ' .. target.device
	for line in text:gmatch('[^\n]+') do
		if line:find('BEGIN ' .. boundary, 1, true) then active = true end
		if active then
			local what, label, allowed, preferred = line:match(
				'%f[%w]LOG%s+gsm%s+info%s+(cellular_modes_%S+)%s+(.-) allowed=(%S+) preferred=(%S+)')
			if label == target.recovery.label then
				if what == 'cellular_modes_startup_started' then
					assert(allowed == '4g', 'Initial search did not select only 4G')
					result.started = true
				elseif what == 'cellular_modes_applied' and result.started then
					if allowed == target.full_allowed and preferred == target.full_preferred then result.expanded = true end
				end
			end
			local finished_label, reason = line:match(
				'%f[%w]LOG%s+gsm%s+info%s+cellular_modes_startup_finished%s+(.-)%s+reason=(%S+)%s*$')
			if finished_label == target.recovery.label then
				result.finished, result.finished_reason = true, reason
			end
		end
		if active and line:find('END ' .. boundary, 1, true) then ended = true; break end
	end
	assert(active and ended, 'Missing acknowledged reset boundaries')
	if enabled then
		assert(result.started and result.finished and result.expanded, 'Missing 4G acquisition/expansion evidence')
	else
		assert(not result.started and not result.finished, 'Absent init_search_band unexpectedly narrowed modes')
	end
	return result
end

function M.compare(with_results, without_results)
	local rows = {}
	for imei, target in pairs(with_results.modems) do
		local a = target.recovery
		local other = assert(without_results.modems[imei], 'Modem identity changed between phases')
		assert(target.device == other.device, 'Modem physical port changed between phases')
		local b = other.recovery
		rows[#rows + 1] = { label = a.label, device = target.device,
			with_connected_ms = a.reappearance_to_connected_ms, without_connected_ms = b.reappearance_to_connected_ms,
			with_online_ms = a.reappearance_to_online_ms, without_online_ms = b.reappearance_to_online_ms,
			connected_saved_ms = b.reappearance_to_connected_ms - a.reappearance_to_connected_ms,
			online_saved_ms = b.reappearance_to_online_ms - a.reappearance_to_online_ms }
	end
	assert(#rows == #util.keys(without_results.modems), 'Modem count changed between phases')
	table.sort(rows, function(a, b) return a.label < b.label end)
	return rows
end

local function verify_policy(instance, enabled)
	local text = util.read(instance.box.artifacts .. '/modem-recovery-service.log')
	local inventory = instance.modems:inventory(true)
	for imei, target in pairs(instance.targets) do
		local current = assert(inventory[imei], 'Modem disappeared before policy verification')
		local reply = instance.box.ssh:run('mmcli -m ' .. current.id .. ' -J', { timeout = 20 })
		local generic = util.decode(reply.stdout).modem.generic
		local actual = pairs_test.parse_pair(generic['current-modes'])
		local expected = target.full_pair
		assert(current.state == 'connected' and values.equal(actual, expected), 'Final hardware mode policy differs')
		target.policy_evidence = M.policy_evidence(text, target, enabled)
	end
	instance:write_results()
end

-- A restored legacy config has no mode policy to undo a half-finished LTE
-- acquisition. Restore hardware while the candidate is stopped, including when
-- a modem is still re-enumerating. Keep the shared file rollback unconditional.
function M.restore_modes(instance)
	local pending = tablex.deep_copy(instance.original_modes or {})
	local deadline, errors = instance.now() + instance.box.args.timeout, {}
	while next(pending) and instance.now() < deadline do
		for _, imei in ipairs(util.keys(pending)) do
			local wanted = pending[imei]
			local ok, err = pcall(function()
				local info = assert(instance.modems:inventory()[imei], 'Modem is still absent')
				assert(info.device == wanted.device, 'Modem physical identity changed')
				local function read()
					local reply = instance.box.ssh:run('mmcli -m ' .. quote(info.id) .. ' -J', { timeout = 20 })
					local generic = util.decode(reply.stdout).modem.generic
					assert(tostring(generic['equipment-identifier']) == imei and generic.device == wanted.device,
						'Modem identity changed during restoration')
					return pairs_test.parse_pair(generic['current-modes'])
				end
				if not values.equal(read(), wanted.pair) then
					instance.box.ssh:run('mmcli -m ' .. quote(info.id) .. ' --set-allowed-modes='
						.. quote(table.concat(wanted.pair.allowed, '|')) .. ' --set-preferred-mode='
						.. quote(wanted.pair.preferred), { timeout = 45 })
					assert(values.equal(read(), wanted.pair), 'Restored hardware modes differ from snapshot')
				end
			end)
			if ok then pending[imei] = nil else errors[imei] = tostring(err) end
		end
		if next(pending) then process.pause(math.max(0, math.min(1, deadline - instance.now()))) end
	end
	local failures = {}
	for _, imei in ipairs(util.keys(pending)) do
		failures[#failures + 1] = '…' .. imei:sub(-4) .. ': ' .. tostring(errors[imei] or 'restoration timeout')
	end
	assert(#failures == 0, 'Hardware mode restoration failed: ' .. table.concat(failures, '; '))
	if instance.box.artifacts then
		util.write(instance.box.artifacts .. '/original-mode-restoration.json', util.encode(instance.original_modes))
	end
end

function M.protect_restore(instance)
	local run = instance.box.run
	instance.box.run = function(box, body, hooks)
		local restore = hooks.restore
		hooks.restore = function(failed)
			local modes_ok, modes_err = true, nil
			if instance.runtime.changed and instance.original_modes then
				modes_ok, modes_err = pcall(function()
					instance.runtime:service('stop')
					M.restore_modes(instance)
				end)
			end
			local files_ok, files_err = pcall(restore, failed)
			local errors = {}
			if not modes_ok then errors[#errors + 1] = tostring(modes_err) end
			if not files_ok then errors[#errors + 1] = tostring(files_err) end
			assert(#errors == 0, table.concat(errors, '\n'))
		end
		return run(box, body, hooks)
	end
end

function M.run(args)
	support.check_tools(args)
	stat.umask(63)
	assert(process.execute('mkdir -p ' .. quote(assert(args.artifacts:match('^(.*)/[^/]+$')))) == 0)
	assert(process.execute('mkdir -m 700 ' .. quote(args.artifacts)) == 0, 'Artifacts already exist')
	local password = args.ask_pass and auth.prompt(args.host) or nil
	local known_hosts = args.known_hosts and util.read(args.known_hosts)
	local identity, frozen_config, policy_sources, archive, first_dir
	local results = {}
	for _, phase in ipairs({ 'with', 'without' }) do
		local child_args = tablex.deep_copy(args)
		child_args.artifacts = args.artifacts .. '/' .. phase .. '-' .. args.artifacts:match('([^/]+)$')
		-- The second phase reuses the first archive, including its installed APN
		-- database, then Devicecode:build replaces only the active JSON config.
		if archive then
			child_args.build_command = 'rm -rf build && mkdir build && tar -xzf ' .. quote(archive) .. ' -C build'
		else
			child_args.build_command = '(' .. args.build_command .. ') && tar -xzf '
				.. quote(child_args.artifacts .. '/original-runtime.tar.gz') .. ' -C build ./etc/apns'
		end
		child_args.yes = identity ~= nil or args.yes
		local box = support.new(child_args, password, { 'hal', 'gsm', 'ModemManager', 'error', 'failed' })
		local ok, err = pcall(function()
			if known_hosts then util.write(box.artifacts .. '/known_hosts', known_hosts) end
			local current = box:confirm_target()
			if identity then
				for _, key in ipairs({ 'machine_id', 'serial', 'hardware_revision', 'ssh_host_key' }) do
					assert(identity[key] == current[key], 'Box identity changed between phases: ' .. key)
				end
			else identity = current end
			known_hosts = util.read(box.artifacts .. '/known_hosts')
		end)
		if not ok then box.ssh:close(); error(err, 0) end
		local instance = reset.from_session(box)
		M.protect_restore(instance)
		local prepare, exercise = instance.prepare, instance.exercise
		instance.prepare = function(self)
			-- Restoration restarts the original service. Wait for its modems to
			-- settle before the next phase's ordinary connected precondition.
			local inventory = self.modems:inventory(true)
			inventory = self.modems:wait(M.wait_targets(inventory, args.imei), 'connected')
			prepare(self)
			local selected_inventory, current_modes = {}, {}
			self.original_modes = {}
			for imei in pairs(self.targets) do
				local info = assert(inventory[imei], 'Selected modem disappeared before snapshot')
				selected_inventory[imei] = info
				local reply = box.ssh:run('mmcli -m ' .. info.id .. ' -J', { timeout = 20 })
				current_modes[imei] = pairs_test.parse_pair(util.decode(reply.stdout).modem.generic['current-modes'])
				self.original_modes[imei] = { device = info.device, pair = tablex.deep_copy(current_modes[imei]) }
			end
			if not frozen_config then
				frozen_config, policy_sources = M.with_mode_defaults(self.config, selected_inventory, current_modes)
			end
			util.write(box.artifacts .. '/policy-sources.json', util.encode(policy_sources))
			self.config = M.phase_config(frozen_config, phase == 'with')
			util.write(box.artifacts .. '/tested-config.json', util.encode(self.config))
			for imei, target in pairs(self.targets) do
				local effective = pairs_test.effective_config(self.config, inventory[imei])
				local pair = assert(values.normalize(effective.cellular_modes.preferred, effective.cellular_modes.allowed))
				assert(values.includes(pair, '4g') and #pair.allowed > 1 and not values.includes(pair, '2g'),
					'Comparison requires multigeneration modems with 4G allowed and 2G excluded')
				target.full_pair, target.full_allowed, target.full_preferred = pair, table.concat(pair.allowed, ','), pair.preferred
			end
		end
		instance.exercise = function(self, candidate)
			exercise(self, candidate)
			verify_policy(self, phase == 'with')
		end
		local code = instance:run() -- Shared runner restores/verifies runtime and config on success/failure.
		if code ~= 0 then return code end
		results[phase] = util.decode(util.read(box.artifacts .. '/results.json'))
		if phase == 'with' then
			archive, first_dir = box.artifacts .. '/modem-recovery-build.tar.gz', box.artifacts
		else
			local first = first_dir .. '/tested-config.json'
			local second = box.artifacts .. '/tested-config.json'
			-- Configs stripped of this one field must be the same frozen object.
			assert(tablex.deep_equal(M.phase_config(util.decode(util.read(first)), false),
				M.phase_config(util.decode(util.read(second)), false)), 'Unexpected configuration difference')
		end
	end
	local rows = M.compare(results.with, results.without)
	util.write(args.artifacts .. '/results.json', util.encode({
		order = { 'with', 'without' }, timings = rows,
	}))
	print('HAL reappearance -> GSM connected / NET online (seconds):')
	for _, row in ipairs(rows) do
		print(('%s: with %.3f / %.3f; absent %.3f / %.3f'):format(row.label,
			row.with_connected_ms / 1000, row.with_online_ms / 1000,
			row.without_connected_ms / 1000, row.without_online_ms / 1000))
	end
	return 0
end
return M
