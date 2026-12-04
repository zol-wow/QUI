local ADDON_NAME, ns = ...
local QUI = QUI
local GUI = QUI.GUI
local C = GUI.Colors
local Shared = ns.QUI_Options
local Opts = Shared
local SkinBase = ns.SkinBase

local PADDING = Shared.PADDING
local CreateScrollableContent = Shared.CreateScrollableContent
local GetDB = Shared.GetDB
local GetTextureList = Shared.GetTextureList
local GetFontList = Shared.GetFontList
local ACTION_BARS_SEARCH_TILE_ID = "action_bars"
local ACTION_BARS_GENERAL_FEATURE_ID = "actionBarsGeneral"
local ACTION_BARS_GENERAL_SUB_PAGE_INDEX = 1

local Helpers = ns.Helpers
local GetCore = Helpers.GetCore
local Settings = ns.Settings
local Registry = Settings and Settings.Registry
local Schema = Settings and Settings.Schema

local function ResolveContext()
    local db = GetDB()
    if not db or not db.actionBars then return nil end
    return {
        db = db,
        actionBars = db.actionBars,
        global = db.actionBars.global,
        fade = db.actionBars.fade,
        bars = db.actionBars.bars,
    }
end

local function RefreshActionBars()
    if _G.QUI_RefreshActionBars then _G.QUI_RefreshActionBars() end
end

local actionBarsGlobalFallback = setmetatable({}, {
    __index = function(_, key)
        local bars = ns.ActionBarsOwned
        if key == "assistedHighlight" and bars and bars.GetNativeAssistedHighlight then
            return bars.GetNativeAssistedHighlight()
        end
    end,
})

local function RegisterActionBarsGlobalFallback()
    if not GUI.RegisterFormFallback then return end
    local db = GetDB()
    local global = db and db.actionBars and db.actionBars.global
    if global then
        GUI:RegisterFormFallback(global, actionBarsGlobalFallback)
    end
end

RegisterActionBarsGlobalFallback()
if QUI.db and QUI.db.RegisterCallback then
    for _, event in ipairs({ "OnProfileChanged", "OnProfileCopied", "OnProfileReset" }) do
        QUI.db.RegisterCallback(actionBarsGlobalFallback, event, RegisterActionBarsGlobalFallback)
    end
end

local function RefreshActionBarFade()
    if _G.QUI_RefreshActionBarFade then _G.QUI_RefreshActionBarFade() end
end

local function Unavailable(parent, label)
    local t = GUI:CreateLabel(parent, (label or ns.L["Action Bars"]) .. ns.L[" settings not available. Please /reload."], 12, C.text)
    t:SetPoint("TOPLEFT", PADDING, -15)
end

local function MakeSectionLayout(tabContent)
    local layout = ns.QUI_SettingsLayoutShared.MakeLayout(tabContent)
    return layout.headerAt, layout.sectionAt, layout.closeSection, layout.getY
end

local BAR_OPTIONS = {
    { value = "bar1", text = ns.L["Bar 1"] }, { value = "bar2", text = ns.L["Bar 2"] },
    { value = "bar3", text = ns.L["Bar 3"] }, { value = "bar4", text = ns.L["Bar 4"] },
    { value = "bar5", text = ns.L["Bar 5"] }, { value = "bar6", text = ns.L["Bar 6"] },
    { value = "bar7", text = ns.L["Bar 7"] }, { value = "bar8", text = ns.L["Bar 8"] },
}
local PreviewState = {
    bar = "bar1",
    refresh = nil,
}
local SelectedBarState = {
    key = "bar1",
}
local SelectedBarListeners = setmetatable({}, { __mode = "k" })

local function NotifySelectedBarChanged(origin)
    for owner, callback in pairs(SelectedBarListeners) do
        if owner and callback then
            local ok = ns.SafeCall("bulkhead", callback, SelectedBarState.key, origin)
            if not ok then
                SelectedBarListeners[owner] = nil
            end
        end
    end
end

local function RegisterSelectedBarListener(owner, callback)
    if owner and type(callback) == "function" then
        SelectedBarListeners[owner] = callback
    end
end

local function GetSelectedBar()
    return SelectedBarState.key
end

local function SetSelectedBar(barKey, origin)
    if type(barKey) ~= "string" or barKey == "" then return end

    local isPreviewable = ns.QUI_ActionBarsPreviewDriver
        and ns.QUI_ActionBarsPreviewDriver.IsPreviewable(barKey)
    local changedSelection = SelectedBarState.key ~= barKey
    local changedPreview = isPreviewable and PreviewState.bar ~= barKey

    SelectedBarState.key = barKey
    if isPreviewable then
        PreviewState.bar = barKey
    end

    if changedSelection or changedPreview then
        NotifySelectedBarChanged(origin)
    end
end

local function SetActionBarsPreviewBar(barKey)
    if not (ns.QUI_ActionBarsPreviewDriver
        and ns.QUI_ActionBarsPreviewDriver.IsPreviewable(barKey)) then
        return
    end
    SetSelectedBar(barKey, "preview")
    if ns.QUI_ActionBarsPreviewDriver.SetSelectedBar then
        ns.QUI_ActionBarsPreviewDriver.SetSelectedBar(barKey)
    end
    if PreviewState.refresh then PreviewState.refresh() end
end

local function BuildActionBarsPreview(pv)
    local border = (GUI.Colors and GUI.Colors.border) or { 1, 1, 1, 0.06 }

    local selectedBar = GetSelectedBar()
    if ns.QUI_ActionBarsPreviewDriver
        and ns.QUI_ActionBarsPreviewDriver.IsPreviewable(selectedBar) then
        PreviewState.bar = selectedBar
    end

    if not pv._quiPreviewSurface then
        local fill = pv:CreateTexture(nil, "BACKGROUND")
        fill:SetAllPoints(pv)
        fill:SetColorTexture(0, 0, 0, 0.2)
        if ns.UIKit and ns.UIKit.CreateBorderLines then
            ns.UIKit.CreateBorderLines(pv)
            ns.UIKit.UpdateBorderLines(pv, 1, border[1], border[2], border[3], 0.15, false)
        end
    end

    local lbl = pv:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    if SkinBase and SkinBase.SkinFontString then
        SkinBase.SkinFontString(lbl, { fontOnly = true, font = GUI:GetFontPath(), outline = "" })
    end
    lbl:SetPoint("TOPLEFT", pv, "TOPLEFT", 8, -6)
    lbl:SetText(ns.L["Live Preview"])
    lbl:SetTextColor(0.6, 0.6, 0.6, 1)

    if ns.QUI_ActionBarsPreviewDriver and ns.QUI_ActionBarsPreviewDriver.Build then
        pv._quiPreviewChromeHeight = 42
        pv._quiPreviewHost = ns.QUI_ActionBarsPreviewDriver.Build(pv, {
            autoHeight = true,
            chromeHeight = 42,
            minHeight = 66,
            verticalPadding = 2,
        })
    end

    PreviewState.refresh = ns.QUI_ActionBarsPreviewDriver and ns.QUI_ActionBarsPreviewDriver.Refresh
    if PreviewState.refresh then PreviewState.refresh() end

    local selector = GUI:CreateFormDropdown(pv, nil, BAR_OPTIONS,
        "bar", PreviewState, function(val)
            SetActionBarsPreviewBar(val)
        end,
        { description = ns.L["Pick which action bar the preview panel renders. This only affects the preview above — it does not change any saved settings."] })
    selector:ClearAllPoints()
    selector:SetPoint("TOPRIGHT", pv, "TOPRIGHT", -8, -4)
    selector:SetSize(80, 22)
    pv._quiPreviewHeader = selector
    pv._quiPreviewCollapsedHeight = 30

    RegisterSelectedBarListener(pv, function(barKey, origin)
        if not (ns.QUI_ActionBarsPreviewDriver
            and ns.QUI_ActionBarsPreviewDriver.IsPreviewable(barKey)) then
            return
        end
        PreviewState.bar = barKey
        if selector and selector.SetValue then
            selector.SetValue(barKey, true)
        end
        if origin ~= "preview" and ns.QUI_ActionBarsPreviewDriver.SetSelectedBar then
            ns.QUI_ActionBarsPreviewDriver.SetSelectedBar(barKey)
        end
        if origin ~= "preview" and PreviewState.refresh then
            PreviewState.refresh()
        end
    end)

    pv:RegisterEvent("ACTIONBAR_SLOT_CHANGED")
    pv:RegisterEvent("UPDATE_BINDINGS")
    pv:RegisterEvent("PLAYER_ENTERING_WORLD")
    pv:SetScript("OnEvent", function(self)
        if self:IsVisible() and PreviewState.refresh then
            PreviewState.refresh()
        end
    end)

    local _accum = 0
    pv:SetScript("OnUpdate", function(self, elapsed)
        _accum = _accum + elapsed
        if _accum < 1.0 then return end
        _accum = 0
        if PreviewState.refresh then PreviewState.refresh() end
    end)
end

local function BuildMasterSettingsTab(tabContent)
    local ctx = ResolveContext()
    if not ctx then Unavailable(tabContent, ns.L["Action Bars"]); return end
    local global = ctx.global

    GUI:SetSearchContext({
        tabIndex = 8,
        tabName = "Action Bars",
        subTabIndex = 1,
        subTabName = "General",
        tileId = ACTION_BARS_SEARCH_TILE_ID,
        subPageIndex = ACTION_BARS_GENERAL_SUB_PAGE_INDEX,
        featureId = ACTION_BARS_GENERAL_FEATURE_ID,
        category = "frames",
    })

    local headerAt, sectionAt, closeSection, getY = MakeSectionLayout(tabContent)

    headerAt(ns.L["Auras"])
    local sAuras = sectionAt()
    local openAurasBtn = GUI:CreateButton(sAuras.frame, ns.L["Open Auras"], 140, 26, function()
        if GUI.NavigateTo then
            GUI:NavigateTo(21, 3)
        end
    end)
    sAuras.AddRow(Opts.BuildSettingRow(sAuras.frame, ns.L["Aura settings have moved to the Auras section."], openAurasBtn))
    closeSection(sAuras)

    local lockOptions = {
        {value = "unlocked", text = ns.L["Unlocked"]},
        {value = "shift", text = ns.L["Locked - Shift to drag"]},
        {value = "alt", text = ns.L["Locked - Alt to drag"]},
        {value = "ctrl", text = ns.L["Locked - Ctrl to drag"]},
        {value = "none", text = ns.L["Fully Locked"]},
    }
    local lockProxy = setmetatable({}, {
        __index = function(t, k)
            if k == "buttonLock" then
                local isLocked = GetCVar("lockActionBars") == "1"
                if not isLocked then return "unlocked" end
                local modifier = GetModifiedClick("PICKUPACTION") or "SHIFT"
                if modifier == "NONE" then return "none" end
                return modifier:lower()
            end
        end,
        __newindex = function(t, k, v)
            if InCombatLockdown() then return end
            if k == "buttonLock" and type(v) == "string" then
                if v == "unlocked" then SetCVar("lockActionBars", "0")
                else
                    SetCVar("lockActionBars", "1")
                    SetModifiedClick("PICKUPACTION", (v == "none") and "NONE" or v:upper())
                    SaveBindings(GetCurrentBindingSet())
                end
            end
        end
    })

    headerAt(ns.L["General"])
    local s1 = sectionAt()

    local lockDD = GUI:CreateFormDropdown(s1.frame, nil, lockOptions,
        "buttonLock", lockProxy, RefreshActionBars,
        { description = ns.L["Control whether action buttons can be dragged. Choose a modifier to unlock them on the fly or lock the bars fully."] })
    lockDD:HookScript("OnShow", function(self) self.SetValue(lockProxy.buttonLock, true) end)
    s1.AddRow(
        Opts.BuildSettingRow(s1.frame, ns.L["Button Lock"], lockDD)
    )

    local showTipsW = GUI:CreateFormToggle(s1.frame, nil, "showTooltips", global, nil,
        { description = ns.L["Show the ability tooltip when hovering an action button."] })
    local hideEmptyW = GUI:CreateFormToggle(s1.frame, nil, "hideEmptySlots", global, RefreshActionBars,
        { description = ns.L["Hide empty action slots so only buttons with abilities are visible."] })
    s1.AddRow(
        Opts.BuildSettingRow(s1.frame, ns.L["Show Tooltips"], showTipsW),
        Opts.BuildSettingRow(s1.frame, ns.L["Hide Empty Slots"], hideEmptyW)
    )

    if ns.Client and ns.Client.isForever then
        local upgradeRanksW = GUI:CreateFormToggle(s1.frame, nil, "autoUpgradeSpellRanks", global, RefreshActionBars,
            { description = ns.L["When you learn a higher spell rank, replace the previous highest rank on your action bars. Lower ranks and macros stay unchanged. Updates wait until combat ends and your cursor is empty."] })
        s1.AddRow(Opts.BuildSettingRow(s1.frame, ns.L["Auto-upgrade Spell Ranks"], upgradeRanksW))
    end

    local qualityW = GUI:CreateFormToggle(s1.frame, nil, "showProfessionQuality", global, RefreshActionBars,
        { description = ns.L["Show a quality indicator on profession items placed on action bars."] })
    local keyPressW = GUI:CreateFormToggle(s1.frame, nil, "useOnKeyDown", global, function()
        if _G.QUI_ApplyUseOnKeyDown then _G.QUI_ApplyUseOnKeyDown() end
    end, { description = ns.L["Cast abilities on key press instead of key release for lower input latency."] })
    s1.AddRow(
        Opts.BuildSettingRow(s1.frame, ns.L["Show Crafted Item Quality"], qualityW),
        Opts.BuildSettingRow(s1.frame, ns.L["Cast on Key Press"], keyPressW)
    )

    local assistW = GUI:CreateFormToggle(s1.frame, nil, "assistedHighlight", global, function()
        if ns.ActionBarsOwned and ns.ActionBarsOwned.UpdateAllAssistedHighlights then
            ns.ActionBarsOwned.UpdateAllAssistedHighlights()
        end
    end, { description = ns.L["Highlight the suggested next ability based on your class rotation."] })
    if assistW.HookScript then
        assistW:HookScript("OnShow", function(self) self.Refresh() end)
    end
    s1.AddRow(Opts.BuildSettingRow(s1.frame, ns.L["Rotation Assist"], assistW))

    closeSection(s1)

    local function _toOpts(names)
        local o = {}
        for _, n in ipairs(names) do o[#o + 1] = { value = n, text = n } end
        return o
    end

    headerAt("Skins & Glows")
    local sSkin = sectionAt()

    local skinNames = (ns.IconSkin and ns.IconSkin.GetSkinList and ns.IconSkin.GetSkinList()) or { "Default" }
    local glowSources = (ns.IconGlow and ns.IconGlow.GetSourceList and ns.IconGlow.GetSourceList()) or { "QUI", "Off" }

    local extW = GUI:CreateFormToggle(sSkin.frame, nil, "externalSkinning", global, RefreshActionBars,
        { description = "When an external button-skinning addon is installed, let it skin QUI's action buttons instead of QUI's built-in skin." })
    local skinDD = GUI:CreateFormDropdown(sSkin.frame, nil, _toOpts(skinNames),
        "iconSkin", global, RefreshActionBars,
        { description = "Built-in button skin preset." })
    sSkin.AddRow(
        Opts.BuildSettingRow(sSkin.frame, "External Skinning", extW),
        Opts.BuildSettingRow(sSkin.frame, "Button Skin", skinDD)
    )

    local glowSrcDD = GUI:CreateFormDropdown(sSkin.frame, nil, _toOpts(glowSources),
        "glowSource", global, RefreshActionBars,
        { description = "Where proc / spell-activation glows come from." })
    local glowStyleDD = GUI:CreateFormDropdown(sSkin.frame, nil,
        { { value = "Button", text = "Button Glow" }, { value = "Pixel", text = "Pixel Glow" }, { value = "AutoCast", text = "AutoCast" } },
        "glowStyle", global, RefreshActionBars,
        { description = "Built-in glow animation style (used when Glow Source is QUI)." })
    sSkin.AddRow(
        Opts.BuildSettingRow(sSkin.frame, "Glow Source", glowSrcDD),
        Opts.BuildSettingRow(sSkin.frame, "Glow Style", glowStyleDD)
    )

    local glowColorSrcDD = GUI:CreateFormDropdown(sSkin.frame, nil,
        { { value = "theme", text = "Theme Accent" }, { value = "custom", text = "Custom" } },
        "glowColorSource", global, RefreshActionBars,
        { description = "Use the QUI theme accent color for proc glows, or a custom color." })
    sSkin.AddRow(
        Opts.BuildSettingRow(sSkin.frame, "Glow Color Source", glowColorSrcDD)
    )

    local glowColorW = GUI:CreateFormColorPicker(sSkin.frame, nil, "glowColor", global, RefreshActionBars, nil,
        { description = "Tint for Pixel / AutoCast glows (used when Glow Color Source is Custom)." })
    sSkin.AddRow(
        Opts.BuildSettingRow(sSkin.frame, "Glow Color", glowColorW)
    )

    local glowLinesW = GUI:CreateFormSlider(sSkin.frame, nil, 1, 16, 1, "glowLines", global, RefreshActionBars,
        { description = "Number of lines drawn around the button for the Pixel glow style." })
    local glowFreqW = GUI:CreateFormSlider(sSkin.frame, nil, 0.05, 1.0, 0.05, "glowFrequency", global, RefreshActionBars,
        { description = "Animation speed of the Pixel glow style. Lower is slower." })
    sSkin.AddRow(
        Opts.BuildSettingRow(sSkin.frame, "Pixel Glow Lines", glowLinesW),
        Opts.BuildSettingRow(sSkin.frame, "Glow Speed", glowFreqW)
    )

    local glowThickW = GUI:CreateFormSlider(sSkin.frame, nil, 1, 5, 1, "glowThickness", global, RefreshActionBars,
        { description = "Thickness of the lines in the Pixel glow style." })
    local glowPartW = GUI:CreateFormSlider(sSkin.frame, nil, 1, 12, 1, "glowParticles", global, RefreshActionBars,
        { description = "Number of particles in the AutoCast glow style." })
    sSkin.AddRow(
        Opts.BuildSettingRow(sSkin.frame, "Pixel Glow Thickness", glowThickW),
        Opts.BuildSettingRow(sSkin.frame, "AutoCast Particles", glowPartW)
    )

    local glowLengthW = GUI:CreateFormSlider(sSkin.frame, nil, 0, 20, 1, "glowLength", global, RefreshActionBars,
        { description = "Length of the lines in the Pixel glow style. 0 = auto (library default)." })
    local glowScaleW = GUI:CreateFormSlider(sSkin.frame, nil, 0.5, 2.0, 0.1, "glowScale", global, RefreshActionBars,
        { description = "Size of the particles in the AutoCast glow style." })
    sSkin.AddRow(
        Opts.BuildSettingRow(sSkin.frame, "Pixel Glow Length", glowLengthW),
        Opts.BuildSettingRow(sSkin.frame, "AutoCast Scale", glowScaleW)
    )

    closeSection(sSkin)

    headerAt(ns.L["Range & Usability"])
    local s2 = sectionAt()

    local rangeW = GUI:CreateFormToggle(s2.frame, nil, "rangeIndicator", global, RefreshActionBars,
        { description = ns.L["Tint action buttons when your target is out of range."] })
    local rangeColorW = GUI:CreateFormColorPicker(s2.frame, nil, "rangeColor", global, RefreshActionBars, nil,
        { description = ns.L["Color applied to buttons when the target is out of range."] })
    s2.AddRow(
        Opts.BuildSettingRow(s2.frame, ns.L["Out of Range Indicator"], rangeW),
        Opts.BuildSettingRow(s2.frame, ns.L["Out of Range Color"], rangeColorW)
    )

    local unusableW = GUI:CreateFormToggle(s2.frame, nil, "usabilityIndicator", global, RefreshActionBars,
        { description = ns.L["Dim action buttons when their ability can't currently be cast."] })
    local unusableColorW = GUI:CreateFormColorPicker(s2.frame, nil, "usabilityColor", global, RefreshActionBars, nil,
        { description = ns.L["Color overlay applied to unusable action buttons."] })
    s2.AddRow(
        Opts.BuildSettingRow(s2.frame, ns.L["Dim Unusable Buttons"], unusableW),
        Opts.BuildSettingRow(s2.frame, ns.L["Unusable Color"], unusableColorW)
    )

    local fastW = GUI:CreateFormToggle(s2.frame, nil, "fastUsabilityUpdates", global, RefreshActionBars,
        { description = ns.L["Update range and usability every frame instead of on a timer. Higher accuracy, slight CPU cost."] })
    local manaColorW = GUI:CreateFormColorPicker(s2.frame, nil, "manaColor", global, RefreshActionBars, nil,
        { description = ns.L["Color applied to buttons when you lack the mana or resource to cast."] })
    s2.AddRow(
        Opts.BuildSettingRow(s2.frame, ns.L["Unthrottled CPU"], fastW),
        Opts.BuildSettingRow(s2.frame, ns.L["Out of Mana Color"], manaColorW)
    )

    closeSection(s2)

    headerAt(ns.L["Quick Keybind"])
    local s3 = sectionAt()

    local keybindBtn = GUI:CreateButton(s3.frame, ns.L["Toggle Keybind Mode"], 160, 24, function()
        if InCombatLockdown() then return end
        if ns.ActionBarsOwned and ns.ActionBarsOwned.useNativeButtons then
            if QuickKeybindFrame then QuickKeybindFrame:Show() end
            return
        end
        local LibKeyBound = LibStub("LibKeyBound-1.0", true)
        if LibKeyBound then LibKeyBound:Toggle()
        elseif QuickKeybindFrame then ShowUIPanel(QuickKeybindFrame) end
    end)
    GUI:AttachTooltip(keybindBtn,
        ns.L["Enter keybind capture mode — hover any action button and press a key to bind it. Uses LibKeyBound when available, otherwise opens Blizzard's Quick Keybind frame. Disabled in combat."],
        ns.L["Toggle Keybind Mode"])
    s3.AddRow(Opts.BuildSettingRow(s3.frame,
        ns.L["Keybind Mode"], keybindBtn,
        ns.L["Show keybind overlays on action buttons"]))

    closeSection(s3)

    tabContent:SetHeight(math.abs(getY()) + 40)
end

local function BuildMouseoverHideTab(tabContent)
    local ctx = ResolveContext()
    if not ctx then Unavailable(tabContent, ns.L["Mouseover Hide"]); return end
    local fade, bars = ctx.fade, ctx.bars

    GUI:SetSearchContext({tabIndex = 8, tabName = "Action Bars", subTabIndex = 2, subTabName = "Mouseover Hide"})

    local headerAt, sectionAt, closeSection, getY = MakeSectionLayout(tabContent)

    headerAt(ns.L["Fade Settings"])
    local s1 = sectionAt()

    local enableW = GUI:CreateFormToggle(s1.frame, nil, "enabled", fade, RefreshActionBarFade,
        { description = ns.L["Fade action bars when you're not hovering over them. Hover to reveal."] })
    local alphaW = GUI:CreateFormSlider(s1.frame, nil, 0, 1, 0.05, "fadeOutAlpha", fade, RefreshActionBarFade,
        { description = ns.L["Opacity of action bars when faded out. 0 is fully invisible, 1 is fully opaque."] })
    s1.AddRow(
        Opts.BuildSettingRow(s1.frame, ns.L["Enable Mouseover Hide"], enableW),
        Opts.BuildSettingRow(s1.frame, ns.L["Faded Opacity"], alphaW)
    )

    local inW = GUI:CreateFormSlider(s1.frame, nil, 0.1, 1.0, 0.05, "fadeInDuration", fade, RefreshActionBarFade,
        { description = ns.L["How many seconds the fade-in animation takes when your cursor enters a bar."] })
    local outW = GUI:CreateFormSlider(s1.frame, nil, 0.1, 1.0, 0.05, "fadeOutDuration", fade, RefreshActionBarFade,
        { description = ns.L["How many seconds the fade-out animation takes when your cursor leaves a bar."] })
    s1.AddRow(
        Opts.BuildSettingRow(s1.frame, ns.L["Fade In Speed"], inW),
        Opts.BuildSettingRow(s1.frame, ns.L["Fade Out Speed"], outW)
    )

    local delayW = GUI:CreateFormSlider(s1.frame, nil, 0, 2.0, 0.1, "fadeOutDelay", fade, RefreshActionBarFade,
        { description = ns.L["Delay in seconds between your cursor leaving a bar and the fade-out starting."] })
    local linkW = GUI:CreateFormToggle(s1.frame, nil, "linkBars1to8", fade, RefreshActionBarFade,
        { description = ns.L["Treat bars 1-8 plus the pet and stance bars as a single group so hovering any one shows all of them together."] })
    s1.AddRow(
        Opts.BuildSettingRow(s1.frame, ns.L["Fade Out Delay"], delayW),
        Opts.BuildSettingRow(s1.frame, ns.L["Link Bars 1-8"], linkW)
    )

    local combatW = GUI:CreateFormToggle(s1.frame, nil, "alwaysShowInCombat", fade, RefreshActionBarFade,
        { description = ns.L["Keep action bars fully visible while you are in combat, overriding the fade."] })
    local sbookW = GUI:CreateFormToggle(s1.frame, nil, "showWhenSpellBookOpen", fade, RefreshActionBarFade,
        { description = ns.L["Keep bars visible while the spellbook is open, so you can drag-and-drop abilities."] })
    s1.AddRow(
        Opts.BuildSettingRow(s1.frame, ns.L["Do Not Hide In Combat"], combatW),
        Opts.BuildSettingRow(s1.frame, ns.L["Show While Spellbook Open"], sbookW)
    )

    local vehicleW = GUI:CreateFormToggle(s1.frame, nil, "keepLeaveVehicleVisible", fade, RefreshActionBarFade,
        { description = ns.L["Keep the Leave Vehicle button visible even when the rest of the bar is faded."] })
    local levelW = GUI:CreateFormToggle(s1.frame, nil, "disableBelowMaxLevel", fade, RefreshActionBarFade,
        { description = ns.L["Disable mouseover fade on non-max-level characters, where full bars are easier to learn."] })
    s1.AddRow(
        Opts.BuildSettingRow(s1.frame, ns.L["Keep Leave Vehicle Visible"], vehicleW),
        Opts.BuildSettingRow(s1.frame, ns.L["Disable Below Max Level"], levelW)
    )

    closeSection(s1)

    headerAt(ns.L["Always Show Bars"])
    local s2 = sectionAt()

    local alwaysShowBars = {
        { key = "bar1", label = ns.L["Bar 1"] }, { key = "bar2", label = ns.L["Bar 2"] },
        { key = "bar3", label = ns.L["Bar 3"] }, { key = "bar4", label = ns.L["Bar 4"] },
        { key = "bar5", label = ns.L["Bar 5"] }, { key = "bar6", label = ns.L["Bar 6"] },
        { key = "bar7", label = ns.L["Bar 7"] }, { key = "bar8", label = ns.L["Bar 8"] },
        { key = "microbar", label = ns.L["Microbar"] }, { key = "bags", label = ns.L["Bags"] },
        { key = "pet", label = ns.L["Pet Bar"] }, { key = "stance", label = ns.L["Stance Bar"] },
        { key = "extraActionButton", label = ns.L["Extra Action"] }, { key = "zoneAbility", label = ns.L["Zone Ability"] },
    }

    local pending = nil
    for _, barInfo in ipairs(alwaysShowBars) do
        local barDB = bars[barInfo.key]
        if barDB then
            local w = GUI:CreateFormToggle(s2.frame, nil, "alwaysShow", barDB, RefreshActionBarFade,
                { description = ns.L["Keep %1$s fully visible at all times, ignoring the mouseover fade."]:format(barInfo.label) })
            local cell = Opts.BuildSettingRow(s2.frame, barInfo.label, w)
            if pending then
                s2.AddRow(pending, cell)
                pending = nil
            else
                pending = cell
            end
        end
    end
    if pending then s2.AddRow(pending) end

    closeSection(s2)

    tabContent:SetHeight(math.abs(getY()) + 40)
end

local function CreateActionBarsPage(parent)
    local scroll, content = CreateScrollableContent(parent)
    BuildMasterSettingsTab(content)
    return scroll, content
end

ns.QUI_ActionBarsOptions = {
    BuildActionBarsPreview = BuildActionBarsPreview,
    BuildMasterSettingsTab = BuildMasterSettingsTab,
    BuildMouseoverHideTab  = BuildMouseoverHideTab,
    SetPreviewBar          = SetActionBarsPreviewBar,
    SetSelectedBar         = SetSelectedBar,
    GetSelectedBar         = GetSelectedBar,
    RegisterSelectedBarListener = RegisterSelectedBarListener,
    RefreshPreview         = function()
        if PreviewState.refresh then
            PreviewState.refresh()
        end
    end,
    IsPreviewableBar       = function(barKey)
        return ns.QUI_ActionBarsPreviewDriver
            and ns.QUI_ActionBarsPreviewDriver.IsPreviewable(barKey)
            or false
    end,
    CreateActionBarsPage   = CreateActionBarsPage,
}

if Registry and Schema
    and type(Registry.RegisterFeature) == "function"
    and type(Schema.Feature) == "function"
    and type(Schema.Section) == "function" then
    Registry:RegisterFeature(Schema.Feature({
        id = "barHidingPage",
        moverKey = "barHiding",
        category = "appearance",
        nav = { tileId = "appearance", subPageIndex = 6 },
        sections = {
            Schema.Section({
                id = "settings",
                kind = "page",
                minHeight = 80,
                build = BuildMouseoverHideTab,
            }),
        },
    }))
end
