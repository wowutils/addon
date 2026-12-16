-- wowutils_data envelope v5, one above what the bridge writes today: the reserves block still reads
return {
  schemaVersion = 5,
  rev = 12,
  writtenAt = 1765300000,
  groups = {
    {
      schemaVersion = 5,
      groupId = "group-1",
      characters = {},
      syncList = {
        listId = "list-1",
        listVersion = 1765290000,
        characters = {
          { id = 1, name = "Tamsin", surname = "Vale", region = "eu" },
        },
      },
      reserves = {
        lists = {
          {
            code = "K7Q2MX",           -- the list's public code
            raidSlug = "onyxias-lair",
            nightId = "6b1377...",      -- optional
            startsAt = 1765310400,      -- optional
            locksAt = 1765310400,       -- optional
            perCharacter = 1,
            entries = {
              { name = "Tamsin Vale", class = "WARRIOR", items = { { itemId = 17078, bonus = 20 } } },
            },
            hard = { { itemId = 18423, ["for"] = "Rowzy Forsen", note = "Raid leader for the buff" } },
          },
        },
      },
    },
    {
      schemaVersion = 5,
      groupId = "group-2",
      characters = {},
    },
  },
}
