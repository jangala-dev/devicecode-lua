-- Dependency-free checks of the Lua chart schema for constrained devhosts.
package.path='src/?.lua;'..package.path
local compiler=require 'services.ui.description.charts_compiler'
local source=require 'services.ui.description.charts'
assert(compiler.compile().placements['internet.hero']=='internet.aggregate.traffic')
local copy={};for k,v in pairs(source)do copy[k]=v end
copy.placements={};for k,v in pairs(source.placements)do copy.placements[k]=v end
copy.placements['internet.source.glance']='internet.aggregate.traffic'
assert(not pcall(compiler.compile,copy))
print('UI chart Lua contract verified')
