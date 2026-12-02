-- Successful APN preferences are hints over today's eligible candidates, never
-- an alternate source of APN settings or credentials.
local json = require 'cjson.safe'
local tablex = require 'shared.table'
local pulse = require 'fibers.pulse'
local fibers = require 'fibers'
local sleep = require 'fibers.sleep'
local M = { LIMIT = 64, MAX_BYTES = 65536, SCHEMA = 'devicecode.gsm.successful-apns/1' }
local Cache = {}
Cache.__index = Cache

local function text(v, max)
	return type(v) == 'string' and #v > 0 and #v <= (max or 256)
end

function M.context(iccid, mcc, mnc, imsi, spn, gid1)
	if not text(iccid, 32) or not iccid:match('^%d+$') then return nil end
	if not text(mcc, 3) or not mcc:match('^%d%d%d$') then return nil end
	if type(mnc) ~= 'string' or not mnc:match('^%d%d?%d?$') then return nil end
	if #mnc == 1 then mnc = '0' .. mnc end
	for _, value in pairs({ imsi = imsi, spn = spn, gid1 = gid1 }) do
		if value ~= nil and not text(value) then return nil end
	end
	return { iccid = iccid, selector = assert(json.encode({ mcc, mnc, imsi or false, spn or false, gid1 or false })) }
end

local function valid(record)
	return type(record) == 'table' and text(record.iccid, 32) and record.iccid:match('^%d+$')
		and text(record.selector, 1024) and text(record.name) and text(record.apn)
		and type(record.rank) == 'number' and record.rank % 1 == 0 and record.rank >= 1 and record.rank <= 4
end

function M.decode(body)
	if body == nil then return {} end
	if type(body) ~= 'string' or #body > M.MAX_BYTES then return nil, 'invalid_cache_size' end
	local payload = json.decode(body)
	if type(payload) ~= 'table' or payload.schema ~= M.SCHEMA or type(payload.records) ~= 'table'
		or not tablex.is_array(payload.records) or #payload.records > M.LIMIT then return nil, 'invalid_cache' end
	local records, seen = {}, {}
	for _, record in ipairs(payload.records) do
		if not valid(record) or seen[record.iccid] then return nil, 'invalid_cache_record' end
		seen[record.iccid] = true
		-- Whitelist fields; never import credentials or arbitrary cache data.
		records[#records + 1] = { iccid = record.iccid, selector = record.selector,
			name = record.name, apn = record.apn, rank = record.rank }
	end
	return records
end

function M.new()
	return setmetatable({ records = {}, touched = {}, version = 0, changed = pulse.new() }, Cache)
end

function Cache:merge(records)
	local merged = {}
	for _, record in ipairs(records) do
		if not self.touched[record.iccid] then merged[#merged + 1] = tablex.deep_copy(record) end
	end
	for _, record in ipairs(self.records) do merged[#merged + 1] = record end
	self.records = merged
	self:_bound()
	self.loaded = true
	self.touched = {}
end

function Cache:encode()
	return assert(json.encode({ schema = M.SCHEMA, records = self.records }))
end

function Cache:_bound()
	while #self.records > M.LIMIT or #self:encode() > M.MAX_BYTES do table.remove(self.records, 1) end
end

function Cache:forget(context, name)
	if not context then return end
	for i, record in ipairs(self.records) do
		if record.iccid == context.iccid and record.selector == context.selector
			and (name == nil or record.name == name) then
			table.remove(self.records, i)
			if not self.loaded then self.touched[context.iccid] = true end
			self.version = self.version + 1
			self.changed:signal()
			return
		end
	end
end

function Cache:remember(context, ranking, apn)
	if not context or not text(apn and apn.apn) then return end
	local record = { iccid = context.iccid, selector = context.selector, name = ranking.name,
		apn = apn.apn, rank = ranking.rank }
	if not valid(record) then return end
	for i, old in ipairs(self.records) do
		if old.iccid == record.iccid then
			if tablex.deep_equal(old, record) then return end
			table.remove(self.records, i)
			break
		end
	end
	self.records[#self.records + 1] = record
	self:_bound()
	if not self.loaded then self.touched[context.iccid] = true end
	self.version = self.version + 1
	self.changed:signal()
end

function Cache:prefer(context, apns, rankings, cutoff)
	if not context then return rankings end
	local saved
	for _, record in ipairs(self.records) do
		if record.iccid == context.iccid and record.selector == context.selector then saved = record; break end
	end
	if not saved or saved.rank == 1 or saved.rank > cutoff then return rankings end
	local index, first
	for i, rank in ipairs(rankings) do
		if rank.rank == saved.rank then first = first or i end
		if rank.name == saved.name and rank.rank == saved.rank and apns[rank.name]
			and apns[rank.name].apn == saved.apn then index = i end
	end
	if not index then return rankings end
	if index == first then return rankings, saved.name end
	local result = tablex.deep_copy(rankings)
	table.insert(result, first, table.remove(result, index))
	return result, saved.name
end

-- One service-owned worker serializes snapshots from both modems. Neither cache
-- loading nor flash I/O is awaited by the modem's connection loop.
function Cache:run(store, log)
	fibers.current_scope():finally(function() store:terminate('GSM cache stopped') end)
	local saved, delay, warned = 0, 1, false
	while true do
		local seen = self.changed:version()
		local err
		if not self.loaded then
			local body
			body, err = fibers.perform(store:load_op())
			if not err then
				local records, decode_err = M.decode(body)
				if decode_err then log('warn', 'apn_cache_corrupt') end
				self:merge(records or {})
				self.persisted_version = 0
				log('debug', 'apn_cache_loaded', { version = 0 })
			end
		end
		if self.loaded and self.version ~= saved then
			local version = self.version
			local wrote
			wrote, err = fibers.perform(store:save_op(self:encode()))
			if wrote then
				saved, self.persisted_version = version, version
				log('debug', 'apn_cache_persisted', { version = version })
			end
		end
		if err then
			if not warned then log('warn', 'apn_cache_unavailable'); warned = true end
			sleep.sleep(delay)
			delay = math.min(delay * 2, 30)
		else
			delay, warned = 1, false
			if self.version == saved then self.changed:changed(seen) end
		end
	end
end

M.Cache = Cache
return M
