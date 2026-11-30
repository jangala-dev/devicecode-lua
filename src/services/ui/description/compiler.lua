-- Validation and deterministic compilation at UI listener startup.
-- No dynamic Lua execution, browser expressions, or arbitrary CSS declarations.
local M = {}
local shell = require 'services.ui.description.application_shell'
local navigation = require 'services.ui.description.primary_navigation'
local theme = require 'services.ui.description.jangala_theme'
local bandwidth_compiler = require 'services.ui.description.network.bandwidth.compiler'
local toolkit_compiler = require 'services.ui.description.toolkit.compiler'
local facets_compiler = require 'services.ui.description.resource_facets_compiler'
local charts_compiler = require 'services.ui.description.charts_compiler'
local source_cards_compiler = require 'services.ui.description.internet_source_card_compiler'

local function fail(where, reason)
    error('ui description: ' .. where .. ': ' .. reason, 0)
end
local function check(condition, where, reason)
    if not condition then fail(where, reason) end
end
local function nonempty(v) return type(v) == 'string' and v ~= '' end
local function keys_only(tbl, keys, where)
    check(type(tbl) == 'table', where, 'expected table')
    for key in pairs(tbl) do check(keys[key] == true, where, 'unknown key: ' .. tostring(key)) end
end
local function exact(v, expected, where)
    check(v == expected, where, 'expected ' .. expected)
end
local function int_between(value, minimum, maximum, where)
    check(type(value) == 'number' and value % 1 == 0 and value >= minimum and value <= maximum, where, 'out of range')
end
local function unique_items(items, where)
    check(type(items) == 'table' and #items > 0, where, 'expected non-empty list')
    local seen = {}
    for _, item in ipairs(items) do
        check(nonempty(item), where, 'empty identifier')
        check(not seen[item], where, 'duplicate identifier: ' .. item)
        seen[item] = true
    end
end

local icons = {house=true, wifi=true, globe=true, server=true, help=true, lock=true}
local colour_names = {primary=true,primary_dark=true,background=true,surface=true,ink=true,muted=true,border=true,focus=true,status_good=true,status_attention=true}
local token_groups = {
    spacing = {unit_px=true,shell_padding_px=true},
    navigation = {mobile_min_height_px=true,icon_px=true},
    radius = {surface_px=true,control_px=true},
    typography = {family=true,base_px=true},
    motion = {reduced_motion=true},
}
local css_tokens = {
    primary='--purple',primary_dark='--purple-dark',background='--canvas',
    surface='--surface',ink='--ink',muted='--muted',border='--line',
    focus='--focus',status_good='--good',status_attention='--alert',
}

function M.compile(defs)
    defs = defs or {shell=shell,navigation=navigation,theme=theme}
    local s, n, t = defs.shell, defs.navigation, defs.theme
    check(type(s)=='table' and type(n)=='table' and type(t)=='table', 'root', 'missing definitions')
    keys_only(s,{schema=true,id=true,header=true,main=true,entry=true,navigation=true,composition=true,breakpoint_px=true},'shell')
    exact(s.schema,'devicecode.ui.application-shell/2','shell.schema')
    check(nonempty(s.id),'shell.id','missing id')
    exact(s.navigation,n.id,'shell.navigation')
    int_between(s.breakpoint_px,480,2048,'shell.breakpoint_px')
    keys_only(s.header,{identity=true,actions=true},'shell.header')
    exact(s.header.identity,'product-identity','shell.header.identity')
    unique_items(s.header.actions,'shell.header.actions')
    local header_actions = {['language-entry']=true, ['notification-entry']=true, ['account-entry']=true}
    check(#s.header.actions==3, 'shell.header.actions', 'expected three header actions')
    for _, action in ipairs(s.header.actions) do
        check(header_actions[action], 'shell.header.actions', 'unsupported action: ' .. tostring(action))
    end
    -- unique_items() above already rejects duplicates; together these checks
    -- ensure all three controls are always present, before authentication too.
    keys_only(s.main,{landmark=true,scroll=true,skip_link=true},'shell.main')
    exact(s.main.landmark,'main','shell.main.landmark')
    exact(s.main.scroll,'independent','shell.main.scroll')
    check(s.main.skip_link==true,'shell.main.skip_link','required')
    keys_only(s.composition,{narrow=true,wide=true,monitoring=true},'shell.composition')
    exact(s.composition.narrow,'header-main-bottom-navigation','shell.composition.narrow')
    exact(s.composition.wide,'header-sidebar-main','shell.composition.wide')
    exact(s.composition.monitoring,'main-only','shell.composition.monitoring')

    -- The unauthenticated entry layout never includes a primary-navigation
    -- region. Only explicitly offered sign-in may appear beside Language.
    local e = s.entry
    keys_only(e,{navigation=true,layout=true,sign_in_behavior=true,header=true,examples=true},'shell.entry')
    exact(e.navigation,'none','shell.entry.navigation')
    exact(e.layout,'single-scroll','shell.entry.layout')
    exact(e.sign_in_behavior,'focused-view','shell.entry.sign_in_behavior')
    keys_only(e.header,{without_sign_in=true,with_sign_in=true},'shell.entry.header')
    local expected_header = {
        without_sign_in = {'language-entry'},
        with_sign_in = {'language-entry','sign-in-entry'},
    }
    for name,expected in pairs(expected_header) do
        unique_items(e.header[name],'shell.entry.header.'..name)
        check(#e.header[name] == #expected,'shell.entry.header.'..name,'wrong number of actions')
        for i,action in ipairs(expected) do
            exact(e.header[name][i],action,'shell.entry.header.'..name..'['..i..']')
        end
    end
    keys_only(e.examples,{['information-and-sign-in']=true,['information-only']=true,['sign-in-only']=true,minimal=true},'shell.entry.examples')
    local entry_variants = {
        ['information-and-sign-in']=true,
        ['information-only']=false,
        ['sign-in-only']=true,
        minimal=false,
    }
    local allowed_sections={['network-information']=true,help=true}
    local expected_sections={
        ['information-and-sign-in']=true, ['information-only']=true,
        ['sign-in-only']=false, minimal=false,
    }
    for name,sign_in in pairs(entry_variants) do
        local example=e.examples[name]
        keys_only(example,{sign_in=true,information=true},'shell.entry.examples.'..name)
        check(example.sign_in == sign_in,'shell.entry.examples.'..name,'sign-in availability mismatch')
        check(type(example.information)=='table','shell.entry.examples.'..name,'expected information list')
        local seen={}
        for _,part in ipairs(example.information) do
            check(allowed_sections[part], 'shell.entry.examples.'..name,'unsupported section: '..tostring(part))
            check(not seen[part], 'shell.entry.examples.'..name,'duplicate section: '..part)
            seen[part]=true
        end
        check((#example.information>0)==expected_sections[name], 'shell.entry.examples.'..name,'wrong information availability')
    end

    keys_only(n,{schema=true,id=true,allocation=true,mobile=true,desktop=true,destinations=true,examples=true},'navigation')
    exact(n.schema,'devicecode.ui.primary-navigation/2','navigation.schema')
    check(nonempty(n.id),'navigation.id','missing id')
    exact(n.allocation,'equal-available-width','navigation.allocation')
    keys_only(n.mobile,{placement=true,label_lines=true,min_target_px=true},'navigation.mobile')
    exact(n.mobile.placement,'bottom','navigation.mobile.placement')
    int_between(n.mobile.label_lines,1,3,'navigation.mobile.label_lines')
    int_between(n.mobile.min_target_px,44,96,'navigation.mobile.min_target_px')
    keys_only(n.desktop,{placement=true},'navigation.desktop')
    exact(n.desktop.placement,'sidebar','navigation.desktop.placement')
    check(type(n.destinations)=='table' and #n.destinations>0 and #n.destinations<=12,'navigation.destinations','invalid count')
    local destination_ids={}
    local route_ids={}
    for i,d in ipairs(n.destinations) do
        local where='navigation.destinations['..i..']'
        keys_only(d,{id=true,label=true,icon=true,route=true},where)
        check(nonempty(d.id) and d.id:match('^[%l][%l%d%-]+$'),where,'invalid id')
        check(not destination_ids[d.id],where,'duplicate id')
        destination_ids[d.id]=true
        check(nonempty(d.label) and d.label:match('^nav%.[%l_]+$'),where,'invalid translation key')
        check(icons[d.icon],where,'unsupported icon')
        check(nonempty(d.route) and d.route:match('^/[%l%-]+$'),where,'invalid route')
        check(not route_ids[d.route],where,'duplicate route')
        route_ids[d.route]=true
    end
    keys_only(n.examples,{authenticated=true},'navigation.examples')
    unique_items(n.examples.authenticated,'navigation.examples.authenticated')
    for _,id in ipairs(n.examples.authenticated) do
        check(destination_ids[id], 'navigation.examples.authenticated', 'unknown destination: '..id)
    end

    keys_only(t,{schema=true,id=true,colours=true,spacing=true,navigation=true,radius=true,typography=true,motion=true},'theme')
    exact(t.schema,'devicecode.ui.theme/1','theme.schema')
    check(nonempty(t.id),'theme.id','missing id')
    keys_only(t.colours,colour_names,'theme.colours')
    local vars={}
    for name in pairs(colour_names) do
        local value=t.colours[name]
        check(type(value)=='string' and value:match('^#%x%x%x%x%x%x$'), 'theme.colours.'..name,'expected #RRGGBB')
        vars[css_tokens[name]]=value
    end
    for group,allowed in pairs(token_groups) do keys_only(t[group],allowed,'theme.'..group) end
    for _,field in ipairs({'unit_px','shell_padding_px'}) do int_between(t.spacing[field],1,80,'theme.spacing.'..field) end
    for _,field in ipairs({'mobile_min_height_px','icon_px'}) do int_between(t.navigation[field],16,140,'theme.navigation.'..field) end
    for _,field in ipairs({'surface_px','control_px'}) do int_between(t.radius[field],0,50,'theme.radius.'..field) end
    int_between(t.typography.base_px,14,24,'theme.typography.base_px')
    exact(t.typography.family,'system-ui','theme.typography.family')
    exact(t.motion.reduced_motion,'respect-system','theme.motion.reduced_motion')
    vars['--shell-nav-height']=tostring(t.navigation.mobile_min_height_px)..'px'
    vars['--shell-icon-size']=tostring(t.navigation.icon_px)..'px'
    vars['--shell-radius']=tostring(t.radius.surface_px)..'px'
    vars['--shell-padding']=tostring(t.spacing.shell_padding_px)..'px'
    vars['--shell-base-font']=tostring(t.typography.base_px)..'px'

    -- A deterministic, JSON-serialisable manifest; descriptions contain no functions.
    return {
        schema='devicecode.ui.shell-manifest/2',
        shell=s,
        navigation=n,
        theme={schema=t.schema,id=t.id,css_variables=vars},
        network_bandwidth=bandwidth_compiler.compile(),
        toolkit=toolkit_compiler.compile(defs.toolkit),
        resource_facets=facets_compiler.compile(defs.resource_facets),
        charts=charts_compiler.compile(defs.charts),
        internet_source_card=source_cards_compiler.compile(defs.internet_source_card,
            charts_compiler.compile(defs.charts)),
    }
end

return M
