-- Standalone Normal Act I campaign. Pair this entry point with game/pilot.lua.
store.set('pilot.autonomous', true)
if store.get('act1.build') == nil then store.set('act1.build', 'level12+andyfinish') end
require 'oog.campaign'
