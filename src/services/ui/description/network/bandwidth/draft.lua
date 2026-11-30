-- Pure, deterministic canonical-policy operations shared by contract tests and
-- the Devicecode UI description compiler. Not an authorisation service.
-- A future browser adapter must implement/test the same registered operations;
-- the server independently validates all submitted Intent.
local M = {}
local caps_default = require 'services.ui.description.network.bandwidth.capabilities'

local function fail(reason) error('bandwidth draft: ' .. reason, 0) end
local function require_int(v, min, max, path)
    if type(v) ~= 'number' or v ~= v or v % 1 ~= 0 or v < min or v > max then
        fail(path .. ' out of range')
    end
    return v
end
local function clone(v)
    if type(v) ~= 'table' then return v end
    local t = {}
    for k, x in pairs(v) do t[k] = clone(x) end
    return t
end
local function ceil_div(n, d) return math.floor((n + d - 1) / d) end
local function tokens_for_rate(rate, caps)
    local b = caps.standard_burst
    return math.max(b.minimum_htb_token_bytes, ceil_div(rate * b.upload_scheduler_window_ms, 8000))
end
local function set_download_standard(download, caps)
    local b = caps.standard_burst
    local r = download.sustained_bps
    download.burst_mode = 'standard'
    download.peak_bps = r * b.peak_multiplier
    download.excess_budget_bits = (download.peak_bps - r) * b.duration_ms / 1000
    download.burst_budget_bytes = ceil_div(download.excess_budget_bits, 8)
    download.target_peak_duration_ms = b.duration_ms
end
local function set_download_disabled(download, caps)
    download.burst_mode = 'disabled'
    download.peak_bps = download.sustained_bps
    download.burst_budget_bytes = tokens_for_rate(download.sustained_bps, caps)
    download.excess_budget_bits = nil
    download.target_peak_duration_ms = nil
end
local function valid_range(rate, caps, path)
    return require_int(rate, caps.rate_control.min_bps, caps.rate_control.max_bps, path)
end
local function only_keys(t, names, path)
    if type(t) ~= 'table' or getmetatable(t) ~= nil then fail(path .. ': expected plain table') end
    local allowed = {}
    for _, name in ipairs(names) do allowed[name] = true end
    for key in pairs(t) do if not allowed[key] then fail(path .. ': unsupported field ' .. tostring(key)) end end
end
local function validate_policy(p, caps)
    if type(p) ~= 'table' or p.schema ~= caps.policy_schema or p.scope ~= 'ip-host' or p.mode ~= 'budgeted_peak' then
        fail('unsupported policy shape or mode')
    end
    only_keys(p, {'schema','scope','mode','preset_id','download','upload','queue','aggregate'}, 'policy')
    if type(p.download) ~= 'table' or type(p.upload) ~= 'table' or type(p.queue) ~= 'table' then
        fail('missing shaping direction or queue')
    end
    for _, dir in ipairs({'download', 'upload'}) do
        local d = p[dir]
        if dir == 'download' then
            only_keys(d, {'sustained_bps','peak_bps','burst_budget_bytes','burst_mode','excess_budget_bits','target_peak_duration_ms'}, 'download')
        else
            only_keys(d, {'sustained_bps','peak_bps','burst_budget_bytes','speed_burst'}, 'upload')
        end
        valid_range(d.sustained_bps, caps, dir .. '.sustained_bps')
        require_int(d.peak_bps, d.sustained_bps, caps.rate_control.max_peak_bps, dir .. '.peak_bps')
        require_int(d.burst_budget_bytes, 1, 999999999, dir .. '.burst_budget_bytes')
    end
    only_keys(p.queue, {'discipline','parameters'}, 'queue')
    if p.queue.discipline ~= 'fq_codel' or type(p.queue.parameters) ~= 'table' then fail('unsupported queue discipline') end
    only_keys(p.queue.parameters, {'flows','limit','memory_limit','target','interval'}, 'queue.parameters')
    for _, field in ipairs({'flows','limit'}) do
        require_int(p.queue.parameters[field], 1, 100000000, 'queue.' .. field)
    end
    for _, field in ipairs({'memory_limit','target','interval'}) do
        if type(p.queue.parameters[field]) ~= 'string' or not p.queue.parameters[field]:match('^%d+[%a]+$') then
            fail('queue.' .. field .. ' invalid value')
        end
    end
    if p.upload.peak_bps ~= p.upload.sustained_bps or p.upload.speed_burst ~= false then
        fail('upload speed bursts are unsupported')
    end
    if p.upload.burst_budget_bytes ~= tokens_for_rate(p.upload.sustained_bps, caps) then
        fail('upload scheduler token budget mismatch')
    end
    local d = p.download
    if d.burst_mode == 'standard' then
        local expected = clone(d)
        set_download_standard(expected, caps)
        if d.peak_bps ~= expected.peak_bps or d.burst_budget_bytes ~= expected.burst_budget_bytes
            or d.excess_budget_bits ~= expected.excess_budget_bits or d.target_peak_duration_ms ~= expected.target_peak_duration_ms then
            fail('standard burst derivation mismatch')
        end
    elseif d.burst_mode == 'disabled' then
        local expected = clone(d)
        set_download_disabled(expected, caps)
        if d.peak_bps ~= expected.peak_bps or d.burst_budget_bytes ~= expected.burst_budget_bytes then
            fail('disabled burst derivation mismatch')
        end
    elseif d.burst_mode == 'custom' then
        if not caps.supported.custom_burst_write then fail('custom burst unsupported') end
        if d.excess_budget_bits ~= nil or d.target_peak_duration_ms ~= nil then
            fail('custom burst cannot claim standard duration')
        end
    else fail('unsupported burst mode') end
    if p.aggregate ~= nil then
        only_keys(p.aggregate, {'download','upload'}, 'aggregate')
        for _, dir in ipairs({'download', 'upload'}) do
            if p.aggregate[dir] ~= nil then
                local v = p.aggregate[dir]
                only_keys(v, {'limit_bps'}, 'aggregate.' .. dir)
                if v.limit_bps ~= nil then valid_range(v.limit_bps, caps, 'aggregate.' .. dir) end
            end
        end
    end
    return true
end
M.validate_policy = validate_policy

function M.expand_preset(id, caps)
    caps = caps or caps_default
    local preset
    for _, item in ipairs(caps.presets) do if item.id == id then preset = item; break end end
    if not preset then fail('unknown preset ' .. tostring(id)) end
    local download = { sustained_bps = preset.download_kbit * 1000 }
    set_download_standard(download, caps)
    local upload_rate = preset.upload_kbit * 1000
    return {
        schema = caps.policy_schema, scope = 'ip-host', mode = 'budgeted_peak', preset_id = id,
        download = download,
        upload = { sustained_bps = upload_rate, peak_bps = upload_rate,
            burst_budget_bytes = tokens_for_rate(upload_rate, caps), speed_burst = false },
        queue = { discipline = 'fq_codel', parameters = clone(caps.default_fq_codel) },
    }
end

local function deep_equal(a, b)
    if type(a) ~= type(b) then return false end
    if type(a) ~= 'table' then return a == b end
    for k, v in pairs(a) do if k ~= 'preset_id' and not deep_equal(v, b[k]) then return false end end
    for k, v in pairs(b) do if k ~= 'preset_id' and not deep_equal(v, a[k]) then return false end end
    return true
end
function M.match_preset(policy, caps)
    caps = caps or caps_default
    validate_policy(policy, caps)
    for _, preset in ipairs(caps.presets) do
        local standard = M.expand_preset(preset.id, caps)
        -- Aggregate belongs to the whole Network and never affects per-client preset identity.
        local candidate = clone(policy)
        candidate.aggregate = nil
        if deep_equal(candidate, standard) then return preset.id end
    end
    return 'custom'
end
local function refresh_identity(p, caps)
    local id = M.match_preset(p, caps)
    p.preset_id = id ~= 'custom' and id or nil
end

function M.new_draft(policy, view, caps)
    caps = caps or caps_default
    local p = clone(policy)
    validate_policy(p, caps)
    refresh_identity(p, caps)
    view = view or {}
    local detail = view.detail or 'normal'
    if detail ~= 'essential' and detail ~= 'normal' and detail ~= 'expert' then fail('unknown detail level') end
    return {
        policy = p,
        view = { detail = detail, locale = view.locale or 'en-GB', layout = view.layout or 'phone',
            section_details = { ['per-client']='normal', ['whole-network']='essential' },
            section_advanced = { ['per-client']=false },
            units = { download = 'kbit/s', upload = 'kbit/s', ['aggregate-download']='kbit/s', ['aggregate-upload']='kbit/s' }, focus = view.focus },
        dirty = false,
    }
end

local allowed_operations = {
    ['select-preset'] = true, ['set-sustained-rate'] = true, ['set-burst-mode'] = true,
    ['set-custom-burst'] = true, ['set-aggregate-limit'] = true,
    ['reinterpret-rate-unit'] = true,
    ['set-detail'] = true, ['set-section-detail'] = true, ['set-section-advanced'] = true, ['set-locale'] = true, ['set-layout'] = true, ['set-unit'] = true,
}
M.allowed_operations = allowed_operations
function M.apply(draft, operation, arg, context, caps)
    caps = caps or caps_default
    if not allowed_operations[operation] then fail('unknown registered operation') end
    if type(draft) ~= 'table' or type(draft.policy) ~= 'table' or type(draft.view) ~= 'table' then fail('invalid draft') end
    validate_policy(draft.policy, caps)
    if operation == 'reinterpret-rate-unit' then
        local scope=arg and arg.direction
        if scope~='download' and scope~='upload' and
            scope~='aggregate-download' and scope~='aggregate-upload' then fail('invalid unit scope') end
        if arg.unit~='kbit/s' and arg.unit~='Mbit/s' then fail('invalid unit') end
        local bps=M.from_display(arg.text,arg.unit,caps)
        local op,op_arg
        if scope=='download' or scope=='upload' then
            op='set-sustained-rate';op_arg={direction=scope,bps=bps}
        else
            op='set-aggregate-limit';op_arg={direction=scope:sub(11),bps=bps}
        end
        -- Treat changing the numerical unit as ONE policy operation: either
        -- both the canonical rate and its unit change or neither does.
        local changed=M.apply(draft,op,op_arg,context,caps)
        changed.view.units[scope]=arg.unit
        return changed
    end
    local next_draft = clone(draft)
    local p, view = next_draft.policy, next_draft.view
    arg = arg or {}
    if type(arg) ~= 'table' then fail('operation arguments must be data') end
    local is_policy = operation == 'select-preset' or operation == 'set-sustained-rate' or
        operation == 'set-burst-mode' or operation == 'set-custom-burst' or operation == 'set-aggregate-limit'
    if is_policy and (not context or context.can_write ~= true) then fail('write permission not established') end
    if operation == 'select-preset' then
        local replacement = M.expand_preset(arg.preset, caps)
        replacement.aggregate = clone(p.aggregate)
        next_draft.policy = replacement
        p = replacement
    elseif operation == 'set-sustained-rate' then
        if arg.direction ~= 'download' and arg.direction ~= 'upload' then fail('invalid direction') end
        local d = p[arg.direction]
        d.sustained_bps = valid_range(arg.bps, caps, 'rate')
        if arg.direction == 'upload' then
            d.peak_bps = d.sustained_bps
            d.burst_budget_bytes = tokens_for_rate(d.sustained_bps, caps)
        elseif d.burst_mode == 'standard' then set_download_standard(d, caps)
        elseif d.burst_mode == 'disabled' then set_download_disabled(d, caps)
        elseif d.peak_bps < d.sustained_bps then fail('custom peak is below the new sustained rate') end
    elseif operation == 'set-burst-mode' then
        if arg.direction ~= 'download' then fail('only download supports speed bursts') end
        if arg.mode == 'standard' then set_download_standard(p.download, caps)
        elseif arg.mode == 'disabled' then set_download_disabled(p.download, caps)
        else fail('normal burst control accepts standard or disabled only') end
    elseif operation == 'set-custom-burst' then
        if not caps.supported.custom_burst_write then fail('custom burst unsupported') end
        if arg.direction ~= 'download' then fail('custom burst is download-only') end
        p.download.burst_mode = 'custom'
        p.download.peak_bps = require_int(arg.peak_bps, p.download.sustained_bps,
            caps.rate_control.max_peak_bps, 'custom.peak_bps')
        p.download.burst_budget_bytes = require_int(arg.burst_budget_bytes, 1, 999999999, 'custom.burst_budget_bytes')
        p.download.excess_budget_bits = nil
        p.download.target_peak_duration_ms = nil
    elseif operation == 'set-aggregate-limit' then
        if not caps.supported.aggregation then fail('aggregate unavailable') end
        if arg.direction ~= 'download' and arg.direction ~= 'upload' then fail('invalid direction') end
        p.aggregate = p.aggregate or {}
        if arg.bps == nil then
            p.aggregate[arg.direction] = nil
        else
            p.aggregate[arg.direction] = { limit_bps = valid_range(arg.bps, caps, 'aggregate limit') }
        end
    elseif operation == 'set-detail' then
        if arg.value ~= 'essential' and arg.value ~= 'normal' and arg.value ~= 'expert' then fail('invalid detail') end
        view.detail = arg.value
    elseif operation == 'set-section-detail' then
        if arg.section ~= 'per-client' and arg.section ~= 'whole-network' then fail('unknown policy scope') end
        if arg.value ~= 'essential' and arg.value ~= 'normal' then fail('unknown section detail') end
        view.section_details[arg.section] = arg.value
        if arg.section == 'per-client' and arg.value == 'essential' then
            view.section_advanced['per-client'] = false
        end
    elseif operation == 'set-section-advanced' then
        if arg.section ~= 'per-client' or type(arg.value) ~= 'boolean' or
            view.section_details['per-client'] ~= 'normal' then fail('unsupported advanced disclosure') end
        view.section_advanced['per-client'] = arg.value
    elseif operation == 'set-locale' then
        if arg.value ~= 'en-GB' and arg.value ~= 'fr' and arg.value ~= 'sw' and arg.value ~= 'ar' and arg.value ~= 'zh-Hans' then fail('unsupported locale') end
        view.locale = arg.value
    elseif operation == 'set-layout' then
        if arg.value ~= 'phone' and arg.value ~= 'laptop' and arg.value ~= 'wallboard' then fail('unsupported layout') end
        view.layout = arg.value
    elseif operation == 'set-unit' then
        if arg.direction ~= 'download' and arg.direction ~= 'upload' and
            arg.direction ~= 'aggregate-download' and arg.direction ~= 'aggregate-upload' then fail('invalid direction') end
        if arg.value ~= 'kbit/s' and arg.value ~= 'Mbit/s' then fail('invalid unit') end
        view.units[arg.direction] = arg.value
    end
    if is_policy then
        validate_policy(p, caps)
        refresh_identity(p, caps)
        next_draft.dirty = true
    end
    return next_draft
end

-- Execute the small validated predicate vocabulary used by declarative views.
function M.is_visible(control, draft, caps)
    caps = caps or caps_default
    if type(control) ~= 'table' or type(draft) ~= 'table' then fail('invalid visibility inputs') end
    local condition = control.when
    if condition == nil then return true end
    if condition.op == 'preset-is' and condition.value == 'custom' and condition.path == nil then
        return M.match_preset(draft.policy, caps) == 'custom'
    end
    if condition.path == 'bandwidth.per_client.download.burst_mode' and condition.value == 'custom' then
        if condition.op == 'equals' then return draft.policy.download.burst_mode == 'custom' end
        if condition.op == 'not-equals' then return draft.policy.download.burst_mode ~= 'custom' end
    end
    fail('unregistered visibility condition')
end

-- Canonical quantity is integer bit/s. Decimal inputs are parsed as base-ten
-- digits, never via floating point arithmetic, and are never slider-snapped.
function M.from_display(value, unit, caps)
    caps = caps or caps_default
    if type(value) ~= 'string' then fail('rate input must be text') end
    local multiplier = caps.rate_control.unit_bps[unit]
    if not multiplier then fail('unsupported display unit') end
    local whole, fraction = value:match('^(%d+)%.(%d+)$')
    if not whole then whole = value:match('^(%d+)$'); fraction = '' end
    local places = unit == 'kbit/s' and 3 or 6
    if not whole or #fraction > places then fail('too many decimal places for selected unit') end
    local bps = tonumber(whole) * multiplier
        + (fraction == '' and 0 or tonumber(fraction) * 10 ^ (places - #fraction))
    return valid_range(bps, caps, 'rate input')
end
function M.to_display(bps, unit, caps)
    caps = caps or caps_default
    valid_range(bps, caps, 'display rate')
    local multiplier = caps.rate_control.unit_bps[unit]
    if not multiplier then fail('unsupported display unit') end
    local whole, fraction = math.floor(bps / multiplier), bps % multiplier
    if fraction == 0 then return tostring(whole) end
    local digits = unit == 'kbit/s' and 3 or 6
    return tostring(whole) .. '.' .. string.format('%0' .. digits .. 'd', fraction):gsub('0+$', '')
end
local function bracket(value, anchors, key)
    for i=1,#anchors-1 do
        if value <= anchors[i+1][key] then return anchors[i], anchors[i+1] end
    end
    return anchors[#anchors-1], anchors[#anchors]
end
function M.to_slider(bps, caps)
    caps = caps or caps_default
    local r = caps.rate_control
    valid_range(bps, caps, 'slider rate')
    local a, b = bracket(bps, r.anchors, 'rate_bps')
    local fraction = math.log(bps / a.rate_bps) / math.log(b.rate_bps / a.rate_bps)
    return math.floor(a.position + fraction * (b.position - a.position) + 0.5)
end
function M.from_slider(position, caps)
    caps = caps or caps_default
    local r = caps.rate_control
    require_int(position, 0, r.slider_steps, 'slider position')
    if position == 0 then return r.min_bps end
    if position == r.slider_steps then return r.max_bps end
    local a, b = bracket(position, r.anchors, 'position')
    local fraction = (position - a.position) / (b.position - a.position)
    local raw = a.rate_bps * (b.rate_bps / a.rate_bps) ^ fraction
    local step = r.snapping.bands[#r.snapping.bands].step_bps
    for _, band in ipairs(r.snapping.bands) do
        if not band.below_bps or raw < band.below_bps then step = band.step_bps; break end
    end
    local snapped = math.floor(raw / step + 0.5) * step
    return math.min(r.max_bps, math.max(r.min_bps, snapped))
end
-- Arrow keys advance by one *selected* rate, not by an insignificant change
-- in the 10,000-position slider's physical coordinate.
function M.slider_key_rate(bps, key, caps)
    caps = caps or caps_default
    valid_range(bps, caps, 'slider keyboard rate')
    local r = caps.rate_control
    if key == 'Home' then return r.min_bps end
    if key == 'End' then return r.max_bps end
    local direction, count
    if key == 'ArrowRight' or key == 'ArrowUp' then direction, count = 1, 1
    elseif key == 'ArrowLeft' or key == 'ArrowDown' then direction, count = -1, 1
    elseif key == 'PageUp' then direction, count = 1, r.snapping.keyboard.page_steps
    elseif key == 'PageDown' then direction, count = -1, r.snapping.keyboard.page_steps
    else return nil end
    local function step_at(value)
        for _, band in ipairs(r.snapping.bands) do
            if not band.below_bps or value < band.below_bps then return band.step_bps end
        end
        return r.snapping.bands[#r.snapping.bands].step_bps
    end
    local next_rate = bps
    for _=1,count do
        local step = step_at(math.max(r.min_bps, next_rate + (direction < 0 and -1 or 0)))
        if direction > 0 then
            next_rate = (math.floor(next_rate / step) + 1) * step
        else
            next_rate = math.floor((next_rate - 1) / step) * step
        end
        next_rate = math.min(r.max_bps, math.max(r.min_bps, next_rate))
    end
    return next_rate
end

return M
