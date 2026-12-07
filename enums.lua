
---@class wowutilsPrivate
---@field enums wowutils_enums
---@field IsRetail boolean
---@field IsForever boolean

---@type string, wowutilsPrivate
local addon_name, ns = ...

ns.IsRetail = WOW_PROJECT_ID == WOW_PROJECT_MAINLINE
ns.IsForever = WOW_PROJECT_ID == WOW_PROJECT_CAMELOT

---@class wowutils_enums
ns.enums = {
  ---@enum wowutils_enums_context
  context = {
    currency = "currency",
    item = "item",
    lastLogout = "lastLogout",
    watermarks = "watermarks",
    craftingItems = "craftingItems",
    characterInformation = "characterInformation",
    guildInfo = "guildInfo",
    serverSlugUpdate = "serverSlugUpdate",
    droptimizerData = "droptimizerData",
    updateCheck = "updateCheck",
    fullCharacterSync = "fullCharacterSync",
    fullCharacterSyncRequest = "fullCharacterSyncRequest",
    vaultData = "vaultData",
    weeklyRewards = "weeklyRewards",
    quests = "quests",
    whitelistCharSyncRequest = "whitelistCharSyncRequest",
    fullCharacterSyncFromDB = "fullCharacterSyncFromDB",
    fullSynclistInformation = "fullSynclistInformation",
    generalUpdatedCheck = "generalUpdatedCheck",
    syncListRequest = "syncListRequest",
    bonusCoin = "bonusCoin",
    itemCache = "itemCache",
    craftingOrders = "craftingOrders",
    lockouts = "lockouts",
    dungeonsDone = "dungeonsDone",
    reservesActive = "reservesActive",
    reservesListShare = "reservesListShare",
    reservesListRequest = "reservesListRequest",
    reservesVersionPing = "reservesVersionPing",
    reservesVersionPong = "reservesVersionPong",
    reservesAward = "reservesAward",
    reservesAwardUndo = "reservesAwardUndo",
    rollStart = "rollStart",
    rollChoice = "rollChoice",
  },
  ---@enum wowutils_enums_addonMessageTypes
  addonMessagesTypes = {
    forLoot = "A",
    partialCharacterUpdate = "B",
    fullSync = "C",
    targetedSync = "D",
    updateCheckForDesktopAppUsers = "E",
    droptimizerData = "F",
    fullSyncRequest = "G",
    fullCharacterSyncRequest = "H",
    fullCharacterSync = "I",
    currencyUpdate = "J",
    watermarkUpdate = "K",
    craftingItemUpdate = "L",
    whitelistCharSyncRequest = "M",
    fullSynclistInformation = "N",
    generalUpdatedCheck = "O",
    syncListRequest = "P",
    itemCache = "Q",
    craftingOrders = "R",
    -- soft reserves, the only types sent and accepted on group channels (raid/party), award aside
    reservesActive = "S", -- host -> raid, the active list's code and fingerprint
    reservesListShare = "T", -- host -> raid, one whole list
    reservesListRequest = "U", -- raider -> host, a list the raid follows that we don't hold
    reservesVersionPing = "V", -- who runs an addon with soft reserves
    reservesVersionPong = "W", -- answer to reservesVersionPing: version, protocol, name
    reservesAward = "X", -- host -> guild, one award. the only soft reserve type on GUILD
    rollStart = "Y", -- host -> raid, a roll opened: id, item, seconds
    rollChoice = "Z", -- raider -> raid, the button picked for a roll: id, SR/MS/OS
    -- A-Z are all taken, types go on in lowercase
    reservesAwardUndo = "a", -- host -> guild, an award its loot master took back: id, time
  },
  ---@class wowutils_enums_chatChannels
  chatChannels = {
    guild = "guild",
    group = "group", -- raid, party or instance, whichever we are in
    --instance = "instance_chat",
    --party = "party",
    --raid = "raid",
  },
  ---@enum wowutils_enums_simTypes
  simTypes = {
    unknown = 0,
    raidbotDroptimizer = 1,
    qeLiveDroptimizer = 2,
  },
  ---@enum wowutils_enums_difficultyId
  difficultyId = {
    Unknown = 0,
    RaidMythic = 16,
    RaidHeroic = 15,
    RaidNormal = 14,
    RaidLFR = 17,
    RaidStory = 220,
    RaidTimewalking = 33,
    RaidTimewalkingLFR = 151,
    RaidMythicFlex = 233,
    DungeonMythic = 23,
    DungeonKeystone = 8,
    DungeonNormal = 1,
    DungeonHeroic = 2,
    DungeonTimewalking = 24,
    DungeonFollower = 205,
    Delves = 208,
    PvP = 34,
  },
  ---@enum wowutils_enums_itemTrack
  itemTrack = {
    none = 0,
    adventurer = 2,
    veteran = 3,
    champion = 4,
    hero = 5,
    myth = 6,
  },
  ---@enum wowutils_enums_printColors
  printColors = {
    normal = 1,
    warning = 2,
    error = 3,
  },
  ---@enum wowutils_enums_itemCacheType
  itemCacheType = {
    equipped = "e",
    bank = "bk",
    bags = "bg",
    warbank = "wb",
  },
}