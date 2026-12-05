---@class wowutilsPrivate
---@field reservesFormat wowutils_reservesFormat

---@type string, wowutilsPrivate
local addon_name, ns = ...

-- Soft reserve formats and the rules that only read them: the data.lua reserves block (F3), the award
-- log (F4), presence (F4b) and the WUL and WUR paste strings (F5), all defined in the site repo's softres
-- formats.md and pinned by the specs in spec/, plus the roll rules the host applies. Nothing here calls
-- the client while loading, so the specs run this file as is. reserves.lua and reservesRolls.lua are
-- the parts that talk to the game.

local sformat, tinsert, tconcat, floor = string.format, table.insert, table.concat, math.floor
local strsub, strfind, strchar, strbyte = string.sub, string.find, string.char, string.byte

---@class wowutils_reserveList
---@field code string the list's public code, also its key in the store
---@field raidSlug string?
---@field nightId string?
---@field startsAt number? server time
---@field locksAt number? server time
---@field perCharacter number?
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

---@class wowutils_award F4, written by the host's addon and stored from guild broadcasts
---@field id string lootMasterGuid:serverTime:itemId:counter
---@field listCode string?
---@field itemId number
---@field itemLink string
---@field winner string
---@field rollType "SR"|"MS"|"OS"|"FREE"
---@field roll number?
---@field at number
---@field instanceId number?
---@field heardFrom string? on awards heard from a guildmate: the sender's slug as the game client named them (R77). not in F5

---@class wowutils_reservesFormat
ns.reservesFormat = {
  dataSchemaVersion = 5, -- newest wowutils_data envelope we know, 5 = 4 plus reserves per group
  listStringVersion = 1, -- newest WUL<n>: paste string we read
  awardKeepTime = 30*24*60*60,
  listKeepTime = 30*24*60*60, -- pasted and shared lists, the file keeps its own lists current
  activeKeepTime = 12*60*60, -- a pick or a host broadcast stops counting after a raid night
  windowLead = 2*60*60, -- a night's list becomes the default this long before the night starts
  windowLength = 8*60*60, -- 6 hours of raid plus 2 hours of grace, the night window from R43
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
  rollChoiceGrace = 5, -- seconds a choice may arrive after the roll window closed, addon messages queue
}
local F = ns.reservesFormat
local private = {}

--#region json
-- only what the formats need. null reads as nil, so an array holding a null gets a hole
do
  local escapes = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }
  local maxDepth = 32

  local function fail(pos, what)
    error(sformat("json: %s at %d", what, pos), 0)
  end

  local function skip(str, pos)
    return (strfind(str, "[^ \t\r\n]", pos)) or #str + 1
  end

  local function toUtf8(n)
    if n < 0x80 then return strchar(n) end
    if n < 0x800 then return strchar(0xC0 + floor(n / 0x40), 0x80 + n % 0x40) end
    if n < 0x10000 then return strchar(0xE0 + floor(n / 0x1000), 0x80 + floor(n / 0x40) % 0x40, 0x80 + n % 0x40) end
    return strchar(0xF0 + floor(n / 0x40000), 0x80 + floor(n / 0x1000) % 0x40, 0x80 + floor(n / 0x40) % 0x40, 0x80 + n % 0x40)
  end

  ---@return string value
  ---@return number nextPos
  local function decodeString(str, pos) -- pos sits on the opening quote
    local parts = {}
    local i = pos + 1
    while true do
      local s = strfind(str, '["\\]', i)
      if not s then fail(pos, "unterminated string") end
      tinsert(parts, strsub(str, i, s - 1))
      if strsub(str, s, s) == '"' then
        return tconcat(parts), s + 1
      end
      local c = strsub(str, s + 1, s + 1)
      if c == "u" then
        local hex = strsub(str, s + 2, s + 5)
        local n = hex:match("^%x%x%x%x$") and tonumber(hex, 16)
        if not n then fail(s, "bad \\u escape") end
        i = s + 6
        -- a surrogate pair is one character spread over two escapes
        if n >= 0xD800 and n <= 0xDBFF then
          local lowHex = strsub(str, i, i + 1) == "\\u" and strsub(str, i + 2, i + 5)
          local low = lowHex and lowHex:match("^%x%x%x%x$") and tonumber(lowHex, 16)
          if low and low >= 0xDC00 and low <= 0xDFFF then
            n = 0x10000 + (n - 0xD800) * 0x400 + (low - 0xDC00)
            i = i + 6
          else
            n = 0xFFFD -- half a pair is no character, encoding it alone would be invalid utf-8
          end
        elseif n >= 0xDC00 and n <= 0xDFFF then
          n = 0xFFFD
        end
        tinsert(parts, toUtf8(n))
      elseif escapes[c] then
        tinsert(parts, escapes[c])
        i = s + 2
      else
        fail(s, "bad escape")
      end
    end
  end

  local decodeValue
  function decodeValue(str, pos, depth)
    if depth > maxDepth then fail(pos, "nested too deep") end
    pos = skip(str, pos)
    local c = strsub(str, pos, pos)
    if c == "{" then
      local t = {}
      pos = skip(str, pos + 1)
      if strsub(str, pos, pos) == "}" then return t, pos + 1 end
      while true do
        if strsub(str, pos, pos) ~= '"' then fail(pos, "expected a key") end
        local key, value
        key, pos = decodeString(str, pos)
        pos = skip(str, pos)
        if strsub(str, pos, pos) ~= ":" then fail(pos, "expected ':'") end
        value, pos = decodeValue(str, pos + 1, depth + 1)
        t[key] = value
        pos = skip(str, pos)
        c = strsub(str, pos, pos)
        if c == "}" then return t, pos + 1 end
        if c ~= "," then fail(pos, "expected ',' or '}'") end
        pos = skip(str, pos + 1)
      end
    elseif c == "[" then
      local t, n = {}, 0
      pos = skip(str, pos + 1)
      if strsub(str, pos, pos) == "]" then return t, pos + 1 end
      while true do
        local value
        value, pos = decodeValue(str, pos, depth + 1)
        n = n + 1
        t[n] = value
        pos = skip(str, pos)
        c = strsub(str, pos, pos)
        if c == "]" then return t, pos + 1 end
        if c ~= "," then fail(pos, "expected ',' or ']'") end
        pos = pos + 1
      end
    elseif c == '"' then
      return decodeString(str, pos)
    elseif strfind(str, "^true", pos) then
      return true, pos + 4
    elseif strfind(str, "^false", pos) then
      return false, pos + 5
    elseif strfind(str, "^null", pos) then
      return nil, pos + 4
    end
    local s, e = strfind(str, "^-?%d+%.?%d*[eE]?[-+]?%d*", pos)
    local n = s and tonumber(strsub(str, s, e))
    if not n then fail(pos, "unexpected character") end
    return n, e + 1
  end

  ---@param str string
  ---@return any? value
  ---@return string? err
  function F.DecodeJson(str)
    if type(str) ~= "string" then return nil, "json: not a string" end
    local ok, value, pos = pcall(decodeValue, str, 1, 0)
    if not ok then return nil, value end
    if skip(str, pos) <= #str then return nil, sformat("json: trailing data at %d", pos) end
    return value
  end

  local function encodeString(s)
    return '"' .. s:gsub('[%c"\\]', function(ch)
      if ch == '"' then return '\\"' end
      if ch == '\\' then return '\\\\' end
      if ch == '\n' then return '\\n' end
      if ch == '\t' then return '\\t' end
      if ch == '\r' then return '\\r' end
      return sformat("\\u%04x", strbyte(ch))
    end) .. '"'
  end

  local function isArray(t)
    local n = #t
    for k in pairs(t) do
      if type(k) ~= "number" or k < 1 or k > n or k % 1 ~= 0 then return false end
    end
    return true
  end

  local encodeValue
  function encodeValue(v, out)
    local kind = type(v)
    if kind == "nil" then
      tinsert(out, "null")
    elseif kind == "boolean" then
      tinsert(out, v and "true" or "false")
    elseif kind == "number" then
      tinsert(out, (v % 1 == 0 and v > -2^53 and v < 2^53) and sformat("%d", v) or sformat("%.14g", v))
    elseif kind == "string" then
      tinsert(out, encodeString(v))
    elseif kind == "table" then
      if isArray(v) then -- an empty table goes out as [], every empty table in the formats is a list
        tinsert(out, "[")
        for i = 1, #v do
          if i > 1 then tinsert(out, ",") end
          encodeValue(v[i], out)
        end
        tinsert(out, "]")
      else
        -- sorted keys, so the same list always encodes to the same bytes (fingerprints rely on it)
        local keys = {}
        for k in pairs(v) do tinsert(keys, tostring(k)) end
        table.sort(keys)
        tinsert(out, "{")
        for i, k in ipairs(keys) do
          if i > 1 then tinsert(out, ",") end
          tinsert(out, encodeString(k))
          tinsert(out, ":")
          local value = v[k]
          if value == nil then value = v[tonumber(k)] end
          encodeValue(value, out)
        end
        tinsert(out, "}")
      end
    else
      error("json: can't encode a " .. kind, 0)
    end
  end

  ---@param value any
  ---@return string
  function F.EncodeJson(value)
    local out = {}
    encodeValue(value, out)
    return tconcat(out)
  end
end
--#endregion

--#region list (F3)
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
    text = text:sub(1, maxLen):gsub("[\192-\255][\128-\191]*$", "")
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
function F.CleanCode(value)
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

---Validates one list as it arrives (data.lua, a paste or a raid share) and keeps only what the format
---defines. Broken entries are dropped one by one instead of failing the whole list.
---@param raw any
---@return wowutils_reserveList? list
---@return string? err
---@return string? cut what the size limits dropped from an otherwise good list, for the log
function F.ParseList(raw)
  if type(raw) ~= "table" then return nil, "not a reserve list" end
  local code = F.CleanCode(raw.code)
  if not code then return nil, "the list has no code" end
  ---@type wowutils_reserveList
  local list = {
    code = code,
    raidSlug = private.cleanText(raw.raidSlug, 64),
    nightId = private.cleanText(raw.nightId, 64),
    startsAt = private.cleanInteger(raw.startsAt),
    locksAt = private.cleanInteger(raw.locksAt),
    perCharacter = private.cleanInteger(raw.perCharacter),
    entries = {},
    hard = {},
  }
  local cutEntries, cutItems, cutHard = 0, 0, 0
  if type(raw.entries) == "table" then
    cutEntries = math.max(0, #raw.entries - F.maxEntries)
    for index, rawEntry in ipairs(raw.entries) do
      if index > F.maxEntries then break end
      local name = type(rawEntry) == "table" and private.cleanText(rawEntry.name, 48)
      if name and ns.helpers.NormalizeCharacterName(name) then
        ---@type wowutils_reserveEntry
        local entry = { name = name, class = private.cleanClass(rawEntry.class), items = {} }
        if type(rawEntry.items) == "table" then
          cutItems = cutItems + math.max(0, #rawEntry.items - F.maxItemsPerEntry)
          for itemIndex, rawItem in ipairs(rawEntry.items) do
            if itemIndex > F.maxItemsPerEntry then break end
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
    cutHard = math.max(0, #raw.hard - F.maxHard)
    for index, rawHard in ipairs(raw.hard) do
      if index > F.maxHard then break end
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
function F.ToWire(list)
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
    startsAt = list.startsAt,
    locksAt = list.locksAt,
    perCharacter = list.perCharacter,
    entries = entries,
    hard = hard,
  }
end

---Short stamp of a list's content. The host broadcasts it with the active code, so a raider who already
---holds the same copy doesn't ask for the list again. Not a security measure, anyone can compute it.
---@param list wowutils_reserveList
---@return string
function F.Fingerprint(list)
  local str = F.EncodeJson(F.ToWire(list))
  local a, b = 1, 0 -- adler-32 style, in plain arithmetic since bit ops are 32 bit only
  for i = 1, #str do
    a = (a + strbyte(str, i)) % 65521
    b = (b + a) % 65521
  end
  return sformat("%x%04x", b, a)
end
--#endregion

--#region paste string (F5)
---Reads a WUL<n>: list string. A newer version is refused whole, an older addon can't know what changed.
---Needs C_EncodingUtil (base64 + zlib), only call it after load.
---@param str string?
---@return wowutils_reserveList? list
---@return string? err shown to the player as is
function F.DecodeListString(str)
  if type(str) ~= "string" then return nil, "Nothing to import." end
  str = str:gsub("%s+", "") -- strings get wrapped and padded when copied around
  local kind, version, body = str:match("^WU(%u)(%d+):(.*)$")
  if kind ~= "L" then return nil, "That isn't a WowUtils reserve list." end
  version = tonumber(version)
  if version > F.listStringVersion then
    return nil, "Update the WowUtils addon to import this list."
  end
  if version < 1 or body == "" or #body > F.maxListBytes then return nil, "That reserve list string is damaged." end
  local ok, compressed = pcall(C_EncodingUtil.DecodeBase64, body)
  if not ok or type(compressed) ~= "string" or compressed == "" then
    return nil, "That reserve list string is damaged."
  end
  local json
  ok, json = pcall(C_EncodingUtil.DecompressString, compressed, Enum.CompressionMethod.Zlib)
  if not ok or type(json) ~= "string" or #json > F.maxListBytes then
    return nil, "That reserve list string is damaged."
  end
  local raw = F.DecodeJson(json)
  local list, err, cut = F.ParseList(raw)
  if not list then
    return nil, sformat("That reserve list string is damaged (%s).", err or "unknown")
  end
  return list, nil, cut
end

---@param list wowutils_reserveList
---@return string
function F.EncodeListString(list)
  local compressed = C_EncodingUtil.CompressString(F.EncodeJson(F.ToWire(list)), Enum.CompressionMethod.Zlib)
  return sformat("WUL%d:%s", F.listStringVersion, C_EncodingUtil.EncodeBase64(compressed))
end
--#endregion

--#region list share (raid messages)
-- the payload is the list's json. the comms layer zlib wraps and base64 encodes every payload, and
-- AceComm splits it into chunks, so this only has to round trip a list
---@param list wowutils_reserveList
---@return string
function F.EncodeListShare(list)
  return F.EncodeJson(F.ToWire(list))
end

---@param payload string
---@return wowutils_reserveList? list
---@return string? err
---@return string? cut see ParseList
function F.DecodeListShare(payload)
  if type(payload) ~= "string" or #payload > F.maxListBytes then return nil, "list too large" end
  local raw, err = F.DecodeJson(payload)
  if raw == nil then return nil, err end
  return F.ParseList(raw)
end
--#endregion

--#region active list (R50)
---The list whose night window covers now. A night that already started beats one that is only in its
---lead time, so back to back nights hand over at the second one's start.
---@param lists table<string, wowutils_reserveList>
---@param now number server time
---@return string? code
function F.SelectDefaultCode(lists, now)
  local bestStarted, bestUpcoming
  for code, list in pairs(lists) do
    local startsAt = list.startsAt
    if startsAt and now >= startsAt - F.windowLead and now <= startsAt + F.windowLength then
      if startsAt <= now then
        local best = bestStarted and lists[bestStarted]
        if not best or startsAt > best.startsAt or (startsAt == best.startsAt and code < bestStarted) then
          bestStarted = code
        end
      else
        local best = bestUpcoming and lists[bestUpcoming]
        if not best or startsAt < best.startsAt or (startsAt == best.startsAt and code < bestUpcoming) then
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
---@return string? code
function F.ResolveActiveCode(active, lists, now)
  if active and active.code and now - (active.at or 0) <= F.activeKeepTime then
    return active.code
  end
  return F.SelectDefaultCode(lists, now)
end
--#endregion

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
function F.GetItemReserves(list, itemId)
  local data = private.getItemIndex(list)[itemId] or emptyItem
  return data.soft, data.hard
end

---@param list wowutils_reserveList
---@param name string
---@param groupNames string[]? everyone in the group, see MatchesReserver. without it only the exact name counts
---@return {itemId:number, bonus:number}[] soft
---@return wowutils_reserveHard[] hard held for this character
function F.GetNameReserves(list, name, groupNames)
  local soft, hard = {}, {}
  for _, entry in ipairs(list.entries) do
    if F.MatchesReserver(entry.name, name, groupNames) then
      for _, item in ipairs(entry.items) do
        tinsert(soft, item)
      end
    end
  end
  for _, h in ipairs(list.hard) do
    if h["for"] and F.MatchesReserver(h["for"], name, groupNames) then
      tinsert(hard, h)
    end
  end
  return soft, hard
end

---Raid members with no reserve on the list. Hard reserves held for someone don't count, they didn't pick those.
---A first name alone on the list counts only for the one member with that first name (R79).
---@param list wowutils_reserveList
---@param rosterNames string[]
---@return string[]
function F.FindMissing(list, rosterNames)
  local missing = {}
  for _, rosterName in ipairs(rosterNames) do
    local found = false
    for _, entry in ipairs(list.entries) do
      if #entry.items > 0 and F.MatchesReserver(entry.name, rosterName, rosterNames) then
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
--#endregion

--#region chat text
F.chatLineLength = 255 -- the server's limit for a chat message, item links count in full

---Packs parts into as few chat lines as fit, the first line starts with head.
---@param head string
---@param parts string[]
---@param maxLen number?
---@return string[]
function F.PackChatLines(head, parts, maxLen)
  maxLen = maxLen or F.chatLineLength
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
function F.BuildSrReply(list, name, itemText, groupNames)
  if not list then
    return { "No reserve list is active right now." }
  end
  local soft, hard = F.GetNameReserves(list, name, groupNames)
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
  return F.PackChatLines(sformat("Your reserves on %s: ", list.code), parts)
end

---Raid chat lines for a loot window: each reserved item once, with its reservers, and a hard
---reserve with whom it's held for and its note.
---@param list wowutils_reserveList
---@param items {itemId:number, itemLink:string}[] in window order
---@return string[] lines
function F.BuildAnnounceLines(list, items)
  local lines = {}
  local seen = {}
  for _, item in ipairs(items) do
    if not seen[item.itemId] then
      seen[item.itemId] = true
      local soft, hard = F.GetItemReserves(list, item.itemId)
      for _, h in ipairs(hard) do
        local text = sformat("%s hard reserve", item.itemLink)
        if h["for"] then text = sformat("%s for %s", text, h["for"]) end
        if h.note and #text + 2 + #h.note <= F.chatLineLength then
          tinsert(lines, sformat("%s: %s", text, h.note))
        else -- a long item link plus a long note won't fit one message, the note follows on its own
          tinsert(lines, text)
          if h.note then tinsert(lines, h.note) end
        end
      end
      if #soft > 0 then
        local parts = {}
        for _, reserver in ipairs(soft) do
          tinsert(parts, reserver.name .. bonusText(reserver.bonus))
        end
        for _, line in ipairs(F.PackChatLines(sformat("%s SR: ", item.itemLink), parts)) do
          tinsert(lines, line)
        end
      end
    end
  end
  return lines
end
--#endregion

--#region stores
---Drops awards older than the keep time (F4). One without a time can't be placed in any night and goes too.
---@param awards table<string, wowutils_award>
---@param now number server time
---@return number removed
function F.PruneAwards(awards, now)
  local threshold = now - F.awardKeepTime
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
function F.PruneLists(lists, now)
  local threshold = now - F.listKeepTime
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

---Reads every group's reserves block from a wowutils_data envelope. v4 and older carry none, which
---simply reads as no lists (R48). A newer envelope may have reshaped the block, so it is skipped.
---@param data table the whole GetFullData() table
---@return wowutils_reserveList[]? lists nil when the envelope is newer than we know
---@return string[] problems one line per list that couldn't be read
function F.ReadDataReserves(data)
  local problems = {}
  if type(data) ~= "table" then return {}, problems end
  local schemaVersion = tonumber(data.schemaVersion) or 0
  if schemaVersion > F.dataSchemaVersion then
    return nil, problems
  end
  local lists = {}
  for _, group in pairs(type(data.groups) == "table" and data.groups or {}) do
    local reserves = type(group) == "table" and group.reserves
    if type(reserves) == "table" and type(reserves.lists) == "table" then
      for _, raw in ipairs(reserves.lists) do
        local list, err, cut = F.ParseList(raw)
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
--#endregion

--#region rolls (R49)
-- the host's roll window. Only the host computes types, bonuses and order, from its own list and the
-- server's roll line. A raider's addon message can only pick a type, and every pick is at most what a
-- plain /roll would have counted as, so a forged message can't raise anyone.

---lower goes first: soft reserves, then main spec, then off spec
F.rollTypeRank = { SR = 1, MS = 2, OS = 3 }
---what the host's flip turns a roll into, round the three types
F.rollTypeFlip = { SR = "MS", MS = "OS", OS = "SR" }

---Reads the client's roll line format (RANDOM_ROLL_RESULT, "%s rolls %d (%d-%d)" on English clients)
---into a matcher. A two part Forever name has a space in it, so the name is whatever stands before the
---format's own text, never a single word. Translations may reorder the arguments with "%1$s" tokens.
---@param template any the client's global string
---@return (fun(text:string):string?, number?, number?, number?)? matcher name, roll, low, high
function F.BuildRollMatcher(template)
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
---@field awarded table<string, boolean> slug -> the host gave them a copy

---@class wowutils_roll
---@field name string
---@field roll number as the server rolled it
---@field high number 100, or 99 for an OS roll (R78)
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
function F.NewRollSession(id, itemId, itemLink, now, seconds)
  return { id = id, itemId = itemId, itemLink = itemLink, endsAt = now + seconds, rolls = {}, choices = {}, awarded = {} }
end

---Whether a list entry is this group member. A first name alone on either side counts only when exactly
---one member of the whole group has that first name, else it could be someone else's reserve.
---@param entryName string as the list has it
---@param name string the member as the group knows them
---@param groupNames string[]? everyone in the group
---@return boolean
function F.MatchesReserver(entryName, name, groupNames)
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

---Whether a character reserved an item on the list, and their SR+ for it (F3 bonus). Two entries for
---one character count their best bonus.
---@param list wowutils_reserveList?
---@param itemId number
---@param name string
---@param groupNames string[]? everyone in the group, see MatchesReserver
---@return boolean reserved
---@return number bonus
function F.ReserveBonus(list, itemId, name, groupNames)
  if not list then return false, 0 end
  local reserved, bonus = false, 0
  for _, reserver in ipairs((F.GetItemReserves(list, itemId))) do
    if F.MatchesReserver(reserver.name, name, groupNames) then
      reserved = true
      bonus = math.max(bonus, reserver.bonus or 0)
    end
  end
  return reserved, bonus
end

---A 1-99 roll is OS (R78), the server says so and no addon is needed. A 1-100 roll counts as SR for a
---reserver, else MS. A pick can only lower that: SR without a reserve is MS.
---@param reserved boolean
---@param choice "SR"|"MS"|"OS"|nil
---@param high number the roll's upper bound, 99 or 100
---@return "SR"|"MS"|"OS"
function F.ClassifyRoll(reserved, choice, high)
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
function F.AddRoll(session, list, name, roll, low, high, now, groupNames)
  if now > session.endsAt then return nil, "outside the roll window" end
  if low ~= 1 or (high ~= 100 and high ~= 99) or roll < 1 or roll > high then
    return nil, sformat("out of range (%d, %d-%d)", roll, low, high)
  end
  local slug = ns.helpers.NormalizeCharacterName(name)
  if not slug then return nil, "no name" end
  if session.rolls[slug] then return nil, "a second roll" end
  local reserved, bonus = F.ReserveBonus(list, session.itemId, name, groupNames)
  ---@type wowutils_roll
  local entry = { name = name, roll = roll, high = high, reserved = reserved, at = now, rollType = "MS", bonus = 0 }
  private.setRollType(entry, F.ClassifyRoll(reserved, session.choices[slug], high), bonus)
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
function F.SetChoice(session, list, name, choice, now, groupNames)
  if not F.rollTypeRank[choice] then return false, "not a roll type" end
  if now > session.endsAt + F.rollChoiceGrace then return false, "outside the roll window" end
  local slug = ns.helpers.NormalizeCharacterName(name)
  if not slug then return false, "no name" end
  if session.choices[slug] then return false, "already picked" end
  session.choices[slug] = choice
  local roll = session.rolls[slug]
  if roll and not roll.flipped then
    local _, bonus = F.ReserveBonus(list, session.itemId, roll.name, groupNames)
    private.setRollType(roll, F.ClassifyRoll(roll.reserved, choice, roll.high), bonus)
  end
  return true
end

---The host's flip (R49): SR to MS to OS and round. SR takes the roller's bonus when they reserved the
---item, none otherwise.
---@param session wowutils_rollSession
---@param list wowutils_reserveList?
---@param slug string
---@param groupNames string[]? everyone in the group, see MatchesReserver
---@return wowutils_roll? roll
function F.FlipRoll(session, list, slug, groupNames)
  local roll = session.rolls[slug]
  if not roll then return nil end
  local _, bonus = F.ReserveBonus(list, session.itemId, roll.name, groupNames)
  private.setRollType(roll, F.rollTypeFlip[roll.rollType] or "MS", bonus)
  roll.flipped = true
  return roll
end

---@param roll wowutils_roll
---@return number
function F.RollTotal(roll)
  return roll.roll + (roll.bonus or 0)
end

---Every roll, best first: SR before MS before OS, then the total with SR+, then the name.
---@param session wowutils_rollSession
---@return (wowutils_roll|{slug:string})[]
function F.SortedRolls(session)
  local rolls = {}
  for slug, roll in pairs(session.rolls) do
    roll.slug = slug
    tinsert(rolls, roll)
  end
  table.sort(rolls, function(a, b)
    local rankA, rankB = F.rollTypeRank[a.rollType], F.rollTypeRank[b.rollType]
    if rankA ~= rankB then return rankA < rankB end
    local totalA, totalB = F.RollTotal(a), F.RollTotal(b)
    if totalA ~= totalB then return totalA > totalB end
    return a.slug < b.slug
  end)
  return rolls
end

---"SR 87 +20" for chat and the roll window
---@param roll wowutils_roll
---@return string
function F.RollText(roll)
  return sformat("%s %d%s", roll.rollType, roll.roll, bonusText(roll.bonus))
end

--#endregion

--#region awards (F4)
local awardIdPattern = "^(Player%-%w+%-%w+):(%d+):(%d+):(%d+)$"
local itemLinkPattern = "^|c[^|]+|Hitem:(%d+)[^|]*|h%[[^|]*%]|h|r$"

---An item link as the client builds one, for this item. Anything else (other escapes, another item)
---is refused, award links are shown in our window and pasted on the site.
---@param link any
---@param itemId number
---@return string?
function F.CleanItemLink(link, itemId)
  if type(link) ~= "string" or #link > 255 then return nil end
  local linkItemId = tonumber(link:match(itemLinkPattern))
  if linkItemId ~= itemId then return nil end
  return link
end

---The next free id for an award (R34): the loot master's GUID, the server time, the item and a counter,
---so two copies of one item handed out in the same second stay two awards.
---@param awards table<string, wowutils_award>
---@param lootMasterGuid string
---@param at number server time
---@param itemId number
---@return string
function F.NewAwardId(awards, lootMasterGuid, at, itemId)
  local counter = 1
  while awards[sformat("%s:%d:%d:%d", lootMasterGuid, at, itemId, counter)] do
    counter = counter + 1
  end
  return sformat("%s:%d:%d:%d", lootMasterGuid, at, itemId, counter)
end

---Checks an award from a guild broadcast or a results string and keeps only what F4 defines.
---@param raw any
---@return wowutils_award? award
---@return string? err
function F.ParseAward(raw)
  if type(raw) ~= "table" then return nil, "not an award" end
  local id = type(raw.id) == "string" and #raw.id <= 80 and raw.id or ""
  local guid, at, itemId = id:match(awardIdPattern)
  at, itemId = tonumber(at), tonumber(itemId)
  if not (guid and at and itemId) then return nil, "bad id" end
  if raw.at ~= at or raw.itemId ~= itemId then return nil, "the id doesn't match the award" end
  local rollType, roll = raw.rollType, raw.roll
  if rollType == "FREE" then
    if roll ~= nil then return nil, "a free award with a roll" end
  elseif F.rollTypeRank[rollType] then
    roll = private.cleanInteger(roll)
    if not roll or roll < 1 or roll > 100 then return nil, "bad roll" end
  else
    return nil, "bad roll type"
  end
  local winner = private.cleanText(raw.winner, 48)
  if not (winner and ns.helpers.NormalizeCharacterName(winner)) then return nil, "no winner" end
  local listCode
  if raw.listCode ~= nil then
    listCode = F.CleanCode(raw.listCode)
    if not listCode then return nil, "bad list code" end
  end
  local itemLink = F.CleanItemLink(raw.itemLink, itemId)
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
  }
end

---The award as F4 writes it, without anything else a stored copy might carry.
---@param award wowutils_award
---@return table
function F.AwardToWire(award)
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
  }
end

---Stores one of our own awards by id (R34). Our own always go in, the size cap only evicts heard ones.
---@param awards table<string, wowutils_award>
---@param award wowutils_award
---@return boolean stored
function F.StoreAward(awards, award)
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

---Stores an award a guildmate broadcast (R5, R77), once per id. heardFrom is the sender the game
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
function F.StoreHeardAward(awards, award, heardFrom, now)
  if awards[award.id] then return false, "already stored" end
  -- every reason starts with two words of its own, the log keys its lines on them
  if award.at < now - F.awardKeepTime then
    return false, sformat("outside the 30 day window, its time %d", award.at)
  end
  if award.at > now + F.heardFutureSlack then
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
  local reason = makeRoom(F.maxHeardPerSender, "from this sender", function(_, kept) return kept.heardFrom == heardFrom end)
    or makeRoom(F.maxHeardPerLootMaster, "from this loot master", function(id) return id:sub(1, #prefix) == prefix end)
  if reason then return false, reason end
  local count = 0
  for id in pairs(awards) do
    if not skip[id] then count = count + 1 end
  end
  if count >= F.maxAwards then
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

---Our own awards of one list, oldest first (R77: a results string carries only the host's awards).
---Without a code: our awards made with no list active since a time.
---@param awards table<string, wowutils_award>
---@param ownGuid string our GUID, award ids start with it
---@param listCode string?
---@param since number? server time, only for listCode nil
---@return wowutils_award[]
function F.SelectAwards(awards, ownGuid, listCode, since)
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
--#endregion

--#region presence (F4b)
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
function F.AddPresence(presence, listCode, names, now)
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
    if slug and not known[slug] and #record.members < F.maxPresenceMembers then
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
function F.PrunePresence(presence, now)
  local threshold = now - F.awardKeepTime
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
--#endregion

--#region results string (F5)
---The results of one list as F5 writes them.
---@param awards wowutils_award[] already selected, see SelectAwards
---@param listCode string?
---@param presence wowutils_presence?
---@return table
function F.BuildResults(awards, listCode, presence)
  local wire = {}
  for _, award in ipairs(awards) do
    tinsert(wire, F.AwardToWire(award))
  end
  local present
  if presence and type(presence.members) == "table" then
    present = {}
    for _, name in ipairs(presence.members) do tinsert(present, name) end
  end
  return { v = F.resultsStringVersion, listCode = listCode, awards = wire, present = present }
end

---Needs C_EncodingUtil, only call it after load.
---@param results table see BuildResults
---@return string
function F.EncodeResultsString(results)
  local compressed = C_EncodingUtil.CompressString(F.EncodeJson(results), Enum.CompressionMethod.Zlib)
  return sformat("WUR%d:%s", F.resultsStringVersion, C_EncodingUtil.EncodeBase64(compressed))
end

---Reads a WUR<n>: results string. A newer version is refused whole (R3).
---@param str string?
---@return {v:number, listCode:string?, awards:wowutils_award[], present:string[]?}? results
---@return string? err
function F.DecodeResultsString(str)
  if type(str) ~= "string" then return nil, "Nothing to read." end
  str = str:gsub("%s+", "")
  local kind, version, body = str:match("^WU(%u)(%d+):(.*)$")
  if kind ~= "R" then return nil, "That isn't a WowUtils results string." end
  version = tonumber(version)
  if version > F.resultsStringVersion then
    return nil, "Update the WowUtils addon to read these results."
  end
  local damaged = "That results string is damaged."
  if version < 1 or body == "" or #body > F.maxResultsBytes then return nil, damaged end
  local ok, compressed = pcall(C_EncodingUtil.DecodeBase64, body)
  if not ok or type(compressed) ~= "string" or compressed == "" then return nil, damaged end
  local json
  ok, json = pcall(C_EncodingUtil.DecompressString, compressed, Enum.CompressionMethod.Zlib)
  if not ok or type(json) ~= "string" or #json > F.maxResultsBytes then return nil, damaged end
  local raw = F.DecodeJson(json)
  if type(raw) ~= "table" or type(raw.awards) ~= "table" then return nil, damaged end
  if (tonumber(raw.v) or 0) > F.resultsStringVersion then
    return nil, "Update the WowUtils addon to read these results."
  end
  local results = { v = raw.v, listCode = raw.listCode ~= nil and F.CleanCode(raw.listCode) or nil, awards = {} }
  for _, rawAward in ipairs(raw.awards) do
    local award, err = F.ParseAward(rawAward)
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
--#endregion

--#region version check (R49)
F.protocolVersion = 1 -- bumped when the raid messages change shape, 1.0.11 never answers at all

---@param rosterNames string[]
---@param replies table<string, {version:string, protocol:number}> keyed by slug
---@return {name:string, status:"ok"|"old"|"none", version:string?}[] sorted, problems first
function F.SummarizeVersions(rosterNames, replies)
  local rows = {}
  for _, name in ipairs(rosterNames) do
    local reply = replies[ns.helpers.NormalizeCharacterName(name) or ""]
    local status = "none"
    if reply then
      status = (tonumber(reply.protocol) or 0) >= F.protocolVersion and "ok" or "old"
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
--#endregion
