local compiler = require 'services.ui.description.network.bandwidth.compiler'
local shell_compiler = require 'services.ui.description.compiler'
local segments = require 'services.net.domain.segments'
local tablex = require 'shared.table'
local M = {}

local function source()
    return {
        resource = tablex.deep_copy(require 'services.ui.description.network.resource'),
        capabilities = tablex.deep_copy(require 'services.ui.description.network.bandwidth.capabilities'),
        editor = tablex.deep_copy(require 'services.ui.description.network.bandwidth.editor'),
        scenarios = tablex.deep_copy(require 'services.ui.description.network.bandwidth.scenarios'),
    }
end
local function rejects(defs, needle)
    local ok, err = pcall(compiler.compile, defs)
    assert(not ok, 'expected invalid description to fail')
    if needle then assert(tostring(err):find(needle, 1, true), tostring(err)) end
end
local function no_code_or_cycles(value, visited)
    local kind = type(value)
    assert(kind == 'nil' or kind == 'boolean' or kind == 'string' or kind == 'number' or kind == 'table', 'non-data manifest value')
    if kind ~= 'table' then return end
    visited = visited or {}
    assert(not visited[value], 'reused/cyclic table in manifest')
    visited[value] = true
    for key, child in pairs(value) do
        assert(type(key) == 'number' or type(key) == 'string', 'invalid key type')
        no_code_or_cycles(child, visited)
    end
end

function M.test_compiles_at_shell_startup_without_frontend_changes()
    local out = shell_compiler.compile()
    assert(out.schema == 'devicecode.ui.shell-manifest/2')
    assert(out.network_bandwidth.schema == 'devicecode.ui.network-bandwidth-manifest/4')
    assert(out.network_bandwidth.resource.id == 'local-network')
    assert(out.network_bandwidth.editor.presentations.essential.component == 'preset-choice')
    assert(out.network_bandwidth.editor.presentations.normal.component == 'policy-form')
    assert(out.network_bandwidth.editor.presentations.expert.extends == 'normal')
    assert(out.network_bandwidth.capabilities.supported.cake == false)
    assert(out.network_bandwidth.capabilities.supported.custom_burst_write == true)
    assert(out.network_bandwidth.scenarios == nil, 'development scenarios must not be sent to the browser')
    no_code_or_cycles(out.network_bandwidth)
end

function M.test_all_four_presets_have_exact_rates_and_one_second_excess_allowances()
    local expected = {
        ['text-voice'] = {125, 500, 46875, 125},
        ['basic-sd'] = {500, 2000, 187500, 250},
        ['normal-hd'] = {2000, 8000, 750000, 500},
        ['fast-4k'] = {16000, 64000, 6000000, 2000},
    }
    for id, v in pairs(expected) do
        local p = compiler.expand_preset(id)
        assert(p.scope == 'ip-host' and p.mode == 'budgeted_peak' and p.queue.discipline == 'fq_codel')
        assert(p.download.sustained_bps == v[1]*1000 and p.download.peak_bps == v[2]*1000)
        assert(p.download.burst_budget_bytes == v[3] and p.upload.sustained_bps == v[4]*1000)
        assert(p.upload.peak_bps == p.upload.sustained_bps and p.upload.speed_burst == false)
        assert(p.download.excess_budget_bits == 3 * p.download.sustained_bps)
        assert(compiler.ideal_burst_allows(p, v[2]*1000, 1000))
        assert(not compiler.ideal_burst_allows(p, v[2]*1000, 1001))
        assert(not compiler.ideal_burst_allows(p, v[2]*1000 + 1, 1))
    end
end

function M.test_compiled_preset_maps_to_real_net_normaliser()
    local caps = require 'services.ui.description.network.bandwidth.capabilities'
    for _, preset in ipairs(caps.presets) do
        local p = compiler.expand_preset(preset.id)
        local out = compiler.to_net_shaping(p, { download_limit_kbit = 20480, upload_limit_kbit = 4096 })
        local segment, err = segments.normalise_record('jan', {
            name = 'Jangala', shaping = out,
        }, {'net', 'segments', 'jan'})
        assert(segment, tostring(err))
        local h = segment.shaping.host_default
        assert(h.mode == 'budgeted_peak' and h.all_hosts)
        assert(h.download.sustained_rate == tostring(p.download.sustained_bps) .. 'bit')
        assert(h.download.peak_rate == tostring(p.download.peak_bps) .. 'bit')
        assert(h.download.burst_budget == tostring(p.download.burst_budget_bytes))
        assert(h.upload.sustained_rate == h.upload.peak_rate)
        assert(h.upload.burst_budget == tostring(p.upload.burst_budget_bytes))
        assert(h.fq_codel.target == '5ms' and h.fq_codel.interval == '100ms')
        assert(segment.shaping.download.limit == '20480000bit')
        assert(segment.shaping.upload.limit == '4096000bit')
    end
end

function M.test_simulation_fixtures_match_derived_policies()
    local scenarios = require 'services.ui.description.network.bandwidth.scenarios'
    local checked = 0
    for _, scenario in ipairs(scenarios.cases) do
        if scenario.kind == 'preset' then
            local p = compiler.expand_preset(scenario.preset)
            assert(p.download.sustained_bps == scenario.expect.download_kbit*1000, scenario.id)
            assert(p.download.peak_bps == scenario.expect.peak_kbit*1000, scenario.id)
            assert(p.download.burst_budget_bytes == scenario.expect.burst_budget_bytes, scenario.id)
            assert(p.upload.sustained_bps == scenario.expect.upload_kbit*1000, scenario.id)
            checked = checked + 1
        elseif scenario.kind == 'capacity' then
            local out = compiler.capacity_result(scenario.network_limit_kbit, scenario.eligible_wan_limit_kbit)
            for k, v in pairs(scenario.expect) do assert(out[k] == v, scenario.id .. '.' .. k) end
            checked = checked + 1
        elseif scenario.kind == 'operation' then
            local out = compiler.operation_scenario(scenario.has_grant, scenario.revision_matches)
            for k, v in pairs(scenario.expect) do assert(out[k] == v, scenario.id .. '.' .. k) end
            checked = checked + 1
        elseif scenario.kind == 'presentation' then
            local draft = compiler.new_draft(compiler.expand_preset('normal-hd'))
            local prior = tablex.deep_copy(draft.policy)
            for _, value in ipairs(scenario.transitions) do
                -- Explicit parentheses avoid treating the English locale as a detail level.
                op = (value == 'fr' or value == 'en-GB') and 'set-locale' or 'set-detail'
                draft = compiler.apply_edit(draft, op, { value = value })
            end
            assert(compiler.match_preset(draft.policy) == compiler.match_preset(prior))
            assert(draft.policy.download.peak_bps == prior.download.peak_bps)
            assert(draft.dirty == false and scenario.expect.draft_unchanged and scenario.expect.authority_unchanged)
            checked = checked + 1
        elseif scenario.kind == 'capability' then
            assert(scenario.selection == 'cake' and scenario.expect.outcome == 'rejected-unsupported')
            assert(require('services.ui.description.network.bandwidth.capabilities').supported.cake == false)
            checked = checked + 1
        elseif scenario.kind == 'draft' then
            local draft = compiler.new_draft(compiler.expand_preset(scenario.initial_preset))
            for _, step in ipairs(scenario.steps) do
                local args = tablex.deep_copy(step.args)
                if args.kbit then args.bps=args.kbit*1000;args.kbit=nil end
                if args.peak_kbit then args.peak_bps=args.peak_kbit*1000;args.peak_kbit=nil end
                draft = compiler.apply_edit(draft, step.operation, args, { can_write = true })
            end
            local out = scenario.expect
            if out.preset then assert(compiler.match_preset(draft.policy) == out.preset, scenario.id .. ': preset') end
            if out.detail then assert(draft.view.detail == out.detail, scenario.id .. ': detail') end
            if out.locale then assert(draft.view.locale == out.locale, scenario.id .. ': locale') end
            if out.burst_mode then assert(draft.policy.download.burst_mode == out.burst_mode, scenario.id .. ': burst') end
            if out.sustained_kbit then assert(draft.policy.download.sustained_bps == out.sustained_kbit*1000, scenario.id .. ': sustained') end
            if out.peak_kbit then assert(draft.policy.download.peak_bps == out.peak_kbit*1000, scenario.id .. ': peak') end
            if out.burst_budget_bytes then assert(draft.policy.download.burst_budget_bytes == out.burst_budget_bytes, scenario.id .. ': budget') end
            if out.aggregate_download_kbit then assert(draft.policy.aggregate.download.limit_bps == out.aggregate_download_kbit*1000, scenario.id .. ': aggregate') end
            checked = checked + 1
        end
    end
    assert(checked == 15, 'missing or unexecuted scenario cases')
end

function M.test_description_validation_rejects_unsupported_or_unsafe_fields()
    local defs = source(); defs.capabilities.supported.cake = true
    rejects(defs, 'capabilities.supported.cake')
    defs = source(); defs.capabilities.standard_burst.peak_multiplier = 8
    rejects(defs, 'peak_multiplier')
    defs = source(); defs.capabilities.presets[1].id = defs.capabilities.presets[2].id
    rejects(defs, 'duplicate id')
    defs = source(); defs.capabilities.presets[1].download_kbit = -20
    rejects(defs, 'download_kbit')
    defs = source(); defs.capabilities.constraints[1].rule = 'arbitrary-lua-function'
    rejects(defs, 'unsupported rule')
    defs = source(); defs.editor.presentations.normal.controls[2].path = 'secret.value'
    rejects(defs, 'undeclared resource path')
    defs = source(); defs.editor.presentations.expert.sections[1].controls[3].choices = {'fq_codel', 'cake'}
    rejects(defs, 'unsupported queue choice')
    defs = source(); defs.editor.presentations.normal.controls[2].type = 'html-script'
    rejects(defs, 'unsupported renderer primitive')
    defs = source(); defs.scenarios.cases[1].preset = 'nonexistent'
    rejects(defs, 'unknown preset')
    defs = source(); defs.capabilities.presets[1].render = function() return 'untrusted' end
    rejects(defs, 'executable/non-data value')
    defs = source(); defs.editor._cycle = defs.editor
    rejects(defs, 'cyclic description')
end

function M.test_projection_copies_values_and_rejects_invalid_modes()
    local p = compiler.expand_preset('basic-sd')
    local out = compiler.to_net_shaping(p)
    out.host_default.fq_codel.target = '77ms'
    assert(p.queue.parameters.target == '5ms', 'NET projection must not mutate policy')
    p.mode = 'borrow_to_ceil'
    local ok = pcall(compiler.to_net_shaping, p)
    assert(not ok)
    p.mode = 'budgeted_peak'
    p.queue.discipline = 'cake'
    assert(not pcall(compiler.to_net_shaping, p))
end

function M.test_capacity_constraints_are_warnings_not_rejections()
    local warning = compiler.capacity_result(20480, 10240)
    assert(warning.outcome == 'conditional-warning' and not warning.blocks_submission)
    assert(warning.relation == 'eligible-upstreams')
    local no_warning = compiler.capacity_result(4096, 10240)
    assert(no_warning.outcome == 'ok' and not no_warning.blocks_submission)
end

function M.test_presets_are_independent_of_detail_and_authority()
    local e = require 'services.ui.description.network.bandwidth.editor'
    assert(e.draft.lifetime == 'across-detail-language-layout-route-transitions')
    assert(e.draft.preset_identity == 'matches-full-policy-only')
    assert(e.draft.presentation_changes == 'never-mutate-policy')
    assert(e.detail_override_scope == 'component-local')
    assert(e.actions[2].type == 'control-intent')
    local accepted = compiler.operation_scenario(true, true)
    assert(accepted.outcome == 'accepted-pending' and not accepted.applied)
end


local function fails(fn, needle)
    local ok, err = pcall(fn)
    assert(not ok, 'expected invalid draft operation to fail')
    if needle then assert(tostring(err):find(needle, 1, true), tostring(err)) end
end
local function editable(preset)
    return compiler.new_draft(compiler.expand_preset(preset or 'normal-hd'))
end
local write = { can_write = true }

function M.test_v2_standard_and_disabled_download_burst_derivations()
    local draft = editable()
    draft = compiler.apply_edit(draft, 'set-sustained-rate', { direction='download', bps=3000000 }, write)
    assert(draft.policy.download.burst_mode == 'standard')
    assert(draft.policy.download.peak_bps == 12000000)
    assert(draft.policy.download.burst_budget_bytes == 1125000)
    assert(compiler.match_preset(draft.policy) == 'custom')
    draft = compiler.apply_edit(draft, 'set-burst-mode', { direction='download', mode='disabled' }, write)
    assert(draft.policy.download.peak_bps == 3000000 and draft.policy.download.burst_mode == 'disabled')
    assert(draft.policy.download.burst_budget_bytes >= 1500)
    assert(draft.policy.upload.peak_bps == draft.policy.upload.sustained_bps)
    draft = compiler.apply_edit(draft, 'set-burst-mode', { direction='download', mode='standard' }, write)
    assert(draft.policy.download.peak_bps == 12000000 and draft.policy.download.burst_budget_bytes == 1125000)
    assert(draft.policy.download.target_peak_duration_ms == 1000)
end

function M.test_v2_custom_expert_burst_survives_detail_and_language_changes()
    local draft = editable()
    draft = compiler.apply_edit(draft, 'set-detail', { value='expert' })
    draft = compiler.apply_edit(draft, 'set-custom-burst', { direction='download', peak_bps=6144000, burst_budget_bytes=384000 }, write)
    assert(draft.policy.download.burst_mode == 'custom' and draft.policy.download.target_peak_duration_ms == nil)
    assert(compiler.match_preset(draft.policy) == 'custom')
    local ref = tablex.deep_copy(draft.policy)
    for _, args in ipairs({
        { 'set-detail', { value='normal' } }, { 'set-locale', { value='fr' } },
        { 'set-unit', { direction='download', value='Mbit/s' } },
        { 'set-layout', { value='phone' } }, { 'set-detail', { value='essential' } },
        { 'set-detail', { value='expert' } },
    }) do draft = compiler.apply_edit(draft, args[1], args[2]) end
    assert(draft.policy.download.peak_bps == ref.download.peak_bps)
    assert(draft.policy.download.burst_budget_bytes == ref.download.burst_budget_bytes)
    assert(draft.policy.download.burst_mode == 'custom')
    assert(draft.view.locale == 'fr' and draft.view.units.download == 'Mbit/s')
    local normal = require('services.ui.description.network.bandwidth.editor').presentations.normal
    assert(normal.controls[5].when.op == 'equals' and normal.controls[5].when.value == 'custom')
    draft = compiler.apply_edit(draft, 'set-burst-mode', { direction='download', mode='standard' }, write)
    assert(draft.policy.download.burst_mode == 'standard' and draft.policy.download.peak_bps == 8000000)
    assert(compiler.match_preset(draft.policy) == 'normal-hd')
end

function M.test_v2_custom_burst_rate_edit_never_destroys_custom_peak()
    local draft = editable()
    draft = compiler.apply_edit(draft, 'set-custom-burst', { direction='download', peak_bps=7000000, burst_budget_bytes=300000 }, write)
    draft = compiler.apply_edit(draft, 'set-sustained-rate', { direction='download', bps=3500000 }, write)
    assert(draft.policy.download.burst_mode == 'custom')
    assert(draft.policy.download.peak_bps == 7000000 and draft.policy.download.burst_budget_bytes == 300000)
    fails(function() compiler.apply_edit(draft, 'set-sustained-rate', { direction='download', bps=8000000 }, write) end, 'custom peak is below')
    assert(draft.policy.download.sustained_bps == 3500000, 'failed edit must not mutate draft')
end

function M.test_v2_exact_units_and_logarithmic_slider()
    for _, rate in ipairs({50000,51500,128000,512000,1001000,2048000,2501000,16384000,1000000000}) do
        for _, unit in ipairs({'kbit/s','Mbit/s'}) do
            local str = compiler.rate_to_display(rate, unit)
            assert(compiler.rate_from_display(str, unit) == rate, unit .. ':' .. str)
        end
    end
    assert(compiler.rate_to_display(1001000, 'Mbit/s') == '1.001')
    assert(compiler.rate_from_display('0.128', 'Mbit/s') == 128000)
    assert(compiler.rate_from_display('0.1285', 'Mbit/s') == 128500)
    assert(compiler.rate_from_display('51.5', 'kbit/s') == 51500)
    assert(compiler.rate_to_slider(50000) == 0)
    assert(compiler.rate_to_slider(1000000000) == 10000)
    assert(compiler.rate_from_slider(0) == 50000)
    assert(compiler.rate_from_slider(10000) == 1000000000)
    local prev = 0
    for i = 0, 10000 do
        local rate = compiler.rate_from_slider(i)
        assert(rate >= prev, 'piecewise slider must be monotonic')
        prev = rate
    end
    local d = editable()
    local original = d.policy.download.sustained_bps
    d = compiler.apply_edit(d, 'set-unit', { direction='download', value='Mbit/s' })
    assert(d.policy.download.sustained_bps == original and not d.dirty)
end

function M.test_v2_per_client_preset_changes_preserve_aggregate_policy()
    local d = editable('text-voice')
    d = compiler.apply_edit(d, 'set-aggregate-limit', { direction='download', bps=20480000 }, write)
    d = compiler.apply_edit(d, 'set-aggregate-limit', { direction='upload', bps=4096000 }, write)
    assert(compiler.match_preset(d.policy) == 'text-voice')
    d = compiler.apply_edit(d, 'select-preset', { preset='fast-4k' }, write)
    assert(compiler.match_preset(d.policy) == 'fast-4k')
    assert(d.policy.aggregate.download.limit_bps == 20480000 and d.policy.aggregate.upload.limit_bps == 4096000)
    local net = compiler.to_net_shaping(d.policy)
    assert(net.download.limit == '20480000bit' and net.upload.limit == '4096000bit')
    d = compiler.apply_edit(d, 'set-aggregate-limit', { direction='download' }, write)
    assert(d.policy.aggregate.download == nil and d.policy.aggregate.upload.limit_bps == 4096000)
end

function M.test_v2_preset_identity_is_full_policy_not_stored_label()
    local d = editable('basic-sd')
    d.policy.preset_id = 'fast-4k'
    assert(compiler.match_preset(d.policy) == 'basic-sd')
    d = compiler.apply_edit(d, 'set-sustained-rate', { direction='upload', bps=1001000 }, write)
    assert(compiler.match_preset(d.policy) == 'custom')
    assert(d.policy.upload.peak_bps == 1001000)
    d = compiler.apply_edit(d, 'select-preset', { preset='basic-sd' }, write)
    assert(compiler.match_preset(d.policy) == 'basic-sd' and d.policy.upload.sustained_bps == 250000)
end

function M.test_v2_permission_and_capability_boundaries()
    local d = editable()
    fails(function() compiler.apply_edit(d, 'select-preset', {preset='text-voice'}) end, 'write permission')
    fails(function() compiler.apply_edit(d, 'set-custom-burst', { direction='upload', peak_bps=1024000, burst_budget_bytes=3000 }, write) end, 'download-only')
    fails(function() compiler.apply_edit(d, 'set-burst-mode', { direction='download', mode='custom' }, write) end, 'standard or disabled')
    fails(function() compiler.apply_edit(d, 'set-rate-raw-htb', {}, write) end, 'unknown registered operation')
    fails(function() compiler.apply_edit(d, 'set-aggregate-limit', { direction='upload', bps=0 }, write) end, 'out of range')
    fails(function() compiler.apply_edit(d, 'set-detail', { value='superexpert' }) end, 'invalid detail')
    assert(d.policy.download.burst_mode == 'standard' and not d.dirty)
end

function M.test_v2_manifest_rejects_unsafe_declarative_operations_and_conditions()
    local defs = source()
    defs.editor.operations[2].effect = 'arbitrary-js'
    rejects(defs, 'effect')
    defs = source()
    defs.editor.presentations.normal.controls[2].on_change.operation = 'eval'
    rejects(defs, 'on_change.operation')
    defs = source()
    defs.editor.presentations.normal.controls[4].when.path = 'secrets.credentials'
    rejects(defs, 'when.path')
    defs = source()
    defs.editor.presentations.expert.sections[1].controls[3].choices = {'fq_codel','cake'}
    rejects(defs, 'unsupported queue choice')
    defs = source()
    defs.editor.references[1].destination = 'external.untrusted.script'
    rejects(defs, 'invalid typed destination')
    defs = source()
    defs.editor.presentations.expert.sections[1].controls[2].otherwise = 'editable'
    rejects(defs, 'otherwise')
    defs = source()
    defs.capabilities.rate_control.max_peak_bps = 400
    rejects(defs, 'insufficient peak ceiling')
end

function M.test_v2_locale_keys_exist_in_both_catalogues()
    local caps = require('services.ui.description.network.bandwidth.capabilities')
    local editor = require('services.ui.description.network.bandwidth.editor')
    local keys = {}
    local function add(key) if key then keys[key] = true end end
    for _, preset in ipairs(caps.presets) do add(preset.name_key); add(preset.description_key) end
    for _, level in ipairs({'essential','normal','expert'}) do
        local presentation = editor.presentations[level]
        for _, control in ipairs(presentation.controls or {}) do add(control.label) end
        for _, section in ipairs(presentation.sections or {}) do
            add(section.label)
            for _, control in ipairs(section.controls) do add(control.label) end
        end
    end
    for _, ref in ipairs(editor.references) do add(ref.label) end
    for _, locale in ipairs({'en-GB','fr'}) do
        local file = assert(io.open('../src/services/ui/www-demo/model/locales/' .. locale .. '.json', 'rb'))
        local content = file:read('*a'); file:close()
        -- This checks key coverage, not JSON parsing or translated text quality.
        for key in pairs(keys) do
            assert(content:find('"' .. key .. '":', 1, true), locale .. ' missing ' .. key)
        end
    end
end


function M.test_v2_conditional_visibility_is_executable_and_safe()
    local e = require('services.ui.description.network.bandwidth.editor')
    local essential = e.presentations.essential.controls
    local normal = e.presentations.normal.controls
    local d = editable()
    assert(not compiler.is_visible(essential[2], d))
    assert(compiler.is_visible(normal[4], d) and not compiler.is_visible(normal[5], d))
    d = compiler.apply_edit(d, 'set-custom-burst', { direction='download', peak_bps=6000000, burst_budget_bytes=150000 }, write)
    assert(compiler.is_visible(essential[2], d))
    assert(not compiler.is_visible(normal[4], d) and compiler.is_visible(normal[5], d))
    fails(function() compiler.is_visible({ when={ op='execute-js' } }, d) end, 'unregistered visibility')
end

function M.test_v2_typed_binding_and_policy_fields_cannot_be_redirected()
    local defs = source()
    defs.editor.presentations.normal.controls[2].path = 'bandwidth.per_client.upload.sustained_bps'
    rejects(defs, 'expected bandwidth.per_client.download.sustained_bps')
    defs = source()
    defs.editor.presentations.expert.sections[2].controls[1].on_change.direction = 'upload'
    rejects(defs, 'expected bandwidth.aggregate.upload.limit_bps')
    local d = editable()
    d.policy.queue.parameters.external_command = 'anything'
    fails(function() compiler.to_net_shaping(d.policy) end, 'unsupported field')
end

function M.test_scoped_detail_and_expert_disclosure_are_non_mutating()
    local d=editable()
    local initial=tablex.deep_copy(d.policy)
    d=compiler.apply_edit(d,'set-section-detail',{section='whole-network',value='normal'})
    d=compiler.apply_edit(d,'set-section-advanced',{section='per-client',value=true})
    assert(d.view.section_advanced['per-client']==true)
    d=compiler.apply_edit(d,'set-section-detail',{section='per-client',value='essential'})
    assert(d.view.section_details['whole-network']=='normal')
    assert(d.view.section_details['per-client']=='essential')
    assert(d.view.section_advanced['per-client']==false)
    fails(function() compiler.apply_edit(d,'set-section-advanced',{section='per-client',value=true}) end,'unsupported advanced disclosure')
    assert(d.policy.download.sustained_bps==initial.download.sustained_bps and not d.dirty)
    fails(function() compiler.apply_edit(d,'set-section-advanced',{section='whole-network',value=true}) end,'unsupported advanced disclosure')
end
function M.test_new_sample_locales_preserve_policy_and_units()
    local d=editable()
    local initial=tablex.deep_copy(d.policy)
    for _,locale in ipairs({'sw','ar','zh-Hans','fr','en-GB'}) do
        d=compiler.apply_edit(d,'set-locale',{value=locale})
        assert(d.view.locale==locale)
    end
    d=compiler.apply_edit(d,'set-unit',{direction='aggregate-download',value='Mbit/s'})
    assert(d.view.units['aggregate-download']=='Mbit/s')
    assert(d.policy.download.sustained_bps==initial.download.sustained_bps and not d.dirty)
end

function M.test_v3_unit_reinterpretation_updates_canonical_rate_and_burst_atomically()
    local draft_model=require 'services.ui.description.network.bandwidth.draft'
    local starting=draft_model.new_draft(compiler.expand_preset('normal-hd'))
    local out=draft_model.apply(starting,'reinterpret-rate-unit',
        {direction='download',text='4',unit='Mbit/s'},{can_write=true})
    assert(starting.policy.download.sustained_bps==2000000 and starting.view.units.download=='kbit/s')
    assert(out.policy.download.sustained_bps==4000000)
    assert(out.policy.download.peak_bps==16000000)
    assert(out.policy.download.burst_budget_bytes==1500000)
    assert(out.view.units.download=='Mbit/s' and out.dirty)
    local rejected=pcall(draft_model.apply,out,'reinterpret-rate-unit',
        {direction='download',text='4',unit='kbit/s'},{can_write=true})
    assert(not rejected,'sub-minimum rate must be rejected')
    assert(out.policy.download.sustained_bps==4000000 and out.view.units.download=='Mbit/s')
    rejected=pcall(draft_model.apply,starting,'reinterpret-rate-unit',
        {direction='upload',text='5',unit='Mbit/s'},{can_write=false})
    assert(not rejected,'unit reinterpretation is a write operation')
end

function M.test_v3_aggregate_unit_reinterpretation_is_independent_of_per_client_policy()
    local model=require 'services.ui.description.network.bandwidth.draft'
    local starting=model.new_draft(compiler.expand_preset('normal-hd'))
    local out=model.apply(starting,'reinterpret-rate-unit',
        {direction='aggregate-upload',text='5',unit='Mbit/s'},{can_write=true})
    assert(out.policy.aggregate.upload.limit_bps==5000000)
    assert(out.view.units['aggregate-upload']=='Mbit/s')
    assert(out.policy.upload.sustained_bps==500000)
    assert(starting.policy.aggregate==nil)
    local readonly=model.apply(starting,'set-unit',{direction='download',value='Mbit/s'}, {can_write=false})
    assert(readonly.policy.download.sustained_bps==2000000 and not readonly.dirty)
    assert(readonly.view.units.download=='Mbit/s')
end


function M.test_v4_precise_decimal_rates_are_canonical_integer_bits_per_second()
    assert(compiler.rate_from_display('512.5','kbit/s')==512500)
    assert(compiler.rate_from_display('6.921','Mbit/s')==6921000)
    assert(compiler.rate_to_display(512500,'kbit/s')=='512.5')
    assert(compiler.rate_to_display(6921000,'Mbit/s')=='6.921')
    assert(compiler.rate_from_display('51.001','kbit/s')==51001)
    assert(compiler.rate_from_display('0.050001','Mbit/s')==50001)
    fails(function() compiler.rate_from_display('50.0001','kbit/s') end, 'too many decimal places')
    fails(function() compiler.rate_from_display('0.0500001','Mbit/s') end, 'too many decimal places')
    fails(function() compiler.rate_from_display('1.2','kbit/s') end, 'out of range')
    fails(function() compiler.rate_from_display('1001','Mbit/s') end, 'out of range')
    local d=editable()
    d=compiler.apply_edit(d,'set-sustained-rate',{direction='upload',bps=6921000},write)
    assert(d.policy.upload.sustained_bps==6921000 and d.policy.upload.peak_bps==6921000)
    assert(compiler.to_net_shaping(d.policy).host_default.upload.sustained_rate=='6921000bit')
end

function M.test_v4_piecewise_slider_and_value_dependent_snapping()
    local caps=require 'services.ui.description.network.bandwidth.capabilities'
    local anchors=caps.rate_control.anchors
    assert(caps.rate_control.min_bps==50000 and caps.rate_control.max_bps==1000000000)
    for _,a in ipairs(anchors) do
        assert(compiler.rate_to_slider(a.rate_bps)==a.position)
        assert(compiler.rate_from_slider(a.position)==a.rate_bps)
    end
    local rates={55000,125000,725000,5000000,12000000,80000000,250000000}
    local intervals={25000,25000,50000,100000,1000000,5000000,10000000}
    for i,rate in ipairs(rates) do
        local snapped=compiler.rate_from_slider(compiler.rate_to_slider(rate))
        assert(snapped % intervals[i] == 0, 'wrong snapping quantum at '..rate)
    end
    assert(compiler.rate_to_slider(25000000)==5000,'midpoint should be 25 Mbit/s')
    local d=editable();local exact=6921000
    d=compiler.apply_edit(d,'set-sustained-rate',{direction='download',bps=exact},write)
    assert(d.policy.download.sustained_bps==exact,'typed rates must never be slider-snapped')
    assert(compiler.rate_from_slider(compiler.rate_to_slider(exact))~=exact,'slider should select a convenient number')
end

function M.test_v4_rate_feedback_is_declarative_and_cannot_compress_controls()
    local editor=require 'services.ui.description.network.bandwidth.editor'
    local controls={editor.presentations.normal.controls[2],editor.presentations.normal.controls[3],
        editor.presentations.expert.sections[2].controls[1],editor.presentations.expert.sections[2].controls[2]}
    for _,control in ipairs(controls) do
        assert(control.slider.scale=='network.bandwidth.rate_control' and control.slider.snap=='slider-only')
        assert(control.feedback.placement=='below-field' and control.feedback.reserve_lines==1)
        assert(control.feedback.growth=='intrinsic' and control.feedback.compress_controls==false)
    end
    local defs=source();defs.editor.presentations.normal.controls[2].feedback.compress_controls=true
    rejects(defs,'feedback.compress_controls')
    defs=source();defs.editor.presentations.normal.controls[2].slider.snap='all-edits'
    rejects(defs,'slider.snap')
end

function M.test_v4_compiler_rejects_inverted_anchors_and_snap_bands()
    local defs=source();defs.capabilities.rate_control.anchors[3].position=1999
    rejects(defs,'anchors')
    defs=source();defs.capabilities.rate_control.anchors[3].rate_bps=500000
    rejects(defs,'anchors')
    defs=source();defs.capabilities.rate_control.snapping.bands[3].step_bps=0
    rejects(defs,'step_bps')
    defs=source();defs.capabilities.rate_control.snapping.bands[5].below_bps=10000000
    rejects(defs,'band boundaries')
end


function M.test_v4_keyboard_slider_moves_by_declared_snap_steps()
    local start=6921000
    assert(compiler.slider_key_rate(start,'ArrowUp')==7000000)
    assert(compiler.slider_key_rate(start,'ArrowDown')==6900000)
    assert(compiler.slider_key_rate(500000,'ArrowDown')==475000)
    assert(compiler.slider_key_rate(500000,'ArrowUp')==550000)
    assert(compiler.slider_key_rate(start,'Home')==50000)
    assert(compiler.slider_key_rate(start,'End')==1000000000)
    assert(compiler.slider_key_rate(start,'Tab')==nil)
    assert(compiler.slider_key_rate(50000,'ArrowDown')==50000)
    local defs=source();defs.capabilities.rate_control.snapping.keyboard.page_steps=100
    rejects(defs,'page step count')
end

return M
