-- Run from repository root: texlua tools/validate_ui_model.lua [base-dir]
package.path='./?.lua;./?/init.lua;'..package.path
local verify=require 'tools.lua.model_validation'
local errors=verify.validate(arg[1] or 'docs/specs/ui-model/v1')
if #errors>0 then
    for _,message in ipairs(errors) do io.stderr:write('ERROR: ',message,'\n') end
    os.exit(1)
end
print('UI model v1: schemas, catalogue, descriptions, scenarios and locales validated (Lua).')
print('Future-time assertions: texlua tools/replay_ui_scenarios.lua')
