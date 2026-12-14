-- Exercise campaign decisions with a synthetic act graph; no game launch.
-- The fixture's unknown areas are monster level 30; the level gate has its own cases below.
local gated_build = require('lib.builds').sorceress
-- The cases below hold for the rule that nothing which shoots is fought by
-- choice; the build's trial of the other (fight_shooters) has its own case.
gated_build.fight_shooters = false
local saved_enter_gap, saved_tower_prep = gated_build.enter_gap, gated_build.tower_prep
gated_build.enter_gap = nil
gated_build.tower_prep = true -- the optional Tower preparation is exercised here whether or not the build uses it
local saved_gold_farm = gated_build.gold_farm
gated_build.gold_farm = true -- likewise the gold detour
local saved_raven, saved_hireling = gated_build.blood_raven, gated_build.hireling
gated_build.blood_raven = nil -- Blood Raven has her own case below; the rest are about other things
gated_build.hireling = nil -- and so has the Rogue
local saved_follow_pay = gated_build.follow_pay
gated_build.follow_pay = false -- the route by level margin is exercised here; following the pay has its own cases below
local saved_by_gold = gated_build.players_by_gold
gated_build.players_by_gold = false -- likewise the hop-by-hop players rule; the count by gold has its own case below
local saved_act_ready = act.ready
act.ready = function() return false end -- travel restock is tested with explicit action readiness below
local saved = {}
local function replace(name, module)
  saved[name] = package.loaded[name]
  package.loaded[name] = module
end
local me = {name='RouteTest',class='sorceress',difficulty=0,level=1,area=2,in_town=false,
  x=0,y=0,gold=1000,stash_gold=0,experience=0,life=100,max_life=100}
local den, states, chosen, threats, route_goal, bot = false, nil, nil, 0, nil, nil
local data = {}
charon={now=function() return 10000 end,game_id=function() return 1 end}
store={get=function(k) return data[k] end,set=function(k,v) data[k]=v end}
game={me=function() return me end,ui=function() return false end,quest=function(id) return {completed=id==1 and den} end,
  unit=function() return nil end,monster_info=function() return nil end,state=function() return false end,
  players=function() return {supported=false} end,
  units=function() return {} end,items=function() return {} end,waypoints=function() return {} end,
  level_info=function(id) return {monster_level=({[2]=1,[3]=2,[25]=7})[id] or 30,name='area'..id} end,
  level_name=function(id) return 'area'..id end}
town={mercenary=function() return nil end,dead_mercenary=function() return nil end}
local fighter={kills=0,off_build=function() return false end,disengage=require('lib.combat').disengage,
  projected_health_percent=require('lib.combat').projected_health_percent,
  known_skills=function() return {['Static Field']={base_level=1,level=1}} end,
  observe_missiles=function() end,
  ground_clear=function() return true end,
  monsters=function() return {} end,
  threat=function() threats=threats+1 end,hostiles=function() return {} end,
  upkeep=function() end,buff=function() return false end,stuck=function() return false end,out_of_mana=function() return false end,winning=function() return false end,dry=function() return false end,pack_lethality=function() return 0 end,dodge=function() return false end,is_pinned=function() return false end}
local trip={mover={},to=function(self,goal) chosen=goal end,tick=function() return 'moving' end,
  release_plan=function() end,observe_leg=function() end,discard_leg_resume=function() end}
replace('lib.fsm',{new=function(_,s)
  states=s
  bot={state='decide',data={},is=function(self,state) return self.state==state end,
    go=function(self,state) self.state=state end,tick=function() end}
  return bot
end})
replace('lib.combat',{new=function(_,options)
  assert(options==nil,'the campaign must use the sole neural combat policy without an opt-in')
  fighter.neural={version='fixture'}
  return fighter
end})
local travel_options
replace('lib.travel',{new=function(options) travel_options=options or travel_options; return trip end,
  leg_time_snapshot=function() end,route=function(from,to)
  route_goal=to
  if from==to then return {} end
  if to==8 then return {{to=8}} end
  if to==37 then return {{to=3},{to=4},{to=5},{to=6},{to=37}} end
  return {{to=to}}
end})
local approach={follow=require('lib.move').follow}
-- (`beside`: where to stand next to what fills its own subtile; here, one subtile west of it.)
replace('lib.move',{new=function() return approach end,beside=function(x,y) return {x=x-1,y=y} end})
local reward_talks,last_order,last_wanted=0,nil,nil
local service_needed, service_tick = false, nil
local service={new=function(wanted,order) last_order,last_wanted=order,wanted; return {needs=function() return service_needed end,
  tick=function() if service_tick then service_tick() end; return 'done' end,talk=function(_,_,name)
    assert(name=='Akara'); reward_talks=reward_talks+1; return {}
  end} end}
service.scrolls=function() return 0 end
replace('lib.services',service)
replace('lib.stamina',{upkeep=function() end,walk=function() return false end})
local loot_checks, container_checks, quick_grabs = 0, 0, 0
local container_status = 'done'
local safe_approach = false
pack_used = 0 -- cells of her pack in use, for the case of a full one
replace('lib.loot',{new=function() return {
  nearby=function() return false end,
  approach=function(self,player)
    loot_checks=loot_checks+1
    if type(safe_approach)=='function' then return safe_approach(self,player) end
    return safe_approach
  end,
  grab=function() quick_grabs=quick_grabs+1; return true end,
} end,
  sellable=function(item) return item.code=='jav' end,used_cells=function() return pack_used or 0 end,SUPPLIES={vps=4,yps=2}})
replace('lib.containers',{new=function() return {tick=function(_,_,admit)
  if admit then container_checks=container_checks+1; return container_status end
  return 'done'
end} end})
local gear_offer, gear_candidate -- what lib/gear's plan and candidate answer in a case that sets them
-- (`adds` on an item of a case is the levels it adds to her attack; the scales take the most.)
replace('lib.gear',{new=function() return {plan=function() return gear_offer end,
    candidate=function(_,_,item) return gear_candidate ~= nil and gear_candidate(item) or false end,
    sheet=function() return {base={}} end,
    read=function(_,item) return {skill={[38]=item.adds or 0}} end,
    scales=function() return function(item,best)
      if (item.adds or 0)>0 and (not best or item.adds>best.adds) then return {item=item,gain='damage',adds=item.adds} end
    end end} end,
  room=function() return true end,free_cell=function() return 0,0 end,wearable=function(item) return item.gear==true end})
local exploration_stub
replace('lib.explore',{new=function()
  local explorer=exploration_stub or {}
  explorer.observe=explorer.observe or function() end
  return explorer
end})
local candidates, no_farm
require('lib.leveling')
replace('lib.leveling',{hops_from=function() return {[2]=1,[3]=1,[17]=2,[18]=3} end,
  choose=function(_,_,options) candidates=options.candidates; if not no_farm then return candidates[1],'test' end end,
  prior=function() return 1 end})
for _,name in ipairs({'context','observe','record','flush','end_game','measured_rate','new_evaluation','route_witness'}) do
  package.loaded['lib.leveling'][name]=saved['lib.leveling'][name]
end
dofile('scripts/game/act1.lua')
assert(last_order[1]=='mp','campaign mana stock must precede optional stamina purchases')
assert(last_wanted.tsc==1,'a town portal scroll is wanted on every visit, before the Den as after it')
me.class='barbarian'
dofile('scripts/game/act1.lua')
assert(last_order[1]=='hp','non-spell builds must retain healing-first purchases')
me.class='sorceress'
dofile('scripts/game/act1.lua')
local function machine()
  return {data={quests_synced=true,waypoints_synced=true,town_done=true,
    sync_wp_mover=approach,ride_mover=approach,portal_mover=approach,andariel_mover=approach,corpse_mover=approach},
    elapsed=function() return 0 end}
end
do
  local old_now,old_act,old_ui,old_revision=charon.now,act,game.ui,game.quest_revision
  local t,revision,panel,requests=10000,11,false,{}
  charon.now=function() return t end
  game.ui=function(name) assert(name=='quests'); return panel end
  game.quest_revision=function() return revision end
  act={quest_log=function(open)
    assert(type(open)=='boolean','quest panel requests must have a boolean desired state')
    requests[#requests+1]=open
    return open or panel==false
  end}
  local function fresh()
    local m=machine(); local started=t
    m.elapsed=function() return t-started end
    states.sync_quests.enter(m)
    assert(not m.data.quests_synced,'synchronization must discard any earlier ready flag')
    return m
  end
  local function step(m,ms)
    t=t+(ms or 40)
    local before=#requests
    local state=states.sync_quests.tick(m)
    assert(#requests-before<=1,'quest synchronization must act at most once per tick')
    return state
  end
  local m=fresh()
  step(m); assert(requests[#requests]==true,'a closed quest panel must be opened without an NPC trip')
  panel=true
  step(m); assert(#requests==1 and not m.data.quests_synced,'opening the panel is not a reply acknowledgement')
  revision=revision+1 -- A valid fresh reply may contain exactly the same quest bits.
  step(m); assert(requests[#requests]==false and not m.data.quests_synced,'acknowledgement must close the panel before continuing')
  step(m); assert(#requests==2 and not m.data.quests_synced,'a pending close must not finish or close the panel again')
  panel=false
  assert(step(m)=='decide' and m.data.quests_synced,'unchanged quest bits still synchronize after a fresh record arrives')

  panel=true; requests={}; m=fresh()
  step(m); assert(requests[1]==false,'an already-open panel must close before requesting another record')
  panel=false
  step(m); assert(#requests==1,'native quest-panel reopen debounce must be respected')
  step(m,250); assert(requests[2]==true,'reopen after the native debounce must request a fresh record')
  panel=true; revision=revision+1
  step(m); assert(requests[3]==false and not m.data.quests_synced,'an existing panel must still receive a new acknowledgement')
  panel=false
  assert(step(m)=='decide' and m.data.quests_synced)

  requests={}; m=fresh()
  step(m)
  for _=1,2 do step(m,1000); step(m) end
  assert(#requests==3,'a failed quest open should retry at most three times')
  step(m,1000); assert(#requests==3 and not m.data.quests_synced)
  assert(step(m,10001)=='save_exit' and not m.data.quests_synced,
    'a failed request must reset the game instead of trusting stale quest bits')

  requests={}; m=fresh(); step(m); panel=true
  assert(step(m,10001)==nil and requests[2]==false and not m.data.quests_synced,
    'a missing reply must close an open quest panel before resetting')
  panel=false
  assert(step(m)=='save_exit' and not m.data.quests_synced)
  requests={}; panel=false; m=fresh(); step(m); panel=true
  assert(step(m,10001)==nil and requests[2]==false)
  assert(step(m,440)=='failed' and panel and #requests==2 and not m.data.quests_synced,
    'an unanswered timeout close fails explicitly instead of save/exiting with an unproved panel close')
  local original_log=act.quest_log
  local refusals=3; requests={}; panel=false; m=fresh()
  act.quest_log=function(want)
    requests[#requests+1]=want
    if want and refusals>0 then refusals=refusals-1; return false end
    panel=want; return true
  end
  for _=1,3 do
    assert(step(m)==nil and m.data.quest_sync.phase=='prepare' and m.data.quest_sync.attempts==0,
      'native reopen debounce is readiness, not an issued refresh or exhausted attempt')
  end
  assert(step(m)==nil and m.data.quest_sync.phase=='waiting' and m.data.quest_sync.attempts==1)
  revision=revision+1; assert(step(m)=='decide' and not panel and m.data.quests_synced)

  local function no_panel() error('a direct refresh must leave the user quest panel alone') end
  game.ui,act.quest_log=no_panel,no_panel
  act.request_quest_refresh=function(...)
    assert(select('#',...)==0)
    requests[#requests+1]='refresh'
  end
  panel=true; requests={}; m=fresh()
  revision=revision+1 -- A record received before the send cannot settle this synchronization.
  assert(step(m)==nil and #requests==1 and m.data.quest_sync.revision==revision)
  assert(step(m)==nil and #requests==1 and not m.data.quests_synced)
  assert(step(m,1000)==nil and #requests==1 and not m.data.quests_synced)
  revision=revision+1 -- A delayed reply arrives before the scheduled retry is dispatched.
  assert(step(m)=='decide' and #requests==1 and m.data.quests_synced and not m.data.panel_close and panel)

  requests={}; m=fresh(); step(m)
  for attempt=2,3 do
    assert(step(m,1000)==nil and #requests==attempt-1)
    assert(step(m)==nil and #requests==attempt and m.data.quest_sync.attempts==attempt)
  end
  assert(step(m,1000)==nil and #requests==3 and not m.data.quests_synced)
  assert(step(m,10001)=='save_exit' and #requests==3 and not m.data.quests_synced and not m.data.panel_close and panel,
    'a direct timeout must neither trust stale bits nor try to close an open user panel')
  act.quest_log=original_log
  charon.now,act,game.ui,game.quest_revision=old_now,old_act,old_ui,old_revision
end

do
  local m=machine()
  chosen=nil
  assert(states.decide.tick(m)=='travel' and chosen==8,
    'the sorceress heads for the Den at level 1: same monster level as the Moor, and denser')
  states.farm.enter(m)
  assert(#candidates==1 and candidates[1]==2,'leveling before the Den quest must stay in Blood Moor')
  me.level=2; chosen=nil
  assert(states.decide.tick(machine())=='travel' and chosen==8,'Den must be entered at level 2')
  threats=0
  assert(states.farm.tick(m)=='decide' and threats==0,'ding must stop farming before another fight')
end
do
  den=true; me.level=3; chosen=nil
  assert(states.decide.tick(machine())=='travel' and chosen==3,
    'completed Den must allow forward travel without the old level-12 or area-level gate')
  me.level=8; chosen=nil
  assert(states.decide.tick(machine())=='travel' and chosen==3,
    'an incomplete optional Countess quest must not divert a supplied character')
  me.in_town=true; me.area=1; chosen=nil
  assert(states.decide.tick(machine())=='travel','sorceress must not stop to hire a Rogue')
end
do -- reward credit, fresh unchanged records and every panel continuation need client proof
  local old_data=data; data={}
  local kept={now=charon.now,ui=game.ui,quest=game.quest,revision=game.quest_revision,dialog=town.dialog,
    dismiss=town.dismiss,close=town.close,key=act.key,log=act.quest_log,new=service.new,town=me.in_town,area=me.area}
  local t,revision,menu,quests,dialog=20000,10,true,false,'speech'
  local completed,talks,closes,dismisses,logs=false,0,0,0,{}
  local npc={id=148}
  charon.now=function() return t end
  game.ui=function(name) return name=='npc_menu' and menu or name=='quests' and quests end
  game.quest_revision=function() return revision end
  game.quest=function() return {completed=completed,reward_pending=not completed} end
  town.dialog=function(current) assert(current==npc); return dialog end
  town.dismiss=function(current) assert(current==npc); dismisses=dismisses+1; return false end
  town.close=function() closes=closes+1 end
  act.quest_log=function(want)
    assert(not menu and dialog~='speech','NPC speech and menu must settle before requesting quest records')
    logs[#logs+1]=want
  end
  service.new=function() return {tick=function() return 'done' end,needs=function() return false end,
    talk=function() talks=talks+1; return npc end} end
  me.in_town,me.area=true,1
  local after_shop=machine()
  assert(states.town.tick(after_shop)=='sync_quests' and after_shop.data.town_done and talks==0)
  local request=act.request_quest_refresh
  local refreshes=0
  act.request_quest_refresh=function() refreshes=refreshes+1 end
  states.sync_quests.enter(after_shop)
  assert(states.sync_quests.tick(after_shop)==nil and refreshes==1 and talks==0)
  completed=true; revision=revision+1
  assert(states.sync_quests.tick(after_shop)=='decide' and after_shop.data.quests_synced and talks==0,
    'Akara can award the point during town services before the full quest record arrives')
  assert(states.town.tick(machine())=='decide','the confirmed reward requires no further town refresh')
  act.request_quest_refresh=request
  completed=false
  local m=machine()
  assert(states.den_reward.tick(m)==nil and dismisses==1 and #logs==0 and not m.data.den_reward_tried)
  town.dismiss=function(current)
    assert(current==npc); dismisses=dismisses+1
    return dismisses>=4 -- first lines are still in the native wall-time debounce
  end
  for _=1,5 do
    t=t+200; assert(states.den_reward.tick(m)==nil and #logs==0 and closes==0 and m.data.panel_close,
      'debounce refusals and a successful dismissal that advances another speech line retain ownership')
  end
  assert(dismisses==6 and not m.data.den_reward_tried,'every active chained line is serviced without a one-shot timeout')
  dialog='menu'; t=t+40; assert(states.den_reward.tick(m)==nil and closes==1 and #logs==0)
  t=t+40; assert(states.den_reward.tick(m)==nil and closes==1 and #logs==0,'queued NPC close cannot release reward ownership')
  menu=false; dialog=nil; t=t+40
  assert(states.den_reward.tick(m)==nil and #logs==0,'confirmed NPC closure is a separate menu tick')
  t=t+40
  assert(states.den_reward.tick(m)==nil and logs[1]==true and talks==1,'lagged quest bits request freshness without talking again')
  quests=true; t=t+40
  assert(states.den_reward.tick(m)==nil and #logs==1 and not m.data.den_reward_tried)
  revision=revision+1; completed=true; t=t+40
  assert(states.den_reward.tick(m)==nil and logs[2]==false and not m.data.den_reward_tried)
  t=t+40; assert(states.den_reward.tick(m)==nil and #logs==2,'quest closure is proved before reported credit')
  quests=false; t=t+40
  assert(states.den_reward.tick(m)=='decide' and m.data.den_reward_tried and m.data.quests_synced)
  -- Completed credit cannot bypass speech arriving after its earlier close was proved.
  completed,menu,dialog,logs=true,true,'menu',{}; m=machine(); states.den_reward.tick(m)
  menu=false; dialog=nil; t=t+40; states.den_reward.tick(m)
  assert(m.data.reward.closed and not m.data.den_reward_tried)
  dialog='speech'; local postproof_dismiss=0
  town.dismiss=function(current) assert(current==npc); postproof_dismiss=postproof_dismiss+1; return postproof_dismiss>=3 end
  for _=1,5 do
    t=t+40; assert(states.den_reward.tick(m)==nil and #logs==0 and not m.data.den_reward_tried,
      'new speech after a proven close is pumped before credit can finish the reward')
  end
  dialog='menu'; menu=true; t=t+40; states.den_reward.tick(m)
  menu=false; dialog=nil; t=t+40; states.den_reward.tick(m)
  t=t+40; assert(states.den_reward.tick(m)=='decide' and m.data.den_reward_tried)
  -- The same re-observation holds after a fresh quest request is already outstanding.
  completed,menu,dialog,logs=false,true,'menu',{}; quests=false; m=machine(); states.den_reward.tick(m)
  menu=false; dialog=nil; t=t+40; states.den_reward.tick(m)
  t=t+40; states.den_reward.tick(m); quests=true
  assert(#logs==1 and m.data.reward.refresh)
  dialog='speech'; postproof_dismiss=0; completed=true; revision=revision+1
  for _=1,5 do
    t=t+40; assert(states.den_reward.tick(m)==nil and #logs==1 and not m.data.den_reward_tried,
      'a fresh completed record cannot open/close another panel or finish behind newly observed NPC speech')
  end
  dialog='menu'; menu=true; t=t+40; states.den_reward.tick(m)
  menu=false; dialog=nil; t=t+40; states.den_reward.tick(m)
  assert(#logs==1,'new NPC closure has its own menu tick before pending refresh resumes')
  t=t+40; states.den_reward.tick(m)
  assert(#logs==2 and logs[2]==false and m.data.panel_close.kind=='quests')
  -- Another NPC menu while quest close is pending cannot overwrite or bypass that request.
  local quest_close=m.data.panel_close.action
  menu=true; dialog='menu'; t=t+40
  assert(states.den_reward.tick(m)==nil and m.data.panel_close.action==quest_close and not m.data.den_reward_tried)
  quests=false; t=t+40
  assert(states.den_reward.tick(m)==nil and quest_close.state=='done' and not m.data.den_reward_tried)
  t=t+40; states.den_reward.tick(m)
  assert(m.data.panel_close and m.data.panel_close.kind=='npc')
  menu=false; dialog=nil; t=t+40; states.den_reward.tick(m)
  t=t+40
  assert(states.den_reward.tick(m)=='decide' and m.data.den_reward_tried and #logs==2,
    'all currently observed NPC generations and the exact quest close settle before reward continuation')
  -- Late same-speaker speech supersedes an already-sent local menu close, retaining the overall job.
  completed,menu,dialog,logs=false,true,'menu',{}; m=machine()
  local before_closes=closes
  assert(states.den_reward.tick(m)==nil and closes==before_closes+1)
  local old_close=m.data.panel_close.action
  dialog='speech'; local late_dismiss=0
  town.dismiss=function(current) assert(current==npc); late_dismiss=late_dismiss+1; return late_dismiss>=4 end
  for _=1,12 do
    t=t+40; assert(states.den_reward.tick(m)==nil and #logs==0 and closes==before_closes+1 and m.data.panel_close,
      'late debounce and chained lines cannot expire the previous local panel generation')
  end
  assert(old_close.state=='failed' and old_close.why:find('interrupted',1,true) and late_dismiss==12)
  dialog='menu'; t=t+40
  assert(states.den_reward.tick(m)==nil and closes==before_closes+2,'the subsequent menu gets its own close operation')
  menu=false; dialog=nil; t=t+40
  assert(states.den_reward.tick(m)==nil and #logs==0)
  completed=true; t=t+40
  assert(states.den_reward.tick(m)=='decide' and m.data.den_reward_tried,'overall reward ownership survives the dialog phase change')
  -- Speech cannot hide a local menu close that the client already proves completed.
  completed,menu,dialog,logs=false,true,'menu',{}; m=machine(); states.den_reward.tick(m)
  old_close=m.data.panel_close.action; menu=false; dialog='speech'; t=t+40
  assert(states.den_reward.tick(m)==nil and old_close.state=='done' and m.data.panel_close and #logs==0)
  -- A freshly delivered but unchanged record fails explicitly, never marks the reward reported.
  completed,menu,dialog,logs=false,true,'menu',{}
  npc={id=150}; m=machine(); before_closes=closes
  assert(states.raven_reward.tick(m)==nil and closes==before_closes+1)
  menu=false; dialog=nil; t=t+40; states.raven_reward.tick(m)
  t=t+40; states.raven_reward.tick(m)
  quests=true; revision=revision+1; t=t+40; states.raven_reward.tick(m)
  quests=false; t=t+40
  local state,why=states.raven_reward.tick(m)
  assert(state=='save_exit' and why:find('unconfirmed in the fresh quest record',1,true)
    and not m.data.raven_reward_tried,'menu ownership and fresh unchanged quest bits cannot prove a reward')
  -- Completed credit delivered by an earlier services conversation needs no extra point delta or refresh.
  completed,menu,dialog,logs=true,true,'menu',{}; npc={id=148}; m=machine()
  assert(states.den_reward.tick(m)==nil)
  menu=false; dialog=nil; t=t+40
  assert(states.den_reward.tick(m)==nil and #logs==0)
  t=t+40; assert(states.den_reward.tick(m)=='decide' and m.data.den_reward_tried and #logs==0)
  for _,timeout in ipairs{false,true} do
    completed,menu,dialog,logs=false,true,'menu',{}; quests=false; m=machine()
    states.den_reward.tick(m)
    menu=false; dialog=nil; t=t+40; states.den_reward.tick(m)
    t=t+40; states.den_reward.tick(m); quests=true
    if timeout then t=t+10001 else revision=revision+1; t=t+40 end
    assert(states.den_reward.tick(m)==nil and logs[#logs]==false)
    t=t+440; state,why=states.den_reward.tick(m)
    assert(state=='save_exit' and why:find('panel closure failed',1,true) and quests and not m.data.den_reward_tried,
      'refused quest closure propagates failure both after a fresh record and during timeout cleanup')
  end
  quests=false
  -- Synchronous native closure still cannot open a different panel in that menu tick.
  completed,menu,dialog,logs=false,true,'menu',{}; m=machine()
  local async_close=town.close
  town.close=function() closes=closes+1; menu=false; dialog=nil end
  assert(states.den_reward.tick(m)==nil and #logs==0 and m.data.reward.closed)
  t=t+40; assert(states.den_reward.tick(m)==nil and logs[1]==true)
  town.close=async_close
  completed,menu,dialog,logs=false,true,'menu',{}; m=machine()
  assert(states.den_reward.tick(m)==nil)
  t=t+440; state,why=states.den_reward.tick(m)
  assert(state=='save_exit' and why:find('panel closure failed',1,true) and #logs==0 and not m.data.den_reward_tried,
    'an unanswered NPC close cannot be treated as reward completion or open another panel')
  local old_talk=service.new
  service.new=function() return {tick=function() return 'done' end,talk=function() return nil end} end
  states.town.tick(machine()); m=machine(); states.den_reward.enter(m)
  t=t+30001; state,why=states.den_reward.tick(m)
  assert(state=='save_exit' and why:find('not reached',1,true),'the pre-request NPC approach budget remains finite')
  service.new=old_talk
  -- Ordinary waypoint continuation waits for a delayed close, sends once, and fails finitely if refused.
  local waypoint=true; local keys=0
  game.ui=function(name) return name=='waypoint' and waypoint end
  act.key=function(key) assert(key==27); keys=keys+1 end
  local old_waypoints=game.waypoints; game.waypoints=function() return {[3]=true} end
  m=machine(); states.sync_waypoints.enter(m)
  assert(states.sync_waypoints.tick(m)==nil and keys==1 and m.data.panel_close)
  t=t+200; assert(states.sync_waypoints.tick(m)==nil and keys==1)
  waypoint=false; t=t+40; assert(states.sync_waypoints.tick(m)=='decide' and keys==1)
  waypoint=true; m=machine(); states.sync_waypoints.enter(m); states.sync_waypoints.tick(m)
  t=t+440; state,why=states.sync_waypoints.tick(m)
  assert(state=='failed' and why:find('panel closure failed',1,true) and m.data.panel_close and keys==2)
  game.waypoints=old_waypoints
  charon.now,game.ui,game.quest,game.quest_revision=kept.now,kept.ui,kept.quest,kept.revision
  town.dialog,town.dismiss,town.close,act.key,act.quest_log=kept.dialog,kept.dismiss,kept.close,kept.key,kept.log
  service.new=kept.new; states.town.tick(machine())
  me.in_town,me.area=kept.town,kept.area
  data=old_data
end
do
  me.area=8; den=true
  service.portal_scrolls=function() return 1 end
  local m=machine()
  assert(states.clear.tick(m)=='portal_heal' and m.data.portal_town_only,
    'completed Den should portal to town without planning a return to the cleared cave')
  states.portal_heal.enter(m)
  me.in_town=true; me.area=1
  game.state=function() return false end
  town.close=function() end
  states.portal_heal.tick(m)
  assert(reward_talks==1,'healthy, stocked Den returns must still talk to Akara for the skill point')
  assert(states.portal_heal.tick(m)==nil,'reward observation occurs on its own tick after NPC closure')
  assert(states.portal_heal.tick(m)=='decide','quest return must stay in town after services finish')
end
do
  local level_info, waypoints, items, route = game.level_info, game.waypoints, game.items, package.loaded['lib.travel'].route
  me.level=7; me.area=1; me.in_town=true; me.gold=0
  game.level_info=function(id) return {monster_level=({[2]=1,[3]=2,[4]=4,[25]=7})[id] or 30} end
  game.waypoints=function() return {[3]=true} end
  package.loaded['lib.travel'].route=function(from,to)
    if to==37 then return {{to=2},{to=3},{to=4},{to=37}} end
    return route(from,to)
  end
  for count=0,1 do
    game.items=function()
      return count==1 and {{code='mp1',location='belt'}} or {}
    end
    local m=machine()
    assert(states.decide.tick(m)=='farm','zero or one mana reserve must recover before starting the Tower')
    m.data.farm_commit={area=4,mode='gold'}
    states.farm.enter(m)
    assert(m.data.farm_area~=4,'dry recovery abandons an older farm outside staff range')
    assert(#candidates>0,'poor characters need a reachable recovery area')
    for _,area in ipairs(candidates) do
      assert(game.level_info(area).monster_level<=2,'dry recovery must stay where staff melee is allowed')
    end
  end
  game.items=function() return {{code='mp1',location='belt'},{code='mp1',location='belt'}} end
  assert(states.decide.tick(machine())=='farm','an underfunded bolt sorceress must not spend recovery potions on a Tower detour')
  me.class='barbarian'
  assert(states.decide.tick(machine())=='travel' and chosen==25,'other builds retain the supplied Countess option')
  me.class='sorceress'
  game.items=function() return {} end
  me.in_town=false; me.area=21
  local m=machine(); states.portal_heal.enter(m)
  me.in_town=true; me.area=1; me.gold=0
  assert(states.portal_heal.tick(m)=='decide' and m.data.town_done,
    'an underfunded restock must not return through a hard-area portal')
  assert(data['act1.RouteTest.gold_farm'],'an underfunded restock requests resource recovery')
  me.gold=360
  assert(states.portal_heal.tick(m)=='save_exit',
    'failed purchases with six affordable potions must reset instead of clearing recovery and resuming hard travel')
  me.gold=0
  game.items=function() return {{code='mp1',location='belt'},{code='mp1',location='belt'}} end
  assert(states.portal_heal.tick(m)=='decide',
    'active recovery with two carried potions must not return through a hard-area portal before reaching six')
  game.items=function() return {} end
  me.gold=360
  states.farm.enter(machine())
  for _,area in ipairs(candidates) do
    assert(game.level_info(area).monster_level<=2,'unspent cash cannot replace a missing carried reserve')
  end
  me.gold=0; me.in_town=false; me.area=2
  game.level_info,game.waypoints,game.items,package.loaded['lib.travel'].route=level_info,waypoints,items,route
end
do
  local items, level_info, route = game.items, game.level_info, package.loaded['lib.travel'].route
  den=true; me.area=2; me.in_town=false; me.gold=0
  data['act1.RouteTest.gold_farm']=true
  local carried=2
  game.items=function()
    local result={}
    for i=1,carried do result[i]={code='mp1',location='belt'} end
    return result
  end
  game.level_info=function(id) return {monster_level=id==4 and 4 or 1} end
  local m=machine(); states.farm.enter(m)
  m.data.farm_area=4; m.data.farm_commit={area=4,mode='gold'}
  carried=1; threats=0; chosen=nil
  assert(states.farm.tick(m)=='decide' and not m.data.farm_commit,
    'spending the last travel reserve must abandon a farm outside staff range')
  assert(threats==0 and chosen==nil,'dry recovery must replan before fighting or travelling')
  carried=0; me.gold=360
  assert(states.decide.tick(machine())=='retreat', 'cash for six potions must trigger shopping before forward travel')
  assert(data['act1.RouteTest.gold_farm'],'affordable potions must not clear recovery without carried stock')
  m=machine(); m.data.farm_area=2
  assert(states.farm.tick(m)=='retreat','affordable farm proceeds must be converted into carried potions')
  package.loaded['lib.travel'].route=function(from,to)
    if to==1 then return {{to=3},{to=1}} end
    return route(from,to)
  end
  assert(states.farm.tick(m)=='save_exit','distant recovery proceeds must return through a fresh game')
  package.loaded['lib.travel'].route=route
  me.in_town=true; me.area=1
  m=machine(); m.data.town_done=nil
  assert(states.decide.tick(m)=='town','unspent recovery cash in town must request a service visit')
  m.data.town_done=true
  assert(states.decide.tick(m)=='save_exit','a completed visit with unspent recovery cash must reset instead of looping')
  carried=6; me.gold=0
  assert(states.decide.tick(machine())=='travel' and not data['act1.RouteTest.gold_farm'],
    'six carried potions must end recovery and resume forward progression')
  me.in_town=false; me.area=2
  game.items,game.level_info=items,level_info
end
do
  me.in_town=false; me.area=2; data['act1.RouteTest.gold_farm']=true; me.gold=0
  local m=machine(); states.farm.enter(m)
  for _,area in ipairs(candidates) do assert(area~=17 and area~=18,'resource planning must exclude burial/crypt detours') end
  no_farm=true; m=machine(); states.farm.enter(m)
  assert(states.farm.tick(m)=='save_exit','exhausted resource areas must restart instead of cycling decide/farm')
end
do
  me.alive=true; me.can_act=true; me.id=1; me.mode=1
  game.ready=function() return true end
  fighter.out_of_mana=function() return true end
  fighter.threat=function(_,_,_,accept)
    local straggler={id=100,x=10,y=0,life_percent=100}
    if not accept or accept(straggler) then return straggler end
  end
  bot.state='travel'
  tick()
  assert(bot.state=='travel','a skipped travel target must not trigger an early mana retreat')
  assert(fighter.melee_ok,'poor early characters must retain their melee fallback')
  me.gold=120; tick()
  assert(fighter.melee_ok and fighter.elite_reserve,
    'the gold for a scroll and little after it is no reason to leave the fight: the staff, and her last potions for elites')
  me.gold=480; tick()
  assert(not fighter.melee_ok and fighter.elite_reserve==false,'with the gold to stock up she restocks, and drinks what she has')
  me.gold=0
end
do
  local observed
  fighter.out_of_mana=function() return false end
  fighter.threat=function(_,_,_,accept) observed=accept end
  trip.hop={from=2}; trip.mover={path={{x=10,y=0}},index=1}
  bot.state='travel'; me.area=2
  fighter.out_of_mana=function() return true end
  tick()
  assert(observed and observed({x=8,y=1}), 'fight an ordinary forward blocker before running into it')
  for _,flag in ipairs{'unique','superunique','boss','champion','minion'} do
    assert(observed({x=-8,y=0,[flag]=true}), 'fight a nearby rear '..flag..' during travel')
  end
  assert(observed({x=-4,y=0}), 'fight close ordinary enemies even behind the route')
  assert(not observed({x=-8,y=0}) and not observed({x=8,y=6}), 'do not chase rear or lateral stragglers')
  local old_pack=fighter.pack_lethality
  fighter.pack_lethality=function() return 0.5 end
  assert(not observed({x=-8,y=0,unique=true}) and not observed({x=8,y=6,champion=true}),
    'an elite whose pack would take half our life is not sought out on the way')
  assert(observed({x=-4,y=0,unique=true}) and observed({x=8,y=1,unique=true}),
    'the same elite is still fought when it is on us or in the way')
  fighter.pack_lethality=old_pack
  fighter.out_of_mana=function() return false end
  trip.hop=nil
end
do
  local original_threat, original_hostiles, original_trip = fighter.threat, fighter.hostiles, trip.tick
  local advances = 0
  fighter.threat=function() return nil end -- rear enemies deliberately skipped by travel
  fighter.hostiles=function() return {{id=50,x=-8,y=0}} end
  trip.tick=function() advances=advances+1; return 'moving' end
  me.in_town=false; me.area=2; fighter.target_id=nil
  loot_checks,container_checks=0,0
  states.travel.tick(machine())
  assert(advances==1 and loot_checks==1 and container_checks==0,
    'a declined safe-loot approach must keep travel moving past skipped threats without opening barrels')
  fighter.hostiles=function() return {} end
  states.travel.tick(machine())
  assert(advances==2 and loot_checks==2 and container_checks==1,
    'travel resumes loot and container checks once nearby threats are gone')
  container_status='deferred'
  states.travel.tick(machine())
  assert(advances==3 and container_checks==2,'container yield lets the current travel owner tick')
  container_status='opening'
  states.travel.tick(machine())
  assert(advances==3 and container_checks==3,'owned container work still uses the reflex tick')
  container_status='done'
  do -- with nothing to fight with, the walk goes on past what stands near
    local fought,old_fight,old_dry,old_melee=0,fighter.fight,fighter.dry,fighter.melee_ok
    fighter.melee_ok=false -- not an area for staff hits
    fighter.fight=function() fought=fought+1; return 'fighting' end
    fighter.threat=function() return {id=51,x=3,y=0} end
    fighter.hostiles=function() return {{id=51,x=3,y=0}} end
    fighter.dry=function() return true end
    local before=advances
    states.travel.tick(machine())
    assert(fought==0 and advances==before+1,'a dry traveller keeps moving instead of standing among monsters')
    fighter.dry=function() return false end
    states.travel.tick(machine())
    assert(fought==1 and advances==before+1,'with mana the same monster is fought')
    fighter.fight,fighter.dry,fighter.melee_ok=old_fight,old_dry,old_melee
  end
  fighter.threat,fighter.hostiles,trip.tick=original_threat,original_hostiles,original_trip
end
do -- a retained elite while mending is released, never fought by the no-threat cleanup
  local old={threat=fighter.threat,hostiles=fighter.hostiles,monsters=fighter.monsters,mending=fighter.mending,
    fight=fighter.fight,disengage=fighter.disengage,trip=trip.tick,through=trip.mover.through,
    state=game.state,unit=game.unit,waypoints=game.waypoints,act=act,den=den,den_level=gated_build.den_level,
    gold_farm=data['act1.RouteTest.gold_farm']}
  local old_me={}; for key,value in pairs(me) do old_me[key]=value end
  local enemy={id=49,x=17593.5,y=5118.5,champion=true,alive=true}
  local moves,released,fought={},0,0
  me.id,me.area,me.in_town,me.level,me.x,me.y,me.life,me.max_life=1,29,false,1,17588.352,5122.507,101,128
  den=false; data['act1.RouteTest.gold_farm']=nil
  gated_build.den_level=2 -- keep this fixture's en-route farm active
  game.state=function(_,_,state) return state==100 end
  game.unit=function(kind,id) assert(kind=='monster' and id==49); return enemy end
  game.waypoints=function() return {[29]=true} end
  fighter.monsters=function() return {enemy} end
  fighter.hostiles=function(_,_,radius) return radius==12 and {enemy} or {} end
  fighter.mending=saved['lib.combat'].mending
  fighter.threat=saved['lib.combat'].threat
  fighter.fight=function() fought=fought+1; act.move(17585,5123); return 'fighting' end
  fighter.disengage=function(self,observed)
    released=released+1; assert(observed==enemy,'cleanup must supply the current retained-target observation')
    return old.disengage(self,observed)
  end
  act={move=function(x,y) moves[#moves+1]={x=x,y=y}; return true end}
  trip.mover.through=true -- avoidance does not need to steer this fixture
  trip.tick=function() act.move(17591,5112); return 'moving' end
  states.corpse.enter(machine()) -- release any prior explorer; this case is travelling to a farm
  fighter.target_id,fighter.target_life,fighter.target_progress=49,12.5,9000
  fighter.plan,fighter.escape_progress,fighter.resting={x=17585,y=5123},{at=9000},true
  fighter.neural.wait_at,fighter.neural.wait_target=9000,49
  local m=machine(); m.data.farm_area=35; m.data.spent={}
  assert(states.farm.tick(m)==nil and released==1 and fought==0 and #moves==1
    and moves[1].x==17591 and moves[1].y==5112,
    'mending with no eligible threat must release once and emit only the farm route movement')
  assert(not fighter.target_id and not fighter.plan and not fighter.escape_progress and not fighter.resting,
    'the released target must not retain a combat movement owner')
  fighter.threat,fighter.hostiles,fighter.monsters,fighter.mending=old.threat,old.hostiles,old.monsters,old.mending
  fighter.fight,fighter.disengage,trip.tick,trip.mover.through=old.fight,old.disengage,old.trip,old.through
  game.state,game.unit,game.waypoints,act,den=old.state,old.unit,old.waypoints,old.act,old.den
  gated_build.den_level=old.den_level
  data['act1.RouteTest.gold_farm']=old.gold_farm
  for key in pairs(me) do me[key]=nil end; for key,value in pairs(old_me) do me[key]=value end
end

do
  data['act1.RouteTest.gold_farm']=true; me.area=2; me.gold=0
  no_farm=false
  local m=machine(); states.farm.enter(m)
  m.data.farm_area=2; m.data.farm_supply=0; m.data.farm_gain_at=-80000
  assert(states.farm.tick(m)=='decide' and m.data.spent[2], 'unproductive resource sweeps must end after 90 s')
  m=machine(); states.farm.enter(m); m.data.farm_area=2
  game.items=function() return {{code='jav',location='container',page=0}} end
  assert(states.farm.tick(m)=='retreat', 'recovery loot should be sold without finishing the sweep')
  game.items=function() return {} end
end
do
  local saved_map=map
  local original_threat,original_hostiles=fighter.threat,fighter.hostiles
  me.area=37; me.in_town=false
  game.units=function() return {{id=200,class_id=156,alive=true,x=10,y=0}} end
  service.prepare_antidote=function() return true end -- pending/refused item request
  local fought,accept,sight_checks=0,nil,0
  map={line_of_sight=function(x,y,tx,ty)
    assert(x==me.x and y==me.y and tx==10 and ty==0,'boss visibility must use current positions')
    sight_checks=sight_checks+1; return true
  end}
  fighter.fight=function(_,_,radius,filter,focus_id)
    fought=fought+1; accept=filter
    assert(radius==40 and focus_id==200,'visible Andariel must be the explicit combat focus')
  end
  states.andariel.tick(machine())
  assert(fought==1,'pending antidote acknowledgement must not suspend boss combat')
  assert(sight_checks==1 and accept,'visible Andariel must engage with a target filter')
  assert(accept({id=200,x=10,y=0}),'Andariel must remain an accepted target beyond blocker range')
  assert(accept({id=201,x=3,y=4}),'immediate blockers within five subtiles must remain accepted')
  assert(not accept({id=202,x=6,y=0}),'distant trash must not distract from the boss')
  do -- her company goes first: no forced focus while any of it is near
    local kept_fight,kept_hostiles,kept_sight,kept_fought,focus=fighter.fight,fighter.hostiles,sight_checks,fought,false
    fighter.hostiles=function() return {{id=203,x=8,y=0}} end
    local kept_threat=fighter.threat
    fighter.threat=function(_,_,_,filter) local near={id=203,x=8,y=0}; return filter(near) and near or nil end
    local wide
    fighter.fight=function(_,_,_,filter,focus_id) wide,focus=filter,focus_id end
    states.andariel.tick(machine())
    assert(focus==nil and wide({id=203,x=8,y=0}) and not wide({id=200,x=10,y=0}) and wide({id=204,x=20,y=0})
      and not wide({id=205,x=45,y=0}),
      'with company she can fight near, it is fought and the boss is left for last')
    fighter.threat=function() return nil end
    states.andariel.tick(machine())
    assert(focus==200 and wide({id=200,x=10,y=0}),'with none of it left to fight, she is singled out')
    fighter.threat=kept_threat
    fighter.fight,fighter.hostiles,sight_checks,fought=kept_fight,kept_hostiles,kept_sight,kept_fought
  end
  do -- seen from the way in, she is met back along it rather than in her hall
    local kept_fight,kept_sight,kept_to,kept_tick,kept_x=fighter.fight,sight_checks,approach.to,approach.tick,me.x
    local fights,walk=0,nil
    fighter.fight=function() fights=fights+1 end
    approach.to=function(self,x,y) walk={x=x,y=y}; self.x,self.y,self.status=x,y,'moving' end
    approach.tick=function() return 'moving' end
    local m=machine()
    m.data.andariel_trail={{x=-18,y=0},{x=-9,y=0},{x=0,y=0}}
    states.andariel.tick(m); states.andariel.tick(m)
    assert(fights==0 and walk and walk.x==-18 and walk.y==0 and not m.data.lured,
      'the first sight of Andariel starts the walk back along the approach')
    me.x=-17
    states.andariel.tick(m)
    assert(fights==1 and m.data.lured,'at the meeting place the fight is taken')
    me.x=kept_x
    states.andariel.tick(m)
    assert(fights==2,'the walk back is made once')
    fighter.fight,sight_checks,approach.to,approach.tick=kept_fight,kept_sight,kept_to,kept_tick
  end
  map.line_of_sight=function() sight_checks=sight_checks+1; return false end
  map.presets=function() return {{type='monster',class_id=156,x=10,y=0}} end
  fighter.threat=function() return nil end
  fighter.hostiles=function() return {} end
  local moved=0
  approach.tick=function() return 'done' end
  approach.to=function(_,x,y) assert(x==10 and y==0); moved=moved+1 end
  states.andariel.tick(machine())
  assert(sight_checks==2,'boss visibility must be checked again on each tick')
  assert(fought==1 and moved==1,'an obscured boss must use the lair approach instead of stalling in combat')
  fighter.threat=function() return {id=201,x=3,y=4} end
  fighter.fight=function(_,_,radius) assert(radius==40); fought=fought+1 end -- (her level is cleared on the way in: everything within eight tiles)
  states.andariel.tick(machine())
  assert(fought==2 and moved==1,'an obscured boss must still allow nearby reflex combat before approaching')
  fighter.threat,fighter.hostiles=original_threat,original_hostiles
  map=saved_map
end
do
  local old_units,old_quest,old_items=game.units,game.quest,game.items
  local old_area,old_gold=me.area,me.gold
  local old_request,old_revision,old_log=act.request_quest_refresh,game.quest_revision,act.quest_log
  local requests,revision=0,19
  act.request_quest_refresh=function() requests=requests+1 end
  game.quest_revision=function() return revision end
  act.quest_log=function() error('post-kill direct refresh must not use the quest panel') end
  me.area,me.gold=37,1000
  game.units=function() return {{id=200,class_id=156,alive=false,x=10,y=0}} end
  game.quest=function() return {completed=false,reward_pending=false} end
  game.items=function() error('a dead boss must refresh credit before any resupply') end
  local m=machine()
  m.data.andariel_last_seen={id=200,x=3,y=4}
  assert(states.andariel.tick(m)=='sync_quests','observed Andariel death must request a fresh quest record')
  assert(m.data.andariel_last_seen.x==3 and m.data.andariel_last_seen.y==4 and not m.data.andariel_goal,
    'a corpse must not become a new live observation or approach goal')
  states.sync_quests.enter(m)
  assert(states.sync_quests.tick(m)==nil and requests==1 and not m.data.quests_synced,
    'post-kill sync submits one direct request and waits for a full record')
  assert(states.andariel.tick(m)=='save_exit','an uncredited refresh attempt must not repeat on the same corpse')
  game.units=function() return {} end
  assert(states.andariel.tick(m)=='save_exit','a disappearing corpse must not discard the finite refresh attempt')
  game.quest=function(id) return {reward_pending=id==6} end
  assert(states.sync_quests.tick(m)==nil and requests==1 and not m.data.quests_synced,
    'changed quest bits alone do not settle the full record refresh')
  revision=revision+1
  assert(states.sync_quests.tick(m)=='decide' and requests==1 and m.data.quests_synced)
  assert(states.andariel.tick(m)=='done','refreshed quest credit must complete the campaign')
  game.units,game.quest,game.items=old_units,old_quest,old_items
  act.request_quest_refresh,game.quest_revision,act.quest_log=old_request,old_revision,old_log
  me.area,me.gold=old_area,old_gold
end
do
  local saved_map=map
  local fought,warmed=0,0
  me.in_town=false
  fighter.threat=function() return {id=1} end
  fighter.fight=function() fought=fought+1 end
  map={exits=function() warmed=warmed+1; return {} end}
  local m=machine(); states.warm.enter(m); states.warm.tick(m)
  assert(fought==1 and warmed==1,'hot reload must defend while warming the map one level per tick')
  map=saved_map
end
do -- the emergency portal, out: a scroll read and a step through, each asked once and proved (lib/action)
  local old_now,old_act,old_state,old_units,old_items,old_unit=charon.now,act,game.state,game.units,game.items,game.unit
  local old_threat,old_walk=fighter.threat,package.loaded['lib.stamina'].walk
  local old_dodge,old_fight=fighter.dodge,fighter.fight
  local m
  local function no_competition()
    local read,out=m and m.data.portal_read,m and m.data.portal_out
    assert(not ((read and read.state=='pending') or (out and out.state=='pending')),
      'combat dispatch must not replace accepted outbound portal intent')
    return false
  end
  fighter.dodge,fighter.fight=no_competition,no_competition
  local t,casts,moves,clicks,ready=20000,0,0,0,true
  charon.now=function() return t end
  game.state=function() return false end
  fighter.threat=function() return nil end
  package.loaded['lib.stamina'].walk=function() return false end
  act={ready=function() return ready end,use_item=function() casts=casts+1 end,
    move=function() moves=moves+1 end,interact=function() clicks=clicks+1 end}
  me.area=37; me.in_town=false
  local portal={id=90,portal=true,owner_name=me.name,x=2,y=0,mode=0}
  local scroll={id=91,code='tsc',location='container',page=0}
  game.units=function(kind) return kind=='object' and {portal} or {} end
  game.unit=function(kind,id) return kind=='object' and portal and id==portal.id and portal or nil end
  game.items=function() return {scroll} end
  m=machine(); states.portal_heal.enter(m)
  states.portal_heal.tick(m)
  assert(clicks==1 and casts==0 and moves==0,'a nearby portal must be reused without spending a scroll')
  t=t+200; states.portal_heal.tick(m)
  assert(clicks==1,'the step through it is asked for once while the game has its frames to answer')
  me.area=36; t=t+40
  local unexpected,unexpected_why=states.portal_heal.tick(m)
  assert(unexpected=='save_exit' and unexpected_why:find('unexpected area 36',1,true),
    'a different level boundary does not prove portal arrival or leave a terminal action pending')
  me.area=37
  -- A portal far off and a scroll in the pack: one is read where she stands.
  portal.x=26
  m=machine(); states.portal_heal.enter(m)
  ready=false; states.portal_heal.tick(m)
  assert(casts==0 and not m.data.portal_read and moves==0,'a scroll is not read until she can act')
  ready=true; states.portal_heal.tick(m)
  assert(casts==1 and m.data.portal_read and moves==0,'a far portal must be replaced with one fresh scroll')
  local read=m.data.portal_read
  t=t+200; states.portal_heal.tick(m)
  assert(read.state=='pending' and casts==1 and clicks==1,'the old far portal is not gone to, nor the scroll read again, while the reading has its frames')
  portal={id=92,portal=true,owner_name=me.name,x=1,y=0,mode=0}
  t=t+40; states.portal_heal.tick(m)
  assert(clicks==2 and casts==1 and not m.data.portal_read,'the portal that appears is the proof, and is stepped through at once')
  assert(read.state=='done' and m.data.portal_out.state=='pending','read proof hands ownership directly to the crossing')
  local crossing=m.data.portal_out
  m.data.portal_town_only,m.data.den_reward_talked=true,true
  me.in_town,me.area=true,1; t=t+40
  assert(states.portal_heal.tick(m)=='decide' and crossing.state=='done' and clicks==2,
    'town arrival settles the crossing and hands off without another portal request')
  states.portal_heal.exit(m,'decide')
  assert(not m.data.portal_read and not m.data.portal_out)
  me.in_town,me.area=false,37
  -- A reading that shows no portal within its frames has failed: said, and not waited out or repeated.
  portal={id=90,portal=true,owner_name=me.name,x=26,y=0,mode=0}
  m=machine(); states.portal_heal.enter(m); states.portal_heal.tick(m)
  assert(casts==2)
  t=t+400; assert(states.portal_heal.tick(m)==nil and casts==2,'ten frames is still within the answer')
  t=t+40
  local state,why=states.portal_heal.tick(m)
  assert(state=='retreat' and why:find('would not open (no answer in 10 frames)',1,true) and casts==2,
    'the eleventh frame without a portal: the reading failed, and that is what she is told')
  -- Without a scroll the far portal is the way out, by the game's own click, which walks her to it.
  game.items=function() return {} end
  m=machine(); states.portal_heal.enter(m); states.portal_heal.tick(m)
  assert(clicks==3 and casts==2,'without a scroll the far portal remains a usable escape')
  game.units=function() return {} end
  portal=nil
  m=machine(); states.portal_heal.enter(m)
  assert(states.portal_heal.tick(m)=='retreat','without a portal or scroll escape falls back to retreat')
  -- A step that the game does not answer: asked a second time, and then it has failed.
  portal={id=93,portal=true,owner_name=me.name,x=3,y=0,mode=0}
  game.units=function(kind) return kind=='object' and {portal} or {} end
  local before=clicks
  m=machine(); states.portal_heal.enter(m); states.portal_heal.tick(m)
  assert(clicks==before+1)
  t=t+440; states.portal_heal.tick(m); t=t+40; states.portal_heal.tick(m)
  assert(clicks==before+2,'eleven frames standing there with no answer: asked once more')
  t=t+440
  state,why=states.portal_heal.tick(m)
  assert(state=='save_exit' and why:find('would not take her (no answer in 10 frames, asked 2 times)',1,true) and clicks==before+2,
    'and a portal that will not take her out of a fight is a new game, with the reason')
  charon.now,act,game.state,game.units,game.items,game.unit=old_now,old_act,old_state,old_units,old_items,old_unit
  fighter.threat,package.loaded['lib.stamina'].walk=old_threat,old_walk
  fighter.dodge,fighter.fight=old_dodge,old_fight
end
do
  local old_act,old_map,old_state,old_units,old_items,old_waypoints=act,map,game.state,game.units,game.items,game.waypoints
  local old_monsters=fighter.monsters
  local old_life,old_max_life=me.life,me.max_life
  local clicks,known,snapshot=0,true,{}
  local portal={id=90,portal=true,owner_name=me.name,x=2,y=0,mode=0}
  act={ready=function() return true end,interact=function() clicks=clicks+1 end}
  local old_unit=game.unit
  game.unit=function(kind,id) return kind=='object' and id==portal.id and portal or nil end
  map={line_of_sight=function(x,y,tx)
    if me.in_town then return true end -- (in town: whether her portal is in sight, to click it)
    assert(x==portal.x and y==portal.y,'return safety must check line of sight from the portal endpoint')
    return tx~=3
  end}
  game.state=function() return false end
  game.units=function(kind) return kind=='object' and {portal} or {} end
  game.items=function()
    local potions={}
    for i=1,6 do potions[i]={code='mp1',location='belt'} end
    return potions
  end
  game.waypoints=function() return known and {[4]=true} or {} end
  fighter.monsters=function() return snapshot end
  local function monster(x,elite)
    return {type='monster',alive=true,attackable=true,owner=-1,x=x,y=0,unique=elite}
  end
  me.area=4; me.in_town=false; me.life=100; me.max_life=100
  local m=machine(); states.portal_heal.enter(m)
  snapshot={monster(6.8),monster(6.9)}
  states.portal_heal.tick(m)
  assert(m.data.portal_return_unsafe and clicks==1,'two reachable enemies near the portal must mark an unsafe return even beyond five subtiles from the player')
  me.area=1; me.in_town=true
  local before=clicks
  assert(states.portal_heal.tick(m)=='decide' and m.data.town_done and clicks==before,
    'successful restocking must avoid an unsafe portal when a progression waypoint is known')
  assert(states.decide.tick(m)=='take_waypoint' and m.data.waypoint_to==4,
    'avoiding an unsafe portal must resume through the existing progression waypoint without resetting the game')
  me.area=4; me.in_town=false; states.portal_heal.enter(m)
  assert(m.data.portal_return_unsafe==nil,'a new service visit must clear the earlier portal danger')
  snapshot={monster(6.9,true)}; states.portal_heal.tick(m)
  assert(not m.data.portal_return_unsafe,'a routine healthy supply visit may return past one elite')
  me.area=1; me.in_town=true; before=clicks
  states.portal_heal.tick(m)
  assert(clicks==before+1 and m.data.visit_done,'a routine lone-elite departure must return through its portal after shopping even with a known waypoint')
  for _,case in ipairs{{life=100,urgent=true,unsafe=true},{life=49,unsafe=true},{life=50,unsafe=false}} do
    me.area=4; me.in_town=false; me.life=case.life; states.portal_heal.enter(m)
    m.data.portal_urgent_at=case.urgent and charon.now() or nil
    states.portal_heal.tick(m)
    assert(m.data.portal_return_unsafe==case.unsafe,'a lone elite is unsafe only for urgent recovery or departure below half life')
    me.area=1; me.in_town=true; me.life=100; before=clicks
    local next_state=states.portal_heal.tick(m)
    if case.unsafe then
      assert(next_state=='decide' and clicks==before,'urgent or badly hurt lone-elite departures must retain waypoint diversion after healing')
    else
      assert(clicks==before+1,'half-life routine departures may return past a lone elite')
    end
  end
  me.area=4; me.in_town=false; states.portal_heal.enter(m)
  snapshot={monster(3,true),monster(7.1,true),monster(6.9)}
  states.portal_heal.tick(m)
  assert(m.data.portal_return_unsafe==false,'the latest outbound attempt must replace the tag; walled and distant enemies do not count, and one nearby ordinary enemy is safe')
  local old_clear=fighter.ground_clear
  fighter.ground_clear=function(_,point) assert(point==portal); return false end
  states.portal_heal.enter(m); states.portal_heal.tick(m) -- (a fresh attempt: the tag is made when the step is asked for)
  assert(m.data.portal_return_unsafe,'persistent fire at the portal must mark its return unsafe')
  me.area=1; me.in_town=true; before=clicks
  assert(states.portal_heal.tick(m)=='decide' and clicks==before,
    'ground-fire departures must retain waypoint diversion after shopping')
  fighter.ground_clear=old_clear
  me.area=4; me.in_town=false; states.portal_heal.enter(m)
  states.portal_heal.tick(m)
  me.area=1; me.in_town=true
  before=clicks; states.portal_heal.tick(m)
  assert(clicks==before+1,'a safe portal remains reusable after shopping')
  me.area=4; me.in_town=false; states.portal_heal.enter(m)
  snapshot={monster(6.8),monster(6.9)}; states.portal_heal.tick(m)
  known=false; me.area=1; me.in_town=true
  before=clicks; states.portal_heal.tick(m)
  assert(clicks==before+1,'an unsafe endpoint without a known progression waypoint must retain the portal rather than force a full backtrack')
  me.area=4; me.in_town=false; states.portal_heal.enter(m)
  m.data.portal_town_only=true; states.portal_heal.tick(m)
  assert(m.data.portal_return_unsafe==nil,'quest reward returns must not acquire an emergency return tag')
  me.area=1; me.in_town=true
  assert(states.portal_heal.tick(m)==nil and states.portal_heal.tick(m)==nil and states.portal_heal.tick(m)=='decide','quest reward returns must still finish in town')
  do -- a boss fight left with her company in sight is rejoined on foot, from two levels away
    local kept_waypoints,kept_hostiles=game.waypoints,fighter.hostiles
    local company=2
    game.waypoints=function() return {[5]=true} end
    fighter.hostiles=function(_,_,radius)
      local seen={{id=77}}
      for i=1,radius==24 and company or 0 do seen[#seen+1]={id=i} end
      return seen
    end
    snapshot={}
    local function leave(from)
      local boss=machine(); boss.data.boss_id=77
      me.area=37; me.in_town=false; states.portal_heal.enter(boss,from)
      boss.data.used_at=0; states.portal_heal.tick(boss)
      me.area=1; me.in_town=true; boss.data.used_at=0
      return boss
    end
    local boss=leave('andariel')
    before=clicks
    assert(boss.data.portal_crowd==2 and states.portal_heal.tick(boss)=='decide' and clicks==before,
      'a portal left among her company is not the way back to a boss')
    assert(states.decide.tick(boss)=='take_waypoint' and boss.data.waypoint_to==5,
      'the fight is rejoined from the waypoint two levels back')
    company=1; boss=leave('andariel'); before=clicks
    states.portal_heal.tick(boss)
    assert(clicks==before+1,'a boss left nearly alone is rejoined through the portal')
    company=2; boss=leave('travel'); before=clicks
    states.portal_heal.tick(boss)
    assert(clicks==before+1,'on the road a clear portal two levels from the waypoint is still used')
    fighter.hostiles=function(_,_,radius) return radius==24 and {{id=1},{id=2},{id=3}} or {} end
    boss=leave('andariel'); before=clicks
    states.portal_heal.tick(boss)
    assert(boss.data.portal_crowd==0 and clicks==before+1,
      'monsters met on the way in, with the boss not in sight, are rejoined through the portal')
    game.waypoints,fighter.hostiles=kept_waypoints,kept_hostiles
  end
  game.unit=old_unit
  act,map,game.state,game.units,game.items,game.waypoints=old_act,old_map,old_state,old_units,old_items,old_waypoints
  fighter.monsters=old_monsters
  me.life,me.max_life=old_life,old_max_life
end
do -- An underfunded unsafe Andariel return can stage a farm after the outbound receipt settles.
  local key, progress = 'bench.boss_supply_recovery', 'act1.RouteTest.progress'
  local old_flag, old_progress, old_den = data[key], data[progress], den
  local old = {act=act,map=map,items=game.items,unit=game.unit,units=game.units,ui=game.ui,
    waypoints=game.waypoints,level_info=game.level_info,object_info=game.object_info,
    now=charon.now,frame=charon.frame,monsters=fighter.monsters,hostiles=fighter.hostiles,threat=fighter.threat,
    scrolls=service.portal_scrolls,sale_value=service.sale_value,service_tick=service_tick,
    safe_approach=safe_approach,exploration=exploration_stub,
    follow=gated_build.follow_pay,gold_farm=gated_build.gold_farm}
  local leveling = package.loaded['lib.leveling']
  local old_choose, old_hops = leveling.choose, leveling.hops_from
  local before = {}
  for _,field in ipairs{'area','in_town','life','max_life','mana','max_mana','gold','stash_gold','alive','level'} do
    before[field] = me[field]
  end
  local t, sends, ranks, visits, boss_reads, reads_scroll = 44000, 0, 0, 0, 0, 0
  local items, tp, unsafe, panel, known, seen, boss_life
  local portal_visible = true
  local portal = {id=750,x=me.x,y=me.y,owner_name=me.name,portal=true,mode=2}
  local boss = {id=185,class_id=156,alive=true,x=me.x+74,y=me.y,area=37}
  local nearby = {id=186,type='monster',alive=true,attackable=true,owner=-1,x=me.x+1,y=me.y}
  local function stock(hp, mp, rv, scrolls)
    items, tp = {}, scrolls
    for _,pair in ipairs{{'hp1',hp},{'mp1',mp},{'rvs',rv},{'tsc',tp}} do
      for _=1,pair[2] do items[#items+1]={code=pair[1],location='container',page=0} end
    end
    t=t+40
  end
  charon.now, charon.frame = function() return t end, function() return t/40 end
  act={ready=function() return true end,interact=function(o) assert(o==portal); sends=sends+1 end,
    use_item=function(item) assert(item.code=='tsc'); reads_scroll=reads_scroll+1; return true end}
  map={line_of_sight=function() return true end,
    presets=function(level) return level==3 and {{type='object',class_id=119,x=0,y=0}} or {} end}
  game.object_info=function() return {waypoint=true} end
  game.ui=function(name) return name=='npc_shop' and panel end
  game.items=function() return items end
  game.units=function(kind)
    if kind=='object' then return portal_visible and {portal} or {} end
    if kind=='monster' and seen and not me.in_town then boss.life_percent=boss_life; return {boss} end
    return {}
  end
  game.unit=function(kind,id)
    if kind=='object' and id==portal.id then return portal end
    assert(kind=='monster' and id==boss.id and not me.in_town,'boss evidence must be captured before town')
    boss_reads=boss_reads+1
    if seen then boss.life_percent=boss_life; return boss end
  end
  game.waypoints=function() return known and {[3]=true} or {} end
  game.level_info=function(area)
    return {monster_level=({[2]=1,[3]=2,[4]=4,[37]=12})[area] or 30,waypoint=area==3}
  end
  local other = {id=187,type='monster',alive=true,attackable=true,owner=-1,x=me.x+2,y=me.y}
  fighter.monsters=function() return unsafe and {nearby,other} or {} end
  fighter.hostiles=function() return {} end
  fighter.threat=function() return nil end
  service.portal_scrolls=function() return tp end
  local sale_quote=0
  service.sale_value=function() return sale_quote end
  service_tick=function() visits=visits+1 end
  leveling.hops_from=function(area)
    if area==3 then return {[2]=1,[3]=0,[4]=1,[37]=1} end
    return {[3]=2,[4]=3,[37]=6}
  end
  leveling.choose=function(_,_,options)
    ranks=ranks+1
    if tp==0 then
      local direct_spent=options.spent and options.spent[3]
      assert(#options.candidates==1 and options.candidates[1]==(direct_spent and 4 or 3),
        'without a scroll rank the direct waypoint first, then the adjacent farm if the direct option is spent')
    else
      assert(#options.candidates==2,'a carried escape allows both lower-tier farms')
    end
    for _,area in ipairs{3,4} do
      for _,candidate in ipairs(options.candidates) do
        assert(candidate==3 or candidate==4)
        if candidate==area and not (options.spent and options.spent[area]) then
          assert(options.hops[area]==area-2)
          return area,'fixture pay'
        end
      end
    end
  end
  exploration_stub={tick=function() return 'searching' end}
  safe_approach=false
  gated_build.follow_pay,gated_build.gold_farm,den=true,false,true
  data[progress]=true
  me.level,me.alive,me.life,me.max_life,me.mana,me.max_mana=11,true,146,146,55,55
  local function outbound(case)
    data[key]=not case.off or nil
    unsafe, panel, known, seen, boss_life = not case.safe, false, not case.unknown_waypoint, not case.unseen, case.life or 100
    boss.class_id=case.class_id or 156
    me.area,me.in_town,me.gold,me.stash_gold=37,false,0,case.balance or 5
    stock(case.hp or 0,case.mp or 1,case.rv or 0,case.tp or 0)
    local m=machine()
    local objective={area=37,via=35,progress=true}
    m.data.objective, m.data.boss_id, m.data.boss_engaged=objective,boss.id,not case.approach
    m.data.andariel_supply_damaged=case.prior_damage
    states.portal_heal.enter(m,case.from or 'andariel')
    m.data.portal_urgent_at=not case.routine and t or nil
    local count=sends
    assert(states.portal_heal.tick(m)==nil and sends==count+1 and m.data.portal_out.state=='pending')
    assert(states.portal_heal.tick(m)==nil and sends==count+1 and not m.data.boss_supply_stage,
      'pending outbound owns the request')
    me.area,me.in_town,t=1,true,t+40
    return m,objective
  end
  local m,objective=outbound{}
  local sent,asked,visited,reads=sends,ranks,visits,boss_reads
  panel=true
  assert(states.portal_heal.tick(m)==nil and sends==sent and ranks==asked and visits==visited+1)
  panel=false
  assert(states.portal_heal.tick(m)=='decide' and m.data.boss_supply_stage and sends==sent and ranks==asked+1,
    '5 gold after completed services must not send back into an unsafe encounter with a witnessed full-life boss')
  assert(states.portal_heal.tick(m)=='decide' and sends==sent and ranks==asked+1 and boss_reads==reads,
    'the handoff must not open another route, request or boss read')
  states.portal_heal.exit(m,'decide')
  assert(states.decide.tick(m)=='farm' and m.data.objective==objective and ranks==asked+1 and sends==sent)
  states.farm.enter(m)
  local farm_state,farm_why=states.farm.tick(m)
  assert(m.data.farm_area==3 and m.data.farm_via[3]==3 and farm_state=='take_waypoint'
    and m.data.waypoint_to==3 and sends==sent, tostring(farm_state)..': '..tostring(farm_why))
  m.data.spent[3]=true
  assert(states.decide.tick(m)=='farm' and m.data.boss_supply_stage.farm.area==4 and m.data.objective==objective)
  states.farm.enter(m)
  assert(m.data.farm_area==4 and m.data.farm_via[4]==3,'refresh must keep reachable staged farms')
  m.data.spent[3]=nil
  me.level=12
  assert(states.farm.tick(m)=='decide','an active stage asks for a fresh goal on level change')
  assert(states.decide.tick(m)=='farm' and m.data.boss_supply_stage.farm.area==3,'a level change reranks the farm')
  states.farm.enter(m)
  me.area,me.in_town,me.stash_gold=3,false,219
  assert(states.farm.tick(m)~='take_waypoint' and m.data.boss_supply_stage,
    'the quote includes the missing escape scroll')
  sale_quote,t=1,t+2001
  safe_approach=true
  assert(states.farm.tick(m)==nil and m.data.waypoint_to==3 and sends==sent,'reflex ownership precedes staged refills')
  safe_approach=false
  assert(states.farm.tick(m)=='take_waypoint' and m.data.waypoint_to==1 and not m.data.town_done
    and m.data.boss_supply_stage,'the current shop quote can fund the exact reserve and a known waypoint can take her to the shop')
  assert(states.farm.tick(m)~='take_waypoint' and sends==sent,'unchanged quote does not repeat the service trip')
  me.area,me.in_town=1,true
  stock(0,0,2,1)
  assert(states.decide.tick(m)=='farm' and not m.data.boss_supply_stage and m.data.objective==objective,
    'two held rejuvenations and one TP restore the original progression objective')

  for _,case in ipairs{
    {off=true},{safe=true,tp=1},{routine=true},{from='countess'},{life=60},{unseen=true},{class_id=738},
    {prior_damage=true},{unknown_waypoint=true},{balance=220},{hp=2,mp=2,tp=1},{rv=2,tp=1},
  } do
    m=outbound(case); sent=sends
    local status=states.portal_heal.tick(m)
    assert(not m.data.boss_supply_stage and status==nil and sends==sent+1 and m.data.portal_back.state=='pending')
    assert(states.portal_heal.tick(m)==nil and sends==sent+1,'an owned return must be reconciled before another dispatch')
  end
  m=outbound{safe=true,mp=5,balance=24}; sent=sends
  assert(states.portal_heal.tick(m)=='decide' and m.data.boss_supply_stage and sends==sent,
    'a clear departure does not restore healing or another escape after urgent recovery')
  m=outbound{safe=true,hp=3,mp=2,balance=2}; sent=sends
  assert(states.portal_heal.tick(m)=='decide' and m.data.boss_supply_stage and sends==sent,
    'a full potion floor still needs a way to escape after repeating the unfinished boss approach')
  m=outbound{approach=true,unseen=true}; sent=sends
  assert(states.portal_heal.tick(m)=='decide' and m.data.boss_supply_stage and sends==sent,
    'a confirmed unengaged approach does not require boss visibility')
  states.save_exit.enter(m,'farm')
  assert(not m.data.boss_supply_stage and data[progress],'save retires staging without clearing progression')
  m=outbound{tp=1}; sent=sends
  assert(states.portal_heal.tick(m)=='decide' and m.data.boss_supply_stage and sends==sent,
    'an unsafe return with a deficient reserve can still stage through an adjacent farm when escape is available')

  me.area,me.in_town,unsafe,me.stash_gold,seen,boss_life=37,false,false,68,true,100
  sale_quote=0
  stock(0,2,0,1); safe_approach=true; sent=sends
  boss.class_id=156
  local function quiet()
    local fresh=machine()
    fresh.data.andariel_logged,fresh.data.andariel_noted=true,t
    states.andariel.enter(fresh)
    return states.andariel.tick(fresh)
  end
  assert(quiet()~='portal_heal' and sends==sent,'68 gold cannot fund the ordinary floor after spending the last TP')
  me.stash_gold=159
  assert(quiet()~='portal_heal')
  me.stash_gold=160
  assert(quiet()=='portal_heal' and sends==sent,'exactly funded quiet staging may be planned')
  me.stash_gold=68
  for _,price in ipairs{91,92} do
    sale_quote=price
    assert((quiet()=='portal_heal')==(price==92),'only a sufficient current sale quote funds the post-portal floor')
  end
  portal_visible=false
  m=machine(); states.portal_heal.enter(m,'andariel')
  m.data.portal_urgent_at=t
  assert(states.portal_heal.tick(m)==nil and reads_scroll==1 and m.data.portal_read.state=='pending',
    'the same underfunded reserve must never block the emergency scroll')
  states.portal_heal.exit(m,'save_exit')
  data[key]=nil
  assert(quiet()=='portal_heal','stock quiet staging retains the original budget')

  for _,field in ipairs{'area','in_town','life','max_life','mana','max_mana','gold','stash_gold','alive','level'} do
    me[field]=before[field]
  end
  act,map,game.items,game.unit,game.units,game.ui=old.act,old.map,old.items,old.unit,old.units,old.ui
  game.waypoints,game.level_info,game.object_info=old.waypoints,old.level_info,old.object_info
  charon.now,charon.frame,fighter.monsters,fighter.hostiles=old.now,old.frame,old.monsters,old.hostiles
  fighter.threat=old.threat
  service.portal_scrolls,service_tick,safe_approach,exploration_stub=old.scrolls,old.service_tick,old.safe_approach,old.exploration
  service.sale_value=old.sale_value
  leveling.choose,leveling.hops_from=old_choose,old_hops
  gated_build.follow_pay,gated_build.gold_farm=old.follow,old.gold_farm
  data[key],data[progress],den=old_flag,old_progress,old_den
end
do
  data['act1.RouteTest.progress']=true -- town heals are for progression (bot.town_heals)
  local old_threat,old_dodge,old_items=fighter.threat,fighter.dodge,game.items
  fighter.threat=function() return nil end
  fighter.dodge=function() return false end
  game.items=function() return {} end
  me.in_town=false; me.alive=true; me.area=37; me.life=me.max_life*0.5
  bot.state='travel'; tick()
  assert(bot.state=='travel','half life without healing remains above the retreat boundary')
  me.life=me.max_life*0.49; tick()
  assert(bot.state=='portal_heal','exhausted healing must trigger escape below half life before the old 35 percent threshold')
  do -- no rule waits because a boss is nearly dead: she keeps what she has lost while we are in town
    local old_unit,old_tick=game.unit,bot.tick
    bot.tick=function() end
    bot.state='andariel'; bot.data.boss_id=77
    game.unit=function(kind,id) return kind=='monster' and id==77 and {id=77,alive=true,life_percent=2} or nil end
    tick()
    assert(bot.state=='portal_heal','out of potions under half life she goes to town, with the boss at 2% as at any other figure, got '..bot.state)
    bot.state='andariel'; bot.data.portal_urgent_at=nil
    game.unit=function(kind,id) return kind=='monster' and id==77 and {id=77,alive=true,life_percent=80} or nil end
    tick()
    assert(bot.state=='portal_heal','and with the boss ahead of us as before')
    do -- with potions in hand, a boss fight going down slowly goes to town before it is a chicken
      local old_hostiles,old_scrolls,old_now=fighter.hostiles,service.portal_scrolls,charon.now
      -- Each step is its own moment: the life lost between them is not a burst.
      local t=charon.now()
      local function later() t=t+3000 end
      charon.now=function() return t end
      fighter.hostiles=function() return {{id=77,x=1,y=0}} end
      service.portal_scrolls=function() return 1 end
      game.items=function() return {{code='hp1',location='belt'}} end
      game.unit=function(kind,id) return kind=='monster' and id==77 and {id=77,alive=true,life_percent=80} or nil end
      later(); bot.state='andariel'; me.life=me.max_life*0.55; tick()
      assert(bot.state=='andariel','with potions in hand and life above the line the duel goes on')
      later(); me.life=me.max_life*0.48; tick()
      assert(bot.state=='portal_heal','a boss fight going down slowly is taken to town, got '..bot.state)
      game.unit=function(kind,id) return kind=='monster' and id==77 and {id=77,alive=true,life_percent=10} or nil end
      later(); bot.state='andariel'; bot.data.portal_urgent_at=nil; tick()
      assert(bot.state=='portal_heal','and so is one with a tenth of her life left, got '..bot.state)
      bot.state='andariel'; bot.data.portal_urgent_at=nil
      service.portal_scrolls=function() return 0 end
      game.unit=function(kind,id) return kind=='monster' and id==77 and {id=77,alive=true,life_percent=80} or nil end
      later(); tick()
      assert(bot.state=='andariel','without a scroll there is no town to go to')
      -- The portal a boss fight asked for is still that fight: the chicken
      -- waits for the boss threshold while it is being opened.
      service.portal_scrolls=function() return 1 end
      later(); bot.state='travel'; me.life=me.max_life; tick()
      t=t+500; me.life=me.max_life*0.5
      bot.state='portal_heal'; bot.data.portal_boss=true; bot.data.visit_done=false
      bot.data.portal_urgent_at=nil -- as entering the state does
      tick()
      assert(bot.state=='portal_heal','half her life gone in a boss fight is the portal, not yet a new game, got '..bot.state)
      bot.data.portal_boss=false
      tick()
      assert(bot.state=='save_exit','the same loss on the road is a chicken as before, got '..bot.state)
      -- A boss a cast or two from dead is no reason to stay: Andariel was
      -- under 1% when she stood at 45% of her life and was dead a moment later.
      game.unit=function(kind,id) return kind=='monster' and id==77 and {id=77,alive=true,life_percent=1} or nil end
      bot.data.portal_boss,bot.data.visit_done,bot.data.portal_urgent_at=nil,nil,nil
      later(); bot.state='andariel'; me.life=me.max_life*0.75; tick()
      t=t+500; me.life=me.max_life*0.36; tick()
      assert(bot.state=='save_exit','a third of our life gone in a blow is a reason to leave, however little the boss has left, got '..bot.state)
      bot.data.portal_boss,bot.data.visit_done,bot.data.portal_urgent_at=nil,nil,nil
      fighter.hostiles,service.portal_scrolls,charon.now=old_hostiles,old_scrolls,old_now
      bot.state='travel'
    end
    game.unit,bot.tick,bot.data.boss_id=old_unit,old_tick,nil
  end
  me.life=me.max_life
  fighter.threat,fighter.dodge,game.items=old_threat,old_dodge,old_items
  data['act1.RouteTest.progress']=nil
end
do -- levelling, a new game is her heal and her restock: no trip to town for it
  local old_threat,old_dodge,old_items=fighter.threat,fighter.dodge,game.items
  fighter.threat=function() return nil end
  fighter.dodge=function() return false end
  game.items=function() return {} end
  me.in_town=false; me.alive=true; me.area=37; me.life=me.max_life*0.5
  bot.state,bot.data='travel',{}; tick()
  assert(bot.state=='travel','half life is not yet hurt, levelling as in progression')
  me.life=me.max_life*0.49; tick()
  assert(bot.state=='save_exit','hurt with nothing to drink while levelling, she takes a new game and not a town portal, got '..bot.state)
  bot.state,bot.data='travel',{}
  me.life=me.max_life
  fighter.threat,fighter.dodge,game.items=old_threat,old_dodge,old_items
end
do -- An acknowledged last healing dose can still be filling the pool.
  local progress,farm_left='act1.RouteTest.progress','act1.RouteTest.farm_left'
  local old={me=me,quest=game.quest,items=game.items,slots=game.inventory_slots,state=game.state,stat=game.stat,
    now=charon.now,phase=bot.state,data=bot.data,go=bot.go,tick=bot.tick,
    observe=bot.observe_leveling,note=bot.note_room,swap=bot.swap_gear,progress=data[progress],left=data[farm_left],
    hostiles=fighter.hostiles,oom=fighter.out_of_mana,threat=fighter.threat,scrolls=service.portal_scrolls}
  local current,why,state_reads,stat_reads,dispatch
  local t=charon.now()
  charon.now=function() return t end
  me={id=1,name='RouteTest',class='sorceress',difficulty=0,level=8,area=23,x=12611,y=8052.5,
    alive=true,can_act=true,in_town=false,max_life=117,mana=8,max_mana=49,gold=0,stash_gold=848}
  game.quest=function(id) return {completed=id==1} end
  game.items=function() return {} end; game.inventory_slots=nil
  game.state=function(kind,id,flag)
    assert(kind=='player' and id==me.id and flag==100)
    state_reads=state_reads+1
    return current.active
  end
  local function projection(kind,id,stat)
    assert(kind=='player' and id==me.id and stat==74)
    stat_reads=stat_reads+1
    return current.projected
  end
  bot.observe_leveling=function() end; bot.note_room=function() end; bot.swap_gear=function() return false end
  bot.go=function(self,to,reason) self.state,why=to,reason end
  bot.tick=function() dispatch=dispatch+1 end
  fighter.hostiles=function() return current.crowded and {{},{}} or {} end
  fighter.out_of_mana=function() return current.dry end
  fighter.threat=function() return current.dry and {} end
  service.portal_scrolls=function() return current.progress and 1 or 0 end

  local reset='low life and no potions; a new game, not a town heal'
  for _,case in ipairs{
    {name='acknowledged last hp1',active=true,projected=100,state_reads=1,stat_reads=1},
    {name='reported floor exactly',active=true,projected=50,state_reads=1,stat_reads=1},
    {name='dosing round-up would falsely reach the floor',active=true,projected=49,why=reset,state_reads=1,stat_reads=1},
    {name='no projection yet',active=true,why=reset,state_reads=1,stat_reads=1},
    {name='malformed projection',active=true,projected=101,why=reset,state_reads=1,stat_reads=1},
    {name='stale stat after native effect ended',active=false,projected=100,why=reset,state_reads=1,stat_reads=0},
    {name='legacy host without stat',active=true,no_stat=true,why=reset,state_reads=0,stat_reads=0},
    {name='dry mana also requires recovery',active=true,projected=100,dry=true,why=reset,state_reads=0,stat_reads=0},
    {name='progression still heals in town',active=true,projected=100,progress=true,
      to='portal_heal',why='low life and no potions',state_reads=0,stat_reads=0},
    {name='chicken comes first',active=true,projected=100,crowded=true,life=20,
      why='chicken: 17% life with 2 monsters close',state_reads=0,stat_reads=0},
  } do
    t=t+3000
    current,why,state_reads,stat_reads,dispatch=case,nil,0,0,0
    data[progress]=case.progress
    game.stat=not case.no_stat and projection or nil
    me.life,me.experience=case.life or 55,43014
    bot.state,bot.data='farm',{farm_area=23}
    tick()
    assert(bot.state==(case.to or (case.why and 'save_exit' or 'farm')) and why==case.why,case.name)
    assert(state_reads==case.state_reads and stat_reads==case.stat_reads,case.name..' potion reads')
    assert(dispatch==1,case.name..' continues the campaign tick')
  end
  me,game.quest,game.items,game.inventory_slots,game.state,game.stat=old.me,old.quest,old.items,old.slots,old.state,old.stat
  charon.now,bot.state,bot.data,bot.go,bot.tick,data[progress]=old.now,old.phase,old.data,old.go,old.tick,old.progress
  data[farm_left]=old.left
  bot.observe_leveling,bot.note_room,bot.swap_gear=old.observe,old.note,old.swap
  fighter.hostiles,fighter.out_of_mana,fighter.threat,service.portal_scrolls=old.hostiles,old.oom,old.threat,old.scrolls
end
do
  data['act1.RouteTest.progress']=true -- town heals are for progression (bot.town_heals)
  local old_now,old_act,old_state,old_units,old_items=charon.now,act,game.state,game.units,game.items
  local old_go,old_tick,old_bot_state,old_data=bot.go,bot.tick,bot.state,bot.data
  local old_hostiles,old_threat,old_dodge,old_dry=fighter.hostiles,fighter.threat,fighter.dodge,fighter.out_of_mana
  local old_fight,old_buff=fighter.fight,fighter.buff
  local old_scrolls=service.portal_scrolls
  local old_me={area=me.area,in_town=me.in_town,life=me.life,max_life=me.max_life,can_act=me.can_act,experience=me.experience}
  local t,near,scrolls,portal,ready,accepted=200000,1,1,nil,true,true
  local ranged={}
  local casts,clicks,dodges,exits=0,0,0,0
  local kept_object_unit=game.unit
  charon.now=function() return t end
  game.state=function() return false end
  game.units=function(kind) return kind=='object' and portal and {portal} or {} end
  game.unit=function(kind,id) return kind=='object' and portal and id==portal.id and portal or nil end
  game.items=function()
    local items={{code='hp1',location='belt'}} -- remaining healing must not postpone danger recovery
    if scrolls>0 then items[#items+1]={id=91,code='tsc',location='container',page=0} end
    return items
  end
  service.portal_scrolls=function() return scrolls end
  fighter.hostiles=function(_,_,radius)
    if radius==16 then return ranged end
    return near==2 and {{},{}} or near==1 and {{}} or {}
  end
  fighter.threat=function() return nil end
  fighter.out_of_mana=function() return false end
  local function exclusive()
    local r,o,b=bot.data.portal_read,bot.data.portal_out,bot.data.portal_back
    return bot.state=='portal_heal' and ((b and b.state=='pending') or not bot.data.visit_done
      and ((r and r.state=='pending') or (o and o.state=='pending')))
  end
  fighter.dodge=function()
    assert(not exclusive(),'dodge must not replace a pending portal request')
    dodges=dodges+1; act.move(me.x+1,me.y); return true
  end
  fighter.fight=function()
    assert(not exclusive(),'fight must not replace a pending portal request')
    act.move(me.x+1,me.y)
  end
  fighter.buff=function()
    assert(not exclusive(),'buff must not replace a pending portal request')
    return false
  end
  act={ready=function() return ready end,use_item=function() casts=casts+1; return accepted end,
    interact=function() clicks=clicks+1 end,move=function() assert(not exclusive(),'competing movement while portal owns execution') end}
  bot.go=function(self,state)
    if self.state=='portal_heal' then states.portal_heal.exit(self,state) end
    self.state=state
    if state=='portal_heal' then states.portal_heal.enter(self) end
    if state=='save_exit' then exits=exits+1 end
  end
  bot.tick=function(self)
    if self.state=='portal_heal' and not me.in_town then
      local next_state=states.portal_heal.tick(self)
      if next_state then self:go(next_state) end
    end
  end
  me.area,me.in_town,me.max_life,me.can_act=37,false,100,true
  local function sample(start,finish)
    t=t+2500; me.experience=me.experience+1; bot.state,bot.data='travel',{}; me.life=start; tick()
    t=t+40; me.life=finish; tick()
  end
  do
    local portal_tick, observed = bot.tick, false
    bot.state,bot.data='den_marker',{marker_read={state='pending'}}
    bot.tick=function() observed=true end
    me.life=100; me.experience=me.experience+1; t=t+2500
    local prior_dodges=dodges
    tick()
    assert(observed and dodges==prior_dodges,
      'the public tick must observe an outstanding marker request before a global dodge can consume the tick')
    bot.tick=portal_tick
  end
  sample(55,55)
  assert(bot.state=='travel','low life with potions and no recent loss must not start urgent recovery')
  near=0; sample(80,55)
  assert(bot.state=='travel','rapid life loss without a nearby hostile must not start urgent recovery')
  near=1; scrolls=0; sample(80,55)
  assert(bot.state=='travel','rapid life loss without a usable portal must not start urgent recovery')
  portal={id=90,portal=true,owner_name=me.name,x=me.x+6.1,y=me.y,mode=0}
  sample(80,55)
  assert(bot.state=='travel','a distant old portal alone must not start urgent recovery')
  portal=nil; scrolls=1
  local before_casts,before_grabs=casts,quick_grabs
  sample(75,55)
  assert(bot.state=='portal_heal' and casts==before_casts+1 and quick_grabs==before_grabs+1,
    'rapid moderate damage must immediately cast despite healing reserves and an always-active dodge, without escape loot')
  do -- the third emergency from one place is a new game; elsewhere, or against a boss, it is a portal
    local kept_data,kept_x,kept_exits=bot.data,me.x,exits
    local function again(state)
      t=t+2500; me.experience=me.experience+1; bot.state=state or 'travel'; me.life=75; tick()
      t=t+40; me.life=55; tick()
    end
    again()
    assert(bot.state=='portal_heal' and bot.data.emergency.count==2,'the second emergency in a place is still a portal')
    me.x=me.x+31; again()
    assert(bot.state=='portal_heal' and bot.data.emergency.count==1,'somewhere else the count starts again')
    again(); again()
    assert(bot.state=='save_exit' and exits==kept_exits+1,
      'the third emergency in the same place is a new game: the portal leads back to what caused it')
    do
      local kept_unit=game.unit
      bot.data.boss_id=77
      game.unit=function(kind,id) return kind=='monster' and id==77 and {id=77,alive=true,life_percent=60} or nil end
      bot.data.emergency.count=2; again('andariel')
      assert(bot.state=='portal_heal','a boss already hurt is not left for a new game on that count')
      game.unit=function(kind,id) return kind=='monster' and id==77 and {id=77,alive=true,life_percent=100} or nil end
      bot.data.emergency.count=2; again('andariel')
      assert(bot.state=='save_exit','with the boss still whole there is nothing to lose by one')
      game.unit,bot.data.boss_id=kept_unit,nil
    end
    me.x,exits=kept_x,kept_exits
    bot.data=kept_data; bot.state='portal_heal'; me.life=55
  end
  local urgent=bot.data.portal_urgent_at
  t=t+40; tick()
  assert(bot.data.portal_urgent_at==urgent,'ongoing damage recovery must not reset the urgent deadline')
  local before_dodges=dodges
  t=urgent+4000; tick()
  assert(bot.state=='save_exit' and dodges==before_dodges,'urgent portal timeout must exit before a reactive dodge')
  assert(not bot.data.portal_read and not bot.data.portal_out,'preemption must release local outbound references')
  -- Cross the old stall threshold after the recent-damage samples have expired.
  -- (She cannot act for the whole of it: that is the one way an urgent escape
  -- is still pending seconds on, now that each request answers within frames.)
  t=t+2500; me.experience=me.experience+1; bot.state,bot.data='travel',{}; me.life=75; tick()
  t=t+58000; tick()
  ready=false
  t=t+40; me.life=55; tick()
  urgent=bot.data.portal_urgent_at
  assert(urgent==t and bot.state=='portal_heal','near-stalled combat must still start urgent recovery')
  t=urgent+2100; tick()
  assert(bot.state=='portal_heal' and bot.data.portal_urgent_at==urgent,
    'the minute stall watchdog must not replace an urgent escape after damage samples expire')
  t=urgent+4000; tick()
  assert(bot.state=='save_exit','the urgent escape deadline must survive the stall watchdog')
  ready=true
  portal={id=90,portal=true,owner_name=me.name,x=me.x+2,y=me.y,mode=0}; scrolls=0
  local before_clicks=clicks; before_dodges=dodges
  sample(80,55)
  assert(bot.state=='portal_heal' and clicks==before_clicks+1 and dodges==before_dodges+1,
    'an owned nearby portal must be clicked before internal or global dodging, without a scroll')
  local owned_cross=bot.data.portal_out
  local crossing_clicks,crossing_grabs,crossing_dodges=clicks,quick_grabs,dodges
  t=t+40; tick()
  assert(owned_cross.state=='pending' and clicks==crossing_clicks and quick_grabs==crossing_grabs and dodges==crossing_dodges,
    'a pending crossing must poll ahead of loot, buff and movement without a duplicate request')
  urgent=bot.data.portal_urgent_at
  me.in_town=true; me.area=1; t=urgent+4000; tick()
  assert(bot.state=='portal_heal' and not bot.data.portal_urgent_at,'town arrival must cancel the urgent deadline')
  me.in_town=false; me.area=37; portal=nil; scrolls=1
  ready=false; before_casts=casts; sample(80,55)
  assert(bot.state=='portal_heal' and casts==before_casts and not bot.data.portal_read,'busy players must not send portal casts')
  ready=true; accepted=false; t=t+40; tick()
  assert(bot.state=='save_exit' and casts==before_casts+1,
    'a scroll the game refuses is a failed reading at once, and an urgent escape that cannot open its portal is a new game')
  accepted=true; before_casts=casts; sample(80,55)
  assert(bot.state=='portal_heal' and casts==before_casts+1 and bot.data.portal_read,'a scroll the game takes is read once, and its portal awaited')
  local owned_read=bot.data.portal_read
  local held_grabs,held_dodges=quick_grabs,dodges
  t=t+200; tick()
  assert(casts==before_casts+1 and owned_read.state=='pending' and quick_grabs==held_grabs and dodges==held_dodges,
    'a pending read must poll without duplicate sends, loot or combat movement')
  ready=false; portal={id=90,portal=true,owner_name=me.name,x=me.x+2,y=me.y,mode=0}
  before_clicks=clicks; t=t+40; tick()
  assert(clicks==before_clicks and not bot.data.portal_read,'the portal is the proof of the reading; busy players must not send portal entry requests')
  ready=true; portal=nil
  scrolls=0; t=t+40; tick()
  assert(bot.state=='save_exit','losing an urgent escape resource must not switch into an unbounded walk home')
  scrolls=1
  t=t+2500; bot.state,bot.data='portal_heal',{}; states.portal_heal.enter(bot)
  me.life=80; tick()
  assert(not bot.data.portal_urgent_at,'a normal outbound restock must not start with an urgent deadline')
  t=t+40; me.life=55; tick()
  urgent=bot.data.portal_urgent_at
  assert(urgent==t and bot.data.portal_read,'damage during an existing outbound cast must arm urgency without resetting the cast')
  t=t+40; tick()
  assert(bot.data.portal_urgent_at==urgent,'existing outbound urgency must retain its first deadline')
  t=urgent+4000; tick()
  assert(bot.state=='save_exit','an existing restock that becomes dangerous must also have a finite escape deadline')
  do -- Routine pending receipts are reconciled before the position-stall watchdog.
    t=t+2500; me.experience=me.experience+1; me.life=100; near=0; portal=nil; scrolls=1
    bot.state,bot.data='portal_heal',{}; states.portal_heal.enter(bot); tick()
    local receipt=bot.data.portal_read
    assert(receipt and receipt.state=='pending' and not bot.data.portal_urgent_at)
    t=t+60001; tick()
    assert(receipt.state=='failed' and receipt.why:find('no answer',1,true) and bot.state=='retreat',
      'an expired receipt must settle as its own failure, not be replaced by a stall replan')
  end
  do -- Chicken retires the accepted read locally, without cancelling/resending it.
    t=t+2500; me.experience=me.experience+1; me.life=100; near=1; portal=nil; scrolls=1
    bot.state,bot.data='portal_heal',{}; states.portal_heal.enter(bot); tick()
    local receipt=bot.data.portal_read
    local sent=casts
    t=t+40; me.life=14; tick()
    assert(bot.state=='save_exit' and receipt.state=='failed' and receipt.why:find('interrupted:',1,true)
      and not bot.data.portal_read and casts==sent,'chicken must preempt and retire a pending read exactly once')
  end
  do -- The same explicit retirement applies to an owned native portal approach.
    t=t+2500; me.experience=me.experience+1; me.life=100; near=1; scrolls=0
    portal={id=90,portal=true,owner_name=me.name,x=me.x+2,y=me.y,mode=0}
    bot.state,bot.data='portal_heal',{}; states.portal_heal.enter(bot); tick()
    local receipt=bot.data.portal_out
    local sent=clicks
    assert(receipt and receipt.state=='pending')
    t=t+40; me.life=14; tick()
    assert(bot.state=='save_exit' and receipt.state=='failed' and receipt.why:find('interrupted:',1,true)
      and not bot.data.portal_out and clicks==sent,'chicken must retire crossing observation without another native request')
    portal=nil; scrolls=1
  end
  do -- A sent return retains dispatch authority in town and on the first field frame.
    local kept_tick,kept_go,kept_alive=bot.tick,bot.go,me.alive
    local kept_ui,kept_motion,kept_sight=game.ui,game.motion,map.line_of_sight
    local kept_move,kept_key=act.move,act.key
    local moves,polls,reason=0,0,nil
    act.move=function(...) kept_move(...); moves=moves+1 end
    act.key=function() error('panel work ran before the return receipt') end
    game.ui=function(name) return name=='waypoint' end
    map.line_of_sight=function() return true end
    bot.go=function(self,state,why) reason=why; kept_go(self,state) end
    bot.tick=function(self)
      if self.state~='portal_heal' then return end
      local next_state,why=states.portal_heal.tick(self)
      if next_state then self:go(next_state,why) end
    end
    local function start_return()
      t=t+2500; me.experience=me.experience+1
      me.area,me.in_town,me.alive,me.life,near=2,false,true,100,0
      bot.state,bot.data='portal_heal',{}
      states.portal_heal.enter(bot)
      me.area,me.in_town,bot.data.visit_done=1,true,true
      portal={id=95,portal=true,owner_name=me.name,x=me.x,y=me.y,mode=0}
      game.motion=function() return {pending_action=1,queued_action=0x13,pending_type=2,pending_id=95} end
      local before=clicks
      assert(states.portal_heal.tick(bot)==nil)
      local receipt=assert(bot.data.portal_back)
      assert(receipt.state=='pending' and clicks==before+1)
      local poll=receipt.tick
      receipt.tick=function(self) polls=polls+1; return poll(self) end
      bot.data.panel_close={kind='waypoint'}
      bot.data.portal_out={state='done',tick=function() error('older portal phase ran during return') end}
      polls,reason=0,nil
      return receipt
    end
    local function owned_tick(expected_polls, expected_moves)
      local sent,cast,grab,dodge,moved=clicks,casts,quick_grabs,dodges,moves
      tick()
      assert(polls==expected_polls and clicks==sent and casts==cast and quick_grabs==grab and dodges==dodge)
      assert(moves==moved+(expected_moves or 0),'the return receipt owns competing dispatch')
    end

    local receipt=start_return()
    t=t+40; me.area,me.in_town=2,false
    owned_tick(1)
    assert(receipt.state=='done' and receipt.frames==1 and bot.state=='decide' and reason=='back from town')
    assert(not bot.data.portal_back)

    receipt=start_return()
    t=t+40; owned_tick(1)
    assert(receipt.state=='pending' and bot.state=='portal_heal' and bot.data.portal_back==receipt)
    t=t+40; me.area,me.in_town=3,false
    owned_tick(2)
    assert(receipt.state=='failed' and bot.state=='decide' and not bot.data.portal_back)
    assert(reason:find('unexpected area 3',1,true) and me.area==3)

    receipt=start_return()
    t=t+40; owned_tick(1)
    t=t+(receipt.spec.limit+1)*40; owned_tick(2,1)
    assert(receipt.state=='failed' and bot.state=='decide' and not bot.data.portal_back)
    assert(reason:find('using a waypoint',1,true) and me.in_town)

    for _,kind in ipairs{'save_exit','dead'} do
      receipt=start_return()
      t=t+40; me.area,me.in_town=2,false
      if kind=='dead' then me.alive=false else me.life,near=14,1 end
      owned_tick(0)
      assert(bot.state==kind and receipt.state=='failed' and not bot.data.portal_back)
      assert(receipt.why=='interrupted: return portal preempted by '..kind)
    end
    bot.tick,bot.go,me.alive=kept_tick,kept_go,kept_alive
    game.ui,game.motion,map.line_of_sight=kept_ui,kept_motion,kept_sight
    act.move,act.key=kept_move,kept_key
    portal=nil; scrolls=1; me.area=37
  end
  for _,case in ipairs({{100,39,1},{24,24,2},{14,14,1}}) do
    near=case[3]; before_casts=casts; local before_exits=exits
    sample(case[1],case[2])
    assert(bot.state=='save_exit' and exits>before_exits and casts==before_casts,
      'hard burst, crowded and low-life chickens must still override portal escape')
  end
  -- A sudden loss ends the game only when the same again would kill her
  -- ("I can do it without chickening every time"): half her life left after
  -- losing four tenths is not that; four tenths left after losing half is.
  for _,case in ipairs({{95,55,false},{90,46,false},{60,31,false},{95,45,true},{75,37,true}}) do
    near=1; local before_exits=exits
    sample(case[1],case[2])
    assert((bot.state=='save_exit' and exits>before_exits)==case[3],
      string.format('from %d%% to %d%% in a moment: %s', case[1], case[2], case[3] and 'the same again would kill her' or 'she is not left for dead'))
  end
  local old_clear=fighter.ground_clear
  fighter.ground_clear=function() return false end
  near=0; before_casts=casts; sample(75,55)
  assert(bot.state=='portal_heal' and casts==before_casts+1,
    'damaging floor fire must trigger earlier portal recovery even after all nearby monsters are gone')
  sample(14,14)
  assert(bot.state=='save_exit','critical health in ownerless ground fire must still chicken')
  fighter.ground_clear=old_clear
  do
    local old_level,old_target,old_hop,old_mover=me.level,fighter.target_id,trip.hop,trip.mover
    local observed
    fighter.threat=function(_,_,_,accept) observed=accept end
    local function filter()
      me.life=100; bot.state,bot.data='travel',{}; observed=nil
      tick()
      assert(observed,'travel must supply its engagement filter')
      return observed
    end
    near=1; scrolls=1; portal=nil; ready=true
    local old_area=me.area; me.area=36 -- (not a boss's own level: there everything near is fought)
    trip.hop={from=36}; trip.mover={path={{x=me.x+10,y=me.y}},index=1}
    -- What shoots is gone around, never sought out; upon her it is still fought,
    -- and so is one that stands on the way itself.
    local elite={id=601,x=me.x+7,y=me.y+3,ranged=true,unique=true}
    local accept=filter()
    assert(not accept(elite) and not accept({id=602,x=me.x+8,y=me.y-3,ranged=true}),
      'a shooter beside the way is not sought out, elite or not')
    assert(accept({id=603,x=me.x+7,y=me.y+1,ranged=true}),
      'what stands in her way is fought before she walks into it, whether or not it shoots')
    assert(accept({id=601,x=me.x+4,y=me.y,ranged=true,unique=true}),'a shooter upon her still requires immediate defense')
    fighter.target_id=601
    assert(accept({id=601,x=me.x+6,y=me.y,ranged=true,unique=true,life_percent=24}),'a retained near-dead target may still be finished')
    fighter.target_id=nil
    assert(accept({id=605,x=me.x+8,y=me.y}),'ordinary forward blockers remain eligible')
    me.level,fighter.target_id,trip.hop,trip.mover=old_level,old_target,old_hop,old_mover
    me.area=old_area
  end
  do
    local key='bench.recovery_encounter'
    local kept_flag,kept_game,kept_id,kept_x=data[key],charon.game_id,me.id,me.x
    local kept_trip_state,kept_hop,kept_target=trip.status,trip.hop,trip.target
    local kept_go,kept_hostiles=bot.go,fighter.hostiles
    local native_game,witnesses,reason=27,{},nil
    charon.game_id=function() return native_game end
    fighter.hostiles=function(self,player,radius)
      if radius==24 then return witnesses end
      return kept_hostiles(self,player,radius)
    end
    bot.go=function(self,state,why)
      if state=='save_exit' then reason=why end
      return kept_go(self,state,why)
    end
    near,scrolls,portal,ready,accepted=1,1,nil,true,true
    for _,scenario in ipairs{'same','off','actor','hop','missing','ambiguous','game','no_player','goal','chicken'} do
      data[key]=scenario~='off'
      bot.data={farm_area=35}
      for attempt=1,3 do
        if scenario=='same' and attempt==2 then
          -- The unsafe portal return backtracks one hop before resuming the same target.
          t=t+40; me.area,me.in_town,me.life=1,true,100; tick()
          t=t+40; bot.state,me.area,me.in_town='farm',29,false
          trip.hop={from=29,to=30,kind='warp',x=17518,y=5203}
          tick()
          assert(bot.data.recovery_encounter and bot.data.recovery_encounter.count==1)
        end
        local changed=attempt==2
        native_game=changed and scenario=='game' and 28 or 27
        me.id=1
        if scenario=='no_player' then me.id=nil end
        me.area,me.in_town,me.alive,me.x,me.life=30,false,true,kept_x+31*attempt,75
        trip.status,trip.target='moving',changed and scenario=='goal' and 36 or 35
        trip.hop={from=30,to=changed and scenario=='hop' and 32 or 31,kind='warp',x=17690,y=6610}
        witnesses={{id=changed and scenario=='actor' and 411 or 410,class_id=11,area=30,alive=true,superunique=true}}
        if changed and scenario=='missing' then witnesses={} end
        if changed and scenario=='ambiguous' then
          witnesses[2]={id=411,class_id=11,area=30,alive=true,superunique=true}
        end
        t=t+2500; me.experience=me.experience+1; bot.state='farm'; tick()
        local sent=casts
        local chicken=scenario=='chicken' and attempt==3
        t=t+40; me.life=chicken and 14 or 55; reason=nil; tick()
        assert(bot.data.emergency.count==1,'each displaced emergency keeps its own legacy location count')
        if scenario=='same' and attempt==3 then
          assert(bot.state=='save_exit' and casts==sent and reason:find('superunique id 410 observed',1,true),
            'the third witnessed recovery exits using the encounter reason before sending another portal')
        elseif chicken then
          assert(bot.state=='save_exit' and casts==sent and reason:find('chicken:',1,true)==1,
            'an existing chicken still takes priority on the third encounter')
        else
          assert(bot.state=='portal_heal' and casts==sent+1 and not reason,
            'expected the existing urgent portal for '..scenario..' attempt '..attempt)
        end
        if scenario=='off' or scenario=='no_player' or (changed and (scenario=='missing' or scenario=='ambiguous')) then
          assert(not bot.data.recovery_encounter)
        end
      end
    end
    data[key],charon.game_id,me.id,me.x=kept_flag,kept_game,kept_id,kept_x
    trip.status,trip.hop,trip.target=kept_trip_state,kept_hop,kept_target
    bot.go,fighter.hostiles=kept_go,kept_hostiles
  end
  charon.now,act,game.state,game.units,game.items=old_now,old_act,old_state,old_units,old_items
  bot.go,bot.tick,bot.state,bot.data=old_go,old_tick,old_bot_state,old_data
  fighter.hostiles,fighter.threat,fighter.dodge,fighter.out_of_mana=old_hostiles,old_threat,old_dodge,old_dry
  fighter.fight,fighter.buff=old_fight,old_buff
  service.portal_scrolls=old_scrolls
  for name,v in pairs(old_me) do me[name]=v end
  me.can_act=old_me.can_act
  data['act1.RouteTest.progress']=nil
end
do
  me.in_town=false; me.alive=true; me.area=2; me.life=me.max_life
  local ticks,dodges=0,0
  bot.tick=function() ticks=ticks+1 end
  fighter.dodge=function() dodges=dodges+1; return true end
  bot.state='travel'
  tick()
  assert(dodges==1 and ticks==0,'an active sidestep must own the tick before travel can issue another action')
  bot.state='save_exit'
  tick()
  assert(dodges==1 and ticks==1,'a sidestep must never delay the emergency exit')
end
do
  local old_info,old_units,old_object_info,old_map=game.level_info,game.units,game.object_info,map
  local old_threat,old_hostiles,old_trip=fighter.threat,fighter.hostiles,trip.tick
  local advances,presets=0,0
  fighter.threat=function() return nil end
  fighter.hostiles=function() return {} end
  trip.tick=function() advances=advances+1; return 'moving' end
  game.level_info=function() return {waypoint=true} end
  game.object_info=function() return {waypoint=true} end
  local objects,clear={},true
  game.units=function(kind) return kind=='object' and objects or {} end
  map={presets=function()
    presets=presets+1; return {{type='object',class_id=119,x=100,y=100}}
  end,line_of_sight=function() return clear end}
  me.in_town=false; me.x=0; me.y=0; me.gold=360
  for _,area in ipairs({6,27,29,35}) do
    me.area=area
    local m=machine()
    assert(states.travel.tick(m)=='activate_waypoint','restart anchors must still permit deliberate detours')
    states.activate_waypoint.enter(m)
    assert(m.data.wp_spawn.x==100 and m.data.wp_spawn.y==100,'anchors retain their preset approach')
  end
  assert(presets==4)
  do -- the map places a waypoint where the game shows none
    local old_now,old_ui,old_to,t,kept,kept_presets=charon.now,game.ui,approach.to,10000,advances,presets
    charon.now=function() return t end
    game.ui=function() return false end
    approach.to=function() end
    me.area=35; me.x=100; me.y=100
    local m=machine()
    assert(states.travel.tick(m)=='activate_waypoint')
    states.activate_waypoint.enter(m)
    assert(states.activate_waypoint.tick(m)==nil,'an absent waypoint is given a moment to load')
    t=t+2500
    local after,why=states.activate_waypoint.tick(m)
    assert(after=='travel' and tostring(why):find('no waypoint',1,true) and data['act1.RouteTest.no_wp.35'],
      'standing on the preset without a waypoint ends the detour and is remembered')
    assert(states.travel.tick(machine())~='activate_waypoint','a remembered absence is not tried again in a later game')
    data['act1.RouteTest.no_wp.35']=nil
    charon.now,game.ui,approach.to=old_now,old_ui,old_to; me.x=0; me.y=0; advances,presets=kept,kept_presets
  end
  me.area=5 -- Dark Wood is optional, even with a known preset.
  assert(states.travel.tick(machine())==nil and advances==1,'unloaded optional waypoints must not divert travel')
  local wp={waypoint=true,x=26,y=0}
  objects={wp}
  assert(states.travel.tick(machine())==nil and advances==2,'far optional waypoints must not divert travel')
  wp.x=25; clear=false
  assert(states.travel.tick(machine())==nil and advances==3,'optional waypoints behind walls must not divert travel')
  clear=true
  local m=machine()
  assert(states.travel.tick(m)=='activate_waypoint','a visible waypoint she passes within twenty-five subtiles is taken')
  states.activate_waypoint.enter(m)
  assert(m.data.wp_spawn==wp and presets==4,'optional activation must use the loaded object without a preset detour')
  game.level_info,game.units,game.object_info,map=old_info,old_units,old_object_info,old_map
  fighter.threat,fighter.hostiles,trip.tick=old_threat,old_hostiles,old_trip
end


do
  local old_data,old_map,old_exploration=data,map,exploration_stub
  local old_me={};for name,value in pairs(me) do old_me[name]=value end
  local old_now,old_ui,old_items,old_units=charon.now,game.ui,game.items,game.units
  local old_info,old_object_info,old_waypoints,old_quest=game.level_info,game.object_info,game.waypoints,game.quest
  local old_threat,old_hostiles,old_trip=fighter.threat,fighter.hostiles,trip.tick
  local t,open,known,completed,vendor=10000,false,false,true,false
  local walks,explored,objects=0,0,{}
  data={['act1.RouteTest.gold_farm']=true}
  charon.now=function() return t end
  game.ui=function() return open end
  game.quest=function(id) return {completed=id==1 and completed} end
  game.waypoints=function() return known and {[3]=true,[6]=true} or {} end
  game.items=function() return vendor and {{code='jav',location='container',page=0}} or {} end
  game.units=function(kind) return kind=='object' and objects or {} end
  game.level_info=function(area) return {waypoint=area==3 or area==6,monster_level=area==3 and 2 or 1} end
  game.object_info=function() return {waypoint=true} end
  map={presets=function() return {{type='object',class_id=119,x=100,y=100}} end,
    line_of_sight=function() return true end}
  fighter.threat=function() return nil end
  fighter.hostiles=function() return {} end
  trip.tick=function() return 'moving' end
  exploration_stub={tick=function() explored=explored+1;return 'moving' end}
  me.class,me.difficulty,me.level,me.area,me.in_town='sorceress',0,3,3,false
  me.gold,me.stash_gold,me.mana,me.max_mana,me.life,me.max_life=0,0,0,100,100,100
  local m=machine()
  assert(states.travel.tick(m)=='activate_waypoint' and m.data.wp_resume=='travel',
    'the first post-Den Normal sorceress pass must establish Cold Plains even with no nearby waypoint object')
  states.activate_waypoint.enter(m)
  assert(m.data.wp_timeout==45000 and m.data.wp_spawn.x==100,'Cold Plains recovery anchors get a preset and a bounded forty-five-second budget')
  for _,guard in ipairs{'pre-Den','difficulty','class'} do
    completed=guard~='pre-Den';me.difficulty=guard=='difficulty' and 1 or 0;me.class=guard=='class' and 'barbarian' or 'sorceress'
    objects={}
    assert(states.travel.tick(machine())==nil,'other classes, difficulties and pre-Den travel must not acquire a far recovery anchor: '..guard)
    local nearby={waypoint=true,x=12,y=0};objects={nearby}
    local optional=machine()
    assert(states.travel.tick(optional)=='activate_waypoint','ordinary opportunistic waypoint behavior must remain: '..guard)
    states.activate_waypoint.enter(optional)
    assert(optional.data.wp_timeout==30000 and optional.data.wp_spawn==nearby,'opportunistic Cold Plains activation keeps the thirty-second policy')
  end
  completed=true;me.difficulty=0;me.class='sorceress';objects={}
  vendor=true
  assert(states.travel.tick(machine())~='activate_waypoint','held vendor recovery loot must not wait for a recovery-anchor detour')
  local cash=machine();cash.data.farm_area=3;cash.data.spent={};cash.data.farm_commit={area=3,mode='gold'}
  assert(states.farm.tick(cash)=='retreat' and not cash.data.farm_commit,
    'Cold Plains farming must cash in existing vendor loot before its waypoint detour')
  vendor=false
  local function farm()
    local state=machine()
    state.data.farm_area=3;state.data.spent={};state.data.farm_commit={area=3,mode='gold'}
    return state
  end
  local prior_threat,prior_fight=fighter.threat,fighter.fight
  local fought=0
  fighter.threat=function(_,_,radius)
    assert(radius==12,'recovery-anchor travel must not inherit the farm whole-clear engagement radius')
    return true
  end
  fighter.fight=function() fought=fought+1 end
  m=farm()
  assert(states.farm.tick(m)=='activate_waypoint' and fought==0,
    'optional clear-area fights must not starve selection of the recovery waypoint')
  states.activate_waypoint.enter(m)
  assert(states.activate_waypoint.tick(m)==nil and fought==1,
    'waypoint activation must still defend against travel-range threats')
  fighter.threat,fighter.fight=prior_threat,prior_fight
  m=farm();local commitment=m.data.farm_commit
  assert(states.farm.tick(m)=='activate_waypoint' and m.data.wp_resume=='farm' and m.data.farm_commit==commitment,
    'actual Cold Plains gold farming must acquire its recovery anchor without discarding the farm commitment')
  states.activate_waypoint.enter(m)
  m.data.wp_mover={status='moving',tick=function() walks=walks+1 end}
  t=t+31000
  assert(states.activate_waypoint.tick(m)==nil and walks==1 and not m.data.no_wp,'the recovery anchor must remain active beyond the optional thirty-second limit')
  known=true;open=true
  assert(states.activate_waypoint.tick(m)==nil and m.data.panel_close,'an open waypoint retains the continuation until closure is observed')
  open=false
  assert(states.activate_waypoint.tick(m)=='farm' and not m.data.wp_resume and m.data.farm_commit==commitment
    and not m.data.spent[3],'panel acknowledgement must resume farming and clear only the waypoint resume field')
  open=false;states.farm.enter(m)
  assert(m.data.farm_commit.area==3 and m.data.farm_commit.mode=='gold' and m.data.farm_area==3
    and not m.data.spent[3],'farm re-entry must retain the chosen area rather than invent cleared ground')
  known=false;data['act1.RouteTest.wp.3']=nil
  m=farm();commitment=m.data.farm_commit
  assert(states.farm.tick(m)=='activate_waypoint')
  states.activate_waypoint.enter(m);t=t+45001
  assert(states.activate_waypoint.tick(m)=='farm' and m.data.no_wp==3 and not m.data.wp_resume
    and m.data.farm_commit==commitment and not m.data.spent[3],'timeout must also resume the original farm without clearing its ground or commitment')
  local before=explored
  assert(states.farm.tick(m)==nil and explored==before+1 and not m.data.wp_resume,'an unreachable anchor must not be retried during the same-game farm')
  assert(states.travel.tick(m)==nil,'same-game no_wp must also prevent repeating the attempt during travel')
  me.area=6
  assert(states.travel.tick(m)=='activate_waypoint' and m.data.wp_resume=='travel','later travel activation must replace the prior farm resume intent')
  states.activate_waypoint.enter(m);known=true;open=true
  assert(states.activate_waypoint.tick(m)==nil and m.data.panel_close)
  open=false
  assert(states.activate_waypoint.tick(m)=='travel' and not m.data.wp_resume,'a future travel activation must return to travel after farming resumes')
  open=false;me.area=3
  for _,case in ipairs{{known=true,expected='save_exit'},{known=false,expected='decide'},
    {known=true,area=2,expected='decide'},{known=true,difficulty=1,expected='decide'},
    {known=true,class='barbarian',expected='decide'},{known=true,pre_den=true,expected='decide'}} do
    me.area,me.difficulty,me.class=case.area or 3,case.difficulty or 0,case.class or 'sorceress'
    completed=not case.pre_den;known=case.known;data['act1.RouteTest.wp.3']=nil
    m=farm();m.data.farm_area=me.area;m.data.farm_supply=0;m.data.farm_gain_at=t-90000
    assert(states.farm.tick(m)==case.expected and m.data.spent[me.area],
      'dry refresh needs a usable Normal-sorceress recovery anchor; unknown, unreachable and other farms keep the fallback')
  end
  do -- a ride by waypoint: each step checked against what the game shows within frames, none taken on trust
    local kept_act,kept_levels,kept_unit,kept_motion=act,game.waypoints,game.unit,game.motion
    local retained=false
    game.motion=function()
      return {active=true,pending_action=retained and 1 or 0,queued_action=0x13,pending_type=2,pending_id=7}
    end
    game.unit=function(kind,id) for _,o in ipairs(objects) do if kind=='object' and o.id==id then return o end end end
    local clicks,asked,closed=0,nil,0
    act={ready=function() return true end,interact=function() clicks=clicks+1 end,
      waypoint=function(level) asked=level; open=false end,key=function() closed=closed+1; open=false end}
    local history={[28]=true,[29]=true,[30]=true}
    game.waypoints=function() return history end
    objects={{id=7,waypoint=true,x=2,y=0,mode=2}}
    me.area,me.in_town,me.x,me.y,me.mode=1,true,0,0,5
    local function ride(to)
      local rider=machine(); rider.data.waypoint_to=to
      states.take_waypoint.enter(rider)
      return rider
    end
    -- The panel says it is not hers: off at once, and not hers again this game.
    -- (A level no other case rides to: what is refused stays refused for the game.)
    local rider=ride(27)
    open=false
    assert(states.take_waypoint.tick(rider)==nil and clicks==1,'beside the waypoint she clicks it')
    open=true; t=t+40
    local next_state,why=states.take_waypoint.tick(rider)
    assert(next_state=='decide' and why:find('not activated',1,true) and not asked and closed==1 and not open,
      'the panel says the waypoint is not hers: the ride is off that frame, and the panel closed')
    assert(data['act1.RouteTest.wp.27']==nil,'and her own record of it is struck')
    -- Asked for, and she is still where she was ten frames on: it did not happen.
    asked=nil
    rider=ride(28); open=true; t=t+40
    assert(states.take_waypoint.tick(rider)==nil and asked==28 and not open,'hers: the ride is asked for, once')
    asked=nil; t=t+200
    assert(states.take_waypoint.tick(rider)==nil and asked==nil,'and not asked again while the game has time to answer')
    t=t+240
    next_state,why=states.take_waypoint.tick(rider)
    assert(next_state=='decide' and why:find('no answer in 10 frames',1,true) and asked==nil,
      'ten frames on and still in the same level: the ride did not happen, and that is said')
    -- Asked for, and she is there.
    rider=ride(29); open=true; t=t+40
    states.take_waypoint.tick(rider)
    me.area=29; t=t+80
    next_state,why=states.take_waypoint.tick(rider)
    assert(next_state=='decide' and why=='arrived by waypoint','in the other level a frame or two later, she has arrived')
    -- Clicks that open nothing.
    me.area=1; clicks=0; open=false
    rider=ride(30)
    states.take_waypoint.tick(rider)
    t=t+200; states.take_waypoint.tick(rider)
    assert(clicks==1,'one click is given the frames it takes')
    t=t+240; states.take_waypoint.tick(rider)
    t=t+40; states.take_waypoint.tick(rider)
    assert(clicks==2,'standing there with no panel, she clicks again')
    me.mode=6; retained=true; t=t+200
    assert(states.take_waypoint.tick(rider)==nil and clicks==2,'while she is walking the last steps to it the click is still being answered')
    me.mode=5; retained=false; t=t+440
    next_state,why=states.take_waypoint.tick(rider)
    assert(next_state=='decide' and why:find('would not open: no answer in 10 frames, asked 2 times',1,true) and clicks==2,
      'two clicks that open nothing end the ride')
    -- A walk to it that does not end is a failure of its own: two subtiles are a quarter second.
    clicks=0; rider=ride(31); history[31]=true
    states.take_waypoint.tick(rider); me.mode=6; retained=true
    t=t+40; states.take_waypoint.tick(rider)
    t=t+2000
    next_state,why=states.take_waypoint.tick(rider)
    assert(next_state=='decide' and why:find('execution unfinished after',1,true),'she is two subtiles off: walking for two seconds is not getting there')
    me.mode=5; retained=false
    clicks=0; open=false; me.area=3; me.in_town=false
    local activation=machine()
    states.activate_waypoint.enter(activation)
    activation.data.wp_spawn={x=2,y=0}
    states.activate_waypoint.tick(activation)
    t=t+440; states.activate_waypoint.tick(activation)
    t=t+40; states.activate_waypoint.tick(activation)
    t=t+440; next_state,why=states.activate_waypoint.tick(activation)
    assert(next_state and activation.data.no_wp==3 and clicks==2,
      'waypoint activation owns one two-click budget, not two nested retry budgets')
    clicks=0; open=false; retained=true; me.mode=6
    activation=machine(); states.activate_waypoint.enter(activation)
    activation.data.wp_spawn={x=2,y=0}; activation.data.wp_since=t-29960; activation.data.wp_resume='farm'
    states.activate_waypoint.tick(activation)
    local pending=activation.data.wp_click
    t=t+80
    assert(states.activate_waypoint.tick(activation)==nil and pending.state=='pending'
      and not activation.data.no_wp,'an issued waypoint click must drain across the overall approach deadline')
    open=true; history[3]=true; t=t+40
    assert(states.activate_waypoint.tick(activation)=='farm' and pending.state=='done' and data['act1.RouteTest.wp.3'],
      'a late panel and actual waypoint bit must prove completion before leaving the activation state')
    open=false; history[3]=nil; retained=true
    activation=machine(); states.activate_waypoint.enter(activation)
    activation.data.wp_spawn={x=2,y=0}; activation.data.wp_since=t-29960
    states.activate_waypoint.tick(activation); pending=activation.data.wp_click
    t=t+80; assert(states.activate_waypoint.tick(activation)==nil)
    t=t+800; next_state,why=states.activate_waypoint.tick(activation)
    assert(next_state and pending.state=='failed' and why:find('execution unfinished',1,true),
      'the issued click retains its own finite execution failure after the approach deadline')
    do -- Global dispatch yields to waypoint receipts without blocking their panel successors.
      local prior={state=bot.state,data=bot.data,go=bot.go,tick=bot.tick,ready=game.ready,
        dodge=fighter.dodge,buff=fighter.buff,hostiles=fighter.hostiles,
        gear=bot.swap_gear,players=bot.keep_players}
      local moves,buffs,maintenance,near,rides,reason=0,0,0,0,0,nil
      local waypoint=act.waypoint
      act.waypoint=function(level) rides=rides+1; waypoint(level) end
      game.ready=function() return true end
      fighter.hostiles=function() return near==0 and {} or {{}} end
      fighter.dodge=function() act.move(8,0); return false end
      fighter.buff=function() buffs=buffs+1 end
      act.move=function() moves=moves+1 end
      bot.swap_gear=function() maintenance=maintenance+1 end
      bot.keep_players=function() maintenance=maintenance+1 end
      bot.go=function(self,to,why)
        local state=states[self.state]
        if state.exit then state.exit(self,to) end
        self.state,reason=to,why
      end
      bot.tick=function(self)
        if self.state~='take_waypoint' and self.state~='sync_waypoints' and self.state~='activate_waypoint' then return end
        local to,why=states[self.state].tick(self)
        if to then self:go(to,why) end
      end
      local function begin(state)
        t=t+2500
        me.experience=me.experience+1
        me.area,me.in_town=state=='activate_waypoint' and 3 or 1,state~='activate_waypoint'
        me.alive,me.can_act,me.life=true,true,me.max_life
        bot.state,bot.data,open,asked,retained=state,{waypoint_to=29},false,nil,true
        states[state].enter(bot)
        if state=='activate_waypoint' then bot.data.wp_spawn=objects[1] end
        local before=clicks
        local to,why=states[state].tick(bot)
        assert(to==nil and clicks==before+1, state..' did not send its click: '..tostring(why))
        local receipt=assert(bot.data.wp_click)
        assert(receipt.state=='pending')
        return receipt
      end
      local function owned_tick()
        local grab,dodge,buff,work=quick_grabs,moves,buffs,maintenance
        t=t+40; tick()
        assert(quick_grabs==grab and moves==dodge and buffs==buff and maintenance==work,
          'a waypoint receipt must settle before competing dispatch and maintenance')
      end
      local receipt=begin('sync_waypoints')
      local sent,closes=clicks,closed
      bot.data.panel_close={kind='waypoint'}
      owned_tick()
      assert(receipt.state=='pending' and clicks==sent and closed==closes)
      open=true; owned_tick()
      assert(receipt.state=='done' and closed==closes+1 and bot.state=='decide' and not bot.data.wp_click)

      receipt=begin('take_waypoint')
      sent=clicks
      open=true; owned_tick()
      local ride=assert(bot.data.wp_ride)
      assert(receipt.state=='done' and ride.state=='pending' and asked==29 and clicks==sent and rides==1)
      me.area,me.in_town=29,false
      owned_tick()
      assert(ride.state=='done' and ride.frames==1 and clicks==sent and rides==1 and bot.state=='decide'
        and reason=='arrived by waypoint' and not bot.data.wp_ride and not bot.data.wp_click)

      receipt=begin('activate_waypoint')
      sent,closes=clicks,closed
      near,me.life,open=1,me.max_life*.1,true
      owned_tick()
      assert(bot.state=='save_exit' and receipt.state=='failed' and not bot.data.wp_click)
      assert(receipt.why=='interrupted: waypoint preempted by save_exit' and clicks==sent and closed==closes)
      near=0

      begin('take_waypoint')
      open=true; owned_tick()
      ride=assert(bot.data.wp_ride)
      sent,closes=clicks,closed
      me.area,me.in_town,me.alive=29,false,false
      owned_tick()
      assert(bot.state=='dead' and ride.state=='failed' and not bot.data.wp_ride)
      assert(ride.why=='interrupted: waypoint preempted by dead' and clicks==sent and closed==closes and rides==2)

      local grab,dodge,buff,work=quick_grabs,moves,buffs,maintenance
      bot.state,bot.data='decide',{wp_click={state='pending'},wp_ride={state='pending'}}
      me.alive,me.life=true,me.max_life
      t=t+2500; tick()
      assert(quick_grabs==grab+1 and moves==dodge+1 and buffs==buff+1 and maintenance==work+2,
        'receipt records outside their owner state must not suppress normal dispatch')
      bot.go,bot.tick,bot.state,bot.data=prior.go,prior.tick,prior.state,prior.data
      bot.swap_gear,bot.keep_players=prior.gear,prior.players
      game.ready,fighter.dodge,fighter.buff,fighter.hostiles=prior.ready,prior.dodge,prior.buff,prior.hostiles
    end
    me.mode=5
    act,game.waypoints,game.unit,game.motion=kept_act,kept_levels,kept_unit,kept_motion
    objects={}
  end
  data,map,exploration_stub=old_data,old_map,old_exploration
  charon.now,game.ui,game.items,game.units=old_now,old_ui,old_items,old_units
  game.level_info,game.object_info,game.waypoints,game.quest=old_info,old_object_info,old_waypoints,old_quest
  fighter.threat,fighter.hostiles,trip.tick=old_threat,old_hostiles,old_trip
  for name in pairs(me) do me[name]=nil end;for name,value in pairs(old_me) do me[name]=value end
end

do
  local old_threat,old_hostiles,old_items=fighter.threat,fighter.hostiles,game.items
  fighter.threat=function() return nil end
  fighter.hostiles=function() return {} end
  me.area=2; me.in_town=false; me.gold=120
  game.items=function()
    return {{code='mp1',location='belt'},{code='mp1',location='belt'},
      {code='mp1',location='container',page=0},{code='rvs',location='container',page=0}}
  end
  loot_checks,container_checks=0,0
  states.travel.tick(machine())
  assert(container_checks==0 and loot_checks==1,'six carried plus affordable mana reserves skip containers but retain loot')
  me.gold=60
  states.travel.tick(machine())
  assert(container_checks==1 and loot_checks==2,'below six mana reserves travel may gather containers')
  fighter.threat,fighter.hostiles,game.items=old_threat,old_hostiles,old_items
end

do
  local old_quest,old_upkeep,old_tick=game.quest,fighter.upkeep,bot.tick
  local old_synced,old_town=bot.data.quests_synced,me.in_town
  game.quest=function() return {completed=true,reward_pending=true} end
  bot.state='warm'; bot.data.quests_synced=nil
  me.alive=true; me.in_town=true; me.life=me.max_life
  fighter.upkeep=function() end
  bot.tick=function() end
  tick()
  assert(bot.state=='warm','stale quest bits must not finish a newly loaded campaign before quest synchronization')
  bot.data.quests_synced=true
  fighter.upkeep=function() error('completion must precede upkeep and healing') end
  me.alive=true; me.life=1
  for _,pending in ipairs({false,true}) do
    game.quest=function(id) return {completed=id==6 and not pending,reward_pending=id==6 and pending} end
    for _,state in ipairs({'portal_heal','town'}) do
      bot.state=state
      tick()
      assert(bot.state=='done','Andariel quest credit must end an alive campaign before town or portal healing')
    end
  end
  local dead_ticks=0
  bot.tick=function() dead_ticks=dead_ticks+1 end
  bot.state='portal_heal'; me.alive=false
  tick()
  assert(bot.state=='dead' and dead_ticks==1,'quest credit must not bypass handling a dead character')
  game.quest,fighter.upkeep,bot.tick=old_quest,old_upkeep,old_tick
  bot.data.quests_synced,me.in_town=old_synced,old_town
  me.alive=true; me.life=me.max_life
end
do
  local old_threat,old_hostiles,old_trip,old_items=fighter.threat,fighter.hostiles,trip.tick,game.items
  fighter.threat=function() return nil end
  fighter.hostiles=function() return {} end
  game.items=function() return {} end
  local advances,detours,result=0,0,'moving'
  trip.tick=function() advances=advances+1; return 'moving' end
  exploration_stub={observe=function() end,tick=function(_,player)
    if player.area~=2 then detours=detours+1 end
    return result
  end}
  den=false; me.level=1; me.area=2; me.in_town=false; me.gold=0
  data['act1.RouteTest.gold_farm']=nil
  -- A build that levels before the Den keeps this farm active while it is exercised.
  local sorceress=require('lib.builds').sorceress
  local den_level=sorceress.den_level
  sorceress.den_level=2
  local m=machine(); states.farm.enter(m); states.farm.tick(m)
  m.data.farm_via,m.data.farm_wp_walk={[2]=3},6
  data['act1.RouteTest.wp.3']=true -- a waypoint she has; one she lacks is fetched first (below)
  me.area=1; me.in_town=true
  assert(states.farm.tick(m)==nil,'an exploration detour through town must precede a farm waypoint handoff')
  assert(detours==1 and advances==0,'farm must not overwrite an active exploration detour with a border-return trip')
  me.area=4; me.in_town=false
  states.farm.tick(m)
  assert(detours==2 and advances==0,'exploration ownership must also precede walking to a farm waypoint')
  local old_fight,fights=fighter.fight,0
  fighter.threat=function() return {} end
  fighter.fight=function() fights=fights+1 end
  states.farm.tick(m)
  assert(fights==1 and detours==2,'combat must retain priority over the temporary exploration detour')
  fighter.fight=old_fight; fighter.threat=function() return nil end
  me.area=1; me.in_town=true
  result='outside'
  assert(states.farm.tick(m)=='take_waypoint' and m.data.waypoint_to==3,
    'released exploration ownership must permit the farm waypoint handoff')
  data['act1.RouteTest.wp.3']=nil
  m.data.farm_via,m.data.farm_wp_walk=nil,nil
  states.farm.tick(m)
  assert(detours==4 and advances==1,'released exploration ownership must let farm return to its chosen area')
  exploration_stub=nil
  sorceress.den_level=den_level
  fighter.threat,fighter.hostiles,trip.tick,game.items=old_threat,old_hostiles,old_trip,old_items
end
do
  local old_threat,old_fight=fighter.threat,fighter.fight
  local fought=0
  fighter.threat=function() return {id=80} end
  fighter.fight=function() fought=fought+1 end
  me.area=2; me.in_town=false
  safe_approach=true
  states.travel.tick(machine())
  assert(fought==0,'a proven-safe nearby loot approach can precede discretionary fighting')
  safe_approach=false
  states.travel.tick(machine())
  assert(fought==1,'withdrawn loot safety must hand control to combat on the next tick')
  local old_move=act.move
  local held,moves=true,0
  act.move=function() moves=moves+1 end
  fighter.holds_checked_leg=function(_,player) assert(player==me); return held end
  safe_approach=function(picker,player)
    if not picker.can_walk(player) then return false end
    act.move(2,0)
    return true
  end
  states.travel.tick(machine())
  assert(fought==2 and moves==0,'the Act I loot walk must yield to the checked leg and keep fighting eligible')
  held=false
  states.travel.tick(machine())
  assert(fought==2 and moves==1,'releasing the leg restores the normal loot-walk admission immediately')
  safe_approach,fighter.holds_checked_leg,act.move=false,nil,old_move
  fighter.threat,fighter.fight=old_threat,old_fight
end

do
  local old_dodge,old_tick,old_threat,old_hostiles=fighter.dodge,bot.tick,fighter.threat,fighter.hostiles
  local advanced,dodges=0,0
  me.alive=true; me.in_town=false; me.can_act=true; me.life=100; me.max_life=100
  me.area=2; me.gold=1000; bot.state='travel'; bot.data.quests_synced=true
  fighter.threat=function() return nil end
  fighter.hostiles=function() return {} end
  bot.tick=function() advanced=advanced+1 end
  fighter.dodge=function() dodges=dodges+1; return true end
  local before=quick_grabs
  tick()
  assert(quick_grabs==before+1 and dodges==1 and advanced==0,
    'a nearby pickup must run without stealing an emergency dodge tick')
  fighter.dodge=function() return false end
  tick()
  assert(quick_grabs==before+2 and advanced==1,
    'a nearby pickup must not prevent the campaign from continuing combat or movement')
  bot.state='save_exit'; tick()
  assert(quick_grabs==before+2,'leaving the game must not issue opportunistic pickups')
  bot.state='travel'; me.alive=false; tick()
  assert(quick_grabs==before+2,'a dead character must not issue opportunistic pickups')
  fighter.dodge,bot.tick,fighter.threat,fighter.hostiles=old_dodge,old_tick,old_threat,old_hostiles
end
do
  local explore_module=package.loaded['lib.explore']
  local old_new,old_threat,old_hostiles=explore_module.new,fighter.threat,fighter.hostiles
  local old_items=game.items
  game.items=function() -- a boss reserve, so the search itself is what is tested
    local carried={}
    for i=1,3 do carried[i]={code='hp1',location='container',page=0} end
    return carried
  end
  local made={}
  explore_module.new=function(level,reset)
    local survey={level=level,reset=reset,exhaustive=false,cleanups=0,ticks=0}
    function survey:observe() end
    function survey:tick() self.ticks=self.ticks+1; return 'done' end
    function survey:cleanup()
      if self.exhaustive then return false end
      self.exhaustive=true; self.cleanups=self.cleanups+1; return true
    end
    made[#made+1]=survey
    return survey
  end
  fighter.threat=function() return nil end
  fighter.hostiles=function() return {} end
  me.area=8; me.in_town=false; den=false; safe_approach=false
  local m=machine(); states.clear.enter(m)
  local first=made[1]
  assert(states.clear.tick(m)==nil and #made==1 and first.cleanups==1,
    'normal Den exhaustion must first enable exhaustive cleanup without resetting observations')
  assert(states.clear.tick(m)==nil and #made==2 and made[2].reset and made[2].exhaustive,
    'only exhausted Den cleanup may reset observations, and its next sweep must remain exhaustive')
  assert(not den and not m.data.den_done,'terrain exhaustion must never claim Den quest credit')
  den=true
  assert(states.clear.tick(m)=='portal_heal' and #made==2,
    'actual quest credit must finish the Den before starting another search')

  do -- the Den's elite pack, found without the mana for it, waits until the rest is searched
    local kept={x=me.x,y=me.y,mana=me.mana,max_mana=me.max_mana,attack_mana=fighter.attack_mana,new=explore_module.new}
    den=false; made={}
    local seen={{id=70,x=40,y=0,superunique=true,name='Corpsefire'},{id=71,x=42,y=2,minion=true},{id=72,x=5,y=0}}
    local asked,status='unset','moving'
    fighter.hostiles=function() return seen end
    fighter.threat=function(_,_,_,filter) asked=filter; return nil end
    explore_module.new=function(level,reset,avoid)
      local survey={level=level,reset=reset,avoid=avoid}
      function survey:observe() end
      function survey:tick() return status end
      function survey:cleanup() return true end
      made[#made+1]=survey
      return survey
    end
    me.x,me.y,me.mana,me.max_mana,fighter.attack_mana=0,0,4,40,3
    local hold=machine(); states.clear.enter(hold)
    assert(states.clear.tick(hold)==nil and hold.data.den_pack.held,'short of the mana for it, the pack is left where it stands')
    local zones=made[1].avoid()
    assert(#zones==1 and zones[1].x==41 and zones[1].y==1 and zones[1].radius>=12,'its ground is kept out of the search')
    assert(type(asked)=='function' and not asked(seen[1]) and not asked(seen[2]) and asked(seen[3]),
      'nothing of the pack is fought meanwhile, and the rest is')
    assert(not asked{id=73,x=45,y=0},'nor what stands on its ground')
    assert(asked{id=71,x=3,y=0,minion=true},'but what is upon her is fought, whatever it is')
    assert(not made[1].accept(seen[2]) and made[1].accept(seen[3]),'and the search walks up to none of the pack')
    me.mana=38
    assert(states.clear.tick(hold)==nil and not hold.data.den_pack.held and #made[1].avoid()==0 and asked==nil,
      'with her pool full again the pack is hers')
    me.mana=20
    assert(states.clear.tick(hold)==nil and not hold.data.den_pack.held,'and stays hers while the fight has mana')
    me.mana=4
    assert(states.clear.tick(hold)==nil and hold.data.den_pack.held,'down to her last casts with it alive, she leaves it again')
    status='done'
    local had_scrolls=service.portal_scrolls
    service.portal_scrolls=function() return 1 end -- a scroll in hand is no reason to leave for mana
    assert(states.clear.tick(hold)==nil and hold.data.den_pack.last and not hold.data.den_pack.held and #made==2,
      'with the rest searched the pack is next at once, with what she has: she does not stand and wait for her pool')
    status='moving'
    assert(states.clear.tick(hold)==nil and not hold.data.den_pack.held and asked==nil,'and it is not put off again')
    hold.data.den_pack.gone=true; me.mana=4
    assert(states.clear.tick(hold)==nil and not hold.data.den_pack.held and asked==nil,
      'nor when it has moved and is noted afresh: with the rest searched there is nothing to leave it for')
    service.portal_scrolls=had_scrolls
    local met=machine(); me.mana=38; states.clear.enter(met)
    assert(states.clear.tick(met)==nil and met.data.den_pack.held==false,'found with a full pool, it is fought at once')
    do -- hers and out of sight (she stood off far away): she walks back to where it was
      local kept_to,kept_tick,kept_status,kept_print=approach.to,approach.tick,approach.status,print
      local walked
      print=function() end
      approach.status=nil
      approach.to=function(_,x,y) walked={x=x,y=y}; approach.status='moving' end
      approach.tick=function() end
      local spot={x=met.data.den_pack.x,y=met.data.den_pack.y}
      seen={}; me.x,me.y=spot.x+60,spot.y
      assert(states.clear.tick(met)==nil and walked and walked.x==spot.x and walked.y==spot.y and not met.data.den_pack.gone,
        'hers and out of sight, she walks back to where it was')
      approach.to,approach.tick,approach.status,print=kept_to,kept_tick,kept_status,kept_print
      met.data.pack_mover=nil
    end
    seen={}; me.x,me.y=41,1
    assert(states.clear.tick(met)==nil and met.data.den_pack.gone,'standing where it was with none of it in sight, it is gone')
    me.x,me.y,me.mana,me.max_mana,fighter.attack_mana=kept.x,kept.y,kept.mana,kept.max_mana,kept.attack_mana
    explore_module.new=kept.new
    fighter.threat=function() return nil end
    fighter.hostiles=function() return {} end
  end

  me.area=25; den=false; made={}
  m=machine(); states.countess.enter(m)
  assert(states.countess.tick(m)==nil and #made==1 and made[1].cleanups==1 and not m.data.countess_done,
    'normal cellar exhaustion must retain observations for exhaustive cleanup before abandoning the search')
  assert(states.countess.tick(m)=='save_exit' and m.data.countess_failed and not m.data.countess_done and not m.data.countess_dead,
    'exhaustive cellar exhaustion must abandon the attempt without fabricating a Countess kill')
  explore_module.new,fighter.threat,fighter.hostiles=old_new,old_threat,old_hostiles
  game.items=old_items
end
do
  local travel=package.loaded['lib.travel']
  local old_route,old_now,old_scrolls,old_items=travel.route,charon.now,service.portal_scrolls,game.items
  local old_threat,old_hostiles,old_dry,old_fight,old_dodge=fighter.threat,fighter.hostiles,fighter.out_of_mana,fighter.fight,fighter.dodge
  local old_trip,old_bot_tick=trip.tick,bot.tick
  local t,blocked,fights,advances=20000,true,0,0
  local inventory={{code='jav',location='container',page=0}}
  charon.now=function() return t end
  travel.route=function(from,to)
    if to==1 and from~=1 then return {{to=2},{to=1}} end
    return old_route(from,to)
  end
  service.portal_scrolls=function() return 0 end
  game.items=function() return inventory end
  fighter.threat=function() if blocked then return {id=80} end end
  fighter.hostiles=function() return {} end
  fighter.out_of_mana=function() return true end
  fighter.dodge=function() return false end
  fighter.fight=function() assert(fighter.melee_ok,'funded Den recovery must defend itself without mana'); fights=fights+1 end
  trip.tick=function() advances=advances+1; return 'moving' end
  bot.tick=function() end
  den=false; me.level=3; me.area=8; me.in_town=false; me.alive=true; me.can_act=true
  me.life=100; me.max_life=100; me.gold=120; bot.state='clear'; bot.data={}
  tick()
  assert(bot.state=='clear' and fighter.melee_ok,
    'dry in the unfinished Den with no scroll she does not walk to town for mana: the staff, where she stands')
  local old_near,quiet=bot.near_town,print
  print=function() end
  me.life=49; tick()
  assert(bot.state=='save_exit' and not store.get('act1.abort'),
    'hurt in the Den with nothing to drink and no scroll: no walk home from there, so a new game, where Akara heals her')
  for _=2,4 do bot.state='clear'; bot.data={}; tick() end
  assert(bot.state=='save_exit' and store.get('act1.abort'),
    'the fourth such dead end at one level without gaining one gives the run up')
  store.set('act1.abort',nil)
  do -- "within a screen or so of town": its level next to hers and its edge near
    local kept_route,kept_bounds=travel.route,map.bounds
    travel.route=function() return {{to=1}} end
    map.bounds=function() return me.x+30,me.y-100,200,200 end -- as the binding does: four numbers
    assert(bot.near_town(me),'thirty subtiles from the town is near')
    map.bounds=function() return me.x+80,me.y-100,200,200 end
    assert(not bot.near_town(me),'eighty is not')
    travel.route=function() return {{to=2},{to=1}} end
    map.bounds=function() return me.x+30,me.y-100,200,200 end
    assert(not bot.near_town(me),'nor is anywhere two levels off')
    travel.route,map.bounds=kept_route,kept_bounds
  end
  print=quiet
  bot.near_town=function() return true end
  bot.state='clear'; bot.data={}; tick()
  assert(bot.state=='retreat','hurt within a screen of town she walks home')
  me.life=100
  states.retreat.enter(bot)
  tick(); states.retreat.tick(bot)
  assert(fighter.melee_ok and fights==1 and advances==0,'only blocking combat should delay the retreat path')
  me.area=2; tick(); states.retreat.tick(bot)
  assert(fighter.melee_ok and fights==2,'defensive fallback must survive crossing back into Blood Moor')
  blocked=false; states.retreat.tick(bot)
  assert(advances==1,'the walk home must resume when blockers clear')
  local begun=bot.data.retreat_started
  t=t+1000; states.retreat.enter(bot)
  assert(bot.data.retreat_started==begun,'watchdog replanning must not renew the retreat budget')
  me.area=1; me.in_town=true
  assert(states.retreat.tick(bot)=='decide' and not bot.data.retreat_den and not bot.data.town_done,
    'reaching town must clear recovery flags and permit a service visit')
  bot.data.quests_synced=true; bot.data.waypoints_synced=true; service_needed=true
  assert(states.decide.tick(bot)=='town','same-game recovery must visit the vendor')
  service_tick=function() inventory={}; me.gold=714; service_needed=false end
  assert(states.town.tick(bot)=='decide' and #inventory==0 and me.gold==714,
    'completed town services must retain their sale proceeds in the same game')
  assert(states.decide.tick(bot)=='travel' and route_goal==8,'after shopping the unfinished Den remains the goal')
  me.area=8; me.in_town=false
  assert(states.decide.tick(bot)=='clear','returning to the same Den must resume its clear')

  fighter.out_of_mana=function() return false end
  inventory={}; me.gold=0; me.life=49; bot.state='clear'; tick()
  assert(bot.state=='retreat','non-emergency low life without healing must preserve the unfinished Den')
  service.portal_scrolls=function() return 1 end
  bot.state='clear'; tick()
  assert(bot.state=='portal_heal','an available portal remains the preferred recovery path')
  service.portal_scrolls=function() return 0 end
  states.retreat.enter(bot)
  trip.tick=function() return 'failed' end
  local invalidated,old_invalidate=0,map.invalidate
  map.invalidate=function(scope) assert(scope==nil); invalidated=invalidated+1 end
  assert(states.retreat.tick(bot)==nil and invalidated==1 and chosen==1,
    'a failed walk home is planned once more: leaving the game from the Den resets its clear')
  assert(states.retreat.tick(bot)=='save_exit','a failed recovery path must exit finitely')
  map.invalidate=old_invalidate; bot.data.retreat_replanned=nil
  trip.tick=old_trip; blocked=true
  t=bot.data.retreat_started+60000
  assert(states.retreat.tick(bot)==nil,'the walk out of the Den is given longer: leaving the game there undoes the clear')
  t=bot.data.retreat_started+150000
  assert(states.retreat.tick(bot)=='save_exit','blockers cannot monopolize the retreat indefinitely')
  do -- a level gained on the walk home refills life and mana: turn back
    local kept_life,kept_mana,kept_max=me.life,me.mana,me.max_mana
    local kept_started,kept_den=bot.data.retreat_started,bot.data.retreat_den
    me.life,me.mana,me.max_mana=me.max_life,40,40
    assert(states.retreat.tick(bot)=='decide' and not bot.data.retreat_started,
      'a retreat whose reason is gone returns to the plan')
    me.life,me.mana,me.max_mana=kept_life,kept_mana,kept_max
    bot.data.retreat_started,bot.data.retreat_den=kept_started,kept_den
  end
  local dodges=0
  fighter.dodge=function() dodges=dodges+1; return true end
  bot.state='retreat'; me.life=100; me.x=me.x+6
  tick()
  assert(bot.state=='save_exit' and dodges==0,'global dodging must not bypass the recovery deadline')
  fighter.dodge=function() return false end
  bot.data.retreat_started=t
  bot.state='retreat'; me.life=10
  fighter.hostiles=function() return {{id=80}} end
  tick()
  assert(bot.state=='save_exit','emergency chicken must still override same-game Den recovery')
  bot.data.retreat_started=t
  me.life=100; me.can_act=false; bot.state='retreat'; me.x=me.x+6
  tick(); t=t+5001; tick()
  assert(bot.state=='save_exit','a frozen recovery client must retain the emergency exit')
  me.can_act=true; bot.data.retreat_started=nil; bot.data.retreat_den=nil
  do
    local old_ui,old_waypoints,old_key=game.ui,game.waypoints,act.key
    local old_known=data['act1.RouteTest.wp.6']
    local open,closed,owner_ticks=false,0,0
    game.ui=function() return open end
    game.waypoints=function() return {[6]=true} end
    act.key=function(key) assert(key==27); open=false; closed=closed+1 end
    fighter.hostiles=function() return {} end
    fighter.dodge=function() dodges=dodges+1; return true end
    bot.tick=function(self)
      owner_ticks=owner_ticks+1
      local next_state=states.activate_waypoint.tick(self)
      if next_state then self:go(next_state) end
    end
    me.area,me.life=6,100
    bot.state='activate_waypoint'
    bot.data.wp_since,bot.data.wp_timeout=t-90001,90000
    bot.data.wp_spawn={x=100,y=100}
    tick()
    assert(bot.state=='travel' and bot.data.no_wp==6 and owner_ticks==1 and dodges==0,
      'global dodging must not bypass an expired waypoint attempt')
    bot.state='activate_waypoint'; bot.data.no_wp=nil; open=true; me.x=me.x+6
    tick()
    assert(bot.state=='travel' and closed==1 and not open and owner_ticks==2 and dodges==0,
      'the expired waypoint owner must still acknowledge and close an already open panel')
    game.ui,game.waypoints,act.key=old_ui,old_waypoints,old_key
    data['act1.RouteTest.wp.6']=old_known
    bot.data.wp_since,bot.data.wp_timeout=nil,nil
  end
  do
    local old_ui,old_log,old_elapsed=game.ui,act.quest_log,bot.elapsed
    local open,closed,owner_ticks=true,0,0
    game.ui=function(name) return name=='quests' and open end
    act.quest_log=function(want) assert(want==false); closed=closed+1 end
    bot.elapsed=function() return 10001 end
    bot.tick=function(self)
      owner_ticks=owner_ticks+1
      local next_state=states.sync_quests.tick(self)
      if next_state then self:go(next_state) end
    end
    bot.state='sync_quests'; states.sync_quests.enter(bot); bot.data.quest_sync.started=t-10001; me.x=me.x+6
    tick()
    assert(bot.state=='sync_quests' and closed==1 and open and owner_ticks==1 and dodges==0,
      'expired field quest sync must close its panel even when global dodges consume every tick')
    open=false; tick()
    assert(bot.state=='save_exit' and owner_ticks==2 and dodges==0,
      'expired quest sync must reset finitely after closing the panel')
    game.ui,act.quest_log,bot.elapsed=old_ui,old_log,old_elapsed
    bot.data.quest_sync=nil
  end
  service_needed,service_tick=false,nil
  travel.route,charon.now,service.portal_scrolls,game.items=old_route,old_now,old_scrolls,old_items
  bot.near_town=old_near
  fighter.threat,fighter.hostiles,fighter.out_of_mana,fighter.fight,fighter.dodge=old_threat,old_hostiles,old_dry,old_fight,old_dodge
  trip.tick,bot.tick=old_trip,old_bot_tick
end
do
  local old_items,old_waypoints,old_quest,old_units=game.items,game.waypoints,game.quest,game.units
  local old_threat,old_hostiles,old_fight=fighter.threat,fighter.hostiles,fighter.fight
  local old_map,old_mana,old_max_mana=map,me.mana,me.max_mana
  map={line_of_sight=function() return true end}
  local carried=6
  game.items=function()
    local items={}
    for i=1,carried do items[i]={code=i==1 and 'rvs' or 'mp1',location='belt'} end
    return items
  end
  game.waypoints=function() return {} end
  fighter.threat=function() return nil end
  fighter.hostiles=function() return {} end
  den=true; me.class='sorceress'; me.difficulty=0; me.level=5; me.area=3; me.in_town=false; me.gold=0
  data['act1.RouteTest.gold_farm']=nil
  assert(states.decide.tick(machine())=='travel' and route_goal==37 and not data['act1.RouteTest.tower_prep'],
    'preparation must not divert the sorceress before reaching Black Marsh')
  me.area=6
  me.level=4
  assert(states.decide.tick(machine())=='travel' and route_goal==37 and not data['act1.RouteTest.tower_prep'],
    'reaching Black Marsh before level five must not start preparation early')
  me.level=5; me.area=7
  game.waypoints=function() return {[6]=true} end
  assert(states.decide.tick(machine())=='travel' and route_goal==25 and data['act1.RouteTest.tower_prep'],
    'reaching level five after activating Black Marsh must still start preparation')
  me.area=6; game.waypoints=function() return {} end
  assert(states.decide.tick(machine())=='travel' and route_goal==25 and chosen==25 and data['act1.RouteTest.tower_prep'],
    'level-five Normal sorceress reaching Black Marsh must prepare in the Tower despite its area level')
  carried=2
  assert(states.decide.tick(machine())=='travel' and route_goal==25,
    'two carried reserves permit Tower entry when six are genuinely unaffordable')
  for _,count in ipairs({2,4,5}) do
    carried=count; me.gold=884; data['act1.RouteTest.gold_farm']=nil
    assert(states.decide.tick(machine())=='travel' and route_goal==25 and not data['act1.RouteTest.gold_farm'],
      'two to five carried reserves must permit Tower departure without starting funded recovery')
  end
  carried=0; data['act1.RouteTest.gold_farm']=nil
  assert(states.decide.tick(machine())=='retreat' and data['act1.RouteTest.gold_farm'],
    'zero carried reserves must still restock before Tower departure')
  carried=1; me.gold=300
  assert(states.decide.tick(machine())=='retreat' and data['act1.RouteTest.gold_farm'],
    'affordable six-potion reserve must be bought before Tower departure')
  me.area=1; me.in_town=true
  local m=machine(); m.data.town_done=nil
  assert(states.decide.tick(m)=='town','Tower reserve must use existing recovery shopping')
  me.in_town=false; me.area=6; carried=0; me.gold=0
  assert(states.decide.tick(machine())=='farm','truly poor preparation must retain resource recovery instead of entering dry')
  carried=2
  assert(states.farm.tick(machine())=='decide','Tower recovery must end at two carried reserves when six are unaffordable')
  assert(states.decide.tick(machine())=='travel' and route_goal==25 and not data['act1.RouteTest.gold_farm'],
    'an earlier shortage must not change the two-reserve Tower entry rule')
  carried=6
  assert(states.decide.tick(machine())=='travel' and route_goal==25,
    'a persistent preparation phase must resume after resupply')
  local old_scrolls,old_route=service.portal_scrolls,package.loaded['lib.travel'].route
  package.loaded['lib.travel'].route=function(from,to)
    if from==21 and to==1 then return {{to=20},{to=6},{to=1}} end
    return old_route(from,to)
  end
  me.area=21; carried=5; me.gold=60
  data['act1.RouteTest.gold_farm']=true
  assert(states.decide.tick(machine())=='travel' and route_goal==25 and not data['act1.RouteTest.gold_farm'],
    'an ongoing Tower descent must not chase six reserves after consuming one potion')
  carried=1; me.gold=360; me.mana=0; me.max_mana=100
  data['act1.RouteTest.gold_farm']=true
  assert(states.decide.tick(machine())=='travel' and route_goal==25 and not data['act1.RouteTest.gold_farm'],
    'one carried reserve must commit to the Tower descent even when six are affordable')
  carried=0; me.mana=100
  data['act1.RouteTest.gold_farm']=true
  assert(states.decide.tick(machine())=='travel' and route_goal==25 and not data['act1.RouteTest.gold_farm'],
    'full mana with no potions must continue the Tower descent instead of shopping')
  for _,resupply in ipairs({{potions=1,mana=0},{potions=0,mana=50}}) do
    local retreat=machine(); retreat.data.farm_area=2; retreat.data.farm_commit={area=2,mode='gold'}
    data['act1.RouteTest.gold_farm']=true
    carried,me.mana=resupply.potions,resupply.mana
    assert(states.farm.tick(retreat)=='decide' and not retreat.data.farm_commit,
      'a potion pickup or mana regeneration must cancel an in-progress resource retreat inside the Tower')
    assert(states.decide.tick(retreat)=='travel' and route_goal==25 and not data['act1.RouteTest.gold_farm'])
  end
  carried=0
  me.area=25; me.mana=50
  assert(states.decide.tick(machine())=='countess','half mana with no reserves must still reach the Countess state')
  me.area=21; me.mana=49; service.portal_scrolls=function() return 1 end
  assert(states.decide.tick(machine())=='portal_heal','below half mana without a carried reserve must preserve descent through a portal')
  service.portal_scrolls=function() return 0 end
  assert(states.decide.tick(machine())=='save_exit','a funded Tower shortage without a portal retains finite town recovery')
  game.units=function(kind) return kind=='object' and {{x=me.x,y=me.y,portal=true,owner_name=me.name}} or {} end
  assert(states.decide.tick(machine())=='portal_heal','an existing owned portal preserves the descent without another scroll')
  game.units=function(kind) return kind=='object' and {{x=me.x,y=me.y,portal=true,class_id=59,owner_name=''}} or {} end
  assert(states.decide.tick(machine())=='portal_heal','portal availability must match the delayed-owner fallback used by portal recovery')
  game.units=old_units
  do
    local old_dry,old_dodge,old_tick,old_state,old_data=fighter.out_of_mana,fighter.dodge,bot.tick,bot.state,bot.data
    fighter.out_of_mana=function() return true end
    fighter.threat=function() return {id=90} end
    fighter.dodge=function() return false end
    bot.tick=function() end
    bot.state='travel'; bot.data={quests_synced=true}
    me.alive=true; me.can_act=true; me.life=me.max_life; me.mana=0
    service.portal_scrolls=function() return 1 end
    local old_ran_dry,old_gold=fighter.dry,me.gold
    fighter.dry=function() return true end
    me.gold=0; me.stash_gold=0
    tick()
    assert(bot.state=='travel','dry on the way with nothing to buy mana with, the walk goes on')
    me.gold=360
    tick()
    assert(bot.state=='portal_heal','actual dry combat must still recover during a committed Tower descent')
    service.portal_scrolls=function() return 0 end
    bot.state='travel'; tick()
    assert(bot.state=='travel','dry on the way without a portal is no reason to leave the game')
    service.portal_scrolls=function() return 1 end
    fighter.dry,me.gold=old_ran_dry,old_gold
    fighter.out_of_mana,fighter.dodge,bot.tick,bot.state,bot.data=old_dry,old_dodge,old_tick,old_state,old_data
    fighter.threat=function() return nil end
  end
  local restock=machine(); states.portal_heal.enter(restock)
  me.area=1; me.in_town=true; carried=2; me.gold=240
  assert(states.portal_heal.tick(restock)=='decide' and restock.data.return_logged,
    'a Tower portal return needs two carried reserves, even when six are affordable in town')
  me.area=6; me.in_town=false
  assert(states.decide.tick(machine())=='retreat','already active recovery must still buy six affordable reserves before Tower departure')
  carried=0; me.mana=100
  assert(states.decide.tick(machine())=='retreat','full mana must not bypass the Black Marsh departure reserve')
  me.area=3
  assert(states.decide.tick(machine())=='retreat','full mana must not bypass reserve recovery outside the Tower')
  service.portal_scrolls,package.loaded['lib.travel'].route=old_scrolls,old_route
  carried=6; me.gold=0
  me.area=25
  assert(states.decide.tick(machine())=='countess','preparation must use the Countess state in her cellar')
  game.quest=function(id) return {completed=id==1,completed_this_game=id==5} end
  m=machine(); states.countess.enter(m)
  data['act1.RouteTest.tower_cleared']=nil;safe_approach=true
  assert(states.countess.tick(m)==nil and m.data.countess_dead and not m.data.countess_done
    and not data['act1.RouteTest.tower_cleared'],'death alone must not record the first clear while loot work is still active')
  safe_approach=false
  assert(states.countess.tick(m)=='decide' and m.data.countess_done and m.data.countess_dead,
    'actual Countess credit must finish and loot the successful run')
  assert(data['act1.RouteTest.tower_cleared'],'only actual Countess death and completed looting must record the first clear')
  assert(states.decide.tick(m)=='save_exit','a still-unprepared build may choose another cleared Countess descent')
  me.area=1; me.in_town=true
  game.quest=function(id) return {completed=id==1 or id==5} end
  assert(states.decide.tick(machine())=='travel' and route_goal==25,
    'new game-local flags must allow another run while the persistent preparation phase survives')
  me.area=25; me.in_town=false
  local fights=0
  fighter.fight=function() fights=fights+1 end
  game.units=function(kind) return kind=='monster' and {{id=99,name='The Countess',alive=true,x=1,y=0}} or {} end
  m=machine(); states.countess.enter(m)
  assert(states.countess.tick(m)==nil and fights==1 and not m.data.countess_dead and not m.data.countess_done,
    'persistent quest completion must not replace killing the living Countess in a new game')
  local searched=0
  map.line_of_sight=function() return false end
  exploration_stub={tick=function() searched=searched+1; return 'moving' end}
  m=machine(); states.countess.enter(m)
  assert(states.countess.tick(m)==nil and fights==1 and searched==1,
    'a loaded Countess behind a wall must leave navigation active instead of repeating an empty fight')
  map.line_of_sight=function() return true end
  exploration_stub=nil
  game.units=old_units
  me.level=11
  assert(states.decide.tick(machine())=='save_exit' and data['act1.RouteTest.tower_prep_done']
    and not data['act1.RouteTest.tower_prep'],'finishing inside the Tower must exit instead of walking up five floors')
  me.area=1; me.in_town=true
  assert(states.decide.tick(machine())=='travel' and route_goal==37 and data['act1.RouteTest.tower_prep_done']
    and not data['act1.RouteTest.tower_prep'],'level eleven must resume Andariel with no rune requirement')
  game.waypoints=function() return {[6]=true} end
  m=machine()
  assert(states.decide.tick(m)=='take_waypoint' and m.data.waypoint_to==6,
    'completed preparation must use the Black Marsh waypoint toward Andariel when known')
  game.waypoints=function() return {} end
  me.level=7; me.class='barbarian'; me.area=6; me.in_town=false
  assert(states.decide.tick(machine())=='travel' and route_goal==37,'supplied other classes must keep their main route')
  me.class='sorceress'; me.level=5; me.difficulty=1
  data['act1.RouteTest.tower_prep_done']=nil
  assert(states.decide.tick(machine())=='travel' and route_goal==37 and not data['act1.RouteTest.tower_prep'],
    'the targeted preparation route applies only to Normal')
  me.difficulty=0; me.area=6
  states.decide.tick(machine())
  me.area=25
  game.quest=function(id) return {completed=id==1} end
  game.units=function() return {} end
  exploration_stub={tick=function() return 'done' end,cleanup=function() return false end}
  for attempt=1,3 do
    m=machine(); states.countess.enter(m)
    assert(states.countess.tick(m)==(attempt<3 and 'save_exit' or 'decide') and m.data.countess_failed
      and not m.data.countess_done and not m.data.countess_dead,'failed Countess sweeps must abort and reconsider the optional job on attempt three')
    assert(data['act1.RouteTest.tower_failures']==attempt,'failure budget must survive fresh game-local state')
  end
  assert(states.decide.tick(machine())=='save_exit' and data['act1.RouteTest.tower_prep_done'],
    'exhausted preparation retries must leave the Tower for the main route without failing Act 1')
  exploration_stub=nil
  for _,flag in ipairs({'tower_prep','tower_prep_done','tower_failures','tower_cleared','tower_started','gold_farm'}) do data['act1.RouteTest.'..flag]=nil end
  game.items,game.waypoints,game.quest,game.units=old_items,old_waypoints,old_quest,old_units
  fighter.threat,fighter.hostiles,fighter.fight=old_threat,old_hostiles,old_fight
  map=old_map
  me.mana,me.max_mana=old_mana,old_max_mana
end

do
  local strategy=require 'lib.strategy'
  local strategy_map=map
  map={presets=function() return {} end,line_of_sight=function() return true end}
  local leveling,routing=package.loaded['lib.leveling'],package.loaded['lib.travel']
  local old_choose,old_prior,old_route=strategy.choose,leveling.prior,routing.route
  local old_known,old_skills=fighter.known_skills,game.skills
  local old_items,old_waypoints,old_quest,old_now=game.items,game.waypoints,game.quest,charon.now
  local before_me={}; for name,value in pairs(me) do before_me[name]=value end
  local keys={'tower_prep','tower_prep_done','tower_started','tower_cleared','tower_failures','gold_farm'}
  local before_flags={}; for _,name in ipairs(keys) do before_flags[name]=data['act1.RouteTest.'..name] end
  local seen,known={},{}
  local t,wp,quest_cleared,missing_tower,missing_main=500000,true,false,false,false
  strategy.choose=function(self,context)
    local action,scores=old_choose(self,context)
    seen[#seen+1]={context=context,action=action,scores=scores}
    return action,scores
  end
  charon.now=function() return t end
  fighter.known_skills=function() return known end
  game.quest=function(id) return {completed=id==1 or id==5 and quest_cleared} end
  game.waypoints=function() return wp and {[6]=true} or {} end
  game.items=function()
    local items={}; for i=1,6 do items[i]={code='mp1',location='belt'} end; return items
  end
  leveling.prior=function(area,which,level)
    assert((area==25 or area==7) and which.element=='lightning' and level==me.level,
      'strategy must compare Countess with the next Black Marsh main-route area using the build prior')
    return 1
  end
  routing.route=function(from,to)
    if to==25 and missing_tower then return nil end
    if from==6 and to==37 then return not missing_main and {{to=7},{to=26},{to=37}} or nil end
    if from==to then return {} end
    if to==25 then
      local route={}; if from==1 then route[#route+1]={to=6} end
      for area=from>=20 and from+1 or 20,25 do route[#route+1]={to=area} end
      return route
    end
    if to==7 then return from==6 and {{to=7}} or {{to=6},{to=7}} end
    if to==37 then return {{to=6},{to=7},{to=37}} end
    return {{to=to}}
  end
  local function reset()
    for _,name in ipairs(keys) do data['act1.RouteTest.'..name]=nil end
    me.class,me.difficulty,me.level,me.area,me.in_town,me.gold='sorceress',0,5,6,false,0
    me.life,me.max_life,me.mana,me.max_mana=100,100,100,100
    known={['Charged Bolt']={base_level=3,level=3}}
    wp,quest_cleared,missing_tower,missing_main=true,false,false,false
  end
  local function prepared()
    known={['Charged Bolt']={base_level=4,level=4,usable=false},
      ['Frost Nova']={base_level=1,level=1,usable=false},['Static Field']={base_level=1,level=1,usable=false}}
  end
  reset()
  assert(states.decide.tick(machine())=='travel' and seen[#seen].action=='tower',
    'missing controls at level five must select optional Tower preparation')
  local initial=data['act1.RouteTest.tower_started']
  local context=seen[#seen].context
  assert(initial==t and context.tower_ms==0 and context.first_clear and not context.reset
    and context.tower_hops==6 and context.progress_hops==1,'first selection must start the wall clock and compare actual route hops')
  t=t+1000; me.area=1; me.in_town=true
  assert(states.decide.tick(machine())=='take_waypoint' and data['act1.RouteTest.tower_started']==initial
    and seen[#seen].context.tower_ms==1000 and seen[#seen].context.progress_hops==2,
    'town and fresh game-local state must preserve preparation time and waypoint approach cost')
  me.area=21; me.in_town=false; me.level=6; prepared()
  assert(states.decide.tick(machine())=='travel' and seen[#seen].action=='tower' and seen[#seen].context.committed,
    'a prepared level-six character must finish a committed descent')
  me.area=25; data['act1.RouteTest.tower_cleared']=true
  known={['Charged Bolt']={base_level=3,level=3}}
  local m=machine();m.data.countess_done=true;t=t+1000
  assert(states.decide.tick(m)=='save_exit' and seen[#seen].action=='tower','missing controls may justify refreshing a completed descent')
  context=seen[#seen].context
  assert(context.reset and not context.first_clear and not context.committed and context.tower_ms==2000
    and context.tower_hops==6 and data['act1.RouteTest.tower_started']==initial,
    'repeat preparation must cost a fresh Black Marsh descent and retain its original wall clock')
  wp=false;states.decide.tick(m)
  assert(seen[#seen].context.tower_hops==7,'a repeat without the Black Marsh waypoint must cost the route from town')
  wp=true;prepared();me.mana=0;me.level=10
  assert(states.decide.tick(m)=='save_exit' and seen[#seen].action=='progress' and data['act1.RouteTest.tower_prep_done']
    and not data['act1.RouteTest.tower_prep'],'prepared level ten after Countess must exit for the main route rather than repeat until eleven')
  context=seen[#seen].context
  assert(context.bolt_rank==4 and context.nova and context.static,'learned readiness must survive unusable skills and temporary zero mana')
  local calls=#seen;me.area=6;me.level=5;known={}
  assert(states.decide.tick(machine())=='travel' and chosen==7 and #seen==calls,
    'permanent optional completion must not re-enter Tower preparation')
  reset();known={['Charged Bolt']={base_level=0,level=8},['Frost Nova']={base_level=0,level=3},['Static Field']={base_level=1,level=0}}
  states.decide.tick(machine());context=seen[#seen].context
  assert(context.bolt_rank==0 and not context.nova and not context.static,'rank-zero grants and absent effective controls cannot establish learned readiness')
  reset();fighter.known_skills=saved['lib.combat'].known_skills
  game.skills=function() return {{name='Charged Bolt',base_level=1,level=8,owner=123},
    {name='Frost Nova',base_level=1,level=3,owner=123},{name='Static Field',base_level=1,level=3,owner=123}} end
  states.decide.tick(machine());context=seen[#seen].context
  assert(context.bolt_rank==0 and not context.nova and not context.static,'item-owned grants must remain excluded by innate skill collection')
  fighter.known_skills=function() return known end
  reset();me.area=21;data['act1.RouteTest.tower_failures']=3
  assert(states.decide.tick(machine())=='save_exit' and seen[#seen].action=='progress'
    and seen[#seen].context.tower_unavailable and not seen[#seen].context.committed,
    'the failure limit must release optional Tower commitment instead of failing Act 1')
  me.area=1;me.in_town=true
  assert(states.decide.tick(machine())=='take_waypoint','failure-limit completion must preserve the main-route waypoint return')
  reset();me.area=21;data['act1.RouteTest.tower_failures']=1
  m=machine();m.data.countess_failed=true
  assert(states.decide.tick(m)=='save_exit' and seen[#seen].action=='tower' and not seen[#seen].context.committed
    and not data['act1.RouteTest.tower_prep_done'],'an optional failure may retry only when the model still chooses Tower')
  assert(seen[#seen].context.reset and seen[#seen].context.tower_hops==6,
    'a failed sweep retry must include the reset and a fresh descent from the known Black Marsh waypoint')
  wp=false;states.decide.tick(m)
  assert(seen[#seen].context.reset and seen[#seen].context.tower_hops==7,
    'a failed sweep without its waypoint must include the full town departure cost')
  reset();me.area=21;me.level=10;prepared();data['act1.RouteTest.tower_cleared']=true;data['act1.RouteTest.tower_failures']=1
  m=machine();m.data.countess_failed=true
  assert(states.decide.tick(m)=='save_exit' and seen[#seen].action=='progress' and data['act1.RouteTest.tower_prep_done'],
    'a prepared build may abandon a failed optional attempt before exhausting the retry cap')
  reset();missing_tower=true
  assert(states.decide.tick(machine())=='travel' and chosen==7 and seen[#seen].context.tower_unavailable
    and seen[#seen].scores[2]==nil,'a missing optional Tower route must leave the main route available')
  reset();missing_main=true;calls=#seen
  assert(states.decide.tick(machine())=='failed' and #seen==calls and not data['act1.RouteTest.tower_prep_done'],
    'an unknown next main area must retain existing missing-route failure without inventing a strategy context')
  reset();quest_cleared=true;states.decide.tick(machine())
  assert(not seen[#seen].context.first_clear,'persistent Tower quest credit also excludes first-clear utility')
  reset();leveling.prior=function() return nil end;states.decide.tick(machine())
  assert(seen[#seen].context.tower_value==0 and seen[#seen].context.progress_value==0,'missing raw priors must be explicit zero observations')
  leveling.prior=old_prior
  for _,class in ipairs{'barbarian','sorceress'} do
    reset();me.class=class;me.difficulty=class=='sorceress' and 1 or 0;calls=#seen
    assert(states.decide.tick(machine())=='travel' and #seen==calls,'other classes and non-Normal games must retain existing routing')
  end
  strategy.choose,leveling.prior,routing.route=old_choose,old_prior,old_route
  map=strategy_map
  fighter.known_skills,game.skills=old_known,old_skills
  game.items,game.waypoints,game.quest,charon.now=old_items,old_waypoints,old_quest,old_now
  for name in pairs(me) do me[name]=nil end;for name,value in pairs(before_me) do me[name]=value end
  for _,name in ipairs(keys) do data['act1.RouteTest.'..name]=before_flags[name] end
end

do
  local old_trip,old_target,old_reason,old_map=trip.tick,trip.target,trip.reason,map
  local old_threat,old_hostiles,old_units=fighter.threat,fighter.hostiles,game.units
  fighter.threat=function() return nil end
  fighter.hostiles=function() return {} end
  game.units=function() return {} end
  map={invalidate=function() end}
  trip.target,trip.reason=22,'movement refused'
  for attempt=1,4 do
    me.area=21; me.in_town=false
    trip.tick=function() return 'failed' end
    local m=machine(); m.data.failures=3
    assert(states.travel.tick(m)==(attempt<4 and 'save_exit' or 'failed'),
      'repeated failures at the same destination must exhaust the persistent game-reset budget')
    me.area=6; trip.tick=function() return 'arrived' end
    assert(states.travel.tick(machine())=='decide' and data['act1.RouteTest.travel_resets']==attempt,
      'reaching an earlier waypoint after rejoining must not erase the failing destination budget')
  end
  me.area=22
  assert(states.travel.tick(machine())=='decide' and not data['act1.RouteTest.travel_resets']
    and not data['act1.RouteTest.travel_reset_target'],'reaching the failed destination clears its recovery budget')
  trip.tick,trip.target,trip.reason,map=old_trip,old_target,old_reason,old_map
  fighter.threat,fighter.hostiles,game.units=old_threat,old_hostiles,old_units
end
do
  local old_items,old_units,old_quest,old_map=game.items,game.units,game.quest,map
  local old_scrolls,old_antidote=service.portal_scrolls,service.prepare_antidote
  local old_hostiles,old_fight=fighter.hostiles,fighter.fight
  local inventory,close,scrolls,fights,complete={},false,1,0,false
  game.items=function() return inventory end
  game.units=function(kind) return kind=='monster' and {
    {id=90,name='The Countess',class_id=156,alive=true,x=10,y=0}} or {} end
  game.quest=function(id) return {completed=complete and id==6} end
  map={line_of_sight=function() return true end}
  service.portal_scrolls=function() return scrolls end
  service.prepare_antidote=function() end
  fighter.hostiles=function() return close and {{id=91}} or {} end
  fighter.fight=function() fights=fights+1 end
  me.in_town=false; me.level=7; me.x=0; me.y=0; me.gold=180; me.stash_gold=0
  for _,entry in ipairs({{'countess',25},{'andariel',37}}) do
    local state=states[entry[1]]
    me.area=entry[2]
    local m=machine()
    assert(state.tick(m)=='portal_heal' and m.data.boss_supply_attempted==me.area,
      'an empty healing reserve must be restocked from a quiet boss approach')
    local before=fights
    assert(state.tick(m)==nil and fights==before+1,
      'a failed healing purchase must not loop through the same pre-boss visit')
    for _,item in ipairs({{code='hp1',location='container',page=0},{code='rvs',location='belt',grid_x=0}}) do
      inventory={item,item,item}
      local fresh=machine()
      fresh.data.boss_supply_attempted=me.area
      assert(state.tick(fresh)==nil and not fresh.data.boss_supply_attempted,
        'a boss reserve of healing or rejuvenation must suppress the visit and clear its attempt latch')
    end
    inventory={}; me.gold=0; me.stash_gold=180
    assert(state.tick(m)==nil,'once the fight is on, the reserve is no reason to leave it')
    assert(state.tick(machine())=='portal_heal','stash gold must fund healing restock')
    me.stash_gold=0; inventory={{code='jav',location='container',page=0}}
    assert(state.tick(machine())=='portal_heal','saleable loot must fund healing before approaching the boss')
    inventory={}
    assert(state.tick(machine())==nil,'an unfunded boss approach must not take an empty shopping trip')
    me.gold=120
    assert(state.tick(machine())==nil,'cash for two mana potions alone cannot fund healing as well')
    inventory={{code='mp1',location='container',page=0},{code='mp1',location='container',page=0}}
    me.gold=60
    assert(state.tick(machine())=='portal_heal','carried mana leaves the full healing budget available')
    inventory={}
    me.gold=180; close=true
    assert(state.tick(machine())==nil,'close threats must be handled before pre-boss shopping')
    close=false; scrolls=0
    assert(state.tick(machine())==nil,'pre-boss shopping must not require walking back through the dungeon')
    scrolls=1
  end
  complete=true
  assert(states.andariel.tick(machine())=='done','quest completion must bypass supply preparation')
  game.items,game.units,game.quest,map=old_items,old_units,old_quest,old_map
  service.portal_scrolls,service.prepare_antidote=old_scrolls,old_antidote
  fighter.hostiles,fighter.fight=old_hostiles,old_fight
end
do
  local old_items,old_info,old_quest,old_units=game.items,game.level_info,game.quest,game.units
  local old_act,old_scrolls,old_trip=act,service.portal_scrolls,trip.tick
  local old_hostiles,old_threat,old_lanes=fighter.hostiles,fighter.threat,fighter.missile_lanes
  local inventory,close,ready,scrolls,anchor={},false,true,1,false
  local advances=0
  act={ready=function() return ready end}
  service.portal_scrolls=function() return scrolls end
  trip.tick=function() advances=advances+1; return 'moving' end
  fighter.hostiles=function(_,_,radius) return close and radius==12 and {{id=90}} or {} end
  fighter.threat=function() return nil end
  fighter.missile_lanes={}
  game.items=function() return inventory end
  game.units=function() return {} end
  game.level_info=function() return {waypoint=anchor} end
  game.quest=function(id) return {completed=id==1 and den} end
  me.area=4; me.in_town=false; me.gold=180; me.stash_gold=0; den=true
  local m=machine()
  assert(states.travel.tick(m)=='portal_heal' and advances==0,
    'quiet travel with empty healing reserves and a funded minimum mana-plus-healing budget must restock')
  inventory={{code='hp1',location='belt'}}
  assert(states.travel.tick(m)==nil and advances==1,
    'a failed shopping visit leaving one healing potion must not loop in the same area')
  me.area=5
  assert(states.travel.tick(m)=='portal_heal','a different area permits its own quiet restock attempt')
  me.area=4
  assert(states.travel.tick(m)==nil,'returning to an earlier area must retain its failed-purchase latch')
  inventory={{code='hp1',location='belt'},{code='rvs',location='container',page=0}}
  assert(states.travel.tick(m)==nil and not m.data.travel_supply_attempted,
    'two carried HP/RV across belt and inventory must clear failed-purchase latches without shopping')
  inventory={{code='hp1',location='container',page=0},{code='hp1',location='container',page=4},
    {code='rvs',location='ground'}}
  assert(states.travel.tick(m)=='portal_heal','stash and ground potions must not inflate the one-potion carried reserve')
  me.gold=179
  assert(states.travel.tick(machine())==nil,'shopping must reserve the existing two-mana deficit before buying healing')
  inventory={{code='rvs',location='belt'}}; me.gold=120
  assert(states.travel.tick(machine())==nil,
    'a rejuvenation cannot reduce the actual mana purchases that town services makes before buying healing')
  me.gold=180
  assert(states.travel.tick(machine())=='portal_heal','a rejuvenation reserve still permits restocking when all purchases are funded')
  me.gold=0; me.stash_gold=60
  inventory={{code='mp1',location='belt'},{code='mp1',location='container',page=0}}
  assert(states.travel.tick(machine())=='portal_heal','carried mana and stash gold must fund two healing potions')
  me.stash_gold=0; inventory={{code='jav',location='container',page=0}}
  assert(states.travel.tick(machine())=='portal_heal','sellable inventory loot may fund a quiet healing restock')
  inventory={}
  assert(states.travel.tick(machine())==nil,'unfunded travel must continue instead of taking an empty shopping trip')
  me.gold=180; close=true
  assert(states.travel.tick(machine())==nil,'a hostile within twelve subtiles must block discretionary shopping')
  close=false; fighter.missile_lanes={{}}
  assert(states.travel.tick(machine())==nil,'observed missile lanes must block discretionary shopping')
  fighter.missile_lanes={}; ready=false
  assert(states.travel.tick(machine())==nil,'an uninterruptible action must finish before discretionary shopping')
  ready=true; scrolls=0
  assert(states.travel.tick(machine())==nil,'quiet restock must have a portal scroll')
  scrolls=1; me.in_town=true; me.area=1
  assert(states.travel.tick(machine())==nil,'travel inside town must not request a portal')
  me.in_town=false; me.area=8; den=false
  assert(states.travel.tick(machine())==nil,'an unfinished Den must preserve its early recovery economy')
  me.area=2
  assert(states.travel.tick(machine())==nil,'the quiet Blood Moor approach to an unfinished Den must also keep its opening economy')
  me.area=8
  den=true
  assert(states.travel.tick(machine())=='portal_heal','a completed Den may use quiet travel restocking')
  me.area=6; anchor=true
  assert(states.travel.tick(machine())=='activate_waypoint','a restart anchor must take priority over discretionary restocking')
  game.items,game.level_info,game.quest,game.units=old_items,old_info,old_quest,old_units
  act,service.portal_scrolls,trip.tick=old_act,old_scrolls,old_trip
  fighter.hostiles,fighter.threat,fighter.missile_lanes=old_hostiles,old_threat,old_lanes
end
do
  local old_threat,old_dodge,old_heading=fighter.threat,fighter.dodge,trip.dodge_heading
  local old_tick,old_now,old_map=bot.tick,charon.now,map
  local selected,received,queries=nil,nil,0
  local t=1000000
  charon.now=function() return t end
  map={line_of_sight=function() return true end}
  fighter.threat=function(_,_,_,accept)
    return selected and (not accept or accept(selected)) and selected or nil
  end
  trip.dodge_heading=function(_,player) assert(player==me); queries=queries+1; return nil end
  fighter.dodge=function(_,player,target,passage,retain_engagement)
    received={target=target,passage=passage,retain_engagement=retain_engagement}
    if passage then received.heading=passage(player) end
    return true
  end
  bot.tick=function() error('a consumed dodge must retain tick ownership') end
  me.area,me.level,me.in_town,me.alive,me.can_act=4,9,false,true,true
  me.life,me.max_life,me.gold,me.stash_gold=100,100,1000,0
  bot.state,bot.data='travel',{}
  local old_release,old_hop,old_observe=trip.release_plan,trip.hop,trip.observe_leg
  local observations=0
  trip.observe_leg=function(_,player)
    assert(player==me)
    observations=observations+1
  end
  trip.release_plan=function() error('a same-area reactive tick must keep the open planner') end
  trip.hop={kind='warp',from=me.area-1}
  trip.mover.route_plan={job={},area=me.area}
  fighter.target_id=999 -- no longer accepted for travel
  tick()
  assert(not received.target and type(received.passage)=='function' and queries==1 and not received.retain_engagement,
    'targetless travel must explicitly suppress stale combat retention even when the heading is unavailable')
  assert(trip.mover.route_plan.job and observations==1,'a consumed reactive tick observes an active trip without replacing its planner')
  trip.release_plan=function(self,abandon)
    assert(observations==2 and not abandon)
    self.mover.route_plan.job=nil
  end
  trip.mover.route_plan.area=me.area-1
  t=t+40; tick()
  assert(not trip.mover.route_plan.job,'an interleaved area change releases the old anchor before route service')
  trip.mover.route_plan=nil
  trip.release_plan=function(_,abandon) assert(abandon,'a deliberate route handoff must discard the hop sample') end
  states.travel.exit()
  trip.release_plan,trip.hop,trip.observe_leg=old_release,old_hop,old_observe
  selected={id=80,x=me.x+3,y=me.y,life_percent=100}
  t=t+40; tick()
  assert(received.target==selected and not received.passage and queries==2,
    'an accepted fresh travel threat must take precedence over passage direction')
  do
    local old_unit,old_usable,old_sight,old_build=game.unit,fighter.usable,fighter.in_sight,fighter.build
    local old_ignored,old_cache,old_priority=fighter.ignored,fighter.sight,require('lib.value').priority
    local old_plan,old_retargeted=fighter.plan,fighter.retargeted
    local value=require('lib.value')
    local fresh,visible,lookups,searches
    fighter.usable,fighter.in_sight=saved['lib.combat'].usable,saved['lib.combat'].in_sight
    fighter.build={element='lightning'}
    fighter.ignored={}
    value.priority=function(unit,player,element)
      assert(player==me and element=='lightning')
      return unit.score or 1
    end
    game.unit=function(kind,id) assert(kind=='monster' and id==999); lookups=lookups+1; return fresh end
    map.line_of_sight=function() return visible end
    fighter.threat=function(_,player,radius,accept)
      assert(player==me and radius==12)
      searches=searches+1
      return selected and accept(selected) and selected or nil
    end
    local plan={missile=true}
    fighter.plan,fighter.retargeted=plan,1234
    for _,case in ipairs({
      {name='accepted held target',held=true},
      {name='missing',missing=true},
      {name='dead',field='alive',value=false},
      {name='unattackable',field='attackable',value=false},
      {name='friendly',field='owner',value=1},
      {name='outside travel sight',distance=12.01,elite=true},
      {name='ignored',ignored=true},
      {name='freshly obscured',visible=false},
      {name='freshly visible',cached=false,held=true},
      {name='travel filter rejected',distance=6},
      {name='immune at four',distance=4,score=-1},
      {name='close immune',distance=3.99,score=-1,held=true},
      {name='engagement boundary',distance=12,elite=true,held=true},
      {name='no held or fresh threat',missing=true,no_candidate=true},
      {name='no target id',no_id=true},
    }) do
      fresh={id=999,type='monster',alive=true,attackable=true,owner=-1,
        x=me.x+(case.distance or 3),y=me.y,unique=case.elite,score=case.score}
      if case.field then fresh[case.field]=case.value end
      if case.missing then fresh=nil end
      visible=case.visible~=false
      fighter.target_id=not case.no_id and 999 or nil
      fighter.sight={[999]={at=t+40,seen=case.cached~=false}}
      fighter.ignored[999]=case.ignored and t+10000 or nil
      selected=not case.no_candidate and {id=80,x=me.x+3,y=me.y} or nil
      lookups,searches=0,0
      local before_queries=queries
      t=t+40; tick()
      assert(received.target==(case.held and fresh or selected),
        'global travel avoidance must validate its held fight target: '..case.name)
      assert(searches==(case.held and 0 or 1) and lookups==(case.no_id and 0 or 1),
        'accepted held targets must bypass fresh selection without retaining a snapshot: '..case.name)
      assert((received.passage~=nil)==(case.no_candidate==true) and not received.retain_engagement,
        'only targetless travel may request passage; extended retention stays disabled: '..case.name)
      assert(fighter.target_id==(not case.no_id and 999 or nil) and fighter.retargeted==1234 and fighter.plan==plan,
        'global preference must not mutate fight ownership: '..case.name)
      if case.no_candidate then queries=before_queries end
    end
    fighter.plan,fighter.retargeted=old_plan,old_retargeted
    game.unit,fighter.usable,fighter.in_sight,fighter.build=old_unit,old_usable,old_sight,old_build
    fighter.ignored,fighter.sight,value.priority=old_ignored,old_cache,old_priority
    fighter.threat=function(_,_,_,accept) return selected and (not accept or accept(selected)) and selected or nil end
    map.line_of_sight=function() return true end
  end
  local asked_before=queries
  for _,state in ipairs({'activate_waypoint','take_waypoint','clear','farm','countess','andariel',
    'portal_heal','retreat','collect','decide'}) do
    bot.state=state; bot.data.visit_done=state=='portal_heal'; t=t+40; tick()
    -- The search of a level has somewhere to go as well (its own next point); the rest do not.
    if state=='farm' then asked_before=asked_before+1 end -- its own heading is asked once
    assert(not received.target and (received.passage~=nil)==(state=='farm') and queries==asked_before,
      'other state owners must not borrow the travel mover for global dodge direction')
    assert(received.retain_engagement==(state=='clear' or state=='farm' or state=='countess' or state=='andariel'),
      'expanded combat retention must be disabled during recovery and other noncombat ownership')
  end
  do -- Explorer fallback shares the mover helper, only for the player's level.
    local old_explorer=exploration_stub
    local calls=0
    local bias={x=1,y=2}
    exploration_stub={level=me.area,mover={heading=function(_,player)
      assert(player==me); calls=calls+1; return bias
    end}}
    states.opening_moor.enter(machine())
    selected=nil; fighter.target_id=nil; bot.state='farm'; t=t+40; tick()
    assert(received.heading==bias and calls==1,'same-level explorer must use the shared bounded mover heading')
    exploration_stub.level=me.area+1; t=t+40; tick()
    assert(received.heading==nil and calls==1,'a foreign-level explorer must supply no bias')
    exploration_stub=old_explorer; states.opening_moor.enter(machine())
  end
  fighter.target_id=nil
  fighter.threat,fighter.dodge,trip.dodge_heading=old_threat,old_dodge,old_heading
  bot.tick,charon.now,map=old_tick,old_now,old_map
end
do
  local old_players,old_items,old_info,old_units,old_ui=game.players,game.items,game.level_info,game.units,game.ui
  local old_act,old_scrolls,old_trip,old_target,old_hop=act,service.portal_scrolls,trip.tick,trip.target,trip.hop
  local old_threat,old_hostiles,old_lanes,old_dodge=fighter.threat,fighter.hostiles,fighter.missile_lanes,fighter.dodge
  local old_observe=fighter.observe_missiles
  local old_bot_tick,old_bot_data,old_bot_state=bot.tick,bot.data,bot.state
  local configured,revision,supported,ack,accepted=8,0,true,true,true
  local wrap,fresh_missile=false,false
  local writes,moved,events=0,0,{}
  local healing,mana,scrolls,close,ready=2,6,1,false,true
  game.players=function() return {supported=supported,configured=configured,revision=revision} end
  act={ready=function() return ready end,players=function(count)
    assert(count>=1 and count<=8,'PX commands must stay in the standard range')
    writes=writes+1; events[#events+1]='P'..count
    if ack then configured=count; revision=wrap and (revision+1)%4294967296 or revision+1 end
    return accepted
  end}
  game.items=function()
    local items={}
    for i=1,healing do items[#items+1]={code='hp1',location=i==1 and 'belt' or 'container',page=0} end
    for i=1,mana do items[#items+1]={code='mp1',location='belt'} end
    return items
  end
  game.level_info=function() return {monster_level=7} end
  game.units=function() return {} end
  game.ui=function() return false end
  service.portal_scrolls=function() return scrolls end
  fighter.threat=function() return nil end
  fighter.hostiles=function(_,_,radius) return close and radius==12 and {{id=91}} or {} end
  fighter.missile_lanes={}
  fighter.observe_missiles=function() if fresh_missile then fighter.missile_lanes={{}} end end
  trip.tick=function() moved=moved+1; events[#events+1]='move'; return 'moving' end
  me.class='sorceress'; me.difficulty=0; me.level=2; me.area=2; me.in_town=false
  me.max_life=100; me.life=85; me.max_mana=100; me.mana=75; me.gold=0; me.stash_gold=0
  den=false; trip.target=8; trip.hop=nil
  local m=machine()
  states.warm.enter(m)
  assert(configured==1 and writes==1,'every new game must reconcile P1 before warming or moving')
  events={}
  states.travel.tick(m)
  assert(configured==8 and events[1]=='P8' and events[2]=='move',
    'a prepared Normal bolt sorceress must raise before the Den hop can move or warp')
  configured=1; revision=4294967295; wrap=true
  states.travel.tick(machine())
  assert(configured==8 and revision==0,'a wrapped native acknowledgement revision must remain valid')
  wrap=false
  local before=writes
  me.life=20; me.mana=0; mana=0; healing=0
  states.travel.tick(m)
  assert(writes==before and configured==8,'falling reserves must not flip the decision during the same hop')
  me.life=100; me.mana=100; mana=6; healing=2; den=true; me.level=6
  me.area=6; trip.target=20; data['act1.RouteTest.tower_prep']=true
  configured=1
  states.travel.tick(m)
  assert(configured==8,'prepared Tower entry before level eleven must use P8')
  do
    local old_known,old_skills,old_right=fighter.known_skills,game.skills,me.right_skill
    local old_cap=data['act1.RouteTest.tower_px_cap']
    fighter.known_skills=saved['lib.combat'].known_skills
    me.right_skill=42 -- selecting Static cannot substitute for a learned point
    for _,case in ipairs({
      {skills={},count=3},
      {skills={{name='Static Field',owner=123,base_level=1,level=1}},count=3},
      {skills={{name='Static Field',owner=-1,base_level=0,level=3}},count=3},
      {skills={{name='Static Field',owner=-1,base_level=1,level=0}},count=3},
      {skills={{name='Static Field',owner=4294967295,base_level=1,level=1,usable=false}},count=8},
      {skills={{name='Static Field',owner=-1,base_level=1,level=1}},cap=3,count=3},
      {skills={},cap=1,count=1},
      {skills={{name='Static Field',owner=-1,base_level=1,level=1}},cap=1,count=1},
      {skills={},mana=5,count=1},
    }) do
      game.skills=function() return case.skills end
      data['act1.RouteTest.tower_px_cap']=case.cap
      mana,configured=case.mana or 6,1
      states.travel.tick(machine())
      assert(configured==case.count,'Tower PX must require learned positive-level Static for P8 while retaining readiness and persisted caps')
    end
    game.skills=function() return {} end
    data['act1.RouteTest.tower_px_cap']=nil
    me.area,trip.target,me.level,den,mana,configured=2,8,2,false,6,1
    states.travel.tick(machine())
    assert(configured==8,'missing Static must not change eligible Den P8 hops')
    me.area,trip.target,me.level,den=6,20,6,true
    fighter.known_skills,game.skills,me.right_skill=old_known,old_skills,old_right
    data['act1.RouteTest.tower_px_cap']=old_cap
  end
  for _,hop in ipairs({{24,25},{36,37},{3,4}}) do
    me.area=hop[1]; trip.target=hop[2]; configured=8
    states.travel.tick(machine())
    assert(configured==1,'Countess, Andariel, and ordinary route hops must reconcile P1 before moving')
  end
  local function blocked(change,restore,why)
    me.area=6; trip.target=20; configured=8
    change(); states.travel.tick(machine()); restore()
    assert(configured==1,why)
  end
  blocked(function() me.life=84 end,function() me.life=100 end,'low life must prevent a P8 raise')
  blocked(function() me.mana=74 end,function() me.mana=100 end,'low mana must prevent a P8 raise')
  blocked(function() healing=1 end,function() healing=2 end,'one healing reserve must prevent a P8 raise')
  blocked(function() mana=5 end,function() mana=6 end,'five mana reserves must prevent a P8 raise')
  blocked(function() scrolls=0 end,function() scrolls=1 end,'no portal scroll must prevent a P8 raise')
  blocked(function() close=true end,function() close=false end,'hostiles within twelve must prevent a P8 raise')
  blocked(function() fighter.missile_lanes={{}} end,function() fighter.missile_lanes={} end,'missile lanes must prevent a P8 raise')
  blocked(function() fresh_missile=true; fighter.missile_lanes={} end,
    function() fresh_missile=false; fighter.missile_lanes={} end,
    'fresh missile observation must prevent a P8 raise even when the previous lane snapshot was empty')
  blocked(function() ready=false end,function() ready=true end,'an uninterruptible action must prevent a P8 raise')
  blocked(function() me.difficulty=1 end,function() me.difficulty=0 end,'other difficulties must keep P1')
  blocked(function() me.class='barbarian' end,function() me.class='sorceress' end,'other classes must keep P1')
  blocked(function() me.level=11 end,function() me.level=6 end,'completed Tower leveling must keep P1')
  me.area=2; trip.target=8; me.level=1; den=false; configured=8
  states.travel.tick(machine()); assert(configured==1,'the level-one opening must keep P1')
  me.level=2; den=true; configured=8
  states.travel.tick(machine()); assert(configured==1,'a completed Den must not start another P8 sweep')
  den=false; me.area=6; trip.target=20; me.level=6
  supported=false; configured=8; before=writes
  m=machine(); states.travel.tick(m); states.travel.tick(m)
  assert(writes==before and m.data.px_unsupported,'joined or unsupported games must leave PX inactive without a command')
  supported=true; configured=1; ack=false
  local walked=moved
  assert(not pcall(states.travel.tick,machine()) and moved==walked,
    'an unacknowledged request must fail finitely before any movement')
  ack=true; accepted=false
  assert(not pcall(states.travel.tick,machine()) and moved==walked,'a rejected native request must stop before movement')
  do
    local old_cap=data['act1.RouteTest.tower_px_cap']
    local old_ready=game.ready
    data['act1.RouteTest.tower_px_cap']=nil
    accepted,ack,configured=true,true,1
    me.alive,me.can_act,me.life,me.mana=true,true,100,100
    me.class,me.difficulty,me.level='sorceress',0,6
    healing,mana,scrolls,ready=2,6,1,true
    den=true
    game.ready=function() return true end
    bot.tick=function() end
    fighter.dodge=function() return false end
    fighter.hostiles=function(_,_,radius) return radius<=8 and {{id=91}} or {} end
    local function new_game()
      me.life=100
      states.warm.enter(machine())
    end
    local function tower_hop()
      me.life,me.area=100,6; trip.target,trip.hop=20,nil
      states.travel.tick(machine())
    end
    local function chicken(area)
      me.area,me.life,me.x=area,10,me.x+6
      bot.state,bot.data='clear',{quests_synced=true}
      tick()
      assert(bot.state=='save_exit','the PX backoff must preserve the emergency exit')
    end
    new_game(); tower_hop()
    chicken(4)
    assert(not data['act1.RouteTest.tower_px_cap'],'a field chicken must not penalize earlier Tower exposure')
    new_game(); tower_hop()
    chicken(8)
    assert(not data['act1.RouteTest.tower_px_cap'],'a Den chicken must not lower the Tower cap')
    new_game(); configured=8
    chicken(20)
    assert(not data['act1.RouteTest.tower_px_cap'],'configured P8 alone must not invent Tower exposure in a fresh game')
    new_game(); ack=false
    assert(not pcall(tower_hop),'an unacknowledged Tower command must fail')
    ack=true; chicken(20)
    assert(not data['act1.RouteTest.tower_px_cap'],'an unacknowledged command must not create Tower exposure')
    new_game(); accepted=false
    assert(not pcall(tower_hop),'a rejected Tower command must fail')
    accepted=true; chicken(20)
    assert(not data['act1.RouteTest.tower_px_cap'],'a rejected command must not create Tower exposure')
    new_game(); supported=false; configured=8
    tower_hop(); supported=true; chicken(20)
    assert(not data['act1.RouteTest.tower_px_cap'],'unsupported player commands must not create Tower exposure')
    new_game(); me.mana=0
    tower_hop(); chicken(20)
    assert(not data['act1.RouteTest.tower_px_cap'],'a P1-only Tower chicken must not lower the cap')
    new_game(); me.mana=100; configured=8; before=writes
    tower_hop()
    assert(writes==before,'an already configured eligible P8 hop needs no duplicate command')
    states.collect.enter(machine())
    assert(configured==1,'recovery must still lower to P1 after high-count exposure')
    chicken(20)
    assert(data['act1.RouteTest.tower_px_cap']==3,'P8 Tower exposure must lower the next-game cap to P3 even after lowering to P1')
    new_game(); tower_hop()
    assert(configured==3,'the persisted Tower cap must determine the next eligible XP hop')
    me.area=24; trip.target=25; states.travel.tick(machine())
    assert(configured==1,'the Countess approach must remain P1 with a P3 XP cap')
    chicken(25)
    assert(data['act1.RouteTest.tower_px_cap']==1,'P3 Tower exposure must lower the next-game cap to P1')
    new_game(); tower_hop()
    assert(configured==1,'a P1 Tower cap must not escalate automatically')
    me.area=2; trip.target=8; den=false
    states.travel.tick(machine())
    assert(configured==8,'Tower backoff must not change the Den P8 policy')
    states.collect.enter(machine())
    assert(configured==1,'recovery remains P1 after a capped Tower attempt')
    data['act1.RouteTest.tower_px_cap']=old_cap
    game.ready=old_ready
    fighter.hostiles=function(_,_,radius) return close and radius==12 and {{id=91}} or {} end
    bot.tick,bot.data,bot.state=old_bot_tick,old_bot_data,old_bot_state
    me.life,me.mana=100,100
  end
  accepted=true; game.players=nil
  assert(not pcall(states.warm.enter,machine()),'an old DLL without player-count APIs must fail clearly')
  game.players=function() return {supported=true,configured=8,revision=revision} end
  act.players=nil
  assert(not pcall(states.warm.enter,machine()),'a missing native command API must fail clearly')
  game.players=old_players; act=old_act
  -- Exercise recovery entry ordering with an acknowledgement-capable API.
  game.players=function() return {supported=true,configured=configured,revision=revision} end
  act={players=function(count) configured=count; revision=revision+1; return true end,ready=function() return true end}
  me.area=21; me.in_town=false; me.level=6; den=true
  for _,name in ipairs({'portal_heal','retreat','take_waypoint','activate_waypoint','corpse','save_exit','farm','collect','dead'}) do
    configured=8
    local recovery=machine()
    recovery.data.px_from,recovery.data.px_to=6,20
    states[name].enter(recovery)
    assert(configured==1 and not recovery.data.px_from and not recovery.data.px_to,
      'recovery and non-XP movement entries must lower to P1 and invalidate the old hop decision')
  end
  me.area=6; trip.target=20; trip.hop=nil
  m=machine(); states.travel.tick(m)
  assert(configured==8,'a stocked Tower approach should select P8')
  states.collect.enter(m)
  assert(configured==1,'a recovery detour must first lower the setting')
  states.travel.tick(m)
  assert(configured==8,'a resumed hop must re-evaluate current readiness after its old decision was invalidated')
  -- Global dodge can cross a border before the FSM tick: its count must already be reconciled.
  configured=1; me.area=6; trip.target=20; trip.hop=nil; me.alive=true; me.can_act=true
  bot.state='travel'; bot.data={}; bot.tick=function() end
  fighter.dodge=function() assert(configured==8,'global movement must follow player-count acknowledgement'); return true end
  -- Clear the prior state's explorer so it cannot demand navigation mocks here.
  states.corpse.enter(machine()); configured=1
  tick()
  game.players,game.items,game.level_info,game.units,game.ui=old_players,old_items,old_info,old_units,old_ui
  act,service.portal_scrolls,trip.tick,trip.target,trip.hop=old_act,old_scrolls,old_trip,old_target,old_hop
  fighter.threat,fighter.hostiles,fighter.missile_lanes,fighter.dodge=old_threat,old_hostiles,old_lanes,old_dodge
  fighter.observe_missiles=old_observe
  bot.tick,bot.data,bot.state=old_bot_tick,old_bot_data,old_bot_state
  data['act1.RouteTest.tower_prep']=nil
end
do
  local old_units,old_ui,old_info,old_map,old_act=game.units,game.ui,game.object_info,map,act
  local old_to,old_tick,old_status=approach.to,approach.tick,approach.status
  local wp={id=7,waypoint=true,x=16,y=0}
  local walks,clicks,clear=0,0,true
  local old_unit=game.unit
  game.unit=function(kind,id) return kind=='object' and id==wp.id and wp or nil end
  game.units=function(kind) return kind=='object' and {wp} or {} end
  game.ui=function() return false end
  game.object_info=function() return {waypoint=true} end
  map={line_of_sight=function() return clear end,
    presets=function() return {{type='object',class_id=119,x=wp.x,y=wp.y}} end}
  act={ready=function() return true end,interact=function(unit) assert(unit==wp); clicks=clicks+1 end}
  approach.to=function() walks=walks+1 end
  approach.tick=function() end
  approach.status='idle'
  me.area,me.x,me.y=1,0,0
  states.sync_waypoints.tick(machine())
  assert(walks==1 and clicks==0,'a waypoint sixteen subtiles away must be approached without queuing an interaction')
  wp.x=4; clear=false
  states.sync_waypoints.tick(machine())
  assert(walks==2 and clicks==0,'a nearby waypoint behind an obstacle must still be approached')
  clear=true
  states.sync_waypoints.tick(machine())
  assert(walks==2 and clicks==1,'a visible waypoint in interaction range can be clicked')
  game.units,game.ui,game.object_info,map,act,game.unit=old_units,old_ui,old_info,old_map,old_act,old_unit
  approach.to,approach.tick,approach.status=old_to,old_tick,old_status
end
do
  local old_data,old_quest,old_items,old_units,old_waypoints,old_info=data,game.quest,game.items,game.units,game.waypoints,game.level_info
  local routing,leveling=package.loaded['lib.travel'],package.loaded['lib.leveling']
  local old_route,old_hops,old_choose=routing.route,leveling.hops_from,leveling.choose
  local carried,reachable=0,true
  data={}
  game.quest=function(id) return {completed=id==1} end
  game.items=function()
    local result={}
    for i=1,carried do result[i]={code=i==2 and 'rvs' or 'mp1',location='belt'} end
    return result
  end
  game.units=function() return {} end
  game.waypoints=function() return {} end
  game.level_info=function(id) return {monster_level=({[2]=1,[3]=2,[4]=4})[id] or 30} end
  routing.route=function(from,to)
    if from==to then return {} end
    if to==37 then return {{to=2},{to=3},{to=4},{to=37}} end
    return {{to=to}}
  end
  leveling.hops_from=function() return reachable and {[2]=1,[3]=2,[4]=3} or {[2]=1} end
  me.class,me.difficulty,me.area,me.in_town,me.gold,me.stash_gold='sorceress',0,1,true,0,0
  no_farm=false
  for _,level in ipairs({3,4,5}) do
    me.level=level
    for count=0,1 do
      carried=count; data['act1.RouteTest.gold_farm']=nil
      assert(states.decide.tick(machine())=='farm' and data['act1.RouteTest.gold_farm'],
        'poor early sorceresses must still recover with fewer than two carried reserves')
    end
    carried=2
    assert(states.decide.tick(machine())=='travel' and not data['act1.RouteTest.gold_farm'],
      'two carried mana/rejuvenation reserves must end poor early recovery and resume forward travel')
    data['act1.RouteTest.gold_farm']=true
    me.gold=240
    local m=machine(); m.data.town_done=nil
    assert(states.decide.tick(m)=='town' and data['act1.RouteTest.gold_farm'],
      'six affordable doses must still require buying the carried reserve')
    me.gold=0
  end
  for _,change in ipairs({{class='barbarian',level=3,difficulty=0},
    {class='sorceress',level=6,difficulty=0},{class='sorceress',level=3,difficulty=1}}) do
    me.class,me.level,me.difficulty=change.class,change.level,change.difficulty
    data['act1.RouteTest.gold_farm']=true
    assert(states.decide.tick(machine())=='farm' and data['act1.RouteTest.gold_farm'],
      'other classes, later levels and other difficulties must retain the six-dose recovery target')
  end
  me.class,me.level,me.difficulty='sorceress',3,0
  carried=0; data['act1.RouteTest.gold_farm']=true
  local m=machine(); m.data.farm_commit={area=2,mode='gold'}
  states.farm.enter(m)
  assert(#candidates==1 and candidates[1]==3 and m.data.farm_area==3,
    'post-Den recovery must replace a retained Moor sweep with reachable unspent Cold Plains')
  leveling.choose=function(player,build,options)
    if #options.candidates==1 and options.candidates[1]==3 then return nil end
    return old_choose(player,build,options)
  end
  m=machine(); states.farm.enter(m)
  assert(m.data.farm_area==2,'Cold Plains rejected by the area evaluator must retain the Moor fallback')
  leveling.choose=old_choose
  m=machine(); m.data.spent={[3]=true}
  states.farm.enter(m)
  assert(m.data.farm_area==2,'spent Cold Plains must retain the Moor recovery fallback')
  reachable=false
  m=machine(); states.farm.enter(m)
  assert(m.data.farm_area==2,'unreachable Cold Plains must retain the Moor recovery fallback')
  reachable=true
  game.level_info=function(id) return {monster_level=id==3 and 4 or 1} end
  m=machine(); states.farm.enter(m)
  assert(m.data.farm_area==2,'dry recovery must not prefer Cold Plains beyond safe staff range')
  data,game.quest,game.items,game.units,game.waypoints,game.level_info=old_data,old_quest,old_items,old_units,old_waypoints,old_info
  routing.route,leveling.hops_from,leveling.choose=old_route,old_hops,old_choose
end
do
  local old_data,old_items,old_quest,old_units,old_waypoints=data,game.items,game.quest,game.units,game.waypoints
  local old_me={}; for k,v in pairs(me) do old_me[k]=v end
  local potions,completed={'mp1','hp1'},true
  data={}
  game.quest=function(id) return {completed=id==1 and completed} end
  game.units=function() return {} end
  game.waypoints=function() return {} end
  game.items=function()
    local result={}
    for _,code in ipairs(potions) do result[#result+1]={code=code,location='belt'} end
    return result
  end
  local function ready()
    me.class,me.difficulty,me.level,me.area,me.in_town='sorceress',0,4,5,false
    me.life,me.max_life,me.mana,me.max_mana,me.gold,me.stash_gold=85,100,75,100,7,0
    completed=true; potions={'mp1','hp1'}; data={}
  end
  for _,level in ipairs({3,4,5}) do
    for _,area in ipairs({3,4,10,5}) do
      ready(); me.level,me.area=level,area
      assert(states.decide.tick(machine())=='travel' and not data['act1.RouteTest.gold_farm'],
        'healthy early forward travel must not start a gold detour for one carried mana potion')
      data['act1.RouteTest.gold_farm']=true
      local resumed=machine(); resumed.data.farm_commit={area=3,mode='gold'}
      assert(states.decide.tick(resumed)=='travel' and not data['act1.RouteTest.gold_farm']
        and not resumed.data.farm_commit,
        'healthy early forward travel must release an interrupted gold request and its committed destination')
    end
  end
  for _,pair in ipairs({{'mp1','rvs'},{'hp1','rvs'},{'rvs','rvl'}}) do
    ready(); potions=pair; data['act1.RouteTest.gold_farm']=true
    assert(states.decide.tick(machine())=='travel' and not data['act1.RouteTest.gold_farm'],
      'two distinct carried consumables may cover mana and healing with rejuvenations')
  end
  local exclusions={
    function() me.life=84 end, function() me.mana=74 end,
    function() me.max_life=0 end, function() me.max_mana=0 end,
    function() me.level=2 end, function() me.level=6 end,
    function() me.class='barbarian' end, function() me.difficulty=1 end,
    function() me.in_town=true; me.area=1 end,
    function() completed=false; me.area=8 end,
    function() completed=false end, function() data['act1.RouteTest.tower_prep']=true end,
    function() potions={} end, function() potions={'hp1'} end,
    function() potions={'mp1'} end, function() potions={'rvs'} end,
    function() game.items=function() return {{code='mp1',location='stash'},
      {code='hp1',location='container',page=1}} end end,
  }
  for _,area in ipairs({1,2,6,8,9,20,21,25}) do
    local excluded=area
    exclusions[#exclusions+1]=function() me.area=excluded end
  end
  local carried_items=game.items
  for index,exclude in ipairs(exclusions) do
    ready(); game.items=carried_items; data['act1.RouteTest.gold_farm']=true; exclude()
    states.decide.tick(machine())
    assert(data['act1.RouteTest.gold_farm'],'outside early forward readiness the existing recovery request must remain: '..index)
  end
  ready(); game.items=function() return {{code='mp1',location='container',page=0},{code='hp1',location='belt'}} end
  data['act1.RouteTest.gold_farm']=true
  local m=machine(); m.data.farm_area=3; m.data.farm_commit={area=3,mode='gold'}
  assert(states.farm.tick(m)=='decide' and not m.data.farm_commit and not data['act1.RouteTest.gold_farm'],
    'resources becoming ready during a gold farm must release its commitment immediately')
  assert(states.decide.tick(m)=='travel','released recovery must resume the ordinary forward decision')

  local old_ready,old_portals,old_dry,old_threat,old_dodge=game.ready,service.portal_scrolls,fighter.out_of_mana,fighter.threat,fighter.dodge
  local old_state,old_bot_data=bot.state,bot.data
  game.ready=function() return true end
  service.portal_scrolls=function() return 1 end
  fighter.out_of_mana=function() return true end
  fighter.threat=function() return {id=99,x=1,y=0} end
  fighter.dodge=function() return false end
  me.alive,me.can_act=true,true
  bot.state,bot.data='farm',machine().data; bot.data.farm_area=3
  me.area=3 -- farming where we stand, not on the way there
  tick()
  assert(bot.state=='portal_heal','actual dry combat must still recover even when macro forward readiness passes')
  do -- levelling, the rooms she goes through are logged, and those she comes back into counted
    local kept_room,kept_print,kept_trail=map.current_room,print,bot.trail
    local lines={}
    print=function(text) lines[#lines+1]=text end
    local room={x=100,y=200,width=40,height=40}
    map.current_room=function() return room end
    bot.trail=nil
    bot.note_room(me)
    room={x=140,y=200,width=40,height=40}; bot.note_room(me)
    bot.note_room(me)
    room={x=100,y=200,width=40,height=40}; bot.note_room(me)
    assert(#lines==3 and lines[3]:find('room %(100,200 40x40%) visit 2') and bot.trail.rooms==2 and bot.trail.back==1,
      'one line a room entered, and a second visit says so')
    bot.rooms_summary(); bot.rooms_summary()
    assert(#lines==4 and lines[4]:find('2 rooms, 3 entries, 1 of them into a room already visited'),'and the area is summed up once')
    map.current_room,print,bot.trail=kept_room,kept_print,kept_trail
  end
  do -- in a fight she casts or strikes; with neither, a scroll to town; with none, the run has failed
    local kept_print=print
    print=function() end
    fighter.out_of_mana=function() return false end
    fighter.stuck=function() return true end
    bot.state,bot.data='farm',machine().data; bot.data.farm_area=3
    tick()
    assert(bot.state=='portal_heal','no cast and no blow she will strike: a scroll takes her to town')
    service.portal_scrolls=function() return 0 end
    bot.state,bot.data='farm',machine().data; bot.data.farm_area=3
    tick()
    assert(bot.state=='save_exit' and not data['act1.abort'],'and with no scroll, a new game: she is healed beside Akara')
    data['act1.abort']=nil
    bot.state,bot.data='travel',machine().data
    tick()
    assert(bot.state=='travel','on her way somewhere she runs past what she cannot fight, as before')
    fighter.stuck=function() return false end
    print=kept_print
  end
  game.ready,service.portal_scrolls,fighter.out_of_mana,fighter.threat,fighter.dodge=old_ready,old_portals,old_dry,old_threat,old_dodge
  bot.state,bot.data=old_state,old_bot_data
  for k in pairs(me) do me[k]=nil end; for k,v in pairs(old_me) do me[k]=v end
  data,game.items,game.quest,game.units,game.waypoints=old_data,old_items,old_quest,old_units,old_waypoints
end
do
  local old_now,old_ui,old_units=charon.now,game.ui,game.units
  local old_map,old_object_info=map,game.object_info
  local old_threat,old_hostiles=fighter.threat,fighter.hostiles
  local t,walks=31000,0
  charon.now=function() return t end
  game.ui=function() return false end
  game.units=function() return {} end
  game.object_info=function() return {waypoint=true} end
  map={presets=function() return {{type='object',class_id=119,x=100,y=100}} end}
  fighter.threat=function() return nil end
  fighter.hostiles=function() return {} end
  me.in_town=false
  for _,area in ipairs({6,27,35}) do
    me.area=area
    local m=machine()
    t=0; states.activate_waypoint.enter(m); t=31000
    m.data.wp_mover={status='moving',tick=function() walks=walks+1 end}
    local before=walks
    assert(states.activate_waypoint.tick(m)==nil and walks==before+1 and not m.data.no_wp,
      'mandatory waypoint anchors must keep working after thirty-one seconds')
    me.area=area+1
    assert(states.activate_waypoint.tick(m)==nil and not m.data.no_wp,
      'a brief neighboring-area crossing must not shorten an anchor attempt to thirty seconds')
    me.area=area
    t=90001
    fighter.threat=function() error('expired waypoint attempts must not let combat renew their budget') end
    assert(states.activate_waypoint.tick(m)=='travel' and m.data.no_wp==area,
      'mandatory waypoint attempts must still stop after ninety seconds')
    fighter.threat=function() return nil end
    t=31000
  end
  me.area=29
  local m=machine(); m.data.wp_since=0; m.data.wp_spawn={x=100,y=100}
  assert(states.activate_waypoint.tick(m)=='travel' and m.data.no_wp==29,
    'optional waypoints must retain their thirty-second bound')
  charon.now,game.ui,game.units=old_now,old_ui,old_units
  map,game.object_info=old_map,old_object_info
  fighter.threat,fighter.hostiles=old_threat,old_hostiles
end
do
  local old_units,old_items,old_quest,old_map=game.units,game.items,game.quest,map
  local old_threat,old_hostiles,old_fight=fighter.threat,fighter.hostiles,fighter.fight
  local saved_approach={}
  for key,value in pairs(approach) do saved_approach[key]=value end
  local calls,to_status,tick_status,plan_status
  game.units=function() return {} end
  game.items=function() return {{code='hp1',location='belt',grid_x=0}} end
  game.quest=function() return {completed=false,reward_pending=false} end
  map={invalidate=function(scope) assert(scope=='collision'); calls.invalidate=calls.invalidate+1 end,
    presets=function() return {{type='monster',class_id=156,x=80,y=90}} end}
  fighter.threat=function() return nil end
  fighter.hostiles=function() return {} end
  me.area,me.in_town,me.x,me.y,me.life,me.max_life=37,false,0,0,100,100
  me.gold,me.stash_gold=0,0
  local function fixture()
    calls={to=0,tick=0,plan=0,invalidate=0,fights=0}
    to_status,tick_status,plan_status='moving','moving','moving'
    approach.x,approach.y,approach.level,approach.status=80,90,nil,'moving'
    approach.replans,approach.tried_doors=3,{[7]=true}
    approach.to=function(self,x,y)
      calls.to=calls.to+1; self.x,self.y,self.level,self.status=x,y,nil,to_status
      self.replans,self.tried_doors=0,nil
      return self.status
    end
    approach.tick=function(self) calls.tick=calls.tick+1; self.status=tick_status; return self.status end
    approach.plan=function(self) calls.plan=calls.plan+1; self.status=plan_status; return self.status end
    local m=machine(); m.data.lair={x=80,y=90}
    return m
  end
  local m=fixture()
  approach.x=nil; to_status='failed'
  assert(states.andariel.tick(m)==nil and calls.to==1 and calls.plan==1 and calls.invalidate==1
    and approach.status=='moving' and m.data.lair_refreshed,
    'an initially failed lair route must get exactly one same-goal cache refresh')
  assert(states.andariel.tick(m)==nil and calls.to==1 and calls.plan==1 and calls.tick==1,
    'a recovered current-goal route must continue with ordinary ticks')
  -- A legitimate combat interruption must not consume another planning allowance.
  fighter.threat=function() return {id=1} end
  fighter.fight=function() calls.fights=calls.fights+1 end
  assert(states.andariel.tick(m)==nil and calls.fights==1 and calls.tick==1 and m.data.lair_refreshed,
    'combat must keep priority without renewing or consuming the lair refresh bound')
  fighter.threat=function() return nil end
  assert(states.andariel.tick(m)==nil and calls.tick==2 and calls.invalidate==1,
    'the same lair route must resume after combat')
  -- A different requested point replaces a route, but not the per-game allowance.
  approach.x,approach.y=10,20; to_status='failed'
  assert(states.andariel.tick(m)=='save_exit' and calls.to==2 and calls.invalidate==1 and calls.plan==1,
    'a new point must replace a stale goal without resetting the used refresh bound')
  m=fixture(); approach.x=10; approach.y=20
  assert(states.andariel.tick(m)==nil and calls.to==1 and calls.tick==0 and calls.invalidate==0,
    'a stale waypoint or town route must be replaced before its old tick can issue movement')
  m=fixture()
  assert(states.andariel.tick(m)==nil and calls.tick==1 and calls.to==0 and calls.plan==0,
    'a valid current lair route must not be restarted on each tick')
  m=fixture(); tick_status='failed'
  local tried=approach.tried_doors
  assert(states.andariel.tick(m)==nil and calls.to==0 and calls.plan==1 and calls.invalidate==1
    and approach.replans==3 and approach.tried_doors==tried,
    'a failed current-goal refresh must retain mover retry and tried-door ownership')
  m=fixture(); approach.status='idle'
  assert(states.andariel.tick(m)==nil and calls.plan==0 and calls.to==1 and calls.invalidate==0,
    'an explicitly stopped point request must start afresh without spending the collision refresh')
  m=fixture(); tick_status,plan_status='failed','failed'
  assert(states.andariel.tick(m)=='save_exit' and calls.invalidate==1 and calls.plan==1,
    'a persistent lair failure must exit after its single cache refresh')
  assert(states.andariel.tick(m)=='save_exit' and calls.invalidate==1 and calls.plan==1 and calls.to==0,
    'repeated failed ticks must not restart budgets or repeat cache invalidation')
  m=fixture(); tick_status,plan_status='arrived','arrived'
  assert(states.andariel.tick(m)=='save_exit' and calls.invalidate==1 and calls.plan==1,
    'arrival without a visible boss or quest credit must terminate finitely instead of replanning forever')

  m=fixture(); m.data.lair=nil
  assert(states.andariel.tick(m)==nil and m.data.andariel_goal.source=='spawn'
    and m.data.andariel_goal.x==80 and m.data.andariel_goal.y==90,
    'a boss never observed alive must retain the original spawn fallback')
  local boss={id=112,class_id=156,alive=true,x=15.9,y=20.1}
  game.units=function() return {boss} end
  map.line_of_sight=function() return false end
  m=fixture(); m.data.lair_refreshed=true
  approach.status='arrived'
  assert(states.andariel.tick(m)==nil and calls.to==1 and approach.x==15 and approach.y==20
    and m.data.andariel_goal.source=='live' and m.data.andariel_last_seen.id==112,
    'an obscured live boss must replace a stale arrived spawn goal with her current position')
  approach.replans,approach.tried_doors=3,{[7]=true}
  local tried=approach.tried_doors
  boss.x,boss.y=16.01,20.01
  assert(states.andariel.tick(m)==nil and calls.to==1 and calls.tick==1
    and approach.replans==3 and approach.tried_doors==tried and m.data.lair_refreshed,
    'subcell movement across an integer boundary must not reset current-goal retries or map refresh ownership')
  boss.x,boss.y=17.4,20.9
  assert(states.andariel.tick(m)==nil and calls.to==1 and approach.replans==3,
    'movement must be measured from the original observation, not the rounded route cell')
  game.units=function() return {} end
  assert(states.andariel.tick(m)==nil and calls.to==1 and approach.replans==3
    and approach.tried_doors==tried and m.data.andariel_goal.source=='last seen',
    'unloading after ignored movement must not re-quantize the remembered goal or renew retries')
  game.units=function() return {boss} end
  assert(states.andariel.tick(m)==nil and calls.to==1 and approach.replans==3
    and m.data.andariel_goal.source=='live',
    'reloading the same boss must preserve the existing route and retries')
  boss.x=19
  assert(states.andariel.tick(m)==nil and calls.to==2 and approach.x==19 and calls.invalidate==0,
    'meaningful boss movement must update the live approach without renewing the map refresh')

  local old_scrolls=service.portal_scrolls
  service.portal_scrolls=function() return 1 end
  game.items=function() return {} end
  me.gold=180
  boss.x,boss.y=25.5,20.5
  m=fixture(); m.data.lair_refreshed=true
  assert(states.andariel.tick(m)=='portal_heal' and m.data.andariel_last_seen.x==25.5
    and m.data.andariel_last_seen.y==20.5 and calls.to==0,
    'live boss coordinates must be remembered before resupply can leave the area')
  me.area,me.in_town=1,true
  assert(states.andariel.tick(m)=='decide' and m.data.lair_refreshed,
    'town must preserve the existing refresh allowance and boss observations')
  me.area,me.in_town,me.gold=37,false,0
  game.units=function() return {} end
  game.items=function() return {{code='hp1',location='belt',grid_x=0}} end
  boss.x=100 -- saved observations must not retain a mutable unit table
  approach.x,approach.y=10,20
  assert(states.andariel.tick(m)==nil and calls.to==1 and approach.x==25 and approach.y==20
    and m.data.andariel_goal.source=='last seen' and m.data.lair_refreshed,
    'an unloaded boss after portal recovery must be approached at her last live position, not her spawn')
  local old_print,diagnostics=print,0
  print=function(line)
    if tostring(line):find('andariel: terminal approach',1,true) then
      diagnostics=diagnostics+1
      assert(line:find('boss=nil',1,true) and line:find('source=spawn',1,true)
        and line:find('endpoint=(24.00,20.00)',1,true)
        and line:find('refresh_used=true',1,true),'terminal diagnostics must identify the selected and actual route endpoints')
    end
  end
  approach.x,approach.y=10,20
  approach.path={{x=24,y=20}}
  to_status,tick_status='arrived','arrived'
  assert(states.andariel.tick(m)==nil and not m.data.andariel_last_seen and not m.data.andariel_goal,
    'a boss gone from where she was last seen is looked for in her hall before the game is given up')
  assert(states.andariel.tick(m)=='save_exit' and calls.invalidate==0 and calls.plan==0,
    'another town interruption must not grant a second refresh after a remembered-goal arrival')
  assert(states.andariel.tick(m)=='save_exit' and diagnostics==1 and calls.invalidate==0,
    'terminal diagnostics and retry allowances must stay bounded across repeated terminal ticks')
  print=old_print
  service.portal_scrolls=old_scrolls
  game.units,game.items,game.quest,map=old_units,old_items,old_quest,old_map
  fighter.threat,fighter.hostiles,fighter.fight=old_threat,old_hostiles,old_fight
  for key in pairs(approach) do approach[key]=nil end
  for key,value in pairs(saved_approach) do approach[key]=value end
end
do
  -- Level gate: level up nearby instead of walking into an area whose monsters
  -- out-level the build by more than its gap.
  gated_build.enter_gap = 1
  local level_info, route, items = game.level_info, package.loaded['lib.travel'].route, game.items
  game.items=function()
    local carried={}
    for i=1,6 do carried[i]={code='mp1',location='belt'} end
    carried[7]={code='hp1',location='container',page=0}
    return carried
  end
  game.level_info=function(id) return {monster_level=({[33]=11,[34]=11,[37]=12})[id] or 5,name='area'..id} end
  package.loaded['lib.travel'].route=function(from,to)
    if from==to then return {} end
    if to==37 then return {{to=34},{to=37}} end
    return {{to=to}}
  end
  den=true; me.class='sorceress'; me.difficulty=0; me.in_town=false; me.area=33; me.level=9
  me.gold=1000; me.life=me.max_life
  data['act1.RouteTest.gold_farm']=nil; data['act1.RouteTest.tower_prep_done']=true
  data['act1.RouteTest.tower_prep']=nil; data['act1.RouteTest.corpse_area']=nil
  local m=machine()
  local state,why=states.decide.tick(m)
  assert(state=='farm' and tostring(why):find('low for',1,true),
    'two levels below the next area the build must level up first, got '..tostring(state)..' '..tostring(why))
  no_farm=nil
  states.farm.enter(m)
  me.area=m.data.farm_area or me.area
  assert(states.farm.tick(m)~='decide','leveling must continue below the gate even where the next hop from the farm is easy')
  do -- a stop to level is seen through from wherever the way to its area leads
    local kept_area,kept_town,kept_info=me.area,me.in_town,game.level_info
    game.level_info=function(id) return {monster_level=5,name='area'..id} end -- from here nothing ahead is gated
    me.area,me.in_town=3,false
    local state,reason=states.decide.tick(m)
    assert(state=='farm' and tostring(reason):find('levelling in',1,true),
      'arriving by waypoint on the way to the levelling area must not send her back to the gate, got '..tostring(state))
    me.level=10
    assert(states.decide.tick(m)~='farm','once the level is reached the plan goes on')
    me.level=9; me.area,me.in_town,game.level_info=kept_area,kept_town,kept_info
  end
  me.level=10; chosen=nil
  assert(states.farm.tick(m)=='decide','reaching the gated level ends the leveling')
  me.area=33
  assert(states.decide.tick(machine())=='travel' and chosen==34,'one level below, the build walks on')
  do -- where to level is the optimizer's choice among every area of the act
    local lib=package.loaded['lib.leveling']
    local old,offered=lib.choose,nil
    lib.choose=function(player,build,options) offered=options; return 21,'the Tower' end
    local function listed()
      local set={}
      for _,level in ipairs(offered.candidates) do set[level]=true end
      return set
    end
    me.level=9
    local stop=machine()
    states.decide.tick(stop); states.farm.enter(stop)
    local set=listed()
    assert(stop.data.farm_area==21 and set[21] and set[18] and set[33] and set[2] and not set[1] and not set[8] and not set[38],
      'a stop to level weighs every area of the act, the Tower and the crypts with the rest')
    assert(offered.floor==nil,'and none is left out for lying below her')
    data['act1.RouteTest.farm_left']='21:9'; states.farm.enter(stop)
    set=listed()
    assert(not set[21] and set[22],'one that ended in a chicken at this level is not offered again')
    me.level=8; states.decide.tick(stop); states.farm.enter(stop)
    assert(listed()[21],'at another level it is')
    data['act1.RouteTest.farm_left']=nil
    data['act1.RouteTest.gold_farm']=true; me.level=9; states.farm.enter(stop)
    assert(not listed()[21],'a sweep for gold keeps to the main route')
    data['act1.RouteTest.gold_farm']=nil
    lib.choose=old
  end
  gated_build.enter_gap=nil; me.level=9; chosen=nil
  assert(states.decide.tick(machine())=='travel' and chosen==34,'a build without a gap is never gated')
  do -- the gate is asked from the waypoint nearest the goal, wherever she stands
    local kept_route=package.loaded['lib.travel'].route
    package.loaded['lib.travel'].route=function(from,to)
      if from==to then return {} end
      local order,path={1,6,7,35,36,37},{}
      local started=false
      for _,level in ipairs(order) do
        if started then path[#path+1]={to=level} end
        if level==from then started=true end
        if level==to then break end
      end
      return path
    end
    game.level_info=function(id) return {monster_level=({[36]=12,[37]=12})[id] or 5,name='area'..id} end
    gated_build.enter_gap=1
    data['act1.RouteTest.wp.35']=true
    me.area=6; me.level=10; me.in_town=false; chosen=nil
    local state,why=states.decide.tick(machine())
    assert(state=='farm' and tostring(why):find('area36',1,true),
      'sent back to level up, she must not jump ahead to the gated waypoint again, got '..tostring(state)..' '..tostring(why))
    me.level=11
    state=states.decide.tick(machine())
    assert(state~='farm','one level on, the plan goes on')
    data['act1.RouteTest.wp.35']=nil; gated_build.enter_gap=nil
    package.loaded['lib.travel'].route=kept_route
    game.level_info=function(id) return {monster_level=({[33]=11,[34]=11,[37]=12})[id] or 5,name='area'..id} end
  end
  -- A build that does not prepare in the Tower never begins to.
  gated_build.tower_prep=false
  data['act1.RouteTest.tower_prep_done']=nil; me.area=6; me.level=6; chosen=nil
  assert(states.decide.tick(machine())=='travel' and not data['act1.RouteTest.tower_prep']
    and not data['act1.RouteTest.tower_prep_done'],'without Tower preparation the plan is the main route')
  -- One descent only: after the Countess has been killed, preparation is over.
  gated_build.tower_prep='once'
  data['act1.RouteTest.tower_cleared']=true; chosen=nil
  assert(states.decide.tick(machine())=='travel' and data['act1.RouteTest.tower_prep_done']
    and not data['act1.RouteTest.tower_prep'],'a build that prepares once does not go back to the Tower')
  data['act1.RouteTest.tower_cleared']=nil
  gated_build.tower_prep=true; data['act1.RouteTest.tower_prep_done']=true
  game.level_info,package.loaded['lib.travel'].route,game.items=level_info,route,items
end
do -- Blood Raven: taken on at the build's level once the Den is done, reported to Kashya, and a Rogue who shoots fire changed for one who shoots cold
  local old={area=me.area,in_town=me.in_town,level=me.level,gold=me.gold,stash_gold=me.stash_gold}
  local kept={quest=game.quest,mercenary=town.mercenary,skill=game.skill_info,hostiles=fighter.hostiles}
  local raven={}
  game.quest=function(id) if id==2 then return raven end return {completed=id==1} end
  game.skill_info=function(id) return ({[7]={name='Fire Arrow'},[8]={name='Inner Sight'},[11]={name='Cold Arrow'}})[id] end
  fighter.hostiles=function() return {} end
  for name in pairs(data) do if name:find('act1.RouteTest.',1,true) then data[name]=nil end end
  gated_build.blood_raven,gated_build.hireling=6,8
  den=true; me.area,me.in_town,me.level,me.gold,me.stash_gold=3,false,5,5000,0
  local _,why=states.decide.tick(machine())
  assert(not tostring(why):find('Blood Raven'),'below the level for it she is left alone')
  me.level=6; chosen=nil
  local state
  state,why=states.decide.tick(machine())
  assert(state=='travel' and chosen==17 and tostring(why):find('Blood Raven'),'at that level she goes to the Burial Grounds for her')
  me.area=17
  assert(states.decide.tick(machine())=='raven','and on her ground the fight is the quest state')
  do -- from far off she is not walked to: the next visit to town takes her there
    local route=package.loaded['lib.travel'].route
    package.loaded['lib.travel'].route=function(from,to) if to==17 then return {{to=20},{to=6},{to=5},{to=3},{to=17}} end return route(from,to) end
    me.area=21
    local far,far_why=states.decide.tick(machine())
    assert(not tostring(far_why):find('Blood Raven'),'five levels off she goes on with what she was doing, got '..tostring(far)..' '..tostring(far_why))
    package.loaded['lib.travel'].route=route
    me.area=17
  end
  data['act1.RouteTest.raven_fails.6']=2
  assert(states.decide.tick(machine())~='raven','two ways in that ended badly, and she is left until the next level')
  data['act1.RouteTest.raven_fails.6']=nil
  -- Dead, she is reported to Kashya in the next game.
  raven.reward_pending=true; me.area,me.in_town=1,true
  local fresh=machine()
  assert(states.decide.tick(fresh)=='raven_reward','her reward is collected from Kashya')
  fresh.data.raven_reward_tried=true
  raven.reward_pending,raven.completed=false,true
  -- A Rogue who shoots fire is changed for one who shoots cold; one who shoots cold is kept.
  town.mercenary=function() return {id=900,level=5,dead=false,skills={8,7}} end
  state,why=states.decide.tick(fresh)
  assert(state=='hire' and fresh.data.hire_cold,'a Fire Arrow Rogue is changed at once, got '..tostring(state))
  town.mercenary=function() return {id=901,level=5,dead=false,skills={8,11}} end
  assert(states.decide.tick(machine())~='hire','a Cold Arrow Rogue is kept')
  town.mercenary=function() return {id=902,level=5,dead=false,skills={}} end
  assert(states.decide.tick(machine())~='hire','and one whose skills the client does not give is not paid for twice')
  -- Dead, she is brought back by Kashya when the gold is there.
  local kept_dead=town.dead_mercenary
  town.mercenary=function() return nil end
  town.dead_mercenary=function() return {cost=400} end
  me.gold=600
  assert(states.decide.tick(machine())~='revive','with her price but not a restock on top of it, she stays dead')
  me.gold=5000
  assert(states.decide.tick(machine())=='revive','with gold above a restock for it, Kashya is asked for her back')
  town.dead_mercenary=kept_dead
  gated_build.blood_raven,gated_build.hireling=nil,nil
  game.quest,town.mercenary,game.skill_info,fighter.hostiles=kept.quest,kept.mercenary,kept.skill,kept.hostiles
  for name,value in pairs(old) do me[name]=value end
end
do -- every way in to Andariel is a new approach
  local old={class=me.class,level=me.level,area=me.area,in_town=me.in_town,gold=me.gold,stash_gold=me.stash_gold}
  me.class,me.level,me.area,me.in_town,me.gold,me.stash_gold='sorceress',9,1,true,5000,0
  assert(states.decide.tick(machine())~='hire','a build without `hireling` hires no one, however much gold she has')
  do -- with it, a Rogue is hired of Kashya from that level, out of the gold to spare, and one who shoots cold
    gated_build.hireling=8
    local hiring=machine()
    assert(states.decide.tick(hiring)=='hire' and hiring.data.hire_cold,'at her level and with the gold to spare she goes to Kashya for a cold one')
    me.level=7
    assert(states.decide.tick(machine())~='hire','not before Kashya hires them out')
    me.level=9; me.gold=900
    assert(states.decide.tick(machine())~='hire','nor without the gold above a restock and what is kept for the staff')
    me.gold=5000
    local kept_dead=town.dead_mercenary
    town.dead_mercenary=function() return {cost=100} end
    assert(states.decide.tick(machine())~='hire','and one who lies dead is brought back, not replaced')
    town.dead_mercenary=kept_dead
    gated_build.hireling=nil
  end
  local lured=machine(); lured.data.lure,lured.data.lured,lured.data.andariel_trail={x=1,y=1},true,{{x=0,y=0}}
  states.andariel.enter(lured)
  assert(not lured.data.lure and not lured.data.lured and not lured.data.andariel_trail,
    'every way in to Andariel is a new approach with its own walk back')
  for key,value in pairs(old) do me[key]=value end
end
do -- the opening: a portal by the Den, the Cold Plains waypoint and level 2, then back through the portal
  local old={class=me.class,level=me.level,area=me.area,in_town=me.in_town,x=me.x,y=me.y}
  local kept={items=game.items,units=game.units,waypoints=game.waypoints,quest=game.quest,object_info=game.object_info,
    route=package.loaded['lib.travel'].route,map=map,ready=act.ready,use_item=act.use_item,interact=act.interact,
    threat=fighter.threat,close=town.close,to=approach.to,tick=approach.tick,stop=approach.stop,status=approach.status}
  assert(gated_build.den_marker,'the sorceress opens with the portal by the Den')
  local scroll={code='tsc',location='container',page=0,id=5}
  local carried,objects,known={scroll},{},{}
  local used,clicked
  game.items=function() return carried end
  game.units=function(kind) return kind=='object' and objects or {} end
  game.waypoints=function() return known end
  game.object_info=function() return {waypoint=true} end
  map={presets=function() return {{type='object',class_id=119,x=7,y=7}} end,invalidate=function() end,
    line_of_sight=function() return true end}
  package.loaded['lib.travel'].route=function(from,to)
    if from==to then return {} end
    if from==2 and to==8 then return {{to=8,x=50,y=0}} end
    if to==37 then return {{to=3},{to=37}} end
    return {{to=to}}
  end
  act.ready=function() return true end
  act.use_item=function(item) used=item; return true end
  act.interact=function(unit) clicked=unit end
  town.close=function() end
  fighter.threat=function() return nil end
  approach.status='idle'
  approach.to=function(self,x,y) self.target={x=x,y=y}; self.status='moving' end
  approach.tick=function() end
  approach.stop=function(self) self.status='idle' end
  for name in pairs(data) do if name:find('act1.RouteTest.',1,true) then data[name]=nil end end
  den=false; me.class,me.level,me.area,me.in_town,me.x,me.y='sorceress',1,1,true,0,0

  local m=machine(); chosen=nil
  local state=states.decide.tick(m)
  assert(state=='travel' and chosen==2,'a new character with her scroll heads into the Moor first, got '..tostring(state))
  me.in_town,me.area=false,2
  assert(states.decide.tick(m)=='den_marker','in the Moor the portal by the Den comes first')
  states.den_marker.enter(m)
  assert(states.den_marker.tick(m)==nil and approach.target.x==50 and not used,'she walks to the Den entrance before reading the scroll')
  do -- on the way out, what would take many casts is left unless it is upon her
    local values=package.loaded['lib.value']
    local kept_life,kept_neural,asked=values.life,fighter.neural
    values.life=function(unit) return unit.tough and 45 or 11 end
    fighter.neural={version='fixture',cast_power=function() return 9 end}
    fighter.threat=function(_,_,_,filter) asked=filter; return nil end
    states.den_marker.tick(m)
    assert(asked and not asked{id=1,x=20,y=0,tough=true},'a zombie at eight players is not gone after')
    assert(asked{id=2,x=3,y=0,tough=true},'unless it is upon her')
    assert(asked{id=3,x=20,y=0} and not asked{id=4,x=20,y=0,ranged=true},'a Fallen is fought; what shoots is not, light as it is')
    local was=me.level
    me.level=2; states.den_marker.tick(m)
    assert(asked and not asked{id=5,x=20,y=0} and asked{id=6,x=3,y=0},
      'with her first spell only what is upon her is fought on this leg')
    me.level=was
    values.life,fighter.neural=kept_life,kept_neural
    fighter.threat=function() return nil end
  end
  me.x=45
  assert(states.den_marker.tick(m)==nil and used==scroll,'at the entrance the scroll is read')
  used=nil
  local before_threat=fighter.threat
  fighter.threat=function() error('pending portal observation must precede combat selection') end
  assert(states.den_marker.tick(m)==nil and not used,'one reading is given time to open the portal')
  carried={}
  objects={{id=9,portal=true,owner_name='RouteTest',class_id=59,x=46,y=0,destination=1}}
  assert(states.den_marker.tick(m)=='decide' and m.data.den_marker and m.data.den_marker.x==46,'the open portal is the marker')
  fighter.threat=before_threat

  do -- with the portal standing, the Blood Moor first, until she can pay for her potions
    local kept_gold,kept_stash,kept_items=me.gold,me.stash_gold,game.items
    local stub=package.loaded['lib.loot']
    local kept_value,kept_now=stub.sell_value,charon.now
    local t=5e11 -- under the clocks of the cases that follow
    charon.now=function() return t end
    stub.sell_value=function() return 200 end
    game.items=function() return {} end
    me.gold,me.stash_gold=10,0
    chosen=nil
    m.data.moor_cleared=true -- (clearing the Moor is the next case's; here it is as if that were done)
    assert(states.decide.tick(m)=='travel' and chosen==3,'as the build stands she goes on to the Cold Plains without a search for gold')
    gated_build.moor_first=true
    assert(states.decide.tick(m)=='opening_moor','with the Moor first and nothing to her name she searches it')
    exploration_stub={tick=function() return 'moving' end}
    states.opening_moor.enter(m)
    assert(states.opening_moor.tick(m)==nil and not m.data.moor_done,'and stays while she is poor')
    me.in_town,me.area=true,1; chosen=nil
    assert(states.decide.tick(m)=='travel' and chosen==2,'home to restock in the middle of it, she goes back out')
    me.in_town,me.area=false,2
    game.items=function() return {{code='jav',location='container',page=0},{code='jav',location='container',page=0}} end
    t=t+3000
    assert(states.opening_moor.tick(m)=='decide' and m.data.moor_done,'what she carries counts: with six doses within her means she goes on')
    m.data.moor_done=nil; game.items=function() return {} end; t=t+3000
    exploration_stub={tick=function() return 'done' end}
    states.opening_moor.enter(m)
    assert(states.opening_moor.tick(m)=='decide' and m.data.moor_done,'and with the Moor searched she goes on as she is')
    exploration_stub=nil
    me.gold,me.stash_gold,game.items,stub.sell_value,charon.now=kept_gold,kept_stash,kept_items,kept_value,kept_now
    gated_build.moor_first=false
    m.data.moor_cleared=nil
  end
  -- (At one player: "clear blood moor until level 2 and stocked".)
  chosen=nil
  assert(states.decide.tick(m)=='opening_clear' and chosen==nil,
    'with the portal standing the Blood Moor is cleared first')
  do
    local kept_level,kept_gold,kept_stash=me.level,me.gold,me.stash_gold
    exploration_stub={tick=function() return 'searching' end}
    states.opening_clear.enter(m)
    me.gold,me.stash_gold=10,0
    assert(states.opening_clear.tick(m)==nil,'and she stays at it for as long as that takes')
    me.level=3
    assert(states.opening_clear.tick(m)==nil,'her first spell alone is not enough: she is not stocked')
    me.level,me.gold=1,5000
    assert(states.opening_clear.tick(m)==nil and not m.data.moor_cleared,'nor is gold alone: she is level 1')
    me.level=2
    assert(states.opening_clear.tick(m)=='decide' and m.data.moor_cleared,'level 2 and stocked, she goes on')
    m.data.moor_cleared=nil
    me.level,me.gold,me.stash_gold=kept_level,10,0
    exploration_stub={tick=function() return 'done' end}
    states.opening_clear.enter(m)
    assert(states.opening_clear.tick(m)=='decide' and m.data.moor_cleared,'or when there is no more of the Moor')
    exploration_stub=nil
    me.gold,me.stash_gold=kept_gold,kept_stash
  end
  assert(states.decide.tick(m)=='travel' and chosen==3,'then she goes on to the Cold Plains')
  local sight
  fighter.threat=function(_,_,range) sight=range end
  states.travel.tick(m)
  assert(sight==24,'before her first spell the way is cleared, not run, got '..tostring(sight))
  me.area=3
  assert(states.decide.tick(m)=='activate_waypoint' and m.data.wp_resume=='decide' and m.data.wp_spawn.x==7,
    'in the Cold Plains the waypoint is next')
  states.activate_waypoint.enter(m)
  assert(m.data.wp_timeout==150000 and not m.data.wp_budget,'the walk across the Cold Plains has its own time')
  known={[3]=true}
  assert(states.decide.tick(m)=='take_waypoint' and m.data.waypoint_to==1,
    'with the waypoint she goes to town for the portal, whatever her level')
  me.level=2
  sight=nil; states.travel.tick(m)
  assert(sight==12,'with the spell she travels as usual, got '..tostring(sight))
  me.in_town,me.area,me.x,me.y=true,1,0,0
  assert(states.decide.tick(m)=='den_return','in town the portal to the Den is next')
  states.den_return.enter(m)
  objects={{id=10,portal=true,owner_name='RouteTest',class_id=59,x=20,y=0,destination=2}}
  local kept_unit=game.unit
  game.unit=function(kind,id) for _,o in ipairs(objects) do if kind=='object' and o.id==id then return o end end end
  assert(states.den_return.tick(m)==nil and approach.target.x==20 and not clicked,'she walks to her portal')
  me.x=19
  assert(states.den_return.tick(m)==nil and clicked==objects[1],'and steps through: asked once, the proof being that she is out of town')
  clicked=nil
  assert(states.den_return.tick(m)==nil and not clicked,'not asked again while the game has its frames to answer')
  local marker=m.data.den_marker
  me.in_town,me.area=false,3
  local wrong,why=states.den_return.tick(m)
  assert(wrong=='save_exit' and why:find('unexpected area 3',1,true) and m.data.return_step.state=='failed'
    and m.data.den_marker==marker and not m.data.opening_off,
    'an unexpected portal destination must preserve failure and the opening marker, never claim arrival at the Den')
  me.in_town,me.area=true,1; states.den_return.enter(m); states.den_return.tick(m)
  me.in_town,me.area=false,2
  do -- First field frame must prove the crossing before any global dodge.
    local old={state=bot.state,data=bot.data,tick=bot.tick,dodge=fighter.dodge,buff=fighter.buff,
      alive=me.alive,can_act=me.can_act,life=me.life,ready=game.ready}
    local receipt=assert(m.data.return_step)
    local grabs=quick_grabs
    clicked=nil
    me.alive,me.can_act,me.life=true,true,me.max_life
    game.ready=function() return true end
    fighter.dodge=function() error('dodge before the Den return receipt') end
    fighter.buff=function() error('buff before the Den return receipt') end
    bot.state,bot.data='den_return',m.data
    bot.tick=function(self)
      local to=states.den_return.tick(self)
      assert(to=='decide')
      states.den_return.exit(self,to)
      self.state=to
    end
    tick()
    assert(bot.state=='decide' and receipt.state=='done' and not m.data.return_step
      and not m.data.den_marker and m.data.opening_off and quick_grabs==grabs and not clicked)
    bot.state,bot.data,bot.tick=old.state,old.data,old.tick
    fighter.dodge,fighter.buff,game.ready=old.dodge,old.buff,old.ready
    me.alive,me.can_act,me.life=old.alive,old.can_act,old.life
  end
  game.unit=kept_unit
  chosen=nil
  assert(states.decide.tick(m)=='travel' and chosen==8,'and the Den is next')

  me.area=8; den=true
  assert(states.clear.tick(m)=='save_exit','with the Cold Plains waypoint the cleared Den ends the game: no walk home')
  do -- and so it does when its last monster fell as she turned for home
    local home=machine(); home.data.retreat_started=charon.now()
    assert(states.retreat.tick(home)=='save_exit','a walk home out of the cleared Den is a new game instead')
  end
  known={}
  service.portal_scrolls=function() return 0 end
  chosen=nil
  assert(states.clear.tick(m)=='travel' and chosen==1,'without it she walks to Akara as before')
  known={[3]=true}

  -- The new game starts beside Akara, who has the reward.
  me.in_town,me.area=true,1
  game.quest=function(id) return {completed=false,reward_pending=id==1} end
  local fresh=machine()
  assert(states.decide.tick(fresh)=='den_reward','a pending Den reward is collected first')
  local talks=reward_talks
  game.quest=function(id) return {completed=id==1} end -- Akara's preceding service may already have delivered credit.
  assert(states.den_reward.tick(fresh)==nil,'the conversation closure has its own menu tick')
  assert(states.den_reward.tick(fresh)=='decide' and reward_talks==talks+1 and fresh.data.den_reward_tried
    and fresh.data.quests_synced,'existing completed credit is authoritative without an unnecessary refresh')
  fresh.data.quests_synced=true
  assert(states.decide.tick(fresh)~='den_reward','and not asked twice')
  game.quest=kept.quest

  -- Without the scroll, or with the waypoint already known, the Den is simply next.
  den=false; me.in_town,me.area,me.level=false,2,1
  carried={}; known={}; chosen=nil
  assert(states.decide.tick(machine())=='travel' and chosen==8,'no scroll: straight to the Den')
  carried={scroll}; known={[3]=true}; chosen=nil
  assert(states.decide.tick(machine())=='travel' and chosen==8,'waypoint known and no portal standing: straight to the Den')
  -- A portal that will not open ends the plan, not the game.
  known={}; objects={}
  local stuck=machine()
  local t,kept_now=10000,charon.now
  charon.now=function() return t end
  states.den_marker.enter(stuck); me.x=45
  local result
  for _=1,8 do t=t+4100; result=states.den_marker.tick(stuck); if result then break end end
  assert(result=='decide' and stuck.data.opening_off and not stuck.data.den_marker,'three readings without a portal drop the opening')
  charon.now=kept_now

  game.items,game.units,game.waypoints,game.quest,game.object_info=kept.items,kept.units,kept.waypoints,kept.quest,kept.object_info
  package.loaded['lib.travel'].route,map=kept.route,kept.map
  act.ready,act.use_item,act.interact=kept.ready,kept.use_item,kept.interact
  fighter.threat,town.close=kept.threat,kept.close
  approach.to,approach.tick,approach.stop,approach.status=kept.to,kept.tick,kept.stop,kept.status
  for name,value in pairs(old) do me[name]=value end
  den=true
end
do -- a pack that is not worth the fight is gone around, and fought from range only when there is no way round
  local old={area=me.area,in_town=me.in_town,level=me.level,x=me.x,y=me.y}
  local kept={hostiles=fighter.hostiles,lethality=fighter.pack_lethality,unit=game.unit,threat=fighter.threat,
    replan=trip.replan,through=trip.mover.through,detour=trip.mover.detour}
  assert(travel_options and travel_options.async_routes and travel_options.observe_legs
    and type(travel_options.avoid)=='function',
    'the Act I trip opts into directed-hop observations and native route jobs with its ordinary avoid zones')
  local elite={id=501,x=20,y=0,unique=true,ranged=true,name='Soul Flame',alive=true}
  local seen={elite}
  local accept
  fighter.hostiles=function() return seen end
  fighter.pack_lethality=function() return 0.5 end
  fighter.threat=function(_,_,_,filter) accept=filter end
  game.unit=function(kind,id) return kind=='monster' and id==501 and elite or nil end
  local replans=0
  trip.replan=function() replans=replans+1 end
  trip.mover.through,trip.mover.detour=nil,true
  den=true; me.area,me.in_town,me.level,me.x,me.y=10,false,4,0,0
  local t,kept_now=1e12,charon.now -- later than any clock an earlier case left behind
  charon.now=function() return t end
  local m=machine()
  states.travel.tick(m)
  local zones=travel_options.avoid()
  assert(replans==1 and #zones==1 and zones[1].x==20 and zones[1].radius==18,
    'an elite whose pack would take a third of her life is planned around, a shooter from farther')
  assert(accept and not accept(elite),'and is not sought out while a way round exists')
  assert(m.data.avoid_logged=='around','classify the published route')
  trip.mover.route_plan={}
  trip.mover.detour=nil
  states.travel.tick(m)
  assert(m.data.avoid_logged=='around','pending work must not claim a new classification')
  trip.mover.route_plan=nil
  trip.mover.through,trip.mover.detour=true,nil
  states.travel.tick(m)
  assert(accept(elite)==true and m.data.avoid_logged=='through',
    'with a published through-route it is fought from range and the classification changes')
  elite.alive=false
  assert(#travel_options.avoid()==0,'a dead pack is forgotten')
  elite.alive=true; elite.id=502; elite.ranged=false
  fighter.pack_lethality=function() return 0.1 end
  game.unit=function() return nil end
  t=t+500; states.travel.tick(m)
  assert(replans==1 and #travel_options.avoid()==0,'an elite she can stand beside is no reason for a detour')
  fighter.pack_lethality=function() return 0.5 end
  t=t+500; states.travel.tick(m)
  assert(replans==1 and travel_options.avoid()[1].radius==12,'one that must close in is given less room')
  t=t+3000; states.travel.tick(m)
  assert(replans==2,'and the route is planned afresh for it, though not twice within moments')
  me.area=11
  assert(#travel_options.avoid()==0,'what was kept off in another level is forgotten')
  charon.now=kept_now
  fighter.hostiles,fighter.pack_lethality,game.unit,fighter.threat=kept.hostiles,kept.lethality,kept.unit,kept.threat
  trip.replan,trip.mover.through,trip.mover.detour=kept.replan,kept.through,kept.detour
  for name,value in pairs(old) do me[name]=value end
end
do -- Every state that services the shared trip releases its planner when leaving.
  local original, releases = trip.release_plan, 0
  trip.release_plan=function(self) assert(self==trip); releases=releases+1 end
  for i, state in ipairs({'travel','farm','retreat','corpse'}) do
    states[state].exit(machine(),'save_exit')
    assert(releases==i,'retiring '..state..' must release its level path slot')
  end
  trip.release_plan=original
end
do -- what does not pay is not fought, unless it is upon her or must die for a quest
  local old={area=me.area,in_town=me.in_town,level=me.level,x=me.x,y=me.y}
  local kept={info=game.monster_info,level_info=game.level_info,threat=fighter.threat,hostiles=fighter.hostiles,
    lethality=fighter.pack_lethality,through=trip.mover.through,replan=trip.replan,unit=game.unit}
  -- Two kinds with the same life and experience; one shrugs off four fifths of her lightning.
  game.monster_info=function(id)
    if id~=9001 and id~=9002 then return nil end
    return {min_life=20,max_life=20,experience=40,level=14,
      resist={physical=0,magic=0,fire=0,cold=0,poison=0,lightning=id==9002 and 80 or 0}}
  end
  game.level_info=function(id)
    return {monster_level=(id==2 or id==10) and 14 or 60,monsters=(id==2 or id==10) and {9001} or {},density=1,name='area'..id}
  end
  game.unit=function() return nil end
  local plain={id=701,class_id=9001,x=20,y=0,name='Plain',alive=true}
  local shrugging={id=702,class_id=9002,x=20,y=0,name='Shrugging',alive=true}
  local elite={id=703,class_id=9001,x=20,y=0,unique=true,enchants={17},name='Charged',alive=true} -- Lightning Enchanted
  local accept='unset'
  fighter.threat=function(_,_,_,filter) accept=filter end
  fighter.hostiles=function() return {} end
  fighter.pack_lethality=function() return 0 end
  trip.replan=function() end
  trip.mover.through=nil
  den=false; me.area,me.in_town,me.level,me.x,me.y=2,false,14,0,0
  local t,kept_now=2e12,charon.now
  charon.now=function() return t end
  -- Levelling (here the opening's walk to the Den): the filter is applied.
  local m=machine(); m.data.marker_spot={x=100,y=0}; m.data.marker_mover=approach; m.data.marker_casts,m.data.marker_fails=0,0
  m.data.opening_off=true -- (the opening's own limits, tested below, would leave all three alone at this level)
  states.den_marker.tick(m)
  assert(type(accept)=='function','levelling chooses whom to fight')
  assert(accept(plain) and not accept(shrugging) and not accept(elite),
    'what pays a quarter of the usual is left alone: a resistant kind, and a unique enchanted against her element')
  -- Nor for being upon her: she walks away from it, until it has held her
  -- for three seconds.
  shrugging.x=4
  assert(not accept(shrugging),'what does not pay is not fought for being upon her')
  for _=1,3 do t=t+900; assert(not accept(shrugging),'nor while she is getting away from it') end
  t=t+900
  assert(accept(shrugging),'held by it for three seconds, she turns on it')
  plain.x=4
  assert(accept(plain),'what pays is fought upon her as before')
  plain.x=20
  do -- on a boss's own level what comes at her is killed, whatever it pays
    local area=me.area
    t=t+5000; me.area=37
    assert(accept(shrugging),'beside Andariel nothing is walked away from')
    shrugging.x=39
    assert(accept(shrugging),'nor left alone within eight tiles of her: sixteen tiles across, about the screen')
    shrugging.x=4
    me.area=area
  end
  t=t+5000
  shrugging.x=20
  -- On the way: an elite that does not pay is not sought out, and is planned around.
  den=true; me.area=10
  fighter.hostiles=function() return {elite} end
  local travelling=machine()
  states.travel.tick(travelling)
  assert(not accept(elite),'on the way it is not sought out either')
  assert(#travel_options.avoid()==1,'and its ground is kept off')
  -- Nothing that stands where a shooter reaches is fought by choice either.
  den=true; me.area=2
  local shooter={id=704,class_id=9001,x=20,y=0,ranged=true,name='Archer',alive=true}
  fighter.hostiles=function() return {shooter} end
  t=t+500; states.travel.tick(machine())
  fighter.hostiles=function() return {} end
  den=false
  local beside=machine(); beside.data.marker_spot={x=100,y=0}; beside.data.marker_mover=approach
  beside.data.marker_casts,beside.data.marker_fails=0,0
  beside.data.opening_off=true -- (as above: the worth rules, not the opening's)
  states.den_marker.tick(beside)
  assert(not accept(shooter),'what shoots is not fought by choice')
  assert(not accept({id=705,class_id=9001,x=30,y=0,name='Plain',alive=true}),
    'nor what stands within its reach, whatever it would pay')
  assert(accept({id=706,class_id=9001,x=60,y=0,name='Plain',alive=true}),'out of its reach the same monster is fought')
  assert(accept({id=707,class_id=9001,x=3,y=0,ranged=true,name='Archer',alive=true}),'and a shooter within a tile of her is')
  assert(#travel_options.avoid()==0,'and the ground a shooter reaches is not planned around: she may walk through it')
  do -- with the build's fight_shooters, a shooter that pays and is no danger is fought like the rest
    gated_build.fight_shooters=true
    local fresh={id=708,class_id=9001,x=60,y=0,ranged=true,name='Archer',alive=true} -- clear of the ground kept off above
    fighter.hostiles=function() return {fresh} end
    local trial=machine(); trial.data.marker_spot={x=100,y=0}; trial.data.marker_mover=approach
    trial.data.marker_casts,trial.data.marker_fails=0,0
    trial.data.opening_off=true
    t=t+500; states.den_marker.tick(trial)
    assert(accept(fresh),'what shoots and pays is fought')
    gated_build.fight_shooters=false
    fighter.hostiles=function() return {} end
  end
  do -- within a shooter's reach she does not stand and fight: levelling, she steps out of it first
    local kept_move,kept_can,kept_fight,kept_threat=act.move,act.ready,fighter.fight,fighter.threat
    local moved,fought
    act.ready=function() return true end
    act.move=function(x,y) moved={x=x,y=y}; return true end
    fighter.fight=function() fought=true; return 'fighting' end
    me.x=10; t=t+1000
    states.den_marker.tick(beside)
    assert(not moved and not fought,'with nothing to fight she goes on with what she was doing there')
    fighter.threat=function() return true end
    t=t+1000
    states.den_marker.tick(beside)
    assert(moved and moved.x<10 and not fought,'she steps away from it before a fight')
    moved=nil; t=t+4000
    states.den_marker.tick(beside)
    assert(not moved and fought,'after three seconds without getting out she deals with what is there')
    -- On her way she keeps to her route across it, and turns on what is upon her only after six seconds.
    den=true; fought=nil
    local crossing=machine()
    t=t+3000; states.travel.tick(crossing)
    assert(not fought and not moved,'on her way across a shooter\'s ground she does not stop to fight')
    for _=1,4 do t=t+1500; states.travel.tick(crossing) end
    assert(not fought,'nor a few seconds on')
    t=t+1500; states.travel.tick(crossing)
    assert(fought,'held there longer than a crossing takes, she fights')
    den=false
    me.x=0; act.move,act.ready,fighter.fight,fighter.threat=kept_move,kept_can,kept_fight,kept_threat
  end
  -- Where everything must die, everything is fought.
  den=false; me.area=8; accept='unset'
  local clearing=machine()
  exploration_stub={tick=function() return 'moving' end}
  states.clear.enter(clearing); states.clear.tick(clearing)
  exploration_stub=nil
  assert(accept==nil,'the Den is cleared whatever its monsters pay')
  charon.now=kept_now
  game.monster_info,game.level_info,fighter.threat,fighter.hostiles=kept.info,kept.level_info,kept.threat,kept.hostiles
  fighter.pack_lethality,trip.mover.through,trip.replan,game.unit=kept.lethality,kept.through,kept.replan,kept.unit
  for name,value in pairs(old) do me[name]=value end
  den=true
end
do -- explicit reset requires exact class-default attributes and every refunded innate point
  local kept={now=charon.now,stats=game.class_stats,base=game.base_stat,classes=game.class_skills,skills=game.skills,
    ui=game.ui,dialog=town.dialog,respec=town.respec,close=town.close,skill=me.skill_points,stat=me.stat_points}
  local t,asks,menu=50000,0,true
  local bases,skills
  local defaults={strength=10,energy=35,dexterity=25,vitality=10}
  local npc={id=148}
  charon.now=function() return t end
  game.class_stats=function(class) assert(class==1); return defaults end
  game.class_skills=function(class) assert(class==1); return {{id=38},{id=42}} end
  game.skills=function() return skills end
  game.base_stat=function(kind,id,stat) assert(kind=='player' and id==me.id); return bases[stat] end
  game.ui=function(name) return name=='npc_menu' and menu end
  town.dialog=function(current) assert(current==npc); return menu and 'menu' or nil end
  town.respec=function(current) assert(current==npc); asks=asks+1; menu=false end
  town.close=function() error('native reset already closed its menu') end
  local function begin()
    bases={[0]=15,[1]=40,[2]=30,[3]=20}; menu=true
    skills={{id=38,owner=-1,base_level=4},{id=42,owner=4294967295,base_level=2},
      {id=38,owner=123,base_level=7},{id=0,owner=-1,base_level=1}}
    me.skill_points,me.stat_points=2,3
    local m=machine(); states.respec.enter(m)
    m.data.talker={talk=function() return npc end}
    assert(states.respec.tick(m)==nil and m.data.respec_request.state=='pending')
    return m
  end
  local m=begin(); assert(asks==1)
  t=t+40; me.skill_points,me.stat_points=8,28
  assert(states.respec.tick(m)==nil,'matching counters cannot prove attributes or allocated ranks reset')
  bases={[0]=10,[1]=35,[2]=25,[3]=11}; skills[1].base_level,skills[2].base_level=0,0
  t=t+40; assert(states.respec.tick(m)==nil,'every base attribute must equal its class default')
  bases[3]=10; me.skill_points=7
  t=t+40; assert(states.respec.tick(m)==nil,'a larger but incomplete skill refund is not proof')
  me.skill_points=8; me.stat_points=27
  t=t+40; assert(states.respec.tick(m)==nil,'stat refund must equal the entire allocated base-attribute delta')
  me.stat_points=28; skills[1].base_level=1
  t=t+40; assert(states.respec.tick(m)==nil,'retained allocated skill ranks cannot accompany success')
  skills[1].base_level=0; t=t+40
  m.data.respec_request.sends=0
  assert(not m.data.respec_request.spec.done(),'matching final-state math alone cannot acknowledge a request never issued')
  m.data.respec_request.sends=1
  assert(states.respec.tick(m)=='decide' and m.data.respec_tried and asks==1,
    'exact refunds and all four defaults confirm reset; item-owned and basic skills do not count as allocated class points')
  m=begin(); t=t+440
  local state,why=states.respec.tick(m)
  assert(state=='failed' and why:find('unconfirmed',1,true) and asks==2 and m.data.respec_request.state=='failed',
    'unchanged or refused reset fails once without a timeout success or repeat request')
  bases={[0]=10,[1]=35,[2]=25,[3]=10}
  skills[1].base_level,skills[2].base_level=0,0
  m=machine(); states.respec.enter(m); m.data.talker={talk=function() return npc end}
  state,why=states.respec.tick(m)
  assert(state=='failed' and why:find('no allocated points to reset',1,true) and asks==2
    and not m.data.respec_request and not m.data.respec_sent and not m.data.respec_tried,
    'an already-unallocated character is an explicit no-op refusal, never a confirmed reset or consumed request')
  m=machine(); states.respec.enter(m); m.data.talker={talk=function() return nil end}
  m.elapsed=function() return 45001 end; menu=true
  local closed=0
  town.close=function() closed=closed+1 end
  assert(states.respec.tick(m)==nil and closed==1 and not m.data.respec_sent)
  t=t+40; assert(states.respec.tick(m)==nil and closed==1,'the no-reach failure retains its pending panel close')
  menu=false; t=t+40; state,why=states.respec.tick(m)
  assert(state=='failed' and why:find('could not reach Akara',1,true) and asks==2 and not m.data.respec_sent,
    'a requested reset that cannot reach Akara fails after closure proof instead of continuing the campaign')
  game.class_stats=function() return nil end
  m=machine(); states.respec.enter(m); m.data.talker={talk=function() menu=true; return npc end}
  state,why=states.respec.tick(m)
  assert(state=='failed' and why:find('not sent',1,true) and asks==2,'missing initial attributes refuse before sending')
  game.class_stats=function() return defaults end
  bases[0]=15; menu=true
  town.respec=function() asks=asks+1; return false,'request refused' end
  m=machine(); states.respec.enter(m); m.data.talker={talk=function() return npc end}
  states.respec.tick(m); t=t+40; state,why=states.respec.tick(m)
  assert(state=='failed' and why:find('not sent',1,true) and asks==3 and m.data.respec_request.sends==0,
    'a pre-send refusal cannot become confirmation even if a refund predicate later matches')
  charon.now,game.class_stats,game.base_stat,game.class_skills,game.skills=kept.now,kept.stats,kept.base,kept.classes,kept.skills
  game.ui,town.dialog,town.respec,town.close,me.skill_points,me.stat_points=kept.ui,kept.dialog,kept.respec,kept.close,kept.skill,kept.stat
end
do -- consumable handoffs are observed before the public death early return
  local supplies=package.loaded['lib.supplies']
  local kept={upkeep=supplies.upkeep,ready=game.ready,alive=me.alive,state=bot.state,data=bot.data,
    tick=bot.tick,go=bot.go,observe=bot.observe_leveling}
  local pumped,dead_ticks=0,0
  supplies.upkeep=function(current) assert(current==me and not current.alive); pumped=pumped+1 end
  game.ready=function() return true end
  bot.observe_leveling=function() end
  bot.state,bot.data,me.alive='travel',{},false
  bot.go=function(self,state) assert(pumped==1 and state=='dead'); self.state=state end
  bot.tick=function(self) assert(pumped==1 and self.state=='dead'); dead_ticks=dead_ticks+1 end
  tick(); assert(pumped==1 and dead_ticks==1)
  supplies.upkeep,game.ready,me.alive,bot.state,bot.data=kept.upkeep,kept.ready,kept.alive,kept.state,kept.data
  bot.tick,bot.go,bot.observe_leveling=kept.tick,kept.go,kept.observe
end
do -- consumable handoffs own their cursor across campaign decisions and generic gear entry
  local supplies=package.loaded['lib.supplies']
  local old_owned,old_place,old_cursor,old_town=supplies.cursor_owned,act.place_item,me.cursor_item,me.in_town
  local old_area,old_den,old_offer,old_data=me.area,den,gear_offer,data
  local placements=0
  supplies.cursor_owned=function(current) assert(current==me); return true end
  act.place_item=function() placements=placements+1 end
  me.cursor_item,me.in_town=true,true
  local m=machine()
  assert(states.decide.tick(m)=='town' and m.data.cursor_wait and not m.data.gear_change,
    'town delegates consumable ownership to the existing services pending/failure guard')
  states.gear.enter(m)
  assert(states.gear.tick(m)=='decide' and placements==0 and not m.data.gear_stow,"generic gear cannot stow another controller's item")
  m.data.gear_owned=123
  assert(not pcall(states.gear.tick,m) and m.data.gear_owned==123,'overlapping ownership claims stop without losing either request')
  me.in_town,me.area,den=false,8,false; data={}
  gear_offer={item={id=9876,name='tempting equipment'},slot=4,removes={},gain='damage'}
  local field=machine()
  assert(states.decide.tick(field)=='clear' and not field.data.gear_change and placements==0,
    'a pending cursor handoff cannot block selection of the existing Den fight job or become generic stow')
  me.cursor_item=false
  field=machine()
  assert(states.decide.tick(field)=='clear' and not field.data.gear_change and placements==0,
    'gear selection waits before cursor arrival while ordinary field progress continues')
  field.is=function(_,name) return name=='farm' end
  assert(not bot.swap_gear(field,me),'field gear also waits for an owned handoff before cursor arrival')
  supplies.cursor_owned=function() return false end
  assert(states.town.tick(m)=='decide' and not m.data.cursor_wait,'after town cursor settlement the planner resumes its original priority order')
  me.area,den,gear_offer,data=old_area,old_den,old_offer,old_data
  supplies.cursor_owned,act.place_item,me.cursor_item,me.in_town=old_owned,old_place,old_cursor,old_town
end
do -- gear requests retain cursor ownership until exact owner/slot and inventory-cell receipts
  local kept={items=game.items,now=charon.now,pick=act.pick_item,equip=act.equip,place=act.place_item,
    merc=town.mercenary_equip,hireling=town.mercenary,area=me.area,town=me.in_town}
  local t,player,merc,places,equips,picks=7e11,{}, {},0,0,0
  local filter={type_id=1,id=9100}
  -- The server takes gear to her only from a neighbouring room (town.mercenary().near).
  local beside=true
  town.mercenary=function() return {id=9100,dead=false,near=beside} end
  charon.now=function() return t end
  game.items=function(owner) return owner and owner.id==filter.id and merc or player end
  me.area,me.in_town=1,true
  local placed
  act.pick_item=function() picks=picks+1 end
  act.equip=function() equips=equips+1; return true end
  town.mercenary_equip=function() equips=equips+1; return true end
  act.place_item=function(item,page,x,y) places=places+1; placed={id=item.id,x=x,y=y} end
  local function begin(hireling, other, oldslot)
    local item={id=9101,name='owned gear',class_id=10,code='sbw',quality=2,item_level=3,identified=true,
      ethereal=false,socketed=false,runeword=false,location='container',page=0,grid_x=3,grid_y=2,width=1,height=1}
    local old={id=9102,name='displaced gear',class_id=11,code='hbw',quality=2,item_level=2,identified=true,
      ethereal=false,socketed=false,runeword=false,location='equipped',body_location=oldslot or 4,width=1,height=1}
    player,merc={item},{}
    if hireling then merc={old}; if other then merc[2]=other end
    else player[2]=old; if other then player[3]=other end end
    places,equips,placed=0,0,nil
    local m=machine(); m.data.gear_change={item=item,slot=4,hireling=hireling,removes={old}}
    states.gear.enter(m)
    assert(states.gear.tick(m)==nil and m.data.gear_lift.sends==1)
    item.location='cursor'; t=t+40; states.gear.tick(m)
    t=t+40; states.gear.tick(m)
    assert(equips==1 and m.data.gear_equip.state=='pending')
    return m,item,old
  end
  local function clone(item,id,location,slot)
    local copy={}
    for k,v in pairs(item) do copy[k]=v end
    copy.id,copy.location,copy.body_location=id,location,slot
    return copy
  end
  do -- a field outfit waits for readiness at admission and again before lifting
    local old_ready, old_offer, old_cursor = act.ready, gear_offer, me.cursor_item
    local ready = false
    act.ready=function() return ready end
    me.area,me.in_town,me.cursor_item=8,false,false
    local cap={id=9150,name='Cap',class_id=306,code='cap',identified=true,
      location='container',page=0,grid_x=3,grid_y=2,width=2,height=2}
    gear_offer={item=cap,slot=1,removes={},gain='defense'}
    player,merc={cap},{}
    local m=machine()
    m.is=function(_,state) return state=='farm' end
    m.go=function(self,state) assert(state=='gear'); states.gear.enter(self) end
    assert(not bot.swap_gear(m,me) and not m.data.gear_change)
    local planning=machine()
    assert(states.decide.tick(planning)~='gear' and not planning.data.gear_change)
    ready=true
    assert(bot.swap_gear(m,me) and m.data.gear_change==gear_offer)

    ready=false -- an action took ownership between admission and the lift tick
    local before=picks
    for _=1,2 do
      t=t+40
      assert(states.gear.tick(m)==nil and picks==before and not m.data.gear_lift)
      assert(not m.data.gear_owned and not m.data.gear_recovery and not m.data.gear_ledger)
    end
    ready=true
    t=t+40
    assert(states.gear.tick(m)==nil and picks==before+1 and m.data.gear_lift.first_sent==t)
    assert(m.data.gear_owned==cap.id and m.data.gear_lift.state=='pending')

    ready,cap.location=false,'cursor'
    t=t+40; states.gear.tick(m)
    assert(m.data.gear_step=='wear' and m.data.gear_lift.state=='done' and picks==before+1)
    t=t+40; states.gear.tick(m)
    assert(m.data.gear_equip.state=='pending' and m.data.gear_owned==cap.id)
    cap.location,cap.body_location='equipped',1
    t=t+40; assert(states.gear.tick(m)=='decide' and not m.data.gear_owned)
    me.area,me.in_town,me.cursor_item=1,true,old_cursor
    act.ready,gear_offer=old_ready,old_offer
  end
  do -- a stale lift plan is refused before sending if its source has left the main pack
    for _,location in ipairs{'equipped','missing','stash'} do
      local planned={id=9199,name='stale gear',location='container',page=0}
      local actual=clone(planned,planned.id,location=='stash' and 'container' or location,1)
      actual.page=location=='stash' and 4 or 0
      player,merc=location=='missing' and {} or {actual},{}
      local before=picks
      local m=machine(); m.data.gear_change={item=planned,slot=1,removes={}}
      states.gear.enter(m); states.gear.tick(m)
      local request=m.data.gear_lift
      assert(request.state=='failed' and request.sends==0 and picks==before,
        'a source now '..location..' must not dispatch a lift')
      assert(states.gear.tick(m)=='decide' and not m.data.gear_change and not m.data.gear_owned,
        'a pre-send refusal releases stale ownership without a pending cursor request')
    end
  end
  do -- a delayed player equip must never place the original cursor item as a rollback
    local m,item,old=begin()
    t=t+320; assert(states.gear.tick(m)==nil and places==0 and equips==1)
    assert(m.data.gear_owned==item.id and m.data.gear_change,'pending equip owns the original cursor beyond the old 300 ms wait')
    item.location,item.body_location='equipped',4; old.location,old.body_location='cursor',nil
    t=t+40; states.gear.tick(m)
    assert(places==1 and placed.id==old.id and m.data.gear_equipped,'only proven displaced gear is stowed')
    old.location,old.page,old.grid_x,old.grid_y='container',0,placed.x+1,placed.y
    t=t+40; assert(states.gear.tick(m)==nil and m.data.gear_stow.state=='pending' and places==1,'wrong inventory cell is not the receipt')
    old.grid_x=placed.x; t=t+40
    assert(states.gear.tick(m)=='decide' and not m.data.gear_change)
  end
  do -- disappearance from player items is not a mercenary equip receipt
    local m,item,old=begin(filter)
    player={}; t=t+80; assert(states.gear.tick(m)==nil and not m.data.gear_equipped and places==0)
    local new=clone(item,9201,'equipped',4)
    player={new}
    t=t+80; assert(states.gear.tick(m)==nil and not m.data.gear_equipped,'equipped on the wrong owner is not proof')
    player={}; merc={new}; new.body_location=3
    t=t+80; assert(states.gear.tick(m)==nil and not m.data.gear_equipped,'wrong mercenary slot is not proof')
    new.body_location=4; t=t+80
    assert(states.gear.tick(m)==nil and m.data.gear_change and places==0,'the new slot alone cannot account for missing displaced gear')
    local returned=clone(old,9202,'container'); returned.page,returned.grid_x,returned.grid_y=0,0,0; player={returned}
    t=t+40
    assert(states.gear.tick(m)=='decide' and not m.data.gear_change and places==0,'exact mercenary slot plus safe old-item inventory completes the request')
  end
  do -- separate new-slot and displaced-cursor replies retain the exact old item
    local unaffected={id=9104,location='equipped',body_location=5}
    local m,item,old=begin(filter,unaffected)
    -- Only the actual bow slot is displaced; the other hand is not a required receipt.
    local new,returned=clone(item,9201,'equipped',4),clone(old,9202,'cursor')
    player={}; merc={new,unaffected}
    t=t+320
    assert(states.gear.tick(m)==nil and m.data.gear_equip.state=='pending' and places==0)
    assert(m.data.gear_displaced[old.id] and not m.data.gear_displaced[unaffected.id],'retain the expected old item, not every hand occupant')
    player={returned}; t=t+40
    assert(states.gear.tick(m)==nil and places==1 and placed.id==returned.id and m.data.gear_change)
    assert(m.data.gear_displaced[returned.id] and not m.data.gear_displaced[old.id],'cursor ownership follows the returned clone ID')
    returned.location,returned.page,returned.grid_x,returned.grid_y='container',0,placed.x,placed.y; t=t+40
    assert(states.gear.tick(m)=='decide','late displaced cursor is stowed before ownership is released')
  end
  do -- a pre-existing lookalike cannot stand in for either newly cloned item
    local lookalike={id=9104,name='owned gear',class_id=10,code='sbw',quality=2,item_level=3,identified=true,
      ethereal=false,socketed=false,runeword=false,location='equipped',body_location=5}
    local m,item,old=begin(filter,lookalike)
    local returned=clone(old,9202,'container'); returned.page=0
    player={returned}; merc={lookalike}; lookalike.body_location=4
    assert(not m.data.gear_equip.spec.done(),'a baseline ID with the right descriptor is not a clone receipt')
    local new=clone(item,9201,'equipped',4); merc={new}
    player={item,returned}
    assert(not m.data.gear_equip.spec.done(),'the original source must disappear before a clone proves the swap')
    player={returned}; merc={new,old}
    assert(not m.data.gear_equip.spec.done(),'the original displaced merc item must also disappear')
    merc={new}
    for _,field in ipairs{'class_id','code','quality','item_level','identified','ethereal','socketed','runeword','name'} do
      local value=new[field]
      new[field]=type(value)=='boolean' and not value or type(value)=='number' and value+1 or 'different'
      assert(not m.data.gear_equip.spec.done(),'new equipment must match frozen '..field)
      new[field]=value
    end
    returned.quality=3
    assert(not m.data.gear_equip.spec.done(),'a new old-item ID with the wrong quality cannot settle displacement')
    returned.quality=2; returned.page=1
    assert(not m.data.gear_equip.spec.done(),'a displaced clone must be safely on the cursor or inventory page zero')
    returned.page=0
    merc={new,clone(new,9203,'equipped',4)}
    assert(not m.data.gear_equip.spec.done(),'ambiguous new-slot matches do not prove lineage')
    merc={new}; player={returned,clone(returned,9204,'container')}
    assert(not m.data.gear_equip.spec.done(),'ambiguous displaced matches do not prove lineage')
    player={returned}; t=t+40
    assert(states.gear.tick(m)=='decide','only complete, unique clone lineage releases the transaction')
  end
  do -- the old-item reply can precede the new-slot reply, including a bow worn in slot five
    local lookalike={id=9104,name='displaced gear',class_id=11,code='hbw',quality=2,item_level=2,identified=true,
      ethereal=false,socketed=false,runeword=false,location='equipped',body_location=1}
    local m,item,old=begin(filter,lookalike,5)
    local new,returned=clone(item,9201,'equipped',4),clone(old,9202,'container'); returned.page=0
    player={returned}; merc={}
    t=t+40; assert(states.gear.tick(m)==nil and not m.data.gear_equipped,'the displaced clone alone is not proof')
    merc={new}; player={lookalike}; lookalike.location,lookalike.page='container',0
    assert(not m.data.gear_equip.spec.done(),'a pre-existing displaced lookalike is not a return receipt')
    player={returned}; t=t+40
    assert(states.gear.tick(m)=='decide','a slot-five original and reverse delivery order are fully accounted for')
  end
  do -- unanswered sent equip stops commands while retaining all recovery information
    local m,item,old=begin(filter)
    t=t+440
    local ok,why=pcall(states.gear.tick,m)
    assert(not ok and tostring(why):find('unresolved equip',1,true) and places==0 and equips==1)
    assert(m.data.gear_change.item.id==item.id and m.data.gear_owned==item.id
      and m.data.gear_recovery.x==3 and m.data.gear_equip.sends==1,'uncertain equip retains its exact request and cursor recovery data')
    local new,returned=clone(item,9201,'equipped',4),clone(old,9202,'container'); returned.page=0
    player={}; merc={new}
    t=t+40; assert(not pcall(states.gear.tick,m) and m.data.gear_displaced[old.id],'late new-slot proof alone still retains the missing old item')
    player={returned}
    t=t+40; assert(states.gear.tick(m)=='decide','late exact destination and old-item receipt can settle if execution is explicitly resumed')
  end
  do -- real script reinitialization cannot reinterpret an unanswered equip as generic cursor work
    local old_token,old_states,old_bot,old_tick,old_end=charon.game_id,states,bot,tick,on_game_end
    local callbacks={}
    for _,name in ipairs{'lib.loot','lib.services'} do
      callbacks[name]={}
      for key,value in pairs(package.loaded[name]) do callbacks[name][key]=value end
    end
    local m,item,old=begin(filter)
    t=t+440; assert(not pcall(states.gear.tick,m))
    local record=data['act1.RouteTest.gear_request']
    assert(type(record)=='string' and record:find('stage=equip',1,true) and record:find('displaced='..old.id,1,true))
    local before_places,before_equips=places,equips
    local ok,why=pcall(dofile,'scripts/game/act1.lua')
    assert(not ok and tostring(why):find('unresolved request retained across reload',1,true))
    assert(places==before_places and equips==before_equips and data['act1.RouteTest.gear_request']==record,
      'reload retains diagnostic ownership and sends neither rollback nor another equip')
    assert(not pcall(tick),'public tick also blocks generic cursor handling after ownership was lost')
    charon.game_id=function() return 2 end
    dofile('scripts/game/act1.lua')
    assert(data['act1.RouteTest.gear_request']==nil,'a new game token clears the prior-game guard even if the GUID is reused')
    local fresh=machine(); states.gear.enter(fresh)
    states.gear.tick(fresh)
    assert(places==before_places+1 and placed.id==item.id,'the new game may own and stow its own cursor item')
    item.location,item.page,item.grid_x,item.grid_y='container',0,placed.x,placed.y
    t=t+40; assert(states.gear.tick(fresh)=='decide')
    charon.game_id,states,bot,tick,on_game_end=old_token,old_states,old_bot,old_tick,old_end
    for name,fields in pairs(callbacks) do
      for key in pairs(package.loaded[name]) do package.loaded[name][key]=nil end
      for key,value in pairs(fields) do package.loaded[name][key]=value end
    end
  end
  do -- a confirmed pre-send refusal restores only its owned item to the exact original cell
    local item={id=9103,name='refused gear',location='container',page=0,grid_x=3,grid_y=2,width=1,height=1}
    player,merc={item},{}; places,equips=0,0
    act.equip=function() equips=equips+1; return false,'refused before send' end
    local m=machine(); m.data.gear_change={item=item,slot=4,removes={}}
    states.gear.enter(m); states.gear.tick(m)
    item.location='cursor'; t=t+40; states.gear.tick(m)
    t=t+40; states.gear.tick(m)
    assert(m.data.gear_equip.sends==0 and places==1 and placed.id==item.id and placed.x==3 and placed.y==2)
    player={{id=9999,location='container',page=0,grid_x=3,grid_y=2}}
    t=t+40; assert(states.gear.tick(m)==nil and m.data.gear_owned==item.id,'another item at the cell cannot settle recovery')
    player={item}; item.location,item.page,item.grid_x,item.grid_y='container',0,4,2
    t=t+40; assert(states.gear.tick(m)==nil and places==1,'wrong grid does not settle owned cursor recovery')
    t=t+400
    local ok,why=pcall(states.gear.tick,m)
    assert(not ok and tostring(why):find('unresolved placement',1,true) and m.data.gear_owned==item.id and m.data.gear_change)
    item.grid_x=3; t=t+40
    assert(states.gear.tick(m)=='decide' and m.data.gear_failed[item.id] and not m.data.gear_change,'exact late recovery can release ownership without claiming the equip succeeded')
  end
  do -- her own equip sent and never answered, the item still on the cursor: refused, so it goes back to its cell
    local item={id=9105,name='silent gear',location='container',page=0,grid_x=3,grid_y=2,width=1,height=1}
    player,merc={item},{}; places,equips=0,0
    act.equip=function() equips=equips+1; return true,5 end
    local m=machine(); m.data.gear_change={item=item,slot=5,removes={}}
    states.gear.enter(m); states.gear.tick(m)
    item.location='cursor'; t=t+40; states.gear.tick(m)
    t=t+40; states.gear.tick(m)
    assert(equips==1 and m.data.gear_equip and m.data.gear_equip.sends==1,'the equip is asked once')
    t=t+440
    local ok,why=pcall(states.gear.tick,m)
    assert(ok,'an unanswered equip with the item still held does not stop the run: '..tostring(why))
    assert(m.data.gear_refused and m.data.gear_step=='stow' and not m.data.gear_equip)
    for _=1,3 do t=t+40; states.gear.tick(m) end
    assert(places==1 and placed.id==item.id and placed.x==3 and placed.y==2,'placed back in the cell it came from')
    item.location,item.page,item.grid_x,item.grid_y='container',0,3,2
    t=t+40; assert(states.gear.tick(m)=='decide' and m.data.gear_failed[item.id],'the item is marked as one that would not go on')
  end
  do -- nothing is lifted for her while she is not in a neighbouring room, and it goes once she is
    local item={id=9101,name='owned gear',class_id=10,code='sbw',quality=2,item_level=3,identified=true,
      ethereal=false,socketed=false,runeword=false,location='container',page=0,grid_x=3,grid_y=2,width=1,height=1}
    player,merc,picks,beside={item},{},0,false
    local m=machine(); m.data.gear_change={item=item,slot=4,hireling=filter,removes={}}
    states.gear.enter(m)
    assert(states.gear.tick(m)==nil and not m.data.gear_lift and not m.data.gear_owned and picks==0,
      'a change for a Rogue out of the neighbouring rooms waits without lifting')
    beside=true; t=t+40
    assert(states.gear.tick(m)==nil and m.data.gear_lift and m.data.gear_lift.sends==1 and picks==1,
      'the lift goes once she stands beside the player')
    data['act1.RouteTest.gear_request'],data['act1.RouteTest.gear_request_game'],data['act1.RouteTest.gear_request_player']=nil,nil,nil
  end
  game.items,charon.now,act.pick_item,act.equip,act.place_item,town.mercenary_equip=kept.items,kept.now,kept.pick,kept.equip,kept.place,kept.merc
  town.mercenary=kept.hireling
  me.area,me.in_town=kept.area,kept.town
end
do -- gear: what is better goes on before anything is sold, one request at a time
  local old={area=me.area,in_town=me.in_town,cursor=me.cursor_item}
  local kept={items=game.items,pick=act.pick_item,equip=act.equip,place=act.place_item,ready=act.ready,now=charon.now,
    hostiles=fighter.hostiles}
  local t=6e11
  charon.now=function() return t end
  act.ready=function() return true end
  fighter.hostiles=function() return {} end
  local staff={id=901,name='Short Staff',location='container',page=0,width=1,height=3}
  local wand={id=902,name='Wand',location='equipped',body_location=4,width=1,height=2}
  local list={staff,wand}
  game.items=function() return list end
  local picked,equipped,placed
  act.pick_item=function(item) picked=item end
  act.equip=function(slot) equipped=slot; return true,5 end
  act.place_item=function(item,page,x,y) placed={item=item,page=page,x=x,y=y} end
  me.in_town,me.area,me.cursor_item=true,1,false
  local m=machine(); m.data.town_done=nil
  service_needed=true
  gear_offer={item=staff,slot=4,removes={wand},gain='damage'}
  local state,why=states.decide.tick(m)
  assert(state=='gear' and m.data.gear_change==gear_offer,'a better item is put on before the visit that would sell it, got '..tostring(state))
  assert(package.loaded['lib.loot'].wear(staff) and not package.loaded['lib.loot'].wear(wand),'and it is not for sale meanwhile')
  states.gear.enter(m)
  t=t+400; assert(states.gear.tick(m)==nil and picked==staff,'first it is lifted')
  staff.location='cursor'
  t=t+400; assert(states.gear.tick(m)==nil and not equipped,'seen on the cursor')
  t=t+400; assert(states.gear.tick(m)==nil and equipped==4,'then it goes into its slot')
  staff.location,staff.body_location='equipped',4; wand.location,wand.body_location='cursor',nil
  t=t+400; assert(states.gear.tick(m)==nil and placed and placed.item==wand and placed.page=='inventory','what came off goes into the pack')
  wand.location,wand.page,wand.grid_x,wand.grid_y='container',0,placed.x,placed.y
  t=t+400
  state=states.gear.tick(m)
  assert(state=='decide' and not m.data.gear_change,'and the change is done')
  assert(m.data.gear_off and m.data.gear_off[902],'what came off is remembered, and not put back on')
  -- An item left on the cursor is put away before anything else.
  do
    local stray={id=905,name='Short Bow',location='cursor',width=2,height=3}
    list={staff,wand,stray}; me.cursor_item=true; placed=nil; gear_offer=nil
    local again=machine()
    assert(states.decide.tick(again)=='gear' and not again.data.gear_change,'with something on the cursor that comes first')
    states.gear.enter(again)
    t=t+400; assert(states.gear.tick(again)==nil and placed and placed.item==stray,'it goes into the pack')
    stray.location,stray.page,stray.grid_x,stray.grid_y='container',0,placed.x,placed.y; me.cursor_item=false
    t=t+400; assert(states.gear.tick(again)=='decide','and she goes on')
    list={staff,wand}
  end
  -- One that does not go through is not tried again in this game.
  gear_offer={item=wand,slot=5,removes={},gain='life'}
  list={staff,wand,{id=903,location='container',page=0}} -- the pack has changed: asked again
  assert(states.decide.tick(m)=='gear','another change is taken up')
  states.gear.enter(m)
  local late=machine(); late.data=m.data; late.elapsed=function() return 9000 end
  assert(states.gear.tick(late)=='decide' and m.data.gear_failed[902],'after eight seconds it is given up')
  list={staff,wand} -- changed again
  gear_offer={item=wand,slot=5,removes={},gain='life'}
  assert(states.decide.tick(m)~='gear','and not offered again')
  gear_offer=nil; service_needed=false
  do -- finds worth reading are read in town, as many as she can pay for after her restock
    local lib=package.loaded['lib.gear']
    local kept_scrolls,kept_identify,kept_gold,kept_stash=service.scrolls,act.identify,me.gold,me.stash_gold
    local ring={id=911,name='Ring',code='rin',location='container',page=0,identified=false,quality=4}
    local cap={id=912,name='Cap',code='cap',location='container',page=0,identified=false,quality=4}
    local scroll={id=913,code='isc',location='container',page=0}
    list={ring,cap,scroll}
    gear_candidate=function(item) return item.code~='isc' end
    local read
    act.identify=function(item,with) read={item=item,with=with} end
    me.gold,me.stash_gold=0,0
    t=t+4000
    local wear=package.loaded['lib.loot'].wear
    assert(not wear(ring),'broke, an unread find is sold as it is')
    me.gold=5000
    t=t+4000
    assert(wear(ring) and wear(cap),'with the gold to read them they are kept from the sale')
    service.scrolls=function() return 1 end
    m=machine()
    assert(states.decide.tick(m)=='identify','with a scroll in the pack they are read after the visit')
    states.identify.enter(m)
    t=t+500; assert(states.identify.tick(m)==nil and read and read.item==ring and read.with==scroll,'a scroll is read on the first')
    ring.identified=true
    t=t+4000; read=nil
    assert(states.identify.tick(m)==nil and read.item==cap,'then on the next')
    t=t+6000
    assert(states.identify.tick(m)==nil and m.data.read_failed[912],'one that will not be read is given up')
    cap.identified=true -- (the bot's own record keeps it off the list; this machine is the test's)
    assert(states.identify.tick(m)=='decide','and with nothing more to read she goes on')
    gear_candidate=nil
    service.scrolls,act.identify,me.gold,me.stash_gold=kept_scrolls,kept_identify,kept_gold,kept_stash
    -- Gear she carries and will not wear is for sale whatever it fetches; what she is about to wear is not.
    local surplus=package.loaded['lib.loot'].surplus
    local old_staff={id=921,name='Short Staff',location='container',page=0,gear=true}
    local gem={id=922,name='Chipped Emerald',location='container',page=0}
    assert(surplus(old_staff) and not surplus(gem),'a staff that came off is surplus; a gem is not gear')
    gear_offer={item=old_staff,slot=4,removes={},gain='damage'}
    list={old_staff,gem}; t=t+4000
    states.decide.tick(machine())
    assert(not surplus(old_staff),'and nothing she is about to put on is')
    gear_offer=nil
  end
  game.items,act.pick_item,act.equip,act.place_item,act.ready,charon.now=kept.items,kept.pick,kept.equip,kept.place,kept.ready,kept.now
  fighter.hostiles=kept.hostiles
  me.area,me.in_town,me.cursor_item=old.area,old.in_town,old.cursor
end
do -- following the pay: no level gates; the optimizer says where she is, and a boss is always fought
  local old={area=me.area,in_town=me.in_town,level=me.level}
  local lib=package.loaded['lib.leveling']
  local kept_choose,kept_quest,kept_info=lib.choose,game.quest,game.level_info
  game.level_info=function(id) return {monster_level=({[37]=12})[id] or 5,name='area'..id} end
  gated_build.follow_pay=true
  den=true; me.area,me.in_town,me.level=6,false,5
  for name in pairs(data) do if name:find('act1.RouteTest.',1,true) then data[name]=nil end end
  data['act1.RouteTest.tower_prep_done']=true
  local scores={left=40,fresh=40,beyond=10}
  local asked
  lib.choose=function(player,build,options)
    asked=options
    if options.candidates[1] and options.candidates[1]>=41 then return 41,'the next act','ranking',scores.beyond end
    if options.spent then return 21,'the Tower','ranking',scores.left end
    return 21,'the Tower','ranking',scores.fresh
  end
  local m=machine()
  local state=states.decide.tick(m)
  assert(state=='farm' and m.data.objective and m.data.objective.area==21,
    'after the Den the planner asks one place what she is doing, got '..tostring(state))
  local first=m.data.objective
  states.farm.enter(m)
  assert(m.data.farm_area==21 and m.data.objective==first,'the farm state carries the objective out; it does not choose again')
  do -- Only the explicit gear -> decide -> same objective can carry a farm leg origin.
    local old_to,old_release,old_discard=trip.to,trip.release_plan,trip.discard_leg_resume
    local target,owner,released,discarded
    trip.to=function(_,area,goal) target,owner=area,goal end
    trip.release_plan=function(_,abandon,goal) assert(abandon); released=goal end
    trip.discard_leg_resume=function() discarded=true end
    states.farm.enter(m)
    assert(target==21 and owner==first,'the trip is owned by the actual objective object')
    m.data.gear_change={}
    states.farm.exit(m,'gear')
    assert(released==first)
    m.data.gear_change=nil
    states.gear.exit(m,'decide')
    assert(states.decide.tick(m)=='farm')
    states.decide.exit(m,'farm'); states.farm.enter(m)
    assert(owner==first and not discarded)
    states.decide.exit(m,'take_waypoint')
    assert(discarded,'intermediate transport cannot carry the origin')
    discarded=false
    states.gear.exit(m,'save_exit')
    assert(discarded,'preempting gear retires the origin')
    states.farm.exit(m,'identify')
    assert(not released,'other field handoffs are ordinary retirements')
    discarded=false; m.data.objective=nil
    assert(states.decide.tick(m)=='farm')
    states.farm.enter(m)
    assert(discarded and target==21 and owner==m.data.objective and owner~=first,'a new objective in the same area is a new owner')
    m.data.objective=first
    trip.to,trip.release_plan,trip.discard_leg_resume=old_to,old_release,old_discard
  end
  do -- by its waypoint or on foot: asked where she stands when she sets out, not when the objective was made
    local kept_hops,kept_via,kept_area,kept_town=lib.hops_from,first.via,me.area,me.in_town
    first.via=6
    lib.hops_from=function(from) return from==6 and {[21]=2} or {[21]=1} end -- a level away on foot, three by the waypoint
    me.in_town,me.area=false,20
    states.farm.enter(m)
    assert(not m.data.farm_via and m.data.objective==first,'beside it she walks')
    me.in_town,me.area=true,1
    states.farm.enter(m)
    assert(m.data.farm_via and m.data.farm_via[21]==6 and m.data.objective==first,
      'sent to town, she goes back to the same objective by its waypoint')
    lib.hops_from,first.via,me.area,me.in_town=kept_hops,kept_via,kept_area,kept_town
    states.farm.enter(m)
  end
  me.area=3; states.decide.tick(m)
  assert(m.data.objective==first,'the objective does not change with where she stands')
  me.area=6
  me.level=30
  assert(states.farm.tick(m)~='decide','no level ends it: the next area is chosen when this one is cleared')
  me.level=5
  m.data.spent[21]=true; scores.left=20
  assert(states.decide.tick(m)=='save_exit' and not m.data.objective,
    'with its area cleared the objective is worked out again, and a new game taken when that pays much more')
  scores.left=40; m.data.spent={}
  assert(states.decide.tick(m)=='farm' and m.data.objective.area==21,'otherwise the next best area is the objective')
  me.level=6; states.decide.tick(m)
  assert(m.data.objective.level==6,'a level gained is a reason to ask again')
  do -- her means are part of the answer: poor, she fights differently, and goes where she would anyway
    local kept_items,kept_gold,kept_stash=game.items,me.gold,me.stash_gold
    game.items=function() return {} end
    game.level_info=function(id) return {monster_level=({[2]=1,[3]=2,[4]=3,[21]=7,[37]=12})[id] or 5,name='area'..id} end
    local function offered()
      m.data.objective=nil; states.decide.tick(m)
      local set={}
      for _,level in ipairs(asked.candidates) do set[level]=true end
      return set
    end
    lib.choose=function(player,build,options)
      if options.candidates[1] and options.candidates[1]>=41 then return 41,'the next act','ranking',scores.beyond end
      asked=options
      return options.candidates[1],'somewhere','ranking',40
    end
    me.gold,me.stash_gold=60,0
    local set=offered()
    assert(me.level==6 and m.data.poor and set[2] and set[3] and set[4] and set[5] and set[21],
      'with one mana dose within her means she is poor, and the choice of area is what it would be anyway')
    me.gold=240; set=offered()
    assert(m.data.poor and set[21],'a few potions bought do not end it')
    me.gold=360; set=offered()
    assert(not m.data.poor and set[21] and set[5],'with six doses within her means every area is open again')
    me.gold=180; set=offered()
    assert(not m.data.poor and set[21],'and she is not poor again until she is down to one')
    do -- what she carries that sells is part of her means: once it would pay, it is sold
      local stub,routing=package.loaded['lib.loot'],package.loaded['lib.travel']
      local kept_value,kept_scrolls,kept_route,kept_now=stub.sell_value,service.portal_scrolls,routing.route,charon.now
      local t=3e12
      charon.now=function() return t end
      local worth=100
      stub.sell_value=function() return worth end
      game.items=function() return {{code='jav',location='container',page=0}} end
      me.gold=60; m.data.objective=nil
      assert(states.decide.tick(m)=='farm' and m.data.poor,'a little to sell leaves her poor, and where the staff will do')
      worth=300; t=t+3000
      service.portal_scrolls=function() return 1 end
      assert(states.farm.tick(m)=='decide','carrying what would pay her way, the farm state asks the planner')
      local step=states.decide.tick(m)
      assert(step=='portal_heal' and m.data.portal_town_only and m.data.portal_passage,
        'and she takes a portal to town to sell it')
      m.data.portal_town_only,m.data.portal_passage=nil,nil
      assert(states.decide.tick(m)=='farm','once tried, the same load does not send her again')
      m.data.cash_left=nil
      service.portal_scrolls=function() return 0 end
      assert(states.decide.tick(m)=='farm','without a scroll the same load is short by the scroll that comes first')
      worth=400; t=t+3000 -- the scroll that must be bought first is counted against it
      routing.route=function() return {6,2,1} end
      assert(states.decide.tick(m)=='save_exit','without a scroll and far from town a new game is the way to the shop')
      m.data.cash_left=nil
      routing.route=function() return {1} end
      assert(states.decide.tick(m)=='retreat','and next door to town she walks')
      me.gold=360; m.data.cash_left=nil; m.data.objective=nil
      assert(states.decide.tick(m)=='farm' and not m.data.poor,'with the gold in hand there is nothing to go and sell for')
      stub.sell_value,service.portal_scrolls,routing.route,charon.now=kept_value,kept_scrolls,kept_route,kept_now
    end
    game.items,me.gold,me.stash_gold=kept_items,kept_gold,kept_stash
    game.level_info=function(id) return {monster_level=({[37]=12})[id] or 5,name='area'..id} end
    lib.choose=function(player,build,options)
      asked=options
      if options.candidates[1] and options.candidates[1]>=41 then return 41,'the next act','ranking',scores.beyond end
      if options.spent then return 21,'the Tower','ranking',scores.left end
      return 21,'the Tower','ranking',scores.fresh
    end
    m.data.objective,m.data.poor=nil,nil
  end
  do -- a new game is weighed with its cost: from town, and one hop more for leaving and loading
    local calls={}
    local kept, kept_act, kept_destination=lib.choose,me.act,chosen
    local kept_waypoints=game.waypoints
    local shared
    lib.choose=function(player,build,options,evaluation)
      shared=shared or evaluation
      assert(shared and shared==evaluation,'all objective comparisons share one evaluation')
      calls[#calls+1]=options
      return kept(player,build,options)
    end
    me.act=0
    game.level_info=function(id) return {monster_level=({[37]=12})[id] or 5,waypoint=id==6,name='area'..id} end
    game.waypoints=function() return {[6]=true} end
    m.data.objective=nil; states.decide.tick(m)
    local here,anew
    for _,options in ipairs(calls) do
      if options.spent then here=options elseif options.hops and options.hops[18]==5 then anew=options end
    end
    assert(here and here.hops[18]==3,'from where she is, an area is the walk there or a jump and the walk on, whichever is less')
    assert(anew and anew.hops[2]==3 and not anew.spent,'a new game has nothing cleared and is charged one hop more')
    assert(#calls==4 and calls[4].hops[41]==2 and calls[4].layout_unavailable and chosen==kept_destination,
      'next-act comparison has supplied reach and the objective does not dispatch a trip')
    game.level_info=function(id) return {monster_level=({[37]=12})[id] or 5,name='area'..id} end
    lib.choose,me.act,game.waypoints=kept,kept_act,kept_waypoints; m.data.objective=nil
  end
  do -- The default shadow and opt-in executable comparison reuse the same graph and gain.
    local routing=package.loaded['lib.travel']
    local keep={choose=lib.choose,hops_from=lib.hops_from,add_route_time=lib.add_route_time,snapshot=routing.leg_time_snapshot,info=game.level_info,
      exits=map.exits,report=print,move=act.move,interact=act.interact,area=me.area,town=me.in_town,act=me.act,
      waypoints=game.waypoints,trial=data['bench.farm_route_time'],destination=chosen,route=routing.route,
      scrolls=service.portal_scrolls}
    local exits,sends,reads,lines,groups,acquisitions=0,0,0,{},{},{}
    local graph={[1]={{level=4,kind='border'}},[6]={{level=4,kind='warp'},{level=8,kind='border'}},
      [3]={{level=4,kind='border'},{level=5,kind='warp'}},[7]={{level=4,kind='border'},{level=5,kind='warp'}},
      [8]={{level=5,kind='border'}},[9]={{level=5,kind='border'}}}
    local seconds={[1]={[4]=2},[6]={[4]=100,[8]=30},[3]={[4]=200,[5]=15},[7]={[4]=1,[5]=1},
      [8]={[5]=30,[9]=30},[9]={[5]=4}}
    local scenario
    game.level_info=function(id)
      return {name='area'..id,monster_level=(id==4 or id==5 or id==41) and 1 or 0,waypoint=id==3 or id==7}
    end
    game.waypoints=function()
      if scenario=='restart_acquisition' then return {[7]=true} end
      return scenario=='unactivated' and {} or {[3]=true}
    end
    map.exits=function(area) exits=exits+1; return graph[area] or {} end
    act.move=function() sends=sends+1 end
    act.interact=act.move
    print=function(line)
      if line:find('objective: route_time_',1,true)==1 then lines[#lines+1]=line end
      if line:find('objective: waypoint_acquisition_shadow ',1,true)==1 then acquisitions[#acquisitions+1]=line end
    end
    local function trial(timed, town, experiment, case, acquisition)
      scenario=case
      data['bench.farm_route_time']=experiment
      data['act1.RouteTest.progress']=nil
      if not acquisition then
        graph[8][1].level=case=='field_ride' and 9 or 5
        seconds[8][5]=case=='tie' and 70 or 30
      end
      package.loaded['lib.leveling']=nil
      local actual=require('lib.leveling')
      package.loaded['lib.leveling']=lib
      actual.prior=function(level)
        local worth=(case=='progress' and level==41 or case=='restart' and level==4) and 240 or 80
        if case=='optimistic_intermediate_unproved' and level==4 then worth=100 end
        return worth,{monster_level=case=='unsafe' and level==5 and 99 or 1}
      end
      lib.hops_from,lib.route_time,lib.fixed_route_time=actual.hops_from,actual.route_time,actual.fixed_route_time
      lib.add_route_time=actual.add_route_time
      lib.cached_hops_from,lib.route_witness=actual.cached_hops_from,actual.route_witness
      if acquisition and case~='cold_town_route' and case~='optimistic_blocked' then actual.hops_from(1) end
      lib.choose=function(...)
        local result={actual.choose(...)}
        groups[#groups+1]=result
        return unpack(result,1,5)
      end
      routing.leg_time_snapshot=function()
        reads=reads+1
        if not timed then return end
        return function(from,to)
          if from==8 and (case=='uncovered' and to==5 or case=='missing_walk_time' and to==3) then return end
          if case=='optimistic_no_trial_route' and from==6 and to==5 then return end
          local time=seconds[from] and seconds[from][to]
          if time then return time,from==8 and 'kind' or 'edge',1 end
        end,7
      end
      exits,reads,lines,groups,acquisitions=0,0,{},{},{}
      me.area,me.in_town,me.act=town and 1 or case=='at_via' and 3 or 6,town,0
      local fresh=machine()
      if case=='spent' then fresh.data.spent={[5]=true} end
      if case=='restart' then fresh.data.spent={[4]=true} end
      if case=='unavailable_via' then fresh.data.no_wp=3 end
      local destination=chosen
      local state=states.decide.tick(fresh)
      assert(chosen==destination and sends==0 and #groups==4 and reads==1)
      return fresh.data.objective,groups,exits,state,fresh
    end
    for _,town in ipairs{false,true} do
      local baseline,plain,base_exits,base_state=trial(false,town)
      assert(base_state=='farm' and baseline.area==4 and baseline.via==3 and not baseline.refresh)
      assert(#lines==0 and #plain[1]==4)
      local actual,with_time,shadow_exits=trial(true,town)
      assert(actual.area==baseline.area and actual.via==baseline.via and actual.why==baseline.why
        and actual.ranking==baseline.ranking and shadow_exits==base_exits)
      for i,group in ipairs(plain) do for j=1,4 do assert(group[j]==with_time[i][j]) end end
      local live,fresh,restart,beyond=with_time[1][5],with_time[2][5],with_time[3][5],with_time[4][5]
      assert(live.best==5 and fresh.best==5 and live.rows[5].quote.seconds==55 and live.rows[5].quote.family=='waypoint')
      assert(live.rows[4].quote.family==(town and 'waypoint' or 'foot'))
      assert(live.rows[4].quote.seconds==(town and 240 or 100))
      assert(restart.rows[5].quote.via==3 and restart.rows[5].quote.seconds==95 and restart.rows[5].quote.fixed_hops==2)
      assert(beyond.rows[41].quote.seconds==80 and beyond.rows[41].quote.edge_hops==0)
      assert(#lines==5 and lines[5]:find('scope=completion_conditioned samples=7 missing_origins=0 legacy=farm timed=farm',1,true))
      local disabled=trial(true,town,'true')
      assert(disabled.area==4 and #lines==5,'only the Boolean flag enables a trial')
      local selected,_,trial_exits,state,fresh_machine=trial(true,town,true)
      assert(state=='farm' and selected.area==5 and selected.via==3 and trial_exits==base_exits and #lines==6)
      local expected=town and 'trial_family=waypoint trial_via=3 trial_seconds=55.000000'
        or 'trial_family=foot trial_via=none trial_seconds=60.000000'
      assert(lines[6]:find('scope=completion_conditioned origin='..(town and 1 or 6)..' baseline_area=4',1,true)
        and lines[6]:find(expected,1,true),'field hop ties stay on foot even when the shadow prices a faster ride')
      assert(states.decide.tick(fresh_machine)=='farm' and fresh_machine.data.objective==selected
        and reads==1 and exits==trial_exits and #lines==6,'a committed farm is kept without repricing')
      states.farm.enter(fresh_machine)
      local via=fresh_machine.data.farm_via
      assert(fresh_machine.data.farm_area==5 and ((town and via and via[5]==3) or (not town and not via)) and sends==0)
      chosen=keep.destination
    end
    local _,spent=trial(true,false,true,'spent')
    assert(spent[1][5].best==4 and spent[3][5].best==5
      and lines[5]:find('legacy=farm timed=restart',1,true),'the shadow can favor restart without causing one')
    do
      local town_route, via_route = graph[1], graph[7]
      graph[1], graph[7] = {{level=7,kind='border'}},
        {{level=4,kind='border'},{level=5,kind='warp'},{level=3,kind='border'}}
      seconds[7][3]=11
      local _,groups=trial(true,false,false,'restart_acquisition')
      local restart=groups[3][5].rows[5]
      assert(restart.legacy_seconds==160 and restart.quote.via==3 and restart.quote.fixed_hops==2
        and restart.quote.seconds==106 and restart.quote.edge_hops==2,
        'restart must ride to the known anchor and pay the approach to the unactivated waypoint')
      graph[1], graph[7], seconds[7][3] = town_route, via_route, nil
    end
    for _,case in ipairs{'unactivated','uncovered','field_ride','unsafe','tie'} do
      local baseline,_,_,state=trial(true,case=='unactivated',true,case)
      assert(state=='farm' and baseline.area==4 and #lines==5,case)
    end
    local empty=trial(false,false,true)
    assert(empty.area==4 and #lines==0)
    local reset,_,_,state=trial(true,false,true,'restart')
    assert(state=='save_exit' and not reset and #lines==5,'restart is still chosen on legacy prices')
    local progress=trial(true,false,true,'progress')
    assert(progress.progress and progress.area==37 and #lines==5,'progress is still chosen on legacy prices')
    do -- The alternative is priced but the ordinary decision is to sell first.
      local loot=package.loaded['lib.loot']
      local items,clock,scrolls,sells,used=game.items,charon.now,service.portal_scrolls,loot.sell_value,pack_used
      game.items=function() return {{code='jav',location='container',page=0}} end
      charon.now=function() return 4e12 end
      service.portal_scrolls=function() return 1 end
      loot.sell_value=function() return 400 end
      pack_used=40
      local baseline,_,_,sell=trial(true,false,true)
      assert(sell=='portal_heal' and baseline.area==4 and #lines==5)
      game.items,charon.now,service.portal_scrolls,loot.sell_value,pack_used=items,clock,scrolls,sells,used
    end
    do -- Acquisition uses the last known waypoint on the chosen town BFS, even on a route tie.
      local old_threat=fighter.threat
      fighter.threat=function() return nil end
      graph={[1]={{level=7,kind='border'},{level=11,kind='border'}},[6]={{level=2,kind='border'}},
        [2]={{level=7,kind='border'}},[7]={{level=8,kind='border'}},[8]={{level=3,kind='warp'}},
        [11]={{level=12,kind='border'}},[12]={{level=3,kind='warp'}},[3]={{level=4,kind='border'}}}
      seconds={[6]={[2]=4},[2]={[7]=5},[7]={[8]=6,[4]=8},[8]={[3]=7},[3]={[4]=11}}
      game.level_info=function(id) return {name='area'..id,monster_level=id==4 and 1 or 0,
        waypoint=id==3 or id==7 or id==12} end
      game.waypoints=function() return scenario=='no_anchor' and {} or {[7]=true,[12]=true} end
      service.portal_scrolls=function() return (scenario=='no_scroll' or scenario=='missing_walk_time') and 0 or 1 end
      routing.route=saved['lib.travel'].route
      for _,case in ipairs{'town_ride','portal','no_scroll','no_anchor','at_via','unavailable_via','cold_town_route',
        'missing_walk_time','anchor_bypasses_via','no_path'} do
        if case=='anchor_bypasses_via' then graph[7][2]={level=4,kind='border'} end
        if case=='no_path' then graph[6]={} end
        local in_town=case=='town_ride'
        local baseline,_,base_exits,base_state=trial(false,in_town,true,case,true)
        local selected,_,quoted_exits,state,fresh=trial(true,in_town,true,case,true)
        assert(state=='farm' and base_state==state and selected.area==4 and selected.area==baseline.area
          and selected.why==baseline.why and selected.ranking==baseline.ranking and quoted_exits==base_exits
          and #acquisitions==1 and #lines==5 and sends==0,case)
        local quote=acquisitions[1]
        if case=='portal' or case=='town_ride' or case=='cold_town_route' then
          assert(quote:find('anchor=7 town_route=witnessed',1,true)
            and quote:find('supported_subtotal_s=64.000000 measured_s=24.000000 fixed_ride_s=40.000000 directed_walks=2 kind_walks=1',1,true)
            and quote:find('waypoint_access@1:unresolved;known_waypoint_ride(1>7:prior=40.000000);walk(7>8:border:edge=6.000000);walk(8>3:warp:kind=7.000000);waypoint_access@3:unresolved;waypoint_activation@3:unresolved;walk(3>4:border:edge=11.000000)',1,true))
          states.farm.enter(fresh)
          local next_state,why=states.farm.tick(fresh)
          if in_town then
            assert(quote:find('entry=known_anchor_ride',1,true) and next_state=='take_waypoint' and fresh.data.waypoint_to==7,
              tostring(next_state)..' '..tostring(why)..' '..tostring(fresh.data.waypoint_to)..' '..quote)
          else
            assert(quote:find('entry=portal_then_ride',1,true) and next_state=='portal_heal' and fresh.data.portal_passage
              and quote:find('portal(6>1:scroll_present,unresolved);restock_visit@1:unresolved',1,true))
          end
        elseif case=='no_scroll' or case=='no_anchor' then
          assert(quote:find('entry=walk_to_via',1,true) and quote:find('supported_subtotal_s=33.000000',1,true))
          assert(not quote:find('known_waypoint_ride',1,true))
          states.farm.enter(fresh); assert(states.farm.tick(fresh)==nil and chosen==3,case)
        elseif case=='at_via' then
          assert(quote:find('entry=walk_to_farm activation=opportunistic',1,true)
            and quote:find('legs=[optional_waypoint_access@3:unresolved;optional_waypoint_activation@3:unresolved;walk(3>4:',1,true))
          states.farm.enter(fresh); assert(not fresh.data.farm_via)
        elseif case=='unavailable_via' then
          assert(quote:find('entry=unavailable_via activation=unavailable',1,true) and not quote:find('waypoint_activation',1,true))
          states.farm.enter(fresh); assert(states.farm.tick(fresh)==nil and chosen==4)
        elseif case=='missing_walk_time' then
          assert(quote:find('supported_subtotal_s=26.000000',1,true) and quote:find('unpriced_walks=1',1,true)
            and quote:find('walk(8>3:warp:unpriced)',1,true))
        elseif case=='anchor_bypasses_via' then
          assert(quote:find('entry=portal_then_ride activation=not_on_route',1,true)
            and quote:find('known_waypoint_ride(1>7:prior=40.000000);walk(7>4:border:edge=8.000000)',1,true))
          graph[7][2]=nil
        else
          assert(quote:find('entry=walk_to_via activation=required block=walk_witness_to_3',1,true) and not quote:find('known_waypoint_ride',1,true))
        end
        chosen=keep.destination
      end
      fighter.threat=old_threat
    end
    do -- The alternative must beat a witnessed first journey even with every omitted cost set to zero.
      local old_threat,read=fighter.threat,data['act1.RouteTest.waypoints_read']
      fighter.threat=function() return nil end
      graph={[1]={{level=7,kind='border'}},[6]={{level=2,kind='border'},{level=5,kind='warp'}},
        [2]={{level=7,kind='border'}},[7]={{level=8,kind='border'}},[8]={{level=3,kind='warp'}},
        [3]={{level=4,kind='border'}}}
      game.level_info=function(id) return {name='area'..id,monster_level=(id==4 or id==5) and 1 or 0,
        waypoint=id==7 or id==(scenario=='optimistic_intermediate_unproved' and 3 or 4)} end
      game.waypoints=function() return {[7]=true} end
      service.portal_scrolls=function() return 1 end
      for _,case in ipairs{'optimistic_win','optimistic_prior_only','optimistic_tie','optimistic_no_trial_route',
        'optimistic_blocked','optimistic_access_unproved','optimistic_partial_timing','optimistic_no_measured',
        'optimistic_intermediate_unproved'} do
        graph[1]=case=='optimistic_blocked' and {} or {{level=7,kind='border'}}
        graph[6]=case=='optimistic_blocked' and {{level=5,kind='warp'}} or {{level=2,kind='border'},{level=5,kind='warp'}}
        local alt_seconds=case=='optimistic_prior_only' and 32 or case=='optimistic_tie' and 24 or 10
        if case=='optimistic_intermediate_unproved' then alt_seconds=60 end
        local entry_via=case=='optimistic_intermediate_unproved' and 3 or 4
        seconds={[6]={[5]=alt_seconds}}
        if case~='optimistic_no_measured' then
          seconds[7]={[8]=6}; seconds[8]={[3]=7}; seconds[3]={[4]=11}
        end
        if case=='optimistic_intermediate_unproved' then
          seconds[7][8],seconds[8][3],seconds[3][4]=80,80,80
        end
        if case=='optimistic_partial_timing' then seconds[8][3]=nil end
        data['act1.RouteTest.waypoints_read']=case~='optimistic_access_unproved' or nil
        local legacy,_,legacy_exits,state,fresh=trial(true,false,nil,case,true)
        assert(state=='farm' and legacy.area==4 and legacy.via==entry_via and #lines==5,case)
        if case=='optimistic_win' then
          states.farm.enter(fresh)
          assert(states.farm.tick(fresh)=='portal_heal' and fresh.data.portal_passage,
            'the legacy Catacombs-shaped branch uses the quoted portal before the known anchor ride')
          chosen=keep.destination
        end
        local selected,ranked,trial_exits,status,committed=trial(true,false,true,case,true)
        assert(status=='farm' and trial_exits==legacy_exits and sends==0 and #acquisitions==1,case)
        if case=='optimistic_win' or case=='optimistic_partial_timing' then
          local measured=case=='optimistic_win' and 24 or 17
          local q=ranked[1][5]
          local baseline=q.rows[4]
          assert(selected.area==5 and #lines==6 and lines[6]:find('scope=optimistic_acquisition_sampled_walk origin=6',1,true))
          assert(lines[6]:find(string.format('baseline_measured_walk_s=%.6f baseline_score=%.6f',
            measured,baseline.gain/(baseline.stay+measured)),1,true))
          assert(lines[6]:find('ignored=[portal,restock_visit,waypoint_access,known_waypoint_ride,optional_waypoint_access,optional_waypoint_activation] ignored_ride_prior_s=40.000000 unpriced_walks='..(case=='optimistic_win' and 0 or 1),1,true))
          assert(lines[6]:find(string.format('trial_seconds=10.000000 trial_score=%.6f',q.executable.rows[5].score),1,true))
          assert(states.decide.tick(committed)=='farm' and committed.data.objective==selected and #lines==6)
        else
          assert(selected.area==4 and #lines==5,case..' '..tostring(acquisitions[1])..' '..tostring(lines[6]))
          if case=='optimistic_intermediate_unproved' then
            local q=ranked[1][5]
            assert(q.executable.rows[5].score>q.rows[4].gain/(q.rows[4].stay+240))
            assert(acquisitions[1]:find('access_block=intermediate_waypoint_unproved',1,true))
          end
        end
      end
      fighter.threat,data['act1.RouteTest.waypoints_read']=old_threat,read
    end
    data['act1.RouteTest.progress'],data['bench.farm_route_time']=nil,keep.trial
    lib.choose,lib.hops_from,lib.route_time,lib.fixed_route_time=keep.choose,keep.hops_from,nil,nil
    lib.add_route_time=keep.add_route_time
    lib.cached_hops_from,lib.route_witness=nil,saved['lib.leveling'].route_witness
    routing.leg_time_snapshot,game.level_info,map.exits,print=keep.snapshot,keep.info,keep.exits,keep.report
    act.move,act.interact,me.area,me.in_town,me.act=keep.move,keep.interact,keep.area,keep.town,keep.act
    game.waypoints,routing.route,service.portal_scrolls=keep.waypoints,keep.route,keep.scrolls
  end
  do -- build.progress_level: only this act's areas, for levelling, until that level
    local kept=lib.choose
    local offered={}
    lib.choose=function(player,build,options)
      if not (options.candidates[1] and options.candidates[1]>=41) then
        for _,level in ipairs(options.candidates) do offered[level]=true end
      end
      return kept(player,build,options)
    end
    gated_build.progress_level=12; scores.beyond=50; me.level=7; m.data.objective=nil
    assert(states.decide.tick(m)=='farm' and m.data.objective.area==21 and not m.data.objective.progress
      and not data['act1.RouteTest.progress'],'short of that level the boss is not the objective, though the next act pays more')
    assert(offered[21] and offered[6] and offered[28] and offered[34] and not offered[37],
      'every area of the act is where she may level, the boss\'s own level excepted')
    scores.beyond=10; me.level=12; m.data.objective=nil
    assert(states.decide.tick(m)=='farm' and m.data.objective.area==21 and not m.data.objective.progress,
      'at that level she still levels where it pays while this act pays more')
    scores.beyond=50; m.data.objective=nil; states.decide.tick(m)
    assert(m.data.objective.area==37 and m.data.objective.progress and data['act1.RouteTest.progress'],
      'and the boss is the objective once the next act does, as ever')
    gated_build.progress_level,data['act1.RouteTest.progress'],m.data.objective=nil,nil,nil
    lib.choose=kept
  end
  -- Progression: once the next act pays more than a fresh game of this one, the boss is the objective.
  scores.beyond=50; me.level=7
  assert(states.decide.tick(m)=='farm' and m.data.objective.area==37 and m.data.objective.progress
    and data['act1.RouteTest.progress'],'an area of the next act that pays more makes Andariel the objective')
  scores.beyond=10; me.level=8; states.decide.tick(m)
  assert(m.data.objective.area==37,'and that is not gone back on')
  -- Two chickens on the way to the boss put it off until the next level.
  bot.progress_failed(me); states.decide.tick(m)
  assert(m.data.objective.area==37,'one chicken on the way is not a reason')
  bot.progress_failed(me); states.decide.tick(m)
  assert(m.data.objective.area==21 and not m.data.objective.progress,'two are: she levels where it pays')
  me.level=9; states.decide.tick(m)
  assert(m.data.objective.area==37,'and at the next level the boss is the objective again')
  data['act1.RouteTest.progress_fails.8']=nil
  states.farm.enter(m)
  assert(m.data.farm_area==37,'she is taken to the level of the boss')
  me.area=37
  game.quest=function(id) return {completed=id==1} end
  assert(states.farm.tick(m)=='decide','on the level of a boss the choice of area is over')
  assert(states.decide.tick(m)=='andariel','and she is fought')
  data['act1.RouteTest.progress']=nil
  gated_build.follow_pay=false
  lib.choose,game.quest,game.level_info=kept_choose,kept_quest,kept_info
  for name,value in pairs(old) do me[name]=value end
end
do -- chests are opened for their gold, so only while she cannot pay for a full restock
  local old={area=me.area,in_town=me.in_town,gold=me.gold,stash_gold=me.stash_gold}
  local kept_threat,kept_hostiles=fighter.threat,fighter.hostiles
  fighter.threat=function() return nil end
  fighter.hostiles=function() return {} end
  den=false; me.area,me.in_town=8,false
  exploration_stub={tick=function() return 'moving' end}
  local m=machine(); states.clear.enter(m)
  me.gold,me.stash_gold=100,200; container_checks=0
  states.clear.tick(m)
  assert(container_checks==1,'short of the gold for a restock she looks into what is beside her')
  me.gold,me.stash_gold=100,900; container_checks=0
  states.clear.tick(m)
  assert(container_checks==0,'with the gold for a full restock, counting the stash, chests are passed by')
  exploration_stub=nil
  fighter.threat,fighter.hostiles=kept_threat,kept_hostiles
  for name,value in pairs(old) do me[name]=value end
  den=true
end
do -- the players count while levelling follows her gold: one more player for each restock she could pay for
  local old={area=me.area,in_town=me.in_town,level=me.level,life=me.life,gold=me.gold,stash_gold=me.stash_gold}
  local kept_players,kept_set,kept_ready,kept_hostiles,kept_threat=game.players,act.players,act.ready,fighter.hostiles,fighter.threat
  local kept_info=game.level_info
  local count,revision=1,1
  game.players=function() return {supported=true,configured=count,revision=revision} end
  act.players=function(n) count=n; revision=revision+1; return true end
  act.ready=function() return true end
  game.level_info=function(id) return {monster_level=({[4]=3,[6]=7})[id] or 5,name='area'..id} end
  local near={}
  fighter.hostiles=function() return near end
  fighter.threat=function() return nil end
  for name in pairs(data) do if name:find('act1.RouteTest.',1,true) then data[name]=nil end end
  data['act1.RouteTest.tower_prep_done']=true
  gated_build.players_by_gold=true
  den=true; me.area,me.in_town,me.level,me.life=5,false,6,me.max_life
  local m=machine()
  local restock=10*60+4*30+100 -- ten mana potions, four healing, a scroll
  local function with(gold) me.gold,me.stash_gold=0,gold; bot.keep_players(m,me); return count end
  -- The sorceress is kept at one player after the Den, whatever her gold
  -- ("let's make it fixed to players 1"); the count by gold is what a build
  -- without `players` gets, and the rest of this case.
  local kept_fixed=gated_build.players
  assert(kept_fixed==1,'the sorceress plays at one player')
  count=5
  assert(with(restock*40)==1 and with(restock*3)==1,'with a fixed count her gold changes nothing')
  gated_build.players=nil
  near={{id=1}}
  assert(with(restock*3)==1,'the count is not changed in the middle of a fight')
  near={}
  -- (X players once she could pay for (X + 1) / 2 restocks: a monster's life at that count.)
  assert(with(restock*3)==5,'three restocks in gold are five players')
  assert(with(restock-1)==1,'short of one restock she is alone, and opens chests')
  assert(with(restock)==1 and with(restock*1.5)==2,'two players from a restock and a half')
  assert(with(restock*4.4)==7 and with(restock*4.5)==8,'eight from four and a half')
  assert(with(restock*40)==8,'eight at most')
  bot.px_setback(me,'an emergency portal'); bot.keep_players(m,me)
  assert(count==7,'each emergency takes one player off where she is fighting, at once')
  bot.px_setback(me,'a chicken')
  assert(with(restock*40)==6 and with(restock*3)==3,'and the next another, whatever her gold says')
  assert(with(restock-1)==1,'never below one')
  me.area=6
  assert(with(restock*40)==6,'and in any area whose monsters are at least as high')
  me.area=4
  assert(with(restock*40)==8,'among lower monsters the count follows her gold')
  me.area=5; me.level=7
  assert(with(restock*40)==8,'and a level later it does so everywhere again')
  -- Kept on the way and through every state; only a boss is met at one player.
  states.take_waypoint.enter(m); states.portal_heal.enter(m,'farm')
  assert(count==8,'no state puts the count back to one on entering')
  me.area=36; assert(with(restock*40)==1,'the level that leads to Andariel is entered at one player')
  me.area=37; assert(with(restock*40)==1,'and so is hers')
  me.area=5; den=false; assert(with(restock*40)==1,'before the Den she is alone')
  den=true; data['act1.RouteTest.progress']=true
  assert(with(restock*40)==1,'in progression, on the way to the boss, she is at one player everywhere')
  data['act1.RouteTest.progress_fails.'..me.level]=5
  assert(with(restock*40)==1,'and while she makes up a level after chickens on that way as well')
  data['act1.RouteTest.progress_fails.'..me.level]=nil
  data['act1.RouteTest.progress']=nil
  den=true; me.in_town=true; count=3; bot.keep_players(m,me)
  assert(count==3,'in town nothing is changed')
  me.in_town=false
  -- A fixed count, and a build's count while she is poor.
  gated_build.players,gated_build.poor_players,gated_build.den_players=5,1,8
  m.data.poor=true
  assert(with(restock*40)==1,'poor after the Den, the build\'s poor count')
  m.data.poor=nil
  assert(with(restock*40)==5,'paid up again, its count')
  den=false; m.data.poor=true
  assert(with(restock*40)==8,'before the Den its opening count, poor or not')
  den=true; m.data.poor=nil
  gated_build.poor_players,gated_build.den_players=nil,nil
  gated_build.players_by_gold=false
  gated_build.players=kept_fixed
  game.players,act.players,act.ready,fighter.hostiles,fighter.threat,game.level_info=kept_players,kept_set,kept_ready,kept_hostiles,kept_threat,kept_info
  for name,value in pairs(old) do me[name]=value end
end
do -- her points are never reset unasked: a character off the build order is not played on
  local kept_off,kept_town,kept_abort=fighter.off_build,me.in_town,data['act1.abort']
  local kept_state,kept_data=bot.state,bot.data
  local kept_ui=game.ui; game.ui=function() return false end
  fighter.off_build=function() return true,'Charged Bolt' end
  me.in_town=true; bot.state,bot.data='decide',{quests_synced=true}
  local state=states.decide.tick(bot)
  assert(state~='respec' and bot.state=='save_exit' and tostring(data['act1.abort']):find('off the build order',1,true),
    'points off the build order give the run up and say so; Akara\'s reset is not taken, got '..tostring(state)..'/'..tostring(bot.state))
  fighter.off_build,me.in_town,data['act1.abort']=kept_off,kept_town,kept_abort
  bot.state,bot.data,game.ui=kept_state,kept_data,kept_ui
end
do -- a Blood Raven fight that keeps sending her to town is put off until the next level
  local kept_area,kept_level=me.area,me.level
  local m=machine()
  me.area,me.level=17,5
  for _=1,2 do states.raven.enter(m) end
  assert(data['act1.RouteTest.raven_trips.5']==2 and not data['act1.RouteTest.raven_fails.5'],'the first coming and one trip to town are not it')
  states.raven.enter(m)
  local state,why=states.raven.tick(m)
  assert(state=='decide' and data['act1.RouteTest.raven_fails.5']==2,'a second trip to town out of her fight is: she levels on, got '..tostring(state))
  data['act1.RouteTest.raven_trips.5'],data['act1.RouteTest.raven_fails.5']=nil,nil
  me.area,me.level=kept_area,kept_level
end
do -- each campaign activity owns its route; a requested point owns its result
  local movement=package.loaded['lib.move']
  local original_new,old_act,old_map,old_now,old_frame=movement.new,act,map,charon.now,charon.frame
  local old_units,old_state,old_items=game.units,game.state,game.items
  local old_gold_farm,old_hireling=gated_build.gold_farm,gated_build.hireling
  local old_me={}; for key,value in pairs(me) do old_me[key]=value end
  local old_hostiles,old_threat=fighter.hostiles,fighter.threat
  local old_walk=package.loaded['lib.stamina'].walk
  local t,frame,plans,requests,blocked=10000,1,{}, {},nil
  local endpoint_offset,clear=0,true
  movement.new=saved['lib.move'].new
  charon.now=function() return t end; charon.frame=function() return frame end
  package.loaded['lib.stamina'].walk=function() return false end
  fighter.hostiles=function() return {} end; fighter.threat=function() return nil end
  act={ready=function() return true end,move=function(x,y) requests[#requests+1]={x=x,y=y}; return true end}
  local portal,corpse
  game.units=function(kind)
    if kind=='object' and portal then return {portal} end
    if kind=='player' and corpse then return {corpse} end
    return {}
  end
  game.state=function() return false end; game.items=function() return {} end
  map={path=function(x,y)
    plans[#plans+1]={x=x,y=y,area=me.area}
    if x==blocked then return nil,'target is not walkable' end
    return {{x=x-endpoint_offset,y=y}}
  end,line_of_sight=function() return clear end}
  me.x,me.y,me.area,me.mode,me.alive,me.in_town=0,0,37,1,true,false
  me.life,me.max_life,me.mana,me.max_mana=100,100,100,100
  me.stamina,me.max_stamina=20,20
  gated_build.gold_farm,gated_build.hireling=false,nil
  local owners={sync_waypoints='sync_wp_mover',take_waypoint='ride_mover',portal_heal='portal_mover',
    andariel='andariel_mover',corpse='corpse_mover'}
  local m=machine()
  local seen={}
  for state,key in pairs(owners) do
    states[state].enter(m)
    local walk=m.data[key]
    assert(not seen[walk] and walk.status=='idle','each campaign movement activity needs a fresh route owner')
    seen[walk]=true; walk:to(90,0); walk.status='failed'
    states[state].enter(m)
    assert(m.data[key]~=walk and m.data[key].status=='idle','reentering '..state..' must not inherit its old route result')
  end
  for _,old_status in ipairs{'moving','failed'} do
    me.area,me.in_town=37,false
    states.andariel.enter(m); m.data.andariel_mover:to(22546,9546)
    local boss=m.data.andariel_mover; boss.status,boss.reason=old_status,'old boss route'
    states.portal_heal.enter(m,'andariel')
    me.area,me.in_town=1,true
    m.data.visit_done=true; m.data.town_portal={x=40,y=0}
    local before=#plans
    assert(states.portal_heal.tick(m)==nil and #plans==before+1 and plans[#plans].x==40 and plans[#plans].area==1,
      'a portal return must plan its town point before reading a prior '..old_status..' boss result')
    assert(boss.x==22546 and boss.status==old_status and m.data.portal_mover~=boss)
    frame=frame+1; t=t+40; states.portal_heal.tick(m)
    assert(requests[#requests].x==40,'the return must dispatch its own destination')
  end
  portal={id=90,portal=true,owner_name=me.name,x=60,y=0,mode=2}
  local before=#plans
  states.portal_heal.tick(m)
  assert(#plans==before+1 and plans[#plans].x==60,'a visible portal replaces the remembered approach point before its old step')
  portal.x=61; blocked=61
  local status=states.portal_heal.tick(m); before=#plans
  assert(status=='decide' and states.portal_heal.tick(m)=='decide' and #plans==before,
    'failure at the current portal point must not restart the same route forever')

  portal=nil; blocked=nil
  states.corpse.enter(m); m.data.spawn={x=80,y=0}
  states.corpse.tick(m)
  assert(m.data.corpse_mover.x==80)
  corpse={id=555,name=me.name,x=50,y=0}
  before=#plans; states.corpse.tick(m)
  assert(#plans==before+1 and plans[#plans].x==50 and m.data.corpse_mover.x==50,
    'a corpse found during the spawn search must replace that search destination immediately')
  assert(m.data.portal_mover.x==61,'corpse recovery must not replace the portal activity\'s route')
  corpse.x=51; blocked=51
  local corpse_area=data['act1.RouteTest.corpse_area']
  data['act1.RouteTest.corpse_area']=37
  local state,why=states.corpse.tick(m); before=#plans
  assert(state=='save_exit' and why:find('target is not walkable',1,true)
    and states.corpse.tick(m)=='save_exit' and #plans==before and data['act1.RouteTest.corpse_area']==37,
    'an unreachable visible corpse must fail finitely, without retrying or forgetting its location')
  blocked=nil; endpoint_offset=6; corpse.x=60; me.x=0
  states.corpse.enter(m); states.corpse.tick(m)
  me.x=54; frame=frame+1; t=t+40
  state,why=states.corpse.tick(m); before=#plans
  assert(state=='save_exit' and why:find('route ended beyond pickup reach',1,true)
    and states.corpse.tick(m)=='save_exit' and #plans==before and data['act1.RouteTest.corpse_area']==37,
    'arrival at a nearest walkable endpoint outside corpse pickup reach must fail without retrying')

  corpse=nil; portal=nil; me.x,me.area,me.in_town=0,37,false
  states.portal_heal.enter(m,'andariel'); me.area,me.in_town=1,true
  m.data.visit_done=true; m.data.town_portal={x=80,y=0}
  states.portal_heal.tick(m)
  me.x=74; frame=frame+1; t=t+40
  state,why=states.portal_heal.tick(m); before=#plans
  assert(state=='decide' and why:find('route ended before reaching the remembered location',1,true)
    and states.portal_heal.tick(m)=='decide' and #plans==before,
    'a nearest endpoint outside the remembered portal location must finish the approach finitely')

  portal={id=90,portal=true,owner_name=me.name,x=100,y=0,mode=2}
  me.x,me.area,me.in_town=0,37,false
  states.portal_heal.enter(m,'andariel'); me.area,me.in_town=1,true; m.data.visit_done=true
  clear=false; states.portal_heal.tick(m)
  me.x=94; frame=frame+1; t=t+40
  state,why=states.portal_heal.tick(m); before=#plans
  assert(state=='decide' and why:find('route ended before the portal could be used',1,true)
    and states.portal_heal.tick(m)=='decide' and #plans==before and not m.data.portal_back,
    'arrival beside a visible portal without line of sight must fail without clicking or retrying')
  data['act1.RouteTest.corpse_area']=corpse_area
  movement.new,act,map,charon.now,charon.frame=original_new,old_act,old_map,old_now,old_frame
  game.units,game.state,game.items=old_units,old_state,old_items
  gated_build.gold_farm,gated_build.hireling=old_gold_farm,old_hireling
  fighter.hostiles,fighter.threat=old_hostiles,old_threat
  package.loaded['lib.stamina'].walk=old_walk
  for key in pairs(me) do me[key]=nil end; for key,value in pairs(old_me) do me[key]=value end
end

do -- Rogue purchases retain their item and balance proof across the shopping deadline
  local gear=package.loaded['lib.gear']
  local old={items=game.items,ui=game.ui,stat=game.stat,town=town,act=act,now=charon.now,
    figures=gear.hireling_figures,compare=gear.hireling_compare,hireling=gated_build.hireling,offer=gear_offer}
  local old_me={}; for key,value in pairs(me) do old_me[key]=value end
  local t,inventory,buys,closes,shop=10000,{},0,0,true
  local charsi,merc={id=154},{id=900,dead=false}
  local shelf={id=100,code='sbw',class_id=23,name='Short Bow',damage=5,width=2,height=3}
  charon.now=function() return t end
  me.in_town,me.gold,me.stash_gold=true,10000,5000
  game.ui=function(panel) return panel=='npc_shop' and shop end
  game.items=function(owner)
    if not owner then return inventory end
    return owner.id==charsi.id and {shelf} or {}
  end
  town={mercenary=function() return merc end,price=function() return 100 end,
    mercenary_wears=function() return true end,buy=function() buys=buys+1 end,close=function() closes=closes+1; shop=false end}
  act={equip_action=function(item,slot) return item==shelf and slot==4 and 1 or 0 end}
  gear.hireling_figures=function(item) return {damage=item and item.damage or 0} end
  gear.hireling_compare=function(a,b) return a.damage-b.damage,'damage' end
  do
    local m=machine()
    shop=false
    m.elapsed=function() return 0 end
    states.rogue_shop.enter(m)
    m.data.talker={talk=function(_,_,name,retry)
      assert(name=='Charsi' and retry)
      return nil,'no answer'
    end}
    assert(states.rogue_shop.tick(m)=='decide' and m.data.rogue_shopped and buys==0,
      'an unanswered visit ends optional Rogue shopping without claiming a purchase')
  end
  local function fresh()
    inventory={}; shop=true; me.gold,me.stash_gold=10000,5000
    local m=machine(); local started=t
    m.elapsed=function() return t-started end
    states.rogue_shop.enter(m); m.data.talker={talk=function() return charsi end}
    t=t+29960; states.rogue_shop.tick(m)
    assert(m.data.rogue_bought and m.data.rogue_purchase_count==0)
    return m
  end
  local m=fresh(); local purchase=m.data.rogue_bought; local request=purchase.action
  inventory={{id=201,code='cap',class_id=1,location='container',page=0}}
  t=t+80; assert(states.rogue_shop.tick(m)==nil and closes==0 and request.state=='pending')
  inventory[2]={id=202,code='sbw',class_id=999,location='container',page=0}
  t=t+40; assert(states.rogue_shop.tick(m)==nil and m.data.rogue_purchase_count==0,
    'an unrelated new item or wrong class cannot acknowledge the intended purchase')
  inventory[3]={id=203,code='sbw',class_id=23,location='container',page=0}
  t=t+40; states.rogue_shop.tick(m)
  t=t+760; assert(states.rogue_shop.tick(m)==nil and buys==1 and closes==0 and m.data.rogue_purchase_count==0,
    'item receipt across the deadline must retain ownership until combined gold settles')
  inventory[4]={id=204,code='sbw',class_id=23,location='container',page=0}
  me.stash_gold=4900; t=t+40
  assert(states.rogue_shop.tick(m)=='decide' and request.state=='done' and buys==1 and closes==1
    and m.data.rogue_purchase_count==1 and purchase.received==203 and purchase.arrived.id==203,
    'only the proven item and debit count as a completed purchase before the expired visit closes')
  m=fresh(); request=m.data.rogue_bought.action
  inventory={{id=205,code='cap',class_id=1,location='container',page=0}}
  me.gold=9900; t=t+440
  local state,why=states.rogue_shop.tick(m)
  assert(state=='decide' and request.state=='failed' and why:find('no answer',1,true)
    and m.data.rogue_purchase_count==0 and buys==2 and closes==2,'gold or unrelated arrivals cannot prove a purchase')
  m=fresh(); request=m.data.rogue_bought.action
  inventory={{id=206,code='sbw',class_id=23,location='container',page=0}}
  t=t+40; states.rogue_shop.tick(m); t=t+1240
  state,why=states.rogue_shop.tick(m)
  assert(state=='decide' and request.state=='failed' and why:find('execution unfinished',1,true)
    and m.data.rogue_purchase_count==0 and buys==3 and closes==3,'item arrival without debit has a finite explicit failure')
  do -- a purchased cap goes to the player first, then fresh Rogue selection uses the old cap
    shelf.code,shelf.class_id,shelf.name,shelf.damage='cap',306,'Cap',5
    m=fresh(); purchase=m.data.rogue_bought
    local cap={id=153,code='cap',class_id=306,name='New Cap',damage=5,location='container',page=0,width=1,height=1}
    local oldcap={id=3,code='cap',class_id=306,name='Old Cap',damage=2,location='equipped',body_location=1,width=1,height=1}
    inventory={cap,oldcap}; me.gold=9900; t=t+40
    assert(states.rogue_shop.tick(m)=='decide' and purchase.received==153 and m.data.rogue_purchase_count==1)
    gated_build.hireling=8; town.dead_mercenary=function() return nil end
    game.stat=function() return 0 end
    act.equip_action=function(item,slot) return item.code=='cap' and slot==1 and 1 or 0 end
    me.area,me.cursor_item=1,false
    gear_offer={item=cap,slot=1,removes={oldcap},gain='defense'}
    assert(states.decide.tick(m)=='gear' and m.data.gear_change.item.id==153,'the player gets first choice of bought gear')
    local lifted,placed
    act.pick_item=function(item) lifted=item.id end
    act.equip=function() return true end
    act.place_item=function(item,page,x,y) placed={id=item.id,x=x,y=y} end
    m.elapsed=function() return 0 end
    states.gear.enter(m); states.gear.tick(m)
    assert(lifted==153)
    cap.location='cursor'; t=t+40; states.gear.tick(m)
    t=t+40; states.gear.tick(m)
    cap.location,cap.body_location='equipped',1; oldcap.location,oldcap.body_location='cursor',nil
    t=t+40; states.gear.tick(m)
    assert(placed and placed.id==3,'the player change owns and stows the old cap')
    oldcap.location,oldcap.page,oldcap.grid_x,oldcap.grid_y='container',0,placed.x,placed.y
    t=t+40; assert(states.gear.tick(m)=='decide')
    gear_offer=nil
    assert(states.decide.tick(m)=='gear' and m.data.gear_change.item.id==3 and m.data.gear_change.hireling.id==merc.id,
      'fresh Rogue selection uses the old backpack cap, never the purchased cap now worn by the player')
  end
  game.items,game.ui,town,act,charon.now=old.items,old.ui,old.town,old.act,old.now
  game.stat,gated_build.hireling,gear_offer=old.stat,old.hireling,old.offer
  gear.hireling_figures,gear.hireling_compare=old.figures,old.compare
  for key in pairs(me) do me[key]=nil end; for key,value in pairs(old_me) do me[key]=value end
end

do -- hiring and resurrection require ownership plus the delayed money reply
  local old_town,old_now,old_gold,old_stash,old_in_town,old_area,old_ui=town,charon.now,me.gold,me.stash_gold,me.in_town,me.area,game.ui
  local t,merc,fallen,hires,revives,closes,menu=10000,nil,nil,0,0,0,false
  game.ui=function(name) return name=='npc_menu' and menu end
  local kashya={id=150}
  local offer={index=0,name='Rogue',level=8,life=80,cost=300}
  charon.now=function() return t end
  me.gold,me.stash_gold,me.in_town=10000,2000,true
  town={mercenary=function() return merc end,dead_mercenary=function() return fallen end,
    hire_offers=function() return {offer} end,
    hire=function(npc,index) assert(npc==kashya and index==0); hires=hires+1 end,
    resurrect=function(npc) assert(npc==kashya); revives=revives+1 end,
    close=function() closes=closes+1; menu=false end}
  local function fresh(state)
    local m=machine(); states[state].enter(m)
    m.data.talker={talk=function() menu=true; return kashya end}
    return m
  end
  local m=fresh('hire')
  states.hire.tick(m); assert(hires==1,'a hire must be asked once')
  t=t+40; merc={id=71,dead=false}
  assert(states.hire.tick(m)==nil,'ownership alone cannot finish the gold transaction')
  t=t+760
  assert(states.hire.tick(m)==nil and hires==1,'the gold sync cycle must not resend the hire')
  me.stash_gold=1700
  assert(states.hire.tick(m)=='save_exit' and closes==0,'a proven hire resets the unsafe hire list through a new game')
  merc=nil; m=fresh('hire'); states.hire.tick(m); t=t+440
  local state,why=states.hire.tick(m)
  assert(state=='save_exit' and why:find('no answer',1,true) and hires==2 and closes==0,
    'an unanswered hire must fail once and leave through the safe reset')

  fallen={cost=300}; m=fresh('revive'); states.revive.tick(m)
  assert(revives==1)
  fallen=nil; t=t+40
  assert(states.revive.tick(m)==nil,'clearing the dead-hireling marker alone is not a living Rogue')
  merc={id=72,dead=false}; t=t+40
  assert(states.revive.tick(m)==nil,'resurrection must also await its money reply')
  me.gold=me.gold-300; t=t+760
  assert(states.revive.tick(m)=='decide' and revives==1 and closes==1)
  fallen={cost=300}; merc=nil; m=fresh('revive'); states.revive.tick(m)
  t=t+440; state,why=states.revive.tick(m)
  assert(state=='decide' and why:find('no answer',1,true) and revives==2,'an absent resurrection fails without repeat requests')
  m=fresh('revive'); states.revive.tick(m); merc={id=73,dead=false}; fallen=nil
  t=t+40; states.revive.tick(m); t=t+1240
  state,why=states.revive.tick(m)
  assert(state=='decide' and why:find('execution unfinished',1,true) and revives==3,
    'a living Rogue without a money reply must have a bounded settlement failure')

  -- The restock path uses the same proof, rather than treating a four-second wait as success.
  local old_hireling,old_units,old_tick=gated_build.hireling,game.units,service.new
  gated_build.hireling=8; game.units=function() return {} end
  service.new=function() return {talk=function() menu=true; return kashya end,tick=function() return 'done' end} end
  me.area=1; merc=nil; fallen={cost=300}
  m=machine(); states.portal_heal.enter(m); m.data.portal_town_only=true; m.data.den_reward_talked=true
  states.portal_heal.tick(m); assert(revives==4 and not m.data.portal_revived)
  t=t+40; fallen=nil
  assert(states.portal_heal.tick(m)==nil and not m.data.portal_revived,'restocking also requires the living Rogue')
  merc={id=74,dead=false}; me.gold=me.gold-300; t=t+40
  assert(states.portal_heal.tick(m)==nil and m.data.portal_revived and revives==4)
  assert(states.portal_heal.tick(m)=='decide','the resurrection closure settles before portal continuation')
  gated_build.hireling,game.units,service.new=old_hireling,old_units,old_tick
  m.data.visit_done=false; m.data.portal_town_only=true; states.portal_heal.tick(m)
  town,charon.now,me.gold,me.stash_gold,me.in_town,me.area,game.ui=old_town,old_now,old_gold,old_stash,old_in_town,old_area,old_ui
end

do -- save and exit is acknowledged only by normal game-end lifecycle
  local old_act,old_ui,old_ready,old_now=act,game.ui,game.ready,charon.now
  local old_data,old_state,old_tick=bot.data,bot.state,bot.tick
  local t,menu,keys,leaves=10000,true,0,0
  charon.now=function() return t end
  game.ui=function(name) assert(name=='escape_menu'); return menu end
  game.ready=function() return true end
  act={key=function(key) assert(key==27); keys=keys+1 end,
    leave_game=function() leaves=leaves+1; return true end}
  local m=machine(); states.save_exit.enter(m)
  states.save_exit.tick(m)
  assert(keys==1 and leaves==0,'an escape close must be seen before asking to leave')
  menu=false; t=t+40; states.save_exit.tick(m)
  assert(leaves==1 and m.data.exit_request.state=='pending','leave acceptance does not prove game end')
  t=t+40; states.save_exit.tick(m)
  assert(leaves==1,'a pending leave must never be sent twice')
  bot.data,bot.state=m.data,'save_exit'
  -- No game read is safe in the callback: the world has already been torn down.
  local live_game,old_release=game,trip.release_plan
  local retired=false
  trip.release_plan=function(_,phase) assert(phase=='game_teardown'); retired=true end
  game=setmetatable({}, {__index=function() error('game read after teardown') end})
  on_game_end()
  game,trip.release_plan=live_game,old_release
  assert(retired and m.data.exit_request.state=='done','normal lifecycle retires the trip and settles the pending leave')
  game.ui=function() return false end
  m=machine(); states.save_exit.enter(m); states.save_exit.tick(m)
  t=t+440
  local state,why=states.save_exit.tick(m)
  assert(state=='failed' and why:find('no answer',1,true) and leaves==2,'a leave with continued game ticks must fail finitely')
  bot.data,bot.state=m.data,'save_exit'; on_game_end()
  assert(m.data.exit_request.state=='failed','a late lifecycle must not erase a recorded execution failure')
  -- A pending exit is ticked before death handling, equipment or danger early returns.
  bot.tick=function() leaves=leaves+1 end
  tick(); assert(leaves==3)
  for _,case in ipairs{{'hire','hire_request'},{'revive','revive_request'},
    {'rogue_shop','rogue_bought'},{'gear','gear_lift'},{'gear','gear_equip'},{'gear','gear_stow'},
    {'den_reward','reward'},{'sync_waypoints','panel_close'},{'respec','respec_sent'}} do
    bot.state,bot.data=case[1],{[case[2]]={tick=function() return 'done' end}}
    local before=leaves
    tick(); assert(leaves==before+1,'sent '..case[1]..' requests must be reconciled before global early returns')
  end
  act,game.ui,game.ready,charon.now=old_act,old_ui,old_ready,old_now
  bot.data,bot.state,bot.tick=old_data,old_state,old_tick
end

do -- a death is a new game, and her corpse the first thing in it
  local kept_units,kept_interact,kept_now,kept_town,kept_alive=game.units,act.interact,charon.now,me.in_town,me.alive
  local kept_to,kept_tick,kept_x,kept_y=approach.to,approach.tick,me.x,me.y
  local t=charon.now()
  charon.now=function() return t end
  local m=machine()
  me.alive,me.in_town=true,true
  local state,why=states.dead.tick(m)
  assert(state=='save_exit','back on her feet in town she does nothing there: the game is left at once, got '..tostring(state))
  local kept_ui=game.ui; game.ui=function() return false end
  states.save_exit.enter(m,'dead')
  game.ui=kept_ui
  assert(data['act1.RouteTest.corpse_exits']==1,'that game is the one that brings her corpse to town')
  -- The next game: the corpse before the quest record, the shop and everything else.
  data['act1.RouteTest.corpse_area']=37
  m=machine(); m.data.quests_synced,m.data.town_done=nil,nil
  assert(states.decide.tick(m)=='corpse','her corpse comes before anything else in the new game')
  -- It lies where she came in. From elsewhere in town she goes back there to look.
  local walked
  local kept_status=approach.status; approach.status=nil
  approach.to=function(_,x,y) walked={x=x,y=y}; approach.status='moving' end
  approach.tick=function() return 'moving' end
  local corpse
  game.units=function(kind) return kind=='player' and corpse and {corpse} or {} end
  states.corpse.enter(m)
  m.data.spawn={x=me.x+40,y=me.y}
  assert(states.corpse.tick(m)==nil and walked and walked.x==me.x+40,'out of sight of where she came in, she walks back there')
  me.x=me.x+40
  assert(states.corpse.tick(m)==nil,'and looks for a moment')
  t=t+2500
  state,why=states.corpse.tick(m)
  assert(state=='save_exit','not there, another game brings it, got '..tostring(state))
  data['act1.RouteTest.corpse_exits']=3; m.data.corpse_looked=nil
  t=t+2500; states.corpse.tick(m); t=t+2500
  assert(states.corpse.tick(m)~='save_exit','but not for ever: after three games she goes to where she died')
  -- There: she takes it, and only then does anything else.
  local taken=0
  act.interact=function(unit) taken=taken+1; assert(unit.id==555) end
  corpse={id=555,name=me.name,x=me.x+1,y=me.y}
  data['act1.RouteTest.corpse_exits']=1
  t=t+2500
  assert(states.corpse.tick(m)==nil and taken==1,'beside it she picks it up')
  corpse=nil
  state,why=states.corpse.tick(m)
  assert(state=='decide' and why=='corpse recovered' and data['act1.RouteTest.corpse_area']==nil
    and data['act1.RouteTest.corpse_exits']==nil,'and with it gone from the ground she has it')
  corpse={id=555,name=me.name,x=me.x+1,y=me.y}
  data['act1.RouteTest.corpse_area']=me.area
  states.corpse.enter(m); states.corpse.tick(m); t=t+440
  state,why=states.corpse.tick(m)
  assert(state=='save_exit' and why:find('no answer',1,true) and taken==2 and data['act1.RouteTest.corpse_area']==me.area,
    'an unanswered pickup must fail without losing the saved corpse location')
  states.corpse.tick(m); assert(taken==2,'a failed pickup must not be sent again')
  states.corpse.enter(m); states.corpse.tick(m)
  local old_area=me.area; me.area=old_area+1; corpse=nil; t=t+40
  state,why=states.corpse.tick(m)
  assert(state=='save_exit' and why:find('left the corpse area',1,true) and data['act1.RouteTest.corpse_area']==old_area,
    'disappearing from sight in another level is not proof of corpse recovery')
  me.area=old_area; data['act1.RouteTest.corpse_area']=nil
  corpse={id=555,name=me.name,x=me.x+1,y=me.y}
  states.corpse.enter(m); states.corpse.tick(m)
  local interrupted=m.data.corpse_request
  states.corpse.exit(m,'dead')
  assert(not m.data.corpse_request and interrupted.state=='failed' and interrupted.why:find('interrupted by dead',1,true),
    'emergency interruption must record the outstanding pickup failure')
  do -- Exercise the real pickup from public tick, with send-sensitive competitors.
    local old={data=bot.data,state=bot.state,tick=bot.tick,go=bot.go,dodge=fighter.dodge,
      buff=fighter.buff,hostiles=fighter.hostiles,ready=game.ready,life=me.life,can_act=me.can_act}
    local polls,near=0,0
    game.ready=function() return true end
    fighter.dodge=function() error('dodge during pending pickup') end
    fighter.buff=function() error('buff during pending pickup') end
    fighter.hostiles=function() return near==0 and {} or {{}} end
    bot.go=function(self,to)
      assert(self.state=='corpse')
      states.corpse.exit(self,to)
      self.state=to
    end
    bot.tick=function(self)
      if self.state~='corpse' then return end
      local to=states.corpse.tick(self)
      if to then self:go(to) end
    end
    local function pickup()
      t=t+2500
      me.alive,me.can_act,me.life,me.in_town=true,true,me.max_life,false
      corpse={id=555,name=me.name,x=me.x+1,y=me.y}
      data['act1.RouteTest.corpse_area']=me.area
      bot.state,bot.data='corpse',{}
      states.corpse.enter(bot)
      local sends=taken
      states.corpse.tick(bot)
      local receipt=assert(bot.data.corpse_request)
      assert(receipt.state=='pending' and taken==sends+1)
      local poll=receipt.tick
      polls=0
      receipt.tick=function(self) polls=polls+1; return poll(self) end
      return receipt
    end
    local function owned_tick(expected_polls)
      local sends,grabs=taken,quick_grabs
      t=t+40; tick()
      assert(polls==expected_polls and taken==sends and quick_grabs==grabs)
    end
    local receipt=pickup()
    owned_tick(1); assert(receipt.state=='pending')
    corpse=nil; owned_tick(2)
    assert(receipt.state=='done' and bot.state=='decide' and not bot.data.corpse_request)
    for _,kind in ipairs{'dead','save_exit'} do
      receipt=pickup()
      if kind=='dead' then me.alive=false else near,me.life=1,me.max_life*.1 end
      owned_tick(0)
      assert(receipt.state=='failed' and receipt.why=='broken: interrupted by '..kind
        and bot.state==kind and not bot.data.corpse_request)
    end
    data['act1.RouteTest.corpse_area']=nil
    bot.data,bot.state,bot.tick,bot.go=old.data,old.state,old.tick,old.go
    fighter.dodge,fighter.buff,fighter.hostiles,game.ready=old.dodge,old.buff,old.hostiles,old.ready
    me.life,me.can_act=old.life,old.can_act
  end
  game.units,act.interact,charon.now,me.in_town,me.alive=kept_units,kept_interact,kept_now,kept_town,kept_alive
  approach.to,approach.tick,me.x,me.y=kept_to,kept_tick,kept_x,kept_y
  approach.status=kept_status
end
do -- buffs consume an exclusive tick only after dodging and emergency decisions
  local old={buff=fighter.buff,dodge=fighter.dodge,hostiles=fighter.hostiles,threat=fighter.threat,
    ready=game.ready,act=act,tick=bot.tick,state=bot.state,data=bot.data,swap=bot.swap_gear,target=fighter.target_id}
  local old_me={}; for key,value in pairs(me) do old_me[key]=value end
  local buffs,routes,exits,dodging,danger,offer=0,0,0,false,false,true
  states.corpse.enter(machine()) -- no explorer owns movement in this scheduling case
  bot.swap_gear=function() return false end
  game.ready=function() return true end
  act={move=function() routes=routes+1; return true end}
  fighter.target_id=nil
  fighter.threat=function() return nil end
  fighter.hostiles=function() return danger and {{id=2,name='Fallen'},{id=3,name='Fallen'}} or {} end
  fighter.dodge=function() return dodging end
  fighter.buff=function() buffs=buffs+1; return offer end
  bot.tick=function(self) if self:is('save_exit') then exits=exits+1 else act.move(10,0) end end
  bot.state,bot.data='travel',{}
  me.area,me.in_town,me.alive,me.can_act,me.x,me.y=2,false,true,true,1234,5678
  me.life,me.max_life,me.mana,me.max_mana=100,100,100,100
  me.experience=(me.experience or 0)+1
  tick()
  assert(buffs==1 and routes==0,'an offered buff must consume the tick before route dispatch')
  offer=false; tick()
  assert(buffs==2 and routes==1,'without a buff the campaign route still advances')
  offer,dodging=true,true; tick()
  assert(buffs==2 and routes==1,'a dodge must own the tick before a buff is offered')
  dodging,danger=false,true; me.life=20
  tick()
  assert(bot.state=='save_exit' and exits==1 and buffs==2 and routes==1,
    'an emergency exit must take precedence over both buff and route')
  fighter.buff,fighter.dodge,fighter.hostiles,fighter.threat=old.buff,old.dodge,old.hostiles,old.threat
  game.ready,act,bot.tick,bot.state,bot.data,bot.swap_gear=old.ready,old.act,old.tick,old.state,old.data,old.swap
  fighter.target_id=old.target
  for key in pairs(me) do me[key]=nil end; for key,value in pairs(old_me) do me[key]=value end
end

do -- measurement precedes every early owner, including combat/gear and a chicken exit
  local leveling=require 'lib.leveling'
  local old={observe=leveling.observe,ready=game.ready,quest=game.quest,players=game.players,
    me=game.me,now=charon.now,frame=charon.frame,state=bot.state,data=bot.data,tick=bot.tick,
    swap=bot.swap_gear,note=bot.note_room,neural=fighter.neural,known=fighter.known_skills}
  local old_me={}; for key,value in pairs(me) do old_me[key]=value end
  local t,frame,queries,owners=1000000,1,0,0
  local samples={}
  leveling.end_game()
  leveling.observe=function(player,active,context)
    samples[#samples+1]={active=active,context=context}
    return old.observe(player,active,context)
  end
  charon.now=function() return t end; charon.frame=function() return frame end
  game.ready=function() return true end; game.quest=function() return {} end
  game.players=function() return {configured=3} end
  fighter.neural={cast_power=function() return 9 end}
  fighter.known_skills=function() queries=queries+1; return {} end
  bot.note_room=function() end
  bot.swap_gear=function() owners=owners+1; return true end
  bot.tick=function() owners=owners+1 end
  bot.state,bot.data='farm',{farm_area=2}
  me.id,me.level,me.area,me.alive,me.in_town,me.experience=43,6,2,true,false,100
  tick(); t=t+40; frame=frame+1; me.experience=107; tick()
  assert(samples[1].active and samples[2].active and owners==2 and queries==2,
    'early owners cannot hide the first active combat interval; power is exact while active')
  bot.state='save_exit'; t=t+40; frame=frame+1; me.experience=110; tick()
  assert(samples[3].active==false and owners==3 and queries==2,
    'save-exit still closes measurement before its early return, without a power scan')
  local key=samples[1].context..'.2.6.'
  assert(data[key..'experience']==10 and math.abs(data[key..'seconds']-0.08)<0.000001,
    'exit XP/time is credited once to the previous level/context')
  t=t+40; frame=frame+1; me.experience=999; tick()
  game.me=function() error('teardown queried game') end
  charon.now=function() error('teardown queried clock') end
  on_game_end(); on_game_end()
  assert(data[key..'experience']==10,'end-game flush is query-free and idempotent')
  leveling.observe=old.observe
  game.ready,game.quest,game.players,game.me=old.ready,old.quest,old.players,old.me
  charon.now,charon.frame=old.now,old.frame
  bot.state,bot.data,bot.tick,bot.swap_gear,bot.note_room=old.state,old.data,old.tick,old.swap,old.note
  fighter.neural,fighter.known_skills=old.neural,old.known
  for key in pairs(me) do me[key]=nil end; for key,value in pairs(old_me) do me[key]=value end
end

do -- Farm attempts witness the farm state even while walking to the chosen area.
  local key='bench.farm_attempt_trace'
  local stock=require 'lib.supplies'
  local old={me=me,game=game,now=charon.now,frame=charon.frame,print=print,flag=data[key],
    state=bot.state,data=bot.data,tick=bot.tick,observe=bot.observe_leveling}
  local frame,t,game_id,configured=89001,1000,23,3
  local reads={motion=0,players=0,inventory=0}
  local rows,items={},{}
  local native_area,control,left
  me={id=43,act=0,alive=true,area=2,difficulty=0,level=7,experience=110,
    life=72.5,max_life=80,mana=30,max_mana=40,gold=12,stash_gold=34}
  game={ready=function() return not left end,me=function() return me end,
    motion=function()
      reads.motion=reads.motion+1
      if left then return end
      return {game_id=game_id,frame=frame+900,player_id=me.id,area=native_area or me.area}
    end,
    players=function() reads.players=reads.players+1; return {configured=configured} end,
    inventory_slots=function() reads.inventory=reads.inventory+1; return items end}
  charon.now=function() return t end; charon.frame=function() return frame end
  print=function(line) if line:find('act1: farm_attempt_',1,true)==1 then rows[#rows+1]=line end end
  bot.observe_leveling=function() end
  bot.tick=function() if control then control() end end
  local function farm(area)
    bot.state,bot.data='farm',{farm_area=area,panel_close=true}
  end
  local function step()
    frame,t=frame+1,t+40
    tick(frame,t)
  end
  local function has(index,...)
    local line=assert(rows[index],'missing farm receipt '..index)
    for _,part in ipairs{...} do assert(line:find(part,1,true),line..' missing '..part) end
  end
  local function exit(to)
    states.farm.exit(bot,to)
    bot.state=to
  end
  farm(6)
  data[key]='true'; step()
  assert(#rows==0 and reads.motion==0 and reads.players==0 and reads.inventory==0)
  data[key]=true
  control=function()
    assert(reads.inventory==1,'the origin captures inventory at its own boundary')
    me.life,me.experience,configured=60,130,8
    items={{code='hp1',location='belt'},{code='mp2',location='container',page=0},
      {code='rvs',location='belt'},{code='hp1',location='cursor'}}
    assert(stock.carried().hp==1)
  end
  step(); control=nil
  has(1,'farm_attempt_start','attempt=1','farm_area=6','start_area=2','start_game_id=23','start_player_id=43',
    'start_frame=89903','start_ms=1080','start_difficulty=0','start_level=7','start_xp=110','start_life=72.5',
    'start_max_life=80','start_mana=30','start_max_mana=40','start_gold=12','start_stash_gold=34',
    'start_configured_players=3','start_hp=0','start_mp=0','start_rv=0')
  assert(reads.inventory==2,'the origin read leaves the controller cache untouched')
  me.area=6; step()
  assert(#rows==1 and reads.motion==1 and reads.players==1 and reads.inventory==2)
  bot.data.farm_area=7; step()
  has(2,'farm_attempt_end','attempt=1','farm_area=6','boundary=target_changed','successor=none','status=observed',
    'start_xp=110','start_configured_players=3','end_xp=130','end_area=6','end_configured_players=8')
  has(3,'farm_attempt_start','attempt=2','farm_area=7','start_xp=130','start_area=6')
  me.area,me.level,me.experience,configured=7,8,200,nil
  control=function() exit('save_exit'); left=true end
  step(); control=nil
  has(4,'farm_attempt_end','attempt=2','boundary=state_exit','successor=save_exit','status=observed',
    'end_area=7','end_level=8','end_xp=200','end_configured_players=unavailable',
    'end_hp=1','end_mp=1','end_rv=1')
  left=nil
  farm(6); native_area=5; step()
  has(5,'origin_status=unavailable','origin_reason=native_context_unavailable','start_game_id=unavailable')
  native_area=nil
  control=function() exit('save_exit') end
  step(); control=nil
  has(6,'successor=save_exit','status=censored','reason=origin_unavailable')
  farm(6); step()
  game_id=24
  control=function() exit('save_exit') end
  step(); control=nil
  has(8,'successor=save_exit','status=censored','reason=identity_changed','end_xp=unavailable')
  farm(6); step()
  game=setmetatable({}, {__index=function() error('farm teardown queried game') end})
  charon.now=function() error('farm teardown queried clock') end
  on_game_end(); on_game_end()
  has(10,'boundary=game_teardown','successor=none','status=censored','reason=world_teardown',
    'start_game_id=24','start_xp=200','end_frame=unavailable','end_xp=unavailable')
  assert(#rows==10,'a terminal farm receipt is emitted once')
  me,game,charon.now,charon.frame,print,data[key]=old.me,old.game,old.now,old.frame,old.print,old.flag
  bot.state,bot.data,bot.tick,bot.observe_leveling=old.state,old.data,old.tick,old.observe
end

do -- the staff for her attack: after the restock, before the tome and the Rogue
  local kept_items,kept_price,kept_gold,kept_stash,kept_now=game.items,town.price,me.gold,me.stash_gold,charon.now
  local t=charon.now()
  charon.now=function() return t end
  local function later() t=t+3000 end -- (what she wields is looked at again every two seconds)
  local worn={id=901,location='equipped',adds=0}
  local shelf={{id=911,name='Short Staff',adds=1,gold=900},{id=912,name='Short Staff',adds=2,gold=3400},
    {id=913,name='Long Staff',adds=3,gold=5600},{id=914,name='Cap',adds=0,gold=50}}
  local pack={}
  game.items=function(npc)
    if npc then return shelf end
    local all={worn}
    for _,item in ipairs(pack) do all[#all+1]=item end
    return all
  end
  town.price=function(item) return item.gold end
  local restock=10*60+4*30+100 -- ten mana potions, four of healing and a scroll
  me.gold,me.stash_gold=0,restock+3399; later()
  assert(service.upgrade(me,148)==nil,'a staff she cannot pay for out of the gold above a restock is not bought')
  assert(service.liquid(me)<0,'and until she wields one, what it costs is kept back from the tome and the Rogue')
  me.stash_gold=restock+3400
  local pick=service.upgrade(me,148)
  assert(pick and pick.item.id==912 and pick.price==3400 and pick.adds==2,
    'with the gold for it above a restock, the one that adds two levels is; one that adds a single level never')
  me.stash_gold=restock+6000
  assert(service.upgrade(me,148).item.id==913,'and the one that adds more, when she can pay for that')
  pack={{id=920,location='container',page=0,adds=2}}
  assert(service.upgrade(me,148)==nil,'nothing is bought while one that would do is in her pack, on its way to her hand')
  pack={}; worn.adds=2; later()
  assert(service.liquid(me)==6000,'once she wields one, the gold above a restock is the tome\'s and the Rogue\'s again')
  assert(service.upgrade(me,148).item.id==913,'and a better one is still bought when the shelf has it')
  game.items,town.price,me.gold,me.stash_gold,charon.now=kept_items,kept_price,kept_gold,kept_stash,kept_now
end
do
  local old_control,old_neural,old_state=bot.control_tick,fighter.neural,bot.state
  local old_wall,old_frame,old_ready,old_unit=charon.wall,charon.frame,game.ready,game.unit
  local old_release,old_target,old_fight_frame=trip.release_plan,fighter.target_id,fighter.fight_frame
  local frame,wall,cost,controls_fight=1,0,1,true
  local released,advanced,cancelled=0,0,0
  local target={id=71}
  charon.frame=function() return frame end
  charon.wall=function() return wall end
  game.ready=function() return true end
  game.unit=function(kind,id) assert(kind=='monster' and id==target.id); return target end
  trip.release_plan=function() released=released+1 end
  bot.control_tick=function()
    if controls_fight then fighter.fight_frame=frame end
    wall=wall+cost
  end
  fighter.neural={deferred_detours=true,detour_request={id=target.id},
    advance_detour=function(_,player,unit,deadline)
      assert(player==me and unit==target and released==advanced+1 and deadline-wall==7)
      advanced=advanced+1
    end,
    cancel_detour=function(self) cancelled=cancelled+1; self.detour_request=nil end}
  fighter.target_id,bot.state=target.id,'farm'
  tick()
  assert(advanced==1 and released==1,'the fight owns the route search after immediate control')
  frame=frame+1; cost=8; tick()
  assert(advanced==1 and released==1,'a busy control tick leaves the planner parked')
  frame=frame+1; controls_fight=false; tick()
  assert(cancelled==1 and not fighter.neural.detour_request,'a noncombat tick relinquishes the detour')
  frame=frame+1; controls_fight=true; cost=1; bot.state='portal_heal'
  fighter.neural.detour_request={id=target.id}; tick()
  assert(cancelled==2 and released==1 and advanced==1,'portal recovery preempts the detour')

  local checked, retired = 0, 0
  fighter.neural.deferred_escape=true
  fighter.neural.escape_request={area=me.area,frame=frame}
  fighter.neural.advance_escape=function(_,player,deadline)
    assert(player==me and deadline-wall==7); checked=checked+1
  end
  fighter.neural.cancel_escape=function(self)
    retired=retired+1; self.escape_request=nil
  end
  local old_alive,old_town=me.alive,me.in_town
  me.alive,me.in_town,bot.state=true,false,'farm'
  tick()
  assert(checked==1,'the local controller can admit a broad planning job after immediate work')
  frame=frame+1; tick()
  assert(checked==1,'a previously requested scene cannot launch a new search')
  fighter.neural.escape_job=true; cost=8; tick()
  assert(checked==1,'a pending tactical job respects shared headroom')
  cost=1; tick()
  assert(checked==2,'an admitted job can advance on a later frame')
  bot.state='portal_heal'; tick()
  assert(checked==2 and retired==1,'portal recovery retires the tactical job')

  local order={}
  bot.state='farm'
  bot.control_tick=function()
    order[#order+1]='control'
    fighter.neural.pending_forecast={}
    fighter.neural.escape_request={area=me.area,frame=frame}
  end
  fighter.neural.advance_escape=function() order[#order+1]='route' end
  fighter.neural.resolve_forecast=function(self)
    assert(self.pending_forecast)
    self.pending_forecast=nil
    order[#order+1]='forecast'
  end
  tick()
  assert(table.concat(order,',')=='control,route,forecast','shadow solve yields to dispatch and route work')
  order={}; bot.state='portal_heal'; tick()
  assert(table.concat(order,',')=='control' and not fighter.neural.pending_forecast,
    'emergency recovery drops optional forecast work')

  local admission_lines,old_print={},print
  local execute,budget=true,false
  print=function(line)
    assert(order[1]=='control','admission publication must follow immediate control')
    if line:find('forecast: admission ',1,true)==1 then admission_lines[#admission_lines+1]=line end
  end
  bot.control_tick=function()
    order[#order+1]='control'
    fighter.neural.forecast_admission={attempt=1,context={game_id=1,frame=frame,id=me.id},
      scan='complete',rows={{89,38,4,'admitted'}}}
    if execute then fighter.neural.pending_forecast={} end
  end
  fighter.neural.resolve_forecast=function(self)
    self.pending_forecast=nil
    order[#order+1]='forecast'
    return {supported=not budget,reason=budget and 'budget' or nil}
  end
  order={}; bot.state='farm'; tick()
  assert(table.concat(order,',')=='control,forecast' and admission_lines[1]:find('outcome=resolved',1,true))
  order={}; bot.state='portal_heal'; tick()
  assert(table.concat(order,',')=='control' and admission_lines[2]:find('outcome=discarded reason=campaign_preempted',1,true))
  order={}; execute=false; bot.state='farm'; tick()
  assert(table.concat(order,',')=='control' and admission_lines[3]:find('outcome=discarded reason=decision_not_executed',1,true))
  order={}; execute,budget=true,true; tick()
  assert(table.concat(order,',')=='control,forecast' and admission_lines[4]:find('outcome=resolve_failed reason=budget',1,true))
  assert(not fighter.neural.forecast_admission and #admission_lines==4,'each actual prepare is logged and retired once')
  print=old_print

  fighter.neural={}
  bot.control_tick=function(current,ms)
    assert(current==frame and ms==frame*40)
    local expected=charon.wall and wall+8 or nil
    assert(trip.mover.route_deadline==expected and bot.travel_deadline==expected
      and (not expected or fighter.neural.forecast_deadline==expected),
      'trip and point-route owners receive the same deadline before control')
    return 'control result'
  end
  assert(tick(frame,frame*40)=='control result' and not trip.mover.route_deadline and not bot.travel_deadline)
  charon.wall=nil
  assert(tick(frame,frame*40)=='control result' and not trip.mover.route_deadline,'an older clockless host stays on the old route step')
  me.alive,me.in_town=old_alive,old_town
  bot.control_tick,fighter.neural,bot.state=old_control,old_neural,old_state
  charon.wall,charon.frame,game.ready,game.unit=old_wall,old_frame,old_ready,old_unit
  trip.release_plan,fighter.target_id,fighter.fight_frame=old_release,old_target,old_fight_frame
end
do -- Only a timed tick admits a point-route owner, and state exit frees its slot.
  local movement = package.loaded['lib.move']
  local old_new, old_begin, old_presets = movement.new, map.begin_path, map.presets
  map.presets=function() return {} end
  local stopped = 0
  movement.new = function(options)
    return {async_routes=options and options.async_routes,stop=function() stopped=stopped+1 end}
  end
  for _,entry in ipairs{{'den_marker','marker_mover'}, {'activate_waypoint','wp_mover'}} do
    local state,key = states[entry[1]],entry[2]
    local m=machine()
    map.begin_path=function() error('enter must not begin the path') end
    state.enter(m)
    assert(not m.data[key].async_routes)
    state.exit(m,'decide')
    m.travel_deadline=8
    map.begin_path=nil
    state.enter(m)
    assert(not m.data[key].async_routes)
    state.exit(m,'decide')
    map.begin_path=function() error('enter must not begin the path') end
    state.enter(m)
    assert(m.data[key].async_routes)
    state.exit(m,'save_exit')
  end
  assert(stopped==2,'both async approach owners release their slot on exit')
  movement.new,map.begin_path,map.presets=old_new,old_begin,old_presets
end
gated_build.enter_gap, gated_build.tower_prep, gated_build.gold_farm = saved_enter_gap, saved_tower_prep, saved_gold_farm
gated_build.follow_pay = saved_follow_pay
gated_build.blood_raven, gated_build.hireling = saved_raven, saved_hireling
gated_build.players_by_gold = saved_by_gold
act.ready = saved_act_ready
for name,module in pairs(saved) do package.loaded[name]=module end
print('campaign routing regressions passed')
