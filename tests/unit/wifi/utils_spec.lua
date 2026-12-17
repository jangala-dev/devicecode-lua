local cjson = require 'cjson.safe'
local utils = require 'services.wifi.utils'

local T = {}

local function fs_cap(networks)
	local body = cjson.encode({ content = cjson.encode({ networks = { networks = networks } }) })
	return {
		call_control = function(_, method)
			assert(method == 'read')
			return { ok = true, reason = body }
		end,
	}
end

local function base(segment)
	return { segment = segment, encryption = 'psk2', password = '', mode = 'ap' }
end

-- Big Box configs pin no segment: mainflux's "jng" is the adm segment there.
function T.unpinned_mainflux_jng_maps_to_adm()
	local ssids, err = utils.parse_mainflux_ssids(fs_cap({ { name = 'jng', ssid = 'Main', password = 'pw' } }),
		'mainflux.cfg', base(nil))
	assert(ssids, err)
	assert(#ssids == 1)
	assert(ssids[1].segment == 'adm')
	assert(ssids[1].name == 'Main')
end

-- A segment set in the device config wins over the credentials file's name.
function T.pinned_segment_wins_over_mainflux_name()
	local ssids, err = utils.parse_mainflux_ssids(fs_cap({ { name = 'jng', ssid = 'Main', password = 'pw' } }),
		'mainflux.cfg', base('jng'))
	assert(ssids, err)
	assert(ssids[1].segment == 'jng')
	assert(ssids[1].name == 'Main')
	assert(ssids[1].password == 'pw')
end

return T
