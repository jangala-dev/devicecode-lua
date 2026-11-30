-- Primary destinations apply to authenticated management only.
-- This catalogue is NOT an authorisation policy. Runtime projections determine
-- availability. Entry variants are synthetic workshop fixtures, never ingress.
return {
    schema = 'devicecode.ui.primary-navigation/2',
    id = 'jangala.primary',
    allocation = 'equal-available-width',
    mobile = { placement = 'bottom', label_lines = 2, min_target_px = 48 },
    desktop = { placement = 'sidebar' },
    destinations = {
        { id='overview',    label='nav.overview',     icon='house',  route='/overview' },
        { id='internet',    label='nav.internet_connections',icon='globe',route='/internet' },
        { id='local-networks',label='nav.local_networks',icon='wifi',   route='/networks' },
        { id='device',      label='nav.device',       icon='server', route='/device' },
        { id='help',        label='nav.help',         icon='help',   route='/help' },
    },
    examples = {
        authenticated = { 'overview', 'internet', 'local-networks', 'device', 'help' },
    },
}
