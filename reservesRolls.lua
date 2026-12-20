---@class wowutilsPrivate
---@field reserves wowutils_reserves?

---@type string, wowutilsPrivate
local addon_name, ns = ...

if not ns.reserves then return end

local types = ns.enums.addonMessagesTypes
local sformat, tinsert = string.format, table.insert
local GetServerTime = GetServerTime

---@class wowutils_reservesRolls
ns.reserves.rolls = {}
local private = {}

ns.reserves.rolls.defaultSeconds = 20
local minSeconds, maxSeconds = 5, 120

-- the host's open (or last) roll
---@type wowutils_rollSession?
local session
-- the roll the host offered us, as a raider
---@type {id:string, itemId:number, itemLink:string, endsAt:number, reserved:boolean, picked:string?}?
local offered
-- the open loot window
---@type {itemId:number, itemLink:string, slot:number?, quality:number?}[]
local lootItems = {}
-- a give can land before the slot reads empty
---@type table<number, boolean>
local givenSlots = {}
-- gives sent and waiting for their slot to empty. the award is written once it does, so a give the
-- server refused (full bags, out of range) is never recorded
---@type table<number, wowutils_give>
local pendingGives = {}
local giveTimeout = 3
-- loot sources the roll window already came up for
local shownForSource = {}
local rollCounter = 0

function ns.reserves.rolls.GetSession() return session end
function ns.reserves.rolls.GetOffered() return offered end
function ns.reserves.rolls.GetLootItems() return lootItems end
function ns.reserves.rolls.GetGivenSlots() return givenSlots end

function private.refresh()
  if ns.gui and ns.gui.OnRollChanged then ns.gui:OnRollChanged() end
end

function private.clampSeconds(seconds)
  seconds = math.floor(tonumber(seconds) or ns.reserves.rolls.defaultSeconds)
  return math.max(minSeconds, math.min(maxSeconds, seconds))
end

function private.orderPlusOnes(plusOnes)
  return WowUtilsDB.options.reserves.plusOnes.orderMainSpec and plusOnes or nil
end

local matcher
function private.getMatcher()
  if matcher == nil then
    matcher = ns.reservesFormat.BuildRollMatcher(_G.RANDOM_ROLL_RESULT) or false
    if matcher then
      ns.reserves.Log("roll lines read with RANDOM_ROLL_RESULT '%s'", _G.RANDOM_ROLL_RESULT)
    else
      ns.reserves.Log("can't read roll lines, RANDOM_ROLL_RESULT is '%s'", _G.RANDOM_ROLL_RESULT)
    end
  end
  return matcher or nil
end

-- an exact name or a first name only one member has, nothing looser: these names decide who gets loot
function private.member(name)
  if not IsInGroup() then
    if ns.helpers.IsSameCharacterName(name, ns.me.name) then return ns.me.name, "player" end
    return nil
  end
  local unit = ns.reserves.ResolveSender(name, true)
  local full = unit and ns.helpers.Forever_GetFullName(unit)
  if not full then return nil end
  return full, unit
end

-- the server's own roll lines, registered only while a roll counts
function ns.reserves.rolls.CHAT_MSG_SYSTEM(text)
  if not session then return end
  if issecretvalue(text) then
    ns.reserves.LogOnce("rollSecret", "a system message was a secret value, rolls can't be read while that lasts")
    return
  end
  local match = private.getMatcher()
  if not match then return end
  local name, roll, low, high = match(text)
  if not name or not ns.reserves.IsHost() then return end
  local member = private.member(name)
  if not member then
    ns.reserves.LogOnce(sformat("rollIgnored:%s:%s:stranger", session.id, name), "ignored a roll from '%s', not exactly one member of the group", name)
    return
  end
  local entry, reason = ns.reservesFormat.AddRoll(session, ns.reserves.GetActiveList(), member, roll, low, high, GetTime(), ns.reserves.RosterNames())
  if not entry then
    -- once per roll, roller and kind of reason, so someone spamming /roll can't flood the log
    ns.reserves.LogOnce(sformat("rollIgnored:%s:%s:%s", session.id, member, reason:match("^%S+")), "ignored a roll from '%s' on roll %s: %s", member, session.id, reason)
    return
  end
  ns.reserves.LogOnce("rollCounted", "first roll counted: '%s' %s", member, ns.reservesFormat.RollText(entry))
  private.refresh()
end

function private.recordPresence()
  local code = ns.reserves.GetActiveCode()
  if not code then return end
  ns.reservesFormat.AddPresence(WowUtilsDB.localData.presence, code, ns.reserves.RosterNames(), GetServerTime())
end

---@return boolean ok
---@return string? message why not, for the player
function ns.reserves.rolls.StartRoll(itemLink, seconds)
  if not ns.reserves.IsHost() then
    return false, "Only the master looter, or the leader without master loot, starts rolls."
  end
  if session and not session.closed then
    return false, sformat("End the roll for %s first.", session.itemLink)
  end
  local itemId = type(itemLink) == "string" and tonumber(itemLink:match("|Hitem:(%d+)"))
  if not (itemId and ns.reservesFormat.CleanItemLink(itemLink, itemId)) then
    return false, "That isn't an item link."
  end
  if not private.getMatcher() then
    return false, "This client's roll lines can't be read, so rolls can't be counted."
  end
  local stripped = ns.reserves.StrippedListMessage()
  if stripped then return false, stripped end
  seconds = private.clampSeconds(seconds)
  ns.reserves.KeepActive()
  rollCounter = rollCounter + 1
  local id = sformat("%d-%d", GetServerTime(), rollCounter)
  session = ns.reservesFormat.NewRollSession(id, itemId, itemLink, GetTime(), seconds)
  ns.events.RegisterEvent("CHAT_MSG_SYSTEM")
  private.recordPresence()
  ns.reserves.Log("roll %s opened for item %d, %d seconds", id, itemId, seconds)
  local thisSession = session
  -- built when it leaves the queue, with the seconds left then, so raiders don't roll past our close
  ns.communication.SendGroupMessage(types.rollStart, function()
    local left = math.floor(thisSession.endsAt - GetTime())
    if session ~= thisSession or left < 1 then return nil end
    return ns.mapping.GetMsgData(ns.enums.context.rollStart, { id = id, itemId = itemId, seconds = left, itemLink = itemLink })
  end, { subKey = id })
  ns.reserves.SendChat({ sformat("Roll for %s, %d seconds. /roll for main spec, a reserve counts by itself. /roll 99 for off spec.", itemLink, seconds) }, ns.reserves.GroupChatType())
  private.scheduleClose(session)
  private.refresh()
  return true
end

-- picks still in flight get their grace, after that the order is final and the host can give
function private.scheduleClose(thisSession)
  C_Timer.After(math.max(0, thisSession.endsAt - GetTime()) + ns.config.rollChoiceGrace, function()
    if session == thisSession then private.closeRoll() end
  end)
end

function private.closeRoll()
  if not session or session.closed then return end
  session.closed = true
  ns.events.UnregisterEvent("CHAT_MSG_SYSTEM")
  local sorted, plusOnes = ns.reserves.rolls.SortedRolls()
  ns.reserves.Log("roll %s closed with %d roll(s)", session.id, #sorted)
  if not next(session.awarded) then
    local top = sorted[1]
    local tied = top and ns.reservesFormat.TiedTop(sorted, private.orderPlusOnes(plusOnes)) or {}
    local lines
    if not top then
      lines = { sformat("Rolls closed for %s, nobody rolled.", session.itemLink) }
    elseif #tied > 1 then
      local names = {}
      for _, roll in ipairs(tied) do
        tinsert(names, sformat("%s (%s)", roll.name, ns.reservesFormat.RollText(roll)))
      end
      lines = ns.reservesFormat.PackChatLines(sformat("Rolls closed for %s. Tie: ", session.itemLink), names)
    else
      lines = { sformat("Rolls closed for %s. Top: %s (%s)", session.itemLink, top.name, ns.reservesFormat.RollText(top)) }
    end
    ns.reserves.SendChat(lines, ns.reserves.GroupChatType())
  end
  private.refresh()
end

-- rolls stop counting now, the roll closes after the grace
function ns.reserves.rolls.EndRoll()
  if not session or session.closed or GetTime() >= session.endsAt then return end
  session.endsAt = GetTime()
  private.scheduleClose(session)
  private.refresh()
end

function ns.reserves.rolls.PlusOnes(listCode)
  return ns.reservesFormat.CountPlusOnes(WowUtilsDB.localData.awards, listCode)
end

-- main spec goes fewest +1s first when the host turned that on
---@return (wowutils_roll|{slug:string})[] sorted
---@return table<string, number> plusOnes slug -> count
function ns.reserves.rolls.SortedRolls()
  local plusOnes = ns.reserves.rolls.PlusOnes(ns.reserves.GetActiveCode())
  if not session then return {}, plusOnes end
  return ns.reservesFormat.SortedRolls(session, private.orderPlusOnes(plusOnes)), plusOnes
end

function ns.reserves.rolls.CanGive()
  return session ~= nil and session.closed == true
end

-- an award taken back gives the item back to the roll, a give still landing counts as given
function ns.reserves.rolls.IsGiven(slug)
  if not session then return false end
  for _, give in pairs(pendingGives) do
    if give.sessionId == session.id and give.slug == slug then return true end
  end
  local id = session.awarded[slug]
  local award = id and WowUtilsDB.localData.awards[id]
  return award ~= nil and not award.undone
end

function ns.reserves.rolls.FlipRoll(slug)
  if not session then return end
  local roll = ns.reservesFormat.FlipRoll(session, ns.reserves.GetActiveList(), slug, ns.reserves.RosterNames())
  if roll then
    ns.reserves.Log("host set '%s' to %s on roll %s", roll.name, roll.rollType, session.id)
    private.refresh()
  end
end

ns.reserves.RegisterGroupHandler(types.rollChoice, function(data, sender)
  if not (session and session.id == data.id and ns.reserves.IsHost()) then return end
  local member = private.member(sender)
  if not member then
    ns.reserves.LogOnce(sformat("choiceIgnored:%s:%s", session.id, sender), "ignored a pick from '%s', not exactly one member of the group", sender)
    return
  end
  local ok, reason = ns.reservesFormat.SetChoice(session, ns.reserves.GetActiveList(), member, data.choice, GetTime(), ns.reserves.RosterNames())
  if not ok then
    ns.reserves.LogOnce(sformat("choiceIgnored:%s:%s", session.id, member), "ignored '%s' from '%s' on roll %s: %s", tostring(data.choice), member, session.id, reason)
    return
  end
  private.refresh()
end)

ns.reserves.RegisterGroupHandler(types.rollStart, function(data, sender)
  if ns.reserves.IsHost() then return end
  if not ns.reserves.IsHostSender(sender) then
    ns.reserves.LogOnce("ignoredRoll:notHost:" .. sender, "ignored a roll from '%s', who isn't the host", sender)
    return
  end
  local id, itemId, itemLink = data.id, data.itemId, data.itemLink
  local seconds = data.seconds and math.min(maxSeconds, math.floor(data.seconds))
  if not (id and id:match("^%d+%-%d+$") and itemId and seconds and seconds >= 1 and ns.reservesFormat.CleanItemLink(itemLink, itemId)) then
    ns.reserves.LogOnce("ignoredRoll:unreadable:" .. sender, "unreadable roll from '%s'", sender)
    return
  end
  local reserved = ns.reservesFormat.ReserveBonus(ns.reserves.GetActiveList(), itemId, ns.me.name, ns.reserves.RosterNames())
  offered = { id = id, itemId = itemId, itemLink = itemLink, endsAt = GetTime() + seconds, reserved = reserved }
  ns.reserves.LogOnce("rollOffered", "first roll offered by '%s'", sender)
  if ns.gui and ns.gui.ShowRaiderRoll then ns.gui:ShowRaiderRoll() end
end)

-- MS goes to the host only when we could have picked SR. the host's copy decides SR, and a hidden or
-- outdated copy of ours may lack a reserve the host holds: sending MS then would cost the raider it
---@return boolean ok
function ns.reserves.rolls.Pick(choice)
  local roll = offered
  if not roll or roll.picked or GetTime() > roll.endsAt or not ns.reservesFormat.rollTypeRank[choice] then return false end
  if choice == "SR" and not roll.reserved then return false end
  roll.picked = choice
  if choice == "MS" and roll.reserved then
    ns.communication.SendGroupMessage(types.rollChoice, ns.mapping.GetMsgData(ns.enums.context.rollChoice, { id = roll.id, choice = "MS" }), { subKey = roll.id })
  end
  ns.reserves.LogOnce("rollPicked", "first roll button used: %s", choice)
  RandomRoll(1, choice == "OS" and 99 or 100)
  return true
end

function private.instanceId()
  local _, instanceType, _, _, _, _, _, instanceId = GetInstanceInfo()
  if instanceType == "none" or type(instanceId) ~= "number" or instanceId <= 0 then return nil end
  return instanceId
end

-- read live, skipping slots we already gave
function private.lootSlotFor(itemId)
  for _, item in ipairs(lootItems) do
    if item.slot and item.itemId == itemId and not givenSlots[item.slot] then
      local link = GetLootSlotLink(item.slot)
      if link and tonumber(link:match("item:(%d+)")) == itemId then return item.slot end
    end
  end
  return nil
end

---@class wowutils_give
---@field winner string
---@field unit string?
---@field rollType string
---@field roll number?
---@field bonus number?
---@field itemId number
---@field itemLink string
---@field autoAssigned boolean?
---@field sessionId string? the roll it was won in
---@field slug string?

-- master loot: only the candidate resolving to the winner's unit gets it, anything ambiguous goes by hand
---@return number? slot the give went out for
---@return string? message why the host hands it over themselves
function private.giveMasterLoot(give)
  local ml = ns.reserves.MasterLooterUnit()
  if not ml then
    ns.reserves.LogOnce("noMasterLoot", "not master loot, awards are handed over by the loot method or a trade")
    return nil
  end
  if not (ml == "player" or ns.reserves.IsSameUnit("player", ml)) then return nil end
  local slot = private.lootSlotFor(give.itemId)
  if not slot then
    ns.reserves.Log("item %d isn't in an open loot window, not given", give.itemId)
    return nil, sformat("Open the loot to hand %s to %s, or trade it.", give.itemLink, give.winner)
  end
  local found
  for index = 1, 40 do
    local name = GetMasterLootCandidate(slot, index)
    local unit = name and give.unit and ns.reserves.ResolveSender(name, true)
    if unit and ns.reserves.IsSameUnit(unit, give.unit) then
      found = index
      break
    end
  end
  if not found then
    ns.reserves.Log("'%s' isn't exactly one master loot candidate for slot %d, not given", give.winner, slot)
    return nil, sformat("Couldn't tell which candidate is %s, hand %s over yourself.", give.winner, give.itemLink)
  end
  ns.reserves.Log("giving loot slot %d to candidate %d ('%s')", slot, found, give.winner)
  givenSlots[slot] = true
  pendingGives[slot] = give
  GiveMasterLoot(slot, found)
  C_Timer.After(giveTimeout, function() private.giveTimedOut(slot, give) end)
  return slot
end

-- no LOOT_SLOT_CLEARED in time: an empty slot still means it went, a slot still holding it that it didn't
function private.giveTimedOut(slot, give)
  if pendingGives[slot] ~= give then return end
  local link = GetLootSlotLink(slot)
  if not (link and tonumber(link:match("item:(%d+)")) == give.itemId) then
    private.giveLanded(slot)
    return
  end
  pendingGives[slot] = nil
  givenSlots[slot] = nil
  ns.reserves.Log("loot slot %d didn't reach '%s', nothing recorded", slot, give.winner)
  ns.print(sformat("%s didn't reach %s, their bags may be full. Give it again or trade it.", give.itemLink, give.winner))
  private.refresh()
end

function private.giveLanded(slot)
  local give = pendingGives[slot]
  if not give then return end
  pendingGives[slot] = nil
  private.recordAward(give)
end

function private.writeAward(winner, rollType, roll, itemId, itemLink, autoAssigned)
  local awards = WowUtilsDB.localData.awards
  local at = GetServerTime()
  ns.reserves.KeepActive()
  -- the same check every guildmate runs on it, so we never write what they would refuse
  local award, err = ns.reservesFormat.ParseAward({
    id = ns.reservesFormat.NewAwardId(awards, ns.me.guid, at, itemId),
    listCode = ns.reserves.GetActiveCode(),
    itemId = itemId,
    itemLink = itemLink,
    winner = winner,
    rollType = rollType,
    roll = roll,
    at = at,
    instanceId = private.instanceId(),
  })
  if not award then
    ns.reserves.Log("award of item %d to '%s' not written: %s", itemId, winner, err)
    return nil, "That award couldn't be written, see /wu sr log."
  end
  award.autoAssigned = autoAssigned or nil
  ns.reservesFormat.StoreAward(awards, award)
  private.recordPresence()
  ns.communication.SendAward(award.id, ns.mapping.GetMsgData(ns.enums.context.reservesAward, award))
  ns.reserves.Log("awarded item %d to '%s' (%s%s), id %s", itemId, winner, rollType, autoAssigned and ", by a rule" or "", award.id)
  return award
end

-- the raid hears it once it's written, an auto assign only goes to the guild
function private.recordAward(give)
  -- the winner's +1s before this award, the raid sees them with the result
  local plusOnes = give.rollType ~= "FREE" and ns.reserves.rolls.PlusOnes(ns.reserves.GetActiveCode())[ns.helpers.NormalizeCharacterName(give.winner)] or 0
  local award, err = private.writeAward(give.winner, give.rollType, give.roll, give.itemId, give.itemLink, give.autoAssigned)
  if not award then return nil, err end
  if give.slug and session and session.id == give.sessionId then
    session.awarded[give.slug] = award.id
  end
  if not give.autoAssigned then
    local how = give.rollType == "FREE" and "free" or sformat("%s %d%s", give.rollType, give.roll, (give.bonus or 0) > 0 and sformat(" +%d", give.bonus) or "")
    ns.reserves.SendChat({ sformat("%s goes to %s%s (%s)", give.itemLink, give.winner, plusOnes > 0 and sformat(" (+%d)", plusOnes) or "", how) }, ns.reserves.GroupChatType())
  end
  private.refresh()
  return award
end

-- under master loot the award waits for the give to land, otherwise it's written now and the host hands it over
---@return wowutils_award? award written now
---@return string? message for the host
---@return boolean? giving the give went out, the award follows when it lands
function private.award(give)
  local slot, message = private.giveMasterLoot(give)
  if slot then
    private.refresh()
    return nil, sformat("Giving %s to %s.", give.itemLink, give.winner), true
  end
  local award, err = private.recordAward(give)
  if not award then return nil, err end
  -- a host told to give it by hand uses the loot window, a copy we hold of the item is likely our own
  if not message then ns.reserves.trade.AddHandOver(award) end
  return award, message
end

---@return wowutils_award?
---@return string? message for the host
---@return boolean? giving
function ns.reserves.rolls.AwardRoll(slug)
  if not (session and session.closed and ns.reserves.IsHost()) then return nil end
  local roll = session.rolls[slug]
  if not roll or ns.reserves.rolls.IsGiven(slug) then return nil end
  local _, unit = private.member(roll.name)
  return private.award({
    winner = roll.name, unit = unit, rollType = roll.rollType, roll = roll.roll, bonus = roll.bonus,
    itemId = session.itemId, itemLink = session.itemLink, sessionId = session.id, slug = slug,
  })
end

---@return boolean ok
---@return string? message for the host
function ns.reserves.rolls.AwardFree(winner, itemLink)
  if not ns.reserves.IsHost() then
    return false, "Only the master looter, or the leader without master loot, awards items."
  end
  itemLink = itemLink or (session and session.itemLink)
  local itemId = itemLink and tonumber(itemLink:match("|Hitem:(%d+)"))
  if not itemId then return false, "Link the item: /wu sr free [item] Name" end
  if not winner or winner == "" then return false, "Target the player or name them: /wu sr free [item] Name" end
  local member, unit = private.member(winner)
  if not member then return false, sformat("%s isn't exactly one member of the group.", winner) end
  local forRoll = session and session.itemId == itemId
  local award, message, giving = private.award({
    winner = member, unit = unit, rollType = "FREE", itemId = itemId, itemLink = itemLink,
    sessionId = forRoll and session.id or nil, slug = forRoll and ns.helpers.NormalizeCharacterName(member) or nil,
  })
  if not (award or giving) then return false, message end
  return true, message
end

-- the id's GUID must be the sender's own, and the client's name for it is checked when known
function private.fromLootMaster(id, sender, sourceId, what)
  local guid = id:match("^(.-):")
  if not sourceId or guid ~= ns.mapping.ConvertPartialGuidToGuid(sourceId) then
    ns.reserves.LogOnce(sformat("ignored:%s:notTheirs:%s", what, sender), "ignored %s from '%s', its id names loot master %s", what, sender, guid)
    return false
  end
  local guidName = select(6, GetPlayerInfoByGUID(guid))
  if guidName and guidName ~= "" then
    if not ns.helpers.IsSameCharacterName(guidName, sender) then
      ns.reserves.LogOnce(sformat("ignored:%s:nameMismatch:%s", what, sender), "ignored %s: name check failed, the client names %s '%s' but the sender is '%s'", what, guid, guidName, sender)
      return false
    end
    ns.reserves.LogOnce("awardNameCheck:ok:" .. guid, "award name check passed: the client names %s '%s', the sender is '%s'", guid, guidName, sender)
  else
    ns.reserves.LogOnce("awardNameCheck:unknown:" .. guid, "award name check skipped: the client doesn't know %s yet, the sender is '%s'", guid, sender)
  end
  return true
end

-- once per id, heardFrom is the sender the game client named
function ns.reserves.OnGuildAward(raw, sender, sourceId)
  local award, err = ns.reservesFormat.ParseAward(raw)
  if not award then
    ns.reserves.LogOnce("ignoredAward:" .. sender, "ignored an award from '%s': %s", sender, err)
    return
  end
  local heardFrom = ns.helpers.NormalizeCharacterName(sender)
  if not heardFrom then return end
  if not private.fromLootMaster(award.id, sender, sourceId, "an award") then return end
  local stored, reason, evicted = ns.reservesFormat.StoreHeardAward(WowUtilsDB.localData.awards, award, heardFrom, GetServerTime())
  if stored then
    local undone = ns.reservesFormat.ApplyPendingUndo(WowUtilsDB.localData.reserves.pendingUndos, award)
    ns.reserves.Log("stored award %s from '%s'%s%s", award.id, sender, evicted and sformat(", %s made room", evicted) or "", undone and ", taken back already" or "")
  elseif reason ~= "already stored" then
    ns.reserves.LogOnce("awardRefused:" .. sender .. ":" .. (reason:gsub(",? its time %-?%d+$", "")), "an award from '%s' wasn't stored: %s", sender, reason)
  end
end

-- the award stays marked undone so the site takes it back too. final, giving again writes a new award
---@return boolean ok
---@return string message for the host
function ns.reserves.rolls.UndoAward(awardId)
  local award = WowUtilsDB.localData.awards[awardId]
  if type(award) ~= "table" or award.heardFrom or awardId:sub(1, #ns.me.guid + 1) ~= ns.me.guid .. ":" then
    return false, "Only the loot master who gave an item can take it back."
  end
  if award.undone then
    return false, sformat("%s was taken back from %s already.", award.itemLink, award.winner)
  end
  award.undone = math.max(GetServerTime(), award.at)
  ns.communication.SendAwardUndo(award.id, ns.mapping.GetMsgData(ns.enums.context.reservesAwardUndo, award))
  ns.reserves.Log("took back award %s, item %d from '%s'", award.id, award.itemId, award.winner)
  local line = sformat("Taken back: %s from %s", award.itemLink, award.winner)
  ns.reserves.SendChat({ line }, ns.reserves.GroupChatType())
  private.refresh()
  return true, line
end

-- newest first, undone included. without a code: those made with no list in the last 12 hours
function ns.reserves.rolls.OwnAwards(code)
  local awards = ns.reservesFormat.SelectAwards(WowUtilsDB.localData.awards, ns.me.guid, code, GetServerTime() - ns.config.activeKeepTime)
  local newestFirst = {}
  for i = #awards, 1, -1 do
    tinsert(newestFirst, awards[i])
  end
  return newestFirst
end

function ns.reserves.rolls.UndoCommand()
  local last
  local prefix = ns.me.guid .. ":"
  for id, award in pairs(WowUtilsDB.localData.awards) do
    if type(award) == "table" and id:sub(1, #prefix) == prefix and not award.heardFrom
      and (not last or award.at > last.at or (award.at == last.at and id > last.id)) then
      last = award
    end
  end
  if not last then
    ns.print("You haven't given anything to take back.")
    return
  end
  local _, message = ns.reserves.rolls.UndoAward(last.id)
  ns.print(message)
end

-- only from the award's own loot master
function ns.reserves.OnGuildAwardUndo(raw, sender, sourceId)
  local undo, err = ns.reservesFormat.ParseAwardUndo(raw)
  if not undo then
    ns.reserves.LogOnce("ignoredUndo:" .. sender, "ignored an undo from '%s': %s", sender, err)
    return
  end
  -- our own awards are only ever taken back by us
  if undo.id:sub(1, #ns.me.guid + 1) == ns.me.guid .. ":" then
    ns.reserves.LogOnce("ignoredUndo:ours:" .. sender, "ignored an undo from '%s' for one of our own awards", sender)
    return
  end
  if not private.fromLootMaster(undo.id, sender, sourceId, "an undo") then return end
  local changed, reason = ns.reservesFormat.ApplyUndo(WowUtilsDB.localData.awards, WowUtilsDB.localData.reserves.pendingUndos, undo, GetServerTime())
  if changed then
    ns.reserves.Log(reason == "applied" and "award %s taken back by '%s'" or "kept an undo of award %s from '%s' until the award arrives", undo.id, sender)
    private.refresh()
  elseif reason ~= "already taken back" and reason ~= "already kept" then
    ns.reserves.LogOnce("undoRefused:" .. sender .. ":" .. (reason:gsub(",? its time %-?%d+$", "")), "an undo from '%s' wasn't applied: %s", sender, reason)
  end
end

-- the roll window's line about the last auto assign, shown once per id
---@type {id:number, text:string}?
local autoAssignNote
local autoAssignCounter = 0

function ns.reserves.rolls.GetAutoAssignNote() return autoAssignNote end

function ns.reserves.rolls.GetAutoAssignRules() return WowUtilsDB.options.reserves.autoAssign.rules end

-- our own name becomes "self", so the rule follows us to an alt
---@return boolean ok
---@return string? message for the player
function ns.reserves.rolls.AddAutoAssignRule(raw)
  local rules = WowUtilsDB.options.reserves.autoAssign.rules
  if (raw.target or "") == "" or ns.helpers.NormalizeCharacterName(raw.target) == ns.helpers.NormalizeCharacterName(ns.me.name) then
    raw.target = "self"
  end
  local rule, err = ns.reservesFormat.ParseAutoAssignRule(raw)
  if not rule then return false, err end
  for _, kept in ipairs(rules) do
    if kept.match == rule.match and kept.quality == rule.quality and kept.itemId == rule.itemId then
      return false, "There's a rule for that already, remove it first."
    end
  end
  if #rules >= ns.reservesFormat.maxAutoAssignRules then
    return false, sformat("Keep it to %d rules.", ns.reservesFormat.maxAutoAssignRules)
  end
  tinsert(rules, rule)
  return true
end

function ns.reserves.rolls.RemoveAutoAssignRule(index)
  table.remove(WowUtilsDB.options.reserves.autoAssign.rules, index)
end

-- the free award is written once the give lands
function private.autoGive(item, rule)
  local member, unit = private.member(rule.target == "self" and ns.me.name or rule.target)
  if not member then
    ns.Debug.print("auto assign: '%s' isn't exactly one member of the group, %s stays", rule.target, item.itemLink)
    return false
  end
  local slot, message = private.giveMasterLoot({ winner = member, unit = unit, rollType = "FREE", itemId = item.itemId, itemLink = item.itemLink, autoAssigned = true })
  if not slot then
    ns.Debug.print("auto assign: %s not given to '%s', %s", item.itemLink, member, tostring(message))
    return false
  end
  return true
end

function private.autoAssign()
  local options = WowUtilsDB.options.reserves.autoAssign
  if not options.enabled or #options.rules == 0 then return end
  if ns.reserves.StrippedListMessage() then
    ns.reserves.LogOnce("autoAssign:stripped", "auto assign kept everything back, our copy of the list has no reserves")
    return
  end
  local ml = ns.reserves.MasterLooterUnit()
  if not (ml and (ml == "player" or ns.reserves.IsSameUnit("player", ml))) then return end
  local list = ns.reserves.GetActiveList()
  local given = 0
  for _, item in ipairs(lootItems) do
    if item.slot and not givenSlots[item.slot] then
      local rule, reason = ns.reservesFormat.MatchAutoAssign(options.rules, item.itemId, item.quality, list)
      if reason then
        ns.Debug.print("auto assign: kept %s back, %s", item.itemLink, reason)
      elseif rule and private.autoGive(item, rule) then
        given = given + 1
      end
    end
  end
  if given == 0 then return end
  autoAssignCounter = autoAssignCounter + 1
  autoAssignNote = { id = autoAssignCounter, text = sformat("Gave %d item%s by your rules", given, given == 1 and "" or "s") }
end

function ns.reserves.rolls.OnLootWindow(items)
  lootItems = {}
  local worthRolling = false
  local list = ns.reserves.GetActiveList()
  local source
  for _, item in ipairs(items) do
    local itemId = tonumber(item.itemLink:match("item:(%d+)"))
    if itemId then
      tinsert(lootItems, { itemId = itemId, itemLink = item.itemLink, slot = item.slot, quality = item.quality })
      local reserved = list and #(ns.reservesFormat.GetItemReserves(list, itemId)) > 0
      if reserved or (item.quality or 0) >= 4 then worthRolling = true end
      source = source or item.sourceGuid
    end
  end
  private.autoAssign()
  -- comes up by itself for the host with a list or master loot, once per corpse. /wu sr roll opens it anytime
  if worthRolling and IsInGroup() and ns.reserves.IsHost() and (list or ns.reserves.MasterLooterUnit())
    and not (source and shownForSource[source]) and ns.gui and ns.gui.ShowRollWindow then
    if source then shownForSource[source] = true end
    ns.gui:ShowRollWindow()
  end
  private.refresh()
end

function ns.reserves.rolls.LOOT_CLOSED()
  -- a refused give leaves its slot full and the window open, one that closed with a give waiting emptied
  for slot in pairs(pendingGives) do
    private.giveLanded(slot)
  end
  lootItems = {}
  givenSlots = {}
  private.refresh()
end

function ns.reserves.rolls.LOOT_SLOT_CLEARED(slot)
  if not slot then return end
  private.giveLanded(slot)
  givenSlots[slot] = nil
end

-- our own awards and the presence record. undone ones go too, so a paste takes them back on the site
---@return string str
---@return number given awards in it that still stand
---@return number undone awards in it that were taken back
function ns.reserves.rolls.ResultsString(code)
  local localData = WowUtilsDB.localData
  local awards = ns.reservesFormat.SelectAwards(localData.awards, ns.me.guid, code, GetServerTime() - ns.config.activeKeepTime)
  local results = ns.reservesFormat.BuildResults(awards, code, code and localData.presence[code] or nil)
  local undone = 0
  for _, award in ipairs(awards) do
    if award.undone then undone = undone + 1 end
  end
  return ns.reservesFormat.EncodeResultsString(results), #awards - undone, undone
end

-- "/wu sr results [CODE|none]", none for the awards made without a list
function ns.reserves.rolls.ShowResults(arg)
  local code
  if arg and arg:lower() == "none" then
    code = nil
  elseif arg then
    code = ns.reservesFormat.CleanCode(arg)
    if not code then
      ns.print(sformat("'%s' isn't a list code.", arg))
      return
    end
  else
    code = ns.reserves.GetActiveCode()
  end
  local str, count, undone = ns.reserves.rolls.ResultsString(code)
  if not arg and not code and count == 0 and undone == 0 then
    -- nothing active and nothing handed out without a list: an empty results string pastes as nothing
    ns.print("No list is active. Pick one in the Reserves tab, or paste one from the site.")
    return
  end
  ns.reserves.Log("results string for '%s' with %d award(s), %d taken back", tostring(code), count, undone)
  ns.gui:ShowDetail(sformat("Results %s, %d award%s%s (tick Select text to copy)", code or "without a list", count, count == 1 and "" or "s",
    undone > 0 and sformat(", %d taken back", undone) or ""), str)
end

-- "/wu sr roll [item] [seconds]", with no item it opens the window
function ns.reserves.rolls.RollCommand(rest)
  local link, seconds = rest:match("^(|c.-|r)%s*(%d*)$")
  if not link then
    ns.gui:ShowRollWindow()
    return
  end
  local ok, message = ns.reserves.rolls.StartRoll(link, seconds)
  if not ok then ns.print(message) end
end

-- "/wu sr free [item] Name", to the target when no name is given
function ns.reserves.rolls.FreeCommand(rest)
  local link, name = rest:match("^(|c.-|r)%s*(.-)$")
  if not link then name = rest end
  if name == "" then name = ns.helpers.Forever_GetFullName("target") end
  local _, message = ns.reserves.rolls.AwardFree(name, link)
  if message then ns.print(message) end
end
