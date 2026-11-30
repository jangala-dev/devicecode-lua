-- File I/O around the lua-cjson dependency already used by Devicecode.
-- There is deliberately no JSON parser, encoder or fallback implementation here.
local json = require 'cjson.safe'
local M = { null = json.null }

function M.decode(source)
    return json.decode(source)
end

function M.encode(value)
    return json.encode(value)
end

function M.load(path)
    local f, err = io.open(path, 'rb')
    if not f then return nil, err end
    local source = f:read('*a')
    f:close()
    return json.decode(source)
end

function M.save(path, value)
    local encoded, err = json.encode(value)
    if not encoded then return nil, err end
    local f, open_err = io.open(path, 'wb')
    if not f then return nil, open_err end
    local ok, write_err = f:write(encoded, '\n')
    f:close()
    if not ok then return nil, write_err end
    return true
end

return M
