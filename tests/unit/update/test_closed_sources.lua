local fibers = require 'fibers'
local mailbox = require 'fibers.mailbox'
local safe = require 'coxpcall'
local service = require 'services.update.service'
local events = require 'services.update.events'
local closed_source = require 'tests.support.closed_source'
local runfibers = require 'tests.support.run_virtual_fibers'
local time_harness = require 'tests.support.time_harness'

local T = {}

local function run_service(params)
	params = params or {}
	params.publish = false
	params.watch_config = false
	params.job_store_kind = 'memory'
	return fibers.run_scope(function (scope) return service.run(scope, params) end)
end

local function check_sibling(scope)
	local ran = false
	assert(scope:spawn(function () ran = true end))
	time_harness.flush_ticks(2)
	assert(ran, 'update coordinator starved a sibling fiber')
end

function T.closed_config_receiver_fails_update()
	runfibers.run_auto(function (scope)
		local tx, rx = mailbox.new(1)
		local state = closed_source.guard(rx)
		tx:close('config source stopped')
		local status, _, reason = run_service({ config_rx = rx })
		assert(status == 'failed', tostring(status))
		assert(tostring(reason):find('update config watch closed', 1, true), tostring(reason))
		assert(state.closes == 1)
		check_sibling(scope)
	end)
end

-- Observe the coordinator's initial state to inject terminal sources without
-- adding test-only options to the public service interface.
local function with_source(prepare, body)
	local original = events.next_service_event_op
	local prepared = false
	events.next_service_event_op = function (state)
		if not prepared then
			prepared = true
			prepare(state)
		end
		return original(state)
	end
	local ok, err = safe.pcall(body)
	events.next_service_event_op = original
	assert(ok, tostring(err))
end

function T.closed_manager_receiver_fails_update()
	local receiver_state
	with_source(function (state)
		local tx, rx = mailbox.new(1)
		receiver_state = closed_source.guard(rx)
		tx:close('manager source stopped')
		state.manager_rx = rx
	end, function ()
		runfibers.run_auto(function (scope)
			local status, _, reason = run_service()
			assert(status == 'failed', tostring(status))
			assert(tostring(reason):find('update manager source closed', 1, true), tostring(reason))
			assert(receiver_state.closes == 1)
			check_sibling(scope)
		end)
	end)
end

local function check_suppressed_job_model(reason, suppression)
	local closes, replied = 0, false
	with_source(function (state)
		local jobs = assert(state._jobs)
		local original = jobs.changed_op
		jobs.changed_op = function (self, seen)
			return original(self, seen):wrap(function (version, snapshot, err)
				if version == nil then
					closes = closes + 1
					assert(closes == 1, 'closed job model selected repeatedly')
				end
				return version, snapshot, err
			end)
		end
		jobs._model:terminate(reason)
		state._suppress_dependents_reason = suppression
		local tx, rx = mailbox.new(1)
		state.manager_rx = rx
		tx:send({ method = 'status', request = { reply = function (_, reply)
			assert(reply.ok == true)
			assert(state._jobs == jobs, 'closed model source lost its worker cleanup handle')
			replied = true
			state._complete = true
			return true, nil
		end } })
	end, function ()
		runfibers.run_auto(function (scope)
			local status, _, result = run_service()
			assert(status == 'ok', tostring(result))
			assert(closes == 1)
			assert(replied, 'closed job model starved the manager request')
			check_sibling(scope)
		end)
	end)
end

function T.suppressed_job_model_closure_does_not_starve_manager_requests()
	check_suppressed_job_model('artifact_store_unavailable', 'artifact_store_unavailable')
end

function T.job_store_unavailable_model_closure_does_not_starve_manager_requests()
	check_suppressed_job_model('job_store_unavailable', nil)
end

return T
