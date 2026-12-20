local _, ns = ...
local E = ns.AuraElements
local SafeValue = ns.Helpers.SafeValue
local Missing = {}
ns.QUI_GFMissingAuras = Missing

-- The native layout is one pixel wide when empty. A match advances the
-- clipping window past the entire badge, including the widest frame border.
-- Only the window moves. Its scriptless child stays anchored to the real
-- icon position or health fill. Never inspect a button or the layout rect.
local WINDOW = 1024
local LAYOUT_TEMPLATE = "DisableUntrustedLayoutScriptsTemplate"
local function InitializeButton(button)
    button:EnableMouse(false)
    button:SetSize(1, 1)
    button:SetAlpha(0)
end

local function NewCell(frame, preview)
    local root = CreateFrame("Frame", nil, frame)
    root:Hide()
    local cell = { root = root, parent = root, art = {} }
    if not preview then
        local container = CreateFrame("AuraContainer", nil, root, "CustomAuraContainerTemplate")
        container:SetSize(WINDOW + 1, 1)
        container:SetPoint("TOPLEFT", root)
        container:SetEditModePreviewEnabled(false)
        local clip = CreateFrame("Frame", nil, root, LAYOUT_TEMPLATE)
        clip:SetSize(WINDOW, WINDOW)
        clip:SetClipsChildren(true)
        clip:SetPoint("TOPLEFT", container, "TOPRIGHT", -1, 0)
        cell.parent, cell.container = clip, container
        cell.groups = 0
    end
    return cell
end

local function BindGroup(cell, index, filters)
    local container = cell.container
    local key = "buff" .. index
    local filter = filters.isFromPlayerOrPlayerPet and "HELPFUL|PLAYER" or "HELPFUL"
    if index > cell.groups then
        container:AddAuraGroup(key, filter, {
            maxFrameCount = 1, candidateFilters = filters,
            layout = { elementWidth = WINDOW + 1, elementHeight = 1 },
            initializeFrame = InitializeButton,
        })
        cell.groups = index
    else
        container:SetAuraGroupFilterString(key, filter)
        container:SetAuraGroupCandidateFilters(key, filters)
        container:SetAuraGroupEnabled(key, true)
    end
end

local function BindCell(cell, unit, any, mine)
    local container = cell.container
    container:SetUnit(unit)
    BindGroup(cell, 1, any or mine)
    if any and mine then
        BindGroup(cell, 2, mine)
    elseif cell.groups == 2 then
        container:SetAuraGroupEnabled("buff2", false)
    end
    container:SetEnabled(true)
end

local function StyleIcon(badge, icon, profile)
    local edge = badge.edge or badge:CreateTexture(nil, "BACKGROUND")
    badge.edge = edge
    edge:SetAllPoints(badge)
    local border = profile.borderColor or {}
    edge:SetColorTexture(border[1] or 0, border[2] or 0, border[3] or 0, border[4] or 1)
    edge:SetShown(profile.showBorder)
    local inset = profile.showBorder and profile.borderSize or 0
    local tex = badge.texture
    tex:ClearAllPoints()
    tex:SetPoint("TOPLEFT", badge, "TOPLEFT", inset, -inset)
    tex:SetPoint("BOTTOMRIGHT", badge, "BOTTOMRIGHT", -inset, inset)
    tex:SetTexture(icon)
    tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    tex:SetDesaturated(true)
end

local function StyleCell(cell, frame, element, index, icon, priority, bottomPad)
    local kind = element.displayType
    local root = cell.root
    local badge = cell.art[kind]
    if not badge then
        badge = CreateFrame("Frame", nil, cell.parent, LAYOUT_TEMPLATE)
        badge:SetAllPoints(root)
        cell.art[kind] = badge
    end
    if cell.active ~= badge then
        if cell.active then cell.active:Hide() end
        cell.active = badge
        badge:Show()
    end
    local bar = frame.healthBar
    local level = frame:GetFrameLevel() + ns.QUI_GroupFrameChrome.LEVELS.AURA_HOST
    local color = element.color or {}
    root:ClearAllPoints()
    if kind == "border" then
        local size = math.max(1, tonumber(element.border and element.border.thickness) or 2)
        local anchor = bar or frame
        root:SetPoint("TOPLEFT", anchor, "TOPLEFT", -size, size)
        root:SetPoint("BOTTOMRIGHT", anchor, "BOTTOMRIGHT", size, -size)
        ns.QUI_GroupFrameAuraRender:StyleBorderSlot(badge, anchor, size, color, priority)
    elseif kind == "healthTint" then
        local fill = bar and bar:GetStatusBarTexture()
        if not fill then return false end
        root:SetAllPoints(bar)
        level = bar:GetFrameLevel() + 1
        local tint = badge.tint or badge:CreateTexture(nil, "OVERLAY")
        badge.tint = tint
        tint:ClearAllPoints()
        tint:SetAllPoints(fill)
        tint:SetColorTexture(color[1] or 1, color[2] or 1, color[3] or 1, color[4] or 1)
    else
        local layout = ns.QUI_GroupFrameIconLayout
        local p = ns.AuraGlue.ElementProfile(element)
        local vertical = p.grow == "UP" or p.grow == "DOWN"
        local wrap = p.wrap
        if vertical then wrap = p.anchor:find("RIGHT") and "LEFT" or "RIGHT" end
        local dx, dy = layout.CalculateSlotOffset(index, p.iconSize, p.spacing, p.grow,
            p.maxIcons, p.maxPerRow, wrap, p.rowSpacing)
        if bottomPad and p.anchor:find("BOTTOM") then dy = dy + bottomPad end
        root:SetSize(p.iconSize, p.iconSize)
        root:SetPoint(layout.GetIconAnchorForGrow(p.anchor, p.grow), frame, p.anchor,
            p.offsetX + dx, p.offsetY + dy)
        local tex = badge.texture or badge:CreateTexture(nil, "ARTWORK")
        badge.texture = tex
        if kind == "square" then
            tex:SetAllPoints(badge)
            tex:SetColorTexture(color[1] or 1, color[2] or 1, color[3] or 1, color[4] or 1)
        else
            StyleIcon(badge, icon, p)
        end
    end
    badge:SetFrameLevel(level)
    return true
end

function Missing.Eligible(unit)
    if type(SafeValue(unit)) ~= "string"
        or not (unit == "player" or unit:match("^party%d+$") or unit:match("^raid%d+$")) then
        return false
    end
    return SafeValue(UnitExists(unit)) == true
        and SafeValue(UnitIsConnected(unit)) == true
        and SafeValue(UnitIsDeadOrGhost(unit), true) == false
        and SafeValue(UnitIsVisible(unit)) == true
        and SafeValue(UnitCanAssist("player", unit)) == true
        and SafeValue(UnitPhaseReason(unit), true) == nil
end

-- Some aura IDs are aliases of a learned cast. A missing spellbook entry
-- alone is insufficient to identify the cast, especially after a spec swap.
local function KnownSpell(id)
    if C_SpellBook and C_SpellBook.IsSpellKnown and SafeValue(C_SpellBook.IsSpellKnown(id)) == true then
        return true
    end
    local entry = ns.CDMIndex and ns.CDMIndex.Get(id)
    local info = entry and ns.CDMCatalog and ns.CDMCatalog.GetCooldownInfo(entry.cooldownID)
    return info and SafeValue(info.isKnown) == true
end

local function Candidates(element, id, preview)
    if type(id) ~= "number" or id <= 0 or id ~= math.floor(id)
        or not (C_Spell and C_Spell.DoesSpellExist) or SafeValue(C_Spell.DoesSpellExist(id)) ~= true then return end
    if element.onlyMineSpells ~= nil and type(element.onlyMineSpells) ~= "table" then return end
    local mine = E.EffectiveOnlyMine(element, id)
    if type(mine) ~= "boolean" then return end
    if not preview and mine and not KnownSpell(id) then return end
    local ids = E.TrackedSpellCandidates(id)
    if not next(ids) then return end
    return ids, mine
end

local function Activate(state, frame, element, index, icon, priority, bottomPad, any, mine)
    local n = state.count + 1
    local cell = state[n]
    if not cell then
        cell = NewCell(frame, state.preview)
        state[n] = cell
    end
    if not StyleCell(cell, frame, element, index, icon, priority, bottomPad) then return end
    if cell.container then
        -- Wait for the range sink to receive a fresh answer for this unit.
        cell.root:SetAlpha(0)
        BindCell(cell, state.unit, any, mine)
    end
    state.count = n
    cell.root:Show()
end

local function SyncElement(state, frame, element, priority, bottomPad)
    local spells = element.spells
    if type(spells) ~= "table" or #spells == 0 then return end
    local shared = element.displayType == "healthTint" or element.displayType == "border"
    local any, mine
    for i, id in ipairs(spells) do
        local ids, onlyMine = Candidates(element, id, state.preview)
        if shared then
            -- All candidates must be checkable to conclude that none match.
            -- One group per caster policy preserves per-spell overrides.
            if not ids then return end
            if onlyMine then
                mine = mine or { includeSpellIDs = {}, isFromPlayerOrPlayerPet = true }
            else
                any = any or { includeSpellIDs = {} }
            end
            local filters = onlyMine and mine or any
            for candidate in pairs(ids) do filters.includeSpellIDs[candidate] = true end
        elseif ids then
            local icon = element.displayType == "icon" and SafeValue(C_Spell.GetSpellTexture(id))
            if icon or element.displayType == "square" then
                local filters = { includeSpellIDs = ids, isFromPlayerOrPlayerPet = onlyMine or nil }
                Activate(state, frame, element, i, icon, priority, bottomPad, filters)
            end
        end
    end
    if shared then Activate(state, frame, element, 1, nil, priority, bottomPad, any, mine) end
end

function Missing.Clear(frame)
    local state = frame._quiMissingAuras
    if not state then return end
    for i = 1, state.count do
        local cell = state[i]
        cell.root:Hide()
        if cell.container then cell.container:SetEnabled(false) end
    end
    state.count, state.unit = 0, nil
end

local function Sync(frame, unit, elements, role, isSelf, preview, bottomPad)
    Missing.Clear(frame)
    if #elements == 0 then return end
    local state = frame._quiMissingAuras
    if not state then
        state = { count = 0, preview = preview }
        frame._quiMissingAuras = state
    end
    state.unit, state.role, state.isSelf = unit, role, isSelf
    state.eligible = state.preview or Missing.Eligible(unit)
    if not state.eligible then return end
    for priority, element in ipairs(elements) do
        if E.SupportsMissingIndicator(element) and E.ElementAppliesToRole(element, role, isSelf) then
            SyncElement(state, frame, element, priority, bottomPad)
        end
    end
end

function Missing.Sync(frame, unit, elements, role, isSelf)
    Sync(frame, unit, elements, role, isSelf, false)
end

function Missing.Preview(frame, elements, role, isSelf, bottomPad)
    local missing, regular = {}, {}
    for _, element in ipairs(elements) do
        if element.mode == "tracked" and element.showWhenMissing == true then
            missing[#missing + 1] = element
        else
            regular[#regular + 1] = element
        end
    end
    Sync(frame, nil, missing, role, isSelf, true, bottomPad)
    return regular
end

function Missing.ApplyRange(frame, inRange)
    local state = frame._quiMissingAuras
    if not (state and state.unit) then return end
    if not ns.Helpers.IsSecretValue(inRange) and inRange == nil then inRange = false end
    for i = 1, state.count do
        state[i].root:SetAlphaFromBoolean(inRange, 1, 0)
    end
end
