local addonName, ns = ...

if ns.IsSkinningEnabled and not ns.IsSkinningEnabled() then return end
local QUICore = ns.Addon
local SkinBase = ns.SkinBase
local Helpers = ns.Helpers

local BUTTON_SIZE = 40
local BUTTON_SPACING = 3
local LEAVE_BUTTON_SIZE = 28
local RESOURCE_BAR_WIDTH = 32
local RESOURCE_BAR_HEIGHT = 40
local pendingOverrideSkin = false
local pendingOverridePostUpdate = false
local overrideActionBarLifecycleHooked = false

local function StyleActionButton(button, index, sr, sg, sb, sa, bgr, bgg, bgb)
    if not button then return end

    button:SetSize(BUTTON_SIZE, BUTTON_SIZE)

    button:ClearAllPoints()
    if index == 1 then
        button:SetPoint("LEFT", button:GetParent(), "LEFT", RESOURCE_BAR_WIDTH + BUTTON_SPACING + 4, 0)
    else
        local prevButton = button:GetParent()["SpellButton" .. (index - 1)]
        if prevButton then
            button:SetPoint("LEFT", prevButton, "RIGHT", BUTTON_SPACING, 0)
        end
    end

    local btnBd = SkinBase.GetFrameData(button, "backdrop")
    if not btnBd then
        btnBd = CreateFrame("Frame", nil, button, "BackdropTemplate")
        SkinBase.SetExpandedPixelPoints(btnBd, button, 1)
        btnBd:SetFrameLevel(button:GetFrameLevel())
        btnBd:EnableMouse(false)
        SkinBase.SetFrameData(button, "backdrop", btnBd)
    end

    SkinBase.ApplyChromeBackdrop(btnBd, { radius = 4, borderPixels = 1, withBackground = true })
    Helpers.SetFrameBackdropColor(btnBd, bgr, bgg, bgb, 0.8)
    Helpers.SetFrameBackdropBorderColor(btnBd, sr, sg, sb, sa)

    local normalTexture = button:GetNormalTexture()
    if normalTexture then normalTexture:SetAlpha(0) end
    if button.SlotArt then button.SlotArt:SetAlpha(0) end
    if button.SlotBackground then button.SlotBackground:SetAlpha(0) end

    if button.UpdateButtonArt and not SkinBase.GetFrameData(button, "qArtHooked") then
        hooksecurefunc(button, "UpdateButtonArt", function(self)
            if self.SlotArt then self.SlotArt:SetAlpha(0) end
            if self.SlotBackground then self.SlotBackground:SetAlpha(0) end
            local nt = self.GetNormalTexture and self:GetNormalTexture()
            if nt then nt:SetAlpha(0) end
        end)
        SkinBase.SetFrameData(button, "qArtHooked", true)
    end

    local icon = button.icon or button.Icon
    if icon then
        icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        SkinBase.RoundIconTexture(button, icon)
    end

    SkinBase.SetFrameData(button, "skinColor", { sr, sg, sb, sa })
    SkinBase.MarkStyled(button)
end

local function StylePitchControls(bar, sr, sg, sb, sa, bgr, bgg, bgb, bga)
    local pitch = bar.pitchFrame
    if not pitch then return end
    pitch:SetSize(62, 94)
    pitch:ClearAllPoints()
    pitch:SetPoint("BOTTOMRIGHT", bar, "BOTTOMLEFT", -BUTTON_SPACING, 0)

    for _, key in ipairs({ "Divider1", "PitchOverlay", "PitchBG", "PitchButtonBG" }) do
        local texture = pitch[key]
        if texture then texture:SetAlpha(0) end
    end
    if pitch.PitchOverlay then
        pitch.PitchOverlay:ClearAllPoints()
        pitch.PitchOverlay:SetPoint("BOTTOMRIGHT", pitch, "BOTTOMRIGHT", -4, 0)
    end

    local backdrop = SkinBase.GetFrameData(pitch, "quiPitchBackdrop")
    if not backdrop then
        backdrop = CreateFrame("Frame", nil, pitch, "BackdropTemplate")
        backdrop:SetAllPoints()
        backdrop:SetFrameLevel(math.max(pitch:GetFrameLevel() - 1, 0))
        backdrop:EnableMouse(false)
        SkinBase.SetFrameData(pitch, "quiPitchBackdrop", backdrop)
    end
    SkinBase.ApplyChromeBackdrop(backdrop, { radius = 5, borderPixels = 1, withBackground = true })
    Helpers.SetFrameBackdropColor(backdrop, bgr, bgg, bgb, bga)
    Helpers.SetFrameBackdropBorderColor(backdrop, sr, sg, sb, sa)

    local track = SkinBase.GetFrameData(pitch, "quiPitchTrack")
    if not track then
        track = CreateFrame("Frame", nil, pitch, "BackdropTemplate")
        track:SetSize(12, 80)
        track:SetPoint("BOTTOMRIGHT", pitch, "BOTTOMRIGHT", -11, 6)
        track:SetFrameLevel(math.max(pitch:GetFrameLevel() - 1, 0))
        track:EnableMouse(false)
        SkinBase.SetFrameData(pitch, "quiPitchTrack", track)
    end
    SkinBase.ApplyChromeBackdrop(track, { radius = 3, borderPixels = 1, withBackground = true })
    Helpers.SetFrameBackdropColor(track, bgr, bgg, bgb, 0.8)
    Helpers.SetFrameBackdropBorderColor(track, sr, sg, sb, sa)

    for index, key in ipairs({ "PitchUpButton", "PitchDownButton" }) do
        local button = pitch[key]
        if button then
            button:SetSize(28, 28)
            button:ClearAllPoints()
            local anchor = index == 1 and "TOPLEFT" or "BOTTOMLEFT"
            button:SetPoint(anchor, pitch, anchor, 4, index == 1 and -8 or 8)
            SkinBase.SkinButton(button, { strip = true, radius = 4 })
            for _, getter in ipairs({ "GetNormalTexture", "GetPushedTexture", "GetHighlightTexture" }) do
                local texture = button[getter] and button[getter](button)
                if texture then texture:SetAlpha(0) end
            end
            local glyph = SkinBase.GetFrameData(button, "quiPitchGlyph")
            if not glyph and button.CreateFontString then
                glyph = button:CreateFontString(nil, "OVERLAY")
                glyph:SetFont(Helpers.GetGeneralFont and Helpers.GetGeneralFont() or STANDARD_TEXT_FONT, 14, "OUTLINE")
                glyph:SetText(index == 1 and "▲" or "▼")
                glyph:SetPoint("CENTER")
                glyph:SetTextColor(1, 1, 1, 1)
                SkinBase.SetFrameData(button, "quiPitchGlyph", glyph)
            end
        end
    end
end

local function HideBlizzardElements(bar)
    local texturesToHide = {
        "_BG", "EndCapL", "EndCapR", "_Border",
        "Divider1", "Divider2", "Divider3",
        "ExitBG", "MicroBGL", "MicroBGR", "_MicroBGMid",
        "ButtonBGL", "ButtonBGR", "_ButtonBGMid",
        "HealthBarBG", "HealthBarOverlay",
        "PowerBarBG", "PowerBarOverlay",
    }

    for _, texName in ipairs(texturesToHide) do
        local tex = bar[texName]
        if tex and tex.SetAlpha then
            tex:SetAlpha(0)
        end
    end

    if bar.xpBar then
        bar.xpBar:SetAlpha(0)
    end
end

local function SkinOverrideActionBar()
    if not QUICore or type(QUICore.GetPixelSize) ~= "function" then return end
    local settings = QUICore.db and QUICore.db.profile and QUICore.db.profile.general
    if not settings or not settings.skinOverrideActionBar then return end

    local bar = _G.OverrideActionBar
    if not bar then return end
    if type(InCombatLockdown) == "function" and InCombatLockdown() then
        pendingOverrideSkin = true
        return
    end

    local sr, sg, sb, sa, bgr, bgg, bgb, bga = SkinBase.GetWindowColors(settings, "overrideActionBar")

    HideBlizzardElements(bar)

    local totalWidth = RESOURCE_BAR_WIDTH + BUTTON_SPACING + (BUTTON_SIZE * 6) + (BUTTON_SPACING * 5) + BUTTON_SPACING + LEAVE_BUTTON_SIZE + BUTTON_SPACING + RESOURCE_BAR_WIDTH + 16
    local totalHeight = BUTTON_SIZE + 8

    bar:SetSize(totalWidth, totalHeight)
    StylePitchControls(bar, sr, sg, sb, sa, bgr, bgg, bgb, bga)

    local barBd = SkinBase.GetFrameData(bar, "backdrop")
    if not barBd then
        barBd = CreateFrame("Frame", nil, bar, "BackdropTemplate")
        barBd:SetAllPoints()
        barBd:SetFrameLevel(math.max(bar:GetFrameLevel() - 1, 0))
        barBd:EnableMouse(false)
        SkinBase.SetFrameData(bar, "backdrop", barBd)
    end

    SkinBase.ApplyChromeBackdrop(barBd, { radius = 8, borderPixels = 1, withBackground = true })
    Helpers.SetFrameBackdropColor(barBd, bgr, bgg, bgb, bga)
    Helpers.SetFrameBackdropBorderColor(barBd, sr, sg, sb, sa)

    for i = 1, 6 do
        local button = bar["SpellButton" .. i]
        if button then
            StyleActionButton(button, i, sr, sg, sb, sa, bgr, bgg, bgb)
        end
    end

    if bar.LeaveButton then
        local leaveBtn = bar.LeaveButton
        leaveBtn:SetSize(LEAVE_BUTTON_SIZE, LEAVE_BUTTON_SIZE)
        leaveBtn:ClearAllPoints()
        leaveBtn:SetPoint("LEFT", bar.SpellButton6, "RIGHT", BUTTON_SPACING + 4, 0)

        local leaveBd = SkinBase.GetFrameData(leaveBtn, "backdrop")
        if not leaveBd then
            leaveBd = CreateFrame("Frame", nil, leaveBtn, "BackdropTemplate")
            SkinBase.SetExpandedPixelPoints(leaveBd, leaveBtn, 1)
            leaveBd:SetFrameLevel(leaveBtn:GetFrameLevel())
            leaveBd:EnableMouse(false)
            SkinBase.SetFrameData(leaveBtn, "backdrop", leaveBd)
        end

        SkinBase.ApplyChromeBackdrop(leaveBd, { radius = 4, borderPixels = 1, withBackground = true })
        Helpers.SetFrameBackdropColor(leaveBd, 0.6, 0.1, 0.1, 0.9)
        Helpers.SetFrameBackdropBorderColor(leaveBd, sr, sg, sb, sa)
    end

    if bar.healthBar then
        local healthBar = bar.healthBar
        healthBar:SetAlpha(1)
        healthBar:SetOrientation("VERTICAL")
        healthBar:SetRotatesTexture(true)
        healthBar:SetSize(RESOURCE_BAR_WIDTH, RESOURCE_BAR_HEIGHT)
        healthBar:ClearAllPoints()
        healthBar:SetPoint("LEFT", bar, "LEFT", 4, 0)
        ns.Helpers.ApplyBarStyle(healthBar, "Interface\\Buttons\\WHITE8x8")
        SkinBase.RoundBarTexture(healthBar, healthBar:GetStatusBarTexture())

        local hbBd = SkinBase.GetFrameData(healthBar, "backdrop")
        if not hbBd then
            hbBd = CreateFrame("Frame", nil, healthBar, "BackdropTemplate")
            SkinBase.SetExpandedPixelPoints(hbBd, healthBar, 1)
            hbBd:SetFrameLevel(healthBar:GetFrameLevel())
            hbBd:EnableMouse(false)
            SkinBase.SetFrameData(healthBar, "backdrop", hbBd)
        end

        SkinBase.ApplyChromeBackdrop(hbBd, { radius = 6, borderPixels = 1, withBackground = true })
        Helpers.SetFrameBackdropColor(hbBd, bgr, bgg, bgb, 0.8)
        Helpers.SetFrameBackdropBorderColor(hbBd, sr, sg, sb, sa)
    end

    if bar.powerBar then
        local powerBar = bar.powerBar
        powerBar:SetAlpha(1)
        powerBar:SetOrientation("VERTICAL")
        powerBar:SetRotatesTexture(true)
        powerBar:SetSize(RESOURCE_BAR_WIDTH, RESOURCE_BAR_HEIGHT)
        powerBar:ClearAllPoints()
        powerBar:SetPoint("RIGHT", bar, "RIGHT", -4, 0)
        ns.Helpers.ApplyBarStyle(powerBar, "Interface\\Buttons\\WHITE8x8")
        SkinBase.RoundBarTexture(powerBar, powerBar:GetStatusBarTexture())

        local pbBd = SkinBase.GetFrameData(powerBar, "backdrop")
        if not pbBd then
            pbBd = CreateFrame("Frame", nil, powerBar, "BackdropTemplate")
            SkinBase.SetExpandedPixelPoints(pbBd, powerBar, 1)
            pbBd:SetFrameLevel(powerBar:GetFrameLevel())
            pbBd:EnableMouse(false)
            SkinBase.SetFrameData(powerBar, "backdrop", pbBd)
        end

        SkinBase.ApplyChromeBackdrop(pbBd, { radius = 6, borderPixels = 1, withBackground = true })
        Helpers.SetFrameBackdropColor(pbBd, bgr, bgg, bgb, 0.8)
        Helpers.SetFrameBackdropBorderColor(pbBd, sr, sg, sb, sa)
    end

    SkinBase.MarkSkinned(bar)
end

local function RunOverrideActionBarPostUpdate()
    pendingOverridePostUpdate = false
    SkinOverrideActionBar()
end

local function DeferOverrideActionBarPostUpdate()
    if pendingOverridePostUpdate then return end
    pendingOverridePostUpdate = true
    -- FrameXML OverrideActionBarMixin:UpdateSkin resets skin, size, actionpage, buttons, and status bars.
    C_Timer.After(0, RunOverrideActionBarPostUpdate)
end

local function EnsureOverrideActionBarLifecycleHook(bar)
    if not bar or overrideActionBarLifecycleHooked or not bar.UpdateSkin then return end
    hooksecurefunc(bar, "UpdateSkin", function()
        DeferOverrideActionBarPostUpdate()
    end)
    overrideActionBarLifecycleHooked = true
end

local function RefreshOverrideActionBarColors()
    local bar = _G.OverrideActionBar
    if not bar or not SkinBase.IsSkinned(bar) then return end

    local settings = QUICore and QUICore.db and QUICore.db.profile and QUICore.db.profile.general
    local sr, sg, sb, sa, bgr, bgg, bgb, bga = SkinBase.GetWindowColors(settings, "overrideActionBar")

    local mainBd = SkinBase.GetFrameData(bar, "backdrop")
    if mainBd then
        Helpers.SetFrameBackdropColor(mainBd, bgr, bgg, bgb, bga)
        Helpers.SetFrameBackdropBorderColor(mainBd, sr, sg, sb, sa)
    end

    local pitchBd = bar.pitchFrame and SkinBase.GetFrameData(bar.pitchFrame, "quiPitchBackdrop")
    if pitchBd then
        Helpers.SetFrameBackdropColor(pitchBd, bgr, bgg, bgb, bga)
        Helpers.SetFrameBackdropBorderColor(pitchBd, sr, sg, sb, sa)
    end

    local pitchTrack = bar.pitchFrame and SkinBase.GetFrameData(bar.pitchFrame, "quiPitchTrack")
    if pitchTrack then
        Helpers.SetFrameBackdropColor(pitchTrack, bgr, bgg, bgb, 0.8)
        Helpers.SetFrameBackdropBorderColor(pitchTrack, sr, sg, sb, sa)
    end

    for i = 1, 6 do
        local button = bar["SpellButton" .. i]
        local spellBd = button and SkinBase.GetFrameData(button, "backdrop")
        if spellBd then
            Helpers.SetFrameBackdropColor(spellBd, bgr, bgg, bgb, 0.8)
            Helpers.SetFrameBackdropBorderColor(spellBd, sr, sg, sb, sa)
            SkinBase.SetFrameData(button, "skinColor", { sr, sg, sb, sa })
        end
    end

    local leaveBd = bar.LeaveButton and SkinBase.GetFrameData(bar.LeaveButton, "backdrop")
    if leaveBd then
        Helpers.SetFrameBackdropColor(leaveBd, 0.6, 0.1, 0.1, 0.9)
        Helpers.SetFrameBackdropBorderColor(leaveBd, sr, sg, sb, sa)
    end

    local healthBd = bar.healthBar and SkinBase.GetFrameData(bar.healthBar, "backdrop")
    if healthBd then
        Helpers.SetFrameBackdropColor(healthBd, bgr, bgg, bgb, 0.8)
        Helpers.SetFrameBackdropBorderColor(healthBd, sr, sg, sb, sa)
    end

    local powerBd = bar.powerBar and SkinBase.GetFrameData(bar.powerBar, "backdrop")
    if powerBd then
        Helpers.SetFrameBackdropColor(powerBd, bgr, bgg, bgb, 0.8)
        Helpers.SetFrameBackdropBorderColor(powerBd, sr, sg, sb, sa)
    end
end

_G.QUI_RefreshOverrideActionBarColors = RefreshOverrideActionBarColors

if ns.Registry then
    ns.Registry:Register("skinOverrideActionBar", {
        refresh = _G.QUI_RefreshOverrideActionBarColors,
        priority = 80,
        group = "skinning",
        importCategories = { "skinning", "theme" },
    })
end

local function HandleBarStateChange()
    local bar = _G.OverrideActionBar
    if not bar then return end

    local settings = QUICore and QUICore.db and QUICore.db.profile and QUICore.db.profile.general
    if not settings or not settings.skinOverrideActionBar then return end

    if type(InCombatLockdown) == "function" and InCombatLockdown() then
        pendingOverrideSkin = true
        return
    end

    EnsureOverrideActionBarLifecycleHook(bar)

    if not bar:IsShown() then return end

    DeferOverrideActionBarPostUpdate()
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("PLAYER_REGEN_ENABLED")
frame:RegisterEvent("UPDATE_VEHICLE_ACTIONBAR")
frame:RegisterEvent("UPDATE_OVERRIDE_ACTIONBAR")
frame:SetScript("OnEvent", function(self, event, addon)
    if event == "ADDON_LOADED" then
        if addon == "Blizzard_OverrideActionBar" then
            HandleBarStateChange()
        end
    elseif event == "PLAYER_ENTERING_WORLD"
        or event == "UPDATE_VEHICLE_ACTIONBAR"
        or event == "UPDATE_OVERRIDE_ACTIONBAR" then
        HandleBarStateChange()
    elseif event == "PLAYER_REGEN_ENABLED" then
        if pendingOverrideSkin then
            pendingOverrideSkin = false
            HandleBarStateChange()
        end
    end
end)

if SkinBase.OnAddOnLoaded then
    SkinBase.OnAddOnLoaded("Blizzard_OverrideActionBar", HandleBarStateChange, 0, {
        settingKey = "skinOverrideActionBar",
        deferInCombat = true,
    })
else
    frame:RegisterEvent("ADDON_LOADED")
end

local function SyncOverrideActionBarLifecycle(masterEnabled)
    local settings = QUICore and QUICore.db and QUICore.db.profile and QUICore.db.profile.general
    local enabled = (masterEnabled ~= false)
        and (not ns.IsSkinningEnabled or ns.IsSkinningEnabled())
        and (not settings or settings.skinOverrideActionBar == true)
    if not enabled then
        if frame.UnregisterAllEvents then
            frame:UnregisterAllEvents()
        end
        return
    end
    frame:RegisterEvent("PLAYER_ENTERING_WORLD")
    frame:RegisterEvent("PLAYER_REGEN_ENABLED")
    frame:RegisterEvent("UPDATE_VEHICLE_ACTIONBAR")
    frame:RegisterEvent("UPDATE_OVERRIDE_ACTIONBAR")
    if type(InCombatLockdown) == "function" and InCombatLockdown() then
        pendingOverrideSkin = true
        return
    end
    HandleBarStateChange()
end

if ns.SkinDispatcher and ns.SkinDispatcher.RegisterHudActivator then
    ns.SkinDispatcher:RegisterHudActivator("overrideActionBar", SyncOverrideActionBarLifecycle)
elseif ns.WhenLoggedIn then
    ns.WhenLoggedIn(function()
        SyncOverrideActionBarLifecycle(true)
    end)
end
