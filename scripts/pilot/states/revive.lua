-- The `revive` state.
--
-- Ported from game/act1.lua (lines 4470-4496) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
  -- Kashya brings a dead Rogue back, for gold.
return {
    enter = function(m) m.data.talker, m.data.revive_request = services.new(), nil end,
    tick = function(m)
      if m.data.panel_close then return RAVEN.close(m) end
      local me = game.me()
      if m.data.revive_request then
        local status, why = m.data.revive_request:tick()
        if status == 'pending' then return end
        m.data.revive_tried = true
        return RAVEN.close(m, 'decide', status == 'done' and 'the Rogue is back' or 'Kashya did not bring the Rogue back (' .. tostring(why) .. ')')
      end
      if not town.dead_mercenary() then
        m.data.revive_tried = true
        return RAVEN.close(m, 'decide', 'no dead Rogue to bring back')
      end
      if not me.in_town or m:elapsed() > 30000 then
        m.data.revive_tried = true
        return RAVEN.close(m, 'decide', 'Kashya not reached')
      end
      local kashya = m.data.talker:talk(me, 'Kashya')
      if not kashya then return end
      m.data.revive_request = RAVEN.recruit(kashya)
      m.data.revive_request:tick()
    end,
}
end
