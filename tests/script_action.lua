-- Interruptions must not renew a bounded execution attempt.
local saved_charon, saved_print, saved_game = charon, print, game
local t, moving, done, sends = 0, false, false, 0
charon = { now = function() return t end }
print = function() end
local action = require 'lib.action'
local request = action.new {
  name = 'interrupted walk regression', limit = 5,
  send = function() sends = sends + 1 end,
  done = function() return done end,
  busy = function() return moving end,
}
assert(request:tick() == 'pending')
for frame = 1, 6 do
  t, moving = frame * 40, frame % 2 == 1
  assert(request:tick() == 'pending')
end
t, moving = 280, false
local status, why = request:tick()
assert(status == 'failed' and why == 'execution unfinished after 5 frames' and sends == 1,
  'an interrupted walk exhausts its original execution budget even on an idle frame')
request:reset()
assert(request:tick() == 'pending' and sends == 2)
t, moving = 320, true
assert(request:tick() == 'pending', 'a fresh attempt gets its own execution budget')
t, done = 1000, true
assert(request:tick() == 'done', 'observed completion wins over an expired prediction')
done, moving, sends, t = false, false, 0, 0
local retry = action.new {
  name = 'late execution regression', tries = 2,
  send = function() sends = sends + 1 end,
  done = function() return done end,
  busy = function() return moving end,
}
retry:tick(); t = 440; retry:tick()
t, moving = 480, true
assert(retry:tick() == 'pending' and sends == 1, 'late visible execution prevents a duplicate request')
t, done = 520, true
assert(retry:tick() == 'done' and sends == 1)

do -- only the matching retained interaction grants busy credit, never generic walking
  local motion,reads=nil,0
  game={motion=function() reads=reads+1; return motion end}
  local function pending(kind,id)
    return {pending_action=1,queued_action=0x13,pending_type=kind,pending_id=id}
  end
  for _,kind in ipairs{0,1,2} do
    motion=pending(kind,7)
    assert(action.interacting(kind,7))
    motion.active=false; motion.path_target={type_id=1,id=99}
    assert(action.interacting(kind,7),'inactive or conflicting path data cannot erase the retained interaction')
  end
  for key,value in pairs{pending_action=0,queued_action=2,pending_type=1,pending_id=8} do
    motion=pending(2,7); motion[key]=value; motion.active=true; motion.mode=3
    assert(not action.interacting(2,7),'walking with wrong '..key..' is not this interaction')
  end
  for _,key in ipairs{'pending_action','queued_action','pending_type','pending_id'} do
    motion=pending(2,7); motion[key]=nil; motion.active=true
    assert(not action.interacting(2,7),'missing '..key..' cannot retain an interaction')
  end
  motion={active=true,mode=3,pending_action=0,queued_action=0,pending_type=0,pending_id=0}
  assert(not action.interacting(2,7),'a cleared tuple must not borrow active walking')
  motion=nil; assert(not action.interacting(2,7),'an unavailable motion snapshot is not busy')
  local before=reads
  motion=pending(2,7); assert(action.interacting(2,7))
  motion.pending_id=8; assert(not action.interacting(2,7) and reads==before+2,'every check needs a fresh snapshot')
  game.motion=function() end
  assert(not action.interacting(2,7),'zero-result motion must be treated as unavailable')
  game.motion=nil; assert(not action.interacting(2,7),'an unavailable motion API must not fall back to walking')

  t,done,sends=0,false,0
  game.motion=function() return motion end
  motion=pending(2,7)
  local interaction=action.new {
    name='interaction replaced by a route',limit=20,
    send=function() sends=sends+1 end,done=function() return done end,
    busy=function() return action.interacting(2,7) end,
  }
  interaction:tick(); t=40; interaction:tick(); t=400; interaction:tick()
  assert(interaction.waiting_from==400 and sends==1)
  motion={active=true,mode=3,pending_action=0,queued_action=0,pending_type=0,pending_id=0}
  t=440; assert(interaction:tick()=='pending' and interaction.waiting_from==400)
  t=840
  local state,why=interaction:tick()
  assert(state=='failed' and why=='no answer in 10 frames' and sends==1,
    'route movement replacing an interaction must not keep renewing its reply deadline')
  interaction:reset(); interaction:tick()
  t=880; motion=pending(2,7); interaction:tick()
  t=1800; motion=nil; done=true
  assert(interaction:tick()=='done','true completion still wins over expired or unavailable motion evidence')
end

charon, print, game = saved_charon, saved_print, saved_game
print('action execution budget regressions passed')
