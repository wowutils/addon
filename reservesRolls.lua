---@type string, wowutilsPrivate
local addon_name, ns = ...

-- Soft reserves in game (package A2): the host's roll window, the raiders' roll buttons, awards with
-- their guild broadcast, presence and the WUR1: results string. The rules (roll order, bonuses, the
-- award and results formats) live in reservesFormat.lua, the windows in gui.lua.
--
-- The host is the only one who decides anything. A roll counts from the server's own roll line, read
-- with the client's RANDOM_ROLL_RESULT format: 1-99 is OS (R78), 1-100 is SR for a reserver, else MS.
-- The SR+ comes from the host's list. A raider's button only sends a pick for MS, which can never be
-- more than a plain /roll counts as.
--
-- Master loot, RandomRoll and the instance lookup have never run on Forever here. Each is called only
-- when the client has it (decision 22) and leaves a line in the saved log (R68).

if not ns.IsForever then return end -- soft reserves are a Forever feature

local shared = ns.reserves.internal
local log, logOnce = ns.reserves.Log, ns.reserves.LogOnce
local types = ns.enums.addonMessagesTypes
local sformat, tinsert = string.format, table.insert
local GetServerTime = GetServerTime

---@class wowutils_reservesRolls
ns.reserves.rolls = {}
local rolls = ns.reserves.rolls
local private = {}

rolls.defaultSeconds = 20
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
function rolls.GetSession() return session end
function rolls.GetOffered() return offered end
function rolls.GetLootItems() return lootItems end
---@return table<number, boolean>
function rolls.GetGivenSlots() return givenSlots end

function private.refresh()
  if ns.gui and ns.gui.OnRollChanged then ns.gui:OnRollChanged() end
end

---@param seconds any
---@return number
function private.clampSeconds(seconds)
  seconds = math.floor(tonumber(seconds) or rolls.defaultSeconds)
  return math.max(minSeconds, math.min(maxSeconds, seconds))
end

---An event handler, registered only when the client knows the event.
---@param event string
---@param handler fun(...)
function private.registerEvent(event, handler)
  ns.events[event] = handler
  if not pcall(ns.events.eventFrame.RegisterEvent, ns.events.eventFrame, event) then
    log("'%s' doesn't exist on this client", event)
  end
end

--#region roll lines
local matcher
---@return (fun(text:string):string?, number?, number?, number?)?
function private.getMatcher()
  if matcher == nil then
    matcher = ns.reservesFormat.BuildRollMatcher(_G.RANDOM_ROLL_RESULT) or false
    if matcher then
      log("roll lines read with RANDOM_ROLL_RESULT '%s'", _G.RANDOM_ROLL_RESULT)
    else
      log("can't read roll lines, RANDOM_ROLL_RESULT is '%s'", _G.RANDOM_ROLL_RESULT)
    end
  end
  return matcher or nil
end

---The group member a name means, as the group knows them: an exact name, or a first name only one
---member has. Anything less certain is refused, these names decide who gets loot. Alone only we count,
---that is how the window is tried out without a raid (R68).
---@param name string
---@return string? name
---@return string? unit
function private.member(name)
  if not shared.inGroup() then
    if ns.helpers.IsSameCharacterName(name, ns.me.name) then return ns.me.name, "player" end
    return nil
  end
  local unit = shared.resolveSender(name, true)
  local full = unit and shared.unitFullName(unit)
  if not full then return nil end
  return full, unit
end

---@param text any
function private.onSystemMessage(text)
  if not session then return end
  if issecretvalue and issecretvalue(text) then
    logOnce("rollSecret", "a system message was a secret value, rolls can't be read while that lasts")
    return
  end
  local match = private.getMatcher()
  if not match then return end
  local name, roll, low, high = match(text)
  if not name or not ns.reserves.IsHost() then return end
  local member = private.member(name)
  if not member then
    logOnce(sformat("rollIgnored:%s:%s:stranger", session.id, name), "ignored a roll from '%s', not exactly one member of the group", name)
    return
  end
  local entry, reason = ns.reservesFormat.AddRoll(session, ns.reserves.GetActiveList(), member, roll, low, high, GetTime(), shared.rosterNames())
  if not entry then
    -- once per roll, roller and kind of reason, so someone spamming /roll can't flood the log
    logOnce(sformat("rollIgnored:%s:%s:%s", session.id, member, reason:match("^%S+")), "ignored a roll from '%s' on roll %s: %s", member, session.id, reason)
    return
  end
  logOnce("rollCounted", "first roll counted: '%s' %s", member, ns.reservesFormat.RollText(entry))
  private.refresh()
end
private.registerEvent("CHAT_MSG_SYSTEM", private.onSystemMessage)
--#endregion

--#region host
---Adds the group to the active list's presence record (F4b, R69).
function private.recordPresence()
  local code = ns.reserves.GetActiveCode()
  if not code then return end
  ns.reservesFormat.AddPresence(WowUtilsDB.localData.presence, code, shared.rosterNames(), GetServerTime())
end

---Opens a roll for an item, for the raid's buttons and /roll.
---@param itemLink string
---@param seconds number?
---@return boolean ok
---@return string? message why not, for the player
function rolls.StartRoll(itemLink, seconds)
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
  rollCounter = rollCounter + 1
  local id = sformat("%d-%d", GetServerTime(), rollCounter)
  session = ns.reservesFormat.NewRollSession(id, itemId, itemLink, GetTime(), seconds)
  private.recordPresence()
  log("roll %s opened for item %d, %d seconds", id, itemId, seconds)
  ns.communication.SendGroupMessage(types.rollStart, sformat("%s^%d^%d^%s", id, itemId, seconds, itemLink), { subKey = id })
  shared.sendChat({ sformat("Roll for %s, %d seconds. /roll for main spec, a reserve counts by itself. /roll 99 for off spec.", itemLink, seconds) }, shared.groupChatType())
  private.scheduleClose(session)
  private.refresh()
  return true
end

---Closes a roll once picks still in flight have had their grace: the order is final from then on, and
---only then can the host give.
---@param thisSession wowutils_rollSession
function private.scheduleClose(thisSession)
  C_Timer.After(math.max(0, thisSession.endsAt - GetTime()) + ns.reservesFormat.rollChoiceGrace, function()
    if session == thisSession then private.closeRoll() end
  end)
end

function private.closeRoll()
  if not session or session.closed then return end
  session.closed = true
  local sorted = ns.reservesFormat.SortedRolls(session)
  log("roll %s closed with %d roll(s)", session.id, #sorted)
  if not next(session.awarded) then
    local top = sorted[1]
    shared.sendChat({ top and sformat("Rolls closed for %s. Top: %s (%s)", session.itemLink, top.name, ns.reservesFormat.RollText(top))
      or sformat("Rolls closed for %s, nobody rolled.", session.itemLink) }, shared.groupChatType())
  end
  private.refresh()
end

---Stops counting rolls now, the roll closes after the grace.
function rolls.EndRoll()
  if not session or session.closed or GetTime() >= session.endsAt then return end
  session.endsAt = GetTime()
  private.scheduleClose(session)
  private.refresh()
end

---@return boolean
function rolls.CanGive()
  return session ~= nil and session.closed == true
end

---The host's flip (R49) on one roll.
---@param slug string
function rolls.FlipRoll(slug)
  if not session then return end
  local roll = ns.reservesFormat.FlipRoll(session, ns.reserves.GetActiveList(), slug, shared.rosterNames())
  if roll then
    log("host set '%s' to %s on roll %s", roll.name, roll.rollType, session.id)
    private.refresh()
  end
end

shared.handlers[types.rollChoice] = function(data, sender)
  local id, choice = strsplit("^", data, 2)
  if not (session and session.id == id and ns.reserves.IsHost()) then return end
  local member = private.member(sender)
  if not member then
    logOnce(sformat("choiceIgnored:%s:%s", session.id, sender), "ignored a pick from '%s', not exactly one member of the group", sender)
    return
  end
  local ok, reason = ns.reservesFormat.SetChoice(session, ns.reserves.GetActiveList(), member, choice, GetTime(), shared.rosterNames())
  if not ok then
    logOnce(sformat("choiceIgnored:%s:%s", session.id, member), "ignored '%s' from '%s' on roll %s: %s", tostring(choice), member, session.id, reason)
    return
  end
  private.refresh()
end
--#endregion

--#region raider
shared.handlers[types.rollStart] = function(data, sender)
  if ns.reserves.IsHost() then return end
  if not shared.isHostSender(sender) then
    logOnce("ignoredRoll:notHost:" .. sender, "ignored a roll from '%s', who isn't the host", sender)
    return
  end
  local id, itemId, seconds, itemLink = strsplit("^", data, 4)
  itemId = tonumber(itemId)
  if not (id and id:match("^%d+%-%d+$") and itemId and tonumber(seconds) and ns.reservesFormat.CleanItemLink(itemLink, itemId)) then
    logOnce("ignoredRoll:unreadable:" .. sender, "unreadable roll from '%s'", sender)
    return
  end
  local reserved = ns.reservesFormat.ReserveBonus(ns.reserves.GetActiveList(), itemId, ns.me.name, shared.rosterNames())
  offered = { id = id, itemId = itemId, itemLink = itemLink, endsAt = GetTime() + private.clampSeconds(seconds), reserved = reserved }
  logOnce("rollOffered", "first roll offered by '%s'", sender)
  if ns.gui and ns.gui.ShowRaiderRoll then ns.gui:ShowRaiderRoll() end
end

---A raider's button, the same server roll /roll does: SR and MS roll 1-100, OS rolls 1-99 (R78). MS tells
---the host, whatever our copy of the list says: the host's copy decides whether a 1-100 roll is SR, and
---it may have a reserve ours lacks.
---@param choice "SR"|"MS"|"OS"
---@return boolean ok
function rolls.Pick(choice)
  local roll = offered
  if not roll or roll.picked or GetTime() > roll.endsAt or not ns.reservesFormat.rollTypeRank[choice] then return false end
  if choice == "SR" and not roll.reserved then return false end
  local randomRoll = shared.api("RandomRoll")
  if not randomRoll then
    ns.print(choice == "OS" and "Type /roll 99, this client has no roll button." or "Type /roll, this client has no roll button.")
    return false
  end
  roll.picked = choice
  if choice == "MS" then
    ns.communication.SendGroupMessage(types.rollChoice, sformat("%s^MS", roll.id), { subKey = roll.id })
  end
  logOnce("rollPicked", "first roll button used: %s", choice)
  randomRoll(1, choice == "OS" and 99 or 100)
  return true
end
--#endregion

--#region awards
---@return number?
function private.instanceId()
  local getInstanceInfo = shared.api("GetInstanceInfo")
  if not getInstanceInfo then return nil end
  local _, instanceType, _, _, _, _, _, instanceId = getInstanceInfo()
  if instanceType == "none" or type(instanceId) ~= "number" or instanceId <= 0 then return nil end
  return instanceId
end

---The loot slot still holding the item, read live and skipping slots we already gave.
---@param itemId number
---@return number?
function private.lootSlotFor(itemId)
  local getLink = shared.api("GetLootSlotLink")
  if not getLink then return nil end
  for _, item in ipairs(lootItems) do
    if item.slot and item.itemId == itemId and not givenSlots[item.slot] then
      local link = getLink(item.slot)
      if link and tonumber(link:match("item:(%d+)")) == itemId then return item.slot end
    end
  end
  return nil
end

---Under master loot, hands the item to the winner from the open loot window (decision 22: the give and
---candidate APIs only when present). Every candidate is resolved to a group unit the way roll lines are,
---and only the candidate who is the winner's unit gets it. Anything ambiguous is refused, the host
---hands it over by hand. Without master loot the loot method or a trade hands it over.
---@param itemId number
---@param itemLink string
---@param winner string
---@param winnerUnit string?
---@return boolean given
function private.giveMasterLoot(itemId, itemLink, winner, winnerUnit)
  local ml = shared.masterLooterUnit()
  if not ml then
    logOnce("noMasterLoot", "not master loot, awards are handed over by the loot method or a trade")
    return false
  end
  if not (ml == "player" or shared.unitIsUnit("player", ml)) then return false end
  local getCandidate, give = shared.api("GetMasterLootCandidate"), shared.api("GiveMasterLoot")
  if not (getCandidate and give) then
    ns.print(sformat("Hand %s to %s yourself, this client has no master loot give.", itemLink, winner))
    return false
  end
  local slot = private.lootSlotFor(itemId)
  if not slot then
    log("item %d isn't in an open loot window, not given", itemId)
    ns.print(sformat("Open the loot to hand %s to %s, or trade it.", itemLink, winner))
    return false
  end
  local found
  for index = 1, 40 do
    local name = getCandidate(slot, index)
    local unit = name and winnerUnit and shared.resolveSender(name, true)
    if unit and shared.unitIsUnit(unit, winnerUnit) then
      found = index
      break
    end
  end
  if not found then
    log("'%s' isn't exactly one master loot candidate for slot %d, not given", winner, slot)
    ns.print(sformat("Couldn't tell which candidate is %s, hand %s over yourself.", winner, itemLink))
    return false
  end
  log("giving loot slot %d to candidate %d ('%s')", slot, found, winner)
  givenSlots[slot] = true
  give(slot, found)
  return true
end

---Writes one award (F4) to the log, tells the guild and the raid, and hands the item over under master loot.
---@param winner string
---@param winnerUnit string?
---@param rollType "SR"|"MS"|"OS"|"FREE"
---@param roll number?
---@param itemId number
---@param itemLink string
---@param bonus number?
---@return wowutils_award?
function private.award(winner, winnerUnit, rollType, roll, itemId, itemLink, bonus)
  local awards = WowUtilsDB.localData.awards
  local at = GetServerTime()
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
    log("award of item %d to '%s' not written: %s", itemId, winner, err)
    return nil
  end
  ns.reservesFormat.StoreAward(awards, award)
  private.recordPresence()
  ns.communication.SendAward(award.id, ns.json.Encode(ns.reservesFormat.AwardToWire(award)))
  log("awarded item %d to '%s' (%s), id %s", itemId, winner, rollType, award.id)
  local how = rollType == "FREE" and "free" or sformat("%s %d%s", rollType, roll, (bonus or 0) > 0 and sformat(" +%d", bonus) or "")
  shared.sendChat({ sformat("%s goes to %s (%s)", itemLink, winner, how) }, shared.groupChatType())
  private.giveMasterLoot(itemId, itemLink, winner, winnerUnit)
  return award
end

---Awards the closed roll's item to one roller.
---@param slug string
---@return wowutils_award?
function rolls.AwardRoll(slug)
  if not (session and session.closed and ns.reserves.IsHost()) then return nil end
  local roll = session.rolls[slug]
  if not roll or session.awarded[slug] then return nil end
  local _, unit = private.member(roll.name)
  local award = private.award(roll.name, unit, roll.rollType, roll.roll, session.itemId, session.itemLink, roll.bonus)
  if award then session.awarded[slug] = true end
  private.refresh()
  return award
end

---An award without a roll (FREE).
---@param winner string?
---@param itemLink string? the last roll's item when nil
---@return boolean ok
---@return string? message why not, for the player
function rolls.AwardFree(winner, itemLink)
  if not ns.reserves.IsHost() then
    return false, "Only the master looter, or the leader without master loot, awards items."
  end
  itemLink = itemLink or (session and session.itemLink)
  local itemId = itemLink and tonumber(itemLink:match("|Hitem:(%d+)"))
  if not itemId then return false, "Link the item: /wu sr free [item] Name" end
  if not winner or winner == "" then return false, "Target the player or name them: /wu sr free [item] Name" end
  local member, unit = private.member(winner)
  if not member then return false, sformat("%s isn't exactly one member of the group.", winner) end
  if not private.award(member, unit, "FREE", nil, itemId, itemLink) then
    return false, "That award couldn't be written, see /wu sr log."
  end
  if session and session.itemId == itemId then
    session.awarded[ns.helpers.NormalizeCharacterName(member)] = true
  end
  private.refresh()
  return true
end

---Stores an award a guildmate's host broadcast (R5, R77), once per id (R34), with the sender the game
---client named as heardFrom.
---@param data string the award's json
---@param sender string as CHAT_MSG_ADDON names them
---@param sourceId string? the partial GUID the message header names
function ns.reserves.OnGuildAward(data, sender, sourceId)
  local award, err = ns.reservesFormat.ParseAward((ns.json.Decode(data)))
  if not award then
    logOnce("ignoredAward:" .. sender, "ignored an award from '%s': %s", sender, err)
    return
  end
  local heardFrom = ns.helpers.NormalizeCharacterName(sender)
  if not heardFrom then return end
  -- the id starts with the loot master's GUID, which has to be the sender's own. the header can be
  -- written by anyone, so the client's name for that GUID is checked too when it knows it
  local guid = award.id:match("^(.-):")
  if not sourceId or guid ~= ns.mapping.ConvertPartialGuidToGuid(sourceId) then
    logOnce("ignoredAward:notTheirs:" .. sender, "ignored an award from '%s', its id names loot master %s", sender, guid)
    return
  end
  local getInfo = shared.api("GetPlayerInfoByGUID")
  local guidName = getInfo and select(6, getInfo(guid))
  if guidName and guidName ~= "" then
    if not ns.helpers.IsSameCharacterName(guidName, sender) then
      logOnce("ignoredAward:nameMismatch:" .. sender, "ignored an award: name check failed, the client names %s '%s' but the sender is '%s'", guid, guidName, sender)
      return
    end
    logOnce("awardNameCheck:ok:" .. guid, "award name check passed: the client names %s '%s', the sender is '%s'", guid, guidName, sender)
  else
    logOnce("awardNameCheck:unknown:" .. guid, "award name check skipped: the client doesn't know %s yet, the sender is '%s'", guid, sender)
  end
  local stored, reason, evicted = ns.reservesFormat.StoreHeardAward(WowUtilsDB.localData.awards, award, heardFrom, GetServerTime())
  if stored then
    log("stored award %s from '%s'%s", award.id, sender, evicted and sformat(", %s made room", evicted) or "")
  elseif reason ~= "already stored" then
    logOnce("awardRefused:" .. sender .. ":" .. (reason:gsub(",? its time %-?%d+$", "")), "an award from '%s' wasn't stored: %s", sender, reason)
  end
end
--#endregion

--#region loot window
---Called from the reserves loot window hook with every item in the open window.
---@param items {itemLink:string, sourceGuid:string?, slot:number?, quality:number?}[]
function rolls.OnLootWindow(items)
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
  -- the window comes up by itself for the host in a group with a list or under master loot, once per
  -- corpse: re-opening one doesn't bring it back. /wu sr roll opens it anytime
  if worthRolling and shared.inGroup() and ns.reserves.IsHost() and (list or shared.masterLooterUnit())
    and not (source and shownForSource[source]) and ns.gui and ns.gui.ShowRollWindow then
    if source then shownForSource[source] = true end
    ns.gui:ShowRollWindow()
  end
  private.refresh()
end

private.registerEvent("LOOT_CLOSED", function()
  lootItems = {}
  givenSlots = {}
  private.refresh()
end)

private.registerEvent("LOOT_SLOT_CLEARED", function(slot)
  if slot then givenSlots[slot] = nil end
end)
--#endregion

--#region results (F5)
---The WUR1: string for a list: our own awards (R77) and its presence record. Without a code, our awards
---made with no list active in the last 12 hours.
---@param code string?
---@return string str
---@return number count awards in it
function rolls.ResultsString(code)
  local localData = WowUtilsDB.localData
  local awards = ns.reservesFormat.SelectAwards(localData.awards, ns.me.guid, code, GetServerTime() - ns.reservesFormat.activeKeepTime)
  local results = ns.reservesFormat.BuildResults(awards, code, code and localData.presence[code] or nil)
  return ns.reservesFormat.EncodeResultsString(results), #awards
end

---"/wu sr results" for the active list, "/wu sr results CODE" for another, "/wu sr results none" for
---the awards made without a list.
---@param arg string?
function rolls.ShowResults(arg)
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
  local str, count = rolls.ResultsString(code)
  log("results string for '%s' with %d award(s)", tostring(code), count)
  ns.gui:ShowDetail(sformat("Results %s, %d award%s (tick Select text to copy)", code or "without a list", count, count == 1 and "" or "s"), str)
end
--#endregion

--#region commands
---"/wu sr roll [item] [seconds]" starts a roll, with no item it opens the window.
---@param rest string
function rolls.RollCommand(rest)
  local link, seconds = rest:match("^(|c.-|r)%s*(%d*)$")
  if not link then
    ns.gui:ShowRollWindow()
    return
  end
  local ok, message = rolls.StartRoll(link, seconds)
  if not ok then ns.print(message) end
end

---"/wu sr free [item] Name" awards without a roll, to the target when no name is given.
---@param rest string
function rolls.FreeCommand(rest)
  local link, name = rest:match("^(|c.-|r)%s*(.-)$")
  if not link then name = rest end
  if name == "" then name = shared.unitFullName("target") end
  local ok, message = rolls.AwardFree(name, link)
  if not ok then ns.print(message) end
end
--#endregion
