-- Product-facing UI contract. This reference slice describes today's validated
-- operations and explicitly leaves room for future simulated controls.
-- Only operations implemented by the selected provider may be submitted.
return {
    schema = 'devicecode.ui.network-bandwidth-capabilities/3',
    id = 'network.bandwidth',
    policy_schema = 'devicecode.network.bandwidth-policy/3',
    semantic_units = { rate = 'integer-bit-per-second', tokens = 'integer-bytes', time = 'integer-milliseconds' },
    net = {
        segment_path = 'net.segments.*.shaping',
        host_default_mode = 'budgeted_peak',
        default_scope = 'ip-host',
        aggregate = { download = true, upload = true, requires_host_default = true },
    },
    supported = {
        per_client = true,
        mode = 'budgeted_peak',
        queue_discipline = 'fq_codel',
        burst_download = true,
        burst_upload = false,
        custom_burst_write = true, -- peak and token budget are already normalised in NET; not raw HTB tuning.
        aggregation = true,
        queue_parameters_write = false, -- prospective UI semantics; mock editing contract not yet implemented.
        expert_htb_parameters_write = false, -- prospective UI semantics; not yet an editable Intent facet.
        cake = false,
        queue_none = false,
        identity_linked_quotas = false,
    },
    -- Rate is sustained; download peak is fourfold. Burst budget is *excess*
    -- bits available over the sustained rate, NOT total peak bits.
    standard_burst = {
        direction = 'download',
        peak_multiplier = 4,
        duration_ms = 1000,
        allowance_model = 'excess-over-sustained',
        rounding = 'ceil-byte',
        -- Technical token minimum for non-burst upload is a provisional adapter
        -- policy, not an empirically verified HTB timing guarantee.
        upload_scheduler_window_ms = 20,
        minimum_htb_token_bytes = 1500,
        requires_kernel_verification = true,
    },
    -- A UI interaction range, not a claim about radio or WAN capacity.
    -- A precise field preserves every integer bit/s; only slider movements snap.
    rate_control = {
        min_bps = 50000, max_bps = 1000000000, max_peak_bps = 4000000000,
        precise_step_bps = 1, slider_steps = 10000,
        scale = 'piecewise-log',
        anchors = {
            { position = 0, rate_bps = 50000 },
            { position = 2000, rate_bps = 1000000 },
            { position = 5000, rate_bps = 25000000 },
            { position = 7500, rate_bps = 200000000 },
            { position = 10000, rate_bps = 1000000000 },
        },
        snapping = { trigger = 'slider-only', keyboard = { arrows = 'adjacent-snap', page_steps = 10, home_end = 'bounds' }, bands = {
            { below_bps = 500000, step_bps = 25000 },
            { below_bps = 2000000, step_bps = 50000 },
            { below_bps = 10000000, step_bps = 100000 },
            { below_bps = 50000000, step_bps = 1000000 },
            { below_bps = 200000000, step_bps = 5000000 },
            { step_bps = 10000000 },
        } },
        units = { 'kbit/s', 'Mbit/s' },
        unit_bps = { ['kbit/s'] = 1000, ['Mbit/s'] = 1000000 },
        unit_change = 'reinterpret-visible-number',
    },
    default_fq_codel = {
        flows = 1024, limit = 10240, memory_limit = '16Mb',
        target = '5ms', interval = '100ms',
    },
    available_backend_parameters = {
        htb = { 'rate', 'ceil', 'burst', 'cburst', 'prio', 'quantum' },
        fq_codel = { 'flows', 'limit', 'quantum', 'target', 'interval', 'memory_limit', 'drop_batch', 'ce_threshold', 'ecn' },
    },
    presets = {
        { id = 'text-voice', name_key = 'bandwidth.preset.text_voice', description_key = 'bandwidth.preset.text_voice.description', download_kbit = 125, upload_kbit = 125 },
        { id = 'basic-sd', name_key = 'bandwidth.preset.basic_sd', description_key = 'bandwidth.preset.basic_sd.description', download_kbit = 500, upload_kbit = 250 },
        { id = 'normal-hd', name_key = 'bandwidth.preset.normal_hd', description_key = 'bandwidth.preset.normal_hd.description', download_kbit = 2000, upload_kbit = 500 },
        { id = 'fast-4k', name_key = 'bandwidth.preset.fast_4k', description_key = 'bandwidth.preset.fast_4k.description', download_kbit = 16000, upload_kbit = 2000 },
    },
    constraints = {
        { id = 'positive-rates', kind = 'reject', rule = 'rate-positive-integer' },
        { id = 'peak-not-below-sustained', kind = 'reject', rule = 'peak-gte-sustained' },
        { id = 'unsupported-mode', kind = 'reject', rule = 'capability-supported' },
        { id = 'wan-capacity', kind = 'conditional-warning', rule = 'eligible-wan-capacity', relation = 'eligible-upstreams' },
    },
}
