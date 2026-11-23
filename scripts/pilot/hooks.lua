-- The incumbent's gear and money hooks on lib/services and lib/loot (what a town visit
-- buys and sells, what is picked up), and the gear evaluation decide asks before it would
-- leave the slice.
--
-- Ported from game/act1.lua (lines 1094-1317, 1537-1856, 5667-5691) as it stood on 2026-11-23, without change of
-- behaviour (scripts/pilot/ADAPTER.md). The code runs with the pilot's state
-- table as its environment (pilot/state.lua): a name that was a chunk-level local
-- of act1 is a field of that table, shared by every pilot module.
return function(P)
setfenv(1, P)
-- Her Rogue's gear (the maintainer, 2026-11-15: "once we do that we need to
-- attempt to gear her up. Consider shopping for a bow at least, and other
-- gear"). What she wears, by body location:
function RAVEN.worn(with)
  local worn = {}
  for _, item in ipairs(game.items({ type_id = 1, id = with.id })) do
    if item.body_location and item.body_location >= 1 then worn[item.body_location] = item end
  end
  return worn
end
-- The best thing for her among `items` (the sorceress's pack, a smith's
-- stock) that the game lets her wear and `accept` passes: nil, or what the
-- gear state carries out. A Rogue's slots are her hands (a bow takes both),
-- her body and her head; where an item goes is the client's own answer.
-- What a change of gear adds to her effective life: her life over the share
-- of a blow that gets through her resistances (the average of the four and
-- damage reduced, as the sorceress's own is reckoned), with `figures` in the
-- place of `base`. Her own figures are the unit's, as she stands.
function RAVEN.ehp_gain(with, figures, base)
  local function stat(id) return game.stat('monster', with.id, id) or 0 end
  local life = stat(7) / 256
  if life <= 0 then life = 100 end -- not told: any life will do to compare two changes by
  local resist = (stat(36) + stat(39) + stat(41) + stat(43) + stat(45)) / 5
  local function effective(l, r) return math.max(0, l) / (1 - math.max(-100, math.min(75, r)) / 100) end
  return effective(life - (base.life or 0) + (figures.life or 0), resist - (base.resist or 0) + (figures.resist or 0))
    - effective(life, resist)
end
-- The order things are got for her in (the maintainer, 2026-11-15: "she
-- should attempt to buy weapon first and then armor or helm based on
-- whatever gives the higher EHP gains, and then buy the other piece with
-- remaining funds"): the best for each slot is found, and of those the bow
-- comes first, then whichever of the body armour and the helm adds more to
-- her effective life.
function RAVEN.better(with, items, accept, quiet, pending, fill, price)
  local worn, bests = RAVEN.worn(with), {}
  RAVEN.said = RAVEN.said or {}
  for _, item in ipairs(items) do
    -- (Of what goes in one of her slots at all: a bow, a body armour, a helm.)
    local slot
    for _, body in ipairs({ 4, 3, 1 }) do
      if not slot and act.equip_action(item, body, true) ~= 0 then slot = body end
    end
    local why
    if slot and item.identified == false then why = 'not read yet'
    elseif slot and accept and not accept(item) then why = nil -- (the caller's own limit: a price)
    elseif slot and not town.mercenary_wears(item) then why = 'the game will not let her wear it'
    elseif slot and fill and ((slot == 4 and (worn[4] or worn[5]) or worn[slot]) or (pending and pending[slot])) then
      why = nil -- (the smith only fills what is empty: see RAVEN.unfilled)
    elseif slot then
      local old = slot == 4 and (worn[4] or worn[5]) or worn[slot]
      local figures = gear_lib.hireling_figures(item)
      -- (`pending`: what is already on its way to a slot, in the place of what she wears there.)
      local base = pending and pending[slot] or gear_lib.hireling_figures(old)
      local gain, line = gear_lib.hireling_compare(figures, base)
      local best = bests[slot]
      local ehp = slot ~= 4 and RAVEN.ehp_gain(with, figures, base) or 0
      -- At a counter, her armour and her helm are the pieces that add the
      -- most effective life for each gold piece asked, not the best ones on
      -- the shelf (the maintainer, 2026-11-15: "not the cheapest, but the
      -- most efficiently priced EHP gain per item"; the best on the shelf
      -- had been a 2,079-gold magic armour taken for its hit recovery).
      -- Between pieces that add none (a plain one adds defence alone), the
      -- most defence for the gold, then the cheaper.
      -- Her bow is the one that hits hardest, and of two that hit alike the
      -- cheaper ("whatever bow gives the most damage, with tie-breakers
      -- being cost").
      local worth = price and (slot == 4 and { figures.damage or 0, -price(item), 0 }
        or { ehp / math.max(1, price(item)),
          ((figures.defense or 0) - (base.defense or 0)) / math.max(1, price(item)), -price(item) }) or nil
      local over
      if worth and best and best.worth then
        over = worth[1] > best.worth[1] or (worth[1] == best.worth[1]
          and (worth[2] > best.worth[2] or (worth[2] == best.worth[2] and worth[3] > best.worth[3])))
      else
        over = not best or gear_lib.hireling_compare(figures, best.figures) > 0
      end
      if gain > 0 and over then
        bests[slot] = { item = item, slot = slot, old = old, gain = line, figures = figures, removes = {},
          hireling = { type_id = 1, id = with.id }, ehp = ehp, worth = worth }
      elseif gain <= 0 then
        why = string.format('no better than her %s', tostring(old and old.name))
      end
    end
    -- Said once for each thing she carries: why it stays in the pack.
    if why and not quiet and RAVEN.said[item.id] ~= why then
      RAVEN.said[item.id] = why
      print(string.format('rogue: %s (slot %d) is not for her: %s', tostring(item.name), slot, why))
    end
  end
  local body, head = bests[3], bests[1]
  return bests[4] or (body and head and (head.ehp > body.ehp and head or body)) or body or head
end
-- Whether a slot of hers is still empty: that, and nothing else, is what
-- the smith is for (the maintainer, 2026-11-15: "the charsi shopping is
-- just a one time deal... it's just to fill the slots once and then rest of
-- gearing should happen organically as we get loot"). Until then she went
-- through Charsi's stock every game and bought whatever bettered what the
-- Rogue wore: a second armour, a second cap, 1,785 gold for a cap with
-- faster hit recovery.
function RAVEN.unfilled(with)
  local worn = RAVEN.worn(with)
  return not ((worn[4] or worn[5]) and worn[3] and worn[1])
end
-- Whether an item, wherever it lies, may turn out better for her Rogue
-- than what the Rogue has (the maintainer, 2026-11-15: "then we'll need to
-- pick up items and equip them for ourselves AND the rogue"). As for the
-- sorceress herself: a thing already known (plain, or read) is weighed
-- where it lies, by the Rogue's own order and if the game lets her wear
-- it; a thing not yet read goes by quality against what is in its slot.
-- Her slots are a bow, a body armour and a helm. An unread bow is told by
-- its name, the game's own check wanting it read first; the English
-- client's names, then.
function RAVEN.candidate(item)
  if not build.hireling then return false end
  local with = town.mercenary()
  if not with or with.dead then return false end
  local slot
  for _, body in ipairs({ 4, 3, 1 }) do
    if not slot and act.equip_action(item, body, true) ~= 0 then slot = body end
  end
  if not slot then return false end
  local worn = RAVEN.worn(with)
  local old = slot == 4 and (worn[4] or worn[5]) or worn[slot]
  if item.identified == false then
    if slot == 4 and not tostring(item.name):find(' Bow$') then return false end
    local function rank(thing) return (thing.quality or 0) >= 5 and 2 or (thing.quality or 0) == 4 and 1 or 0 end
    return not old or rank(item) >= rank(old)
  end
  if not town.mercenary_wears(item) then return false end
  return gear_lib.hireling_compare(gear_lib.hireling_figures(item), gear_lib.hireling_figures(old)) > 0
end
-- Of what the sorceress carries and will not wear herself, in town.
function RAVEN.wear(m, me)
  if not build.hireling or me.cursor_item then return nil end
  -- (In town, or in the field with nothing near: see GEAR.swap.)
  if not me.in_town and #combat:hostiles(me, RAVEN.quiet) > 0 then return nil end
  local with = town.mercenary()
  if not with or with.dead then return nil end
  local pack = {}
  for _, item in ipairs(game.items()) do
    if item.location == 'container' and item.page == 0 and not (m.data.gear_failed and m.data.gear_failed[item.id]) then
      pack[#pack + 1] = item
    end
  end
  local best = RAVEN.better(with, pack)
  -- Once after a visit to the smith: what she holds, and what was made of it.
  if m.data.rogue_shopped and not m.data.rogue_listed then
    m.data.rogue_listed = true
    local names = {}
    for _, item in ipairs(game.items()) do
      if item.location ~= 'belt' and item.location ~= 'equipped' then
        names[#names + 1] = string.format('%s[%s/%s]', tostring(item.name), tostring(item.location), tostring(item.page))
      end
    end
    print(string.format('rogue: after the smith she holds %s; for her Rogue: %s', table.concat(names, ', '),
      best and tostring(best.item.name) or 'nothing'))
  end
  return best
end
-- What may be spent on a hireling: only the gold above a restock (the
-- maintainer, 2026-11-15: "we should only consider money above the cost of
-- a restock as liquid"; "anything regarding mercenaries, we need to consider
-- only the liquid funds we have, never spending below what it would cost to
-- restock"). A hire, her being brought back, the Rogue hired in her place
-- and what the smith sells for her all come out of that.
-- What her gold is for, in order (the maintainer, 2026-11-15): the restock;
-- then the staff for her attack ("prioritize below restocking and higher
-- than merc stuff"); then the tome of identify and its scrolls; and last
-- her Rogue ("honestly merc is optional, we can leave it as the lowest
-- priority, if we have the money for it"). So what the tome and the Rogue
-- may spend is the gold above a restock less what is kept back for the
-- staff, until she wields one (RAVEN.staff_fund, below the gear scales).
-- Earlier that day the Rogue's gold came before the tome's, with twice the
-- price of bringing her back kept out of what scrolls might take.
function RAVEN.liquid(me)
  return me.gold + (me.stash_gold or 0) - restock_gold() - RAVEN.staff_fund(me)
end
services.liquid = RAVEN.liquid
function RAVEN.due(me)
  return build.blood_raven and me.level >= build.blood_raven and quest_done(QUEST_DEN)
    and not quest_done(RAVEN.quest) and (flag('raven_fails.' .. me.level) or 0) < RAVEN.tries or false
end
-- Whether a hireling (town.mercenary() or one of town.hire_offers()) shoots
-- Cold Arrow, by the skills of her row in Hireling.txt; nil when the client
-- does not say what she has.
function RAVEN.cold(hireling)
  local skills = hireling and hireling.skills or {}
  if #skills == 0 then return nil end
  for _, id in ipairs(skills) do
    local info = game.skill_info(id)
    if info and info.name == 'Cold Arrow' then return true end
  end
  return false
end

-- Ownership and the money reply must both arrive before another town request.
function RAVEN.recruit(npc, offer)
  local me, was = game.me(), town.mercenary()
  was = was and was.id
  local cost = offer and offer.cost or town.dead_mercenary().cost
  local balance = me.gold + (me.stash_gold or 0) - cost
  local received = false
  return action.new {
    name = offer and 'hire a Rogue' or 'resurrect the Rogue',
    ready = function() return RAVEN.liquid(game.me()) >= cost, 'gold is reserved for the restock' end,
    send = function()
      if offer then town.hire(npc, offer.index) else town.resurrect(npc) end
    end,
    done = function()
      local merc = town.mercenary()
      received = received or (merc and not merc.dead and
        (offer and merc.id ~= was or not offer and not town.dead_mercenary()))
      local current = game.me()
      return received and current.gold + (current.stash_gold or 0) <= balance
    end,
    busy = function() return received end,
    -- Gold's vitals sync is every 20 frames; then action's ten delivery frames.
    limit = 20 + 10,
    seen = function()
      local current = game.me()
      return string.format('Rogue=%s gold=%d/%d', tostring(received), current.gold + (current.stash_gold or 0), balance)
    end,
  }
end

-- Wearing what is better (lib/gear says what is; the order is the maintainer's).
--   quiet    nothing hostile this near while she changes: her hands are full
--   ms       budget to begin a change; sent requests retain their own proof budget
--   swap_ms  how often, in the field, what she carries is looked at for something to put on
GEAR = { quiet = 20, ms = 8000, swap_ms = 1500 }
GEAR.identity = { 'class_id', 'code', 'quality', 'item_level', 'identified', 'ethereal', 'socketed', 'runeword', 'name' }
function GEAR.descriptor(item)
  assert(item.class_id ~= nil and item.code ~= nil, 'gear: missing client item identity; request not dispatched')
  local descriptor = { id = item.id }
  for _, field in ipairs(GEAR.identity) do descriptor[field] = item[field] end
  return descriptor
end
function GEAR.matches(item, descriptor)
  for _, field in ipairs(GEAR.identity) do
    if descriptor[field] ~= nil and item[field] ~= descriptor[field] then return false end
  end
  return true
end
function GEAR.describe(descriptor)
  local fields = { tostring(descriptor.id) }
  for _, field in ipairs(GEAR.identity) do
    if descriptor[field] ~= nil then fields[#fields + 1] = field .. '=' .. tostring(descriptor[field]) end
  end
  return table.concat(fields, '/')
end
function GEAR.merc_before(change)
  local receipt = { baseline = {}, source = GEAR.descriptor(change.item), displaced = {} }
  for _, item in ipairs(game.items()) do receipt.baseline[item.id] = true end
  for _, item in ipairs(game.items(change.hireling)) do receipt.baseline[item.id] = true end
  local worn = RAVEN.worn(change.hireling)
  local old = change.slot == 4 and (worn[4] or worn[5]) or worn[change.slot]
  if old then receipt.displaced[1] = GEAR.descriptor(old) end
  return receipt
end
function GEAR.merc_done(m, change)
  local receipt = m.data.gear_lineage
  if not receipt then return false end
  local player, merc, present = game.items(), game.items(change.hireling), {}
  for _, items in ipairs { player, merc } do
    for _, item in ipairs(items) do present[item.id] = true end
  end
  if present[receipt.source.id] then return false end
  -- 0x54CED0 clones both sides of a merc swap; only new, uniquely matched IDs prove lineage.
  local function match(items, descriptor, destination, used)
    local found
    for _, item in ipairs(items) do
      if not receipt.baseline[item.id] and not used[item.id] and destination(item) and GEAR.matches(item, descriptor) then
        if found then return nil end
        found = item
      end
    end
    return found
  end
  local used, displaced = {}, {}
  local equipped = match(merc, receipt.source, function(item)
    return item.location == 'equipped' and item.body_location == change.slot
  end, used)
  if not equipped then return false end
  used[equipped.id] = true
  for _, descriptor in ipairs(receipt.displaced) do
    if present[descriptor.id] then return false end
    local returned = match(player, descriptor, function(item)
      return item.location == 'cursor' or item.location == 'container' and item.page == 0
    end, used)
    if not returned then return false end
    used[returned.id], displaced[returned.id] = true, true
  end
  for _, item in ipairs(player) do
    if item.location == 'cursor' and not displaced[item.id] then return false end
  end
  receipt.equipped, receipt.returned = equipped.id, displaced
  m.data.gear_displaced = displaced
  return true
end
-- A reload loses Lua requests, but must not turn their uncertain cursor into a new job.
function GEAR.clear()
  set_flag('gear_request', nil)
  set_flag('gear_request_game', nil)
  set_flag('gear_request_player', nil)
end
function GEAR.check(me, m)
  local record = flag('gear_request')
  if not record then return end
  local token = charon.game_id and charon.game_id()
  if token and token ~= flag('gear_request_game') then GEAR.clear(); return end
  if not token or flag('gear_request_player') ~= tostring(me.id) .. ':' .. tostring(me.name)
    or not m or m.data.gear_ledger ~= record then
    error('gear: unresolved request retained across reload; commands blocked: ' .. record)
  end
end
function GEAR.record(m, stage, item, x, y, cause)
  local token = charon.game_id and charon.game_id()
  if not token then error('gear: no active game identity; request not dispatched') end
  local change, recovery, displaced = m.data.gear_change, m.data.gear_recovery or {}, {}
  for id in pairs(m.data.gear_displaced or {}) do displaced[#displaced + 1] = tostring(id) end
  table.sort(displaced)
  local me = game.me()
  local record = string.format('stage=%s item=%s code=%s class=%s owner=%s slot=%s displaced=%s source=%s:%s,%s return=%s,%s at=%s cause=%s',
    stage, tostring(item.id), tostring(item.code), tostring(item.class_id),
    tostring(change and change.hireling and change.hireling.id or me.id), tostring(change and change.slot),
    table.concat(displaced, ','), tostring(recovery.page), tostring(recovery.x), tostring(recovery.y),
    tostring(x), tostring(y), tostring(now()), tostring(cause or 'before dispatch'))
  if m.data.gear_lineage then
    record = record .. ' expected=' .. GEAR.describe(m.data.gear_lineage.source)
    for _, descriptor in ipairs(m.data.gear_lineage.displaced) do
      record = record .. ' old=' .. GEAR.describe(descriptor)
    end
  end
  set_flag('gear_request_game', token)
  set_flag('gear_request_player', tostring(me.id) .. ':' .. tostring(me.name))
  set_flag('gear_request', record)
  m.data.gear_ledger = record
  m.data.gear_request_item = { id = item.id, code = item.code, class_id = item.class_id }
end
GEAR.check(me0)

CLASS_ID = { amazon = 0, sorceress = 1, necromancer = 2, paladin = 3, barbarian = 4, druid = 5, assassin = 6 }
-- (outfit: declared ahead in act1)
-- The change to make now, or nil. Asked again only when what she carries,
-- wears or is has changed: each asking prices every item in every slot.
function gear_plan(m, me)
  if not build.attacks then return nil end -- builds that have said what their attack is
  outfit = outfit or gear_lib.new(build, {
    power = function(name, id, level) return combat.neural.power_at(name, id, level) end,
    class_id = CLASS_ID[me.class] })
  local key = { me.level, me.strength or 0 }
  for _, item in ipairs(game.items()) do
    if item.location == 'equipped' or (item.location == 'container' and item.page == 0) then
      key[#key + 1] = tostring(item.id) .. (item.location == 'equipped' and 'e' or item.identified == false and 'u' or 'c')
    end
  end
  key = table.concat(key, ',')
  if outfit_seen.key ~= key then
    outfit.potion = stock.mana_dose(me)
    -- What has come off once is not put back on: it was the worse by this same reckoning.
    outfit_seen.key, outfit_seen.plan = key, outfit:plan(me, m.data.gear_off)
  end
  local plan = outfit_seen.plan
  if not plan or (m.data.gear_failed and m.data.gear_failed[plan.item.id]) or not gear_lib.room(plan) then return nil end
  return plan
end
-- The staff for her attack (build.staff; Maxroll: "With 3,500+ gold, buy a
-- +x to Charged Bolt Short Staff" from Akara).
-- What she wears adds this many levels to her attack:
function RAVEN.attack_levels(me)
  if not build.attacks then return 0 end
  outfit = outfit or gear_lib.new(build, {
    power = function(name, id, level) return combat.neural.power_at(name, id, level) end,
    class_id = CLASS_ID[me.class] })
  local base, id, levels = outfit:sheet(me).base, build.attacks[1].id, 0
  for _, item in ipairs(game.items()) do
    if item.location == 'equipped' then levels = levels + (outfit:read(item, base).skill[id] or 0) end
  end
  return levels
end
-- What is kept back for it from what ranks below it, until she wields one.
function RAVEN.staff_fund(me)
  local want = build.staff
  if not want or not build.attacks then return 0 end
  local t = now()
  local known = RAVEN.staff_known
  if not known or t - known.at > 2000 or t < known.at then
    known = { at = t, fund = RAVEN.attack_levels(me) >= want.levels and 0 or want.gold }
    RAVEN.staff_known = known
  end
  return known.fund
end
-- The one on a vendor's shelf to buy now, for lib/services (its shop is
-- open): what adds the most to her attack of what the gold above a restock
-- pays for and her pack has room for, if the gear scales would put it on
-- for that. Nothing while one that would do is already in her pack.
services.upgrade = function(me, vendor)
  local want = build.staff
  if not want or not build.attacks then return nil end
  local spare = me.gold + (me.stash_gold or 0) - restock_gold()
  if spare <= 0 then return nil end
  outfit = outfit or gear_lib.new(build, {
    power = function(name, id, level) return combat.neural.power_at(name, id, level) end,
    class_id = CLASS_ID[me.class] })
  local base, id = outfit:sheet(me).base, build.attacks[1].id
  for _, item in ipairs(game.items()) do
    if item.location == 'container' and item.page == 0 and item.identified ~= false
      and (outfit:read(item, base).skill[id] or 0) >= want.levels then
      return nil
    end
  end
  local weigh = outfit:scales(me)
  local best
  -- (What the shelf held is said once for each state of it, so that a run
  -- that bought nothing can be told from one that was not offered anything.)
  local most, dearest, short = 0, nil, nil
  for _, item in ipairs(game.items(vendor)) do
    local adds = outfit:read(item, base).skill[id] or 0
    most = math.max(most, adds)
    if adds >= want.levels then
      local price = town.price(item, vendor, 'buy')
      if price > spare then
        dearest = string.format('%s +%d for %d', tostring(item.name), adds, price)
      elseif gear_lib.free_cell(item.width or 2, item.height or 4) == nil then
        short = tostring(item.name)
      else
        local plan = weigh(item, best and best.plan)
        if plan and plan.gain == 'damage' then best = { item = item, price = price, plan = plan, adds = adds, spare = spare } end
      end
    end
  end
  local said = best and '' or string.format('staff: nothing bought, %d gold above a restock; the shelf adds %d to her attack at most%s%s',
    spare, most, dearest and ', and ' .. dearest .. ' is more than that' or '', short and '; no room in her pack for ' .. short or '')
  if said ~= '' and RAVEN.staff_said ~= said then print(said) end
  RAVEN.staff_said = said
  return best
end
-- Whether an item, wherever it lies, may turn out better than what she
-- wears (gear.candidate: the maintainer's rule by quality). Asked for every
-- item in sight every tick, so each answer is kept a few seconds.
--   gold      Akara's price for a scroll of identify
--   keep_ms   how long an answer about an item stands
--   step_ms, ms  between requests to read, and the longest one item may take
READ = { gold = 100, keep_ms = 3000, step_ms = 400, ms = 5000 }
function candidate(item)
  if not build.attacks or not item.id then return false end
  local t = now()
  local known = candidates[item.id]
  if known and t - known.at < READ.keep_ms and t >= known.at then return known.is end
  local me = game.me()
  outfit = outfit or gear_lib.new(build, {
    power = function(name, id, level) return combat.neural.power_at(name, id, level) end,
    class_id = CLASS_ID[me.class] })
  local ok, is = pcall(outfit.candidate, outfit, me, item)
  if not ok then print('gear: could not weigh ' .. tostring(item.name) .. ': ' .. tostring(is)) end
  -- For herself, or for her Rogue.
  if not (ok and is) then
    local weighed, hers = pcall(RAVEN.candidate, item)
    if not weighed then print('gear: could not weigh ' .. tostring(item.name) .. ' for the Rogue: ' .. tostring(hers)) end
    ok, is = weighed, weighed and hers
  end
  candidates[item.id] = { at = t, is = ok and is or false }
  return candidates[item.id].is
end
loot_lib.candidate = candidate

-- The unidentified finds she carries that are worth reading, as many as she
-- can pay for once her restock is paid: a scroll is the price of two mana
-- potions, and what is not read is sold as it is.
unread = function(me)
  local list = {}
  -- (Or as many as she has readings for already, in her tome or loose.)
  local afford = math.max(services.scrolls('isc'), math.floor((stock.gold(me) - restock_gold()) / READ.gold))
  for _, item in ipairs(game.items()) do
    if #list >= afford then break end
    if item.location == 'container' and item.page == 0 and item.identified == false and candidate(item)
      and not (bot and bot.data.read_failed and bot.data.read_failed[item.id]) then
      list[#list + 1] = item
    end
  end
  return list
end

-- Gear she carries and will not wear is sold for whatever it fetches: what
-- came off, what was read and found wanting, what she cannot pay to read.
loot_lib.surplus = function(item)
  if not build.attacks or not item.id or loot_lib.wear(item) then return false end
  if surplus_seen[item.id] == nil then
    local ok, is = pcall(gear_lib.wearable, item)
    surplus_seen[item.id] = ok and is or false
  end
  return surplus_seen[item.id]
end

loot_lib.wear = function(item)
  if outfit_seen.plan ~= nil and outfit_seen.plan.item.id == item.id then return true end
  -- Nor is what her Rogue will wear: it is handed over the next time she is asked in town.
  if item.identified ~= false and item.location == 'container' and candidate(item) then return true end
  -- Nor is what she means to read first.
  if item.identified == false and item.location == 'container' then
    local me = game.me()
    for _, kept in ipairs(unread(me)) do
      if kept.id == item.id then return true end
    end
  end
  return false
end

-- What she carries that sells, by the client's quote.
--   check_ms  how often the pack is priced (each item is a call into the client)
--   room      free cells at which her pack counts as full: what she keeps
--             free for potions, and one more
--   least     what a full pack's sellables must fetch for the trip: a scroll
--             and four mana potions
CASH = { check_ms = 2000, room = 5, least = 340 }
cash = { at = 0, value = 0,
  wearable = function(item) return item.identified ~= false and candidate(item) end }
function pack_value()
  local t = now()
  if t - cash.at >= CASH.check_ms or t < cash.at then
    cash.at, cash.value = t, 0
    for _, item in ipairs(game.items()) do
      -- Not what she would put on: that is not going to be sold. (A rare
      -- armour counted at its price sent her to town from the Crypt, where
      -- she wore it, sold a javelin, and was as poor as before.)
      if item.location == 'container' and item.page == 0 and loot_lib.sellable(item)
        and not (cash.wearable and cash.wearable(item)) then
        cash.value = cash.value + (loot_lib.sell_value(item) or 0)
      end
    end
  end
  return cash.value
end
-- Mana doses within her means: in hand, within her gold, and within what
-- her pack sells for, once the scroll that comes before any potion is paid
-- for (see SCROLL_GOLD) if she has none.
function means(me)
  local scroll = quest_done(QUEST_DEN) and services.portal_scrolls() == 0 and SCROLL_GOLD or 0
  return stock.mana() + math.max(0, math.floor((stock.gold(me) + pack_value() - scroll) / MANA_POTION_GOLD))
end

-- What is better goes on as soon as there is a quiet moment, hers and her
-- Rogue's, wherever she is (the maintainer, 2026-11-15: "as far as swapping
-- equip for ourselves or our merc we probably should do that even in the
-- field between fights if possible, but we should always be doing it ASAP
-- just so we don't have to think about 'gear being saved'"). Until then it
-- was looked at only when the planner was asked, which in the field is
-- seldom, and for the Rogue only in town. True when the change is begun.
swap_gear = function(m, me) -- bot.swap_gear in act1 (set by pilot/machine.lua)
  if not (m:is('farm') or m:is('travel') or m:is('clear')) or me.in_town or me.cursor_item
    or stock.cursor_owned and stock.cursor_owned(me)
    or now() - (GEAR.swapped or 0) < GEAR.swap_ms or not act.ready()
    or #combat:hostiles(me, GEAR.quiet) > 0 then return false end
  GEAR.swapped = now()
  -- What is not yet read is read first, where she stands, while her tome or a scroll allows.
  if services.scrolls('isc') > 0 and #unread(me) > 0 then
    m:go('identify', string.format('%d to read, between fights', #unread(me)))
    return true
  end
  local wear = gear_plan(m, me)
  local hers = not wear and RAVEN.wear(m, me)
  if not (wear or hers) then return false end
  m.data.gear_change = wear or hers
  m:go('gear', string.format('%s%s, between fights', tostring((wear or hers).item.name), hers and ' for the Rogue' or ''))
  return true
end
end
