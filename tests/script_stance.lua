-- The rationing stance as a programmed network (lib/stance_weights.lua): it
-- must decide exactly as the rule it was written from, on whole numbers
-- everywhere and on the continuous inputs everywhere outside the steps'
-- 1/1000 rise; and a threshold shift must move the rule's threshold.
package.path='scripts/?.lua;'..package.path
local backend=dofile('tests/policy_reference.lua')
package.loaded['lib.residual']=nil
local residual=require 'lib.residual'
local weights=require 'lib.stance_weights'
assert(weights.version=='stance-v1')
local index={}
for i,name in ipairs(weights.features) do index[name]=i end

-- The rule as neural_combat.lua wrote it (RATION = { swings = 5, pack = 1,
-- harm = 0.15, plenty = 4, keep = 0.6, saved = 0.9 }), with thresholds that
-- a residual may move.
local function rule(s,shift)
  shift=shift or {}
  local keep=(s.saving and .9 or .6)+(shift.keep or 0)
  return s.potions<4+(shift.potions or 0) and s.pool<keep and s.blows<=5+(shift.swings or 0)
    and s.pack<=1 and s.harm<=.15+(shift.harm or 0)
end
local function row(s)
  local r={}
  r[index.potions]=math.min(s.potions,8)/8
  r[index.pool]=s.pool
  r[index.saving]=s.saving and 1 or 0
  r[index.blows]=math.min(s.blows,10)/10
  r[index.pack]=math.min(s.pack,4)/4
  r[index.harm]=math.min(s.harm,1)
  return r
end
local function decide(model,s)
  local _,scores=backend.rank(model,{row(s)})
  return scores[1]>4.5,scores[1]
end
local STEP=1/1000
local function near(x,t) return x<t and x>t-STEP-1e-12 end -- inside a rise, below its threshold

local function check(model,shift,label)
  local states,tested,banded=0,0,0
  for potions=0,9 do for blows=0,12 do for pack=0,5 do
    for _,saving in ipairs({false,true}) do
      for _,pool in ipairs({0,.2,.5,.599,.5995,.6,.601,.7,.89,.8995,.9,.95,1}) do
        for _,harm in ipairs({0,.1,.1495,.14995,.15,.1505,.2,.5,1}) do
          local s={potions=potions,pool=pool,saving=saving,blows=blows,pack=pack,harm=harm}
          local keep=(saving and .9 or .6)+(shift.keep or 0)
          states=states+1
          -- Inside the 1/1000 rise below the pool or harm threshold the network
          -- is not a step: those states are counted, not compared.
          local bearable=.15+(shift.harm or 0)
          if near(pool,keep) or (harm>bearable and harm<bearable+STEP+1e-12) then
            banded=banded+1
          else
            tested=tested+1
            local net,score=decide(model,s)
            assert(net==rule(s,shift),string.format('%s: potions=%d pool=%g saving=%s blows=%d pack=%d harm=%g: network %s (%.6f), rule %s',
              label,potions,pool,tostring(saving),blows,pack,harm,tostring(net),score,tostring(rule(s,shift))))
          end
        end
      end
    end
  end end end
  return states,tested,banded
end

local states,tested,banded=check(backend.compile(weights),{},'programmed')
-- A shift of nothing is the programmed network itself.
assert(residual.apply(weights,'keep=0,potions=0')==weights)
-- Every threshold moved, and the network still decides as the moved rule.
local shifts={potions=2,keep=.1,swings=-2,harm=.05}
local spec='potions=2,keep=0.1,swings=-2,harm=0.05'
local moved=residual.apply(weights,spec)
assert(moved~=weights and #moved.b1==#weights.b1,'a shift changes biases and adds no unit')
check(backend.compile(moved),shifts,'shifted')
-- Counts move by whole numbers only.
assert(not pcall(residual.apply,weights,'potions=1.5'),'a fractional count shift is refused')
print(string.format('stance network regressions passed (%d states, %d compared, %d inside a step rise)',states,tested,banded))

-- The progression gate: the build's level gate exactly, and a whole-level shift.
do
  package.loaded['lib.progression']=nil
  local kept_store=store
  store={get=function() return nil end}
  local progression=require 'lib.progression'
  for gate=8,14 do
    for level=1,30 do
      assert(progression.short({level=level},{progress_level=gate})==(level<gate),
        string.format('progression: level %d with gate %d',level,gate))
    end
  end
  assert(progression.short({level=3},{})==false,'a build without a gate has none')
  package.loaded['lib.progression']=nil
  store.get=function(key) return key=='train.progression' and 'levels=-2' or nil end
  progression=require 'lib.progression'
  for level=1,20 do
    assert(progression.short({level=level},{progress_level=12})==(level<10),'levels=-2 moves the gate to 10 ('..level..')')
  end
  package.loaded['lib.progression']=nil
  store=kept_store
  print('progression network regressions passed')
end
