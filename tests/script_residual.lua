-- A residual over the programmed combat network: nothing until trained, then
-- exactly the added units and no more (lib/residual.lua).
package.path='scripts/?.lua;'..package.path
local backend=dofile('tests/policy_reference.lua')
package.loaded['lib.residual']=nil
local residual=require 'lib.residual'
local weights=require 'lib.combat_weights'
local inputs,hidden=#weights.features,#weights.b1
assert(#weights.units==hidden,'every programmed unit is named')
assert(#weights.residual>=1,'the artifact names residual directions')

-- No residual, or one of zeros, is the programmed weights themselves.
for _,spec in ipairs({nil,'','exposure=0','exposure=0,tempo=0'}) do
  local played,theta,label=residual.apply(weights,spec)
  assert(played==weights and label==weights.version,'an empty residual plays the programmed table itself')
  assert(type(theta)=='table')
end

-- Random rows: the programmed network, the same with every direction added at
-- zero, and with a residual, scored by the backend the test runs against.
local seed=12345
local function random()
  seed=(seed*1103515245+12345)%2147483648
  return seed/2147483648
end
local rows={}
for r=1,64 do
  local row={}
  for i=1,inputs do row[i]=(random()<.3) and 0 or random() end
  rows[r]=row
end
local _,base=backend.rank(backend.compile(weights),rows)
local zero=residual.extend(weights,{})
assert(#zero.b1==hidden+#weights.residual and zero.version==weights.version)
local _,same=backend.rank(backend.compile(zero),rows)
for r=1,#rows do
  assert(same[r]==base[r],string.format('row %d: zero residual changed the score (%.17g against %.17g)',r,same[r],base[r]))
end

-- A residual adds exactly its weight times its direction's ReLU.
local theta={exposure=3,tempo=-1.5,move=.25}
local played,_,label=residual.apply(weights,'exposure=3,tempo=-1.5,move=0.25')
assert(label=='combat-v5+exposure=3,tempo=-1.5,move=0.25','label in artifact order: '..label)
local _,scores=backend.rank(backend.compile(played),rows)
local index={}
for i,name in ipairs(weights.features) do index[name]=i end
for r,row in ipairs(rows) do
  local expected=base[r]
  for _,d in ipairs(weights.residual) do
    local z=d.bias
    for i=1,inputs do z=z+d.w1[i]*row[i] end
    expected=expected+(theta[d.name] or 0)*math.max(0,z)
  end
  assert(math.abs(scores[r]-expected)<1e-9,'row '..r..': residual is not the sum of its units')
end
assert(played.w1~=weights.w1 and #weights.b1==hidden,'the programmed table is not touched')

-- What it refuses: unknown names, values outside the box, unreadable text.
local function refuses(spec,pattern)
  local ok,err=pcall(residual.apply,weights,spec)
  assert(not ok and tostring(err):find(pattern,1,true),tostring(spec)..': '..tostring(err))
end
refuses('nonsense=1','no residual direction named nonsense')
refuses('exposure=11','outside its bound')
refuses('exposure=1,exposure=2','given twice')
refuses('exposure=abc','cannot read')
refuses('exposure=1e999','not a finite number')
assert(residual.parse(' exposure = -2 , move=.5 ').exposure==-2,'spaces around pairs are allowed')
print('residual regressions passed')
