-- The step beside the target finished (pilot arm `facehold`, field `close_hold`: pilot/arms.lua;
-- arm F1 of plan 4's first screen: work/yarb/council/p4-contracts.md Part 4 as replaced by
-- p4-f1-sol.md section 1). With `face` on, the incumbent offers a step up beside the target
-- (`close`, lib/neural_combat.lua candidates) and, when it is chosen, casts a median two frames
-- after the step is sent: the cast roots her where she stands, and she ends beside the target one
-- time in twelve (work/yarb/council/s0c-regime.md section 1). This arm lets a dispatched step
-- finish: while it is proved under way, a Charged Bolt the incumbent picks at that target is held
-- back, and nothing is sent in its place.
--
-- Swapped in by reference when the pilot is made (game/pilot.lua), on the combat instance:
--
--   local hold = require('pilot.facehold').new(deps)
--   P.combat.neural.choose = hold.choose   -- neural:choose, lib/neural_combat.lua:2019-2021
--
-- `choose` calls the incumbent's own `self:decide(...)` and then `self:execute(...)`, once each, in
-- that order, and returns what `execute` returns, as the method it shadows does.
--   arm       after a local `close` whose execute advanced `c.last_action` and left an issued
--             plan (`c.plan.issued`, its sent coordinates) on the step's spot: a hold on that
--             target, spot and plan, with its deadline min(1200, 1000*d/9.4 + 120) ms (d her
--             distance to the spot at dispatch; 9.4 subtiles a second is her walking pace,
--             lib/neural_combat KITE; 120 ms is three frames for the request to be taken).
--   hold      on a local Charged Bolt the incumbent picks while the hold stands and every check
--             below passes, the decision goes to `execute` with its action taken out and every
--             other field kept: execute keeps the decision's state writes (away, aim_goal,
--             aimed, strike) and sends nothing. Each check reads fresh state; game.motion() must
--             show active coordinate movement to the sent endpoint, this game, player, area and
--             frame, with nothing queued.
--   release   any other choice (wait, the staff, Nova, Static Field, every move, a global dodge)
--             passes untouched and ends the hold; a fresh dispatched `close` arms again. A held
--             bolt passes and ends the hold when: the plan, the action clock, the state (or its
--             entry), the area, the engagement or the motion changed; she has arrived; the target
--             is lost or the spot is now over 1.6 from it; the line or the ground to the spot is
--             no longer clear; a missile lane is open; she has lost life since dispatch; a hostile
--             is in the supervisor's five-subtile band at either end that was not at dispatch; the
--             deadline has passed; she has not come 0.25 nearer the spot in four frames; or any of
--             this cannot be read.
--
-- Episodes, for the mechanism check (one log line each event, all prefixed `facehold:`):
--   a close leg dispatched and acknowledged opens an episode at its target, or joins the one open
--   at that target (`close leg`); each held Charged Bolt (`held`); the hold's end with its cause
--   and frames (`released`; `arrived` is the step observed complete); the first same-target cast
--   started within 3 s of the episode's first leg (`cast`, with her distance from the target), or
--   the episode's end without one (`no cast`).
--
-- Plain Lua over explicit inputs (scripts/pilot/DESIGN.md section 10). `deps`:
--   now(), frame(), game_id()      charon.now, charon.frame, charon.game_id
--   motion()                       game.motion
--   unit(id)                       game.unit('monster', id)
--   state()                        the machine's state and when it was entered (two values)
--   line_clear(x1, y1, x2, y2)     map.line_clear
--   log(line)
-- and, for an arm that shares this hold (pilot/closefirst.lua), all optional; without them the
-- hold is exactly the one above:
--   name                           the arm's name, the prefix of every line (`facehold`)
--   begin()                        called first in each choose, before the incumbent's decide
--   substitute(policy, c, me, target, decision)   on a local decision no hold has just taken or
--                                  released: an action of the decision's own candidates to
--                                  execute in place of its winner, or nil for the winner
--   leg_note(action)               text appended to a `close leg` line (where the step came from)
local facehold = {}

facehold.PACE = 9.4        -- her walking pace, subtiles a second (lib/neural_combat KITE)
facehold.ADMIT_MS = 120    -- three frames for the request to be taken
facehold.CAP_MS = 1200     -- no hold outlasts this (1.5 times AIM.walk_ms)
facehold.BESIDE = 1.6      -- LANDING.point (lib/neural_combat.lua:197): what lands from beside
facehold.PROGRESS = 0.25   -- subtiles nearer the spot ...
facehold.STALL_FRAMES = 4  -- ... within this many frames
facehold.BAND = 5          -- the supervisor's band (pilot/supervisor.lua: combat:hostiles(me, 5))
facehold.EPISODE_MS = 3000 -- a cast at the target within this long of the first leg counts

local function distance(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2) end
local function cell(v) return v and math.floor(v) end

function facehold.new(deps)
  local log = deps.log
  local name = deps.name or 'facehold'
  local hold, episode
  local episodes = 0
  local counts = { legs = 0, episodes = 0, held = 0, casts = 0, uncast = 0, released = {} }

  -- Hostile ids within the band of either end.
  local function band(c, me, spot)
    local ids = {}
    for _, at in ipairs({ me, spot }) do
      for _, unit in ipairs(c:hostiles(at, facehold.BAND)) do ids[unit.id] = true end
    end
    return ids
  end

  local function release(cause, me, target)
    local h = hold
    hold = nil
    counts.released[cause] = (counts.released[cause] or 0) + 1
    log(string.format(name .. ': released (%s) episode %d target=%s at %.1f from it, %d frames, %d held',
      cause, h.episode, tostring(h.target), target and target.x and distance(me, target) or -1,
      (deps.frame() or h.frame) - h.frame, h.held))
  end

  local function close_episode(cause)
    if not episode then return end
    if cause == 'cast' then return end
    counts.uncast = counts.uncast + 1
    log(string.format(name .. ': no cast episode %d target=%s (%s)', episode.n, tostring(episode.target), cause))
    episode = nil
  end

  -- The motion the hold needs: active coordinate movement to the sent endpoint, now.
  local function moving(me, h)
    local m = deps.motion()
    if not m then return false end
    return m.game_id == deps.game_id() and m.frame == deps.frame() and m.player_id == me.id and m.area == me.area
      and m.active == true and (m.mode == 2 or m.mode == 3 or m.mode == 6)
      and m.target_token_present == false and not m.path_target
      and m.pending_action == 0 and m.queued_action == 0
      and cell(m.goal_x) == cell(h.sent.x) and cell(m.goal_y) == cell(h.sent.y)
      and cell(m.end_x) == cell(h.sent.x) and cell(m.end_y) == cell(h.sent.y)
  end

  -- Why the hold no longer stands, or nil (see the header).
  local function stale(c, me, target)
    local h = hold
    local state, entered = deps.state()
    local frame, t = deps.frame(), deps.now()
    if not (frame and t and me and me.x and me.life and target and target.x) then return 'evidence' end
    if state ~= h.state or entered ~= h.entered then return 'state' end
    if me.area ~= h.area then return 'area' end
    if target.id ~= h.target or c.target_id ~= h.engagement then return 'engagement' end
    if c.plan ~= h.plan or c.plan.x ~= h.spot.x or c.plan.y ~= h.spot.y
      or c.plan.sent_x ~= h.sent.x or c.plan.sent_y ~= h.sent.y then return 'plan' end
    if c.last_action ~= h.last_action then return 'action' end
    local fresh = deps.unit(target.id)
    if not fresh or fresh.alive == false or target.alive == false then return 'target' end
    if distance(h.spot, fresh) > facehold.BESIDE then return 'target_moved' end
    if cell(me.x) == cell(h.spot.x) and cell(me.y) == cell(h.spot.y) then return 'arrived' end
    if t > h.due then return 'deadline' end
    local d = distance(me, h.spot)
    if d <= h.best - facehold.PROGRESS then h.best, h.best_frame = d, frame
    elseif frame - h.best_frame >= facehold.STALL_FRAMES then return 'stalled' end
    if me.life < h.life then return 'life' end
    if #(c.missile_lanes or {}) > 0 then return 'missile' end
    for id in pairs(band(c, me, h.spot)) do if not h.band[id] then return 'hostile' end end
    local asked, clear = pcall(deps.line_clear, me.x, me.y, h.spot.x, h.spot.y)
    if not asked then return 'evidence' end
    if not clear then return 'line' end
    if not c:ground_clear(me, h.spot) then return 'ground' end
    if not moving(me, h) then return 'motion' end
  end

  -- After the incumbent's execute: a dispatched close arms; a started cast may end an episode.
  local function after(c, me, target, a, before, result)
    local t = deps.now()
    if episode and (t - episode.at > facehold.EPISODE_MS) then close_episode('3 s') end
    if not a or not target then return end
    if a.name == 'close' and a.spot and c.last_action ~= before and c.last_action == t
      and c.plan and c.plan.issued and c.plan.sent_x and c.plan.x == a.spot.x and c.plan.y == a.spot.y then
      if episode and episode.target ~= target.id then close_episode('another target') end
      if not episode then
        episodes = episodes + 1
        counts.episodes = counts.episodes + 1
        episode = { n = episodes, target = target.id, at = t }
      end
      counts.legs = counts.legs + 1
      local spot = { x = a.spot.x, y = a.spot.y }
      local d = distance(me, spot)
      local state, entered = deps.state()
      hold = { episode = episode.n, target = target.id, engagement = c.target_id, spot = spot, plan = c.plan,
        sent = { x = c.plan.sent_x, y = c.plan.sent_y }, last_action = c.last_action, state = state, entered = entered,
        area = me.area, life = me.life, frame = deps.frame() or 0, best = d, best_frame = deps.frame() or 0,
        due = t + math.min(facehold.CAP_MS, 1000 * d / facehold.PACE + facehold.ADMIT_MS), band = band(c, me, spot), held = 0 }
      log(string.format(name .. ': close leg episode %d target=%s to (%.1f,%.1f): %.1f from the spot, %.1f from the target, deadline %d ms',
        episode.n, tostring(target.id), spot.x, spot.y, d, distance(spot, target), math.floor(hold.due - t + 0.5))
        .. (deps.leg_note and deps.leg_note(a) or ''))
      return
    end
    -- A cast started at the episode's target (execute's receipt advanced the action clock).
    if episode and a.attack and target.id == episode.target and result == true and c.last_action == t and c.last_action ~= before then
      counts.casts = counts.casts + 1
      log(string.format(name .. ': cast episode %d %s at target=%s from %.1f, %d ms after the first leg',
        episode.n, tostring(a.name), tostring(target.id), distance(me, target), t - episode.at))
      episode = nil
    end
  end

  local function choose(self, c, me, target, global, heading)
    if deps.begin then deps.begin() end
    local decision = self:decide(c, me, target, global, heading)
    local a = decision and decision.action
    local passed -- (a hold ended this tick: the incumbent's decision of the tick stands)
    if hold then
      passed = true
      local eligible = not global and a and a.family == 'bolt' and a.name == 'Charged Bolt'
      if not eligible then
        release(global and 'dodge' or ('policy:' .. (a and a.name or 'none')), me, target)
      else
        local cause = stale(c, me, target)
        if cause then
          release(cause, me, target)
        else
          hold.held = hold.held + 1
          counts.held = counts.held + 1
          log(string.format(name .. ': held %s at target=%s (incumbent pick), %.1f from the spot, frame %d of the hold, episode %d',
            a.name, tostring(target.id), distance(me, hold.spot), deps.frame() - hold.frame, hold.episode))
          decision.action = nil
          return self:execute(c, me, target, decision)
        end
      end
    end
    if deps.substitute and not passed and not global and decision then
      local swap = deps.substitute(self, c, me, target, decision)
      if swap then decision.action, a = swap, swap end
    end
    local before = c.last_action
    local result = self:execute(c, me, target, decision)
    if not global then after(c, me, target, a, before, result) end
    return result
  end

  return { choose = choose, counts = counts, holding = function() return hold end }
end

return facehold
