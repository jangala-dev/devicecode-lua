-- Run from tests/: texlua specs/run_network_bandwidth.lua (or luajit ...)
package.path = '../src/?.lua;../src/?/init.lua;./?.lua;./?/init.lua;' .. package.path
local tests = require 'unit.ui.test_network_bandwidth_description'
local names = {}
for key in pairs(tests) do if key:match('^test_') then names[#names + 1] = key end end
table.sort(names)
for _, key in ipairs(names) do tests[key](); io.write('ok: ', key, '\n') end
io.write(tostring(#names), ' network bandwidth tests passed\n')
