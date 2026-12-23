local fibers = require 'fibers'
local mailbox = require 'fibers.mailbox'
local busmod = require 'bus'
local config_watch = require 'devicecode.support.config_watch'
local read_model = require 'services.ui.read_model'
local service = require 'services.ui.service'
local run_virtual_fibers = require 'tests.support.run_virtual_fibers'

local tests = {}

local function check_closed_source(source, closed_kind)
	run_virtual_fibers.run(function(scope)
		local bus = busmod.new()
		local conn = bus:connect()
		local cfg = assert(config_watch.open(conn, 'ui'))
		local model = read_model.new()
		local done_tx, done_rx = mailbox.new(4)
		local state = {
			cfg_watch = cfg,
			model = model,
			model_seen = model:version(),
			done_rx = done_rx,
			components = { read_model = { status = 'running' } },
			service_status = 'running',
			read_model_status = 'running',
		}
		scope:finally(function()
			cfg:close()
			model:terminate('test complete')
			done_tx:close('test complete')
			conn:disconnect()
		end)

		if source == 'config' then
			cfg.sub:unsubscribe()
		elseif source == 'model' then
			model:terminate('read model worker failed')
		else
			-- Injected session stores may provide a closable changed_op surface.
			state.sessions = { changed_op = function()
				return fibers.always(nil, nil, 'session store closed')
			end }
		end

		local sibling_ran = false
		assert(scope:spawn(function()
			sibling_ran = true
			assert(fibers.perform(done_tx:send_op({
				kind = 'ui_component_done',
				component = 'read_model',
				status = 'failed',
				primary = 'read model worker failed',
			})))
		end))

		local closed = fibers.perform(service._test.next_event_op(state))
		assert(closed.kind == closed_kind, 'expected initial source closure')
		service._test.reduce_event(state, closed)
		assert(not sibling_ran, 'closed source should complete before yielding')

		-- Only two receives are needed to expose the old spin: its second receive
		-- returns the same closed source before the sibling can report completion.
		local completed = fibers.perform(service._test.next_event_op(state))
		assert(completed.kind == 'ui_component_done', 'closed source starved component completion')
		assert(sibling_ran, 'coordinator must yield after retiring a closed source')
		local decision = service._test.reduce_event(state, completed)
		assert(decision.fail == 'read_model failed: read model worker failed', 'component failure policy must be preserved')
		assert(state.service_status == 'failed')
		assert(state.components.read_model.status == 'failed')
	end)
end

function tests.test_config_closure_does_not_starve_component_completion()
	check_closed_source('config', 'config_closed')
end

function tests.test_read_model_closure_does_not_starve_component_completion()
	check_closed_source('model', 'read_model_closed')
end

function tests.test_session_store_closure_does_not_starve_component_completion()
	check_closed_source('sessions', 'session_model_closed')
end

return tests
