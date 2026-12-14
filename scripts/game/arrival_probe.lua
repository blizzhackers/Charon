-- Diagnostic gamescript: idle in town and force GC reentrancy in arrival bindings.
-- Harness: -Game arrival_probe.lua -Finished bench.arrival_probe
if jit then jit.off() end -- trace compilation must not trigger a callback before the native call
-- Constructor callbacks may precede cache acquisition; this tests call-level invalidation.
local RADIUS = 3 -- small snapshot keeps the GC regression independent of search cost
local PROXIES = 512 -- retains finalizers after the one used to identify the finalize phase
local MAX_ATTEMPTS = 64 -- absence of the target callback is a failed test, never a pass
local PRIME_PER_TICK = 256 -- incremental GC preparation stays cooperative
local MAX_PRIME_STEPS = 200000 -- bound diagnostic setup; exhaustion cannot pass the test
local OPTIONS = {radius=RADIUS, speed=6, monsters={}} -- timing units only; sends no action
local PHASES = {'sample', 'info', 'create'}
local create, invalidate = map.arrival_field, map.invalidate
local hits = {sample=0, info=0, create=0}
local phase, attempt, mode = 1, 0, 'init'
local field, close, sample, info, x, y, active, finalizer_error
local old_pause, old_step
local max_release = 0
local finalized, prime_base, prime_steps = 0, 0, 0

local function finalize()
  finalized = finalized + 1
  if active == 'create' then
    hits.create = hits.create + 1
    local ok, reason = pcall(invalidate)
    if not ok then finalizer_error = reason end
  elseif active and field then
    hits[active] = hits[active] + 1
    local ok, elapsed = pcall(close, field)
    if not ok then finalizer_error = elapsed
    elseif elapsed > max_release then max_release = elapsed end
  end
end

local function queue_finalizers()
  collectgarbage('stop')
  prime_base, prime_steps = finalized, 0
  for _ = 1, PROXIES do
    local proxy = newproxy(true)
    getmetatable(proxy).__gc = finalize
  end
  -- Suppress automatic GC between ticks; the host's explicit step may advance priming.
end

local function release()
  if field then
    max_release = math.max(max_release, close(field))
    assert(close(field) >= 0, 'arrival_probe: repeated close failed')
    field = nil
  end
  collectgarbage('collect')
end

local function accepted(ok, result, kind)
  if not ok then
    assert(type(result) == 'string' and result:find('closed', 1, true),
      'arrival_probe: unexpected '..kind..' error: '..tostring(result))
    return
  end
  assert(type(result) == 'table', 'arrival_probe: missing '..kind..' result')
  if kind == 'sample' then
    assert(type(result.player_seconds) == 'number' and type(result.monster_seconds) == 'number'
      and type(result.wall_clearance) == 'number' and type(result.component) == 'number'
      and result.bounded and result.within_snapshot, 'arrival_probe: incomplete copied sample')
  else
    assert(type(result.frame) == 'number' and type(result.level) == 'number' and result.complete
      and type(result.width) == 'number' and type(result.construction_ms) == 'number',
      'arrival_probe: incomplete copied info')
  end
end

function tick()
  if mode == 'done' then return end
  local me = game.me()
  if not me then return end
  assert(me.in_town, 'arrival_probe: requires an idle town checkpoint')
  if mode == 'init' then
    assert(type(newproxy) == 'function' and type(create) == 'function', 'arrival_probe: APIs unavailable')
    store.set('bench.arrival_probe', nil)
    old_pause = collectgarbage('setpause', 0)
    old_step = collectgarbage('setstepmul', 1)
    mode = 'prepare'
  end
  if mode == 'prepare' then
    -- Warming is outside the constructor-test flag; only arrival_field is tested.
    map.rooms(me.area)
    if PHASES[phase] ~= 'create' then
      field = assert(create(OPTIONS))
      close, sample, info = field.close, field.sample, field.info
      local captured = info(field)
      x, y = captured.center_x, captured.center_y
      mode = 'compute'
      return
    end
    mode = 'trigger'
  end
  if mode == 'compute' then
    if field:step() then mode = 'trigger' end
    return
  end
  if mode ~= 'trigger' and mode ~= 'prime' then return end
  local kind = PHASES[phase]
  if mode == 'trigger' then
    -- Reserve the protected-call stack before arming allocating target calls.
    if kind == 'sample' then assert(pcall(sample, field, x, y))
    elseif kind == 'info' then assert(pcall(info, field))
    else
      local warmed, warm_field = pcall(create, OPTIONS)
      assert(warmed and warm_field, 'arrival_probe: constructor warm-up failed')
      warm_field:close()
    end
    collectgarbage('collect')
    queue_finalizers()
    mode = 'prime'
  end
  -- At stepmul=1 each step exits after a single finalizer (cost 100 > budget 10).
  -- Observing the first callback proves marking/sweeping finished, whatever heap size.
  for _ = 1, PRIME_PER_TICK do
    collectgarbage('step', 0)
    prime_steps = prime_steps + 1
    if finalized > prime_base then break end
    assert(prime_steps < MAX_PRIME_STEPS, 'arrival_probe: GC did not reach finalization within setup budget')
  end
  collectgarbage('stop')
  if finalized == prime_base then return end
  assert(finalized-prime_base < PROXIES, 'arrival_probe: no finalizers remain for target binding')
  -- Cached C functions and scalar arguments avoid allocations before the binding.
  active = kind
  collectgarbage('restart') -- only resets threshold; does not step LuaJIT's collector
  local ok, result, reason
  if kind == 'sample' then ok, result = pcall(sample, field, x, y)
  elseif kind == 'info' then ok, result = pcall(info, field)
  else ok, result, reason = pcall(create, OPTIONS) end
  active = nil
  collectgarbage('stop')
  assert(not finalizer_error, 'arrival_probe: finalizer failed: '..tostring(finalizer_error))
  attempt = attempt + 1
  if kind == 'create' then
    assert(ok, 'arrival_probe: constructor error: '..tostring(result))
    assert(type(result) == 'userdata' or (result == nil and reason == 'layout unavailable'),
      'arrival_probe: unexpected constructor result: '..tostring(reason))
    if result then field, close = result, result.close end
  else
    accepted(ok, result, kind)
    if hits[kind] > 0 then
      local readable = pcall(sample, field, x, y)
      assert(not readable, 'arrival_probe: finalizer did not close the field')
    end
  end
  release()
  if hits[kind] > 0 then
    print(string.format('arrival_probe: %s passed; %d callbacks during binding after %d attempts; GC primed in %d steps',
      kind, hits[kind], attempt, prime_steps))
    phase, attempt = phase + 1, 0
    if phase > #PHASES then
      collectgarbage('setpause', old_pause)
      collectgarbage('setstepmul', old_step)
      collectgarbage('restart')
      print(string.format('arrival_probe: all GC regressions passed; maximum release %.3f ms', max_release))
      store.set('bench.arrival_probe', 'probe passed')
      mode = 'done'
      return
    end
  else
    assert(attempt < MAX_ATTEMPTS, 'arrival_probe: no '..kind..' finalizer ran inside binding; acceptance not established')
  end
  mode = 'prepare'
end
