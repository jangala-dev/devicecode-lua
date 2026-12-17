-- Observe Linux DSA. NET's OpenWrt provider is the sole configuration writer.
local fibers = require 'fibers'
local cjson = require 'cjson.safe'
local tablex = require 'shared.table'
local command = require 'services.hal.backends.wired.command'
local parse = require 'services.hal.backends.wired.dsa_observation'
local contract = require 'services.hal.backends.wired.contract'
local safe = require 'coxpcall'
local M = {}
local Provider = {}; Provider.__index = Provider
local GROUPS = { panel = true, vlan = true }

function M.new(config, opts)
	opts = opts or {}
	for key in pairs(config) do
		if key ~= 'provider' and key ~= 'bridge' and key ~= 'ports' and key ~= 'timeout_s'
			and key ~= 'vlan_filtering' then
			return nil, 'unsupported DSA config field:' .. tostring(key)
		end
	end
	if type(config.bridge) ~= 'string' or #config.bridge > 15 or not config.bridge:match('^[%w][%w_.%-]*$') then
		return nil, 'invalid DSA bridge'
	end
	if type(opts.provider_id) ~= 'string' or type(config.ports) ~= 'table' or #config.ports == 0 then
		return nil, 'DSA provider id and ports required'
	end
	local used = {}
	for _, port in ipairs(config.ports) do
		if type(port) ~= 'string' or #port > 15 or not port:match('^[%w][%w_.%-]*$')
			or port == 'eth0' or port == 'wwan' or used[port] then return nil, 'invalid DSA port' end
		used[port] = true
	end
	if config.vlan_filtering ~= nil and type(config.vlan_filtering) ~= 'boolean' then
		return nil, 'invalid DSA vlan_filtering'
	end
	local timeout = config.timeout_s or 3
	if type(timeout) ~= 'number' or timeout <= 0 or timeout > 30 then return nil, 'invalid DSA timeout' end
	return setmetatable({ id = opts.provider_id, bridge = config.bridge, ports = tablex.deep_copy(config.ports),
		opts = { timeout_s = timeout, run_command = opts.run_command },
		vlan_filtering = config.vlan_filtering ~= false,
		cache = { surfaces = {} }, errors = {}, closed = false,
	}, Provider)
end

function Provider:read(argv)
	return command.run(argv, self.opts)
end

local function group_error(self, group, err)
	self.errors[group] = err and tostring(err) or nil
end

local function surface(self, port)
	local s = self.cache.surfaces[port]
	if not s then
		s = { provider_surface_id = port, kind = port == 'eth1' and 'direct-nic' or 'switch-port',
			capabilities = { access = true, trunk = self.vlan_filtering and port ~= 'eth1', poe = false }, sampled_at = {} }
		self.cache.surfaces[port] = s
	end
	return s
end

function Provider:panel()
	local failures = {}
	for _, port in ipairs(self.ports) do
		local text, err = self:read({ 'ubus', 'call', 'network.device', 'status', assert(cjson.encode({ name = port })) })
		local row = text and cjson.decode(text)
		local s = surface(self, port)
		if type(row) ~= 'table' or row.present ~= true or type(row.carrier) ~= 'boolean' then
			s.link, s.availability = {}, { state = 'unavailable', reason = err or 'device_status_missing' }
			failures[#failures + 1] = port
		else
			local speed, duplex = tostring(row.speed or ''):match('^(%d+)([FH])$')
			s.link = { state = row.carrier == true and 'up' or 'down', speed_mbps = tonumber(speed),
				duplex = duplex == 'F' and 'full' or (duplex == 'H' and 'half' or nil),
				admin_enabled = row.up,
				auto_negotiation = row.autoneg, media = 'copper', flow_control = row['flow-control'] }
			s.availability = { state = 'available' }
		end
		s.sampled_at.link = fibers.now()
	end
	group_error(self, 'panel', #failures > 0 and table.concat(failures, ',') or nil)
end

function Provider:vlan()
	local ltext, lerr = self:read({ 'ip', '-j', '-d', 'link', 'show' })
	local links, plerr
	if ltext then links, plerr = parse.links(ltext) end
	local bridge = links and links[self.bridge]
	local data = bridge and bridge.linkinfo and bridge.linkinfo.info_data
	local expected_filtering = self.vlan_filtering and 1 or 0
	local mode_ok = data and data.vlan_filtering == expected_filtering
	local rows, err, perr
	if self.vlan_filtering then
		local text
		text, err = self:read({ 'bridge', '-j', 'vlan', 'show' })
		if text then rows, perr = parse.vlans(text) end
	end
	local failures = {}
	for _, port in ipairs(self.ports) do
		local s, attachment = surface(self, port), nil
		local link = links and links[port]
		if port == 'eth1' then
			if link and not link.master then attachment = { mode = 'none' } end
		elseif link and link.master == self.bridge and mode_ok then
			if not self.vlan_filtering then
				-- A plain bridge carries frames without a per-port VLAN contract.
				attachment = { mode = 'access', ingress_filter = false, accept_frame_type = 'all' }
			elseif rows and rows[port] then
				attachment = tablex.deep_copy(rows[port])
				attachment.ingress_filter = true
			end
		end
		s.attachment = attachment or {}
		if not attachment then failures[#failures + 1] = port end
		s.sampled_at.attachment = fibers.now()
	end
	local unavailable = self.vlan_filtering and 'switch_vlan_state_unavailable' or 'switch_bridge_state_unavailable'
	group_error(self, 'vlan', (#failures > 0 or not mode_ok)
		and (err or perr or lerr or plerr or unavailable) or nil)
end

function Provider:observe_groups_op(req)
	return fibers.run_scope_op(function()
		if self.closed then return { ok = false, err = 'provider_closed' } end
		local wanted = {}
		for _, group in ipairs((req or {}).groups or {}) do
			if not GROUPS[group] then return { ok = false, err = 'unknown DSA group:' .. tostring(group) } end
			wanted[group] = true
		end
		for _, group in ipairs({ 'panel', 'vlan' }) do
			if wanted[group] then
				local ran, err = safe.pcall(self[group], self)
				if not ran then
					group_error(self, group, err)
					for _, port in ipairs(self.ports) do
						local s = surface(self, port)
						s[group == 'panel' and 'link' or 'attachment'] = {}
						if group == 'panel' then s.availability = { state = 'unavailable', reason = tostring(err) } end
					end
				end
			end
		end
		local result = tablex.deep_copy(self.cache)
		result.ok, result.provider_id = true, self.id
		result.replace_fields = { surfaces = true }
		result.status = { available = true, state = next(self.errors) and 'degraded' or 'available',
			driver = 'openwrt_dsa', mode = 'read_only', sampled_at = fibers.now(), errors = tablex.deep_copy(self.errors) }
		return result
	end):wrap(function(status, _, result)
		if status == 'ok' then return result end
		return { ok = false, status = { available = false, state = 'unavailable', reason = tostring(result or status) } }
	end)
end

function Provider:snapshot_op(_req)
	return self:observe_groups_op({ groups = { 'panel', 'vlan' } })
end
function Provider:watch_op(req) return self:snapshot_op(req) end
function Provider:apply_attachments_op() return require('fibers.op').always(contract.read_only('apply_attachments')) end
function Provider:set_poe_op() return require('fibers.op').always(contract.read_only('set_poe')) end
function Provider:bounce_op() return require('fibers.op').always(contract.read_only('bounce')) end
function Provider:terminate() self.closed = true; return true end

return M
