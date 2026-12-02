-- services/gsm.lua
--
-- GSM service (new fibers):
--  - consumes HAL modem capabilities
--  - runs per-modem child scopes for autoconnect + metrics
--  - publishes derived observability metrics and canonical modem state
--
-- Topics consumed:
--   cfg/<name>                              service config (retained)
--   cap/modem/+/state                       HAL modem capability add/remove events
--
-- Topics produced:
--   svc/<name>/announce                     service lifecycle announce
--   svc/<name>/status                       service lifecycle status
--   obs/v1/gsm/metric/<key>                 per-modem observability metrics
--   obs/v1/gsm/event/<key>                  per-modem observability events
--   state/gsm/modem/<name>/connected        retained: true when APN connected, false otherwise
--   state/gsm/modem/<name>/wwan-iface       retained: kernel wwan interface name, false when unknown
--   state/gsm/uplink/<name>                 retained: canonical cellular uplink record for NET

local fibers = require "fibers"
local op = require "fibers.op"
local sleep = require "fibers.sleep"
local pulse = require "fibers.pulse"
local time = require "fibers.utils.time"

local perform = fibers.perform

local base = require 'devicecode.service_base'
local cap_sdk = require 'services.hal.sdk.cap'
local bus_cleanup = require 'devicecode.support.bus_cleanup'
local retained_domain = require 'devicecode.support.retained_domain'
local apns = require "services.gsm.apn"
local gsm_topics = require 'services.gsm.topics'
local apn_model = require 'services.gsm.apn_model'
local cellular_modes = require 'services.gsm.modes'
local mode_values = require 'services.hal.types.modem_modes'
local apn_store_control = require 'services.gsm.apn_store_control_store'
local apn_legacy_import = require 'services.gsm.apn_legacy_import'
local apn_cache_model = require 'services.gsm.apn_cache'
local apn_cache_store = require 'services.gsm.apn_cache_store'
local tablex = require 'shared.table'

local copy = tablex.deep_copy

local REQUEST_TIMEOUT = 10
local APN_IMPORT_READ_TIMEOUT = 5
local APN_IMPORT_MAX_RETRY_S = 16
local APN_IMPORT_GIVE_UP_S = 60
local DEFAULT_RETRY_TIMEOUT = 20
local DEFAULT_STARTUP_MODES_TIMEOUT = 60
local DEFAULT_METRICS_INTERVAL = 120
local DEFAULT_SIGNAL_FREQ = 5
---@alias GsmPdpType 'IP'|'IPV4V6'|'IPV6'
---@type GsmPdpType
local DEFAULT_PDP_TYPE = 'IP'
local MAX_PDP_INSPECTION_FAILURES = 2
local MAX_PDP_CORRECTIONS = 2
local MAX_PDP_RESTARTS = 2
---@type table<GsmPdpType, boolean>
local VALID_PDP_TYPES = { IP = true, IPV4V6 = true, IPV6 = true }
local APN_SETTLE_TIMEOUT = 3 -- seconds to wait for modem to enter 'connecting' after a failed attempt

local SCHEMA_STANDARD = "devicecode.config/gsm/1"
local MODEM_INFO_SCHEMA = 'devicecode.hal.modem.info/1'
local MODEM_SIGNAL_SCHEMA = 'devicecode.hal.modem.signal/1'

local SCOREMAP = {
	cdma1x = { rssi = { -110, -100, -86, -70, 1000000 } },
	evdo = { rssi = { -110, -100, -86, -70, 1000000 } },
	gsm = { rssi = { -110, -100, -86, -70, 1000000 } },
	umts = { rscp = { -124, -95, -85, -75, 1000000 } },
	lte = { rsrp = { -115, -105, -95, -85, 1000000 } },
	["5g"] = { rsrp = { -115, -105, -95, -85, 1000000 } },
}

local SIGNAL_COMPLETENESS_FIELDS = {
	rssi = true,
	rsrp = true,
	rscp = true,
	rsrq = true,
	snr = true,
}

local ACCESS_TECH_MAP = {
	{ tokens = { 'lte', '5gnr' }, tech = '5g' },
	{ tokens = { '5gnr' },        tech = '5g' },
	{ tokens = { '5g' },          tech = '5g' },
	{ tokens = { 'lte' },         tech = 'lte' },
	{ tokens = { 'umts' },        tech = 'umts' },
	{ tokens = { 'gsm' },         tech = 'gsm' },
	{ tokens = { 'evdo' },        tech = 'evdo' },
	{ tokens = { 'cdma1x' },      tech = 'cdma1x' },
}

local STATE_CONNECTED = 'connected'

-- Topic helpers (centralized so we can remap if needed)
---@param name string
---@return table
local function t_cfg(name)
	return { 'cfg', name }
end

---@param name string
---@param field string
---@return table
local function t_state_gsm_modem(name, field)
	return { 'state', 'gsm', 'modem', name, field }
end

local function t_state_gsm_uplink(name)
	return { 'state', 'gsm', 'uplink', name }
end


---@param cap CapabilityReference
---@param method string
---@param payload table?
---@param timeout number?
---@return any
---@return string
local function call_modem_rpc(cap, method, payload, timeout)
	local reply, err = perform(cap:call_control_op(method, payload or {}, {
		timeout = timeout or REQUEST_TIMEOUT,
	}))
	if not reply then
		return nil, err or "rpc failed"
	end
	if reply.ok ~= true then
		return nil, reply.reason or 'rpc failed'
	end
	return reply.reason, ""
end

---@param cap CapabilityReference
---@param field string
---@param timeout number?
---@param timescale number?
---@return any
---@return string
local function modem_get_field(cap, field, timeout, timescale)
	local opts, opts_err = cap_sdk.args.new.ModemGetOpts(field, timescale)
	if not opts then
		return nil, opts_err or "invalid modem get opts"
	end
	return call_modem_rpc(cap, 'get', opts, timeout)
end

---@param cap CapabilityReference
---@param freq number
---@return any
---@return string
local function modem_set_signal_freq(cap, freq)
	local opts, opts_err = cap_sdk.args.new.ModemSignalUpdateOpts(freq)
	if not opts then
		return false, opts_err or "invalid signal update opts"
	end
	return call_modem_rpc(cap, 'set_signal_update_freq', opts, REQUEST_TIMEOUT)
end

---@param cap CapabilityReference
---@return any
---@return string
local function modem_refresh_info(cap)
	return call_modem_rpc(cap, 'refresh_info', {}, REQUEST_TIMEOUT)
end

---@param tbl table?
---@return table
local function shallow_copy(tbl)
	local out = {}
	if tbl then
		for k, v in pairs(tbl) do out[k] = v end
	end
	return out
end

---@param cfg table
---@param defaults table
local function apply_defaults(cfg, defaults)
	for key, value in pairs(defaults) do
		if cfg[key] == nil then
			cfg[key] = copy(value)
		elseif key == 'cellular_modes' and type(value) == 'table' and type(cfg[key]) == 'table' then
			-- Mode fields inherit individually, but allowed generations are a set.
			for field, default in pairs(value) do
				if cfg[key][field] == nil then cfg[key][field] = copy(default) end
			end
		elseif type(value) == 'table' and type(cfg[key]) == 'table' then
			apply_defaults(cfg[key], value)
		end
	end
end

---@param value any
---@return boolean
local function is_plain_table(value)
	return type(value) == 'table' and getmetatable(value) == nil
end

---@param current_values table
---@param current_observed_at table
---@param snapshot any
---@return table? values
---@return table? observed_at
---@return string error
local function merge_info_snapshot(current_values, current_observed_at, snapshot)
	if not is_plain_table(snapshot) or snapshot.schema ~= MODEM_INFO_SCHEMA then
		return nil, nil, 'invalid modem info snapshot'
	end
	if not is_plain_table(snapshot.values) or not is_plain_table(snapshot.observed_at) then
		return nil, nil, 'invalid modem info snapshot values'
	end

	local values = copy(current_values)
	local observed_at = copy(current_observed_at)
	for field in pairs(snapshot.values) do
		if type(field) ~= 'string' or tonumber(snapshot.observed_at[field]) == nil then
			return nil, nil, 'modem info value is missing an observation time'
		end
	end
	for field, observed in pairs(snapshot.observed_at) do
		observed = tonumber(observed)
		if type(field) ~= 'string' or not observed then
			return nil, nil, 'invalid modem info observation time'
		end
		if observed >= (tonumber(observed_at[field]) or -math.huge) then
			values[field] = copy(snapshot.values[field])
			observed_at[field] = observed
		end
	end
	return values, observed_at, ''
end

---@param access_techs any
---@return table<string, boolean>
local function access_tech_set(access_techs)
	local techs = {}
	if type(access_techs) == 'string' then
		for token in string.gmatch(access_techs, "([^,]+)") do
			token = token:match('^%s*(.-)%s*$')
			techs[token] = true
		end
	elseif is_plain_table(access_techs) then
		for _, token in ipairs(access_techs) do
			if type(token) == 'string' then
				techs[token] = true
			end
		end
	end

	return techs
end

---@param access_techs any
---@return string
local function derive_access_tech(access_techs)
	local techs = access_tech_set(access_techs)
	for _, rule in ipairs(ACCESS_TECH_MAP) do
		local all_match = true
		for _, required_token in ipairs(rule.tokens) do
			if not techs[required_token] then
				all_match = false
				break
			end
		end
		if all_match then
			return rule.tech
		end
	end

	return ""
end

---@param access_techs any
---@param signals any
---@return table?
---@return string
local function select_canonical_signal(access_techs, signals)
	if not is_plain_table(signals) then return nil, "" end

	local active_access_techs = access_tech_set(access_techs)
	local best_signal, best_tech, best_count = nil, "", 0

	for signal_tech, values in pairs(signals) do
		local is_active = active_access_techs[signal_tech] == true
		if signal_tech == '5g' then
			is_active = active_access_techs['5g'] == true or active_access_techs['5gnr'] == true
		end

		if is_active and is_plain_table(values) then
			local count = 0
			for signal_name in pairs(SIGNAL_COMPLETENESS_FIELDS) do
				if values[signal_name] ~= nil then
					count = count + 1
				end
			end

			if count > 0 then
				-- pairs() order is undefined, so use the technology name only to
				-- make equal-completeness results stable without a preference list.
				local should_select = count > best_count
					or (count == best_count and (best_tech == "" or signal_tech < best_tech))
				if should_select then
					best_signal = values
					best_tech = signal_tech
					best_count = count
				end
			end
		end
	end

	return best_signal, best_tech
end

---@param access_tech string
---@return string
local function get_access_family(access_tech)
	local map = {
		cdma1x = '3G',
		evdo = '3G',
		gsm = '2G',
		umts = '3G',
		lte = '4G',
		['5g'] = '5G',
	}
	return map[access_tech] or ""
end

---@param access_tech string
---@param signal_type string
---@param signal number
---@return number
---@return string
local function get_signal_bars(access_tech, signal_type, signal)
	local tech_map = SCOREMAP[access_tech]
	if not tech_map then
		return 0, "invalid access tech"
	end

	local thresholds = tech_map[signal_type]
	if not thresholds then
		return 0, "invalid signal type"
	end

	for index, threshold in ipairs(thresholds) do
		if signal < threshold then
			return index, ""
		end
	end

	return 0, ""
end

---@param value any
---@return string?
local function normalize_optional_string(value)
	if type(value) ~= 'string' then return nil end
	if value == '' or value == '--' then return nil end
	return value
end

local function modem_state_implies_sim_present(modem_state)
	return modem_state == 'enabled'
		or modem_state == 'searching'
		or modem_state == 'registered'
		or modem_state == 'connecting'
		or modem_state == 'connected'
		or modem_state == 'disconnecting'
end

---@param sim_value any
---@param sim_lock any
---@param sim_lock_retries table?
---@param modem_state string?
---@return table
local function sim_payload_from_value(sim_value, sim_lock, sim_lock_retries, modem_state)
	local value_type = type(sim_value)
	local present
	local state
	local lock = nil
	local retries = nil

	if value_type == 'table' then
		present = sim_value.present
		state = normalize_optional_string(sim_value.state)
			or normalize_optional_string(sim_value.status)
			or normalize_optional_string(sim_value.sim_state)
		lock = normalize_optional_string(sim_value.lock or sim_value.sim_lock)
		retries = sim_value.lock_retries or sim_value.sim_lock_retries
	elseif sim_value == false or sim_value == '--' or sim_value == 'absent' then
		present = false
		state = 'absent'
	elseif sim_value == nil then
		present = nil
		state = 'unknown'
	elseif sim_value == true or sim_value == 'present' then
		present = true
		state = 'present'
	elseif type(sim_value) == 'string' and sim_value ~= '' then
		present = true
		state = sim_value
	else
		present = nil
		state = 'unknown'
	end

	if state == 'missing' or state == 'none' or state == 'not-present' then
		state = 'absent'
		present = false
	end

	if present ~= false and modem_state == 'locked' then
		state = 'locked'
		present = true
		lock = lock or normalize_optional_string(sim_lock)
		retries = retries or sim_lock_retries
	elseif present == nil and modem_state_implies_sim_present(modem_state) then
		state = 'present'
		present = true
	end

	if present == false then
		state = 'absent'
		lock = nil
		retries = nil
	elseif state == nil or state == '' then
		state = present == true and 'present' or 'unknown'
	end

	return {
		present = present,
		state = state or 'unknown',
		legacy_state = present == false and '--' or nil,
		lock = lock,
		lock_retries = lock and copy(retries) or nil,
	}
end

---@param sim_value any
---@return string
local function normalize_sim_presence(sim_value)
	local sim = sim_payload_from_value(sim_value, nil, nil, nil)
	return sim.present == false and '--' or (sim.present == true and 'present' or 'unknown')
end

---@param connected boolean
---@param modem_state string?
---@param sim_lock string?
---@param sim_state string?
---@return string
local function uplink_state_for_modem(connected, modem_state, _sim_lock, sim_state)
	if sim_state == '--' then return 'sim_absent' end
	if modem_state == 'locked' then return 'locked' end
	if connected == true then return 'connected' end
	if modem_state == 'registered' then return 'registered' end
	if modem_state == 'searching' then return 'searching' end
	return 'disconnected'
end

---@param sim_state any
---@param sim_lock string?
---@param sim_lock_retries table?
---@param modem_state string?
---@return table
local function build_sim_payload(sim_state, sim_lock, sim_lock_retries, modem_state)
	return sim_payload_from_value(sim_state, sim_lock, sim_lock_retries, modem_state)
end

---@param signal_tech string?
---@param rssi any
---@param rsrp any
---@param rscp any
---@return string
---@return number
---@return string
local function select_signal_for_bars(signal_tech, rssi, rsrp, rscp)
	if not signal_tech or signal_tech == "" then
		return "", 0, "signal tech unavailable"
	end

	if signal_tech == 'umts' and rscp ~= nil then
		local rscp_value = tonumber(rscp)
		if rscp_value then
			return signal_tech, rscp_value, "rscp"
		end
	end

	if (signal_tech == 'lte' or signal_tech == '5g') and rsrp ~= nil then
		local rsrp_value = tonumber(rsrp)
		if rsrp_value then
			return signal_tech, rsrp_value, "rsrp"
		end
	end

	if rssi ~= nil then
		local rssi_value = tonumber(rssi)
		if rssi_value then
			return signal_tech, rssi_value, "rssi"
		end
	end

	return signal_tech, 0, ""
end

---@class GsmModemConfig
---@field pdp_type GsmPdpType?
---@field enabled boolean?
---@field autoconnect boolean?
---@field signal_freq number?
---@field metrics_interval number?
---@field apn_rank_cutoff number?
---@field apn_cache boolean? Defaults to true; false disables lookup and learning for this modem.
---@field roaming_allow boolean?
---@field name string?
---@field id_field 'imei'|'device'|nil
---@field imei string|number|nil
---@field device string?
---@field init_search_band '2g'|'3g'|'4g'|'5g'|false|nil
---@field cellular_modes { preferred: string, allowed: string[], startup_timeout_s: number? }?

---@class GsmConfig
---@field schema string?
---@field modems { default: GsmModemConfig, known: GsmModemConfig[]? }?
---@field apn_store { kind: string?, id: string?, store_id: string?, key: string? }?

---@param cfg table<string, any>?
---@return GsmConfig config Empty on validation failure; schema is removed on success.
---@return string error
local function normalize_config(cfg)
	if not is_plain_table(cfg) then
		return {}, "config must be a table"
	end
	---@cast cfg table
	if cfg.schema ~= SCHEMA_STANDARD then
		return {}, "config schema must be " .. SCHEMA_STANDARD
	end
	local modems_cfg = rawget(cfg, 'modems')
	if not is_plain_table(modems_cfg) then
		return {}, "config.modems must be a table"
	end
	local modems_default = rawget(modems_cfg, 'default')
	if not is_plain_table(modems_default) then
		return {}, "config.modems.default must be a table"
	end
	local modems_known = rawget(modems_cfg, 'known')
	if modems_known ~= nil and type(modems_known) ~= 'table' then
		return {}, "config.modems.known must be a list"
	end
	---@param modem_cfg table<string, any>
	---@param path string
	---@return string error
	local function validate_modem_config(modem_cfg, path)
		local apn_cache = rawget(modem_cfg, 'apn_cache')
		if apn_cache ~= nil and type(apn_cache) ~= 'boolean' then
			return path .. ".apn_cache must be a boolean"
		end
		local pdp_type = rawget(modem_cfg, 'pdp_type')
		if pdp_type ~= nil and (type(pdp_type) ~= 'string' or not VALID_PDP_TYPES[pdp_type]) then
			return path .. ".pdp_type must be IP, IPV4V6 or IPV6"
		end
		local band = rawget(modem_cfg, 'init_search_band')
		if band ~= nil and band ~= false and band ~= '2g' and band ~= '3g' and band ~= '4g' and band ~= '5g' then
			return path .. '.init_search_band must be 2g, 3g, 4g, 5g or false'
		end
		return ""
	end
	local pdp_err = validate_modem_config(modems_default, 'config.modems.default')
	if pdp_err ~= "" then return {}, pdp_err end
	for index, entry in ipairs(modems_known or {}) do
		if is_plain_table(entry) then
			pdp_err = validate_modem_config(entry, 'config.modems.known[' .. index .. ']')
			if pdp_err ~= "" then return {}, pdp_err end
		end
	end
	local apn_store = rawget(cfg, 'apn_store')
	if apn_store ~= nil and not is_plain_table(apn_store) then
		return {}, "config.apn_store must be a table"
	end
	local out = shallow_copy(cfg)
	out.schema = nil
	return out, ""
end

---@param cfg GsmConfig
---@param imei string|number
---@param device string
---@return GsmModemConfig config
---@return string name
---@return string error
local function get_modem_config(cfg, imei, device)
	local modem_base = copy(cfg.modems and cfg.modems.default or {})
	if modem_base.pdp_type == nil then modem_base.pdp_type = DEFAULT_PDP_TYPE end
	local known = cfg.modems and cfg.modems.known
	if type(known) == 'table' then
		for _, entry in ipairs(known) do
			if is_plain_table(entry) then
				local id_field = entry.id_field or 'imei'
				if (id_field == 'device' and device ~= "" and entry.device == device)
					or (id_field ~= 'device' and (entry.imei == imei))
				then
					local merged = copy(entry)
					apply_defaults(merged, modem_base)
					return merged, (merged.name or ""), ""
				end
			end
		end
	end

	return modem_base, "", ""
end

--- Waits for a modem connection attempt to settle.
--- Phase 1: waits for the modem to enter 'connecting'. If the modem never enters
--- 'connecting' within APN_SETTLE_TIMEOUT seconds (ModemManager rejected the command
--- immediately), we consider it settled and return. Phase 2: once connecting, waits
--- until the modem leaves 'connecting' or the settle deadline expires.
--- Expects that the caller has already drained the retained current-state message from
--- the subscription so only live transitions are seen here.
---@param name string
---@param state_sub Subscription
---@param log_fn fun(level: string, payload: table<string, string>)?
---@return boolean ok
---@return string error
---@return ModemState? settled_state
local function wait_for_connection(name, state_sub, log_fn)
	log_fn = log_fn or function(_, _) end

	-- Phase 1: wait for 'connecting', or give up after APN_SETTLE_TIMEOUT seconds.
	local phase_one_deadline = time.monotonic() + APN_SETTLE_TIMEOUT
	while true do
		local which, msg = perform(op.named_choice({
			state  = state_sub:recv_op(),
			settle = sleep.sleep_op(math.max(0, phase_one_deadline - time.monotonic())),
		}))

		if which == 'settle' then
			-- Modem never entered 'connecting'; ModemManager likely rejected the command
			-- immediately (e.g. modem busy, wrong state). Treat as settled.
			log_fn('debug', { what = 'connection_settled', modem = name })
			return true, ""
		end

		if not msg then
			return false, "state subscription interrupted"
		end

		local state = msg.payload and msg.payload.to
		log_fn('debug', { what = 'connection_progress', modem = name, modem_state = tostring(state) })

		if state == STATE_CONNECTED then return true, "", state end
		if state == 'connecting' then
			break
		end
		-- Any other state (e.g. a transient non-connecting event): keep waiting.
	end

	-- Phase 2: modem entered 'connecting'; wait until it leaves.
	local phase_two_deadline = time.monotonic() + APN_SETTLE_TIMEOUT
	while true do
		local which, msg = perform(op.named_choice({
			state = state_sub:recv_op(),
			settle = sleep.sleep_op(math.max(0, phase_two_deadline - time.monotonic())),
		}))
		if which == 'settle' then
			log_fn('warn', { what = 'connection_settle_timeout', modem = name })
			-- This deadline bounds the wait, not the bearer attempt. Keep its
			-- unresolved state so callers cannot evict or try another APN yet.
			return true, "", 'connecting'
		end
		if not msg then
			return false, "state subscription interrupted"
		end
		local state = msg.payload and msg.payload.to
		log_fn('debug', { what = 'connection_progress', modem = name, modem_state = tostring(state) })
		if state and state ~= 'connecting' then
			return true, "", state
		end
	end
end

---@class GsmModem
---@field conn Connection
---@field cap CapabilityReference
---@field id string|number
---@field name string
---@field cfg GsmModemConfig
---@field device string
---@field scope Scope?
---@field config_pulse Pulse
---@field svc ServiceBase
---@field current_state ModemState?
---@field pdp_restart_needed boolean?
---@field pdp_restart_waiting boolean?
---@field _pdp_restart_wait_owner table?
---@field inspection_enable_proceeded boolean

local function id_suffix(id)
	id = tostring(id or '')
	if #id <= 4 then return id end
	return '…' .. id:sub(-4)
end

local function modem_label(self)
	local role = tostring(self.name or self.id or 'modem')
	local suffix = id_suffix(self.id)
	if suffix ~= '' and suffix ~= role then return role .. ' ' .. suffix end
	return role
end

local function log_modem_lifecycle(modem, what)
	local suffix = tostring(modem.id):sub(-4)
	local port = tostring(modem.device or ''):match('[^/]+$') or 'unknown'
	modem.svc:info(what, {
		summary = ('imei_suffix=%s device=%s'):format(suffix, port),
		imei_suffix = suffix,
		device = port,
		modem = modem.name,
	})
end

local function normalised_sim_string(v)
	if v == nil then return nil end
	local n = normalize_sim_presence(v)
	if n == nil then return tostring(v) end
	return tostring(n)
end

local function log_modem_detected(modem, fields)
	if not modem or not modem.svc then return end
	fields = fields or {}
	local key = table.concat({
		tostring(modem.name or ''),
		tostring(modem.id or ''),
		tostring(modem.device or ''),
		tostring(fields.firmware or ''),
		tostring(fields.sim or ''),
		tostring(fields.ifname or modem.wwan_iface or ''),
	}, '|')
	if modem._last_inventory_key == key then return end
	modem._last_inventory_key = key
	local parts = { tostring(modem.name or 'modem'), id_suffix(modem.id), 'detected' }
	if fields.firmware then parts[#parts + 1] = 'fw=' .. tostring(fields.firmware) end
	if fields.sim ~= nil then parts[#parts + 1] = 'sim=' .. tostring(fields.sim) end
	if fields.ifname or modem.wwan_iface then parts[#parts + 1] = 'ifname=' .. tostring(fields.ifname or modem.wwan_iface) end
	if modem.device and modem.device ~= '' then parts[#parts + 1] = 'device=' .. tostring(modem.device):match('[^/]+$') end
	modem.svc:info('modem_detected', {
		summary = table.concat(parts, ' '),
		modem = modem.name,
		modem_id = tostring(modem.id),
		device = modem.device,
		firmware = fields.firmware,
		sim = fields.sim,
		ifname = fields.ifname or modem.wwan_iface,
	})
end


local function modem_summary_state(modem)
	if not modem then return 'missing' end
	if modem.current_state then return tostring(modem.current_state) end
	if modem.connected then return 'connected' end
	return 'detected'
end

local function expected_role_count(svc)
	local roles = svc and svc._gsm_expected_roles or nil
	if type(roles) ~= 'table' then return 0 end
	local n = 0
	for _ in pairs(roles) do n = n + 1 end
	return n
end

local function derive_expected_roles(cfg)
	local roles = {}
	local known = cfg and cfg.modems and cfg.modems.known
	if type(known) == 'table' then
		for i, entry in ipairs(known) do
			if is_plain_table(entry) then
				roles[tostring(entry.name or ('modem' .. tostring(i)))] = true
			end
		end
	end
	return roles
end

local function log_gsm_summary(svc, modems, reason)
	if not svc then return end
	local parts = {}
	local roles = {}
	for _, modem in pairs(modems or {}) do roles[#roles + 1] = tostring(modem.name or modem.id or 'modem') end
	table.sort(roles)
	local expected_n = expected_role_count(svc)
	if expected_n > 0 and #roles < expected_n then return end
	for _, role in ipairs(roles) do
		for _, modem in pairs(modems or {}) do
			if tostring(modem.name or modem.id or 'modem') == role then
				local piece = role .. '=' .. modem_summary_state(modem)
				if modem.wwan_iface then piece = piece .. '(' .. tostring(modem.wwan_iface) .. ')' end
				parts[#parts + 1] = piece
			end
		end
	end
	if #parts == 0 then parts[#parts + 1] = 'modems=none' end
	local summary = 'gsm summary ' .. table.concat(parts, ' ')
	local tnow = fibers.now()
	if svc._gsm_summary_key == summary and (tnow - (svc._gsm_summary_at or 0)) < 600 then return end
	svc._gsm_summary_key = summary
	svc._gsm_summary_at = tnow
	svc:info('gsm_summary', { summary = summary, reason = reason })
end

local GsmModem = {}
GsmModem.__index = GsmModem

---@param cap CapabilityReference
---@param svc ServiceBase
---@return GsmModem
function GsmModem.new(cap, svc)
	local self = setmetatable({}, GsmModem)
	self.cap = cap
	self.conn = cap.conn
	self.id = cap.id
	self.name = tostring(cap.id)
	self.cfg = {}
	self.device = ""
	self.connected = false
	self.wwan_iface = nil
	self.modem_state = nil
	self.sim_state = nil
	self.sim_lock = nil
	self.sim_lock_retries = nil
	self.last_access = nil
	self.last_signal = nil
	self.info_values = {}
	self.info_observed_at = {}
	self.current_state = nil
	self.uplink_generation = 0
	self.scope = nil
	self.config_pulse = pulse.new()
	self.svc = svc
	self.pdp_operation_active = false
	self.pdp_pending_iccid = nil
	self.inspection_enable_proceeded = false
	self.domain = retained_domain.new(self.conn, { prefix = { 'state', 'gsm' } })
	return self
end

local function new_pdp_scope()
	return { inspection_failures = 0, inspection_exhausted = false,
		cids = {}, active_episode = nil, next_episode = 0, history = {} }
end

local function pdp_cid_record(scope_state, cid)
	local key = tostring(cid)
	local record = scope_state.cids[key]
	if not record then
		record = { corrections = 0, exhausted = false, blocked = false }
		scope_state.cids[key] = record
	end
	return record
end

local function pdp_episode_unreset_cids(episode)
	if episode.unreset_cids == nil then
		episode.unreset_cids = {}
		-- Compatibility for an episode created before this field existed, and for
		-- deliberately constructed test state: pending means its corrections have
		-- not yet been covered by a successful reset.
		if episode.state == 'pending' then
			for cid in pairs(episode.cids or {}) do episode.unreset_cids[cid] = true end
		end
	end
	return episode.unreset_cids
end

local function pdp_episode_has_unreset_cids(episode)
	return next(pdp_episode_unreset_cids(episode)) ~= nil
end

local function pdp_episode_clear_reset_cids(episode, covered)
	local unreset = pdp_episode_unreset_cids(episode)
	for cid in pairs(covered or {}) do unreset[cid] = nil end
end

local function merge_pdp_scopes(target, source)
	if target == source then return target end
	target.inspection_failures = math.min(MAX_PDP_INSPECTION_FAILURES,
		math.max(target.inspection_failures or 0, source.inspection_failures or 0))
	target.inspection_exhausted = target.inspection_exhausted or source.inspection_exhausted
		or target.inspection_failures >= MAX_PDP_INSPECTION_FAILURES
	target.next_episode = math.max(target.next_episode or 0, source.next_episode or 0)
	for cid, incoming in pairs(source.cids or {}) do
		local current = target.cids[cid]
		if not current then
			target.cids[cid] = incoming
		else
			current.corrections = math.max(current.corrections or 0, incoming.corrections or 0)
			current.exhausted = current.exhausted or incoming.exhausted
			current.blocked = current.blocked or incoming.blocked
			current.inflight = current.inflight or incoming.inflight
		end
	end
	if source.active_episode then
		if not target.active_episode then
			target.active_episode = source.active_episode
		else
			local episode = target.active_episode
			local incoming = source.active_episode
			episode.restart_count = math.max(episode.restart_count or 0, incoming.restart_count or 0)
			for cid in pairs(incoming.cids or {}) do episode.cids[cid] = true end
			local unreset = pdp_episode_unreset_cids(episode)
			for cid in pairs(pdp_episode_unreset_cids(incoming)) do unreset[cid] = true end
			episode.pending_fail_open = episode.pending_fail_open or incoming.pending_fail_open
			episode.restart_inflight = episode.restart_inflight or incoming.restart_inflight
			if next(unreset) then
				-- A definition changed after the other episode's reset still needs a
				-- reset, even if that older episode is awaiting reinspection.
				episode.state = 'pending'
			elseif episode.state == 'awaiting_reinspection'
				or incoming.state == 'awaiting_reinspection' then
				episode.state = 'awaiting_reinspection'
			elseif episode.state == 'awaiting_transition'
				or incoming.state == 'awaiting_transition' then
				episode.state = 'awaiting_transition'
			end
		end
	end
	for _, episode in ipairs(source.history or {}) do target.history[#target.history + 1] = episode end
	return target
end

function GsmModem:_pdp_ledger()
	local ledger = self.svc.pdp_enforcement
	if not ledger then
		ledger = { owners = {}, modems = {} }
		self.svc.pdp_enforcement = ledger
	end
	return ledger
end

function GsmModem:_pdp_owner_active(generation)
	local owner = self:_pdp_ledger().owners[tostring(self.id)]
	return owner ~= nil and owner.owner == self and owner.generation == (generation or self.pdp_owner_generation)
end

local function ensure_pdp_episode(scope_state)
	if not scope_state.active_episode then
		scope_state.next_episode = (scope_state.next_episode or 0) + 1
		scope_state.active_episode = {
			id = scope_state.next_episode, cids = {}, unreset_cids = {},
			restart_count = 0, state = 'pending',
		}
	end
	return scope_state.active_episode
end

function GsmModem:_reconcile_pdp_reservations(modem_state)
	local function reconcile_scope(scope_state)
		for cid, record in pairs(scope_state.cids or {}) do
			local inflight = record.inflight
			if inflight then
				if inflight.stage == 'rpc_started' then
					local episode = ensure_pdp_episode(scope_state)
					episode.cids[cid] = true
					pdp_episode_unreset_cids(episode)[cid] = true
					record.last_result = { outcome = 'uncertain', dispatched = true,
						err = 'owner_replaced_after_correction_started' }
				else
					record.last_result = { outcome = 'rejected', dispatched = false,
						err = 'owner_replaced_before_correction_started' }
				end
				record.inflight = nil
			end
		end
		local episode = scope_state.active_episode
		if episode then
			local inflight = episode.restart_inflight
			-- A replacement while the reset RPC is running, or while its caller is
			-- waiting for a state transition, is itself evidence that the reset took
			-- effect.  The replacement must inspect the resulting context before it
			-- can justify another correction or reset.
			if inflight and inflight.stage == 'rpc_started' then
				pdp_episode_clear_reset_cids(episode, inflight.covered_cids)
			end
			if (inflight and inflight.stage == 'rpc_started')
				or episode.state == 'awaiting_transition' then
				episode.state = pdp_episode_has_unreset_cids(episode)
					and 'pending' or 'awaiting_reinspection'
			end
			episode.restart_inflight = nil
		end
	end
	for _, type_state in pairs(modem_state.types or {}) do
		if type_state.fallback and not type_state.fallback.tombstone then reconcile_scope(type_state.fallback) end
		for _, scope_state in pairs(type_state.iccids or {}) do reconcile_scope(scope_state) end
	end
end

function GsmModem:_claim_pdp_owner()
	if self:_pdp_owner_active() then return self.pdp_owner_generation end
	if self.pdp_owner_generation then return self.pdp_owner_generation end
	local ledger = self:_pdp_ledger()
	local modem_id = tostring(self.id)
	local modem_state = ledger.modems[modem_id]
	if not modem_state then
		modem_state = { types = {} }
		ledger.modems[modem_id] = modem_state
	end
	local previous = ledger.owners[modem_id]
	local generation = (previous and previous.generation or 0) + 1
	ledger.owners[modem_id] = { owner = self, generation = generation }
	self.pdp_owner_generation = generation
	self:_reconcile_pdp_reservations(modem_state)
	return generation
end

function GsmModem:_replace_pdp_owner()
	local ledger = self:_pdp_ledger()
	local modem_id = tostring(self.id)
	local modem_state = ledger.modems[modem_id] or { types = {} }
	ledger.modems[modem_id] = modem_state
	local previous = ledger.owners[modem_id]
	local generation = (previous and previous.generation or self.pdp_owner_generation or 0) + 1
	ledger.owners[modem_id] = { owner = self, generation = generation }
	self.pdp_owner_generation = generation
	self.pdp_operation_active = false
	self:_reconcile_pdp_reservations(modem_state)
	return generation
end

function GsmModem:_queue_pdp_iccid(iccid)
	if type(iccid) ~= 'string' or iccid == '' then return end
	if self.pdp_operation_active then
		self.pdp_pending_iccid = iccid
	else
		self.pdp_iccid = iccid
		self:_pdp_scope(self.cfg.pdp_type or DEFAULT_PDP_TYPE)
	end
end

function GsmModem:_pdp_scope(pdp_type)
	local ledger = self:_pdp_ledger()
	local modem_id = tostring(self.id)
	local modem_state = ledger.modems[modem_id]
	if not modem_state then
		modem_state = { types = {} }
		ledger.modems[modem_id] = modem_state
	end
	local type_state = modem_state.types[pdp_type]
	if not type_state then
		type_state = { iccids = {} }
		modem_state.types[pdp_type] = type_state
	end
	local iccid = self.pdp_iccid
	if type(iccid) == 'string' and iccid ~= '' then
		local scope_state = type_state.iccids[iccid]
		if not scope_state then scope_state = new_pdp_scope() end
		if type_state.fallback and not type_state.fallback.tombstone then
			scope_state = merge_pdp_scopes(scope_state, type_state.fallback)
			type_state.fallback = { tombstone = true, target = iccid }
		end
		type_state.iccids[iccid] = scope_state
		return scope_state
	end
	if type_state.fallback and type_state.fallback.tombstone then
		return type_state.iccids[type_state.fallback.target]
	end
	if not type_state.fallback then type_state.fallback = new_pdp_scope() end
	return type_state.fallback
end

function GsmModem:_begin_pdp_operation(pdp_type)
	local generation
	if self.pdp_operation_active and self:_pdp_owner_active() then
		generation = self:_replace_pdp_owner()
	else
		generation = self:_claim_pdp_owner()
	end
	if not self:_pdp_owner_active(generation) then return nil, generation end
	local observed_iccid = self.info_values and self.info_values.iccid
	if type(observed_iccid) == 'string' and observed_iccid ~= '' then self.pdp_iccid = observed_iccid end
	if self.pdp_pending_iccid then
		self.pdp_iccid = self.pdp_pending_iccid
		self.pdp_pending_iccid = nil
	end
	self.pdp_operation_active = true
	return self:_pdp_scope(pdp_type), generation
end

function GsmModem:_finish_pdp_operation(generation, pdp_type)
	if not self:_pdp_owner_active(generation) then return end
	self.pdp_operation_active = false
	if self.pdp_pending_iccid then
		self.pdp_iccid = self.pdp_pending_iccid
		self.pdp_pending_iccid = nil
		-- Scope lookup performs the atomic fallback merge without yielding.
		self:_pdp_scope(pdp_type)
	end
end

---@return nil
function GsmModem:_signal_config_change()
	self.config_pulse:signal()
end

---@param cfg GsmModemConfig
---@param name string?
---@return nil
function GsmModem:apply_config(cfg, name)
	self.pending_apn_success = nil
	self.cfg = cfg or {}
	if name and name ~= "" then
		self.name = name
	end
	self:_signal_config_change()
end

---@param key string
---@param value any
---@return nil
function GsmModem:_emit_metric(key, value)
	if value == nil then
		return
	end
	local ns_name
	if self.name == "primary" then
		ns_name = "1"
	elseif self.name == "secondary" then
		ns_name = "2"
	else
		return
	end
	self.svc:obs_metric(key, {
		value = value,
		namespace = { 'modem', ns_name, key },
	})
end

---@param key string
---@param value any
---@return nil
function GsmModem:_emit_event(key, value)
	if value == nil then
		return
	end
	self.svc:obs_event(key, { modem = self.name, value = value })
end

---@param field string
---@param value any
---@param observed_at number?
function GsmModem:_observe_info_field(field, value, observed_at)
	self.info_values = self.info_values or {}
	self.info_observed_at = self.info_observed_at or {}
	observed_at = observed_at or fibers.now()
	if observed_at < (self.info_observed_at[field] or -math.huge) then return end
	self.info_values[field] = copy(value)
	self.info_observed_at[field] = observed_at
end

function GsmModem:_sync_sim_fields()
	local info = self.info_values or {}
	self.sim_state = normalize_sim_presence(info.sim)
	self.sim_lock = normalize_optional_string(info.sim_lock)
	self.sim_lock_retries = info.sim_lock_retries and copy(info.sim_lock_retries) or nil
	self.modem_state = normalize_optional_string(info.modem_state)
end

function GsmModem:_accept_card_state(state, observed_at)
	if state == 'disabled' or state == 'failed' or state == 'locked' then
		self.apn_identity_generation = (self.apn_identity_generation or 0) + 1
		self.pending_apn_success = nil
	end
	observed_at = observed_at or fibers.now()
	self:_observe_info_field('modem_state', normalize_optional_string(state), observed_at)
	-- Lock details from an earlier state must not survive a lifecycle change.
	self:_observe_info_field('sim_lock', nil, observed_at)
	self:_observe_info_field('sim_lock_retries', nil, observed_at)
	self:_sync_sim_fields()
end

function GsmModem:_accept_sim_state(value, observed_at)
	self.apn_identity_generation = (self.apn_identity_generation or 0) + 1
	self.pending_apn_success = nil
	observed_at = observed_at or fibers.now()
	local sim = sim_payload_from_value(value, self.sim_lock, self.sim_lock_retries, self.modem_state)
	local presence = sim.present == false and 'absent' or (sim.present == true and 'present' or nil)
	self:_observe_info_field('sim', presence, observed_at)
	if sim.present == false then
		self:_observe_info_field('sim_lock', nil, observed_at)
		self:_observe_info_field('sim_lock_retries', nil, observed_at)
	end
	self:_sync_sim_fields()
end

---@param timescale number?
function GsmModem:_refresh_sim_lock_fields(timescale)
	local observed_at = fibers.now()
	local modem_state, state_err = modem_get_field(self.cap, 'modem_state', REQUEST_TIMEOUT, timescale)
	if state_err == "" then
		self:_observe_info_field('modem_state', normalize_optional_string(modem_state), observed_at)
	end
	self:_sync_sim_fields()

	if self.modem_state ~= 'locked' then
		return
	end

	local sim_lock, lock_err = modem_get_field(self.cap, 'sim_lock', REQUEST_TIMEOUT)
	if lock_err == "" then
		self:_observe_info_field('sim_lock', normalize_optional_string(sim_lock), observed_at)
	end

	local retries, retries_err = modem_get_field(self.cap, 'sim_lock_retries', REQUEST_TIMEOUT)
	if retries_err == "" then
		self:_observe_info_field('sim_lock_retries', retries, observed_at)
	end
	self:_sync_sim_fields()
end

---@return nil
function GsmModem:_publish_modem_fields()
	local state = uplink_state_for_modem(self.connected == true, self.modem_state, self.sim_lock, self.sim_state)
	self.domain:retain({ 'modem', self.name, 'state' }, state)
	self.domain:retain({ 'modem', self.name, 'sim-state' }, build_sim_payload(
		self.sim_state,
		self.sim_lock,
		self.sim_lock_retries,
		self.modem_state
	))
end

---@return nil

---@param connected boolean?
---@param iface string?
---@return nil
function GsmModem:_publish_uplink_state(connected, iface)
	-- Transitional GSM domain model boundary. HAL owns raw modem facts and
	-- cache policy. GSM owns cellular semantics: SIM absent/locked/present,
	-- registration, connection, operator validity and APN readiness. UI and NET
	-- consume state/gsm/uplink/* rather than HAL fields or obs metrics.
	if connected ~= nil then self.connected = connected == true end
	if type(iface) == 'string' and iface ~= '' then self.wwan_iface = iface end
	self.uplink_generation = (self.uplink_generation or 0) + 1

	local ifname = self.wwan_iface
	local sim = build_sim_payload(self.sim_state, self.sim_lock, self.sim_lock_retries, self.modem_state)
	local state = uplink_state_for_modem(self.connected == true, self.modem_state, self.sim_lock, self.sim_state)
	local access = {}
	local signal_payload = nil
	local modem_payload = {
		state = self.modem_state,
		id = tostring(self.id),
		role = self.name,
		device = self.device,
	}
	local info = self.info_values or {}
	local firmware = normalize_optional_string(info.firmware)
	if firmware then modem_payload.firmware = firmware end

	if sim.present == true and state ~= 'locked' and state ~= 'sim_absent' then
		local access_techs = info.access_techs
		local access_tech = derive_access_tech(access_techs)
		if access_tech ~= '' then
			access.tech = access_tech
			access.family = get_access_family(access_tech)
		end

		local operator = normalize_optional_string(info.operator)
		if operator then
			access.operator = operator
			self.domain:retain({ 'modem', self.name, 'operator' }, operator)
		else
			self.domain:unretain({ 'modem', self.name, 'operator' })
		end

		local band = normalize_optional_string(info.active_band_class)
		if band then access.band = band end

		local canonical_signal, signal_tech = select_canonical_signal(access_techs, info.signal)
		if canonical_signal then
			signal_payload = shallow_copy(canonical_signal)
			access.signal_tech = signal_tech
			self.domain:retain({ 'modem', self.name, 'signal' }, signal_payload)
		else
			self.domain:unretain({ 'modem', self.name, 'signal' })
		end
	else
		self.domain:unretain({ 'modem', self.name, 'operator' })
		self.domain:unretain({ 'modem', self.name, 'signal' })
	end

	local payload = {
		schema = 'devicecode.gsm.uplink/1',
		id = self.name,
		role = self.name,
		state = state,
		connected = self.connected == true,
		available = self.connected == true and type(ifname) == 'string' and ifname ~= '',
		generation = self.uplink_generation,
		linux = { ifname = ifname },
		modem = modem_payload,
		sim = sim,
		access = access,
		signal = signal_payload,
		at = self.svc and self.svc.wall and self.svc:wall() or nil,
	}
	self:_publish_modem_fields()
	if type(ifname) == 'string' and ifname ~= '' then
		self.domain:retain({ 'modem', self.name, 'wwan-iface' }, ifname)
	else
		self.domain:unretain({ 'modem', self.name, 'wwan-iface' })
	end
	self.domain:retain({ 'uplink', self.name }, payload)
end

---@param snapshot any
---@return boolean
---@return string
function GsmModem:_accept_info_snapshot(snapshot)
	local values, observed_at, err = merge_info_snapshot(
		self.info_values,
		self.info_observed_at,
		snapshot
	)
	if not values then return false, err end

	local previous_iccid = self.info_values and self.info_values.iccid
	if previous_iccid and previous_iccid ~= values.iccid then
		self.apn_identity_generation = (self.apn_identity_generation or 0) + 1
		self.pending_apn_success = nil
	end
	self.info_values = values
	self.info_observed_at = observed_at
	self:_queue_pdp_iccid(values.iccid)

	local info = self.info_values
	self.device = normalize_optional_string(info.device) or ''
	self:_sync_sim_fields()

	local interface = info.net_ports and info.net_ports[1]
	self.wwan_iface = interface
	if interface then
		self.domain:retain({ 'modem', self.name, 'wwan-iface' }, interface)
	else
		self.domain:unretain({ 'modem', self.name, 'wwan-iface' })
	end
	self:_publish_uplink_state(nil, interface)
	return true, ''
end

---@param event any
---@return boolean
---@return string
function GsmModem:_accept_signal_event(event)
	if not is_plain_table(event) or event.schema ~= MODEM_SIGNAL_SCHEMA then
		return false, 'invalid modem signal event'
	end
	if not is_plain_table(event.access_techs) or not is_plain_table(event.signal) then
		return false, 'invalid modem signal event values'
	end

	self.info_values = self.info_values or {}
	self.info_observed_at = self.info_observed_at or {}
	local observed_at = tonumber(event.observed_at) or fibers.now()
	local latest_observed_at = math.max(
		tonumber(self.info_observed_at.access_techs) or -math.huge,
		tonumber(self.info_observed_at.signal) or -math.huge
	)
	if observed_at < latest_observed_at then
		return false, 'stale modem signal event'
	end
	self.info_values.access_techs = copy(event.access_techs)
	self.info_values.signal = copy(event.signal)
	self.info_observed_at.access_techs = observed_at
	self.info_observed_at.signal = observed_at
	self:_publish_uplink_state(nil, self.wwan_iface)
	return true, ''
end

function GsmModem:_emit_metrics_once()
	-- Derived metrics only; HAL remains the source of truth.
	local info = self.info_values or {}
	local inventory = {}
	local access_techs = info.access_techs
	local access_tech = derive_access_tech(access_techs)
	if access_tech ~= '' then
		inventory.access_tech = access_tech
		self:_emit_metric('access_tech', access_tech)
		local access_family = get_access_family(access_tech)
		if access_family ~= '' then self:_emit_metric('access_fam', access_family) end
	end

	self:_emit_metric('band', info.active_band_class)

	if info.imei ~= nil then
		inventory.imei = info.imei
		self:_emit_metric('imei', info.imei)
	end

	if info.operator ~= nil then
		inventory.operator = info.operator
		self:_emit_metric('operator', info.operator)
	end

	if info.sim ~= nil then
		inventory.sim = normalised_sim_string(info.sim)
		self.sim_state = normalize_sim_presence(info.sim)
		self:_emit_metric('sim', self.sim_state)
	end

	self:_emit_metric('modem_state', self.modem_state)
	self:_emit_metric('state', self.modem_state)
	self:_emit_metric('sim_lock', self.sim_lock or '--')
	self:_emit_metric('sim_lock_retries', self.sim_lock_retries or {})
	self:_emit_metric('iccid', info.iccid)

	if info.firmware ~= nil then
		inventory.firmware = info.firmware
		self:_emit_metric('fw_version', info.firmware)
	end

	local interface = info.net_ports and info.net_ports[1]
	if interface then
		self.wwan_iface = interface
		inventory.ifname = interface
		self:_emit_metric('wann_type', interface)
		self.domain:retain({ 'modem', self.name, 'wwan-iface' }, interface)
	else
		self.svc:obs_log('debug', { what = 'no_net_ports', modem = self.name })
	end

	self:_emit_metric('rx_bytes', info.rx_bytes)
	self:_emit_metric('tx_bytes', info.tx_bytes)

	local signal, signal_tech = select_canonical_signal(access_techs, info.signal)
	local rssi, rsrp, rsrq, rscp, snr = nil, nil, nil, nil, nil
	if signal then
		rssi = signal.rssi
		rsrp = signal.rsrp
		rsrq = signal.rsrq
		rscp = signal.rscp
		snr = signal.snr
	end

	self:_emit_metric('rsrp', rsrp)
	self:_emit_metric('rsrq', rsrq)
	self:_emit_metric('rssi', rssi)
	self:_emit_metric('snr', snr)

	local bars_access_tech, signal_value, signal_type = select_signal_for_bars(
		signal_tech,
		rssi,
		rsrp,
		rscp
	)
	if bars_access_tech ~= '' and signal_type ~= '' then
		local bars, bars_err = get_signal_bars(bars_access_tech, signal_type, signal_value)
		if bars_err == '' then self:_emit_metric('bars', bars) end
	end
	log_modem_detected(self, inventory)
end

---@return boolean
function GsmModem:_ensure_signal_frequency()
	local frequency = tonumber(self.cfg.signal_freq) or DEFAULT_SIGNAL_FREQ
	if frequency == self.configured_signal_freq then return true end
	local _, err = modem_set_signal_freq(self.cap, frequency)
	if err ~= '' then
		self.svc:obs_log('debug', { what = 'set_signal_freq_failed', modem = self.name, err = err })
		return false
	end
	self.configured_signal_freq = frequency
	return true
end

---@return nil
function GsmModem:_metrics_loop()
	local seen = self.config_pulse:version()
	local interval = tonumber(self.cfg.metrics_interval) or DEFAULT_METRICS_INTERVAL
	local next_metrics_at = fibers.now() + interval
	local info_sub = self.cap:get_state_sub('info', { queue_len = 2, full = 'drop_oldest' })
	local signal_sub = self.cap:get_event_sub('signal', { queue_len = 2, full = 'drop_oldest' })
	local emit_after_refresh = false
	self:_ensure_signal_frequency()

	local _, refresh_err = modem_refresh_info(self.cap)
	if refresh_err ~= '' then
		self.svc:obs_log('debug', { what = 'initial_info_refresh_failed', modem = self.name, err = refresh_err })
	end

	while true do
		local which, value, event_err = perform(op.named_choice({
			info = info_sub:recv_op(),
			signal = signal_sub:recv_op(),
			tick = sleep.sleep_until_op(next_metrics_at),
			config = self.config_pulse:changed_op(seen),
		}))

		if which == 'config' then
			if not value then break end
			seen = value
			interval = tonumber(self.cfg.metrics_interval) or DEFAULT_METRICS_INTERVAL
			next_metrics_at = fibers.now() + interval
			self:_ensure_signal_frequency()
		elseif which == 'info' then
			if not value then
				self.svc:obs_log('debug', { what = 'info_subscription_closed', modem = self.name, err = tostring(event_err) })
				break
			end
			local accepted, accept_err = self:_accept_info_snapshot(value.payload)
			if not accepted then
				self.svc:obs_log('debug', { what = 'invalid_info_snapshot', modem = self.name, err = accept_err })
			elseif emit_after_refresh then
				emit_after_refresh = false
				self:_emit_metrics_once()
			end
		elseif which == 'signal' then
			if not value then
				self.svc:obs_log('debug', { what = 'signal_subscription_closed', modem = self.name, err = tostring(event_err) })
				break
			end
			local accepted, accept_err = self:_accept_signal_event(value.payload)
			if not accepted then
				self.svc:obs_log('debug', { what = 'invalid_signal_event', modem = self.name, err = accept_err })
			end
		else
			-- Keep deadlines on the original cadence, skipping missed intervals
			-- after a delay instead of issuing a burst of catch-up refreshes.
			local elapsed_intervals = math.floor((fibers.now() - next_metrics_at) / interval) + 1
			next_metrics_at = next_metrics_at + elapsed_intervals * interval
			self:_ensure_signal_frequency()
			emit_after_refresh = true
			local _, err = modem_refresh_info(self.cap)
			if err ~= '' then
				emit_after_refresh = false
				self.svc:obs_log('debug', { what = 'info_refresh_failed', modem = self.name, err = err })
				self:_emit_metrics_once()
			end
		end
	end

	info_sub:unsubscribe()
	signal_sub:unsubscribe()
end

---@param err string?
---@return ModemState? state
local function pdp_error_state(err)
	return err and err:match('modem_invalid_pdp_state:([%w_-]+)') or nil
end

local function pdp_safe_error(err)
	err = tostring(err or '')
	local state = pdp_error_state(err)
	if state then return 'modem_invalid_pdp_state:' .. state end
	if err:find('pdp_not_supported', 1, true) then return 'pdp_not_supported' end
	local expected = err:match('unexpected_pdp_response:expected_([%w_-]+)')
	if expected then return 'unexpected_pdp_response:expected_' .. expected end
	for _, prefix in ipairs({ 'pdp_active_context_missing:', 'pdp_context_missing:',
		'pdp_type_verification_failed:' }) do
		local cid = err:match(prefix:gsub('([^%w])', '%%%1') .. '(%d+)')
		if cid then return prefix .. cid end
	end
	if err:find('pdp_type_change_unverified:', 1, true) then return 'pdp_type_change_unverified' end
	for _, known in ipairs({ 'pdp_command_timeout', 'missing_pdp_response',
		'pdp_restart_state_timeout', 'state subscription interrupted', 'cancelled',
		'pdp_correction_rejected', 'pdp_owner_stale' }) do
		if err:find(known, 1, true) then return known end
	end
	return 'pdp_operation_failed'
end

---@param event ModemStateEvent
---@param previous_state ModemState?
---@return boolean transitioned
local function pdp_restart_transition(event, previous_state)
	return event.to ~= nil and (event.to ~= previous_state
		or (event.from ~= nil and event.from ~= event.to))
end

-- Subscribe before reset so a fast reboot cannot be mistaken for a stale state.
---@return 'ok'|'failed'|'cancelled' status
---@return ScopeReport report
---@return any restarted_or_error Boolean on success; otherwise the scope's unconstrained failure value.
---@return string? error Present when status is ok.
---@return ModemState? next_state
function GsmModem:_restart_after_pdp(scope_state, episode, generation)
	return fibers.run_scope(function(scope)
		local state_sub = self.cap:get_state_sub('card', { queue_len = 16, full = 'drop_oldest' })
		local invocation = {}
		scope:finally(function()
			state_sub:unsubscribe()
			if self._pdp_restart_wait_owner == invocation then
				self.pdp_restart_waiting = false
				self._pdp_restart_wait_owner = nil
			end
		end)
		local retained = state_sub:recv()
		if not self:_pdp_owner_active(generation) then return false, 'pdp_owner_stale' end
		invocation.from = retained and retained.payload and retained.payload.to or self.current_state
		episode.restart_count = (episode.restart_count or 0) + 1
		local covered_cids = {}
		for cid in pairs(pdp_episode_unreset_cids(episode)) do covered_cids[cid] = true end
		episode.restart_inflight = {
			owner_generation = generation, stage = 'reserved', covered_cids = covered_cids,
		}
		episode.restart_inflight.stage = 'rpc_started'
		local _, err = call_modem_rpc(self.cap, 'restart', {}, REQUEST_TIMEOUT)
		if not self:_pdp_owner_active(generation) then return false, 'pdp_owner_stale' end
		episode.restart_inflight = nil
		if err == '' then pdp_episode_clear_reset_cids(episode, covered_cids) end
		episode.state = err == '' and not pdp_episode_has_unreset_cids(episode)
			and 'awaiting_transition' or 'pending'
		local safe_err = err == '' and '' or pdp_safe_error(err)
		self.svc:obs_log(err == "" and 'info' or 'warn', {
			what = 'pdp_restart', modem = self.name, err = safe_err,
			count = episode.restart_count, limit = MAX_PDP_RESTARTS,
		})
		if err ~= "" then return false, safe_err end
		self._pdp_restart_wait_owner = invocation
		self.pdp_restart_waiting = true
		local deadline = fibers.now() + DEFAULT_RETRY_TIMEOUT
		while true do
			local which, msg = perform(op.named_choice({
				state = state_sub:recv_op(),
				timeout = sleep.sleep_op(math.max(0, deadline - fibers.now())),
			}))
			if not self:_pdp_owner_active(generation) then return false, 'pdp_owner_stale' end
			if which == 'timeout' or not msg then
				self.svc:obs_log('warn', {
					what = 'pdp_restart_unobserved', modem = self.name,
					err = which == 'timeout' and 'pdp_restart_state_timeout' or 'state subscription interrupted',
					count = episode.restart_count,
				})
				if which == 'timeout' then return false, 'pdp_restart_state_timeout' end
				return false, 'state subscription interrupted'
			end
			local state = msg.payload and msg.payload.to
			if msg.payload and pdp_restart_transition(msg.payload, invocation.from) then
				return true, "", state
			end
		end
	end)
end

local function sorted_episode_cids(episode)
	local cids = {}
	for cid in pairs(episode and episode.cids or {}) do cids[#cids + 1] = tonumber(cid) or cid end
	table.sort(cids, function(a, b) return tonumber(a) < tonumber(b) end)
	return cids
end

function GsmModem:_pdp_terminal_log(kind, absorption, pdp_type, count_value, fields, generation)
	if not self:_pdp_owner_active(generation) then return false end
	local payload = {
		what = 'pdp_enforcement_exhausted', budget_kind = kind, absorption = absorption,
		modem = self.name, effective_type = pdp_type, count = count_value,
		limit = kind == 'inspection' and MAX_PDP_INSPECTION_FAILURES
			or kind == 'correction' and MAX_PDP_CORRECTIONS or MAX_PDP_RESTARTS,
		enable_proceeding = true,
	}
	for key, value in pairs(fields or {}) do payload[key] = value end
	self.svc:obs_log('error', payload)
	return true
end

local function archive_pdp_episode(scope_state, episode, state)
	episode.state = state
	episode.restart_inflight = nil
	scope_state.history[#scope_state.history + 1] = episode
	if scope_state.active_episode == episode then scope_state.active_episode = nil end
end

function GsmModem:_log_pending_pdp_fail_open(scope_state, episode, pdp_type, generation)
	local pending = episode.pending_fail_open
	if not pending then return end
	self:_pdp_terminal_log('correction', 'cid', pdp_type, pending.count, {
		cid = pending.cid, outcome = pending.result.outcome,
		dispatched = pending.result.dispatched,
	}, generation)
	episode.pending_fail_open = nil
end

function GsmModem:_service_pdp_episode(scope_state, pdp_type, generation)
	local episode = scope_state.active_episode
	if not episode then return false, '', nil, false end
	if (episode.restart_count or 0) >= MAX_PDP_RESTARTS then
		local cids = sorted_episode_cids(episode)
		for _, cid in ipairs(cids) do pdp_cid_record(scope_state, cid).blocked = true end
		self:_pdp_terminal_log('restart', 'episode_cids', pdp_type, episode.restart_count, {
			cids = table.concat(cids, ','),
		}, generation)
		self:_log_pending_pdp_fail_open(scope_state, episode, pdp_type, generation)
		archive_pdp_episode(scope_state, episode, 'restart_exhausted')
		return false, '', nil, true
	end
	local status, _, restarted, restart_err, next_state =
		self:_restart_after_pdp(scope_state, episode, generation)
	if status ~= 'ok' then
		if not self:_pdp_owner_active(generation) then return false, 'pdp_owner_stale' end
		return false, tostring(restarted or 'pdp_restart_failed')
	end
	if not self:_pdp_owner_active(generation) then return false, 'pdp_owner_stale' end
	if restarted then
		if episode.pending_fail_open then
			self:_log_pending_pdp_fail_open(scope_state, episode, pdp_type, generation)
			archive_pdp_episode(scope_state, episode, 'completed_unverified_fail_open')
			return false, '', next_state, true
		end
		archive_pdp_episode(scope_state, episode, 'completed_restart_requires_inspection')
		return true, '', next_state, false
	end
	if (episode.restart_count or 0) >= MAX_PDP_RESTARTS then
		local cids = sorted_episode_cids(episode)
		for _, cid in ipairs(cids) do pdp_cid_record(scope_state, cid).blocked = true end
		self:_pdp_terminal_log('restart', 'episode_cids', pdp_type, episode.restart_count, {
			cids = table.concat(cids, ','),
		}, generation)
		self:_log_pending_pdp_fail_open(scope_state, episode, pdp_type, generation)
		archive_pdp_episode(scope_state, episode, 'restart_exhausted')
		return false, '', next_state, true
	end
	return false, restart_err or 'pdp_restart_failed', next_state, false
end

function GsmModem:_invoke_pdp_correction(scope_state, context, pdp_type, generation)
	local record = pdp_cid_record(scope_state, context.cid)
	record.corrections = (record.corrections or 0) + 1
	record.inflight = { owner_generation = generation, stage = 'reserved' }
	local opts, opts_err = cap_sdk.args.new.ModemSetPdnTypeOpts(context.cid, pdp_type)
	local result
	if not opts then
		result = { outcome = 'rejected', dispatched = false, err = opts_err or 'invalid options' }
	else
		record.inflight.stage = 'rpc_started'
		local rpc_result, rpc_err = call_modem_rpc(self.cap, 'set_pdn_type', opts, REQUEST_TIMEOUT)
		if not self:_pdp_owner_active(generation) then return nil, record end
		if rpc_err ~= '' then
			result = { outcome = 'uncertain', dispatched = true, err = pdp_safe_error(rpc_err) }
		elseif type(rpc_result) == 'table'
			and (rpc_result.outcome == 'rejected' or rpc_result.outcome == 'applied'
				or rpc_result.outcome == 'uncertain')
			and type(rpc_result.dispatched) == 'boolean'
			and type(rpc_result.err) == 'string'
			and (rpc_result.outcome == 'rejected' or rpc_result.dispatched) then
			result = { outcome = rpc_result.outcome, dispatched = rpc_result.dispatched,
				err = rpc_result.err == '' and '' or pdp_safe_error(rpc_result.err) }
		else
			result = { outcome = 'uncertain', dispatched = true, err = 'invalid PDP correction reply' }
		end
	end
	record.inflight = nil
	record.last_result = result
	return result, record
end

---@return boolean restarted
---@return string error
---@return ModemState? state
function GsmModem:_configure_pdp()
	local pdp_type = self.cfg.pdp_type or DEFAULT_PDP_TYPE
	local scope_state, generation = self:_begin_pdp_operation(pdp_type)
	if not scope_state then return false, 'pdp_owner_stale' end
	local function done(restarted, err, state, enable_decision)
		self:_finish_pdp_operation(generation, pdp_type)
		return restarted, err, state, enable_decision
	end
	if scope_state.active_episode and scope_state.active_episode.state == 'awaiting_reinspection' then
		-- The reset this episode ordered has happened, so a fail-open decision deferred
		-- until it ran is due now. Re-inspection skips the exhausted CID, so this is
		-- its only chance to be reported.
		self:_log_pending_pdp_fail_open(scope_state, scope_state.active_episode, pdp_type, generation)
		archive_pdp_episode(scope_state, scope_state.active_episode, 'completed_restart_requires_inspection')
	elseif scope_state.active_episode then
		local restarted, episode_err, next_state = self:_service_pdp_episode(scope_state, pdp_type, generation)
		if not self:_pdp_owner_active(generation) then
			return done(false, 'pdp_owner_stale', next_state)
		end
		if episode_err ~= '' then return done(restarted, episode_err, next_state) end
		if restarted then return done(true, '', next_state) end
		-- Exhaustion and completed_unverified_fail_open both enable immediately.
		return done(false, '', next_state)
	end
	if scope_state.inspection_exhausted
		or (scope_state.inspection_failures or 0) >= MAX_PDP_INSPECTION_FAILURES then
		scope_state.inspection_failures = MAX_PDP_INSPECTION_FAILURES
		scope_state.inspection_exhausted = true
		return done(false, '', nil, {
			proceed = self.inspection_enable_proceeded ~= true,
		})
	end
	self.svc:obs_log('debug', { what = 'pdp_inspect', modem = self.name, pdp_type = pdp_type })
	local contexts, err = modem_get_field(self.cap, 'pdp_contexts', REQUEST_TIMEOUT, 0)
	if not self:_pdp_owner_active(generation) then return done(false, 'pdp_owner_stale') end
	if err ~= "" then
		local safe_err = pdp_safe_error(err)
		self.svc:obs_log('warn', { what = 'pdp_inspect_failed', modem = self.name, err = safe_err })
		if err:find('pdp_not_supported', 1, true) then return done(false, 'pdp_not_supported') end
		scope_state.inspection_failures = math.min(MAX_PDP_INSPECTION_FAILURES,
			(scope_state.inspection_failures or 0) + 1)
		if scope_state.inspection_failures >= MAX_PDP_INSPECTION_FAILURES then
			scope_state.inspection_exhausted = true
			self:_pdp_terminal_log('inspection', 'scope', pdp_type,
				MAX_PDP_INSPECTION_FAILURES, {}, generation)
			return done(false, '', pdp_error_state(err), { proceed = true })
		end
		return done(false, safe_err, pdp_error_state(err))
	end
	table.sort(contexts, function(a, b) return a.cid < b.cid end)
	local inspected = {}
	for _, context in ipairs(contexts) do
		inspected[#inspected + 1] = ('%d:%s:%s'):format(
			context.cid, context.pdp_type, context.active and 'active' or 'inactive')
	end
	self.svc:obs_log('info', { what = 'pdp_contexts_checked', modem = self.name,
		pdp_type = pdp_type, contexts = #inspected > 0 and table.concat(inspected, ',') or 'none' })
	local change_err, change_state = '', nil
	for _, context in ipairs(contexts) do
		if context.active and context.pdp_type ~= pdp_type then
			local record = pdp_cid_record(scope_state, context.cid)
			if not record.exhausted and not record.blocked
				and record.corrections >= MAX_PDP_CORRECTIONS then
				record.exhausted = true
				local last = record.last_result or { outcome = 'rejected', dispatched = false }
				if scope_state.active_episode then
					scope_state.active_episode.pending_fail_open = {
						cid = context.cid, count = record.corrections, result = last,
					}
					break
				else
					self:_pdp_terminal_log('correction', 'cid', pdp_type, record.corrections, {
						cid = context.cid, outcome = last.outcome, dispatched = last.dispatched,
					}, generation)
					return done(false, '')
				end
			elseif not record.exhausted and not record.blocked then
				local result
				result, record = self:_invoke_pdp_correction(scope_state, context, pdp_type, generation)
				if not result then return done(false, 'pdp_owner_stale') end
				self.svc:obs_log(result.outcome == 'applied' and 'info' or 'warn', {
					what = result.outcome == 'applied' and 'pdp_type_changed' or 'pdp_type_change_failed',
					modem = self.name, cid = context.cid, pdp_type = pdp_type,
					outcome = result.outcome, dispatched = result.dispatched, err = result.err,
				})
				if result.outcome == 'applied' or result.outcome == 'uncertain' then
					local episode = ensure_pdp_episode(scope_state)
					local cid = tostring(context.cid)
					episode.cids[cid] = true
					pdp_episode_unreset_cids(episode)[cid] = true
				end
				if result.outcome == 'rejected' then
					change_err = result.err ~= '' and result.err or 'pdp_correction_rejected'
					change_state = pdp_error_state(result.err)
				end
				if result.outcome == 'rejected' and record.corrections >= MAX_PDP_CORRECTIONS then
					record.exhausted = true
					if scope_state.active_episode then
						scope_state.active_episode.pending_fail_open = {
							cid = context.cid, count = record.corrections, result = result,
						}
					else
						self:_pdp_terminal_log('correction', 'cid', pdp_type, record.corrections, {
							cid = context.cid, outcome = result.outcome, dispatched = result.dispatched,
						}, generation)
						return done(false, '')
					end
					break
				elseif result.outcome == 'uncertain' then
					break
				end
			end
		end
	end
	if not scope_state.active_episode then return done(false, change_err, change_state) end
	local restarted, episode_err, next_state = self:_service_pdp_episode(scope_state, pdp_type, generation)
	return done(restarted, episode_err, next_state)
end

-- Only confirmed connected state can teach the cache. Pending attempts carry
-- the SIM/config generation they were selected under, so late completions from
-- removed SIMs or superseded configuration cannot create a preference.
function GsmModem:_remember_successful_apn()
	local pending = self.pending_apn_success
	self.pending_apn_success = nil
	if not pending or self.current_state ~= STATE_CONNECTED or self.cfg.apn_cache == false then return end
	if pending.cfg ~= self.cfg or pending.custom ~= self.svc.custom_apns
		or pending.generation ~= (self.apn_identity_generation or 0)
		or pending.cache ~= self.svc.successful_apn_cache then return end
	local iccid = self.info_values and self.info_values.iccid
	if iccid ~= nil and iccid ~= pending.context.iccid then return end
	pending.cache:remember(pending.context, pending.ranking, { apn = pending.apn })
	self.svc:obs_log('debug', { what = 'apn_cache_recorded', modem = self.name, apn = pending.ranking.name,
		rank = pending.ranking.rank, version = pending.cache.version, persisted = pending.cache.loaded == true
			and pending.cache.persisted_version == pending.cache.version })
end

---@return table<string, string|number|boolean>? apn
---@return string error
---@return number? retry_timeout
---@return ModemState? next_state
function GsmModem:_apn_connect()
	local identity_generation = self.apn_identity_generation or 0
	local selection_cfg, selection_custom = self.cfg, self.svc and self.svc.custom_apns
	self.pending_apn_success = nil
	local function selection_current()
		return self.cfg == selection_cfg and self.svc.custom_apns == selection_custom
			and identity_generation == (self.apn_identity_generation or 0)
	end
	-- Fetch network/SIM identifiers from HAL
	local mcc, mcc_err = modem_get_field(self.cap, 'mcc', REQUEST_TIMEOUT)
	if mcc_err ~= "" then
		return nil, "mcc: " .. mcc_err, DEFAULT_RETRY_TIMEOUT
	end

	local mnc, mnc_err = modem_get_field(self.cap, 'mnc', REQUEST_TIMEOUT)
	if mnc_err ~= "" then
		return nil, "mnc: " .. mnc_err, DEFAULT_RETRY_TIMEOUT
	end

	-- SPN may be unavailable before registration. Force a fresh SIM snapshot here,
	-- matching the legacy behaviour of reading it immediately before APN ranking.
	-- Read it before IMSI/GID1 so those fields reuse this refreshed grouped snapshot.
	local spn, spn_err = modem_get_field(self.cap, 'spn', REQUEST_TIMEOUT, 0)
	if spn_err ~= "" then
		self.svc:obs_log('warn', {
			what = 'spn_unavailable',
			modem = self.name,
			err = spn_err,
		})
		spn = nil
	end

	local imsi, imsi_err = modem_get_field(self.cap, 'imsi', REQUEST_TIMEOUT)
	if imsi_err ~= "" then
		self.svc:obs_log('warn', {
			what = 'imsi_unavailable',
			modem = self.name,
			err = imsi_err,
		})
		imsi = nil
	end

	local gid1, gid1_err = modem_get_field(self.cap, 'gid1', REQUEST_TIMEOUT)
	if gid1_err ~= "" then
		self.svc:obs_log('warn', {
			what = 'gid1_unavailable',
			modem = self.name,
			err = gid1_err,
		})
		gid1 = nil
	end

	-- Get ranked APNs
	local rank_cutoff = tonumber(self.cfg.apn_rank_cutoff) or 4
	local ranked_apns, rankings = apns.get_ranked_apns(mcc, mnc, imsi, spn, gid1, self.svc and self.svc.custom_apns)
	local cache = self.cfg.apn_cache ~= false and self.svc and self.svc.successful_apn_cache
	local cache_context
	if cache then
		-- SPN's forced SIM read above also refreshed ICCID. Reuse that grouped
		-- snapshot; the cache never substitutes a modem/role ID for a missing SIM.
		local iccid, iccid_err = modem_get_field(self.cap, 'iccid', REQUEST_TIMEOUT, math.huge)
		if iccid_err == '' and selection_current() then
			cache_context = apn_cache_model.context(iccid, mcc, mnc, imsi, spn, gid1)
		end
		local hit
		rankings, hit = cache:prefer(cache_context, ranked_apns, rankings, rank_cutoff)
		if hit then self.svc:obs_log('debug', { what = 'apn_cache_hit', modem = self.name, apn = hit }) end
	end


	-- Iterate through ranked APNs
	for _, ranking in ipairs(rankings) do
		-- Let the control loop expand modes between attempts; do not cancel an
		-- in-flight modem operation when the startup window expires.
		if self:_expire_startup_modes() then return nil, 'startup_modes_timeout', 0 end
		if ranking.rank > rank_cutoff then break end

		local apn_table = ranked_apns[ranking.name]
		local conn_str, build_err = apns.build_connection_string(apn_table, self.cfg.roaming_allow)

		if not build_err and conn_str then
			-- Build and send connect RPC
			local opts, opts_err = cap_sdk.args.new.ModemConnectOpts(conn_str)
			if opts then
				-- Subscribe before connecting so we capture real state transitions.
				-- Retained messages are delivered synchronously into the mailbox during
				-- subscribe(), so recv() returns immediately with the stale current state.
				-- Draining it here ensures wait_for_connection only sees live transitions.
				local state_sub = self.cap:get_state_sub('card', {
					queue_len = 4,
					full = 'drop_oldest',
				})
				state_sub:recv() -- drain the retained current state

				self.svc:obs_log('debug',
					{ what = 'apn_connect_attempt', modem = self.name, apn = ranking.name })

				if cache_context then
					self.pending_apn_success = { cache = cache, context = cache_context,
						ranking = { name = ranking.name, rank = ranking.rank }, apn = apn_table.apn,
						cfg = selection_cfg, custom = selection_custom, generation = identity_generation }
				end
				local _, conn_err = call_modem_rpc(self.cap, 'connect', opts, REQUEST_TIMEOUT)
				-- A failed connect's error repeats the whole command, password included.
				conn_err = apns.scrub_secrets(conn_err, conn_str, apn_table.password)

				self.svc:obs_log('debug',
					{ what = 'apn_connect_rpc', modem = self.name, apn = ranking.name, err = conn_err })
				if conn_err == "" then
					-- Connect succeeded
					self.svc:obs_log('info', { what = 'apn_connected', modem = self.name, apn = ranking.name })
					state_sub:unsubscribe()
					return apn_table, "", nil
				end

				-- Check for throttled error
				if string.find(conn_err, "pdn-ipv4-call-throttled", 1, true) then
					self.pending_apn_success = nil
					self.svc:obs_log('warn', { what = 'apn_throttled', modem = self.name })
					state_sub:unsubscribe()
					return nil, conn_err, 360 -- 6-minute backoff
				end

				-- Connection attempt failed; wait for modem state to stabilize before trying next APN.
				self.svc:obs_log('debug',
					{ what = 'apn_connect_failed', modem = self.name, apn = ranking.name, err = conn_err })

				local ok, wait_err, settled_state = wait_for_connection(
					self.name, state_sub,
					function(level, payload) self.svc:obs_log(level, payload) end
				)
				state_sub:unsubscribe()
				if not ok then
					self.pending_apn_success = nil
					self.svc:obs_log('warn', { what = 'wait_for_connection_failed', modem = self.name, err = wait_err })
					return nil, wait_err, DEFAULT_RETRY_TIMEOUT
				end

				if settled_state == STATE_CONNECTED then return apn_table, "", nil, settled_state end
				self.pending_apn_success = nil
				if settled_state and settled_state ~= 'registered' then
					return nil, 'modem_not_registered:' .. settled_state, DEFAULT_RETRY_TIMEOUT, settled_state
				end

				if cache_context and selection_current() then cache:forget(cache_context, ranking.name) end
				self.svc:obs_log('warn', { what = 'apn_attempt_failed', modem = self.name, apn = ranking.name })
			else
				self.svc:obs_log('debug',
					{ what = 'apn_invalid_opts', modem = self.name, apn = ranking.name, err = opts_err })
			end
		else
			self.svc:obs_log('debug',
				{ what = 'apn_build_failed', modem = self.name, apn = ranking.name, err = build_err or 'nil' })
		end
	end
	return nil, "no apn connected", DEFAULT_RETRY_TIMEOUT
end

function GsmModem:_finish_startup_modes(reason)
	local startup = self.mode_startup
	if not startup then
		self.mode_startup = { complete = true }
		return false
	end
	if startup.complete then return false end
	startup.complete = true
	self.svc:obs_log('info', { what = 'cellular_modes_startup_finished', modem = self.name, reason = reason,
		include_event_time = true, summary = modem_label(self) .. ' reason=' .. reason })
	return true
end

function GsmModem:_expire_startup_modes()
	local startup = self.mode_startup
	if startup and not startup.complete and fibers.now() >= startup.deadline then
		return self:_finish_startup_modes('timeout')
	end
	return false
end

-- Returns whether this configuration is settled and whether a write was attempted.
-- Only transient I/O/apply failures are retried; policy failures wait for new config.
function GsmModem:_reconcile_modes()
	local config = self.cfg
	local config_request = config.cellular_modes
	local initial_band = config.init_search_band
	if not initial_band and self.mode_startup then self:_finish_startup_modes('configuration_removed') end
	local request = config_request
	if request == nil and self.mode_startup and self.mode_startup.restore then
		-- Removing config must not leave our temporary startup restriction behind.
		request = self.mode_startup.restore
		self:_finish_startup_modes('configuration_removed')
	end
	if request == nil then return true, false end
	local function log(level, what, selected, reason)
		self.svc:obs_log(level, {
			what = what, modem = self.name, requested = request,
			selected = selected, reason = reason, include_event_time = true,
			summary = string.format('%s allowed=%s preferred=%s reason=%s', modem_label(self),
				selected and table.concat(selected.allowed, ',') or '-', selected and selected.preferred or '-', reason or '-'),
		})
	end
	local wanted, validation_err
	if type(request) == 'table' then
		wanted, validation_err = mode_values.normalize(request.preferred, request.allowed)
	else
		validation_err = 'cellular_modes must be a table'
	end
	if not wanted then
		log('warn', 'cellular_modes_invalid', nil, validation_err)
		return true, false
	end
	local timeout = request.startup_timeout_s
	if timeout == nil then timeout = DEFAULT_STARTUP_MODES_TIMEOUT end
	if type(timeout) ~= 'number' or timeout ~= timeout or timeout < 0 or timeout == math.huge then
		log('warn', 'cellular_modes_invalid', nil, 'startup_timeout_s must be a finite nonnegative number')
		return true, false
	end
	-- Keep this lifecycle on the modem object: config replays and ordinary
	-- reconnects must not restart the initial acquisition window.
	if not self.mode_startup then
		self.mode_startup = { complete = not initial_band or timeout == 0 or #wanted.allowed == 1,
			initial_pending = true,
			deadline = fibers.now() + timeout }
	end
	if timeout == 0 then self:_finish_startup_modes('disabled') end
	if self.current_state == STATE_CONNECTED then self:_finish_startup_modes('connected') end
	self:_expire_startup_modes()
	local supported, read_err = modem_get_field(self.cap, 'supported_modes', REQUEST_TIMEOUT, 0)
	if self.cfg ~= config then return false, false end
	if read_err ~= '' then
		log('warn', 'cellular_modes_read_failed', nil, read_err)
		return false, false
	end
	local selected, reason = cellular_modes.select(wanted, supported)
	if not selected then
		log('warn', 'cellular_modes_unsupported', nil, reason)
		return true, false
	end
	local normal = selected
	local startup = self.mode_startup
	if not startup.complete then
		selected, reason = cellular_modes.startup(wanted, supported, initial_band)
		if not selected then
			log('warn', 'cellular_modes_startup_unsupported', nil, reason)
			self:_finish_startup_modes('unsupported')
			selected = normal
		else
			startup.restore = normal
		end
	end
	local current, current_err = modem_get_field(self.cap, 'current_modes', REQUEST_TIMEOUT, 0)
	if self.cfg ~= config then return false, false end
	if current_err ~= '' then
		log('warn', 'cellular_modes_read_failed', selected, current_err)
		return false, false
	end
	-- Reads may yield past the deadline. Never apply an expired restriction.
	if self:_expire_startup_modes() then selected = normal end
	local function settled()
		startup.initial_pending = false
		if not startup.complete and not startup.announced then
			startup.announced = true
			log('info', 'cellular_modes_startup_started', selected, 'initial_search')
		end
		if startup.complete then startup.restore = nil end
		return true
	end
	if mode_values.equal(current, selected) then return settled(), false end
	if not startup.complete then startup.initial_pending = true end
	local opts, opts_err = cap_sdk.args.new.ModemSetModesOpts(selected.preferred, selected.allowed)
	if not opts then
		log('warn', 'cellular_modes_invalid', selected, opts_err)
		return true, false
	end
	local _, set_err = call_modem_rpc(self.cap, 'set_modes', opts, REQUEST_TIMEOUT)
	if set_err ~= '' then
		log('warn', 'cellular_modes_apply_failed', selected, set_err)
		return false, true
	end
	current, current_err = modem_get_field(self.cap, 'current_modes', REQUEST_TIMEOUT, 0)
	if self.cfg ~= config then return false, true end
	if current_err ~= '' or not mode_values.equal(current, selected) then
		log('warn', 'cellular_modes_verify_failed', selected,
			current_err ~= '' and current_err or 'current modes differ from selected modes')
		return false, true
	end
	log('info', 'cellular_modes_applied', selected, reason)
	return settled(), true
end

local MODE_CONFIG_STATES = {
	disabled = true, enabled = true, searching = true, registered = true, connected = true,
}

-- Autoconnect loop: listens to modem state changes and reacts with enable/fix/connect.
-- Retry logic with exponential backoff and state change preemption.
---@return nil
function GsmModem:_autoconnect_loop()
	self.svc:obs_log('debug', self.name .. ": starting autoconnect loop")
	local seen = self.config_pulse:version()
	local state_sub = self.cap:get_state_sub('card', {
		queue_len = 1,
		full = 'drop_oldest',
	})
	local sim_state_sub = self.cap:get_state_sub('sim_state', {
		queue_len = 1,
		full = 'drop_oldest',
	})

	local current_state = nil
	local connected = false
	local backoff = math.huge
	local modes_pending = true
	local modes_retry_at = 0
	local modes_refresh = false
	local mode_change_backoff = 0

	while true do
		local startup = self.mode_startup
		local startup_waiting = modes_pending and startup and (not startup.complete or startup.initial_pending)
			and (current_state == 'disabled' or current_state == 'registered')
		local which, msg_or_ver = perform(op.named_choice({
			state = state_sub:recv_op(),
			sim = sim_state_sub:recv_op(),
			backoff = sleep.sleep_op(not modes_refresh and not startup_waiting
				and math.max(0, backoff - fibers.now()) or math.huge),
			config = self.config_pulse:changed_op(seen),
			modes_retry = sleep.sleep_op(modes_pending and (MODE_CONFIG_STATES[current_state] or modes_refresh)
				and math.max(0, modes_retry_at - fibers.now()) or math.huge),
			startup_timeout = sleep.sleep_op(startup and not startup.complete
				and math.max(0, startup.deadline - fibers.now()) or math.huge),
		}))

		if which == 'config' then
			if not msg_or_ver then
				-- pulse closed, exit
				break
			end
			seen = msg_or_ver
			backoff = math.huge
			mode_change_backoff = 0
			modes_pending, modes_retry_at = true, 0
		elseif which == 'state' then
			local msg = msg_or_ver
			if msg == nil then error('gsm card subscription closed', 0) end
			if msg then
				if current_state ~= msg.payload.to and
					(msg.payload.to == 'disabled' or msg.payload.to == 'failed' or msg.payload.to == 'locked') then
					modes_pending, modes_retry_at = true, 0
				end
				current_state = msg.payload.to
				if current_state ~= 'disabled'
					or (msg.payload.from ~= nil and msg.payload.from ~= 'disabled') then
					self.inspection_enable_proceeded = false
				end
				self.current_state = current_state
				self:_accept_card_state(current_state)
				if current_state == STATE_CONNECTED then self:_remember_successful_apn() end
				if current_state == 'locked' then
					self:_refresh_sim_lock_fields(0)
				elseif current_state == 'registered' or current_state == 'connecting' or current_state == STATE_CONNECTED then
					self:_ensure_signal_frequency()
				end
				self:_emit_metric('modem_state', self.modem_state)
				self:_emit_metric('sim_lock', self.sim_lock or '--')
				self:_emit_metric('sim_lock_retries', self.sim_lock_retries or {})
				self:_publish_uplink_state(nil, self.wwan_iface)
				if current_state ~= self._last_operator_state then
					self._last_operator_state = current_state
					local level = current_state == 'failed' and 'warn' or 'info'
					local what = current_state == 'failed' and 'modem_failed' or 'modem_state_changed'
					self.svc:obs_log(level, {
						what = what,
						summary = string.format('%s modem state -> %s', modem_label(self), tostring(current_state)),
						include_event_time = true,
						modem = self.name,
						modem_id = self.id,
						modem_suffix = id_suffix(self.id),
						state = current_state,
					})
					if self.summary_fn then self.summary_fn('modem_state_changed') end
				end
			end
		elseif which == 'sim' then
			local msg = msg_or_ver
			if msg == nil then error('gsm sim_state subscription closed', 0) end
			if msg then
				local sim = sim_payload_from_value(msg.payload, self.sim_lock, self.sim_lock_retries, self.modem_state)
				self:_accept_sim_state(msg.payload)
				if sim.present == false then
					self.connected = false
					connected = false
				end
				self:_emit_metric('sim', self.sim_state)
				self:_publish_uplink_state(nil, self.wwan_iface)
			end
		elseif which == 'backoff' then
			self.svc:obs_log('warn', { what = 'autoconnect_retry', modem = self.name, state = current_state })
		end

		local recovered_modes_state = false
		if modes_refresh and fibers.now() >= modes_retry_at then
			local fresh, fresh_err = modem_get_field(self.cap, 'modem_state', REQUEST_TIMEOUT, 0)
			if fresh_err == '' then
				current_state, self.current_state = fresh, fresh
				self.modem_state = normalize_optional_string(fresh)
				modes_refresh = false
				recovered_modes_state = true
			else
				modes_retry_at = fibers.now() + DEFAULT_RETRY_TIMEOUT
			end
		end
		if self:_expire_startup_modes() then modes_pending, modes_retry_at = true, 0 end
		if current_state == STATE_CONNECTED and self:_finish_startup_modes('connected') then
			modes_pending, modes_retry_at = true, 0
		end
		local startup_was_pending = modes_pending and self.mode_startup
			and (not self.mode_startup.complete or self.mode_startup.initial_pending)
		if modes_pending and not modes_refresh and MODE_CONFIG_STATES[current_state]
			and fibers.now() >= modes_retry_at then
			local config = self.cfg
			local settled, wrote = self:_reconcile_modes()
			modes_pending = not settled
			modes_retry_at = fibers.now() + DEFAULT_RETRY_TIMEOUT
			if wrote then
				-- Registration events caused by our mode writes must preserve an
				-- outstanding APN retry deadline as well as the timeout event itself.
				if backoff ~= math.huge then mode_change_backoff = math.max(mode_change_backoff, backoff) end
				-- A mode change may have deregistered the modem during the RPC.
				local fresh, fresh_err = modem_get_field(self.cap, 'modem_state', REQUEST_TIMEOUT, 0)
				current_state = fresh_err == '' and fresh or nil
				self.current_state = current_state
				self.modem_state = normalize_optional_string(current_state)
				if not current_state then
					modes_pending = true
					modes_refresh = true
					self.svc:obs_log('warn', { what = 'cellular_modes_state_refresh_failed',
						modem = self.name, err = fresh_err })
				elseif current_state == STATE_CONNECTED and self:_finish_startup_modes('connected') then
					modes_pending, modes_retry_at = true, 0
				end
			end
			if self.cfg ~= config then
				modes_pending, modes_retry_at = true, 0
				if self.mode_startup then self.mode_startup.initial_pending = true end
			end
		end
		-- Writes, verification and the state refresh can yield past the deadline.
		-- Keep acquisition gated until the resulting full policy is verified.
		if self:_expire_startup_modes() then
			modes_pending, modes_retry_at = true, 0
			self.mode_startup.initial_pending = true
		end

		-- State-read recovery must resume autoconnect without requiring another event,
		-- while preserving any APN backoff that has not expired.
		local can_act = which ~= 'modes_retry' and which ~= 'startup_timeout'
		if recovered_modes_state or (which == 'modes_retry' and startup_was_pending and not modes_pending)
			or which == 'startup_timeout' then
			can_act = backoff == math.huge or fibers.now() >= backoff
		end
		if current_state == STATE_CONNECTED then mode_change_backoff = 0 end
		if current_state == 'registered' and fibers.now() < mode_change_backoff then
			can_act = false
			backoff = mode_change_backoff
		end
		local startup_blocked = modes_pending and self.mode_startup
			and (not self.mode_startup.complete or self.mode_startup.initial_pending)
			and (current_state == 'disabled' or current_state == 'registered')
		if current_state and self.cfg.autoconnect and not modes_refresh and not startup_blocked and can_act then
			local err, retry_timeout

			if current_state == 'disabled' and not self.pdp_restart_waiting then
				local restarted, pdp_err, next_state, enable_decision = self:_configure_pdp()
				if next_state then
					current_state = next_state
					self.current_state = next_state
					self.modem_state = normalize_optional_string(next_state)
				end
				if pdp_err:find('pdp_not_supported', 1, true) then
					-- Unsupported manufacturers retain their existing enable/connect behavior.
					pdp_err = ""
				end
				err = pdp_err
				if restarted then
					modes_pending, modes_retry_at = true, 0
					-- Reset can discard any verified mask, including singleton and
					-- full policies whose temporary startup window has already ended.
					if self.mode_startup then
						self.mode_startup.initial_pending = true
					end
					retry_timeout = 0 -- Re-read configuration on the next disabled pass.
				elseif pdp_err == "" and current_state == 'disabled' and self.cfg.autoconnect
					and (not enable_decision or enable_decision.proceed)
					and self:_pdp_owner_active() then
					local _, enable_err = call_modem_rpc(self.cap, 'enable', {}, REQUEST_TIMEOUT)
					err = enable_err
					if enable_err == '' and enable_decision then
						self.inspection_enable_proceeded = true
					end
				end
			elseif current_state == 'failed' then
				local _, err_inner = call_modem_rpc(self.cap, 'listen_for_sim', {}, REQUEST_TIMEOUT)
				err = err_inner
			elseif current_state == 'registered' and not self.pdp_restart_waiting then
				local _, err_inner, retry_inner, next_state = self:_apn_connect()
				if next_state then
					current_state = next_state
					self.current_state = next_state
					self.modem_state = normalize_optional_string(next_state)
				end
				if current_state == STATE_CONNECTED then self:_remember_successful_apn() end
				err = err_inner
				retry_timeout = retry_inner
				if err_inner == 'startup_modes_timeout' then modes_pending, modes_retry_at = true, 0 end
			end
			if current_state == STATE_CONNECTED and self:_finish_startup_modes('connected') then
				modes_pending, modes_retry_at = true, 0
			end

			local connection_changed = (connected and current_state ~= STATE_CONNECTED)
				or (not connected and current_state == STATE_CONNECTED)

			if connection_changed then
				connected = current_state == STATE_CONNECTED
				self.connected = connected
				self.domain:retain({ 'modem', self.name, 'connected' }, connected)
				self:_publish_uplink_state(connected, self.wwan_iface)
				self.svc:obs_event('connection_changed', { modem = self.name, connected = connected })
			end

			if err and err ~= "" then
				local delay = retry_timeout or DEFAULT_RETRY_TIMEOUT
				backoff = fibers.now() + delay
				self.svc:obs_log('error',
					{
						what = 'autoconnect_failed',
						modem = self.name,
						state = current_state,
						err = err,
							retry_after = delay
					})
			else
				backoff = retry_timeout or math.huge
				if mode_change_backoff > fibers.now() then backoff = math.min(backoff, mode_change_backoff) end
			end
		end
	end

	state_sub:unsubscribe()
	sim_state_sub:unsubscribe()
end

---@param parent_scope Scope
---@return boolean
---@return string
function GsmModem:start(parent_scope)
	if self.scope then
		return true, ""
	end

	if self.config_pulse:is_closed() then
		self.config_pulse = pulse.new()
	end

	local child, err = parent_scope:child()
	if not child then
		return false, err or "failed to create modem scope"
	end

	self.scope = child

	child:finally(function()
		self.svc:obs_log('debug', { what = 'modem_scope_closed', modem = self.name })
	end)

	local ok, spawn_err = child:spawn(function()
		self:_metrics_loop()
	end)
	if not ok then
		return false, spawn_err or "failed to spawn metrics loop"
	end

	ok, spawn_err = child:spawn(function()
		self:_autoconnect_loop()
	end)
	if not ok then
		return false, spawn_err or "failed to spawn autoconnect loop"
	end

	return true, ""
end

---@param reason string?
---@param close_pulse boolean?
---@return nil
function GsmModem:stop(reason, close_pulse, clear_state)
	self.pending_apn_success = nil
	if not self.scope then
		if clear_state == true then self.domain:clear() end
		return
	end

	if close_pulse then
		self.config_pulse:close(reason or 'modem stopped')
	end

	self.scope:cancel(reason or 'modem stopped')
	perform(self.scope:join_op())
	self.scope = nil

	if clear_state == true then
		self.domain:clear()
		return
	end

	if self.name and self.name ~= "" then
		self.connected = false
		self.domain:retain({ 'modem', self.name, 'connected' }, false)
		self:_publish_uplink_state(false, self.wwan_iface)
	end
end

---@class GsmService
---@field name string
local GsmService = {}

---@param conn Connection
---@param opts table?
---@return nil
function GsmService.start(conn, opts)
	opts = opts or {}
	local name = opts.name or 'gsm'
	local heartbeat_s = (type(opts.heartbeat_s) == 'number') and opts.heartbeat_s or 30.0

	local svc = base.new(conn, { name = name, env = opts.env })

	svc:obs_state('boot', { at = svc:wall(), ts = svc:now(), state = 'entered' })
	svc:obs_log('debug', 'service start() entered')
	svc:announce({})
	svc:starting()
	svc:spawn_heartbeat(heartbeat_s, 'tick')

	local current_cfg = {}
	local config_ready = false
	local custom_apns = {}
	local apn_store = nil
	local apn_store_loaded = false
	local apn_store_retry_delay_s = 1.0

	-- Transitional APN bridge. GSM is still on its pre-modern service
	-- architecture; keep this surface deliberately small until GSM is migrated.
	-- UI calls GSM-owned APN RPCs, GSM persists custom APNs through the HAL
	-- control-store, and cfg/gsm only points at the store rather than being edited
	-- by UI. The later GSM migration should move this to config_watch, capability
	-- dependency gating and request_owner/scoped_work handling.

	---@type table<string, GsmModem>
	local modems = {}

	local parent_scope = fibers.current_scope()

	local function apn_store_opts_from_config(cfg)
		local spec = cfg and cfg.apn_store or nil
		if spec ~= nil and type(spec) ~= 'table' then return nil, 'invalid_apn_store_config' end
		spec = spec or {}
		local kind = spec.kind or 'control-store'
		if kind ~= 'control-store' then return nil, 'unsupported_apn_store_kind:' .. tostring(kind) end
		return {
			id = spec.id or spec.store_id or apn_store_control.DEFAULT_ID,
			key = spec.key or apn_store_control.DEFAULT_KEY,
		}, nil
	end

	local function publish_apn_state(extra)
		extra = extra or {}
		local store_desc = apn_store and apn_store:describe() or nil
		local payload = {
			schema = 'devicecode.gsm.apns.custom/1',
			count = #custom_apns,
			records = apn_model.redact_list(custom_apns),
			store = store_desc,
			prototype_admin_network_access = true,
			at = svc:wall(),
		}
		svc:_retain(gsm_topics.custom_apns_state(), payload)
		svc:_retain(gsm_topics.apns_status_state(), {
			schema = 'devicecode.gsm.apns.status/1',
			state = extra.state or 'ready',
			ready = extra.ready ~= false,
			reason = extra.reason,
			store = store_desc,
			count = #custom_apns,
			at = svc:wall(),
		})
	end

	local function publish_gsm_capability()
		svc:_retain(gsm_topics.cap_status('main'), {
			schema = 'devicecode.cap.status/1',
			state = 'available',
			available = true,
			methods = gsm_topics.apn_methods(),
		})
		svc:_retain(gsm_topics.cap_meta('main'), {
			schema = 'devicecode.cap.meta/1',
			class = 'gsm',
			id = 'main',
			methods = gsm_topics.apn_methods(),
		})
	end

	local function open_apn_store_for_config(cfg)
		apn_store_retry_delay_s = 1.0
		local store_opts, err = apn_store_opts_from_config(cfg)
		if not store_opts then
			apn_store = nil
			apn_store_loaded = false
			custom_apns = {}
			svc.custom_apns = custom_apns
			publish_apn_state({ state = 'unavailable', ready = false, reason = err })
			return nil, err
		end
		apn_store = apn_store_control.new(conn, store_opts)
		local records, lerr = perform(apn_store:load_op())
		if not records then
			apn_store_loaded = false
			apn_store_retry_delay_s = 0
			publish_apn_state({ state = 'degraded', ready = false, reason = lerr or 'apn_store_load_failed' })
			return nil, lerr or 'apn_store_load_failed'
		end
		apn_store_loaded = true
		custom_apns = records
		svc.custom_apns = custom_apns
		publish_apn_state({ state = 'ready', ready = true })
		return true, nil
	end

	-- Opens the store as usual, then, where configured and with no APNs saved, imports any
	-- the v0.9 UI saved. This all happens at startup, before APN requests can arrive, so
	-- nothing can overlap it. With APNs saved it does nothing beyond the normal load, and with
	-- none there's nothing a save could lose. It only takes noticeable time if the store or
	-- filesystem isn't answering, and it stops retrying so GSM always starts. No key is
	-- written in that case, so the next start tries again.
	local function open_apn_store_with_v09_import(cfg)
		local store_ok, store_err = open_apn_store_for_config(cfg)
		local spec = cfg.apn_store
		if type(spec) ~= 'table' or spec.import_v09_user_cfg ~= true then return store_ok, store_err end

		local give_up_s = opts.apn_import_give_up_s or APN_IMPORT_GIVE_UP_S
		local function read_op(filename)
			local read_opts, opts_err = cap_sdk.args.new.FilesystemReadOpts(filename)
			if not read_opts then return op.always(nil, opts_err or 'invalid_filesystem_read_opts') end
			return cap_sdk.new_cap_ref(conn, 'fs', 'credentials'):call_control_op('read', read_opts, {
				timeout = math.min(APN_IMPORT_READ_TIMEOUT, give_up_s),
			})
		end

		local deadline = svc:now() + give_up_s
		local retry_delay_s = 1.0
		while true do
			if store_ok and #custom_apns > 0 then return store_ok, store_err end
			local result, err = nil, store_err
			if store_ok then
				result, err = perform(apn_legacy_import.run_op(apn_store, read_op, apn_legacy_import.FILENAMES))
			end
			if result then
				if result.status == 'imported' then
					svc:obs_log('info', { what = 'apn_v09_import_done', imported = result.imported, skipped = result.skipped })
				elseif result.status == 'malformed' then
					svc:obs_log('warn', { what = 'apn_v09_import_malformed_file' })
				elseif (result.skipped or 0) > 0 then
					svc:obs_log('warn', { what = 'apn_v09_import_no_valid_records', skipped = result.skipped })
				end
				return open_apn_store_for_config(cfg)
			end
			local remaining = deadline - svc:now()
			if remaining <= 0 then
				svc:obs_log('warn', { what = 'apn_v09_import_gave_up', err = tostring(err) })
				-- An attempt's save can land even though its reply never arrived.
				return open_apn_store_for_config(cfg)
			end
			svc:obs_log('debug', { what = 'apn_v09_import_retry', err = tostring(err) })
			perform(sleep.sleep_op(math.min(retry_delay_s, remaining)))
			retry_delay_s = math.min(retry_delay_s * 2, APN_IMPORT_MAX_RETRY_S)
			if svc:now() >= deadline then
				svc:obs_log('warn', { what = 'apn_v09_import_gave_up', err = tostring(err) })
				return open_apn_store_for_config(cfg)
			end
			if not store_ok then
				store_ok, store_err = open_apn_store_for_config(cfg)
			end
		end
	end

	local function signal_all_modems()
		for _, modem in pairs(modems) do
			modem:_signal_config_change()
		end
	end

	local function apn_store_retry_op()
		return fibers.run_scope_op(function ()
			if apn_store_retry_delay_s > 0 then
				perform(sleep.sleep_op(apn_store_retry_delay_s))
			end
			if not apn_store then return nil, 'apn_store_unavailable' end
			return perform(apn_store:load_op())
		end):wrap(function (st, rep, records, lerr)
			if st ~= 'ok' then return nil, tostring(records or lerr or rep or 'apn_store_load_failed') end
			return records, lerr
		end)
	end

	local function handle_apn_store_load_result(records, lerr)
		if records then
			apn_store_loaded = true
			custom_apns = records
			svc.custom_apns = custom_apns
			publish_apn_state({ state = 'ready', ready = true })
			svc:obs_log('info', { what = 'apn_store_loaded', count = #custom_apns })
			apn_store_retry_delay_s = 1.0
			signal_all_modems()
			return true, nil
		end
		publish_apn_state({ state = 'degraded', ready = false, reason = lerr or 'apn_store_load_failed' })
		if apn_store_retry_delay_s <= 0 then
			apn_store_retry_delay_s = 1.0
		else
			apn_store_retry_delay_s = math.min(apn_store_retry_delay_s * 2, 10.0)
		end
		return nil, lerr or 'apn_store_load_failed'
	end

	local function replace_custom_apns(records)
		if not apn_store then return nil, 'apn_store_unavailable' end
		if not apn_store_loaded then return nil, 'apn_store_not_ready' end
		local list, lerr = apn_model.normalise_list(records)
		if not list then return nil, lerr end
		local saved, serr = perform(apn_store:save_op(list))
		if not saved then
			publish_apn_state({ state = 'degraded', ready = false, reason = serr or 'apn_store_save_failed' })
			return nil, serr or 'apn_store_save_failed'
		end
		custom_apns = saved
		svc.custom_apns = custom_apns
		publish_apn_state({ state = 'ready', ready = true })
		signal_all_modems()
		return copy(custom_apns), nil
	end

	local function handle_apn_request(method, payload)
		if method == 'list-custom-apns' then
			if not apn_store_loaded then return false, 'apn_store_not_ready' end
			return true, copy(custom_apns)
		elseif method == 'replace-custom-apns' then
			local records, perr = apn_model.list_from_payload(payload or {})
			if not records then return false, perr end
			local saved, err = replace_custom_apns(records)
			if not saved then return false, err end
			return true, saved
		elseif method == 'add-custom-apn' then
			local rec, rerr = apn_model.normalise_record((payload and (payload.record or payload)) or {})
			if not rec then return false, rerr end
			local next_list = copy(custom_apns)
			next_list[#next_list + 1] = rec
			local saved, err = replace_custom_apns(next_list)
			if not saved then return false, err end
			return true, saved
		elseif method == 'delete-custom-apn' then
			local idx = tonumber(payload and payload.index)
			if not idx or idx < 1 or idx % 1 ~= 0 or idx > #custom_apns then return false, 'invalid_index' end
			local next_list = copy(custom_apns)
			table.remove(next_list, idx)
			local saved, err = replace_custom_apns(next_list)
			if not saved then return false, err end
			return true, saved
		end
		return false, 'unsupported_apn_method:' .. tostring(method)
	end

	local function bind_apn_endpoints()
		local endpoints = {}
		local function cleanup()
			for _, ep in pairs(endpoints) do bus_cleanup.unbind(conn, ep) end
		end
		parent_scope:finally(cleanup)
		for _, method in ipairs(gsm_topics.apn_methods()) do
			local method_name = method
			local ep, err = bus_cleanup.bind(conn, gsm_topics.rpc(method_name, 'main'), { queue_len = 16 })
			if not ep then return nil, err or ('bind_failed:' .. method_name) end
			endpoints[method_name] = ep
			local ok, spawn_err = parent_scope:spawn(function ()
				while true do
					local req = perform(ep:recv_op())
					if req == nil then return end
					local ok_req, value = handle_apn_request(method_name, req.payload)
					if type(req.reply) == 'function' then
						req:reply({ ok = ok_req == true, reason = value })
					end
				end
			end)
			if not ok then return nil, spawn_err or ('apn_endpoint_spawn_failed:' .. method_name) end
		end
		return true, nil
	end

	parent_scope:finally(function()
		for _, modem in pairs(modems) do
			modem:stop(nil, true, true)
		end
		local _, primary = fibers.current_scope():status()
		svc:lifecycle('stopped', { ready = false, reason = tostring(primary or 'scope_exit') })
		svc:obs_log('debug', 'service stopped')
	end)

	local function ensure_modem(cap)
		local id = cap.id
		local modem = modems[id]
		if modem then
			return modem
		end

		modem = GsmModem.new(cap, svc)
		modem.summary_fn = function(reason) log_gsm_summary(svc, modems, reason) end
		modems[id] = modem

		local device, device_err = modem_get_field(cap, 'device', REQUEST_TIMEOUT)
		if device_err ~= "" then
			svc:obs_log('debug', { what = 'device_lookup_failed', modem = tostring(id), err = device_err })
		else
			modem.device = tostring(device or "")
		end

		local cfg, modem_name, _ = get_modem_config(current_cfg, id, modem.device)
		modem:apply_config(cfg, modem_name)
		log_modem_detected(modem, {})

		local ok, err = modem:start(parent_scope)
		if ok then
			log_modem_lifecycle(modem, 'modem_added')
		else
			svc:obs_log('error', { what = 'modem_start_failed', modem = tostring(id), err = err })
		end

		return modem
	end

	local function remove_modem(id)
		local modem = modems[id]
		if not modem then
			return
		end
		modem:stop('modem removed', true, true)
		modems[id] = nil
		log_modem_lifecycle(modem, 'modem_removed')
		log_gsm_summary(svc, modems, 'modem_removed')
	end

	local cfg_sub = conn:subscribe(t_cfg(name))

	while not config_ready do
		local which, msg, err = perform(op.named_choice({
			cfg = cfg_sub:recv_op(),
			timeout = sleep.sleep_op(REQUEST_TIMEOUT),
		}))

		if which == 'timeout' then
			svc:obs_log('warn', { what = 'waiting_for_config' })
		else
			if not msg then
				svc:obs_log('warn', { what = 'config_sub_closed', err = tostring(err) })
				return
			end
			local cfg_data = msg.payload and msg.payload.data
			if not is_plain_table(cfg_data) then
				svc:obs_log('warn', { what = 'invalid_config_payload' })
			else
				local cfg, cfg_err = normalize_config(cfg_data)
				if cfg_err ~= "" then
					svc:obs_log('warn', { what = 'invalid_config', err = cfg_err })
				else
					current_cfg = cfg
					svc._gsm_expected_roles = derive_expected_roles(cfg)
					config_ready = true
				end
			end
		end
	end

	if opts.successful_apn_cache ~= false then
		local cache = apn_cache_model.new()
		svc.successful_apn_cache = cache
		local cache_store = opts.successful_apn_cache_store or apn_cache_store.new(conn, {
			control_store_id = (current_cfg.apn_store or {}).id or (current_cfg.apn_store or {}).store_id or 'gsm',
		})
		assert(parent_scope:spawn(function()
			cache:run(cache_store, function(level, what, fields)
				local payload = fields or {}
				payload.what = what
				svc:obs_log(level, payload)
			end)
		end))
	end

	local store_ok, store_err = open_apn_store_with_v09_import(current_cfg)
	if not store_ok then
		svc:obs_log('warn', { what = 'apn_store_unavailable', err = tostring(store_err) })
	end

	local endpoints_ok, endpoints_err = bind_apn_endpoints()
	if not endpoints_ok then
		svc:obs_log('error', { what = 'apn_endpoint_bind_failed', err = tostring(endpoints_err) })
		error(endpoints_err or 'apn_endpoint_bind_failed', 0)
	end
	publish_gsm_capability()

	local modem_cap_sub = conn:subscribe({ 'cap', 'modem', '+', 'state' })

	svc:obs_event('config_applied', {})
	svc:running()
	svc:obs_log('debug', 'service running')

	while true do
		local choices = {
			cap = modem_cap_sub:recv_op(),
			cfg = cfg_sub:recv_op(),
		}
		if apn_store and not apn_store_loaded then
			choices.apn_store_retry = apn_store_retry_op()
		end

		local modem_fault_ops = {}
		for id, modem in pairs(modems) do
			table.insert(modem_fault_ops, modem.scope:fault_op():wrap(function(_, pr)
				return { id = id, primary = pr }
			end))
		end

		if #modem_fault_ops > 0 then
			choices.modem_fault = op.choice(unpack(modem_fault_ops))
		end

		local which, msg, err = perform(op.named_choice(choices))

		if not msg and which ~= 'apn_store_retry' then
			svc:obs_log('debug', { what = 'subscription_closed', err = tostring(err) })
			return
		end

		if which == 'cap' then
			local id = msg.topic and msg.topic[3]
			if msg.payload == 'added' then
				ensure_modem(cap_sdk.new_cap_ref(conn, 'modem', id))
			elseif msg.payload == 'removed' then
				remove_modem(id)
			else
				svc:obs_log('debug',
					{ what = 'unknown_modem_state', modem = tostring(id), state = tostring(msg.payload) })
			end
		elseif which == 'modem_fault' then
			local modem = modems[msg.id]
			if modem then
				svc:obs_log('debug',
					{ what = 'modem_scope_faulted', modem = tostring(msg.id), err = tostring(msg.primary) })
				modem:stop()
			end
		elseif which == 'apn_store_retry' then
			local _, retry_err = handle_apn_store_load_result(msg, err)
			if retry_err then
				svc:obs_log('debug', { what = 'apn_store_retry_failed', err = tostring(retry_err) })
			end
		elseif which == 'cfg' then
			local cfg_data = msg.payload and msg.payload.data
			if not is_plain_table(cfg_data) then
				svc:obs_log('debug', { what = 'invalid_config_payload' })
			else
				local updated_cfg, cfg_err = normalize_config(cfg_data)
				if cfg_err ~= "" then
					svc:obs_log('debug', { what = 'invalid_config', err = cfg_err })
				else
					current_cfg = updated_cfg
					svc._gsm_expected_roles = derive_expected_roles(updated_cfg)
					local apn_reload_ok, apn_reload_err = open_apn_store_for_config(current_cfg)
					if not apn_reload_ok then
						svc:obs_log('warn', { what = 'apn_store_reload_failed', err = tostring(apn_reload_err) })
					end
					for id, modem in pairs(modems) do
						local modem_cfg, modem_name, _ = get_modem_config(current_cfg, id, modem.device)
						modem:apply_config(modem_cfg, modem_name)
						modem:stop('config change')
						modem:start(parent_scope)
					end
				end
			end
		end
	end
end

GsmService._test = {
	normalize_config = normalize_config,
	get_modem_config = get_modem_config,
	wait_for_connection = wait_for_connection,
	GsmModem = GsmModem,
	build_sim_payload = build_sim_payload,
	derive_access_tech = derive_access_tech,
	merge_info_snapshot = merge_info_snapshot,
	select_canonical_signal = select_canonical_signal,
	select_signal_for_bars = select_signal_for_bars,
	uplink_state_for_modem = uplink_state_for_modem,
}

return GsmService
