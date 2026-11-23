-- Farming measurements follow observed intervals, not state tick completion.
local saved = {game=game,charon=charon,store=store,map=map,module=package.loaded['lib.leveling']}
local function fixture()
  local at, frame, writes = 0, 1, 0
  local kept = {['leveling.2.1.seconds']=1000,['leveling.2.1.experience']=999999}
  store={get=function(k)return kept[k]end,set=function(k,v)writes=writes+1;kept[k]=v end}
  charon={now=function()return at end,frame=function()return frame end}
  game={}
  package.loaded['lib.leveling']=nil
  local leveling=require 'lib.leveling'
  local me={id=1,name='Fixture',class='sorceress',difficulty=0,area=2,level=1,experience=0}
  local context=leveling.context(me,{variant='level12'},9,1)
  local function sample(active, xp, options)
    options=options or {}
    at,frame=at+(options.dt or 40),frame+(options.frames or 1)
    if options.at then at=options.at end
    me.experience=xp
    leveling.observe(me,active,active and (options.context or context) or nil)
  end
  local function total(area,level,what,ctx)
    leveling.flush()
    return kept[(ctx or context)..'.'..area..'.'..level..'.'..what] or 0
  end
  return leveling,me,context,sample,total,kept,function()return writes end
end

do
  local l,me,context,sample,total=fixture()
  sample(true,0);sample(true,9)
  assert(total(2,1,'experience')==9 and total(2,1,'seconds')==0.04,
    'combat on the first active interval is measured before any state return')
  me.level=2;sample(true,109)
  assert(total(2,1,'experience')==109 and total(2,1,'seconds')==0.08,
    'the level-up kill belongs to the previous level')
  sample(true,111);sample(false,114);sample(false,1000)
  assert(total(2,2,'experience')==5 and total(2,2,'seconds')==0.08,
    'exit/chicken closes the last same-area interval once; inactive time is excluded')
end
do
  local l,me,context,sample,total=fixture()
  sample(false,0);sample(true,100);sample(true,103)
  assert(total(2,1,'experience')==3 and total(2,1,'seconds')==0.04,
    'inactive to active does not retroactively credit XP or time')
  me.area=3;sample(true,1003);sample(true,1005)
  assert(total(2,1,'experience')==3 and total(3,1,'experience')==2,'area transitions exclude unknown exposure')
  me.id=2;sample(true,2005);sample(true,2008)
  assert(total(3,1,'experience')==5,'a new player does not inherit the interval')
  sample(true,3008,{dt=80,frames=2});sample(true,3010)
  assert(total(3,1,'experience')==7,'missed frames are not treated as continuous exposure')
  sample(true,4010,{at=1});sample(true,4011)
  assert(total(3,1,'experience')==8,'clock rollback starts a new baseline')
  sample(true,5011,{frames=2});sample(true,5013)
  assert(total(3,1,'experience')==10,'frame reset/gap is excluded even if clock advances40ms')
end
do
  local l,me,context,sample,total=fixture()
  sample(true,100);sample(true,90);sample(true,92)
  assert(total(2,1,'experience')==2 and total(2,1,'seconds')==0.08,'XP losses are never credited')
  l.end_game()
  sample(true,10000);sample(true,10001)
  assert(total(2,1,'experience')==3,'game teardown breaks continuity even with the same GUID')
end
do
  local l,me,context,sample,total=fixture()
  local other=l.context(me,{variant='level12'},9,2)
  sample(true,0);sample(true,5,{context=other});sample(true,7,{context=other})
  assert(total(2,1,'experience')==5 and total(2,1,'experience',other)==2,
    'a context switch closes the old interval before starting its new namespace')
end
do
  local l,me,context,sample,total,kept,writes=fixture()
  assert(l.measured_rate(2,1,context)==nil,'v1 measurements are not read')
  l.record(2,600,60,1,context)
  assert(writes()==2 and l.measured_rate(2,1,context)==600,'each interval is persisted before a script can stop or fail')
  local contexts={l.context(me,{variant='other'},9,1),l.context(me,{variant='level12'},9,2),
    l.context(me,{variant='level12'},10,1),l.context({class='sorceress',difficulty=1},{variant='level12'},9,1),
    l.context({class='amazon',difficulty=0},{variant='level12'},9,1)}
  for _,other in ipairs(contexts)do assert(l.measured_rate(2,1,other)==nil,'measurement contexts stay isolated')end
  assert(l.context(me,{},nil,nil)==l.context(me,{},0,nil),'nil/zero cast is a stable namespace')
  l.end_game();local count=writes();l.end_game()
  assert(writes()==count and l.measured_rate(2,1,context)==600,'audit flush/end-game never writes totals again')
  l.record(2,300,60,1,context)
  assert(l.measured_rate(2,1,context)==450,'audit deltas are not added to stored totals on query')
  l.flush();l.flush();assert(l.measured_rate(2,1,context)==450,'repeated audit flush does not duplicate totals')
  game=setmetatable({}, {__index=function()error('teardown queried game')end})
  l.end_game()
end
do
  local l,me,context,sample,total,kept,writes=fixture()
  sample(true,0);sample(true,12)
  local count=writes()
  assert(count==2,'completed observed interval is durable before audit flush')
  package.loaded['lib.leveling']=nil -- error/stop/reload skips on_game_end and loses audit-only locals
  local reloaded=require 'lib.leveling'
  reloaded.flush()
  assert(writes()==count and kept[context..'.2.1.experience']==12
    and kept[context..'.2.1.seconds']==0.04,'reload preserves previously observed totals without a teardown callback')
  reloaded.record(2,588,59.96,1,context)
  assert(reloaded.measured_rate(2,1,context)==600,'reloaded module queries durable totals exactly once')
  reloaded.flush();reloaded.flush()
  assert(reloaded.measured_rate(2,1,context)==600,'audit flush after reload cannot double persisted data')
end
do -- A shared objective ranks the same choices as individual queries.
  local function compare_passes(shared)
    local l,me,context,_,_,kept=fixture()
    local exits,info,reads=0,0,0
    local graph={[2]={3},[3]={2,4},[4]={5},[6]={4}}
    map={exits=function(id)
      exits=exits+1
      if id==5 or id>=41 then error('layout unavailable') end
      local out={}
      for i,target in ipairs(graph[id] or {}) do out[i]={level=target} end
      return out
    end}
    game.level_info=function(id)
      info=info+1
      return {monsters={10000+id},density=100,monster_level=id==6 and 20 or 1}
    end
    game.monster_info=function(id)
      return {min_life=2,max_life=4,experience=id-9995,level=1,resist={}}
    end
    game.level_name=function(id) return 'area'..id end
    local get=store.get
    store.get=function(k) reads=reads+1; return get(k) end
    kept[context..'.2.1.seconds']=70 -- a measured zero still overrides the prior
    kept[context..'.3.1.seconds'],kept[context..'.3.1.experience']=60,180
    local e=shared and l.new_evaluation() or nil
    local candidates={2,3,4,5,6}
    local here=l.hops_from(2,e)
    local options={
      {candidates=candidates,hops=here,spent={[3]=true},floor=20},
      {candidates=candidates,hops=here},
      {candidates=candidates,hops={[2]=4,[3]=3,[4]=2,[5]=3,[6]=2}},
      {candidates={41,42},hops={[41]=2,[42]=2},layout_unavailable=shared},
    }
    local results,build={},{element='lightning'}
    for i,opts in ipairs(options) do
      opts.context,opts.cast=context,9
      results[i]={l.choose(me,build,opts,e)}
    end
    return results,exits,info,reads
  end
  local baseline,old_exits,old_info,old_reads=compare_passes(false)
  local shared,exits,info,reads=compare_passes(true)
  for i,result in ipairs(baseline) do
    assert(result[1] and result[4],'every comparison must exercise a ranked candidate')
    for j=1,4 do assert(result[j]==shared[i][j],'shared objective changed a rank result') end
  end
  assert(exits<old_exits and info<old_info and reads<old_reads)
end
do -- Partial graphs retry failures, including on later decisions.
  local l=fixture()
  local counts, missing={},true
  map={exits=function(id)
    counts[id]=(counts[id] or 0)+1
    if id==2 and missing then error('temporarily unavailable') end
    if id<=2 or id==41 then return {{level=id+1}} end
    return {}
  end}
  local e=l.new_evaluation()
  assert(l.hops_from(1,e)[3]==nil and l.hops_from(1,e)[3]==nil)
  assert(counts[1]==1 and counts[2]==2,'successful adjacency is reused while failures retry')
  e=l.new_evaluation()
  assert(l.hops_from(1,e)[3]==nil and counts[1]==2 and counts[2]==3)
  missing=false
  local recovered=l.hops_from(1,e)
  assert(recovered[3]==2 and l.hops_from(1,l.new_evaluation())==recovered and counts[2]==4)
  assert(l.hops_from(41,e,true)[42]==nil and counts[41]==nil)
  local cached=l.hops_from(41)
  assert(l.hops_from(41,e,true)==cached and cached[42]==1 and counts[41]==1)
end
do -- Completed samples change only the paired timing quote.
  local l,me,context=fixture()
  local travel=require 'lib.travel'
  assert(not travel.leg_time_snapshot())
  local function row(game_id, frame, from, to, kind, seconds)
    return {game_id=game_id,end_frame=frame,from=from,to=to,kind=kind,elapsed_ms=seconds*1000}
  end
  local first=row(1,22,2,3,'warp',100)
  assert(travel.record_leg(first) and not travel.record_leg(first))
  local initial,initial_n=travel.leg_time_snapshot()
  assert(initial_n==1 and initial(2,3,'warp')==100 and not initial(2,4,'border'))
  assert(travel.record_leg(row(1,23,2,3,'warp',80)))
  assert(travel.record_leg(row(2,1,3,2,'warp',10))) -- the process bank outlives a reset
  assert(not travel.record_leg(row(1,24,9,8,'warp',1000)))
  assert(travel.record_leg(row(2,2,2,4,'border',10)))
  assert(travel.record_leg(row(2,3,6,7,'border',20)))
  assert(travel.record_leg(row(2,4,4,5,'warp',1)))
  local times,n=travel.leg_time_snapshot()
  assert(n==6 and initial(2,3,'warp')==100 and not initial(2,4,'border'))
  local time,source,count=times(2,3,'warp')
  assert(time==90 and source=='edge' and count==2 and times(3,2,'warp')==10)
  time,source,count=times(2,3,'border')
  assert(time==15 and source=='kind' and count==2,'directed samples must also match kind')

  local exits=0
  local graph={[2]={{level=3,kind='warp'},{level=4,kind='border'}},
    [3]={{level=2,kind='warp'},{level=5,kind='border'}},[4]={{level=5,kind='warp'}}}
  map={exits=function(area) exits=exits+1; return graph[area] or {} end}
  game.level_name=tostring
  l.prior=function() return 120,{monster_level=1} end
  for _,level in ipairs{3,4} do l.record(level,120,60,me.level,context) end
  local e=l.new_evaluation()
  local hops=l.hops_from(2,e)
  local before=exits
  local tie=l.route_time(hops,5,times,'foot',0)
  assert(tie.seconds==105 and tie.edge_hops==1 and tie.edge_samples==2
    and tie.kind_hops==1 and tie.kind_samples==2,'the timing quote must keep the first BFS path')
  local fallback=l.route_time(hops,4,initial,'foot',0)
  assert(fallback.seconds==40 and fallback.prior_hops==1 and fallback.edge_hops==0 and fallback.kind_hops==0)
  assert(l.route_time(hops,2,times,'waypoint',1,2).seconds==40)
  assert(not l.route_time({[5]=2},5,times,'foot',0),'a hop count alone cannot recover an origin route')
  assert(exits==before)

  local options={candidates={3,4},hops=hops,context=context}
  local legacy={l.choose(me,{element='lightning'},options,e)}
  assert(legacy[1]==3 and legacy[4]==120*360/400 and #legacy==4)
  before=exits
  options.time_quotes={[3]=l.route_time(hops,3,times,'foot',0),[4]=l.route_time(hops,4,times,'foot',0)}
  -- Use the same build object as the calibration cache.
  local with_time={l.choose(me,e.inputs.build,options,e)}
  for i=1,4 do assert(with_time[i]==legacy[i]) end
  local timed=with_time[5]
  assert(timed.best==4 and timed.score==120*180/190 and timed.rows[3].score==120*360/450)
  assert(timed.rows[4].kind=='measured' and timed.missing==0 and exits==before)
  options.time_quotes[3]=nil
  local still_legacy,_,_,_,partial=l.choose(me,e.inputs.build,options,e)
  assert(still_legacy==3 and partial.missing==1 and partial.rows[3]==nil and exits==before)
end
do -- Compact area priors match the original per-class loop and full ranking.
  local kept_value, kept_print = package.loaded['lib.value'], print
  local function trial(mode)
    package.loaded['lib.value']=nil
    local l,me,context,_,_,kept=fixture()
    local v=require 'lib.value'
    me.level=8
    local full, compact, logs, game_id=0,{},0,1
    local function row(level,min,max,xp,resist,ranged)
      return {level=level,min_life=min,max_life=max,experience=xp,resist={lightning=resist},ranged=ranged}
    end
    local classes={[1]=row(1,3,5,25,-20,false),[2]=row(14,17,20,100,17,false),
      [3]=row(1,1,1,10000,100,false),[4]=row(1,1,1,999,0,true),
      [6]=row(2,0,0,150,0,false),[10]=row(8,5,6,61,21,true)}
    local areas={[2]={1,2,3,4,5,6,10,1},[3]={10,2},[4]={3,4,5,6},[5]={1},[6]={}}
    game.level_info=function(id)
      return areas[id] and {monsters=areas[id],density=101,monster_level=id+3,waypoint=id==3}
    end
    game.level_name=function(id) return 'Area '..id end
    charon.game_id=function() return game_id end
    map={exits=function(id) return id<5 and {{level=id+1}} or {} end}
    print=function() logs=logs+1 end
    game.monster_info=function(id)
      full=full+1
      if not classes[id] then return end
      local info={name='Fixture',threat=10,missiles={{id=1,mode=4}}}
      for k,value in pairs(classes[id]) do info[k]=value end
      return info
    end
    game.missile_info=function() return {} end
    if mode=='compact' then
      game.monster_value=function(id)
        compact[id]=(compact[id] or 0)+1
        return classes[id]
      end
    elseif mode=='legacy' then
      v.area=function(id,element,player_level,cast,level_info)
        local info=(level_info or game.level_info)(id)
        if not info or #info.monsters==0 then return nil end
        local xp,life,count=0,0,0
        for _, class in ipairs(info.monsters) do
          local experience,effective=v.kill(class,element,player_level)
          local kind=v.monster(class)
          if effective<math.huge and not (kind and v.shooter_class(class)) then
            if cast and cast>0 then effective=math.max(effective,cast) end
            xp,life,count=xp+experience,life+effective,count+1
          end
        end
        if count==0 then return nil end
        return {experience_per_damage=xp/life,density=info.density*count/#info.monsters,
          monster_level=info.monster_level,waypoint=info.waypoint,monsters=count}
      end
    end
    local result={}
    for _,element in ipairs{'lightning','physical'} do
      for _,level in ipairs{8,26} do
        for _,cast in ipairs{0,23.5} do
          for id=2,7 do
            result[#result+1]=v.area(id,element,level,cast) or false
          end
        end
      end
    end
    assert(result[1].monsters==4 and result[1].density==50.5 and result[3]==false and result[5]==false)
    assert(result[7].experience_per_damage<result[1].experience_per_damage)
    kept[context..'.3.8.seconds'],kept[context..'.3.8.experience']=60,180
    local ops={candidates={2,3,4,5,6},hops={ [2]=0,[3]=1,[4]=2,[5]=3,[6]=4 },cast=23.5,context=context}
    local build={element='lightning'}
    local eval=l.new_evaluation()
    result[#result+1]={l.choose(me,build,ops,eval)}
    ops.spent={[3]=true}
    result[#result+1]={l.choose(me,build,ops,eval)}
    assert(result[#result][4] and result[#result-1][4])
    if mode=='compact' then
      assert(full==0 and logs==0,'area priors must not awaken full diagnostics')
      for _,id in ipairs{1,2,3,4,5,6,10} do assert(compact[id]==1,'one lookup per class, including absent') end
      assert(v.resist(1,'lightning')==-20 and v.kill(1,'lightning')==25 and v.monster(1).threat==10)
      assert(full==1 and logs==2,'the first direct encounter still emits full class and missile diagnostics once')
      game_id=2 -- New game, potentially another difficulty, in a retained host.
      classes[1]=row(1,3,5,50,-20,false)
      assert(v.area(5,'lightning').experience_per_damage==50/(4/1.2) and compact[1]==2)
    else
      assert(full==7 and logs==12)
    end
    return result
  end
  local baseline=trial('legacy')
  for _,mode in ipairs{'compact','fallback'} do
    local result=trial(mode)
    assert(#result==#baseline)
    for i,expected in ipairs(baseline) do
      if expected then
        for k,value in pairs(expected) do assert(result[i][k]==value,mode..' area/rank field '..k) end
        for k in pairs(result[i]) do assert(expected[k]~=nil) end
      else assert(result[i]==false) end
    end
  end
  package.loaded['lib.value'],print=kept_value,kept_print
end
game,charon,store,map=saved.game,saved.charon,saved.store,saved.map
package.loaded['lib.leveling']=saved.module
print('leveling interval checks passed')
