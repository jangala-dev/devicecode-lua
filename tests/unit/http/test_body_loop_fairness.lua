local fibers = require 'fibers'
local op = require 'fibers.op'
local runtime = require 'fibers.runtime'
local runfibers = require 'tests.support.run_virtual_fibers'
local body = require 'services.http.body'
local blob = require 'devicecode.blob_source'
local legacy = require 'services.http.transport.legacy_http1_close'

local M = {}

local function run_child(filter)
	local a, _, code = os.execute('timeout --signal=KILL 3s env TEST_FILTER=' .. filter .. ' luajit run.lua')
	local status = type(a) == 'number' and (a >= 256 and math.floor(a / 256) or a) or (a == true and 0 or code)
	assert(status == 0, 'empty-chunk regression child failed: ' .. tostring(status))
end

local function wait_until(pred)
	for _ = 1, 100 do
		if pred() then return end
		runtime.yield()
	end
	error('expected fiber progress')
end

-- Empty is not EOF: another fiber may need to run before the source has bytes.
local function check_progress(consume)
	runfibers.run_auto(function (scope)
		local ready, sent, done, reads = false, false, false, 0
		local function read()
			reads = reads + 1
			if not ready then return '' end
			if not sent then sent = true; return 'abc' end
			return nil
		end
		local source = {
			read_chunk_op = function () return op.always(read(), nil) end,
			terminate = function () return true end,
		}
		assert(scope:spawn(function () consume(source, read); done = true end))
		wait_until(function () return reads > 0 end)
		assert(not done, 'empty chunks must not end the body')
		ready = true
		wait_until(function () return done end)
	end)
end

local cases = {}
local copies = { request_copy = body.copy_source_to_sink_op, response_copy = body.copy_response_to_sink_op }
for name, copy in pairs(copies) do
	cases[name] = function (source)
		local sink = blob.to_memory()
		local result, err = fibers.perform(copy(source, sink, { max_bytes = 3 }))
		assert(result, err)
		assert(result.bytes == 3 and sink:result() == 'abc')
	end
end
cases.response_drain = function (source)
	local result, err = fibers.perform(body.drain_response_op(source, { max_bytes = 3 }))
	assert(result, err)
	assert(result.bytes == 3)
end
cases.blob_copy = function (source)
	local sink = blob.to_memory()
	local status, _, bytes = fibers.perform(blob.copy_op(source, sink))
	assert(status == 'ok', tostring(bytes))
	assert(bytes == 3 and sink:result() == 'abc')
end

local function legacy_request(source, iter)
	local socket = require 'fibers.io.socket'
	local original_connect, request = socket.connect_inet
	socket.connect_inet = function ()
		return {
			write_op = function (_, data) request = data; return op.always(#data) end,
			read_some_op = function () return op.always('HTTP/1.0 200 OK\r\nContent-Length: 0\r\n\r\n') end,
			close = function () return true end,
		}
	end
	local headers, err = fibers.perform(legacy.open_exchange_op(nil, {
		_uri = { scheme = 'http', host = 'test', path = '/' },
		_request_source = source, _request_body = iter, timeout_s = 1,
	}))
	socket.connect_inet = original_connect
	assert(headers, err)
	assert(request:sub(-3) == 'abc')
end
cases.legacy_source = function (source) legacy_request(source) end
cases.legacy_iterator = function (_, read) legacy_request(nil, read) end

for _, framing in ipairs({ 'headers', 'content_length', 'close_delimited' }) do
	cases['legacy_' .. framing] = function (_, read)
		local initial = framing ~= 'headers'
		local header = 'HTTP/1.0 200 OK\r\n'
		if framing ~= 'close_delimited' then header = header .. 'Content-Length: 3\r\n' end
		header = header .. '\r\n'
		local stream = { read_some_op = function ()
			if initial then initial = false; return op.always(header) end
			local chunk = read()
			if framing == 'headers' and chunk == 'abc' then chunk = header .. chunk end
			return op.always(chunk)
		end }
		local headers, result, err = legacy._test.read_response_bounded(stream, 1024, 'GET')
		assert(headers, err)
		assert(result:get_body_as_string() == 'abc')
	end
end

for name, consume in pairs(cases) do
	local payload = 'body_empty_chunk_payload_' .. name
	M[payload] = function ()
		if os.getenv('TEST_FILTER') == payload then check_progress(consume) end
	end
	M['test_empty_chunks_allow_progress_' .. name] = function () run_child(payload) end
end

local timeout_payload = 'body_empty_chunk_payload_iterator_timeout'
M[timeout_payload] = function ()
	if os.getenv('TEST_FILTER') ~= timeout_payload then return end
	runfibers.run_auto(function ()
		local headers, err = fibers.perform(legacy.open_exchange_op(nil, {
			_uri = { scheme = 'http', host = 'test', path = '/' },
			_request_body = function () return '' end,
			timeout_s = 0.01,
		}))
		assert(headers == nil and err == 'timeout', tostring(err))
	end)
end
function M.test_empty_iterator_can_be_cancelled_at_request_deadline() run_child(timeout_payload) end

return M
