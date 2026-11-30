-- Regenerate the test-only compiled manifest snapshot from the Lua source.
-- Run from tests/: texlua specs/export_ui_description_fixture.lua > frontend/fixtures/compiled-shell.json
-- Uses the project's existing JSON library; does not implement a JSON codec.
package.path = '../src/?.lua;../src/?/init.lua;./?.lua;./?/init.lua;' .. package.path
local cjson = require 'cjson.safe'
local manifest = require('services.ui.description.compiler').compile()
local encoded, err = cjson.encode(manifest)
assert(encoded, err)
io.write(encoded, '\n')
