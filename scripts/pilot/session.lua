-- Standalone pilot handoff. Only normal world teardown confirms a saved outcome.
local session = {}
session.__index = session

function session.new()
  return setmetatable({}, session)
end

function session:publish(outcome, detail)
  store.set('campaign.detail', detail)
  store.set('campaign.result', outcome)
  print('autopilot: ' .. outcome .. ' (' .. detail .. ')')
end

function session:admit(me)
  local expected = store.get('character')
  if me and expected and me.name == expected and me.class == 'sorceress' and me.difficulty == 0 then
    store.set('campaign.game_id', charon.game_id())
    return true
  end
  self:publish('failed', 'expected the selected Normal sorceress, ' .. tostring(expected)
    .. '. Observed ' .. tostring(me and me.name) .. ' (' .. tostring(me and me.class)
    .. ', difficulty ' .. tostring(me and me.difficulty) .. ')')
  return false
end

function session:settle(bot, refused)
  if bot:is('failed') and (bot.data.exit_close or bot.data.exit_request) then
    if not self.exit_failed then
      self.outcome, self.exit_failed = 'failed', true
      local receipt = bot.data.exit_request or bot.data.exit_close
      self.detail = 'save and exit failed: ' .. tostring(receipt.why)
      self:publish(self.outcome, self.detail)
    end
  elseif not self.outcome then
    if refused then
      self.outcome, self.detail = 'out_of_scope', refused.intent .. ': ' .. tostring(refused.reason)
    elseif bot:is('done') then
      self.outcome, self.detail = 'done', 'Andariel quest credited'
    elseif bot:is('failed') then
      self.outcome, self.detail = 'failed', 'pilot failed before quest credit'
    elseif bot:is('save_exit') then
      local abort = store.get('act1.abort')
      if abort then self.outcome, self.detail = 'abort', abort end
    end
    if self.outcome and not bot:is('save_exit') then bot:go('save_exit', self.detail) end
  end
end

function session:ended()
  if self.outcome and not self.exit_failed then self:publish(self.outcome, self.detail) end
end

return session
