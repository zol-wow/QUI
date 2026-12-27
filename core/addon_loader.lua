local ADDON_NAME, ns = ...

-- luacheck: globals SLASH_QUIANGLER1 SLASH_QUIANGLER2 SLASH_QUIBAGS1 SLASH_QUI_DM_RESET1 SLASH_QUI_DM_PERF1

local issecretvalue = _G.issecretvalue
local ANGLER_ADDON = "QUI_UnderlightAnglerHelper"
local ANGLER_STANDALONE_ADDON = "UnderlightAnglerUI"
local BAGS_ADDON = "QUI_Bags"
local DAMAGE_METER_ADDON = "QUI_DamageMeter"

local AddonLoader = {}
ns.AddonLoader = AddonLoader

function AddonLoader.GetProfile()
    return QUI and QUI.db and QUI.db.profile
end

function AddonLoader.IsModuleAddonEnabled(folder)
    if not (C_AddOns and C_AddOns.GetAddOnEnableState) then return true end
    local guid = UnitGUID and UnitGUID("player")
    if issecretvalue and issecretvalue(guid) then
        guid = nil -- @secret-policy: reject-secret-value (aggregate-query fallback)
    end
    if guid then
        local state = C_AddOns.GetAddOnEnableState(folder, guid)
        local all = Enum and Enum.AddOnEnableState and Enum.AddOnEnableState.All or 2
        return state == all
    end
    local state = C_AddOns.GetAddOnEnableState(folder)
    return (tonumber(state) or 0) > 0
end

function AddonLoader.IsModuleLoaded(folder)
    if not (C_AddOns and C_AddOns.IsAddOnLoaded) then return false end
    local loadedOrLoading = C_AddOns.IsAddOnLoaded(folder)
    return loadedOrLoading == true
end

local function ReadProfileFlag(profile, flagPath, defaultValue)
    local node = profile
    for i = 1, #flagPath do
        if type(node) ~= "table" then return defaultValue ~= false end
        node = node[flagPath[i]]
    end
    if node == nil then
        return defaultValue ~= false
    end
    return node ~= false
end

local function FindManifestEntry(folder)
    for _, entry in ipairs(ns.AddonManifest or {}) do
        if entry.folder == folder then
            return entry
        end
    end
    return nil
end

function AddonLoader.IsEagerLoadAllowedByPolicy(entry, profile)
    if type(entry) ~= "table" then return true end
    if entry.loadPolicy == "profile" then
        if not profile then return true end
        if type(entry.profileFlags) == "table" and #entry.profileFlags > 0 then
            for i = 1, #entry.profileFlags do
                if ReadProfileFlag(profile, entry.profileFlags[i], false) then
                    return true
                end
            end
            return false
        end
        if not entry.legacyFlag then return true end
        return ReadProfileFlag(profile, entry.legacyFlag, entry.defaultEnabled ~= false)
    elseif entry.loadPolicy == "context" then
        if entry.folder == ANGLER_ADDON then
            return AddonLoader.IsModuleLoaded("Blizzard_ArtifactUI")
        end
        return true
    end
    return true
end

local function GetAnchorRevision()
    local anchoring = ns.QUI_Anchoring
    if type(anchoring) ~= "table" then return nil end
    if type(anchoring.GetAnchorRegistrationRevision) == "function" then
        return anchoring:GetAnchorRegistrationRevision()
    end
    if type(anchoring._anchorRegistrationRev) == "number" then
        return anchoring._anchorRegistrationRev
    end
    return nil
end

local function DidRegisterNewAnchorTargets(revBefore)
    if revBefore == nil then return true end
    local revAfter = GetAnchorRevision()
    if revAfter == nil then return true end
    return revAfter ~= revBefore
end

-- Modules index their settings unguarded, but a partial import can omit them. An
-- addon loads all of its sections, so the disabled ones are filled as well.
local function SeedAddonDefaults(entry)
    local db = entry and QUI and QUI.db
    local profile, defaults = db and db.profile, db and db.defaults and db.defaults.profile
    if not (profile and defaults) then return end
    for _, flag in ipairs(entry.profileFlags or { entry.legacyFlag }) do
        local key = flag[1]
        if defaults[key] then
            profile[key] = profile[key] or {}
            ns.Helpers.SeedMissingDefaults(profile[key], defaults[key])
        end
    end
end

local function LoadNow(folder)
    SeedAddonDefaults(FindManifestEntry(folder))
    local ok, reason = C_AddOns.LoadAddOn(folder)
    if ok then
        if ns.QUI_Modules then
            ns.QUI_Modules:NotifyChanged(folder)
        end
        local lm = ns.QUI_LayoutMode
        if lm and type(lm.EnforceGameplayVisibility) == "function" then
            if ns.SafeCall then
                ns.SafeCall("bulkhead", lm.EnforceGameplayVisibility, lm)
            else
                lm:EnforceGameplayVisibility()
            end
        end
    end
    return ok, reason
end

local function IsFolderEligibleNow(folder, applyLoadPolicy)
    if AddonLoader.IsModuleLoaded(folder) then return false end
    if C_AddOns.DoesAddOnExist and not C_AddOns.DoesAddOnExist(folder) then return false end
    if not AddonLoader.IsModuleAddonEnabled(folder) then return false end
    if applyLoadPolicy then
        local entry = FindManifestEntry(folder)
        local profile = AddonLoader.GetProfile()
        if not profile then return false end
        if entry and not AddonLoader.IsEagerLoadAllowedByPolicy(entry, profile) then
            return false
        end
    end
    return true
end

local function CollectEligibleLODFolders(includeLate, applyLoadPolicy)
    local queue = {}
    local profile = applyLoadPolicy and AddonLoader.GetProfile() or nil
    for _, entry in ipairs(ns.AddonManifest or {}) do
        if entry.folder
            and entry.class == "lod"
            and (includeLate or not entry.lateLoad)
            and (not applyLoadPolicy or AddonLoader.IsEagerLoadAllowedByPolicy(entry, profile))
            and not AddonLoader.IsModuleLoaded(entry.folder)
            and (not C_AddOns.DoesAddOnExist or C_AddOns.DoesAddOnExist(entry.folder))
            and AddonLoader.IsModuleAddonEnabled(entry.folder) then
            queue[#queue + 1] = entry.folder
        end
    end
    return queue
end

local function ApplyAnchoringCatchUp()
    if ns.QUI_Anchoring then
        if ns.QUI_Anchoring.RegisterAllFrameTargets then
            ns.QUI_Anchoring:RegisterAllFrameTargets()
        end
        if ns.QUI_Anchoring.ApplyAllFrameAnchors then
            ns.QUI_Anchoring:ApplyAllFrameAnchors()
        end
    end
end

function AddonLoader.EnsureLoaded(selfOrFolder, maybeFolder)
    local folder = (selfOrFolder == AddonLoader) and maybeFolder or selfOrFolder
    if type(folder) ~= "string" or folder == "" then
        return false, "invalid"
    end
    if AddonLoader.IsModuleLoaded(folder) then
        return true
    end
    if not (C_AddOns and C_AddOns.LoadAddOn) then
        return false, "unavailable"
    end
    if C_AddOns.DoesAddOnExist and not C_AddOns.DoesAddOnExist(folder) then
        return false, "missing"
    end
    if not AddonLoader.IsModuleAddonEnabled(folder) then
        return false, "disabled"
    end
    if InCombatLockdown and InCombatLockdown() then
        return false, "combat"
    end
    local revBefore = GetAnchorRevision()
    local ok, reason = LoadNow(folder)
    if ok then
        if DidRegisterNewAnchorTargets(revBefore) then
            ApplyAnchoringCatchUp()
        end
        return true
    end
    return false, reason or "load_failed"
end

-- Unified resumable deferred load queue: merges overlapping LoadEnabledLODModules
-- and combat-deferred demand requests, preserves outstanding anchor-dirty state
-- across combat interruptions, and revalidates profile/addon eligibility right
-- before each LoadAddOn call.
local pendingQueue = {}
local pendingHead = 1
local pendingTail = 0
local pendingSet = {}
local pendingPolicyGated = {}
local pendingCallbacks = {}
local pendingDropCallbacks = {}
local pendingAnchorsDirty = false
local queueRunning = false
local waitingForRegen = false
local regenResumeFrame

local DrainPendingQueue
local InstallUnderlightAnglerTriggers

local function ArmRegenResume()
    if waitingForRegen then return end
    waitingForRegen = true
    if not regenResumeFrame and CreateFrame then
        regenResumeFrame = CreateFrame("Frame")
        regenResumeFrame:SetScript("OnEvent", function(self)
            self:UnregisterEvent("PLAYER_REGEN_ENABLED")
            waitingForRegen = false
            if C_Timer and C_Timer.After then
                queueRunning = true
                C_Timer.After(0, DrainPendingQueue)
            else
                DrainPendingQueue()
            end
        end)
    end
    if regenResumeFrame then
        regenResumeFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
    end
end

local function RunFolderCallbacks(folder)
    pendingDropCallbacks[folder] = nil
    local cbs = pendingCallbacks[folder]
    if not cbs then return end
    pendingCallbacks[folder] = nil
    for i = 1, #cbs do
        if ns.SafeCall then
            ns.SafeCall("bulkhead", cbs[i])
        else
            cbs[i]()
        end
    end
end

local function RunFolderDropCallbacks(folder)
    pendingCallbacks[folder] = nil
    local drops = pendingDropCallbacks[folder]
    if not drops then return end
    pendingDropCallbacks[folder] = nil
    for i = 1, #drops do
        if ns.SafeCall then
            ns.SafeCall("bulkhead", drops[i])
        else
            drops[i]()
        end
    end
end

DrainPendingQueue = function()
    if pendingHead > pendingTail then
        pendingQueue = {}
        pendingHead = 1
        pendingTail = 0
        if pendingAnchorsDirty then
            if InCombatLockdown and InCombatLockdown() then
                queueRunning = false
                ArmRegenResume()
                return
            end
            pendingAnchorsDirty = false
            ApplyAnchoringCatchUp()
        end
        queueRunning = false
        return
    end

    if InCombatLockdown and InCombatLockdown() then
        queueRunning = false
        ArmRegenResume()
        return
    end

    queueRunning = true
    local folder = pendingQueue[pendingHead]
    pendingQueue[pendingHead] = nil
    pendingHead = pendingHead + 1
    pendingSet[folder] = nil
    local policyGated = pendingPolicyGated[folder]
    pendingPolicyGated[folder] = nil

    if AddonLoader.IsModuleLoaded(folder) then
        RunFolderCallbacks(folder)
    elseif IsFolderEligibleNow(folder, policyGated) then
        local revBefore = GetAnchorRevision()
        if LoadNow(folder) then
            if DidRegisterNewAnchorTargets(revBefore) then
                pendingAnchorsDirty = true
            end
            RunFolderCallbacks(folder)
        else
            RunFolderDropCallbacks(folder)
        end
    else
        RunFolderDropCallbacks(folder)
    end

    if C_Timer and C_Timer.After then
        C_Timer.After(0, DrainPendingQueue)
    else
        DrainPendingQueue()
    end
end

function AddonLoader.QueueDeferredLoad(selfOrFolder, maybeFolder, onLoaded, policyGated, onDropped)
    local folder, cb, gated, dropCb
    if selfOrFolder == AddonLoader then
        folder, cb, gated, dropCb = maybeFolder, onLoaded, policyGated, onDropped
    else
        folder, cb, gated, dropCb = selfOrFolder, maybeFolder, onLoaded, policyGated
    end
    if type(folder) ~= "string" or folder == "" then return end
    if type(cb) == "function" then
        local list = pendingCallbacks[folder]
        if not list then
            list = {}
            pendingCallbacks[folder] = list
        end
        local exists = false
        for i = 1, #list do
            if list[i] == cb then
                exists = true
                break
            end
        end
        if not exists then
            list[#list + 1] = cb
        end
    end
    if type(dropCb) == "function" then
        local dlist = pendingDropCallbacks[folder]
        if not dlist then
            dlist = {}
            pendingDropCallbacks[folder] = dlist
        end
        local exists = false
        for i = 1, #dlist do
            if dlist[i] == dropCb then
                exists = true
                break
            end
        end
        if not exists then
            dlist[#dlist + 1] = dropCb
        end
    end
    if not pendingSet[folder] then
        pendingSet[folder] = true
        pendingPolicyGated[folder] = gated == true
        pendingTail = pendingTail + 1
        pendingQueue[pendingTail] = folder
    elseif not gated then
        -- An explicit demand request upgrades a policy-gated entry to unconditional.
        pendingPolicyGated[folder] = false
    end
    if not queueRunning and not waitingForRegen then
        if InCombatLockdown and InCombatLockdown() then
            ArmRegenResume()
        else
            DrainPendingQueue()
        end
    end
end

local function LoadEligibleLODModulesSyncOrDefer(includeLate, skipAnchoringCatchUp)
    if not AddonLoader.GetProfile() then return end
    local eligible = CollectEligibleLODFolders(includeLate, true)
    if #eligible == 0 then return end
    if InCombatLockdown and InCombatLockdown() then
        for i = 1, #eligible do
            AddonLoader:QueueDeferredLoad(eligible[i], nil, true)
        end
        return
    end
    for i = 1, #eligible do
        local folder = eligible[i]
        if not AddonLoader.IsModuleLoaded(folder) then
            local revBefore = GetAnchorRevision()
            if LoadNow(folder) and not skipAnchoringCatchUp and DidRegisterNewAnchorTargets(revBefore) then
                pendingAnchorsDirty = true
            end
        end
    end
    if pendingAnchorsDirty and not skipAnchoringCatchUp then
        pendingAnchorsDirty = false
        ApplyAnchoringCatchUp()
    end
end

function AddonLoader:LoadEnabledLODModulesEager(skipAnchoringCatchUp)
    LoadEligibleLODModulesSyncOrDefer(false, skipAnchoringCatchUp)
end

function AddonLoader:EnsureEligibleLODLoaded()
    local profile = AddonLoader.GetProfile()
    for _, entry in ipairs(ns.AddonManifest or {}) do
        if entry.class == "lod" and (AddonLoader.IsModuleLoaded(entry.folder)
            or AddonLoader.IsEagerLoadAllowedByPolicy(entry, profile)) then
            SeedAddonDefaults(entry)
        end
    end
    LoadEligibleLODModulesSyncOrDefer(true)
end

function AddonLoader:LoadEnabledLODModules()
    if not AddonLoader.GetProfile() then return end
    local eligible = CollectEligibleLODFolders(true, true)
    for i = 1, #eligible do
        local folder = eligible[i]
        if not pendingSet[folder] then
            pendingSet[folder] = true
            pendingPolicyGated[folder] = true
            pendingTail = pendingTail + 1
            pendingQueue[pendingTail] = folder
        end
    end
    if pendingHead <= pendingTail or pendingAnchorsDirty then
        if not queueRunning and not waitingForRegen then
            DrainPendingQueue()
        end
    end
end

local function GetDisabledDependency(folder)
    if not (C_AddOns and C_AddOns.GetAddOnDependencies) then return nil end
    local deps = { C_AddOns.GetAddOnDependencies(folder) }
    for _, dep in ipairs(deps) do
        if (not C_AddOns.DoesAddOnExist or C_AddOns.DoesAddOnExist(dep))
            and not AddonLoader.IsModuleAddonEnabled(dep) then
            return dep
        end
    end
    return nil
end

function AddonLoader.SetModuleAddonEnabled(folder, on)
    if C_AddOns.DoesAddOnExist and not C_AddOns.DoesAddOnExist(folder) then
        return "missing"
    end
    local entry = FindManifestEntry(folder)
    if on then
        C_AddOns.EnableAddOn(folder)
        if C_AddOns.SaveAddOns then C_AddOns.SaveAddOns() end
        if folder == ANGLER_ADDON and InstallUnderlightAnglerTriggers then
            InstallUnderlightAnglerTriggers()
        end
        if not AddonLoader.IsModuleLoaded(folder) then
            local dep = GetDisabledDependency(folder)
            if dep then return "depDisabled", dep end
        end
        if entry and entry.class == "lod" and not AddonLoader.IsModuleLoaded(folder) then
            if InCombatLockdown and InCombatLockdown() then
                local policyGated = entry.loadPolicy == "profile" and entry.legacyFlag ~= nil
                AddonLoader:QueueDeferredLoad(folder, nil, policyGated)
                return "reload"
            end
            local revBefore = GetAnchorRevision()
            if LoadNow(folder) then
                if DidRegisterNewAnchorTargets(revBefore) then
                    ApplyAnchoringCatchUp()
                end
                return "loaded"
            end
            return "reload"
        end
        return AddonLoader.IsModuleLoaded(folder) and "loaded" or "reload"
    end
    C_AddOns.DisableAddOn(folder)
    if C_AddOns.SaveAddOns then C_AddOns.SaveAddOns() end
    return "reload"
end

local anglerTriggerInstalled = false
local anglerArtifactPendingFrame

local function LoadAnglerForArtifactUI()
    if AddonLoader.IsModuleLoaded(ANGLER_ADDON) then return end
    if not AddonLoader.IsModuleAddonEnabled(ANGLER_ADDON) then return end
    if InCombatLockdown and InCombatLockdown() then
        if not anglerArtifactPendingFrame and CreateFrame then
            anglerArtifactPendingFrame = CreateFrame("Frame")
        end
        if anglerArtifactPendingFrame then
            anglerArtifactPendingFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
            anglerArtifactPendingFrame:SetScript("OnEvent", function(self)
                self:UnregisterEvent("PLAYER_REGEN_ENABLED")
                LoadAnglerForArtifactUI()
            end)
        end
        return
    end
    AddonLoader:EnsureLoaded(ANGLER_ADDON)
end

InstallUnderlightAnglerTriggers = function()
    if anglerTriggerInstalled then return end
    if C_AddOns and C_AddOns.DoesAddOnExist and not C_AddOns.DoesAddOnExist(ANGLER_ADDON) then
        return
    end
    if not AddonLoader.IsModuleAddonEnabled(ANGLER_ADDON) then
        return
    end
    anglerTriggerInstalled = true

    if ns.SkinBase and type(ns.SkinBase.OnAddOnLoaded) == "function" then
        ns.SkinBase.OnAddOnLoaded("Blizzard_ArtifactUI", LoadAnglerForArtifactUI)
    end

    if type(SlashCmdList) == "table" and not SlashCmdList["QUIANGLER"] then
        local standalone = C_AddOns
            and C_AddOns.DoesAddOnExist
            and C_AddOns.DoesAddOnExist(ANGLER_STANDALONE_ADDON)
            and AddonLoader.IsModuleAddonEnabled(ANGLER_STANDALONE_ADDON)
        SLASH_QUIANGLER1 = "/quiangler"
        if not standalone then
            SLASH_QUIANGLER2 = "/angler"
        end
        local stubHandler
        stubHandler = function(msg)
            if not AddonLoader.IsModuleAddonEnabled(ANGLER_ADDON) then
                return
            end
            if InCombatLockdown and InCombatLockdown() then
                print("|cff60A5FAQUI:|r " .. ((ns.L and ns.L["Unavailable during combat."]) or "Unavailable during combat."))
                return
            end
            local ok = AddonLoader:EnsureLoaded(ANGLER_ADDON)
            if ok and SlashCmdList["QUIANGLER"] and SlashCmdList["QUIANGLER"] ~= stubHandler then
                SlashCmdList["QUIANGLER"](msg)
            end
        end
        SlashCmdList["QUIANGLER"] = stubHandler
    end
end

local demandSlashesInstalled = false

-- Stands in for a deferred addon's slash command: a disabled module reports
-- itself without loading, and the addon's own handler takes over on load.
local function InstallDemandSlash(key, folder, label)
    local stub
    stub = function(msg)
        if not AddonLoader.IsModuleAddonEnabled(folder)
            or not AddonLoader.IsEagerLoadAllowedByPolicy(FindManifestEntry(folder), AddonLoader.GetProfile()) then
            print("|cff00ff00QUI:|r the " .. label .. " module is disabled (Options → Modules).")
            return
        end
        if InCombatLockdown and InCombatLockdown() then
            print("|cff60A5FAQUI:|r " .. ((ns.L and ns.L["Unavailable during combat."]) or "Unavailable during combat."))
            return
        end
        local ok = AddonLoader:EnsureLoaded(folder)
        if ok and SlashCmdList[key] and SlashCmdList[key] ~= stub then
            SlashCmdList[key](msg)
        end
    end
    SlashCmdList[key] = stub
end

local function InstallDemandSlashHandlers()
    if demandSlashesInstalled or type(SlashCmdList) ~= "table" then return end
    demandSlashesInstalled = true

    if not SlashCmdList["QUIBAGS"] then
        SLASH_QUIBAGS1 = "/quibags"
        InstallDemandSlash("QUIBAGS", BAGS_ADDON, "Bags")
    end
    if not SlashCmdList["QUI_DM_RESET"] then
        SLASH_QUI_DM_RESET1 = "/quidmreset"
        InstallDemandSlash("QUI_DM_RESET", DAMAGE_METER_ADDON, "Damage Meter")
    end
    if not SlashCmdList["QUI_DM_PERF"] then
        SLASH_QUI_DM_PERF1 = "/quidmperf"
        InstallDemandSlash("QUI_DM_PERF", DAMAGE_METER_ADDON, "Damage Meter")
    end
end

ns.WhenLoggedIn(function()
    InstallUnderlightAnglerTriggers()
    InstallDemandSlashHandlers()
    ns.RunAfterFirstFrame(function()
        AddonLoader:LoadEnabledLODModules()
    end, 1.2)
end)
