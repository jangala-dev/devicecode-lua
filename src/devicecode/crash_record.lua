-- devicecode/crash_record.lua
--
-- Carries the reason for a devicecode exit across the restart, so the next
-- process can send it to the cloud. Logs are in RAM and the reason would
-- otherwise be lost at the next reboot.
--
-- The record lives in tmpfs, which survives a process restart but not a reboot.
-- Every operation reads and rewrites the file, because main and the metrics
-- service each hold their own store. Nothing here may stop devicecode running,
-- so all failures are swallowed.
--
-- A record is one of:
--   service_failed  a service failed, returned or was cancelled unexpectedly
--   boot_failed     a service could not be loaded or started
--   main_error      an error reached the top without an earlier record
--   signal          a deliberate stop (no log is kept)
--   unknown_exit    the previous process ended without writing anything, so it
--                   was killed; the system log is kept as the only evidence

local cjson  = require 'cjson.safe'
local exec   = require 'fibers.io.exec'
local fibers = require 'fibers'
local op     = require 'fibers.op'
local sleep  = require 'fibers.sleep'
local time   = require 'fibers.utils.time'

local M = {}

M.DEFAULT_PATH     = '/tmp/devicecode-crash.json'
M.MAX_REASON       = 200
M.MAX_LOG          = 2048
M.MAX_LINE         = 200
M.RING_LINES       = 20
M.FULL_LOG_CRASHES = 3   -- crashes per boot that keep a log, for metered SIMs
M.MAX_PENDING      = 5
M.SEND_INTERVAL_S  = 600 -- between sends once past the first crashes, and the longest wait to retry
M.RETRY_MIN_S      = 30  -- first wait after a failed send, doubling each time
M.LOGREAD_TIMEOUT_S = 5
M.MAX_SCAN         = 8192 -- the most text redact will look at

local SENSITIVE_KEY_PARTS = {
	apikey = true, auth = true, authorization = true, credential = true, credentials = true,
	hostname = true, iccid = true, imei = true, key = true, mac = true, pass = true,
	passwd = true, password = true, psk = true, salt = true, secret = true, token = true,
	user = true, username = true,
}

local LOG_LEVELS = { info = true, warn = true, error = true, fatal = true }

-- Already shown, or not useful in one line of a log.
local SKIP_FIELDS = {
	at = true, level = true, message = true, service = true, summary = true,
	t = true, ts = true, what = true,
}

local function is_sensitive_key(key)
	for part in tostring(key):lower():gmatch('[^_%-%.]+') do
		if SENSITIVE_KEY_PARTS[part] then return true end
	end
	return false
end

--- Mask a line from its first sensitive key onwards. Trying to find where a value
--- ends misses nested JSON and escaped quotes, and a lost bit of context is a small
--- price. Linear in the length of the line.
local function redact_line(line)
	local pos = 1
	while true do
		local s, e = line:find('[%w_%-%.]+', pos)
		if not s then return line end
		local key = line:sub(s, e)
		if is_sensitive_key(key) then
			local _, sep_end = line:find('^[\\"\']*%s*[=:]', e + 1)
			if not sep_end and key:sub(1, 1) == '-' and line:find('^%s+%S', e + 1) then
				sep_end = e -- a command line flag such as --password value
			end
			if sep_end then return line:sub(1, sep_end) .. ' [redacted]' end
		end
		pos = e + 1
	end
end

--- Remove secrets and identifiers from one record of free text. Newlines are treated
--- as spaces, so a sensitive key also hides any continuation lines. Input is bounded
--- because this runs on the scheduler. Apply size limits to the result, not the input:
--- recognising a secret needs all of it, and masking can lengthen the text.
---@param text string
---@return string
function M.redact(text)
	text = tostring(text):sub(1, M.MAX_SCAN):gsub('[\r\n]+', ' ')
	-- Any URL authority with a password or a port, whether or not the @ is in view.
	text = text:gsub('://[^/%s]*', function(authority)
		if authority:find('[:@]', 4) then return '://[redacted]' end
		return authority
	end)
	text = text:gsub('([Tt]hing%s+)%S+', '%1[redacted]')
	text = text:gsub('([Bb]earer%s+)%S+', '%1[redacted]')
	text = redact_line(text)
	text = text:gsub('%x%x[:%-]%x%x[:%-]%x%x[:%-]%x%x[:%-]%x%x[:%-]%x%x', '[mac]')
	text = text:gsub('%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x', '[uuid]')
	text = text:gsub('%d+', function(digits)
		if #digits >= 14 then return '[id]' end
		return digits
	end)
	return text
end

local function format_log_line(mono, service, level, payload)
	local parts = { string.format('%.0f %s %s', mono, tostring(service), tostring(level)) }
	if type(payload) ~= 'table' then
		parts[#parts + 1] = tostring(payload)
	else
		if payload.what ~= nil then parts[#parts + 1] = tostring(payload.what) end
		local text = payload.summary or payload.message
		if text ~= nil then parts[#parts + 1] = tostring(text) end

		local keys = {}
		for k, v in pairs(payload) do
			local tv = type(v)
			if type(k) == 'string' and not SKIP_FIELDS[k]
				and (tv == 'string' or tv == 'number' or tv == 'boolean') then
				keys[#keys + 1] = k
			end
		end
		table.sort(keys)
		for _, k in ipairs(keys) do
			local value = is_sensitive_key(k) and '[redacted]' or tostring(payload[k])
			parts[#parts + 1] = k .. '=' .. value
		end
	end
	return M.redact(table.concat(parts, ' ')):sub(1, M.MAX_LINE)
end

--- The newest whole lines that fit.
local function keep_tail(text, max)
	if #text <= max then return text end
	local tail = text:sub(-max)
	local newline = tail:find('\n', 1, true)
	return newline and tail:sub(newline + 1) or ''
end

--- The lines of the system log worth keeping when a process was killed. The kernel
--- says why it killed it, and procd what it did next. Other daemons' logs could hold
--- anything, and multi-line text can't be redacted one line at a time. The register
--- dump after a user fault is kern.debug, and would push the line that names the
--- fault out of the kept tail.
local function kernel_lines(text)
	local kept = {}
	for line in keep_tail(tostring(text), M.MAX_SCAN):gmatch('[^\n]+') do
		-- The first facility.level on the line, then the process that logged it.
		local facility, level, process = line:match('(%a+)%.(%a+)%s+([^%s:%[]+)')
		if (facility == 'kern' and level ~= 'debug') or process == 'procd' then
			kept[#kept + 1] = M.redact(line):sub(1, M.MAX_LINE)
		end
	end
	return table.concat(kept, '\n')
end

local function read_boot_id()
	local f = io.open('/proc/sys/kernel/random/boot_id', 'r')
	if not f then return 'unknown' end
	local id = f:read('*l')
	f:close()
	return id or 'unknown'
end

--- Must run in a fiber.
local function read_system_log()
	local cmd = exec.command { 'logread', '-l', '40', stdin = 'null', stdout = 'pipe', stderr = 'null' }
	local which, output = fibers.perform(op.named_choice({
		done    = cmd:output_op(),
		timeout = sleep.sleep_op(M.LOGREAD_TIMEOUT_S),
	}))
	if which == 'done' and type(output) == 'string' then return output end
	return ''
end

local Store = {}
Store.__index = Store

---@param opts? { path: string?, boot_id: string?, monotonic: function?, read_system_log: function? }
function M.new(opts)
	opts = opts or {}
	return setmetatable({
		path            = opts.path or os.getenv('DEVICECODE_CRASH_FILE') or M.DEFAULT_PATH,
		boot_id         = opts.boot_id or read_boot_id(),
		monotonic       = opts.monotonic or time.monotonic,
		read_system_log = opts.read_system_log or read_system_log,
		ring            = {},
	}, Store)
end

local function finite(v)
	return type(v) == 'number' and v == v and v > -math.huge and v < math.huge
end

-- Counters stay well inside what cjson writes back exactly (14 significant digits).
local MAX_COUNT = 2 ^ 31

local function whole(v)
	return finite(v) and v >= 0 and v < MAX_COUNT and math.floor(v) == v
end

local function count(v)
	return whole(v) and v or 0
end

local RECORD_TEXT = { kind = M.MAX_REASON, service = M.MAX_REASON, status = M.MAX_REASON,
	reason = M.MAX_REASON, log = M.MAX_LOG }

--- A record from file, in the shape add() writes, or nil. The file is only JSON, so
--- anything else in it must not reach the sender.
local function clean_record(rec)
	if type(rec) ~= 'table' or not whole(rec.seq) or rec.seq < 1 then return nil end
	-- Seconds since boot: anything negative or past about 68 years isn't real.
	if not finite(rec.mono) or rec.mono < 0 or rec.mono >= MAX_COUNT then return nil end
	local out = { seq = rec.seq, mono = rec.mono }
	for field, max in pairs(RECORD_TEXT) do
		if type(rec[field]) == 'string' then out[field] = rec[field]:sub(1, max) end
	end
	return out
end

function Store:load()
	local state
	local f = io.open(self.path, 'r')
	if f then
		state = cjson.decode(f:read('*a') or '')
		f:close()
	end
	if type(state) ~= 'table' or state.boot_id ~= self.boot_id or type(state.pending) ~= 'table' then
		return { boot_id = self.boot_id, seq = 0, crashes = 0, pending = {}, next_send = 0 }
	end

	local out = {
		boot_id  = self.boot_id,
		seq      = count(state.seq),
		crashes  = count(state.crashes),
		failures = count(state.failures),
		running  = state.running == true,
		recorded = state.recorded == true,
		pending  = {},
	}
	for _, rec in ipairs(state.pending) do
		rec = clean_record(rec)
		if rec and #out.pending < M.MAX_PENDING then
			out.pending[#out.pending + 1] = rec
			if rec.seq > out.seq then out.seq = rec.seq end
		end
	end
	out.next_send = finite(state.next_send) and state.next_send or 0
	return out
end

function Store:save(state)
	local tmp = self.path .. '.tmp'
	local f = io.open(tmp, 'w')
	if not f then return end
	local ok = f:write(cjson.encode(state))
	f:close()
	if ok then os.rename(tmp, self.path) else os.remove(tmp) end
end

--- Add a record for this run, with log_text already redacted. The first record of a
--- run wins.
function Store:add(state, fields, log_text)
	-- Only a damaged file gets this far, so drop what it held rather than lose new records.
	if state.seq + 1 >= MAX_COUNT then
		state.seq, state.pending = 0, {}
	end
	state.seq = state.seq + 1
	local rec = {
		seq     = state.seq,
		kind    = fields.kind,
		service = fields.service,
		status  = fields.status,
		mono    = self.monotonic(),
		reason  = M.redact(fields.reason or ''):sub(1, M.MAX_REASON),
	}
	if log_text then
		state.crashes = state.crashes + 1
		if state.crashes <= M.FULL_LOG_CRASHES and log_text ~= '' then
			rec.log = keep_tail(log_text, M.MAX_LOG)
		end
	end
	state.pending[#state.pending + 1] = rec
	-- Keep the first crashes, which have logs, and the newest. seq still shows the count.
	while #state.pending > M.MAX_PENDING do
		table.remove(state.pending, M.FULL_LOG_CRASHES + 1)
	end
	state.recorded = true
end

local function guarded(fn)
	return function(...)
		local ok, a = pcall(fn, ...)
		if ok then return a end
		return nil
	end
end

--- Call once at process start, in a fiber. Reports a previous process that ended
--- without a record.
Store.begin_run = guarded(function(self)
	local state = self:load()
	if state.running and not state.recorded then
		self:add(state, {
			kind   = 'unknown_exit',
			reason = 'previous process ended without a record',
		}, kernel_lines(self.read_system_log()))
	end
	state.running  = true
	state.recorded = false
	self:save(state)
end)

--- Keep a recent log line, ready for a crash record.
Store.note_log = guarded(function(self, service, level, payload)
	if not LOG_LEVELS[level] then return end
	local ring = self.ring
	ring[#ring + 1] = format_log_line(self.monotonic(), service, level, payload)
	if #ring > M.RING_LINES then table.remove(ring, 1) end
end)

local function record_once(self, fields, log_text)
	local state = self:load()
	if state.recorded then return end
	self:add(state, fields, log_text)
	self:save(state)
end

---@param fields { service: string, status: string, primary: any }
Store.record_failure = guarded(function(self, fields)
	record_once(self, {
		kind    = 'service_failed',
		service = fields.service,
		status  = fields.status,
		reason  = tostring(fields.primary),
	}, table.concat(self.ring, '\n'))
end)

---@param fields { service: string?, what: string, err: any }
Store.record_boot_failure = guarded(function(self, fields)
	record_once(self, {
		kind    = 'boot_failed',
		service = fields.service,
		status  = fields.what,
		reason  = tostring(fields.err),
	}, table.concat(self.ring, '\n'))
end)

Store.record_error = guarded(function(self, err)
	record_once(self, { kind = 'main_error', reason = tostring(err) }, table.concat(self.ring, '\n'))
end)

Store.record_signal = guarded(function(self, reason)
	record_once(self, { kind = 'signal', reason = tostring(reason) }, nil)
end)

--- The next record to send, unless sending must wait.
---@param now number monotonic seconds
---@return table? record
Store.next_pending = guarded(function(self, now)
	local state = self:load()
	if now < (state.next_send or 0) then return nil end
	return state.pending[1]
end)

--- When the next record may be sent: 0 means now, and nil means nothing is waiting.
---@return number? monotonic seconds
Store.next_send_at = guarded(function(self)
	local state = self:load()
	if not state.pending[1] then return nil end
	return state.next_send or 0
end)

--- The cloud accepted this record. mono, when given, must match too, because numbering
--- starts again after a damaged file and a seq can then be reused.
Store.mark_sent = guarded(function(self, seq, now, mono)
	local state = self:load()
	for i, rec in ipairs(state.pending) do
		if rec.seq == seq and (mono == nil or rec.mono == mono) then
			table.remove(state.pending, i)
			break
		end
	end
	state.next_send = (seq > M.FULL_LOG_CRASHES) and (now + M.SEND_INTERVAL_S) or 0
	state.failures = 0
	self:save(state)
end)

--- The send failed: keep the record and try again later. The first attempt is often made
--- while the network is still coming up after a restart, so start with a short wait.
Store.mark_failed = guarded(function(self, now)
	local state = self:load()
	state.failures = (state.failures or 0) + 1
	state.next_send = now + math.min(M.RETRY_MIN_S * 2 ^ (state.failures - 1), M.SEND_INTERVAL_S)
	self:save(state)
end)

return M
