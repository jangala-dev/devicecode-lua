-- Exercise the Stage 3 controller and HTTP access guard, with canonical JSON.
-- Run: texlua tools/check_ui_stage3.lua
package.path='./?.lua;src/?.lua;src/?/init.lua;'..package.path
arg[1]='docs/specs/ui-model/v1/examples/clinic-bandwidth.scenario.json'
dofile('tests/simulation/controller.lua')
dofile('tests/simulation/demo_access.lua')
