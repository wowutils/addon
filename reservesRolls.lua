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

---the host's open (or last) roll
---@type wowutils_rollSession?
local session
---the roll the host offered us, as a raider
---@type {id:string, itemId:number, itemLink:string, endsAt:number, reserved:boolean, picked:string?}?
local offered
---the open loot window, for starting rolls from it and the master loot give
---@type {itemId:number, itemLink:string, slot:number?, quality:number?}[]
local lootItems = {}
---loot slots of the open window we already gave, a give can land before the slot reads empty
---@type table<number, boolean>
local givenSlots = {}
---loot sources the roll window already came up for this session
local shownForSource = {}
local rollCounter = 0

---@return wowutils_rollSession?
function ns.reserves.rolls.GetSession() return session end
function ns.reserves.rolls.GetOffered() return offered end
function ns.reserves.rolls.GetLootItems() return lootItems end
---@return table<number, boolean>
function ns.reserves.rolls.GetGivenSlots() return givenSlots end

function private.refresh()
  if ns.gui and ns.gui.OnRollChanged then ns.gui:OnRollChanged() end
end

---@param seconds any
---@return number
function private.clampSeconds(seconds)
  seconds = math.floor(tonumber(seconds) or ns.reserves.rolls.defaultSeconds)
  return math.max(minSeconds, math.min(maxSeconds, seconds))
end

--#region roll lines
local matcher
---@return (fun(text:string):string?, number?, number?, number?)?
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

---The group member a name means, as the group knows them: an exact name, or a first name only one
---member has. Anything less certain is refused, these names decide who gets loot. Alone only we count,
---that is how the window is tried out without a raid.
---@param name string
---@return string? name
---@return string? unit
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

---Roll lines, the server's own: 1-99 is OS, 1-100 is SR for a reserver, else MS. Registered only while
---a roll counts.
---@param text any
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
--#end region

--#region host
---Adds the group to the active list's presence record.
function private.recordPresence()
  local code = ns.reserves.GetActiveCode()
  if not code then return end
  ns.reservesFormat.AddPresence(WowUtilsDB.localData.presence, code, ns.reserves.RosterNames(), GetServerTime())
end

---Opens a roll for an item, for the raid's buttons and /roll.
---@param itemLink string
---@param seconds number?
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
  seconds = private.clampSeconds(seconds)
  ns.reserves.KeepActive()
  rollCounter = rollCounter + 1
  local id = sformat("%d-%d", GetServerTime(), rollCounter)
  session = ns.reservesFormat.NewRollSession(id, itemId, itemLink, GetTime(), seconds)
  ns.events.RegisterEvent("CHAT_MSG_SYSTEM")
  private.recordPresence()
  ns.reserves.Log("roll %s opened for item %d, %d seconds", id, itemId, seconds)
  ns.communication.SendGroupMessage(types.rollStart, ns.mapping.GetMsgData(ns.enums.context.rollStart, {
    id = id, itemId = itemId, seconds = seconds, itemLink = itemLink,
  }), { subKey = id })
  ns.reserves.SendChat({ sformat("Roll for %s, %d seconds. /roll for main spec, a reserve counts by itself. /roll 99 for off spec.", itemLink, seconds) }, ns.reserves.GroupChatType())
  private.scheduleClose(session)
  private.refresh()
  return true
end

---Closes a roll once picks still in flight have had their grace: the order is final from then on, and
---only then can the host give.
---@param thisSession wowutils_rollSession
function private.scheduleClose(thisSession)
  C_Timer.After(math.max(0, thisSession.endsAt - GetTime()) + ns.config.rollChoiceGrace, function()
    if session == thisSession then private.closeRoll() end
  end)
end

function private.closeRoll()
  if not session or session.closed then return end
  session.closed = true
  ns.events.UnregisterEvent("CHAT_MSG_SYSTEM")
  local sorted = ns.reserves.rolls.SortedRolls()
  ns.reserves.Log("roll %s closed with %d roll(s)", session.id, #sorted)
  if not next(session.awarded) then
    local top = sorted[1]
    ns.reserves.SendChat({ top and sformat("Rolls closed for %s. Top: %s (%s)", session.itemLink, top.name, ns.reservesFormat.RollText(top))
      or sformat("Rolls closed for %s, nobody rolled.", session.itemLink) }, ns.reserves.GroupChatType())
  end
  private.refresh()
end

---Stops counting rolls now, the roll closes after the grace.
function ns.reserves.rolls.EndRoll()
  if not session or session.closed or GetTime() >= session.endsAt then return end
  session.endsAt = GetTime()
  private.scheduleClose(session)
  private.refresh()
end

---Main spec awards per winner on a list, the +1s.
---@param listCode string?
---@return table<string, number> slug -> count
function ns.reserves.rolls.PlusOnes(listCode)
  return ns.reservesFormat.CountPlusOnes(WowUtilsDB.localData.awards, listCode)
end

---The open roll's rolls, best first, and the +1s on the active list. Main spec goes fewest +1s first
---when the host turned that on.
---@return (wowutils_roll|{slug:string})[] sorted
---@return table<string, number> plusOnes slug -> count
function ns.reserves.rolls.SortedRolls()
  local plusOnes = ns.reserves.rolls.PlusOnes(ns.reserves.GetActiveCode())
  if not session then return {}, plusOnes end
  return ns.reservesFormat.SortedRolls(session, WowUtilsDB.options.plusOnes.orderMainSpec and plusOnes or nil), plusOnes
end

---@return boolean
function ns.reserves.rolls.CanGive()
  return session ~= nil and session.closed == true
end

---Whether the open roll's item went to a roller. An award taken back gives it back to the roll.
---@param slug string
---@return boolean
function ns.reserves.rolls.IsGiven(slug)
  local id = session and session.awarded[slug]
  local award = id and WowUtilsDB.localData.awards[id]
  return award ~= nil and not award.undone
end

---The host's flip on one roll: SR to MS to OS and round.
---@param slug string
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
--#end region

--#region raider
ns.reserves.RegisterGroupHandler(types.rollStart, function(data, sender)
  if ns.reserves.IsHost() then return end
  if not ns.reserves.IsHostSender(sender) then
    ns.reserves.LogOnce("ignoredRoll:notHost:" .. sender, "ignored a roll from '%s', who isn't the host", sender)
    return
  end
  local id, itemId, itemLink = data.id, data.itemId, data.itemLink
  if not (id and id:match("^%d+%-%d+$") and itemId and data.seconds and ns.reservesFormat.CleanItemLink(itemLink, itemId)) then
    ns.reserves.LogOnce("ignoredRoll:unreadable:" .. sender, "unreadable roll from '%s'", sender)
    return
  end
  local reserved = ns.reservesFormat.ReserveBonus(ns.reserves.GetActiveList(), itemId, ns.me.name, ns.reserves.RosterNames())
  offered = { id = id, itemId = itemId, itemLink = itemLink, endsAt = GetTime() + private.clampSeconds(data.seconds), reserved = reserved }
  ns.reserves.LogOnce("rollOffered", "first roll offered by '%s'", sender)
  if ns.gui and ns.gui.ShowRaiderRoll then ns.gui:ShowRaiderRoll() end
end)

---A raider's button, the same server roll /roll does: SR and MS roll 1-100, OS rolls 1-99. MS tells the
---host, whatever our copy of the list says: the host's copy decides whether a 1-100 roll is SR, and it
---may have a reserve ours lacks.
---@param choice "SR"|"MS"|"OS"
---@return boolean ok
---@return string? message why not, for the player
function ns.reserves.rolls.Pick(choice)
  local roll = offered
  if not roll or roll.picked or GetTime() > roll.endsAt or not ns.reservesFormat.rollTypeRank[choice] then return false end
  if choice == "SR" and not roll.reserved then return false end
  -- unverified on forever, without it the raider types /roll
  if not RandomRoll then
    ns.reserves.LogOnce("missing:RandomRoll", "no RandomRoll on this client")
    return false, choice == "OS" and "Type /roll 99, this client has no roll button." or "Type /roll, this client has no roll button."
  end
  roll.picked = choice
  if choice == "MS" then
    ns.communication.SendGroupMessage(types.rollChoice, ns.mapping.GetMsgData(ns.enums.context.rollChoice, { id = roll.id, choice = "MS" }), { subKey = roll.id })
  end
  ns.reserves.LogOnce("rollPicked", "first roll button used: %s", choice)
  RandomRoll(1, choice == "OS" and 99 or 100)
  return true
end
--#end region

--#region awards
---@return number?
function private.instanceId()
  local _, instanceType, _, _, _, _, _, instanceId = GetInstanceInfo()
  if instanceType == "none" or type(instanceId) ~= "number" or instanceId <= 0 then return nil end
  return instanceId
end

---The loot slot still holding the item, read live and skipping slots we already gave.
---@param itemId number
---@return number?
function private.lootSlotFor(itemId)
  for _, item in ipairs(lootItems) do
    if item.slot and item.itemId == itemId and not givenSlots[item.slot] then
      local link = GetLootSlotLink(item.slot)
      if link and tonumber(link:match("item:(%d+)")) == itemId then return item.slot end
    end
  end
  return nil
end

---Under master loot, hands the item to the winner from the open loot window. Every candidate is
---resolved to a group unit the way roll lines are, and only the candidate who is the winner's unit gets
---it. Anything ambiguous is refused, the host hands it over by hand. Without master loot the loot
---method or a trade hands it over.
---@param itemId number
---@param itemLink string
---@param winner string
---@param winnerUnit string?
---@return boolean given
---@return string? message for the host when they have to hand it over themselves
function private.giveMasterLoot(itemId, itemLink, winner, winnerUnit)
  local ml = ns.reserves.MasterLooterUnit()
  if not ml then
    ns.reserves.LogOnce("noMasterLoot", "not master loot, awards are handed over by the loot method or a trade")
    return false
  end
  if not (ml == "player" or UnitIsUnit("player", ml)) then return false end
  -- unverified on forever, without them the host hands the item over by hand
  if not (GetMasterLootCandidate and GiveMasterLoot) then
    ns.reserves.LogOnce("missing:GiveMasterLoot", "no master loot give on this client")
    return false, sformat("Hand %s to %s yourself, this client has no master loot give.", itemLink, winner)
  end
  local slot = private.lootSlotFor(itemId)
  if not slot then
    ns.reserves.Log("item %d isn't in an open loot window, not given", itemId)
    return false, sformat("Open the loot to hand %s to %s, or trade it.", itemLink, winner)
  end
  local found
  for index = 1, 40 do
    local name = GetMasterLootCandidate(slot, index)
    local unit = name and winnerUnit and ns.reserves.ResolveSender(name, true)
    if unit and UnitIsUnit(unit, winnerUnit) then
      found = index
      break
    end
  end
  if not found then
    ns.reserves.Log("'%s' isn't exactly one master loot candidate for slot %d, not given", winner, slot)
    return false, sformat("Couldn't tell which candidate is %s, hand %s over yourself.", winner, itemLink)
  end
  ns.reserves.Log("giving loot slot %d to candidate %d ('%s')", slot, found, winner)
  givenSlots[slot] = true
  GiveMasterLoot(slot, found)
  return true
end

---Writes one award to the log and tells the guild.
---@param winner string
---@param rollType "SR"|"MS"|"OS"|"FREE"
---@param roll number?
---@param itemId number
---@param itemLink string
---@param autoAssigned boolean?
---@return wowutils_award?
---@return string? message for the host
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

---Writes one award, tells the guild and the raid, and hands the item over under master loot.
---@param winner string
---@param winnerUnit string?
---@param rollType "SR"|"MS"|"OS"|"FREE"
---@param roll number?
---@param itemId number
---@param itemLink string
---@param bonus number?
---@return wowutils_award?
---@return string? message for the host
function private.award(winner, winnerUnit, rollType, roll, itemId, itemLink, bonus)
  -- the winner's +1s before this award, the raid sees them with the result
  local plusOnes = rollType ~= "FREE" and ns.reserves.rolls.PlusOnes(ns.reserves.GetActiveCode())[ns.helpers.NormalizeCharacterName(winner)] or 0
  local award, err = private.writeAward(winner, rollType, roll, itemId, itemLink)
  if not award then return nil, err end
  local how = rollType == "FREE" and "free" or sformat("%s %d%s", rollType, roll, (bonus or 0) > 0 and sformat(" +%d", bonus) or "")
  ns.reserves.SendChat({ sformat("%s goes to %s%s (%s)", itemLink, winner, plusOnes > 0 and sformat(" (+%d)", plusOnes) or "", how) }, ns.reserves.GroupChatType())
  local _, message = private.giveMasterLoot(itemId, itemLink, winner, winnerUnit)
  return award, message
end

---Awards the closed roll's item to one roller.
---@param slug string
---@return wowutils_award?
---@return string? message for the host
function ns.reserves.rolls.AwardRoll(slug)
  if not (session and session.closed and ns.reserves.IsHost()) then return nil end
  local roll = session.rolls[slug]
  if not roll or ns.reserves.rolls.IsGiven(slug) then return nil end
  local _, unit = private.member(roll.name)
  local award, message = private.award(roll.name, unit, roll.rollType, roll.roll, session.itemId, session.itemLink, roll.bonus)
  if award then session.awarded[slug] = award.id end
  private.refresh()
  return award, message
end

---An award without a roll (FREE).
---@param winner string?
---@param itemLink string? the last roll's item when nil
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
  local award, message = private.award(member, unit, "FREE", nil, itemId, itemLink)
  if not award then return false, message end
  if session and session.itemId == itemId then
    session.awarded[ns.helpers.NormalizeCharacterName(member)] = award.id
  end
  private.refresh()
  return true, message
end

---Whether a guild message about an award comes from the award's own loot master: the id starts with
---the loot master's GUID, which has to be the sender's own. the header can be written by anyone, so the
---client's name for that GUID is checked too when it knows it.
---@param id string the award id
---@param sender string as CHAT_MSG_ADDON names them
---@param sourceId string? the partial GUID the message header names
---@param what string "an award" or "an undo", for the log
---@return boolean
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

---Stores an award a guildmate's host broadcast, once per id, with the sender the game client named as
---heardFrom.
---@param raw table the award as its parser read it
---@param sender string as CHAT_MSG_ADDON names them
---@param sourceId string? the partial GUID the message header names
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

---Takes back one of our own awards: it stays in the log marked undone, so the bridge and a results
---paste take it back on the site too, and the guild hears it. An undo is final, giving the item again
---writes a new award.
---@param awardId string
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

---Our own awards on a list, newest first, undone ones included. Without a code: those made with no
---list active in the last 12 hours, as the results string takes them.
---@param code string?
---@return wowutils_award[]
function ns.reserves.rolls.OwnAwards(code)
  local awards = ns.reservesFormat.SelectAwards(WowUtilsDB.localData.awards, ns.me.guid, code, GetServerTime() - ns.config.activeKeepTime)
  local newestFirst = {}
  for i = #awards, 1, -1 do
    tinsert(newestFirst, awards[i])
  end
  return newestFirst
end

---"/wu sr undo" takes back our last award, whichever list it was on.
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

---Applies an undo a guildmate's host broadcast, only from the award's own loot master.
---@param raw table the undo as its parser read it
---@param sender string as CHAT_MSG_ADDON names them
---@param sourceId string? the partial GUID the message header names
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
--#end region

--#region auto assign
---the roll window's line about the last loot window the rules gave from, shown once per id
---@type {id:number, text:string}?
local autoAssignNote
local autoAssignCounter = 0

---@return {id:number, text:string}?
function ns.reserves.rolls.GetAutoAssignNote() return autoAssignNote end

---@return wowutils_autoAssignRule[]
function ns.reserves.rolls.GetAutoAssignRules() return WowUtilsDB.options.autoAssign.rules end

---Adds a rule from the options window. Our own name becomes "self", so the rule follows us to an alt.
---@param raw table
---@return boolean ok
---@return string? message for the player
function ns.reserves.rolls.AddAutoAssignRule(raw)
  local rules = WowUtilsDB.options.autoAssign.rules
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

---@param index number
function ns.reserves.rolls.RemoveAutoAssignRule(index)
  table.remove(WowUtilsDB.options.autoAssign.rules, index)
end

---Hands one item to its rule's target and writes the free award, only once the give went out.
---@param item {itemId:number, itemLink:string}
---@param rule wowutils_autoAssignRule
---@return boolean given
function private.autoGive(item, rule)
  local member, unit = private.member(rule.target == "self" and ns.me.name or rule.target)
  if not member then
    ns.Debug.print("auto assign: '%s' isn't exactly one member of the group, %s stays", rule.target, item.itemLink)
    return false
  end
  local given, message = private.giveMasterLoot(item.itemId, item.itemLink, member, unit)
  if not given then
    ns.Debug.print("auto assign: %s not given to '%s', %s", item.itemLink, member, tostring(message))
    return false
  end
  private.writeAward(member, "FREE", nil, item.itemId, item.itemLink, true)
  return true
end

---Under master loot, the master looter's rules hand matching items out as the loot window opens.
function private.autoAssign()
  local options = WowUtilsDB.options.autoAssign
  if not options.enabled or #options.rules == 0 then return end
  local ml = ns.reserves.MasterLooterUnit()
  if not (ml and (ml == "player" or UnitIsUnit("player", ml))) then return end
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
--#end region

--#region loot window
---Called from the reserves loot window hook with every item in the open window.
---@param items {itemLink:string, sourceGuid:string?, slot:number?, quality:number?}[]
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
  -- the window comes up by itself for the host in a group with a list or under master loot, once per
  -- corpse: re-opening one doesn't bring it back. /wu sr roll opens it anytime
  if worthRolling and IsInGroup() and ns.reserves.IsHost() and (list or ns.reserves.MasterLooterUnit())
    and not (source and shownForSource[source]) and ns.gui and ns.gui.ShowRollWindow then
    if source then shownForSource[source] = true end
    ns.gui:ShowRollWindow()
  end
  private.refresh()
end

function ns.reserves.rolls.LOOT_CLOSED()
  lootItems = {}
  givenSlots = {}
  private.refresh()
end

function ns.reserves.rolls.LOOT_SLOT_CLEARED(slot)
  if slot then givenSlots[slot] = nil end
end
--#end region

--#region results
---The WUR1: string for a list: our own awards and its presence record. Without a code, our awards made
---with no list active in the last 12 hours. Awards taken back go in too, so a paste takes them back on
---the site.
---@param code string?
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

---"/wu sr results" for the active list, "/wu sr results CODE" for another, "/wu sr results none" for
---the awards made without a list.
---@param arg string?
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
--#end region

--#region commands
---"/wu sr roll [item] [seconds]" starts a roll, with no item it opens the window.
---@param rest string
function ns.reserves.rolls.RollCommand(rest)
  local link, seconds = rest:match("^(|c.-|r)%s*(%d*)$")
  if not link then
    ns.gui:ShowRollWindow()
    return
  end
  local ok, message = ns.reserves.rolls.StartRoll(link, seconds)
  if not ok then ns.print(message) end
end

---"/wu sr free [item] Name" awards without a roll, to the target when no name is given.
---@param rest string
function ns.reserves.rolls.FreeCommand(rest)
  local link, name = rest:match("^(|c.-|r)%s*(.-)$")
  if not link then name = rest end
  if name == "" then name = ns.helpers.Forever_GetFullName("target") end
  local _, message = ns.reserves.rolls.AwardFree(name, link)
  if message then ns.print(message) end
end
--#end region
