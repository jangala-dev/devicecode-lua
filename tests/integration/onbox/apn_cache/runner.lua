local support = require 'onbox.support.runner'
local devicecode = require 'onbox.support.devicecode'
local modem_support = require 'onbox.support.modem'
local process = require 'onbox.support.process'
local util = require 'onbox.support.util'
local tablex = require 'shared.table'
local quote = process.quote
local M = {}
local Runner = {}
Runner.__index = Runner

function M.effective_config(config, info)
	local modems = assert(config.gsm and config.gsm.data and config.gsm.data.modems, 'Missing GSM config')
	local result = tablex.deep_copy(modems.default or {})
	for _, entry in ipairs(modems.known or {}) do
		if (entry.id_field == 'device' and entry.device == info.device)
			or (entry.id_field ~= 'device' and entry.imei == info.imei) then
			for key, value in pairs(entry) do result[key] = tablex.deep_copy(value) end
			break
		end
	end
	return result
end

function M.phase_config(original, targets, enabled, revision)
	local config = tablex.deep_copy(original)
	config.gsm.rev = (config.gsm.rev or 0) + revision
	local entries = {}
	for _, imei in ipairs(util.keys(targets)) do
		local target = targets[imei]
		local entry = M.effective_config(original, target.info)
		entry.id_field, entry.imei, entry.device = 'imei', imei, nil
		entry.name, entry.apn_cache = target.name, enabled
		entries[#entries + 1] = entry
	end
	for _, entry in ipairs(config.gsm.data.modems.known or {}) do entries[#entries + 1] = entry end
	config.gsm.data.modems.known = entries
	return config
end

function M.parse_args(argv, repo, here)
	local args = support.parse_args(argv, repo, here, { prefix = 'apn-cache', defaults = { rounds = 2 },
		values = { ['--imei'] = 'imei', ['--rounds'] = 'rounds', ['--ui-url'] = 'ui_url' } })
	args.rounds = assert(tonumber(args.rounds), 'Invalid rounds')
	assert(args.rounds >= 1 and args.rounds <= 20 and args.rounds % 1 == 0, 'Rounds must be an integer from 1 to 20')
	if args.imei then assert(args.imei:match('^%d+$'), 'IMEI must contain digits only') end
	if args.ui_url then
		assert(args.ui_url:match('^https?://'), '--ui-url must be a box-local HTTP(S) URL')
		args.ui_url = args.ui_url:gsub('/+$', '')
	end
	return args
end

-- Both monitor records and /proc/PID/stat use the box's monotonic time base.
-- HTTP polling and the container clock do not determine the reported durations.
function M.analyze(records, name, started)
	local result = { attempts = {}, cache_hits = 0 }
	local ordered = tablex.deep_copy(records)
	table.sort(ordered, function(a, b) return a.mono < b.mono or (a.mono == b.mono and a.id < b.id) end)
	for _, record in ipairs(ordered) do
		local p = record.payload or {}
		if record.service == 'gsm' and record.mono >= started and p.modem == name then
			if record.what == 'modem_state_changed' then
				if p.state == 'registered' then result.registered = result.registered or record.mono end
				if p.state == 'connected' then result.connected = result.connected or record.mono end
			end
			if not result.connected then
				if record.what == 'apn_connect_attempt' then
					result.attempts[#result.attempts + 1] = { apn = p.apn, mono = record.mono }
				elseif record.what == 'apn_cache_hit' then
					result.cache_hits, result.cached_apn = result.cache_hits + 1, p.apn
				elseif record.what == 'apn_cache_recorded' then result.learned = p end
			end
		end
	end
	if result.connected and #result.attempts > 0 then
		result.service_to_connected_s = result.connected - started
		result.apn_to_connected_s = result.connected - result.attempts[1].mono
		if result.registered then result.registered_to_connected_s = result.connected - result.registered end
		result.attempt_count = #result.attempts
		result.successful_apn = result.attempts[#result.attempts].apn
	end
	return result
end

local function stats(values)
	if #values == 0 then return nil end
	table.sort(values)
	local sum = 0
	for _, value in ipairs(values) do sum = sum + value end
	local middle = math.floor((#values + 1) / 2)
	return { count = #values, mean = sum / #values, median = #values % 2 == 1 and values[middle]
		or (values[middle] + values[middle + 1]) / 2 }
end

function M.compare(phases)
	local output = {}
	for _, phase in ipairs(phases) do
		if not phase.warmup then
			for imei, timing in pairs(phase.modems) do
				output[imei] = output[imei] or { enabled = {}, disabled = {} }
				local group = output[imei][phase.enabled and 'enabled' or 'disabled']
				for _, key in ipairs({ 'service_to_connected_s', 'registered_to_connected_s',
					'apn_to_connected_s', 'attempt_count' }) do
					group[key] = group[key] or {}
					if timing[key] then group[key][#group[key] + 1] = timing[key] end
				end
			end
		end
	end
	for _, result in pairs(output) do
		for _, group in ipairs({ result.enabled, result.disabled }) do
			for key, values in pairs(group) do group[key] = stats(values) end
		end
		result.saved_seconds = {}
		for key, enabled in pairs(result.enabled) do
			if result.disabled[key] then result.saved_seconds[key] = result.disabled[key].mean - enabled.mean end
		end
	end
	return output
end

function M.from_session(box)
	return setmetatable({ box = box, runtime = devicecode.new(box), modems = modem_support.new(box),
		targets = {}, phases = {}, now = process.now, pause = process.pause }, Runner)
end

function M.new(args)
	return M.from_session(support.open(args, { 'gsm', 'apn', 'devicecode', 'error', 'failed' }))
end

function Runner:service_pids()
	local name = assert(self.box.args.service:match('([^/]+)$'))
	local result = self.box.ssh:run('ubus call service list ' .. quote(util.encode({ name = name })), { timeout = 15 })
	local pids = {}
	for _, instance in pairs((util.decode(result.stdout)[name] or {}).instances or {}) do
		if instance.running and instance.pid then pids[tostring(instance.pid)] = true end
	end
	return pids
end

function Runner:wait_for(label, body)
	local deadline = self.now() + self.box.args.timeout
	local detail
	repeat
		assert(not self.box.interrupted or self.box.recovering, 'Interrupted')
		local ok, result = pcall(body)
		if ok and result then return result end
		detail = ok and 'not ready' or tostring(result)
		self.pause(1)
	until self.now() >= deadline
	error(label .. ': ' .. detail, 0)
end

function Runner:prepare()
	self.runtime:prepare()
	self.runtime:ensure_dependencies({ commands = { mmcli = 'modemmanager', curl = 'curl', ubus = 'ubus' },
		modules = { ['posix.unistd'] = 'luaposix' } }, 'apn-cache-dependencies')
	self.original = self.runtime.persistent_existed
		and util.decode(util.read(self.box.artifacts .. '/original-persistent.json')) or self.runtime.original
	local ui = assert(self.original.ui and self.original.ui.data, 'Local UI config is required')
	assert(ui.enabled ~= false and (ui.http or {}).enabled ~= false, 'Local UI HTTP must be enabled')
	self.ui_url = self.box.args.ui_url or 'http://127.0.0.1:' .. tostring((ui.http or {}).port or 80)
	self.original_pids = self:service_pids()
	local names = {}
	for imei, info in pairs(self.modems:inventory()) do
		local cfg = M.effective_config(self.original, info)
		if (not self.box.args.imei or self.box.args.imei == imei) and cfg.enabled ~= false and cfg.autoconnect then
			assert(info.state ~= 'failed' and info.state ~= 'locked', 'Modem is not usable: ' .. imei)
			local name = cfg.name or imei
			assert(not names[name], 'Selected modems share a GSM name; select one with --imei')
			names[name] = true
			self.targets[imei] = { info = info, name = name }
		end
	end
	assert(next(self.targets), 'No enabled autoconnect modem matched the selection')
	self.ticks = assert(tonumber(self.box.ssh:run('luajit -e '
		.. quote('local u=require("posix.unistd"); print(assert(u.sysconf(u._SC_CLK_TCK)))')).stdout))
	assert(self.ticks > 0, 'Invalid box clock tick rate')
	self.runtime:backup()
	self.archive = self.runtime:build('apn-cache-benchmark')
end

function Runner:read_records(label, started, records)
	local received = false
	for _, suffix in ipairs({ '?min_level=debug&service=gsm', '?min_level=debug&service=gsm&boot=true' }) do
		local result = self.box.ssh:run('curl -fsS --max-time 10 --url '
			.. quote(self.ui_url .. '/api/logs' .. suffix), { timeout = 15, check = false })
		if result.code == 0 then
			local reply = util.decode(result.stdout)
			assert(reply.ok == true, 'Local UI monitor query failed')
			received = true
			for _, record in ipairs(reply.records or {}) do
				if record.service == 'gsm' and type(record.mono) == 'number' and record.mono >= started
					and type(record.id) == 'number' then records[record.id] = record end
			end
		end
	end
	assert(received, 'Local UI logs unavailable')
	local list = {}
	for _, record in pairs(records) do list[#list + 1] = record end
	util.write(self.box.artifacts .. '/' .. label .. '-records.json', util.encode(list))
	return list
end

function Runner:wait_connections(label, pid, started, enabled, warmup)
	local records = {}
	return self:wait_for(label .. ' connected/cache evidence', function()
		local pids = self:service_pids()
		assert(pids[pid] and #util.keys(pids) == 1, 'Devicecode process changed during measurement')
		local list = self:read_records(label, started, records)
		pids = self:service_pids()
		assert(pids[pid] and #util.keys(pids) == 1, 'Devicecode process changed while reading evidence')
		local persisted = -1
		for _, record in ipairs(list) do
			if record.what == 'apn_cache_persisted' or record.what == 'apn_cache_loaded' then
				persisted = math.max(persisted, tonumber((record.payload or {}).version) or -1)
			end
		end
		local timings = {}
		for imei, target in pairs(self.targets) do
			local result = M.analyze(list, target.name, started)
			assert(result.service_to_connected_s, 'No fresh APN attempt and connection for ' .. target.name)
			if enabled then
				local learned = assert(result.learned, 'Missing confirmed cache learning for ' .. target.name)
				result.cache_eligible = learned.rank ~= 1
				assert(learned.persisted or persisted >= learned.version, 'Waiting for durable APN snapshot')
				if not warmup then
					local warm = self.phases[1].modems[imei]
					assert(result.successful_apn == warm.successful_apn, 'Successful APN changed; comparison invalid')
					if warm.learned.rank ~= 1 then
						assert(result.cache_hits > 0 and result.cached_apn == warm.successful_apn,
							'No persisted cache hit for ' .. target.name)
					end
				end
			else
				result.cache_eligible = self.phases[1].modems[imei].cache_eligible
				assert(result.cache_hits == 0 and not result.learned, 'Disabled modem used or learned cache')
				assert(result.successful_apn == self.phases[1].modems[imei].successful_apn,
					'Successful APN changed; comparison invalid')
			end
			timings[imei] = result
		end
		return timings
	end)
end

function Runner:phase(label, enabled, warmup, revision)
	self.box:phase(label, function()
		local config = M.phase_config(self.original, self.targets, enabled, revision)
		self.runtime:deploy(warmup and self.archive or nil)
		self:wait_for('Devicecode stopped', function() return not next(self:service_pids()) end)
		self.runtime:write_config(config)
		local targets = {}
		for imei, target in pairs(self.targets) do targets[imei] = target.info end
		self.modems:clean_boot(targets, false)
		self.runtime:service('start')
		local pid = self:wait_for('Devicecode process', function()
			local pids = util.keys(self:service_pids())
			assert(#pids <= 1, 'Expected one Devicecode instance for process-start timing')
			return pids[1]
		end)
		local identity = process.parse_proc_stat(self.box.ssh:run('cat ' .. quote('/proc/' .. pid .. '/stat')).stdout)
		local started = identity.starttime / self.ticks
		local timings = self:wait_connections(label, pid, started, enabled, warmup)
		self.phases[#self.phases + 1] = { phase = label, enabled = enabled, warmup = warmup,
			pid = pid, process_started_mono = started, modems = timings }
		util.write(self.box.artifacts .. '/results.json', util.encode({ phases = self.phases,
			comparison = M.compare(self.phases), clock = 'box monotonic; process start to monitor connection' }))
		for imei, timing in pairs(timings) do
			print(('[%s] %s: %.3fs process->connected, %.3fs APN->connected, %d attempts, %d cache hits'):format(
				label, self.targets[imei].name, timing.service_to_connected_s, timing.apn_to_connected_s,
				timing.attempt_count, timing.cache_hits))
		end
	end)
end

function Runner:restore()
	self.runtime:restore_runtime()
	if next(self.original_pids) then self.runtime:service('restart') end
	self.runtime.changed = false
end

function Runner:run()
	return self.box:run(function()
		self:prepare()
		self:phase('00-warmup', true, true, 1)
		local revision = 1
		for round = 1, self.box.args.rounds do
			local order = round % 2 == 1 and { false, true } or { true, false }
			for _, enabled in ipairs(order) do
				revision = revision + 1
				self:phase(('%02d-%s'):format(revision - 1, enabled and 'enabled' or 'disabled'), enabled, false, revision)
			end
		end
		for imei, result in pairs(M.compare(self.phases)) do
			print(('%s mean process->connected: disabled %.3fs, enabled %.3fs, saved %.3fs%s'):format(
				self.targets[imei].name, result.disabled.service_to_connected_s.mean,
				result.enabled.service_to_connected_s.mean, result.saved_seconds.service_to_connected_s,
				self.phases[1].modems[imei].cache_eligible and '' or ' (custom APN order; no cache reordering)'))
		end
		self:restore()
	end, {
		diagnostics = function()
			local commands = self.runtime:diagnostic_commands()
			for name, command in pairs(self.modems:diagnostic_commands()) do commands[name] = command end
			self.box.logs:diagnostics('failure', commands)
		end,
		rollback = function() if self.runtime.changed then self:restore() end end,
		success_message = 'PASS: warmed APN cache and alternating timed connections verified; original runtime restored',
	})
end

return M
