-- The `corpse` state.
--
-- Ported from game/act1.lua (lines 5559-5649) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
return {
    enter = function(m)
      players(m, 1)
      m.data.corpse_request, m.data.corpse_looked, explorer = nil, nil, nil
      m.data.corpse_mover = move.new({purpose = 'corpse:walk'})
    end,
    exit = function(m, to)
      MOVEMENT.retire(m, 'corpse', to)
      trip:release_plan(true)
    end,
    tick = function(m)
      local me = game.me()
      local area = flag('corpse_area')
      if me.area == area or me.in_town then trip:release_plan(me.area == area) end
      if m.data.corpse_request then
        local status, why = m.data.corpse_request:tick()
        if status == 'pending' then return end
        if status == 'failed' then return 'save_exit', 'could not pick up the corpse (' .. tostring(why) .. ')' end
        set_flag('corpse_area', nil)
        set_flag('corpse_exits', nil)
        return 'decide', 'corpse recovered'
      end
      local corpse = world.nearest(game.units('player'), me, function(u) return u.name == me.name and u.id ~= me.id end)
      if not corpse then
        -- A new game lays it where she comes in. From elsewhere in town it
        -- is out of sight: she goes back there to look, and takes another
        -- game if it is not there (three in all), before the walk to where
        -- she died.
        if me.in_town then
          local spawn = m.data.spawn
          if spawn and world.distance(me, spawn) > 4 and not m.data.corpse_looked then
            if m.data.corpse_mover:follow(spawn.x, spawn.y) ~= 'failed' and m:elapsed() < 15000 then return end
          end
          m.data.corpse_looked = m.data.corpse_looked or now()
          if now() - m.data.corpse_looked < 2000 then return end
          if (flag('corpse_exits') or 0) < 3 then return 'save_exit', 'her corpse is not where she came in; another game' end
        end
        if me.area ~= area then
          if trip.status ~= 'moving' or trip.target ~= area then trip:to(area) end
          if reflexes(me, TRAVEL_SIGHT) then return end
          if trip:tick() == 'failed' then trip:to(area) end
          return
        end
        if m:elapsed() > 120000 then
          set_flag('corpse_area', nil)
          set_flag('corpse_exits', nil)
          return 'decide', 'corpse not found'
        end
        explorer = explorer or explore.new(area)
        if reflexes(me, CLEAR_SIGHT) then return end
        explorer:tick(me, bot.explore_deadline)
        return
      end
      trip:release_plan(true)
      if world.distance(me, corpse) > 3 then
        if reflexes(me, TRAVEL_SIGHT) then return end
        local walk = m.data.corpse_mover
        local status = walk:follow(corpse.x, corpse.y)
        if status == 'arrived' then
          return 'save_exit', 'could not reach the corpse: route ended beyond pickup reach'
        elseif status == 'failed' then
          return 'save_exit', 'could not reach the corpse: ' .. tostring(walk.reason)
        end
      else
        local id, area = corpse.id, me.area
        m.data.corpse_request = action.new {
          name = 'pick up the corpse',
          send = function()
            local intent = require('lib.intent') -- the record's label only
            intent.purpose, intent.step = 'corpse:pickup', nil
            return act.interact(corpse)
          end,
          done = function()
            local current = game.me()
            if current.area ~= area or not current.alive then return false end
            for _, unit in ipairs(game.units('player')) do if unit.id == id then return false end end
            return true
          end,
          broken = function()
            local current = game.me()
            if current.area ~= area then return 'left the corpse area' end
            if not current.alive then return 'died before recovering the corpse' end
          end,
          busy = function() return action.interacting(0, id) end,
          limit = math.ceil(world.distance(me, corpse) / WAYPOINT.walk * 25) + 10,
        }
        local status, why = m.data.corpse_request:tick()
        if status == 'failed' then return 'save_exit', 'could not pick up the corpse (' .. tostring(why) .. ')' end
      end
    end,
}
end
