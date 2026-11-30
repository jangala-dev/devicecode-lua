-- Validates the bounded composition language. No arbitrary CSS, callbacks,
-- expressions, custom HTML or executable descriptions are accepted.
local M = {}
local defaults = require 'services.ui.description.toolkit'
local typography_defaults = require 'services.ui.description.toolkit.typography'
local primitives = {
    'stack', 'inline', 'cluster', 'responsive-grid', 'split',
    'scrollable-rail', 'surface', 'field-group',
}
local kinds = {stack=true, inline=true, cluster=true, ['responsive-grid']=true,
    split=true, ['scrollable-rail']=true, surface=true, ['field-group']=true,
    control=true, section=true, presentation=true}
local function check(ok, place, why)
    if not ok then error('UI toolkit: '..place..': '..why, 0) end
end
local function plain(value, place)
    check(type(value)=='table' and getmetatable(value)==nil,place,'expected plain table')
    return value
end
local function only(value, names, place)
    plain(value,place)
    for k in pairs(value) do check(names[k]==true,place,'unknown field '..tostring(k)) end
end
local function members(names)
    local out={}; for _,n in ipairs(names) do out[n]=true end; return out
end
local function number(value, lo, hi, place)
    check(type(value)=='number' and value % 1==0 and value>=lo and value<=hi,place,'out of range')
end
local function array(items, place)
    plain(items,place)
    local n=#items
    for k in pairs(items) do check(type(k)=='number' and k%1==0 and k>=1 and k<=n,place,'expected contiguous list') end
    return items
end
local function json_data(value, place, active)
    local kind=type(value)
    check(kind=='table' or kind=='number' or kind=='string' or kind=='boolean',place,'non-data value')
    if kind~='table' then return end
    plain(value,place)
    active=active or {}
    check(not active[value],place,'cyclic description')
    active[value]=true
    for k,v in pairs(value) do
        check(type(k)=='string' or type(k)=='number',place,'invalid key')
        json_data(v,place..'.'..tostring(k),active)
    end
    active[value]=nil
end
-- Typography is compiled as data. Only known script profiles and fixed
-- system-font identifiers are accepted: neither CSS nor browser code is data.
function M.compile_typography(definition)
    local t=definition or typography_defaults
    json_data(t,'typography')
    only(t,members({'schema','default','locale_profiles','roles','profiles','candidate_size_percent','workshop'}),'typography')
    check(t.schema=='devicecode.ui.typography-profile/1','typography.schema','unsupported version')
    check(t.default=='latin','typography.default','unsupported fallback')
    local roles={'heading','body','label','supporting'}
    local profiles={'latin','han','arabic'}
    local fonts={latin='system-latin',han='system-han',arabic='system-arabic'}
    local locales={['en-GB']='latin',fr='latin',sw='latin',['zh-Hans']='han',ar='arabic'}
    array(t.roles,'typography.roles')
    check(#t.roles==#roles,'typography.roles','incomplete role list')
    for i,role in ipairs(roles) do check(t.roles[i]==role,'typography.roles','unknown role') end
    only(t.locale_profiles,members({'en-GB','fr','sw','zh-Hans','ar'}),'typography.locale_profiles')
    for locale,profile in pairs(locales) do
        check(t.locale_profiles[locale]==profile,'typography.locale_profiles','wrong script mapping '..locale)
    end
    only(t.profiles,members(profiles),'typography.profiles')
    only(t.candidate_size_percent,members(profiles),'typography.candidate_size_percent')
    for _,profile in ipairs(profiles) do
        local p=t.profiles[profile]
        only(p,members({'font','roles'}),'typography.profiles.'..profile)
        check(p.font==fonts[profile],'typography.profiles.'..profile..'.font','unsupported system font')
        only(p.roles,members(roles),'typography.profiles.'..profile..'.roles')
        local candidate=t.candidate_size_percent[profile]
        only(candidate,members(roles),'typography.candidate_size_percent.'..profile)
        for _,role in ipairs(roles) do
            local token=p.roles[role]
            only(token,members({'size_percent','line_height_percent'}),'typography.'..profile..'.'..role)
            number(token.size_percent,90,120,'typography.'..profile..'.'..role..'.size_percent')
            number(token.line_height_percent,110,210,'typography.'..profile..'.'..role..'.line_height_percent')
            number(candidate[role],90,120,'typography.candidate_size_percent.'..profile..'.'..role)
        end
    end
    only(t.workshop,members({'modes','text_size_percent','sample_keys'}),'typography.workshop')
    local modes=array(t.workshop.modes,'typography.workshop.modes')
    check(#modes==2 and modes[1]=='baseline' and modes[2]=='candidate',
        'typography.workshop.modes','unsupported experiment')
    local sizes=array(t.workshop.text_size_percent,'typography.workshop.text_size_percent')
    check(#sizes==3 and sizes[1]==100 and sizes[2]==150 and sizes[3]==200,
        'typography.workshop.text_size_percent','unsupported test sizes')
    only(t.workshop.sample_keys,members({'heading','body','label','supporting','fallback'}),'typography.workshop.sample_keys')
    for key,value in pairs(t.workshop.sample_keys) do
        check(type(value)=='string' and value:match('^bandwidth%.typography%.sample%.[%l_]+$'),
            'typography.workshop.sample_keys.'..key,'invalid translation key')
    end
    for _,role in ipairs(roles) do
        check(t.workshop.sample_keys[role]~=nil,'typography.workshop.sample_keys','missing role '..role)
    end
    check(t.workshop.sample_keys.fallback~=nil,'typography.workshop.sample_keys','missing fallback')
    return t
end

local function validate_text(t)
    only(t,members({'schema','roles','kinds','interpolation','plural_rules','fallback','quantity','lifecycle'}),'toolkit.text')
    check(t.schema=='devicecode.ui.text/1' and t.interpolation=='isolate-parameters'
        and t.plural_rules=='cldr-cardinal' and t.fallback=='annotated-en-GB'
        and t.lifecycle=='reactive-text-only','toolkit.text','unsupported text contract')
    local function exact_list(items,expected,where)
        array(items,where)
        check(#items==#expected,where,'wrong number of entries')
        for i,key in ipairs(expected) do check(items[i]==key,where,'unsupported entry') end
    end
    exact_list(t.roles,{'heading','body','label','supporting'},'toolkit.text.roles')
    exact_list(t.kinds,{'message','resource','identifier','quantity'},'toolkit.text.kinds')
    only(t.quantity,members({'format','isolation','max_fraction_digits'}),'toolkit.text.quantity')
    check(t.quantity.format=='intl-number' and t.quantity.isolation=='ltr',
        'toolkit.text.quantity','unsupported quantity policy')
    number(t.quantity.max_fraction_digits,0,12,'toolkit.text.quantity.max_fraction_digits')
end

function M.compile(definition)
    local t=definition or defaults
    json_data(t,'toolkit')
    only(t,members({'schema','id','primitives','tokens','controls','cards','showcase','typography','writing','text'}),'toolkit')
    check(t.schema=='devicecode.ui.toolkit/2','toolkit.schema','unsupported version')
    check(t.id=='jangala.core','toolkit.id','unknown toolkit')
    validate_text(t.text)
    local writing=t.writing
    only(writing,members({'schema','default','layout','technical_values','horizontal_sliders','popovers','vertical_support','locales'}),'toolkit.writing')
    check(writing.schema=='devicecode.ui.writing-contexts/1' and writing.default=='en-GB'
        and writing.layout=='logical' and writing.technical_values=='isolated-ltr'
        and writing.horizontal_sliders=='min-at-inline-start'
        and writing.popovers=='inline-end-viewport-contained'
        and writing.vertical_support=='reserved', 'toolkit.writing','unsupported writing context policy')
    local directions={['en-GB']='ltr',fr='ltr',sw='ltr',ar='rtl',['zh-Hans']='ltr'}
    only(writing.locales,members({'en-GB','fr','sw','ar','zh-Hans'}),'toolkit.writing.locales')
    for locale,direction in pairs(directions) do
        local context=writing.locales[locale]
        only(context,members({'direction','writing_mode'}),'toolkit.writing.locales.'..locale)
        check(context.direction==direction and context.writing_mode=='horizontal-tb',
            'toolkit.writing.locales.'..locale,'unsupported writing mode or inline direction')
    end
    array(t.primitives,'toolkit.primitives')
    check(#t.primitives==#primitives,'toolkit.primitives','incomplete primitive registry')
    for i,p in ipairs(primitives) do check(t.primitives[i]==p,'toolkit.primitives','unregistered primitive') end
    only(t.tokens,members({'spacing_px','card_min_width_px','card_bounded_max_width_px','control_min_height_px','surface_radius_px','focus_width_px'}),'toolkit.tokens')
    only(t.tokens.spacing_px,members({'tight','normal','section'}),'toolkit.tokens.spacing_px')
    only(t.tokens.card_min_width_px,members({'compact','comfortable'}),'toolkit.tokens.card_min_width_px')
    for _,name in ipairs({'tight','normal','section'}) do number(t.tokens.spacing_px[name],2,72,'toolkit.spacing.'..name) end
    check(t.tokens.spacing_px.tight<t.tokens.spacing_px.normal and
          t.tokens.spacing_px.normal<t.tokens.spacing_px.section,'toolkit.spacing','must increase')
    for _,name in ipairs({'compact','comfortable'}) do
        number(t.tokens.card_min_width_px[name],150,720,'toolkit.card_min_width.'..name)
    end
    number(t.tokens.card_bounded_max_width_px,320,1280,'toolkit.card_bounded_max_width_px')
    number(t.tokens.control_min_height_px,44,96,'toolkit.control_min_height_px')
    number(t.tokens.surface_radius_px,0,32,'toolkit.surface_radius_px')
    number(t.tokens.focus_width_px,2,6,'toolkit.focus_width_px')
    only(t.controls,members({'quantity-field','segmented-choice','native-select'}),'toolkit.controls')
    local q=t.controls['quantity-field']
    only(q,members({'schema','value','unit_changes','read_only_unit_changes','invalid_input','arrangement','unit_selector'}),'toolkit.controls.quantity-field')
    check(q.schema=='devicecode.ui.quantity-field/2' and q.value=='canonical-integer' and
        q.unit_changes=='reinterpret-visible-number' and
        q.read_only_unit_changes=='convert-display' and q.invalid_input=='preserve-canonical-value' and
        q.arrangement=='value-and-unit-inline-when-fit' and q.unit_selector=='segmented-radio',
        'toolkit.controls.quantity-field','unsupported compound field contract')
    local select=t.controls['native-select']
    only(select,members({'schema','arrow','logical_position','minimum_end_padding_px','chevron_inset_px'}),'toolkit.controls.native-select')
    check(select.schema=='devicecode.ui.native-select/1' and select.arrow=='inset-chevron' and
        select.logical_position=='inline-end','toolkit.controls.native-select','unsupported select appearance')
    number(select.minimum_end_padding_px,36,80,'toolkit.controls.native-select.minimum_end_padding_px')
    number(select.chevron_inset_px,8,32,'toolkit.controls.native-select.chevron_inset_px')
    check(select.minimum_end_padding_px>select.chevron_inset_px+16,
        'toolkit.controls.native-select','not enough space between text and arrow')
    local s=t.controls['segmented-choice']
    only(s,members({'schema','selection','accessibility','keyboard'}),'toolkit.controls.segmented-choice')
    check(s.schema=='devicecode.ui.segmented-choice/1' and s.selection=='one-of-enumerated-values' and
        s.accessibility=='native-radio-group' and s.keyboard=='native-radio-keyboard',
        'toolkit.controls.segmented-choice','unsupported selector contract')
    -- Validate a closed vocabulary of semantic card roles. There are no CSS
    -- values, arbitrary style overrides or executable placement expressions.
    local card_roles = {
        ['primary-workspace']=true,['resource-summary']=true,
        ['contextual-information']=true,observation=true,
        ['collection-item']=true,['focused-action']=true,
    }
    only(t.cards,card_roles,'toolkit.cards')
    for role in pairs(card_roles) do
        local card=t.cards[role]
        only(card,members({'placement','preferred_width','minimum_width','growth','overflow'}),
            'toolkit.cards.'..role)
        check(({['own-row']=true,['share-row']=true,collection=true})[card.placement],
            'toolkit.cards.'..role..'.placement','unsupported card characteristic')
        check(({fill=true,bounded=true})[card.preferred_width],
            'toolkit.cards.'..role..'.preferred_width','unsupported card characteristic')
        check(({compact=true,comfortable=true})[card.minimum_width],
            'toolkit.cards.'..role..'.minimum_width','unsupported card characteristic')
        check(({fill=true,natural=true})[card.growth],
            'toolkit.cards.'..role..'.growth','unsupported card characteristic')
        check(({reflow=true,['scroll-peers']=true})[card.overflow],
            'toolkit.cards.'..role..'.overflow','unsupported card characteristic')
        if card.overflow=='scroll-peers' then
            check(card.placement=='collection','toolkit.cards.'..role..'.overflow',
                'scroll-peers requires a collection')
        end
    end
    -- Verify the same generic layout tree used by the demonstration editor.
    only(t.showcase,members({'id','label','controls','layout'}),'toolkit.showcase')
    check(t.showcase.id=='layout-primitives' and type(t.showcase.label)=='string',
        'toolkit.showcase','unknown example')
    local example_controls={}
    for _,control in ipairs(array(t.showcase.controls,'toolkit.showcase.controls')) do
        only(control,members({'id','label'}),'toolkit.showcase.controls')
        check(type(control.id)=='string' and control.id:match('^[%l][%l%d%-]+$'),
            'toolkit.showcase.controls','invalid example control')
        check(not example_controls[control.id], 'toolkit.showcase.controls','duplicate example control')
        check(type(control.label)=='string' and control.label:match('^bandwidth%.toolkit%.'),
            'toolkit.showcase.controls','invalid example translation')
        example_controls[control.id]=true
    end
    M.validate_layout(t.showcase.layout,{controls=example_controls})
    local result={schema=t.schema,id=t.id,primitives=t.primitives,tokens=t.tokens,controls=t.controls,cards=t.cards,
        writing=writing,text=t.text,
        showcase=t.showcase,typography=M.compile_typography(t.typography),css_variables={}}
    for name,value in pairs(t.tokens.spacing_px) do result.css_variables['--ui-space-'..name]=value..'px' end
    for name,value in pairs(t.tokens.card_min_width_px) do result.css_variables['--ui-card-'..name]=value..'px' end
    result.css_variables['--ui-card-bounded-max']=t.tokens.card_bounded_max_width_px..'px'
    result.css_variables['--ui-control-min-height']=t.tokens.control_min_height_px..'px'
    result.css_variables['--ui-surface-radius']=t.tokens.surface_radius_px..'px'
    result.css_variables['--ui-focus-width']=t.tokens.focus_width_px..'px'
    result.css_variables['--ui-select-padding-end']=select.minimum_end_padding_px..'px'
    result.css_variables['--ui-select-chevron-inset']=select.chevron_inset_px..'px'
    return result
end

-- A card instance refers to a registered role; its placement and sizing are
-- derived from the validated toolkit catalogue, not repeated or guessed.
function M.validate_card(spec, required_role)
    only(spec,members({'role'}),'card')
    local roles = {['primary-workspace']=true,['resource-summary']=true,
        ['contextual-information']=true,observation=true,['collection-item']=true,['focused-action']=true}
    check(type(spec.role)=='string' and roles[spec.role]~=nil,'card.role','unsupported card role')
    if required_role then check(spec.role==required_role,'card.role','wrong card role') end
    return true
end

-- A layout tree contains only primitives and references to declared controls.
-- The caller supplies the allowed references, and can separately check that
-- every declared control/section is represented exactly once.
function M.validate_layout(root, context)
    context=context or {}
    local available=context.controls or {}; local sections=context.sections or {}
    local used={controls={},sections={},presentations={}}
    local function visit(node,place,depth)
        check(depth<24,place,'layout nesting limit')
        only(node,members({'type','gap','children','min_width','max_columns','variant','label','id','ref','exclude','card'}),place)
        local kind=node.type
        check(kinds[kind],place,'unknown layout primitive '..tostring(kind))
        if node.gap~=nil then check(({tight=true,normal=true,section=true})[node.gap],place,'unknown spacing token') end
        if kind=='control' or kind=='section' then
            check(type(node.id)=='string',place,'missing reference')
            local pool=kind=='control' and available or sections
            check(pool[node.id],place,'unknown '..kind..' reference '..node.id)
            local target=kind=='control' and used.controls or used.sections
            check(not target[node.id],place,'duplicate '..kind..' reference '..node.id)
            target[node.id]=true
            check(node.children==nil and node.ref==nil and node.exclude==nil and node.card==nil,place,'reference cannot have children')
        elseif kind=='presentation' then
            check(node.ref=='normal' and context.level=='expert',place,'invalid presentation reference')
            check(not used.presentations.normal,place,'duplicate presentation reference')
            used.presentations.normal=true
            local exclude={}
            if node.exclude~=nil then
                for _,id in ipairs(array(node.exclude,place..'.exclude')) do
                    check(type(id)=='string' and (context.normal_controls or {})[id],place,'unknown excluded control')
                    check(not exclude[id],place,'duplicate exclusion')
                    exclude[id]=true
                end
            end
            for id in pairs(context.normal_controls or {}) do
                if not exclude[id] then
                    check(not used.controls[id],place,'duplicate inherited control '..id)
                    used.controls[id]=true
                end
            end
            check(node.children==nil and node.card==nil,place,'presentation reference cannot have children')
        else
            check(node.id==nil and node.ref==nil and node.exclude==nil,place,'unexpected reference')
            if kind=='surface' then
                check(({plain=true,card=true,inset=true})[node.variant],place,'unsupported surface variant')
                if node.card~=nil then
                    check(node.variant=='card',place,'card role requires card surface')
                    M.validate_card(node.card)
                end
            else
                check(node.variant==nil and node.card==nil,place,'unexpected surface variant')
            end
            if kind=='responsive-grid' then
                check(({compact=true,comfortable=true})[node.min_width],place,'unsupported card width token')
                number(node.max_columns,1,4,place..'.max_columns')
            else
                check(node.min_width==nil and node.max_columns==nil,place,'unexpected grid sizing')
            end
            if kind=='scrollable-rail' or kind=='field-group' then
                check(type(node.label)=='string' and node.label:match('^[%l][%w%.%-_]+$'),place,'missing translation key')
            else check(node.label==nil,place,'unexpected label') end
            local children=array(node.children,place..'.children')
            check(#children>=1 and #children<=30,place,'invalid number of children')
            if kind=='split' then check(#children==2,place,'split requires two children') end
            for i,child in ipairs(children) do visit(child,place..'.children['..i..']',depth+1) end
        end
    end
    visit(root,'layout',0)
    for id in pairs(available) do check(used.controls[id],'layout','missing control '..id) end
    for id in pairs(sections) do check(used.sections[id],'layout','missing section '..id) end
    return true
end
return M
