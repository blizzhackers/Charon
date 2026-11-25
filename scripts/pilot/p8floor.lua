-- Eight players behind a funds floor (pilot arm `p8floor`, field `rich_players`: pilot/arms.lua;
-- contract E1, work/yarb/council/p4-contracts.md Part 6, with the readings of p4-cf8-sol.md
-- section 2). At each departure from town the players count for that sortie is eight when she
-- holds the floor on fresh settled evidence at the last town frame: 1,000 gold or more carried
-- and stashed together, and in hand four healing doses (a rejuvenation counts once, toward
-- healing), ten mana potions and one loose portal scroll in the pack. Otherwise, and wherever the
-- incumbent's own priority applies (a boss, the Den not yet done, poor), the incumbent's count.
--
-- Loaded only when the arm is named (game/pilot.lua: `require('pilot.p8floor').install(P)`).
-- It replaces by reference, each calling the ported or library function it stands in for:
--   P.builds        a proxy of lib/builds whose `players_at` is the arm's: the incumbent's players
--                   rule (pilot/adapter.lua keep_players, `wanted` at :685-689) reaches
--                   `builds.players_at` only when the boss, pre-Den and poor terms have not
--                   decided, so the arm's term sits exactly there and the order above it is the
--                   incumbent's, evaluated afresh every tick;
--   P.players       the request (adapter.lua players, :505-524): an eight the arm's term asked
--                   for is checked on fresh evidence again when it is sent (the rule changes the
--                   count only with nothing hostile near and the request ready, so the send can
--                   come later than the departure), and sent as the incumbent's count if the
--                   floor no longer holds;
--   keep_players    (P and the machine's copy, machine.lua:37; called each tick, adapter.lua:912):
--                   in town it keeps the last town frame's evidence and clears the sortie; in the
--                   field it latches the sortie from that frame on the first tick, then runs the
--                   incumbent's rule unchanged.
-- An eight carried over from the last sortie into one that should be at the incumbent's count is
-- left to the incumbent's own first opportunity to change it (its quiet-and-ready test), and said.
--
-- Log lines (the analysis tools read them; fields are only ever added at the end):
--   p8floor: sortie at <n> players (gold <c>+<s>, basket <hp>/<mp>/<scroll>, floor <met|short: why>) game=<g> frame=<f> field=<f2> carried=<configured>
--      once per departure: <n> the count the rule gives on the first field tick (where the
--      incumbent's priority decides: one for a boss, poor_players, den_players), <f> the last town
--      frame the evidence is from, <f2> the first field frame, <configured> the count in force;
--   p8floor: dispatch <n> (floor <met|short: why>, gold <c>+<s>, basket <hp>/<mp>/<scroll>) game=<g> frame=<f>
--      at each request the arm's term made (an eight, or the incumbent's count in its place when
--      the floor fails at the send);
--   p8floor: configured <n> game=<g> frame=<f>   when game.players() confirms a request made
--      during a sortie (the arm's or the incumbent's own);
--   p8floor: yielded to <boss|den|poor> at <n> game=<g> frame=<f>   when the floor is met and the
--      incumbent's priority decides instead (once each time the cause changes in a sortie).
--
-- Plain Lua over explicit inputs (scripts/pilot/DESIGN.md section 10) in `new(deps)`:
--   count, gold                the arm's field: eight players, from 1,000 gold
--   keep_players(m, me)        the ported rule;  players(m, count, kept)   the ported request
--   players_at(build, level)   lib/builds;  px_wanted(me)   the ported count by gold
--   build                      the run's build
--   me()                       game.me();  game_id(), frame()   charon
--   configured()               game.players().configured
--   carried()                  a fresh inventory count (lib/supplies carried(true))
--   items()                    game.items(), for the loose scrolls on the pack's page
--   visit()                    the town visit in hand (lib/services), for trades still open
--   cursor(me)                 whether something is on her cursor (lib/supplies cursor_owned)
--   boss(me), den_done(), poor(m)   the incumbent's three terms, for the `yielded` line only
--   log(line)
local p8floor = {}

p8floor.HEALING, p8floor.MANA, p8floor.SCROLLS = 4, 10, 1 -- the solvency guard's basket

function p8floor.new(deps)
  local log = deps.log
  local snapshot -- the last town frame's evidence (this game: the Lua state dies with it)
  local sortie   -- the sortie under way: its latch, from the last town frame
  local ctx      -- within one keep_players call: whether the arm's term was asked, and its answer

  -- The evidence of the moment: gold, the basket in hand, whether it is settled, and why not.
  local function evidence(me, in_town)
    local carried = deps.carried()
    local scrolls = 0
    for _, item in ipairs(deps.items()) do
      if item.location == 'container' and item.page == 0 and item.code == 'tsc' then scrolls = scrolls + 1 end
    end
    local e = { carried = me.gold or 0, stash = me.stash_gold or 0, hp = carried.hp + carried.rv, mp = carried.mp,
      scroll = scrolls, game = deps.game_id(), frame = deps.frame() }
    local gold = (me.gold or 0) + (me.stash_gold or 0)
    local unsettled
    if me.cursor_item or deps.cursor(me) then unsettled = 'an item on the cursor' end
    local visit = in_town and deps.visit()
    if visit then
      if visit.buy_pending or visit.sell_pending or visit.upgrade_pending or visit.belt_pending or visit.repair_pending
        or (visit.stasher and visit.stasher.gold_pending) then
        unsettled = unsettled or 'a trade open'
      elseif visit.funds and visit:funds(me) ~= gold then
        unsettled = unsettled or 'gold unsettled'
      end
    end
    local short
    if unsettled then short = unsettled
    elseif gold < deps.gold then short = 'gold ' .. gold
    elseif e.hp < p8floor.HEALING then short = 'healing ' .. e.hp
    elseif e.mp < p8floor.MANA then short = 'mana ' .. e.mp
    elseif e.scroll < p8floor.SCROLLS then short = 'no scroll' end
    e.met, e.why = short == nil, short
    return e
  end
  local function floor_text(e) return e.met and 'met' or ('short: ' .. e.why) end
  local function basket_text(e)
    return string.format('gold %d+%d, basket %d/%d/%d', e.carried, e.stash, e.hp, e.mp, e.scroll)
  end

  -- lib/builds players_at, with the arm's term: the incumbent reaches it only past its priorities.
  local function players_at(build, level)
    local incumbent = deps.players_at(build, level)
    if ctx and sortie and sortie.e.met then
      ctx.asked, ctx.arm = true, true
      return deps.count
    end
    if ctx then ctx.asked = true end
    return incumbent
  end

  -- The ported request, with the arm's eight checked again where it is sent.
  local function players(m, count, kept)
    if not (ctx and kept) then return deps.players(m, count, kept) end
    local me = deps.me()
    local before = deps.configured()
    local result
    if ctx.arm and count == deps.count then
      local e = evidence(me, false)
      if e.met then
        log(string.format('p8floor: dispatch %d (floor %s, %s) game=%s frame=%s', count, floor_text(e), basket_text(e),
          tostring(e.game), tostring(e.frame)))
        result = deps.players(m, count, kept)
      else
        -- Short at the send: the sortie is the incumbent's from here, and so is this request.
        sortie.e = e
        local instead = deps.players_at(deps.build, me.level) or deps.px_wanted(me)
        log(string.format('p8floor: dispatch %d (floor %s, %s) game=%s frame=%s', instead, floor_text(e), basket_text(e),
          tostring(e.game), tostring(e.frame)))
        count = instead
        result = before ~= instead and deps.players(m, instead, kept) or true
      end
    else
      result = deps.players(m, count, kept)
    end
    local now = deps.configured()
    if result and now == count and now ~= before then
      log(string.format('p8floor: configured %d game=%s frame=%s', now, tostring(deps.game_id()), tostring(deps.frame())))
    end
    return result
  end

  local function keep_players(m, me)
    if me.in_town then
      snapshot = evidence(me, true)
      sortie = nil
      return deps.keep_players(m, me)
    end
    local first = false
    if not sortie then
      first = true
      local e = snapshot and snapshot.game == deps.game_id() and snapshot
        or { carried = me.gold or 0, stash = me.stash_gold or 0, hp = 0, mp = 0, scroll = 0, game = deps.game_id(),
          frame = -1, met = false, why = 'no town frame observed this game' }
      sortie = { e = e, carried = deps.configured(), yielded = nil }
    end
    ctx = {}
    local ok, err = pcall(deps.keep_players, m, me)
    local asked, arm = ctx.asked, ctx.arm
    ctx = nil
    if not ok then error(err, 0) end
    -- (Which of the incumbent's priorities decided, when the arm's term was not reached.)
    local cause = not asked and (deps.boss(me) and 'boss' or not deps.den_done() and 'den' or deps.poor(m) and 'poor' or 'other')
    if first then
      local n
      if arm then n = deps.count
      elseif asked then n = deps.players_at(deps.build, me.level) or deps.px_wanted(me)
      elseif cause == 'boss' then n = 1
      elseif cause == 'poor' then n = deps.build.poor_players
      elseif cause == 'den' then n = deps.build.den_players or 1
      else n = sortie.carried end
      local e = sortie.e
      log(string.format('p8floor: sortie at %d players (%s, floor %s) game=%s frame=%s field=%s carried=%s', n,
        basket_text(e), floor_text(e), tostring(e.game), tostring(e.frame), tostring(deps.frame()), tostring(sortie.carried)))
    end
    if sortie.e.met and not asked then
      if sortie.yielded ~= cause then
        sortie.yielded = cause
        log(string.format('p8floor: yielded to %s at %s game=%s frame=%s', cause, tostring(deps.configured()),
          tostring(deps.game_id()), tostring(deps.frame())))
      end
    elseif asked then
      sortie.yielded = nil
    end
  end

  return { players_at = players_at, players = players, keep_players = keep_players,
    sortie = function() return sortie end, snapshot = function() return snapshot end }
end

-- The wiring, from the pilot's shared table (game/pilot.lua, only when the arm is named).
function p8floor.install(P)
  local field = P.build.rich_players
  local real_builds, real_players, real_keep = P.builds, P.players, P.keep_players
  local arm = p8floor.new({
    count = field.count, gold = field.gold, build = P.build,
    keep_players = real_keep, players = real_players,
    players_at = function(build, level) return real_builds.players_at(build, level) end,
    px_wanted = function(me) return P.px_wanted(me) end,
    me = function() return game.me() end,
    game_id = function() return charon.game_id and charon.game_id() or 0 end,
    frame = function() return charon.frame and charon.frame() end,
    configured = function() return game.players().configured end,
    carried = function() return P.stock.carried(true) end,
    items = function() return game.items() end,
    visit = function() return P.visit end,
    cursor = function(me) return P.stock.cursor_owned(me) end,
    boss = function(me)
      return P.flag('progress') or me.area == P.CATACOMBS_4 or me.area == P.CATACOMBS_4 - 1
        or (me.area == P.RAVEN.area and P.RAVEN.due(me)) or false
    end,
    den_done = function() return P.quest_done(P.QUEST_DEN) end,
    poor = function(m) return P.build.poor_players and m.data.poor and P.quest_done(P.QUEST_DEN) or false end,
    log = print })
  P.builds = setmetatable({ players_at = arm.players_at }, { __index = real_builds })
  P.players, P.keep_players = arm.players, arm.keep_players
  P.bot.keep_players = arm.keep_players
  print(string.format('pilot: arm p8floor: %d players for a sortie that leaves town with %d gold and a whole basket',
    field.count, field.gold))
  return arm
end

return p8floor
