---@class wowutilsPrivate
---@field reserves wowutils_reserves?

---@type string, wowutilsPrivate
local addon_name, ns = ...

if not ns.reserves then return end

local sformat, tinsert, tconcat = string.format, table.insert, table.concat
local GetServerTime = GetServerTime

---@class wowutils_reservesTrade
ns.reserves.trade = {}
local private = {}

local bags = { Enum.BagIndex.Backpack, Enum.BagIndex.Bag_1, Enum.BagIndex.Bag_2, Enum.BagIndex.Bag_3, Enum.BagIndex.Bag_4 }
local recentTradeSeconds = 30 -- the bags settle well inside this after a trade closes
---@type wowutils_owedItem[]
local owed = {}
local owedKey = ""
local warned = {} -- guid -> true, one warning per copy
local seenAt = {} -- guid -> server time this session first saw it in our bags
local recentTrades = {} -- {name, at} for trades that closed in the last few seconds
local ticker
local tradeTimePattern
local partner -- who the open trade is with
-- what is still to go in the open trade window, one item per slot the client confirms
---@type {items:wowutils_owedItem[], placed:string[], slot:number, pending:wowutils_owedItem?}?
local placing

function ns.reserves.trade.GetOwed() return owed end

function private.handOver()
  return WowUtilsDB.localData.reserves.handOver
end

function private.refresh()
  if ns.gui and ns.gui.OnReservesChanged then ns.gui:OnReservesChanged() end
end

function private.readTradeTime(bag, slot)
  local data = C_TooltipInfo.GetBagItem(bag, slot)
  if not (data and data.lines) then return nil end
  tradeTimePattern = tradeTimePattern or ns.reservesFormat.TradeTimePattern(BIND_TRADE_TIME_REMAINING)
  for _, line in ipairs(data.lines) do
    local text = line.leftText
    if text and not issecretvalue(text) then
      local time = text:match(tradeTimePattern)
      if time then return time end
    end
  end
  return nil
end

function private.guidAt(bag, slot)
  return C_Item.GetItemGUID(ItemLocation:CreateFromBagAndSlot(bag, slot))
end

-- every copy in our bags, only the items a hand over waits for get their tooltip read
---@return wowutils_bagItem[]
function private.bagItems(wanted)
  local items, now = {}, GetServerTime()
  for _, bag in ipairs(bags) do
    for slot = 1, C_Container.GetContainerNumSlots(bag) do
      local info = C_Container.GetContainerItemInfo(bag, slot)
      local guid = info and info.itemID and private.guidAt(bag, slot)
      if guid then
        seenAt[guid] = seenAt[guid] or now
        tinsert(items, {
          guid = guid, itemId = info.itemID, bag = bag, slot = slot, seenAt = seenAt[guid],
          timeText = wanted and wanted[info.itemID] and private.readTradeTime(bag, slot) or nil,
        })
      end
    end
  end
  return items
end

-- an award no master loot give carried and nobody was told to give by hand, the host trades it
function ns.reserves.trade.AddHandOver(award)
  private.handOver()[award.id] = ns.reservesFormat.NewHandOver(award, private.bagItems())
  ns.reserves.trade.Scan()
end

function private.tradedWith()
  local names, now = {}, GetTime()
  for i = #recentTrades, 1, -1 do
    if now - recentTrades[i].at > recentTradeSeconds then
      table.remove(recentTrades, i)
    else
      tinsert(names, recentTrades[i].name)
    end
  end
  return names
end

function ns.reserves.trade.Scan()
  local handOver, awards, now = private.handOver(), WowUtilsDB.localData.awards, GetServerTime()
  local wanted, any = {}, false
  for _, award in pairs(ns.reservesFormat.OpenHandOvers(handOver, awards, ns.me.name, now)) do
    wanted[award.itemId] = true
    any = true
  end
  if not any then
    -- still learn when copies arrive, a later award must know which ones were already ours
    private.bagItems()
    private.setOwed({})
    return
  end
  local list, handed, expired = ns.reservesFormat.OwedItems(handOver, awards, private.bagItems(wanted), ns.me.name, now, private.tradedWith())
  for _, id in ipairs(handed) do
    handOver[id].handed = now
    ns.reserves.Log("award %s was traded to its winner", id)
  end
  for _, id in ipairs(expired) do
    handOver[id].expired = now
    ns.reserves.Log("award %s can't be traded anymore", id)
  end
  private.setOwed(list)
end

function private.setOwed(list)
  local parts = {}
  for _, item in ipairs(list) do tinsert(parts, sformat("%s:%s:%s", item.awardId, item.guid, item.timeText)) end
  local key = tconcat(parts, ",")
  owed = list
  for _, item in ipairs(owed) do
    if item.secondsLeft and item.secondsLeft <= ns.config.tradeWarnBefore and not warned[item.guid] then
      warned[item.guid] = true
      ns.notifications.AddMessage(sformat("Trade %s to %s soon, %s left.", item.itemLink, item.winner, item.timeText))
    end
  end
  -- the times left only change on the clock, so they are read again while something is owed
  if #owed > 0 and not ticker then
    ticker = C_Timer.NewTicker(ns.config.tradeTickSeconds, ns.reserves.trade.Scan)
  elseif #owed == 0 and ticker then
    ticker:Cancel()
    ticker = nil
  end
  if key ~= owedKey then
    owedKey = key
    private.refresh()
  end
end

function ns.reserves.trade.BAG_UPDATE_DELAYED()
  ns.reserves.trade.Scan()
end

-- never accepts the trade, the host checks it and presses Trade
function ns.reserves.trade.TRADE_SHOW()
  placing = nil
  partner = ns.helpers.Forever_GetFullName("NPC")
  ns.reserves.trade.Scan()
  if not WowUtilsDB.options.reserves.autoTrade then return end
  if not partner then
    ns.reserves.LogOnce("trade:noPartner", "a trade opened, the partner's name couldn't be read")
    return
  end
  local items = ns.reservesFormat.TradeItemsFor(owed, partner)
  if #items == 0 then return end
  ns.reserves.LogOnce("trade:placing", "placing awards in a trade window")
  placing = { items = items, placed = {}, slot = 0 }
  private.placeNext()
end

function private.placeNext()
  local state = placing
  if not state then return end
  -- something the player holds stays theirs to place, a pick up now would swap it into our bags
  if CursorHasItem() then
    ns.reserves.Log("stopped placing awards for '%s', the cursor holds an item", partner)
    private.donePlacing()
    return
  end
  local item = table.remove(state.items, 1)
  repeat
    state.slot = state.slot + 1
  until state.slot > ns.reservesFormat.maxTradeItems or not GetTradePlayerItemLink(state.slot)
  if not item or state.slot > ns.reservesFormat.maxTradeItems then
    private.donePlacing()
    return
  end
  -- the player can move things while the trade is open, so the slot has to still hold that copy
  if private.guidAt(item.bag, item.slot) ~= item.guid then
    ns.reserves.Log("%s moved in the bags, stopped placing", item.itemLink)
    private.donePlacing()
    return
  end
  C_Container.PickupContainerItem(item.bag, item.slot)
  if not CursorHasItem() then
    ns.reserves.Log("couldn't pick up %s from bag %d slot %d", item.itemLink, item.bag, item.slot)
    private.donePlacing()
    return
  end
  state.pending = item
  ClickTradeButton(state.slot)
  if placing ~= state then return end -- the window answered inside the click
  if CursorHasItem() then
    ClearCursor()
    ns.reserves.Log("trade slot %d didn't take %s", state.slot, item.itemLink)
    state.pending = nil
    private.donePlacing()
  end
end

-- a window that closed while placing says nothing, the trade is over either way
function private.donePlacing(closed)
  if placing and #placing.placed > 0 then
    if not closed then
      ns.notifications.AddMessage(sformat("%s ready to trade to %s, check it and press Trade.", tconcat(placing.placed, ", "), partner))
    end
    ns.reserves.Log("placed %d award(s) in the trade with '%s'", #placing.placed, partner)
  end
  if placing and placing.pending then
    ns.reserves.Log("the trade never showed %s in slot %d", placing.pending.itemLink, placing.slot)
  end
  placing = nil
end

-- an item counts once the window shows it, then the next one goes in
function ns.reserves.trade.TRADE_PLAYER_ITEM_CHANGED(slot)
  local state = placing
  if not (state and state.pending and slot == state.slot and GetTradePlayerItemLink(slot)) then return end
  tinsert(state.placed, state.pending.itemLink)
  state.pending = nil
  private.placeNext()
end

function ns.reserves.trade.TRADE_CLOSED()
  private.donePlacing(true)
  if partner then tinsert(recentTrades, { name = partner, at = GetTime() }) end
  partner = nil
end
