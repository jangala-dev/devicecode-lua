-- Strict, pure Lua compiler for the Network bandwidth reference slice.
-- It does not execute descriptions, authorise a Principal, or program tc.
local M = {}
local draft_model = require 'services.ui.description.network.bandwidth.draft'
local toolkit_compiler = require 'services.ui.description.toolkit.compiler'
local defaults = {
    resource = require 'services.ui.description.network.resource',
    capabilities = require 'services.ui.description.network.bandwidth.capabilities',
    editor = require 'services.ui.description.network.bandwidth.editor',
    scenarios = require 'services.ui.description.network.bandwidth.scenarios',
}

local function fail(path, message) error('bandwidth description: ' .. path .. ': ' .. message, 0) end
local function check(ok, path, message) if not ok then fail(path, message) end end
local function object(t, path)
    check(type(t) == 'table' and getmetatable(t) == nil, path, 'expected plain table')
    return t
end
local function allowed(t, keys, path)
    object(t, path)
    local map = {}
    for _, key in ipairs(keys) do map[key] = true end
    for key in pairs(t) do check(map[key] == true, path, 'unknown field: ' .. tostring(key)) end
end
local function equals(a, b, path) check(a == b, path, 'expected ' .. tostring(b)) end
local function name(v, path)
    check(type(v) == 'string' and v:match('^[%l][%l%d%-%.]*$') ~= nil, path, 'invalid identifier')
end
local function nonempty(v, path)
    check(type(v) == 'string' and v ~= '', path, 'expected non-empty string')
end
local function positive_integer(v, path)
    check(type(v) == 'number' and v == v and v >= 1 and v % 1 == 0 and v <= 4000000000, path, 'expected positive integer')
end
local function array(t, path)
    object(t, path)
    local count = #t
    check(count > 0, path, 'expected non-empty list')
    for key in pairs(t) do
        check(type(key) == 'number' and key % 1 == 0 and key >= 1 and key <= count, path, 'expected contiguous array')
    end
    return t
end
local function unique_ids(items, path)
    local seen = {}
    for i, item in ipairs(array(items, path)) do
        object(item, path .. '[' .. i .. ']')
        name(item.id, path .. '[' .. i .. '].id')
        check(not seen[item.id], path, 'duplicate id: ' .. item.id)
        seen[item.id] = true
    end
    return seen
end
-- The browser manifest must be data-only. Reject functions, metatables, and
-- cycles even when an otherwise valid field would have held them.
local function check_data_only(value, path, active, seen)
    local t = type(value)
    check(t ~= 'function' and t ~= 'thread' and t ~= 'userdata', path, 'executable/non-data value')
    if t ~= 'table' then return end
    check(getmetatable(value) == nil, path, 'metatable is not declarative data')
    active = active or {}
    seen = seen or {}
    check(not active[value], path, 'cyclic description')
    if seen[value] then return end
    active[value] = true
    for k, child in pairs(value) do
        check(type(k) == 'number' or type(k) == 'string', path, 'invalid field type')
        check_data_only(child, path .. '.' .. tostring(k), active, seen)
    end
    active[value] = nil
    seen[value] = true
end

local function copy(t)
    if type(t) ~= 'table' then return t end
    local result = {}
    for k, v in pairs(t) do result[k] = copy(v) end
    return result
end
local function ceiling(n) return math.floor(n + 0.999999999) end

local known_capability = {
    per_client = true, mode = true, queue_discipline = true, custom_burst_write = true,
    burst_download = true, burst_upload = true, aggregation = true,
    queue_parameters_write = true, expert_htb_parameters_write = true,
    cake = true, queue_none = true, identity_linked_quotas = true,
}
local active_rules = {
    ['rate-positive-integer'] = true, ['peak-gte-sustained'] = true,
    ['capability-supported'] = true, ['eligible-wan-capacity'] = true,
}
local control_types = {
    ['preset-choice'] = true, ['preset-compact'] = true, ['aggregate-summary'] = true,
    ['detail-transition'] = true, ['log-rate'] = true, ['standard-burst-toggle'] = true,
    ['custom-summary'] = true, ['custom-burst-summary'] = true, ['custom-burst-fields'] = true,
    ['policy-evidence'] = true,
    ['htb-parameters'] = true, ['queue-discipline'] = true,
    ['fq-codel-parameters'] = true, ['aggregate-rate'] = true,
}
local action_types = { ['policy-diff'] = true, ['control-intent'] = true, reconciliation = true }

local function validate_resource(r)
    allowed(r, {'schema','id','key','source','route','identity','capabilities','bandwidth_fields','relationships','bandwidth_scope','lifecycle'}, 'resource')
    equals(r.schema, 'devicecode.ui.network-resource/1', 'resource.schema')
    equals(r.id, 'local-network', 'resource.id')
    equals(r.key, 'network_id', 'resource.key')
    equals(r.source, 'net.segments', 'resource.source')
    equals(r.route, '/networks/:network_id', 'resource.route')
    allowed(r.identity, {'fields','optional'}, 'resource.identity')
    local fields = {}
    for _, field in ipairs(array(r.bandwidth_fields, 'resource.bandwidth_fields')) do
        nonempty(field, 'resource.bandwidth_fields')
        check(not fields[field], 'resource.bandwidth_fields', 'duplicate field')
        fields[field] = true
    end
    local caps = unique_ids(r.capabilities, 'resource.capabilities')
    check(caps.bandwidth and caps.clients and caps.attachments, 'resource.capabilities', 'required capabilities missing')
    for _, cap in ipairs(r.capabilities) do
        allowed(cap, {'id','owner','state'}, 'resource.capabilities.' .. cap.id)
        nonempty(cap.owner, 'resource.capabilities.' .. cap.id .. '.owner')
        nonempty(cap.state, 'resource.capabilities.' .. cap.id .. '.state')
    end
    local relations = unique_ids(r.relationships, 'resource.relationships')
    for _, relation in ipairs(r.relationships) do
        allowed(relation, {'id','target','destination','visibility'}, 'resource.relationships.' .. relation.id)
        nonempty(relation.target, 'resource.relationships.' .. relation.id .. '.target')
        nonempty(relation.destination, 'resource.relationships.' .. relation.id .. '.destination')
        equals(relation.visibility, 'authorised', 'resource.relationships.' .. relation.id .. '.visibility')
    end
    allowed(r.bandwidth_scope, {'current','future'}, 'resource.bandwidth_scope')
    equals(r.bandwidth_scope.current, 'ip-host', 'resource.bandwidth_scope.current')
    array(r.bandwidth_scope.future, 'resource.bandwidth_scope.future')
    allowed(r.lifecycle, {'draft','submit','acceptance','evidence','concurrency'}, 'resource.lifecycle')
    equals(r.lifecycle.submit, 'control-intent', 'resource.lifecycle.submit')
    equals(r.lifecycle.acceptance, 'not-equivalent-to-applied', 'resource.lifecycle.acceptance')
    equals(r.lifecycle.concurrency, 'expected-revision-and-authority-epoch', 'resource.lifecycle.concurrency')
    return fields, relations
end

local function validate_capabilities(c)
    allowed(c, {'schema','id','policy_schema','semantic_units','net','supported','standard_burst','rate_control','default_fq_codel','available_backend_parameters','presets','constraints'}, 'capabilities')
    equals(c.schema, 'devicecode.ui.network-bandwidth-capabilities/3', 'capabilities.schema')
    equals(c.id, 'network.bandwidth', 'capabilities.id')
    equals(c.policy_schema, 'devicecode.network.bandwidth-policy/3', 'capabilities.policy_schema')
    allowed(c.semantic_units, {'rate','tokens','time'}, 'capabilities.semantic_units')
    equals(c.semantic_units.rate, 'integer-bit-per-second', 'capabilities.semantic_units.rate')
    equals(c.semantic_units.tokens, 'integer-bytes', 'capabilities.semantic_units.tokens')
    equals(c.semantic_units.time, 'integer-milliseconds', 'capabilities.semantic_units.time')
    allowed(c.net, {'segment_path','host_default_mode','default_scope','aggregate'}, 'capabilities.net')
    equals(c.net.segment_path, 'net.segments.*.shaping', 'capabilities.net.segment_path')
    equals(c.net.host_default_mode, 'budgeted_peak', 'capabilities.net.host_default_mode')
    equals(c.net.default_scope, 'ip-host', 'capabilities.net.default_scope')
    allowed(c.net.aggregate, {'download','upload','requires_host_default'}, 'capabilities.net.aggregate')
    check(c.net.aggregate.download == true and c.net.aggregate.upload == true and c.net.aggregate.requires_host_default == true,
        'capabilities.net.aggregate', 'unsupported aggregate mapping')
    local supported = c.supported
    allowed(supported, {'per_client','mode','queue_discipline','burst_download','burst_upload','custom_burst_write','aggregation','queue_parameters_write','expert_htb_parameters_write','cake','queue_none','identity_linked_quotas'}, 'capabilities.supported')
    equals(supported.per_client, true, 'capabilities.supported.per_client')
    equals(supported.mode, 'budgeted_peak', 'capabilities.supported.mode')
    equals(supported.queue_discipline, 'fq_codel', 'capabilities.supported.queue_discipline')
    equals(supported.burst_download, true, 'capabilities.supported.burst_download')
    equals(supported.burst_upload, false, 'capabilities.supported.burst_upload')
    equals(supported.custom_burst_write, true, 'capabilities.supported.custom_burst_write')
    equals(supported.aggregation, true, 'capabilities.supported.aggregation')
    for _, key in ipairs({'queue_parameters_write','expert_htb_parameters_write','cake','queue_none','identity_linked_quotas'}) do
        equals(supported[key], false, 'capabilities.supported.' .. key)
    end
    local burst = c.standard_burst
    allowed(burst, {'direction','peak_multiplier','duration_ms','allowance_model','rounding','upload_scheduler_window_ms','minimum_htb_token_bytes','requires_kernel_verification'}, 'capabilities.standard_burst')
    equals(burst.direction, 'download', 'capabilities.standard_burst.direction')
    equals(burst.peak_multiplier, 4, 'capabilities.standard_burst.peak_multiplier')
    equals(burst.duration_ms, 1000, 'capabilities.standard_burst.duration_ms')
    equals(burst.allowance_model, 'excess-over-sustained', 'capabilities.standard_burst.allowance_model')
    equals(burst.rounding, 'ceil-byte', 'capabilities.standard_burst.rounding')
    positive_integer(burst.upload_scheduler_window_ms, 'capabilities.standard_burst.upload_scheduler_window_ms')
    positive_integer(burst.minimum_htb_token_bytes, 'capabilities.standard_burst.minimum_htb_token_bytes')
    equals(burst.requires_kernel_verification, true, 'capabilities.standard_burst.requires_kernel_verification')
    allowed(c.rate_control, {'min_bps','max_bps','max_peak_bps','slider_steps','precise_step_bps','scale','anchors','snapping','units','unit_bps','unit_change'}, 'capabilities.rate_control')
    equals(c.rate_control.scale, 'piecewise-log', 'capabilities.rate_control.scale')
    for _, key in ipairs({'min_bps','max_bps','max_peak_bps','slider_steps','precise_step_bps'}) do
        positive_integer(c.rate_control[key], 'capabilities.rate_control.' .. key)
    end
    check(c.rate_control.min_bps < c.rate_control.max_bps, 'capabilities.rate_control', 'inverted range')
    check(c.rate_control.max_peak_bps >= c.rate_control.max_bps * 4, 'capabilities.rate_control', 'insufficient peak ceiling')
    equals(c.rate_control.precise_step_bps, 1, 'capabilities.rate_control.precise_step_bps')
    equals(c.rate_control.unit_change, 'reinterpret-visible-number', 'capabilities.rate_control.unit_change')
    allowed(c.rate_control.unit_bps, {'kbit/s','Mbit/s'}, 'capabilities.rate_control.unit_bps')
    equals(c.rate_control.unit_bps['kbit/s'], 1000, 'capabilities.rate_control.unit_bps.kbit')
    equals(c.rate_control.unit_bps['Mbit/s'], 1000000, 'capabilities.rate_control.unit_bps.mbit')
    local anchors = array(c.rate_control.anchors, 'capabilities.rate_control.anchors')
    check(#anchors >= 2, 'capabilities.rate_control.anchors', 'needs at least two anchors')
    local previous_position, previous_rate = -1, 0
    for i, anchor in ipairs(anchors) do
        local where = 'capabilities.rate_control.anchors.' .. i
        allowed(anchor, {'position','rate_bps'}, where)
        check(type(anchor.position) == 'number' and anchor.position >= 0 and anchor.position % 1 == 0, where, 'position must be nonnegative integer')
        positive_integer(anchor.rate_bps, where .. '.rate_bps')
        check(anchor.position > previous_position and anchor.rate_bps > previous_rate, where, 'anchors must rise strictly')
        previous_position, previous_rate = anchor.position, anchor.rate_bps
    end
    check(anchors[1].position == 0 and anchors[1].rate_bps == c.rate_control.min_bps, 'capabilities.rate_control.anchors', 'minimum anchor mismatch')
    check(previous_position == c.rate_control.slider_steps and previous_rate == c.rate_control.max_bps, 'capabilities.rate_control.anchors', 'maximum anchor mismatch')
    local snapping = c.rate_control.snapping
    allowed(snapping, {'trigger','bands','keyboard'}, 'capabilities.rate_control.snapping')
    equals(snapping.trigger, 'slider-only', 'capabilities.rate_control.snapping.trigger')
    allowed(snapping.keyboard, {'arrows','page_steps','home_end'}, 'capabilities.rate_control.snapping.keyboard')
    equals(snapping.keyboard.arrows, 'adjacent-snap', 'capabilities.rate_control.snapping.keyboard.arrows')
    equals(snapping.keyboard.home_end, 'bounds', 'capabilities.rate_control.snapping.keyboard.home_end')
    positive_integer(snapping.keyboard.page_steps, 'capabilities.rate_control.snapping.keyboard.page_steps')
    check(snapping.keyboard.page_steps <= 20, 'capabilities.rate_control.snapping.keyboard', 'page step count too large')
    local bands = array(snapping.bands, 'capabilities.rate_control.snapping.bands')
    check(#bands > 0, 'capabilities.rate_control.snapping', 'missing snapping bands')
    local previous_boundary = c.rate_control.min_bps
    for i, band in ipairs(bands) do
        local where = 'capabilities.rate_control.snapping.bands.' .. i
        allowed(band, {'below_bps','step_bps'}, where)
        positive_integer(band.step_bps, where .. '.step_bps')
        if i == #bands then check(band.below_bps == nil, where, 'last band must be open-ended')
        else
            positive_integer(band.below_bps, where .. '.below_bps')
            check(band.below_bps > previous_boundary and band.below_bps < c.rate_control.max_bps, where, 'band boundaries must increase')
            previous_boundary = band.below_bps
        end
    end
    check(#array(c.rate_control.units, 'capabilities.rate_control.units') == 2 and c.rate_control.units[1] == 'kbit/s' and c.rate_control.units[2] == 'Mbit/s', 'capabilities.rate_control.units', 'unsupported units')
    allowed(c.default_fq_codel, {'flows','limit','memory_limit','target','interval'}, 'capabilities.default_fq_codel')
    positive_integer(c.default_fq_codel.flows, 'capabilities.default_fq_codel.flows')
    positive_integer(c.default_fq_codel.limit, 'capabilities.default_fq_codel.limit')
    for _, key in ipairs({'memory_limit','target','interval'}) do nonempty(c.default_fq_codel[key], 'capabilities.default_fq_codel.' .. key) end
    allowed(c.available_backend_parameters, {'htb','fq_codel'}, 'capabilities.available_backend_parameters')
    array(c.available_backend_parameters.htb, 'capabilities.available_backend_parameters.htb')
    array(c.available_backend_parameters.fq_codel, 'capabilities.available_backend_parameters.fq_codel')
    local presets = unique_ids(c.presets, 'capabilities.presets')
    check(#c.presets == 4, 'capabilities.presets', 'expected four agreed presets in v1')
    for _, preset in ipairs(c.presets) do
        local where = 'capabilities.presets.' .. preset.id
        allowed(preset, {'id','name_key','description_key','download_kbit','upload_kbit'}, where)
        nonempty(preset.name_key, where .. '.name_key')
        nonempty(preset.description_key, where .. '.description_key')
        positive_integer(preset.download_kbit, where .. '.download_kbit')
        positive_integer(preset.upload_kbit, where .. '.upload_kbit')
    end
    for _, id in ipairs({'text-voice','basic-sd','normal-hd','fast-4k'}) do
        check(presets[id], 'capabilities.presets', 'missing agreed preset: ' .. id)
    end
    local constraints = unique_ids(c.constraints, 'capabilities.constraints')
    for _, constraint in ipairs(c.constraints) do
        local where = 'capabilities.constraints.' .. constraint.id
        allowed(constraint, {'id','kind','rule','relation'}, where)
        check(active_rules[constraint.rule], where .. '.rule', 'unsupported rule')
        check(constraint.kind == 'reject' or constraint.kind == 'conditional-warning', where .. '.kind', 'unsupported severity')
        if constraint.relation then name(constraint.relation, where .. '.relation') end
    end
    check(constraints['wan-capacity'] and constraints['unsupported-mode'], 'capabilities.constraints', 'required constraints missing')
    return presets, constraints
end

local function validate_editor(e, r, c, fields, relations, constraints)
    allowed(e, {'schema','id','resource','model','initial_detail','detail_preference_scope','detail_override_scope','draft','operations','presentations','workspaces','references','actions','accessibility'}, 'editor')
    equals(e.schema, 'devicecode.ui.network-bandwidth-editor/4', 'editor.schema')
    equals(e.id, 'network.bandwidth.editor', 'editor.id')
    equals(e.resource, r.id, 'editor.resource')
    equals(e.model, c.policy_schema, 'editor.model')
    check(e.initial_detail == 'normal' or e.initial_detail == 'essential', 'editor.initial_detail', 'invalid default')
    equals(e.detail_preference_scope, 'user-preference', 'editor.detail_preference_scope')
    equals(e.detail_override_scope, 'component-local', 'editor.detail_override_scope')
    allowed(e.draft, {'lifetime','preset_identity','custom_identity','submission','presentation_changes','rejection'}, 'editor.draft')
    equals(e.draft.lifetime, 'across-detail-language-layout-route-transitions', 'editor.draft.lifetime')
    equals(e.draft.preset_identity, 'matches-full-policy-only', 'editor.draft.preset_identity')
    equals(e.draft.custom_identity, 'derived-full-policy-mismatch', 'editor.draft.custom_identity')
    equals(e.draft.submission, 'explicit-review-and-submit', 'editor.draft.submission')
    equals(e.draft.presentation_changes, 'never-mutate-policy', 'editor.draft.presentation_changes')
    equals(e.draft.rejection, 'retain-draft', 'editor.draft.rejection')
    local operations = unique_ids(e.operations, 'editor.operations')
    local expected_effects = {
        ['select-preset']={'policy','replace-per-client'},
        ['set-sustained-rate']={'policy','recalculate-standard-burst'},
        ['set-burst-mode']={'policy','standard-or-disabled'},
        ['set-custom-burst']={'policy','custom-peak-and-budget'},
        ['set-aggregate-limit']={'policy','update-one-aggregate-direction'},
        ['set-detail']={'presentation','switch-detail'},
        ['set-section-detail']={'presentation','switch-section-detail'},
        ['set-section-advanced']={'presentation','toggle-section-disclosure'},
        ['set-locale']={'presentation','switch-locale'},
        ['set-layout']={'presentation','switch-layout'},
        ['set-unit']={'presentation','switch-unit'},
        ['reinterpret-rate-unit']={'policy','reinterpret-visible-rate'},
    }
    for id, _ in pairs(expected_effects) do check(operations[id], 'editor.operations', 'missing operation ' .. id) end
    for _, op in ipairs(e.operations) do
        local where = 'editor.operations.' .. op.id
        allowed(op, {'id','scope','effect','permission','capability'}, where)
        local expected = expected_effects[op.id]
        check(expected ~= nil and draft_model.allowed_operations[op.id], where, 'unregistered operation')
        equals(op.scope, expected[1], where .. '.scope')
        equals(op.effect, expected[2], where .. '.effect')
        if op.scope == 'policy' then equals(op.permission, 'bandwidth.write', where .. '.permission')
        else check(op.permission == nil and op.capability == nil, where, 'presentation cannot request authority') end
        if op.capability then
            check(known_capability[op.capability] and c.supported[op.capability] == true, where, 'unsupported operation capability')
        end
        if op.id == 'set-custom-burst' then equals(op.capability, 'custom_burst_write', where .. '.capability') end
        if op.id == 'set-aggregate-limit' then equals(op.capability, 'aggregation', where .. '.capability') end
    end
    local control_ids = {}
    local expected_operation = {
        ['preset-choice']='select-preset', ['preset-compact']='select-preset',
        ['detail-transition']='set-detail', ['log-rate']='set-sustained-rate',
        ['standard-burst-toggle']='set-burst-mode', ['custom-burst-summary']='set-burst-mode',
        ['custom-burst-fields']='set-custom-burst', ['aggregate-rate']='set-aggregate-limit',
    }
    local allowed_control_fields = {'id','type','path','label','on_change','when','target','mode','paired','units','rate_range','direction','requires','otherwise','choices','presentation','sources','quantity_control','unit_selector','unit_entry','unit_action','slider','feedback'}
    local function validate_condition(condition, where)
        allowed(condition, {'op','path','value'}, where)
        if condition.op == 'preset-is' then
            equals(condition.value, 'custom', where .. '.value')
            check(condition.path == nil, where, 'preset match has no path')
        elseif condition.op == 'equals' or condition.op == 'not-equals' then
            equals(condition.path, 'bandwidth.per_client.download.burst_mode', where .. '.path')
            equals(condition.value, 'custom', where .. '.value')
        else fail(where, 'unsupported condition operator') end
    end
    local function validate_control(control, where, level)
        allowed(control, allowed_control_fields, where)
        check(control_types[control.type], where .. '.type', 'unsupported renderer primitive')
        if control.path then
            check(fields[control.path], where .. '.path', 'undeclared resource path')
        end
        nonempty(control.label, where .. '.label')
        if control.requires then
            check(known_capability[control.requires], where .. '.requires', 'unknown capability')
            if c.supported[control.requires] == false then
                check(control.otherwise == 'read-only' or control.otherwise == 'preview',
                    where .. '.otherwise', 'unsupported fallback presentation')
            end
        end
        if control.when then validate_condition(control.when, where .. '.when') end
        if control.on_change then
            allowed(control.on_change, {'operation','direction','mode'}, where .. '.on_change')
            local operation = expected_operation[control.type]
            equals(control.on_change.operation, operation, where .. '.on_change.operation')
            check(operations[operation] ~= nil, where .. '.on_change.operation', 'missing registered operation')
            if control.type == 'log-rate' or control.type == 'aggregate-rate' or control.type == 'custom-burst-fields' then
                check(control.on_change.direction == 'download' or control.on_change.direction == 'upload', where, 'missing direction')
                local expected_path
                if control.type == 'log-rate' then expected_path = 'bandwidth.per_client.' .. control.on_change.direction .. '.sustained_bps'
                elseif control.type == 'aggregate-rate' then expected_path = 'bandwidth.aggregate.' .. control.on_change.direction .. '.limit_bps'
                else expected_path = 'bandwidth.per_client.download' end
                equals(control.path, expected_path, where .. '.path')
            end
            if control.type == 'custom-burst-fields' or control.type == 'standard-burst-toggle' or control.type == 'custom-burst-summary' then
                equals(control.on_change.direction, 'download', where .. '.on_change.direction')
            end
            if control.type == 'custom-burst-summary' then equals(control.on_change.mode, 'standard', where .. '.on_change.mode')
            else check(control.on_change.mode == nil, where .. '.on_change.mode', 'unexpected transition mode') end
        elseif expected_operation[control.type] then fail(where, 'missing declarative on_change') end
        if control.type == 'log-rate' or control.type == 'aggregate-rate' then
            equals(control.rate_range, 'network.bandwidth.rate_control', where .. '.rate_range')
            allowed(control.slider, {'scale','snap'}, where .. '.slider')
            equals(control.slider.scale, 'network.bandwidth.rate_control', where .. '.slider.scale')
            equals(control.slider.snap, 'slider-only', where .. '.slider.snap')
            allowed(control.feedback, {'placement','reserve_lines','growth','compress_controls'}, where .. '.feedback')
            equals(control.feedback.placement, 'below-field', where .. '.feedback.placement')
            equals(control.feedback.reserve_lines, 1, where .. '.feedback.reserve_lines')
            equals(control.feedback.growth, 'intrinsic', where .. '.feedback.growth')
            equals(control.feedback.compress_controls, false, where .. '.feedback.compress_controls')
        end
        if control.type == 'log-rate' or control.type == 'aggregate-rate' then
            if control.type == 'log-rate' then equals(control.paired, 'precise-input', where .. '.paired') end
            -- Both rate editors share the same quantity/unit primitive.
            equals(control.quantity_control, 'quantity-field', where .. '.quantity_control')
            equals(control.unit_selector, 'segmented-choice', where .. '.unit_selector')
            equals(control.unit_entry, 'reinterpret-visible-number', where .. '.unit_entry')
            allowed(control.unit_action, {'operation','read_only_operation'}, where .. '.unit_action')
            equals(control.unit_action.operation,'reinterpret-rate-unit',where..'.unit_action.operation')
            equals(control.unit_action.read_only_operation,'set-unit',where..'.unit_action.read_only_operation')
            local units = array(control.units, where .. '.units')
            check(#units == 2 and units[1] == 'kbit/s' and units[2] == 'Mbit/s', where, 'unsupported units')
        end
        if control.type == 'detail-transition' then
            check((level == 'essential' and control.target == 'normal') or (level == 'normal' and control.target == 'expert'), where, 'invalid detail transition')
        end
        if control.type == 'queue-discipline' then
            local choices = array(control.choices, where .. '.choices')
            check(#choices == 1 and choices[1] == 'fq_codel', where, 'unsupported queue choice')
            equals(control.presentation, 'read-only-when-single-choice', where .. '.presentation')
        end
        if control.type == 'policy-evidence' then
            local sources = array(control.sources, where .. '.sources')
            check(#sources == 4 and table.concat(sources, ',') == 'draft,effective,applied,observed', where, 'required evidence sources missing')
        end
        control_ids[level .. '.' .. control.id] = true
    end
    allowed(e.presentations, {'essential','normal','expert'}, 'editor.presentations')
    for _, level in ipairs({'essential','normal','expert'}) do
        local p = e.presentations[level]
        local where = 'editor.presentations.' .. level
        allowed(p, {'component','description','preset_source','controls','extends','sections','layout'}, where)
        nonempty(p.component, where .. '.component')
        if p.description then check(p.description == 'extended' or p.description == 'compact', where, 'unsupported description') end
        if p.preset_source then equals(p.preset_source, 'network.bandwidth.presets', where .. '.preset_source') end
        if level == 'expert' then
            equals(p.extends, 'normal', where .. '.extends')
            local sections = unique_ids(p.sections, where .. '.sections')
            for _, id in ipairs({'per-client','whole-network','evidence'}) do check(sections[id], where, 'missing section ' .. id) end
            for _, section in ipairs(p.sections) do
                local sw = where .. '.sections.' .. section.id
                allowed(section, {'id','label','controls'}, sw)
                nonempty(section.label, sw .. '.label')
                unique_ids(section.controls, sw .. '.controls')
                for _, ctl in ipairs(section.controls) do validate_control(ctl, sw .. '.controls.' .. ctl.id, level) end
            end
        else
            check(p.extends == nil and p.sections == nil, where, 'unexpected inheritance or sections')
            unique_ids(p.controls, where .. '.controls')
            for _, ctl in ipairs(p.controls) do validate_control(ctl, where .. '.controls.' .. ctl.id, level) end
        end
    end
    -- Every control must be present in exactly one declared composition. The
    -- expert composition inherits normal controls but excludes its transition.
    local essentials, normals, extras, section_ids = {}, {}, {}, {}
    for _, ctl in ipairs(e.presentations.essential.controls) do essentials[ctl.id] = true end
    for _, ctl in ipairs(e.presentations.normal.controls) do normals[ctl.id] = true end
    for _, sec in ipairs(e.presentations.expert.sections) do
        section_ids[sec.id] = true
        for _, ctl in ipairs(sec.controls) do extras[ctl.id] = true end
    end
    toolkit_compiler.validate_layout(e.presentations.essential.layout,
        {level='essential',controls=essentials})
    toolkit_compiler.validate_layout(e.presentations.normal.layout,
        {level='normal',controls=normals})
    local inherited = {}
    for id in pairs(normals) do if id ~= 'expert' then inherited[id] = true end end
    toolkit_compiler.validate_layout(e.presentations.expert.layout,
        {level='expert',controls=inherited,normal_controls=normals,sections=section_ids})
    for _, id in ipairs({'essential.preset','essential.custom-summary','essential.custom','essential.aggregate-summary','normal.download','normal.upload','normal.speed-burst','normal.custom-burst-summary','normal.expert','expert.custom-burst','expert.htb','expert.queue','expert.fq-codel','expert.aggregate-download','expert.aggregate-upload','expert.policy-evidence'}) do
        check(control_ids[id], 'editor.presentations', 'missing required control ' .. id)
    end
    -- Strictly validate the two sibling editing workspaces. Controls are
    -- references to the same declarations already checked above.
    local w=e.workspaces
    allowed(w, {'layout','gap','sections'}, 'editor.workspaces')
    equals(w.layout,'stack','editor.workspaces.layout')
    equals(w.gap,'section','editor.workspaces.gap')
    local sections=unique_ids(w.sections,'editor.workspaces.sections')
    check(#w.sections==2 and sections['per-client'] and sections['whole-network'],
        'editor.workspaces.sections','expected two peer policy scopes')
    for _,section in ipairs(w.sections) do
        local where='editor.workspaces.'..section.id
        allowed(section,{'id','label','initial','essential','normal','advanced','card'},where)
        toolkit_compiler.validate_card(section.card,'primary-workspace')
        nonempty(section.label,where..'.label')
        check(section.initial=='essential' or section.initial=='normal',where..'.initial','unsupported initial detail')
        for _,level in ipairs({'essential','normal'}) do
            local pool={}
            local reference_prefix=level..'.'
            if section.id=='whole-network' and level=='normal' then reference_prefix='expert.' end
            for id in pairs(control_ids) do
                if id:sub(1,#reference_prefix)==reference_prefix then
                    if section.id=='whole-network' then
                        if id=='essential.aggregate-summary' or id=='expert.aggregate-download' or id=='expert.aggregate-upload' then pool[id]=true end
                    elseif id=='essential.preset' or id=='essential.custom-summary' or
                        id=='normal.preset' or id=='normal.download' or id=='normal.upload' or
                        id=='normal.speed-burst' or id=='normal.custom-burst-summary' then
                        pool[id]=true
                    end
                end
            end
            toolkit_compiler.validate_layout(section[level],{controls=pool})
        end
        if section.id=='per-client' then
            allowed(section.advanced,{'label','disclosure','section'},where..'.advanced')
            equals(section.advanced.disclosure,'independent',where..'.advanced.disclosure')
            equals(section.advanced.section,'per-client',where..'.advanced.section')
            nonempty(section.advanced.label,where..'.advanced.label')
        else check(section.advanced==nil,where,'unsupported aggregate Expert editing') end
    end
    local refs = unique_ids(e.references, 'editor.references')
    for _, ref in ipairs(e.references) do
        local where = 'editor.references.' .. ref.id
        allowed(ref, {'id','relation','destination','rule','placement','severity','label'}, where)
        check(relations[ref.relation], where, 'unknown typed relation')
        local resource_relation
        for _, rref in ipairs(r.relationships) do if rref.id == ref.relation then resource_relation = rref; break end end
        check(resource_relation.destination == ref.destination, where, 'invalid typed destination')
        check(ref.rule == 'related-resource' or active_rules[ref.rule], where, 'unknown relation rule')
        check(ref.placement == 'normal.context' or ref.placement == 'expert.context', where .. '.placement', 'unknown placement')
        if ref.rule == 'eligible-wan-capacity' then equals(ref.severity, 'conditional-warning', where .. '.severity') end
        nonempty(ref.label, where .. '.label')
    end
    check(refs['wan-capacity'] and refs['radio-attachments'], 'editor.references', 'required references missing')
    local actions = unique_ids(e.actions, 'editor.actions')
    for _, action in ipairs(e.actions) do
        allowed(action, {'id','type','compare','operation','expects','states','on_rejection'}, 'editor.actions.' .. action.id)
        check(action_types[action.type], 'editor.actions.' .. action.id, 'unknown action')
    end
    check(actions.review and actions.submit and actions.reconcile, 'editor.actions', 'required actions missing')
    local submit_action
    for _, action in ipairs(e.actions) do if action.id == 'submit' then submit_action = action; break end end
    equals(submit_action.operation, 'local-network.bandwidth.set', 'editor.actions.submit.operation')
    equals(submit_action.on_rejection, 'preserve-draft', 'editor.actions.submit.on_rejection')
    check(table.concat(array(submit_action.expects, 'editor.actions.submit.expects'), ',') == 'network-id,expected-revision,authority-epoch', 'editor.actions.submit.expects', 'required authority context')
    allowed(e.accessibility, {'slider','preset_group','detail_transition','error_reporting','motion','unit_change','custom_burst'}, 'editor.accessibility')
    equals(e.accessibility.slider, 'paired-precise-input', 'editor.accessibility.slider')
    equals(e.accessibility.motion, 'respect-reduced-motion', 'editor.accessibility.motion')
    equals(e.accessibility.unit_change, 'reinterpret-visible-number', 'editor.accessibility.unit_change')
    equals(e.accessibility.custom_burst, 'non-binary-summary', 'editor.accessibility.custom_burst')
end

local scenario_kinds = { preset=true, capacity=true, operation=true, presentation=true, capability=true, draft=true }
local function validate_scenarios(s, presets)
    allowed(s, {'schema','id','seed','cases'}, 'scenarios')
    equals(s.schema, 'devicecode.ui.network-bandwidth-scenarios/1', 'scenarios.schema')
    equals(s.id, 'network.bandwidth.scenarios', 'scenarios.id')
    positive_integer(s.seed, 'scenarios.seed')
    unique_ids(s.cases, 'scenarios.cases')
    for _, case in ipairs(s.cases) do
        local where = 'scenarios.cases.' .. case.id
        allowed(case, {'id','kind','preset','network_limit_kbit','eligible_wan_limit_kbit','has_grant','revision_matches','transitions','selection','expect','initial_preset','steps'}, where)
        check(scenario_kinds[case.kind], where .. '.kind', 'unknown scenario kind')
        object(case.expect, where .. '.expect')
        if case.kind == 'preset' then
            check(presets[case.preset], where .. '.preset', 'unknown preset')
            allowed(case.expect, {'download_kbit','peak_kbit','burst_budget_bytes','upload_kbit'}, where .. '.expect')
        elseif case.kind == 'capacity' then
            positive_integer(case.network_limit_kbit, where .. '.network_limit_kbit')
            positive_integer(case.eligible_wan_limit_kbit, where .. '.eligible_wan_limit_kbit')
            allowed(case.expect, {'outcome','relation','blocks_submission'}, where .. '.expect')
        elseif case.kind == 'operation' then
            check(type(case.has_grant) == 'boolean' and type(case.revision_matches) == 'boolean', where, 'missing operation inputs')
            allowed(case.expect, {'outcome','intent_written','applied'}, where .. '.expect')
        elseif case.kind == 'presentation' then
            array(case.transitions, where .. '.transitions')
            allowed(case.expect, {'draft_unchanged','authority_unchanged'}, where .. '.expect')
        elseif case.kind == 'capability' then
            nonempty(case.selection, where .. '.selection')
            allowed(case.expect, {'outcome'}, where .. '.expect')
        elseif case.kind == 'draft' then
            check(presets[case.initial_preset], where .. '.initial_preset', 'unknown initial preset')
            for _, step in ipairs(array(case.steps, where .. '.steps')) do
                allowed(step, {'operation','args'}, where .. '.steps')
                check(draft_model.allowed_operations[step.operation], where, 'unknown draft operation')
                object(step.args, where .. '.steps.args')
            end
            allowed(case.expect, {'preset','detail','locale','burst_mode','peak_kbit','sustained_kbit','burst_budget_bytes','aggregate_download_kbit'}, where .. '.expect')
        end
    end
end

function M.validate(defs)
    defs = defs or defaults
    allowed(defs, {'resource','capabilities','editor','scenarios'}, 'root')
    check_data_only(defs, 'root')
    local fields, relations = validate_resource(defs.resource)
    local presets, constraints = validate_capabilities(defs.capabilities)
    validate_editor(defs.editor, defs.resource, defs.capabilities, fields, relations, constraints)
    validate_scenarios(defs.scenarios, presets)
    return true
end

-- Integer-only model of a one-second *excess* token budget. This is a
-- specification calculation, not a measurement of Linux HTB performance.
function M.expand_preset(preset_id, defs)
    defs = defs or defaults
    M.validate(defs)
    return draft_model.expand_preset(preset_id, defs.capabilities)
end

-- Deterministic NET segment shaping projection. Requires an independent NET
-- and kernel-level integration test before deployment to physical hardware.
function M.to_net_shaping(policy, opts)
    opts = opts or {}
    draft_model.validate_policy(policy, defaults.capabilities)
    equals(policy.mode, 'budgeted_peak', 'policy.mode')
    equals(policy.scope, 'ip-host', 'policy.scope')
    equals(policy.queue.discipline, 'fq_codel', 'policy.queue.discipline')
    for _, dir in ipairs({'download','upload'}) do
        positive_integer(policy[dir].sustained_bps, 'policy.' .. dir .. '.sustained_bps')
        positive_integer(policy[dir].peak_bps, 'policy.' .. dir .. '.peak_bps')
        positive_integer(policy[dir].burst_budget_bytes, 'policy.' .. dir .. '.burst_budget_bytes')
        check(policy[dir].peak_bps >= policy[dir].sustained_bps, 'policy.' .. dir, 'peak below sustained')
    end
    local function direction(v)
        return {
            enabled = true,
            sustained_rate = tostring(v.sustained_bps) .. 'bit',
            peak_rate = tostring(v.peak_bps) .. 'bit',
            burst_budget = tostring(v.burst_budget_bytes), -- tc byte value, deliberately unitless
        }
    end
    local out = {
        enabled = true,
        host_default = {
            mode = 'budgeted_peak', all_hosts = true,
            download = direction(policy.download), upload = direction(policy.upload),
            fq_codel = copy(policy.queue.parameters),
        },
    }
    for _, dir in ipairs({'download','upload'}) do
        local amount = (opts[dir .. '_limit_kbit'] and opts[dir .. '_limit_kbit'] * 1000) or
            (policy.aggregate and policy.aggregate[dir] and policy.aggregate[dir].limit_bps)
        if amount then
            positive_integer(amount, 'opts.' .. dir .. '_limit_bps')
            out[dir] = { enabled = true, limit = tostring(amount) .. 'bit' }
        end
    end
    return out
end

-- A model-only check: in an ideal excess-token model, one second at 4R
-- consumes the allowance. Not a tc/kernel timing test or an SLA.
function M.ideal_burst_allows(policy, requested_bps, duration_ms)
    positive_integer(requested_bps, 'burst.requested_bps')
    positive_integer(duration_ms, 'burst.duration_ms')
    if requested_bps > policy.download.peak_bps then return false end
    local excess = math.max(0, requested_bps - policy.download.sustained_bps) * duration_ms / 1000
    return excess <= policy.download.burst_budget_bytes * 8
end

function M.capacity_result(network_limit_kbit, eligible_wan_limit_kbit)
    positive_integer(network_limit_kbit, 'capacity.network_limit_kbit')
    positive_integer(eligible_wan_limit_kbit, 'capacity.eligible_wan_limit_kbit')
    if eligible_wan_limit_kbit < network_limit_kbit then
        return { outcome = 'conditional-warning', relation = 'eligible-upstreams', blocks_submission = false }
    end
    return { outcome = 'ok', blocks_submission = false }
end

-- Deterministic *scenario* state transition; actual authority stays in Control.
function M.operation_scenario(has_grant, revision_matches)
    if not has_grant then return {outcome = 'rejected-unauthorised', intent_written = false} end
    if not revision_matches then return {outcome = 'rejected-stale-revision', intent_written = false} end
    return {outcome = 'accepted-pending', intent_written = true, applied = false}
end

-- Pure model adapters; not a substitute for Control server-side authorisation.
M.new_draft = draft_model.new_draft
M.apply_edit = draft_model.apply
M.match_preset = draft_model.match_preset
M.rate_from_display = draft_model.from_display
M.rate_to_display = draft_model.to_display
M.rate_to_slider = draft_model.to_slider
M.rate_from_slider = draft_model.from_slider
M.slider_key_rate = draft_model.slider_key_rate
M.is_visible = draft_model.is_visible

function M.compile(defs)
    defs = defs or defaults
    M.validate(defs)
    local prepared = {}
    for _, preset in ipairs(defs.capabilities.presets) do
        prepared[#prepared + 1] = draft_model.expand_preset(preset.id, defs.capabilities)
    end
    return {
        schema = 'devicecode.ui.network-bandwidth-manifest/4',
        resource = copy(defs.resource),
        capabilities = copy(defs.capabilities),
        editor = copy(defs.editor),
        expanded_presets = prepared,
        -- Exclude deterministic development scenarios from the browser manifest.
    }
end

return M
