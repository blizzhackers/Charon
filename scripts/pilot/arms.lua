-- The pilot's own arms: trials that only the pilot plays, named in the run's build string beside
-- lib/builds variants and laid over the pilot's own copy of the build. lib/builds knows nothing
-- of them, and game/act1.lua never sees one (to the old script an arm's name is an unknown
-- variant, an error, as any unknown variant is).
--
--   local arms = require('pilot.arms')
--   build, active = arms.resolve(builds, class, store.get('act1.build')) -- in pilot/adapter.lua
--
-- `resolve` splits the variant string ('level12+tower1011+facehold'), takes out the names below,
-- hands the rest to builds.for_class unchanged (an unknown name still raises there), and lays
-- each arm's fields over a copy of what it returns. With no arm named it returns exactly what
-- builds.for_class returns, the same table: the pilot is the incumbent.
--
-- Each arm's module and swap block are in game/pilot.lua, keyed by the fields below.
local arms = {}

arms.FIELDS = {
  -- The Tower at levels 10 and 11 (pilot/circuit.lua, pilot/circuit_driver.lua).
  tower1011 = { tower_levels = { 10, 11 } },
  -- The step beside the target finished before the volley (pilot/facehold.lua).
  facehold = { close_hold = true },
  -- The step beside the target taken first, where the incumbent would cast from range
  -- (pilot/closefirst.lua): below the side cell's `heavy` exposure knee, or below `grave` alone.
  closefirst = { close_step = 'first' },
  closeall = { close_step = 'all' },
  -- Eight players for a sortie that leaves town on a funds floor (pilot/p8floor.lua).
  p8floor = { rich_players = { count = 8, gold = 1000 } },
}
-- Arms that would both drive the combat instance's choose: at most one of them in a run.
arms.EXCLUSIVE = { close_hold = 'choose', close_step = 'choose' }

local function copy(value)
  if type(value) ~= 'table' then return value end
  local out = {}
  for k, v in pairs(value) do out[k] = copy(v) end
  return out
end

-- The build for the run and the list of arms in it (in the order named).
function arms.resolve(builds, class, variant)
  local active, rest = {}, {}
  if variant and variant ~= '' then
    for name in variant:gmatch('[^+]+') do
      if arms.FIELDS[name] then active[#active + 1] = name else rest[#rest + 1] = name end
    end
  end
  if #active == 0 then return builds.for_class(class, variant), active end
  local base = builds.for_class(class, #rest > 0 and table.concat(rest, '+') or nil)
  local build = {}
  for field, value in pairs(base) do build[field] = value end
  build.variant = variant
  local owner = {}
  for _, name in ipairs(active) do
    for field, value in pairs(arms.FIELDS[name]) do
      local seat = arms.EXCLUSIVE[field] or field
      if owner[seat] then error('pilot arms ' .. owner[seat] .. ' and ' .. name .. ' cannot be played together', 2) end
      owner[seat] = name
      build[field] = copy(value)
    end
  end
  return build, active
end

return arms
