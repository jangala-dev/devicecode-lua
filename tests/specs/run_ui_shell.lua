-- Small no-build, Lua-only shell contract runner.
package.path = '../src/?.lua;../src/?/init.lua;../vendor/lua-fibers/src/?.lua;./?.lua;./?/init.lua;' .. package.path
local tests = require 'unit.ui.test_ui_description'
local names = {}
for name in pairs(tests) do if name:match('^test_') then names[#names+1] = name end end
table.sort(names)
for _, name in ipairs(names) do
    tests[name]()
    io.write('ok: ', name, '\n')
end
io.write(tostring(#names), ' shell contract tests passed\n')
