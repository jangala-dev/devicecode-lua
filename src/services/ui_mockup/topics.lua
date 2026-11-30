-- All simulated data stays below the development-only state/ui-mockup prefix.
local M = {}
function M.simulation() return { 'state', 'ui-mockup', 'simulation' } end
function M.resource(kind, id) return { 'state', 'ui-mockup', 'resource', kind, id } end
return M
