-- luacheck: globals C_Timer

local _, ns = ...
local QUI = _G.QUI
local GUI = QUI and QUI.GUI

local function CJKFont(fs, p, s, f)
    if ns.Helpers and ns.Helpers.ApplyFontWithFallback then
        ns.Helpers.ApplyFontWithFallback(fs, p, s, f)
    else
        fs:SetFont(p, s, f)
    end
end

local Shared   = ns.QUI_Options
local Opts     = Shared
local Settings = ns.Settings
local Registry = Settings and Settings.Registry
local Schema   = Settings and Settings.Schema

local PAD = (Opts and Opts.PADDING) or 15
local HEADER_GAP = 26
local SECTION_GAP = 14
local FORM_ROW = 32

local NATIVE_DM_SUBPAGE_INDEX = 7

local TYPE_NAMES = {
    [0] = ns.L["Damage Done"],
    [1] = ns.L["DPS"],
    [2] = ns.L["Healing Done"],
    [3] = ns.L["HPS"],
    [4] = ns.L["Absorbs"],
    [5] = ns.L["Interrupts"],
    [6] = ns.L["Dispels"],
    [7] = ns.L["Damage Taken"],
    [8] = ns.L["Avoidable Damage Taken"],
    [9] = ns.L["Deaths"],
    [10] = ns.L["Enemy Damage Taken"],
}

local MYTHIC_START_TYPE_OPTIONS = {
    { value = false, text = ns.L["Off"] },
    { value = 0, text = TYPE_NAMES[0] },
    { value = 1, text = TYPE_NAMES[1] },
    { value = 2, text = TYPE_NAMES[2] },
    { value = 3, text = TYPE_NAMES[3] },
    { value = 4, text = TYPE_NAMES[4] },
    { value = 5, text = TYPE_NAMES[5] },
    { value = 6, text = TYPE_NAMES[6] },
    { value = 7, text = TYPE_NAMES[7] },
    { value = 8, text = TYPE_NAMES[8] },
    { value = 9, text = TYPE_NAMES[9] },
    { value = 10, text = TYPE_NAMES[10] },
}

local function GetMod()
    return ns.QUI_DamageMeter or _G.QUI_DamageMeter
end

local function GetTextureList()
    local LSM = ns.LSM
    local list = { { value = nil, text = ns.L["(default)"] } }
    if LSM then
        for _, name in ipairs(LSM:List("statusbar")) do
            table.insert(list, { value = name, text = name })
        end
    end
    return list
end

local function GetFontList()
    local LSM = ns.LSM
    local list = { { value = nil, text = ns.L["(default)"] } }
    if LSM then
        for _, name in ipairs(LSM:List("font")) do
            table.insert(list, { value = name, text = name })
        end
    end
    return list
end

local THEME_PRESETS = {
    dark = {
        colors = {
            bg       = { 0.05, 0.05, 0.06, 1 },
            rowName  = { 0.92, 0.92, 0.92, 1 },
            rowValue = { 0.75, 0.75, 0.78, 1 },
        },
        windowBgAlpha     = 0.90,
        showRowBackground = true,
    },
    light = {
        colors = {
            bg       = { 0.90, 0.90, 0.92, 1 },
            rowName  = { 0.08, 0.08, 0.10, 1 },
            rowValue = { 0.25, 0.25, 0.28, 1 },
        },
        windowBgAlpha     = 0.95,
        showRowBackground = false,
    },
}

local function ApplyThemePreset(app, name)
    local preset = THEME_PRESETS[name]
    if not (preset and app) then return end
    app.colors = app.colors or {}
    for key, rgba in pairs(preset.colors) do
        local c = {}
        for i = 1, #rgba do c[i] = rgba[i] end
        app.colors[key] = c
    end
    app.windowBgAlpha     = preset.windowBgAlpha
    app.showRowBackground = preset.showRowBackground
    app.themePreset       = name
end

local function DB()
    local q = _G.QUI
    if q and q.db and q.db.profile and q.db.profile.damageMeter then
        return q.db.profile.damageMeter.native
    end
    return nil
end

local editingWindowID = 0
local tabContentRef = nil
local BuildNativeDamageMeterTab

local function RebuildPage()
    if not tabContentRef then return end
    for _, child in ipairs({ tabContentRef:GetChildren() }) do
        if child then
            child:Hide()
            child:ClearAllPoints()
            child:SetParent(nil)
        end
    end
    local SettingsNS = ns.Settings
    local Adapters   = SettingsNS and SettingsNS.RenderAdapters
    if Adapters and type(Adapters.RenderWithTileChrome) == "function" then
        Adapters.RenderWithTileChrome(function()
            BuildNativeDamageMeterTab(tabContentRef)
        end)
    else
        BuildNativeDamageMeterTab(tabContentRef)
    end
end

local function RefreshLoadedDamageMeter()
    local mod = GetMod()
    if mod and mod.WindowManager and mod.WindowManager.RefreshAll then
        mod.WindowManager:RefreshAll()
    end
end

local function GetActiveProfile()
    local q = _G.QUI
    if q and q.db and q.db.profile then
        return q.db.profile
    end
    return Shared and Shared.GetDB and Shared.GetDB() or nil
end

local pendingOpsProfile = nil
local pendingOpsNativeDB = nil
local pendingOpsWindows = nil
local pendingWindowOps = {}
local profileCallbacksRegistered = false
local profileCallbackHost = {}

local function ResetPendingWindowOps(profile, nativeDB, windows)
    pendingOpsProfile = profile
    pendingOpsNativeDB = nativeDB
    pendingOpsWindows = windows
    for i = #pendingWindowOps, 1, -1 do
        pendingWindowOps[i] = nil
    end
end

local function ClearPendingWindowOps()
    ResetPendingWindowOps(nil, nil, nil)
end

local function EnsureProfileCallbacksRegistered()
    if profileCallbacksRegistered then return end
    local q = _G.QUI
    local dbObj = q and q.db
    if dbObj and type(dbObj.RegisterCallback) == "function" then
        profileCallbacksRegistered = true
        dbObj.RegisterCallback(profileCallbackHost, "OnProfileChanged", ClearPendingWindowOps)
        dbObj.RegisterCallback(profileCallbackHost, "OnProfileCopied", ClearPendingWindowOps)
        dbObj.RegisterCallback(profileCallbackHost, "OnProfileReset", ClearPendingWindowOps)
    end
end

local function QueuePendingWindowOp(profile, kind, windowID)
    if not profile then return end
    EnsureProfileCallbacksRegistered()
    local nativeDB = profile.damageMeter and profile.damageMeter.native or nil
    local windows = nativeDB and nativeDB.windows or nil
    if pendingOpsProfile ~= profile
        or pendingOpsNativeDB ~= nativeDB
        or pendingOpsWindows ~= windows
    then
        ResetPendingWindowOps(profile, nativeDB, windows)
    end
    if kind == "delete" then
        for i = 1, #pendingWindowOps do
            local op = pendingWindowOps[i]
            if op.kind == "delete" and op.id == windowID then
                return
            end
        end
        local winRef = windows and windows[windowID] or nil
        pendingWindowOps[#pendingWindowOps + 1] = { kind = "delete", id = windowID, winRef = winRef }
    elseif kind == "add" then
        pendingWindowOps[#pendingWindowOps + 1] = { kind = "add" }
    end
end

local function FlushDeferredDamageMeterWindowOps()
    local targetProfile = pendingOpsProfile
    local targetNativeDB = pendingOpsNativeDB
    local targetWindows = pendingOpsWindows
    if not targetProfile or #pendingWindowOps == 0 then
        ClearPendingWindowOps()
        return
    end
    local curProfile = GetActiveProfile()
    local nativeDB = curProfile and curProfile.damageMeter and curProfile.damageMeter.native or nil
    local curWindows = nativeDB and nativeDB.windows or nil
    if curProfile ~= targetProfile
        or nativeDB ~= targetNativeDB
        or curWindows ~= targetWindows
    then
        ClearPendingWindowOps()
        return
    end
    if nativeDB and nativeDB.enabled == false then
        ClearPendingWindowOps()
        return
    end
    local mod = GetMod()
    if not (mod and mod.WindowManager) then
        ClearPendingWindowOps()
        return
    end
    local ops = {}
    for i = 1, #pendingWindowOps do
        ops[i] = pendingWindowOps[i]
    end
    ClearPendingWindowOps()
    local changed = false
    local capHit = false
    for i = 1, #ops do
        local op = ops[i]
        if op.kind == "delete" then
            local wins = nativeDB and nativeDB.windows
            if wins and wins[op.id] ~= nil
                and (op.winRef == nil or wins[op.id] == op.winRef)
                and mod.WindowManager.DeleteWindow
            then
                mod.WindowManager:DeleteWindow(op.id)
                changed = true
                capHit = false
            end
        elseif op.kind == "add" then
            if not capHit then
                local newID = mod.WindowManager:SpawnNew()
                if newID then
                    changed = true
                else
                    print(ns.L["|cff30D1FF[QUI]|r At the 5-window cap; delete one first."])
                    capHit = true
                end
            end
        end
    end
    if changed then
        RebuildPage()
    end
end

local function SpawnNewDamageMeterWindow()
    local mod = GetMod()
    if mod and mod.WindowManager then
        local newID = mod.WindowManager:SpawnNew()
        if newID then
            RebuildPage()
        else
            print(ns.L["|cff30D1FF[QUI]|r At the 5-window cap; delete one first."])
        end
    end
end

local function ToggleOverride(globalTable, key, on)
    if editingWindowID == 0 then return end
    local d = DB()
    if not d then return end
    d.appearance.perWindow = d.appearance.perWindow or {}
    d.appearance.perWindow[editingWindowID] = d.appearance.perWindow[editingWindowID] or {}
    local pw = d.appearance.perWindow[editingWindowID]
    if on then
        if pw[key] == nil then
            pw[key] = globalTable[key]
        end
    else
        pw[key] = nil
    end
end

local function PerWindowHasOverride(key)
    if editingWindowID == 0 then return false end
    local d = DB()
    if not (d and d.appearance and d.appearance.perWindow) then return false end
    local pw = d.appearance.perWindow[editingWindowID]
    return pw and pw[key] ~= nil
end

local function GetOverrideTarget()
    local d = DB()
    if not d then return nil end
    d.appearance.perWindow = d.appearance.perWindow or {}
    d.appearance.perWindow[editingWindowID] = d.appearance.perWindow[editingWindowID] or {}
    return d.appearance.perWindow[editingWindowID]
end

local function NestedHasOverride(parentKey, leafKey)
    if editingWindowID == 0 then return false end
    local d = DB()
    if not (d and d.appearance and d.appearance.perWindow) then return false end
    local pw = d.appearance.perWindow[editingWindowID]
    if not (pw and pw[parentKey]) then return false end
    return pw[parentKey][leafKey] ~= nil
end

local function GetNestedOverrideTarget(parentKey)
    local d = DB()
    if not d then return nil end
    d.appearance.perWindow = d.appearance.perWindow or {}
    d.appearance.perWindow[editingWindowID] = d.appearance.perWindow[editingWindowID] or {}
    local pw = d.appearance.perWindow[editingWindowID]
    pw[parentKey] = pw[parentKey] or {}
    return pw[parentKey]
end

local function ToggleNestedOverride(globalParent, parentKey, leafKey, on)
    if editingWindowID == 0 then return end
    local target = GetNestedOverrideTarget(parentKey)
    if not target then return end
    if on then
        if target[leafKey] == nil then
            local g = globalParent[parentKey]
            target[leafKey] = g and g[leafKey]
        end
    else
        target[leafKey] = nil
    end
end

local function MakeLayout(content)
    return ns.QUI_SettingsLayoutShared.MakeLayout(content)
end

local function row(parent, label, widget, desc)
    return Opts.BuildSettingRow(parent, label, widget, desc)
end

local function BuildOverrideWidget(parent, globalTable, key, onChange, widgetBuilder)
    if editingWindowID == 0 then
        return widgetBuilder(parent, globalTable)
    end

    local hasOverride = PerWindowHasOverride(key)
    local wrapper = CreateFrame("Frame", nil, parent)
    wrapper:SetSize(260, 22)

    local activeWidget
    local function rebuildWidget()
        if activeWidget then
            activeWidget:Hide(); activeWidget:ClearAllPoints(); activeWidget:SetParent(nil)
            activeWidget = nil
        end
        local now = PerWindowHasOverride(key)
        local bt = now and GetOverrideTarget() or globalTable
        activeWidget = widgetBuilder(wrapper, bt)
        activeWidget:ClearAllPoints()
        activeWidget:SetPoint("LEFT", wrapper, "LEFT", 36, 0)
        activeWidget:SetPoint("RIGHT", wrapper, "RIGHT", 0, 0)
        activeWidget:SetAlpha(now and 1 or 0.4)
        if activeWidget.EnableMouse then activeWidget:EnableMouse(now) end
    end

    local toggleState = { override = hasOverride }
    local toggle = GUI:CreateFormToggle(wrapper, nil, "override", toggleState, function(val)
        ToggleOverride(globalTable, key, val and true or false)
        if onChange then onChange() end
        rebuildWidget()
    end)
    toggle:SetPoint("LEFT", wrapper, "LEFT", 0, 0)

    rebuildWidget()
    return wrapper
end

local function BuildNestedOverrideWidget(parent, globalParent, parentKey, leafKey, onChange, widgetBuilder)
    if editingWindowID == 0 then
        local globalSub = globalParent[parentKey] or {}
        globalParent[parentKey] = globalSub
        return widgetBuilder(parent, globalSub)
    end

    local hasOverride = NestedHasOverride(parentKey, leafKey)
    local wrapper = CreateFrame("Frame", nil, parent)
    wrapper:SetSize(260, 22)

    local activeWidget
    local function rebuildWidget()
        if activeWidget then
            activeWidget:Hide(); activeWidget:ClearAllPoints(); activeWidget:SetParent(nil)
            activeWidget = nil
        end
        local now = NestedHasOverride(parentKey, leafKey)
        local bt = now and GetNestedOverrideTarget(parentKey) or (globalParent[parentKey] or {})
        activeWidget = widgetBuilder(wrapper, bt)
        activeWidget:ClearAllPoints()
        activeWidget:SetPoint("LEFT", wrapper, "LEFT", 36, 0)
        activeWidget:SetPoint("RIGHT", wrapper, "RIGHT", 0, 0)
        activeWidget:SetAlpha(now and 1 or 0.4)
        if activeWidget.EnableMouse then activeWidget:EnableMouse(now) end
    end

    local toggleState = { override = hasOverride }
    local toggle = GUI:CreateFormToggle(wrapper, nil, "override", toggleState, function(val)
        ToggleNestedOverride(globalParent, parentKey, leafKey, val and true or false)
        if onChange then onChange() end
        rebuildWidget()
    end)
    toggle:SetPoint("LEFT", wrapper, "LEFT", 0, 0)

    rebuildWidget()
    return wrapper
end

BuildNativeDamageMeterTab = function(tabContent)
    tabContentRef = tabContent
    Shared = ns.QUI_Options or Shared
    Opts   = ns.QUI_Options or Opts
    local db = Shared and Shared.GetDB and Shared.GetDB()
    if not db then return end

    if GUI and GUI.SetSearchContext then
        GUI:SetSearchContext({
            tileId       = "gameplay",
            tabName      = ns.L["Gameplay"],
            subPageIndex = NATIVE_DM_SUBPAGE_INDEX,
            subTabName   = ns.L["Damage Meter (Native)"],
            featureId    = "damageMeterNativePage",
            category     = "gameplay",
        })
    end

    if not db.damageMeter then db.damageMeter = {} end
    if not db.damageMeter.native then
        db.damageMeter.native = {
            visibility = "always",
            refreshRateCombat = 0.5,
            refreshRateIdle = 2.0,
            showHoverTooltip = true,
            hoverTooltipScale = 100,
            showAllBreakdownSpells = true,
            showSpellTooltips = true,
            breakdownAnchor = "row",
            breakoutLayout = {
                width = 1100,
                height = 640,
                leftWidth = 220,
                middleWidth = 500,
                playersHeight = 360,
                spellsHeight = 390,
            },
            autoResetOnChallengeStart = true,
            autoSwapChallengeSessions = false,
        }
    end
    if not db.damageMeter.native.appearance then
        db.damageMeter.native.appearance = { global = { barHeight = 18 } }
    end
    if not db.damageMeter.native.appearance.global then
        db.damageMeter.native.appearance.global = { barHeight = 18 }
    end

    local function EnsureDamageMeterLoaded(onLoaded, onDropped)
        if GetMod() or _G.QUI_SEARCH_HARVEST then return true end
        local nativeDB = db and db.damageMeter and db.damageMeter.native
        if nativeDB and nativeDB.enabled == false then return false, "disabled" end
        local loader = ns.AddonLoader
        if loader and type(loader.EnsureLoaded) == "function"
            and type(loader.IsModuleAddonEnabled) == "function"
            and loader.IsModuleAddonEnabled("QUI_DamageMeter") then
            local ok, reason = loader:EnsureLoaded("QUI_DamageMeter")
            if ok then return true end
            if reason == "combat" and type(loader.QueueDeferredLoad) == "function" then
                loader:QueueDeferredLoad("QUI_DamageMeter", onLoaded, true, onDropped)
            end
            return false, reason
        end
        return false, "disabled"
    end

    local function ApplyNative()
        EnsureDamageMeterLoaded(RefreshLoadedDamageMeter)
        RefreshLoadedDamageMeter()
    end

    local L = MakeLayout(tabContent)
    local native = db.damageMeter.native
    if native.hoverTooltipScale == nil then native.hoverTooltipScale = 100 end
    if native.showAllBreakdownSpells == nil then native.showAllBreakdownSpells = true end
    if native.showSpellTooltips == nil then native.showSpellTooltips = true end
    if type(native.breakoutLayout) ~= "table" then native.breakoutLayout = {} end
    if type(native.breakoutLayout.width) ~= "number" then native.breakoutLayout.width = 1100 end
    if type(native.breakoutLayout.height) ~= "number" then native.breakoutLayout.height = 640 end
    if type(native.breakoutLayout.leftWidth) ~= "number" then native.breakoutLayout.leftWidth = 220 end
    if type(native.breakoutLayout.middleWidth) ~= "number" then native.breakoutLayout.middleWidth = 500 end
    if type(native.breakoutLayout.playersHeight) ~= "number" then native.breakoutLayout.playersHeight = 360 end
    if type(native.breakoutLayout.spellsHeight) ~= "number" then native.breakoutLayout.spellsHeight = 390 end
    if native.autoResetOnChallengeStart == nil then native.autoResetOnChallengeStart = true end
    if native.autoSwapChallengeSessions == nil then native.autoSwapChallengeSessions = false end
    local app = native.appearance.global

    local isPerWindow = editingWindowID > 0
    local function placeOverrideRow(s, label, wrapper, pendingRef)
        local cell = row(s.frame, label, wrapper)
        if isPerWindow then
            s.AddRow(cell)
            return nil
        else
            if pendingRef then
                s.AddRow(pendingRef, cell)
                return nil
            end
            return cell
        end
    end

    L.headerAt(ns.L["Editing Window"])
    local sEdit = L.sectionAt()
    local editingOptions = { { value = 0, text = ns.L["Global (apply to all windows)"] } }
    for id, w in pairs(native.windows or {}) do
        local displayName = (w and w.name and w.name ~= "") and w.name or (ns.L["Window "] .. id)
        table.insert(editingOptions, { value = id, text = displayName .. ns.L[" (per-window overrides)"] })
    end
    table.sort(editingOptions, function(a, b) return a.value < b.value end)
    local state = { editing = editingWindowID }
    local editW = GUI:CreateFormDropdown(sEdit.frame, nil, editingOptions, "editing", state, function()
        editingWindowID = state.editing
        RebuildPage()
    end, { description = ns.L["Pick 'Global' to edit shared appearance, or a specific window to set per-window overrides. Each appearance widget below shows an Override toggle in per-window mode."] })
    sEdit.AddRow(row(sEdit.frame, ns.L["Editing"], editW))
    L.closeSection(sEdit)

    if isPerWindow or _G.QUI_SEARCH_HARVEST then
        local windowState = native.windows and native.windows[isPerWindow and editingWindowID or 1]
        if windowState then
            if not _G.QUI_SEARCH_HARVEST
                and rawget(windowState, "autoSwapChallengeSessions") == nil then
                windowState.autoSwapChallengeSessions = native.autoSwapChallengeSessions == true
            end
            L.headerAt(ns.L["Window Behavior"])
            local sWindow = L.sectionAt()
            local autoCurrentW = GUI:CreateFormCheckbox(sWindow.frame, nil, "autoCurrentOnCombat", windowState, ApplyNative,
                { description = ns.L["When entering combat, switch this window from a previous segment to Current. Overall is left unchanged."] })
            local syncW = GUI:CreateFormCheckbox(sWindow.frame, nil, "syncSegments", windowState, ApplyNative,
                { description = ns.L["Selecting a segment in this window also switches every other window with segment sync enabled."] })
            sWindow.AddRow(row(sWindow.frame, ns.L["Auto Current on Combat"], autoCurrentW), row(sWindow.frame, ns.L["Sync Segment Selection"], syncW))

            local autoSwapW = GUI:CreateFormCheckbox(sWindow.frame, nil, "autoSwapChallengeSessions", windowState, ApplyNative,
                { description = ns.L["Switch this window from Overall to Current when a Mythic+ key starts, then back to Overall when it completes."] })
            local hideTimerW = GUI:CreateFormCheckbox(sWindow.frame, nil, "hideTimer", windowState, ApplyNative,
                { description = ns.L["Hide the session timer in this window's header."] })
            sWindow.AddRow(row(sWindow.frame, ns.L["Auto Swap Current/Overall"], autoSwapW), row(sWindow.frame, ns.L["Hide Timer"], hideTimerW))

            local mythicTypeW = GUI:CreateFormDropdown(sWindow.frame, nil, MYTHIC_START_TYPE_OPTIONS,
                "mythicStartDMType", windowState, ApplyNative,
                { description = ns.L["Switch this window to the selected meter type when a Mythic+ key starts. Off leaves its type unchanged."] })
            sWindow.AddRow(row(sWindow.frame, ns.L["Default Meter Type on M+ Start"], mythicTypeW))
            L.closeSection(sWindow)
        end
    end

    L.headerAt(ns.L["Behavior"])
    local sBeh = L.sectionAt()

    local visibilityOptions = {
        { text = ns.L["Always"],    value = "always"   },
        { text = ns.L["In Combat"], value = "inCombat" },
        { text = ns.L["Hidden"],    value = "hidden"   },
    }
    local visW = GUI:CreateFormDropdown(sBeh.frame, nil, visibilityOptions, "visibility", native, ApplyNative,
        { description = ns.L["When the native meter is visible. Always = shown at all times; In Combat = only during combat; Hidden = meter exists but is invisible."] })
    local refCW = GUI:CreateFormSlider(sBeh.frame, nil, 0.1, 2.0, 0.1, "refreshRateCombat", native, ApplyNative,
        { description = ns.L["How often (seconds) the meter refreshes in combat (0.1-2.0)."] })
    sBeh.AddRow(row(sBeh.frame, ns.L["Visibility"], visW), row(sBeh.frame, ns.L["Refresh Rate (Combat)"], refCW))

    local refIW = GUI:CreateFormSlider(sBeh.frame, nil, 0.5, 5.0, 0.1, "refreshRateIdle", native, ApplyNative,
        { description = ns.L["How often (seconds) the meter refreshes outside combat (0.5-5.0)."] })
    local hoverW = GUI:CreateFormCheckbox(sBeh.frame, nil, "showHoverTooltip", native, ApplyNative,
        { description = ns.L["Show a fresh spell and target breakdown when hovering a row. Restricted combat rows use a summary tooltip instead."] })
    sBeh.AddRow(row(sBeh.frame, ns.L["Refresh Rate (Idle)"], refIW), row(sBeh.frame, ns.L["Show Hover Tooltip"], hoverW))

    local hoverScaleW = GUI:CreateFormSlider(sBeh.frame, nil, 50, 150, 5, "hoverTooltipScale", native, ApplyNative,
        { description = ns.L["Scale of the row-hover breakdown, as a percentage (50-150)."] })
    local allHoverSpellsW = GUI:CreateFormCheckbox(sBeh.frame, nil, "showAllBreakdownSpells", native, ApplyNative,
        { description = ns.L["Show up to 15 spells in row-hover breakdowns. Turn off for the compact 8-spell limit."] })
    sBeh.AddRow(row(sBeh.frame, ns.L["Hover Tooltip Scale (%)"], hoverScaleW), row(sBeh.frame, ns.L["Show All Hover Spells"], allHoverSpellsW))

    local pinW = GUI:CreateFormCheckbox(sBeh.frame, nil, "showPinnedSelf", native, ApplyNative,
        { description = ns.L["If the local player isn't in the visible top-N, show them at the bottom anyway."] })
    local breakdownAnchorOptions = {
        { value = "row",    text = ns.L["Above hovered row (default)"] },
        { value = "center", text = ns.L["Center of screen"] },
        { value = "left",   text = ns.L["Left of meter"] },
        { value = "right",  text = ns.L["Right of meter"] },
    }
    local breakW = GUI:CreateFormDropdown(sBeh.frame, nil, breakdownAnchorOptions, "breakdownAnchor", native, ApplyNative,
        { description = ns.L["Where the rich row-hover breakdown appears."] })
    sBeh.AddRow(row(sBeh.frame, ns.L["Show Pinned Self"], pinW), row(sBeh.frame, ns.L["Breakdown Preview Position"], breakW))

    local absorbW = GUI:CreateFormCheckbox(sBeh.frame, nil, "combineAbsorbsIntoHealing", native, ApplyNative,
        { description = ns.L["When ON (default), Healing Done / HPS sum each source's healing AND absorb shields. Turn off for pure HealingDone (matching Blizzard's stock meter)."] })
    local shortNameW = GUI:CreateFormCheckbox(sBeh.frame, nil, "shortenNames", native, ApplyNative,
        { description = ns.L["When ON (default), hide realm names: show \"Name\" instead of \"Name-Realm\" for cross-realm players on rows, tooltips, and the breakdown popup."] })
    sBeh.AddRow(row(sBeh.frame, ns.L["Include Absorbs in Healing"], absorbW), row(sBeh.frame, ns.L["Hide Realm Names"], shortNameW))

    local spellTooltipW = GUI:CreateFormCheckbox(sBeh.frame, nil, "showSpellTooltips", native, ApplyNative,
        { description = ns.L["Show Blizzard's native spell tooltip when hovering a spell row in a breakdown."] })
    sBeh.AddRow(row(sBeh.frame, ns.L["Show Spell Tooltips"], spellTooltipW))

    local autoResetW = GUI:CreateFormCheckbox(sBeh.frame, nil, "autoResetOnChallengeStart", native, ApplyNative,
        { description = ns.L["When ON (default), clear all damage-meter sessions when a Mythic+ key starts so Overall begins at zero for that run."] })
    sBeh.AddRow(row(sBeh.frame, ns.L["Auto Reset on Key Start"], autoResetW))

    local numberFormatOptions = {
        { value = "minimal",  text = ns.L["Minimal (1K / 2M)"] },
        { value = "compact",  text = ns.L["Compact (1.5K / 2.4M)"] },
        { value = "complete", text = ns.L["Complete (1,500 / 2,400,000)"] },
    }
    local iconStyleOptions = {
        { value = "spec",  text = ns.L["Spec icon (when available)"] },
        { value = "class", text = ns.L["Class icon"] },
        { value = "none",  text = ns.L["None"] },
    }
    local numW = BuildOverrideWidget(sBeh.frame, app, "numberFormat", ApplyNative,
        function(p, bt)
            return GUI:CreateFormDropdown(p, nil, numberFormatOptions, "numberFormat", bt, ApplyNative,
                { description = ns.L["How damage / healing values are formatted in row text and tooltips."] })
        end)
    local iconW = BuildOverrideWidget(sBeh.frame, app, "iconStyle", ApplyNative,
        function(p, bt)
            return GUI:CreateFormDropdown(p, nil, iconStyleOptions, "iconStyle", bt, ApplyNative,
                { description = ns.L["Which icon to show on each row."] })
        end)
    local showSecW = BuildOverrideWidget(sBeh.frame, app, "showSecondaryValue", ApplyNative,
        function(p, bt)
            return GUI:CreateFormCheckbox(p, nil, "showSecondaryValue", bt, ApplyNative,
                { description = ns.L["When ON (default), rows show the other metric in parentheses — e.g. DPS mode shows 1.5M (42.3M). Turn off to show only the primary value."] })
        end)
    local pending = placeOverrideRow(sBeh, ns.L["Number Format"], numW, nil)
    pending = placeOverrideRow(sBeh, ns.L["Icon Style"], iconW, pending)
    pending = placeOverrideRow(sBeh, ns.L["Show Secondary Value"], showSecW, pending)
    if pending then sBeh.AddRow(pending) end
    L.closeSection(sBeh)

    L.headerAt(ns.L["Appearance: Bars"])
    local sBars = L.sectionAt()
    local textures = GetTextureList()

    local function override(parent, key, builder)
        return BuildOverrideWidget(parent, app, key, ApplyNative, builder)
    end

    local hW = override(sBars.frame, "barHeight", function(p, bt)
        return GUI:CreateFormSlider(p, nil, 12, 30, 1, "barHeight", bt, ApplyNative,
            { description = ns.L["Pixel height of each damage row (12-30)."] })
    end)
    local spaceW = override(sBars.frame, "barSpacing", function(p, bt)
        return GUI:CreateFormSlider(p, nil, 0, 8, 1, "barSpacing", bt, ApplyNative,
            { description = ns.L["Pixel gap between rows (0-8)."] })
    end)
    pending = placeOverrideRow(sBars, ns.L["Bar Height"], hW, nil)
    pending = placeOverrideRow(sBars, ns.L["Bar Spacing"], spaceW, pending)

    local texW = BuildNestedOverrideWidget(sBars.frame, app, "textures", "bar", ApplyNative,
        function(p, bt)
            return GUI:CreateFormDropdown(p, nil, textures, "bar", bt, ApplyNative,
                { description = ns.L["LSM statusbar texture for the bar fill. (default) keeps the QUI built-in WHITE8x8."] })
        end)
    local fillW = override(sBars.frame, "barFillAlpha", function(p, bt)
        return GUI:CreateFormSlider(p, nil, 0.1, 1.0, 0.05, "barFillAlpha", bt, ApplyNative,
            { description = ns.L["Opacity of the bar fill (0.1-1.0)."] })
    end)
    local winBgW = override(sBars.frame, "windowBgAlpha", function(p, bt)
        return GUI:CreateFormSlider(p, nil, 0, 1, 0.05, "windowBgAlpha", bt, ApplyNative,
            { description = ns.L["Opacity of the window background, independent of the bars (0-1)."] })
    end)
    pending = placeOverrideRow(sBars, ns.L["Bar Texture"], texW, pending)
    pending = placeOverrideRow(sBars, ns.L["Bar Fill Alpha"], fillW, pending)
    pending = placeOverrideRow(sBars, ns.L["Window Background Opacity"], winBgW, pending)

    local rowBgW = override(sBars.frame, "showRowBackground", function(p, bt)
        return GUI:CreateFormCheckbox(p, nil, "showRowBackground", bt, ApplyNative,
            { description = ns.L["Show the dark trough behind each row's colored fill."] })
    end)
    local classW = override(sBars.frame, "useClassColor", function(p, bt)
        return GUI:CreateFormCheckbox(p, nil, "useClassColor", bt, ApplyNative,
            { description = ns.L["Color bars by class instead of accent/custom."] })
    end)
    local classNamesW = override(sBars.frame, "useClassColorNames", function(p, bt)
        return GUI:CreateFormCheckbox(p, nil, "useClassColorNames", bt, ApplyNative,
            { description = ns.L["Color each row's player name by class instead of the Row Name color."] })
    end)
    local accentW = override(sBars.frame, "barColorAccent", function(p, bt)
        return GUI:CreateFormCheckbox(p, nil, "barColorAccent", bt, ApplyNative,
            { description = ns.L["When class color is off, use QUI accent color. Otherwise the custom Bar Color below is used."] })
    end)
    pending = placeOverrideRow(sBars, ns.L["Show Row Background"], rowBgW, pending)
    pending = placeOverrideRow(sBars, ns.L["Use Class Color"], classW, pending)
    pending = placeOverrideRow(sBars, ns.L["Class Color Names"], classNamesW, pending)
    pending = placeOverrideRow(sBars, ns.L["Use Accent (class off)"], accentW, pending)

    local colorW = override(sBars.frame, "barColor", function(p, bt)
        return GUI:CreateFormColorPicker(p, nil, "barColor", bt, ApplyNative, nil,
            { description = ns.L["Custom bar color used when both Use Class Color and Use Accent are off."] })
    end)
    pending = placeOverrideRow(sBars, ns.L["Custom Bar Color"], colorW, pending)
    if pending then sBars.AddRow(pending) end
    L.closeSection(sBars)

    local outlineOptions = {
        { value = "",             text = ns.L["None"] },
        { value = "OUTLINE",      text = ns.L["Outline"] },
        { value = "THICKOUTLINE", text = ns.L["Thick Outline"] },
    }
    local fontList = GetFontList()
    local fonts = app.fonts or {}
    app.fonts = fonts

    local function ResolveFontSlot(slotKey)
        if editingWindowID == 0 then
            return fonts[slotKey] or {}, true
        end
        local has = NestedHasOverride("fonts", slotKey)
        local s = has and (GetNestedOverrideTarget("fonts")[slotKey] or {}) or (fonts[slotKey] or {})
        return s, has
    end

    local function BuildFontSlotCard(slotKey, label)
        L.headerAt(label)
        local s = L.sectionAt()

        if editingWindowID > 0 then
            local hasOverride = NestedHasOverride("fonts", slotKey)
            local slotState = { override = hasOverride }
            local slotToggle = GUI:CreateFormToggle(s.frame, nil, "override", slotState, function(val)
                local target = GetNestedOverrideTarget("fonts")
                if val then
                    if not target[slotKey] then
                        local g = fonts[slotKey] or {}
                        target[slotKey] = { name = g.name, size = g.size, outline = g.outline }
                    end
                else
                    target[slotKey] = nil
                end
                ApplyNative()
                RebuildPage()
            end)
            s.AddRow(row(s.frame, string.format(ns.L["Override %s font slot"], label), slotToggle))
        end

        local slot, enabled = ResolveFontSlot(slotKey)

        local fontW = GUI:CreateFormDropdown(s.frame, nil, fontList, "name", slot, ApplyNative,
            { description = string.format(ns.L["LSM font for %s."], label) })
        if not enabled then fontW:SetAlpha(0.4); if fontW.EnableMouse then fontW:EnableMouse(false) end end
        local sizeW = GUI:CreateFormSlider(s.frame, nil, 8, 22, 1, "size", slot, ApplyNative,
            { description = ns.L["Font size in pixels."] })
        if not enabled then sizeW:SetAlpha(0.4); if sizeW.EnableMouse then sizeW:EnableMouse(false) end end
        s.AddRow(row(s.frame, ns.L["Font"], fontW), row(s.frame, ns.L["Size"], sizeW))

        local outW = GUI:CreateFormDropdown(s.frame, nil, outlineOptions, "outline", slot, ApplyNative,
            { description = ns.L["Text outline for readability."] })
        if not enabled then outW:SetAlpha(0.4); if outW.EnableMouse then outW:EnableMouse(false) end end
        s.AddRow(row(s.frame, ns.L["Outline"], outW))
        L.closeSection(s)
    end

    L.headerAt(ns.L["Appearance: Fonts"])
    BuildFontSlotCard("rowName", ns.L["Row Name"])
    BuildFontSlotCard("rowValue", ns.L["Row Value"])
    BuildFontSlotCard("header", ns.L["Header"])

    L.headerAt(ns.L["Appearance: Colors"])
    local sCol = L.sectionAt()

    if editingWindowID == 0 then
        local presetOptions = {
            { value = "dark",  text = ns.L["Dark"]  },
            { value = "light", text = ns.L["Light"] },
        }
        local presetState = { preset = app.themePreset }
        local presetW = GUI:CreateFormDropdown(sCol.frame, nil, presetOptions, "preset", presetState,
            function()
                ApplyThemePreset(app, presetState.preset)
                ApplyNative()
                RebuildPage()
            end,
            { description = ns.L["One-click Dark or Light color theme. Overwrites the Window Background, Row Name, and Row Value colors below."] })
        sCol.AddRow(row(sCol.frame, ns.L["Theme Preset"], presetW))
    end

    local function nestedColor(parent, leafKey, desc)
        return BuildNestedOverrideWidget(parent, app, "colors", leafKey, ApplyNative,
            function(p, bt)
                return GUI:CreateFormColorPicker(p, nil, leafKey, bt, ApplyNative, nil,
                    { description = desc })
            end)
    end

    local bgW = nestedColor(sCol.frame, "bg", ns.L["Background fill color for the meter window."])
    local headerColorW = nestedColor(sCol.frame, "headerText", ns.L["Color of the meter-type label and session timer. (Default: QUI accent.)"])
    pending = placeOverrideRow(sCol, ns.L["Window Background"], bgW, nil)
    pending = placeOverrideRow(sCol, ns.L["Header Text"], headerColorW, pending)

    local rowNameW = nestedColor(sCol.frame, "rowName", ns.L["Color of the player-name text on each row."])
    local rowValueW = nestedColor(sCol.frame, "rowValue", ns.L["Color of the damage / healing number on each row."])
    pending = placeOverrideRow(sCol, ns.L["Row Name"], rowNameW, pending)
    pending = placeOverrideRow(sCol, ns.L["Row Value"], rowValueW, pending)

    local borderW = nestedColor(sCol.frame, "border", ns.L["Window border color. (Default: QUI accent.)"])
    pending = placeOverrideRow(sCol, ns.L["Border"], borderW, pending)
    if pending then sCol.AddRow(pending) end
    L.closeSection(sCol)

    local SESSION_NAMES = { [0] = ns.L["Overall"], [1] = ns.L["Current"], [2] = ns.L["Expired"] }

    local function CountWindows()
        local n = 0
        for _ in pairs(native.windows or {}) do n = n + 1 end
        return n
    end

    L.headerAt(ns.L["Windows"])
    local windowsFrame = CreateFrame("Frame", nil, tabContent)
    local windowsHeight = (CountWindows() + 1) * FORM_ROW + 8
    L.placeCustom(windowsFrame, windowsHeight)

    local renderedWindows = native.windows
    local function IsRenderedProfileCurrent(windowID, winRef)
        local curProfile = GetActiveProfile()
        if curProfile ~= db then return false end
        local curNative = curProfile and curProfile.damageMeter and curProfile.damageMeter.native or nil
        if curNative ~= native then return false end
        local curWindows = curNative and curNative.windows or nil
        if curWindows ~= renderedWindows then return false end
        if windowID ~= nil and (not curWindows or curWindows[windowID] ~= winRef) then
            return false
        end
        return true
    end

    local windows = renderedWindows or {}
    local ids = {}
    for id in pairs(windows) do table.insert(ids, id) end
    table.sort(ids)

    local qFont = GUI.GetFontPath and GUI:GetFontPath() or "Fonts\\FRIZQT__.TTF"
    local qC = GUI and GUI.Colors

    local wy = -4
    for _, id in ipairs(ids) do
        local ws = windows[id]
        local typeLabel = TYPE_NAMES[ws.damageMeterType] or (ns.L["Type "] .. tostring(ws.damageMeterType))
        local sessionLabel = SESSION_NAMES[ws.sessionType] or (ns.L["Session "] .. tostring(ws.sessionType))
        local autoName = string.format(ns.L["Window %1$d — %2$s / %3$s"], id, typeLabel, sessionLabel)
        local windowID = id
        if not ws.name or ws.name == "" then ws.name = autoName end

        local nameEdit = GUI:CreateFormEditBox(windowsFrame, nil, "name", ws, function()
            RebuildPage()
        end, { width = 220, maxLetters = 60 },
            { description = ns.L["Display name for this window. Leave blank to auto-name from the window's metric and session type."] })
        nameEdit:SetPoint("TOPLEFT", windowsFrame, "TOPLEFT", 0, wy - 4)

        local hideToggle = GUI:CreateFormToggle(windowsFrame, nil, "hidden", ws, function()
            ApplyNative()
        end, { description = ns.L["Hide this window without deleting it. The window keeps its layout and overrides and reappears when toggled back on."] })
        hideToggle:SetPoint("LEFT", nameEdit, "RIGHT", 12, 0)

        local hideText = windowsFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        CJKFont(hideText, qFont, 12, "")
        if qC and qC.text then
            hideText:SetTextColor(qC.text[1] or 1, qC.text[2] or 1, qC.text[3] or 1, qC.text[4] or 1)
        end
        hideText:SetText(ns.L["Hide"])
        hideText:SetPoint("LEFT", hideToggle, "RIGHT", 6, 0)

        local delBtn = GUI:CreateButton(windowsFrame, ns.L["Delete"], 70, 22, function()
            if not IsRenderedProfileCurrent(windowID, ws) then
                RebuildPage()
                return
            end
            local ok, reason = EnsureDamageMeterLoaded(FlushDeferredDamageMeterWindowOps, ClearPendingWindowOps)
            if ok then
                local mod = GetMod()
                if mod and mod.WindowManager and mod.WindowManager.DeleteWindow then
                    mod.WindowManager:DeleteWindow(windowID)
                end
                RebuildPage()
            elseif reason == "combat" then
                QueuePendingWindowOp(GetActiveProfile(), "delete", windowID)
            end
        end, "ghost")
        delBtn:SetPoint("TOPRIGHT", windowsFrame, "TOPRIGHT", -4, wy - 4)
        GUI:AttachTooltip(delBtn, ns.L["Permanently remove this window. Its layout and per-window overrides are lost."], ns.L["Delete Window"])

        wy = wy - FORM_ROW
    end

    local count = #ids
    local addLabel = (count >= 5) and ns.L["+ Add Window  (cap is 5)"] or ns.L["+ Add Window"]
    local addBtn = GUI:CreateButton(windowsFrame, addLabel, 380, 22, function()
        if not IsRenderedProfileCurrent() then
            RebuildPage()
            return
        end
        local ok, reason = EnsureDamageMeterLoaded(FlushDeferredDamageMeterWindowOps, ClearPendingWindowOps)
        if ok then
            SpawnNewDamageMeterWindow()
        elseif reason == "combat" then
            QueuePendingWindowOp(GetActiveProfile(), "add")
        end
    end, "ghost")
    addBtn:SetPoint("TOPLEFT", windowsFrame, "TOPLEFT", 0, wy)
    if count >= 5 then addBtn:Disable() end
    GUI:AttachTooltip(addBtn,
        ns.L["Create a new damage meter window. The new window starts with global appearance and can be customized via the Editing Window selector. Up to 5 windows are supported."],
        ns.L["Add Window"])

    return L.finish()
end

ns.QUI_NativeDamageMeterOptions = {
    BuildNativeDamageMeterTab = BuildNativeDamageMeterTab,
}

if Registry and Schema
    and type(Registry.RegisterFeature) == "function"
    and type(Schema.Feature) == "function"
    and type(Schema.Section) == "function" then
    Registry:RegisterFeature(Schema.Feature({
        id          = "damageMeterNativePage",
        category    = "gameplay",
        nav         = { tileId = "gameplay", subPageIndex = NATIVE_DM_SUBPAGE_INDEX },
        sections    = {
            Schema.Section({
                id        = "settings",
                kind      = "page",
                minHeight = 80,
                build     = BuildNativeDamageMeterTab,
            }),
        },
    }))
end
