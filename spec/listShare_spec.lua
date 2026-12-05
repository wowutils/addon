-- The raid list share end to end: the real send queue in communication.lua, the zlib + base64 wrap,
-- AceComm's chunking, a loopback standing in for the server, AceComm's reassembly and the receiving
-- handler's channel filter. Only ChatThrottleLib and the network are stubbed.

local function newAddon(opts)
  WowStub.reset(opts)
  local ns = WowStub.load({}, { "enums.lua", "helpers.lua", "reservesFormat.lua" })
  ns.config = { currentDBVersion = 1, configVersion = 1 }
  ns.me = { guid = "Player-6000-0A1B2C3D", partialGuid = "6000-0A1B2C3D", name = "Me Self" }
  ns.hasDataAddon = false
  ns.restrictedAddonMessages = false
  ns.database = {
    GetCurrentCharDB = function() return {} end,
    GetAllCharsDB = function() return {} end,
  }
  ns.mapping = { toRealData = {} }
  ns.received = {}
  ns.reserves = {
    OnGroupMessage = function(msgType, data, channel, sender)
      table.insert(ns.received, { msgType = msgType, data = data, channel = channel, sender = sender })
    end,
  }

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
  WowStub.load(ns, { "communication.lua" })

  ns.wire = wire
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
      return ns.reservesFormat.EncodeListShare(list)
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
    assert.same(list, (ns.reservesFormat.DecodeListShare(got.data)))
  end)

  it("sends nothing while out of a group", function()
    local ns = newAddon({ inGroup = false })
    ns.communication.SendGroupMessage(ns.enums.addonMessagesTypes.reservesActive, "K7Q2MX^abc")
    assert.equals(0, #ns.wire)
  end)

  it("keeps guild types off group channels and group types off the guild channel", function()
    local ns = newAddon({ inGroup = true, inRaid = true })
    local handler = ns.communication.msgHandlers.wowutilsS
    local reachedGuildData = false
    ns.mapping.toRealData = setmetatable({}, { __index = function() reachedGuildData = true end })
    -- a guild data message (type A) arriving on the raid channel
    handler("wowutilsS", "A0010010SGUID@payload", "RAID", "Someone Else")
    assert.is_false(reachedGuildData)
    -- a reserve message (type S) arriving on the guild channel
    handler("wowutilsS", "S0010010S6000-0A1B2C3D@payload", "GUILD", "Someone Else")
    assert.equals(0, #ns.received)
  end)
end)
