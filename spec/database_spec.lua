-- database.lua's soft reserve part, loaded on a fresh install the way the client runs it: Forever
-- back-fills the soft reserve stores and prunes presence with the awards, retail never creates them.

local NOW = 1765313000
local DAY = 24 * 60 * 60

local function loadDatabase(retail, existing)
  WowStub.reset({ now = NOW })
  if retail then _G.WOW_PROJECT_ID = _G.WOW_PROJECT_MAINLINE end
  local ns = WowStub.load({}, { "enums.lua", "helpers.lua", "json.lua", "reservesFormat.lua" })
  ns.print = function() end
  ns.Debug = { print = function() end }
  ns.config = { currentDBVersion = 1, configVersion = 1, droptimizerKeepTime = 14 * DAY }
  ns.me = { guid = "Player-6000-0A1B2C3D", name = "Me Self", droptimizerKey = "me-self", regionId = 3 }
  _G.C_DateAndTime = { GetWeeklyResetStartTime = function() return NOW - DAY end }
  _G.C_MythicPlus = { RequestMapInfo = function() end, GetCurrentSeason = function() return 1 end }
  _G.UnitClass = function() return "Warrior", "WARRIOR" end
  _G.WowUtilsDB = existing
  WowStub.load(ns, { "database.lua" })
  return ns
end

describe("soft reserve stores in the saved variables", function()
  it("are back-filled on Forever, presence included", function()
    loadDatabase(false)
    local localData = WowUtilsDB.localData
    assert.same({}, localData.presence)
    assert.same({}, localData.awards)
    assert.same({ lists = {} }, localData.reserves)
  end)

  it("never exist on retail", function()
    loadDatabase(true)
    local localData = WowUtilsDB.localData
    assert.is_nil(localData.presence)
    assert.is_nil(localData.awards)
    assert.is_nil(localData.reserves)
  end)

  it("drop presence older than 30 days on load, with the awards", function()
    loadDatabase(false)
    local db = WowUtilsDB
    db.localData.presence = {
      OLD = { members = { "Tamsin Vale" }, first = NOW - 40 * DAY, last = NOW - 31 * DAY },
      NEW = { members = { "Tamsin Vale" }, first = NOW - DAY, last = NOW - DAY },
    }
    loadDatabase(false, db)
    assert.is_nil(WowUtilsDB.localData.presence.OLD)
    assert.is_table(WowUtilsDB.localData.presence.NEW)
  end)
end)
