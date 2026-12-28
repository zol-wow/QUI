-- luacheck: globals RequestRaidInfo RequestTimePlayed NUM_CHAT_WINDOWS
local ADDON_NAME, ns = ...
local Storage = ns.Storage or {}; ns.Storage = Storage

local eventFrame = CreateFrame("Frame")
local running = false
local eventsRegistered = false

local drainQueued = false
local inDrainStep = false
local requeuedDuringStep = false
local startupDraining = false
local combatDeferred = false
local postCombatTimerPending = false
local forceSweep = false
local liveBagConsumer = nil

local STARTUP_BUDGET_MS = 1.5
local NORMAL_BUDGET_MS = 2.0
local POST_COMBAT_DELAY = 0.05
local STARTUP_DELAY = 1.0

local SCANNER_NAMES = {
    "ScanBags",
    "ScanBank",
    "ScanGuild",
    "ScanMail",
    "ScanEquipped",
    "ScanCurrencies",
    "ScanAuctions",
    "ScanCharacter",
    "ScanProfessions",
    "RecipeLearning",
    "ScanReputations",
    "ScanWeeklies",
    "ScanLockouts",
}
local NUM_SCANNERS = #SCANNER_NAMES

local IDX = {
    BAGS            = 1,
    BANK            = 2,
    GUILD           = 3,
    MAIL            = 4,
    EQUIPPED        = 5,
    CURRENCIES      = 6,
    AUCTIONS        = 7,
    CHARACTER       = 8,
    PROFESSIONS     = 9,
    RECIPE_LEARNING = 10,
    REPUTATIONS     = 11,
    WEEKLIES        = 12,
    LOCKOUTS        = 13,
}

local BAGS_FLUSH_INDICES = { IDX.BAGS, IDX.CURRENCIES, IDX.RECIPE_LEARNING }
local LOGOUT_FLUSH_INDICES = {
    IDX.BAGS, IDX.EQUIPPED, IDX.CURRENCIES, IDX.CHARACTER,
    IDX.PROFESSIONS, IDX.REPUTATIONS, IDX.WEEKLIES, IDX.LOCKOUTS,
}

local OPTIONAL_SCANNER_KEYS = {
    [IDX.PROFESSIONS] = "professions",
    [IDX.REPUTATIONS] = "reputations",
    [IDX.WEEKLIES]    = "weeklies",
    [IDX.LOCKOUTS]    = "lockouts",
}

local dirtyFlags = {}
for i = 1, NUM_SCANNERS do
    dirtyFlags[i] = false
end
local drainCursor = 1
local stepsRemaining = 0

local deferredItemQueue = {}
local deferredItemHead = 1
local deferredItemTail = 0
local startupDeferred = false

local scopeActive = {
    altsPlayed = false,
    altsWeeklies = false,
    altsLockouts = false,
    bank = false,
    guild = false,
    mail = false,
    auction = false,
}

local optionalScannerActive = {
    alts = false,
    professions = false,
    reputations = false,
    weeklies = false,
    lockouts = false,
}

local EVENT_GROUPS = {
    core = {
        "BAG_UPDATE",
        "BAG_UPDATE_DELAYED",
        "BAG_CONTAINER_UPDATE",
        "BANKFRAME_OPENED",
        "PLAYER_MONEY",
        "PLAYER_GUILD_UPDATE",
        "ACCOUNT_MONEY",
        "ITEM_DATA_LOAD_RESULT",
        "PLAYER_LOGOUT",
        "PLAYER_REGEN_ENABLED",
        "PLAYER_INTERACTION_MANAGER_FRAME_SHOW",
        "PLAYER_INTERACTION_MANAGER_FRAME_HIDE",
        "GUILDBANKFRAME_OPENED",
        "GUILDBANKFRAME_CLOSED",
        "MAIL_SHOW",
        "MAIL_CLOSED",
        "PLAYER_EQUIPMENT_CHANGED",
        "CURRENCY_DISPLAY_UPDATE",
        "AUCTION_HOUSE_SHOW",
        "AUCTION_HOUSE_CLOSED",
        "PLAYER_LEVEL_UP",
        "PLAYER_XP_UPDATE",
        "UPDATE_EXHAUSTION",
        "PLAYER_AVG_ITEM_LEVEL_UPDATE",
        "ZONE_CHANGED_NEW_AREA",
        "SKILL_LINES_CHANGED",
        "TRADE_SKILL_LIST_UPDATE",
        "NEW_RECIPE_LEARNED",
        "FACTION_STANDING_CHANGED",
        "MAJOR_FACTION_RENOWN_LEVEL_CHANGED",
    },
    altsPlayed = {
        "TIME_PLAYED_MSG",
    },
    altsWeeklies = {
        "WEEKLY_REWARDS_UPDATE",
        "CHALLENGE_MODE_COMPLETED",
        "CHALLENGE_MODE_MAPS_UPDATE",
        "MYTHIC_PLUS_CURRENT_AFFIX_UPDATE",
    },
    altsLockouts = {
        "UPDATE_INSTANCE_INFO",
        "BOSS_KILL",
    },
    bank = {
        "BANKFRAME_CLOSED",
        "BANK_TABS_CHANGED",
        "BANK_TAB_SETTINGS_UPDATED",
        "PLAYERBANKSLOTS_CHANGED",
        "PLAYER_ACCOUNT_BANK_TAB_SLOTS_CHANGED",
    },
    guild = {
        "GUILDBANKBAGSLOTS_CHANGED",
        "GUILDBANK_ITEM_LOCK_CHANGED",
        "GUILDBANK_UPDATE_TABS",
        "GUILDBANK_UPDATE_MONEY",
        "GUILDBANK_UPDATE_WITHDRAWMONEY",
    },
    mail = {
        "MAIL_INBOX_UPDATE",
    },
    auction = {
        "OWNED_AUCTIONS_UPDATED",
    },
}

local function InCombat()
    return InCombatLockdown ~= nil and InCombatLockdown() and true or false
end

local function IsSecret(value)
    local helpers = ns.Helpers
    if helpers and helpers.IsSecretValue then
        return helpers.IsSecretValue(value)
    end
    local check = _G.issecretvalue
    return check ~= nil and check(value) and true or false
end

function Storage.IsRunning()
    return running
end

local GetAltsSettings
local function GetAltsConfig()
    if GetAltsSettings == nil then
        GetAltsSettings = (ns.Helpers and ns.Helpers.CreateDBGetter and ns.Helpers.CreateDBGetter("alts")) or false
    end
    if not GetAltsSettings then return nil end
    return GetAltsSettings()
end

local function AltsEnabled()
    local s = GetAltsConfig()
    if s == nil then return true end
    return s.enabled ~= false
end

local function ScannerEnabled(key)
    local s = GetAltsConfig()
    if s == nil then return true end
    if s.enabled == false then return false end
    local sc = s.scanners
    if sc == nil then return true end
    return sc[key] ~= false
end

local function HasLiveBagConsumer()
    if liveBagConsumer ~= nil then return liveBagConsumer end
    local bw = ns.Bags and ns.Bags.BagWindow
    if bw then
        if bw.IsLiveShown then return bw.IsLiveShown() and true or false end
        if bw.IsShown then return bw.IsShown() and true or false end
    end
    return false
end

local function IsBankInteraction(interactionType)
    local t = Enum and Enum.PlayerInteractionType
    if not t or interactionType == nil then return false end
    return (t.Banker ~= nil and interactionType == t.Banker)
        or (t.CharacterBanker ~= nil and interactionType == t.CharacterBanker)
        or (t.AccountBanker ~= nil and interactionType == t.AccountBanker)
end

local function SetEventGroup(scopeKey, eventList, active)
    local want = active and true or false
    if scopeActive[scopeKey] == want then return end
    scopeActive[scopeKey] = want
    if want then
        for i = 1, #eventList do
            eventFrame:RegisterEvent(eventList[i])
        end
    else
        for i = 1, #eventList do
            eventFrame:UnregisterEvent(eventList[i])
        end
    end
end

local ScheduleDrain
local SilentRequestTimePlayed

local function SyncOptionalScannerScopes(seedNewlyEnabled)
    local wantAlts = AltsEnabled()
    local wantProf = ScannerEnabled("professions")
    local wantRep = ScannerEnabled("reputations")
    local wantWeeklies = ScannerEnabled("weeklies")
    local wantLockouts = ScannerEnabled("lockouts")

    SetEventGroup("altsPlayed", EVENT_GROUPS.altsPlayed, wantAlts)
    SetEventGroup("altsWeeklies", EVENT_GROUPS.altsWeeklies, wantWeeklies)
    SetEventGroup("altsLockouts", EVENT_GROUPS.altsLockouts, wantLockouts)

    local prevAlts = optionalScannerActive.alts
    local prevProf = optionalScannerActive.professions
    local prevRep = optionalScannerActive.reputations
    local prevWeeklies = optionalScannerActive.weeklies
    local prevLockouts = optionalScannerActive.lockouts

    optionalScannerActive.alts = wantAlts
    optionalScannerActive.professions = wantProf
    optionalScannerActive.reputations = wantRep
    optionalScannerActive.weeklies = wantWeeklies
    optionalScannerActive.lockouts = wantLockouts

    if not wantProf then dirtyFlags[IDX.PROFESSIONS] = false end
    if not wantRep then dirtyFlags[IDX.REPUTATIONS] = false end
    if not wantWeeklies then dirtyFlags[IDX.WEEKLIES] = false end
    if not wantLockouts then dirtyFlags[IDX.LOCKOUTS] = false end

    if not seedNewlyEnabled then return end

    local seeded = false
    if wantProf and not prevProf and Storage.ScanProfessions then
        Storage.ScanProfessions.MarkAllDirty()
        dirtyFlags[IDX.PROFESSIONS] = true
        seeded = true
    end
    if wantRep and not prevRep and Storage.ScanReputations then
        Storage.ScanReputations.ScheduleFullScan()
        dirtyFlags[IDX.REPUTATIONS] = true
        seeded = true
    end
    if wantWeeklies and not prevWeeklies and Storage.ScanWeeklies then
        Storage.ScanWeeklies.MarkAllDirty()
        dirtyFlags[IDX.WEEKLIES] = true
        seeded = true
    end
    if wantLockouts and not prevLockouts and Storage.ScanLockouts then
        if RequestRaidInfo then
            RequestRaidInfo()
        end
        Storage.ScanLockouts.MarkAllDirty()
        dirtyFlags[IDX.LOCKOUTS] = true
        seeded = true
    end
    if wantAlts and not prevAlts then
        SilentRequestTimePlayed()
    end
    if seeded and not startupDeferred then
        ScheduleDrain(false)
    end
end

local function RegisterBaseEvents()
    if eventsRegistered then return end
    eventsRegistered = true
    local core = EVENT_GROUPS.core
    for i = 1, #core do
        eventFrame:RegisterEvent(core[i])
    end
    if eventFrame.RegisterUnitEvent then
        eventFrame:RegisterUnitEvent("PLAYER_SPECIALIZATION_CHANGED", "player")
    else
        eventFrame:RegisterEvent("PLAYER_SPECIALIZATION_CHANGED")
    end
    SyncOptionalScannerScopes(false)
end

function Storage.RefreshAltsEvents()
    if not eventsRegistered then return end
    SyncOptionalScannerScopes(true)
end

local silencedChatFrames = nil
local function RestoreTimePlayedChat()
    if not silencedChatFrames then return end
    local frames = silencedChatFrames
    silencedChatFrames = nil
    for _, f in ipairs(frames) do
        pcall(f.RegisterEvent, f, "TIME_PLAYED_MSG")
    end
end

SilentRequestTimePlayed = function()
    if type(RequestTimePlayed) ~= "function" then return end
    if silencedChatFrames then return end
    local frames = {}
    for i = 1, (NUM_CHAT_WINDOWS or 10) do
        local f = _G["ChatFrame" .. i]
        if f and f.UnregisterEvent
            and (i == 1 or (f.IsEventRegistered and f:IsEventRegistered("TIME_PLAYED_MSG"))) then
            pcall(f.UnregisterEvent, f, "TIME_PLAYED_MSG")
            frames[#frames + 1] = f
        end
    end
    silencedChatFrames = frames
    RequestTimePlayed()
    if C_Timer and C_Timer.After then
        C_Timer.After(10, RestoreTimePlayedChat)
    end
end

local function IsScannerEligible(idx)
    local optKey = OPTIONAL_SCANNER_KEYS[idx]
    if optKey then
        return ScannerEnabled(optKey)
    end
    return true
end

local function HasDeferredItemLoads()
    return deferredItemHead <= deferredItemTail
end

local function IsScannerDirty(idx)
    if not IsScannerEligible(idx) then
        dirtyFlags[idx] = false
        return false
    end
    if dirtyFlags[idx] then return true end
    local mod = Storage[SCANNER_NAMES[idx]]
    if mod and mod.IsDirty then
        return mod.IsDirty() and true or false
    end
    return false
end

local function HasAnyDirty()
    for i = 1, NUM_SCANNERS do
        if IsScannerDirty(i) then return true end
    end
    return false
end

local function HasAnyNonBagDirty()
    for i = 2, NUM_SCANNERS do
        if IsScannerDirty(i) then return true end
    end
    return false
end

local function DrainSingleScanner(idx)
    dirtyFlags[idx] = false
    if not IsScannerEligible(idx) then
        return false
    end
    local mod = Storage[SCANNER_NAMES[idx]]
    if mod and mod.Drain then
        mod.Drain()
        return true
    end
    return false
end

local safeDrainTargetIdx = nil
local function NoOpErrorHandler() end
local function SafeDrainTargetRunner()
    DrainSingleScanner(safeDrainTargetIdx)
end

local function SafeDrainSingleScanner(idx)
    local prevIdx = safeDrainTargetIdx
    safeDrainTargetIdx = idx
    local errHandler = (geterrorhandler and geterrorhandler()) or NoOpErrorHandler
    xpcall(SafeDrainTargetRunner, errHandler)
    safeDrainTargetIdx = prevIdx
end

local function ParkDrain()
    drainQueued = false
    forceSweep = false
    stepsRemaining = 0
    eventFrame:SetScript("OnUpdate", nil)
end

local function FlushDeferredItemLoads(budgetMs, startTime)
    if not HasDeferredItemLoads() then return true end
    local prof = budgetMs and debugprofilestop or nil
    local t0 = startTime or (prof and prof() or nil)
    local ran = 0
    while deferredItemHead <= deferredItemTail do
        local entry = deferredItemQueue[deferredItemHead]
        if not entry then
            deferredItemHead = deferredItemHead + 1
        elseif entry.list and Storage.ItemInfo.InvokeSingleCallback then
            local list = entry.list
            local listLen = #list
            local idx = entry.index or 1
            while idx <= listLen do
                local cb = list[idx]
                idx = idx + 1
                entry.index = idx
                Storage.ItemInfo.InvokeSingleCallback(cb, entry.itemID, entry.success)
                ran = ran + 1
                if prof and ran >= 1 and (prof() - t0) >= budgetMs then
                    if idx <= listLen then
                        return false
                    end
                    deferredItemQueue[deferredItemHead] = nil
                    deferredItemHead = deferredItemHead + 1
                    if deferredItemHead <= deferredItemTail then
                        return false
                    end
                    deferredItemHead = 1
                    deferredItemTail = 0
                    return true
                end
            end
            deferredItemQueue[deferredItemHead] = nil
            deferredItemHead = deferredItemHead + 1
        else
            deferredItemQueue[deferredItemHead] = nil
            deferredItemHead = deferredItemHead + 1
            if entry.list and Storage.ItemInfo.InvokeCallbacks then
                Storage.ItemInfo.InvokeCallbacks(entry.list, entry.itemID, entry.success)
            else
                Storage.ItemInfo.OnItemDataLoadResult(entry.itemID, entry.success)
            end
            ran = ran + 1
            if prof and ran >= 1 and (prof() - t0) >= budgetMs then
                if deferredItemHead <= deferredItemTail then
                    return false
                end
            end
        end
    end
    deferredItemHead = 1
    deferredItemTail = 0
    return true
end

local function DrainStep()
    if not running then
        ParkDrain()
        return
    end

    if InCombat() then
        inDrainStep = true
        if HasLiveBagConsumer() then
            if HasDeferredItemLoads() then
                FlushDeferredItemLoads()
            end
            if IsScannerDirty(IDX.BAGS) then
                DrainSingleScanner(IDX.BAGS)
            end
        end
        inDrainStep = false
        local keepArmed = requeuedDuringStep and HasLiveBagConsumer()
            and (IsScannerDirty(IDX.BAGS) or HasDeferredItemLoads())
        requeuedDuringStep = false
        if HasAnyNonBagDirty() or (not keepArmed and (IsScannerDirty(IDX.BAGS) or HasDeferredItemLoads())) then
            combatDeferred = true
        end
        if keepArmed then
            stepsRemaining = NUM_SCANNERS
            return
        end
        ParkDrain()
        return
    end

    if postCombatTimerPending or startupDeferred then
        inDrainStep = true
        if HasLiveBagConsumer() then
            if HasDeferredItemLoads() then
                FlushDeferredItemLoads()
            end
            if IsScannerDirty(IDX.BAGS) then
                DrainSingleScanner(IDX.BAGS)
            end
        end
        inDrainStep = false
        local keepArmed = requeuedDuringStep and HasLiveBagConsumer()
            and (IsScannerDirty(IDX.BAGS) or HasDeferredItemLoads())
        requeuedDuringStep = false
        if keepArmed then
            stepsRemaining = NUM_SCANNERS
            return
        end
        ParkDrain()
        return
    end

    inDrainStep = true
    local prof = debugprofilestop
    local t0 = prof and prof() or nil
    local budget = startupDraining and STARTUP_BUDGET_MS or NORMAL_BUDGET_MS
    local ran = 0
    local yielded = false

    if HasDeferredItemLoads() then
        local finishedLoads = FlushDeferredItemLoads(budget, t0)
        if not finishedLoads then
            inDrainStep = false
            return
        end
        if prof and (prof() - t0) >= budget and (forceSweep or HasAnyDirty()) then
            yielded = true
        end
    end

    while not yielded and stepsRemaining > 0 do
        local idx = drainCursor
        drainCursor = (idx % NUM_SCANNERS) + 1
        stepsRemaining = stepsRemaining - 1

        if forceSweep or IsScannerDirty(idx) then
            if DrainSingleScanner(idx) then
                ran = ran + 1
            end
            if prof and ran >= 1 and (prof() - t0) >= budget then
                if (stepsRemaining > 0 and (forceSweep or HasAnyDirty())) or HasDeferredItemLoads() then
                    yielded = true
                    break
                end
            end
        end
    end

    inDrainStep = false

    if yielded or HasDeferredItemLoads() then
        if stepsRemaining <= 0 then
            stepsRemaining = NUM_SCANNERS
        end
        return
    end

    if requeuedDuringStep then
        requeuedDuringStep = false
        if HasAnyDirty() or HasDeferredItemLoads() then
            stepsRemaining = NUM_SCANNERS
            forceSweep = false
            return
        end
    end

    startupDraining = false
    ParkDrain()
end

ScheduleDrain = function(allowForceSweep)
    if not running then return end

    if InCombat() then
        if HasLiveBagConsumer() and (IsScannerDirty(IDX.BAGS) or HasDeferredItemLoads()) then
            if inDrainStep then
                requeuedDuringStep = true
            elseif not drainQueued then
                drainQueued = true
                stepsRemaining = NUM_SCANNERS
                eventFrame:SetScript("OnUpdate", DrainStep)
            end
            if HasAnyNonBagDirty() then
                combatDeferred = true
            end
            return
        end
        combatDeferred = true
        return
    end

    if postCombatTimerPending or startupDeferred then
        if HasLiveBagConsumer() and (IsScannerDirty(IDX.BAGS) or HasDeferredItemLoads()) then
            if inDrainStep then
                requeuedDuringStep = true
            elseif not drainQueued then
                drainQueued = true
                stepsRemaining = NUM_SCANNERS
                eventFrame:SetScript("OnUpdate", DrainStep)
            end
        end
        return
    end

    if inDrainStep then
        requeuedDuringStep = true
        return
    end

    if allowForceSweep and not HasAnyDirty() and not HasDeferredItemLoads() then
        forceSweep = true
    end

    stepsRemaining = NUM_SCANNERS
    if not drainQueued then
        drainQueued = true
        eventFrame:SetScript("OnUpdate", DrainStep)
    end
end

local function MarkAndRequestDrain(idx)
    dirtyFlags[idx] = true
    ScheduleDrain(false)
end

local function FlushPostCombatDeferred()
    postCombatTimerPending = false
    if not running then return end
    if InCombat() then
        combatDeferred = true
        return
    end
    if HasAnyDirty() or HasDeferredItemLoads() then
        ScheduleDrain(false)
    else
        combatDeferred = false
    end
end

function Storage.RequestDrain()
    ScheduleDrain(true)
end

function Storage.SetLiveBagConsumer(active)
    liveBagConsumer = active and true or false
    if liveBagConsumer and running then
        if HasDeferredItemLoads() then
            FlushDeferredItemLoads()
        end
        if (InCombat() or postCombatTimerPending or startupDeferred) and IsScannerDirty(IDX.BAGS) then
            ScheduleDrain(false)
        end
    end
end

function Storage.IsLiveBagConsumer()
    return HasLiveBagConsumer()
end

function Storage.FlushPending(scope)
    if not running then return end
    if InCombat() then
        if scope == "bags" then
            FlushDeferredItemLoads()
            if IsScannerDirty(IDX.BAGS) then
                DrainSingleScanner(IDX.BAGS)
            end
        elseif scope == "logout" then
            FlushDeferredItemLoads()
            for i = 1, #LOGOUT_FLUSH_INDICES do
                local idx = LOGOUT_FLUSH_INDICES[i]
                if IsScannerDirty(idx) then
                    SafeDrainSingleScanner(idx)
                end
            end
        end
        return
    end

    FlushDeferredItemLoads()

    if scope == "bags" then
        for i = 1, #BAGS_FLUSH_INDICES do
            local idx = BAGS_FLUSH_INDICES[i]
            if IsScannerDirty(idx) then
                DrainSingleScanner(idx)
            end
        end
    elseif scope == "bank" then
        if IsScannerDirty(IDX.BANK) then
            DrainSingleScanner(IDX.BANK)
        end
    elseif scope == "guild" then
        if IsScannerDirty(IDX.GUILD) then
            DrainSingleScanner(IDX.GUILD)
        end
    elseif scope == "logout" then
        for i = 1, #LOGOUT_FLUSH_INDICES do
            local idx = LOGOUT_FLUSH_INDICES[i]
            if IsScannerDirty(idx) then
                SafeDrainSingleScanner(idx)
            end
        end
    else
        for idx = 1, NUM_SCANNERS do
            if IsScannerDirty(idx) then
                DrainSingleScanner(idx)
            end
        end
    end

    if not HasAnyDirty() and not HasDeferredItemLoads() then
        combatDeferred = false
        startupDraining = false
        if drainQueued and not inDrainStep then
            ParkDrain()
        end
    end
end

local function FlushBeforeClose(idx)
    if IsScannerDirty(idx) then
        SafeDrainSingleScanner(idx)
    end
    dirtyFlags[idx] = false
end

local function OnEvent(_, event, arg1, arg2)
    if event == "BAG_UPDATE" then
        if IsSecret(arg1) then
            Storage.ScanBags.MarkAllDirty()
            dirtyFlags[IDX.BAGS] = true -- @secret-policy: fallback-mark-all-dirty (non-secret flag when bagID is secret)
            return
        end
        Storage.ScanBags.MarkDirty(arg1)
        if (Storage.ScanBags.IsDirty and Storage.ScanBags.IsDirty())
            or (type(arg1) == "number" and arg1 >= 0 and arg1 <= 5) then
            dirtyFlags[IDX.BAGS] = true
        end
        if type(arg1) == "number" and Storage.ScanBank then
            Storage.ScanBank.MarkDirty(arg1)
            if Storage.ScanBank.IsDirty and Storage.ScanBank.IsDirty() then
                dirtyFlags[IDX.BANK] = true
            end
        end
    elseif event == "BAG_UPDATE_DELAYED" then
        if IsScannerDirty(IDX.BAGS) or IsScannerDirty(IDX.BANK) then
            ScheduleDrain(false)
        end
    elseif event == "BAG_CONTAINER_UPDATE" then
        Storage.ScanBags.MarkAllDirty()
        MarkAndRequestDrain(IDX.BAGS)
    elseif event == "BANKFRAME_OPENED" then
        if not scopeActive.bank then
            SetEventGroup("bank", EVENT_GROUPS.bank, true)
            Storage.ScanBank.RefreshTabMetadata()
            Storage.ScanBank.MarkAllDirty()
            MarkAndRequestDrain(IDX.BANK)
        end
    elseif event == "BANKFRAME_CLOSED" then
        FlushBeforeClose(IDX.BANK)
        SetEventGroup("bank", EVENT_GROUPS.bank, false)
    elseif event == "BANK_TABS_CHANGED"
        or event == "BANK_TAB_SETTINGS_UPDATED" then
        Storage.ScanBank.RefreshTabMetadata()
        Storage.ScanBank.MarkAllDirty()
        MarkAndRequestDrain(IDX.BANK)
    elseif event == "PLAYERBANKSLOTS_CHANGED"
        or event == "PLAYER_ACCOUNT_BANK_TAB_SLOTS_CHANGED" then
        Storage.ScanBank.MarkAllDirty()
        MarkAndRequestDrain(IDX.BANK)
    elseif event == "PLAYER_MONEY" or event == "PLAYER_GUILD_UPDATE"
        or event == "ACCOUNT_MONEY" then
        if event ~= "ACCOUNT_MONEY" then
            local rec = Storage.Store.GetCurrentCharacter()
            if rec then
                rec.details.money = GetMoney()
                rec.details.guild = GetGuildInfo("player")
            end
        end
        Storage.Bus.Publish("MoneyChanged")
    elseif event == "ITEM_DATA_LOAD_RESULT" then
        if IsSecret(arg1) or IsSecret(arg2) then return end
        if (InCombat() or postCombatTimerPending) and not HasLiveBagConsumer() then
            if arg1 ~= nil then
                local itemInfo = Storage.ItemInfo
                if itemInfo and itemInfo.TakePending then
                    local list = itemInfo.TakePending(arg1)
                    if list then
                        deferredItemTail = deferredItemTail + 1
                        deferredItemQueue[deferredItemTail] = {
                            list = list,
                            itemID = arg1,
                            success = arg2 and true or false,
                        }
                        combatDeferred = true
                    end
                else
                    deferredItemTail = deferredItemTail + 1
                    deferredItemQueue[deferredItemTail] = {
                        itemID = arg1,
                        success = arg2 and true or false,
                    }
                    combatDeferred = true
                end
            end
        else
            Storage.ItemInfo.OnItemDataLoadResult(arg1, arg2)
        end
    elseif event == "PLAYER_REGEN_ENABLED" then
        if not combatDeferred and not HasDeferredItemLoads() and not HasAnyDirty() then
            return
        end
        combatDeferred = false
        if C_Timer and C_Timer.After then
            if not postCombatTimerPending then
                postCombatTimerPending = true
                C_Timer.After(POST_COMBAT_DELAY, FlushPostCombatDeferred)
            end
        else
            FlushPostCombatDeferred()
        end
    elseif event == "PLAYER_LOGOUT" then
        local rec = Storage.Store.GetCurrentCharacter()
        if rec then rec.details.lastSeen = time() end
        RestoreTimePlayedChat()
        Storage.FlushPending("logout")
        ParkDrain()
        combatDeferred = false
    elseif event == "PLAYER_INTERACTION_MANAGER_FRAME_SHOW" then
        if IsSecret(arg1) then return end
        local t = Enum and Enum.PlayerInteractionType
        if t then
            if t.GuildBanker ~= nil and arg1 == t.GuildBanker then
                if not scopeActive.guild then
                    SetEventGroup("guild", EVENT_GROUPS.guild, true)
                    dirtyFlags[IDX.GUILD] = false
                    Storage.ScanGuild.OnGuildBankOpened()
                end
            elseif IsBankInteraction(arg1) then
                if not scopeActive.bank then
                    SetEventGroup("bank", EVENT_GROUPS.bank, true)
                    Storage.ScanBank.RefreshTabMetadata()
                    Storage.ScanBank.MarkAllDirty()
                    MarkAndRequestDrain(IDX.BANK)
                end
            end
        end
    elseif event == "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" then
        if IsSecret(arg1) then return end
        local t = Enum and Enum.PlayerInteractionType
        if t then
            if t.GuildBanker ~= nil and arg1 == t.GuildBanker then
                FlushBeforeClose(IDX.GUILD)
                SetEventGroup("guild", EVENT_GROUPS.guild, false)
                Storage.ScanGuild.OnGuildBankClosed()
            elseif IsBankInteraction(arg1) then
                FlushBeforeClose(IDX.BANK)
                SetEventGroup("bank", EVENT_GROUPS.bank, false)
            end
        end
    elseif event == "GUILDBANKFRAME_OPENED" then
        if not scopeActive.guild then
            SetEventGroup("guild", EVENT_GROUPS.guild, true)
            dirtyFlags[IDX.GUILD] = false
            Storage.ScanGuild.OnGuildBankOpened()
        end
    elseif event == "GUILDBANKFRAME_CLOSED" then
        FlushBeforeClose(IDX.GUILD)
        SetEventGroup("guild", EVENT_GROUPS.guild, false)
        Storage.ScanGuild.OnGuildBankClosed()
    elseif event == "GUILDBANKBAGSLOTS_CHANGED"
        or event == "GUILDBANK_ITEM_LOCK_CHANGED"
        or event == "GUILDBANK_UPDATE_TABS" then
        Storage.ScanGuild.MarkDirty()
        MarkAndRequestDrain(IDX.GUILD)
    elseif event == "GUILDBANK_UPDATE_MONEY"
        or event == "GUILDBANK_UPDATE_WITHDRAWMONEY" then
        Storage.Bus.Publish("GuildMoneyChanged")
    elseif event == "MAIL_SHOW" then
        SetEventGroup("mail", EVENT_GROUPS.mail, true)
        Storage.ScanMail.OnMailShow()
        MarkAndRequestDrain(IDX.MAIL)
    elseif event == "MAIL_CLOSED" then
        FlushBeforeClose(IDX.MAIL)
        SetEventGroup("mail", EVENT_GROUPS.mail, false)
        Storage.ScanMail.OnMailClosed()
    elseif event == "MAIL_INBOX_UPDATE" then
        Storage.ScanMail.MarkDirty()
        MarkAndRequestDrain(IDX.MAIL)
    elseif event == "PLAYER_EQUIPMENT_CHANGED" then
        if IsSecret(arg1) then
            Storage.ScanEquipped.MarkAllDirty()
            MarkAndRequestDrain(IDX.EQUIPPED)
            return
        end
        Storage.ScanEquipped.MarkDirty(arg1)
        MarkAndRequestDrain(IDX.EQUIPPED)
    elseif event == "CURRENCY_DISPLAY_UPDATE" then
        if IsSecret(arg1) then arg1 = nil end
        Storage.ScanCurrencies.OnDisplayUpdate(arg1)
        MarkAndRequestDrain(IDX.CURRENCIES)
    elseif event == "AUCTION_HOUSE_SHOW" then
        SetEventGroup("auction", EVENT_GROUPS.auction, true)
        dirtyFlags[IDX.AUCTIONS] = false
        Storage.ScanAuctions.OnAuctionHouseShow()
        Storage.Bus.Publish("AuctionHouseChanged", true)
    elseif event == "AUCTION_HOUSE_CLOSED" then
        FlushBeforeClose(IDX.AUCTIONS)
        SetEventGroup("auction", EVENT_GROUPS.auction, false)
        Storage.ScanAuctions.OnAuctionHouseClosed()
        Storage.Bus.Publish("AuctionHouseChanged", false)
    elseif event == "OWNED_AUCTIONS_UPDATED" then
        Storage.ScanAuctions.MarkDirty()
        MarkAndRequestDrain(IDX.AUCTIONS)
    elseif event == "PLAYER_LEVEL_UP" or event == "PLAYER_XP_UPDATE"
        or event == "UPDATE_EXHAUSTION" or event == "PLAYER_AVG_ITEM_LEVEL_UPDATE"
        or event == "ZONE_CHANGED_NEW_AREA" then
        if Storage.ScanCharacter then
            Storage.ScanCharacter.MarkAllDirty()
            MarkAndRequestDrain(IDX.CHARACTER)
        end
        if event == "PLAYER_LEVEL_UP" and Storage.RecipeLearning then
            Storage.RecipeLearning.MarkAllDirty()
            MarkAndRequestDrain(IDX.RECIPE_LEARNING)
        end
    elseif event == "PLAYER_SPECIALIZATION_CHANGED" then
        if IsSecret(arg1) then return end
        if (arg1 == "player" or arg1 == nil) and Storage.ScanCharacter then
            Storage.ScanCharacter.MarkAllDirty()
            MarkAndRequestDrain(IDX.CHARACTER)
        end
    elseif event == "SKILL_LINES_CHANGED" or event == "TRADE_SKILL_LIST_UPDATE"
        or event == "NEW_RECIPE_LEARNED" then
        if Storage.RecipeLearning then
            Storage.RecipeLearning.MarkAllDirty()
            MarkAndRequestDrain(IDX.RECIPE_LEARNING)
        end
        if Storage.ScanProfessions and ScannerEnabled("professions") then
            Storage.ScanProfessions.MarkAllDirty()
            MarkAndRequestDrain(IDX.PROFESSIONS)
        end
    elseif event == "TIME_PLAYED_MSG" then
        if IsSecret(arg1) or IsSecret(arg2) then return end
        if Storage.ScanCharacter then
            Storage.ScanCharacter.OnTimePlayed(arg1, arg2)
        end
        if silencedChatFrames then
            if C_Timer and C_Timer.After then
                C_Timer.After(0, RestoreTimePlayedChat)
            else
                RestoreTimePlayedChat()
            end
        end
    elseif event == "FACTION_STANDING_CHANGED"
        or event == "MAJOR_FACTION_RENOWN_LEVEL_CHANGED" then
        local argSecret = IsSecret(arg1)
        if Storage.RecipeLearning then
            Storage.RecipeLearning.MarkAllDirty()
            MarkAndRequestDrain(IDX.RECIPE_LEARNING)
        end
        if Storage.ScanReputations and ScannerEnabled("reputations") then
            if argSecret then
                Storage.ScanReputations.ScheduleFullScan()
            else
                Storage.ScanReputations.OnFactionStandingChanged(arg1)
            end
            MarkAndRequestDrain(IDX.REPUTATIONS)
        end
    elseif event == "WEEKLY_REWARDS_UPDATE" or event == "CHALLENGE_MODE_COMPLETED"
        or event == "CHALLENGE_MODE_MAPS_UPDATE"
        or event == "MYTHIC_PLUS_CURRENT_AFFIX_UPDATE" then
        if Storage.ScanWeeklies and ScannerEnabled("weeklies") then
            Storage.ScanWeeklies.MarkAllDirty()
            MarkAndRequestDrain(IDX.WEEKLIES)
        end
    elseif event == "UPDATE_INSTANCE_INFO" or event == "BOSS_KILL" then
        if Storage.ScanLockouts and ScannerEnabled("lockouts") then
            Storage.ScanLockouts.MarkAllDirty()
            MarkAndRequestDrain(IDX.LOCKOUTS)
        end
    end
end

eventFrame:SetScript("OnEvent", OnEvent)

local function SeedInitialDirtyState()
    Storage.ScanBags.MarkAllDirty()
    dirtyFlags[IDX.BAGS] = true
    Storage.ScanEquipped.MarkAllDirty()
    dirtyFlags[IDX.EQUIPPED] = true
    Storage.ScanCurrencies.MarkAllDirty()
    dirtyFlags[IDX.CURRENCIES] = true
    if Storage.ScanCharacter then
        Storage.ScanCharacter.MarkAllDirty()
        dirtyFlags[IDX.CHARACTER] = true
    end
    if Storage.ScanProfessions and ScannerEnabled("professions") then
        Storage.ScanProfessions.MarkAllDirty()
        dirtyFlags[IDX.PROFESSIONS] = true
    end
    if Storage.RecipeLearning then
        Storage.RecipeLearning.MarkAllDirty()
        dirtyFlags[IDX.RECIPE_LEARNING] = true
    end
    if Storage.ScanWeeklies and ScannerEnabled("weeklies") then
        Storage.ScanWeeklies.MarkAllDirty()
        dirtyFlags[IDX.WEEKLIES] = true
    end
    if Storage.ScanReputations and ScannerEnabled("reputations") then
        Storage.ScanReputations.ScheduleFullScan()
        dirtyFlags[IDX.REPUTATIONS] = true
    end
end

local function OnStartupAfterFirstFrame()
    if not running then return end
    startupDeferred = false
    RegisterBaseEvents()
    SyncOptionalScannerScopes(false)
    startupDraining = true
    if Storage.ScanLockouts and ScannerEnabled("lockouts") and RequestRaidInfo then
        RequestRaidInfo()
    end
    if AltsEnabled() then
        SilentRequestTimePlayed()
    end
    if HasAnyDirty() or HasDeferredItemLoads() then
        ScheduleDrain(false)
    end
end

ns.WhenLoggedIn(function()
    Storage.Store.Initialize()
    if not Storage.Store.IsReady() then return end
    Storage.Store.EnsureCurrentCharacter()
    Storage.Summaries.SeedOwners()
    running = true
    startupDeferred = true
    startupDraining = true
    RegisterBaseEvents()
    SeedInitialDirtyState()
    if ns.QUI_Modules and ns.QUI_Modules.Subscribe then
        ns.QUI_Modules:Subscribe("moduleFlag_alts", Storage.RefreshAltsEvents)
    end
    ns.RunAfterFirstFrame(OnStartupAfterFirstFrame, STARTUP_DELAY)
end)
