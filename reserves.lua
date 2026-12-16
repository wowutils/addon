---@class wowutilsPrivate
---@field reserves wowutils_reserves?

---@type string, wowutilsPrivate
local addon_name, ns = ...

if not ns.IsForever then return end
-- other files check `if ns.reserves` rather than the client, so reserves can reach retail by dropping
-- the line above

local sformat, tinsert, tconcat = string.format, table.insert, table.concat
local GetServerTime = GetServerTime

---@class wowutils_reserves
---@field lastVersionCheck {at:number, rows:{name:string, status:string, version:string?}[]}?
---@field rolls wowutils_reservesRolls
ns.reserves = {}
local private = {}
local types = ns.enums.addonMessagesTypes

---@class wowutils_reservesStore
---@field lists table<string, wowutils_reserveList> code -> list
---@field active wowutils_reserveActive?
---@field kept {code:string, at:number}? the list the host's first roll or award kept for the night
---@field log string[] the last lines of ns.reserves.Log

---@return wowutils_reservesStore
function private.store()
  return WowUtilsDB.localData.reserves
end

--#region log
-- the saved copy goes once the Forever loot APIs are confirmed in game. until then a real raid leaves a
-- trace without debug mode, /wu sr log shows it
---A line for the saved log, also printed in debug mode. Arguments are formatted like Debug.print.
---@param str string
function ns.reserves.Log(str, ...)
  local count = select("#", ...)
  local args = { ... }
  for i = 1, count do
    args[i] = tostring(args[i])
  end
  local ok, text = pcall(sformat, str, unpack(args, 1, count))
  if not ok then text = str end
  local log = private.store().log
  tinsert(log, sformat("%s %s", date("%m-%d %H:%M:%S"), text))
  while #log > ns.config.reservesLogSize do
    table.remove(log, 1)
  end
  ns.Debug.print("reserves: %s", text)
end

local onceLogged = {}
---Logs the first time a behaviour runs, so the log shows it fired without filling up
---@param key string
---@param str string
function ns.reserves.LogOnce(key, str, ...)
  if onceLogged[key] then return end
  onceLogged[key] = true
  ns.reserves.Log(str, ...)
end
--#end region

--#region group and host
---Units of everyone in our group, us included. "raidN" covers us inside a raid, "player" otherwise.
---@return string[]
function private.groupUnits()
  if not IsInGroup() then
    return { "player" }
  end
  local units = {}
  local count = GetNumGroupMembers()
  if IsInRaid() then
    for i = 1, count do
      tinsert(units, "raid" .. i)
    end
  else
    tinsert(units, "player")
    for i = 1, count - 1 do
      tinsert(units, "party" .. i)
    end
  end
  return units
end

---@return string[]
function ns.reserves.RosterNames()
  local names = {}
  for _, unit in ipairs(private.groupUnits()) do
    local name = ns.helpers.Forever_GetFullName(unit)
    if name then tinsert(names, name) end
  end
  return names
end

---The master looter's unit, when the loot method is master loot.
---@return string?
function ns.reserves.MasterLooterUnit()
  -- unverified on forever: classic era keeps the global, newer clients moved it to C_PartyInfo
  local getLootMethod = (C_PartyInfo and C_PartyInfo.GetLootMethod) or GetLootMethod
  if not getLootMethod then
    ns.reserves.LogOnce("missing:GetLootMethod", "no loot method lookup on this client")
    return nil
  end
  local method, partyMaster, raidMaster = getLootMethod()
  ns.reserves.LogOnce("lootMethod:" .. tostring(method), "loot method reads '%s', party master '%s', raid master '%s'", method, partyMaster, raidMaster)
  local masterEnum = Enum and Enum.LootMethod and (Enum.LootMethod.Masterlooter or Enum.LootMethod.MasterLooter)
  if method ~= "master" and (masterEnum == nil or method ~= masterEnum) then return nil end
  if raidMaster and IsInRaid() then return "raid" .. raidMaster end
  if partyMaster == 0 then return "player" end
  if partyMaster then return "party" .. partyMaster end
  return nil
end

---The one host of the group: the master looter under master loot, else the leader. Only the host
---announces drops, answers "!sr" and shares the list, so a raid never hears it twice. Alone, we are our
---own host, so a list can be tried out without a group.
---@return string? unit
function private.hostUnit()
  if not IsInGroup() then return "player" end
  local ml = ns.reserves.MasterLooterUnit()
  if ml then return ml end
  for _, unit in ipairs(private.groupUnits()) do
    if UnitIsGroupLeader(unit) then return unit end
  end
  return nil
end

---@return boolean
function ns.reserves.IsHost()
  local unit = private.hostUnit()
  return unit ~= nil and (unit == "player" or UnitIsUnit("player", unit))
end

---The group unit a sender name belongs to. How CHAT_MSG_ADDON and whispers spell a two part name on
---Forever isn't known yet, so this goes from strict to lenient and logs which way it got there:
---an exact name-surname match; a first name alone when exactly one member has it; else the client's
---own reading of the name as a unit.
---Strict callers (roll lines, roll picks, the master loot give) only take the first two: the client's
---own reading can't tell two members with one first name apart, and those paths decide who gets loot.
---@param name string?
---@param strict boolean?
---@return string? unit
function ns.reserves.ResolveSender(name, strict)
  local slug = ns.helpers.NormalizeCharacterName(name)
  if not slug then return nil end
  local first, rest = slug:match("^([^%-]+)%-?(.*)$")
  local exact, byFirstName = {}, {}
  local units = private.groupUnits()
  for _, unit in ipairs(units) do
    local unitSlug = ns.helpers.NormalizeCharacterName(ns.helpers.Forever_GetFullName(unit))
    if unitSlug == slug then
      tinsert(exact, unit)
    elseif unitSlug and rest == "" and unitSlug:match("^[^%-]+") == first then
      tinsert(byFirstName, unit)
    end
  end
  local unit, path
  if #exact == 1 then
    unit, path = exact[1], "exact name"
  elseif #exact == 0 and #byFirstName == 1 then
    unit, path = byFirstName[1], "first name"
  elseif strict then
    ns.reserves.LogOnce("unresolvedStrict:" .. slug, "'%s' doesn't name exactly one member of our group, refused", name)
    return nil
  else
    for _, candidate in ipairs(units) do
      if UnitIsUnit(name, candidate) then
        unit, path = candidate, "client"
        break
      end
    end
  end
  if unit then
    ns.reserves.LogOnce("resolve:" .. path .. ":" .. slug, "'%s' resolved to %s by %s", name, unit, path)
  else
    ns.reserves.LogOnce("unresolved:" .. slug, "'%s' isn't a member of our group (or two members share the name)", name)
  end
  return unit
end

---@param name string
---@return boolean
function ns.reserves.IsHostSender(name)
  local unit = ns.reserves.ResolveSender(name)
  local host = private.hostUnit()
  return unit ~= nil and host ~= nil and UnitIsUnit(unit, host)
end

---@return "RAID"|"PARTY"|nil
function ns.reserves.GroupChatType()
  if not IsInGroup() then return nil end
  return IsInRaid() and "RAID" or "PARTY"
end
--#end region

--#region lists
function private.refresh()
  if ns.gui and ns.gui.OnReservesChanged then ns.gui:OnReservesChanged() end
end

do
  -- every item tooltip asks for the active list, so the roster is read once per group change
  local rosterNames

  ---@return string? code
  function ns.reserves.GetActiveCode()
    local store = private.store()
    -- alone the roster is only us, which says nothing about which group's list is ours
    if IsInGroup() then
      rosterNames = rosterNames or ns.reserves.RosterNames()
    end
    return ns.reservesFormat.ResolveActiveCode(store.active, store.lists, GetServerTime(), IsInGroup() and rosterNames or nil, store.kept)
  end

  function private.forgetRoster()
    rosterNames = nil
  end
end

---Keeps the default list once the night's loot starts. The default follows who is in the raid, so
---while it forms it can move to another group's list, and one night's awards would end up split over
---two codes. The kept list only wins a tie, a list that starts later still takes over at its start.
---A pick the host made stays as it is.
function ns.reserves.KeepActive()
  local store = private.store()
  if ns.reservesFormat.IsActiveFresh(store.active, GetServerTime()) then return end
  local code = ns.reserves.GetActiveCode()
  if not code then return end
  if not (store.kept and store.kept.code == code) then
    ns.reserves.Log("kept list '%s' as the night's list", code)
  end
  store.kept = { code = code, at = GetServerTime() }
end

---@return wowutils_reserveList?
function ns.reserves.GetActiveList()
  local code = ns.reserves.GetActiveCode()
  return code and private.store().lists[code] or nil
end

---Whether we see every reserver on a hidden list: only as the host of a group. Alone we are our own
---host, which would show a raider everything from a full copy someone left on their PC.
---@return boolean
function ns.reserves.SeesHiddenReserves()
  return IsInGroup() and ns.reserves.IsHost()
end

---The active list as this player may see it. The host sees everything, on a hidden list everyone else
---sees their own reserves only.
---@return wowutils_reserveList?
function ns.reserves.GetVisibleList()
  local list = ns.reserves.GetActiveList()
  if not (list and list.hidden) or ns.reserves.SeesHiddenReserves() then return list end
  return ns.reservesFormat.OwnReservesOnly(list, ns.me.name, ns.reserves.RosterNames())
end

---@return table<string, wowutils_reserveList>
function ns.reserves.GetLists()
  return private.store().lists
end

---@param list wowutils_reserveList
---@param source "file"|"paste"|"share"
function private.storeList(list, source)
  list.source = source
  list.receivedAt = GetServerTime()
  private.store().lists[list.code] = list
  private.refresh()
end

---Lists from wowutils_data. The file is the source of truth for the lists it carries, so a file list
---it no longer carries is dropped. Pasted and shared lists are left alone.
---@param data table GetFullData()
function ns.reserves.ImportFromData(data)
  local lists, problems = ns.reservesFormat.ReadDataReserves(data)
  for _, problem in ipairs(problems) do
    ns.reserves.Log("skipped a list from the data file, %s", problem)
  end
  if not lists then
    ns.notifications.AddMessage("Update the WowUtils addon to read soft reserves from the WowUtils app.")
    return
  end
  local store = private.store()
  local incoming = {}
  for _, list in ipairs(lists) do
    incoming[list.code] = true
    private.storeList(list, "file")
  end
  for code, list in pairs(store.lists) do
    if list.source == "file" and not incoming[code] then
      store.lists[code] = nil -- clearing an existing key mid pairs() is fine
    end
  end
  ns.Debug.print("reserves: read %s list(s) from the data file", #lists)
end

---A pasted WUL1: string becomes the active list right away, a paste is a deliberate pick. For the host
---that also sends it to the raid.
---@param str string
---@return boolean ok
---@return string message shown to the player
function ns.reserves.ImportString(str)
  local list, err, cut = ns.reservesFormat.DecodeListString(str)
  if not list then
    return false, err or "That reserve list string is damaged."
  end
  if cut then ns.reserves.Log("pasted %s", cut) end
  private.storeList(list, "paste")
  ns.reserves.SetActive(list.code)
  local message = sformat("Imported %s with %d reserver%s.", list.code, #list.entries, #list.entries == 1 and "" or "s")
  local otherFaction = ns.reservesFormat.OtherFaction(list, (UnitFactionGroup("player")))
  if otherFaction then message = sformat("%s This list is for the %s.", message, otherFaction) end
  return true, message
end

---Our own pick. The host's pick goes to the raid, with the list itself following once.
---@param code string
function ns.reserves.SetActive(code)
  local store = private.store()
  if not store.lists[code] then return end
  store.active = { code = code, at = GetServerTime(), by = "self" }
  if ns.reserves.IsHost() then
    private.broadcastActive()
    private.shareList(code)
  end
  private.refresh()
end

---The host sends the active list to the raid again.
---@return boolean ok
---@return string message shown to the player
function ns.reserves.ShareActive()
  local code = ns.reserves.GetActiveCode()
  if not code then return false, "No reserve list is active." end
  if not ns.reserves.IsHost() then
    return false, "Only the master looter, or the leader without master loot, shares the active list."
  end
  if not IsInGroup() then return false, "Join a group to share the list." end
  private.broadcastActive()
  private.shareList(code)
  return true, sformat("Sharing %s with the group.", code)
end
--#end region

--#region raid messages
local shareInterval = 30 -- one whole list per code this often at most, a reload of half the raid asks many times

function private.broadcastActive()
  if not IsInGroup() then return end
  ns.communication.SendGroupMessage(types.reservesActive, function()
    local list = ns.reserves.GetActiveList()
    if not list then return nil end
    return ns.mapping.GetMsgData(ns.enums.context.reservesActive, list)
  end)
end

do
  local lastShared, pending = {}, {}
  ---The whole list to the raid. A call inside the interval sends once more when it ends, with the list
  ---as it is then, so a change made just after a share still goes out.
  ---@param code string
  function private.shareList(code)
    if not IsInGroup() or pending[code] then return end
    local wait = shareInterval - (GetTime() - (lastShared[code] or -shareInterval))
    if wait > 0 then
      pending[code] = true
      C_Timer.After(wait, function()
        pending[code] = nil
        private.shareList(code)
      end)
      return
    end
    lastShared[code] = GetTime()
    ns.communication.SendGroupMessage(types.reservesListShare, function()
      local list = private.store().lists[code]
      return list and ns.mapping.GetMsgData(ns.enums.context.reservesListShare, list) or nil
    end, { subKey = code })
  end
end

do
  local lastRequested, pending = {}, {}
  ---Asks the host for a list. A call inside the interval asks once more when it ends, unless the list
  ---arrived in the meantime.
  ---@param code string
  function private.requestList(code)
    if pending[code] then return end
    local wait = shareInterval - (GetTime() - (lastRequested[code] or -shareInterval))
    if wait > 0 then
      pending[code] = true
      local askedAt = GetServerTime()
      C_Timer.After(wait, function()
        pending[code] = nil
        local list = private.store().lists[code]
        if ns.reserves.GetActiveCode() ~= code or (list and (list.receivedAt or 0) >= askedAt) then return end
        private.requestList(code)
      end)
      return
    end
    lastRequested[code] = GetTime()
    ns.reserves.Log("asking the host for list '%s'", code)
    ns.communication.SendGroupMessage(types.reservesListRequest, ns.mapping.GetMsgData(ns.enums.context.reservesListRequest, code), { subKey = code })
  end
end

---@type table<string, fun(data:any, sender:string)>
local handlers = {}

---A handler for one group message type, called with what its parser in mapping.lua read.
---@param msgType wowutils_enums_addonMessageTypes
---@param handler fun(data:any, sender:string)
function ns.reserves.RegisterGroupHandler(msgType, handler)
  handlers[msgType] = handler
end

ns.reserves.RegisterGroupHandler(types.reservesActive, function(data, sender)
  local code = ns.reservesFormat.CleanCode(data.code)
  if not code then return end
  -- "ignored" lines are logged once per reason and sender, so someone spamming can't push the
  -- first raid's trace out of the log
  if ns.reserves.IsHost() then
    ns.reserves.LogOnce("ignoredActive:host:" .. sender, "ignored active list '%s' from '%s', we are the host", code, sender)
    return
  end
  if not ns.reserves.IsHostSender(sender) then
    ns.reserves.LogOnce("ignoredActive:notHost:" .. sender, "ignored active list '%s' from '%s', who isn't the host", code, sender)
    return
  end
  local store = private.store()
  store.active = { code = code, at = GetServerTime(), by = sender }
  local list = store.lists[code]
  if not list or (data.fingerprint and ns.reservesFormat.Fingerprint(list) ~= data.fingerprint) then
    private.requestList(code)
  end
  ns.reserves.Log("following list '%s' from '%s'", code, sender)
  private.refresh()
end)

ns.reserves.RegisterGroupHandler(types.reservesListShare, function(data, sender)
  local store = private.store()
  local active = store.active
  -- a share only fills in the list we follow, from the host we follow it from. the IsHost() part is
  -- defence in depth: IsHostSender below already turns away anyone but the host, and the host is us
  if ns.reserves.IsHost() or not active or active.by == "self" then
    ns.reserves.LogOnce("ignoredShare:notFollowing:" .. sender, "ignored a list from '%s', we don't follow anyone's list", sender)
    return
  end
  if ns.helpers.NormalizeCharacterName(sender) ~= ns.helpers.NormalizeCharacterName(active.by) or not ns.reserves.IsHostSender(sender) then
    ns.reserves.LogOnce("ignoredShare:notHost:" .. sender, "ignored a list from '%s', we follow '%s'", sender, active.by)
    return
  end
  local list, err, cut = ns.reservesFormat.ParseList(data)
  if not list then
    ns.reserves.LogOnce("ignoredShare:unreadable:" .. sender, "unreadable list from '%s': %s", sender, err)
    return
  end
  if list.code ~= active.code then
    ns.reserves.LogOnce("ignoredShare:otherCode:" .. sender, "ignored list '%s' from '%s', we follow '%s'", list.code, sender, active.code)
    return
  end
  if cut then ns.reserves.Log("shared %s", cut) end
  private.storeList(list, "share")
  ns.reserves.Log("received list '%s' from '%s' (%d reservers)", list.code, sender, #list.entries)
end)

ns.reserves.RegisterGroupHandler(types.reservesListRequest, function(data, sender)
  local code = ns.reservesFormat.CleanCode(data)
  if not code or not ns.reserves.IsHost() then return end
  if ns.reserves.GetActiveCode() ~= code then return end
  if not ns.reserves.ResolveSender(sender) then return end
  ns.reserves.Log("'%s' asked for list '%s'", sender, code)
  private.shareList(code)
end)

local pongInterval = 30 -- one answer per this many seconds, however often someone asks
do
  local lastPong = -pongInterval
  ns.reserves.RegisterGroupHandler(types.reservesVersionPing, function()
    if GetTime() - lastPong < pongInterval then return end
    lastPong = GetTime()
    ns.communication.SendGroupMessage(types.reservesVersionPong, function()
      return ns.mapping.GetMsgData(ns.enums.context.reservesVersionPong, {
        version = ns.version.versionStr,
        protocol = ns.reservesFormat.protocolVersion,
        name = ns.me.name,
      })
    end, { jitter = true })
  end)
end

do
  ---@type table<string, {version:string, protocol:number}>?
  local pending
  ---every answer heard, check or not: someone who answered a check moments ago stays quiet for
  ---pongInterval, so a second check counts their recent answer instead
  ---@type table<string, {version:string, protocol:number, at:number}>
  local heard = {}
  local checkTime = 15 -- replies are jittered up to 10 seconds

  ns.reserves.RegisterGroupHandler(types.reservesVersionPong, function(data, sender)
    -- the reply names its sender itself, how CHAT_MSG_ADDON spells a two part name isn't known yet
    local slug = ns.helpers.NormalizeCharacterName((data.name and data.name ~= "") and data.name or sender)
    if not slug then return end
    local reply = { version = data.version, protocol = data.protocol, at = GetTime() }
    heard[slug] = reply
    if pending then
      pending[slug] = reply
    end
  end)

  ---Asks the group who runs the addon. 1.0.12 and older drop group messages, so it never answers and shows as
  ---"no addon or an old one".
  ---@param report fun(text:string)? gets the summary once the replies are in
  ---@return boolean ok
  ---@return string message shown to the player
  function ns.reserves.StartVersionCheck(report)
    if not IsInGroup() then
      return false, "Join a group to check who runs the addon."
    end
    pending = {}
    for slug, reply in pairs(heard) do
      if GetTime() - reply.at < pongInterval then
        pending[slug] = reply
      else
        heard[slug] = nil -- clearing an existing key mid pairs() is fine
      end
    end
    pending[ns.helpers.NormalizeCharacterName(ns.me.name)] = { version = ns.version.versionStr, protocol = ns.reservesFormat.protocolVersion }
    ns.communication.SendGroupMessage(types.reservesVersionPing, ns.mapping.GetMsgData(ns.enums.context.reservesVersionPing))
    C_Timer.After(checkTime, function()
      local rows = ns.reservesFormat.SummarizeVersions(ns.reserves.RosterNames(), pending or {})
      pending = nil
      ns.reserves.lastVersionCheck = { at = GetServerTime(), rows = rows }
      local behind = {}
      for _, row in ipairs(rows) do
        if row.status ~= "ok" then tinsert(behind, row.name) end
      end
      ns.reserves.Log("version check: %d of %d without a current addon", #behind, #rows)
      if report then
        report(#behind == 0 and "Everyone in the group runs a WowUtils addon with soft reserves."
          or sformat("No addon or an old one (%d): %s", #behind, tconcat(behind, ", ")))
      end
      private.refresh()
    end)
    return true, sformat("Checking addon versions, results in %d seconds.", checkTime)
  end
end

---Entry point from the parsers in mapping.lua for the group message types.
---@param msgType wowutils_enums_addonMessageTypes
---@param data any what the parser read
---@param channel string
---@param sender string
function ns.reserves.OnGroupMessage(msgType, data, channel, sender)
  local handler = handlers[msgType]
  if not handler then return end
  ns.reserves.LogOnce("groupMessage:" .. msgType, "first '%s' message arrived on %s from '%s'", msgType, channel, sender)
  handler(data, sender)
end
--#end region

--#region chat
---@param itemId number
---@return string
function private.itemText(itemId)
  local getItemInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local link = getItemInfo and select(2, getItemInfo(itemId))
  return link or sformat("item %d", itemId)
end

do
  ---raid lines held while chat is restricted (encounters), sent once the restriction lifts. bounded:
  ---a long restriction keeps the newest lines and drops anything too old to still be about the loot
  ---on screen. whispers aren't held, the raider just asks again
  local held = {} -- {line:string, chatType:string, at:number}[]
  local maxHeld = 20
  local heldKeepTime = 60

  ---Chat through ChatThrottleLib, so our lines queue behind the raid's other addons instead of
  ---getting us disconnected. Alone there is no raid chat, the lines are printed for us only: that stands
  ---in for raid chat on purpose, so a host can try everything out alone (/wu sr test).
  ---@param lines string[]
  ---@param chatType "RAID"|"PARTY"|"WHISPER"|nil
  ---@param target string?
  function ns.reserves.SendChat(lines, chatType, target)
    if not chatType then
      for _, line in ipairs(lines) do
        ns.print(line)
      end
      return
    end
    if ns.restrictedAddonMessages then -- same rule the addon message queue follows
      if chatType == "WHISPER" then
        ns.reserves.LogOnce("chatDropped:whisper:" .. tostring(target), "chat is restricted, a whisper reply to '%s' was dropped", target)
        return
      end
      ns.reserves.LogOnce("chatHeld", "chat is restricted, holding %s lines until it lifts", chatType)
      for _, line in ipairs(lines) do
        tinsert(held, { line = line, chatType = chatType, at = GetTime() })
      end
      while #held > maxHeld do
        table.remove(held, 1)
      end
      return
    end
    local ctl = _G.ChatThrottleLib
    for _, line in ipairs(lines) do
      ns.reserves.LogOnce("chat:" .. chatType, "first %s chat line sent%s", chatType, target and (" to '" .. target .. "'") or "")
      ctl:SendChatMessage("NORMAL", "WowUtilsSR", line, chatType, nil, target)
    end
  end

  function ns.reserves.ChatRestrictionsLifted()
    local waiting = held
    held = {}
    for _, entry in ipairs(waiting) do
      if GetTime() - entry.at <= heldKeepTime then
        ns.reserves.SendChat({ entry.line }, entry.chatType)
      end
    end
  end
end

do
  local announced = {} -- per session, a re-opened corpse fires LOOT_READY again
  ---Called from the LOOT_READY loop in randomThings.lua with every item in the window.
  ---@param items {itemLink:string, sourceGuid:string?, slot:number?, quality:number?}[]
  function ns.reserves.OnLootWindow(items)
    if ns.reserves.rolls then
      ns.reserves.rolls.OnLootWindow(items)
    end
    if not ns.reserves.IsHost() then return end
    local list = ns.reserves.GetActiveList()
    if not list then return end
    local fresh = {}
    local inWindow = {} -- without a source guid there is nothing to remember a corpse by
    for _, item in ipairs(items) do
      local itemId = item.itemLink and tonumber(item.itemLink:match("item:(%d+)"))
      if itemId then
        local seen = item.sourceGuid and announced or inWindow
        local key = sformat("%s:%d", item.sourceGuid or "", itemId)
        if not seen[key] then
          seen[key] = true
          tinsert(fresh, { itemId = itemId, itemLink = item.itemLink })
        end
      end
    end
    -- alone the roster is only us, which would hide every reserver from a host trying a list out
    local lines = ns.reservesFormat.BuildAnnounceLines(list, fresh, IsInGroup() and ns.reserves.RosterNames() or nil)
    if #lines == 0 then return end
    ns.reserves.LogOnce("announce", "announcing reserved drops (%d line(s))", #lines)
    ns.reserves.SendChat(lines, ns.reserves.GroupChatType())
  end
end

do
  local lastAnswered = {} -- slug -> GetTime(), a whisper macro can't turn us into a spam relay
  local cooldown = 10
  function ns.reserves.CHAT_MSG_WHISPER(text, sender)
    if issecretvalue(text) or issecretvalue(sender) then return end
    if type(text) ~= "string" or not text:lower():match("^%s*!sr%s*$") then return end
    local slug = ns.helpers.NormalizeCharacterName(sender)
    if not slug then return end
    -- strangers get nothing, only our own group. a whisper to ourselves is answered too, that's how
    -- the reply is tried out alone
    if not ns.reserves.IsHost() then return end
    local isSelf = slug == ns.helpers.NormalizeCharacterName(ns.me.name)
    if not isSelf and not (IsInGroup() and ns.reserves.ResolveSender(sender)) then return end
    if GetTime() - (lastAnswered[slug] or -cooldown) < cooldown then return end
    lastAnswered[slug] = GetTime()
    ns.reserves.LogOnce("whisper", "answering !sr from '%s'", sender)
    ns.reserves.SendChat(ns.reservesFormat.BuildSrReply(ns.reserves.GetActiveList(), sender, private.itemText, ns.reserves.RosterNames()), "WHISPER", sender)
  end
end

---Posts the raid members who reserved nothing on the active list.
---@return boolean ok
---@return string? message shown to the player when nothing was posted
function ns.reserves.PostMissing()
  local list = ns.reserves.GetActiveList()
  if not list then
    return false, "No reserve list is active."
  end
  -- on a hidden list only the host of a group knows who reserved
  if list.hidden and not ns.reserves.SeesHiddenReserves() then
    return false, "Only the raid leader sees who reserved on this list."
  end
  local missing = ns.reservesFormat.FindMissing(list, ns.reserves.RosterNames())
  if #missing == 0 then
    return false, sformat("Everyone in the group has a reserve on %s.", list.code)
  end
  ns.reserves.SendChat(ns.reservesFormat.PackChatLines(sformat("No reserve yet on %s (%d): ", list.code, #missing), missing), ns.reserves.GroupChatType())
  return true
end
--#end region

--#region tooltip
---@param tooltip GameTooltip
---@param itemId number?
function private.addTooltipLines(tooltip, itemId)
  if not itemId then return end
  local list = ns.reserves.GetVisibleList()
  if not list then return end
  local soft, hard = ns.reservesFormat.GetItemReserves(list, itemId)
  if #soft == 0 and #hard == 0 then return end
  ns.reserves.LogOnce("tooltip", "tooltip shows reserves for item %s", itemId)
  tooltip:AddLine(sformat("Soft reserves (%s)", list.code), 0.22, 0.70, 0.44)
  ns.helpers.AddTooltipSeparator(tooltip)
  for _, reserver in ipairs(soft) do
    local color = reserver.class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[reserver.class]
    local r, g, b = 1, 1, 1
    if color then r, g, b = color.r, color.g, color.b end
    tooltip:AddDoubleLine(reserver.name, reserver.bonus > 0 and sformat("+%d", reserver.bonus) or " ", r, g, b, 1, 0.82, 0)
  end
  for _, h in ipairs(hard) do
    local text = h["for"] and sformat("Hard reserve: %s", h["for"]) or "Hard reserve"
    tooltip:AddLine(h.note and sformat("%s (%s)", text, h.note) or text, 1, 0.5, 0.25, true)
  end
end

-- unverified on forever: newer clients route every tooltip through TooltipDataProcessor, older ones fire
-- OnTooltipSetItem, so take whichever exists
if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum.TooltipDataType then
  TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip, data)
    if tooltip.AddLine then
      private.addTooltipLines(tooltip, data and data.id)
    end
  end)
  ns.reserves.Log("item tooltips hooked through TooltipDataProcessor")
elseif GameTooltip and GameTooltip:HasScript("OnTooltipSetItem") then
  local function onSetItem(tooltip)
    local _, link = tooltip:GetItem()
    private.addTooltipLines(tooltip, link and tonumber(link:match("item:(%d+)")))
  end
  for _, tooltip in ipairs({ GameTooltip, ItemRefTooltip }) do
    tooltip:HookScript("OnTooltipSetItem", onSetItem)
  end
  ns.reserves.Log("item tooltips hooked through OnTooltipSetItem")
else
  ns.reserves.Log("no item tooltip hook on this client, tooltips won't show reserves")
end
--#end region

--#region raid start
-- the host repeats the active code when the group changes, so someone joining late gets the list too
do
  local lastBroadcast = 0
  local pendingTimer
  function private.groupChanged()
    if not (IsInGroup() and ns.reserves.IsHost() and ns.reserves.GetActiveList()) then return end
    if pendingTimer then return end
    -- roster updates come in bursts while a raid forms, answer the burst once
    local wait = math.max(5, 30 - (GetTime() - lastBroadcast))
    pendingTimer = C_Timer.NewTimer(wait, function()
      pendingTimer = nil
      lastBroadcast = GetTime()
      if IsInGroup() and ns.reserves.IsHost() then
        private.broadcastActive()
      end
    end)
  end
end

function ns.reserves.GROUP_ROSTER_UPDATE()
  private.forgetRoster()
  private.groupChanged()
end

ns.DealAfterLoadingScreen("reservesStart", function()
  -- a reload mid raid: the host tells the raid again, a raider asks for a list it is missing
  local store = private.store()
  ns.reservesFormat.PruneLists(store.lists, GetServerTime())
  if not IsInGroup() then return end
  if ns.reserves.IsHost() then
    private.groupChanged()
  elseif store.active and store.active.by ~= "self" then
    local code = ns.reserves.GetActiveCode()
    if code and not store.lists[code] then
      private.requestList(code)
    end
  end
end)
--#end region

---"/wu sr ..." commands, the rest of /wu opens the window
---@param args string everything after "sr"
function ns.reserves.SlashCommand(args)
  args = (args or ""):gsub("^%s+", ""):gsub("%s+$", "")
  local command, rest = args:match("^(%S*)%s*(.-)$")
  command = command:lower()
  if command == "missing" then
    local ok, message = ns.reserves.PostMissing()
    if not ok then ns.print(message) end
  elseif command == "versions" then
    local _, message = ns.reserves.StartVersionCheck(ns.print)
    ns.print(message)
  elseif command == "share" then
    local _, message = ns.reserves.ShareActive()
    ns.print(message)
  elseif command == "test" then
    -- the "!sr" answer for a name (default: us), printed instead of whispered
    local name = rest ~= "" and rest or ns.me.name
    ns.reserves.SendChat(ns.reservesFormat.BuildSrReply(ns.reserves.GetVisibleList(), name, private.itemText, ns.reserves.RosterNames()), nil)
  elseif command == "log" then
    local lines = private.store().log
    ns.gui:ShowDetail("Soft reserve log", #lines > 0 and tconcat(lines, "\n") or "Nothing logged yet.")
  elseif command == "roll" then
    ns.reserves.rolls.RollCommand(rest)
  elseif command == "free" then
    ns.reserves.rolls.FreeCommand(rest)
  elseif command == "results" then
    ns.reserves.rolls.ShowResults(rest ~= "" and rest or nil)
  elseif command == "undo" then
    ns.reserves.rolls.UndoCommand()
  else
    ns.gui:ShowReserves()
  end
end
