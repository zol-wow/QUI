local _, ns = ...
local Picker = QUI.GUI.ElementPicker

-- Descriptors are { region field, priority, label, binding suffix, surface tab }.
-- Keep these independent of translated control labels and generated page indices.
local BODY, ICON, TEXT = 1, 2, 3
local function Parts(hitTest, frame, parts, feature, label, prefix, unit, provider)
    if not frame then return end
    for _, part in ipairs(parts) do
        local region = frame[part[1]]
        local hit = hitTest(region, part[2])
        if hit then
            hit.feature, hit.tab, hit.unit, hit.provider = feature, part[5], unit, provider
            hit.label = label .. "  ›  " .. part[3]
            hit.path = prefix .. part[4]
        end
    end
end

local unitParts = {
    { "nameText", TEXT, ns.L["Name Text"], "nameFontSize", "text" },
    { "levelText", TEXT, ns.L["Level Text"], "levelFontSize", "text" },
    { "healthText", TEXT, ns.L["Health Text"], "healthFontSize", "text" },
    { "powerText", TEXT, ns.L["Power Text"], "powerTextFontSize", "text" },
    { "healthBar", BODY, ns.L["Health Bar"], "texture", "frame" },
    { "powerBar", BODY, ns.L["Power Bar"], "powerBarHeight", "bars" },
    { "portrait", ICON, ns.L["Portrait"], "portraitSize", "portrait" },
    { "targetMarker", ICON, ns.L["Target Marker"], "targetMarker.size", "indicators" },
    { "leaderIcon", ICON, ns.L["Leader Icon"], "leaderIcon.size", "indicators" },
    { "classificationIcon", ICON, ns.L["Classification Icon"], "classificationIcon.size", "indicators" },
}
local castParts = {
    { "spellText", TEXT, ns.L["Spell Text"], "castbar.spellTextAnchor", "castbar" },
    { "timeText", TEXT, ns.L["Time Text"], "castbar.timeTextAnchor", "castbar" },
    { "empoweredLevelText", TEXT, ns.L["Stage Number Anchor"], "castbar.empoweredLevelTextAnchor", "castbar" },
    { "icon", ICON, ns.L["Spell Icon"], "castbar.iconSize", "castbar" },
    { "statusBar", BODY, ns.L["Castbar"], "castbar.height", "castbar" },
}
local groupParts = {
    { "nameText", TEXT, ns.L["Name Text"], "name.nameFontSize", "appearance" },
    { "healthText", TEXT, ns.L["Health Text"], "health.healthFontSize", "health" },
    { "healthBar", BODY, ns.L["Health Bar"], "general.texture", "health" },
    { "powerBar", BODY, ns.L["Power Bar"], "power.powerBarHeight", "appearance" },
    { "targetMarker", ICON, ns.L["Target Marker"], "indicators.targetMarkerSize", "indicators" },
    { "roleIcon", ICON, ns.L["Role Icon"], "indicators.roleIconSize", "indicators" },
    { "portrait", ICON, ns.L["Portrait"], "portrait.portraitSize", "appearance" },
}
local partyParts = {
    { "levelText", TEXT, ns.L["Level Text"], "name.levelFontSize", "appearance" },
}

local function AuraButton(hitTest, button, element, feature, label, unit, provider)
    local function Bind(region, priority, caption, part, key)
        local hit = hitTest(region, priority)
        if not hit then return end
        local kind = element.mode == "tracked" and ns.L["Tracked Aura"]
            or (element.auraType == "HARMFUL" and ns.L["Debuffs"] or ns.L["Buffs"])
        hit.feature, hit.unit, hit.provider = feature, unit, provider
        hit.label = label .. "  ›  " .. kind .. "  ›  " .. caption
        hit.element, hit.part, hit.key = element, part, key
        hit.db = part and element[part] or element
    end
    if element.displayType == "bar" then
        Bind(button, ICON, ns.L["Bar"], "bar", "thickness")
    else
        Bind(button, ICON, element.displayType == "square" and ns.L["Square Size"] or ns.L["Icon Size"], nil, "iconSize")
    end
    if element.displayType == "square" or element.displayType == "bar" then return end
    Bind(button._quiDuration, TEXT, ns.L["Duration Text"], "duration", "fontSize")
    Bind(button._quiCount, TEXT, ns.L["Stack Text"], "stack", "fontSize")
    Bind(button._quiCaster, TEXT, ns.L["Caster Name"], "casterName", "fontSize")
end

local function Auras(hitTest, frame, feature, label, unit, provider)
    if not frame or not frame._quiAuraContainers then return end
    for _, container in ipairs(frame._quiAuraContainers) do
        local element = container._quiProfile and container._quiProfile.sourceElement
        if element and element.displayType ~= "healthTint" and element.displayType ~= "border" then
            for _, button in ipairs(container._quiButtons or {}) do
                AuraButton(hitTest, button, element, feature, label, unit, provider)
            end
            for _, slot in ipairs(container._quiSlots or {}) do
                if slot.frame then AuraButton(hitTest, slot.frame, element, feature, label, unit, provider) end
            end
        end
    end
end

Picker:RegisterSource(function(hitTest)
    local uf = ns.QUI_UnitFrames
    if not uf then return end
    local casts = uf.castbars or (ns.QUI_Castbar and ns.QUI_Castbar.castbars)
    local labels = ns.QUI_UnitFramesUnitDisplayNames
    local function Unit(token, key)
        local frame = uf.frames and uf.frames[token]
        local label, prefix = labels[key], "quiUnitFrames." .. key .. "."
        Parts(hitTest, frame, unitParts, "unitFramesPage", label, prefix, key)
        Parts(hitTest, casts and casts[token], castParts, "unitFramesPage", label, prefix, key)
        Auras(hitTest, frame, "aurasUnitPage", label, key)
    end
    for _, key in ipairs({ "player", "target", "focus", "pet", "targettarget" }) do Unit(key, key) end
    for i = 1, 5 do Unit("boss" .. i, "boss") end
end)

Picker:RegisterSource(function(hitTest)
    local group = ns.QUI_GroupFrames
    if not group or not group.allFrames then return end
    for _, frame in ipairs(group.allFrames) do
        local mode = frame._isRaid and "raid" or "party"
        local label = frame._isRaid and ns.L["Raid Frames"] or ns.L["Party Frames"]
        local provider = mode .. "Frames"
        local prefix = "quiGroupFrames." .. mode .. "."
        Parts(hitTest, frame, groupParts, "groupFramesPage", label, prefix, nil, provider)
        if not frame._isRaid then
            Parts(hitTest, frame, partyParts, "groupFramesPage", label, prefix, nil, provider)
        end
        Auras(hitTest, frame, "aurasGroupPage", label, nil, provider)
    end
end)

local actionParts = {
    { "HotKey", TEXT, ns.L["Keybind Text"], "keybindFontSize" },
    { "Count", TEXT, ns.L["Stack Count"], "countFontSize" },
    { "Name", TEXT, ns.L["Macro Names"], "macroNameFontSize" },
}
local barKeys = { "bar1", "bar2", "bar3", "bar4", "bar5", "bar6", "bar7", "bar8", "pet", "stance" }
local function Countdown(hitTest, cd)
    if cd and cd.GetCountdownFontString and not (cd.IsForbidden and cd:IsForbidden()) then
        local text = cd:GetCountdownFontString()
        if text then return hitTest(text, TEXT) end
    end
end
Picker:RegisterSource(function(hitTest)
    Auras(hitTest, _G.QUI_BuffIconContainer, "aurasActionBarPage", ns.L["Player"])
    Auras(hitTest, _G.QUI_DebuffIconContainer, "aurasActionBarPage", ns.L["Player"])
    local buttons = ns.ActionBarsOwned and ns.ActionBarsOwned.nativeButtons
    if not buttons then return end
    for index, key in ipairs(barKeys) do
        local provider = (index > 8) and key .. "Bar" or key
        local label = key == "pet" and ns.L["Pet Bar"] or key == "stance" and ns.L["Stance Bar"]
            or ns.L["Bar"] .. " " .. index
        local prefix = "actionBars.bars." .. key .. "."
        for _, button in ipairs(buttons[key] or {}) do
            Parts(hitTest, button, actionParts, "actionBarsPerBar", label, prefix, nil, provider)
            local hit = hitTest(button, BODY)
            if hit then
                hit.feature, hit.provider = "actionBarsPerBar", provider
                hit.label, hit.path = label .. "  ›  " .. ns.L["Button Size"], prefix .. "ownedLayout.buttonSize"
            end
            local duration = Countdown(hitTest, button.cooldown or button.Cooldown)
            if duration then
                duration.feature, duration.provider = "actionBarsPerBar", provider
                duration.label, duration.path = label .. "  ›  " .. ns.L["Cooldown Duration Text"], prefix .. "cooldownTextFontSize"
            end
        end
    end
end)

local cooldownParts = {
    { "DurationText", TEXT, ns.L["Duration Text"], "durationSize", "layout" },
    { "StackText", TEXT, ns.L["Stack Text"], "stackSize", "layout" },
    { "Icon", ICON, ns.L["Icon Size"], "iconSize", "layout" },
}
local trackedParts = {
    { "NameText", TEXT, ns.L["Name Text"], "textSize", "layout" },
    { "DurationText", TEXT, ns.L["Duration Text"], "textSize", "layout" },
    { "IconContainer", ICON, ns.L["Icon Position"], "iconPosition", "layout" },
    { "StatusBar", BODY, ns.L["Bar Height"], "barHeight", "layout" },
}
local function Cooldown(hitTest, icon, feature, label, prefix, key)
    Parts(hitTest, icon, cooldownParts, feature, label, prefix, nil, key)
    local duration = Countdown(hitTest, icon.Cooldown)
    if duration then
        duration.feature, duration.provider, duration.tab = feature, key, "layout"
        duration.label, duration.path = label .. "  ›  " .. ns.L["Duration Text"], prefix .. "durationSize"
    end
end
Picker:RegisterSource(function(hitTest)
    local model = ns.QUI_CooldownManagerSettingsModel
    local factory, bars = ns.CDMIconFactory, ns.CDMBars
    if not model or not (factory or bars) then return end
    for _, option in ipairs(model.GetContainerOptions()) do
        local key = option.value
        local prefix = (model.IsBuiltIn(key) and "ncdm." or "ncdm.containers.") .. key .. "."
        local kind = ns.CDMShared and ns.CDMShared.GetContainerType(key)
        local feature = "cooldownManagerContainersPage"
        if key == "trackedBar" or kind == "auraBar" then
            if bars then
                for _, bar in ipairs(bars:GetActiveBars(key)) do
                    Parts(hitTest, bar, trackedParts, feature, option.text, prefix, nil, key)
                end
            end
        elseif factory then
            for _, icon in ipairs(factory:GetIconPool(key)) do
                if key == "buff" or kind == "aura" then
                    Cooldown(hitTest, icon, feature, option.text, prefix, key)
                else
                    local row = icon._rowConfig and icon._rowConfig.rowNum
                    if row then
                        local label = option.text .. "  ›  " .. ns.L["Row "] .. row
                        Cooldown(hitTest, icon, feature, label, prefix .. "row" .. row .. ".", key)
                    end
                end
            end
        end
    end
end)

local xpParts = {
    { "headerLeft", TEXT, ns.L["Header Font Size"], "headerFontSize" },
    { "headerRight", TEXT, ns.L["Header Font Size"], "headerFontSize" },
    { "line1", TEXT, ns.L["Font Size"], "fontSize" },
    { "line2", TEXT, ns.L["Font Size"], "fontSize" },
    { "line3", TEXT, ns.L["Font Size"], "fontSize" },
    { "barText", TEXT, ns.L["Text Size"], "fontSize" },
    { "barContainer", BODY, ns.L["Bar Height"], "barHeight" },
}
local brezParts = {
    { "chargeText", TEXT, ns.L["Charges Font Size"], "fontSize" },
    { "timerText", TEXT, ns.L["Timer Font Size"], "timerFontSize" },
}
Picker:RegisterSource(function(hitTest)
    local function Single(region, priority, label, feature, path)
        local hit = hitTest(region, priority)
        if hit then hit.feature, hit.label, hit.path = feature, label, path end
        return hit
    end
    local function Resource(bar, label, feature, prefix)
        if not bar then return end
        Single(bar, BODY, label .. "  ›  " .. ns.L["Height"], feature, prefix .. ".height")
        local text = Single(bar.TextValue, TEXT, label .. "  ›  " .. ns.L["Text Size"], feature)
        -- Secondary text may use a per-spec binding with no fixed profile path.
        if text then text.key = "textSize" end
    end
    Resource(_G.QUIPowerBar, ns.L["Primary Resource"], "primaryPower", "powerBar")
    Resource(_G.QUISecondaryPowerBar, ns.L["Secondary Resource"], "secondaryPower", "secondaryPowerBar")
    if _G.QUI_MinimapBackdrop and _G.QUI_MinimapBackdrop:IsVisible() then
        Single(_G.Minimap, BODY, ns.L["Map Dimensions"], "minimap", "minimap.size")
    end
    Single(_G.QUI_MinimapMailButton, ICON, ns.L["Mail Button"], "minimap", "minimap.mailConfig.scale")
    Single(_G.QUI_DrawerToggle, ICON, ns.L["Button Drawer"], "minimap", "minimap.buttonDrawer.toggleSize")
    Single(_G.QUI_DatatextPanel, BODY, ns.L["Panel Height (Per Row)"], "datatextPanel", "datatext.height")
    Single(_G.QUI_LustTimer, BODY, ns.L["Lust Timer"], "lustTimer", "lustTimer.height")
    local timer = _G.QUI_CombatTimer
    Single(timer, BODY, ns.L["Combat Timer"], "combatTimer", "combatTimer.height")
    Single(timer and timer.text, TEXT, ns.L["Combat Timer"] .. "  ›  " .. ns.L["Font Size"], "combatTimer", "combatTimer.fontSize")
    Parts(hitTest, _G.QUI_XPTracker, xpParts, "xpTracker", ns.L["XP Tracker"], "xpTracker.")
    Parts(hitTest, _G.QUI_BrezCounter, brezParts, "brezCounter", ns.L["Battle Res"], "brzCounter.")
end)
