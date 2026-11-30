package.path = 'src/?.lua;src/?/init.lua;tests/?.lua;tests/?/init.lua;' .. package.path
local modules = { 'unit.ui.test_ui_mockup', 'unit.ui.test_ui_simulation', 'unit.ui.test_ui_tickless' }
local count=0
for _, m in ipairs(modules) do
    local tests = require(m)
    for name, test in pairs(tests) do
        test()
        count=count+1
        print('PASS ' .. m .. '.' .. name)
    end
end
print('PASSED ' .. count .. ' Lua unit tests')
