-- Standalone Normal Act I speed profile. Pair with game/pilot.lua.
if store.get('act1.build') == nil then
  store.set('act1.build', table.concat({
    'sprint+plainsxp+retryroute+gatepull+lanefire+duel+jailpass+marshpass+wayrecover',
    'roadstock+salvage+supplyreturn+sellspares+fundreturn+fundden+plainsfund+roadorder+roadprogress+readfinds',
    'firstpass+returnrisk+bossreuse+returnprogress+impactstep',
    'andyfinish+flowcombat+bossroute+shortreturn+bossretreat',
    'scrollreserve+leancarry+bosspath+waypointshop+lurehold+headstart',
    'routeheal+transitstock+routeadapt+waypointproof+routebalance',
    'groundbolt+rushline+setbackpx+reachloot+denrush+bosscontactreturn',
    'guardcast+marshp1+stockorder+portalreflex+denrecall+returnpoint',
  }, '+'))
end
require 'oog.autopilot'
