local addonName, ns = ...

if ns.IsSkinningEnabled and not ns.IsSkinningEnabled() then return end
local SkinBase = ns.SkinBase
local GetCore = ns.Helpers.GetCore

local function IsSettingEnabled(key)
    local core = GetCore()
    local settings = core and core.db and core.db.profile and core.db.profile.general
    return settings and settings[key]
end

local function SkinDelvesFrame(frame)
    if not frame or SkinBase.IsSkinned(frame) then return end

    if frame.Border and SkinBase.StripTextures then SkinBase.StripTextures(frame.Border) end
    SkinBase.SkinWindow(frame)
    SkinBase.SkinDropdown(frame.Dropdown, { skinArrow = true })
    local rewards = frame.DelveRewardsContainerFrame
    if rewards then SkinBase.SkinTrimScrollBar(rewards.ScrollBar) end
    SkinBase.SkinButton(frame.EnterDelveButton, { strip = true, font = true })
    SkinBase.SkinButton(frame.CompanionConfigShowAbilitiesButton, { strip = true, font = true })
    local abilitiesButton = frame.CompanionConfigShowAbilitiesButton
    if abilitiesButton then
        for _, region in ipairs({ abilitiesButton:GetRegions() }) do
            if region:GetObjectType() == "FontString" then
                SkinBase.SkinFontString(region, { color = { 0.95, 0.95, 0.95, 1 } })
                SkinBase.LockFontObject(region, { color = { 0.95, 0.95, 0.95, 1 } })
            end
        end
    end
    SkinBase.MarkSkinned(frame)
end

local function StyleDelvesAbilities(frame)
    if not frame then return end
    SkinBase.SkinWindow(frame)
    SkinBase.ClampTextureHidden(frame.CompanionAbilityListBackground, true)
    SkinBase.SkinDropdown(frame.DelvesCompanionRoleDropdown, { skinArrow = true })
    local title = frame.GetTitleText and frame:GetTitleText() or frame.TitleText
    SkinBase.SkinFontString(title, { color = { 1, 1, 1, 1 } })
    local paging = frame.DelvesCompanionAbilityListPagingControls
    if paging then
        SkinBase.SkinNextPrevButton(paging.PrevPageButton, "prev")
        SkinBase.SkinNextPrevButton(paging.NextPageButton, "next")
    end
    for _, button in ipairs(frame.buttons or {}) do
        local shade = button.locked and 0.55 or 0.9
        SkinBase.SkinFontString(button.Name, { color = { shade, shade, shade, 1 } })
        SkinBase.SkinFontString(button.UnlockCondition)
        SkinBase.SkinFontString(button.Rank)
        if button.Icon then
            local border = SkinBase.SkinIcon(button.Icon, { parent = button, radius = 4 })
            local glow = button.NewGlow
            if glow and border then
                -- Blizzard clears this flag on hide and reuses the same ability on paging.
                local function UpdateBorder()
                    local palette = SkinBase.GetChromePalette()
                    SkinBase.SetBackdropColors(border, glow:IsShown() and palette.accent or palette.border)
                end
                if not SkinBase.GetFrameData(glow, "qAbilityGlow") then
                    SkinBase.SuppressArtwork(glow)
                    hooksecurefunc(glow, "Show", UpdateBorder)
                    hooksecurefunc(glow, "Hide", UpdateBorder)
                    SkinBase.SetFrameData(glow, "qAbilityGlow", true)
                end
                UpdateBorder()
            end
        end
    end
    if not SkinBase.GetFrameData(frame, "qDelvesAbilitiesHooked") then
        SkinBase.SetFrameData(frame, "qDelvesAbilitiesHooked", true)
        frame:HookScript("OnShow", StyleDelvesAbilities)
        if frame.Refresh then hooksecurefunc(frame, "Refresh", StyleDelvesAbilities) end
        if frame.UpdatePaginatedButtonDisplay then hooksecurefunc(frame, "UpdatePaginatedButtonDisplay", StyleDelvesAbilities) end
    end
end

local function SkinDelvesCompanion()
    if not IsSettingEnabled("skinDelves") then return false end
    local frame = _G.DelvesCompanionConfigurationFrame
    if frame and not SkinBase.IsSkinned(frame) then
        if SkinBase.DeferUntilShown(frame, SkinDelvesCompanion) then return end
        SkinDelvesFrame(frame)
    end
    local abilities = _G.DelvesCompanionAbilityListFrame
    if abilities and not SkinBase.GetFrameData(abilities, "qDelvesAbilitiesHooked") then
        if SkinBase.DeferUntilShown(abilities, SkinDelvesCompanion) then return end
        StyleDelvesAbilities(abilities)
    end
end

local function SkinDelvesDifficulty()
    if not IsSettingEnabled("skinDelves") then return false end
    local frame = _G.DelvesDifficultyPickerFrame
    if frame and not SkinBase.IsSkinned(frame) then
        if SkinBase.DeferUntilShown(frame, SkinDelvesDifficulty) then return end
        SkinDelvesFrame(frame)
    end
end

local function RefreshDelves()
    SkinBase.RefreshFrameBackdropColors(_G.DelvesCompanionConfigurationFrame)
    SkinBase.RefreshFrameBackdropColors(_G.DelvesDifficultyPickerFrame)
    local abilities = _G.DelvesCompanionAbilityListFrame
    if IsSettingEnabled("skinDelves") and abilities and SkinBase.GetFrameData(abilities, "qDelvesAbilitiesHooked") then
        StyleDelvesAbilities(abilities)
    end
end
local delvesRefreshDef = {
    refresh = RefreshDelves,
    priority = 80,
    group = "skinning",
    importCategories = { "skinning", "theme" },
}
if SkinBase.RegisterSkinRefresh then
    SkinBase.RegisterSkinRefresh("skinDelves", delvesRefreshDef, {
        addons = { "Blizzard_DelvesCompanionConfiguration", "Blizzard_DelvesDifficultyPicker" },
        isLoaded = function()
            return (_G.DelvesCompanionConfigurationFrame and SkinBase.IsSkinned(_G.DelvesCompanionConfigurationFrame))
                or (_G.DelvesDifficultyPickerFrame and SkinBase.IsSkinned(_G.DelvesDifficultyPickerFrame))
                or (_G.DelvesCompanionAbilityListFrame and SkinBase.GetFrameData(_G.DelvesCompanionAbilityListFrame, "qDelvesAbilitiesHooked"))
        end,
    })
elseif ns.Registry then
    ns.Registry:Register("skinDelves", delvesRefreshDef)
end

SkinBase.OnAddOnLoaded("Blizzard_DelvesCompanionConfiguration", SkinDelvesCompanion, 0)
SkinBase.OnAddOnLoaded("Blizzard_DelvesDifficultyPicker", SkinDelvesDifficulty, 0)
