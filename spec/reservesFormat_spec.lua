-- reservesFormat.lua and the name helpers, against the formats the website reads and writes.
-- spec/fixtures/reserves-list.wul1.txt and reserves-list-group.wul1.txt were written by node's zlib, the
-- way the site writes them. the group list is one group's list of a night, with its label, faction and
-- the hidden rule.

local HOUR = 60 * 60
local DAY = 24 * HOUR

local function newAddon()
  WowStub.reset()
  return WowStub.load(WowStub.newNs(), { "enums.lua", "helpers.lua", "json.lua", "reservesFormat.lua" })
end

local function fixtureList(ns)
  local raw = assert(ns.json.Decode(WowStub.readFile("spec/fixtures/reserves-list.json")))
  return assert(ns.reservesFormat.ParseList(raw))
end

local function itemText(itemId)
  local names = { [17078] = "[Sapphiron Drape]" }
  return names[itemId] or ("[item " .. itemId .. "]")
end

describe("name normalizer", function()
  local ns
  before_each(function() ns = newAddon() end)

  it("gives one slug for every way a two part name is written", function()
    local normalize = ns.helpers.NormalizeCharacterName
    assert.equals("tamsin-vale", normalize("Tamsin Vale"))
    assert.equals("tamsin-vale", normalize("Tamsin-Vale"))
    assert.equals("tamsin-vale", normalize("tamsin vale"))
    assert.equals("tamsin-vale", normalize("  Tamsin   Vale "))
    assert.equals("tamsin-vale", normalize("Tamsin - Vale"))
  end)

  it("keeps a first name alone and rejects nothing at all", function()
    local normalize = ns.helpers.NormalizeCharacterName
    assert.equals("tamsin", normalize("Tamsin"))
    assert.is_nil(normalize(""))
    assert.is_nil(normalize("  - "))
    assert.is_nil(normalize(nil))
    assert.is_nil(normalize(12))
  end)

  it("matches a first name alone against the full name, never two different surnames", function()
    local same = ns.helpers.IsSameCharacterName
    assert.is_true(same("Tamsin-Vale", "tamsin vale"))
    assert.is_true(same("Tamsin", "Tamsin Vale"))
    assert.is_true(same("Tamsin Vale", "tamsin"))
    assert.is_false(same("Tamsin Vale", "Tamsin Rook"))
    assert.is_false(same("Tamsin", "Rowzy"))
    assert.is_false(same(nil, "Tamsin"))
  end)

  it("names a unit with a surname, without one, and not at all when the client can't", function()
    WowStub.units.target = { "Tamsin", "Vale" }
    WowStub.units.focus = { "Tamsin", nil }
    WowStub.units.mouseover = { UNKNOWNOBJECT, nil }
    assert.equals("Tamsin Vale", ns.helpers.Forever_GetFullName("target"))
    assert.equals("tamsin-vale", ns.helpers.Forever_GetSlug("target"))
    assert.equals("Tamsin", ns.helpers.Forever_GetFullName("focus"))
    assert.equals("tamsin", ns.helpers.Forever_GetSlug("focus"))
    assert.is_nil(ns.helpers.Forever_GetSlug("mouseover"))
    assert.is_nil(ns.helpers.Forever_GetSlug("raid40"))
    assert.equals("me-self", ns.helpers.Forever_GetSlug())
  end)

  it("keeps the slug a name always had, a space inside it included", function()
    WowStub.units.target = { "Tamsin", "van Vale" }
    assert.equals("tamsin-van vale", ns.helpers.Forever_GetSlug("target"))
  end)
end)

describe("data.lua reserves", function()
  local ns
  before_each(function() ns = newAddon() end)

  it("reads the fixture list with every field", function()
    local data = dofile("spec/fixtures/data-v5.lua")
    local lists, problems = ns.reservesFormat.ReadDataReserves(data)
    assert.same({}, problems)
    assert.equals(1, #lists)
    assert.same({
      code = "K7Q2MX",
      raidSlug = "onyxias-lair",
      nightId = "6b1377...",
      startsAt = 1765310400,
      locksAt = 1765310400,
      perCharacter = 1,
      entries = {
        { name = "Tamsin Vale", class = "WARRIOR", items = { { itemId = 17078, bonus = 20 } } },
      },
      hard = { { itemId = 18423, ["for"] = "Rowzy Forsen", note = "Raid leader for the buff" } },
    }, lists[1])
  end)

  it("reads the lists from a v4 envelope, the one the bridge writes", function()
    local lists, problems = ns.reservesFormat.ReadDataReserves(dofile("spec/fixtures/data-v4.lua"))
    assert.same({}, problems)
    assert.equals(1, #lists)
    assert.equals("K7Q2MX", lists[1].code)
    assert.same({ { name = "Tamsin Vale", class = "WARRIOR", items = { { itemId = 17078, bonus = 20 } } } }, lists[1].entries)
  end)

  it("reads groups without a reserves block as no lists, without complaint", function()
    local data = dofile("spec/fixtures/data-v4.lua")
    data.groups[1].reserves = nil
    local lists, problems = ns.reservesFormat.ReadDataReserves(data)
    assert.same({}, lists)
    assert.same({}, problems)
  end)

  it("skips the reserves of an envelope newer than it knows", function()
    local data = dofile("spec/fixtures/data-v5.lua")
    data.schemaVersion = 6
    assert.is_nil((ns.reservesFormat.ReadDataReserves(data)))
  end)

  it("drops broken entries one by one and keeps the rest of the list", function()
    local list = ns.reservesFormat.ParseList({
      code = "ABC123",
      entries = {
        { name = "", items = { { itemId = 1 } } },
        { name = "Rowzy Forsen", class = "warrior", items = { { itemId = 0 }, { itemId = 19019, bonus = -5 }, { itemId = 1.5 } } },
        "not an entry",
      },
      hard = { { itemId = "x" }, { itemId = 18423, note = "|cffff0000red|r note" } },
    })
    assert.equals(1, #list.entries)
    assert.equals("Rowzy Forsen", list.entries[1].name)
    assert.is_nil(list.entries[1].class) -- not a class token
    assert.same({ { itemId = 19019, bonus = 0 } }, list.entries[1].items)
    assert.equals(1, #list.hard)
    -- a "|" would start a chat escape in the drop announce
    assert.equals("cffff0000redr note", list.hard[1].note)
  end)

  it("refuses a list without a usable code", function()
    assert.is_nil((ns.reservesFormat.ParseList({ entries = {} })))
    assert.is_nil((ns.reservesFormat.ParseList({ code = "has space" })))
  end)
end)

describe("WUL paste string", function()
  local ns
  before_each(function() ns = newAddon() end)

  it("reads the string node's zlib wrote for the fixture", function()
    local list = assert(ns.reservesFormat.DecodeListString(WowStub.readFile("spec/fixtures/reserves-list.wul1.txt")))
    assert.same(fixtureList(ns), list)
  end)

  it("round trips a list through encode and decode", function()
    local list = fixtureList(ns)
    local str = ns.reservesFormat.EncodeListString(list)
    assert.equals("WUL1:", str:sub(1, 5))
    assert.same(list, (ns.reservesFormat.DecodeListString(str)))
  end)

  it("reads a string that got wrapped over lines when copied", function()
    local str = WowStub.readFile("spec/fixtures/reserves-list.wul1.txt")
    local wrapped = "  " .. str:sub(1, 40) .. "\n" .. str:sub(41, 90) .. "\r\n" .. str:sub(91) .. "  "
    assert.same(fixtureList(ns), (ns.reservesFormat.DecodeListString(wrapped)))
  end)

  it("reads a group's list with its label, faction and hidden rule", function()
    local list = assert(ns.reservesFormat.DecodeListString(WowStub.readFile("spec/fixtures/reserves-list-group.wul1.txt")))
    assert.equals("Thursday Setup 1", list.runLabel)
    assert.equals("HORDE", list.faction)
    assert.is_true(list.hidden)
    assert.same(list, (ns.reservesFormat.ParseList(assert(ns.json.Decode(WowStub.readFile("spec/fixtures/reserves-list-group.json"))))))
  end)

  it("keeps the label, faction and hidden rule through a raid share and a paste", function()
    local list = assert(ns.reservesFormat.DecodeListString(WowStub.readFile("spec/fixtures/reserves-list-group.wul1.txt")))
    assert.same(list, (ns.reservesFormat.ParseList(ns.reservesFormat.ToWire(list))))
    assert.same(list, (ns.reservesFormat.DecodeListString(ns.reservesFormat.EncodeListString(list))))
  end)

  it("reads a faction it doesn't know, and a hidden that isn't true, as absent", function()
    local list = assert(ns.reservesFormat.ParseList({ code = "ABC123", faction = "horde", hidden = "yes", runLabel = "  " }))
    assert.is_nil(list.faction)
    assert.is_nil(list.hidden)
    assert.is_nil(list.runLabel)
    assert.is_nil(ns.reservesFormat.ParseList({ code = "ABC123", faction = "NEUTRAL", hidden = false }).faction)
  end)

  it("reads a list without them as before", function()
    local list = fixtureList(ns)
    assert.is_nil(list.runLabel)
    assert.is_nil(list.faction)
    assert.is_nil(list.hidden)
    assert.same({ "code", "entries", "hard", "locksAt", "nightId", "perCharacter", "raidSlug", "startsAt" }, (function()
      local keys = {}
      for key in pairs(ns.reservesFormat.ToWire(list)) do table.insert(keys, key) end
      table.sort(keys)
      return keys
    end)())
  end)

  it("refuses a newer version whole and says to update", function()
    local body = ns.reservesFormat.EncodeListString(fixtureList(ns)):sub(6)
    local list, err = ns.reservesFormat.DecodeListString("WUL2:" .. body)
    assert.is_nil(list)
    assert.matches("Update the WowUtils addon", err, 1, true)
  end)

  it("refuses results strings and damaged lists with their own message", function()
    local list, err = ns.reservesFormat.DecodeListString("WUR1:abc")
    assert.is_nil(list)
    assert.equals("That isn't a WowUtils reserve list.", err)
    list, err = ns.reservesFormat.DecodeListString("WUL1:bm90IHpsaWI=")
    assert.is_nil(list)
    assert.equals("That reserve list string is damaged.", err)
  end)
end)

describe("active list", function()
  local ns, F
  local T = 1765310400
  before_each(function()
    ns = newAddon()
    F = ns.reservesFormat
  end)

  local function lists(...)
    local t = {}
    for _, spec in ipairs({ ... }) do
      t[spec[1]] = { code = spec[1], startsAt = spec[2], entries = {}, hard = {} }
    end
    return t
  end

  it("picks the list whose night covers now", function()
    local l = lists({ "A", T }, { "OLD", T - 3 * DAY })
    assert.equals("A", F.SelectDefaultCode(l, T + HOUR))
    assert.equals("A", F.SelectDefaultCode(l, T - HOUR)) -- lead time before the start
    assert.equals("A", F.SelectDefaultCode(l, T + 8 * HOUR)) -- 6 hours plus 2 of grace
  end)

  it("picks nothing outside every night window", function()
    local l = lists({ "A", T }, { "NOTIME" })
    assert.is_nil(F.SelectDefaultCode(l, T - 3 * HOUR))
    assert.is_nil(F.SelectDefaultCode(l, T + 9 * HOUR))
  end)

  it("hands back to back nights over at the second start", function()
    local l = lists({ "A", T }, { "B", T + 4 * HOUR })
    assert.equals("A", F.SelectDefaultCode(l, T + 3 * HOUR)) -- B is only in its lead time
    assert.equals("B", F.SelectDefaultCode(l, T + 4 * HOUR + 60))
  end)

  local function groupLists(startsAt)
    local function entries(...)
      local out = {}
      for _, name in ipairs({ ... }) do table.insert(out, { name = name, items = { { itemId = 17078, bonus = 0 } } }) end
      return out
    end
    return {
      A = { code = "A", startsAt = startsAt, entries = entries("Tamsin Vale", "Ada Quill"), hard = {} },
      B = { code = "B", startsAt = startsAt, entries = entries("Rowzy Forsen", "Bo Brand", "Cid Moor"), hard = {} },
    }
  end

  it("gives a tie in start to the list with the most reservers in the raid", function()
    local roster = { "Me Self", "Rowzy Forsen", "Bo Brand", "Tamsin Vale" }
    assert.equals("B", F.SelectDefaultCode(groupLists(T), T + HOUR, roster))
    assert.equals("B", F.SelectDefaultCode(groupLists(T + HOUR), T, roster)) -- in the lead time too
  end)

  it("leaves a tie to the code when the raid holds as many of each, or there is no roster", function()
    assert.equals("A", F.SelectDefaultCode(groupLists(T), T + HOUR, { "Tamsin Vale", "Rowzy Forsen" }))
    assert.equals("A", F.SelectDefaultCode(groupLists(T), T + HOUR, { "Me Self" }))
    assert.equals("A", F.SelectDefaultCode(groupLists(T), T + HOUR, nil))
  end)

  it("still hands over to a later start, whoever is in the raid", function()
    local l = groupLists(T)
    l.LATER = { code = "LATER", startsAt = T + 2 * HOUR, entries = {}, hard = {} }
    assert.equals("LATER", F.SelectDefaultCode(l, T + 3 * HOUR, { "Rowzy Forsen", "Bo Brand" }))
  end)

  it("follows a fresh pick or broadcast over the default, even before the list arrives", function()
    local l = lists({ "A", T })
    assert.equals("SHARED", F.ResolveActiveCode({ code = "SHARED", at = T, by = "Rowzy Forsen" }, l, T + HOUR))
    assert.equals("A", F.ResolveActiveCode({ code = "SHARED", at = T - 13 * HOUR, by = "Rowzy Forsen" }, l, T + HOUR))
    assert.equals("A", F.ResolveActiveCode(nil, l, T + HOUR))
  end)
end)

describe("list faction", function()
  local ns
  before_each(function() ns = newAddon() end)

  it("names the list's faction when it isn't the player's", function()
    assert.equals("Horde", ns.reservesFormat.OtherFaction({ code = "A", faction = "HORDE" }, "Alliance"))
    assert.equals("Alliance", ns.reservesFormat.OtherFaction({ code = "A", faction = "ALLIANCE" }, "Horde"))
  end)

  it("says nothing for the player's own faction or a list without one", function()
    assert.is_nil(ns.reservesFormat.OtherFaction({ code = "A", faction = "HORDE" }, "Horde"))
    assert.is_nil(ns.reservesFormat.OtherFaction({ code = "A" }, "Alliance"))
    assert.is_nil(ns.reservesFormat.OtherFaction({ code = "A", faction = "HORDE" }, nil))
  end)
end)

describe("list picker", function()
  local ns
  before_each(function() ns = newAddon() end)

  it("leads a group's list with its label and keeps the code at the end", function()
    local list = { code = "R4N2GB", raidSlug = "onyxias-lair", runLabel = "Thursday Setup 1", startsAt = 1765310400, entries = {}, hard = {} }
    assert.equals("Thursday Setup 1 · " .. date("%a %d %b %H:%M", 1765310400) .. " · R4N2GB", ns.reservesFormat.ListTitle(list))
  end)

  it("cuts a long label so the date and code still fit", function()
    local list = { code = "R4N2GB", runLabel = "Thursday Progression Setup 1 Run 2", entries = {}, hard = {} }
    assert.equals("Thursday Progres · R4N2GB", ns.reservesFormat.ListTitle(list))
    list.runLabel = "Donnerstag GrupÜber" -- "Ü" is two bytes, the 16th and 17th
    assert.equals("Donnerstag Grup · R4N2GB", ns.reservesFormat.ListTitle(list))
    list.runLabel = "Thursday Setup 12" -- the cut lands right after a space
    assert.equals("Thursday Setup 1 · R4N2GB", ns.reservesFormat.ListTitle(list))
    list.runLabel = "Thursday Setup  B" -- the cut lands on a space
    assert.equals("Thursday Setup · R4N2GB", ns.reservesFormat.ListTitle(list))
  end)

  it("shows a whole night's list as before, with and without a start", function()
    assert.equals("K7Q2MX  onyxias-lair  " .. date("%a %d %b %H:%M", 1765310400),
      ns.reservesFormat.ListTitle({ code = "K7Q2MX", raidSlug = "onyxias-lair", startsAt = 1765310400 }))
    assert.equals("K7Q2MX  onyxias-lair", ns.reservesFormat.ListTitle({ code = "K7Q2MX", raidSlug = "onyxias-lair" }))
  end)
end)

describe("!sr reply", function()
  local ns, list
  before_each(function()
    ns = newAddon()
    list = fixtureList(ns)
  end)

  it("lists the raider's reserves with their bonus, whatever form the whisper name takes", function()
    assert.same({ "Your reserves on K7Q2MX: [Sapphiron Drape] +20" }, ns.reservesFormat.BuildSrReply(list, "Tamsin-Vale", itemText))
    assert.same({ "Your reserves on K7Q2MX: [Sapphiron Drape] +20" }, ns.reservesFormat.BuildSrReply(list, "Tamsin Vale", itemText))
  end)

  it("names a hard reserve held for the raider", function()
    assert.same({ "Your reserves on K7Q2MX: [item 18423] (hard reserve)" }, ns.reservesFormat.BuildSrReply(list, "Rowzy Forsen", itemText))
  end)

  it("says so when there is nothing to report", function()
    assert.same({ "You have no reserves on K7Q2MX." }, ns.reservesFormat.BuildSrReply(list, "Nobody Here", itemText))
    assert.same({ "No reserve list is active right now." }, ns.reservesFormat.BuildSrReply(nil, "Tamsin Vale", itemText))
  end)

  it("splits a long answer into lines the server accepts", function()
    local items = {}
    for i = 1, 12 do
      items[i] = { itemId = 20000 + i, bonus = 10 }
    end
    list.entries[1].items = items
    local longText = function(itemId) return "|cffa335ee|Hitem:" .. itemId .. "::::::::60:::::|h[A Rather Long Epic Item Name]|h|r" end
    local lines = ns.reservesFormat.BuildSrReply(list, "Tamsin Vale", longText)
    assert.is_true(#lines > 1)
    local count = 0
    for _, line in ipairs(lines) do
      assert.is_true(#line <= 255)
      for _ in line:gmatch("|Hitem:") do count = count + 1 end
    end
    assert.equals(12, count)
  end)
end)

describe("drop announce", function()
  it("names reservers once per item and shows a hard reserve's note", function()
    local ns = newAddon()
    local list = fixtureList(ns)
    local lines = ns.reservesFormat.BuildAnnounceLines(list, {
      { itemId = 17078, itemLink = "[Sapphiron Drape]" },
      { itemId = 17078, itemLink = "[Sapphiron Drape]" },
      { itemId = 18423, itemLink = "[Head of Onyxia]" },
      { itemId = 1, itemLink = "[Nobody wants this]" },
    })
    assert.same({
      "[Sapphiron Drape] SR: Tamsin Vale +20",
      "[Head of Onyxia] hard reserve for Rowzy Forsen: Raid leader for the buff",
    }, lines)
  end)

  local function nightList(ns, runLabel)
    return assert(ns.reservesFormat.ParseList({
      code = "R4N2GB",
      runLabel = runLabel,
      entries = {
        { name = "Tamsin Vale", items = { { itemId = 17078, bonus = 20 } } },
        { name = "Rowzy", items = { { itemId = 17078 } } },
        { name = "Ada Quill", items = { { itemId = 17078, bonus = 10 } } },
        { name = "Bo Brand", items = { { itemId = 17078 } } },
      },
      hard = { { itemId = 17078, ["for"] = "Ada Quill" } },
    }))
  end
  local drape = { { itemId = 17078, itemLink = "[Sapphiron Drape]" } }

  it("names the reservers in the raid and counts the rest", function()
    local ns = newAddon()
    local lines = ns.reservesFormat.BuildAnnounceLines(nightList(ns), drape, { "Me Self", "Tamsin Vale", "Rowzy Forsen" })
    assert.same({
      "[Sapphiron Drape] hard reserve for Ada Quill",
      "[Sapphiron Drape] SR: Tamsin Vale +20, Rowzy (+2 not in raid)",
    }, lines)
  end)

  it("says nobody here holds a reserve and the item goes to main spec rolls", function()
    local ns = newAddon()
    local list = nightList(ns)
    list.hard = {}
    local lines = ns.reservesFormat.BuildAnnounceLines(list, drape, { "Me Self", "Cid Moor" })
    assert.same({ "[Sapphiron Drape] SR: none here (4 not in raid), roll MS" }, lines)
  end)

  it("doesn't call main spec rolls on an item a hard reserve holds", function()
    local ns = newAddon()
    local lines = ns.reservesFormat.BuildAnnounceLines(nightList(ns), drape, { "Me Self", "Cid Moor" })
    assert.same({
      "[Sapphiron Drape] hard reserve for Ada Quill",
      "[Sapphiron Drape] SR: none here (4 not in raid)",
    }, lines)
  end)

  it("counts a first name on the list as here only when one raid member has it", function()
    local ns = newAddon()
    local lines = ns.reservesFormat.BuildAnnounceLines(nightList(ns), drape, { "Rowzy Forsen", "Rowzy Dale" })
    assert.equals("[Sapphiron Drape] SR: none here (4 not in raid)", lines[2])
  end)

  it("names every reserver without a roster", function()
    local ns = newAddon()
    local lines = ns.reservesFormat.BuildAnnounceLines(nightList(ns), drape, nil)
    assert.equals("[Sapphiron Drape] SR: Tamsin Vale +20, Ada Quill +10, Bo Brand, Rowzy", lines[2])
  end)

  it("names the group in the line and keeps it within one message under a long label", function()
    local ns = newAddon()
    local link = "|cffa335ee|Hitem:17078::::::::60:::::|h[A Rather Long Epic Item Name Indeed]|h|r"
    local list = nightList(ns, "Thursday Progression Setup 1 Run 2")
    local lines = ns.reservesFormat.BuildAnnounceLines(list, { { itemId = 17078, itemLink = link } }, { "Tamsin Vale", "Ada Quill" })
    assert.equals(link .. " SR (Thursday Progression Set): Tamsin Vale +20, Ada Quill +10 (+2 not in raid)", lines[2])
    for _, line in ipairs(lines) do assert.is_true(#line <= 255) end
  end)
end)

describe("award store prune", function()
  it("drops awards past 30 days and keeps the rest", function()
    local ns = newAddon()
    local now = 1765313000
    local awards = {
      old = { id = "old", at = now - 31 * DAY, itemId = 1 },
      recent = { id = "recent", at = now - 29 * DAY, itemId = 2 },
      today = { id = "today", at = now, itemId = 3 },
      broken = { id = "broken", itemId = 4 },
    }
    assert.equals(2, ns.reservesFormat.PruneAwards(awards, now))
    assert.is_nil(awards.old)
    assert.is_nil(awards.broken)
    assert.is_table(awards.recent)
    assert.is_table(awards.today)
  end)
end)

describe("json and size limits", function()
  it("turns half a surrogate pair into the replacement character", function()
    local ns = newAddon()
    local decode = ns.json.Decode
    assert.equals("a\239\191\189b", decode('"a\\ud83db"'))
    assert.equals("\239\191\189", decode('"\\udc00"'))
    assert.equals("\240\159\152\128", decode('"\\ud83d\\ude00"'))
  end)

  it("keeps at most the raid sized number of entries", function()
    local ns = newAddon()
    local entries = {}
    for i = 1, 500 do entries[i] = { name = "Raider" .. i, items = { { itemId = i } } } end
    local list, _, cut = ns.reservesFormat.ParseList({ code = "BIG", entries = entries })
    assert.equals(ns.reservesFormat.maxEntries, #list.entries)
    assert.matches("420 entries", cut, 1, true)
  end)

  it("keeps at most the item and hard reserve limits", function()
    local ns = newAddon()
    local F = ns.reservesFormat
    local items, hard = {}, {}
    for i = 1, 15 do items[i] = { itemId = i } end
    for i = 1, 120 do hard[i] = { itemId = i } end
    local list, _, cut = F.ParseList({ code = "BIG", entries = { { name = "Tamsin Vale", items = items } }, hard = hard })
    assert.equals(F.maxItemsPerEntry, #list.entries[1].items)
    assert.equals(F.maxHard, #list.hard)
    assert.equals("list 'BIG' cut at the size limits: 0 entries, 5 items, 20 hard reserves dropped", cut)
  end)
end)
