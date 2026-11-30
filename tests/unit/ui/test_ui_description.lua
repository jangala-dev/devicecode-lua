local compiler = require 'services.ui.description.compiler'
local routes = require 'services.ui.http.routes'
local M = {}
local function deep_copy(value)
  if type(value) ~= 'table' then return value end
  local out = {}
  for k,v in pairs(value) do out[k]=deep_copy(v) end
  return out
end
local function source()
  return {
    shell=deep_copy(require 'services.ui.description.application_shell'),
    navigation=deep_copy(require 'services.ui.description.primary_navigation'),
    theme=deep_copy(require 'services.ui.description.jangala_theme'),
  }
end
function M.test_shell_compiles_to_a_versioned_manifest()
  local m=compiler.compile()
  assert(m.schema=='devicecode.ui.shell-manifest/2')
  assert(m.internet_source_card.download[1].fact=='capacity.download')
  assert(m.shell.main.scroll=='independent')
  assert(table.concat(m.shell.header.actions,',')=='language-entry,notification-entry,account-entry')
  assert(m.navigation.mobile.label_lines==2)
  assert(m.shell.entry.navigation=='none')
  assert(table.concat(m.shell.entry.header.without_sign_in,',')=='language-entry')
  assert(table.concat(m.shell.entry.header.with_sign_in,',')=='language-entry,sign-in-entry')
  assert(m.theme.css_variables['--purple']=='#513D8B')
  assert(m.theme.css_variables['--shell-nav-height']=='72px')
end
function M.test_header_requires_language_notifications_and_account()
  local defs=source()
  table.remove(defs.shell.header.actions,1)
  assert(not pcall(compiler.compile,defs))
  defs=source()
  defs.shell.header.actions[1]='arbitrary-script'
  assert(not pcall(compiler.compile,defs))
end
function M.test_unauthenticated_entry_has_no_navigation()
  local m=compiler.compile()
  assert(#m.navigation.examples.authenticated==5)
  assert(m.navigation.examples['information-and-sign-in']==nil)
  assert(m.shell.entry.examples['information-and-sign-in'].sign_in==true)
  assert(#m.shell.entry.examples['information-and-sign-in'].information==2)
  assert(m.shell.entry.examples['information-only'].sign_in==false)
  assert(#m.shell.entry.examples['information-only'].information==2)
  assert(m.shell.entry.examples['sign-in-only'].sign_in==true)
  assert(#m.shell.entry.examples['sign-in-only'].information==0)
  assert(m.shell.entry.examples.minimal.sign_in==false)
  assert(#m.shell.entry.examples.minimal.information==0)
end
function M.test_entry_rejects_navigation_and_header_permission_mismatch()
  local defs=source()
  defs.shell.entry.navigation='bottom'
  assert(not pcall(compiler.compile,defs))
  defs=source()
  defs.shell.entry.header.without_sign_in={'language-entry','sign-in-entry'}
  assert(not pcall(compiler.compile,defs))
  defs=source()
  defs.shell.entry.examples['information-only'].sign_in=true
  assert(not pcall(compiler.compile,defs))
end
function M.test_unknown_destinations_are_rejected()
  local defs=source()
  table.insert(defs.navigation.examples.authenticated,'invalid')
  assert(not pcall(compiler.compile,defs))
end
function M.test_unsafe_theme_colours_are_rejected()
  local defs=source()
  defs.theme.colours.primary='red;position:absolute'
  assert(not pcall(compiler.compile,defs))
end
function M.test_duplicate_destination_is_rejected()
  local defs=source()
  table.insert(defs.navigation.destinations,deep_copy(defs.navigation.destinations[1]))
  assert(not pcall(compiler.compile,defs))
end
function M.test_manifest_route_is_explicit()
  local route=routes.decode({method='GET',path='/api/ui/description'})
  assert(route.kind=='ui_description')
  assert(routes.decode({method='POST',path='/api/ui/description'}).kind=='not_found')
end
return M
