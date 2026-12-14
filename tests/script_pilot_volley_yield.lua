-- Check the native Yield network against the combat policy's measured landing
-- curve and the specialised evaluator used at all candidate firing positions.
package.path = 'scripts/?.lua;' .. package.path
dofile('tests/policy_reference.lua')
local network = require 'lib.bolt_yield_weights'
local residual = require 'lib.residual'
local incumbent = require('lib.neural_combat').volley_landing
local yield = require 'pilot.volley_yield'
local entry = {name='Charged Bolt', spread=2.5}
local boundary = {1.6, 2.5*0.78/0.47, 5.5, 5.5+(0.78-0.15)/0.22}
local distances = {0,1000}
for _, d in ipairs(boundary) do
  for _, delta in ipairs({-1e-12, 0, 1e-12}) do distances[#distances+1]=d+delta end
end
for i=1,3000 do distances[#distances+1]=i/100 end
table.sort(distances)
assert(yield.landing(incumbent, 'range_gain=0')==incumbent)
local directions = network.residual
for _,spec in ipairs({'', 'range_gain=0.04', 'point_blank_gain=-0.1',
    {range_gain=directions[1].bound,point_blank_gain=directions[2].bound},
    {range_gain=-directions[1].bound,point_blank_gain=-directions[2].bound}}) do
  local played = residual.apply(network, spec)
  local model = policy.compile(played)
  local landing = yield.landing(incumbent, spec)
  local previous = 1
  for first=1,#distances,64 do
    local batch = {}
    for j=first,math.min(first+63,#distances) do
      local d = distances[j]
      batch[#batch+1] = d<=1.6 and {0,1} or {math.min(1,network.plateau_distance/d),0}
    end
    local _, predicted = policy.rank(model,batch)
    for k, y in ipairs(predicted) do
      local d = distances[first+k-1]
      local share = landing(entry,d)
      assert(share>=0 and share<=1)
      assert(y>=-1e-14 and y<=previous+1e-14 and math.abs(y-share)<2e-14)
      previous=y
    end
  end
  assert(landing({name='Fire Bolt'},3)==1)
  local other={name='Charged Bolt',spread=3}
  assert(landing(other,6)==incumbent(other,6))
end
assert(not pcall(yield.landing,incumbent,'point_blank_gain=1'))
