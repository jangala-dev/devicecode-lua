-- Local Network is a policy-bearing Product resource, not an SSID or VLAN.
-- Description only. This is not a grant or an ingress authorisation decision.
return {
    schema = 'devicecode.ui.network-resource/1',
    id = 'local-network',
    key = 'network_id',
    source = 'net.segments',
    route = '/networks/:network_id',
    identity = {
        fields = { 'identity.name', 'identity.description', 'identity.purpose' },
        optional = { 'identity.description', 'identity.purpose' },
    },
    capabilities = {
        { id = 'attachments', owner = 'net-wifi-wired-fabric', state = 'desired-applied-observed' },
        { id = 'access', owner = 'net-wifi-control', state = 'desired-effective-applied' },
        { id = 'bandwidth', owner = 'control-net', state = 'intent-effective-applied-observed' },
        { id = 'internet', owner = 'net', state = 'desired-effective-observed' },
        { id = 'security', owner = 'net', state = 'desired-effective-applied' },
        { id = 'addressing', owner = 'net', state = 'desired-applied-observed' },
        { id = 'clients', owner = 'net-observations', state = 'observed' },
    },
    -- Only paths listed here may be referenced by declarative bandwidth editors.
    bandwidth_fields = {
        'bandwidth.per_client.download.sustained_bps',
        'bandwidth.per_client.download.peak_bps',
        'bandwidth.per_client.download.burst_budget_bytes',
        'bandwidth.per_client.upload.sustained_bps',
        'bandwidth.per_client.upload.peak_bps',
        'bandwidth.per_client.upload.burst_budget_bytes',
        'bandwidth.per_client.download.burst_mode',
        'bandwidth.per_client.download',
        'bandwidth.per_client',
        'bandwidth.per_client.queue.discipline',
        'bandwidth.per_client.queue.fq_codel',
        'bandwidth.per_client.htb',
        'bandwidth.aggregate.download.limit_bps',
        'bandwidth.aggregate.upload.limit_bps',
    },
    -- Typed references are resolved with server-verified resource visibility.
    relationships = {
        { id = 'eligible-upstreams', target = 'internet-connection', destination = 'internet.connection.detail', visibility = 'authorised' },
        { id = 'radio-attachments', target = 'device-radio', destination = 'device.radio.detail', visibility = 'authorised' },
    },
    bandwidth_scope = {
        current = 'ip-host', -- Not necessarily one person, voucher or device.
        future = { 'authenticated-person', 'voucher-session', 'per-period-data-allowance' },
    },
    lifecycle = {
        draft = 'browser-local',
        submit = 'control-intent',
        acceptance = 'not-equivalent-to-applied',
        evidence = { 'intent', 'effective', 'applied', 'observed' },
        concurrency = 'expected-revision-and-authority-epoch',
    },
}
