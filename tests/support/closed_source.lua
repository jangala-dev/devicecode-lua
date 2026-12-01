-- Bound regressions where a coordinator keeps selecting a closed source. A fiber
-- timeout cannot interrupt that loop, so fail on its second close notification.
local M = {}

function M.guard(feed)
	local original = feed.recv_op
	local state = { closes = 0 }
	function feed:recv_op()
		return original(self):wrap(function (item, err)
			if item == nil then
				state.closes = state.closes + 1
				assert(state.closes == 1, 'closed source selected repeatedly')
			end
			return item, err
		end)
	end
	return state
end

function M.unsubscribe_on_subscribe(conn, matches)
	local original = conn.subscribe
	local state
	function conn:subscribe(topic, opts)
		local sub = original(self, topic, opts)
		if matches(topic) then
			assert(state == nil, 'expected only one matching subscription')
			state = M.guard(sub)
			sub:unsubscribe()
		end
		return sub
	end
	return function () return state end
end

return M
