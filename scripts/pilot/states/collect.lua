-- The `collect` state.
--
-- Ported from game/act1.lua (lines 5509-5524) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
  -- Save and exit: the next game starts in town (lib campaign re-enters), with
  -- waypoints kept. Used to bring a corpse to town and as the fastest retreat.
  -- Pick up everything worth having nearby, then go on to bot.data.after.
  -- Leaves early when monsters close in (no mana to fight them) or after 30 s.
return {
    enter = function(m) players(m, 1) end,
    tick = function(m)
      local me = game.me()
      local done = not gather:nearby(me) or m:elapsed() > 30000
      if done or #combat:hostiles(me, 5) > 0 then
        return m.data.after or 'decide', (m.data.after_why or 'done') ..
          (done and '' or ', monsters closing in')
      end
      gather:tick(me)
    end,
}
end
