local terminate = require 'services.http.transport.terminate'

local M = {}

local function eq(a, b, msg)
	if a ~= b then error((msg or 'assertion failed') .. ': expected ' .. tostring(b) .. ', got ' .. tostring(a), 2) end
end
local function ok(v, msg) if not v then error(msg or 'assertion failed', 2) end return v end

function M.test_terminate_stream_takes_and_closes_underlying_socket_before_graceful_methods()
	local socket_closed = false
	local stream_close_called = false
	local stream_shutdown_called = false
	local stream = {
		connection = {
			take_socket = function ()
				return { close = function () socket_closed = true; return true end }
			end,
		},
		close = function () stream_close_called = true; return true end,
		shutdown = function () stream_shutdown_called = true; return true end,
	}
	ok(terminate.terminate_stream(stream, 'drop'))
	eq(socket_closed, true)
	eq(stream_close_called, false)
	eq(stream_shutdown_called, false)
end

function M.test_terminate_stream_prefers_terminate_then_close_over_shutdown_when_socket_take_unavailable()
	local calls = {}
	local stream = {
		terminate = function (_, reason) calls[#calls + 1] = 'terminate:' .. tostring(reason); return true end,
		close = function () calls[#calls + 1] = 'close'; return true end,
		shutdown = function () calls[#calls + 1] = 'shutdown'; return true end,
	}
	ok(terminate.terminate_stream(stream, 'done'))
	eq(calls[1], 'terminate:done')
	eq(calls[2], nil)
end

function M.test_terminate_stream_falls_back_to_close_before_shutdown()
	local calls = {}
	local stream = {
		close = function () calls[#calls + 1] = 'close'; return true end,
		shutdown = function () calls[#calls + 1] = 'shutdown'; return true end,
	}
	ok(terminate.terminate_stream(stream, 'done'))
	eq(calls[1], 'close')
	eq(calls[2], nil)
end

function M.test_terminate_server_uses_immediate_termination()
	local closed
	ok(terminate.terminate_server({ close = function () closed = true; return true end }, 'down'))
	eq(closed, true)
end

function M.test_terminate_websocket_uses_abnormal_immediate_termination()
	local code, reason, timeout
	ok(terminate.terminate_websocket({ close = function (_, c, r, t) code, reason, timeout = c, r, t; return true end }, 'drop'))
	eq(code, 1006)
	eq(reason, 'drop')
	eq(timeout, 0)
end

function M.test_terminate_request_takes_and_closes_underlying_socket_when_present()
	local socket_closed = false
	local request = {
		connection = {
			take_socket = function () return { close = function () socket_closed = true; return true end } end,
		},
		cancel = function () error('cancel must not be used when socket take succeeds', 0) end,
		close = function () error('close must not be used when socket take succeeds', 0) end,
		shutdown = function () error('shutdown must not be used when socket take succeeds', 0) end,
	}
	ok(terminate.terminate_request(request, 'drop'))
	eq(socket_closed, true)
end

function M.test_terminate_request_prefers_terminate_when_available()
	local calls = {}
	ok(terminate.terminate_request({
		terminate = function (_, reason) calls[#calls + 1] = 'terminate:' .. tostring(reason); return true end,
		cancel = function () calls[#calls + 1] = 'cancel'; return true end,
	}, 'drop'))
	eq(calls[1], 'terminate:drop')
	eq(calls[2], nil)
end

function M.test_terminate_request_falls_back_to_cancel_before_graceful_methods()
	local calls = {}
	ok(terminate.terminate_request({
		cancel = function (_, reason) calls[#calls + 1] = 'cancel:' .. tostring(reason); return true end,
		close = function () calls[#calls + 1] = 'close'; return true end,
		shutdown = function () calls[#calls + 1] = 'shutdown'; return true end,
	}, 'drop'))
	eq(calls[1], 'cancel:drop')
	eq(calls[2], nil)
end

function M.test_server_stream_termination_preserves_connection_socket_during_close()
	local cqueues = require 'cqueues'
	local socket = require 'cqueues.socket'
	local h1 = require 'http.h1_connection'
	local left, right = assert(socket.pair())
	local conn = assert(h1.new(left, 'server', 1.1))
	local cq = cqueues.new()
	local finished = false
	cq:wrap(function () conn:close(); finished = true end)
	-- lua-http close checks conn.socket, then polls twice before closing it.
	-- Terminate the request during that window, as a Fibers finaliser can.
	assert(cq:step(0))
	assert(not finished)
	ok(terminate.terminate_stream({ connection = conn }, 'request finished'))
	eq(conn.socket, left, 'server cleanup retains its socket reference')
	eq(pcall(left.pollfd, left), true, 'pending operations retain a valid socket object')
	for _ = 1, 4 do
		local stepped, err = cq:step(0)
		assert(stepped, err)
		if finished then break end
	end
	eq(pcall(left.pollfd, left), false, 'the connection owner must close its socket')
	right:close()
	assert(finished, 'server connection close should complete after stream termination')
end

function M.test_server_stream_termination_wakes_inflight_connection_read_before_close()
	local cqueues = require 'cqueues'
	local socket = require 'cqueues.socket'
	local h1 = require 'http.h1_connection'
	local left, right = assert(socket.pair())
	local conn = assert(h1.new(left, 'server', 1.1))
	local cq = cqueues.new()
	local finished = false
	cq:wrap(function ()
		local stream, err = conn:get_next_incoming_stream(1)
		assert(stream == nil and err == nil, tostring(err))
		conn:close()
		finished = true
	end)
	assert(cq:step(0))
	assert(not finished)
	ok(terminate.terminate_stream({ connection = conn }, 'request finished'))
	local peer_chunk, peer_err = right:xread(1, 'n', 0)
	eq(peer_chunk, nil, 'termination must immediately end the peer transport')
	eq(peer_err, nil)
	eq(right:eof('r'), true)
	for _ = 1, 6 do
		local stepped, err = cq:step(0)
		assert(stepped, err)
		if finished then break end
	end
	right:close()
	assert(finished, 'connection reader and close should finish after stream termination')
end

function M.test_server_stream_without_socket_take_keeps_stream_level_shutdown()
	local socket_shutdown, stream_shutdown = false, false
	local stream = {
		connection = {
			type = 'server',
			socket = { shutdown = function () socket_shutdown = true; return true end },
		},
		shutdown = function () stream_shutdown = true; return true end,
	}
	ok(terminate.terminate_stream(stream, 'drop'))
	eq(socket_shutdown, false, 'HTTP/2 stream termination must not shut down sibling streams')
	eq(stream_shutdown, true)
end

return M
