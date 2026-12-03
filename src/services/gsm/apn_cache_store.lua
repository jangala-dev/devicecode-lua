-- Durable artifact snapshots, located by one atomic control-store pointer.
local fibers = require 'fibers'
local op = require 'fibers.op'
local json = require 'cjson.safe'
local cap_args = require 'services.hal.types.capability_args'
local artifact_client = require 'devicecode.artifact_store'
local resource = require 'devicecode.support.resource'
local model = require 'services.gsm.apn_cache'
local M = {}
local Store = {}
Store.__index = Store
local INDEX_SCHEMA = 'devicecode.gsm.successful-apns.index/1'

local function missing(err)
	local message = tostring(err or ''):lower()
	return message == 'not found' or message == 'not_found' or message == 'artifact_not_found'
		or message:find('no such file', 1, true) ~= nil or message:find('enoent', 1, true) ~= nil
end

local function scoped(fn)
	return fibers.run_scope_op(fn):wrap(function(status, _, value, err)
		if status ~= 'ok' then return nil, 'cache_storage_operation_failed' end
		return value, err
	end)
end

function Store:index_op(method, data)
	local args
	if method == 'get' then args = assert(cap_args.new.ControlStoreGetOpts(self.key))
	else args = assert(cap_args.new.ControlStorePutOpts(self.key, data)) end
	return self.conn:call_op({ 'cap', 'control-store', self.control_id, 'rpc', method }, args, { timeout = 2 })
		:wrap(function(reply)
			if type(reply) ~= 'table' or type(reply.ok) ~= 'boolean' then return nil, 'cache_index_unavailable' end
			if reply.ok then return method == 'put' and true or reply.reason, nil end
			if method == 'get' and reply.reason == 'not found' then return nil, nil end
			return nil, 'cache_index_unavailable'
		end)
end

function Store:load_op()
	return scoped(function(scope)
		local index, err = fibers.perform(self:index_op('get'))
		if err then return nil, err end
		if index == nil then self.ref, self.body = nil, nil; return nil, nil end
		local pointer = type(index) == 'string' and json.decode(index)
		if type(pointer) ~= 'table' or pointer.schema ~= INDEX_SCHEMA or type(pointer.artifact_ref) ~= 'string'
			or not pointer.artifact_ref:match('^[A-Za-z0-9_.-]+$') then return '', nil end
		self.ref = pointer.artifact_ref
		local source, open_err = fibers.perform(self.artifacts:open_source_op(self.ref))
		if not source then
			if missing(open_err) then return '', nil end
			return nil, 'cache_artifact_unavailable'
		end
		resource.finally(scope, source, 'APN cache source cleanup')
		local parts, size = {}, 0
		while true do
			local chunk, read_err = fibers.perform(source:read_chunk_op(4096))
			if read_err then return nil, 'cache_read_failed' end
			if chunk == nil then break end
			if type(chunk) ~= 'string' or #chunk == 0 then return '', nil end
			size = size + #chunk
			if size > model.MAX_BYTES then return '', nil end
			parts[#parts + 1] = chunk
		end
		self.body = table.concat(parts)
		return self.body, nil
	end)
end

function Store:collect_op()
	if not self.garbage then return op.always(true) end
	return self.artifacts:delete_op(self.garbage):wrap(function(ok, err)
		if ok or missing(err) then self.garbage = nil; return true end
		return nil, 'cache_retirement_failed'
	end)
end

function Store:save_op(body)
	return scoped(function()
		if type(body) ~= 'string' or #body > model.MAX_BYTES then return nil, 'invalid_cache_size' end
		local collected, collect_err = fibers.perform(self:collect_op())
		if not collected then return nil, collect_err end
		if not self.pending and self.body == body then return true end
		if not self.pending then
			local sink = fibers.perform(self.artifacts:create_sink_op({
				meta = { kind = 'gsm-successful-apns', schema = model.SCHEMA }, policy = 'require_durable',
			}))
			if not sink then return nil, 'cache_sink_unavailable' end
			self.pending = { sink = sink, body = body, step = 'write' }
		end
		local pending = self.pending
		if pending.step == 'abort' then
			local aborted = fibers.perform(pending.sink:abort_op('cache_write_failed'))
			if aborted then self.pending = nil end
			return nil, 'cache_write_failed'
		end
		if pending.step == 'write' then
			-- A lost append acknowledgment must never duplicate the body.
			pending.step = 'abort'
			local wrote = fibers.perform(pending.sink:write_chunk_op(pending.body))
			if not wrote then return nil, 'cache_write_failed' end
			pending.step = 'commit'
		end
		if pending.step == 'commit' then
			local artifact = fibers.perform(pending.sink:commit_op())
			if not artifact then
				local alive, status = fibers.perform(pending.sink:status_op())
				if not alive or (status.terminal and status.state ~= 'committed') then
					-- A provider restart closes the session, but the commit may
					-- already be durable. Recover it before replacing a dead sink.
					local ref = pending.sink:status().artifact_ref
					local open_err
					artifact, open_err = fibers.perform(self.artifacts:open_op(ref))
					if not artifact and missing(open_err) then
						resource.terminate_checked(pending.sink, 'APN cache session lost')
						self.pending = nil
					end
				end
			end
			if not artifact then return nil, 'cache_commit_failed' end
			if artifact:describe().durability ~= 'durable' then return nil, 'cache_not_durable' end
			pending.ref, pending.step = artifact:ref(), 'publish'
		end
		local pointer = assert(json.encode({ schema = INDEX_SCHEMA, artifact_ref = pending.ref }))
		local published, publish_err = fibers.perform(self:index_op('put', pointer))
		if not published then return nil, publish_err end
		local old = self.ref
		self.ref, self.body, self.pending = pending.ref, pending.body, nil
		if old and old ~= self.ref then self.garbage = old end
		collected, collect_err = fibers.perform(self:collect_op())
		if not collected then return nil, collect_err end
		if self.body ~= body then return nil, 'cache_snapshot_superseded' end
		return true
	end)
end

function Store:terminate(reason)
	if self.pending then return resource.terminate(self.pending.sink, reason) end
	return true
end

function M.new(conn, opts)
	opts = opts or {}
	return setmetatable({ conn = conn, control_id = opts.control_store_id or 'gsm',
		key = 'successful-apns-v1', artifacts = opts.artifacts or artifact_client.new(conn, {
			id = opts.artifact_store_id or 'main', call_opts = { timeout = 2 },
		}) }, Store)
end
return M
