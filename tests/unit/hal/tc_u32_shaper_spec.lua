local fibers = require 'fibers'
local shaper = require 'services.hal.backends.network.providers.openwrt.tc_u32_shaper'

local tests = {}

local function eq(actual, expected, label)
	assert(actual == expected,
		(label or 'assertion failed') .. ': expected ' .. tostring(expected) .. ', got ' .. tostring(actual))
end

local function recorder()
	local lines = {}
	local function run(argv)
		if argv[1] == 'tc' and argv[2] == '-batch' then
			local f = assert(io.open(argv[3], 'r'))
			for line in f:lines() do lines[#lines + 1] = line end
			f:close()
		else
			lines[#lines + 1] = table.concat(argv, ' ')
		end
		return true, '', nil
	end
	local function take()
		local output = table.concat(lines, '\n') .. '\n'
		lines = {}
		return output
	end
	return run, take
end

local function direction()
	return {
		mode = 'budgeted_peak', host_rate = '2mbit', host_ceil = '8mbit',
		host_burst = '500k', host_cburst = '500k',
		fq_codel = { flows = 32, limit = 1000, memory_limit = '256Kb' },
		hosts = { ['172.30.32.36'] = {} },
	}
end

local function apply(iface, egress, ingress, run)
	local result = shaper.apply({
		iface = iface, subnet = '172.30.32.1/24', egress = egress, ingress = ingress,
	}, { run_cmd = run })
	assert(result.ok, result.err)
end

local function count(text, pattern)
	local _, n = text:gsub(pattern, '')
	return n
end

function tests.test_budgeted_peak_24_has_one_class_and_queue_per_host_in_both_directions()
	fibers.run(function()
		local run, take = recorder()
		local down, up = direction(), direction()
		down.all_hosts, up.all_hosts = true, true
		apply('ut-shape-count', down, up, run)
		local output = take()
		eq(count(output, 'classid 1:1%d%d%d htb rate 2mbit burst 500k ceil 8mbit\n'), 508,
			'parentless hosts should retain sustained and peak limits')
		eq(count(output, 'qdisc add dev [^\n]+ fq_codel'), 508, 'one fq_codel per host and direction')
		eq(count(output, 'qdisc add dev [^\n]+ htb'), 2, 'only shared HTB qdiscs should remain')
	end)
end

function tests.test_budgeted_peak_rate_changes_preserve_queues_and_filters()
	fibers.run(function()
		local run, take = recorder()
		local dir = direction()
		apply('ut-shape-delta', dir, nil, run)
		take()
		apply('ut-shape-delta', dir, nil, run)
		local unchanged = take()
		eq(unchanged:find('classid 1:1036', 1, true), nil, 'unchanged host should not be reprogrammed')
		dir.host_rate, dir.host_ceil, dir.host_burst = '3mbit', '9mbit', '600k'
		apply('ut-shape-delta', dir, nil, run)
		local updated = take()
		assert(updated:find('parent 1: classid 1:1036 htb rate 3mbit burst 600k ceil 9mbit\n', 1, true))
		eq(updated:find('qdisc del dev ut-shape-delta parent 1:1036', 1, true), nil,
			'rate updates should preserve the host queue')
		eq(updated:find('fq_codel', 1, true), nil, 'rate updates should not recreate host queues')
		eq(updated:find('qdisc del dev ut-shape-delta root', 1, true), nil, 'rate updates should not rebuild the active root')
		eq(updated:find('filter', 1, true), nil, 'rate updates should preserve classification')
	end)
end

function tests.test_budgeted_peak_membership_delta_removes_old_queue_and_adds_new_host()
	fibers.run(function()
		local run, take = recorder()
		local dir = direction()
		apply('ut-shape-hosts', dir, nil, run)
		take()
		dir.hosts = { ['172.30.32.37'] = {} }
		apply('ut-shape-hosts', dir, nil, run)
		local updated = take()
		local queue_delete = assert(updated:find('qdisc del dev ut-shape-hosts parent 1:1036', 1, true))
		local class_delete = assert(updated:find('class del dev ut-shape-hosts classid 1:1036', 1, true))
		assert(queue_delete < class_delete, 'remove the old queue before its class')
		assert(updated:find('parent 1: classid 1:1037 htb rate 2mbit burst 500k ceil 8mbit\n', 1, true))
		assert(updated:find('parent 1:1037 fq_codel', 1, true))
		assert(updated:find('172.30.32.37/32', 1, true))
	end)
end

function tests.test_budgeted_peak_uses_peak_bucket_override_instead_of_sustained_budget()
	fibers.run(function()
		local run, take = recorder()
		local dir = direction()
		dir.host_peak_burst = '12k'
		apply('ut-shape-peak', dir, nil, run)
		assert(take():find('classid 1:1036 htb rate 2mbit burst 500k ceil 8mbit cburst 12k', 1, true))
		dir.hosts['172.30.32.36'].peak_cburst = '8k'
		apply('ut-shape-peak', dir, nil, run)
		assert(take():find('classid 1:1036 htb rate 2mbit burst 500k ceil 8mbit cburst 8k', 1, true))
	end)
end

function tests.test_borrow_to_ceil_keeps_parent_class_and_bucket_configuration()
	fibers.run(function()
		local run, take = recorder()
		local dir = direction()
		dir.mode = 'borrow_to_ceil'
		apply('ut-shape-borrow', dir, nil, run)
		assert(take():find('parent 20:1 classid 20:1036 htb rate 2mbit burst 500k ceil 8mbit cburst 500k', 1, true))
	end)
end

return tests
