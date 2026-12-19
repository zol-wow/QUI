local _, ns = ...

-- A separate container keeps the border slots scriptless for their entire
-- lifetime. An ordinal that used to hold a clickable icon can't be safely
-- repurposed as a passive outline while aura buttons are restricted.
local Borders = {}
ns.QUI_GFBorderFeeder = Borders

local function SetSource(frame, state, useCache)
    if not useCache and frame._quiAuraRenderBorderOwner then
        ns.QUI_GroupFrameAuraRender:Release(frame, frame._quiAuraRenderBorderOwner)
    end
    -- Keep native assignments warm even while the readable renderer owns
    -- the outline. Never query a slot to find out which border is present.
    if state and state.cached ~= useCache then
        state.cached = useCache
        state.container:SetAlpha(useCache and 0 or 1)
    end
end

function Borders.UpdateSource(frame, readable)
    SetSource(frame, frame._quiBorderFeeder, readable and frame._quiAuraRenderBorderOwner ~= nil)
end

function Borders.Clear(frame)
    local state = frame._quiBorderFeeder
    SetSource(frame, state, false)
    if not state then return end
    state.container:Hide()
    state.container:SetEnabled(false)
    state.unit = nil
end

local function StyleSlot(slot, button, anchor, size, color, priority)
    ns.QUI_GroupFrameAuraRender:StyleBorderSlot(button, anchor, size, color, priority)
    slot.anchor, slot.size, slot.priority = anchor, size, priority
    slot.r, slot.g, slot.b, slot.a = color[1], color[2], color[3], color[4]
end

local function BindSlot(state, index, element, filters, anchor, priority, enabled)
    local container, slots = state.container, state.slots
    local filter = element.auraType or "HELPFUL"
    if filters.isFromPlayerOrPlayerPet then filter = filter .. "|PLAYER" end
    local size = math.max(1, tonumber(element.border and element.border.thickness) or 2)
    local color = element.color or {}
    local slot = slots[index]
    if not slot then
        slot = { key = "border" .. index }
        -- Blizzard applies button access restrictions AFTER initializeFrame.
        -- This is also the only styling opportunity on a mid-combat join.
        slot.button = container:AddAuraSlot(slot.key, filter, {
            candidateFilters = filters,
            initializeFrame = function(button)
                StyleSlot(slot, button, anchor, size, color, priority)
            end,
        })
        slots[index] = slot
    else
        if slot.anchor ~= anchor or slot.size ~= size or slot.priority ~= priority
            or slot.r ~= color[1] or slot.g ~= color[2] or slot.b ~= color[3] or slot.a ~= color[4] then
            if ns.AuraGlue.AurasAreSecret() then
                -- Never apply a new spell's filters to the previous profile's art.
                container:SetAuraSlotEnabled(slot.key, false)
                return false
            end
            StyleSlot(slot, slot.button, anchor, size, color, priority)
        end
        container:SetAuraSlotFilterString(slot.key, filter)
        container:SetAuraSlotCandidateFilters(slot.key, filters)
    end
    container:SetAuraSlotEnabled(slot.key, enabled)
    return true
end

function Borders.Sync(frame, unit, elements, role, isSelf)
    if #elements == 0 or not ns.Helpers.SafeValue(UnitIsConnected(unit), false) then
        Borders.Clear(frame)
        return true
    end
    local state = frame._quiBorderFeeder
    if not state then
        local container = CreateFrame("AuraContainer", nil, frame, "CustomAuraContainerTemplate")
        container:SetSize(1, 1)
        container:SetPoint("TOPLEFT", frame, "TOPLEFT")
        -- Buttons inherit the next frame level, the normal aura host band.
        container:SetFrameLevel(frame:GetFrameLevel() + ns.QUI_GroupFrameChrome.LEVELS.AURA_HOST - 1)
        state = { container = container, slots = {} }
        frame._quiBorderFeeder = state
    end
    local container = state.container
    if state.unit and state.unit ~= unit then Borders.Clear(frame) end
    state.unit, state.role, state.isSelf = unit, role, isSelf
    container:SetUnit(unit)

    local count, complete = 0, true
    local anchor = frame.healthBar or frame
    local ownerEligible = false
    for priority, element in ipairs(elements) do
        -- Keep a stable ordinal across role changes so an existing slot can
        -- be enabled in combat without moving or restyling its protected art.
        local enabled = ns.AuraElements.ElementAppliesToRole(element, role, isSelf)
        if enabled and element.id == frame._quiAuraRenderBorderOwner then ownerEligible = true end
        -- Both supported clients reject unfilterable auras when includeSpellIDs
        -- is present. For friendly debuffs this admits only NeverSecret spells.
        for pass = 1, 2 do
            local filters = ns.AuraSlots.FeederCandidates(element, pass == 2)
            if filters then
                count = count + 1
                if not BindSlot(state, count, element, filters, anchor, priority, enabled) then
                    complete = false
                end
            end
        end
    end
    for i = count + 1, #state.slots do
        container:SetAuraSlotEnabled(state.slots[i].key, false)
    end
    Borders.UpdateSource(frame, ownerEligible and not ns.AuraGlue.AurasAreSecret())
    container:SetEnabled(true)
    container:Show()
    return complete
end
