local fibers = require 'fibers'
local op = require 'fibers.op'
local channel = require 'fibers.channel'
local json = require 'cjson.safe'
local stdlib = require 'posix.stdlib'
local safe = require 'coxpcall'
local run = require 'tests.support.run_fibers'
local backend = require 'services.hal.drivers.artifact_store'
local stores = require 'services.gsm.apn_cache_store'
local model = require 'services.gsm.apn_cache'
local T = {}

local function fixture(fn)
	local root = assert(stdlib.mkdtemp('/tmp/gsm-apn-cache-XXXXXX'))
	local success, err = safe.xpcall(function()
		run.run(function(scope)
			local state = { created = 0 }
			local disk = backend.new({ durable_root = root .. '/data/artifacts',
				transient_root = root .. '/tmp/artifacts', durable_enabled = true })
			local function dispatch(topic, args)
				local method = topic[5]
				if topic[2] == 'control-store' then
					assert(args.key == 'successful-apns-v1')
					if method == 'get' then
						return op.always({ ok = state.index ~= nil, reason = state.index or 'not found' })
					end
					assert(method == 'put')
					state.index = args.data
					return op.always({ ok = not state.publish_failed, reason = nil })
				end
				assert(topic[2] == 'artifact-store' and topic[3] == 'main')
				local result
				if method == 'create-sink' then
					state.created = state.created + 1
					assert(args.policy == 'require_durable')
					result = disk:create_sink_op(args.meta, { policy = args.policy })
				elseif method == 'open' then
					if state.open_failed then return op.always({ ok = false, reason = 'disk unavailable' }) end
					result = disk:open_op(args.artifact_ref)
				elseif method == 'delete' then
					if state.delete_failed then return op.always({ ok = false, reason = 'disk unavailable' }) end
					result = disk:delete_op(args.artifact_ref)
				else error('Unexpected method ' .. method) end
				return result:wrap(function(ok, value)
					if ok and method == 'create-sink' then
						local write, commit = value.write_chunk_op, value.commit_op
						value.write_chunk_op = function(sink, chunk)
							return write(sink, chunk):wrap(function(wrote, err)
								if wrote and state.append_failed then state.append_failed = false; return false, 'lost append reply' end
								if wrote and state.abort_before_commit then
									state.abort_before_commit = false
									assert(fibers.perform(sink:abort_op('provider session lost')))
								end
								return wrote, err
							end)
						end
						value.commit_op = function(sink)
							return commit(sink):wrap(function(artifact, err)
								if artifact and state.commit_failed then state.commit_failed = false; return nil, 'lost commit reply' end
								if artifact and state.commit_session_lost then
									sink.commit_op = function() return op.always(nil, 'session_closed') end
									sink.status_op = function() return op.always(false, 'session_closed') end
									return nil, 'lost commit reply'
								end
								return artifact, err
							end)
						end
					end
					return { ok = ok, reason = value }
				end)
			end
			-- Match the real HAL control-loop lifetime: returned sink sessions
			-- belong to the provider, not to an individual caller's save scope.
			local requests = channel.new(8)
			assert(scope:spawn(function()
				while true do
					local req = requests:get()
					if not req then return end
					req.reply:put(fibers.perform(dispatch(req.topic, req.args)))
				end
			end))
			local conn = { call_op = function(_, topic, args)
				return fibers.run_scope_op(function()
					local reply = channel.new(1)
					requests:put({ topic = topic, args = args, reply = reply })
					return reply:get()
				end):wrap(function(status, _, reply)
					assert(status == 'ok')
					return reply
				end)
			end }
			fn(stores.new(conn), conn, state, disk)
		end)
	end, debug.traceback)
	os.execute("rm -rf '" .. root .. "'")
	if not success then error(err, 0) end
end

local function body(apn)
	local cache = model.new()
	cache:remember(assert(model.context('89440001', '234', '10')), { name = 'builtin-working', rank = 3 }, { apn = apn })
	return cache:encode()
end

function T.durable_artifacts_survive_reopening_and_superseded_blobs_are_retired()
	fixture(function(store, conn, state, disk)
		assert(select(2, fibers.perform(store:load_op())) == nil)
		local first = body('first')
		assert(fibers.perform(store:save_op(first)))
		local old = json.decode(state.index).artifact_ref
		local ok, artifact = fibers.perform(disk:open_op(old))
		assert(ok and artifact:describe().durability == 'durable')
		local reopened = stores.new(conn)
		assert(fibers.perform(reopened:load_op()) == first)
		assert(fibers.perform(reopened:save_op(first)))
		assert(state.created == 1, 'Unchanged body must not create another artifact')
		local second = body('second')
		assert(fibers.perform(reopened:save_op(second)))
		assert(not fibers.perform(disk:open_op(old)), 'Old artifact must retire only after publication')
		assert(fibers.perform(stores.new(conn):load_op()) == second)
	end)
end

function T.lost_publication_ack_retries_the_same_committed_artifact()
	fixture(function(store, conn, state, disk)
		assert(fibers.perform(store:save_op(body('old'))))
		local old = json.decode(state.index).artifact_ref
		state.publish_failed = true
		local ok = fibers.perform(store:save_op(body('new')))
		assert(not ok and state.created == 2)
		assert(fibers.perform(disk:open_op(old)), 'Uncertain publication must preserve old blob')
		assert(fibers.perform(stores.new(conn):load_op()) == body('new'), 'Pointer may have committed despite lost reply')
		state.publish_failed = false
		assert(fibers.perform(store:save_op(body('new'))))
		assert(state.created == 2, 'Retry must not leak additional immutable artifacts')
		assert(not fibers.perform(disk:open_op(old)))
	end)
end

function T.failed_retirement_blocks_new_artifact_creation_until_cleanup_recovers()
	fixture(function(store, _, state)
		assert(fibers.perform(store:save_op(body('a'))))
		state.delete_failed = true
		assert(not fibers.perform(store:save_op(body('b'))))
		assert(not fibers.perform(store:save_op(body('c'))))
		assert(state.created == 2)
		state.delete_failed = false
		assert(fibers.perform(store:save_op(body('c'))))
		assert(state.created == 3)
	end)
end

function T.corrupt_or_missing_artifacts_are_rebuildable_cache_misses()
	fixture(function(store, conn, state, disk)
		state.index = 'corrupt'
		assert(model.decode(fibers.perform(store:load_op())) == nil)
		assert(fibers.perform(store:save_op(body('valid'))))
		local ref = json.decode(state.index).artifact_ref
		assert(fibers.perform(disk:delete_op(ref)))
		assert(model.decode(fibers.perform(stores.new(conn):load_op())) == nil)
	end)
end

function T.missing_blob_with_surviving_metadata_is_a_rebuildable_cache_miss()
	fixture(function(store, conn, state, disk)
		assert(fibers.perform(store:save_op(body('old'))))
		local ref = json.decode(state.index).artifact_ref
		local ok, artifact = fibers.perform(disk:open_op(ref))
		assert(ok and os.remove(artifact:local_path()))
		local reopened = stores.new(conn)
		local value, err = fibers.perform(reopened:load_op())
		assert(err == nil and model.decode(value) == nil, 'Missing blob must be a cache miss, not a storage outage')
		assert(fibers.perform(reopened:save_op(body('new'))))
		assert(fibers.perform(stores.new(conn):load_op()) == body('new'))
	end)
end
function T.lost_append_ack_aborts_instead_of_duplicating_the_payload()
	fixture(function(store, conn, state)
		state.append_failed = true
		assert(not fibers.perform(store:save_op(body('valid'))))
		assert(not fibers.perform(store:save_op(body('valid'))), 'Retry must finish aborting the uncertain write')
		assert(fibers.perform(store:save_op(body('valid'))))
		assert(state.created == 2)
		assert(fibers.perform(stores.new(conn):load_op()) == body('valid'))
	end)
end

function T.lost_commit_ack_retries_idempotent_commit_without_a_new_sink()
	fixture(function(store, conn, state)
		state.commit_failed = true
		assert(not fibers.perform(store:save_op(body('valid'))))
		assert(fibers.perform(store:save_op(body('valid'))))
		assert(state.created == 1)
		assert(fibers.perform(stores.new(conn):load_op()) == body('valid'))
	end)
end

function T.terminal_sink_is_replaced_after_storage_recovers()
	fixture(function(store, conn, state)
		state.abort_before_commit = true
		assert(not fibers.perform(store:save_op(body('valid'))))
		assert(fibers.perform(store:save_op(body('valid'))), 'A dead session must not prevent future snapshots')
		assert(state.created == 2)
		assert(fibers.perform(stores.new(conn):load_op()) == body('valid'))
	end)
end

function T.dead_session_recovery_preserves_pending_when_artifact_store_is_unavailable()
	fixture(function(store, conn, state)
		state.abort_before_commit, state.open_failed = true, true
		assert(not fibers.perform(store:save_op(body('valid'))))
		assert(not fibers.perform(store:save_op(body('valid'))))
		assert(state.created == 1 and store.pending, 'Unavailable storage is not proof of a missing commit')
		state.open_failed = false
		assert(not fibers.perform(store:save_op(body('valid'))))
		assert(fibers.perform(store:save_op(body('valid'))))
		assert(state.created == 2)
		assert(fibers.perform(stores.new(conn):load_op()) == body('valid'))
	end)
end

function T.closed_session_recovers_committed_artifact_after_lost_commit_reply()
	fixture(function(store, conn, state)
		state.commit_session_lost = true
		assert(fibers.perform(store:save_op(body('valid'))), 'Recover the ready artifact before replacing a closed session')
		assert(state.created == 1)
		assert(fibers.perform(stores.new(conn):load_op()) == body('valid'))
	end)
end

return T
