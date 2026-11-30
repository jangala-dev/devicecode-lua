local compiler = require 'services.ui.description.toolkit.compiler'
local bandwidth = require 'services.ui.description.network.bandwidth.compiler'
local shell = require 'services.ui.description.compiler'
local tablex = require 'shared.table'
local M = {}
local function toolkit() return tablex.deep_copy(require 'services.ui.description.toolkit') end
local function editor() return tablex.deep_copy(require 'services.ui.description.network.bandwidth.editor') end
local function rejects(fn, fragment)
    local ok, err = pcall(fn)
    assert(not ok, 'expected rejection')
    assert(tostring(err):find(fragment,1,true),tostring(err))
end
function M.test_startup_manifest_carries_checked_toolkit_and_compositions()
    local manifest = shell.compile()
    assert(manifest.toolkit.schema=='devicecode.ui.toolkit/2')
    assert(manifest.toolkit.writing.schema=='devicecode.ui.writing-contexts/1')
    assert(manifest.toolkit.writing.locales.ar.direction=='rtl')
    assert(manifest.toolkit.writing.locales['en-GB'].direction=='ltr')
    assert(manifest.toolkit.controls['quantity-field'].unit_selector=='segmented-radio')
    assert(manifest.toolkit.css_variables['--ui-card-comfortable']=='300px')
    assert(manifest.network_bandwidth.editor.presentations.normal.layout.children[2].type=='responsive-grid')
    assert(manifest.network_bandwidth.editor.presentations.normal.layout.children[2].max_columns==2)
end
function M.test_writing_context_rejects_physical_layout_and_untested_vertical_modes()
    local t=toolkit();t.writing.layout='physical-left-right'
    rejects(function()compiler.compile(t)end,'unsupported writing context')
    t=toolkit();t.writing.locales.ar.writing_mode='vertical-rl'
    rejects(function()compiler.compile(t)end,'unsupported writing mode')
    t=toolkit();t.writing.locales.fr.direction='rtl'
    rejects(function()compiler.compile(t)end,'unsupported writing mode')
end
function M.test_text_contract_is_compiled_and_finite()
    local text=compiler.compile().text
    assert(text.schema=='devicecode.ui.text/1')
    assert(text.interpolation=='isolate-parameters')
    assert(text.fallback=='annotated-en-GB')
    assert(text.lifecycle=='reactive-text-only')
    assert(text.quantity.format=='intl-number' and text.quantity.isolation=='ltr')
end
function M.test_text_contract_rejects_browser_code_and_unsafe_formats()
    local t=toolkit();t.text.script='document.cookie'
    rejects(function()compiler.compile(t)end,'unknown field')
    t=toolkit();t.text.quantity.format='eval'
    rejects(function()compiler.compile(t)end,'unsupported quantity policy')
    t=toolkit();t.text.roles[1]='arbitrary-html'
    rejects(function()compiler.compile(t)end,'unsupported entry')
end
function M.test_token_validation_rejects_arbitrary_css_and_unbounded_geometry()
    local t=toolkit(); t.tokens.card_min_width_px.comfortable=99999
    rejects(function() compiler.compile(t) end,'out of range')
    t=toolkit(); t.tokens.spacing_px.normal='calc(1px + var(--x))'
    rejects(function() compiler.compile(t) end,'out of range')
    t=toolkit(); t.css='body { display:none }'
    rejects(function() compiler.compile(t) end,'unknown field')
end
function M.test_compound_controls_cannot_change_semantic_contracts()
    local t=toolkit(); t.controls['quantity-field'].unit_changes='rescale-policy'
    rejects(function() compiler.compile(t) end,'unsupported compound field contract')
    t=toolkit(); t.controls['segmented-choice'].accessibility='div-buttons'
    rejects(function() compiler.compile(t) end,'unsupported selector contract')
end
function M.test_toolkit_rejects_executable_tables_and_cycles()
    local t=toolkit(); t.tokens.extra=function()end
    rejects(function() compiler.compile(t) end,'non-data value')
    t=toolkit(); t.tokens.loop=t
    rejects(function() compiler.compile(t) end,'cyclic description')
end
function M.test_layout_rejects_unknown_primitives_and_props()
    local e=editor(); e.presentations.normal.layout.children[2].type='arbitrary-html'
    local defs={resource=require 'services.ui.description.network.resource',
        capabilities=require 'services.ui.description.network.bandwidth.capabilities',
        editor=e,scenarios=require 'services.ui.description.network.bandwidth.scenarios'}
    rejects(function() bandwidth.compile(defs) end,'unknown layout primitive')
    e=editor();e.presentations.normal.layout.children[2].style='width:100vw;'
    defs.editor=e
    rejects(function() bandwidth.compile(defs) end,'unknown field')
end
function M.test_all_declared_controls_must_appear_once()
    local e=editor()
    table.remove(e.presentations.normal.layout.children, 1)
    local defs={resource=require 'services.ui.description.network.resource',
        capabilities=require 'services.ui.description.network.bandwidth.capabilities',
        editor=e,scenarios=require 'services.ui.description.network.bandwidth.scenarios'}
    rejects(function() bandwidth.compile(defs) end,'missing control preset')
    e=editor()
    table.insert(e.presentations.essential.layout.children,{type='control',id='preset'})
    defs.editor=e
    rejects(function() bandwidth.compile(defs) end,'duplicate control reference')
end
function M.test_expert_inheritance_is_explicit_and_validated()
    local e=editor()
    e.presentations.expert.layout.children[1].exclude={'upload','expert'}
    local defs={resource=require 'services.ui.description.network.resource',
        capabilities=require 'services.ui.description.network.bandwidth.capabilities',
        editor=e,scenarios=require 'services.ui.description.network.bandwidth.scenarios'}
    rejects(function() bandwidth.compile(defs) end,'missing control upload')
    e=editor();e.presentations.expert.layout.children[1].ref='arbitrary'
    defs.editor=e
    rejects(function() bandwidth.compile(defs) end,'invalid presentation reference')
end
function M.test_automatic_layout_never_uses_viewport_breakpoint()
    local e=editor()
    local grid=e.presentations.normal.layout.children[2]
    assert(grid.min_width=='comfortable' and grid.max_columns==2)
    assert(grid.breakpoint==nil and grid.viewport==nil)
end
function M.test_native_select_category_has_bounded_logical_geometry()
    local out=compiler.compile()
    assert(out.controls['native-select'].arrow=='inset-chevron')
    assert(out.css_variables['--ui-select-padding-end']=='44px')
    assert(out.css_variables['--ui-select-chevron-inset']=='16px')
    local t=toolkit();t.controls['native-select'].chevron_inset_px=40
    rejects(function() compiler.compile(t) end,'out of range')
    t=toolkit();t.controls['native-select'].minimum_end_padding_px=36
    t.controls['native-select'].chevron_inset_px=24
    rejects(function() compiler.compile(t) end,'not enough space')
end
function M.test_peer_workspaces_are_data_only_and_bounded()
    local out=bandwidth.compile()
    local sections=out.editor.workspaces.sections
    assert(sections[1].id=='per-client' and sections[2].id=='whole-network')
    assert(sections[1].advanced.disclosure=='independent')
    assert(sections[2].advanced==nil)
    assert(out.editor.workspaces.layout=='stack')
    for _,section in ipairs(sections) do
        assert(section.card.role=='primary-workspace')
    end
    local e=editor();e.workspaces.sections[2].advanced={label='bad',disclosure='independent',section='whole-network'}
    local defs={resource=require 'services.ui.description.network.resource',
        capabilities=require 'services.ui.description.network.bandwidth.capabilities',
        editor=e,scenarios=require 'services.ui.description.network.bandwidth.scenarios'}
    rejects(function() bandwidth.compile(defs) end,'unsupported aggregate Expert editing')
    e=editor();e.workspaces.sections[1].normal.children[2].children[1].id='normal.preset'
    defs.editor=e
    rejects(function() bandwidth.compile(defs) end,'duplicate control reference')
end
function M.test_typography_profiles_compile_as_strict_data_only_contract()
    local compiled = compiler.compile()
    local typography = compiled.typography
    assert(typography.schema == 'devicecode.ui.typography-profile/1')
    assert(typography.locale_profiles['zh-Hans'] == 'han')
    assert(typography.locale_profiles.ar == 'arabic')
    assert(typography.locale_profiles.sw == 'latin')
    assert(typography.profiles.han.roles.body.size_percent == 100)
    assert(typography.candidate_size_percent.han.body == 108)
    assert(typography.workshop.text_size_percent[3] == 200)
    assert(require('services.ui.description.compiler').compile().toolkit.typography.schema == typography.schema)
end
function M.test_typography_rejects_executable_rules_unsafe_fonts_and_out_of_bounds_values()
    local t=toolkit()
    t.typography.profiles.han.font = 'url(https://remote.example/font.woff)'
    rejects(function() compiler.compile(t) end, 'unsupported system font')
    t=toolkit(); t.typography.candidate_size_percent.han.body=250
    rejects(function() compiler.compile(t) end, 'out of range')
    t=toolkit(); t.typography.profiles.arabic.roles.body.line_height_percent=250
    rejects(function() compiler.compile(t) end, 'out of range')
    t=toolkit(); t.typography.workshop.eval = 'document.cookie'
    rejects(function() compiler.compile(t) end, 'unknown field')
    t=toolkit(); t.typography.candidate_size_percent.han.body=function() return 100 end
    rejects(function() compiler.compile(t) end, 'non-data value')
end
function M.test_typography_mappings_are_complete_and_workshop_only()
    local t=toolkit()
    t.typography.locale_profiles.sw=nil
    rejects(function() compiler.compile(t) end, 'wrong script mapping')
    t=toolkit(); t.typography.roles[2]='button'
    rejects(function() compiler.compile(t) end, 'unknown role')
    t=toolkit(); t.typography.workshop.text_size_percent={100,200}
    rejects(function() compiler.compile(t) end, 'unsupported test sizes')
end
function M.test_card_roles_have_bounded_spatial_contracts()
    local t=compiler.compile()
    assert(t.cards['primary-workspace'].placement=='own-row')
    assert(t.cards['resource-summary'].placement=='share-row')
    assert(t.cards['collection-item'].overflow=='scroll-peers')
    local modified=toolkit()
    modified.cards['resource-summary'].placement='own-row'
    assert(compiler.compile(modified).cards['resource-summary'].placement=='own-row',
        'a supported card placement must be editable in Lua')
    modified=toolkit();modified.cards['primary-workspace'].placement='absolute'
    rejects(function() compiler.compile(modified) end,'unsupported card characteristic')
    modified=toolkit();modified.cards['resource-summary'].style='width:100vw;'
    rejects(function() compiler.compile(modified) end,'unknown field')
    modified=toolkit();modified.cards['focused-action']=nil
    rejects(function() compiler.compile(modified) end,'expected plain table')
    modified=editor();modified.workspaces.sections[1].card.role='resource-summary'
    local defs={resource=require 'services.ui.description.network.resource',
        capabilities=require 'services.ui.description.network.bandwidth.capabilities',
        editor=modified,scenarios=require 'services.ui.description.network.bandwidth.scenarios'}
    rejects(function() bandwidth.compile(defs) end,'wrong card role')
end
function M.test_quantity_unit_description_is_an_atomic_policy_action()
    local e=editor()
    assert(e.schema=='devicecode.ui.network-bandwidth-editor/4')
    assert(e.operations[#e.operations].id=='reinterpret-rate-unit')
    local fields={e.presentations.normal.controls[2],e.presentations.normal.controls[3],
        e.presentations.expert.sections[2].controls[1],e.presentations.expert.sections[2].controls[2]}
    for _,control in ipairs(fields) do
        assert(control.unit_entry=='reinterpret-visible-number')
        assert(control.unit_action.operation=='reinterpret-rate-unit')
        assert(control.unit_action.read_only_operation=='set-unit')
    end
    local defs={resource=require 'services.ui.description.network.resource',
        capabilities=require 'services.ui.description.network.bandwidth.capabilities',
        editor=e,scenarios=require 'services.ui.description.network.bandwidth.scenarios'}
    e.presentations.normal.controls[2].unit_action.operation='unregistered-js-handler'
    rejects(function() bandwidth.compile(defs) end,'unit_action.operation')
end
return M
