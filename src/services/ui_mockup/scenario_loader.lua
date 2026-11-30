-- Load only packaged, allowlisted development fixtures. No user-provided paths.
local M = {}
-- Resolve packaged scenarios relative to this module, not the process CWD.
-- Devicecode starts in src/, whereas make test starts in tests/.
local source = debug.getinfo(1, 'S').source
local module_dir = source:sub(1, 1) == '@'
    and source:sub(2):match('^(.*/)')
assert(module_dir, 'cannot locate packaged ui-mockup scenarios')
local FILES = {
    ['authority-guards'] = 'authority-guards.scenario.json',
    ['clinic-bandwidth'] = 'clinic-bandwidth.scenario.json',
    ['public-offline'] = 'public-offline.scenario.json',
    ['internet-sources'] = 'internet-sources.scenario.json',
}

function M.available(name) return FILES[name] ~= nil end

function M.load(name, opts)
    local filename = FILES[name]
    if not filename then return nil, 'unknown_scenario' end
    opts = opts or {}
    local root = opts.root or (module_dir .. 'scenarios')
    local filename_full = root .. '/' .. filename
    local stream, err = io.open(filename_full, 'rb')
    if not stream then return nil, 'scenario_open_failed: ' .. tostring(err) end
    local source = stream:read(256 * 1024 + 1)
    stream:close()
    if not source or #source > 256 * 1024 then return nil, 'scenario_too_large' end
    local decoder = opts.decode
    if not decoder then
        local json = require('cjson.safe')
        decoder = json.decode
    end
    local parsed, derr = decoder(source)
    if type(parsed) ~= 'table' or parsed.schema ~= 'devicecode.ui.scenario/1' or type(parsed.resources) ~= 'table' then
        return nil, 'invalid_scenario: ' .. tostring(derr)
    end
    return parsed
end
return M
