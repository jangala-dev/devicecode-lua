local modes = require 'services.hal.types.modem_modes'
local M = {}

-- Only apply a complete preferred/allowed pair advertised by the modem.
-- With one allowed generation, preferring it and having no preference are equivalent.
function M.select(request, supported)
	if type(request) ~= 'table' then return nil, 'cellular_modes must be a table' end
	local wanted, err = modes.normalize(request.preferred, request.allowed)
	if not wanted then return nil, err end
	if wanted.preferred ~= 'none' and not modes.includes(wanted, wanted.preferred) then
		return nil, 'preferred generation must be allowed'
	end
	for _, candidate in ipairs(supported) do
		if modes.equal(wanted, candidate) then return candidate, '' end
	end
	if #wanted.allowed == 1 then
		for _, candidate in ipairs(supported) do
			if #candidate.allowed == 1 and candidate.allowed[1] == wanted.allowed[1] then
				return candidate, ''
			end
		end
	end
	return nil, 'no supported combination matches the requested preferred and allowed modes'
end

function M.startup(request, supported, initial_band)
	if initial_band and modes.includes(request, initial_band) then
		return M.select({ preferred = 'none', allowed = { initial_band } }, supported)
	end
	-- Never add a generation excluded by the user. Fall back below 5G first.
	for _, generation in ipairs({ '4g', '3g', '2g', '5g' }) do
		if modes.includes(request, generation) then
			return M.select({ preferred = 'none', allowed = { generation } }, supported)
		end
	end
	return nil, 'no allowed generation'
end

return M
