-- Supplied joint events only: no game reads, requests or policy selection.
local old_game,old_act=game,act
game=setmetatable({}, {__index=function() error('rollout read game state') end})
act=setmetatable({}, {__index=function() error('rollout issued an action') end})
local function effect(victim,loss,healing)
    return {victim=victim,loss256=loss,healing_before_loss256=healing}
end
local function distribution(effects)
    return {{probability=1,effects=effects or {}}}
end
local function event(frame,key,source,index,survives)
    return {frame=frame,key=key,source=source,distribution=index,survives_source_death=survives or false}
end
local function spec()
    return {actors={{id=11,life256=1024,max_life256=1024},{id=22,life256=256,max_life256=256},
        {id=33,life256=512,max_life256=512}},player=1,horizon=3,seed=123,samples=64,
        distributions={{{probability=0.5,effects={effect(2,256),effect(3,256)}},{probability=0.5,effects={}}},
            distribution{effect(1,256)},distribution{effect(1,256)}},
        events={event(0,1,nil,1),event(1,2,2,2),event(2,3,3,3)}}
end
local function rejects(change,match)
    local s=spec(); change(s)
    local ok,why=pcall(policy.rollout,s)
    assert(not ok,'expected rollout validation failure')
    if match then assert(tostring(why):find(match,1,true),tostring(why)) end
end
local function same(a,b,map)
    assert(#a.samples==#b.samples)
    for i,row in ipairs(a.samples) do
        assert(row.terminal_frame==b.samples[i].terminal_frame)
        for j,hp in ipairs(row.life256) do assert(hp==b.samples[i].life256[map and map[j] or j]) end
    end
end

local s=spec()
local result=policy.rollout(s)
assert(#result.samples==64 and result.work.actors==3 and result.work.distributions==3 and result.work.events==3
    and result.work.outcomes==4 and result.work.effects==4 and result.work.estimated_sample_work==896
    and result.work.event_visits==192)
for _,row in ipairs(result.samples) do
    assert(row.terminal_frame==3 and #row.life256==3)
    assert(row.life256[2]==0 and row.life256[3]==256 and row.life256[1]==768
        or row.life256[2]==256 and row.life256[3]==512 and row.life256[1]==512,
        'joint casualties must cancel only their own future attacks')
end
same(result,policy.rollout(s))
local reordered=spec()
reordered.actors[1],reordered.actors[3]=reordered.actors[3],reordered.actors[1]
reordered.player=3
local order={[1]=3,[2]=2,[3]=1}
for _,bank in ipairs(reordered.distributions) do
    for _,outcome in ipairs(bank) do for _,e in ipairs(outcome.effects) do e.victim=order[e.victim] end end
end
for _,e in ipairs(reordered.events) do if e.source then e.source=order[e.source] end end
same(result,policy.rollout(reordered),order)
reordered=spec(); reordered.distributions[1],reordered.distributions[3]=reordered.distributions[3],reordered.distributions[1]
for _,e in ipairs(reordered.events) do e.distribution=order[e.distribution] end
same(result,policy.rollout(reordered))

s=spec(); s.distributions={distribution{effect(1,1024),effect(2,256)},distribution{effect(1,-1024)}}
s.events={event(1,1,nil,1),event(2,2,nil,2)}
for _,row in ipairs(policy.rollout(s).samples) do
    assert(row.terminal_frame==1 and row.life256[1]==0 and row.life256[2]==0,
        'a joint event finishes atomically before player death stops the schedule')
end
s=spec(); s.actors[1].life256=0
for _,row in ipairs(policy.rollout(s).samples) do assert(row.terminal_frame==0 and row.life256[2]==256) end
s=spec(); s.actors[1].life256=257; s.distributions={distribution{effect(1,2)}}; s.events={event(1,1,nil,1)}
assert(policy.rollout(s).samples[1].life256[1]==0,'native fixed-point death occurs below 256, without HP rounding')
s=spec(); s.distributions={distribution{effect(2,256)},distribution{effect(1,256,128)}}
s.events={event(0,1,nil,1),event(1,2,2,2,true)}
assert(policy.rollout(s).samples[1].life256[1]==768,'an explicitly released event survives its source death')
s.actors[1].life256=768
assert(policy.rollout(s).samples[1].life256[1]==640,'healing precedes loss and clips at maximum life')

for _,change in ipairs{
    function(x) x.actors[1].id=1.5 end,
    function(x) x.actors[1].id=9007199254740992 end,
    function(x) x.actors[1].life256='1024' end,
    function(x) x.actors[1].life256=1 end,
    function(x) x.actors[1].max_life256=2147483648 end,
    function(x) x.actors[2].id=x.actors[1].id end,
    function(x) x.actors[2]=nil end,
    function(x) x.actors.extra=x.actors[1] end,
    function(x) x.player=0 end,
    function(x) x.player=true end,
    function(x) x.horizon=-1 end,
    function(x) x.horizon=4294967296 end,
    function(x) x.seed=math.huge end,
    function(x) x.samples=0 end,
    function(x) x.samples=257 end,
    function(x) x.samples='1' end,
    function(x) x.events[1].key=0/0 end,
    function(x) x.events[2].key=x.events[1].key end,
    function(x) x.events[1].source=false end,
    function(x) x.events[1].distribution=0 end,
    function(x) x.events[1].survives_source_death=nil end,
    function(x) x.events[1].survives_source_death=0 end,
    function(x) x.events[1].frame=2 end,
    function(x) x.events[3].frame=4 end,
    function(x) x.distributions[1][1].probability=math.huge end,
    function(x) x.distributions[1][1].effects[1].victim=4 end,
    function(x) x.distributions[1][1].effects[1].loss256=1.5 end,
    function(x) x.distributions[1][1].effects.extra={} end,
    function(x) x.distributions[1][1].effects[1].healing_before_loss256=-1 end,
} do rejects(change) end
rejects(function(x) x.distributions[1][1].probability=0.25 end,'sum to one')
rejects(function(x) x.distributions[4]={{probability=1,effects={}},{probability=0,effects={effect(1,0),effect(1,0)}}} end,
    'repeats a victim') -- unused zero-probability effects are still native-validated
rejects(function(x) x.distributions[4]={} end,'must have outcomes')
for _,case in ipairs{{'actors',33},{'distributions',129},{'events',257}} do
    rejects(function(x)
        local row=x[case[1]][1]; for i=1,case[2] do x[case[1]][i]=row end
    end)
end

-- Native physical expansion matches an explicit deterministic miss distribution.
s=spec(); s.distributions={{physical={victim=1,min=1,max=2,to_hit=0,block=0,critical=0}}}
s.events={event(1,1,2,1)}
local physical=policy.rollout(s)
s.distributions={distribution{effect(1,0)}}
same(physical,policy.rollout(s)); assert(physical.work.outcomes==1 and physical.work.effects==1)
s.distributions={{physical={victim=1,min=1,max=2,to_hit=1,block=0,critical=0}}}
physical=policy.rollout(s)
local explicit={}
for loss=256,511 do explicit[#explicit+1]={probability=1/256,effects={effect(1,loss)}} end
s.distributions={explicit}
same(physical,policy.rollout(s))
for _,change in ipairs{
    function(x) x.distributions[1].physical.min=1.5 end,
    function(x) x.distributions[1].physical.max=2147483647 end,
    function(x) x.distributions[1].physical.to_hit='1' end,
    function(x) x.distributions[1].physical.block=1.1 end,
    function(x) x.distributions[1].physical.critical=-0.1 end,
    function(x) x.distributions[1].physical.to_hit=1; x.distributions[1].physical.flat_reduction=2147483647 end,
    function(x) x.distributions[1][1]={probability=1,effects={}} end,
} do
    rejects(function(x)
        x.distributions={{physical={victim=1,min=1,max=2,to_hit=0,block=0,critical=0}}}
        change(x)
    end)
end
rejects(function(x)
    x.events={}; x.distributions={}
    for i=1,65 do x.distributions[i]={physical={victim=1,min=1,max=2,to_hit=0,block=0,critical=0}} end
end,'work budget')

-- The flat parse caps and expanded combined bank caps apply even without events.
local full={}; for i=1,16384 do full[i]={probability=i==1 and 1 or 0,effects={}} end
s=spec(); s.events={}; s.samples=1; s.distributions={full}
assert(policy.rollout(s).work.outcomes==16384)
full[16385]={probability=0,effects={}}
assert(not pcall(policy.rollout,s),'explicit outcome count must be bounded before copying')
full[16385]=nil
s.distributions[2]={physical={victim=1,min=1,max=2,to_hit=0,block=0,critical=0}}
assert(not pcall(policy.rollout,s),'physical expansion must share the total outcome cap with explicit rows')
s.actors={}; local effects={}
for i=1,32 do s.actors[i]={id=i,life256=256,max_life256=256}; effects[i]=effect(i,0) end
local effects_full={}
for i=1,2048 do effects_full[i]={probability=i==1 and 1 or 0,effects=effects} end
s.distributions={effects_full}
assert(policy.rollout(s).work.effects==65536)
s.distributions[2]={physical={victim=1,min=1,max=2,to_hit=0,block=0,critical=0}}
assert(not pcall(policy.rollout,s),'physical expansion must share the total effect cap with explicit rows')
local too_many={}; for i=1,65537 do too_many[i]=effect(1,0) end
s.distributions={distribution(too_many)}
assert(not pcall(policy.rollout,s),'explicit effects must be bounded before copying')
rejects(function(x)
    x.actors={}; local effects={}
    for i=1,32 do x.actors[i]={id=i,life256=256,max_life256=256}; effects[i]=effect(i,0) end
    x.distributions={distribution(effects)}; x.events={}; x.samples=256; x.horizon=300
    for i=1,256 do x.events[i]=event(i,i,nil,1) end
end,'primitive work limit')
s=spec(); s.events={event(4294967295,9007199254740991,nil,1)}; s.distributions={distribution()}
s.samples=1; s.seed=9007199254740991
s.actors[1].id=9007199254740991; s.horizon=4294967295
assert(policy.rollout(s).samples[1].terminal_frame==4294967295)
local inherited=0
local trap=setmetatable({}, {__index=function() inherited=inherited+1; error('inherited field read') end})
assert(not pcall(policy.rollout,trap) and inherited==0,'all spec fields must be read raw')
rejects(function(x) x.actors[1]=trap end)
rejects(function(x) x.distributions={{physical=trap}} end)
assert(inherited==0)
local finalized=0
for _=1,8 do
    local proxy=newproxy(true)
    getmetatable(proxy).__gc=function()
        local nested=spec(); nested.samples=1; nested.events={}; nested.distributions={}
        assert(policy.rollout(nested).samples[1].life256[1]==1024)
        finalized=finalized+1
    end
end
collectgarbage('collect')
assert(finalized==8,'GC finalizers can safely reenter a POD-scratch rollout')
game,act=old_game,old_act
print('joint rollout policy binding checks passed')
