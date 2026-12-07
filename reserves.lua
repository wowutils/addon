---@class wowutilsPrivate
---@field reserves wowutils_reserves?

---@type string, wowutilsPrivate
local addon_name, ns = ...

-- Soft reserves in game (package A1): imported and pasted lists, the host's active list and its raid
-- share, the item tooltip, the drop announce, "!sr" whispers, "/wu sr missing" and the raid version
-- check. The formats and every rule that only reads them live in reservesFormat.lua, rolls and awards in
-- reservesRolls.lua.
--
-- Most of the client API used here has never been called by this addon on Forever. Each such call is
-- made only when the function exists, and what was detected or done first goes to a small saved log
-- (/wu sr log) as well as the debug print, so the first real raid leaves a trace without debug mode.
--
-- Raid messages come from anyone in the group, so nothing a message says is trusted on its own: the
-- active list is followed only from the host, a list share is stored only from the host we follow,
-- and the host itself never takes a list from the raid.

if not ns.IsForever then return end -- soft reserves are a Forever feature

local sformat, tinsert, tconcat = string.format, table.insert, table.concat
local GetServerTime = GetServerTime

---@class wowutils_reserves
---@field lastVersionCheck {at:number, rows:{name:string, status:string, version:string?}[]}?
ns.reserves = {}
local private = {}

---@class wowutils_reservesStore
---@field lists table<string, wowutils_reserveList> code -> list
---@field active wowutils_reserveActive?

---@return wowutils_reservesStore
function private.store()
  return WowUtilsDB.localData.reserves
end

--#region log (R68)
local logSize = 200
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
  local localData = WowUtilsDB.localData
  if not localData.softresLog then localData.softresLog = {} end
  local log = localData.softresLog
  tinsert(log, sformat("%s %s", date("%m-%d %H:%M:%S"), text))
  while #log > logSize do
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
local log, logOnce = ns.reserves.Log, ns.reserves.LogOnce
--#endregion

--#region runtime detection
---every client lookup goes through here, so a missing function is logged once instead of erroring in a raid
---@param path string dotted global path, "C_PartyInfo.GetLootMethod"
---@return function?
function private.api(path)
  local value = _G
  for part in path:gmatch("[^%.]+") do
    value = type(value) == "table" and value[part] or nil
  end
  if type(value) ~= "function" then
    logOnce("missing:" .. path, "'%s' doesn't exist on this client", path)
    return nil
  end
  return value
end

---@return boolean
function private.inGroup()
  local isInGroup = private.api("IsInGroup")
  return isInGroup and isInGroup() and true or false
end

---@return boolean
function private.inRaid()
  local isInRaid = private.api("IsInRaid")
  return isInRaid and isInRaid() and true or false
end

---@param a string
---@param b string
---@return boolean
function private.unitIsUnit(a, b)
  local isUnit = private.api("UnitIsUnit")
  return isUnit and isUnit(a, b) and true or false
end
--#endregion

--#region group and host
---Units of everyone in our group, us included. "raidN" covers us inside a raid, "player" otherwise.
---@return string[]
function private.groupUnits()
  local units = {}
  if not private.inGroup() then
    return { "player" }
  end
  local GetNumGroupMembers = private.api("GetNumGroupMembers")
  local count = GetNumGroupMembers and GetNumGroupMembers() or 0
  if private.inRaid() then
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

---"Name Surname" of a unit. UnitName answers first name and surname on Forever, the same pair
---Forever_GetFullName joins for the player.
---@param unit string
---@return string?
function private.unitFullName(unit)
  local first, last = UnitName(unit)
  if not first or first == UNKNOWNOBJECT then return nil end
  if last and last ~= "" then
    return first .. " " .. last
  end
  return first
end

---@return string[]
function private.rosterNames()
  local names = {}
  for _, unit in ipairs(private.groupUnits()) do
    local name = private.unitFullName(unit)
    if name then tinsert(names, name) end
  end
  return names
end

---The master looter's unit, when the loot method is master loot.
---@return string?
function private.masterLooterUnit()
  -- classic era keeps the global, newer clients moved it to C_PartyInfo
  local getLootMethod = (C_PartyInfo and type(C_PartyInfo.GetLootMethod) == "function" and C_PartyInfo.GetLootMethod)
    or private.api("GetLootMethod")
  if not getLootMethod then return nil end
  local method, partyMaster, raidMaster = getLootMethod()
  logOnce("lootMethod:" .. tostring(method), "loot method reads '%s', party master '%s', raid master '%s'", method, partyMaster, raidMaster)
  local masterEnum = Enum and Enum.LootMethod and (Enum.LootMethod.Masterlooter or Enum.LootMethod.MasterLooter)
  if method ~= "master" and (masterEnum == nil or method ~= masterEnum) then return nil end
  if raidMaster and private.inRaid() then return "raid" .. raidMaster end
  if partyMaster == 0 then return "player" end
  if partyMaster then return "party" .. partyMaster end
  return nil
end

---The one host of the group: the master looter under master loot, else the leader (R50). Only the
---host announces drops, answers "!sr" and shares the list, so a raid never hears it twice. Alone, we
---are our own host, so a list can be tried out without a group.
---@return string? unit
function private.hostUnit()
  if not private.inGroup() then return "player" end
  local ml = private.masterLooterUnit()
  if ml then return ml end
  local isLeader = private.api("UnitIsGroupLeader")
  if not isLeader then return nil end
  for _, unit in ipairs(private.groupUnits()) do
    if isLeader(unit) then return unit end
  end
  return nil
end

---@return boolean
function ns.reserves.IsHost()
  local unit = private.hostUnit()
  return unit ~= nil and (unit == "player" or private.unitIsUnit("player", unit))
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
function private.resolveSender(name, strict)
  local slug = ns.helpers.NormalizeCharacterName(name)
  if not slug then return nil end
  local first, rest = slug:match("^([^%-]+)%-?(.*)$")
  local exact, byFirstName = {}, {}
  local units = private.groupUnits()
  for _, unit in ipairs(units) do
    local unitSlug = ns.helpers.NormalizeCharacterName(private.unitFullName(unit))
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
    logOnce("unresolvedStrict:" .. slug, "'%s' doesn't name exactly one member of our group, refused", name)
    return nil
  else
    for _, candidate in ipairs(units) do
      if private.unitIsUnit(name, candidate) then
        unit, path = candidate, "client"
        break
      end
    end
  end
  if unit then
    logOnce("resolve:" .. path .. ":" .. slug, "'%s' resolved to %s by %s", name, unit, path)
  else
    logOnce("unresolved:" .. slug, "'%s' isn't a member of our group (or two members share the name)", name)
  end
  return unit
end

---@param name string
---@return boolean
function private.isHostSender(name)
  local unit = private.resolveSender(name)
  local host = private.hostUnit()
  return unit ~= nil and host ~= nil and private.unitIsUnit(unit, host)
end

---@return "RAID"|"PARTY"|nil
function private.groupChatType()
  if not private.inGroup() then return nil end
  return private.inRaid() and "RAID" or "PARTY"
end
--#endregion

--#region lists
---@return string? code
function ns.reserves.GetActiveCode()
  local store = private.store()
  return ns.reservesFormat.ResolveActiveCode(store.active, store.lists, GetServerTime())
end

---@return wowutils_reserveList?
function ns.reserves.GetActiveList()
  local code = ns.reserves.GetActiveCode()
  return code and private.store().lists[code] or nil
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
  if ns.gui and ns.gui.OnReservesChanged then ns.gui:OnReservesChanged() end
end

---Lists from wowutils_data. The file is the source of truth for the lists it carries, so a file list
---it no longer carries is dropped. Pasted and shared lists are left alone.
---@param data table GetFullData()
function ns.reserves.ImportFromData(data)
  local lists, problems = ns.reservesFormat.ReadDataReserves(data)
  for _, problem in ipairs(problems) do
    log("skipped a list from the data file, %s", problem)
  end
  if not lists then
    ns.print("Update the WowUtils addon to read soft reserves from the WowUtils app.")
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
  if cut then log("pasted %s", cut) end
  private.storeList(list, "paste")
  ns.reserves.SetActive(list.code)
  return true, sformat("Imported %s with %d reserver%s.", list.code, #list.entries, #list.entries == 1 and "" or "s")
end

---Our own pick. The host's pick goes to the raid, with the list itself following once (R50, R51).
---@param code string
function ns.reserves.SetActive(code)
  local store = private.store()
  if not store.lists[code] then return end
  store.active = { code = code, at = GetServerTime(), by = "self" }
  if ns.reserves.IsHost() then
    private.broadcastActive()
    private.shareList(code)
  end
  if ns.gui and ns.gui.OnReservesChanged then ns.gui:OnReservesChanged() end
end
--#endregion

--#region raid messages
local types = ns.enums.addonMessagesTypes

function private.broadcastActive()
  if not private.inGroup() then return end
  ns.communication.SendGroupMessage(types.reservesActive, function()
    local list = ns.reserves.GetActiveList()
    if not list then return nil end
    return sformat("%s^%s", list.code, ns.reservesFormat.Fingerprint(list))
  end)
end

do
  local lastShared = {}
  ---The whole list to the raid, once per request burst: a reload of half the raid asks many times.
  ---@param code string
  function private.shareList(code)
    if not private.inGroup() then return end
    if GetTime() - (lastShared[code] or -60) < 30 then return end
    lastShared[code] = GetTime()
    ns.communication.SendGroupMessage(types.reservesListShare, function()
      local list = private.store().lists[code]
      return list and ns.reservesFormat.EncodeListShare(list) or nil
    end, { subKey = code })
  end
end

do
  local lastRequested = {}
  ---@param code string
  function private.requestList(code)
    if GetTime() - (lastRequested[code] or -60) < 30 then return end
    lastRequested[code] = GetTime()
    log("asking the host for list '%s'", code)
    ns.communication.SendGroupMessage(types.reservesListRequest, code, { subKey = code })
  end
end

---@type table<string, fun(data:string, sender:string)>
local handlers = {}
private.handlers = handlers -- reservesRolls.lua adds the roll types

handlers[types.reservesActive] = function(data, sender)
  local rawCode, fingerprint = strsplit("^", data, 2)
  local code = ns.reservesFormat.CleanCode(rawCode)
  if not code then return end
  -- "ignored" lines are logged once per reason and sender, so someone spamming can't push the
  -- first raid's trace out of the 200 line log
  if ns.reserves.IsHost() then
    logOnce("ignoredActive:host:" .. sender, "ignored active list '%s' from '%s', we are the host", code, sender)
    return
  end
  if not private.isHostSender(sender) then
    logOnce("ignoredActive:notHost:" .. sender, "ignored active list '%s' from '%s', who isn't the host", code, sender)
    return
  end
  local store = private.store()
  store.active = { code = code, at = GetServerTime(), by = sender }
  local list = store.lists[code]
  if not list or (fingerprint and ns.reservesFormat.Fingerprint(list) ~= fingerprint) then
    private.requestList(code)
  end
  log("following list '%s' from '%s'", code, sender)
  if ns.gui and ns.gui.OnReservesChanged then ns.gui:OnReservesChanged() end
end

handlers[types.reservesListShare] = function(data, sender)
  local store = private.store()
  local active = store.active
  -- a share only fills in the list we follow, from the host we follow it from. the IsHost() part is
  -- defence in depth: isHostSender below already turns away anyone but the host, and the host is us
  if ns.reserves.IsHost() or not active or active.by == "self" then
    logOnce("ignoredShare:notFollowing:" .. sender, "ignored a list from '%s', we don't follow anyone's list", sender)
    return
  end
  if ns.helpers.NormalizeCharacterName(sender) ~= ns.helpers.NormalizeCharacterName(active.by) or not private.isHostSender(sender) then
    logOnce("ignoredShare:notHost:" .. sender, "ignored a list from '%s', we follow '%s'", sender, active.by)
    return
  end
  local list, err, cut = ns.reservesFormat.DecodeListShare(data)
  if not list then
    logOnce("ignoredShare:unreadable:" .. sender, "unreadable list from '%s': %s", sender, err)
    return
  end
  if list.code ~= active.code then
    logOnce("ignoredShare:otherCode:" .. sender, "ignored list '%s' from '%s', we follow '%s'", list.code, sender, active.code)
    return
  end
  if cut then log("shared %s", cut) end
  private.storeList(list, "share")
  log("received list '%s' from '%s' (%d reservers)", list.code, sender, #list.entries)
end

handlers[types.reservesListRequest] = function(data, sender)
  local code = ns.reservesFormat.CleanCode(data)
  if not code or not ns.reserves.IsHost() then return end
  if ns.reserves.GetActiveCode() ~= code then return end
  if not private.resolveSender(sender) then return end
  log("'%s' asked for list '%s'", sender, code)
  private.shareList(code)
end

do
  local lastPong = -60
  handlers[types.versionPing] = function(data, sender)
    -- one answer per 30 seconds, however often someone asks
    if GetTime() - lastPong < 30 then return end
    lastPong = GetTime()
    ns.communication.SendGroupMessage(types.versionPong, function()
      return sformat("%s^%d^%s", ns.version.versionStr, ns.reservesFormat.protocolVersion, ns.me.name)
    end, { jitter = true })
  end
end

do
  ---@type table<string, {version:string, protocol:number}>?
  local pending
  ---every answer heard, check or not: someone who answered a check moments ago stays quiet for 30
  ---seconds (versionPing), so a second check counts their recent answer instead
  ---@type table<string, {version:string, protocol:number, at:number}>
  local heard = {}
  ns.reserves.heardReplies = heard -- read by the specs, the prune in StartVersionCheck keeps it small
  local checkTime = 15 -- replies are jittered up to 10 seconds
  local heardKeepTime = 30 -- the reply limit in versionPing

  handlers[types.versionPong] = function(data, sender)
    local version, protocol, name = strsplit("^", data, 3)
    -- the reply names its sender itself, how CHAT_MSG_ADDON spells a two part name isn't known yet
    local slug = ns.helpers.NormalizeCharacterName((name and name ~= "") and name or sender)
    if not slug then return end
    local reply = { version = version, protocol = tonumber(protocol) or 0, at = GetTime() }
    heard[slug] = reply
    if pending then
      pending[slug] = reply
    end
  end

  ---Asks the group who runs the addon. 1.0.11 drops group messages, so it never answers and shows
  ---as "no addon or an old one" (R16, R49).
  function ns.reserves.StartVersionCheck()
    if not private.inGroup() then
      ns.print("Join a group to check who runs the addon.")
      return
    end
    pending = {}
    for slug, reply in pairs(heard) do
      if GetTime() - reply.at < heardKeepTime then
        pending[slug] = reply
      else
        heard[slug] = nil -- clearing an existing key mid pairs() is fine
      end
    end
    pending[ns.helpers.NormalizeCharacterName(ns.me.name)] = { version = ns.version.versionStr, protocol = ns.reservesFormat.protocolVersion }
    ns.communication.SendGroupMessage(types.versionPing, "?")
    ns.print(sformat("Checking addon versions, results in %d seconds.", checkTime))
    C_Timer.After(checkTime, function()
      local rows = ns.reservesFormat.SummarizeVersions(private.rosterNames(), pending or {})
      pending = nil
      ns.reserves.lastVersionCheck = { at = GetServerTime(), rows = rows }
      local behind = {}
      for _, row in ipairs(rows) do
        if row.status ~= "ok" then tinsert(behind, row.name) end
      end
      log("version check: %d of %d without a current addon", #behind, #rows)
      if #behind == 0 then
        ns.print("Everyone in the group runs a WowUtils addon with soft reserves.")
      else
        ns.print(sformat("No addon or an old one (%d): %s", #behind, tconcat(behind, ", ")))
      end
      if ns.gui and ns.gui.OnReservesChanged then ns.gui:OnReservesChanged() end
    end)
  end
end

---Entry point from communication.lua for the group message types.
---@param msgType string
---@param data string
---@param channel string
---@param sender string
function ns.reserves.OnGroupMessage(msgType, data, channel, sender)
  local handler = handlers[msgType]
  if not handler then return end
  logOnce("groupMessage:" .. msgType, "first '%s' message arrived on %s from '%s'", msgType, channel, sender)
  handler(data, sender)
end
--#endregion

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
  ---getting us disconnected. Alone there is no raid chat, the lines are printed for us only.
  ---@param lines string[]
  ---@param chatType "RAID"|"PARTY"|"WHISPER"|nil
  ---@param target string?
  function private.sendChat(lines, chatType, target)
    if not chatType then
      for _, line in ipairs(lines) do
        ns.print(line)
      end
      return
    end
    if ns.restrictedAddonMessages then -- same rule the addon message queue follows
      if chatType == "WHISPER" then
        logOnce("chatDropped:whisper:" .. tostring(target), "chat is restricted, a whisper reply to '%s' was dropped", target)
        return
      end
      logOnce("chatHeld", "chat is restricted, holding %s lines until it lifts", chatType)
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
      logOnce("chat:" .. chatType, "first %s chat line sent%s", chatType, target and (" to '" .. target .. "'") or "")
      ctl:SendChatMessage("NORMAL", "WowUtilsSR", line, chatType, nil, target)
    end
  end

  function ns.reserves.ChatRestrictionsLifted()
    local waiting = held
    held = {}
    for _, entry in ipairs(waiting) do
      if GetTime() - entry.at <= heldKeepTime then
        private.sendChat({ entry.line }, entry.chatType)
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
    local lines = ns.reservesFormat.BuildAnnounceLines(list, fresh)
    if #lines == 0 then return end
    logOnce("announce", "announcing reserved drops (%d line(s))", #lines)
    private.sendChat(lines, private.groupChatType())
  end
end

do
  local lastAnswered = {} -- slug -> GetTime(), a whisper macro can't turn us into a spam relay
  local cooldown = 10
  ns.events.eventFrame:RegisterEvent("CHAT_MSG_WHISPER")
  function ns.events.CHAT_MSG_WHISPER(text, sender)
    if issecretvalue and (issecretvalue(text) or issecretvalue(sender)) then return end
    if type(text) ~= "string" or not text:lower():match("^%s*!sr%s*$") then return end
    local slug = ns.helpers.NormalizeCharacterName(sender)
    if not slug then return end
    -- strangers get nothing, only our own group. a whisper to ourselves is answered too, that's how
    -- the reply is tried out alone
    if not ns.reserves.IsHost() then return end
    local isSelf = slug == ns.helpers.NormalizeCharacterName(ns.me.name)
    if not isSelf and not (private.inGroup() and private.resolveSender(sender)) then return end
    if GetTime() - (lastAnswered[slug] or -cooldown) < cooldown then return end
    lastAnswered[slug] = GetTime()
    logOnce("whisper", "answering !sr from '%s'", sender)
    private.sendChat(ns.reservesFormat.BuildSrReply(ns.reserves.GetActiveList(), sender, private.itemText, private.rosterNames()), "WHISPER", sender)
  end
end

---Posts the raid members who reserved nothing on the active list.
function ns.reserves.PostMissing()
  local list = ns.reserves.GetActiveList()
  if not list then
    ns.print("No reserve list is active.")
    return
  end
  local missing = ns.reservesFormat.FindMissing(list, private.rosterNames())
  if #missing == 0 then
    ns.print(sformat("Everyone in the group has a reserve on %s.", list.code))
    return
  end
  private.sendChat(ns.reservesFormat.PackChatLines(sformat("No reserve yet on %s (%d): ", list.code, #missing), missing), private.groupChatType())
end
--#endregion

--#region tooltip
---@param tooltip GameTooltip
---@param itemId number?
function private.addTooltipLines(tooltip, itemId)
  if not itemId then return end
  local list = ns.reserves.GetActiveList()
  if not list then return end
  local soft, hard = ns.reservesFormat.GetItemReserves(list, itemId)
  if #soft == 0 and #hard == 0 then return end
  logOnce("tooltip", "tooltip shows reserves for item %s", itemId)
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

-- newer clients route every tooltip through TooltipDataProcessor, older ones fire OnTooltipSetItem.
-- which one Forever offers isn't known up front, so take whichever exists
if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum.TooltipDataType then
  TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip, data)
    if tooltip.AddLine then
      private.addTooltipLines(tooltip, data and data.id)
    end
  end)
  log("item tooltips hooked through TooltipDataProcessor")
elseif GameTooltip and GameTooltip:HasScript("OnTooltipSetItem") then
  local function onSetItem(tooltip)
    local _, link = tooltip:GetItem()
    private.addTooltipLines(tooltip, link and tonumber(link:match("item:(%d+)")))
  end
  for _, tooltip in ipairs({ GameTooltip, ItemRefTooltip }) do
    tooltip:HookScript("OnTooltipSetItem", onSetItem)
  end
  log("item tooltips hooked through OnTooltipSetItem")
else
  log("no item tooltip hook on this client, tooltips won't show reserves")
end
--#endregion

--#region raid start
-- the host repeats the active code when the group changes, so someone joining late gets the list too
do
  local lastBroadcast = 0
  local pendingTimer
  function private.groupChanged()
    if not (private.inGroup() and ns.reserves.IsHost() and ns.reserves.GetActiveList()) then return end
    if pendingTimer then return end
    -- roster updates come in bursts while a raid forms, answer the burst once
    local wait = math.max(5, 30 - (GetTime() - lastBroadcast))
    pendingTimer = C_Timer.NewTimer(wait, function()
      pendingTimer = nil
      lastBroadcast = GetTime()
      if private.inGroup() and ns.reserves.IsHost() then
        private.broadcastActive()
      end
    end)
  end
end

if private.api("GetNumGroupMembers") then
  ns.events.eventFrame:RegisterEvent("GROUP_ROSTER_UPDATE")
  function ns.events.GROUP_ROSTER_UPDATE()
    private.groupChanged()
  end
end

ns.DealAfterLoadingScreen("reservesStart", function()
  -- a reload mid raid: the host tells the raid again, a raider asks for a list it is missing
  local store = private.store()
  ns.reservesFormat.PruneLists(store.lists, GetServerTime())
  if not private.inGroup() then return end
  if ns.reserves.IsHost() then
    private.groupChanged()
  elseif store.active and store.active.by ~= "self" then
    local code = ns.reserves.GetActiveCode()
    if code and not store.lists[code] then
      private.requestList(code)
    end
  end
end)
--#endregion

---"/wu sr ..." commands, the rest of /wu opens the window
---@param args string everything after "sr"
function ns.reserves.SlashCommand(args)
  args = (args or ""):gsub("^%s+", ""):gsub("%s+$", "")
  local command, rest = args:match("^(%S*)%s*(.-)$")
  command = command:lower()
  if command == "missing" then
    ns.reserves.PostMissing()
  elseif command == "versions" then
    ns.reserves.StartVersionCheck()
  elseif command == "share" then
    local code = ns.reserves.GetActiveCode()
    if code and ns.reserves.IsHost() then
      private.broadcastActive()
      private.shareList(code)
    else
      ns.print("Only the master looter, or the leader without master loot, shares the active list.")
    end
  elseif command == "test" then
    -- the "!sr" answer for a name (default: us), printed instead of whispered
    local name = rest ~= "" and rest or ns.me.name
    private.sendChat(ns.reservesFormat.BuildSrReply(ns.reserves.GetActiveList(), name, private.itemText, private.rosterNames()), nil)
  elseif command == "log" then
    local lines = WowUtilsDB.localData.softresLog or {}
    ns.gui:ShowDetail("Soft reserve log", #lines > 0 and tconcat(lines, "\n") or "Nothing logged yet.")
  elseif command == "roll" then
    ns.reserves.rolls.RollCommand(rest)
  elseif command == "free" then
    ns.reserves.rolls.FreeCommand(rest)
  elseif command == "results" then
    ns.reserves.rolls.ShowResults(rest ~= "" and rest or nil)
  else
    ns.gui:ShowReserves()
  end
end

-- reservesRolls.lua builds the roll window and the award log on the same group helpers and handlers
ns.reserves.internal = private
