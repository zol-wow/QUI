local _, ns = ...
if not (ns.Client and ns.Client.isForever) then return end

local Helpers = ns.Helpers
local SkinBase = ns.SkinBase
local SwingTimers = {}
ns.SwingTimers = SwingTimers

SwingTimers.entries = {
    { key = "swingTimerMainHand", label = ns.L["Main Hand Swing Timer"], frameName = "SwingTimerMainHandFrame" },
    { key = "swingTimerOffHand", label = ns.L["Off Hand Swing Timer"], frameName = "SwingTimerOffHandFrame" },
    { key = "swingTimerRanged", label = ns.L["Ranged Swing Timer"], frameName = "SwingTimerRangedFrame" },
}

function SwingTimers.GetSettings(key)
    local core = Helpers.GetCore()
    local profile = core and core.db and core.db.profile
    local settings = profile and profile.swingTimers and profile.swingTimers[key]
    if settings and type(key) == "string" and key ~= "" and not key:find(".", 1, true) then
        local gui = _G.QUI and _G.QUI.GUI
        if gui and gui._dbPathIndex and gui.RegisterSearchDBTablePath and not gui._dbPathIndex[settings] then
            gui:RegisterSearchDBTablePath(settings, "profile.swingTimers." .. key)
        end
    end
    return settings
end

function SwingTimers.IsEnabled()
    return _G.CVarCallbackRegistry:GetCVarValueBool("showSwingTimer")
end

function SwingTimers.SetEnabled(enabled)
    C_CVar.SetCVar("showSwingTimer", enabled and "1" or "0")
end

local function UpdateHolderAlpha(entry)
    if not entry.holder then return end
    local settings = SwingTimers.GetSettings(entry.key)
    local visibility = settings and settings.visibility
    local hidden = visibility == 2 or (visibility == 1 and not UnitAffectingCombat("player"))
    local override = _G.OverrideActionBar
    local overridden = override and override:IsShown()
    entry.holder:SetAlpha(not entry.preview and (entry.hidden or hidden or overridden) and 0 or 1)
end

local function UpdatePreview(entry)
    if not entry.preview and not entry.previewBar then return end
    local settings = SwingTimers.GetSettings(entry.key)
    if not settings then return end
    local bar = entry.previewBar
    if not bar then
        bar = CreateFrame("StatusBar", nil, entry.holder, "BackdropTemplate")
        bar:SetAllPoints(entry.holder)
        bar:SetFrameLevel(entry.frame:GetFrameLevel() + 3)
        bar:SetMinMaxValues(0, 1)
        bar:SetValue(0.6)
        bar:EnableMouse(false)
        bar.TypeLabel = bar:CreateFontString(nil, "OVERLAY")
        bar.TimeLabel = bar:CreateFontString(nil, "OVERLAY")
        bar.TypeLabel:SetPoint("LEFT", bar, "LEFT", 4, 0)
        bar.TimeLabel:SetPoint("RIGHT", bar, "RIGHT", -4, 0)
        bar.TypeLabel:SetWordWrap(false)
        entry.previewBar = bar
    end
    local core = Helpers.GetCore()
    local r, g, b, a, br, bg, bb, ba = SkinBase.GetWindowColors(core.db.profile.general, "swingTimers")
    SkinBase.ApplyChromeBackdrop(bar, {
        radius = 6, borderPixels = 1, withBackground = true,
        borderColor = { r, g, b, a }, bgColor = { br, bg, bb, ba },
    })
    Helpers.ApplyBarStyle(bar, ns.LSM:Fetch("statusbar", settings.texture))
    SkinBase.RoundBarTexture(bar, bar:GetStatusBarTexture())
    bar:SetStatusBarColor(SkinBase.GetSkinBarColor(core.db.profile.general, "swingTimers"))
    local fontSize = math.max(6, math.min(32, tonumber(settings.fontSize) or 11))
    SkinBase.SkinFontString(bar.TypeLabel, { size = fontSize })
    SkinBase.SkinFontString(bar.TimeLabel, { size = fontSize })
    bar.TypeLabel:SetText(entry.label)
    bar.TimeLabel:SetText("1.2")
    bar.TimeLabel:SetWidth(math.min(fontSize * 4, entry.holder:GetWidth() * 0.45))
    bar.TypeLabel:ClearAllPoints()
    bar.TypeLabel:SetPoint("LEFT", bar, "LEFT", 4, 0)
    bar.TypeLabel:SetPoint("RIGHT", settings.showTime and bar.TimeLabel or bar,
        settings.showTime and "LEFT" or "RIGHT", -4, 0)
    bar.TypeLabel:SetShown(settings.showTitle)
    bar.TimeLabel:SetShown(settings.showTime)
    bar:SetShown(entry.preview == true)
end

local function UpdateRangeChrome(entry)
    if entry.chrome then
        entry.chrome:SetAlpha(entry.frame:GetBackground():GetAlpha())
    end
end

local function Apply(entry)
    if entry.applying or not entry.frame or InCombatLockdown() then return end
    local settings = SwingTimers.GetSettings(entry.key)
    if not settings then return end
    entry.applying = true
    local frame, holder = entry.frame, entry.holder
    local width = math.max(80, math.min(800, tonumber(settings.width) or 250))
    local height = math.max(8, math.min(80, tonumber(settings.height) or 20))
    local fontSize = math.max(6, math.min(32, tonumber(settings.fontSize) or 11))
    local sizeChanged = holder:GetWidth() ~= width or holder:GetHeight() ~= height
    holder:SetSize(width, height)
    if not frame.ignoreFramePositionManager then
        frame:BreakFromFrameManager()
    end
    if frame:GetParent() ~= holder then frame:SetParent(holder) end
    frame:SetScaleBase(1)
    frame:SetSize(width, height)
    Helpers.BaseClearAllPoints(frame)
    Helpers.BaseSetPoint(frame, "TOPLEFT", holder, "TOPLEFT", 0, 0)
    Helpers.BaseSetPoint(frame, "BOTTOMRIGHT", holder, "BOTTOMRIGHT", 0, 0)

    local bar = frame:GetStatusBar()
    if not ns.IsSkinningEnabled or ns.IsSkinningEnabled() then
        local core = Helpers.GetCore()
        local r, g, b, a, br, bg, bb, ba = SkinBase.GetWindowColors(core.db.profile.general, "swingTimers")
        frame:GetBorder():SetTexture(nil)
        local background = frame:GetBackground()
        background:SetTexture(nil)
        SkinBase.SetInsetPixelPoints(background, frame, 1)
        SkinBase.SetInsetPixelPoints(bar, frame, 1)
        if not entry.chrome then
            entry.chrome = CreateFrame("Frame", nil, frame, "BackdropTemplate")
            entry.chrome:SetAllPoints(frame)
            entry.chrome:SetFrameLevel(math.max(0, bar:GetFrameLevel() - 1))
            entry.chrome:EnableMouse(false)
        end
        SkinBase.ApplyChromeBackdrop(entry.chrome, {
            radius = 6, borderPixels = 1, withBackground = true,
            borderColor = { r, g, b, a }, bgColor = { br, bg, bb, ba },
        })
        ns.Helpers.ApplyBarStyle(bar, ns.LSM:Fetch("statusbar", settings.texture))
        SkinBase.RoundBarTexture(bar, bar:GetStatusBarTexture())
        bar:SetStatusBarColor(SkinBase.GetSkinBarColor(core.db.profile.general, "swingTimers"))
        local pip = frame:GetStatusBarPip()
        pip:SetColorTexture(1, 1, 1, 0.8)
        SkinBase.RoundBarTexture(bar, pip)
        pip:SetSize(2, height - 2)
        pip:ClearAllPoints()
        pip:SetPoint("TOPRIGHT", bar:GetStatusBarTexture(), "TOPRIGHT", 0, 0)
        pip:SetPoint("BOTTOMRIGHT", bar:GetStatusBarTexture(), "BOTTOMRIGHT", 0, 0)
        frame:GetTypeLabelShadow():SetAlpha(0)
        local title, time = frame:GetTypeLabel(), frame:GetTimeLabel()
        SkinBase.SkinFontString(title, { size = fontSize, fontOnly = true })
        SkinBase.SkinFontString(time, { size = fontSize, fontOnly = true })
        time:SetWidth(math.min(fontSize * 4, width * 0.45))
        title:SetWordWrap(false)
        time:SetWordWrap(false)
        time:ClearAllPoints()
        time:SetPoint("RIGHT", bar, "RIGHT", -4, 0)
        title:ClearAllPoints()
        title:SetPoint("LEFT", bar, "LEFT", 4, 0)
        title:SetPoint("RIGHT", settings.showTime and time or bar, settings.showTime and "LEFT" or "RIGHT", -4, 0)
    end
    frame:GetTypeLabel():SetShown(settings.showTitle)
    frame:GetTimeLabel():SetShown(settings.showTime)
    UpdateRangeChrome(entry)
    UpdateHolderAlpha(entry)
    UpdatePreview(entry)
    if sizeChanged and ns.QUI_LayoutMode.isActive and _G.QUI_ReassertAnchorAfterResize then
        _G.QUI_ReassertAnchorAfterResize(entry.key)
    end
    entry.applying = false
end

local function Register(entry, index)
    local frame = _G[entry.frameName]
    if entry.frame or not frame or not SwingTimers.GetSettings(entry.key) then return end
    entry.frame = frame
    local holder = CreateFrame("Frame", "QUI_" .. entry.key .. "Holder", UIParent)
    holder:SetPoint("CENTER", UIParent, "CENTER", 0, -180 - (index - 1) * 26)
    entry.holder = holder

    ns.QUI_LayoutMode:RegisterElement({
        key = entry.key,
        label = ns.L[entry.label],
        group = ns.L["Display"],
        order = 70 + index,
        isOwned = true,
        getFrame = function() return holder end,
        setGameplayHidden = function(hidden)
            entry.hidden = hidden
            UpdateHolderAlpha(entry)
        end,
        onOpen = function()
            entry.preview = true
            UpdatePreview(entry)
            UpdateHolderAlpha(entry)
        end,
        onClose = function()
            entry.preview = false
            UpdatePreview(entry)
            UpdateHolderAlpha(entry)
        end,
    })
    _G.QUI_RegisterFrameResolver(entry.key, {
        resolver = function() return holder end,
        displayName = ns.L[entry.label], category = "Display", order = 70 + index,
    })
    hooksecurefunc(frame, "ApplyRangePresentation", function() UpdateRangeChrome(entry) end)
    hooksecurefunc(frame, "ApplySystemAnchor", function() Apply(entry) end)
    hooksecurefunc(frame, "UpdateSystemSetting", function() Apply(entry) end)
    hooksecurefunc(frame, "InitializeBarPresentation", function() Apply(entry) end)
    local override = _G.OverrideActionBar
    if override then
        override:HookScript("OnShow", function() UpdateHolderAlpha(entry) end)
        override:HookScript("OnHide", function() UpdateHolderAlpha(entry) end)
    end
end

function SwingTimers.Refresh()
    if InCombatLockdown() then return end
    for index, entry in ipairs(SwingTimers.entries) do
        Register(entry, index)
        Apply(entry)
        if entry.holder and not ns.QUI_LayoutMode.isActive then
            _G.QUI_ApplyFrameAnchor(entry.key)
        end
    end
    if _G.QUI_LayoutModeSyncAllHandles then _G.QUI_LayoutModeSyncAllHandles() end
end

local events = CreateFrame("Frame")
events:RegisterEvent("PLAYER_REGEN_ENABLED")
events:RegisterEvent("PLAYER_IN_COMBAT_CHANGED")
events:SetScript("OnEvent", function(_, event, addon)
    if event == "PLAYER_IN_COMBAT_CHANGED" then
        for _, entry in ipairs(SwingTimers.entries) do UpdateHolderAlpha(entry) end
    elseif event == "PLAYER_REGEN_ENABLED" or addon == "Blizzard_SwingTimer" then
        SwingTimers.Refresh()
    end
end)
if SkinBase and SkinBase.OnAddOnLoaded then
    SkinBase.OnAddOnLoaded("Blizzard_SwingTimer", SwingTimers.Refresh, 0)
else
    events:RegisterEvent("ADDON_LOADED")
end
ns.WhenLoggedIn(SwingTimers.Refresh)
ns.Registry:Register("swingTimers", {
    refresh = SwingTimers.Refresh, priority = 80, group = "skinning",
    importCategories = { "trackersTimers", "theme" },
})
