-- reservesRolls.lua as the client loads it on Forever, on top of reserves.lua, with the client API
-- stubbed: roll lines read with RANDOM_ROLL_RESULT, the host's order and flip, what doesn't count,
-- awards (F4) with their guild broadcast, presence (F4b) and the WUR1: results string (F5).

local NOW = 1765313000

local function newAddon(opts)
  opts = opts or {}
  WowStub.reset({
    now = NOW,
    inGroup = opts.inGroup,
    inRaid = opts.inRaid,
    units = opts.units or { player = { "Me", "Self" } },
    secret = opts.secret,
  })
  local ns = WowStub.load({}, { "enums.lua", "helpers.lua", "reservesFormat.lua" })
  ns.me = { name = "Me Self", guid = "Player-6000-0A1B2C3D", partialGuid = "6000-0A1B2C3D" }
  ns.events = { eventFrame = CreateFrame("Frame") }
  ns.DealAfterLoadingScreen = function() end
  ns.print = function(text) table.insert(WowStub.printed, text) end
  ns.mapping = { ConvertPartialGuidToGuid = function(id) return "Player-" .. id end }
  ns.sent = {}
  ns.awardsSent = {}
  ns.communication = {
    SendGroupMessage = function(msgType, build)
      table.insert(ns.sent, { msgType = msgType, payload = type(build) == "function" and build() or build })
    end,
    SendAward = function(id, payload) table.insert(ns.awardsSent, { id = id, payload = payload }) end,
  }
  ns.gui = {
    ShowDetail = function(_, title, body) ns.shownDetail = { title = title, body = body } end,
    ShowRollWindow = function() ns.rollWindowShown = true end,
    ShowRaiderRoll = function() ns.raiderRollShown = true end,
  }
  _G.WowUtilsDB = { localData = { reserves = { lists = {} }, awards = {}, presence = {}, softresLog = {} } }
  _G.Enum.TooltipDataType = { Item = 0 }
  _G.TooltipDataProcessor = { AddTooltipPostCall = function() end }
  _G.GetNumGroupMembers = function()
    local n = 0
    for unit in pairs(WowStub.units) do if unit:match("^raid") then n = n + 1 end end
    return n
  end
  _G.UnitIsGroupLeader = function(unit) return opts.leader ~= nil and UnitIsUnit(unit, opts.leader) end
  _G.GetLootMethod = function()
    if opts.masterLooterRaidIndex then return "master", nil, opts.masterLooterRaidIndex end
    return "group"
  end
  _G.RANDOM_ROLL_RESULT = opts.rollFormat or "%s rolls %d (%d-%d)"
  ns.chat = {}
  _G.ChatThrottleLib = {
    SendChatMessage = function(_, prio, prefix, text, chatType, language, target)
      table.insert(ns.chat, { text = text, chatType = chatType, target = target })
    end,
  }
  ns.randomRolls = {}
  _G.RandomRoll = function(low, high) table.insert(ns.randomRolls, { low, high }) end
  if opts.noRandomRoll then _G.RandomRoll = nil end
  _G.GetInstanceInfo = function() return "Onyxia's Lair", "raid", 9, "", 40, 0, false, 249 end
  ns.given = {}
  ns.lootSlots = opts.lootSlots or {}
  _G.GetLootSlotLink = function(slot) return ns.lootSlots[slot] end
  _G.GetMasterLootCandidate = opts.candidates and function(slot, index) return opts.candidates[index] end or nil
  _G.GiveMasterLoot = opts.candidates and function(slot, index) table.insert(ns.given, { slot, index }) end or nil
  _G.GetPlayerInfoByGUID = nil
  WowStub.load(ns, { "reserves.lua", "reservesRolls.lua" })
  return ns
end

local drapeLink = "|cffa335ee|Hitem:17078::::::::60:::::|h[Sapphiron Drape]|h|r"
local headLink = "|cffa335ee|Hitem:18423::::::::60:::::|h[Head of Onyxia]|h|r"

local raidUnits = {
  player = { "Me", "Self" },
  raid1 = { "Me", "Self" },
  raid2 = { "Rowzy", "Forsen" },
  raid3 = { "Tamsin", "Vale" },
  raid4 = { "Bob", "Smith" },
  raid5 = { "Ola", "Nordmann" },
}

---the fixture list plus a second reserver of the drape without a bonus
local function useList(ns)
  local F = ns.reservesFormat
  local list = assert(F.ParseList({
    code = "K7Q2MX",
    entries = {
      { name = "Tamsin Vale", class = "WARRIOR", items = { { itemId = 17078, bonus = 20 } } },
      { name = "Bob Smith", items = { { itemId = 17078, bonus = 0 } } },
    },
    hard = {},
  }))
  list.source = "file"
  WowUtilsDB.localData.reserves.lists.K7Q2MX = list
  WowUtilsDB.localData.reserves.active = { code = "K7Q2MX", at = GetServerTime(), by = "self" }
end

local function hostInRaid(extra)
  local opts = { inGroup = true, inRaid = true, units = raidUnits, leader = "raid1" }
  for k, v in pairs(extra or {}) do opts[k] = v end
  local ns = newAddon(opts)
  useList(ns)
  return ns
end

local function roll(ns, text)
  ns.events.CHAT_MSG_SYSTEM(text)
end

local function order(ns)
  local out = {}
  for _, r in ipairs(ns.reservesFormat.SortedRolls(ns.reserves.rolls.GetSession())) do
    table.insert(out, string.format("%s %s %d+%d", r.name, r.rollType, r.roll, r.bonus))
  end
  return out
end

local function logText()
  return table.concat(WowUtilsDB.localData.softresLog, "\n")
end

describe("roll lines (RANDOM_ROLL_RESULT)", function()
  it("reads a two part name from the client's format, not the first word", function()
    local match = assert(newAddon().reservesFormat.BuildRollMatcher("%s rolls %d (%d-%d)"))
    assert.same({ "Tamsin Vale", 87, 1, 100 }, { match("Tamsin Vale rolls 87 (1-100)") })
    assert.is_nil((match("Tamsin Vale has come online.")))
  end)

  it("follows a translation that numbers and reorders its arguments", function()
    local F = newAddon().reservesFormat
    local german = assert(F.BuildRollMatcher("%1$s würfelt. Ergebnis: %2$d (%3$d-%4$d)"))
    assert.same({ "Tamsin Vale", 87, 1, 100 }, { german("Tamsin Vale würfelt. Ergebnis: 87 (1-100)") })
    local reordered = assert(F.BuildRollMatcher("(%3$d-%4$d) %2$d: %1$s"))
    assert.same({ "Tamsin Vale", 87, 1, 100 }, { reordered("(1-100) 87: Tamsin Vale") })
  end)

  it("refuses a format it can't read instead of guessing", function()
    local F = newAddon().reservesFormat
    assert.is_nil(F.BuildRollMatcher(nil))
    assert.is_nil(F.BuildRollMatcher("%s rolls %d"))
  end)

  it("counts a raid member's roll line under the name the group knows", function()
    local ns = hostInRaid()
    assert.is_true(ns.reserves.rolls.StartRoll(drapeLink, 20))
    roll(ns, "Tamsin Vale rolls 70 (1-100)")
    assert.same({ "Tamsin Vale SR 70+20" }, order(ns))
  end)
end)

describe("roll order", function()
  it("puts SR first with its bonus, then MS, then OS", function()
    local ns = hostInRaid()
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    roll(ns, "Ola Nordmann rolls 100 (1-100)")
    ns.reserves.OnGroupMessage("Z", ns.reserves.rolls.GetSession().id .. "^OS", "RAID", "Ola Nordmann")
    roll(ns, "Rowzy Forsen rolls 99 (1-100)")
    roll(ns, "Bob Smith rolls 85 (1-100)")
    roll(ns, "Tamsin Vale rolls 70 (1-100)")
    assert.same({
      "Tamsin Vale SR 70+20", -- 90 with SR+ beats Bob's 85
      "Bob Smith SR 85+0",
      "Rowzy Forsen MS 99+0",
      "Ola Nordmann OS 100+0",
    }, order(ns))
  end)
end)

describe("plain /roll and the host's flip (R49)", function()
  it("counts a plain roll as SR for a reserver and MS for anyone else", function()
    local ns = hostInRaid()
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    roll(ns, "Tamsin Vale rolls 50 (1-100)")
    roll(ns, "Rowzy Forsen rolls 60 (1-100)")
    assert.same({ "Tamsin Vale SR 50+20", "Rowzy Forsen MS 60+0" }, order(ns))
  end)

  it("lets the host flip SR to MS, which drops the bonus, and round to OS and back", function()
    local ns = hostInRaid()
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    roll(ns, "Tamsin Vale rolls 50 (1-100)")
    roll(ns, "Rowzy Forsen rolls 60 (1-100)")
    ns.reserves.rolls.FlipRoll("tamsin-vale")
    assert.same({ "Rowzy Forsen MS 60+0", "Tamsin Vale MS 50+0" }, order(ns))
    ns.reserves.rolls.FlipRoll("tamsin-vale")
    assert.same({ "Rowzy Forsen MS 60+0", "Tamsin Vale OS 50+0" }, order(ns))
    ns.reserves.rolls.FlipRoll("tamsin-vale")
    assert.same({ "Tamsin Vale SR 50+20", "Rowzy Forsen MS 60+0" }, order(ns))
  end)

  it("keeps the host's flip when the raider's pick arrives after it", function()
    local ns = hostInRaid()
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    roll(ns, "Tamsin Vale rolls 50 (1-100)")
    ns.reserves.rolls.FlipRoll("tamsin-vale") -- MS
    ns.reserves.OnGroupMessage("Z", ns.reserves.rolls.GetSession().id .. "^OS", "RAID", "Tamsin Vale")
    assert.same({ "Tamsin Vale MS 50+0" }, order(ns))
  end)

  it("never counts an SR pick from someone without a reserve", function()
    local ns = hostInRaid()
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    local id = ns.reserves.rolls.GetSession().id
    ns.reserves.OnGroupMessage("Z", id .. "^SR", "RAID", "Rowzy Forsen")
    roll(ns, "Rowzy Forsen rolls 60 (1-100)")
    assert.same({ "Rowzy Forsen MS 60+0" }, order(ns))
  end)

  it("takes only a raider's first pick, so OS can't turn into MS after the roll", function()
    local ns = hostInRaid()
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    local id = ns.reserves.rolls.GetSession().id
    ns.reserves.OnGroupMessage("Z", id .. "^OS", "RAID", "Rowzy Forsen")
    roll(ns, "Rowzy Forsen rolls 99 (1-100)")
    ns.reserves.OnGroupMessage("Z", id .. "^MS", "RAID", "Rowzy Forsen")
    assert.same({ "Rowzy Forsen OS 99+0" }, order(ns))
  end)
end)

describe("rolls that don't count", function()
  it("ignores out of range rolls, a second roll and rolls after the window, with a log line", function()
    local ns = hostInRaid()
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    roll(ns, "Rowzy Forsen rolls 900 (1-1000)")
    roll(ns, "Bob Smith rolls 99 (50-100)")
    roll(ns, "Tamsin Vale rolls 40 (1-100)")
    roll(ns, "Tamsin Vale rolls 95 (1-100)")
    WowStub.time = WowStub.time + 21
    roll(ns, "Ola Nordmann rolls 77 (1-100)")
    assert.same({ "Tamsin Vale SR 40+20" }, order(ns))
    local text = logText()
    assert.matches("'Rowzy Forsen' on roll %S+: out of range %(900, 1%-1000%)", text)
    assert.matches("'Bob Smith' on roll %S+: out of range %(99, 50%-100%)", text)
    assert.matches("'Tamsin Vale' on roll %S+: a second roll", text)
    assert.matches("'Ola Nordmann' on roll %S+: outside the roll window", text)
  end)

  it("ignores roll lines from outside the group", function()
    local ns = hostInRaid()
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    roll(ns, "Random Stranger rolls 100 (1-100)")
    assert.same({}, order(ns))
  end)

  it("leaves a raider's roll line to the host", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = raidUnits, leader = "raid2" })
    useList(ns)
    local ok, message = ns.reserves.rolls.StartRoll(drapeLink, 20)
    assert.is_false(ok)
    assert.matches("Only the master looter", message, 1, true)
    assert.is_nil(ns.reserves.rolls.GetSession())
  end)
end)

describe("the raider's buttons", function()
  local function offer(ns, sender)
    ns.reserves.OnGroupMessage("Y", "1765313000-1^17078^20^" .. drapeLink, "RAID", sender or "Me Self")
  end

  it("offers SR only to a raider who reserved the item, and rolls 1-100 with the pick", function()
    local reserver = newAddon({ inGroup = true, inRaid = true, units = { player = { "Tamsin", "Vale" }, raid1 = { "Me", "Self" }, raid2 = { "Tamsin", "Vale" } }, leader = "raid1" })
    reserver.me.name = "Tamsin Vale"
    useList(reserver)
    WowUtilsDB.localData.reserves.active.by = "Me Self"
    offer(reserver)
    assert.is_true(reserver.raiderRollShown)
    assert.is_true(reserver.reserves.rolls.GetOffered().reserved)
    assert.is_true(reserver.reserves.rolls.Pick("SR"))
    assert.same({ { 1, 100 } }, reserver.randomRolls)
    assert.same({ msgType = "Z", payload = "1765313000-1^SR" }, reserver.sent[1])
    assert.is_false(reserver.reserves.rolls.Pick("MS")) -- one roll per offer

    local other = newAddon({ inGroup = true, inRaid = true, units = { player = { "Rowzy", "Forsen" }, raid1 = { "Me", "Self" }, raid2 = { "Rowzy", "Forsen" } }, leader = "raid1" })
    other.me.name = "Rowzy Forsen"
    useList(other)
    offer(other)
    assert.is_false(other.reserves.rolls.GetOffered().reserved)
    assert.is_false(other.reserves.rolls.Pick("SR"))
    assert.same({}, other.randomRolls)
  end)

  it("ignores a roll offered by someone who isn't the host", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = { player = { "Rowzy", "Forsen" }, raid1 = { "Me", "Self" }, raid2 = { "Rowzy", "Forsen" }, raid3 = { "Tamsin", "Vale" } }, leader = "raid1" })
    offer(ns, "Tamsin Vale")
    assert.is_nil(ns.reserves.rolls.GetOffered())
  end)

  it("says to type /roll on a client without RandomRoll", function()
    local ns = newAddon({ inGroup = true, inRaid = true, units = { player = { "Rowzy", "Forsen" }, raid1 = { "Me", "Self" }, raid2 = { "Rowzy", "Forsen" } }, leader = "raid1", noRandomRoll = true })
    offer(ns)
    assert.is_false(ns.reserves.rolls.Pick("MS"))
    assert.same({ "Type /roll, this client has no roll button." }, WowStub.printed)
    assert.matches("'RandomRoll' doesn't exist on this client", logText(), 1, true)
  end)
end)

describe("awards (F4)", function()
  it("writes the winner's award with the F4 shape and a lootMasterGuid:serverTime:itemId:counter id", function()
    local ns = hostInRaid()
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    roll(ns, "Tamsin Vale rolls 87 (1-100)")
    roll(ns, "Rowzy Forsen rolls 60 (1-100)")
    local award = assert(ns.reserves.rolls.AwardRoll("tamsin-vale"))
    local id = "Player-6000-0A1B2C3D:1765313000:17078:1"
    assert.same({
      id = id,
      listCode = "K7Q2MX",
      itemId = 17078,
      itemLink = drapeLink,
      winner = "Tamsin Vale",
      rollType = "SR",
      roll = 87,
      at = NOW,
      instanceId = 249,
    }, WowUtilsDB.localData.awards[id])
    assert.equals(award, WowUtilsDB.localData.awards[id])
    -- a second copy given in the same second gets the next counter
    local second = assert(ns.reserves.rolls.AwardRoll("rowzy-forsen"))
    assert.equals("Player-6000-0A1B2C3D:1765313000:17078:2", second.id)
    assert.equals("MS", second.rollType)
    assert.same({ id, second.id }, { ns.awardsSent[1].id, ns.awardsSent[2].id })
    assert.same(WowUtilsDB.localData.awards[id], ns.reservesFormat.ParseAward(ns.reservesFormat.DecodeJson(ns.awardsSent[1].payload)))
    assert.same({ text = drapeLink .. " goes to Tamsin Vale (SR 87 +20)", chatType = "RAID" }, ns.chat[#ns.chat - 1])
  end)

  it("writes a free award with no roll, to a group member only", function()
    local ns = hostInRaid()
    assert.is_true(ns.reserves.rolls.AwardFree("Rowzy Forsen", headLink))
    local award = WowUtilsDB.localData.awards["Player-6000-0A1B2C3D:1765313000:18423:1"]
    assert.equals("FREE", award.rollType)
    assert.is_nil(award.roll)
    assert.equals("Rowzy Forsen", award.winner)
    local ok, message = ns.reserves.rolls.AwardFree("Random Stranger", headLink)
    assert.is_false(ok)
    assert.equals("Random Stranger isn't in the group.", message)
  end)

  it("gives the item from the loot window under master loot", function()
    local ns = hostInRaid({ masterLooterRaidIndex = 1, candidates = { "Me", "Rowzy", "Tamsin" }, lootSlots = { [2] = drapeLink } })
    ns.reserves.OnLootWindow({ { itemLink = headLink, slot = 1, quality = 4 }, { itemLink = drapeLink, slot = 2, quality = 4 } })
    assert.is_true(ns.rollWindowShown)
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    roll(ns, "Tamsin Vale rolls 87 (1-100)")
    ns.reserves.rolls.AwardRoll("tamsin-vale")
    assert.same({ { 2, 3 } }, ns.given)
  end)

  it("only records the award when the client has no master loot give", function()
    local ns = hostInRaid({ masterLooterRaidIndex = 1, lootSlots = { [2] = drapeLink } })
    ns.reserves.OnLootWindow({ { itemLink = drapeLink, slot = 2, quality = 4 } })
    assert.is_true(ns.reserves.rolls.AwardFree("Tamsin Vale", drapeLink))
    assert.same({}, ns.given)
    assert.matches("'GetMasterLootCandidate' doesn't exist on this client", logText(), 1, true)
  end)
end)

describe("award broadcast (R5)", function()
  local function payload(ns, overrides)
    local award = {
      id = "Player-6000-0B0B0B0B:1765313000:17078:1", listCode = "K7Q2MX", itemId = 17078, itemLink = drapeLink,
      winner = "Tamsin Vale", rollType = "SR", roll = 87, at = NOW,
    }
    for k, v in pairs(overrides or {}) do award[k] = v end
    return ns.reservesFormat.EncodeJson(award)
  end

  it("stores a guildmate's award by id once, a repeat changes nothing", function()
    local ns = newAddon()
    ns.reserves.OnGuildAward(payload(ns), "Rowzy Forsen", "6000-0B0B0B0B")
    ns.reserves.OnGuildAward(payload(ns, { winner = "Rowzy Forsen" }), "Rowzy Forsen", "6000-0B0B0B0B")
    local stored = {}
    for id, award in pairs(WowUtilsDB.localData.awards) do stored[id] = award.winner end
    assert.same({ ["Player-6000-0B0B0B0B:1765313000:17078:1"] = "Tamsin Vale" }, stored)
    local _, count = logText():gsub("stored award", "")
    assert.equals(1, count)
  end)

  it("ignores an award whose id names another loot master than the sender", function()
    local ns = newAddon()
    ns.reserves.OnGuildAward(payload(ns), "Rowzy Forsen", "6000-0C0C0C0C")
    assert.same({}, WowUtilsDB.localData.awards)
  end)

  it("ignores an award whose loot master the client knows by another name", function()
    local ns = newAddon()
    _G.GetPlayerInfoByGUID = function() return "Warrior", "WARRIOR", "Human", "Human", 2, "Tamsin", "" end
    ns.reserves.OnGuildAward(payload(ns), "Rowzy Forsen", "6000-0B0B0B0B")
    assert.same({}, WowUtilsDB.localData.awards)
  end)

  it("ignores awards that don't read as F4", function()
    local ns = newAddon()
    for _, bad in ipairs({
      { rollType = "NEED" },
      { roll = 101 },
      { rollType = "FREE" }, -- a free award carries no roll
      { at = NOW + 1 }, -- the id's time
      { itemLink = headLink }, -- another item than the id's
      { itemLink = "|cffa335ee|Hitem:17078|h[Drape]|h|r|Kq1|k" },
    }) do
      ns.reserves.OnGuildAward(payload(ns, bad), "Rowzy Forsen", "6000-0B0B0B0B")
    end
    assert.same({}, WowUtilsDB.localData.awards)
  end)
end)

describe("presence (F4b, R69)", function()
  it("keeps the union of everyone seen, with the first and last time", function()
    local ns = newAddon()
    local presence = {}
    ns.reservesFormat.AddPresence(presence, "K7Q2MX", { "Me Self", "Tamsin Vale" }, NOW)
    ns.reservesFormat.AddPresence(presence, "K7Q2MX", { "Tamsin-Vale", "Rowzy Forsen" }, NOW + 600)
    assert.same({ K7Q2MX = { members = { "Me Self", "Tamsin Vale", "Rowzy Forsen" }, first = NOW, last = NOW + 600 } }, presence)
  end)

  it("is recorded by the host at a roll and an award, under the active list", function()
    local ns = hostInRaid()
    ns.reserves.rolls.StartRoll(drapeLink, 20)
    raidUnits.raid6 = { "Late", "Joiner" }
    WowStub.now = NOW + 300
    ns.reserves.rolls.AwardFree("Late Joiner", headLink)
    raidUnits.raid6 = nil
    local record = WowUtilsDB.localData.presence.K7Q2MX
    assert.equals(6, #record.members)
    assert.equals("Late Joiner", record.members[6])
    assert.same({ NOW, NOW + 300 }, { record.first, record.last })
  end)

  it("is pruned with the awards after 30 days", function()
    local ns = newAddon()
    local presence = { OLD = { members = {}, first = 0, last = NOW - 31 * 86400 }, NEW = { members = {}, first = NOW, last = NOW } }
    assert.equals(1, ns.reservesFormat.PrunePresence(presence, NOW))
    assert.is_nil(presence.OLD)
    assert.is_table(presence.NEW)
  end)
end)

describe("WUR1 results string (F5)", function()
  local function expected(ns)
    local raw = assert(ns.reservesFormat.DecodeJson(WowStub.readFile("spec/fixtures/reserves-results.json")))
    local awards = {}
    for _, a in ipairs(raw.awards) do table.insert(awards, (assert(ns.reservesFormat.ParseAward(a)))) end
    return { v = 1, listCode = raw.listCode, awards = awards, present = raw.present }
  end

  it("reads the string node's zlib wrote for the fixture", function()
    local ns = newAddon()
    assert.same(expected(ns), (ns.reservesFormat.DecodeResultsString(WowStub.readFile("spec/fixtures/reserves-results.wur1.txt"))))
  end)

  it("writes the active list's awards and presence, and reads them back the same", function()
    local ns = hostInRaid()
    local want = expected(ns)
    for _, award in ipairs(want.awards) do WowUtilsDB.localData.awards[award.id] = award end
    WowUtilsDB.localData.awards.other = assert(ns.reservesFormat.ParseAward({
      id = "Player-6000-0A1B2C3D:1765313100:19019:1", listCode = "OTHER", itemId = 19019,
      itemLink = "|cffff8000|Hitem:19019::::::::60:::::|h[Thunderfury]|h|r", winner = "Bob Smith", rollType = "MS", roll = 3, at = 1765313100,
    }))
    WowUtilsDB.localData.presence.K7Q2MX = { members = want.present, first = NOW, last = NOW }
    ns.reserves.SlashCommand("results")
    assert.equals("WUR1:", ns.shownDetail.body:sub(1, 5))
    assert.matches("K7Q2MX, 2 awards", ns.shownDetail.title, 1, true)
    assert.same(want, (ns.reservesFormat.DecodeResultsString(ns.shownDetail.body)))
  end)

  it("refuses a newer version whole and says to update", function()
    local ns = newAddon()
    local F = ns.reservesFormat
    local body = WowStub.readFile("spec/fixtures/reserves-results.wur1.txt"):sub(6)
    local results, err = F.DecodeResultsString("WUR2:" .. body)
    assert.is_nil(results)
    assert.matches("Update the WowUtils addon", err, 1, true)
    local inner = F.EncodeResultsString({ v = 2, listCode = "K7Q2MX", awards = {} })
    results, err = F.DecodeResultsString(inner)
    assert.is_nil(results)
    assert.matches("Update the WowUtils addon", err, 1, true)
  end)
end)

describe("retail", function()
  it("never loads rolls, awards or presence", function()
    WowStub.reset()
    _G.WOW_PROJECT_ID = _G.WOW_PROJECT_MAINLINE
    local ns = WowStub.load({}, { "enums.lua", "helpers.lua", "reservesFormat.lua" })
    ns.events = { eventFrame = CreateFrame("Frame") }
    WowStub.load(ns, { "reserves.lua", "reservesRolls.lua" })
    assert.is_nil(ns.reserves)
    assert.is_nil(ns.events.CHAT_MSG_SYSTEM)
    assert.same({}, ns.events.eventFrame.events)
  end)
end)
