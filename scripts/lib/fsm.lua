-- Small state machine for per-tick behaviour; no sleeping or waiting.
--
--   local fsm = require 'lib.fsm'
--   local bot = fsm.new('idle', {
--     idle = { tick = function(m) if something then return 'work' end end },
--     work = {
--       enter = function(m, from) ... end,
--       tick = function(m) if m:elapsed() > 2000 then return 'idle', 'timed out' end end,
--       exit = function(m, to) ... end,
--     },
--   })
--   function tick() bot:tick() end
--
-- A state's tick returns nothing to stay, or the next state's name plus an
-- optional reason (logged with the transition). Elapsed time is in milliseconds.
--
-- A machine made with `repeats = { limit = 12, ms = 30000 }` notices the same
-- step taken over and over: the same transition for the same reason `limit`
-- times within `ms`. It then sets `machine.repeated = { from, to, reason,
-- count }` for its owner to act on (and clear). Nothing that was tried and
-- did not work should go on being tried.

local fsm = {}
fsm.__index = fsm

function fsm.new(initial, states, options)
  assert(states[initial], 'unknown initial state ' .. tostring(initial))
  local machine = setmetatable({
    states = states,
    name = options and options.name or 'fsm',
    quiet = options and options.quiet or false,
    repeats = options and options.repeats or nil,
    steps = {},
    data = {},
  }, fsm)
  machine:go(initial)
  return machine
end

function fsm:go(state, reason)
  local target = self.states[state]
  assert(target, self.name .. ': unknown state ' .. tostring(state))
  local previous = self.state
  if previous and self.states[previous].exit then self.states[previous].exit(self, state) end
  local watch = self.repeats
  if watch and previous and reason then
    local key, t = previous .. '>' .. state .. ':' .. reason, charon.now()
    local seen = self.steps[key]
    if not seen or t - seen.since > watch.ms or t < seen.since then
      seen = { since = t, count = 0 }
      self.steps[key] = seen
    end
    seen.count = seen.count + 1
    if seen.count == watch.limit then
      self.repeated = { from = previous, to = state, reason = reason, count = seen.count }
    end
  end
  self.state = state
  self.entered = charon.now()
  self.ticks = 0
  if not self.quiet then
    print(string.format('%s: %s -> %s%s', self.name, tostring(previous), state,
      reason and (' (' .. reason .. ')') or ''))
  end
  if target.enter then target.enter(self, previous) end
end

function fsm:elapsed()
  return charon.now() - self.entered
end

function fsm:tick(...)
  self.ticks = self.ticks + 1
  local current = self.states[self.state]
  if not current.tick then return end
  local nextState, reason = current.tick(self, ...)
  if nextState and nextState ~= self.state then self:go(nextState, reason) end
end

function fsm:is(state)
  return self.state == state
end

return fsm
