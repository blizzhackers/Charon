-- The `hire` state.
--
-- Ported from game/act1.lua (lines 3396-3445) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
  -- Hire the best affordable Rogue from Kashya (highest level, then life).
return {
    enter = function(m)
      m.data.talker, m.data.hire_request = services.new(), nil
    end,
    tick = function(m)
      if m.data.panel_close then return RAVEN.close(m) end
      local me = game.me()
      if m.data.hire_request then
        local status, why = m.data.hire_request:tick()
        if status == 'pending' then return end
        m.data.hire_tried = true
        if status == 'done' and m.data.hire_cold then set_flag('raven_hires', nil) end
        -- The hire leaves client UI state (the hire list) that has no safe
        -- teardown: a new game resets it, and the Rogue comes along.
        return 'save_exit', status == 'done' and 'hired a Rogue; new game to reset the hire list'
          or 'Rogue hire failed (' .. tostring(why) .. '); new game to reset the hire list'
      end
      if m:elapsed() > 45000 then
        m.data.hire_tried = true
        return RAVEN.close(m, 'decide', 'could not hire a Rogue')
      end
      local kashya = m.data.talker:talk(me, 'Kashya')
      if not kashya then return end
      -- Opening her menu asks the server for the offers; they arrive shortly.
      local offers = town.hire_offers() or {}
      local gold = RAVEN.liquid(me) -- (never below what a restock costs, for any hireling)
      local best
      for _, offer in ipairs(offers) do
        -- (In place of a Rogue who shoots fire, only one who shoots cold.)
        if offer.cost <= gold and (not m.data.hire_cold or RAVEN.cold(offer))
          and (not best or offer.level > best.level
          or (offer.level == best.level and offer.life > best.life)) then
          best = offer
        end
      end
      if not best then
        if #offers > 0 or m:elapsed() > 20000 then
          m.data.hire_tried = true
          if m.data.hire_cold then set_flag('raven_hires', (flag('raven_hires') or 0) + 1) end
          return RAVEN.close(m, 'decide', #offers > 0 and 'no affordable Rogue' or 'no Rogues on offer')
        end
        return
      end
      print(string.format('hiring %s: level %d, life %d, %d gold', best.name, best.level, best.life, best.cost))
      m.data.hire_request = RAVEN.recruit(kashya, best)
      m.data.hire_request:tick()
    end,
}
end
