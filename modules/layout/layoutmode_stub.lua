-- Eager lightweight stub for QUI Layout Mode until QUI_Options hydrates it in-place.
local _, ns = ...

local type = type
local pairs = pairs
local ipairs = ipairs
local next = next
local tonumber = tonumber
local tostring = tostring
local CreateFrame = CreateFrame
local InCombatLockdown = InCombatLockdown
local C_Timer = C_Timer
local hooksecurefunc = hooksecurefunc

if type(ns.QUI_LayoutMode) == "table" and not ns.QUI_LayoutMode._isStub then
    return
end

local stub = {
    _isStub = true,
    isActive = false,
    _combatSuspended = false,
    _hasChanges = false,
    _pendingPositions = {},
    _snapshotPositions = {},
    _handles = {},
    _elements = {},
    _elementOrder = {},
    _selectedKey = nil,
    _enterCallbacks = {},
    _exitCallbacks = {},
    _savedMovableState = {},
    _gameplayHidden = {},
    _gameplayHiddenWasShown = {},
    _deferredGameplayHides = nil,
    _startupFrameInstalled = false,
}
stub._movers = stub._handles
ns.QUI_LayoutMode = stub

local function GetProfileDB()
    local helpers = ns.Helpers
    local core = helpers and helpers.GetCore and helpers.GetCore()
    return core and core.db and core.db.profile or nil
end

local function GetHiddenHandlesDB(create)
    local db = GetProfileDB()
    if not db then return nil end
    if db.unlockMode and not db.layoutMode then
        db.layoutMode = db.unlockMode
        db.unlockMode = nil
    end
    if not db.layoutMode then
        if not create then return nil end
        db.layoutMode = {}
    end
    if not db.layoutMode.hiddenHandles then
        if not create then return nil end
        db.layoutMode.hiddenHandles = {}
    end
    return db.layoutMode.hiddenHandles
end

local function GetChatWindowContainer(windowID)
    local chatNS = ns.QUI and ns.QUI.Chat
    local D = chatNS and chatNS.DisplayLayer
    if D and D.GetContainer then
        return D.GetContainer(windowID)
    end
    return nil
end

-- Compact runtime visibility specs for built-in Display/QoL elements until QUI_Options loads.
-- { mode("a"=alpha+mouse,"s"=Hide/Show), frame, holder, kind, key1, key2 }
local BUILTIN_HIDEABLE = {
    objectiveTracker = { "a", "ObjectiveTrackerFrame" },
    topCenterWidgets = { "a", "UIWidgetTopCenterContainerFrame" },
    belowMinimapWidgets = { "a", "UIWidgetBelowMinimapContainerFrame" },
    extraActionButton = { "a", "ExtraActionBarFrame", "QUI_extraActionButtonHolder" },
    zoneAbility = { "a", "ZoneAbilityFrame", "QUI_zoneAbilityHolder" },
    bonusRollFrame = { "a", "BonusRollFrame" },
    equipmentDurability = { "a", "DurabilityFrame" },
    chatFrame1 = { "a", nil, nil, "c", 1 },
    buffFrame = { "s", "QUI_BuffIconContainer", nil, "d", "buffBorders", "enableBuffs" },
    debuffFrame = { "s", "QUI_DebuffIconContainer", nil, "d", "buffBorders", "enableDebuffs" },
    crosshair = { "s", "QUI_Crosshair", nil, "d", "crosshair", "enabled" },
    skyriding = { "s", "QUI_Skyriding", nil, "d", "skyriding", "enabled" },
    xpTracker = { "s", "QUI_XPTracker", nil, "d", "xpTracker", "enabled" },
    combatTimer = { "s", "QUI_CombatTimer", nil, "d", "combatTimer", "enabled" },
    lustTimer = { "s", "QUI_LustTimer", nil, "d", "lustTimer", "enabled" },
    partyInterrupts = { "s", "QUI_PartyInterrupts", nil, "d", "partyInterrupts", "enabled" },
    brezCounter = { "s", "QUI_BrezCounter", nil, "d", "brzCounter", "enabled" },
    atonementCounter = { "s", "QUI_AtonementCounter", nil, "d", "atonementCounter", "enabled" },
    mplusTimer = { "s", "QUI_MPlusTimerFrame", nil, "d", "mplusTimer", "enabled" },
    rangeCheck = { "s", "QUI_RangeCheckFrame", nil, "d", "rangeCheck", "enabled" },
    actionTracker = { "s", "QUI_ActionTracker", nil, "gs", "actionTracker", "enabled" },
    focusCastAlert = { "s", "QUI_FocusCastAlertFrame", nil, "gs", "focusCastAlert", "enabled" },
    petWarning = { "s", "QUI_PetWarningFrame", nil, "g", "petCombatWarning" },
    noTargetWarning = { "s", "QUI_NoTargetWarningFrame", nil, "gs", "noTargetWarning", "enabled" },
    healerMana = { "s", "QUI_HealerManaFrame", nil, "gs", "healerMana", "enabled" },
    deathAlert = { "s", "QUI_DeathAlertFrame", nil, "gs", "deathAlert", "enabled" },
    preyTracker = { "s", "QUI_PreyTracker", nil, "d", "preyTracker", "enabled" },
    incomingCasts = { "s", "QUI_IncomingCasts", nil, "d", "incomingCasts", "enabled" },
    readyCheck = { "s", nil, nil, "g", "skinReadyCheck" },
    consumables = { "s", "QUI_ConsumablesFrame", nil, "g", "consumableCheckEnabled" },
    missingRaidBuffs = { "s", "QUI_MissingRaidBuffs", nil, "d", "raidBuffs", "enabled" },
    rotationAssistIcon = { "s", "QUI_RotationAssistIcon", nil, "d", "rotationAssistIcon", "enabled" },
    totemBar = { "s", "QUI_TotemBar", nil, "d", "totemBar", "enabled" },
    raidMarkersBar = { "s", "QUI_RaidMarkersBar", nil, "d", "raidMarkersBar", "enabled" },
    partyKeystones = { "s", "QUIKeyTrackerFrame", nil, "g", "keyTrackerEnabled" },
    lootFrame = { "s", "QUI_LootFrame", nil, "d", "loot", "enabled" },
    lootRollAnchor = { "s", "QUI_LootRollAnchor", nil, "d", "lootRoll", "enabled" },
    alertAnchor = { "s", "QUI_AlertFrameHolder", nil, "al" },
    toastAnchor = { "s", "QUI_EventToastHolder", nil, "al" },
    bnetToastAnchor = { "s", "QUI_BNetToastHolder", nil, "al" },
    powerBarAlt = { "s", "QUI_AltPowerBar", nil, "g", "skinPowerBarAlt" },
    tooltipAnchor = { "s", "QUI_TooltipAnchor", nil, "d", "tooltip", "enabled" },
}

local BUILTIN_REFRESH = {
    buffFrame = "QUI_RefreshBuffBorders", debuffFrame = "QUI_RefreshBuffBorders",
    crosshair = "QUI_RefreshCrosshair", skyriding = "QUI_RefreshSkyriding",
    xpTracker = "QUI_RefreshXPTracker", combatTimer = "QUI_RefreshCombatTimer",
    lustTimer = "QUI_RefreshLustTimer",
    brezCounter = "QUI_RefreshBrezCounter", atonementCounter = "QUI_RefreshAtonementCounter",
    rangeCheck = "QUI_RefreshRangeCheck", actionTracker = "QUI_RefreshActionTracker",
    focusCastAlert = "QUI_RefreshFocusCastAlert", petWarning = "QUI_RefreshPetWarning",
    preyTracker = "QUI_RefreshPreyTracker",
    consumables = "QUI_RefreshConsumables",
    missingRaidBuffs = "QUI_RefreshRaidBuffs", rotationAssistIcon = "QUI_RefreshRotationAssistIcon",
    totemBar = "QUI_RefreshTotemBar", raidMarkersBar = "QUI_RefreshRaidMarkersBar",
    partyKeystones = "QUI_RefreshKeyTracker",
}

local REFRESH_ONLY_UNHIDE_KEYS = {
    crosshair = true, skyriding = true, xpTracker = true, combatTimer = true,
    lustTimer = true, partyInterrupts = true, brezCounter = true, atonementCounter = true,
    rangeCheck = true, actionTracker = true, focusCastAlert = true, petWarning = true,
    noTargetWarning = true, healerMana = true, deathAlert = true, preyTracker = true,
    missingRaidBuffs = true, rotationAssistIcon = true,
    consumables = true, mplusTimer = true, partyKeystones = true, lootFrame = true,
}

local CONDITIONAL_SHOW_UNHIDE_KEYS = {
    consumables = true, mplusTimer = true, incomingCasts = true,
    partyKeystones = true, lootFrame = true,
}

local function IsBuiltInEnabled(spec, chatWindowID)
    local kind = spec and spec[4]
    if chatWindowID or kind == "c" then
        local wid = chatWindowID or spec[5]
        if wid == 1 then return true end
        local db = GetProfileDB()
        return db and db.chat and db.chat.enabled ~= false
    end
    local db = GetProfileDB()
    if kind == "al" then
        local g = db and db.general
        return g and (g.skinAlerts ~= false or g.controlAlertAnchors == true)
    elseif kind == "g" then
        local g = db and db.general
        return g and g[spec[5]] ~= false
    elseif kind == "gs" then
        local sub = db and db.general and db.general[spec[5]]
        return sub and sub[spec[6]] ~= false
    elseif kind == "d" then
        local sub = db and db[spec[5]]
        return sub and sub[spec[6]] ~= false
    end
    return true
end

local function GetBuiltInFrame(spec, chatWindowID)
    if chatWindowID then return GetChatWindowContainer(chatWindowID) end
    if spec[4] == "c" then return GetChatWindowContainer(spec[5]) end
    return (spec[3] and _G[spec[3]]) or (spec[2] and _G[spec[2]]) or nil
end

local function ResolveBuiltInRefresh(key)
    if key == "partyInterrupts" then
        local pi = ns.PartyInterrupts
        if pi and type(pi.Refresh) == "function" then return pi.Refresh end
    elseif key == "incomingCasts" then
        local ic = ns.QUI_IncomingCasts
        if ic and type(ic.Refresh) == "function" then return ic.Refresh end
    elseif key == "mplusTimer" then
        local t = _G.QUI_MPlusTimer or ns.MPlusTimer
        if t and type(t.ReconcileGameplayVisibility) == "function" then
            return function() return t:ReconcileGameplayVisibility() end
        end
    elseif key == "lootFrame" then
        local l = (ns.Addon and ns.Addon.Loot) or (_G.QUI and _G.QUI.Loot)
        if l and type(l.ReconcileGameplayVisibility) == "function" then
            return function() return l:ReconcileGameplayVisibility() end
        end
    end
    local ref = BUILTIN_REFRESH[key]
    if type(ref) == "string" and type(_G[ref]) == "function" then
        return _G[ref]
    elseif ns.Registry and ns.Registry._modules and ns.Registry._modules[key]
        and type(ns.Registry._modules[key].refresh) == "function"
    then
        return ns.Registry._modules[key].refresh
    end
    return nil
end

local function SafeCallBulkhead(fn, ...)
    if ns.SafeCall then return ns.SafeCall("bulkhead", fn, ...) end
    return true, fn(...)
end

local function InvokeBuiltInRefresh(key)
    local fn = ResolveBuiltInRefresh(key)
    if not fn then return false, false end
    local ok, res = SafeCallBulkhead(fn)
    return true, ok == true and res ~= false
end

local function SafeFrameMethod(frame, method, arg1)
    if ns.SafeCallMethod then
        return ns.SafeCallMethod("best-effort-style", frame, method, arg1)
    end
    if frame[method] then
        return true, frame[method](frame, arg1)
    end
    return false
end

function stub:_ApplyFrameHideState(frame, hide, mode, key)
    if not frame then return false end
    if mode == "s" then
        if hide then
            if key and self._gameplayHiddenWasShown[key] == nil and frame.IsShown then
                local okS, resS = SafeFrameMethod(frame, "IsShown")
                if okS and resS == true then self._gameplayHiddenWasShown[key] = true end
            end
        elseif key and REFRESH_ONLY_UNHIDE_KEYS[key] then
            local hasHandler, okRefresh = InvokeBuiltInRefresh(key)
            if hasHandler then return okRefresh end
            if CONDITIONAL_SHOW_UNHIDE_KEYS[key] and self._gameplayHiddenWasShown[key] ~= true then
                return true
            end
        elseif key and CONDITIONAL_SHOW_UNHIDE_KEYS[key] and self._gameplayHiddenWasShown[key] ~= true then
            local hasHandler, okRefresh = InvokeBuiltInRefresh(key)
            if hasHandler then return okRefresh end
            return true
        end
        local okMethod = SafeFrameMethod(frame, hide and "Hide" or "Show") == true
        if okMethod and not hide and key then
            local hasHandler, okRefresh = InvokeBuiltInRefresh(key)
            if hasHandler and not okRefresh then
                SafeFrameMethod(frame, "Hide")
                return false
            end
        end
        return okMethod
    end
    local okAlpha = SafeFrameMethod(frame, "SetAlpha", hide and 0 or 1)
    SafeFrameMethod(frame, "EnableMouse", not hide)
    return okAlpha == true
end

local ApplyKeyVisibility

function stub:RegisterElement(def)
    if not def or not def.key then return end
    local isNew = self._elements[def.key] == nil
    self._elements[def.key] = def
    if isNew then
        self._elementOrder[#self._elementOrder + 1] = def.key
    end
    if not self.isActive then
        local hidden = GetHiddenHandlesDB(false)
        local hide = hidden ~= nil and hidden[def.key] == true
        if hide ~= (self._gameplayHidden[def.key] == true) then
            ApplyKeyVisibility(self, def.key, hide)
        end
    end
end

function stub:UnregisterElement(key)
    if not key then return end
    if self._elements[key] == nil then return end
    self._elements[key] = nil
    local order = self._elementOrder
    for i = #order, 1, -1 do
        if order[i] == key then
            table.remove(order, i)
            break
        end
    end
end

function stub:UpdateElementLabel(key, newLabel)
    if not key or type(newLabel) ~= "string" or newLabel == "" then return false end
    local def = self._elements[key]
    if not def then return false end
    def.label = newLabel
    return true
end

function stub:IsElementEnabled(key)
    local def = self._elements[key]
    if not def then return false end
    if not def.isEnabled then return true end
    return def.isEnabled()
end

local function ClearTracked(self, key)
    self._gameplayHidden[key] = nil
    self._gameplayHiddenWasShown[key] = nil
end

function stub:ClearHiddenState(key)
    if not key then return end
    local hidden = GetHiddenHandlesDB(false)
    if hidden then hidden[key] = nil end
    ClearTracked(self, key)
end

function stub:SetElementEnabled(key, enabled)
    local def = self._elements[key]
    if not def or not def.setEnabled then return end
    def.setEnabled(enabled)
    def = self._elements[key] or def
    if enabled and def.isEnabled and not def.isEnabled() then
        return
    end
    if enabled then
        local hidden = GetHiddenHandlesDB(false)
        if hidden then hidden[key] = nil end
        if self._gameplayHidden[key] then
            ApplyKeyVisibility(self, key, false)
        end
    end
end

function stub:RegisterEnterCallback(callback)
    if type(callback) == "function" then
        self._enterCallbacks[#self._enterCallbacks + 1] = callback
    end
end

function stub:RegisterExitCallback(callback)
    if type(callback) == "function" then
        self._exitCallbacks[#self._exitCallbacks + 1] = callback
    end
end

function stub:SyncElement() end
function stub:ActivateElement() end
function stub:RefreshMovers() end
function stub:Close() end

function stub:IsActive()
    return self.isActive == true
end

function stub:IsHandleShown(key)
    if not key then return false end
    local hidden = GetHiddenHandlesDB(false)
    return not (hidden and hidden[key])
end

function stub:IsElementAnchored(key)
    if not key then return false end
    local db = GetProfileDB()
    local fa = db and db.frameAnchoring
    local entry = type(fa) == "table" and fa[key] or nil
    if type(entry) ~= "table" then return false end
    return entry.parent ~= nil and entry.parent ~= "disabled"
end

function stub:SyncChatWindowElements()
    local chatNS = ns.QUI and ns.QUI.Chat
    local D = chatNS and chatNS.DisplayLayer
    local count = (D and D.GetWindowCount and D.GetWindowCount()) or 0
    if not (D and D.GetContainer) or count < 2 then return end

    for i = 2, count do
        local windowID = i
        local key = "chatWindow" .. windowID
        local function getFrame()
            return D.GetContainer(windowID)
        end
        if _G.QUI_RegisterFrameResolver then
            _G.QUI_RegisterFrameResolver(key, {
                resolver    = getFrame,
                displayName = "Chat Window " .. windowID,
                category    = "Display",
                order       = 7 + windowID,
            })
        end
        if _G.QUI_ApplyFrameAnchor and not self.isActive then
            _G.QUI_ApplyFrameAnchor(key)
        end
    end
end

ApplyKeyVisibility = function(self, key, shouldHide)
    local def = self._elements[key]
    if def then
        if def.noHandle then return end
        if def.isEnabled then
            local ok, res = SafeCallBulkhead(def.isEnabled)
            if not (ok == true and res) then return end
        end
        if InCombatLockdown and InCombatLockdown() then
            self._deferredGameplayHides = self._deferredGameplayHides or {}
            self._deferredGameplayHides[key] = true
            return
        end
        if def.setGameplayHidden then
            local callOk, res = SafeCallBulkhead(def.setGameplayHidden, shouldHide)
            if callOk == true and res ~= false then
                if shouldHide then self._gameplayHidden[key] = true else ClearTracked(self, key) end
            end
        else
            local frame
            local gotFrame = true
            if def.getFrame then
                local ok, resolved = SafeCallBulkhead(def.getFrame)
                gotFrame = ok == true
                if gotFrame then frame = resolved end
            end
            if frame then
                if self:_ApplyFrameHideState(frame, shouldHide, "alpha") then
                    if shouldHide then self._gameplayHidden[key] = true else ClearTracked(self, key) end
                end
            elseif gotFrame and not shouldHide then
                ClearTracked(self, key)
            end
        end
        return
    end

    local spec = BUILTIN_HIDEABLE[key]
    local chatWindowID
    if not spec and type(key) == "string" then
        local idNum = tonumber(key:match("^chatWindow(%d+)$"))
        if idNum and idNum >= 2 then
            chatWindowID = idNum
            spec = { "a", nil, nil, "c", idNum }
        end
    end
    if not spec then
        if not shouldHide then ClearTracked(self, key) end
        return
    end
    if not IsBuiltInEnabled(spec, chatWindowID) then return end

    local frame = GetBuiltInFrame(spec, chatWindowID)
    if not frame then
        if not shouldHide then ClearTracked(self, key) end
        return
    end
    if InCombatLockdown and InCombatLockdown() then
        self._deferredGameplayHides = self._deferredGameplayHides or {}
        self._deferredGameplayHides[key] = true
        return
    end
    if self:_ApplyFrameHideState(frame, shouldHide, spec[1], key) then
        if shouldHide then self._gameplayHidden[key] = true else ClearTracked(self, key) end
    end
end

function stub:EnforceGameplayVisibility(force)
    if self.isActive then return end
    local hidden = GetHiddenHandlesDB(false)
    local hasHidden = hidden ~= nil and next(hidden) ~= nil
    local hasApplied = next(self._gameplayHidden) ~= nil
    if not hasHidden and not hasApplied then return end

    if hasHidden then
        for key, shouldHide in pairs(hidden) do
            if shouldHide == true and (force or not self._gameplayHidden[key]) then
                ApplyKeyVisibility(self, key, true)
            end
        end
    end

    if hasApplied then
        local toRestore
        for key in pairs(self._gameplayHidden) do
            if not (hidden and hidden[key] == true) then
                toRestore = toRestore or {}
                toRestore[#toRestore + 1] = key
            end
        end
        if toRestore then
            for i = 1, #toRestore do
                ApplyKeyVisibility(self, toRestore[i], false)
            end
        end
    end
end

local stubToggleFn
local stubOpenFn

local function PrintLM(key, arg)
    local msg = (ns.L and ns.L[key]) or key
    print("|cff60A5FAQUI:|r " .. (arg and msg:format(tostring(arg)) or msg))
end

local function EnsureLoadedAndInvoke(self, methodName, stubMethod)
    if InCombatLockdown and InCombatLockdown() then
        PrintLM("Cannot open Layout Mode during combat.")
        return false
    end
    local qui = _G.QUI
    if not (qui and type(qui.EnsureOptionsLoaded) == "function") then
        PrintLM("Layout Mode not loaded yet.")
        return false
    end
    local ok, reason = qui:EnsureOptionsLoaded()
    if not ok then
        PrintLM("Options could not be loaded (%s).", reason)
        return false
    end
    local target = self[methodName]
    if self._isStub or type(target) ~= "function" or target == stubMethod then
        PrintLM("Layout Mode not loaded yet.")
        return false
    end
    target(self)
    return true
end

stubToggleFn = function(self)
    return EnsureLoadedAndInvoke(self, "Toggle", stubToggleFn)
end
stub.Toggle = stubToggleFn

stubOpenFn = function(self)
    return EnsureLoadedAndInvoke(self, "Open", stubOpenFn)
end
stub.Open = stubOpenFn

_G.QUI_ToggleLayoutMode = function()
    local lm = ns.QUI_LayoutMode
    if lm and lm.Toggle then
        lm:Toggle()
    end
end

_G.QUI_OpenLayoutMode = function()
    local lm = ns.QUI_LayoutMode
    if lm and lm.Open then
        lm:Open()
    end
end

_G.QUI_IsLayoutModeActive = function()
    local lm = ns.QUI_LayoutMode
    return lm ~= nil and lm.isActive == true
end

local function InstallBonusRollAnchorHook()
    local bonusRollFrame = _G.BonusRollFrame
    if not bonusRollFrame or ns._bonusRollAnchorHooked then return end
    ns._bonusRollAnchorHooked = true

    local applying = false
    local pending = false
    local scheduled = false

    local function ApplyBonusRollAnchor()
        if applying then return end
        if ns.QUI_LayoutMode and ns.QUI_LayoutMode.isActive then return end
        if InCombatLockdown and InCombatLockdown() then
            pending = true
            return
        end
        if not _G.QUI_ApplyFrameAnchor then return end
        applying = true
        SafeCallBulkhead(_G.QUI_ApplyFrameAnchor, "bonusRollFrame")
        applying = false
    end

    local function RunScheduled()
        scheduled = false
        ApplyBonusRollAnchor()
    end

    local function ScheduleBonusRollAnchor()
        if applying then return end
        if ns.QUI_LayoutMode and ns.QUI_LayoutMode.isActive then return end
        if InCombatLockdown and InCombatLockdown() then
            pending = true
            return
        end
        if scheduled then return end
        scheduled = true
        if _G.RunNextFrame then
            _G.RunNextFrame(RunScheduled)
        elseif C_Timer and C_Timer.After then
            C_Timer.After(0, RunScheduled)
        else
            RunScheduled()
        end
    end

    if hooksecurefunc then
        hooksecurefunc(bonusRollFrame, "SetPoint", ScheduleBonusRollAnchor)
        hooksecurefunc(bonusRollFrame, "Show", ScheduleBonusRollAnchor)
    end
    if bonusRollFrame.HookScript then
        bonusRollFrame:HookScript("OnShow", ScheduleBonusRollAnchor)
    end

    if CreateFrame then
        local combatFrame = CreateFrame("Frame")
        combatFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
        combatFrame:SetScript("OnEvent", function()
            if pending then
                pending = false
                ScheduleBonusRollAnchor()
            end
        end)
    end

    ScheduleBonusRollAnchor()
end
ns._InstallBonusRollAnchorHook = InstallBonusRollAnchorHook

if ns.RunAfterFirstFrame then
    ns.RunAfterFirstFrame(InstallBonusRollAnchorHook, 2)
elseif C_Timer and C_Timer.After then
    C_Timer.After(2, InstallBonusRollAnchorHook)
end

if CreateFrame then
    local startupFrame = CreateFrame("Frame")
    startupFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
    startupFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
    startupFrame:SetScript("OnEvent", function(_, event)
        local lm = ns.QUI_LayoutMode
        if not lm then return end
        if event == "PLAYER_ENTERING_WORLD" then
            if C_Timer and C_Timer.After then
                C_Timer.After(3, function()
                    local cur = ns.QUI_LayoutMode
                    if cur and cur.EnforceGameplayVisibility then
                        cur:EnforceGameplayVisibility(true)
                    end
                end)
            end
        elseif event == "PLAYER_REGEN_ENABLED" then
            if lm._deferredGameplayHides then
                lm._deferredGameplayHides = nil
                if lm.EnforceGameplayVisibility then
                    lm:EnforceGameplayVisibility(true)
                end
            end
        end
    end)
    stub._startupFrameInstalled = true
end
