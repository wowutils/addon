-- The raid list share end to end: the real send queue in communication.lua, the zlib + base64 wrap,
-- AceComm's chunking, a loopback standing in for the server, AceComm's reassembly and the receiving
-- handler's channel filter. Only ChatThrottleLib and the network are stubbed.

local function newAddon(opts)
  WowStub.reset(opts)
  local ns = WowStub.load(WowStub.newNs(), { "enums.lua", "helpers.lua", "json.lua", "reservesFormat.lua" })
  ns.me = { guid = "Player-6000-0A1B2C3D", partialGuid = "6000-0A1B2C3D", name = "Me Self" }
  ns.hasDataAddon = false
  ns.restrictedAddonMessages = false
  ns.database = {
    GetCurrentCharDB = function() return {} end,
    GetAllCharsDB = function() return {} end,
  }
  ns.debugMode = opts and opts.debugMode
  ns.received = {}
  ns.logged = {}
  if not (opts and opts.retail) then -- retail never loads reserves.lua
    ns.reserves = {
      OnGroupMessage = function(msgType, data, channel, sender)
        table.insert(ns.received, { msgType = msgType, data = data, channel = channel, sender = sender })
      end,
      LogOnce = function(key, str) table.insert(ns.logged, str) end,
      OnGuildAward = function(data, sender, sourceId)
        table.insert(ns.received, { msgType = "X", data = data, channel = "GUILD", sender = sender, sourceId = sourceId })
      end,
      OnGuildAwardUndo = function(data, sender, sourceId)
        table.insert(ns.received, { msgType = "a", data = data, channel = "GUILD", sender = sender, sourceId = sourceId })
      end,
    }
  end
  ns.inflated = 0
  local decompress = C_EncodingUtil.DecompressString
  C_EncodingUtil.DecompressString = function(...)
    ns.inflated = ns.inflated + 1
    return decompress(...)
  end

  -- ChatThrottleLib stand in: hands every chunk to the wire at once and reports it sent
  local wire = {}
  _G.ChatThrottleLib = {
    SendAddonMessage = function(_, prio, prefix, text, distribution, target, queueName, callback, callbackArg)
      table.insert(wire, { prefix = prefix, text = text, distribution = distribution })
      if callback then callback(callbackArg, 1) end
    end,
  }
  _G.C_ChatInfo = { RegisterAddonMessagePrefix = function() end }
  WowStub.load(ns, {
    "libs/LibStub/LibStub.lua",
    "libs/CallbackHandler-1.0/CallbackHandler-1.0.lua",
    "libs/AceComm-3.0/AceComm-3.0.lua",
  })
  WowStub.load(ns, { "mapping.lua", "communication.lua" })

  ns.wire = wire
  ---a message as a sender on this format would put it on the wire, payload wrapped like prepString does
  ---@param versions string? the header's dbVersion and configVersion, "001001" by default
  ---@param isCbor boolean?
  function ns.encodeMessage(msgType, payload, versions, isCbor)
    local wrapped = C_EncodingUtil.EncodeBase64(C_EncodingUtil.CompressString(payload, Enum.CompressionMethod.Zlib))
    return msgType .. (versions or "001001") .. (isCbor and "1" or "0") .. "S6000-0B0B0B0B@" .. wrapped
  end
  ---delivers everything on the wire as the server would, to the receiving client's AceComm
  function ns.deliver(sender)
    local aceComm = LibStub("AceComm-3.0")
    local onEvent = aceComm.frame:GetScript("OnEvent")
    for _, message in ipairs(wire) do
      onEvent(aceComm.frame, "CHAT_MSG_ADDON", message.prefix, message.text, message.distribution:upper(), sender)
    end
    for i = #wire, 1, -1 do wire[i] = nil end
  end
  return ns
end

local function bigList(ns)
  local entries = {}
  for i = 1, 40 do
    entries[i] = {
      name = "Raider" .. i .. " Surname" .. i,
      class = "WARRIOR",
      items = { { itemId = 17000 + i, bonus = (i % 6) * 10 }, { itemId = 18000 + i, bonus = 0 } },
    }
  end
  return assert(ns.reservesFormat.ParseList({ code = "K7Q2MX", raidSlug = "molten-core", startsAt = 1765310400, perCharacter = 2, entries = entries, hard = {} }))
end

describe("raid list share", function()
  it("splits a full raid's list into chunks and reassembles the same list", function()
    local ns = newAddon({ inGroup = true, inRaid = true })
    local list = bigList(ns)
    ns.communication.SendGroupMessage(ns.enums.addonMessagesTypes.reservesListShare, function()
      return ns.mapping.GetMsgData(ns.enums.context.reservesListShare, list)
    end, { subKey = list.code })

    assert.is_true(#ns.wire > 1, "a 40 raider list should not fit one addon message")
    for _, message in ipairs(ns.wire) do
      assert.equals("wowutilsS", message.prefix)
      assert.equals("raid", message.distribution)
      assert.is_true(#message.text <= 255)
    end

    ns.deliver("Host Leader")
    assert.equals(1, #ns.received)
    local got = ns.received[1]
    assert.equals("T", got.msgType)
    assert.equals("RAID", got.channel)
    assert.equals("Host Leader", got.sender)
    assert.same(list, (ns.reservesFormat.ParseList(got.data)))
  end)

  it("shares a hidden list without anyone's reserves, and its stamp matches what the raid gets", function()
    local ns = newAddon({ inGroup = true, inRaid = true })
    local list = bigList(ns)
    list.hidden = true
    list.runLabel = "Thursday Setup 1"
    list.hard = { { itemId = 18423, ["for"] = "Raider1 Surname1" } }
    ns.communication.SendGroupMessage(ns.enums.addonMessagesTypes.reservesListShare, function()
      return ns.mapping.GetMsgData(ns.enums.context.reservesListShare, list)
    end, { subKey = list.code })
    ns.deliver("Host Leader")
    local got = assert(ns.reservesFormat.ParseList(ns.received[1].data))
    assert.same({}, got.entries)
    assert.is_true(got.hidden)
    assert.equals("Thursday Setup 1", got.runLabel)
    assert.same(list.hard, got.hard)
    -- the raider's copy carries the host's stamp, so the broadcast doesn't send them asking again
    assert.equals(ns.reservesFormat.Fingerprint(list), ns.reservesFormat.Fingerprint(got))
  end)

  it("reads a list share from a newer addon whose guild data versions moved on", function()
    local ns = newAddon({ inGroup = true, inRaid = true })
    local list = bigList(ns)
    local payload = ns.mapping.GetMsgData(ns.enums.context.reservesListShare, list)
    ns.communication.msgHandlers.wowutilsS("wowutilsS", ns.encodeMessage("T", payload, "009009", true), "RAID", "Host Leader")
    assert.equals(1, #ns.received)
    assert.same(list, (ns.reservesFormat.ParseList(ns.received[1].data)))
  end)

  it("flags the list share as cbor in the header", function()
    local ns = newAddon({ inGroup = true, inRaid = true })
    local list = assert(ns.reservesFormat.ParseList({ code = "K7Q2MX", entries = { { name = "Tamsin Vale", items = { { itemId = 17078, bonus = 0 } } } }, hard = {} }))
    ns.communication.SendGroupMessage(ns.enums.addonMessagesTypes.reservesListShare, ns.mapping.GetMsgData(ns.enums.context.reservesListShare, list))
    assert.equals(1, #ns.wire)
    assert.matches("^T0010011", ns.wire[1].text)
  end)

  it("sends nothing while out of a group", function()
    local ns = newAddon({ inGroup = false })
    ns.communication.SendGroupMessage(ns.enums.addonMessagesTypes.reservesActive, "K7Q2MX^abc")
    assert.equals(0, #ns.wire)
  end)

  it("works on a client without the instance group category", function()
    local ns = newAddon({ inGroup = true, inRaid = true, noInstanceCategory = true, debugMode = true })
    ns.communication.SendGroupMessage(ns.enums.addonMessagesTypes.reservesActive, "K7Q2MX^abc")
    assert.equals(1, #ns.wire)
    assert.equals("raid", ns.wire[1].distribution)
    assert.equals(1, #ns.logged)
  end)

  it("keeps guild types off group channels", function()
    local ns = newAddon({ inGroup = true, inRaid = true })
    local handler = ns.communication.msgHandlers.wowutilsS
    local reachedGuildData = 0
    -- a data type no message uses yet, standing in for any guild data parser
    ns.mapping.toRealData.z = function() reachedGuildData = reachedGuildData + 1 end
    local message = ns.encodeMessage("A", "zdata")
    handler("wowutilsS", message, "RAID", "Someone Else")
    assert.equals(0, reachedGuildData)
    handler("wowutilsS", message, "GUILD", "Someone Else") -- the same message where it belongs
    assert.equals(1, reachedGuildData)
  end)

  it("keeps group types off the guild channel", function()
    local ns = newAddon({ inGroup = true, inRaid = true })
    local handler = ns.communication.msgHandlers.wowutilsS
    local message = ns.encodeMessage("S", "TK7Q2MX^abc")
    handler("wowutilsS", message, "GUILD", "Someone Else")
    assert.equals(0, #ns.received)
    handler("wowutilsS", message, "RAID", "Someone Else") -- the same message where it belongs
    assert.equals(1, #ns.received)
    assert.same({ code = "K7Q2MX", fingerprint = "abc" }, ns.received[1].data)
  end)

  it("never lets a group message carry another type's data", function()
    local ns = newAddon({ inGroup = true, inRaid = true })
    local reachedGuildData = 0
    ns.mapping.toRealData.A = function() reachedGuildData = reachedGuildData + 1 end
    ns.communication.msgHandlers.wowutilsS("wowutilsS", ns.encodeMessage("S", "A1?data"), "RAID", "Someone Else")
    ns.communication.msgHandlers.wowutilsS("wowutilsS", ns.encodeMessage("S", "UK7Q2MX"), "RAID", "Someone Else")
    assert.equals(0, reachedGuildData)
    assert.same({}, ns.received)
  end)

  it("doesn't inflate group messages on a client without soft reserves", function()
    local ns = newAddon({ inGroup = true, inRaid = true, retail = true })
    ns.communication.msgHandlers.wowutilsS("wowutilsS", ns.encodeMessage("T", "{}"), "RAID", "Someone Else")
    assert.equals(0, ns.inflated)
  end)

  it("drops a small group message that inflates past the limit", function()
    local ns = newAddon({ inGroup = true, inRaid = true })
    local message = ns.encodeMessage("T", string.rep("a", 70000))
    assert.is_true(#message < 16 * 1024)
    ns.communication.msgHandlers.wowutilsS("wowutilsS", message, "RAID", "Someone Else")
    assert.equals(1, ns.inflated)
    assert.equals(0, #ns.received)
  end)

  it("carries an award to every guildmate over the guild channel", function()
    local ns = newAddon({ inGroup = true, inRaid = true })
    local award = { id = "Player-6000-0A1B2C3D:1765313000:17078:1", itemId = 17078, winner = "Tamsin Vale" }
    ns.communication.SendAward(award.id, ns.mapping.GetMsgData(ns.enums.context.reservesAward, award))
    assert.equals(1, #ns.wire)
    assert.equals("guild", ns.wire[1].distribution)
    assert.matches("^X0010011", ns.wire[1].text) -- flagged as cbor
    ns.deliver("Host Leader")
    assert.same({ { msgType = "X", data = award, channel = "GUILD", sender = "Host Leader", sourceId = "6000-0A1B2C3D" } }, ns.received)
  end)

  it("never hands an award to the guild data paths", function()
    local ns = newAddon({ inGroup = true, inRaid = true })
    local award = { id = "Player-6000-0B0B0B0B:1765313000:17078:1", itemId = 17078, winner = "Tamsin Vale" }
    local payload = ns.mapping.GetMsgData(ns.enums.context.reservesAward, award)
    assert.matches("^Y", payload)
    local handler = ns.communication.msgHandlers.wowutilsS
    handler("wowutilsS", ns.encodeMessage("A", payload, nil, true), "GUILD", "Someone Else") -- the cbor path
    handler("wowutilsS", ns.encodeMessage("A", "~unknown@" .. payload), "GUILD", "Someone Else") -- the @ split
    assert.same({}, ns.received)
  end)

  it("carries an award's undo to every guildmate over the guild channel", function()
    local ns = newAddon({ inGroup = true, inRaid = true })
    local award = { id = "Player-6000-0A1B2C3D:1765313000:17078:1", itemId = 17078, winner = "Tamsin Vale", undone = 1765313060 }
    ns.communication.SendAwardUndo(award.id, ns.mapping.GetMsgData(ns.enums.context.reservesAwardUndo, award))
    assert.equals(1, #ns.wire)
    assert.equals("guild", ns.wire[1].distribution)
    assert.matches("^a0010011", ns.wire[1].text) -- flagged as cbor
    ns.deliver("Host Leader")
    assert.same({ { msgType = "a", data = { id = award.id, undone = 1765313060 }, channel = "GUILD", sender = "Host Leader", sourceId = "6000-0A1B2C3D" } }, ns.received)
  end)

  it("never hands an undo to the guild data paths", function()
    local ns = newAddon({ inGroup = true, inRaid = true })
    local payload = ns.mapping.GetMsgData(ns.enums.context.reservesAwardUndo, { id = "Player-6000-0B0B0B0B:1765313000:17078:1", undone = 1765313060 })
    assert.matches("^b", payload)
    local reachedParser = 0
    local parser = ns.mapping.toRealData.b
    ns.mapping.toRealData.b = function(...)
      reachedParser = reachedParser + 1
      return parser(...)
    end
    local handler = ns.communication.msgHandlers.wowutilsS
    handler("wowutilsS", ns.encodeMessage("A", payload, nil, true), "GUILD", "Someone Else") -- the cbor path
    handler("wowutilsS", ns.encodeMessage("A", "~unknown@" .. payload), "GUILD", "Someone Else") -- the @ split
    handler("wowutilsS", ns.encodeMessage("X", payload, nil, true), "GUILD", "Someone Else") -- the award's own type
    assert.equals(0, reachedParser)
    assert.same({}, ns.received)
  end)

  it("keeps undos off group channels and drops an oversized one before inflating it", function()
    local ns = newAddon({ inGroup = true, inRaid = true })
    local payload = ns.mapping.GetMsgData(ns.enums.context.reservesAwardUndo, { id = "Player-6000-0B0B0B0B:1765313000:17078:1", undone = 1765313060 })
    ns.communication.msgHandlers.wowutilsS("wowutilsS", ns.encodeMessage("a", payload, nil, true), "RAID", "Someone Else")
    ns.communication.msgHandlers.wowutilsS("wowutilsS", "a0010011S6000-0B0B0B0B@" .. string.rep("A", 300), "GUILD", "Someone Else")
    assert.equals(0, ns.inflated)
    assert.same({}, ns.received)
  end)

  it("keeps awards off group channels", function()
    local ns = newAddon({ inGroup = true, inRaid = true })
    ns.communication.msgHandlers.wowutilsS("wowutilsS", ns.encodeMessage("X", "{}"), "RAID", "Someone Else")
    assert.same({}, ns.received)
  end)

  it("doesn't inflate an award on a client without soft reserves", function()
    local ns = newAddon({ inGroup = true, inRaid = true, retail = true })
    local reachedGuildData = 0
    ns.mapping.toRealData["{"] = function() reachedGuildData = reachedGuildData + 1 end
    ns.communication.msgHandlers.wowutilsS("wowutilsS", ns.encodeMessage("X", "{}"), "GUILD", "Someone Else")
    assert.equals(0, ns.inflated)
    assert.equals(0, reachedGuildData)
  end)

  it("drops an oversized award before inflating it", function()
    local ns = newAddon({ inGroup = true, inRaid = true })
    local message = "X0010010S6000-0B0B0B0B@" .. string.rep("A", 4 * 1024)
    ns.communication.msgHandlers.wowutilsS("wowutilsS", message, "GUILD", "Someone Else")
    assert.equals(0, ns.inflated)
    assert.same({}, ns.received)
  end)

  it("sends an award ahead of a queued item cache", function()
    local ns = newAddon({ inGroup = true, inRaid = true })
    ns.config.itemCacheSync = true
    -- a busy lane holds the queue, so both wait and the priorities pick the order
    ChatThrottleLib.Prio = { NORMAL = { Ring = { pos = true } } }
    local data = { guid = "Player-6000-0C0C0C0C", droptimizerKey = "other-char", itemCache2 = {} }
    ns.mapping.ConvertGuidToMsgFormat = function() return "6000-0C0C0C0C" end
    ns.mapping.GetMsgData = function() return "Qitems" end
    ns.communication.SendItemsFromSpecificCharacter(data)
    WowStub.time = WowStub.time + 20 -- past the relay jitter
    ns.communication.SendAward("award-1", "{}")
    ChatThrottleLib.Prio = nil
    for _, tick in ipairs(WowStub.tickers) do tick() end
    assert.equals(1, #ns.wire)
    assert.matches("^X", ns.wire[1].text)
  end)

  it("drops an oversized group message before inflating it", function()
    local ns = newAddon({ inGroup = true, inRaid = true })
    local message = "T0010010S6000-0B0B0B0B@" .. string.rep("A", 20 * 1024)
    ns.communication.msgHandlers.wowutilsS("wowutilsS", message, "RAID", "Someone Else")
    assert.equals(0, ns.inflated)
    assert.equals(0, #ns.received)
  end)
end)
