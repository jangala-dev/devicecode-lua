local json = require 'cjson.safe'
local config = require 'services.metrics.config'
local runtime = require 'fibers.runtime'

local T = {}
local profiles = { 'bigbox-ss', 'bigbox-v1-cm', 'bigbox-v1-cm-2' }

local function pipelines(profile)
	local file = assert(io.open('../src/configs/' .. profile .. '.json', 'r'))
	local blob = file:read('*a')
	file:close()
	local cfg = assert(json.decode(blob)).metrics
	local ok, warnings, err = config.validate_config(cfg)
	assert(ok, tostring(err))
	assert(#warnings == 0, 'shipped metrics config must validate without warnings')
	return config.apply_config(cfg)
end

local function expect_samples(entry, input, expected)
	assert(entry, 'missing metric pipeline')
	local state = entry.pipeline:new_state()
	local output = {}
	for _, value in ipairs(input) do
		local result, short, err = entry.pipeline:run(value, state)
		assert(not err, tostring(err))
		if not short then output[#output + 1] = result end
	end
	assert(#output == #expected, ('expected %d samples, got %d'):format(#expected, #output))
	for i, value in ipairs(expected) do assert(output[i] == value, 'unexpected sample ' .. i) end
end

function T.diagnostic_gauges_retain_accumulated_growth_and_recovery()
	for _, profile in ipairs(profiles) do
		local map, period = pipelines(profile)
		assert(period == 60, 'cloud publish cadence must remain one minute')
		expect_samples(map.cpu_util, { 1, 1.5, 2, 3, 95, 1 }, { 1, 3, 95, 1 })
		expect_samples(map.mem_util, { 10.5, 10.6, 10.9, 11, 10.5 }, { 10.5, 11, 10.5 })
		if map.temp then
			expect_samples(map.temp, { 47, 47.5, 48, 49, 70, 47 }, { 47, 49, 70, 47 })
		end
	end
end

function T.radio_filters_keep_large_dips_and_recoveries_without_time_gates()
	for _, profile in ipairs(profiles) do
		local map = pipelines(profile)
		expect_samples(map.snr, { 7, 7.4, 7.9, 9, -10, 7 }, { 7, 9, -10, 7 })
		expect_samples(map.rsrq, { -14, -13, -12, -20, -14 }, { -14, -12, -20, -14 })
		expect_samples(map.rssi, { -60, -57, -55, -76, -60 }, { -60, -55, -76, -60 })
		-- RSRP stays at its existing relative step: a 3 dB step could increase traffic.
		expect_samples(map.rsrp, { -100, -97, -94, -120, -94 }, { -100, -94, -120, -94 })
	end
end

function T.voltage_filters_drop_small_fluctuations_and_keep_supply_changes()
	for _, profile in ipairs({ 'bigbox-v1-cm', 'bigbox-v1-cm-2' }) do
		local map = pipelines(profile)
		for _, name in ipairs({ 'vin', 'vsys' }) do
			expect_samples(map[name], { 24100, 24110, 24149, 24150, 12104, 24100 },
				{ 24100, 24150, 12104, 24100 })
		end
	end
end

function T.heartbeat_repeats_even_with_a_constant_value_and_quiet_gauges()
	for _, profile in ipairs(profiles) do
		local map = pipelines(profile)
		assert(map.heartbeat and map.heartbeat.protocol == 'http', 'heartbeat must reach cloud')
		expect_samples(map.heartbeat, { 1, 1, 1 }, { 1, 1, 1 })
	end
end

function T.quiet_gauges_refresh_without_waiting_to_report_meaningful_changes()
	local original_now = runtime.now
	local now = 0
	runtime.now = function() return now end
	local ok, err = pcall(function()
		local levels = {
			cpu_util = 1, mem_util = 10.5, temp = 47, snr = 7, rsrq = -14,
			rsrp = -90, rssi = -60, vin = 24100, vsys = 24000,
		}
		for _, profile in ipairs(profiles) do
			now = 0
			local map = pipelines(profile)
			local states = {}
			for name, value in pairs(levels) do
				if map[name] then
					states[name] = map[name].pipeline:new_state()
					assert(select(2, map[name].pipeline:run(value, states[name])) == false)
				end
			end
			now = 899
			for name, state in pairs(states) do
				assert(select(2, map[name].pipeline:run(levels[name], state)) == true)
			end
			now = 900
			for name, state in pairs(states) do
				assert(select(2, map[name].pipeline:run(levels[name], state)) == false,
					profile .. '/' .. name .. ' needs a periodic reference value')
			end
		end
	end)
	runtime.now = original_now
	assert(ok, err)
end

function T.mcu_profiles_share_allocation_filtering_and_refresh()
	local original_now = runtime.now
	local now = 0
	runtime.now = function() return now end
	local ok, err = pcall(function()
		for _, profile in ipairs({ 'bigbox-v1-cm', 'bigbox-v1-cm-2' }) do
			now = 0
			local pipeline = pipelines(profile).alloc.pipeline
			local state = pipeline:new_state()
			assert(select(2, pipeline:run(90000, state)) == true,
				profile .. ' allocation cadence starts after one minute')
			now = 60
			assert(select(2, pipeline:run(90000, state)) == false)
			now = 120
			assert(select(2, pipeline:run(90200, state)) == true,
				profile .. ' small changes should be suppressed')
			now = 180
			assert(select(2, pipeline:run(95000, state)) == false,
				profile .. ' accumulated growth must pass')
			now = 240
			assert(select(2, pipeline:run(140000, state)) == false,
				profile .. ' large allocation cycles must remain visible')
			now = 300
			assert(select(2, pipeline:run(95000, state)) == false,
				profile .. ' allocation recovery must pass')
			now = 1140
			assert(select(2, pipeline:run(95000, state)) == true)
			now = 1200
			assert(select(2, pipeline:run(95000, state)) == false,
				profile .. ' stable allocation must refresh')
		end
	end)
	runtime.now = original_now
	assert(ok, err)
end

return T
