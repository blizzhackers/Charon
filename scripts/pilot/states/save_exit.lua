-- The `save_exit` state.
--
-- Ported from game/act1.lua (lines 5526-5557) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
return {
    enter = function(m, from)
      players(m, 1)
      m.data.boss_supply_stage = nil
      if from == 'corpse' or from == 'dead' then set_flag('corpse_exits', (flag('corpse_exits') or 0) + 1) end
      print('save and exit (' .. tostring(from) .. ')')
      action.report() -- what every kind of request came to this game (lib/action)
      m.data.exit_close, m.data.exit_request = nil, nil
      if game.ui('escape_menu') then
        m.data.exit_close = action.new {
          name = 'close the escape menu',
          send = function() act.key(27) end,
          done = function() return not game.ui('escape_menu') end,
        }
        m.data.exit_close:tick()
      end
    end,
    tick = function(m)
      if m.data.exit_close then
        local status, why = m.data.exit_close:tick()
        if status == 'pending' then return end
        if status == 'failed' then return 'failed', 'could not close the escape menu (' .. tostring(why) .. ')' end
      end
      m.data.exit_request = m.data.exit_request or action.new {
        name = 'save and exit',
        send = function() act.leave_game() end, -- false means a leave is already under way
        done = function() return false end, -- only on_game_end proves the world was left
      }
      local status, why = m.data.exit_request:tick()
      if status == 'failed' then return 'failed', 'could not leave the game (' .. tostring(why) .. ')' end
    end,
}
end
