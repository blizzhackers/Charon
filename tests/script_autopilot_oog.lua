-- Drive the real menu scripts against launcher snapshots, without a game process.
package.path = 'scripts/?.lua;' .. package.path

local function launcher(data, entry)
  local UI = { screen = 'main_menu', now = 0, requests = {}, data = data or {}, generation = 0 }
  charon = { now = function() return UI.now end }
  store = {
    get = function(key) return UI.data[key] end,
    set = function(key, value) UI.data[key] = value end,
  }
  local function control(role, fields)
    local c = { role = role, id = role, generation = UI.generation, active = true, enabled = true }
    for key, value in pairs(fields or {}) do c[key] = value end
    return c
  end
  function UI:request(c, value)
    assert(c.generation == self.generation, 'action used an old snapshot')
    assert(self.last_request ~= self.now, 'two actions in one menu tick')
    self.last_request = self.now
    self.requests[#self.requests + 1] = value or c.role
  end
  oog = {
    screen = function() return UI.screen end,
    characters = function()
      assert(UI.screen == 'character_select', 'saved names must be read on the selection screen')
      return UI.characters or {}
    end,
    controls = function()
      UI.generation = UI.generation + 1
      if UI.screen == 'main_menu' then return { control('single_player') } end
      if UI.screen == 'character_select' then
        return { control('create_new'), control('character_slot', { character_name = UI.saved, character_index = 1 }), control('select_ok') }
      end
      if UI.screen == 'create_class' then return { control('class', { class = 'sorceress' }) } end
      if UI.screen == 'create_name' then return { control('name', { text = UI.text }), control('create_ok') } end
      if UI.screen == 'difficulty' then return { control('normal') } end
      return {}
    end,
    create_state = function()
      return { selected_class = UI.class, class_id = UI.class, selected_character = UI.selected }
    end,
    set_text = function(c, text) UI:request(c, 'set_text'); UI.text = text; return true end,
    click = function(c)
      if c.role == 'character_slot' then
        UI:request(c, 'select ' .. c.character_name)
        if UI.reject_slot then return false end
        if not UI.wrong_slot then UI.selected = 1 end
        return true
      end
      UI:request(c)
      if c.role == 'select_ok' then assert(UI.selected == 1, 'OK confirmed the wrong character') end
      if c.role == 'class' then UI.class = 1 end
      if c.role == 'create_ok' then UI.saved = UI.text end
      UI.screen = assert(({ single_player = 'character_select', create_new = 'create_class', class = 'create_name',
        create_ok = 'difficulty', select_ok = 'difficulty', normal = 'transition' })[c.role])
      return true
    end,
  }
  package.loaded['oog.campaign'] = nil
  package.loaded['oog.autopilot'] = nil
  dofile('scripts/oog/' .. (entry or 'autopilot') .. '.lua')
  function UI:step(ms)
    self.now = self.now + ms
    tick()
  end
  function UI:into_transition()
    for _ = 1, 120 do
      self:step(40)
      if self.screen == 'transition' then return end
    end
    error('menu did not enter the game')
  end
  return UI
end

local fresh = launcher()
assert(fresh.data['pilot.autonomous'] == true and fresh.data['act1.build'] == 'level12+andyfinish')
fresh:into_transition()
assert(table.concat(fresh.requests, ',') == 'single_player,create_new,class,set_text,create_ok,normal')
assert(fresh.saved and fresh.data.character == fresh.saved)
assert(fresh.data['campaign.created'] == fresh.saved)

-- A game can last longer than the launcher's watchdog. Its receipt re-arms the menu window.
fresh.data['campaign.game_id'], fresh.screen = 1, 'character_select'
fresh:step(60000)
fresh.selected = 2 -- another selection is observed before OK, so the named slot must be selected again
fresh:into_transition()
assert(table.concat(fresh.requests, ',', 7) == 'select ' .. fresh.saved .. ',select ' .. fresh.saved .. ',select_ok,normal')
assert(fresh.data['campaign.created'] == fresh.saved, 'the fresh campaign survives a reset')

for _, result in ipairs({ 'done', 'failed', 'abort', 'out_of_scope' }) do
  local terminal = launcher { character = 'Keep', ['act1.build'] = 'level12', ['campaign.result'] = result }
  terminal:step(40)
  terminal:step(40000)
  assert(terminal.data['act1.build'] == 'level12' and terminal.data.character == 'Keep')
  assert(terminal.data['campaign.stop'] and terminal.data['campaign.stop_reason'] == result and #terminal.requests == 0)
end

local missing = launcher { character = 'Missing' }
missing.saved = 'Other'
missing:step(40)
missing:step(29999)
assert(not missing.data['campaign.stop'])
missing:step(1)
assert(missing.data['campaign.result'] == 'menu_character_unavailable' and #missing.requests == 1)

local blocked = launcher { character = 'Keep' }
blocked.saved, blocked.reject_slot = 'Keep', true
for _ = 1, 751 do blocked:step(40) end
assert(blocked.data['campaign.result'] == 'menu_timeout')
assert(#blocked.requests > 1 and #blocked.requests <= 75)
for _, request in ipairs(blocked.requests) do assert(request ~= 'select_ok' and request ~= 'create_new') end

local unloaded = launcher { character = 'Keep' }
unloaded.saved = 'Keep'
unloaded:into_transition()
local requested = #unloaded.requests
unloaded:step(30000)
assert(unloaded.data['campaign.result'] == 'menu_timeout' and #unloaded.requests == requested)

local wrong = launcher { character = 'Keep' }
wrong.saved, wrong.wrong_slot, wrong.selected = 'Keep', true, 0
for _ = 1, 751 do wrong:step(40) end
assert(wrong.data['campaign.result'] == 'menu_timeout')
for _, request in ipairs(wrong.requests) do assert(request ~= 'select_ok', 'acceptance is not selection of the named slot') end

local fast = launcher(nil, 'speedrun')
local build = require('pilot.arms').resolve(require('lib.builds'), 'sorceress', fast.data['act1.build'])
assert(fast.data['pilot.autonomous'] and build.andy_finish and build.flow_combat
  and build.boss_route and build.clear_boss_return and build.hold_boss_retreat and build.progress_level == 8)
assert(build.den_players == 8 and build.den_spawn_players == 7 and build.solo_after_den and build.moor_refill)
assert(build.field_players == 2)
assert(build.pull_across_gate and build.close_missile_exposure and build.time_boss_attacks)
assert(build.opportunistic_marsh and build.opportunistic_jail and build.remember_interrupted_detour)
assert(build.route_stamina == 5 and build.fund_detours and build.check_boss_departure and build.sell_spare_jewelry)
assert(build.fund_den and build.order_by_exposure and build.direct_first_pass)
assert(build.fund_at_waypoint and build.credit_route_kills and build.avoid_repeat_returns)
assert(build.identify_on_demand and build.fund_return)
assert(build.price_boss_return and build.boss_landing_progress and build.credit_landing_kills)
assert(build.price_cast_exposure and not build.boss_unsafe_return)
assert(build.skills[5] == 'Charged Bolt' and build.skills[6] == 'Frost Nova'
  and build.skills[7] == 'Charged Bolt' and build.skills[8] == 'Static Field' and build.skills[9] == 'Charged Bolt')
assert(build.headstart_route and build.solo_monastery_route and build.urgent_portal_while_busy
  and build.keep_moving and build.ground_bolt and build.guard_boss_cast and build.reach_loot
  and build.lean_carry and build.remember_den and build.progress_by_waypoint)
fast:into_transition()
assert(fast.saved and fast.data.character == fast.saved)
local selected = launcher({ ['act1.build'] = 'level12+earlyandy+andyfinish' }, 'speedrun')
assert(selected.data['pilot.autonomous'] and selected.data['act1.build'] == 'level12+earlyandy+andyfinish')
local previous = require('lib.builds').for_class('sorceress', 'level12+earlyandy')
assert(previous.progress_level == 10 and previous.skills[6] == 'Static Field')
assert(not previous.identify_on_demand)

-- The launcher rejects a taken name even if it is off the visible page.
-- Draw again on a later menu tick, before editing or submitting the name.
local names = require 'lib.names'
local draw = names.random_character_name
local collision = launcher()
collision.characters = { { name = 'Graepusox' } }
local draws, drawn_at = 0
names.random_character_name = function()
  assert(drawn_at ~= collision.now, 'retried the random draw in a loop')
  draws, drawn_at = draws + 1, collision.now
  return draws == 1 and 'Graepusox' or draws == 2 and 'graepusox' or 'Livarvik'
end
collision:into_transition()
names.random_character_name = draw
assert(collision.saved == 'Livarvik' and collision.data.character == 'Livarvik')
assert(collision.data['campaign.created'] == 'Livarvik' and not wrong.data['campaign.created'])
assert(table.concat(collision.requests, ',') == 'single_player,create_new,class,set_text,create_ok,normal')

print('script_autopilot_oog: all cases passed')
