-- The `dead` state.
--
-- Ported from game/act1.lua (lines 5480-5507) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
  -- Death: ESC brings us back to life in town; the corpse stays where we fell.
  -- Instead of a naked walk back, save and exit: in single player the corpse
  -- waits in town when the character re-enters (lib campaign re-enters).
return {
    enter = function(m)
      players(m, 1)
      local me = game.me()
      set_flag('corpse_area', me.area)
      set_flag('deaths', (flag('deaths') or 0) + 1)
      print(string.format('died in %s at level %d', game.level_name(me.area), me.level))
    end,
    tick = function(m)
      local me = game.me()
      -- A death is a new game, and her corpse the first thing in it: nothing
      -- is done in this one (the maintainer, 2026-11-15: "if she dies, she
      -- should always start a new game and get her corpse", "without
      -- question, every time"; "don't even bother restocking in the same
      -- game after death, death = new game"). Back in town she had sold and
      -- restocked with nothing on, left the game, restocked again in the
      -- next and then looked for her corpse from Akara's tent, out of sight
      -- of where it lay.
      if me.alive then return 'save_exit', 'died: a new game, and her corpse first' end
      if me.mode == 17 and m:elapsed() > 1500 and now() - (m.data.esc or 0) > 2000 then
        act.key(27)
        m.data.esc = now()
      end
    end,
}
end
