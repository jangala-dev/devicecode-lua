local model = require 'services.gsm.apn_cache'
local json = require 'cjson.safe'
local tablex = require 'shared.table'
local virtual = require 'tests.support.run_virtual_fibers'
local harness = require 'tests.support.time_harness'
local op = require 'fibers.op'
local sleep = require 'fibers.sleep'
local T = {}
local function context(sim, spn)
	return assert(model.context(sim or '89440001', '234', '10', '23410000001', spn or 'Demo', 'ab'))
end
local candidates = { custom = { apn = 'manual' }, mvno = { apn = 'virtual' },
	a = { apn = 'first' }, b = { apn = 'working', user = 'private-user', password = 'private-password' },
	fallback = { apn = 'internet' } }
local ranks = { { name = 'custom', rank = 1 }, { name = 'mvno', rank = 2 },
	{ name = 'a', rank = 3 }, { name = 'b', rank = 3 }, { name = 'fallback', rank = 4 } }

function T.success_is_a_preference_within_eligible_rank_and_never_stores_credentials()
	local cache = model.new()
	cache:remember(context(), ranks[4], candidates.b)
	local preferred = cache:prefer(context(), candidates, ranks, 4)
	assert(preferred[1].name == 'custom' and preferred[2].name == 'mvno')
	assert(preferred[3].name == 'b' and preferred[4].name == 'a')
	assert(ranks[3].name == 'a', 'Must not mutate current ranking')
	local body = cache:encode()
	assert(not body:find('private-user', 1, true) and not body:find('private-password', 1, true))
	local restarted = model.new()
	restarted:merge(assert(model.decode(body)))
	assert(restarted:prefer(context(), candidates, ranks, 4)[3].name == 'b')
	local version = restarted.version
	restarted:remember(context(), ranks[4], candidates.b)
	assert(restarted.version == version, 'Repeated successful reconnects must not dirty the cache')
end

function T.sim_network_mvno_policy_and_removed_records_invalidate_preference()
	local cache = model.new()
	cache:remember(context(), ranks[4], candidates.b)
	assert(cache:prefer(context('89449999'), candidates, ranks, 4) == ranks)
	assert(cache:prefer(context(nil, 'Different'), candidates, ranks, 4) == ranks)
	assert(cache:prefer(model.context('89440001', '235', '10'), candidates, ranks, 4) == ranks)
	assert(cache:prefer(context(), candidates, ranks, 2) == ranks)
	local removed = tablex.deep_copy(candidates); removed.b = nil
	assert(cache:prefer(context(), removed, ranks, 4) == ranks)
	local changed = tablex.deep_copy(candidates); changed.b.apn = 'changed'
	assert(cache:prefer(context(), changed, ranks, 4) == ranks)
	local reranked = tablex.deep_copy(ranks); reranked[4].rank = 4
	assert(cache:prefer(context(), candidates, reranked, 4) == reranked)
	cache:forget(context(), 'a')
	assert(cache:prefer(context(), candidates, ranks, 4)[3].name == 'b')
	cache:forget(context(), 'b')
	assert(cache:prefer(context(), candidates, ranks, 4) == ranks)
	assert(model.context(nil, '234', '10') == nil and model.context('--', '234', '10') == nil)
end

function T.custom_apns_remain_in_explicit_order()
	local cache = model.new()
	cache:remember(context(), { name = 'custom2', rank = 1 }, { apn = 'manual2' })
	local list = { { name = 'custom', rank = 1 }, { name = 'custom2', rank = 1 } }
	assert(cache:prefer(context(), { custom = candidates.custom, custom2 = { apn = 'manual2' } }, list, 4) == list)
end

function T.cache_is_bounded_and_load_rejects_corruption()
	local cache = model.new()
	cache:merge({})
	for i = 1, 80 do cache:remember(context('8944' .. i), ranks[4], candidates.b) end
	assert(#cache.records == model.LIMIT and #cache:encode() <= model.MAX_BYTES)
	assert(#assert(model.decode(cache:encode())) == model.LIMIT)
	assert(model.decode('invalid') == nil)
	assert(model.decode(string.rep('x', model.MAX_BYTES + 1)) == nil)
	local bad = json.encode({ schema = model.SCHEMA, records = { { iccid = 'not-a-sim' } } })
	assert(model.decode(bad) == nil)
end

function T.load_merges_new_successes_without_overwriting_them()
	local old = model.new(); old:remember(context(), ranks[3], candidates.a)
	local live = model.new(); live:remember(context(), ranks[4], candidates.b)
	live:merge(assert(model.decode(old:encode())))
	assert(#live.records == 1 and live.records[1].name == 'b')
end

function T.background_storage_failure_does_not_block_memory_or_lose_interleaved_sim_success()
	virtual.run(function(scope, clock)
		local cache, writes, attempts = model.new(), {}, 0
		local persisted = {}
		local blocked = true
		local store = {
			load_op = function() return op.always(nil, blocked and 'unavailable' or nil) end,
			save_op = function(_, body)
				attempts = attempts + 1
				return sleep.sleep_op(1):wrap(function() writes[#writes + 1] = body; return true end)
			end,
			terminate = function() return true end,
		}
		assert(scope:spawn(function()
			cache:run(store, function(_, what, fields)
				if what == 'apn_cache_persisted' then persisted[#persisted + 1] = fields.version end
			end)
		end))
		harness.flush_ticks(20)
		cache:remember(context(), ranks[4], candidates.b)
		assert(cache:prefer(context(), candidates, ranks, 4)[3].name == 'b')
		blocked = false
		clock:advance(1); harness.flush_ticks(20)
		cache:remember(context('89440002'), ranks[3], candidates.a)
		clock:advance(1); harness.flush_ticks(20)
		clock:advance(1); harness.flush_ticks(20)
		assert(attempts == 2 and #writes == 2)
		assert(#assert(model.decode(writes[2])) == 2, 'Concurrent modem success must survive an in-flight snapshot')
		assert(persisted[1] == 1 and persisted[2] == 2 and cache.persisted_version == cache.version,
			'Persistence evidence must refer to the completed snapshot, including interleaved writes')
		cache:remember(context(), ranks[4], candidates.b)
		clock:advance(30); harness.flush_ticks(20)
		assert(attempts == 2)
	end)
end
function T.merging_large_valid_snapshots_keeps_the_serialized_size_bound()
	local disk, live = model.new(), model.new()
	for i = 1, 80 do
		local c = assert(model.context('8944' .. i, '234', '10', string.rep('i', 200),
			string.rep('s', 200), string.rep('g', 200)))
		local target = i <= 40 and disk or live
		target:remember(c, { name = string.rep('n', 256), rank = 3 }, { apn = string.rep('a', 256) })
	end
	live:merge(assert(model.decode(disk:encode())))
	assert(#live:encode() <= model.MAX_BYTES, 'Merged local and disk entries must fit the artifact read limit')
end

return T
