-- From tests/: texlua specs/run_ui_toolkit.lua
package.path = '../src/?.lua;../src/?/init.lua;./?.lua;./?/init.lua;'..package.path
local tests = require 'unit.ui.test_ui_toolkit'
local names = {}
for k in pairs(tests) do if k:match('^test_') then names[#names+1] = k end end
table.sort(names)
for _,k in ipairs(names) do tests[k]();io.write('ok: ',k,'\n') end
io.write(#names, ' UI toolkit tests passed\n')
