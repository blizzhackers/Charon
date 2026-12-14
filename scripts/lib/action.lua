-- A request to the game, and the proof that it happened.
--
-- Nothing a script asks of the game is taken to have worked (the maintainer,
-- 2026-11-15: "none of our actions should ever just 'assume it worked'"; "I
-- personally can tell when something doesn't work almost immediately"; "the
-- only reason you need more than a few frames to figure out if anything
-- fails is because you're not checking it right"). An action says what must
-- hold before it is asked, asks, and then reads the client's own state:
--
--   ready   what must be true to ask at all: returns false and why not
--   send    asks the game, once; may return false and why it was not sent
--   done    true when what was asked for is there, read from the client
--   busy    true while action-specific client evidence retains the request
--           or shows its effect settling; unrelated movement is not evidence
--   broken  a reason, when the client shows that it can no longer happen
--   frames  how many game frames the game has to show `done` or `busy`
--           after asking (ten by default: the client's own sender spaces
--           identical requests by 200 ms, and a server answers in the frame
--           after it reads one). Not a time limit on the work: `busy` covers
--           that for as long as the game shows the work going on
--   limit   the execution budget from the first observed `busy` frame,
--           including interruptions (a walk of known length at a known
--           pace); none by default
--   tries   how many times it may be asked (once by default)
--   seen    a line of what the client shows, for the log when it fails
--   trace   a short line of what the client shows, logged with the frame
--           each time it changes while the request is pending (twelve
--           lines at most): how a kind of request unfolds in the game,
--           which is what its `busy` and `limit` are then written from
--   quiet   true: successes are counted and not logged (frequent actions)
--
--   local action = require 'lib.action'
--   local ride = action.new {
--     name = 'ride to the Cold Plains',
--     ready = function() return game.ui('waypoint'), 'no waypoint panel is open' end,
--     send = function() act.waypoint(3) end,
--     done = function() return game.me().area == 3 end,
--   }
--   function tick()
--     local state, why = ride:tick()   -- 'pending', 'done' or 'failed'
--     if state == 'failed' then ... end
--   end
--
-- A failure is one of: 'not ready: <why>', 'not sent: <why>', 'broken:
-- <why>', 'no answer in N frames', 'execution unfinished after N frames'. The caller
-- handles it; an action never asks again by itself beyond `tries`. Every
-- outcome is counted by name (`action.tally`, `action.report`), which is
-- what the calibration of each kind of request is read from.

local action = {}
action.__index = action

local FRAME_MS = 40 -- one game frame of charon.now()
local ANSWER_FRAMES = 10
local TRACE_LINES = 12

action.tally = {}

-- 0x481600 consumes/re-publishes deferred interaction 0x13 while approach is needed.
-- This proves retained client intent, not route ownership or interaction success.
-- kind is the client unit type: player 0, monster 1, object 2.
function action.interacting(kind, id)
  local motion = game.motion and game.motion()
  return type(motion) == 'table' and (motion.pending_action or 0) ~= 0 and motion.queued_action == 0x13
    and motion.pending_type == kind and motion.pending_id == id
end

function action.new(spec)
  assert(type(spec) == 'table' and type(spec.name) == 'string', 'an action has a name')
  assert(type(spec.send) == 'function' and type(spec.done) == 'function', 'an action asks, and says what done is')
  return setmetatable({ spec = spec, state = 'idle', sends = 0 }, action)
end

local function count(name)
  local row = action.tally[name]
  if not row then
    row = { asked = 0, done = 0, failed = 0, frames = 0, slowest = 0, causes = {} }
    action.tally[name] = row
  end
  return row
end

function action:finish(state, why)
  local spec, t = self.spec, charon.now()
  local frames = self.first_sent and math.floor((t - self.first_sent) / FRAME_MS + 0.5) or 0
  local row = count(spec.name)
  if self.sends > 0 then row.asked = row.asked + 1 end
  if state == 'done' then
    if self.sends > 0 then
      row.done, row.frames, row.slowest = row.done + 1, row.frames + frames, math.max(row.slowest, frames)
      if not spec.quiet then print(string.format('action: %s: done in %d frames', spec.name, frames)) end
    end
  else
    row.failed = row.failed + 1
    local kind = tostring(why):match('^[^:]+') or tostring(why)
    row.causes[kind] = (row.causes[kind] or 0) + 1
    local seen = spec.seen and spec.seen()
    print(string.format('action: %s: FAILED after %d frames: %s%s', spec.name, frames, tostring(why),
      seen and (' [' .. tostring(seen) .. ']') or ''))
  end
  self.state, self.why, self.frames = state, why, frames
  return state, why
end

-- One step: asks if it has not asked, then reads the client. Returns
-- 'pending', 'done' or 'failed' and, failed, why.
function action:tick()
  local spec, t = self.spec, charon.now()
  if self.state == 'done' or self.state == 'failed' then return self.state, self.why end
  if spec.done() then return self:finish('done') end
  if self.state == 'idle' then
    if spec.ready then
      local ok, why = spec.ready()
      if not ok then return self:finish('failed', 'not ready: ' .. tostring(why or 'its condition does not hold')) end
    end
    local sent, why = spec.send()
    if sent == false then return self:finish('failed', 'not sent: ' .. tostring(why or 'the request was refused')) end
    self.state, self.sends, self.waiting_from = 'pending', self.sends + 1, t
    self.first_sent = self.first_sent or t
    self.busy_from = nil
    return 'pending'
  end
  if spec.trace and (self.traced or 0) < TRACE_LINES then
    local shown = spec.trace()
    if shown ~= self.shown then
      self.shown, self.traced = shown, (self.traced or 0) + 1
      print(string.format('action: %s: frame %d: %s', spec.name, math.floor((t - self.first_sent) / FRAME_MS + 0.5), tostring(shown)))
    end
  end
  local broken = spec.broken and spec.broken()
  if broken then return self:finish('failed', 'broken: ' .. tostring(broken)) end
  if spec.limit and self.busy_from and t - self.busy_from > spec.limit * FRAME_MS then
    return self:finish('failed', string.format('execution unfinished after %d frames', spec.limit))
  end
  if spec.busy and spec.busy() then
    self.busy_from = self.busy_from or t
    self.waiting_from = t
    return 'pending'
  end
  local frames = spec.frames or ANSWER_FRAMES
  if t - self.waiting_from > frames * FRAME_MS then
    if self.sends < (spec.tries or 1) then
      if self.retry then
        self.state, self.retry = 'idle', nil
        return self:tick()
      end
      self.retry = true -- observe late completion/execution before asking again next tick
      return 'pending'
    end
    return self:finish('failed', string.format('no answer in %d frames%s', frames,
      self.sends > 1 and string.format(', asked %d times', self.sends) or ''))
  end
  return 'pending'
end

-- As new: for an action asked again later (a fresh attempt, counted afresh).
function action:reset()
  self.state, self.sends, self.why, self.first_sent, self.waiting_from, self.busy_from = 'idle', 0, nil, nil, nil, nil
  self.shown, self.traced = nil, nil
  self.retry = nil
end

-- What every kind of request came to, one line each: for the end of a game.
function action.report()
  local names = {}
  for name in pairs(action.tally) do names[#names + 1] = name end
  table.sort(names)
  for _, name in ipairs(names) do
    local row = action.tally[name]
    local causes = {}
    for cause, n in pairs(row.causes) do causes[#causes + 1] = string.format('%s x%d', cause, n) end
    table.sort(causes)
    print(string.format('action: tally %s: asked %d, done %d (%.1f frames on average, %d at most), failed %d%s', name, row.asked,
      row.done, row.done > 0 and row.frames / row.done or 0, row.slowest, row.failed,
      #causes > 0 and (' (' .. table.concat(causes, ', ') .. ')') or ''))
  end
end

return action
