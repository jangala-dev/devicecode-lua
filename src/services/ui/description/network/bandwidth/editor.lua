-- Versioned, data-only interaction contract. No executable event handlers.
-- All three presentations edit the same canonical policy; display state is separate.
return {
    schema = 'devicecode.ui.network-bandwidth-editor/4',
    id = 'network.bandwidth.editor', resource = 'local-network',
    model = 'devicecode.network.bandwidth-policy/3',
    initial_detail = 'normal',
    detail_preference_scope = 'user-preference',
    detail_override_scope = 'component-local',
    draft = {
        lifetime = 'across-detail-language-layout-route-transitions',
        preset_identity = 'matches-full-policy-only',
        custom_identity = 'derived-full-policy-mismatch',
        submission = 'explicit-review-and-submit',
        presentation_changes = 'never-mutate-policy',
        rejection = 'retain-draft',
    },
    -- These are names of registered, bounded semantic operations. The manifest
    -- contains NO Lua source, JavaScript, callbacks, or arbitrary expressions.
    operations = {
        { id = 'select-preset', scope = 'policy', effect = 'replace-per-client', permission = 'bandwidth.write' },
        { id = 'set-sustained-rate', scope = 'policy', effect = 'recalculate-standard-burst', permission = 'bandwidth.write' },
        { id = 'set-burst-mode', scope = 'policy', effect = 'standard-or-disabled', permission = 'bandwidth.write' },
        { id = 'set-custom-burst', scope = 'policy', effect = 'custom-peak-and-budget', permission = 'bandwidth.write', capability = 'custom_burst_write' },
        { id = 'set-aggregate-limit', scope = 'policy', effect = 'update-one-aggregate-direction', permission = 'bandwidth.write', capability = 'aggregation' },
        { id = 'set-section-detail', scope = 'presentation', effect = 'switch-section-detail' },
        { id = 'set-section-advanced', scope = 'presentation', effect = 'toggle-section-disclosure' },
        { id = 'set-detail', scope = 'presentation', effect = 'switch-detail' },
        { id = 'set-locale', scope = 'presentation', effect = 'switch-locale' },
        { id = 'set-layout', scope = 'presentation', effect = 'switch-layout' },
        { id = 'set-unit', scope = 'presentation', effect = 'switch-unit' },
        { id = 'reinterpret-rate-unit', scope = 'policy', effect = 'reinterpret-visible-rate', permission = 'bandwidth.write' },
    },
    presentations = {
        essential = {
            -- Composition references controls; it does not repeat business rules.
            layout = { type = 'stack', gap = 'section', children = {
                { type = 'control', id = 'preset' },
                { type = 'control', id = 'custom-summary' },
                { type = 'control', id = 'custom' },
                { type = 'control', id = 'aggregate-summary' },
            } },
            component = 'preset-choice', description = 'extended',
            preset_source = 'network.bandwidth.presets',
            controls = {
                { id = 'preset', type = 'preset-choice', path = 'bandwidth.per_client', label = 'bandwidth.preset.choose', on_change = { operation = 'select-preset' } },
                { id = 'custom-summary', type = 'custom-summary', path = 'bandwidth.per_client',
                  label = 'bandwidth.custom.summary', when = { op = 'preset-is', value = 'custom' } },
                { id = 'aggregate-summary', type = 'aggregate-summary', path = 'bandwidth.aggregate.download.limit_bps',
                  label = 'bandwidth.workshop.aggregate_summary' },
                { id = 'custom', type = 'detail-transition', target = 'normal', mode = 'custom',
                  label = 'bandwidth.custom.edit', on_change = { operation = 'set-detail' } },
            },
        },
        normal = {
            layout = { type = 'stack', gap = 'section', children = {
                { type = 'control', id = 'preset' },
                { type = 'responsive-grid', gap = 'normal', min_width = 'comfortable', max_columns = 2, children = {
                    { type = 'surface', variant = 'card', children = { { type = 'control', id = 'download' } } },
                    { type = 'surface', variant = 'card', children = { { type = 'control', id = 'upload' } } },
                } },
                { type = 'stack', gap = 'tight', children = {
                    { type = 'control', id = 'speed-burst' },
                    { type = 'control', id = 'custom-burst-summary' },
                    { type = 'control', id = 'expert' },
                } },
            } },
            component = 'policy-form', description = 'compact',
            preset_source = 'network.bandwidth.presets',
            controls = {
                { id = 'preset', type = 'preset-compact', path = 'bandwidth.per_client', label = 'bandwidth.preset.choose', on_change = { operation = 'select-preset' } },
                { id = 'download', type = 'log-rate', path = 'bandwidth.per_client.download.sustained_bps',
                  label = 'bandwidth.download', paired = 'precise-input', rate_range = 'network.bandwidth.rate_control',
                  units = { 'kbit/s', 'Mbit/s' }, quantity_control = 'quantity-field', unit_selector = 'segmented-choice', slider = { scale = 'network.bandwidth.rate_control', snap = 'slider-only' }, feedback = { placement = 'below-field', reserve_lines = 1, growth = 'intrinsic', compress_controls = false }, unit_entry = 'reinterpret-visible-number', unit_action={ operation='reinterpret-rate-unit', read_only_operation='set-unit' }, on_change = { operation = 'set-sustained-rate', direction = 'download' } },
                { id = 'upload', type = 'log-rate', path = 'bandwidth.per_client.upload.sustained_bps',
                  label = 'bandwidth.upload', paired = 'precise-input', rate_range = 'network.bandwidth.rate_control',
                  units = { 'kbit/s', 'Mbit/s' }, quantity_control = 'quantity-field', unit_selector = 'segmented-choice', slider = { scale = 'network.bandwidth.rate_control', snap = 'slider-only' }, feedback = { placement = 'below-field', reserve_lines = 1, growth = 'intrinsic', compress_controls = false }, unit_entry = 'reinterpret-visible-number', unit_action={ operation='reinterpret-rate-unit', read_only_operation='set-unit' }, on_change = { operation = 'set-sustained-rate', direction = 'upload' } },
                { id = 'speed-burst', type = 'standard-burst-toggle', path = 'bandwidth.per_client.download.burst_mode',
                  label = 'bandwidth.burst.standard', when = { op = 'not-equals', path = 'bandwidth.per_client.download.burst_mode', value = 'custom' },
                  on_change = { operation = 'set-burst-mode', direction = 'download' } },
                { id = 'custom-burst-summary', type = 'custom-burst-summary', path = 'bandwidth.per_client.download.burst_mode',
                  label = 'bandwidth.burst.custom', when = { op = 'equals', path = 'bandwidth.per_client.download.burst_mode', value = 'custom' },
                  on_change = { operation = 'set-burst-mode', direction = 'download', mode = 'standard' } },
                { id = 'expert', type = 'detail-transition', target = 'expert', label = 'bandwidth.detail.expert',
                  on_change = { operation = 'set-detail' } },
            },
        },
        expert = {
            layout = { type = 'stack', gap = 'section', children = {
                { type = 'presentation', ref = 'normal', exclude = { 'expert' } },
                { type = 'responsive-grid', gap = 'normal', min_width = 'comfortable', max_columns = 2, children = {
                    { type = 'surface', variant = 'card', children = { { type = 'section', id = 'per-client' } } },
                    { type = 'surface', variant = 'card', children = { { type = 'section', id = 'whole-network' } } },
                } },
                { type = 'section', id = 'evidence' },
            } },
            component = 'expert-policy-form', extends = 'normal',
            sections = {
                { id = 'per-client', label = 'bandwidth.expert.per_client', controls = {
                    { id = 'custom-burst', type = 'custom-burst-fields', path = 'bandwidth.per_client.download',
                      label = 'bandwidth.burst.custom', requires = 'custom_burst_write', otherwise = 'read-only',
                      on_change = { operation = 'set-custom-burst', direction = 'download' } },
                    { id = 'htb', type = 'htb-parameters', path = 'bandwidth.per_client.htb',
                      label = 'bandwidth.expert.htb', requires = 'expert_htb_parameters_write', otherwise = 'preview' },
                    { id = 'queue', type = 'queue-discipline', path = 'bandwidth.per_client.queue.discipline',
                      label = 'bandwidth.expert.queue', choices = { 'fq_codel' }, presentation = 'read-only-when-single-choice' },
                    { id = 'fq-codel', type = 'fq-codel-parameters', path = 'bandwidth.per_client.queue.fq_codel',
                      label = 'bandwidth.expert.fq_codel', requires = 'queue_parameters_write', otherwise = 'preview' },
                } },
                { id = 'whole-network', label = 'bandwidth.expert.aggregate', controls = {
                    { id = 'aggregate-download', type = 'aggregate-rate', path = 'bandwidth.aggregate.download.limit_bps',
                      label = 'bandwidth.download', requires = 'aggregation', rate_range = 'network.bandwidth.rate_control',
                      units = { 'kbit/s', 'Mbit/s' }, quantity_control = 'quantity-field', unit_selector = 'segmented-choice', slider = { scale = 'network.bandwidth.rate_control', snap = 'slider-only' }, feedback = { placement = 'below-field', reserve_lines = 1, growth = 'intrinsic', compress_controls = false }, unit_entry = 'reinterpret-visible-number', unit_action={ operation='reinterpret-rate-unit', read_only_operation='set-unit' },
                      on_change = { operation = 'set-aggregate-limit', direction = 'download' } },
                    { id = 'aggregate-upload', type = 'aggregate-rate', path = 'bandwidth.aggregate.upload.limit_bps',
                      label = 'bandwidth.upload', requires = 'aggregation', rate_range = 'network.bandwidth.rate_control',
                      units = { 'kbit/s', 'Mbit/s' }, quantity_control = 'quantity-field', unit_selector = 'segmented-choice', slider = { scale = 'network.bandwidth.rate_control', snap = 'slider-only' }, feedback = { placement = 'below-field', reserve_lines = 1, growth = 'intrinsic', compress_controls = false }, unit_entry = 'reinterpret-visible-number', unit_action={ operation='reinterpret-rate-unit', read_only_operation='set-unit' },
                      on_change = { operation = 'set-aggregate-limit', direction = 'upload' } },
                } },
                { id = 'evidence', label = 'bandwidth.expert.evidence', controls = {
                    { id = 'policy-evidence', type = 'policy-evidence', sources = { 'draft', 'effective', 'applied', 'observed' },
                      label = 'bandwidth.expert.evidence' },
                } },
            },
        },
    },
    -- The two policy scopes are peers. Each has its own Essential/Normal
    -- presentation; technical controls unfold within the per-client scope.
    -- These IDs refer to the validated controls above, not browser callbacks.
    workspaces = {
        layout = 'stack', gap = 'section',
        sections = {
            {
                id = 'per-client', label = 'bandwidth.expert.per_client', initial = 'normal',
                card = { role = 'primary-workspace' },
                essential = { type='stack', gap='normal', children={
                    { type='control', id='essential.preset' },
                    { type='control', id='essential.custom-summary' },
                } },
                normal = { type='stack', gap='normal', children={
                    { type='control', id='normal.preset' },
                    { type='responsive-grid', min_width='comfortable', max_columns=2, gap='normal', children={
                        { type='control', id='normal.download' },
                        { type='control', id='normal.upload' },
                    } },
                    { type='control', id='normal.speed-burst' },
                    { type='control', id='normal.custom-burst-summary' },
                } },
                advanced = { label = 'bandwidth.detail.expert', disclosure = 'independent', section = 'per-client' },
            },
            {
                id = 'whole-network', label = 'bandwidth.expert.aggregate', initial = 'essential',
                card = { role = 'primary-workspace' },
                essential = { type='stack', gap='normal', children={
                    { type='control', id='essential.aggregate-summary' },
                } },
                normal = { type='responsive-grid', min_width='comfortable', max_columns=2, gap='normal', children={
                    { type='control', id='expert.aggregate-download' },
                    { type='control', id='expert.aggregate-upload' },
                } },
                -- Aggregate technical controls will be designed against the semantic
                -- policy and ui-mockup first, independently of the current NET service.
            },
        },
    },
    references = {
        { id = 'wan-capacity', relation = 'eligible-upstreams', destination = 'internet.connection.detail',
          rule = 'eligible-wan-capacity', placement = 'normal.context', severity = 'conditional-warning',
          label = 'bandwidth.warning.wan_capacity' },
        { id = 'radio-attachments', relation = 'radio-attachments', destination = 'device.radio.detail',
          rule = 'related-resource', placement = 'expert.context', label = 'bandwidth.related.radio' },
    },
    actions = {
        { id = 'review', type = 'policy-diff', compare = { 'draft', 'effective', 'applied' } },
        { id = 'submit', type = 'control-intent', operation = 'local-network.bandwidth.set', expects = { 'network-id', 'expected-revision', 'authority-epoch' }, on_rejection = 'preserve-draft' },
        { id = 'reconcile', type = 'reconciliation', states = { 'pending', 'applying', 'applied', 'partial', 'failed', 'stale' } },
    },
    accessibility = {
        slider = 'paired-precise-input', preset_group = 'single-selection-labelled',
        detail_transition = 'restore-focus', error_reporting = 'inline-and-summary',
        motion = 'respect-reduced-motion', unit_change = 'reinterpret-visible-number',
        custom_burst = 'non-binary-summary',
    },
}
