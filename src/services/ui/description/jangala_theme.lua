-- Semantic tokens. Values are checked by the compiler, never inserted as HTML.
return {
    schema = 'devicecode.ui.theme/1',
    id = 'jangala.light',
    colours = {
        primary = '#513D8B',
        primary_dark = '#342363',
        background = '#FAF9FC',
        surface = '#FFFFFF',
        ink = '#242136',
        muted = '#58556A',
        border = '#DCD9E5',
        focus = '#14599A',
        status_good = '#246844',
        status_attention = '#9D3C23',
    },
    spacing = { unit_px = 4, shell_padding_px = 20 },
    navigation = { mobile_min_height_px = 72, icon_px = 24 },
    radius = { surface_px = 15, control_px = 10 },
    typography = { family = 'system-ui', base_px = 16 },
    motion = { reduced_motion = 'respect-system' },
}
