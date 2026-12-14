-- Native physical-melee shadow model: validation, exact cases, and GC ownership.
local function rejects(fn)
    assert(not pcall(fn), 'expected validation failure')
end
local function near(value, expected)
    assert(math.abs(value - expected) < 1e-11, tostring(value) .. ' ~= ' .. tostring(expected))
end
local function attack()
    return {min = 1, max = 2, to_hit = 1, block = 0, critical = 0}
end
local function spec()
    return {max_life256 = 4 * 256, bin_width = 1 / 256, attacks = {attack()}}
end
local function result(model, life, events)
    return {policy.melee_risk(model, life, events)}
end
local risk_exact = policy.melee_risk_exact
do
    local p = {x=103.5,y=100.5,size_x=2}
    local s = {x=100,y=100,size_x=2,range=0,frames=8,seconds=1}
    local options, holding = policy.melee_steps(p,{s},14.1)
    assert(holding == 1 and #options > 0 and #options <= 24)
    near(options[1].gain,1-6/25)
    assert(options[1].exposure==0 and options[1].frames==6)
    local stay,step,added=policy.melee_leg(p,{s},14.1,options[1].x,options[1].y)
    assert(stay==1 and step==0 and added==false)
    stay,step,added=policy.melee_leg({x=107.5,y=100.5,size_x=2},{s},14.1,98,100)
    assert(stay==0 and step==1 and added==true)
    rejects(function() policy.melee_leg(p,{s},14.1,-1,10) end)
    rejects(function() policy.melee_leg(p,{s},14.1,100.5,101) end)
    rejects(function() policy.melee_leg(p,{s},14.1,1) end)
    rejects(function() policy.melee_leg(p,{false},14.1,1,2) end)
    assert(#policy.melee_steps(p,{},14.1)==0)
    rejects(function() policy.melee_steps(p,{[2]=s},14.1) end)
    rejects(function() policy.melee_steps(p,{s},0) end)
    rejects(function() policy.melee_steps(p,{s},0/0) end)
    rejects(function() policy.melee_steps(p,{false},14.1) end)
    for key,bad in pairs({x=100.5,y=-1,size_x=128,range=255,frames=17,seconds=-1}) do
        local saved = s[key]
        s[key] = bad
        rejects(function() policy.melee_steps(p,{s},14.1) end)
        rejects(function() policy.melee_leg(p,{s},14.1,110,100) end)
        s[key] = saved
    end
end
local function same(a, b)
    assert(#a == 4 and #b == 4)
    for i = 1, 4 do near(a[i], b[i]) end
end
local event = {{seconds = 0, attack = 1}}
local model = policy.compile_melee(spec())
assert(type(model) == 'userdata')
same(result(model, 4, event), {0, 0, 2.501953125, 2.501953125})
same(result(model, 4, {}), {0, 0, 4, 4})
do -- Same supplied state, with one source in contact only on one scenario's schedule.
    same({risk_exact(model, 640, {})}, {0, 0, 2.5, 2.5})
    local death, life = 127 / 256, (129 / 256) * (320 / 256)
    same({risk_exact(model, 640, event)}, {death, death, life, life})
    same({risk_exact(model, 640, {event[1], event[1]})}, {1, 1, 0, 0})
    same({risk_exact(model, 511, event)}, {1, 1, 0, 0})
    same({risk_exact(model, 512, event)}, {255 / 256, 255 / 256, 1 / 256, 1 / 256})
    same({risk_exact(model, 1024, event)}, result(model, 4, event))
end
local initial = spec()
initial.max_life256 = 512
same(result(policy.compile_melee(initial), 1, {}), {0, 0, 1, 511 / 256})
local fatal = spec()
fatal.max_life256 = 256
same(result(policy.compile_melee(fatal), 1, event), {1, 1, 0, 0})

local mixed = spec()
mixed.attacks[1].to_hit = .5
same(result(policy.compile_melee(mixed), 4, event), {0, 0, 3.2509765625, 3.2509765625})
mixed.attacks[1].block = 1
same(result(policy.compile_melee(mixed), 4, event), {0, 0, 4, 4})
local critical = spec()
critical.attacks[1].critical = 1
same(result(policy.compile_melee(critical), 4, event), {127 / 256, 127 / 256, .755859375, .755859375})
critical.flat_reduction = 1
same(result(policy.compile_melee(critical), 4, event), {0, 0, 2.00390625, 2.00390625})
local reduced = spec()
reduced.flat_reduction = 1
same(result(policy.compile_melee(reduced), 4, event), {0, 0, 3.501953125, 3.501953125})
reduced.flat_reduction, reduced.resistance = 0, 50
same(result(policy.compile_melee(reduced), 4, event), {0, 0, 3.251953125, 3.251953125})

local bank = spec()
bank.attacks[2] = attack()
bank.attacks[2].to_hit = 0
local compiled = policy.compile_melee(bank)
bank.attacks[1].to_hit = 0 -- Caller mutation cannot change the compiled bank.
local schedule = {{seconds = 0, attack = 2}, {seconds = 0, attack = 1}, {seconds = 1, attack = 2}}
for _ = 1, 20 do same(result(compiled, 4, schedule), result(model, 4, event)) end

local nan, infinity = 0 / 0, math.huge
do
    local function budgeted(allowance)
        local input = spec()
        input.max_ms = allowance
        return input
    end
    local function expired(value, reason, ...)
        assert(value == nil and reason == 'budget' and select('#', ...) == 0)
    end
    for _ = 1, 10 do expired(policy.compile_melee(budgeted(0))) end
    for _, rows in ipairs({{}, event}) do
        expired(risk_exact(model, 640, rows, 0))
        same({risk_exact(model, 640, rows, nil)}, {risk_exact(model, 640, rows)})
    end
    local allowed = budgeted(16)
    allowed.attacks[1].to_hit = 0
    allowed.max_life256 = 256
    local timed = policy.compile_melee(allowed)
    assert(type(timed) == 'userdata')
    same({risk_exact(timed, 256, event, 16)}, {0, 0, 1, 1})
    same({policy.melee_risk(timed, 1, event, 0)}, {0, 0, 1, 1})

    for _, bad in ipairs({false, '1', {}, nan, infinity, -infinity, -.01, 16.01}) do
        rejects(function() policy.compile_melee(budgeted(bad)) end)
        rejects(function() risk_exact(model, 640, event, bad) end)
    end
    rejects(function() risk_exact(model, 1025, event, 0) end)
    rejects(function() risk_exact(model, 640, {{seconds = 0, attack = 2}}, 0) end)
    rejects(function() risk_exact(model, 640, {{seconds = 1, attack = 1}, event[1]}, 0) end)
    rejects(function() risk_exact(model, 640, {[2] = event[1]}, 0) end)
    local invalid = budgeted(0)
    invalid.resistance = 50
    invalid.attacks[2] = {min = 4095, max = 4097, to_hit = 1, block = 0, critical = 0}
    local ok, err = pcall(policy.compile_melee, invalid)
    assert(not ok and err:find('damage percentage exceeds supported ordinary branch', 1, true), err)
    invalid.attacks[2] = nil
    invalid.flat_reduction = 2147483647
    rejects(function() policy.compile_melee(invalid) end)
    collectgarbage('collect')
    same({risk_exact(model, 640, {})}, {0, 0, 2.5, 2.5})
end
for _, bad in ipairs({false, 1, '1', {}}) do rejects(function() policy.compile_melee(bad) end) end
rejects(function() policy.compile_melee(nil) end)
for _, key in ipairs({'max_life256', 'bin_width', 'attacks'}) do
    local invalid = spec()
    invalid[key] = nil
    rejects(function() policy.compile_melee(invalid) end)
end
for _, value in ipairs({0, 255, 8388608, .5, nan, infinity, '1024'}) do
    local invalid = spec()
    invalid.max_life256 = value
    rejects(function() policy.compile_melee(invalid) end)
end
for _, value in ipairs({0, -1, .1, 3 / 256, 1 / 512, nan, infinity}) do
    local invalid = spec()
    invalid.bin_width = value
    rejects(function() policy.compile_melee(invalid) end)
end
for _, key in ipairs({'min', 'max', 'to_hit', 'block', 'critical'}) do
    local invalid = spec()
    invalid.attacks[1][key] = nil
    rejects(function() policy.compile_melee(invalid) end)
    for _, value in ipairs({nan, infinity, '1'}) do
        invalid = spec()
        invalid.attacks[1][key] = value
        rejects(function() policy.compile_melee(invalid) end)
    end
end
for _, key in ipairs({'min', 'max', 'flat_reduction', 'resistance'}) do
    for _, value in ipairs({.5, 2147483648, -2147483649}) do
        local invalid = spec()
        if key == 'min' or key == 'max' then invalid.attacks[1][key] = value else invalid[key] = value end
        rejects(function() policy.compile_melee(invalid) end)
    end
end
for _, key in ipairs({'to_hit', 'block', 'critical'}) do
    for _, value in ipairs({-.1, 1.1}) do
        local invalid = spec()
        invalid.attacks[1][key] = value
        rejects(function() policy.compile_melee(invalid) end)
    end
end
for _, rows in ipairs({{}, {[2] = attack()}, {attack(), extra = attack()}, {[1.5] = attack()}, {false}}) do
    local invalid = spec()
    invalid.attacks = rows
    rejects(function() policy.compile_melee(invalid) end)
end
local full = spec()
full.attacks = {}
for i = 1, 32 do full.attacks[i] = attack(); full.attacks[i].critical = .5 end
policy.compile_melee(full) -- Exactly 32 * 512 outcome work.
full.attacks[33] = attack()
rejects(function() policy.compile_melee(full) end)
full.attacks[33] = nil
for i = 1, 32 do full.attacks[i].to_hit = .5 end -- Adds one miss outcome per row.
rejects(function() policy.compile_melee(full) end)
local work = spec()
work.attacks[1].max = 65 -- Exactly 16384 raw outcomes.
policy.compile_melee(work)
work.attacks[1].max = 66
rejects(function() policy.compile_melee(work) end)
work.attacks[1].max = 65
work.attacks[2] = attack() -- Total budget, even though each row fits separately.
rejects(function() policy.compile_melee(work) end)
local states = spec()
states.max_life256 = 4350 -- Exactly 4096 transformed HP states.
policy.compile_melee(states)
states.max_life256 = 4351
rejects(function() policy.compile_melee(states) end)

for _, value in ipairs({0, -1, 1.5, 5, 32768, nan, infinity, '4'}) do
    rejects(function() policy.melee_risk(model, value, {}) end)
end
rejects(function() policy.melee_risk(model, nil, {}) end)
for _, value in ipairs({0, 255, 256.5, 1025, 8388608, nan, infinity, '256', false}) do
    rejects(function() risk_exact(model, value, {}) end)
end
rejects(function() risk_exact(model, nil, {}) end)
for _, rows in ipairs({false, {[2] = event[1]}, {event[1], extra = event[1]}, {[1.5] = event[1]}, {false}}) do
    rejects(function() policy.melee_risk(model, 4, rows) end)
    rejects(function() risk_exact(model, 256, rows) end)
end
rejects(function() policy.melee_risk(model, 4, nil) end)
for _, value in ipairs({-1, nan, infinity, '0'}) do
    rejects(function() policy.melee_risk(model, 4, {{seconds = value, attack = 1}}) end)
end
for _, value in ipairs({0, -1, 1.5, 2, nan, infinity, '1'}) do
    rejects(function() policy.melee_risk(model, 4, {{seconds = 0, attack = value}}) end)
end
rejects(function() policy.melee_risk(model, 4, {{seconds = 1, attack = 1}, {seconds = 0, attack = 1}}) end)
rejects(function() risk_exact(model, 256, {{seconds = 1, attack = 1}, {seconds = 0, attack = 1}}) end)
rejects(function() risk_exact(model, 256, {{seconds = 0, attack = 2}}) end)
local many = {}
for i = 1, 128 do many[i] = {seconds = i, attack = 2} end
same(result(compiled, 4, many), {0, 0, 4, 4})
same({risk_exact(compiled, 640, many)}, {0, 0, 2.5, 2.5})
many[129] = many[128]
rejects(function() policy.melee_risk(compiled, 4, many) end)
rejects(function() risk_exact(compiled, 640, many) end)

for _, foreign in ipairs({{}, false, newproxy(true)}) do
    rejects(function() policy.melee_risk(foreign, 4, {}) end)
end
rejects(function() policy.melee_risk(nil, 4, {}) end)
local metatable = debug.getmetatable(model)
local fake = newproxy(true)
debug.setmetatable(fake, metatable)
rejects(function() policy.melee_risk(fake, 4, {}) end)
metatable.__gc(fake) -- Foreign/partial payloads must not be freed.
if forged_melee then
    local copy = forged_melee(model)
    rejects(function() policy.melee_risk(copy, 4, {}) end)
    rejects(function() risk_exact(copy, 256, {}) end)
    metatable.__gc(copy)
end

-- Registry corruption must never attach an invalid metatable or hide ownership.
local registry, registryKey = debug.getregistry(), 'charon.policy.melee'
local savedMetatable, savedCollector = registry[registryKey], metatable.__gc
local function corruptRegistry(value)
    local victim = policy.compile_melee(spec())
    local copy = forged_melee and forged_melee(model)
    rawset(registry, registryKey, value)
    rejects(function() policy.compile_melee(spec()) end)
    rejects(function() policy.melee_risk(model, 4, event) end)
    if copy then savedCollector(copy) end
    savedCollector(victim)
    savedCollector(victim)
    rawset(registry, registryKey, savedMetatable)
    rejects(function() policy.melee_risk(victim, 4, event) end)
    same(result(model, 4, event), {0, 0, 2.501953125, 2.501953125})
end
for _, bad in ipairs({false, 7, {}, {__gc = function() end}}) do corruptRegistry(bad) end
corruptRegistry(nil)
local victim = policy.compile_melee(spec())
rawset(savedMetatable, '__gc', false)
rejects(function() policy.compile_melee(spec()) end)
savedCollector(victim)
savedCollector(victim)
rawset(savedMetatable, '__gc', savedCollector)
rejects(function() policy.melee_risk(victim, 4, event) end)
same(result(model, 4, event), {0, 0, 2.501953125, 2.501953125})

-- Finalizers may reenter a valid model and compile another bank during GC.
local finalized = 0
for _ = 1, 30 do
    local proxy = newproxy(true)
    getmetatable(proxy).__gc = function()
        same(result(model, 4, event), {0, 0, 2.501953125, 2.501953125})
        same({risk_exact(model, 640, {})}, {0, 0, 2.5, 2.5})
        local nested = policy.compile_melee(spec())
        same(result(nested, 4, {}), {0, 0, 4, 4})
        finalized = finalized + 1
    end
    proxy = nil
end
collectgarbage('collect')
assert(finalized == 30)
do -- Force GC at the binding's next allocating read, with the victim rooted as an argument.
    local victim = policy.compile_melee(spec())
    collectgarbage('collect')
    collectgarbage('stop')
    local old_step = collectgarbage('setstepmul', 0)
    local finalized_during_call = false
    local proxy = newproxy(true)
    getmetatable(proxy).__gc = function()
        savedCollector(victim)
        finalized_during_call = true
    end
    proxy = nil
    collectgarbage('restart')
    local ok, err = pcall(risk_exact, victim, 640, event)
    local finalized_on_read = finalized_during_call
    collectgarbage('setstepmul', old_step)
    assert(finalized_on_read and not ok and err:find('expected live melee model', 1, true))
end
local retired = policy.compile_melee(spec())
metatable.__gc(retired)
metatable.__gc(retired) -- Idempotent, including a later actual collection.
rejects(function() policy.melee_risk(retired, 4, event) end)
rejects(function() risk_exact(retired, 640, event) end)
rejects(function() risk_exact(retired, 640, event, 0) end)
retired = nil
for _ = 1, 20 do
    local invalid = spec()
    invalid.flat_reduction = 2147483647 -- Native failure after finalizer attachment.
    rejects(function() policy.compile_melee(invalid) end)
end
collectgarbage('collect')
same(result(model, 4, event), {0, 0, 2.501953125, 2.501953125})

local trap = setmetatable({}, {__index = function() error('metamethod called') end})
rejects(function() policy.compile_melee(trap) end)
rejects(function() policy.melee_risk(model, 4, {trap}) end)
local ok, message = pcall(risk_exact, model, 640, {trap})
assert(not ok and not message:find('metamethod called', 1, true))
return true
