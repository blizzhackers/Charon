-- The `rogue_shop` state.
--
-- Ported from game/act1.lua (lines 4364-4469) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
  -- Charsi's stock, for her Rogue: the best thing she may wear that betters
  -- what she has, bought with gold beyond a restock. Worn on the next asking.
return {
    enter = function(m)
      m.data.talker, m.data.trade_at, m.data.rogue_bought = services.new(), nil, nil
      m.data.rogue_purchase_count, m.data.rogue_pending, m.data.rogue_refused = 0, {}, {}
    end,
    tick = function(m)
      if m.data.panel_close then return RAVEN.close(m) end
      local me = game.me()
      local with = town.mercenary()
      -- Her bow, her armour and her helm at the one counter: each thing
      -- bought is waited for, noted as what the Rogue will have in that
      -- slot, and the stock gone through again, until nothing betters what
      -- she has or the gold above a restock is gone. They are handed over
      -- afterwards from the current pack, after the player's gear. Leaving after each
      -- to hand it over and talking to the smith again a moment later got
      -- no menu, the talk's key for skipping a speech opened the pause menu
      -- instead, and the run sat there (2026-11-15, twice).
      local bought = m.data.rogue_bought
      if bought then
        local status, why = bought.action:tick()
        if status == 'pending' then return end
        m.data.rogue_bought = nil
        if status == 'failed' then
          m.data.rogue_refused[bought.id] = true
          m.data.rogue_shopped = true
          return RAVEN.close(m, 'decide', 'Rogue purchase failed (' .. tostring(why) .. ')')
        end
        m.data.rogue_purchase_count = m.data.rogue_purchase_count + 1
        m.data.rogue_pending[bought.slot] = bought.figures
      end
      if not me.in_town or not with or with.dead or m:elapsed() > 30000 then
        m.data.rogue_shopped = true
        return RAVEN.close(m, 'decide', m:elapsed() > 30000 and 'Rogue shopping deadline reached' or 'Charsi not reached')
      end
      local charsi, missed = m.data.talker:talk(me, 'Charsi', true)
      if missed then
        m.data.rogue_shopped = true
        return RAVEN.close(m, 'decide', 'Charsi did not answer (' .. missed .. ')')
      end
      if not charsi then return end
      if not game.ui('npc_shop') then
        if now() - (m.data.trade_at or 0) >= 500 then
          town.trade(charsi)
          m.data.trade_at = now()
        end
        return
      end
      -- (Within the gold above a restock, and with room in her pack for it:
      -- a Cap bought with the pack full never arrived.)
      local spare = RAVEN.liquid(me)
      local pick = RAVEN.better(with, game.items(charsi), function(item)
        return not m.data.rogue_refused[item.id] and town.price(item, charsi, 'buy') <= spare
          and gear_lib.free_cell(item.width or 2, item.height or 3) ~= nil
      end, true, m.data.rogue_pending, true, function(item) return town.price(item, charsi, 'buy') end)
      if pick then
        local price = town.price(pick.item, charsi, 'buy')
        print(string.format('rogue: buying %s for her (%s%s; %d gold of %d to spare)', tostring(pick.item.name), tostring(pick.gain),
          pick.slot ~= 4 and string.format(', %.0f effective life', pick.ehp) or '', price, spare))
        local had = {}
        for _, item in ipairs(game.items()) do had[item.id] = true end
        local purchase = { id = pick.item.id, code = pick.item.code, class_id = pick.item.class_id, slot = pick.slot,
          figures = pick.figures,
          balance = me.gold + (me.stash_gold or 0) - price }
        purchase.action = action.new {
          name = 'buy Rogue equipment',
          send = function() town.buy(charsi, pick.item) end,
          done = function()
            purchase.arrived = nil
            -- shortcut: no receipt GUID; serialized code/class plus debit until concurrent arrivals need distinction.
            for _, item in ipairs(game.items()) do
              if item.location == 'container' and item.page == 0 and not had[item.id]
                and item.code == purchase.code and item.class_id == purchase.class_id
                and (not purchase.received or item.id == purchase.received) then
                purchase.received, purchase.arrived = item.id, item
                break
              end
            end
            local current = game.me()
            return purchase.arrived ~= nil and current.gold + (current.stash_gold or 0) <= purchase.balance
          end,
          busy = function() return purchase.received ~= nil end,
          limit = 20 + 10, -- gold's vitals sync cycle plus action's delivery allowance
          seen = function()
            local current = game.me()
            return string.format('item=%s code=%s class=%s gold=%d/%d', tostring(purchase.received),
              tostring(purchase.code), tostring(purchase.class_id), current.gold + (current.stash_gold or 0), purchase.balance)
          end,
        }
        m.data.rogue_bought = purchase
        purchase.action:tick()
        return
      end
      -- A thing is only bought with room for it in her pack, and what was
      -- bought takes that room until it is handed over: so with something
      -- bought and a slot still empty she comes back once it is on the
      -- Rogue (the maintainer, 2026-11-15: "before buying items we should
      -- probably make sure we have pack space for them"). Not at once:
      -- spoken to again in the moment her shop closed, the smith gave no
      -- menu. A visit that buys nothing is the last of the game.
      if m.data.rogue_purchase_count > 0 then
        m.data.rogue_shop_after = now() + RAVEN.again_ms
        return RAVEN.close(m, 'decide', string.format('%d bought at Charsi for the Rogue', m.data.rogue_purchase_count))
      end
      m.data.rogue_shopped = true
      return RAVEN.close(m, 'decide', 'nothing at Charsi the Rogue would do better with')
    end,
}
end
