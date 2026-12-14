-- The `gear` state.
--
-- Ported from game/act1.lua (lines 3953-4208) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
  -- One change of gear: the item onto the cursor, into its slot, and what
  -- came off into the pack. Each step is a request; the next waits to see it done.
return {
    exit = function(_, to) if to ~= 'decide' then trip:discard_leg_resume() end end,
    enter = function(m)
      m.data.gear_step = 'lift'
      m.data.gear_lift, m.data.gear_equip, m.data.gear_stow = nil, nil, nil
      m.data.gear_owned, m.data.gear_recovery, m.data.gear_displaced = nil, nil, nil
      m.data.gear_lineage = nil
      m.data.gear_refused, m.data.gear_equipped = nil, nil
      m.data.gear_held_why = nil
    end,
    tick = function(m)
      local me = game.me()
      GEAR.check(me, m)
      local change = m.data.gear_change
      if stock.cursor_owned and stock.cursor_owned(me) then
        -- A conflict only once a gear request is out: a change merely planned waits for
        -- the cursor (decide starts no gear while consumables hold it). A healing potion
        -- from the pack took the cursor in the tick after a change was planned (seed 2025).
        if m.data.gear_owned or m.data.gear_lift or m.data.gear_equip or m.data.gear_stow then
          error('gear: cursor ownership conflicts with consumables; both requests retained')
        end
        m.data.gear_change = nil
        return 'decide', 'consumables retain their cursor request'
      end
      local function held()
        for _, item in ipairs(game.items()) do if item.location == 'cursor' then return item end end
      end
      local function owned(id, owner)
        for _, item in ipairs(game.items(owner)) do if item.id == id then return item end end
      end
      -- A sent request has no negative receipt: timeout cannot authorize cursor rollback.
      -- Stop with ownership intact; a late exact effect can settle if execution resumes.
      local function settle(request, kind)
        if request.state == 'failed' and request.spec.done() then
          print('gear: late ' .. kind .. ' effect confirmed after ' .. tostring(request.why))
          return 'done'
        end
        local status, why = request:tick()
        if status == 'failed' and request.sends > 0 then
          GEAR.record(m, kind, m.data.gear_request_item or { id = m.data.gear_owned },
            m.data.gear_return_x, m.data.gear_return_y, why)
          error('gear: unresolved ' .. kind .. ' (' .. tostring(why) .. '); cursor ownership retained')
        end
        return status, why
      end
      local function over(why, failed)
        if failed and change then
          m.data.gear_failed = m.data.gear_failed or {}
          m.data.gear_failed[change.item.id] = true
        end
        outfit_seen.key = nil
        GEAR.clear()
        m.data.gear_change, m.data.gear_owned, m.data.gear_recovery = nil, nil, nil
        m.data.gear_lineage = nil
        if me.in_town and not failed then
          m.data.town_done = nil
          visit = new_visit()
        end
        return 'decide', why
      end
      if m.data.gear_stow then
        local status, why = settle(m.data.gear_stow, 'placement')
        if status == 'pending' then return end
        if status == 'failed' then error('gear: cursor placement refused (' .. tostring(why) .. '); ownership retained') end
        m.data.gear_stow, m.data.gear_owned = nil, nil
      end
      local item = held()
      if not change then
        if not item and not m.data.gear_owned then GEAR.clear(); return 'decide' end
        if not item then error('gear: owned cursor item is not accounted for') end
        m.data.gear_owned = m.data.gear_owned or item.id
      else
        if m.data.gear_step == 'lift' then
          if m.data.gear_lift then
            local status, why = settle(m.data.gear_lift, 'lift')
            if status == 'pending' then return end
            if status == 'failed' then return over('item lift refused (' .. tostring(why) .. ')', true) end
            m.data.gear_step = 'wear'
            return
          end
          if item and item.id ~= change.item.id then error('gear: unrelated cursor item; change retained') end
          if m:elapsed() > GEAR.ms and not item then return over('the change of gear did not go through', true) end
          if not me.in_town and not item and not act.ready() then return end
          -- The server takes gear from the cursor to her only while she stands in the
          -- player's room or a neighbouring one, and ignores it otherwise without an
          -- answer (town.mercenary().near); nor while anything else the client can see
          -- would make it ignore the request (town.mercenary().blocked: either of them
          -- dying, or the server having taken her out of the world,
          -- framework/script_town.cpp): nothing is lifted until she can take it.
          if change.hireling and not item then
            local merc = town.mercenary()
            if not (merc and merc.near and not merc.dead and not merc.blocked) then
              if merc and merc.blocked and m.data.gear_held_why ~= merc.blocked then
                m.data.gear_held_why = merc.blocked
                print('gear: the Rogue cannot take ' .. tostring(change.item.name) .. ' now (' .. merc.blocked .. '); nothing is lifted')
              end
              return
            end
          end
          m.data.gear_owned = change.item.id
          m.data.gear_recovery = { id = change.item.id, page = change.item.page,
            x = change.item.grid_x, y = change.item.grid_y }
          m.data.gear_lift = action.new {
            name = 'lift equipment',
            ready = function()
              if held() then return false, 'the cursor is occupied' end
              local source = owned(change.item.id)
              return source and source.location == 'container' and source.page == 0,
                'the intended item is not in the player inventory'
            end,
            send = function()
              GEAR.record(m, 'lift', change.item)
              return act.pick_item(change.item)
            end,
            done = function() local cursor = held(); return cursor and cursor.id == change.item.id end,
          }
          m.data.gear_lift:tick()
          return
        end
        if m.data.gear_step == 'wear' then
          if not m.data.gear_equip then
            if m:elapsed() > GEAR.ms then
              m.data.gear_refused, m.data.gear_step = true, 'stow'
            else
              local displaced = {}
              if change.hireling then
                local worn = RAVEN.worn(change.hireling)
                local old = change.slot == 4 and (worn[4] or worn[5]) or worn[change.slot]
                if old then displaced[old.id] = true end
              else
                -- The gear plan's removes come from the native equip action, not both hands.
                for _, old in ipairs(change.removes or {}) do displaced[old.id] = true end
              end
              m.data.gear_displaced = displaced
              m.data.gear_equip = action.new {
                name = change.hireling and 'equip the Rogue' or 'equip the player',
                ready = function()
                  local cursor = held()
                  if not (cursor and cursor.id == change.item.id) then return false, 'the intended item is not on the cursor' end
                  if change.hireling then
                    local merc = town.mercenary()
                    if not (merc and merc.near and not merc.dead) then return false, 'the Rogue is not beside her' end
                    if merc.blocked then return false, 'the server would ignore it: ' .. merc.blocked end
                  end
                  return true
                end,
                send = function()
                  if change.hireling then m.data.gear_lineage = GEAR.merc_before(change) end
                  GEAR.record(m, 'equip', change.item)
                  if change.hireling then return town.mercenary_equip() end
                  return act.equip(change.slot)
                end,
                done = function()
                  if change.hireling then return GEAR.merc_done(m, change) end
                  local worn, cursor = owned(change.item.id, change.hireling), held()
                  if not (worn and worn.location == 'equipped' and worn.body_location == change.slot)
                    or cursor and (cursor.id == change.item.id or not displaced[cursor.id]) then return false end
                  -- New-slot and old-item packets can arrive separately; account for every displaced ID.
                  for id in pairs(displaced) do
                    local old = owned(id)
                    if not old or not (old.location == 'cursor' or old.location == 'container' and old.page == 0) then return false end
                  end
                  return true
                end,
                seen = function()
                  local worn, cursor = owned(change.item.id, change.hireling), held()
                  -- What the client now says of the same click, and what it would say
                  -- without her requirements (an equip went unanswered once in 218).
                  local now_action, any_action
                  if cursor and not change.hireling then
                    local ok_now, a1 = pcall(act.equip_action, cursor, change.slot)
                    local ok_any, a2 = pcall(act.equip_action, cursor, change.slot, true)
                    now_action, any_action = ok_now and a1 or 'error', ok_any and a2 or 'error'
                  end
                  local live = game.me()
                  local rogue = ''
                  if change.hireling then
                    local merc = town.mercenary()
                    rogue = merc and string.format(' rogue=[near=%s dead=%s gone=%s mode=%s life=%s%% blocked=%s]', tostring(merc.near),
                      tostring(merc.dead), tostring(merc.gone), tostring(merc.mode), tostring(merc.life_percent), tostring(merc.blocked))
                      or ' rogue=none'
                  end
                  return string.format('item=%s owner=%s slot=%s/%s cursor=%s action=%s/%s str=%s dex=%s mode=%s%s',
                    tostring(change.item.id), tostring(change.hireling and change.hireling.id or me.id),
                    tostring(worn and worn.body_location), tostring(change.slot), tostring(cursor and cursor.id),
                    tostring(now_action), tostring(any_action), tostring(live and live.strength), tostring(live and live.dexterity),
                    tostring(live and live.mode), rogue)
                end,
              }
            end
          end
          if m.data.gear_equip then
            -- The server refuses an equip without a word when her interaction
            -- record (stash, NPC, waypoint) names a unit that is gone
            -- (CheckItemMovePermission, 0x535610, from SCMD_0x1D 0x54AF50), and
            -- it answers one client's requests in order. So with the item still
            -- on her cursor and not worn, the placement back into the pack that
            -- follows proves the equip was refused, not pending: had it applied
            -- late, that placement would not be answered as one. Once in 218
            -- equips; it had ended the run.
            -- The same holds for a hand-over to the Rogue (request 0x61, SCMD_0x61_MercEquipItem
            -- 0x54D430, ignored without an answer under the conditions town.mercenary().blocked
            -- reads): a late success would have swapped clones of both items (0x54CED0), so the
            -- item's own id would be gone from the cursor and from her; with that id still on the
            -- cursor and not on her, the answered placement proves the hand-over was ignored.
            -- Once in 212 hand-overs (seed 115483, game 6); it had ended the run.
            local request = m.data.gear_equip
            if request.state ~= 'failed' then
              local status, why = request:tick()
              if status == 'failed' and request.sends > 0 then
                local cursor = held()
                local worn = owned(change.item.id, change.hireling)
                local on = worn and (change.hireling or worn.location == 'equipped')
                if cursor and cursor.id == change.item.id and not on then
                  print('gear: equip of ' .. tostring(change.item.name) .. ' went unanswered (' .. tostring(why)
                    .. '); it is still on the cursor, so it goes back to the pack')
                  m.data.gear_refused, m.data.gear_step = true, 'stow'
                  m.data.gear_equip = nil
                  return
                end
              end
              if status == 'pending' then return end
            end
            local status = settle(request, 'equip')
            if status == 'pending' then return end
            if status == 'done' then m.data.gear_equipped = true else m.data.gear_refused = true end
            m.data.gear_step = 'stow'
          end
        end
        item = held()
        if item then
          local ours = m.data.gear_refused and item.id == change.item.id
            or m.data.gear_equipped and (m.data.gear_displaced or {})[item.id]
          if not ours then error('gear: unrelated cursor item after equip; ownership retained') end
          m.data.gear_owned = item.id
        elseif m.data.gear_equipped then
          if not change.hireling then
            m.data.gear_off = m.data.gear_off or {}
            for _, old in ipairs(change.removes or {}) do m.data.gear_off[old.id] = true end
          end
          return over((change.hireling and 'her Rogue is wearing ' or 'wearing ') .. tostring(change.item.name))
        elseif m.data.gear_refused and not m.data.gear_owned then
          return over(tostring(change.item.name) .. ' would not go on', true)
        else
          error('gear: intended equipment is not accounted for; ownership retained')
        end
      end
      if item.id ~= m.data.gear_owned then error('gear: cursor ownership changed before placement') end
      local recovery = m.data.gear_refused and m.data.gear_recovery
      local x, y
      if recovery and recovery.id == item.id and recovery.page == 0 then x, y = recovery.x, recovery.y end
      if x == nil then x, y = gear_lib.free_cell(item.width or 1, item.height or 1) end
      if x == nil or y == nil then
        m.data.stow_failed = true
        error('gear: no inventory cell for owned cursor item ' .. tostring(item.id))
      end
      local id = item.id
      m.data.gear_return_x, m.data.gear_return_y = x, y
      m.data.gear_stow = action.new {
        name = 'stow equipment',
        ready = function() local cursor = held(); return cursor and cursor.id == id, 'cursor ownership changed' end,
        send = function()
          GEAR.record(m, 'placement', item, x, y)
          return act.place_item(item, 'inventory', x, y)
        end,
        done = function()
          local placed = owned(id)
          return placed and placed.location == 'container' and placed.page == 0 and placed.grid_x == x and placed.grid_y == y
        end,
        seen = function()
          local placed = owned(id)
          return string.format('item=%s location=%s page=%s cell=%s,%s wanted=%s,%s', tostring(id),
            tostring(placed and placed.location), tostring(placed and placed.page), tostring(placed and placed.grid_x),
            tostring(placed and placed.grid_y), tostring(x), tostring(y))
        end,
      }
      m.data.gear_stow:tick()
    end,
}
end
