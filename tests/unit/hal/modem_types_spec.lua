local modem_types = require 'services.hal.types.modem'
local cap_types = require 'services.hal.types.capabilities'
local channel = require 'fibers.channel'

local tests = {}

local function fail(msg) error(msg or 'assertion failed', 2) end
local function eq(a, b, msg)
	if a ~= b then fail(msg or ('expected ' .. tostring(b) .. ', got ' .. tostring(a))) end
end
local function ok(v, msg) if not v then fail(msg or 'expected truthy') end end

function tests.test_radio_info_accepts_an_observed_band_or_absence()
	local radio, err = modem_types.new.ModemRadioInfo('eutran-20')
	ok(radio, err)
	eq(radio.active_band_class, 'eutran-20')
	local absent, absent_err = modem_types.new.ModemRadioInfo(nil)
	ok(absent, absent_err)
	eq(absent.active_band_class, nil)
	local invalid, invalid_err = modem_types.new.ModemRadioInfo(20)
	eq(invalid, nil)
	ok(invalid_err:find('active_band_class', 1, true))
end

function tests.test_modem_signal_info_accepts_technology_keyed_numeric_values()
	local info, err = modem_types.new.ModemSignalInfo({
		lte = { rsrp = -97, rsrq = -11.5 },
		['5g'] = { rsrp = -103, snr = 0 },
	})
	ok(info, err)
	eq(info.values.lte.rsrp, -97)
	eq(info.values['5g'].snr, 0)
end

function tests.test_modem_signal_info_rejects_legacy_flat_values()
	local info, err = modem_types.new.ModemSignalInfo({ rsrp = -97 })
	eq(info, nil)
	eq(err, 'invalid signal values')
end

function tests.test_modem_signal_info_rejects_non_numeric_measurements()
	local info, err = modem_types.new.ModemSignalInfo({
		lte = { rsrp = '-97' },
	})
	eq(info, nil)
	eq(err, 'invalid signal values')
end

function tests.test_modem_signal_info_accepts_empty_signal_set_as_observed_absence()
	local empty_info, empty_err = modem_types.new.ModemSignalInfo({})
	ok(empty_info, empty_err)
	eq(next(empty_info.values), nil)

	local empty_tech_info, empty_tech_err = modem_types.new.ModemSignalInfo({ lte = {} })
	eq(empty_tech_info, nil)
	eq(empty_tech_err, 'invalid signal values')
end

function tests.test_modem_capability_offers_full_info_refresh()
	local cap, err = cap_types.new.ModemCapability('test-modem', channel.new())
	ok(cap, err)
	eq(cap.offerings.refresh_info, true)
	eq(cap.offerings.set_signal_update_freq, true)
end

return tests
