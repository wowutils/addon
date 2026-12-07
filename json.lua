---@class wowutilsPrivate
---@field json wowutils_json

---@type string, wowutilsPrivate
local addon_name, ns = ...

local sformat, tinsert, tconcat, floor = string.format, table.insert, table.concat, math.floor
local strsub, strfind, strchar, strbyte = string.sub, string.find, string.char, string.byte

---@class wowutils_json
ns.json = {}

-- pure lua, so it runs the same in the specs. null reads as nil, so an array holding a null gets a hole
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
  function ns.json.Decode(str)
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
  function ns.json.Encode(value)
    local out = {}
    encodeValue(value, out)
    return tconcat(out)
  end
end
