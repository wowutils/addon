---@class wowutilsPrivate
---@field reservesFormat wowutils_reservesFormat

---@type string, wowutilsPrivate
local addon_name, ns = ...

-- Soft reserve formats and the rules that only read them: the data.lua reserves block (F3), the award
-- log (F4) and the WUL paste string (F5), all defined in the site repo's softres formats.md and pinned by
-- the specs in spec/. Nothing here calls the client while loading, so the specs run this file as is.
-- reserves.lua is the part that talks to the game.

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

---@class wowutils_award F4, written from package A2 on
---@field id string lootMasterGuid:serverTime:itemId:counter
---@field listCode string?
---@field itemId number
---@field itemLink string
---@field winner string
---@field rollType "SR"|"MS"|"OS"|"FREE"
---@field roll number?
---@field at number
---@field instanceId number?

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
---@return {itemId:number, bonus:number}[] soft
---@return wowutils_reserveHard[] hard held for this character
function F.GetNameReserves(list, name)
  local soft, hard = {}, {}
  for _, entry in ipairs(list.entries) do
    if ns.helpers.IsSameCharacterName(entry.name, name) then
      for _, item in ipairs(entry.items) do
        tinsert(soft, item)
      end
    end
  end
  for _, h in ipairs(list.hard) do
    if h["for"] and ns.helpers.IsSameCharacterName(h["for"], name) then
      tinsert(hard, h)
    end
  end
  return soft, hard
end

---Raid members with no reserve on the list. Hard reserves held for someone don't count, they didn't pick those.
---@param list wowutils_reserveList
---@param rosterNames string[]
---@return string[]
function F.FindMissing(list, rosterNames)
  local missing = {}
  for _, rosterName in ipairs(rosterNames) do
    local found = false
    for _, entry in ipairs(list.entries) do
      if #entry.items > 0 and ns.helpers.IsSameCharacterName(entry.name, rosterName) then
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
---@return string[] lines
function F.BuildSrReply(list, name, itemText)
  if not list then
    return { "No reserve list is active right now." }
  end
  local soft, hard = F.GetNameReserves(list, name)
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
