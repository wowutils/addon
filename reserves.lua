---@class wowutilsPrivate
---@field reserves wowutils_reserves?

---@type string, wowutilsPrivate
local addon_name, ns = ...

-- Soft reserves in game (package A1): imported and pasted lists, the host's active list and its raid
-- share, the item tooltip, the drop announce, "!sr" whispers, "/wu sr missing" and the raid version
-- check. The formats and every rule that only reads them live in reservesFormat.lua.
--
-- Most of the client API used here has never been called by this addon on Forever. Each such call is
-- made only when the function exists, and each behaviour leaves a debug line (/run WowUtilsDB.debug = true)
-- so a failure in the first real raid can be read back from chat.

if not ns.IsForever then return end -- soft reserves are a Forever feature

local F = ns.reservesFormat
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

--#region runtime detection
-- every lookup goes through here, so a missing function is logged once instead of erroring in a raid
local missingLogged = {}
---@param path string dotted global path, "C_PartyInfo.GetLootMethod"
---@return function?
function private.api(path)
  local value = _G
  for part in path:gmatch("[^%.]+") do
    value = type(value) == "table" and value[part] or nil
  end
  if type(value) ~= "function" then
    if not missingLogged[path] then
      missingLogged[path] = true
      ns.Debug.print("reserves: '%s' doesn't exist on this client", path)
    end
    return nil
  end
  return value
end

local onceLogged = {}
---debug line the first time a behaviour runs, so the log shows it fired without flooding chat
---@param key string
---@param str string
function private.logOnce(key, str, ...)
  if onceLogged[key] then return end
  onceLogged[key] = true
  ns.Debug.print("reserves: " .. str, ...)
end
--#endregion

--#region group and host
---Units of everyone in our group, us included. "raidN" covers us inside a raid, "player" otherwise.
---@return string[]
function private.groupUnits()
  local units = {}
  if not IsInGroup() then
    return { "player" }
  end
  local GetNumGroupMembers = private.api("GetNumGroupMembers")
  local count = GetNumGroupMembers and GetNumGroupMembers() or 0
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
  private.logOnce("lootMethod", "loot method reads '%s', party master '%s', raid master '%s'", method, partyMaster, raidMaster)
  local masterEnum = Enum and Enum.LootMethod and (Enum.LootMethod.Masterlooter or Enum.LootMethod.MasterLooter)
  if method ~= "master" and (masterEnum == nil or method ~= masterEnum) then return nil end
  if raidMaster and IsInRaid() then return "raid" .. raidMaster end
  if partyMaster == 0 then return "player" end
  if partyMaster then return "party" .. partyMaster end
  return nil
end

---@param unit string
---@return boolean
function private.unitIsHost(unit)
  local isLeader = private.api("UnitIsGroupLeader")
  if isLeader and isLeader(unit) then return true end
  local ml = private.masterLooterUnit()
  return ml ~= nil and UnitIsUnit(unit, ml)
end

---The host runs the list for the raid: the raid leader or the master looter (R50). Alone, we are our
---own host, so a list can be tried out without a group.
---@return boolean
function ns.reserves.IsHost()
  if not IsInGroup() then return true end
  return private.unitIsHost("player")
end

---@param name string sender as an addon message or whisper names them
---@return string? unit
function private.unitForName(name)
  for _, unit in ipairs(private.groupUnits()) do
    if ns.helpers.IsSameCharacterName(private.unitFullName(unit), name) then
      return unit
    end
  end
  return nil
end

---@return "RAID"|"PARTY"|nil
function private.groupChatType()
  if not IsInGroup() then return nil end
  return IsInRaid() and "RAID" or "PARTY"
end
--#endregion

--#region lists
---@return string? code
function ns.reserves.GetActiveCode()
  local store = private.store()
  return F.ResolveActiveCode(store.active, store.lists, GetServerTime())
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
  local lists, problems = F.ReadDataReserves(data)
  for _, problem in ipairs(problems) do
    ns.Debug.print("reserves: skipped a list from the data file, %s", problem)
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
  local list, err = F.DecodeListString(str)
  if not list then
    return false, err or "That reserve list string is damaged."
  end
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
  if not IsInGroup() then return end
  ns.communication.SendGroupMessage(types.reservesActive, function()
    local list = ns.reserves.GetActiveList()
    if not list then return nil end
    return sformat("%s^%s", list.code, F.Fingerprint(list))
  end)
end

do
  local lastShared = {}
  ---The whole list to the raid, once per request burst: a reload of half the raid asks many times.
  ---@param code string
  function private.shareList(code)
    if not IsInGroup() then return end
    if GetTime() - (lastShared[code] or -60) < 30 then return end
    lastShared[code] = GetTime()
    ns.communication.SendGroupMessage(types.reservesListShare, function()
      local list = private.store().lists[code]
      return list and F.EncodeListShare(list) or nil
    end, { subKey = code })
  end
end

do
  local lastRequested = {}
  ---@param code string
  function private.requestList(code)
    if GetTime() - (lastRequested[code] or -60) < 30 then return end
    lastRequested[code] = GetTime()
    ns.Debug.print("reserves: asking the host for list '%s'", code)
    ns.communication.SendGroupMessage(types.reservesListRequest, code, { subKey = code })
  end
end

---@type table<string, fun(data:string, sender:string)>
local handlers = {}

handlers[types.reservesActive] = function(data, sender)
  local code, fingerprint = strsplit("^", data, 2)
  if not (code and code ~= "") then return end
  -- anyone can send this message, only the leader or the master looter is followed
  local unit = private.unitForName(sender)
  if not unit then
    ns.Debug.print("reserves: active list from '%s', who isn't in our group", sender)
    return
  end
  if not private.unitIsHost(unit) then
    ns.Debug.print("reserves: active list from '%s', who isn't the leader or master looter", sender)
    return
  end
  local store = private.store()
  store.active = { code = code, at = GetServerTime(), by = sender }
  local list = store.lists[code]
  if not list or (fingerprint and F.Fingerprint(list) ~= fingerprint) then
    private.requestList(code)
  end
  ns.Debug.print("reserves: following list '%s' from '%s'", code, sender)
  if ns.gui and ns.gui.OnReservesChanged then ns.gui:OnReservesChanged() end
end

handlers[types.reservesListShare] = function(data, sender)
  local list, err = F.DecodeListShare(data)
  if not list then
    ns.Debug.print("reserves: unreadable list from '%s': %s", sender, err)
    return
  end
  local store = private.store()
  -- only lists the raid follows are stored, a share can't push arbitrary lists into everyone's addon
  if store.active and store.active.code == list.code then
    private.storeList(list, "share")
    ns.Debug.print("reserves: received list '%s' from '%s' (%d reservers)", list.code, sender, #list.entries)
  end
end

handlers[types.reservesListRequest] = function(data, sender)
  if not ns.reserves.IsHost() then return end
  local code = ns.reserves.GetActiveCode()
  if code ~= data then return end
  ns.Debug.print("reserves: '%s' asked for list '%s'", sender, data)
  private.shareList(code)
end

handlers[types.versionPing] = function(data, sender)
  ns.communication.SendGroupMessage(types.versionPong, function()
    return sformat("%s^%d^%s", ns.version.versionStr, F.protocolVersion, ns.me.name)
  end, { jitter = true })
end

do
  ---@type table<string, {version:string, protocol:number}>?
  local pending
  local checkTime = 15 -- replies are jittered up to 10 seconds

  handlers[types.versionPong] = function(data, sender)
    if not pending then return end
    local version, protocol, name = strsplit("^", data, 3)
    -- the reply names its sender itself, how CHAT_MSG_ADDON spells a two part name isn't known yet
    local slug = ns.helpers.NormalizeCharacterName(name ~= "" and name or sender)
    if slug then
      pending[slug] = { version = version, protocol = tonumber(protocol) or 0 }
    end
  end

  ---Asks the group who runs the addon. 1.0.11 drops group messages, so it never answers and shows
  ---as "no addon or an old one" (R16, R49).
  function ns.reserves.StartVersionCheck()
    if not IsInGroup() then
      ns.print("Join a group to check who runs the addon.")
      return
    end
    pending = {}
    pending[ns.helpers.NormalizeCharacterName(ns.me.name)] = { version = ns.version.versionStr, protocol = F.protocolVersion }
    ns.communication.SendGroupMessage(types.versionPing, "?")
    ns.print(sformat("Checking addon versions, results in %d seconds.", checkTime))
    C_Timer.After(checkTime, function()
      local rows = F.SummarizeVersions(private.rosterNames(), pending or {})
      pending = nil
      ns.reserves.lastVersionCheck = { at = GetServerTime(), rows = rows }
      local behind = {}
      for _, row in ipairs(rows) do
        if row.status ~= "ok" then tinsert(behind, row.name) end
      end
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
  private.logOnce("groupMessage" .. msgType, "first '%s' message arrived on %s from '%s'", msgType, channel, sender)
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
  local ctl = _G.ChatThrottleLib
  for _, line in ipairs(lines) do
    private.logOnce("chat" .. chatType, "first %s chat line sent%s", chatType, target and (" to '" .. target .. "'") or "")
    ctl:SendChatMessage("NORMAL", "WowUtilsSR", line, chatType, nil, target)
  end
end

---Called from the LOOT_READY loop in randomThings.lua with every item in the window.
---@param items {itemLink:string, sourceGuid:string?}[]
do
  local announced = {} -- per session, a re-opened corpse fires LOOT_READY again
  function ns.reserves.OnLootWindow(items)
    if not ns.reserves.IsHost() then return end
    local list = ns.reserves.GetActiveList()
    if not list then return end
    local fresh = {}
    for _, item in ipairs(items) do
      local itemId = item.itemLink and tonumber(item.itemLink:match("item:(%d+)"))
      local key = sformat("%s:%s", tostring(item.sourceGuid), tostring(itemId))
      if itemId and not announced[key] then
        announced[key] = true
        tinsert(fresh, { itemId = itemId, itemLink = item.itemLink })
      end
    end
    local lines = F.BuildAnnounceLines(list, fresh)
    if #lines == 0 then return end
    private.logOnce("announce", "announcing reserved drops (%d line(s))", #lines)
    private.sendChat(lines, private.groupChatType())
  end
end

ns.events.eventFrame:RegisterEvent("CHAT_MSG_WHISPER")
function ns.events.CHAT_MSG_WHISPER(text, sender)
  if type(text) ~= "string" or not text:lower():match("^%s*!sr%s*$") then return end
  if issecretvalue and issecretvalue(sender) then return end
  if not ns.reserves.IsHost() then return end
  private.logOnce("whisper", "answering !sr from '%s'", sender)
  private.sendChat(F.BuildSrReply(ns.reserves.GetActiveList(), sender, private.itemText), "WHISPER", sender)
end

---Posts the raid members who reserved nothing on the active list.
function ns.reserves.PostMissing()
  local list = ns.reserves.GetActiveList()
  if not list then
    ns.print("No reserve list is active.")
    return
  end
  local missing = F.FindMissing(list, private.rosterNames())
  if #missing == 0 then
    ns.print(sformat("Everyone in the group has a reserve on %s.", list.code))
    return
  end
  private.sendChat(F.PackChatLines(sformat("No reserve yet on %s (%d): ", list.code, #missing), missing), private.groupChatType())
end
--#endregion

--#region tooltip
function private.addTooltipLines(tooltip, itemId)
  if not itemId then return end
  local list = ns.reserves.GetActiveList()
  if not list then return end
  local soft, hard = F.GetItemReserves(list, itemId)
  if #soft == 0 and #hard == 0 then return end
  private.logOnce("tooltip", "tooltip shows reserves for item %s", itemId)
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
  ns.Debug.print("reserves: item tooltips hooked through TooltipDataProcessor")
elseif GameTooltip:HasScript("OnTooltipSetItem") then
  local function onSetItem(tooltip)
    local _, link = tooltip:GetItem()
    private.addTooltipLines(tooltip, link and tonumber(link:match("item:(%d+)")))
  end
  for _, tooltip in ipairs({ GameTooltip, ItemRefTooltip }) do
    tooltip:HookScript("OnTooltipSetItem", onSetItem)
  end
  ns.Debug.print("reserves: item tooltips hooked through OnTooltipSetItem")
else
  ns.Debug.print("reserves: no item tooltip hook on this client, tooltips won't show reserves")
end
--#endregion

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

if private.api("GetNumGroupMembers") then
  ns.events.eventFrame:RegisterEvent("GROUP_ROSTER_UPDATE")
  function ns.events.GROUP_ROSTER_UPDATE()
    private.groupChanged()
  end
end

ns.DealAfterLoadingScreen("reservesStart", function()
  -- a reload mid raid: the host tells the raid again, a raider asks for a list it is missing
  local store = private.store()
  F.PruneLists(store.lists, GetServerTime())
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
--#endregion

---"/wu sr ..." commands, the rest of /wu opens the window
---@param args string everything after "sr"
function ns.reserves.SlashCommand(args)
  args = (args or ""):lower():gsub("^%s+", ""):gsub("%s+$", "")
  if args == "missing" then
    ns.reserves.PostMissing()
  elseif args == "versions" then
    ns.reserves.StartVersionCheck()
  elseif args == "share" then
    local code = ns.reserves.GetActiveCode()
    if code and ns.reserves.IsHost() then
      private.broadcastActive()
      private.shareList(code)
    else
      ns.print("Only the raid leader or master looter shares the active list.")
    end
  else
    ns.gui:ShowReserves()
  end
end
