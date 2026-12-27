local ADDON_NAME, ns = ...
local Helpers = ns.Helpers

local GetSettings = Helpers.CreateDBGetter("general")

local MAX_HEALERS = 5
local BAR_W, BAR_H = 130, 12
local ROW_GAP = 3

local container
local rows = {}
local tracked = {}
local healerUnits = {}
local healerEventFrames = {}
local pendingRebuild = false

local function Cfg()
    local s = GetSettings()
    return s and s.healerMana or nil
end

local function Enabled()
    local cfg = Cfg()
    if not cfg or not cfg.enabled then return false end
    if cfg.instanceOnly ~= false then
        local inInstance = IsInInstance()
        if not inInstance then return false end
    end
    return IsInGroup()
end

local function EnsureContainer()
    if container then return end
    container = CreateFrame("Frame", "QUI_HealerManaFrame", UIParent)
    container:SetSize(BAR_W, 40)
    container:SetPoint("CENTER", UIParent, "CENTER", 0, -260)
    container:SetFrameStrata("MEDIUM")
    container:Hide()

    for i = 1, MAX_HEALERS do
        local row = CreateFrame("Frame", nil, container)
        row:SetSize(BAR_W, BAR_H)
        row:SetPoint("TOPLEFT", container, "TOPLEFT", 0, -(i - 1) * (BAR_H + ROW_GAP))

        row.name = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.name:SetPoint("BOTTOMLEFT", row, "TOPLEFT", 0, 1)
        row.name:SetJustifyH("LEFT")

        row.bar = CreateFrame("StatusBar", nil, row)
        row.bar:SetAllPoints(row)
        ns.Helpers.ApplyBarStyle(row.bar, "Interface\\TargetingFrame\\UI-StatusBar")
        row.bar:SetStatusBarColor(0.25, 0.45, 0.95)
        local bg = row.bar:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        bg:SetColorTexture(0.05, 0.05, 0.05, 0.8)

        row:Hide()
        rows[i] = row
    end
end

local function ApplyPosition()
    local cfg = Cfg()
    if not container or not cfg then return end
    container:ClearAllPoints()
    container:SetPoint("CENTER", UIParent, "CENTER",
        tonumber(cfg.offsetX) or 0, tonumber(cfg.offsetY) or -260)
end

local function SetRowName(row, unit)
    local okName, name = pcall(UnitName, unit)
    if okName and not Helpers.IsSecretValue(name) and name then
        local classColor
        local okClass, _, class = pcall(UnitClass, unit)
        if not okClass then class = nil end
        -- @secret-policy: collapse-only — white name text fallback below
        if Helpers.IsSecretValue(class) then class = nil end
        if class then
            classColor = RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
        end
        row.name:SetText(name)
        if classColor then
            row.name:SetTextColor(classColor.r, classColor.g, classColor.b)
        else
            row.name:SetTextColor(1, 1, 1)
        end
    end
end

local function UpdateBar(unit)
    local idx = tracked[unit]
    local row = idx and rows[idx]
    if not row then return end
    local okMax, maxPower = pcall(UnitPowerMax, unit, 0)
    local okCur, curPower = pcall(UnitPower, unit, 0)
    if not okMax or not okCur then return end
    if not Helpers.IsSecretValue(maxPower) then
        if maxPower == nil then return end
    end
    if not Helpers.IsSecretValue(curPower) then
        if curPower == nil then return end
    end
    ns.SafeCallMethod("sink-forward", row.bar, "SetMinMaxValues", 0, maxPower)
    ns.SafeCallMethod("sink-forward", row.bar, "SetValue", curPower)
end

local function OnHealerPowerEvent(_, event, unit, powerType)
    if Helpers.IsSecretValue(unit) or not unit or not tracked[unit] then return end
    if event == "UNIT_POWER_UPDATE" and not Helpers.IsSecretValue(powerType)
        and powerType ~= nil and powerType ~= "MANA" then
        return
    end
    UpdateBar(unit)
end

local function SyncHealerPowerEvents(count)
    for i = 1, #healerEventFrames do
        healerEventFrames[i]:UnregisterAllEvents()
    end
    if count <= 0 then return end

    -- RegisterUnitEvent accepts at most 2 unit tokens per frame; 3 frames
    -- cover MAX_HEALERS (5) with zero non-healer wakeups.
    local frameIdx = 0
    local i = 1
    while i <= count do
        frameIdx = frameIdx + 1
        local uf = healerEventFrames[frameIdx]
        if not uf then
            uf = CreateFrame("Frame")
            uf:SetScript("OnEvent", OnHealerPowerEvent)
            healerEventFrames[frameIdx] = uf
        end
        local u1 = healerUnits[i]
        local u2 = healerUnits[i + 1]
        if uf.RegisterUnitEvent then
            if u2 then
                uf:RegisterUnitEvent("UNIT_POWER_UPDATE", u1, u2)
                uf:RegisterUnitEvent("UNIT_MAXPOWER", u1, u2)
            else
                uf:RegisterUnitEvent("UNIT_POWER_UPDATE", u1)
                uf:RegisterUnitEvent("UNIT_MAXPOWER", u1)
            end
        else
            uf:RegisterEvent("UNIT_POWER_UPDATE")
            uf:RegisterEvent("UNIT_MAXPOWER")
        end
        i = i + 2
    end
end

local function RebuildRoster()
    if not Enabled() then
        wipe(tracked)
        wipe(healerUnits)
        SyncHealerPowerEvents(0)
        if InCombatLockdown() then
            pendingRebuild = true
        else
            pendingRebuild = false
            if container then container:Hide() end
        end
        return
    end

    if InCombatLockdown() then
        -- Unregister stale healer unit events immediately even during combat;
        -- defer only protected layout/container mutations until PLAYER_REGEN_ENABLED.
        local kept = 0
        for i = 1, #healerUnits do
            local unit = healerUnits[i]
            local keepUnit = false
            if UnitExists(unit) then
                local role = UnitGroupRolesAssigned(unit)
                -- @secret-policy: keep-tracked — unreadable combat role keeps existing healer tracked until post-combat rebuild
                if Helpers.IsSecretValue(role) then
                    keepUnit = true
                elseif role == "HEALER" then
                    keepUnit = true
                end
            end
            if keepUnit then
                kept = kept + 1
                healerUnits[kept] = unit
            else
                tracked[unit] = nil
            end
        end
        for i = kept + 1, #healerUnits do
            healerUnits[i] = nil
        end
        if kept == 0 then
            wipe(tracked)
        end
        SyncHealerPowerEvents(kept)
        pendingRebuild = true
        return
    end
    pendingRebuild = false
    wipe(tracked)
    wipe(healerUnits)

    EnsureContainer()

    local units = {}
    if IsInRaid() then
        for i = 1, GetNumGroupMembers() do units[#units + 1] = "raid" .. i end
    else
        units[#units + 1] = "player"
        for i = 1, 4 do units[#units + 1] = "party" .. i end
    end

    local shown = 0
    for _, unit in ipairs(units) do
        if shown >= MAX_HEALERS then break end
        local role = UnitGroupRolesAssigned(unit)
        -- @secret-policy: collapse-only — secret-role units are not tracked
        if Helpers.IsSecretValue(role) then role = nil end
        if UnitExists(unit) and role == "HEALER" then
            shown = shown + 1
            tracked[unit] = shown
            healerUnits[shown] = unit
            local row = rows[shown]
            SetRowName(row, unit)
            row:Show()
            UpdateBar(unit)
        end
    end
    for i = shown + 1, MAX_HEALERS do rows[i]:Hide() end

    SyncHealerPowerEvents(shown)

    if shown > 0 then
        container:SetHeight(shown * (BAR_H + ROW_GAP) + 12)
        ApplyPosition()
        container:Show()
    else
        container:Hide()
    end
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("GROUP_ROSTER_UPDATE")
frame:RegisterEvent("PLAYER_ROLES_ASSIGNED")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("PLAYER_REGEN_ENABLED")
frame:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_REGEN_ENABLED" then
        if pendingRebuild then
            RebuildRoster()
        end
    else
        RebuildRoster()
    end
end)

ns.RefreshHealerMana = RebuildRoster

if ns.Registry then
    ns.Registry:Register("healerMana", {
        refresh = ns.RefreshHealerMana,
        priority = 30,
        group = "qol",
        importCategories = { "qol" },
    })
end

local previewActive = false
ns.ToggleHealerManaPreview = function(show)
    EnsureContainer()
    if show then
        previewActive = true
        for i = 1, 2 do
            local row = rows[i]
            row.name:SetText(i == 1 and (ns.L["Healer"] .. " 1") or (ns.L["Healer"] .. " 2"))
            row.name:SetTextColor(1, 1, 1)
            row.bar:SetMinMaxValues(0, 100)
            row.bar:SetValue(i == 1 and 75 or 40)
            row:Show()
        end
        for i = 3, MAX_HEALERS do rows[i]:Hide() end
        container:SetHeight(2 * (BAR_H + ROW_GAP) + 12)
        ApplyPosition()
        container:Show()
    elseif previewActive then
        previewActive = false
        RebuildRoster()
    end
end
