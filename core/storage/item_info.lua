local ADDON_NAME, ns = ...
local Storage = ns.Storage or {}; ns.Storage = Storage

local ItemInfo = {}
Storage.ItemInfo = ItemInfo

local derived = {}
local extended = {} -- [itemID][link or itemID] = record
local pendingLoads = {}

function ItemInfo.GetDerived(itemID)
    if not itemID then return nil end
    local hit = derived[itemID]
    if hit then return hit end
    local _, _, _, equipLoc, icon, classID, subClassID = C_Item.GetItemInfoInstant(itemID)
    if not classID then return nil end
    local isEquippable = C_Item.IsEquippableItem(itemID) and true or false
    local rec = { classID = classID, subClassID = subClassID, equipLoc = equipLoc,
        icon = icon, isEquippable = isEquippable }
    derived[itemID] = rec
    return rec
end

function ItemInfo.RequestLoad(itemID, callback)
    if not itemID then return end
    local list = pendingLoads[itemID]
    if list then
        list[#list + 1] = callback
        return
    end
    pendingLoads[itemID] = { callback }
    C_Item.RequestLoadItemDataByID(itemID)
end

-- Drops what the client said about an item, so the next question gets a new record. Without an item, about all of them.
function ItemInfo.Invalidate(itemID)
    if itemID == nil then
        extended = {}
    elseif extended[itemID] then
        extended[itemID] = nil
    else
        return
    end
    if Storage.Bus then Storage.Bus.Publish("ItemInfoUpdated", itemID) end
end

-- The client has loaded the item: hands out who was waiting for that.
function ItemInfo.TakePending(itemID)
    if itemID ~= nil then ItemInfo.Invalidate(itemID) end
    local list = pendingLoads[itemID]
    if not list then return nil end
    pendingLoads[itemID] = nil
    return list
end

local activeCbFn, activeCbItemID, activeCbSuccess
local function NoOpErrHandler() end
local function RunSingleItemCallback()
    activeCbFn(activeCbItemID, activeCbSuccess)
end

function ItemInfo.InvokeSingleCallback(cb, itemID, success)
    if type(cb) ~= "function" then return end
    local prevFn, prevID, prevSuccess = activeCbFn, activeCbItemID, activeCbSuccess
    activeCbFn, activeCbItemID, activeCbSuccess = cb, itemID, success
    local errHandler = (geterrorhandler and geterrorhandler()) or NoOpErrHandler
    xpcall(RunSingleItemCallback, errHandler)
    activeCbFn, activeCbItemID, activeCbSuccess = prevFn, prevID, prevSuccess
end

function ItemInfo.InvokeCallbacks(list, itemID, success)
    if not list then return end
    for i = 1, #list do
        ItemInfo.InvokeSingleCallback(list[i], itemID, success)
    end
end

function ItemInfo.OnItemDataLoadResult(itemID, success)
    ItemInfo.InvokeCallbacks(ItemInfo.TakePending(itemID), itemID, success)
end

-- The client can know an item before it knows the level of this copy of it. Until then the record has the base level, and
-- every question asks for the level again. What a record says never changes: a level that differs makes a new record of it,
-- without another question, because the client may have forgotten the item or the level by then.
function ItemInfo.GetExtended(itemID, link)
    if not itemID then return nil end
    local key, records = link or itemID, extended[itemID]
    local hit = records and records[key]
    if hit then
        local level = hit.levelLink and C_Item.GetDetailedItemLevelInfo(hit.levelLink)
        if not level then return hit end
        if level == hit.ilvl then
            hit.levelLink = nil
            return hit
        end
        local leveled = { name = hit.name, ilvl = level, expacID = hit.expacID, maxStack = hit.maxStack,
            bindType = hit.bindType, isReagent = hit.isReagent }
        records[key] = leveled
        return leveled
    end
    local name, infoLink, _, baseIlvl, _, _, _, maxStack, _, _, _, _, _, bindType, expacID, _, isCraftingReagent = C_Item.GetItemInfo(itemID)
    if not name then return nil end
    local level = C_Item.GetDetailedItemLevelInfo(link or infoLink)
    local rec = { name = name, ilvl = level or baseIlvl, expacID = expacID, maxStack = maxStack,
        bindType = bindType, isReagent = isCraftingReagent and true or false,
        levelLink = not level and (link or infoLink) or nil }
    if not records then
        records = {}
        extended[itemID] = records
    end
    records[key] = rec
    return rec
end
