-- Plays one character across many games: creates it once, then re-enters it
-- every time the menus come back (after save and exit or a death).
--
--   Game.exe -oogscript scripts\oog\campaign.lua -gamescript scripts\game\act1.lua
--
-- Leaving and re-entering is a speedrun tool: it returns the character to town
-- instantly, keeps waypoints and quest progress, and refills the area with
-- monsters. Class: store 'create.class' or CLASS below. To continue an existing
-- character instead, set store 'character' to its name before the first tick.

local menus = require 'lib.menus'

local CLASS = 'sorceress'
local MAX_GAMES = 50 -- stop rather than loop forever if something keeps failing
local MENU_TIMEOUT_MS = 30000 -- allows launcher animations, popups and the initial load
local MENU_POLL_MS = 400 -- give each menu request time to settle before reading again

math.randomseed(os.time() + math.floor(charon.now()))

local machine, games = nil, 0
local autonomous = store.get('pilot.autonomous') == true
local game_id, menu_since, next_menu_tick = store.get('campaign.game_id'), nil, 0

local function stop(reason, detail)
  if autonomous then
    print('campaign: ' .. reason .. (detail and ' (' .. detail .. ')' or ''))
    store.set('campaign.detail', detail)
    store.set('campaign.result', reason)
  else
    print('campaign: ' .. detail)
  end
  store.set('campaign.stop_reason', reason)
  store.set('campaign.stop', true)
end

function tick()
  if store.get('campaign.stop') then return end
  if autonomous then
    local result = store.get('campaign.result')
    if result then return stop(result, store.get('campaign.detail')) end
    local observed = store.get('campaign.game_id')
    if type(observed) == 'number' and observed > 0 and observed ~= game_id then
      game_id, machine, menu_since = observed, nil, nil
    end
    local now = charon.now()
    menu_since = menu_since or now
    if now - menu_since >= MENU_TIMEOUT_MS then
      local screen = oog.screen()
      local name = store.get('character')
      if screen == 'character_select' and name and not menus.find(oog.controls(), function(c)
        return c.role == 'character_slot' and c.character_name == name
      end) then
        return stop('menu_character_unavailable', name .. ' is not on the character selection screen')
      end
      return stop('menu_timeout', 'waiting at ' .. screen .. (name and ' for ' .. name or ''))
    end
    if now < next_menu_tick then return end
    next_menu_tick = now + MENU_POLL_MS
  end
  if not machine or machine:is('returned') then
    games = games + 1
    if games > MAX_GAMES then
      return stop('game_limit', 'giving up after ' .. MAX_GAMES .. ' games')
    end
    local name = store.get('character')
    machine = name and menus.enterer(name, autonomous) or menus.creator(store.get('create.class') or CLASS, autonomous)
  end
  machine:tick()
end
