local ADDON_NAME, ns = ...

local Helpers = ns.Helpers
local SkinBase = ns.SkinBase or ns.UIKit
local GetCore = Helpers and Helpers.GetCore

local next = next
local pairs = pairs
local ipairs = ipairs
local type = type
local InCombatLockdown = InCombatLockdown

local PANEL_ADDON_NAME = (type(ADDON_NAME) == "string" and ADDON_NAME ~= "" and ADDON_NAME or "QUI") .. "_SkinningPanels"

local function SafeDispatch(fn, ...)
    if ns.SafeCall then
        return ns.SafeCall("bulkhead", fn, ...)
    end
    return true, fn(...)
end

local SkinDispatcher = {}
ns.SkinDispatcher = SkinDispatcher
SkinDispatcher.PANEL_ADDON_NAME = PANEL_ADDON_NAME

-- Non-skinning addons that share SkinBase.OnAddOnLoaded solely for centralized
-- ADDON_LOADED dispatch and must remain active even when master skinning is off.
local UNGATED_ADDONS = {
    Blizzard_ArtifactUI = true,
}

local function GetProfile()
    if GetCore then
        local core = GetCore()
        if core and core.db and core.db.profile then
            return core.db.profile
        end
    end
    local qui = _G.QUI
    return qui and qui.db and qui.db.profile
end

local function IsGeneralFlagOn(profile, key, defaultOn)
    local general = profile and profile.general
    if not general then
        return defaultOn == true
    end
    local val = general[key]
    if val == nil then
        return defaultOn == true
    end
    return val and true or false
end

local function IsCharacterEnhancementOn(profile)
    local character = profile and profile.character
    return not (character and character.enabled == false)
end

local function IsInspectOverlayFeatureOn(profile)
    if not IsCharacterEnhancementOn(profile) then return false end
    local ch = profile and profile.character
    if type(ch) ~= "table" then return true end
    if ch.inspectEnabled ~= false then return true end
    return ch.inspectLiteShowPerSlot == true or ch.inspectLiteShowOverall == true
end
SkinDispatcher.IsInspectOverlayFeatureOn = IsInspectOverlayFeatureOn

local UIPANELS_GAME_FLAGS = {
    "skinCharacterFrame",
    "skinBank",
    "skinMerchant",
    "skinGossip",
    "skinQuest",
    "skinDressUp",
    "skinTrade",
    "skinTabard",
    "skinGuildRegistrar",
    "skinFlightMap",
    "skinStaticPopups",
}

local BLIZZARD_ADDON_GATES = {
    Blizzard_AchievementUI                = "skinAchievement",
    Blizzard_AuctionHouseUI               = "skinAuctionHouse",
    Blizzard_Professions                  = "skinProfessions",
    Blizzard_ProfessionsBook              = "skinProfessions",
    Blizzard_ProfessionsCustomerOrders    = "skinCraftingOrders",
    Blizzard_WeeklyRewards                = "skinWeeklyRewards",
    Blizzard_DelvesCompanionConfiguration = "skinDelves",
    Blizzard_DelvesDifficultyPicker       = "skinDelves",
    Blizzard_PVPMatch                     = "skinPVPMatch",
    Blizzard_MailFrame                    = "skinMail",
    Blizzard_PlayerSpells                 = "skinSpellBook",
    Blizzard_EncounterJournal             = "skinEncounterJournal",
    Blizzard_Collections                  = "skinCollections",
    Blizzard_GuildBankUI                  = "skinGuildBank",
    Blizzard_TrainerUI                    = "skinTrainer",
    Blizzard_MacroUI                      = "skinMacro",
    Blizzard_LegacySystem                 = "skinLegacySystem",
    Blizzard_StableUI                     = "skinStable",
    Blizzard_ItemUpgradeUI                = "skinItemUpgrade",
    Blizzard_ItemSocketingUI              = "skinSocket",
    Blizzard_MirrorTimer                  = "skinMirrorTimers",
    Blizzard_WorldMap                     = "skinWorldMap",
    Blizzard_FlightMap                    = "skinFlightMap",
    Blizzard_Communities                  = "skinCommunities",
    Blizzard_Calendar = function(profile)
        return IsGeneralFlagOn(profile, "skinCalendar", IsGeneralFlagOn(profile, "skinFriends", false))
    end,
    Blizzard_FriendsFrame                 = "skinFriends",
    Blizzard_SocialUI                     = "skinFriends",
    Blizzard_QuickJoin                    = "skinFriends",
    Blizzard_RaidFrame                    = "skinFriends",
    Blizzard_RaidUI                       = "skinFriends",
    Blizzard_RecentAllies                 = "skinFriends",
    Blizzard_RecruitAFriend               = "skinFriends",
    Blizzard_AddFriend                    = "skinFriends",
    Blizzard_GroupFinder                  = "skinInstanceFrames",
    Blizzard_PVPUI                        = "skinInstanceFrames",
    Blizzard_GroupFinder_VanillaStyle     = "skinInstanceFrames",
    Blizzard_ChallengesUI = function(profile)
        return IsGeneralFlagOn(profile, "skinKeystoneFrame", false)
            or IsGeneralFlagOn(profile, "skinInstanceFrames", false)
    end,
    Blizzard_InspectUI = function(profile)
        return IsGeneralFlagOn(profile, "skinInspectFrame", true)
            or IsInspectOverlayFeatureOn(profile)
    end,
    Blizzard_CharacterFrame = function(profile)
        return IsGeneralFlagOn(profile, "skinCharacterFrame", false)
            or IsCharacterEnhancementOn(profile)
    end,
    Blizzard_Statistics                   = "skinCharacterFrame",
    Blizzard_TokenUI                      = "skinCharacterFrame",
    Blizzard_UIPanels_Game = function(profile)
        if IsCharacterEnhancementOn(profile) then return true end
        for i = 1, #UIPANELS_GAME_FLAGS do
            if IsGeneralFlagOn(profile, UIPANELS_GAME_FLAGS[i], false) then
                return true
            end
        end
        return false
    end,
    Blizzard_ActionBar = function(profile)
        return IsGeneralFlagOn(profile, "skinStatusTrackingBars", true)
    end,
    Blizzard_OverrideActionBar            = "skinOverrideActionBar",
    Blizzard_GameMenu = function(profile)
        return IsGeneralFlagOn(profile, "skinGameMenu", false)
            or IsGeneralFlagOn(profile, "addQUIButton", true)
            or IsGeneralFlagOn(profile, "addEditModeButton", true)
    end,
    Blizzard_BNet = function(profile)
        return IsGeneralFlagOn(profile, "skinAlerts", false)
            or IsGeneralFlagOn(profile, "controlAlertAnchors", false)
    end,
}

SkinDispatcher.BLIZZARD_ADDON_GATES = BLIZZARD_ADDON_GATES

-- Blizzard LoadOnDemand:1 addons whose skinners live in QUI_SkinningPanels.
-- Verified against Retail and Forever Blizzard TOCs: startup-loaded/eager
-- Blizzard addons (UIPanels_Game, WorldMap, MailFrame, TokenUI, Statistics,
-- SocialUI, QuickJoin, RaidFrame, RecentAllies, RecruitAFriend, AddFriend,
-- Communities, GroupFinder, MirrorTimer, StableUI, PVPMatch,
-- DelvesCompanionConfiguration) are NEVER listed here — they use
-- PRELOADED_PANEL_FRAMES OnShow triggers so ~900 KB stays unloaded at login.
local LOD_PANEL_ADDONS = {
    Blizzard_AchievementUI             = BLIZZARD_ADDON_GATES.Blizzard_AchievementUI,
    Blizzard_AuctionHouseUI            = BLIZZARD_ADDON_GATES.Blizzard_AuctionHouseUI,
    Blizzard_Professions               = BLIZZARD_ADDON_GATES.Blizzard_Professions,
    Blizzard_ProfessionsBook           = BLIZZARD_ADDON_GATES.Blizzard_ProfessionsBook,
    Blizzard_ProfessionsCustomerOrders = BLIZZARD_ADDON_GATES.Blizzard_ProfessionsCustomerOrders,
    Blizzard_WeeklyRewards             = BLIZZARD_ADDON_GATES.Blizzard_WeeklyRewards,
    Blizzard_DelvesDifficultyPicker    = BLIZZARD_ADDON_GATES.Blizzard_DelvesDifficultyPicker,
    Blizzard_PlayerSpells              = BLIZZARD_ADDON_GATES.Blizzard_PlayerSpells,
    Blizzard_EncounterJournal          = BLIZZARD_ADDON_GATES.Blizzard_EncounterJournal,
    Blizzard_Calendar                  = BLIZZARD_ADDON_GATES.Blizzard_Calendar,
    Blizzard_Collections               = BLIZZARD_ADDON_GATES.Blizzard_Collections,
    Blizzard_GuildBankUI               = BLIZZARD_ADDON_GATES.Blizzard_GuildBankUI,
    Blizzard_TrainerUI                 = BLIZZARD_ADDON_GATES.Blizzard_TrainerUI,
    Blizzard_MacroUI                   = BLIZZARD_ADDON_GATES.Blizzard_MacroUI,
    Blizzard_LegacySystem              = BLIZZARD_ADDON_GATES.Blizzard_LegacySystem,
    Blizzard_ItemUpgradeUI             = BLIZZARD_ADDON_GATES.Blizzard_ItemUpgradeUI,
    Blizzard_ItemSocketingUI           = BLIZZARD_ADDON_GATES.Blizzard_ItemSocketingUI,
    Blizzard_FlightMap                 = BLIZZARD_ADDON_GATES.Blizzard_FlightMap,
    Blizzard_PVPUI                     = BLIZZARD_ADDON_GATES.Blizzard_PVPUI,
    Blizzard_RaidUI                    = BLIZZARD_ADDON_GATES.Blizzard_RaidUI,
    Blizzard_GroupFinder_VanillaStyle  = BLIZZARD_ADDON_GATES.Blizzard_GroupFinder_VanillaStyle,
    Blizzard_ChallengesUI              = BLIZZARD_ADDON_GATES.Blizzard_ChallengesUI,
    Blizzard_InspectUI                 = BLIZZARD_ADDON_GATES.Blizzard_InspectUI,
}

local PRELOADED_PANEL_FRAMES = {
    { frame = "CharacterFrame",                    gate = BLIZZARD_ADDON_GATES.Blizzard_CharacterFrame },
    { frame = "TokenFrame",                        gate = "skinCharacterFrame" },
    { frame = "MailFrame",                         gate = "skinMail" },
    { frame = "WorldMapFrame",                     gate = "skinWorldMap" },
    { frame = "FriendsFrame",                      gate = "skinFriends" },
    { frame = "SocialUIFrame",                     gate = "skinFriends" },
    { frame = "RecruitAFriendRewardsFrame",        gate = "skinFriends" },
    { frame = "RecruitAFriendRecruitmentFrame",    gate = "skinFriends" },
    { frame = "AddFriendFrame",                    gate = "skinFriends", foreverOnly = true },
    { frame = "CommunitiesFrame",                  gate = "skinCommunities" },
    { frame = "DelvesCompanionConfigurationFrame", gate = "skinDelves" },
    { frame = "PVPMatchScoreboard",                gate = "skinPVPMatch" },
    { frame = "PVPMatchResults",                   gate = "skinPVPMatch" },
    { frame = "PetStableFrame",                    gate = "skinStable" },
    { frame = "StableFrame",                       gate = "skinStable" },
    { frame = "BankFrame",                         gate = "skinBank" },
    { frame = "MerchantFrame",                     gate = "skinMerchant" },
    { frame = "GossipFrame",                       gate = "skinGossip" },
    { frame = "QuestFrame",                        gate = "skinQuest" },
    { frame = "DressUpFrame",                      gate = "skinDressUp" },
    { frame = "TradeFrame",                        gate = "skinTrade" },
    { frame = "TabardFrame",                       gate = "skinTabard" },
    { frame = "GuildRegistrarFrame",               gate = "skinGuildRegistrar" },
    { frame = "PetitionFrame",                     gate = "skinGuildRegistrar" },
    { frame = "TaxiFrame",                         gate = "skinFlightMap" },
    { frame = "GearManagerPopupFrame",             gate = "skinCharacterFrame" },
    { frame = "PVEFrame",                          gate = "skinInstanceFrames" },
    { frame = "LFGParentFrame",                    gate = "skinInstanceFrames" },
    { frame = "MirrorTimer1",                      gate = "skinMirrorTimers" },
    { frame = "MirrorTimer2",                      gate = "skinMirrorTimers" },
    { frame = "MirrorTimer3",                      gate = "skinMirrorTimers" },
    { frame = "StackSplitFrame",                   gate = { "skinMerchant", "skinStaticPopups" }, foreverOnly = true },
}

SkinDispatcher.LOD_PANEL_ADDONS = LOD_PANEL_ADDONS
SkinDispatcher.PRELOADED_PANEL_FRAMES = PRELOADED_PANEL_FRAMES

-- State
local activated = false
local eventFrame = nil
local isListeningAddonLoaded = false
local isListeningEnteringWorld = false
local profileCallbacksHooked = false
local panelAddonLoaded = false
local panelAddonLoading = false

local entriesByAddon = {}       -- [addonName] = { entry, ... }
local allEntries = {}           -- ordered list of all entries
local globalAddonListeners = {} -- [key] = callback(addonName)
local hudActivators = {}        -- [key] = fn(masterEnabled)
local hudActivatorOrder = {}    -- deterministic invocation order
local lazyRefreshes = {}        -- [name] = { def = def, addons = { ... }, isLoaded = fn }
local lazyRefreshOrder = {}     -- ordered names for deterministic refresh
local loadedAddons = {}         -- [addonName] = true AFTER at least one callback initialized
local seenLoadedAddons = {}     -- [addonName] = true once observed loaded by WoW
local loadedSkinners = {}       -- [skinnerKey] = true AFTER callback initialized
local pendingCombatKeys = {}    -- [combatKey] = true while queued in combat
local pendingLoadCallbacks = {} -- [addonName] = { cb, ... }
local pendingLoadValidators = {} -- [addonName] = { fn, ... }
local pendingPanelLoadGates = {} -- gates requesting QUI_SkinningPanels while deferred in combat
local registryRefreshRegistered = false

local function IsMasterSkinningEnabled()
    if ns.IsSkinningEnabled then
        return ns.IsSkinningEnabled()
    end
    local profile = GetProfile()
    if not (profile and profile.skinning) then return true end
    return profile.skinning.enabled ~= false
end

local function EvaluateSettingGate(gate, profile)
    if SkinBase and SkinBase.EvaluateSettingGate then
        return SkinBase.EvaluateSettingGate(gate, profile)
    end
    if gate == nil then return true end
    local gateType = type(gate)
    if gateType == "function" then
        return gate(profile) and true or false
    elseif gateType == "string" then
        return IsGeneralFlagOn(profile, gate, false)
    elseif gateType == "table" then
        if type(gate.key) == "string" then
            return IsGeneralFlagOn(profile, gate.key, gate.defaultOn == true)
        end
        for i = 1, #gate do
            if EvaluateSettingGate(gate[i], profile) then
                return true
            end
        end
        return false
    end
    return true
end

local function IsEntryEnabled(entry)
    if entry.gateSkinning ~= false and not IsMasterSkinningEnabled() then
        return false
    end
    local profile = GetProfile()
    if not profile then
        return true
    end
    local gate = entry.settingKey
    if gate == nil then
        gate = BLIZZARD_ADDON_GATES[entry.addonName]
    end
    return EvaluateSettingGate(gate, profile)
end

local function IsPanelAddonLoaded()
    if panelAddonLoaded then return true end
    if SkinBase and SkinBase.IsAddOnFullyLoaded and SkinBase.IsAddOnFullyLoaded(PANEL_ADDON_NAME) then
        panelAddonLoaded = true
        return true
    end
    return false
end

local function HasWaitingEntries(ungatedOnly)
    for addonName, list in pairs(entriesByAddon) do
        if not seenLoadedAddons[addonName] then
            for i = 1, #list do
                local entry = list[i]
                if not entry.fired then
                    if not ungatedOnly or entry.gateSkinning == false then
                        return true
                    end
                end
            end
        end
    end
    return false
end

local function HasGlobalListeners()
    return next(globalAddonListeners) ~= nil
end

local function HasEnabledLodPanelTriggers()
    if IsPanelAddonLoaded() then return false end
    local profile = GetProfile()
    for _, gate in pairs(LOD_PANEL_ADDONS) do
        if not profile or EvaluateSettingGate(gate, profile) then
            return true
        end
    end
    return false
end

local function EnsureEventFrame()
    if eventFrame then return eventFrame end
    if not CreateFrame then return nil end
    eventFrame = CreateFrame("Frame")
    eventFrame:SetScript("OnEvent", function(self, event, arg1)
        if event == "ADDON_LOADED" then
            SkinDispatcher:_HandleAddonLoaded(arg1)
        elseif event == "PLAYER_ENTERING_WORLD" then
            if isListeningEnteringWorld then
                self:UnregisterEvent("PLAYER_ENTERING_WORLD")
                isListeningEnteringWorld = false
            end
            SkinDispatcher:SyncState()
        end
    end)
    return eventFrame
end

local function UpdateAddonLoadedRegistration()
    local masterOn = IsMasterSkinningEnabled()
    local needForSkinning = activated and masterOn
        and (HasWaitingEntries(false) or HasGlobalListeners() or HasEnabledLodPanelTriggers())
    local needForUngated = activated and HasWaitingEntries(true)
    local shouldListen = needForSkinning or needForUngated

    if shouldListen then
        local frame = EnsureEventFrame()
        if frame and not isListeningAddonLoaded then
            frame:RegisterEvent("ADDON_LOADED")
            isListeningAddonLoaded = true
        end
    elseif eventFrame and isListeningAddonLoaded then
        eventFrame:UnregisterEvent("ADDON_LOADED")
        isListeningAddonLoaded = false
    end
end

local DispatchEntry

local function ExecuteEntry(entry)
    if entry.fired then return end
    if not IsEntryEnabled(entry) then return end
    if entry.deferInCombat and InCombatLockdown and InCombatLockdown() then
        DispatchEntry(entry)
        return
    end

    entry.fired = true

    local function run()
        if not IsEntryEnabled(entry) then
            entry.fired = false
            UpdateAddonLoadedRegistration()
            return
        end
        if entry.deferInCombat and InCombatLockdown and InCombatLockdown() then
            entry.fired = false
            DispatchEntry(entry)
            return
        end
        local ok, result = SafeDispatch(entry.callback, entry.addonName)
        if ok and result == false then
            entry.fired = false
            UpdateAddonLoadedRegistration()
            return
        end
        if ok then
            entry.initialized = true
            loadedAddons[entry.addonName] = true
            if entry.skinnerKey then
                loadedSkinners[entry.skinnerKey] = true
            end
        end
    end

    local delay = entry.delay or 0
    if ns.RunAfterFirstFrame then
        ns.RunAfterFirstFrame(run, delay)
    elseif delay > 0 and C_Timer and C_Timer.After then
        C_Timer.After(delay, run)
    else
        run()
    end
end

DispatchEntry = function(entry)
    if entry.fired then return end
    if not IsEntryEnabled(entry) then return end

    if entry.deferInCombat and InCombatLockdown and InCombatLockdown() then
        local combatKey = entry.combatKey or entry
        pendingCombatKeys[combatKey] = true
        SkinBase.DeferOutOfCombat(combatKey, function()
            pendingCombatKeys[combatKey] = nil
            ExecuteEntry(entry)
            UpdateAddonLoadedRegistration()
        end)
        return
    end

    ExecuteEntry(entry)
end

local function HasAnyPendingPanelGateEnabled()
    if #pendingPanelLoadGates == 0 then return true end
    local profile = GetProfile()
    if not profile then return true end
    for i = 1, #pendingPanelLoadGates do
        if EvaluateSettingGate(pendingPanelLoadGates[i], profile) then
            return true
        end
    end
    return false
end

local function EnsurePanelAddOnLoaded(triggerGate)
    if IsPanelAddonLoaded() then return end
    if not IsMasterSkinningEnabled() then return end
    if not (C_AddOns and C_AddOns.LoadAddOn) then return end
    if triggerGate ~= nil then
        pendingPanelLoadGates[#pendingPanelLoadGates + 1] = triggerGate
    end
    if panelAddonLoading then return end
    panelAddonLoading = true
    SkinDispatcher:SafeLoadAddOn(PANEL_ADDON_NAME, function(loaded)
        panelAddonLoading = false
        for i = #pendingPanelLoadGates, 1, -1 do
            pendingPanelLoadGates[i] = nil
        end
        if loaded then
            panelAddonLoaded = true
            SkinDispatcher:SyncState()
        end
    end, HasAnyPendingPanelGateEnabled)
end

local function IsFrameShownSafe(frame)
    if not frame or type(frame.IsShown) ~= "function" then return false end
    local ok, shown = ns.SafeCallMethod("secret-probe", frame, "IsShown")
    if not ok or Helpers.IsSecretValue(shown) then return false end
    return shown == true
end

local function AttachPreloadedPanelTrigger(frame, gate)
    if not frame then return end
    if IsFrameShownSafe(frame) then
        EnsurePanelAddOnLoaded(gate)
    end
    if frame.HookScript and not SkinBase.GetFrameData(frame, "quiPanelLodHook") then
        SkinBase.SetFrameData(frame, "quiPanelLodHook", true)
        frame:HookScript("OnShow", function()
            if IsPanelAddonLoaded() then return end
            if not IsMasterSkinningEnabled() then return end
            local curProfile = GetProfile()
            if curProfile and not EvaluateSettingGate(gate, curProfile) then return end
            EnsurePanelAddOnLoaded(gate)
        end)
    end
end

local function AttachPreloadedPanelTriggers()
    if IsPanelAddonLoaded() or not IsMasterSkinningEnabled() then return end
    local profile = GetProfile()
    local isForever = ns.Client and ns.Client.isForever or false
    local inCombat = type(InCombatLockdown) == "function" and InCombatLockdown()

    if inCombat then
        -- Never install HookScript on Blizzard frames during combat lockdown;
        -- still queue any already-shown panel's gate for post-combat LoadAddOn.
        for i = 1, #PRELOADED_PANEL_FRAMES do
            local spec = PRELOADED_PANEL_FRAMES[i]
            if (not spec.foreverOnly or isForever) and (not profile or EvaluateSettingGate(spec.gate, profile)) then
                if IsFrameShownSafe(_G[spec.frame]) then
                    EnsurePanelAddOnLoaded(spec.gate)
                end
            end
        end
        if SkinBase.DeferOutOfCombat then
            SkinBase.DeferOutOfCombat("preloadedPanelTriggers", AttachPreloadedPanelTriggers)
        end
        return
    end

    for i = 1, #PRELOADED_PANEL_FRAMES do
        local spec = PRELOADED_PANEL_FRAMES[i]
        if (not spec.foreverOnly or isForever) and (not profile or EvaluateSettingGate(spec.gate, profile)) then
            AttachPreloadedPanelTrigger(_G[spec.frame], spec.gate)
            if IsPanelAddonLoaded() then return end
        end
    end

    -- Retail mirror timer bars live under MirrorTimerContainer.mirrorTimers
    -- and stay hidden until breath/fatigue begins.
    if not profile or EvaluateSettingGate("skinMirrorTimers", profile) then
        local container = _G.MirrorTimerContainer
        local timers = container and container.mirrorTimers
        if type(timers) == "table" then
            for i = 1, #timers do
                AttachPreloadedPanelTrigger(timers[i], "skinMirrorTimers")
                if IsPanelAddonLoaded() then return end
            end
        end
    end
end

function SkinDispatcher:_HandleAddonLoaded(addonName)
    if not addonName then return end
    seenLoadedAddons[addonName] = true
    if addonName == PANEL_ADDON_NAME then
        panelAddonLoaded = true
        panelAddonLoading = false
    end

    local masterOn = IsMasterSkinningEnabled()

    -- Trigger on-demand loading of QUI_SkinningPanels when an enabled Blizzard
    -- LoD panel addon loads.
    if masterOn and not IsPanelAddonLoaded() then
        local panelGate = LOD_PANEL_ADDONS[addonName]
        if panelGate ~= nil then
            local profile = GetProfile()
            if not profile or EvaluateSettingGate(panelGate, profile) then
                EnsurePanelAddOnLoaded(panelGate)
            end
        end
    end

    local list = entriesByAddon[addonName]
    if list then
        for i = 1, #list do
            local entry = list[i]
            if masterOn or entry.gateSkinning == false then
                DispatchEntry(entry)
            end
        end
    end

    if masterOn then
        for _, listener in pairs(globalAddonListeners) do
            SafeDispatch(listener, addonName)
        end
    end

    UpdateAddonLoadedRegistration()
end

function SkinDispatcher:RegisterAddonCallback(addonName, callback, delay, opts)
    if type(addonName) ~= "string" or type(callback) ~= "function" then return end

    local deferInCombat
    if opts and opts.deferInCombat ~= nil then
        deferInCombat = opts.deferInCombat == true
    else
        deferInCombat = BLIZZARD_ADDON_GATES[addonName] ~= nil
    end

    local gateSkinning
    if opts and opts.gateSkinning ~= nil then
        gateSkinning = opts.gateSkinning ~= false
    else
        gateSkinning = not UNGATED_ADDONS[addonName]
    end

    local entry = {
        addonName = addonName,
        callback = callback,
        delay = delay or 0,
        settingKey = opts and opts.settingKey or nil,
        deferInCombat = deferInCombat,
        gateSkinning = gateSkinning,
        skinnerKey = opts and opts.skinnerKey or nil,
        combatKey = opts and opts.combatKey or nil,
        fired = false,
        initialized = false,
    }

    local list = entriesByAddon[addonName]
    if not list then
        list = {}
        entriesByAddon[addonName] = list
    end
    list[#list + 1] = entry
    allEntries[#allEntries + 1] = entry

    if activated then
        if (IsMasterSkinningEnabled() or entry.gateSkinning == false)
            and (seenLoadedAddons[addonName] or SkinBase.IsAddOnFullyLoaded(addonName)) then
            seenLoadedAddons[addonName] = true
            DispatchEntry(entry)
        end
        UpdateAddonLoadedRegistration()
    end
end

function SkinDispatcher:RegisterGlobalAddonListener(key, callback)
    if not key or type(callback) ~= "function" then return end
    globalAddonListeners[key] = callback
    UpdateAddonLoadedRegistration()
end

function SkinDispatcher:UnregisterGlobalAddonListener(key)
    if not key then return end
    globalAddonListeners[key] = nil
    UpdateAddonLoadedRegistration()
end

function SkinDispatcher:RegisterHudActivator(key, fn)
    if not key or type(fn) ~= "function" then return end
    if not hudActivators[key] then
        hudActivatorOrder[#hudActivatorOrder + 1] = key
    end
    hudActivators[key] = fn
    if activated then
        SafeDispatch(fn, IsMasterSkinningEnabled())
    end
end

local function EnsureRegistryRefreshHook()
    if registryRefreshRegistered or not ns.Registry then return end
    registryRefreshRegistered = true
    ns.Registry:Register("skinningPanelRefresh", {
        refresh = function()
            SkinDispatcher:RefreshLoadedSkinners()
        end,
        priority = 80,
        group = "skinning",
        importCategories = { "skinning", "theme" },
    })
end

local REFRESH_SETTING_GATES = {
    skinCharacter = "skinCharacterFrame",
    skinPetition = "skinGuildRegistrar",
    skinInspectFrame = { key = "skinInspectFrame", defaultOn = true },
}

local function IsLazyRefreshEnabled(item, profile)
    if not profile then return true end
    local gate = item.settingKey or REFRESH_SETTING_GATES[item.name]
    if gate ~= nil then
        return EvaluateSettingGate(gate, profile)
    end
    if type(item.name) == "string" and item.name:sub(1, 4) == "skin" then
        return IsGeneralFlagOn(profile, item.name, false)
    end
    return true
end

function SkinDispatcher:RegisterLazyRefresh(name, def, opts)
    if not name or type(def) ~= "table" or type(def.refresh) ~= "function" then return end

    EnsureRegistryRefreshHook()

    local addons = opts and opts.addons or nil
    if type(addons) == "string" then
        addons = { addons }
    end

    if not lazyRefreshes[name] then
        lazyRefreshOrder[#lazyRefreshOrder + 1] = name
    end
    lazyRefreshes[name] = {
        name = name,
        def = def,
        addons = addons,
        skinnerKey = opts and opts.skinnerKey or name,
        settingKey = opts and opts.settingKey or nil,
        isLoaded = opts and opts.isLoaded or nil,
    }
end

local function IsLazyRefreshLoaded(item)
    -- When an authoritative frame-state predicate is provided, honor it
    -- directly instead of assuming addon dispatch implies skinned state.
    if type(item.isLoaded) == "function" then
        local ok, loaded = SafeDispatch(item.isLoaded)
        return (ok and loaded) and true or false
    end
    if loadedSkinners[item.skinnerKey] or loadedSkinners[item.name] then
        return true
    end
    if item.addons then
        for i = 1, #item.addons do
            if loadedAddons[item.addons[i]] then
                return true
            end
        end
    end
    return false
end

function SkinDispatcher:RefreshLoadedSkinners()
    if not IsMasterSkinningEnabled() then return 0 end
    local profile = GetProfile()
    local refreshed = 0
    for i = 1, #lazyRefreshOrder do
        local name = lazyRefreshOrder[i]
        local item = lazyRefreshes[name]
        if item and IsLazyRefreshEnabled(item, profile) and IsLazyRefreshLoaded(item) then
            SafeDispatch(item.def.refresh)
            refreshed = refreshed + 1
        end
    end
    return refreshed
end

function SkinDispatcher:RegisterAddonSkinner(key, spec)
    if type(key) ~= "string" or type(spec) ~= "table" then return end

    local addons = spec.addons
    if type(addons) == "string" then
        addons = { addons }
    end

    if type(addons) == "table" and type(spec.init) == "function" then
        for i = 1, #addons do
            local addonName = addons[i]
            self:RegisterAddonCallback(addonName, spec.init, spec.delay or 0, {
                settingKey = spec.settingKey,
                deferInCombat = spec.deferInCombat,
                gateSkinning = spec.gateSkinning,
                skinnerKey = key,
                combatKey = key .. ":" .. addonName,
            })
        end
    end

    if type(spec.refresh) == "function" then
        self:RegisterLazyRefresh(spec.registryName or key, {
            refresh = spec.refresh,
            priority = spec.priority or 80,
            group = spec.group or "skinning",
            importCategories = spec.importCategories or { "skinning", "theme" },
        }, {
            addons = addons,
            skinnerKey = key,
            settingKey = spec.settingKey,
            isLoaded = spec.isLoaded,
        })
    end
end

local function InvokePendingLoadCallbacks(addonName, ok)
    local callbacks = pendingLoadCallbacks[addonName]
    pendingLoadCallbacks[addonName] = nil
    pendingLoadValidators[addonName] = nil
    if not callbacks then return end
    for i = 1, #callbacks do
        SafeDispatch(callbacks[i], ok)
    end
end

local function ShouldProceedWithLoad(addonName)
    local validators = pendingLoadValidators[addonName]
    if not validators or #validators == 0 then return true end
    for i = 1, #validators do
        local ok, allowed = SafeDispatch(validators[i])
        if ok and allowed then
            return true
        end
    end
    return false
end

local function ForgetQueuedLoad(combatKey)
    pendingCombatKeys[combatKey] = nil
    ns.CombatQueue.Cancel(combatKey)
end

function SkinDispatcher:SafeLoadAddOn(addonName, onReady, shouldLoadFn)
    if type(addonName) ~= "string" then return false end
    local combatKey = "loadAddOn:" .. addonName
    if SkinBase.IsAddOnFullyLoaded(addonName) then
        -- Somebody else loaded it while earlier callers still wait for theirs.
        ForgetQueuedLoad(combatKey)
        InvokePendingLoadCallbacks(addonName, true)
        if type(onReady) == "function" then SafeDispatch(onReady, true) end
        return true
    end

    if type(onReady) == "function" then
        local list = pendingLoadCallbacks[addonName]
        if not list then
            list = {}
            pendingLoadCallbacks[addonName] = list
        end
        list[#list + 1] = onReady
    end

    if type(shouldLoadFn) == "function" then
        local vlist = pendingLoadValidators[addonName]
        if not vlist then
            vlist = {}
            pendingLoadValidators[addonName] = vlist
        end
        vlist[#vlist + 1] = shouldLoadFn
    end

    local function doLoad()
        if InCombatLockdown and InCombatLockdown() then
            pendingCombatKeys[combatKey] = true
            SkinBase.DeferOutOfCombat(combatKey, doLoad)
            return
        end
        ForgetQueuedLoad(combatKey)
        -- Loaded is loaded, whoever did it and whatever the validators say by now.
        local ok = SkinBase.IsAddOnFullyLoaded(addonName)
        if not ok and IsMasterSkinningEnabled() and ShouldProceedWithLoad(addonName) then
            ok = C_AddOns and C_AddOns.LoadAddOn and C_AddOns.LoadAddOn(addonName)
        end
        InvokePendingLoadCallbacks(addonName, ok and true or false)
    end

    if InCombatLockdown and InCombatLockdown() then
        if not pendingCombatKeys[combatKey] then doLoad() end
        return false
    end

    doLoad()
    return SkinBase.IsAddOnFullyLoaded(addonName)
end

local function HookProfileCallbacks()
    if profileCallbacksHooked then return end
    local core = GetCore and GetCore() or ns.Addon
    local db = (core and core.db) or (_G.QUI and _G.QUI.db)
    if db and type(db.RegisterCallback) == "function" then
        profileCallbacksHooked = true
        local syncToken = {}
        db.RegisterCallback(syncToken, "OnProfileChanged", function() SkinDispatcher:SyncState() end)
        db.RegisterCallback(syncToken, "OnProfileCopied", function() SkinDispatcher:SyncState() end)
        db.RegisterCallback(syncToken, "OnProfileReset", function() SkinDispatcher:SyncState() end)
    end
end

function SkinDispatcher:SyncState()
    activated = true
    HookProfileCallbacks()

    local masterOn = IsMasterSkinningEnabled()

    -- Synchronize HUD lifecycles (e.g. StatusTracking, OverrideActionBar,
    -- Tooltips, Popups) across disabled login, live toggle, and profile swaps.
    for i = 1, #hudActivatorOrder do
        local fn = hudActivators[hudActivatorOrder[i]]
        if fn then
            SafeDispatch(fn, masterOn)
        end
    end

    -- Catch up any already-loaded Blizzard addons. Ungated entries (e.g.
    -- Underlight Angler, GameMenu custom buttons) always run even when master
    -- skinning is disabled.
    for i = 1, #allEntries do
        local entry = allEntries[i]
        if not entry.fired and (masterOn or entry.gateSkinning == false) then
            local addonName = entry.addonName
            if seenLoadedAddons[addonName] or SkinBase.IsAddOnFullyLoaded(addonName) then
                seenLoadedAddons[addonName] = true
                DispatchEntry(entry)
            end
        end
    end

    if masterOn and not IsPanelAddonLoaded() then
        -- /reload catch-up: record EVERY enabled already-loaded Blizzard LoD
        -- panel addon so disabling one during combat does not drop another
        -- eligible panel waiting for PLAYER_REGEN_ENABLED.
        local profile = GetProfile()
        for addonName, gate in pairs(LOD_PANEL_ADDONS) do
            if (seenLoadedAddons[addonName] or SkinBase.IsAddOnFullyLoaded(addonName))
                and (not profile or EvaluateSettingGate(gate, profile)) then
                seenLoadedAddons[addonName] = true
                EnsurePanelAddOnLoaded(gate)
                if IsPanelAddonLoaded() then break end
            end
        end
        if not IsPanelAddonLoaded() then
            AttachPreloadedPanelTriggers()
        end
    end

    if masterOn and SkinBase.FlushDeferredShown then
        SkinBase.FlushDeferredShown()
    end

    UpdateAddonLoadedRegistration()
end

function SkinDispatcher:Activate()
    if not activated then
        activated = true
    end
    self:SyncState()
    if not isListeningEnteringWorld then
        local frame = EnsureEventFrame()
        if frame then
            frame:RegisterEvent("PLAYER_ENTERING_WORLD")
            isListeningEnteringWorld = true
        end
    end
end

function SkinDispatcher:IsSkinnerLoaded(key)
    return loadedSkinners[key] == true or loadedAddons[key] == true
end

function SkinDispatcher:IsAddonDispatched(addonName)
    return loadedAddons[addonName] == true
end

function SkinDispatcher:IsPanelAddonLoaded()
    return IsPanelAddonLoaded()
end

function SkinDispatcher:GetStats()
    local pendingCombatCount = 0
    for _ in pairs(pendingCombatKeys) do
        pendingCombatCount = pendingCombatCount + 1
    end
    local loadedCount = 0
    for _ in pairs(loadedAddons) do
        loadedCount = loadedCount + 1
    end
    local waitingCount = 0
    for i = 1, #allEntries do
        if not allEntries[i].fired then
            waitingCount = waitingCount + 1
        end
    end
    return {
        activated = activated,
        listeningAddonLoaded = isListeningAddonLoaded,
        panelAddonLoaded = IsPanelAddonLoaded(),
        totalEntries = #allEntries,
        waitingEntries = waitingCount,
        loadedAddons = loadedCount,
        loadedAddonsCount = loadedCount,
        lazyRefreshes = #lazyRefreshOrder,
        pendingCombat = pendingCombatCount,
        pendingCombatCount = pendingCombatCount,
    }
end

-- Subscribe to the Modules-page live skinning and character toggles (if core/modules.lua is loaded).
if ns.QUI_Modules and type(ns.QUI_Modules.Subscribe) == "function" then
    ns.QUI_Modules:Subscribe("moduleFlag_skinning", function()
        SkinDispatcher:SyncState()
    end)
    ns.QUI_Modules:Subscribe("character", function()
        SkinDispatcher:SyncState()
    end)
end

-- Activate once DB is initialized (after core/main.lua OnInitialize finishes).
if ns.WhenLoggedIn then
    ns.WhenLoggedIn(function()
        SkinDispatcher:Activate()
    end)
end
