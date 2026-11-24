-- Mana before the scroll in the opening: a probe of the maintainer's rule "a way home before
-- potions", which it breaks on purpose (build field `den_mana`, variant `manafirst` in lib/builds;
-- never part of a candidate). Before the Den's reward is credited, a town visit that is short of
-- four usable mana doses and whose gold cannot pay for a town portal scroll and the doses it is
-- short asks for no scroll, so the gold goes to mana potions. Swapped in by reference when the
-- pilot is made (game/pilot.lua), in place of the ported `new_visit` of pilot/adapter.lua, which
-- it calls first and unchanged.
--
--   local mana = require('pilot.manafirst').new(deps)
--   P.new_visit, P.visit = mana.new_visit, mana.wrap(P.visit)
--
-- What it probes (2026-11-23): lib/services buys a town portal scroll ahead of every potion (its
-- `buy_scroll`), so at the first visit with about 150 gold she left with the scroll and no mana
-- potion, and struck the eight-player Den with her staff (144 s a run). What the scroll costs her
-- in the opening is the question; what going without it costs (no way home from the Den) is
-- reported beside it (work/yarb/council/e-min-sol-1.md section 3, "Mana first").
--
-- The rule, with deficit = max(0, DOSES - usable mana doses held):
--   no scroll  when the Den's reward is not credited, deficit > 0 and her funds are under the
--              scroll's price plus deficit x the mana potion's price;
--   otherwise  the incumbent's basket.
-- The visit's wanted counts are the incumbent's (pilot/rules.lua POTIONS or DEEP_POTIONS, copied
-- by new_visit); only `tsc` changes, and only as the shop reads it: the field is taken out of the
-- table and answered by its metatable. At the visit's buy boundary (lib/services step `buy`: after
-- the sales, ahead of the first purchase) the answer is decided once and kept for the rest of that
-- visit; before it (lib/services `short`, whether Akara is needed; honestmin's means, in the field)
-- the rule is asked of the moment. A new visit decides afresh: nothing is carried from the last.
-- The purchase order in lib/services is untouched.
--
-- Plain Lua over explicit inputs (scripts/pilot/DESIGN.md section 10). `deps`:
--   new_visit()       the incumbent's new_visit
--   credited()        whether the Den's reward is credited (the quest record completed)
--   funds(visit)      the gold the shop spends now (visit:funds(game.me()): carried and stash, as
--                     the vendor last answered)
--   doses()           usable mana doses held (lib/supplies mana: mana and rejuvenation potions)
--   scroll_gold, mana_gold   SCROLL_GOLD, MANA_POTION_GOLD (pilot/rules.lua)
--   log(line)
local manafirst = {}

manafirst.DOSES = 4 -- the registered target: four usable mana doses

function manafirst.new(deps)
  -- The count of scrolls the rule leaves the visit, and the terms it was judged on.
  local function judge(visit, count)
    if deps.credited() then return count, 'credited' end
    local held = deps.doses()
    local deficit = math.max(0, manafirst.DOSES - held)
    local funds = deps.funds(visit)
    local need = deps.scroll_gold + deficit * deps.mana_gold
    if deficit > 0 and funds < need then
      return 0, string.format('%d gold, %d mana doses held: a scroll and %d mana potions are %d', funds, held, deficit, need)
    end
    return count, string.format('%d gold, %d mana doses held (deficit %d, %d needed)', funds, held, deficit, need)
  end

  local function wrap(visit)
    local wanted = visit and visit.wanted
    local count = wanted and rawget(wanted, 'tsc')
    if not count or count <= 0 then return visit end
    wanted.tsc = nil
    local decided
    setmetatable(wanted, { __index = function(_, key)
      if key ~= 'tsc' then return nil end
      if decided then return decided end
      local n, why = judge(visit, count)
      if visit.step == 'buy' then
        decided = n
        deps.log(string.format('manafirst: at the counter, %s: %d (%s)', n < count and 'no scroll' or 'the scroll', n, why))
      end
      return n
    end })
    return visit
  end

  return { wrap = wrap, judge = judge, new_visit = function() return wrap(deps.new_visit()) end }
end

return manafirst
