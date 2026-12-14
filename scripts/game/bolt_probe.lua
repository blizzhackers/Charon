-- Harness: -Game bolt_probe.lua -Finished bench.bolt_probe; no requests to the game.
-- Synthetic contacts validate the live binding, not actual missile collisions.
local trials=0
local total_ms,maximum_ms=0,0
store.set('bench.bolt_probe',nil)
function tick()
  if store.get('bench.bolt_probe') then return end
  assert(game.me().in_town,'bolt probe requires idle town')
  assert(policy and policy.bolt_contacts,'native contacts unavailable')
  local kind=trials%4
  local from={x=7520,y=5060}
  local targets,count,expected={{x=7524,y=5060}},4,1
  if kind==1 then targets={{x=7524,y=5060},{x=7522,y=5060}}; expected=2
  elseif kind==2 then targets={from,from}; count=24
  elseif kind==3 then targets={{x=7530,y=5060}} end
  local started=charon.wall()
  local hits=policy.bolt_contacts(from,targets,count)
  local elapsed=charon.wall()-started
  total_ms,maximum_ms=total_ms+elapsed,math.max(maximum_ms,elapsed)
  assert(#hits==count)
  if kind<=1 then
    assert(hits[2].victim==expected and hits[2].distance==(kind==0 and 3 or 1))
    for i,hit in ipairs(hits) do if i~=2 then assert(hit.victim==nil) end end
  elseif kind==2 then
    for _,hit in ipairs(hits) do assert(hit.victim==1 and hit.distance==0) end
  else
    for _,hit in ipairs(hits) do assert(hit.victim==nil and hit.distance==nil) end
  end
  trials=trials+1
  if trials==256 then
    print(string.format('bolt-probe: passed %d synthetic live calls, mean_ms=%.6f max_ms=%.6f; no physical hit calibration',
      trials,total_ms/trials,maximum_ms))
    store.set('bench.bolt_probe','passed')
  end
end
