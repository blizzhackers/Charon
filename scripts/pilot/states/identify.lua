-- The `identify` state.
--
-- Ported from game/act1.lua (lines 3920-3952) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
  -- Scrolls of identify read on what she found: one request, then the wait
  -- to see the item known.
return {
    enter = function(m)
      m.data.read_at, m.data.read_item, m.data.read_since = 0, nil, nil
    end,
    tick = function(m)
      local me = game.me()
      -- (Her tome while it holds a reading, a loose scroll otherwise.)
      local scroll
      for _, item in ipairs(game.items()) do
        if item.location == 'container' and item.page == 0 then
          if item.code == 'ibk' and (item.quantity or 0) > 0 then scroll = item; break end
          if item.code == 'isc' then scroll = scroll or item end
        end
      end
      local target = unread(me)[1]
      if not scroll or not target or me.cursor_item then return 'decide', 'nothing more to read' end
      if m.data.read_item ~= target.id then m.data.read_item, m.data.read_since = target.id, now() end
      if now() - m.data.read_since > READ.ms then
        m.data.read_failed = m.data.read_failed or {}
        m.data.read_failed[target.id] = true
        print('identify: ' .. tostring(target.name) .. ' would not be read')
        return
      end
      if act.ready() and now() - m.data.read_at >= READ.step_ms then
        print('identify: reading ' .. tostring(target.name))
        act.identify(target, scroll)
        m.data.read_at = now()
      end
    end,
}
end
