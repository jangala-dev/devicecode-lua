-- services/ui-mockup.lua
-- Development-only Devicecode service. Not enabled by normal production builds.
local service = require 'services.ui_mockup.service'
return { start = service.start, run = service.run, service = service }
