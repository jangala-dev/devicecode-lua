-- UI toolkit vocabulary and geometry tokens. Deliberately independent of
-- bandwidth, networks, authentication and browser viewport breakpoints.
return {
    schema = 'devicecode.ui.toolkit/2',
    id = 'jangala.core',
    primitives = {
        'stack', 'inline', 'cluster', 'responsive-grid', 'split',
        'scrollable-rail', 'surface', 'field-group',
    },
    tokens = {
        spacing_px = { tight = 8, normal = 16, section = 24 },
        card_min_width_px = { compact = 220, comfortable = 300 },
        card_bounded_max_width_px = 640,
        control_min_height_px = 44,
        surface_radius_px = 12,
        focus_width_px = 3,
    },
    controls = {
        ['quantity-field'] = {
            schema = 'devicecode.ui.quantity-field/2',
            value = 'canonical-integer',
            unit_changes = 'reinterpret-visible-number',
            read_only_unit_changes = 'convert-display',
            invalid_input = 'preserve-canonical-value',
            arrangement = 'value-and-unit-inline-when-fit',
            unit_selector = 'segmented-radio',
        },
        ['native-select'] = {
            schema = 'devicecode.ui.native-select/1',
            arrow = 'inset-chevron',
            logical_position = 'inline-end',
            minimum_end_padding_px = 44,
            chevron_inset_px = 16,
        },
        ['segmented-choice'] = {
            schema = 'devicecode.ui.segmented-choice/1',
            selection = 'one-of-enumerated-values',
            accessibility = 'native-radio-group',
            keyboard = 'native-radio-keyboard',
        },
    },
    -- Writing context is a toolkit property, independent of translated copy,
    -- viewport size and information detail. Physical positioning is never
    -- a component parameter. Vertical writing is reserved until validated
    -- as a complete interface, rather than silently rotating a horizontal UI.
    writing = {
        schema = 'devicecode.ui.writing-contexts/1',
        default = 'en-GB',
        layout = 'logical',
        technical_values = 'isolated-ltr',
        horizontal_sliders = 'min-at-inline-start',
        popovers = 'inline-end-viewport-contained',
        vertical_support = 'reserved',
        locales = {
            ['en-GB'] = { direction = 'ltr', writing_mode = 'horizontal-tb' },
            fr = { direction = 'ltr', writing_mode = 'horizontal-tb' },
            sw = { direction = 'ltr', writing_mode = 'horizontal-tb' },
            ar = { direction = 'rtl', writing_mode = 'horizontal-tb' },
            ['zh-Hans'] = { direction = 'ltr', writing_mode = 'horizontal-tb' },
        },
    },
    -- One finite text contract: Lua owns meaning and roles, while the browser
    -- resolves catalogues, CLDR plural selection, number formatting and bidi.
    -- Neither CSS strings nor arbitrary formatting functions enter this API.
    text = {
        schema = 'devicecode.ui.text/1',
        roles = {'heading', 'body', 'label', 'supporting'},
        kinds = {'message', 'resource', 'identifier', 'quantity'},
        interpolation = 'isolate-parameters',
        plural_rules = 'cldr-cardinal',
        fallback = 'annotated-en-GB',
        quantity = {format = 'intl-number', isolation = 'ltr', max_fraction_digits = 6},
        lifecycle = 'reactive-text-only',
    },
    -- Card characteristics are bounded semantic layout preferences, not CSS.
    -- Card roles never imply semantic hierarchy or authorisation.
    cards = {
        ['primary-workspace'] = {
            placement='own-row', preferred_width='fill', minimum_width='comfortable',
            growth='fill', overflow='reflow',
        },
        ['resource-summary'] = {
            placement='share-row', preferred_width='bounded', minimum_width='compact',
            growth='natural', overflow='reflow',
        },
        ['contextual-information'] = {
            placement='share-row', preferred_width='bounded', minimum_width='compact',
            growth='natural', overflow='reflow',
        },
        observation = {
            placement='share-row', preferred_width='bounded', minimum_width='compact',
            growth='natural', overflow='reflow',
        },
        ['collection-item'] = {
            placement='collection', preferred_width='bounded', minimum_width='compact',
            growth='natural', overflow='scroll-peers',
        },
        ['focused-action'] = {
            placement='own-row', preferred_width='bounded', minimum_width='comfortable',
            growth='natural', overflow='reflow',
        },
    },
    typography = require 'services.ui.description.toolkit.typography',
    -- Development-only, data-only sample composition. Its controls are labels,
    -- not simulated commands or independent policy authority.
    showcase = {
        id = 'layout-primitives', label = 'bandwidth.toolkit.showcase',
        controls = {
            { id = 'identity', label = 'bandwidth.toolkit.example.identity' },
            { id = 'notice', label = 'bandwidth.toolkit.example.notice' },
            { id = 'short', label = 'bandwidth.toolkit.example.short' },
            { id = 'long', label = 'bandwidth.toolkit.example.long' },
            { id = 'main', label = 'bandwidth.toolkit.example.main' },
            { id = 'aside', label = 'bandwidth.toolkit.example.aside' },
            { id = 'card-one', label = 'bandwidth.toolkit.example.card_one' },
            { id = 'card-two', label = 'bandwidth.toolkit.example.card_two' },
            { id = 'card-three', label = 'bandwidth.toolkit.example.card_three' },
            { id = 'field', label = 'bandwidth.toolkit.example.field' },
        },
        layout = { type = 'stack', gap = 'section', children = {
            { type = 'inline', gap = 'tight', children = {
                { type = 'control', id = 'identity' }, { type = 'control', id = 'notice' },
            } },
            { type = 'cluster', gap = 'tight', children = {
                { type = 'control', id = 'short' }, { type = 'control', id = 'long' },
            } },
            { type = 'split', gap = 'normal', children = {
                { type = 'surface', variant = 'card', children = { { type = 'control', id = 'main' } } },
                { type = 'surface', variant = 'inset', children = { { type = 'control', id = 'aside' } } },
            } },
            { type = 'scrollable-rail', gap = 'normal', label = 'bandwidth.toolkit.rail', children = {
                { type = 'surface', variant = 'card', card={role='collection-item'}, children = { { type = 'control', id = 'card-one' } } },
                { type = 'surface', variant = 'card', card={role='collection-item'}, children = { { type = 'control', id = 'card-two' } } },
                { type = 'surface', variant = 'card', card={role='collection-item'}, children = { { type = 'control', id = 'card-three' } } },
            } },
            { type = 'field-group', gap = 'tight', label = 'bandwidth.toolkit.field_group',
                children = { { type = 'control', id = 'field' } } },
        } },
    },
}
