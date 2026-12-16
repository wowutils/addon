---@class wowutilsPrivate
---@field reservesFormat wowutils_reservesFormat

---@type string, wowutilsPrivate
local addon_name, ns = ...
-- no client calls while loading, the specs run this file as is

local sformat, tinsert, tconcat, floor = string.format, table.insert, table.concat, math.floor
local strsub, strfind, strchar, strbyte = string.sub, string.find, string.char, string.byte

---@class wowutils_reserveList
---@field code string the list's public code, also its key in the store
---@field raidSlug string?
---@field nightId string?
---@field runLabel string? which group of the night the list is for. absent on a whole night's list
---@field startsAt number? server time
---@field locksAt number? server time
---@field perCharacter number?
---@field faction "ALLIANCE"|"HORDE"?
---@field hidden true? only the host sees other raiders' reserves
---@field entries wowutils_reserveEntry[]
---@field hard wowutils_reserveHard[]
---@field source "file"|"paste"|"share"? where our copy came from, not part of the format
---@field receivedAt number? when our copy arrived, not part of the format

---@class wowutils_reserveEntry
---@field name string "Name Surname" as the site shows it
---@field class string? class file token (WARRIOR)
---@field items {itemId:number, bonus:number}[] bonus is the SR+ at export time

---@class wowutils_reserveHard
---@field itemId number
---@field for string? who the item is held for
---@field note string?

---@class wowutils_award written by the host's addon and stored from guild broadcasts
---@field id string lootMasterGuid:serverTime:itemId:counter
---@field listCode string?
---@field itemId number
---@field itemLink string
---@field winner string
---@field rollType "SR"|"MS"|"OS"|"FREE"
---@field roll number?
---@field at number
---@field instanceId number?
---@field undone number? server time its loot master took it back. it stays in the log so the undo travels where the award went
---@field heardFrom string? on awards heard from a guildmate: the sender's slug as the game client named them. never in a results string
---@field autoAssigned boolean? on our own awards an auto assign rule gave. never on the wire
---@class wowutils_reservesFormat
ns.reservesFormat = {
  listStringVersion = 1, -- newest WUL<n>: paste string we read
  windowLead = 2*60*60, -- a night's list becomes the default this long before the night starts
  windowLength = 8*60*60, -- 6 hours of raid plus 2 hours of grace, a raid night's window
  -- lists arrive from strangers too (pastes, raid shares), so their size is bounded. a 40 player raid
  -- with a few reserves each is a few KB of json, these leave plenty of room above that
  maxListBytes = 64*1024,
  maxEntries = 80,
  maxItemsPerEntry = 10,
  maxHard = 100,
  resultsStringVersion = 1, -- newest WUR<n>: results string we write and read
  maxResultsBytes = 256*1024,
  maxAwards = 2000, -- awards held at once, past it the oldest heard award makes room
  maxHeardPerLootMaster = 200, -- heard awards kept per loot master, past it their oldest makes room
  -- heard awards kept per sender the client named, past it their oldest makes room. the loot master in
  -- an award's id is whatever the sender wrote, the sender's name is what the client vouches for
  maxHeardPerSender = 200,
  heardFutureSlack = 60*60, -- a heard award may be this far ahead of our clock, never more
  maxPresenceMembers = 120, -- a 40 player raid swapping people over a night stays well below it
  maxPendingUndos = 200, -- undos heard before their award, past it the one for the oldest award makes room
}
local private = {}

--#region list
---text that ends up in raid chat and tooltips. "|" starts a chat escape sequence and a broken one can
---get a chat message rejected, so it goes, along with control characters
---@param value any
---@param maxLen number
---@return string?
function private.cleanText(value, maxLen)
  if type(value) ~= "string" then return nil end
  local text = value:gsub("[%c|]", ""):gsub("^%s+", ""):gsub("%s+$", "")
  if #text > maxLen then
    -- don't leave half a multi byte character at the end
    text = text:sub(1, maxLen):gsub("[\192-\255][\128-\191]*$", ""):gsub("%s+$", "")
  end
  if text == "" then return nil end
  return text
end

---@param value any
---@return number?
function private.cleanInteger(value)
  value = tonumber(value)
  if not value or value % 1 ~= 0 or value < 0 then return nil end
  return value
end

---@param value any
---@return string?
function ns.reservesFormat.CleanCode(value)
  if type(value) ~= "string" then return nil end
  -- codes travel in addon message payloads and chat, so keep them to plain characters
  if not value:match("^[%w_%-]+$") or #value > 32 then return nil end
  return value
end

---@param value any
---@return string?
function private.cleanClass(value)
  if type(value) ~= "string" or not value:match("^%u+$") then return nil end
  return value
end

ns.reservesFormat.factionNames = { ALLIANCE = "Alliance", HORDE = "Horde" } -- the list's faction as players read it

---@param value any
---@return "ALLIANCE"|"HORDE"?
function private.cleanFaction(value)
  return ns.reservesFormat.factionNames[value] and value or nil
end

---The list's faction when it isn't the player's, for a note on import. Never a reason to refuse a list,
---a leader may paste it on an alt.
---@param list wowutils_reserveList
---@param playerFaction string? UnitFactionGroup("player"), "Alliance" or "Horde"
---@return string? faction as players read it
function ns.reservesFormat.OtherFaction(list, playerFaction)
  if not list.faction or type(playerFaction) ~= "string" then return nil end
  if playerFaction:upper() == list.faction then return nil end
  return ns.reservesFormat.factionNames[list.faction]
end

---Validates one list as it arrives (data.lua, a paste or a raid share) and keeps only what the format
---defines. Broken entries are dropped one by one instead of failing the whole list.
---@param raw any
---@return wowutils_reserveList? list
---@return string? err
---@return string? cut what the size limits dropped from an otherwise good list, for the log
function ns.reservesFormat.ParseList(raw)
  if type(raw) ~= "table" then return nil, "not a reserve list" end
  local code = ns.reservesFormat.CleanCode(raw.code)
  if not code then return nil, "the list has no code" end
  ---@type wowutils_reserveList
  local list = {
    code = code,
    raidSlug = private.cleanText(raw.raidSlug, 64),
    nightId = private.cleanText(raw.nightId, 64),
    runLabel = private.cleanText(raw.runLabel, 48), -- a setup's name plus its run, can be long
    startsAt = private.cleanInteger(raw.startsAt),
    locksAt = private.cleanInteger(raw.locksAt),
    perCharacter = private.cleanInteger(raw.perCharacter),
    faction = private.cleanFaction(raw.faction),
    hidden = raw.hidden == true or nil,
    entries = {},
    hard = {},
  }
  local cutEntries, cutItems, cutHard = 0, 0, 0
  if type(raw.entries) == "table" then
    cutEntries = math.max(0, #raw.entries - ns.reservesFormat.maxEntries)
    for index, rawEntry in ipairs(raw.entries) do
      if index > ns.reservesFormat.maxEntries then break end
      local name = type(rawEntry) == "table" and private.cleanText(rawEntry.name, 48)
      if name and ns.helpers.NormalizeCharacterName(name) then
        ---@type wowutils_reserveEntry
        local entry = { name = name, class = private.cleanClass(rawEntry.class), items = {} }
        if type(rawEntry.items) == "table" then
          cutItems = cutItems + math.max(0, #rawEntry.items - ns.reservesFormat.maxItemsPerEntry)
          for itemIndex, rawItem in ipairs(rawEntry.items) do
            if itemIndex > ns.reservesFormat.maxItemsPerEntry then break end
            local itemId = type(rawItem) == "table" and private.cleanInteger(rawItem.itemId)
            if itemId and itemId > 0 then
              tinsert(entry.items, { itemId = itemId, bonus = private.cleanInteger(rawItem.bonus) or 0 })
            end
          end
        end
        tinsert(list.entries, entry)
      end
    end
  end
  if type(raw.hard) == "table" then
    cutHard = math.max(0, #raw.hard - ns.reservesFormat.maxHard)
    for index, rawHard in ipairs(raw.hard) do
      if index > ns.reservesFormat.maxHard then break end
      local itemId = type(rawHard) == "table" and private.cleanInteger(rawHard.itemId)
      if itemId and itemId > 0 then
        tinsert(list.hard, {
          itemId = itemId,
          ["for"] = private.cleanText(rawHard["for"], 48),
          note = private.cleanText(rawHard.note, 120),
        })
      end
    end
  end
  if cutEntries + cutItems + cutHard > 0 then
    return list, nil, sformat("list '%s' cut at the size limits: %d entries, %d items, %d hard reserves dropped", code, cutEntries, cutItems, cutHard)
  end
  return list
end

---The list as the format writes it, without what only our copy carries (source, receivedAt).
---@param list wowutils_reserveList
---@return table
function ns.reservesFormat.ToWire(list)
  local entries, hard = {}, {}
  for _, entry in ipairs(list.entries) do
    local items = {}
    for _, item in ipairs(entry.items) do
      tinsert(items, { itemId = item.itemId, bonus = item.bonus })
    end
    tinsert(entries, { name = entry.name, class = entry.class, items = items })
  end
  for _, h in ipairs(list.hard) do
    tinsert(hard, { itemId = h.itemId, ["for"] = h["for"], note = h.note })
  end
  return {
    code = list.code,
    raidSlug = list.raidSlug,
    nightId = list.nightId,
    runLabel = list.runLabel,
    startsAt = list.startsAt,
    locksAt = list.locksAt,
    perCharacter = list.perCharacter,
    faction = list.faction,
    hidden = list.hidden,
    entries = entries,
    hard = hard,
  }
end

---The list as the host shares it with the raid. A hidden list goes without its entries: a raid message
---reaches everyone, and only the host sees other raiders' reserves. A raider asks for their own with "!sr".
---@param list wowutils_reserveList
---@return table
function ns.reservesFormat.ShareWire(list)
  local wire = ns.reservesFormat.ToWire(list)
  if wire.hidden then wire.entries = {} end
  return wire
end

---Short stamp of a list's content as the raid gets it. The host broadcasts it with the active code, so a
---raider who already holds the same copy doesn't ask for the list again. Not a security measure, anyone
---can compute it.
---@param list wowutils_reserveList
---@return string
function ns.reservesFormat.Fingerprint(list)
  local str = ns.json.Encode(ns.reservesFormat.ShareWire(list))
  local a, b = 1, 0 -- adler-32 style, in plain arithmetic since bit ops are 32 bit only
  for i = 1, #str do
    a = (a + strbyte(str, i)) % 65521
    b = (b + a) % 65521
  end
  return sformat("%x%04x", b, a)
end

ns.reservesFormat.pickerLabelLength = 16 -- the list picker is 280 px wide, the date and code have to fit beside it

---A list's line in the list picker, newest night first. A group's list leads with its label, the code
---stays at the end since it is how the host finds the list on the site.
---@param list wowutils_reserveList
---@return string
function ns.reservesFormat.ListTitle(list)
  local label = private.cleanText(list.runLabel, ns.reservesFormat.pickerLabelLength)
  local when = list.startsAt and date("%a %d %b %H:%M", list.startsAt)
  if label then
    return when and sformat("%s · %s · %s", label, when, list.code) or sformat("%s · %s", label, list.code)
  end
  return sformat("%s  %s%s", list.code, list.raidSlug or "", when and ("  " .. when) or "")
end
--#end region

--#region paste string
---Reads a WUL<n>: list string. A newer version is refused whole, an older addon can't know what changed.
---Needs C_EncodingUtil (base64 + zlib), only call it after load.
---@param str string?
---@return wowutils_reserveList? list
---@return string? err shown to the player as is
function ns.reservesFormat.DecodeListString(str)
  if type(str) ~= "string" then return nil, "Nothing to import." end
  str = str:gsub("%s+", "") -- strings get wrapped and padded when copied around
  local kind, version, body = str:match("^WU(%u)(%d+):(.*)$")
  if kind ~= "L" then return nil, "That isn't a WowUtils reserve list." end
  version = tonumber(version)
  if version > ns.reservesFormat.listStringVersion then
    return nil, "Update the WowUtils addon to import this list."
  end
  if version < 1 or body == "" or #body > ns.reservesFormat.maxListBytes then return nil, "That reserve list string is damaged." end
  local ok, compressed = pcall(C_EncodingUtil.DecodeBase64, body)
  if not ok or type(compressed) ~= "string" or compressed == "" then
    return nil, "That reserve list string is damaged."
  end
  local json
  ok, json = pcall(C_EncodingUtil.DecompressString, compressed, Enum.CompressionMethod.Zlib)
  if not ok or type(json) ~= "string" or #json > ns.reservesFormat.maxListBytes then
    return nil, "That reserve list string is damaged."
  end
  local raw = ns.json.Decode(json)
  local list, err, cut = ns.reservesFormat.ParseList(raw)
  if not list then
    return nil, sformat("That reserve list string is damaged (%s).", err or "unknown")
  end
  return list, nil, cut
end

---@param list wowutils_reserveList
---@return string
function ns.reservesFormat.EncodeListString(list)
  local compressed = C_EncodingUtil.CompressString(ns.json.Encode(ns.reservesFormat.ToWire(list)), Enum.CompressionMethod.Zlib)
  return sformat("WUL%d:%s", ns.reservesFormat.listStringVersion, C_EncodingUtil.EncodeBase64(compressed))
end
--#end region

--#region active list
local raidCounts = setmetatable({}, { __mode = "k" }) -- list -> {roster, count}, a new list copy counts again
---The list whose night window covers now. A night that already started beats one that is only in its
---lead time, so back to back nights hand over at the second one's start. Lists of one night start
---together, one per group, so a tie goes to the list kept for the night, then to the one with the
---most reservers in our raid, then the lowest code.
---@param lists table<string, wowutils_reserveList>
---@param now number server time
---@param rosterNames string[]? everyone in the raid, nil leaves the tie to the code
---@param keptCode string? the list kept for the night, it wins a tie and nothing else
---@return string? code
function ns.reservesFormat.SelectDefaultCode(lists, now, rosterNames, keptCode)
  -- reservers in the raid, only counted for lists that tie, and kept while the roster table is the same
  local function countInRaid(code)
    if not rosterNames then return 0 end
    local list = lists[code]
    local counted = raidCounts[list]
    if not counted or counted.roster ~= rosterNames then
      local count = 0
      for _, entry in ipairs(list.entries or {}) do
        if private.inRoster(entry.name, rosterNames) then count = count + 1 end
      end
      counted = { roster = rosterNames, count = count }
      raidCounts[list] = counted
    end
    return counted.count
  end
  ---@return boolean
  local function winsTie(code, best)
    if code == keptCode or best == keptCode then return code == keptCode end
    local mine, theirs = countInRaid(code), countInRaid(best)
    if mine ~= theirs then return mine > theirs end
    return code < best
  end
  local bestStarted, bestUpcoming
  for code, list in pairs(lists) do
    local startsAt = list.startsAt
    if startsAt and now >= startsAt - ns.reservesFormat.windowLead and now <= startsAt + ns.reservesFormat.windowLength then
      if startsAt <= now then
        local best = bestStarted and lists[bestStarted]
        if not best or startsAt > best.startsAt or (startsAt == best.startsAt and winsTie(code, bestStarted)) then
          bestStarted = code
        end
      else
        local best = bestUpcoming and lists[bestUpcoming]
        if not best or startsAt < best.startsAt or (startsAt == best.startsAt and winsTie(code, bestUpcoming)) then
          bestUpcoming = code
        end
      end
    end
  end
  return bestStarted or bestUpcoming
end

---@class wowutils_reserveActive
---@field code string
---@field at number server time of the pick or broadcast
---@field by string "self" for our own pick, else who broadcast it

---The host's pick (or, for everyone else, the host's broadcast) while it is fresh, else the default.
---The code can name a list we don't hold yet, the caller asks the host for it.
---@param active wowutils_reserveActive?
---@param lists table<string, wowutils_reserveList>
---@param now number server time
---@param rosterNames string[]? see SelectDefaultCode
---@param kept {code:string, at:number}? the list kept for the night, while fresh it wins a tie
---@return string? code
function ns.reservesFormat.ResolveActiveCode(active, lists, now, rosterNames, kept)
  if ns.reservesFormat.IsActiveFresh(active, now) then
    return active.code
  end
  return ns.reservesFormat.SelectDefaultCode(lists, now, rosterNames, ns.reservesFormat.IsActiveFresh(kept, now) and kept.code or nil)
end

---Whether a pick or broadcast still counts, it stops after a raid night.
---@param active wowutils_reserveActive?
---@param now number server time
---@return boolean
function ns.reservesFormat.IsActiveFresh(active, now)
  return active ~= nil and active.code ~= nil and now - (active.at or 0) <= ns.config.activeKeepTime
end
--#end region

--#region lookups
local itemIndexes = setmetatable({}, { __mode = "k" }) -- list -> itemId -> reservers, rebuilt per list copy

---@param list wowutils_reserveList
---@return table<number, {soft: {name:string, class:string?, bonus:number}[], hard: wowutils_reserveHard[]}>
function private.getItemIndex(list)
  local index = itemIndexes[list]
  if index then return index end
  index = {}
  local function slot(itemId)
    if not index[itemId] then index[itemId] = { soft = {}, hard = {} } end
    return index[itemId]
  end
  for _, entry in ipairs(list.entries) do
    for _, item in ipairs(entry.items) do
      tinsert(slot(item.itemId).soft, { name = entry.name, class = entry.class, bonus = item.bonus or 0 })
    end
  end
  for _, h in ipairs(list.hard) do
    tinsert(slot(h.itemId).hard, h)
  end
  for _, data in pairs(index) do -- highest bonus first, it's who rolls with the edge
    table.sort(data.soft, function(a, b)
      if a.bonus ~= b.bonus then return a.bonus > b.bonus end
      return a.name < b.name
    end)
  end
  itemIndexes[list] = index
  return index
end

local emptyItem = { soft = {}, hard = {} }
---@param list wowutils_reserveList
---@param itemId number
---@return {name:string, class:string?, bonus:number}[] soft
---@return wowutils_reserveHard[] hard
function ns.reservesFormat.GetItemReserves(list, itemId)
  local data = private.getItemIndex(list)[itemId] or emptyItem
  return data.soft, data.hard
end

---@param list wowutils_reserveList
---@param name string
---@param groupNames string[]? everyone in the group, see MatchesReserver. without it only the exact name counts
---@return {itemId:number, bonus:number}[] soft
---@return wowutils_reserveHard[] hard held for this character
function ns.reservesFormat.GetNameReserves(list, name, groupNames)
  local soft, hard = {}, {}
  for _, entry in ipairs(list.entries) do
    if ns.reservesFormat.MatchesReserver(entry.name, name, groupNames) then
      for _, item in ipairs(entry.items) do
        tinsert(soft, item)
      end
    end
  end
  for _, h in ipairs(list.hard) do
    if h["for"] and ns.reservesFormat.MatchesReserver(h["for"], name, groupNames) then
      tinsert(hard, h)
    end
  end
  return soft, hard
end

---Raid members with no reserve on the list. Hard reserves held for someone don't count, they didn't pick those.
---A first name alone on the list counts only for the one member with that first name.
---@param list wowutils_reserveList
---@param rosterNames string[]
---@return string[]
function ns.reservesFormat.FindMissing(list, rosterNames)
  local missing = {}
  for _, rosterName in ipairs(rosterNames) do
    local found = false
    for _, entry in ipairs(list.entries) do
      if #entry.items > 0 and ns.reservesFormat.MatchesReserver(entry.name, rosterName, rosterNames) then
        found = true
        break
      end
    end
    if not found then
      tinsert(missing, rosterName)
    end
  end
  return missing
end
--#end region

--#region chat text
ns.reservesFormat.chatLineLength = 255 -- the server's limit for a chat message, item links count in full

---Packs parts into as few chat lines as fit, the first line starts with head.
---@param head string
---@param parts string[]
---@param maxLen number?
---@return string[]
function ns.reservesFormat.PackChatLines(head, parts, maxLen)
  maxLen = maxLen or ns.reservesFormat.chatLineLength
  local lines = {}
  local current = head
  local currentHasParts = false
  for _, part in ipairs(parts) do
    local candidate = currentHasParts and (current .. ", " .. part) or (current .. part)
    if #candidate <= maxLen or (not currentHasParts and current == "") then
      current = candidate
      currentHasParts = true
    else
      tinsert(lines, current)
      current = part
      currentHasParts = true
    end
  end
  if currentHasParts or current ~= "" then
    tinsert(lines, current)
  end
  return lines
end

---@param bonus number?
---@return string
local function bonusText(bonus)
  return (bonus and bonus > 0) and sformat(" +%d", bonus) or ""
end

---The whisper answer to "!sr": what this raider reserved on the active list.
---@param list wowutils_reserveList?
---@param name string who asked
---@param itemText fun(itemId:number):string link or name for an item
---@param groupNames string[]? everyone in the group, see MatchesReserver
---@return string[] lines
function ns.reservesFormat.BuildSrReply(list, name, itemText, groupNames)
  if not list then
    return { "No reserve list is active right now." }
  end
  local soft, hard = ns.reservesFormat.GetNameReserves(list, name, groupNames)
  if #soft == 0 and #hard == 0 then
    return { sformat("You have no reserves on %s.", list.code) }
  end
  local parts = {}
  for _, item in ipairs(soft) do
    tinsert(parts, itemText(item.itemId) .. bonusText(item.bonus))
  end
  for _, h in ipairs(hard) do
    tinsert(parts, itemText(h.itemId) .. " (hard reserve)")
  end
  return ns.reservesFormat.PackChatLines(sformat("Your reserves on %s: ", list.code), parts)
end

ns.reservesFormat.chatLabelLength = 24 -- a group's label in raid chat, short enough to keep an item and its reservers on one line

---Raid chat lines for a loot window: each reserved item once, with the reservers in the raid, and a
---hard reserve with whom it's held for and its note. Reservers elsewhere are only counted, a night
---split over two raids shouldn't make the leader work out who is hers. Hard reserves are always named,
---they are the host's own call.
---@param list wowutils_reserveList
---@param items {itemId:number, itemLink:string}[] in window order
---@param rosterNames string[]? everyone in the raid, see MatchesReserver. nil names every reserver
---@return string[] lines
function ns.reservesFormat.BuildAnnounceLines(list, items, rosterNames)
  local lines = {}
  local seen = {}
  local label = private.cleanText(list.runLabel, ns.reservesFormat.chatLabelLength)
  local headFormat = label and sformat("%%s SR (%s): ", (label:gsub("%%", "%%%%"))) or "%s SR: "
  for _, item in ipairs(items) do
    if not seen[item.itemId] then
      seen[item.itemId] = true
      local soft, hard = ns.reservesFormat.GetItemReserves(list, item.itemId)
      for _, h in ipairs(hard) do
        local text = sformat("%s hard reserve", item.itemLink)
        if h["for"] then text = sformat("%s for %s", text, h["for"]) end
        if h.note and #text + 2 + #h.note <= ns.reservesFormat.chatLineLength then
          tinsert(lines, sformat("%s: %s", text, h.note))
        else -- a long item link plus a long note won't fit one message, the note follows on its own
          tinsert(lines, text)
          if h.note then tinsert(lines, h.note) end
        end
      end
      if #soft > 0 then
        local parts, away = {}, 0
        for _, reserver in ipairs(soft) do
          if private.inRoster(reserver.name, rosterNames) then
            tinsert(parts, reserver.name .. bonusText(reserver.bonus))
          else
            away = away + 1
          end
        end
        -- the count rides on the last name, so packing never strands it on a line of its own
        -- with a hard reserve on the item it isn't up for main spec rolls
        if #parts == 0 then
          parts[1] = sformat(#hard > 0 and "none here (%d not in raid)" or "none here (%d not in raid), roll MS", away)
        elseif away > 0 then
          parts[#parts] = sformat("%s (+%d not in raid)", parts[#parts], away)
        end
        for _, line in ipairs(ns.reservesFormat.PackChatLines(sformat(headFormat, item.itemLink), parts)) do
          tinsert(lines, line)
        end
      end
    end
  end
  return lines
end
--#end region

--#region stores
---Drops awards older than the keep time. One without a time can't be placed in any night and goes too.
---@param awards table<string, wowutils_award>
---@param now number server time
---@return number removed
function ns.reservesFormat.PruneAwards(awards, now)
  local threshold = now - ns.config.awardKeepTime
  local toDelete = {}
  for id, award in pairs(awards) do
    if type(award) ~= "table" or type(award.at) ~= "number" or award.at < threshold then
      toDelete[id] = true
    end
  end
  local removed = 0
  for id in pairs(toDelete) do
    awards[id] = nil
    removed = removed + 1
  end
  return removed
end

---Pasted and shared lists age out. Lists from the file are replaced on every import, so they only go
---when the file stops carrying them.
---@param lists table<string, wowutils_reserveList>
---@param now number server time
---@return number removed
function ns.reservesFormat.PruneLists(lists, now)
  local threshold = now - ns.config.listKeepTime
  local toDelete = {}
  for code, list in pairs(lists) do
    if type(list) ~= "table" or (list.source ~= "file" and (list.receivedAt or 0) < threshold) then
      toDelete[code] = true
    end
  end
  local removed = 0
  for code in pairs(toDelete) do
    lists[code] = nil
    removed = removed + 1
  end
  return removed
end

---Reads every group's reserves block from a wowutils_data envelope. The block is optional, a group
---without one simply reads as no lists. An envelope past dataSchemaVersion may have reshaped the
---block, so it is skipped.
---@param data table the whole GetFullData() table
---@return wowutils_reserveList[]? lists nil when the envelope is newer than we know
---@return string[] problems one line per list that couldn't be read
function ns.reservesFormat.ReadDataReserves(data)
  local problems = {}
  if type(data) ~= "table" then return {}, problems end
  local schemaVersion = tonumber(data.schemaVersion) or 0
  if schemaVersion > ns.config.dataSchemaVersion then
    return nil, problems
  end
  local lists = {}
  for _, group in pairs(type(data.groups) == "table" and data.groups or {}) do
    local reserves = type(group) == "table" and group.reserves
    if type(reserves) == "table" and type(reserves.lists) == "table" then
      for _, raw in ipairs(reserves.lists) do
        local list, err, cut = ns.reservesFormat.ParseList(raw)
        if list then
          tinsert(lists, list)
          if cut then tinsert(problems, sformat("group '%s': %s", tostring(group.groupId), cut)) end
        else
          tinsert(problems, sformat("group '%s': %s", tostring(group.groupId), err or "unknown"))
        end
      end
    end
  end
  return lists, problems
end
--#end region

--#region rolls
-- the host's roll window. Only the host computes types, bonuses and order, from its own list and the
-- server's roll line. A raider's addon message can only pick a type, and every pick is at most what a
-- plain /roll would have counted as, so a forged message can't raise anyone.

---lower goes first: soft reserves, then main spec, then off spec
ns.reservesFormat.rollTypeRank = { SR = 1, MS = 2, OS = 3 }
---what the host's flip turns a roll into, round the three types
ns.reservesFormat.rollTypeFlip = { SR = "MS", MS = "OS", OS = "SR" }

---Reads the client's roll line format (RANDOM_ROLL_RESULT, "%s rolls %d (%d-%d)" on English clients)
---into a matcher. A two part Forever name has a space in it, so the name is whatever stands before the
---format's own text, never a single word. Translations may reorder the arguments with "%1$s" tokens.
---@param template any the client's global string
---@return (fun(text:string):string?, number?, number?, number?)? matcher name, roll, low, high
function ns.reservesFormat.BuildRollMatcher(template)
  if type(template) ~= "string" or template == "" then return nil end
  local parts, order = { "^" }, {}
  local pos, nextArg = 1, 1
  while pos <= #template do
    local s, e, index, kind = strfind(template, "%%(%d*)%$?([sd])", pos)
    local literal = strsub(template, pos, (s or #template + 1) - 1)
    tinsert(parts, (literal:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0")))
    if not s then break end
    local arg = tonumber(index)
    if not arg then
      arg = nextArg
      nextArg = nextArg + 1
    end
    tinsert(order, arg)
    tinsert(parts, kind == "s" and "(.+)" or "(%d+)")
    pos = e + 1
  end
  tinsert(parts, "$")
  local seen = {}
  for _, arg in ipairs(order) do seen[arg] = true end
  if not (#order == 4 and seen[1] and seen[2] and seen[3] and seen[4]) then return nil end
  local pattern = tconcat(parts)
  return function(text)
    if type(text) ~= "string" then return nil end
    local captures = { text:match(pattern) }
    if #captures ~= 4 then return nil end
    local args = {}
    for i, arg in ipairs(order) do
      args[arg] = captures[i]
    end
    local roll, low, high = tonumber(args[2]), tonumber(args[3]), tonumber(args[4])
    if not (roll and low and high) then return nil end
    return args[1], roll, low, high
  end
end

---@class wowutils_rollSession
---@field id string
---@field itemId number
---@field itemLink string
---@field endsAt number GetTime() the window closes at
---@field rolls table<string, wowutils_roll> slug -> roll
---@field choices table<string, "SR"|"MS"|"OS"> slug -> what the raider picked with the addon's buttons
---@field awarded table<string, string> slug -> id of the award that gave them a copy

---@class wowutils_roll
---@field name string
---@field roll number as the server rolled it
---@field high number 100, or 99 for an OS roll
---@field rollType "SR"|"MS"|"OS"
---@field bonus number SR+ from the list, only on an SR roll
---@field reserved boolean the roller reserved this item on the list
---@field flipped boolean? the host set the type by hand, nothing changes it after that
---@field at number GetTime()

---@param id string
---@param itemId number
---@param itemLink string
---@param now number GetTime()
---@param seconds number
---@return wowutils_rollSession
function ns.reservesFormat.NewRollSession(id, itemId, itemLink, now, seconds)
  return { id = id, itemId = itemId, itemLink = itemLink, endsAt = now + seconds, rolls = {}, choices = {}, awarded = {} }
end

---A hidden list as a raider sees it: their own reserves only, the hard reserves as they are. Results stay
---public, only who reserved what is the host's.
---@param list wowutils_reserveList
---@param name string the player
---@param groupNames string[]? see MatchesReserver
---@return wowutils_reserveList
function ns.reservesFormat.OwnReservesOnly(list, name, groupNames)
  local own = {}
  for key, value in pairs(list) do own[key] = value end
  own.entries = {}
  for _, entry in ipairs(list.entries) do
    if ns.reservesFormat.MatchesReserver(entry.name, name, groupNames) then tinsert(own.entries, entry) end
  end
  return own
end

---@param entryName string
---@param rosterNames string[]? nil counts everyone as here
---@return boolean
function private.inRoster(entryName, rosterNames)
  if not rosterNames then return true end
  for _, rosterName in ipairs(rosterNames) do
    if ns.reservesFormat.MatchesReserver(entryName, rosterName, rosterNames) then return true end
  end
  return false
end

---Whether a list entry is this group member. A first name alone on either side counts only when exactly
---one member of the whole group has that first name, else it could be someone else's reserve.
---@param entryName string as the list has it
---@param name string the member as the group knows them
---@param groupNames string[]? everyone in the group
---@return boolean
function ns.reservesFormat.MatchesReserver(entryName, name, groupNames)
  local normalize = ns.helpers.NormalizeCharacterName
  local entrySlug, slug = normalize(entryName), normalize(name)
  if not (entrySlug and slug) then return false end
  if entrySlug == slug then return true end
  if not ns.helpers.IsSameCharacterName(entryName, name) then return false end
  local first = entrySlug:match("^[^%-]+")
  local count = 0
  for _, member in ipairs(groupNames or {}) do
    local memberSlug = normalize(member)
    if memberSlug and memberSlug:match("^[^%-]+") == first then count = count + 1 end
  end
  return count == 1
end

---Whether a character reserved an item on the list, and their SR+ for it (the list's bonus). Two entries for
---one character count their best bonus.
---@param list wowutils_reserveList?
---@param itemId number
---@param name string
---@param groupNames string[]? everyone in the group, see MatchesReserver
---@return boolean reserved
---@return number bonus
function ns.reservesFormat.ReserveBonus(list, itemId, name, groupNames)
  if not list then return false, 0 end
  local reserved, bonus = false, 0
  for _, reserver in ipairs((ns.reservesFormat.GetItemReserves(list, itemId))) do
    if ns.reservesFormat.MatchesReserver(reserver.name, name, groupNames) then
      reserved = true
      bonus = math.max(bonus, reserver.bonus or 0)
    end
  end
  return reserved, bonus
end

---A 1-99 roll is OS, the server says so and no addon is needed. A 1-100 roll counts as SR for a
---reserver, else MS. A pick can only lower that: SR without a reserve is MS.
---@param reserved boolean
---@param choice "SR"|"MS"|"OS"|nil
---@param high number the roll's upper bound, 99 or 100
---@return "SR"|"MS"|"OS"
function ns.reservesFormat.ClassifyRoll(reserved, choice, high)
  if high == 99 or choice == "OS" then return "OS" end
  if choice == "MS" then return "MS" end
  return reserved and "SR" or "MS"
end

---@param roll wowutils_roll
---@param rollType "SR"|"MS"|"OS"
---@param bonus number
function private.setRollType(roll, rollType, bonus)
  roll.rollType = rollType
  roll.bonus = rollType == "SR" and bonus or 0
end

---Counts one roll line. The reason comes back for the log when it doesn't count.
---@param session wowutils_rollSession
---@param list wowutils_reserveList?
---@param name string as the group knows the roller
---@param roll number
---@param low number
---@param high number
---@param now number GetTime()
---@param groupNames string[]? everyone in the group, see MatchesReserver
---@return wowutils_roll? roll
---@return string? reason
function ns.reservesFormat.AddRoll(session, list, name, roll, low, high, now, groupNames)
  if now > session.endsAt then return nil, "outside the roll window" end
  if low ~= 1 or (high ~= 100 and high ~= 99) or roll < 1 or roll > high then
    return nil, sformat("out of range (%d, %d-%d)", roll, low, high)
  end
  local slug = ns.helpers.NormalizeCharacterName(name)
  if not slug then return nil, "no name" end
  if session.rolls[slug] then return nil, "a second roll" end
  local reserved, bonus = ns.reservesFormat.ReserveBonus(list, session.itemId, name, groupNames)
  ---@type wowutils_roll
  local entry = { name = name, roll = roll, high = high, reserved = reserved, at = now, rollType = "MS", bonus = 0 }
  private.setRollType(entry, ns.reservesFormat.ClassifyRoll(reserved, session.choices[slug], high), bonus)
  session.rolls[slug] = entry
  return entry
end

---A raider's button pick. The first pick counts, and it reclassifies a roll that already arrived (the
---roll line often beats the addon message to the host) unless the host already flipped it.
---@param session wowutils_rollSession
---@param list wowutils_reserveList?
---@param name string
---@param choice any
---@param now number GetTime()
---@param groupNames string[]? everyone in the group, see MatchesReserver
---@return boolean ok
---@return string? reason
function ns.reservesFormat.SetChoice(session, list, name, choice, now, groupNames)
  if not ns.reservesFormat.rollTypeRank[choice] then return false, "not a roll type" end
  if now > session.endsAt + ns.config.rollChoiceGrace then return false, "outside the roll window" end
  local slug = ns.helpers.NormalizeCharacterName(name)
  if not slug then return false, "no name" end
  if session.choices[slug] then return false, "already picked" end
  session.choices[slug] = choice
  local roll = session.rolls[slug]
  if roll and not roll.flipped then
    local _, bonus = ns.reservesFormat.ReserveBonus(list, session.itemId, roll.name, groupNames)
    private.setRollType(roll, ns.reservesFormat.ClassifyRoll(roll.reserved, choice, roll.high), bonus)
  end
  return true
end

---The host's flip: SR to MS to OS and round. SR takes the roller's bonus when they reserved the
---item, none otherwise.
---@param session wowutils_rollSession
---@param list wowutils_reserveList?
---@param slug string
---@param groupNames string[]? everyone in the group, see MatchesReserver
---@return wowutils_roll? roll
function ns.reservesFormat.FlipRoll(session, list, slug, groupNames)
  local roll = session.rolls[slug]
  if not roll then return nil end
  local _, bonus = ns.reservesFormat.ReserveBonus(list, session.itemId, roll.name, groupNames)
  private.setRollType(roll, ns.reservesFormat.rollTypeFlip[roll.rollType] or "MS", bonus)
  roll.flipped = true
  return roll
end

---@param roll wowutils_roll
---@return number
function ns.reservesFormat.RollTotal(roll)
  return roll.roll + (roll.bonus or 0)
end

---Every roll, best first: SR before MS before OS, then the total with SR+, then the name. With +1s
---given, main spec rolls go fewest +1s first and the roll decides a tie.
---@param session wowutils_rollSession
---@param plusOnes table<string, number>? slug -> +1s, see CountPlusOnes
---@return (wowutils_roll|{slug:string})[]
function ns.reservesFormat.SortedRolls(session, plusOnes)
  local rolls = {}
  for slug, roll in pairs(session.rolls) do
    roll.slug = slug
    tinsert(rolls, roll)
  end
  table.sort(rolls, function(a, b)
    local rankA, rankB = ns.reservesFormat.rollTypeRank[a.rollType], ns.reservesFormat.rollTypeRank[b.rollType]
    if rankA ~= rankB then return rankA < rankB end
    if plusOnes and a.rollType == "MS" then
      local plusA, plusB = plusOnes[a.slug] or 0, plusOnes[b.slug] or 0
      if plusA ~= plusB then return plusA < plusB end
    end
    local totalA, totalB = ns.reservesFormat.RollTotal(a), ns.reservesFormat.RollTotal(b)
    if totalA ~= totalB then return totalA > totalB end
    return a.slug < b.slug
  end)
  return rolls
end

---"SR 87 +20" for chat and the roll window
---@param roll wowutils_roll
---@return string
function ns.reservesFormat.RollText(roll)
  return sformat("%s %d%s", roll.rollType, roll.roll, bonusText(roll.bonus))
end

--#end region

--#region awards
local awardIdPattern = "^(Player%-%w+%-%w+):(%d+):(%d+):(%d+)$"
local itemLinkPattern = "^|c[^|]+|Hitem:(%d+)[^|]*|h%[[^|]*%]|h|r$"

---An item link as the client builds one, for this item. Anything else (other escapes, another item)
---is refused, award links are shown in our window and pasted on the site.
---@param link any
---@param itemId number
---@return string?
function ns.reservesFormat.CleanItemLink(link, itemId)
  if type(link) ~= "string" or #link > 255 then return nil end
  local linkItemId = tonumber(link:match(itemLinkPattern))
  if linkItemId ~= itemId then return nil end
  return link
end

---The next free id for an award: the loot master's GUID, the server time, the item and a counter,
---so two copies of one item handed out in the same second stay two awards.
---@param awards table<string, wowutils_award>
---@param lootMasterGuid string
---@param at number server time
---@param itemId number
---@return string
function ns.reservesFormat.NewAwardId(awards, lootMasterGuid, at, itemId)
  local counter = 1
  while awards[sformat("%s:%d:%d:%d", lootMasterGuid, at, itemId, counter)] do
    counter = counter + 1
  end
  return sformat("%s:%d:%d:%d", lootMasterGuid, at, itemId, counter)
end

---Checks an award from a guild broadcast or a results string and keeps only what the format defines.
---@param raw any
---@return wowutils_award? award
---@return string? err
function ns.reservesFormat.ParseAward(raw)
  if type(raw) ~= "table" then return nil, "not an award" end
  local id = type(raw.id) == "string" and #raw.id <= 80 and raw.id or ""
  local guid, at, itemId = id:match(awardIdPattern)
  at, itemId = tonumber(at), tonumber(itemId)
  if not (guid and at and itemId) then return nil, "bad id" end
  if raw.at ~= at or raw.itemId ~= itemId then return nil, "the id doesn't match the award" end
  local rollType, roll = raw.rollType, raw.roll
  if rollType == "FREE" then
    if roll ~= nil then return nil, "a free award with a roll" end
  elseif ns.reservesFormat.rollTypeRank[rollType] then
    roll = private.cleanInteger(roll)
    if not roll or roll < 1 or roll > 100 then return nil, "bad roll" end
  else
    return nil, "bad roll type"
  end
  local winner = private.cleanText(raw.winner, 48)
  if not (winner and ns.helpers.NormalizeCharacterName(winner)) then return nil, "no winner" end
  local listCode
  if raw.listCode ~= nil then
    listCode = ns.reservesFormat.CleanCode(raw.listCode)
    if not listCode then return nil, "bad list code" end
  end
  local itemLink = ns.reservesFormat.CleanItemLink(raw.itemLink, itemId)
  if not itemLink then return nil, "bad item link" end
  ---@type wowutils_award
  return {
    id = id,
    listCode = listCode,
    itemId = itemId,
    itemLink = itemLink,
    winner = winner,
    rollType = rollType,
    roll = roll,
    at = at,
    instanceId = raw.instanceId ~= nil and private.cleanInteger(raw.instanceId) or nil,
    undone = private.cleanTime(raw.undone),
  }
end

---a server time: a positive integer, anything else reads as absent
---@param value any
---@return number?
function private.cleanTime(value)
  if type(value) ~= "number" then return nil end
  value = private.cleanInteger(value)
  if not value or value <= 0 then return nil end
  return value
end

---The award as the format writes it, without anything else a stored copy might carry.
---@param award wowutils_award
---@return table
function ns.reservesFormat.AwardToWire(award)
  return {
    id = award.id,
    listCode = award.listCode,
    itemId = award.itemId,
    itemLink = award.itemLink,
    winner = award.winner,
    rollType = award.rollType,
    roll = award.roll,
    at = award.at,
    instanceId = award.instanceId,
    undone = award.undone,
  }
end

---Stores one of our own awards by id. Our own always go in, the size cap only evicts heard ones.
---@param awards table<string, wowutils_award>
---@param award wowutils_award
---@return boolean stored
function ns.reservesFormat.StoreAward(awards, award)
  if awards[award.id] then return false end
  awards[award.id] = award
  return true
end

---the oldest heard award the filter takes, skipping ids already making room
---@param awards table<string, wowutils_award>
---@param skip table<string, boolean>
---@param takes (fun(id:string, award:wowutils_award):boolean)?
---@return string? id
---@return number? at its time
---@return number count heard awards counted
function private.oldestHeard(awards, skip, takes)
  local oldestId, oldestAt, count = nil, nil, 0
  for id, award in pairs(awards) do
    if type(award) == "table" and award.heardFrom and not skip[id] and (not takes or takes(id, award)) then
      count = count + 1
      local at = award.at or 0
      if not oldestAt or at < oldestAt or (at == oldestAt and id < oldestId) then
        oldestId, oldestAt = id, at
      end
    end
  end
  return oldestId, oldestAt, count
end

---Stores an award a guildmate broadcast, once per id. heardFrom is the sender the game
---client vouched for, which the bridge uploads so the server can check the loot master. Awards from
---outside the 30 day window or from the future are refused. Past the sender's cap, the loot master's
---cap or the log's cap, the oldest heard award in that cap makes room, and only for a newer award: an
---award older than every one kept there is refused. Our own awards are never evicted. A refusal
---changes nothing.
---@param awards table<string, wowutils_award>
---@param award wowutils_award as ParseAward returns it
---@param heardFrom string the sender's slug
---@param now number server time
---@return boolean stored
---@return string? reason why not
---@return string? evicted ids of the awards that made room, comma separated
function ns.reservesFormat.StoreHeardAward(awards, award, heardFrom, now)
  if awards[award.id] then return false, "already stored" end
  -- every reason starts with two words of its own, the log keys its lines on them
  if award.at < now - ns.config.awardKeepTime then
    return false, sformat("outside the 30 day window, its time %d", award.at)
  end
  if award.at > now + ns.reservesFormat.heardFutureSlack then
    return false, sformat("too far in the future, its time %d", award.at)
  end
  local prefix = award.id:match("^(.-):") .. ":"
  local skip, evicted = {}, {}
  ---makes room in one cap when it's full, by its oldest award
  ---@return string? reason why not
  local function makeRoom(cap, what, takes)
    local id, at, count = private.oldestHeard(awards, skip, takes)
    if count < cap or not id then return nil end
    if award.at <= at then return sformat("older than every award kept %s", what) end
    skip[id] = true
    tinsert(evicted, id)
    return nil
  end
  local reason = makeRoom(ns.reservesFormat.maxHeardPerSender, "from this sender", function(_, kept) return kept.heardFrom == heardFrom end)
    or makeRoom(ns.reservesFormat.maxHeardPerLootMaster, "from this loot master", function(id) return id:sub(1, #prefix) == prefix end)
  if reason then return false, reason end
  local count = 0
  for id in pairs(awards) do
    if not skip[id] then count = count + 1 end
  end
  if count >= ns.reservesFormat.maxAwards then
    -- the log's cap counts our own awards too, only heard ones make room
    local id, at = private.oldestHeard(awards, skip)
    if not id then return false, "the award log is full of our own awards" end
    if award.at <= at then return false, "older than every award kept in the full log" end
    skip[id] = true
    tinsert(evicted, id)
  end
  for _, id in ipairs(evicted) do awards[id] = nil end
  award.heardFrom = heardFrom
  awards[award.id] = award
  return true, nil, #evicted > 0 and table.concat(evicted, ", ") or nil
end

---Our own awards of one list, oldest first. a results string carries only the host's own awards.
---Without a code: our awards made with no list active since a time.
---@param awards table<string, wowutils_award>
---@param ownGuid string our GUID, award ids start with it
---@param listCode string?
---@param since number? server time, only for listCode nil
---@return wowutils_award[]
function ns.reservesFormat.SelectAwards(awards, ownGuid, listCode, since)
  local selected = {}
  local prefix = ownGuid .. ":"
  for id, award in pairs(awards) do
    if type(award) == "table" and id:sub(1, #prefix) == prefix and not award.heardFrom
      and award.listCode == listCode and (listCode or (award.at or 0) >= (since or 0)) then
      tinsert(selected, award)
    end
  end
  table.sort(selected, function(a, b)
    if a.at ~= b.at then return a.at < b.at end
    return a.id < b.id
  end)
  return selected
end

---+1s: the main spec awards each winner has on one list, heard ones included. SR, OS, free
---and taken back awards don't count, and without a list nobody has any.
---@param awards table<string, wowutils_award>
---@param listCode string?
---@return table<string, number> slug -> count
function ns.reservesFormat.CountPlusOnes(awards, listCode)
  local counts = {}
  if not listCode then return counts end
  for _, award in pairs(awards) do
    if type(award) == "table" and award.listCode == listCode and award.rollType == "MS" and not award.undone then
      local slug = ns.helpers.NormalizeCharacterName(award.winner)
      if slug then counts[slug] = (counts[slug] or 0) + 1 end
    end
  end
  return counts
end

---the time an award id was written with
---@param id any
---@return number?
function private.awardTime(id)
  if type(id) ~= "string" then return nil end
  local _, at = id:match(awardIdPattern)
  return tonumber(at)
end

---Checks an undo from a guild broadcast: the award's id and when it was taken back, never before the
---award itself.
---@param raw any
---@return {id:string, undone:number}? undo
---@return string? err
function ns.reservesFormat.ParseAwardUndo(raw)
  if type(raw) ~= "table" then return nil, "not an undo" end
  local id = type(raw.id) == "string" and #raw.id <= 80 and raw.id or ""
  local at = private.awardTime(id)
  if not at then return nil, "bad id" end
  local undone = private.cleanTime(raw.undone)
  if not undone then return nil, "bad time" end
  if undone < at then return nil, "taken back before it was given" end
  return { id = id, undone = undone }
end

---Applies an undo the award's loot master sent. One for an award we don't hold yet is kept, so the
---award lands undone when it arrives. An undo is final: a second one changes nothing.
---@param awards table<string, wowutils_award>
---@param pending table<string, number> award id -> undone, the undos still waiting for their award
---@param undo {id:string, undone:number} as ParseAwardUndo returns it
---@param now number server time
---@return boolean changed
---@return string reason "applied", "kept" or why not
function ns.reservesFormat.ApplyUndo(awards, pending, undo, now)
  -- every refusal starts with two words of its own, the log keys its lines on them
  if undo.undone > now + ns.reservesFormat.heardFutureSlack then
    return false, sformat("too far in the future, its time %d", undo.undone)
  end
  local award = awards[undo.id]
  if type(award) == "table" then
    if award.undone then return false, "already taken back" end
    award.undone = undo.undone
    return true, "applied"
  end
  local at = private.awardTime(undo.id)
  if not at or at < now - ns.config.awardKeepTime then
    return false, "outside the 30 day window"
  end
  if pending[undo.id] then return false, "already kept" end
  local count, oldestId, oldestAt = 0, nil, nil
  for id in pairs(pending) do
    count = count + 1
    local keptAt = private.awardTime(id) or 0
    if not oldestAt or keptAt < oldestAt or (keptAt == oldestAt and id < oldestId) then
      oldestId, oldestAt = id, keptAt
    end
  end
  if count >= ns.reservesFormat.maxPendingUndos then
    if at <= oldestAt then return false, "older than every undo kept" end
    pending[oldestId] = nil
  end
  pending[undo.id] = undo.undone
  return true, "kept"
end

---A heard award that was taken back before it reached us lands undone.
---@param pending table<string, number>
---@param award wowutils_award just stored
---@return boolean undone
function ns.reservesFormat.ApplyPendingUndo(pending, award)
  local undone = pending[award.id]
  if not undone then return false end
  pending[award.id] = nil
  award.undone = award.undone or undone
  return true
end

---Kept undos go with the awards they wait for, after the same 30 days.
---@param pending table<string, number>
---@param now number server time
---@return number removed
function ns.reservesFormat.PruneUndos(pending, now)
  local threshold = now - ns.config.awardKeepTime
  local toDelete = {}
  for id, undone in pairs(pending) do
    local at = private.awardTime(id)
    if type(undone) ~= "number" or not at or at < threshold then
      toDelete[id] = true
    end
  end
  local removed = 0
  for id in pairs(toDelete) do
    pending[id] = nil
    removed = removed + 1
  end
  return removed
end
--#end region

--#region auto assign
-- auto assign: the master looter's rules hand items straight to someone, with no roll

---@class wowutils_autoAssignRule
---@field match "quality"|"item"
---@field quality number? 0-4, poor to epic, on a quality rule
---@field itemId number? on an item rule
---@field target string "Name Surname", or "self" for whoever runs the rules

ns.reservesFormat.maxAutoAssignRules = 20
-- lists carry no quality floor of their own. epics are what raids reserve, a reserved item below that is
-- kept back by its reserve
ns.reservesFormat.minReserveQuality = 4
-- with no list active, a quality rule above uncommon never gives: raid loot handed out by mistake
ns.reservesFormat.maxQualityWithoutList = 2

---Checks a rule as the options window hands it in, keeping only what a rule defines.
---@param raw any
---@return wowutils_autoAssignRule? rule
---@return string? err for the player
function ns.reservesFormat.ParseAutoAssignRule(raw)
  if type(raw) ~= "table" then return nil, "That isn't a rule." end
  local target = raw.target == "self" and "self" or private.cleanText(raw.target, 48)
  if not (target == "self" or ns.helpers.NormalizeCharacterName(target)) then return nil, "Name who gets the items." end
  if raw.match == "quality" then
    local quality = private.cleanInteger(raw.quality)
    if not quality or quality > 4 then return nil, "Pick a quality from poor to epic." end
    return { match = "quality", quality = quality, target = target }
  elseif raw.match == "item" then
    local itemId = private.cleanInteger(raw.itemId)
    if not itemId or itemId == 0 then return nil, "Type the item's id." end
    return { match = "item", itemId = itemId, target = target }
  end
  return nil, "A rule matches a quality or an item."
end

---The rule an item in the loot window goes out by. An item rule wins over a quality rule. A reason comes
---back when a rule matched but the item is kept back.
---@param rules wowutils_autoAssignRule[]
---@param itemId number
---@param quality number? as the loot window reads it
---@param list wowutils_reserveList? the active list
---@return wowutils_autoAssignRule? rule
---@return string? reason why a matching item is kept back
function ns.reservesFormat.MatchAutoAssign(rules, itemId, quality, list)
  local rule
  for _, candidate in ipairs(rules) do
    if candidate.match == "item" and candidate.itemId == itemId then
      rule = candidate
      break
    elseif not rule and candidate.match == "quality" and quality ~= nil and candidate.quality == quality then
      rule = candidate
    end
  end
  if not rule then return nil end
  if list then
    local soft, hard = ns.reservesFormat.GetItemReserves(list, itemId)
    if #soft > 0 or #hard > 0 then return nil, sformat("reserved on %s", list.code) end
    if quality == nil then return nil, "its quality is unknown" end
    if quality >= ns.reservesFormat.minReserveQuality then
      return nil, sformat("quality %d is at or above what %s reserves", quality, list.code)
    end
  elseif rule.match == "quality" and rule.quality > ns.reservesFormat.maxQualityWithoutList then
    return nil, sformat("a quality %d rule with no list active", rule.quality)
  end
  return rule
end
--#end region

--#region presence
---@class wowutils_presence
---@field members string[] "Name Surname"
---@field first number server time
---@field last number server time

---Adds the raid members seen now to the list's presence record: a union, nobody is ever taken off.
---@param presence table<string, wowutils_presence>
---@param listCode string
---@param names string[]
---@param now number server time
---@return wowutils_presence
function ns.reservesFormat.AddPresence(presence, listCode, names, now)
  local record = presence[listCode]
  if type(record) ~= "table" or type(record.members) ~= "table" then
    record = { members = {}, first = now, last = now }
    presence[listCode] = record
  end
  local known = {}
  for _, name in ipairs(record.members) do
    known[ns.helpers.NormalizeCharacterName(name) or ""] = true
  end
  for _, name in ipairs(names) do
    local slug = ns.helpers.NormalizeCharacterName(name)
    if slug and not known[slug] and #record.members < ns.reservesFormat.maxPresenceMembers then
      known[slug] = true
      tinsert(record.members, name)
    end
  end
  record.first = math.min(record.first or now, now)
  record.last = math.max(record.last or now, now)
  return record
end

---Presence goes with the awards it backs, after the same 30 days.
---@param presence table<string, wowutils_presence>
---@param now number server time
---@return number removed
function ns.reservesFormat.PrunePresence(presence, now)
  local threshold = now - ns.config.awardKeepTime
  local toDelete = {}
  for code, record in pairs(presence) do
    if type(record) ~= "table" or type(record.last) ~= "number" or record.last < threshold then
      toDelete[code] = true
    end
  end
  local removed = 0
  for code in pairs(toDelete) do
    presence[code] = nil
    removed = removed + 1
  end
  return removed
end
--#end region

--#region results string
---The results of one list as the results string writes them.
---@param awards wowutils_award[] already selected, see SelectAwards
---@param listCode string?
---@param presence wowutils_presence?
---@return table
function ns.reservesFormat.BuildResults(awards, listCode, presence)
  local wire = {}
  for _, award in ipairs(awards) do
    tinsert(wire, ns.reservesFormat.AwardToWire(award))
  end
  local present
  if presence and type(presence.members) == "table" then
    present = {}
    for _, name in ipairs(presence.members) do tinsert(present, name) end
  end
  return { v = ns.reservesFormat.resultsStringVersion, listCode = listCode, awards = wire, present = present }
end

---Needs C_EncodingUtil, only call it after load.
---@param results table see BuildResults
---@return string
function ns.reservesFormat.EncodeResultsString(results)
  local compressed = C_EncodingUtil.CompressString(ns.json.Encode(results), Enum.CompressionMethod.Zlib)
  return sformat("WUR%d:%s", ns.reservesFormat.resultsStringVersion, C_EncodingUtil.EncodeBase64(compressed))
end

---Reads a WUR<n>: results string. A newer version is refused whole.
---@param str string?
---@return {v:number, listCode:string?, awards:wowutils_award[], present:string[]?}? results
---@return string? err
function ns.reservesFormat.DecodeResultsString(str)
  if type(str) ~= "string" then return nil, "Nothing to read." end
  str = str:gsub("%s+", "")
  local kind, version, body = str:match("^WU(%u)(%d+):(.*)$")
  if kind ~= "R" then return nil, "That isn't a WowUtils results string." end
  version = tonumber(version)
  if version > ns.reservesFormat.resultsStringVersion then
    return nil, "Update the WowUtils addon to read these results."
  end
  local damaged = "That results string is damaged."
  if version < 1 or body == "" or #body > ns.reservesFormat.maxResultsBytes then return nil, damaged end
  local ok, compressed = pcall(C_EncodingUtil.DecodeBase64, body)
  if not ok or type(compressed) ~= "string" or compressed == "" then return nil, damaged end
  local json
  ok, json = pcall(C_EncodingUtil.DecompressString, compressed, Enum.CompressionMethod.Zlib)
  if not ok or type(json) ~= "string" or #json > ns.reservesFormat.maxResultsBytes then return nil, damaged end
  local raw = ns.json.Decode(json)
  if type(raw) ~= "table" or type(raw.awards) ~= "table" then return nil, damaged end
  if (tonumber(raw.v) or 0) > ns.reservesFormat.resultsStringVersion then
    return nil, "Update the WowUtils addon to read these results."
  end
  local results = { v = raw.v, listCode = raw.listCode ~= nil and ns.reservesFormat.CleanCode(raw.listCode) or nil, awards = {} }
  for _, rawAward in ipairs(raw.awards) do
    local award, err = ns.reservesFormat.ParseAward(rawAward)
    if not award then return nil, sformat("%s (%s)", damaged, err) end
    tinsert(results.awards, award)
  end
  if type(raw.present) == "table" then
    results.present = {}
    for _, name in ipairs(raw.present) do
      local clean = private.cleanText(name, 48)
      if clean then tinsert(results.present, clean) end
    end
  end
  return results
end
--#end region

--#region version check
-- bumped when the raid messages change shape, 1.0.12 and older never answer at all. kept apart from
-- ns.config.configVersion: bumping that one prunes guild data and forces a reimport
ns.reservesFormat.protocolVersion = 1

---@param rosterNames string[]
---@param replies table<string, {version:string, protocol:number}> keyed by slug
---@return {name:string, status:"ok"|"old"|"none", version:string?}[] sorted, problems first
function ns.reservesFormat.SummarizeVersions(rosterNames, replies)
  local rows = {}
  for _, name in ipairs(rosterNames) do
    local reply = replies[ns.helpers.NormalizeCharacterName(name) or ""]
    local status = "none"
    if reply then
      status = (tonumber(reply.protocol) or 0) >= ns.reservesFormat.protocolVersion and "ok" or "old"
    end
    tinsert(rows, { name = name, status = status, version = reply and reply.version })
  end
  local order = { none = 1, old = 2, ok = 3 }
  table.sort(rows, function(a, b)
    if order[a.status] ~= order[b.status] then return order[a.status] < order[b.status] end
    return a.name < b.name
  end)
  return rows
end
--#end region
