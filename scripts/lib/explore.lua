-- Fights what is at hand, searches worthwhile reachable patches, and goes back for what is left.
--
--   local explorer = require('lib.explore').new(levelId)
--   explorer:observe(game.me(), combat:monsters()) -- also during combat/loot
--   local status = explorer:tick(game.me())       -- moving, done, outside
--   if status == 'done' then explorer:cleanup() end -- mandatory objectives only
--
-- Coverage records searched ground, not monster deaths. The native choice
-- goes to the nearest unsearched patch, counting ground that belongs to a
-- large unsearched region as farther, so pockets beside the way are searched
-- as they are passed and not walked back to; cleanup includes the small tails.
-- Allocated rooms alone never count as searched. Quest records decide completion.
--
-- explorer.accept = function(unit) ... end limits which monsters are walked
-- up to (what is not worth fighting is not worth the walk either).
-- explore.new(level, reset, avoid [, keep_off]): `avoid` returns ground to
-- keep off, as for lib.move ({{x, y, radius}, ...}); routes go around it,
-- and monsters and patches inside it are left for later. `keep_off`, when
-- given, returns the ground nothing is sought on (routes may still cross
-- what of it `avoid` does not name).
-- explorer.forward = true is for where nothing has to die (levelling): what
-- is left behind her stays behind while there is ground ahead. A monster out
-- of sight on ground already searched is not gone back for until the ground
-- runs out. Gone back for, one such monster took her fifty and sixty steps
-- back across a Tower cellar three times in a minute (it was dropped each
-- time it left her sight and taken up again fifteen seconds later), between
-- the same two rooms, for no kill.

local move = require 'lib.move'
local world = require 'lib.world'
-- The record's label for the search's walking, by what it walks to (lib/intent;
-- never read to decide): unsearched ground, or a known monster.
local PURPOSE = {patch='coverage:patch',monster='hunt:monster',wayward='hunt:wayward'}

local explore = {}
explore.__index = explore

local SIGHT = 24           -- match clear-combat reach; loaded units may be known beyond it
local CELL = 12            -- native connected patches inside these blocks
local MINIMUM = 24         -- leave tiny leftovers until a mandatory cleanup pass
local COMMIT_DISTANCE = 12 -- finish a useful approach instead of changing patches at its first visible cell
local CHOOSE_MS = 250      -- full native distance flood is only needed at decision boundaries
local PURSUE_MS = 15000    -- a loaded target must not cause an endless chase
local RETRY_MS = 15000     -- failed routes stay unknown and can be retried later
local CROSS_LEVEL_MS = 5000 -- let a native route finish a brief neighboring-level detour
-- Monsters that walk out of what the client holds (a Fallen that ran, one a
-- shaman raised behind her) are remembered where they were last seen and
-- gone back for, like any monster on searched ground. Forgotten, they left
-- the Den one kill short with all of it searched, and she searched all of
-- it again, eleven times in one run, without coming near them.
--   WAYWARD_FROM   a monster that vanishes nearer than this has died or been
--                  taken away; farther, it has walked off (or she has)
--   WAYWARD_REACH  this near its last place without finding it, it is given up
local WAYWARD_FROM, WAYWARD_REACH = 25, 8
-- Counting the rooms the client holds as searched (map.explore_mark_rooms)
-- was tried and is off: it took the walking of a Den clear from 1,100-2,000
-- steps to under 1,000 in the one clean run, and in two of five left
-- monsters in ground it had marked and never came near. How far off the
-- client really knows a monster is logged (`farthest`) to settle it.
local ROOMS = false

function explore.new(level, reset, avoid, keep_off)
  if reset then map.explore_reset(level) end
  return setmetatable({level=level, mover=move.new(avoid and {avoid=avoid} or nil), avoid=keep_off or avoid,
    loaded={}, blocked={}, excluded={}, known={}, wayward={}, farthest=0}, explore)
end

-- A mandatory sweep can be interrupted by gear or supplies. Carry the last
-- seen positions and time spent checking each unresolved hint. The new
-- mover observes the client and plans from the actual position.
function explore:remember(hints, game_id, player)
  if not game_id or not player then return end
  if hints and hints.game == game_id and hints.player == player and hints.level == self.level then
    self.known, self.wayward = hints.known, hints.wayward
  end
  self.remembering = true
  return {game=game_id, player=player, level=self.level, known=self.known, wayward=self.wayward}
end

-- Whether a point lies on ground to keep off.
function explore:kept_off(point)
  for _, zone in ipairs(self.avoid and self.avoid() or {}) do
    if (point.x-zone.x)^2 + (point.y-zone.y)^2 <= zone.radius^2 then return true end
  end
  return false
end

function explore:remaining()
  return self.unseen, self.total
end

function explore:eligible(unit)
  return unit and unit.area == self.level and unit.x and unit.y and world.hostile(unit)
    and (not self.accept or self.accept(unit)) and not self:kept_off(unit)
end

-- Keep identities only; the next decision reads each unit's fresh client snapshot.
function explore:observe(me, units)
  if me.area ~= self.level then return end
  self.cross_since = nil
  local frame = charon.frame and charon.frame() or charon.now()
  if self.observed_frame == frame then return end
  self.observed_frame = frame
  local loaded, present = {}, {}
  for _, unit in ipairs(units or game.units('monster')) do
    if unit.id then
      present[unit.id] = true
      if self.remembering then self.wayward[unit.id] = nil end
    end
    if self:eligible(unit) then
      loaded[unit.id] = true
      if not self.loaded[unit.id] then self.new_monsters = true end
      self.known[unit.id] = { x = unit.x, y = unit.y }
      self.wayward[unit.id] = nil
      local away = math.sqrt((unit.x-me.x)^2 + (unit.y-me.y)^2)
      if away > self.farthest then self.farthest = away end
    end
  end
  -- Those she knew and no longer has. One still on the client has died (its
  -- body lies there) or is no concern of hers any more; one that is gone
  -- from it has walked off, unless it went from close by.
  for id, last in pairs(self.known) do
    if not loaded[id] then
      if not present[id] and (last.x-me.x)^2 + (last.y-me.y)^2 > WAYWARD_FROM*WAYWARD_FROM then
        if not self.wayward[id] then print(string.format('explore: %s walked off from (%d,%d)', tostring(id), last.x, last.y)) end
        self.wayward[id] = last
      end
      self.known[id] = nil
    end
  end
  self.loaded = loaded
  local last = self.marked
  if not last or (me.x-last.x)^2 + (me.y-last.y)^2 >= 4 then
    map.explore_mark(me.x, me.y, SIGHT)
    -- The rooms around her are known to the client with everything in them:
    -- nothing more is found there by walking up to every corner. (Searched
    -- by sight alone, the Den cost 1,100 to 2,000 steps a clear, three to
    -- five times what its size asks for, and the walking was most of it.)
    self.rooms_marked = ROOMS and map.explore_mark_rooms ~= nil and map.explore_mark_rooms() > 0
    self.marked = {x=me.x,y=me.y}
  end
end

function explore:cleanup()
  if self.exhaustive then return false end
  self:cancel_choice()
  print(string.format('explore: the farthest monster the client held was %.0f subtiles off', self.farthest))
  self.exhaustive, self.target, self.queried_at = true, nil, nil
  self.mover:stop()
  print('explore: ' .. game.level_name(self.level) .. ' cleanup of small remaining patches')
  return true
end

function explore:choice_inputs(me, planning)
  local now, targets, exclude = charon.now(), {}, {}
  for id, until_at in pairs(self.blocked) do
    if now >= until_at then self.blocked[id] = nil end
  end
  -- Monsters worth walking to now: those within sight, which the fight
  -- would take up anyway, and those on ground already searched, which the
  -- search has left behind it. The rest stand on ground it has yet to reach
  -- and are met when it gets there. Walked to at once, each one took her
  -- across unsearched ground, and in wide areas the search then came back
  -- for what lay between: a quarter of its walking in the Blood Moor was
  -- legs of ninety steps and more.
  local beyond = {}
  for id in pairs(self.loaded) do
    local unit
    if planning then
      -- observe already priced these monsters on this frame.
      unit = self.known[id]
    else
      local current = game.unit('monster', id)
      if self:eligible(current) then unit = current end
    end
    if unit and not self.blocked[id] then
      local at_hand = (unit.x-me.x)^2 + (unit.y-me.y)^2 <= SIGHT*SIGHT
        or (not self.forward and map.explore_seen(math.floor(unit.x), math.floor(unit.y)))
      local list = at_hand and targets or beyond
      if #list < 512 then list[#list+1] = {id=id,x=unit.x,y=unit.y} end
    end
  end
  -- And those that walked off, where they were last seen.
  for id, last in pairs(self.wayward) do
    local list = not self.forward and map.explore_seen(math.floor(last.x), math.floor(last.y)) and targets or beyond
    if not self.blocked[id] and #list < 512 and not (self.remembering and self:kept_off(last)) then
      list[#list+1] = {id=id,x=last.x,y=last.y}
    end
  end
  local kept = {}
  for _, point in ipairs(self.excluded) do
    if now < point.until_at then
      kept[#kept+1] = point
      exclude[#exclude+1] = {x=point.x,y=point.y}
    end
  end
  self.excluded = kept
  return {minimum=self.exhaustive and 1 or MINIMUM, cell=CELL,
    targets=targets,exclude=exclude,heading_x=self.heading_x or 0,heading_y=self.heading_y or 0}, beyond
end

function explore:cancel_choice()
  local query = self.choice_query
  self.choice_query = nil
  if query and query.job then query.job:close() end
end

function explore:advance_choice(me, deadline, planning)
  if charon.wall() >= deadline then return nil, true end
  local x,y = math.floor(me.x),math.floor(me.y)
  local query = self.choice_query
  if planning and query and (query.x ~= x or query.y ~= y or query.marked ~= self.marked) then
    self:cancel_choice()
    query = nil
  end
  if not query or not query.job then
    if planning and planning.explore_step then return nil, true end
    if not query or query.x ~= x or query.y ~= y or self.new_monsters then
      local options, beyond = self:choice_inputs(me,planning)
      query = {options=options,beyond=beyond,x=x,y=y,marked=self.marked}
    end
    if charon.wall() >= deadline then return nil, true end
    local job, reason = map.begin_explore(query.options)
    if job then
      query.job = job
      self.choice_query, self.new_monsters = query, false
    elseif reason ~= 'busy' then
      self:cancel_choice()
      self.new_monsters = true
      if reason ~= 'stale' and reason ~= 'not_in_game' and reason ~= 'identity_unavailable' then
        error('begin exploration: '..tostring(reason))
      end
    end
    if not planning or not job then return nil, true end
  end
  if not query.complete then
    local remaining = deadline-charon.wall()
    if remaining <= 0 or planning and planning.explore_step then return nil, true end
    if planning then planning.explore_step = true end
    local status = query.job:step(65536,math.min(16,remaining))
    if status == 'running' then return nil, true end
    if status ~= 'complete' then
      self:cancel_choice()
      if status ~= 'stale' then error('step exploration: '..tostring(status)) end
      self.new_monsters = true
      return nil, true
    end
    query.complete = true
  end
  if charon.wall() >= deadline then return nil, true end
  local choice, reason = query.job:result()
  query.job:close()
  query.job = nil
  if not choice then
    self:cancel_choice()
    if reason ~= 'stale' then error('exploration result: '..tostring(reason)) end
    self.new_monsters = true
    return nil, true
  end
  if not choice.found and #query.beyond > 0 and not self.new_monsters then
    query.options.targets, query.beyond, query.complete = query.beyond, {}, nil
    return nil, true
  end
  self.choice_query = nil
  if not choice.found and self.new_monsters then return nil, true end
  if planning and choice.kind == 'patch' and map.explore_seen(choice.x,choice.y) then
    return nil, true
  end
  if choice.kind == 'monster' then
    local monster = game.unit('monster',choice.id)
    local seen = self:eligible(monster) and monster or self.wayward[choice.id]
    if not seen or math.floor(seen.x) ~= choice.x or math.floor(seen.y) ~= choice.y
      or planning and (self.blocked[choice.id] or self:kept_off(seen)) then
      self.new_monsters = true
      return nil, true
    end
  end
  return choice
end

function explore:next_target(me, deadline, planning)
  local choice
  if deadline then
    local pending
    choice, pending = self:advance_choice(me,deadline,planning)
    if pending then return nil, true end
  else
    local options, beyond = self:choice_inputs(me)
    choice = map.explore_choose(options)
    -- With no ground left to search and nothing at hand, use the rest of what is loaded.
    if not choice.found and #beyond > 0 then
      choice = map.explore_choose({minimum=options.minimum,cell=options.cell,targets=beyond,
        exclude=options.exclude,heading_x=options.heading_x,heading_y=options.heading_y})
    end
    self.new_monsters = false
  end
  self.queried_at = charon.now()
  self.unseen, self.total = choice.unseen, choice.total
  if not choice.found then return nil end
  if choice.kind == 'monster' and self.wayward[choice.id] then choice.kind = 'wayward' end
  print(string.format('explore: %s %s%s, %d steps, %d new cells, %d/%d unsearched (%.1f ms) at (%d,%d) from (%d,%d)',
    game.level_name(self.level), choice.kind, choice.id and (' ' .. choice.id) or '',
    choice.steps, choice.gain, choice.unseen, choice.total, choice.elapsed_ms or 0,
    choice.x or 0, choice.y or 0, me.x, me.y))
  return choice
end

function explore:failed(target, why)
  self:cancel_choice()
  local now = charon.now()
  if target.kind == 'monster' then
    self.blocked[target.id] = now + RETRY_MS
  elseif self.remembering and target.kind == 'wayward' then
    -- A remembered point the mover cannot reach would immediately win
    -- again. Coverage remains open and a fresh sighting restores the ID.
    self.wayward[target.id] = nil
  else
    self.excluded[#self.excluded+1] = {x=target.x,y=target.y,until_at=now+RETRY_MS}
    if #self.excluded > 64 then table.remove(self.excluded, 1) end
  end
  print(string.format('explore: defer %s %s (%s); ground remains unsearched',
    target.kind, tostring(target.id or (target.x .. ',' .. target.y)), why))
  self.target = nil
  self.mover:stop()
end

local function route_pending(mover)
  while mover do
    if mover.route_plan then return true end
    mover = mover.door_mover
  end
  return false
end

function explore:tick(me, deadline)
  -- The pilot's frame context also gives its point mover the same deadline.
  local planning = type(deadline) == 'table' and deadline or nil
  if planning then deadline = planning.deadline end
  deadline = map.begin_explore and deadline or nil
  local mover = self.mover
  if not planning and mover.async_doors then
    if route_pending(mover) then
      mover:stop()
      self.target = nil
    end
    self:cancel_choice()
  end
  if planning or mover.async_doors then
    local async = planning and true or nil
    local current = mover
    while current do
      current.async_routes, current.async_doors, current.route_deadline = async, async, async and deadline
      current = current.door_mover
    end
  end
  if self.choice_query and (not deadline or me.area ~= self.level) then self:cancel_choice() end
  if me.area ~= self.level then
    if planning and route_pending(mover) then
      mover:stop()
      self.target, self.cross_since = nil, nil
    end
    -- An installed leg can finish crossing a border, but don't start a point
    -- search from that other level.
    if planning then mover.route_deadline = charon.wall() end
    if not self.target then return 'outside' end
    self.cross_since = self.cross_since or charon.now()
    if charon.now() - self.cross_since >= CROSS_LEVEL_MS then self.mover:stop() end
    self.mover.purpose = PURPOSE[self.target.kind]
    if self.mover.status == 'moving' then self.mover:tick() end
    if self.mover.status == 'failed' or self.mover.status == 'idle' then
      self.target, self.cross_since = nil, nil
      return 'outside'
    end
    return 'moving'
  end
  self:observe(me)
  local now = charon.now()
  local frame = charon.frame and charon.frame() or now
  local resumed = self.tick_frame and frame > self.tick_frame + 1
  if self.remembering then
    local target = self.target
    local hint = target and target.kind == 'wayward' and self.wayward[target.id]
    if hint and self.tick_time then
      -- Charge one eligible interval even if every other frame belongs
      -- to combat. Skipped frames and changes of mover spend no budget.
      local elapsed = math.max(0, now - self.tick_time)
      if resumed and charon.frame then elapsed = elapsed / (frame - self.tick_frame) end
      hint.searched_ms = (hint.searched_ms or 0) + elapsed
      self.pursued_at = now - hint.searched_ms
    end
    self.tick_time = now
  end
  self.tick_frame = frame
  -- Routine reselection must not cancel an interaction already owned by movement.
  if self.mover:owns_object() then
    self.mover.purpose = self.target and PURPOSE[self.target.kind]
    local status = self.mover:tick()
    if status == 'failed' and self.target then self:failed(self.target, 'movement failed') end
    return 'moving'
  end
  local target = self.target
  if target and target.kind == 'wayward' then
    if self:eligible(game.unit('monster', target.id)) then
      target.kind = 'monster' -- found again: hers like any other
    elseif not self.wayward[target.id] or world.distance(me, target) <= WAYWARD_REACH
      or now - self.pursued_at >= PURSUE_MS then
      -- Not where it was: it is taken for gone until it shows itself again.
      print(string.format('explore: wayward %s not where it was (%.1f from it)', tostring(target.id), world.distance(me, target)))
      self.wayward[target.id] = nil
      target, self.target = nil, nil
      self.mover:stop()
    end
  end
  if target and target.kind == 'monster' then
    local unit = game.unit('monster', target.id)
    if not self:eligible(unit) then
      -- Disappearance is loss of knowledge, not proof of death. One that is
      -- there and not there by turns is left alone for a while: chosen and
      -- dropped four times a second, it held her in the Den until the game
      -- was given up for want of progress.
      self.blocked[target.id] = now + RETRY_MS
      target, self.target = nil, nil
      self.mover:stop()
    elseif now - self.pursued_at >= PURSUE_MS then
      self:failed(target, 'pursuit timed out')
      return 'moving'
    elseif (unit.x-target.x)^2 + (unit.y-target.y)^2 >= 16 and now-self.planned_at >= 500 then
      target.x, target.y, self.planned_at = unit.x, unit.y, now
      if self.mover:to(target.x, target.y) == 'failed' then self:failed(target, 'target moved beyond reach') end
      return 'moving'
    end
  elseif target and target.kind ~= 'wayward' and map.explore_seen(target.x, target.y)
    and (planning and mover.route_plan or resumed or self.rooms_marked or world.distance(me,target) <= COMMIT_DISTANCE) then
    -- (A patch already searched is done. A monster that walked off has its own
    -- end above: dropped here as searched ground, it was chosen again at once,
    -- every 7 frames, and she stood 60 s with a fresh route each time.)
    target, self.target = nil, nil
    if planning then mover:stop() end
  end
  local due = not self.queried_at or now-self.queried_at >= CHOOSE_MS
  if self.choice_query or due and (not target or (target.kind == 'patch' and self.new_monsters)) then
    local choice, pending = self:next_target(me,deadline,planning)
    if pending then
      if not target then return 'moving' end
      choice = target
    end
    if target and (not choice or (choice.kind ~= 'monster' and choice.kind ~= 'wayward')) then choice = target end
    if choice ~= target then
      self.target, target = choice, choice
      if not target then
        if self.exhaustive and (next(self.blocked) or #self.excluded > 0) then return 'moving' end
        return 'done'
      end
      if target.kind == 'patch' and self:kept_off(target) then
        self:failed(target, 'on ground kept off')
        return 'moving'
      end
      local dx, dy = target.x-me.x, target.y-me.y
      local distance = math.sqrt(dx*dx+dy*dy)
      self.heading_x, self.heading_y = distance>0 and dx/distance or 0, distance>0 and dy/distance or 0
      self.pursued_at, self.planned_at = now, now
      if self.mover:to(target.x,target.y) == 'failed' then self:failed(target, 'route unavailable') end
      return 'moving'
    elseif not target then
      if self.exhaustive and (next(self.blocked) or #self.excluded > 0) then return 'moving' end
      return 'done'
    end
  end
  if not target then return 'moving' end
  self.mover.purpose = PURPOSE[target.kind]
  local status = self.mover:tick()
  if status == 'failed' then
    self:failed(target, 'movement failed')
  elseif status ~= 'moving' then
    if target.kind == 'wayward' then
      print(string.format('explore: wayward %s given up: mover %s (%s) %.1f from where it was', tostring(target.id),
        tostring(status), tostring(self.mover.reason), world.distance(me, target)))
      self.wayward[target.id] = nil
      self.target = nil
    elseif target.kind == 'monster' then
      local unit = game.unit('monster', target.id)
      local seen = unit and unit.x and select(2, pcall(map.line_of_sight, me.x, me.y, unit.x, unit.y))
      self:failed(target, string.format('arrived without engagement, %s', unit and unit.x
        and string.format('%.0f from it, %s', math.sqrt((unit.x-me.x)^2+(unit.y-me.y)^2), seen == true and 'in sight' or 'out of sight')
        or 'and it is gone'))
    else
      -- A short step around a corner can reveal ground between regular observations.
      map.explore_mark(me.x, me.y, SIGHT)
      self.marked = {x=me.x,y=me.y}
      if map.explore_seen(target.x, target.y) then self.target = nil
      else self:failed(target, 'arrived without observing patch') end
    end
  end
  return 'moving'
end

return explore
