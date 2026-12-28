local ADDON_NAME, ns = ...
local Storage = ns.Storage or {}; ns.Storage = Storage

local ScanBank = {}
Storage.ScanBank = ScanBank

function ScanBank.GetBagRange(bankType)
    local prefix = bankType == Enum.BankType.Account and "AccountBankTab_" or "CharacterBankTab_"
    local first = Enum.BagIndex[prefix .. "1"]
    local last = first
    for name, bagID in pairs(Enum.BagIndex) do
        if name:match("^" .. prefix .. "%d+$") then
            last = math.max(last, bagID)
        end
    end
    return first, last
end

local CHAR_FIRST, CHAR_LAST = ScanBank.GetBagRange(Enum.BankType.Character)
local WB_FIRST, WB_LAST = ScanBank.GetBagRange(Enum.BankType.Account)

local dirtyChar, dirtyWarband = {}, {}
local hasDirty = false
local charMeta, warbandMeta = {}, {}
local warbandUnlocked = false

function ScanBank.IsCharTab(bagID)
    return bagID >= CHAR_FIRST and bagID <= CHAR_LAST
end

function ScanBank.IsWarbandTab(bagID)
    return bagID >= WB_FIRST and bagID <= WB_LAST
end

function ScanBank.RefreshTabMetadata()
    local charTabs = C_Bank.FetchPurchasedBankTabData(Enum.BankType.Character)
    if charTabs and #charTabs > 0 then
        charMeta = {}
        for i = 1, #charTabs do local t = charTabs[i]; charMeta[t.ID] = t end
    end
    warbandUnlocked = C_Bank.FetchBankLockedReason(Enum.BankType.Account) == nil
    if warbandUnlocked then
        local wbTabs = C_Bank.FetchPurchasedBankTabData(Enum.BankType.Account)
        if wbTabs and #wbTabs > 0 then
            warbandMeta = {}
            for i = 1, #wbTabs do local t = wbTabs[i]; warbandMeta[t.ID] = t end
        end
        local warband = Storage.Store.GetWarband()
        if warband then
            warband.money = C_Bank.FetchDepositedMoney(Enum.BankType.Account)
        end
    end
end

function ScanBank.MarkDirty(bagID)
    if ScanBank.IsCharTab(bagID) then
        dirtyChar[bagID] = true
        hasDirty = true
    elseif ScanBank.IsWarbandTab(bagID) and warbandUnlocked then
        dirtyWarband[bagID] = true
        hasDirty = true
    end
end

function ScanBank.MarkAllDirty()
    for id in pairs(charMeta) do dirtyChar[id] = true; hasDirty = true end
    if warbandUnlocked then
        for id in pairs(warbandMeta) do dirtyWarband[id] = true; hasDirty = true end
    end
end

function ScanBank.IsDirty()
    return hasDirty
end

local function ReadTab(bagID, meta)
    local tab = Storage.ScanCommon.ReadContainer(bagID, Storage.ScanCommon.MakePendingHandler(bagID, ScanBank.MarkDirty))
    if meta then
        tab.name = meta.name
        tab.icon = meta.icon
        tab.depositFlags = meta.depositFlags
    end
    return tab
end

function ScanBank.UsesPlayerBags()
    if C_Bank.ShouldUsePlayerBagsInBank then return C_Bank.ShouldUsePlayerBagsInBank() end
    return ns.Client and ns.Client.isForever
end

function ScanBank.FirstBagSlot(bankType)
    if bankType == Enum.BankType.Account and ns.Client and ns.Client.isForever
        and not C_Bank.ShouldUsePlayerBagsInBank then return 1 end
    return 2
end

local function IsEmptyBankBag(bagID, bankType)
    if not (ScanBank.UsesPlayerBags() and C_Bank.CanUseBank(bankType)) then return false end
    local account = bankType == Enum.BankType.Account
    local slot = bagID - (account and WB_FIRST or CHAR_FIRST) + 1
    local container = account and Enum.BagIndex.Accountbanktab or Enum.BagIndex.Characterbanktab
    return slot >= ScanBank.FirstBagSlot(bankType) and C_Container.GetContainerNumSlots(container) >= slot
        and C_Container.GetContainerItemInfo(container, slot) == nil
end

function ScanBank.Drain()
    if not hasDirty then return false end
    local rec = Storage.Store.GetCurrentCharacter()
    local warband = Storage.Store.GetWarband()
    if not rec or not warband then return false end
    local charScan, wbScan = dirtyChar, dirtyWarband
    dirtyChar, dirtyWarband = {}, {}
    hasDirty = false
    local changedChar, changedWb = {}, {}
    for bagID in pairs(charScan) do
        local tab = ReadTab(bagID, charMeta[bagID])
        local old = rec.bankTabs[bagID]
        if tab.size == 0 and old and old.size > 0
            and not IsEmptyBankBag(bagID, Enum.BankType.Character) then
        else
            rec.bankTabs[bagID] = tab
            changedChar[#changedChar + 1] = bagID
        end
    end
    for bagID in pairs(wbScan) do
        local tab = ReadTab(bagID, warbandMeta[bagID])
        local old = warband.tabs[bagID]
        if tab.size == 0 and old and old.size > 0
            and not IsEmptyBankBag(bagID, Enum.BankType.Account) then
        else
            warband.tabs[bagID] = tab
            changedWb[#changedWb + 1] = bagID
        end
    end
    if #changedChar > 0 then
        Storage.Bus.Publish("BankChanged", Storage.Store.GetCurrentCharacterKey(), changedChar)
    end
    if #changedWb > 0 then
        Storage.Bus.Publish("WarbandChanged", changedWb)
    end
    return (#changedChar + #changedWb) > 0
end
