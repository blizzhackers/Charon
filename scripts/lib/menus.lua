-- Out-of-game menu helpers: creating a character and entering an existing one.
--
--   local menus = require 'lib.menus'
--   local creator = menus.creator('sorceress')   -- or 'random'
--   local enterer = menus.enterer('Lortar')
--   function tick() creator:tick() end
--
-- Machines end in state 'returned' when the menus come back after the game.
--
-- Each machine acts at most once per settle period and re-reads the screen
-- every tick, because menus change after every action.

local fsm = require 'lib.fsm'
local names = require 'lib.names'

local menus = {}

local SETTLE_MS = 400
local CLASSES = { 'amazon', 'sorceress', 'necromancer', 'paladin', 'barbarian', 'druid', 'assassin' }

function menus.find(controls, predicate)
  for _, c in ipairs(controls) do
    if predicate(c) then return c end
  end
end

function menus.by_role(controls, role)
  return menus.find(controls, function(c) return c.role == role end)
end

function menus.click(control, what, quiet)
  local ok, why = oog.click(control)
  if not ok and not quiet then print('could not click ' .. what .. ': ' .. tostring(why)) end
  return ok
end

-- Logs the popup's text and presses its first enabled button.
function menus.dismiss_popup(controls, quiet)
  for _, c in ipairs(controls) do
    if not quiet and c.modal and c.text then print('popup: ' .. c.text:gsub('\n', ' ')) end
  end
  local button = menus.find(controls, function(c) return c.modal and c.type == 'button' and c.enabled end)
  return button and menus.click(button, 'popup button', quiet)
end

local function settle()
  return { tick = function(m) if m:elapsed() >= SETTLE_MS then return 'navigate' end end }
end

-- Waits while the game starts and runs; 'returned' once the menus are back.
local function entering(autonomous)
  return {
    enter = function(m) m.data.normal_requested = nil end,
    tick = function(m)
      local screen = oog.screen()
      if screen == 'popup' then return 'navigate', 'popup while entering' end
      if autonomous then
        if screen == 'difficulty' and not m.data.normal_requested and m:elapsed() >= SETTLE_MS then
          local normal = menus.by_role(oog.controls(), 'normal')
          if normal and normal.enabled and normal.active and menus.click(normal, 'Normal', true) then
            m.data.normal_requested = true
          end
        end
        return -- the game driver reports world entry through the shared store
      end
      if screen ~= 'transition' and screen ~= 'none' and m:elapsed() > 5000 then return 'returned', 'back at ' .. screen end
    end,
  }
end

-- Before the main menu has been seen in this session, whatever else is on
-- screen (the trademark screen) goes on at a key: waited out, it was nine
-- seconds of every launch. Afterwards unknown screens are left alone, so a
-- key cannot back out of a menu the script is in the middle of.
local function hurry(m, screen)
  if screen == 'main_menu' then store.set('menus.started', true) end
  if screen ~= 'unknown' or store.get('menus.started') then return end
  local t = charon.now()
  if t - (m.data.hurried or 0) >= 500 then
    m.data.hurried = t
    oog.key(27)
  end
end

-- Creates a single player character of `class` with a random name, publishes
-- the name as store 'character' and enters the game.
function menus.creator(class, autonomous)
  if class == 'random' then class = CLASSES[math.random(#CLASSES)] end
  local name
  local taken = {}
  return fsm.new('navigate', {
    settle = settle(),
    navigate = {
      tick = function(m)
        local screen, controls = oog.screen(), oog.controls()
        hurry(m, screen)
        if screen == 'main_menu' then
          local button = menus.by_role(controls, 'single_player')
          if button and menus.click(button, 'Single Player', autonomous) then return 'settle', 'single player' end
        elseif screen == 'character_select' then
          local button = menus.by_role(controls, 'create_new')
          -- The saved list also covers slots outside the visible page. Read
          -- it here, before leaving the character selection screen.
          if autonomous and button and oog.characters then
            for _, saved in ipairs(oog.characters()) do
              taken[saved.name:lower()] = true
            end
          end
          if button and menus.click(button, 'Create New', autonomous) then return 'settle', 'create new' end
        elseif screen == 'create_class' then
          for _, c in ipairs(controls) do
            -- Portraits reject clicks while any of them is animating (states 2 and 4).
            if c.role == 'class' and (c.anim_state == 2 or c.anim_state == 4) then return end
          end
          local portrait = menus.find(controls, function(c) return c.role == 'class' and c.class == class end)
          if portrait and menus.click(portrait, class, autonomous) then return 'settle', 'picked ' .. class end
        elseif screen == 'create_name' then
          -- The class the game will create is the one it holds selected
          -- (0x70CB80, ClickOnClassCreate 0x433BF0) and wrote into the new
          -- character's settings: not the portrait that was clicked. A click
          -- that landed on another portrait made a necromancer of a run meant
          -- for a sorceress (2026-11-21), which then played the whole episode.
          -- Until both say the class wanted, the right portrait is clicked again.
          local wanted
          for i, name in ipairs(CLASSES) do if name == class then wanted = i - 1 end end
          local state = oog.create_state()
          if state.selected_class ~= wanted or state.class_id ~= wanted then
            local portrait = menus.find(controls, function(c) return c.role == 'class' and c.class == class end)
            for _, c in ipairs(controls) do
              if c.role == 'class' and (c.anim_state == 2 or c.anim_state == 4) then return end
            end
            if not autonomous then
              print(string.format('create: %s selected (settings %s), not %s; choosing again',
                tostring(CLASSES[(state.selected_class or -1) + 1]), tostring(state.class_id), class))
            end
            if portrait and menus.click(portrait, class, autonomous) then return 'settle', 'picked ' .. class .. ' again' end
            return
          end
          local edit, ok = menus.by_role(controls, 'name'), menus.by_role(controls, 'create_ok')
          if not edit or not edit.active then return end
          name = name or names.random_character_name()
          if taken[name:lower()] then
            name = nil
            return -- draw once per menu tick, within the campaign watchdog
          end
          if edit.text ~= name then
            oog.set_text(edit, name)
            return 'settle', 'name ' .. name
          end
          if ok and ok.enabled and ok.active and menus.click(ok, 'OK', autonomous) then
            store.set('character', name)
            if autonomous then store.set('campaign.created', name) end
            return 'entering', 'creating ' .. name
          end
        elseif screen == 'popup' then
          -- A taken name shows a one-button popup: try another name.
          if autonomous and name then taken[name:lower()] = true end
          if autonomous and name and store.get('campaign.created') == name then store.set('campaign.created', nil) end
          if autonomous and name and store.get('character') == name then store.set('character', nil) end
          name = nil
          if menus.dismiss_popup(controls, autonomous) then return 'settle', 'dismissed popup' end
        elseif screen == 'difficulty' and not autonomous then
          local button = menus.by_role(controls, 'normal')
          if button and menus.click(button, 'Normal') then return 'settle', 'normal difficulty' end
        end
      end,
    },
    entering = entering(autonomous),
    returned = {},
  }, { name = 'create' })
end

-- Enters the existing single player character `name` on Normal.
function menus.enterer(name, autonomous)
  return fsm.new('navigate', {
    settle = settle(),
    navigate = {
      tick = function(m)
        local screen, controls = oog.screen(), oog.controls()
        hurry(m, screen)
        if screen == 'main_menu' then
          local button = menus.by_role(controls, 'single_player')
          if button and menus.click(button, 'Single Player', autonomous) then return 'settle', 'single player' end
        elseif screen == 'character_select' then
          local slot = menus.find(controls, function(c)
            return c.role == 'character_slot' and c.character_name == name
          end)
          if not slot then
            m.data.selected_slot = nil
            -- More characters than fit on screen are not scrolled to yet.
            if not autonomous and m:elapsed() > 3000 then print('character ' .. name .. ' is not on screen') end
            return
          end
          local ok = menus.by_role(controls, 'select_ok')
          if autonomous then
            -- Confirm the accepted selection against a fresh view before starting a game.
            if m.data.selected_slot == slot.id and type(slot.character_index) == 'number'
              and oog.create_state().selected_character == slot.character_index then
              if ok and ok.enabled and ok.active and menus.click(ok, 'OK', true) then return 'entering', 'entering ' .. name end
            elseif slot.enabled and slot.active and menus.click(slot, name, true)
              and oog.create_state().selected_character == slot.character_index then
              m.data.selected_slot = slot.id
              return 'settle', 'selected ' .. name
            end
            return
          end
          menus.click(slot, name)
          if ok and menus.click(ok, 'OK') then return 'entering', 'entering ' .. name end
        elseif screen == 'difficulty' and not autonomous then
          local button = menus.by_role(controls, 'normal')
          if button and menus.click(button, 'Normal') then return 'entering', 'normal difficulty' end
        elseif screen == 'popup' then
          m.data.selected_slot = nil
          if menus.dismiss_popup(controls, autonomous) then return 'settle', 'dismissed popup' end
        end
      end,
    },
    entering = entering(autonomous),
    returned = {},
  }, { name = 'enter' })
end

return menus
