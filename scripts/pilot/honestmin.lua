-- Honest means, the smallest form (build field `honest_min`, variant `honestmin` in lib/builds):
-- the old script's own arithmetic for what she can afford, with its two errors taken out and
-- nothing else changed. Swapped in by reference when the pilot is made (game/pilot.lua), in
-- place of the ported `pack_value` and `means` of pilot/hooks.lua, which stay for the baseline.
--
--   local honest = require('pilot.honestmin').new(deps)
--   P.pack_value, P.means = honest.pack_value, honest.means
--
-- The two errors (2026-11-23):
--   1. The pack was valued for her means by lib/loot's sell_value, which prices a partial stack
--      as a full one (the maintainer's rule for what to pick up): five keys that fetch 110 gold
--      counted as 264. Here each item counted is valued at the game's own quote for it as it is
--      (`town.sell_value`). What she picks up, what the shop sells and the full-pack trip keep
--      the old valuation: `pack_value` still returns it, for every other caller.
--   2. The town portal scroll the shop buys before any potion was taken off her means only once
--      the Den was done, so before the Den she was counted 100 gold richer. Here it is taken off
--      whenever the shop would buy one first (see `scroll_first` below).
--
-- Plain Lua over explicit inputs (scripts/pilot/DESIGN.md section 10): nothing here runs in the
-- pilot's shared table. `deps`:
--   items()            the client's items (game.items)
--   sellable(item)     loot_lib.sellable
--   wearable()         the incumbent's exclusion as it stands at the call (cash.wearable, or nil)
--   quote(item)        loot_lib.sell_value: the old valuation, full-stack scaled
--   honest(item)       town.sell_value: the game's quote at the item's own quantity
--   cash               the incumbent's pack cache (hooks.lua `cash`), refreshed here as there
--   check_ms           its refresh period (CASH.check_ms)
--   now()              game time
--   mana(), gold(me)   stock.mana, stock.gold
--   portal_scrolls()   services.portal_scrolls
--   wanted_tsc()       how many town portal scrolls the current visit stocks up to (visit.wanted.tsc)
--   scroll_gold, mana_gold   SCROLL_GOLD, MANA_POTION_GOLD
--   log(line)          optional: where a fallback is reported
--   incumbent(me)      optional: the incumbent's means, for the log line where the figures part
local honestmin = {}

function honestmin.new(deps)
  local cash = deps.cash
  -- What the honest figure was at the incumbent's last refresh: one memo, keyed by that
  -- refresh's stamp, so that the two figures are always of the same moment and change at
  -- the same frames (a fresher figure alone would part the arms where the arithmetic does not).
  local memo = { at = nil, value = 0 }
  -- The extra native quotes asked, and the refreshes that fell back to the incumbent's figure.
  local counts = { quotes = 0, fallbacks = 0 }
  local log = deps.log or function() end

  -- The ported walk (hooks.lua pack_value), item for item and call for call, with the honest
  -- sum kept beside the old one. Returns the old figure, as the ported function does.
  local function pack_value()
    local t = deps.now()
    if t - cash.at >= deps.check_ms or t < cash.at then
      cash.at, cash.value = t, 0
      local honest, failed = 0, nil
      for _, item in ipairs(deps.items()) do
        local wearable = deps.wearable()
        if item.location == 'container' and item.page == 0 and deps.sellable(item)
          and not (wearable and wearable(item)) then
          cash.value = cash.value + (deps.quote(item) or 0)
          if not failed then
            counts.quotes = counts.quotes + 1
            local ok, value = pcall(deps.honest, item)
            if ok and value ~= nil then honest = honest + value
            else failed = string.format('item %s (%s): %s', tostring(item.id), tostring(item.code), ok and 'no quote' or tostring(value)) end
          end
        end
      end
      -- A refresh whose extra quote failed publishes the incumbent's figure for the means as well,
      -- never a partial sum (work/yarb/council/e-min-sol-1.md section 2.1).
      if failed then
        counts.fallbacks = counts.fallbacks + 1
        log(string.format('honestmin: quote failed on %s; the means take the incumbent figure %d this refresh (fallback %d)',
          failed, cash.value, counts.fallbacks))
        honest = cash.value
      end
      memo.at, memo.value = cash.at, honest
    end
    -- (Nothing else refreshes `cash` once this function stands in for the ported one, so the
    -- memo is always of the cache's own stamp: before the first refresh both are nothing.)
    return cash.value
  end

  -- Whether the next town visit buys a town portal scroll before any potion. lib/services,
  -- services:tick, `buy_scroll` (called ahead of every potion): it buys when
  --   scrolls('tsc') < wanted.tsc
  -- where scrolls('tsc') counts loose scrolls of town portal on the pack's page and nothing
  -- else (a tome of town portal is not counted, so one carried in a tome does not stop the
  -- purchase; a scroll held back for the Den's marker portal is counted, so it does), and
  -- wanted.tsc is POTIONS.tsc or DEEP_POTIONS.tsc (pilot/rules.lua: 1 in both), copied into
  -- each visit by new_visit (pilot/adapter.lua). The Den does not enter it: before the Den
  -- as after it, and while the marker portal stands (its scroll has been read), she holds
  -- none and the shop buys one. The purchase's other conditions are the counter's at the
  -- time (a free cell after the sales, a refusal earlier in that visit, a price above her
  -- gold) and are not reckoned here, as the incumbent does not reckon them after the Den.
  local function scroll_first()
    return deps.portal_scrolls() < (deps.wanted_tsc() or 0)
  end

  -- Mana doses within her means: in hand, within her gold, and within what her pack sells
  -- for as it is, once the scroll that comes before any potion is paid for.
  -- For the screen's exposure count, and nothing else (it decides nothing): where the figure parts
  -- from the incumbent's, and where it agrees again, one line each time (deps.incumbent, optional).
  local shown
  local function means(me)
    pack_value()
    local scroll = scroll_first() and deps.scroll_gold or 0
    local value = deps.mana() + math.max(0, math.floor((deps.gold(me) + memo.value - scroll) / deps.mana_gold))
    if deps.incumbent then
      local old = deps.incumbent(me)
      local pair = value ~= old and (value .. '/' .. old) or nil
      if pair ~= shown then
        shown = pair
        log(pair and string.format("honestmin: means %d against the incumbent's %d", value, old) or 'honestmin: means agree again')
      end
    end
    return value
  end

  return { pack_value = pack_value, means = means, scroll_first = scroll_first, counts = counts,
    honest_value = function() pack_value(); return memo.value end }
end

return honestmin
