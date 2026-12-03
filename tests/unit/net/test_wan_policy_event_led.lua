-- tests/unit/net/test_wan_policy_event_led.lua

local policy = require 'services.net.wan_policy'

local tests = {}
local function ok(v, msg) if not v then error(msg or 'assertion failed', 2) end return v end
local function eq(a, b, msg) if a ~= b then error((msg or 'assertion failed') .. ': expected ' .. tostring(b) .. ', got ' .. tostring(a), 2) end end

local function snapshot()
	return {
		generation = 1,
		wan = {
			configured_members = {
				wan = { interface = 'wan', metric = 1 },
				modem_primary = { interface = 'modem_primary', metric = 1, source = { kind = 'gsm-uplink', id = 'primary' } },
			},
			load_balancing = { speedtests = { enabled = true, probe_weight = 1, weight_scale = 100 } },
		},
		backhaul = {
			uplinks = {
				wan = { id = 'wan', interface = 'wan', device = 'eth1', state = 'online', usable = true, path_address = { family = 'ipv4', address = '203.0.113.10' } },
				modem_primary = { id = 'modem_primary', interface = 'modem_primary', device = 'wwan1', state = 'offline', usable = false, path_address = { family = 'ipv4', address = '10.1.2.3' } },
			},
		},
		wan_runtime = { speedtests = {} },
		sources = { gsm_uplinks = { primary = { linux = { ifname = 'wwan1' } } } },
	}
end

local function uplinks_by_id(s)
	local out = {}
	for _, u in ipairs(policy.collect_uplinks(s)) do out[u.uplink_id] = u end
	return out
end

local function keyed_success(s, uplink_id, mbps, completed_at)
	local uplink = uplinks_by_id(s)[uplink_id]
	local measurement = assert(policy.measurement(s, uplink))
	return {
		state = 'ok',
		generation = s.generation,
		ok = true,
		peak_mbps = mbps,
		last_success_mbps = mbps,
		completed_at = completed_at,
		interface = uplink.request.interface,
		measurement_key = measurement.key,
		measurement = measurement,
		last_success = { mbps = mbps, completed_at = completed_at, measurement_key = measurement.key, measurement = measurement },
	}
end

function tests.test_only_observed_online_uplink_is_due()
	local s = snapshot()
	local uplinks = policy.collect_uplinks(s)
	local by_id = {}
	for _, u in ipairs(uplinks) do by_id[u.uplink_id] = u end
	ok(policy.speedtest_due(s, by_id.wan, { generation = 1, now = 10 }))
	local due, reason = policy.speedtest_due(s, by_id.modem_primary, { generation = 1, now = 10 })
	eq(due, false)
	eq(reason, 'not_online')
end

function tests.test_weights_include_probe_members_after_one_measurement()
	local s = snapshot()
	s.wan_runtime.speedtests.wan = keyed_success(s, 'wan', 80, 10)
	local weights = assert(policy.compute_weights(s, 1, { now = 20 }))
	eq(#weights, 2)
	local by_id = {}
	for _, m in ipairs(weights) do by_id[m.id] = m end
	eq(by_id.wan.weight, 100)
	eq(by_id.modem_primary.weight, 1)
	eq(by_id.modem_primary.probe, true)
end

function tests.test_fresh_previous_generation_success_is_used_for_weights()
	local s = snapshot()
	s.generation = 2
	s.wan.load_balancing.speedtests.interval_s = 100
	s.backhaul.uplinks.modem_primary.state = 'online'
	s.backhaul.uplinks.modem_primary.usable = true
	s.wan_runtime.speedtests.wan = keyed_success(s, 'wan', 80, 10)
	s.wan_runtime.speedtests.wan.generation = 1
	s.wan_runtime.speedtests.modem_primary = keyed_success(s, 'modem_primary', 20, 20)
	s.wan_runtime.speedtests.modem_primary.generation = 2
	local uplinks = policy.collect_uplinks(s)
	local by_uplink = {}
	for _, u in ipairs(uplinks) do by_uplink[u.uplink_id] = u end
	local due, reason = policy.speedtest_due(s, by_uplink.wan, { generation = 2, now = 30 })
	eq(due, false)
	eq(reason, 'fresh_same_path')

	local weights = assert(policy.compute_weights(s, 2, { now = 30 }))
	local by_id = {}
	for _, m in ipairs(weights) do by_id[m.id] = m end
	eq(by_id.wan.weight, 80)
	eq(by_id.wan.probe, false)
	eq(by_id.modem_primary.weight, 20)

	local expired_weights = assert(policy.compute_weights(s, 2, { now = 119 }))
	local expired_by_id = {}
	for _, m in ipairs(expired_weights) do expired_by_id[m.id] = m end
	eq(expired_by_id.wan.weight, 1)
	eq(expired_by_id.wan.probe, true)
	eq(expired_by_id.modem_primary.weight, 100)
end


function tests.test_failed_latest_speedtest_keeps_fresh_last_success_for_weights()
	local s = snapshot()
	s.generation = 2
	s.wan.load_balancing.speedtests.interval_s = 100
	s.backhaul.uplinks.modem_primary.state = 'online'
	s.backhaul.uplinks.modem_primary.usable = true
	s.wan_runtime.speedtests.wan = keyed_success(s, 'wan', 80, 10)
	s.wan_runtime.speedtests.wan.state = 'failed'
	s.wan_runtime.speedtests.wan.ok = false
	s.wan_runtime.speedtests.wan.last_attempt = { state = 'failed', reason = 'counter_unavailable', completed_at = 30 }
	s.wan_runtime.speedtests.modem_primary = keyed_success(s, 'modem_primary', 20, 20)

	local weights = assert(policy.compute_weights(s, 2, { now = 30 }))
	local by_id = {}
	for _, m in ipairs(weights) do by_id[m.id] = m end
	eq(by_id.wan.weight, 80)
	eq(by_id.wan.probe, false)
	eq(by_id.modem_primary.weight, 20)
end



function tests.test_weights_fall_back_to_mwan3_online_members_without_speedtest_success()
	local s = snapshot()
	local weights = assert(policy.compute_weights(s, 1, { now = 30 }))
	eq(#weights, 1)
	eq(weights[1].id, 'wan')
	eq(weights[1].weight, 100)
	eq(weights[1].probe, true)
	eq(weights[1].reason, 'no_successful_speedtests')
end

function tests.test_default_speedtest_interval_is_six_hours()
	local s = snapshot()
	s.generation = 2
	s.wan_runtime.speedtests.wan = keyed_success(s, 'wan', 80, 10)
	s.wan_runtime.speedtests.wan.generation = 1
	local uplinks = policy.collect_uplinks(s)
	local by_uplink = {}
	for _, u in ipairs(uplinks) do by_uplink[u.uplink_id] = u end

	local due, reason = policy.speedtest_due(s, by_uplink.wan, { generation = 2, now = 10 + (6 * 60 * 60) - 1 })
	eq(due, false)
	eq(reason, 'fresh_same_path')

	due, reason = policy.speedtest_due(s, by_uplink.wan, { generation = 2, now = 10 + (6 * 60 * 60) + 1 })
	eq(due, true)
	eq(reason, 'due')
end


function tests.test_speedtest_request_duration_is_capped_at_four_seconds()
	local s = snapshot()
	s.wan.configured_members.wan.speedtest_duration_s = 8
	local uplinks = policy.collect_uplinks(s)
	local by_uplink = {}
	for _, u in ipairs(uplinks) do by_uplink[u.uplink_id] = u end
	eq(by_uplink.wan.request.max_duration_s, 4)

	s.wan.configured_members.wan.speedtest_duration_s = 0.5
	uplinks = policy.collect_uplinks(s)
	by_uplink = {}
	for _, u in ipairs(uplinks) do by_uplink[u.uplink_id] = u end
	eq(by_uplink.wan.request.max_duration_s, 0.5)
end


function tests.test_ip_change_invalidates_fresh_measurement()
	local s = snapshot()
	s.wan.load_balancing.speedtests.interval_s = 100
	s.wan_runtime.speedtests.wan = keyed_success(s, 'wan', 80, 10)
	s.backhaul.uplinks.wan.path_address.address = '198.51.100.42'
	local by_uplink = uplinks_by_id(s)
	local due, reason = policy.speedtest_due(s, by_uplink.wan, { generation = 2, now = 30 })
	eq(due, true)
	eq(reason, 'path_changed_ip')
end


function tests.test_modem_ip_change_invalidates_fresh_measurement()
	local s = snapshot()
	s.wan.load_balancing.speedtests.interval_s = 100
	s.backhaul.uplinks.modem_primary.state = 'online'
	s.backhaul.uplinks.modem_primary.usable = true
	s.wan_runtime.speedtests.modem_primary = keyed_success(s, 'modem_primary', 20, 10)
	s.backhaul.uplinks.modem_primary.path_address.address = '10.9.8.7'
	local by_uplink = uplinks_by_id(s)
	local due, reason = policy.speedtest_due(s, by_uplink.modem_primary, { generation = 2, now = 30 })
	eq(due, true)
	eq(reason, 'path_changed_ip')
end

function tests.test_online_uplink_without_ip_still_runs_first_measurement()
	local s = snapshot()
	s.backhaul.uplinks.wan.path_address = nil
	local by_uplink = uplinks_by_id(s)
	local due, reason = policy.speedtest_due(s, by_uplink.wan, { generation = 1, now = 10 })
	eq(due, true)
	eq(reason, 'due')
	local measurement = assert(policy.measurement(s, by_uplink.wan))
	eq(measurement.address_family, 'unknown')
	eq(measurement.address, 'unknown')
end

function tests.test_fresh_weak_measurement_is_reused_when_ip_later_appears()
	local s = snapshot()
	s.wan.load_balancing.speedtests.interval_s = 100
	s.backhaul.uplinks.wan.path_address = nil
	s.wan_runtime.speedtests.wan = keyed_success(s, 'wan', 80, 10)
	s.backhaul.uplinks.wan.path_address = { family = 'ipv4', address = '203.0.113.10' }
	local by_uplink = uplinks_by_id(s)
	local due, reason = policy.speedtest_due(s, by_uplink.wan, { generation = 2, now = 30 })
	eq(due, false)
	eq(reason, 'fresh_weak_path')
end

function tests.test_speedtest_retry_delay_uses_configured_exponential_backoff()
	local s = snapshot()
	s.wan.load_balancing.speedtests.retry_after_s = 10
	s.wan.load_balancing.speedtests.retry_max_s = 60
	eq(policy.speedtest_retry_delay_s(s, { failure_count = 1 }), 10)
	eq(policy.speedtest_retry_delay_s(s, { failure_count = 2 }), 20)
	eq(policy.speedtest_retry_delay_s(s, { failure_count = 3 }), 40)
	eq(policy.speedtest_retry_delay_s(s, { failure_count = 4 }), 60)
end

function tests.test_speedtest_budget_failure_does_not_retry_every_ten_seconds()
	local s = snapshot()
	eq(policy.speedtest_retry_delay_s(s, {failure_count=1, err='insufficient_data_budget'}), 6*60*60)
	s.wan.load_balancing.speedtests.interval_s = 100
	eq(policy.speedtest_retry_delay_s(s, {failure_count=1, err='insufficient_data_budget'}), 100)
end

function tests.test_speedtest_retry_delay_defaults_to_ten_seconds()
	local s = snapshot()
	eq(policy.speedtest_retry_delay_s(s, { failure_count = 1 }), 10)
end


function tests.test_retry_backoff_only_suppresses_same_path()
	local s = snapshot()
	local by_uplink = uplinks_by_id(s)
	local measurement = assert(policy.measurement(s, by_uplink.wan))
	s.wan_runtime.speedtests.wan = {
		state = 'failed', ok = false, measurement_key = measurement.key,
		failure_count = 1, retry_after = 40,
	}
	local due, reason = policy.speedtest_due(s, by_uplink.wan, { generation = 1, now = 20 })
	eq(due, false)
	eq(reason, 'retry_later')

	s.backhaul.uplinks.wan.path_address.address = '198.51.100.42'
	by_uplink = uplinks_by_id(s)
	due, reason = policy.speedtest_due(s, by_uplink.wan, { generation = 1, now = 20 })
	eq(due, true)
	eq(reason, 'due')
end

function tests.test_uplink_status_uses_the_members_own_record_when_ids_and_interfaces_collide()
	-- Cyclic collision: each member's id is the other member's interface, so a
	-- lookup that accepts id and interface matches in one hash-order pass reads
	-- the wrong record for one of the two members whatever the order.
	local s = {
		generation = 1,
		wan = {
			configured_members = {
				primary = { interface = 'wan', metric = 1 },
				wan = { interface = 'primary', metric = 2 },
			},
			load_balancing = { speedtests = { enabled = true, scope = 'active' } },
		},
		backhaul = { uplinks = {
			primary = { id = 'primary', interface = 'wan', state = 'online', usable = true },
			wan = { id = 'wan', interface = 'primary', state = 'offline', usable = false },
		} },
		wan_runtime = { speedtests = {} },
	}
	local by_id = uplinks_by_id(s)
	eq(policy.uplink_observed_status(s, by_id.primary).id, 'primary')
	eq(policy.uplink_online(s, by_id.primary), true, 'primary carries traffic on interface wan')
	eq(policy.uplink_observed_status(s, by_id.wan).id, 'wan')
	eq(policy.uplink_online(s, by_id.wan), false)

	-- Without a record keyed by the member id, an interface match wins over an id alias.
	s.backhaul.uplinks = {
		a = { id = 'x', interface = 'wan', state = 'online', usable = true },
		b = { id = 'wan', interface = 'other', state = 'offline', usable = false },
	}
	local stray = { uplink_id = 'stray', request = { interface = 'wan' } }
	eq(policy.uplink_observed_status(s, stray).interface, 'wan')
end
function tests.test_speedtest_enabled_and_options_come_from_the_same_entry()
	local s = snapshot()
	s.wan.load_balancing.speedtests = { enabled = false }
	s.wan.runtime = { speedtests = { enabled = true, scope = 'active' } }
	eq(policy.speedtest_enabled(s), false, 'the first entry decides enablement as it decides options')
	eq(policy.speedtest_scope(s), 'all')

	s.wan.load_balancing.speedtests = nil
	eq(policy.speedtest_enabled(s), true)
	eq(policy.speedtest_scope(s), 'active')

	s.wan.load_balancing.speedtests = true
	eq(policy.speedtest_enabled(s), true, 'a boolean entry still enables')
	eq(policy.speedtest_scope(s), 'all', 'a boolean entry carries no options')
end

function tests.test_live_weights_follow_scope_and_setting()
	local s = snapshot()
	eq(policy.live_weights_enabled(s), true, 'scope all applies weights by default, as before')
	s.wan.load_balancing.speedtests.live_weights = false
	eq(policy.live_weights_enabled(s), false)
	s.wan.load_balancing.speedtests.live_weights = true
	s.wan.load_balancing.speedtests.scope = 'active'
	eq(policy.live_weights_enabled(s), false, 'active scope never applies weights')
end

function tests.test_speedtest_wakes_cover_every_tested_online_uplink()
	local s = snapshot()
	s.wan.load_balancing.speedtests.interval_s = 100
	s.wan.load_balancing.speedtests.live_weights = false
	s.backhaul.uplinks.modem_primary.state = 'online'
	s.backhaul.uplinks.modem_primary.usable = true
	s.backhaul.active_uplink = { status = 'uplink', uplink_id = 'wan', uplink_ids = { 'wan' } }
	s.wan_runtime.speedtests.wan = keyed_success(s, 'wan', 80, 10)
	s.wan_runtime.speedtests.modem_primary = keyed_success(s, 'modem_primary', 20, 30)
	s.wan_runtime.speedtests.modem_primary.retry_after = 50
	local function wakes(now)
		local out = {}
		for _, w in ipairs(policy.speedtest_wakes(s, now)) do out[w.uplink_id] = w.wake_at end
		return out
	end
	local w = wakes(40)
	eq(w.wan, 110, 'expiry of the cached result')
	eq(w.modem_primary, 50, 'a pending retry comes first')
	w = wakes(60)
	eq(w.modem_primary, 130, 'after the retry passes, the expiry')

	s.wan.load_balancing.speedtests.scope = 'active'
	w = wakes(40)
	eq(w.wan, 110)
	eq(w.modem_primary, nil, 'active scope only times the active uplink')

	s.wan.load_balancing.speedtests.scope = 'all'
	s.backhaul.uplinks.modem_primary.state = 'offline'
	s.backhaul.uplinks.modem_primary.usable = false
	eq(wakes(40).modem_primary, nil, 'offline uplinks are not timed')
end

-- At most one attempt per uplink per min_interval_s (default an hour), from
-- the start of the last attempt, whatever makes the uplink due.
local function tested_at(s, uplink_id, started_at)
	local rec = keyed_success(s, uplink_id, 80, started_at + 4)
	rec.started_at = started_at
	s.wan_runtime.speedtests[uplink_id] = rec
	return rec
end

function tests.test_address_change_waits_for_the_minimum_interval()
	local s = snapshot()
	tested_at(s, 'wan', 100)
	s.backhaul.uplinks.wan.path_address.address = '198.51.100.7'
	local wan = uplinks_by_id(s).wan
	local due, reason = policy.speedtest_due(s, wan, { generation = 1, now = 100 + 600 })
	eq(due, false, 'an address change ten minutes later is held back')
	eq(reason, 'min_interval')
	due, reason = policy.speedtest_due(s, wan, { generation = 1, now = 100 + 3600 })
	eq(due, true, 'due once the hour has passed')
	eq(reason, 'path_changed_ip')
end

function tests.test_failure_retry_waits_for_the_minimum_interval()
	local s = snapshot()
	local key = assert(policy.measurement_key(s, uplinks_by_id(s).wan))
	s.wan_runtime.speedtests.wan = {
		state = 'failed', ok = false, generation = 1, measurement_key = key,
		started_at = 100, completed_at = 110, failure_count = 1, retry_after = 120,
	}
	local wan = uplinks_by_id(s).wan
	local due, reason = policy.speedtest_due(s, wan, { generation = 1, now = 130 })
	eq(due, false, 'retry_after has passed but the hour has not')
	eq(reason, 'min_interval')
	due, reason = policy.speedtest_due(s, wan, { generation = 1, now = 100 + 3600 })
	eq(due, true)
	eq(reason, 'due')
end

function tests.test_minimum_interval_keeps_a_fresh_result_fresh()
	local s = snapshot()
	tested_at(s, 'wan', 100)
	local due, reason = policy.speedtest_due(s, uplinks_by_id(s).wan, { generation = 1, now = 200 })
	eq(due, false)
	eq(reason, 'fresh_same_path', 'a fresh result is still reported as fresh, not held back')
end

function tests.test_minimum_interval_does_not_hold_back_an_untested_uplink()
	local s = snapshot()
	local due, reason = policy.speedtest_due(s, uplinks_by_id(s).wan, { generation = 1, now = 10 })
	eq(due, true, 'no record, for example after a restart')
	eq(reason, 'due')
end

function tests.test_zero_minimum_interval_restores_immediate_retests()
	local s = snapshot()
	s.wan.load_balancing.speedtests.min_interval_s = 0
	tested_at(s, 'wan', 100)
	s.backhaul.uplinks.wan.path_address.address = '198.51.100.7'
	local due, reason = policy.speedtest_due(s, uplinks_by_id(s).wan, { generation = 1, now = 110 })
	eq(due, true)
	eq(reason, 'path_changed_ip')
	eq(policy.speedtest_min_interval_s(s), 0)
	s.wan.load_balancing.speedtests.min_interval_s = nil
	eq(policy.speedtest_min_interval_s(s), 3600, 'defaults to an hour')
end

function tests.test_minimum_interval_holds_back_a_failover_retest()
	local s = snapshot()
	s.wan.load_balancing.speedtests.failover_retest_min_s = 0
	s.wan_runtime.active_speedtest = { uplink_id = 'modem_primary' }
	tested_at(s, 'wan', 100)
	local wan = uplinks_by_id(s).wan
	local due, reason = policy.active_speedtest_due(s, wan, { generation = 1, now = 700 })
	eq(due, false, 'traffic moving back within the hour keeps the fresh result')
	eq(reason, 'fresh_same_path', 'kept and acknowledged, as failover damping does')
	due, reason = policy.active_speedtest_due(s, wan, { generation = 1, now = 100 + 3600 })
	eq(due, true)
	eq(reason, 'active_uplink_changed')
end

function tests.test_speedtest_wakes_when_the_minimum_interval_ends()
	local s = snapshot()
	tested_at(s, 'wan', 100)
	s.backhaul.uplinks.wan.path_address.address = '198.51.100.7'
	local wakes = policy.speedtest_wakes(s, 700)
	eq(#wakes, 1)
	eq(wakes[1].uplink_id, 'wan')
	eq(wakes[1].wake_at, 100 + 3600, 'the held-back test runs when the hour ends')
end

return tests
