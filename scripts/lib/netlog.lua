-- What the client was told about a spot, for when something the map lists
-- there is not among the client's units: was it never sent, sent and taken
-- back, or sent and lost here? Reads Charon's record of the server's room and
-- object traffic (game.net_trace) and the client's own hold on the room
-- (map.room_state), and writes what they say into the log.
--
--   local netlog = require 'lib.netlog'
--   netlog.report('waypoint', spawn)   -- lines prefixed 'waypoint:   '
local netlog = {}

-- The story of one room is short (shown, its objects, hidden, and again on a
-- second visit): this many of its last lines are enough to read it by.
local STORY = 60
-- game.net_trace keeps this many events (Game::NetEventCapacity): with as many
-- held, what came before them is gone and the story may start in the middle.
local KEPT = 8192

local function hold(tag, state)
  if not state then return tag .. ': no room of this level contains it' end
  local u = state.units
  return string.format('%s: room (%d,%d) %dx%d, tile (%d,%d), %s, status %d, refs %d/%d/%d/%d, flags 0x%X%s; in it %d objects, %d monsters, %d items, %d players',
    tag, state.x, state.y, state.width, state.height, state.tile_x, state.tile_y, state.live and 'live' or 'not live',
    state.status, state.refs[1], state.refs[2], state.refs[3], state.refs[4], state.flags,
    state.near and ', hers or next to hers' or '', u.object, u.monster, u.item, u.player)
end

function netlog.report(prefix, spot)
  local function say(text) print(prefix .. ':   ' .. text) end
  if not (map.room_state and game.net_trace) then return say('no record of the server traffic in this build') end
  local me = game.me()
  local there = map.room_state(spot.x, spot.y)
  say(hold('the spot', there))
  say(hold('she', map.room_state(me.x, me.y)))
  local trace, frame = game.net_trace()
  local shown, hidden, made, removed = 0, 0, 0, 0
  local story, mine, waypoints = {}, {}, {}
  for _, e in ipairs(trace) do
    if e.op == 'room' then shown = shown + 1
    elseif e.op == 'unroom' then hidden = hidden + 1
    elseif e.op == 'object' then
      made = made + 1
      local info = game.object_info(e.class_id)
      if info and info.waypoint then
        waypoints[#waypoints + 1] = string.format('frame %d: a waypoint made (object %d, class %d) at (%d,%d), %.1f from the spot',
          e.frame, e.guid, e.class_id, e.x, e.y, math.sqrt((e.x - spot.x) ^ 2 + (e.y - spot.y) ^ 2))
      end
    else removed = removed + 1 end
    if there then
      if (e.op == 'room' or e.op == 'unroom') and e.level == there.level and e.x == there.tile_x and e.y == there.tile_y then
        story[#story + 1] = string.format('frame %d: the room %s', e.frame, e.op == 'room' and 'shown' or 'hidden')
      elseif e.op == 'object' and e.x >= there.x and e.x < there.x + there.width and e.y >= there.y and e.y < there.y + there.height then
        mine[e.guid] = true
        local info = game.object_info(e.class_id)
        story[#story + 1] = string.format('frame %d: object %d made, class %d%s at (%d,%d)', e.frame, e.guid, e.class_id,
          info and info.waypoint and ' (a waypoint)' or '', e.x, e.y)
      elseif e.op == 'remove' and e.type == 2 and mine[e.guid] then
        story[#story + 1] = string.format('frame %d: object %d removed', e.frame, e.guid)
      end
    end
  end
  say(string.format('the server sent, in the last %d events (frames %s to %d%s): %d rooms shown, %d hidden, %d objects made, %d units removed',
    #trace, trace[1] and tostring(trace[1].frame) or '-', frame, #trace >= KEPT and ', earlier ones lost' or '',
    shown, hidden, made, removed))
  if #story == 0 then say('nothing of it about that room or anything in it') end
  for i = math.max(1, #story - STORY + 1), #story do say(story[i]) end
  -- Any waypoint the server made, wherever: one made elsewhere says the map's place for it is wrong.
  for i = math.max(1, #waypoints - 7), #waypoints do say(waypoints[i]) end
end

return netlog
