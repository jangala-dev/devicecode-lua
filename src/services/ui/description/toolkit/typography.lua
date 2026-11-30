-- Bounded, offline system-font typography profiles. All values are provisional
-- until reviewed with native speakers; experimental increases apply only when
-- the workshop explicitly selects the candidate profile.
return {
    schema = 'devicecode.ui.typography-profile/1',
    default = 'latin',
    locale_profiles = {
        ['en-GB'] = 'latin', fr = 'latin', sw = 'latin',
        ['zh-Hans'] = 'han', ar = 'arabic',
    },
    roles = {'heading', 'body', 'label', 'supporting'},
    profiles = {
        latin = {font = 'system-latin', roles = {
            heading = {size_percent = 100, line_height_percent = 125},
            body = {size_percent = 100, line_height_percent = 150},
            label = {size_percent = 100, line_height_percent = 145},
            supporting = {size_percent = 100, line_height_percent = 150},
        }},
        han = {font = 'system-han', roles = {
            heading = {size_percent = 100, line_height_percent = 135},
            body = {size_percent = 100, line_height_percent = 160},
            label = {size_percent = 100, line_height_percent = 150},
            supporting = {size_percent = 100, line_height_percent = 160},
        }},
        arabic = {font = 'system-arabic', roles = {
            heading = {size_percent = 100, line_height_percent = 145},
            body = {size_percent = 100, line_height_percent = 175},
            label = {size_percent = 100, line_height_percent = 160},
            supporting = {size_percent = 100, line_height_percent = 175},
        }},
    },
    -- The candidate is a *workshop experiment*, not a production default.
    candidate_size_percent = {
        latin = {heading = 100, body = 100, label = 100, supporting = 100},
        han = {heading = 103, body = 108, label = 105, supporting = 109},
        arabic = {heading = 102, body = 105, label = 104, supporting = 106},
    },
    workshop = {
        modes = {'baseline', 'candidate'},
        text_size_percent = {100, 150, 200},
        sample_keys = {
            heading = 'bandwidth.typography.sample.heading',
            body = 'bandwidth.typography.sample.body',
            label = 'bandwidth.typography.sample.label',
            supporting = 'bandwidth.typography.sample.supporting',
            fallback = 'bandwidth.typography.sample.fallback',
        },
    },
}
