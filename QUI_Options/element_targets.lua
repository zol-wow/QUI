local _, ns = ...
local Picker = QUI.GUI.ElementPicker
local secret = issecretvalue or function() return false end

-- Descriptors are { region field, priority, label, binding suffix, surface tab, text setting prefix }.
-- Keep these independent of translated control labels and generated page indices.
local BODY, ICON, TEXT = 1, 2, 3

local function Fraction(point, low, high)
    if point:find(low, 1, true) then return 0 end
    if point:find(high, 1, true) then return 1 end
    return 0.5
end

-- A configured box is always relative to a readable, visible owner. Width,
-- height and offsets are in that owner's UI units, bounds in physical pixels.
local function Anchored(owner, point, relative, x, y, width, height)
    local scale = owner.scale
    local left = owner.left + owner.width * Fraction(relative, "LEFT", "RIGHT")
    local bottom = owner.bottom + owner.height * Fraction(relative, "BOTTOM", "TOP")
    return {
        left = left + (x - width * Fraction(point, "LEFT", "RIGHT")) * scale,
        bottom = bottom + (y - height * Fraction(point, "BOTTOM", "TOP")) * scale,
        width = width * scale, height = height * scale, scale = scale,
        layer = owner.layer, level = owner.level, preview = true,
    }
end

-- Numeric text can make both the anchors and ink metrics secret. Estimate a
-- single line from its configured style, never from the underlying value.
local function UnitTextBox(frame, field, unit)
    local group = not unit
    local owner = Picker:Bounds(group and frame or frame.healthBar)
    if not owner then return end
    local db = QUI.db and QUI.db.profile
    local cfg
    if group then
        local gf = ns.QUI_GroupFrames
        cfg = gf.GetVisualDB and gf.GetVisualDB(frame._isRaid)
            or (db and db.quiGroupFrames[frame._isRaid and "raid" or "party"])
        cfg = cfg and cfg[field]
    else
        local uf = ns.QUI_UnitFrames
        cfg = uf._GetUnitSettings and uf._GetUnitSettings(unit) or (db and db.quiUnitFrames[unit])
        if field == "name" and cfg then cfg = cfg.name or cfg end
    end
    if not cfg then return end
    local name, power = field == "name", field == "powerText"
    if (name and cfg.showName == false) or (power and cfg.showPowerText == false)
        or (field == "health" and (cfg.showHealth == false or cfg.showHealthText == false)) then return end
    local anchor = cfg[field .. "Anchor"] or (name and "LEFT" or power and "BOTTOMRIGHT" or "RIGHT")
    local x = cfg[field .. "OffsetX"] or (name and 4 or -4)
    local y = cfg[field .. "OffsetY"] or (power and 2 or 0)
    local size = cfg[field .. "FontSize"] or 12
    local style = power and cfg.powerTextFormat or cfg.healthDisplayStyle
    if not style and field == "health" then
        style = cfg.showHealthAbsolute and (cfg.showHealthPercent == false and "absolute" or "both") or "percent"
    end
    local em = name and 7 or (style == "both" or style == "both_reverse") and 7.5
        or style == "percent" and 3 or 4.5
    local width, height = em * size, size * 1.15
    if group then
        -- Group chrome stretches left/right anchors across half a frame.
        local side = Fraction(anchor, "LEFT", "RIGHT")
        local span = owner.width / owner.scale * (side == 0.5 and 1 or 0.5)
        local pad = math.abs(x)
        width = math.min(width, span - 2 * pad)
        if width <= 0 then return end
        local align = Fraction(cfg[field .. "Justify"] or anchor, "LEFT", "RIGHT")
        x = pad + align * (span - 2 * pad - width) - side * (span - width)
        if anchor:find("BOTTOM", 1, true) then y = y + (frame._bottomPad or 0) end
    end
    return Anchored(owner, anchor, anchor, x, y, width, height)
end

local function BindPart(hit, part, feature, label, prefix, unit, provider)
    if not hit then return end
    hit.feature, hit.tab, hit.unit, hit.provider = feature, part[5], unit, provider
    hit.label = label .. "  ›  " .. part[3]
    hit.path = prefix .. part[4]
end

local function Parts(hitTest, frame, parts, feature, label, prefix, unit, provider)
    if not frame then return end
    for _, part in ipairs(parts) do
        local region = frame[part[1]]
        local hit, opaque = hitTest(region, part[2])
        if opaque and part[6] then
            local box = UnitTextBox(frame, part[6], unit)
            if box then hit = hitTest(region, part[2], box) end
        end
        BindPart(hit, part, feature, label, prefix, unit, provider)
    end
end

local unitParts = {
    { "nameText", TEXT, ns.L["Name Text"], "nameFontSize", "text", "name" },
    { "levelText", TEXT, ns.L["Level Text"], "levelFontSize", "text" },
    { "healthText", TEXT, ns.L["Health Text"], "healthFontSize", "text", "health" },
    { "powerText", TEXT, ns.L["Power Text"], "powerTextFontSize", "text", "powerText" },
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
    { "nameText", TEXT, ns.L["Name Text"], "name.nameFontSize", "appearance", "name" },
    { "healthText", TEXT, ns.L["Health Text"], "health.healthFontSize", "health", "health" },
    { "healthBar", BODY, ns.L["Health Bar"], "general.texture", "health" },
    { "powerBar", BODY, ns.L["Power Bar"], "power.powerBarHeight", "appearance" },
    { "targetMarker", ICON, ns.L["Target Marker"], "indicators.targetMarkerSize", "indicators" },
    { "roleIcon", ICON, ns.L["Role Icon"], "indicators.roleIconSize", "indicators" },
    { "portrait", ICON, ns.L["Portrait"], "portrait.portraitSize", "appearance" },
}
local partyParts = {
    { "levelText", TEXT, ns.L["Level Text"], "name.levelFontSize", "appearance" },
}

local auraText = {
    { "_quiDuration", "duration", ns.L["Duration Text"], "CENTER", 0, 0, 2 },
    { "_quiCount", "stack", ns.L["Stack Text"], "BOTTOMRIGHT", -1, 1, 1.25 },
    { "_quiCaster", "casterName", ns.L["Caster Name"], "BOTTOM", 0, 1 },
}

local function AuraContainer(hitTest, frame, container, feature, label, unit, provider)
    local profile = container._quiProfile
    local element = profile and profile.sourceElement
    if not element or element.enabled == false or element.displayType == "healthTint"
        or element.displayType == "border" or profile.opacity == 0 then return end
    local bounds, opaque = Picker:Bounds(container)
    if not bounds and not opaque then return end

    local function Bind(region, box, priority, caption, part, key)
        local hit = hitTest(region, priority, box)
        if not hit then return end
        local kind = element.mode == "tracked" and ns.L["Tracked Aura"]
            or (element.auraType == "HARMFUL" and ns.L["Debuffs"] or ns.L["Buffs"])
        hit.feature, hit.unit, hit.provider = feature, unit, provider
        hit.label = label .. "  ›  " .. kind .. "  ›  " .. caption
        hit.element, hit.part, hit.key = element, part, key
        hit.db = part and element[part] or element
    end

    local function Button(button, box, slot)
        local region = button or container
        box.slot = slot
        if element.displayType == "bar" then
            Bind(region, box, ICON, ns.L["Bar"], "bar", "thickness")
            return
        end
        local square = element.displayType == "square"
        Bind(region, box, ICON, square and ns.L["Square Size"] or ns.L["Icon Size"], nil, "iconSize")
        if square then return end
        for _, part in ipairs(auraText) do
            local cfg = profile[part[2]]
            if cfg and cfg.show ~= false then
                local text, textBox, hiddenGeometry
                if button then
                    text = button[part[1]]
                    textBox, hiddenGeometry = Picker:Bounds(text, true)
                end
                if not button or hiddenGeometry then
                    local size = cfg.fontSize or profile.fontSize or 11
                    local point = cfg.anchor or part[4]
                    local width = part[7] and size * part[7] or box.width / box.scale
                    textBox = Anchored(box, point, point, cfg.offsetX or part[5], cfg.offsetY or part[6],
                        width, size * 1.15)
                end
                if textBox then
                    textBox.slot = slot
                    Bind(text or region, textBox, TEXT, part[3], part[2], "fontSize")
                end
            end
        end
    end

    local function Origin()
        if unit then return ns.QUI_UnitFrameAuras.PreviewResolve(element) end
        if container == frame._quiLiveContainer then return profile, profile.anchor, 0, 0 end
        return profile, profile.anchor, profile.offsetX, profile.offsetY
    end
    if element.mode == "tracked" and not ns.AuraSlots.UsesDynamicGroups(element) then
        -- Fixed slots retain their spell index, including gaps for parked slots.
        for index, slot in ipairs(container._quiSlots or {}) do
            if not slot.parked and slot.frame then
                local box, hiddenGeometry = Picker:Bounds(slot.frame, true)
                if hiddenGeometry then
                    local owner = bounds or Picker:Bounds(frame)
                    if not owner then return end
                    local _, point, x, y = Origin()
                    if bounds then point, x, y = profile.anchor, 0, 0 end
                    local dx, dy, w, h = ns.AuraSlots.SlotGeometry(container, element, profile, index, profile.maxIcons)
                    box = Anchored(owner, profile.anchor, point, x + dx, y + dy, w, h)
                end
                if box then Button(slot.frame, box, index) end
            end
        end
        return
    end
    for _, button in ipairs(container._quiButtons or {}) do
        local box, hiddenGeometry = Picker:Bounds(button, true)
        if box then
            Button(button, box)
        elseif hiddenGeometry then
            -- Flow points and container size are secret. The pool includes
            -- unused buttons in arbitrary order, so preview the configured
            -- slots once, without trying to infer which auras are active.
            local owner = Picker:Bounds(frame)
            if not owner then return end
            local layout, point, x, y = Origin()
            ns.AuraPreview.ForEachSlot(frame, element, layout, nil, function(index, corner, dx, dy, w, h)
                local preview = Anchored(owner, corner, point, x + dx, y + dy, w, h)
                Button(nil, preview, index)
            end)
            return
        end
    end
end

local function Auras(hitTest, frame, feature, label, unit, provider)
    if not frame or not frame._quiAuraContainers then return end
    if ns.AuraGlue.AurasAreSecret() then return end
    for _, container in ipairs(frame._quiAuraContainers) do
        ns.SafeCall("secret-probe", AuraContainer, hitTest, frame, container, feature, label, unit, provider)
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
local function ReadCountdown(cd, resolve)
    if secret(cd) or not cd or Picker.IsForbidden(cd) then return end
    if resolve then return resolve(cd) end
    if cd.GetCountdownFontString then return cd:GetCountdownFontString() end
end
local function Countdown(hitTest, cd)
    local ok, text = ns.SafeCall("secret-probe", ReadCountdown, cd)
    if ok then return hitTest(text, TEXT) end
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
local CDM_PAGE = "cooldownManagerContainersPage"

-- A native aura run can replace its hidden base bar, and its packed size
-- can make later bars' points secret too. The outer frame keeps public
-- capacity bounds. Preview those slots without walking secure children.
local function BarPreview(bar, index)
    local state = bar._barState
    local owner = Picker:Bounds(state.container)
    if not owner then return end
    local cfg = state.settings
    local vertical, grow = cfg.orientation == "vertical", cfg.growUp ~= false
    local anchor = vertical and (grow and "LEFT" or "RIGHT") or (grow and "BOTTOM" or "TOP")
    local size, length = cfg.barHeight or 25, cfg.barWidth or 215
    local offset = (index - 1) * (size + (cfg.spacing or 2)) * (grow and 1 or -1)
    local row = Anchored(owner, anchor, anchor, vertical and offset or 0, vertical and 0 or offset,
        vertical and size or length, vertical and length or size)
    local body, icon = row, nil
    if not cfg.hideIcon then
        local bottom = cfg.iconPosition == "bottom"
        local point = vertical and (bottom and "BOTTOM" or "TOP") or "LEFT"
        icon = Anchored(row, point, point, 0, 0, size, size)
        local far = vertical and (bottom and "TOP" or "BOTTOM") or "RIGHT"
        body = Anchored(row, far, far, 0, 0, vertical and size or length - size, vertical and length - size or size)
    end
    return body, icon
end

local function BarTextBox(bar, body, duration)
    local cfg = bar._barState and bar._barState.settings
    if not body or not cfg or cfg.hideText or (duration and bar._hideDurationText)
        or (cfg.orientation == "vertical" and not cfg.showTextOnVertical) then return end
    local font = cfg.textSize or 14
    local width = body.width / body.scale
    if duration then
        return Anchored(body, "RIGHT", "RIGHT", -4, 0, math.min(width * 0.35, font * 3), font * 1.15)
    end
    return Anchored(body, "LEFT", "LEFT", 4, 0, math.min(width * 0.6, font * 8), font * 1.15)
end

local function BarParts(hitTest, bar, option, prefix, previewIndex)
    local body, icon
    if previewIndex then
        body, icon = BarPreview(bar, previewIndex)
        if not body then return end
    end
    for _, part in ipairs(trackedParts) do
        local hit, opaque, box
        local region = previewIndex and bar or bar[part[1]]
        if not previewIndex then
            hit, opaque = hitTest(region, part[2])
        elseif part[2] == ICON then
            box = icon
        elseif part[2] == BODY then
            box = body
        end
        if part[2] == TEXT and (previewIndex or opaque) then
            body = body or Picker:Bounds(bar.StatusBar)
            box = BarTextBox(bar, body, part[1] == "DurationText")
        end
        if box then hit = hitTest(region, part[2], box) end
        BindPart(hit, part, CDM_PAGE, option.text, prefix, nil, option.value)
    end
end

local function Bars(hitTest, bars, option, prefix)
    local index = 0
    for _, bar in ipairs(bars:GetActiveBars(option.value)) do
        local run = bar._nativeAuraRun or bar._nativeAuraOverlay
        local box, opaque
        if bar._barState then box, opaque = Picker:Bounds(bar) end
        if box or not bar._barState then
            index = index + 1
            BarParts(hitTest, bar, option, prefix)
        elseif run or opaque then
            index = index + 1
            if not ns.AuraGlue.AurasAreSecret() then
                if run then box, opaque = Picker:Bounds(run.container) end
                if box or opaque then BarParts(hitTest, bar, option, prefix, index) end
            end
        end
    end
end

local function NativeCooldown(hitTest, icon, label, prefix, key, row)
    if Picker.IsForbidden(icon) then return end
    local env = ns.CDMReanchorRealEnv
    local function Text(region, part, field)
        local hit, opaque = hitTest(region, TEXT)
        if opaque then
            local owner = Picker:Bounds(icon)
            local cfg = ns.CDMShared.GetContainerDB(key)
            if row and cfg then cfg = cfg["row" .. row] end
            if not owner or not cfg then return end
            local stack = field == "stack"
            if (stack and cfg.hideStackText) or (not stack and cfg.hideDurationText) then return end
            local point = cfg[field .. "Anchor"] or (stack and "BOTTOMRIGHT" or "CENTER")
            local size = cfg[field .. "Size"] or 14
            local box = Anchored(owner, point, point, cfg[field .. "OffsetX"] or 0, cfg[field .. "OffsetY"] or 0,
                size * (stack and 1.25 or 2), size * 1.15)
            hit = hitTest(region, TEXT, box)
        end
        BindPart(hit, part, CDM_PAGE, label, prefix, nil, key)
    end
    BindPart(hitTest(icon.Icon, ICON), cooldownParts[3], CDM_PAGE, label, prefix, nil, key)
    Text(env.ResolveStackText(icon), cooldownParts[2], "stack")
    Text(ReadCountdown(icon.Cooldown, env.ResolveCountdownFontString), cooldownParts[1], "duration")
end

local function Cooldown(hitTest, icon, option, prefix, flat, boot)
    local key, label = option.value, option.text
    local row
    if not flat then
        if boot then
            local entry = boot:GetEntryForFrame(icon)
            row = boot.GetRowForFrame and boot:GetRowForFrame(icon) or (entry and entry._assignedRow)
        else
            row = icon._rowConfig and icon._rowConfig.rowNum
        end
        if not row then return end
        label = label .. "  ›  " .. ns.L["Row "] .. row
        prefix = prefix .. "row" .. row .. "."
    end
    if boot then
        return NativeCooldown(hitTest, icon, label, prefix, key, row)
    end
    Parts(hitTest, icon, cooldownParts, CDM_PAGE, label, prefix, nil, key)
    local duration = Countdown(hitTest, icon.Cooldown)
    if duration then
        duration.feature, duration.provider, duration.tab = CDM_PAGE, key, "layout"
        duration.label, duration.path = label .. "  ›  " .. ns.L["Duration Text"], prefix .. "durationSize"
    end
end
Picker:RegisterSource(function(hitTest)
    local model, shared = ns.QUI_CooldownManagerSettingsModel, ns.CDMShared
    local factory, bars, boot = ns.CDMIconFactory, ns.CDMBars, ns._cdmBoot
    if not model or not (factory or bars or boot) then return end
    for _, option in ipairs(model.GetContainerOptions()) do
        local key = option.value
        local prefix = (model.IsBuiltIn(key) and "ncdm." or "ncdm.containers.") .. key .. "."
        local kind = shared and shared.GetContainerType(key)
        local shape = shared and shared.GetContainerShape and shared.GetContainerShape(key)
        if shape == "bar" or kind == "auraBar" or key == "trackedBar" then
            if bars then Bars(hitTest, bars, option, prefix) end
        else
            local flat = key == "buff" or kind == "aura"
            local native = boot and boot.GetReanchoredFrames and boot:GetReanchoredFrames(key)
            if native then
                for _, icon in ipairs(native) do
                    ns.SafeCall("secret-probe", Cooldown, hitTest, icon, option, prefix, flat, boot)
                end
            end
            if factory then
                for _, icon in ipairs(factory:GetIconPool(key)) do
                    Cooldown(hitTest, icon, option, prefix, flat)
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
