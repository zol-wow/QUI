local ADDON_NAME, ns = ...
local QUICore = ns.Addon
local Helpers = ns.Helpers
local SkinBase = ns.SkinBase
local LSM = ns.LSM

local function CJKFont(fs, p, s, f)
    if ns.Helpers and ns.Helpers.ApplyFontWithFallback then
        ns.Helpers.ApplyFontWithFallback(fs, p, s, f)
    else
        fs:SetFont(p, s, f)
    end
end

local tinsert, tremove = tinsert, tremove

local Loot = {}
QUICore.Loot = Loot

local function GetThemeColors()
    local db = QUICore.db and QUICore.db.profile or {}
    local sr, sg, sb, sa, bgr, bgg, bgb, bga = SkinBase.GetWindowColors(db.loot or {}, "loot")
    local ar, ag, ab, aa = SkinBase.GetSkinColors(db.loot or {}, "loot")
    return {bgr, bgg, bgb, bga}, {sr, sg, sb, sa}, {0.95, 0.96, 0.97, 1}, {ar, ag, ab, aa}
end

local MAX_LOOT_SLOTS = 10
local MAX_ROLL_FRAMES = 8
local SLOT_HEIGHT = 32
local SLOT_WIDTH = 230
local SLOT_SPACING = 2
local HEADER_HEIGHT = 30
local LOOT_FRAME_WIDTH = 280
local LOOT_FRAME_HEIGHT = 200
local ICON_SIZE = 28
local ICON_BORDER_SIZE = 30
local ROLL_FRAME_HEIGHT = 50
local ROLL_FRAME_WIDTH = 340
local ROLL_ICON_SIZE = 32
local ROLL_BUTTON_SIZE = 26
local ROLL_TIMER_HEIGHT = 6

local ROLL_TEXTURES = {
    pass = "Interface\\Buttons\\UI-GroupLoot-Pass-Up",
    disenchant = "Interface\\Buttons\\UI-GroupLoot-DE-Up",
    greed = "Interface\\Buttons\\UI-GroupLoot-Coin-Up",
    need = "Interface\\Buttons\\UI-GroupLoot-Dice-Up",
    transmog = "Interface\\MINIMAP\\TRACKING\\Transmogrifier",
}

local lootFrame = nil
local rollFramePool = {}
local rollPreviewFramePool = {}
local rollPreviewActive = false
local activeRolls = {}
local rollAnchor = nil
local waitingRolls = {}

local rollTimerFrames = {}
local rollTimerManager = CreateFrame("Frame")
rollTimerManager:Hide()
rollTimerManager:SetScript("OnUpdate", function(self, elapsed)
    local anyActive = false
    for frame in pairs(rollTimerFrames) do
        local remaining = _G.GetLootRollTimeLeft(frame.rollID)
        if remaining > 0 then
            frame.timer:SetValue(remaining / frame.rollTime)
            anyActive = true
        else
            frame.timer:SetValue(0)
            rollTimerFrames[frame] = nil
        end
    end
    if not anyActive then
        self:Hide()
    end
end)

local hookedBorders = Helpers.CreateStateTable()
local hookedContainers = Helpers.CreateStateTable()
local hookedLootFrames = Helpers.CreateStateTable()
local itemBorders = Helpers.CreateStateTable()
local frameParts = Helpers.CreateStateTable()

local ProcessRollQueue
local StartRoll
local HideEditModeBorder
local pendingLootFrameHeight = nil

local function GetGeneralFont()
    local db = QUICore.db and QUICore.db.profile and QUICore.db.profile.general
    return (db and db.font) or "Quazii"
end

local function GetDB()
    return QUICore.db and QUICore.db.profile or {}
end

local function IsUncollectedTransmog(itemLink)
    if not itemLink then return false end
    if not C_TransmogCollection or not C_TransmogCollection.PlayerHasTransmogItemModifiedAppearance then
        return false
    end
    local itemID, _, _, _, _, classID = C_Item.GetItemInfoInstant(itemLink)
    if not itemID then return false end

    if classID ~= 2 and classID ~= 4 then return false end

    local _, sourceID = C_TransmogCollection.GetItemInfo(itemLink)
    if sourceID then
        local _, canCollect = C_TransmogCollection.PlayerCanCollectSource(sourceID)
        if canCollect then
            local collected = C_TransmogCollection.PlayerHasTransmogItemModifiedAppearance(sourceID)
            return not collected
        end
    end
    return false
end

local function CreateLootSlot(parent, index)
    local bgColor, borderColor, textColor, accentColor = GetThemeColors()

    local slot = CreateFrame("Button", "QUI_LootSlot"..index, parent)
    slot:SetSize(SLOT_WIDTH, SLOT_HEIGHT)
    slot:SetPoint("TOP", parent, "TOP", 0, -((index-1) * (SLOT_HEIGHT + SLOT_SPACING)))

    slot.icon = slot:CreateTexture(nil, "ARTWORK")
    slot.icon:SetSize(ICON_SIZE, ICON_SIZE)
    slot.icon:SetPoint("LEFT", 4, 0)
    slot.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

    slot.iconBorder = CreateFrame("Frame", nil, slot, "BackdropTemplate")
    slot.iconBorder:SetSize(ICON_BORDER_SIZE, ICON_BORDER_SIZE)
    slot.iconBorder:SetPoint("CENTER", slot.icon, "CENTER")
    SkinBase.ApplyChromeBackdrop(slot.iconBorder, { radius = 4, background = false })
    SkinBase.RoundIconTexture(slot, slot.icon)

    slot.name = slot:CreateFontString(nil, "OVERLAY")
    CJKFont(slot.name, LSM:Fetch("font", GetGeneralFont()), 11, "OUTLINE")
    slot.name:SetPoint("LEFT", slot.icon, "RIGHT", 6, 0)
    slot.name:SetPoint("RIGHT", slot, "RIGHT", -40, 0)
    slot.name:SetJustifyH("LEFT")
    slot.name:SetWordWrap(false)

    slot.count = slot:CreateFontString(nil, "OVERLAY")
    CJKFont(slot.count, LSM:Fetch("font", GetGeneralFont()), 10, "OUTLINE")
    SkinBase.SetPixelPoint(slot.count, "BOTTOMRIGHT", slot.icon, "BOTTOMRIGHT", -2, 2)
    slot.count:SetTextColor(1, 1, 1)

    slot.transmogMarker = slot:CreateFontString(nil, "OVERLAY")
    CJKFont(slot.transmogMarker, LSM:Fetch("font", GetGeneralFont()), 12, "OUTLINE")
    slot.transmogMarker:SetPoint("TOPRIGHT", slot, "TOPRIGHT", -4, -4)
    slot.transmogMarker:SetText("*")
    slot.transmogMarker:SetTextColor(1, 0.82, 0)
    slot.transmogMarker:Hide()

    slot.questIcon = slot:CreateTexture(nil, "OVERLAY")
    slot.questIcon:SetSize(14, 14)
    SkinBase.SetPixelPoint(slot.questIcon, "TOPLEFT", slot.icon, "TOPLEFT", -2, 2)
    slot.questIcon:SetAtlas("QuestNormal")
    slot.questIcon:Hide()

    slot:SetHighlightTexture("Interface\\Buttons\\WHITE8x8")
    slot:GetHighlightTexture():SetVertexColor(accentColor[1], accentColor[2], accentColor[3], 0.2)

    slot:SetScript("OnClick", function(self)
        if self.slotIndex then
            local link = GetLootSlotLink(self.slotIndex)
            if IsModifiedClick() then
                HandleModifiedItemClick(link)
                return
            end
            local texture, name, _, _, quality = GetLootSlotInfo(self.slotIndex)
            LootFrame.selectedLootFrame = self
            LootFrame.selectedSlot = self.slotIndex
            LootFrame.selectedItemLink = link
            LootFrame.selectedQuality = quality
            LootFrame.selectedItemName = name
            LootFrame.selectedTexture = texture
            StaticPopup_Hide("CONFIRM_LOOT_DISTRIBUTION")
            LootSlot(self.slotIndex)
            EventRegistry:TriggerEvent("LootFrame.ItemLooted")
        end
    end)

    slot:SetScript("OnEnter", function(self)
        if self.slotIndex then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            local ok = ns.SafeCallMethod("best-effort-style", GameTooltip, "SetLootItem", self.slotIndex)
            if ok then
                GameTooltip:Show()
            else
                GameTooltip:Hide()
            end
        end
    end)
    slot:SetScript("OnLeave", GameTooltip_Hide)

    slot:Hide()
    return slot
end

local function CreateLootWindow()
    local bgColor, borderColor, textColor, accentColor = GetThemeColors()

    local frame = CreateFrame("Frame", "QUI_LootFrame", UIParent, "BackdropTemplate")
    frame:SetSize(LOOT_FRAME_WIDTH, LOOT_FRAME_HEIGHT)
    frame:SetFrameStrata("DIALOG")
    frame:SetToplevel(true)
    frame:SetClampedToScreen(true)
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:Hide()

    SkinBase.ApplyChromeBackdrop(frame, { radius = 8, background = true, withInsets = false })
    Helpers.SetFrameBackdropColor(frame, unpack(bgColor))
    Helpers.SetFrameBackdropBorderColor(frame, unpack(borderColor))

    frame.header = frame:CreateFontString(nil, "OVERLAY")
    CJKFont(frame.header, LSM:Fetch("font", GetGeneralFont()), 12, "OUTLINE")
    frame.header:SetPoint("TOP", 0, -8)
    frame.header:SetTextColor(unpack(textColor))
    frame.header:SetText(ns.L["Loot"])

    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", function(self)
        if IsShiftKeyDown() then
            self:StartMoving()
        end
    end)
    frame:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        if ns.UIKit and ns.UIKit.RefreshRoundedSurfaces then
            ns.UIKit.RefreshRoundedSurfaces(self)
        end
    end)

    frame.closeBtn = SkinBase.CreateCloseButton(frame, {
        size = 16, lineLen = 8,
        point = "TOPRIGHT", x = -4, y = -4,
        onClick = function()
            if frame._previewMode then
                Loot:HideLootPreview()
            else
                CloseLoot()
            end
        end,
    })

    frame.slots = {}
    frame.scrollFrame = CreateFrame("ScrollFrame", nil, frame, "ScrollFrameTemplate")
    frame.scrollFrame:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, -HEADER_HEIGHT)
    frame.scrollFrame:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -40, 10)
    frame.scrollChild = CreateFrame("Frame", nil, frame.scrollFrame)
    frame.scrollChild:SetPoint("TOPLEFT", frame.scrollFrame, "TOPLEFT", 0, 0)
    frame.scrollChild:SetSize(SLOT_WIDTH, MAX_LOOT_SLOTS * (SLOT_HEIGHT + SLOT_SPACING))
    frame.scrollFrame:SetScrollChild(frame.scrollChild)
    SkinBase.SkinTrimScrollBar(frame.scrollFrame.ScrollBar)
    for i = 1, MAX_LOOT_SLOTS do
        frame.slots[i] = CreateLootSlot(frame.scrollChild, i)
    end

    return frame
end

local function ApplyLootFrameHeight(height)
    if not lootFrame or not height then
        return
    end

    if InCombatLockdown() then
        pendingLootFrameHeight = height
        return
    end

    pendingLootFrameHeight = nil
    lootFrame:SetHeight(height)
end

local lootSessionOpen = false

local function IsLootGameplayHidden()
    local lm = ns.QUI_LayoutMode
    if lm and lm.isActive then return false end
    local core = (Helpers and Helpers.GetCore and Helpers.GetCore()) or ns.Addon or QUICore
    local hidden = core and core.db and core.db.profile
        and core.db.profile.layoutMode and core.db.profile.layoutMode.hiddenHandles
    return hidden and hidden.lootFrame == true
end

local function OnLootOpened(autoLoot, isFromItem, refreshOnly)
    local numItems = GetNumLootItems()
    if numItems == 0 and not refreshOnly then return end

    -- Native loot events take ownership back from the layout preview.
    if lootFrame and lootFrame._previewMode then Loot:HideLootPreview() end

    local db = GetDB()
    if not db.loot or not db.loot.enabled then return end

    if db.general and db.general.fastAutoLoot then return end
    lootSessionOpen = true

    if not refreshOnly and not InCombatLockdown() then
        if db.loot.lootUnderMouse then
            local x, y = GetCursorPosition()
            local scale = UIParent:GetEffectiveScale()
            local offsetX = tonumber(db.loot.lootUnderMouseOffsetX) or 0
            local offsetY = tonumber(db.loot.lootUnderMouseOffsetY) or 0
            lootFrame:ClearAllPoints()
            lootFrame:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", (x / scale) + offsetX, (y / scale) + offsetY)
        elseif not (_G.QUI_HasFrameAnchor and _G.QUI_HasFrameAnchor("lootFrame")) then
            lootFrame:ClearAllPoints()
            lootFrame:SetPoint("CENTER", UIParent, "CENTER", 0, 100)
        else
            if ns.QUI_Anchoring and ns.QUI_Anchoring.ApplyFrameAnchorSubtree then
                ns.QUI_Anchoring:ApplyFrameAnchorSubtree("lootFrame")
            elseif _G.QUI_ApplyAllFrameAnchors then
                _G.QUI_ApplyAllFrameAnchors()
            end
        end
    end

    local visibleSlots = 0
    for i = 1, numItems do
        local slot = lootFrame.slots[i]
        if not slot then
            slot = CreateLootSlot(lootFrame.scrollChild, i)
            lootFrame.slots[i] = slot
        end
        if slot and LootSlotHasItem(i) then
            local texture, name, quantity, currencyID, quality, locked, isQuestItem,
                  questID, isActive = GetLootSlotInfo(i)

            slot.slotIndex = i
            slot.icon:SetTexture(texture)
            Helpers.ApplyIconStyle(slot, slot.icon)
            slot.name:SetText(name or "")

            local r, g, b = C_Item.GetItemQualityColor(quality or 1)
            Helpers.SetFrameBackdropBorderColor(slot.iconBorder, r, g, b, 1)
            slot.name:SetTextColor(r, g, b)

            if quantity and quantity > 1 then
                slot.count:SetText(quantity)
                slot.count:Show()
            else
                slot.count:Hide()
            end

            slot.questIcon:SetShown(isQuestItem or (questID and questID > 0))

            if db.loot.showTransmogMarker then
                local link = GetLootSlotLink(i)
                local isUncollected = IsUncollectedTransmog(link)
                slot.transmogMarker:SetShown(isUncollected)
            else
                slot.transmogMarker:Hide()
            end

            slot:Show()
            visibleSlots = visibleSlots + 1
        elseif slot then
            slot:Hide()
        end
    end

    for i = numItems + 1, #lootFrame.slots do
        if lootFrame.slots[i] then
            lootFrame.slots[i]:Hide()
        end
    end

    local height = 40 + (visibleSlots * (SLOT_HEIGHT + SLOT_SPACING))
    lootFrame.scrollChild:SetHeight(numItems * (SLOT_HEIGHT + SLOT_SPACING))
    ApplyLootFrameHeight(math.min(height, math.max(100, UIParent:GetHeight() - 100)))
    if not refreshOnly then lootFrame.scrollFrame:SetVerticalScroll(0) end
    if not IsLootGameplayHidden() then
        lootFrame:Show()
    end
end

local function OnLootSlotCleared(slot)
    if lootFrame and lootFrame.slots[slot] then
        lootFrame.slots[slot]:Hide()
    end
end

local function OnLootClosed()
    lootSessionOpen = false
    if lootFrame then
        lootFrame:Hide()
        for i = 1, #lootFrame.slots do
            if lootFrame.slots[i] then
                lootFrame.slots[i]:Hide()
            end
        end
    end
end

function Loot:ReconcileGameplayVisibility()
    if not lootFrame or lootFrame._previewMode then return end
    local db = GetDB()
    if db.loot and db.loot.enabled and not (db.general and db.general.fastAutoLoot)
        and lootSessionOpen and not IsLootGameplayHidden()
    then
        lootFrame:Show()
    else
        lootFrame:Hide()
    end
end

local function CreateRollButton(parent, rollType, rollValue, texture)
    local btn = CreateFrame("Button", nil, parent)
    btn:SetSize(ROLL_BUTTON_SIZE, ROLL_BUTTON_SIZE)

    btn.icon = btn:CreateTexture(nil, "ARTWORK")
    btn.icon:SetAllPoints()
    btn.icon:SetTexture(texture)

    btn:SetHighlightTexture("Interface\\Buttons\\UI-Common-MouseHilight", "ADD")

    btn.rollValue = rollValue
    btn.rollType = rollType

    btn:SetScript("OnClick", function(self)
        local frame = self:GetParent()
        if frame.rollID then
            local rollID = frame.rollID
            RollOnLoot(rollID, self.rollValue)
            frame:Hide()
            frame.rollID = nil
            rollTimerFrames[frame] = nil
            activeRolls[rollID] = nil
            C_Timer.After(0, ProcessRollQueue)
        end
    end)

    btn:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(rollType)
        GameTooltip:Show()
    end)
    btn:SetScript("OnLeave", GameTooltip_Hide)

    return btn
end

local QUALITY_BG_TINTS = {
    [0] = { 0.5, 0.5, 0.5, 0.08 },
    [1] = { 1.0, 1.0, 1.0, 0.05 },
    [2] = { 0.12, 1.0, 0.0, 0.08 },
    [3] = { 0.0, 0.44, 0.87, 0.1 },
    [4] = { 0.64, 0.21, 0.93, 0.12 },
    [5] = { 1.0, 0.5, 0.0, 0.15 },
}

local function CreateRollFrame(index, preview)
    local bgColor, borderColor, textColor, accentColor = GetThemeColors()

    local frame = CreateFrame("Frame", (preview and "QUI_LootRollPreviewFrame" or "QUI_LootRollFrame")..index, UIParent, "BackdropTemplate")
    frame:SetSize(ROLL_FRAME_WIDTH, ROLL_FRAME_HEIGHT)
    frame:SetFrameStrata("DIALOG")
    frame:SetToplevel(true)

    SkinBase.ApplyChromeBackdrop(frame, { radius = 8, background = true, withInsets = false })
    Helpers.SetFrameBackdropColor(frame, bgColor[1], bgColor[2], bgColor[3], 0.95)
    Helpers.SetFrameBackdropBorderColor(frame, borderColor[1], borderColor[2], borderColor[3], 0.3)

    frame.qualityTint = frame:CreateTexture(nil, "BACKGROUND", nil, 1)
    frame.qualityTint:SetPoint("TOPLEFT", frame, "TOPLEFT", 8, -4)
    frame.qualityTint:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -8, 4)
    frame.qualityTint:SetColorTexture(1, 1, 1, 0.1)
    frame.qualityTint:SetBlendMode("ADD")

    frame.icon = frame:CreateTexture(nil, "ARTWORK")
    frame.icon:SetSize(ROLL_ICON_SIZE, ROLL_ICON_SIZE)
    frame.icon:SetPoint("LEFT", 4, 4)
    frame.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

    frame.iconBorder = CreateFrame("Frame", nil, frame, "BackdropTemplate")
    frame.iconBorder:SetSize(ROLL_ICON_SIZE + 4, ROLL_ICON_SIZE + 4)
    frame.iconBorder:SetPoint("CENTER", frame.icon, "CENTER")
    SkinBase.ApplyChromeBackdrop(frame.iconBorder, { radius = 4, background = false })
    SkinBase.RoundIconTexture(frame, frame.icon)

    frame.name = frame:CreateFontString(nil, "OVERLAY")
    CJKFont(frame.name, LSM:Fetch("font", GetGeneralFont()), 12, "OUTLINE")
    frame.name:SetPoint("LEFT", frame.icon, "RIGHT", 8, 0)
    frame.name:SetPoint("RIGHT", frame, "RIGHT", -120, 4)
    frame.name:SetJustifyH("LEFT")
    frame.name:SetWordWrap(false)

    frame.timer = CreateFrame("StatusBar", nil, frame)
    frame.timer:SetHeight(ROLL_TIMER_HEIGHT)
    frame.timer:SetPoint("BOTTOMLEFT", 4, 4)
    frame.timer:SetPoint("BOTTOMRIGHT", -4, 4)
    ns.Helpers.ApplyBarStyle(frame.timer, LSM:Fetch("statusbar", "Quazii") or "Interface\\TargetingFrame\\UI-StatusBar")
    frame.timer:SetStatusBarColor(accentColor[1], accentColor[2], accentColor[3], 1)
    frame.timer:SetMinMaxValues(0, 1)
    frame.timer:SetValue(1)

    frame.timer.bg = frame.timer:CreateTexture(nil, "BACKGROUND")
    frame.timer.bg:SetAllPoints()
    frame.timer.bg:SetColorTexture(0, 0, 0, 0.6)

    local buttonY = 4
    frame.passBtn = CreateRollButton(frame, "Pass", 0, ROLL_TEXTURES.pass)
    frame.passBtn:SetPoint("RIGHT", frame, "RIGHT", -6, buttonY)

    frame.disenchantBtn = CreateRollButton(frame, "Disenchant", 3, ROLL_TEXTURES.disenchant)
    frame.disenchantBtn:SetPoint("RIGHT", frame.passBtn, "LEFT", -4, 0)

    frame.greedBtn = CreateRollButton(frame, "Greed", 2, ROLL_TEXTURES.greed)
    frame.greedBtn:SetPoint("RIGHT", frame.disenchantBtn, "LEFT", -4, 0)

    frame.transmogBtn = CreateRollButton(frame, TRANSMOGRIFY, 4, ROLL_TEXTURES.transmog)
    frame.transmogBtn:SetPoint("RIGHT", frame.disenchantBtn, "LEFT", -4, 0)
    frame.transmogBtn:Hide()

    frame.needBtn = CreateRollButton(frame, "Need", 1, ROLL_TEXTURES.need)
    frame.needBtn:SetPoint("RIGHT", frame.greedBtn, "LEFT", -4, 0)

    frame:EnableMouse(true)
    frame:SetScript("OnEnter", function(self)
        if self.rollID then
            GameTooltip:SetOwner(self, "ANCHOR_BOTTOMRIGHT")
            local ok = ns.SafeCallMethod("best-effort-style", GameTooltip, "SetLootRollItem", self.rollID)
            if ok then
                GameTooltip:Show()
            else
                GameTooltip:Hide()
            end
        end
    end)
    frame:SetScript("OnLeave", GameTooltip_Hide)

    frame:Hide()
    return frame
end

local function GetAvailableRollFrame()
    local db = GetDB()
    local maxVisible = (db.lootRoll and db.lootRoll.maxFrames) or 4

    local visibleCount = 0
    for i = 1, MAX_ROLL_FRAMES do
        if rollFramePool[i] and rollFramePool[i]:IsShown() then
            visibleCount = visibleCount + 1
        end
    end

    if visibleCount >= maxVisible then
        return nil
    end

    for i = 1, MAX_ROLL_FRAMES do
        if not rollFramePool[i] then
            rollFramePool[i] = CreateRollFrame(i)
        end
        if not rollFramePool[i]:IsShown() then
            return rollFramePool[i]
        end
    end
    return nil
end

local function AnchorRollFrame(frame, growDirection, spacing, index)
    frame:ClearAllPoints()
    if growDirection == "UP" then
        frame:SetPoint("BOTTOM", rollAnchor, "TOP", 0, (index * (ROLL_FRAME_HEIGHT + spacing)))
    else
        frame:SetPoint("TOP", rollAnchor, "BOTTOM", 0, -(index * (ROLL_FRAME_HEIGHT + spacing)))
    end
end

local function PositionRollFrame(frame)
    local db = GetDB()
    local growDirection = (db.lootRoll and db.lootRoll.growDirection) or "DOWN"
    local spacing = (db.lootRoll and db.lootRoll.spacing) or 4

    local index = 0
    for _, f in pairs(activeRolls) do
        if f:IsShown() and f ~= frame then
            index = index + 1
        end
    end

    AnchorRollFrame(frame, growDirection, spacing, index)
end

local function RepositionAllRolls()
    local db = GetDB()
    local growDirection = (db.lootRoll and db.lootRoll.growDirection) or "DOWN"
    local spacing = (db.lootRoll and db.lootRoll.spacing) or 4

    local index = 0
    for _, frame in pairs(activeRolls) do
        if frame:IsShown() then
            AnchorRollFrame(frame, growDirection, spacing, index)
            if ns.UIKit and ns.UIKit.RefreshRoundedSurfaces then
                ns.UIKit.RefreshRoundedSurfaces(frame)
            end
            index = index + 1
        end
    end
end

ProcessRollQueue = function()
    RepositionAllRolls()
    if #waitingRolls > 0 then
        local nextRoll = tremove(waitingRolls, 1)
        local texture = GetLootRollItemInfo(nextRoll.rollID)
        if texture then
            StartRoll(nextRoll.rollID, nextRoll.rollTime)
        elseif #waitingRolls > 0 then
            ProcessRollQueue()
        end
    end
end

StartRoll = function(rollID, rollTime)
    local db = GetDB()
    if not db.lootRoll or not db.lootRoll.enabled then return end
    if not rollTime or rollTime <= 0 then return end

    local texture, name, count, quality, bop, canNeed, canGreed, canDE, reason, deReason, _, _, canTransmog = GetLootRollItemInfo(rollID)
    if not texture then return end

    -- Gameplay takes priority over layout previews, including queued rolls.
    if rollPreviewActive then Loot:HideRollPreview() end

    local frame = GetAvailableRollFrame()
    if not frame then
        tinsert(waitingRolls, { rollID = rollID, rollTime = rollTime })
        return
    end

    frame:SetAlpha(1)
    frame:SetScript("OnUpdate", nil)

    local buttons = { frame.needBtn, frame.greedBtn, frame.disenchantBtn, frame.passBtn, frame.transmogBtn }
    for _, btn in ipairs(buttons) do
        btn:Enable()
        btn:SetAlpha(1)
        btn.icon:SetDesaturated(false)
        btn:Show()
    end

    frame.rollID = rollID
    frame.rollTime = rollTime

    frame.icon:SetTexture(texture)
    Helpers.ApplyIconStyle(frame, frame.icon)
    frame.name:SetText(name or "")

    local r, g, b = C_Item.GetItemQualityColor(quality or 1)
    Helpers.SetFrameBackdropBorderColor(frame.iconBorder, r, g, b, 1)
    frame.name:SetTextColor(r, g, b)

    local tint = QUALITY_BG_TINTS[quality or 1] or QUALITY_BG_TINTS[1]
    frame.qualityTint:SetColorTexture(tint[1], tint[2], tint[3], tint[4])

    frame.needBtn:SetEnabled(canNeed)
    frame.needBtn.icon:SetDesaturated(not canNeed)
    frame.needBtn:SetAlpha(canNeed and 1 or 0.4)

    frame.greedBtn:SetEnabled(canGreed)
    frame.greedBtn.icon:SetDesaturated(not canGreed)
    frame.greedBtn:SetAlpha(canGreed and 1 or 0.4)

    frame.disenchantBtn:SetEnabled(canDE)
    frame.disenchantBtn.icon:SetDesaturated(not canDE)
    frame.disenchantBtn:SetAlpha(canDE and 1 or 0.4)
    frame.disenchantBtn:SetShown(canDE)

    if canTransmog then
        frame.transmogBtn:SetEnabled(true)
        frame.transmogBtn.icon:SetDesaturated(false)
        frame.transmogBtn:SetAlpha(1)
        frame.transmogBtn:Show()
        frame.greedBtn:Hide()
        frame.needBtn:ClearAllPoints()
        frame.needBtn:SetPoint("RIGHT", frame.transmogBtn, "LEFT", -4, 0)
    else
        frame.transmogBtn:Hide()
        frame.greedBtn:Show()
        frame.needBtn:ClearAllPoints()
        frame.needBtn:SetPoint("RIGHT", frame.greedBtn, "LEFT", -4, 0)
    end

    PositionRollFrame(frame)

    local _, _, _, accentColor = GetThemeColors()
    frame.timer:SetStatusBarColor(accentColor[1], accentColor[2], accentColor[3], 1)
    rollTimerFrames[frame] = true
    rollTimerManager:Show()

    activeRolls[rollID] = frame
    frame:Show()
end

local function CancelRoll(rollID)
    for i = #waitingRolls, 1, -1 do
        if waitingRolls[i].rollID == rollID then
            tremove(waitingRolls, i)
            return
        end
    end

    local frame = activeRolls[rollID]
    if frame then
        frame:Hide()
        frame.rollID = nil
        rollTimerFrames[frame] = nil
        activeRolls[rollID] = nil
        C_Timer.After(0, ProcessRollQueue)
    end
end

local function CancelAllRolls()
    waitingRolls = {}
    for _, frame in pairs(activeRolls) do
        frame:Hide()
        frame.rollID = nil
    end
    activeRolls = {}
    rollTimerFrames = {}
    rollTimerManager:Hide()
end

local function RestoreActiveRolls()
    local db = GetDB()
    if not db.lootRoll or not db.lootRoll.enabled then
        CancelAllRolls()
        return
    end
    if type(_G.GetActiveLootRollIDs) ~= "function" then return end
    CancelAllRolls()
    for _, rollID in ipairs(_G.GetActiveLootRollIDs()) do
        StartRoll(rollID, _G.C_Loot.GetLootRollDuration(rollID))
    end
end

local function RefreshVisibleRollFrames(immediate)
    local uikit = ns.UIKit
    local fn = uikit and (immediate and uikit.RefreshRoundedSurfaces or uikit.ScheduleRefreshRoundedSurfaces)
    if not fn then return end
    for _, frame in pairs(activeRolls) do
        if frame and frame:IsShown() then
            fn(frame)
        end
    end
    for _, frame in pairs(rollPreviewFramePool) do
        if frame and frame:IsShown() then
            fn(frame)
        end
    end
end

local function RefreshVisibleRollFramesScheduled()
    RefreshVisibleRollFrames(false)
end

local function RefreshVisibleRollFramesImmediate()
    RefreshVisibleRollFrames(true)
end

local function CreateRollAnchor()
    local anchor = CreateFrame("Frame", "QUI_LootRollAnchor", UIParent, "BackdropTemplate")
    anchor:SetSize(ROLL_FRAME_WIDTH, 1)
    anchor:SetPoint("TOP", UIParent, "TOP", 0, -200)
    anchor:SetMovable(true)
    anchor:EnableMouse(false)

    anchor:Hide()

    if type(_G.hooksecurefunc) == "function" then
        hooksecurefunc(anchor, "SetPoint", RefreshVisibleRollFramesScheduled)
        hooksecurefunc(anchor, "StopMovingOrSizing", RefreshVisibleRollFramesScheduled)
    end
    if ns.UIKit and ns.UIKit.RegisterRoundedRefreshListener then
        ns.UIKit.RegisterRoundedRefreshListener(anchor, RefreshVisibleRollFramesImmediate)
    end

    return anchor
end

local lootHistorySkinned = false

local function SkinLootHistoryElement(button)
    if hookedLootFrames[button] then return end

    if button.BackgroundArtFrame then
        button.BackgroundArtFrame:SetAlpha(0)
    end

    local item = button.Item
    if item then
        local icon = item.icon or item.Icon
        if icon then
            if item.NormalTexture then item.NormalTexture:SetAlpha(0) end
            if item.PushedTexture then item.PushedTexture:SetAlpha(0) end
            if item.HighlightTexture then item.HighlightTexture:SetAlpha(0) end

            if not itemBorders[item] then
                local quiBorder = CreateFrame("Frame", nil, item, "BackdropTemplate")
                SkinBase.SetExpandedPixelPoints(quiBorder, icon, 1)
                SkinBase.ApplyChromeBackdrop(quiBorder, { radius = 4, background = false })
                SkinBase.RoundIconTexture(item, icon)
                Helpers.SetFrameBackdropBorderColor(quiBorder, 0.6, 0.6, 0.6, 1)
                itemBorders[item] = quiBorder
            end

            icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

            if item.IconBorder and not hookedBorders[item] then
                hookedBorders[item] = true
                hooksecurefunc(item.IconBorder, "SetVertexColor", function(self, r, g, b)
                    local border = itemBorders[item]
                    if border then
                        Helpers.SetFrameBackdropBorderColor(border, r, g, b, 1)
                    end
                end)
                item.IconBorder:SetAlpha(0)
            end
        end
    end

    hookedLootFrames[button] = true
end

-- <<< QUI_TEST_EXTRACT loot_history_timer_fill
local function FitLootHistoryTimerFill(history)
    local timer = history.Timer
    if not timer or not timer.Fill or not timer.Fill:IsShown() then return end
    -- UpdateTimer writes a native 234-unit fill. Keep its remaining-time ratio
    -- while fitting that fill to the dropdown-aligned track.
    local remaining = math.max(0, math.min(1, timer.Fill:GetWidth() / 234))
    timer.Fill:SetWidth(math.max(0, timer:GetWidth() - 2 * SkinBase.GetPixelSize(timer, 1)) * remaining)
    timer.Fill:SetHeight(math.max(0, timer:GetHeight() - 2 * SkinBase.GetPixelSize(timer, 1)))
end
-- <<< QUI_TEST_EXTRACT loot_history_timer_fill

local function SkinGroupLootHistoryFrame()
    if lootHistorySkinned then return end

    local HistoryFrame = _G.GroupLootHistoryFrame
    if not HistoryFrame then return end

    local bgColor, borderColor, textColor, accentColor = GetThemeColors()

    SkinBase.HidePortraitFrameChrome(HistoryFrame)

    local hfBd = SkinBase.GetFrameData(HistoryFrame, "backdrop")
    if not hfBd then
        hfBd = CreateFrame("Frame", nil, HistoryFrame, "BackdropTemplate")
        hfBd:SetAllPoints()
        hfBd:SetFrameLevel(HistoryFrame:GetFrameLevel())
        SkinBase.ApplyChromeBackdrop(hfBd, { radius = 8, background = true, withInsets = false })
        SkinBase.SetFrameData(HistoryFrame, "backdrop", hfBd)
    end
    Helpers.SetFrameBackdropColor(hfBd, unpack(bgColor))
    Helpers.SetFrameBackdropBorderColor(hfBd, unpack(borderColor))

    local Timer = HistoryFrame.Timer
    if Timer then
        local dropdown = HistoryFrame.EncounterDropdown
        if dropdown then
            Timer:ClearAllPoints()
            Timer:SetPoint("TOPLEFT", dropdown, "BOTTOMLEFT", 0, -4)
            Timer:SetPoint("TOPRIGHT", dropdown, "BOTTOMRIGHT", 0, -4)
            Timer:SetHeight(10)
        end
        if Timer.Background then Timer.Background:SetAlpha(0) end
        if Timer.Border then Timer.Border:SetAlpha(0) end

        if Timer.Fill then
            Timer.Fill:ClearAllPoints()
            SkinBase.SetPixelPoint(Timer.Fill, "TOPLEFT", Timer, "TOPLEFT", 1, -1)
            Helpers.ApplyTextureStyle(Timer, Timer.Fill, LSM:Fetch("statusbar", "Quazii") or "Interface\\TargetingFrame\\UI-StatusBar")
            Timer.Fill:SetVertexColor(accentColor[1], accentColor[2], accentColor[3], 1)
        end

        local timerParts = frameParts[Timer]
        if not timerParts or not timerParts.bg then
            local bg = Timer:CreateTexture(nil, "BACKGROUND")
            bg:SetAllPoints()
            bg:SetColorTexture(0, 0, 0, 0.5)
            if not timerParts then timerParts = {}; frameParts[Timer] = timerParts end
            timerParts.bg = bg
        end
        if not timerParts.border then
            local border = CreateFrame("Frame", nil, Timer, "BackdropTemplate")
            border:SetAllPoints()
            border:SetFrameLevel(Timer:GetFrameLevel() + 1)
            SkinBase.ApplyChromeBackdrop(border, { radius = 3, background = false })
            Helpers.SetFrameBackdropBorderColor(border, unpack(borderColor))
            timerParts.border = border
        end
        FitLootHistoryTimerFill(HistoryFrame)
        hooksecurefunc(HistoryFrame, "UpdateTimer", FitLootHistoryTimerFill)
    end

    SkinBase.SkinTrimScrollBar(HistoryFrame.ScrollBar)

    local Dropdown = HistoryFrame.EncounterDropdown
    if Dropdown then
        SkinBase.SkinDropdown(Dropdown, { skinArrow = true })
    end

    if HistoryFrame.ClosePanelButton then
        local closeButton = HistoryFrame.ClosePanelButton
        SkinBase.SkinCloseButton(closeButton)
        if closeButton.ClearAllPoints and closeButton.SetPoint then
            closeButton:ClearAllPoints()
            closeButton:SetPoint("TOPRIGHT", HistoryFrame, "TOPRIGHT", -2, -2)
        end
    end

    local ResizeButton = HistoryFrame.ResizeButton
    if ResizeButton then
        if ResizeButton.NineSlice then ResizeButton.NineSlice:SetAlpha(0) end

        local rbBd = SkinBase.GetFrameData(ResizeButton, "backdrop")
        if not rbBd then
            rbBd = CreateFrame("Frame", nil, ResizeButton, "BackdropTemplate")
            rbBd:SetAllPoints()
            SkinBase.ApplyChromeBackdrop(rbBd, { radius = 5, background = true, withInsets = false })
            Helpers.SetFrameBackdropColor(rbBd, bgColor[1], bgColor[2], bgColor[3], 0.8)
            Helpers.SetFrameBackdropBorderColor(rbBd, unpack(borderColor))
            SkinBase.SetFrameData(ResizeButton, "backdrop", rbBd)

            local rbParts = frameParts[ResizeButton]
            if not rbParts then rbParts = {}; frameParts[ResizeButton] = rbParts end
            -- Draw the grip on the chrome child so its background cannot cover it.
            rbParts.text = rbBd:CreateFontString(nil, "OVERLAY")
            CJKFont(rbParts.text, LSM:Fetch("font", GetGeneralFont()), 12, "OUTLINE")
            rbParts.text:SetPoint("CENTER")
            rbParts.text:SetText("• • •")
            rbParts.text:SetTextColor(unpack(textColor))
        end
    end

    if HistoryFrame.ScrollBox then
        SkinBase.HookScrollBoxAcquired(HistoryFrame.ScrollBox, SkinLootHistoryElement)
        if SkinBase.HookScrollBoxRowFonts then
            SkinBase.HookScrollBoxRowFonts(HistoryFrame.ScrollBox, 3)
        end
    end

    hooksecurefunc(HistoryFrame, "Show", function()
        C_Timer.After(0, function()
            Loot:ApplyLootHistoryTheme()
        end)
    end)

    lootHistorySkinned = true
end

function Loot:ApplyLootHistoryTheme()
    if not lootHistorySkinned then return end
    local HistoryFrame = _G.GroupLootHistoryFrame
    if not HistoryFrame then return end

    local themeBd = SkinBase.GetFrameData(HistoryFrame, "backdrop")
    if not themeBd then return end

    local bgColor, borderColor, textColor, accentColor = GetThemeColors()
    local title = HistoryFrame.GetTitleText and HistoryFrame:GetTitleText()
    if title then
        CJKFont(title, LSM:Fetch("font", GetGeneralFont()), 12, "OUTLINE")
        title:SetTextColor(unpack(textColor))
    end

    themeBd:Show()
    if HistoryFrame.NineSlice then HistoryFrame.NineSlice:SetAlpha(0) end
    if HistoryFrame.Bg then HistoryFrame.Bg:SetAlpha(0) end

    Helpers.SetFrameBackdropColor(themeBd, unpack(bgColor))
    Helpers.SetFrameBackdropBorderColor(themeBd, unpack(borderColor))

    if HistoryFrame.Timer then
        if HistoryFrame.Timer.Background then HistoryFrame.Timer.Background:SetAlpha(0) end
        if HistoryFrame.Timer.Border then HistoryFrame.Timer.Border:SetAlpha(0) end
        local timerParts = frameParts[HistoryFrame.Timer]
        if timerParts and timerParts.bg then timerParts.bg:Show() end
        if timerParts and timerParts.border then
            timerParts.border:Show()
            Helpers.SetFrameBackdropBorderColor(timerParts.border, unpack(borderColor))
        end
        if HistoryFrame.Timer.Fill then
            HistoryFrame.Timer.Fill:SetVertexColor(accentColor[1], accentColor[2], accentColor[3], 1)
        end
    end

    local enRbBd = HistoryFrame.ResizeButton and SkinBase.GetFrameData(HistoryFrame.ResizeButton, "backdrop")
    if enRbBd then
        enRbBd:Show()
        if HistoryFrame.ResizeButton.NineSlice then
            HistoryFrame.ResizeButton.NineSlice:SetAlpha(0)
        end
        Helpers.SetFrameBackdropColor(enRbBd, bgColor[1], bgColor[2], bgColor[3], 0.8)
        Helpers.SetFrameBackdropBorderColor(enRbBd, unpack(borderColor))
        local rbParts = frameParts[HistoryFrame.ResizeButton]
        if rbParts and rbParts.text then
            CJKFont(rbParts.text, LSM:Fetch("font", GetGeneralFont()), 12, "OUTLINE")
            rbParts.text:Show()
            rbParts.text:SetTextColor(unpack(textColor))
        end
    end
end

function Loot:ApplyResultsTheme()
    self:ApplyLootHistoryTheme()
end

local pendingDisableBlizzard = false
local pendingEnableBlizzard = false
local pendingRefreshBlizzard = false
local DisableBlizzardLoot, EnableBlizzardLoot

local combatDeferFrame = CreateFrame("Frame")
combatDeferFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
combatDeferFrame:SetScript("OnEvent", function(self, event)
    if event == "PLAYER_REGEN_ENABLED" then
        if pendingLootFrameHeight and lootFrame then
            lootFrame:SetHeight(pendingLootFrameHeight)
            pendingLootFrameHeight = nil
        end
        if pendingDisableBlizzard then
            pendingDisableBlizzard = false
            DisableBlizzardLoot()
        end
        if pendingEnableBlizzard then
            pendingEnableBlizzard = false
            EnableBlizzardLoot()
        end
        if pendingRefreshBlizzard then
            pendingRefreshBlizzard = false
            if Loot.Refresh then
                Loot:Refresh()
            end
        end
    end
end)

local function SetupDebugInstrumentation()
    ns.QUI_PerfRegistry = ns.QUI_PerfRegistry or {}
    ns.QUI_PerfRegistry[#ns.QUI_PerfRegistry + 1] = { name = "Loot_CombatDefer", frame = combatDeferFrame }
end
if ns.DebugRegister then
    ns.DebugRegister(SetupDebugInstrumentation)
else
    SetupDebugInstrumentation()
end

DisableBlizzardLoot = function()
    if InCombatLockdown() then
        pendingDisableBlizzard = true
        return
    end

    local db = GetDB()

    if db.loot and db.loot.enabled then
        if not InCombatLockdown() then
            LootFrame:UnregisterAllEvents()
            LootFrame:Hide()
        end
    end

    if db.lootRoll and db.lootRoll.enabled then
        if GroupLootContainer then
            if not InCombatLockdown() then
                GroupLootContainer:UnregisterAllEvents()
                GroupLootContainer:Hide()
            end
            if not hookedContainers[GroupLootContainer] then
                Helpers.DeferredHideOnShow(GroupLootContainer, { combatCheck = false })
                hookedContainers[GroupLootContainer] = true
            end
        end

        local numRollFrames = 4
        for i = 1, numRollFrames do
            local frame = _G["GroupLootFrame"..i]
            if frame then
                if not InCombatLockdown() then
                    frame:UnregisterAllEvents()
                    frame:Hide()
                end
                if not hookedLootFrames[frame] then
                    Helpers.DeferredHideOnShow(frame, { combatCheck = false })
                    hookedLootFrames[frame] = true
                end
            end
        end
    end
end

EnableBlizzardLoot = function()
    if InCombatLockdown() then
        pendingEnableBlizzard = true
        return
    end

    if not InCombatLockdown() then
        LootFrame:RegisterEvent("LOOT_OPENED")
        LootFrame:RegisterEvent("LOOT_SLOT_CLEARED")
        LootFrame:RegisterEvent("LOOT_SLOT_CHANGED")
        LootFrame:RegisterEvent("LOOT_CLOSED")
    end

    if GroupLootContainer then
        GroupLootContainer:SetAlpha(1)
    end
end

function Loot:Initialize()
    local db = GetDB()

    if not lootFrame then
        lootFrame = CreateLootWindow()
    end

    if not rollAnchor then
        rollAnchor = CreateRollAnchor()
    end

    DisableBlizzardLoot()

    if db.lootResults and db.lootResults.enabled ~= false then
        local function TrySkinLootHistory()
            if GroupLootHistoryFrame and not lootHistorySkinned then
                SkinGroupLootHistoryFrame()
                Loot:ApplyLootHistoryTheme()
                return true
            end
            return false
        end

        if not TrySkinLootHistory() then
            local checkFrame = CreateFrame("Frame")
            checkFrame.elapsed = 0
            checkFrame:SetScript("OnUpdate", function(self, elapsed)
                self.elapsed = self.elapsed + elapsed
                if self.elapsed > 1 then
                    self.elapsed = 0
                    if TrySkinLootHistory() then
                        self:SetScript("OnUpdate", nil)
                    end
                end
            end)
        end
    end

    local eventFrame = CreateFrame("Frame")
    eventFrame:RegisterEvent("LOOT_OPENED")
    eventFrame:RegisterEvent("LOOT_SLOT_CLEARED")
    eventFrame:RegisterEvent("LOOT_SLOT_CHANGED")
    eventFrame:RegisterEvent("LOOT_CLOSED")
    eventFrame:RegisterEvent("START_LOOT_ROLL")
    eventFrame:RegisterEvent("CANCEL_LOOT_ROLL")
    eventFrame:RegisterEvent("CANCEL_ALL_LOOT_ROLLS")
    eventFrame:RegisterEvent("PLAYER_ENTERING_WORLD")

    eventFrame:SetScript("OnEvent", function(self, event, ...)
        local db = GetDB()

        if event == "LOOT_OPENED" then
            if db.loot and db.loot.enabled then
                OnLootOpened(...)
            end
        elseif event == "LOOT_SLOT_CLEARED" then
            if db.loot and db.loot.enabled then
                OnLootSlotCleared(...)
            end
        elseif event == "LOOT_SLOT_CHANGED" then
            if db.loot and db.loot.enabled then
                OnLootOpened(nil, nil, true)
            end
        elseif event == "LOOT_CLOSED" then
            if db.loot and db.loot.enabled then
                OnLootClosed()
            else
                lootSessionOpen = false
            end
        elseif event == "START_LOOT_ROLL" then
            if db.lootRoll and db.lootRoll.enabled then
                StartRoll(...)
            end
        elseif event == "CANCEL_LOOT_ROLL" then
            if db.lootRoll and db.lootRoll.enabled then
                CancelRoll(...)
            end
        elseif event == "CANCEL_ALL_LOOT_ROLLS" then
            CancelAllRolls()
        elseif event == "PLAYER_ENTERING_WORLD" then
            RestoreActiveRolls()
        end
    end)

    self.eventFrame = eventFrame
    RestoreActiveRolls()
end

local LOOT_ANCHOR_KEYS = { "lootFrame", "lootRollAnchor" }

function Loot:Refresh()
    local db = GetDB()

    if ns.QUI_Anchoring and ns.QUI_Anchoring.ApplyFrameAnchorSubtree then
        ns.QUI_Anchoring:ApplyFrameAnchorSubtree(LOOT_ANCHOR_KEYS)
    elseif _G.QUI_ApplyAllFrameAnchors then
        _G.QUI_ApplyAllFrameAnchors()
    end

    RepositionAllRolls()

    if not InCombatLockdown() then
        if db.loot and db.loot.enabled then
            LootFrame:UnregisterAllEvents()
            LootFrame:Hide()
        else
            EnableBlizzardLoot()
        end

    else
        pendingRefreshBlizzard = true
    end
end

function Loot:ApplyLootTheme()
    if not lootFrame then return end
    local bgColor, borderColor, textColor, accentColor = GetThemeColors()
    local fontPath = LSM:Fetch("font", GetGeneralFont())

    Helpers.SetFrameBackdropColor(lootFrame, unpack(bgColor))
    Helpers.SetFrameBackdropBorderColor(lootFrame, unpack(borderColor))
    CJKFont(lootFrame.header, fontPath, 12, "OUTLINE")
    lootFrame.header:SetTextColor(unpack(textColor))

    for i = 1, #lootFrame.slots do
        local slot = lootFrame.slots[i]
        if slot then
            CJKFont(slot.name, fontPath, 11, "OUTLINE")
            CJKFont(slot.count, fontPath, 10, "OUTLINE")
            CJKFont(slot.transmogMarker, fontPath, 12, "OUTLINE")
            slot:GetHighlightTexture():SetVertexColor(accentColor[1], accentColor[2], accentColor[3], 0.2)
        end
    end
end

function Loot:ApplyRollTheme()
    local bgColor, borderColor, textColor, accentColor = GetThemeColors()
    local fontPath = LSM:Fetch("font", GetGeneralFont())

    for _, pool in ipairs({ rollFramePool, rollPreviewFramePool }) do
        for i = 1, MAX_ROLL_FRAMES do
            local frame = pool[i]
            if frame then
                Helpers.SetFrameBackdropColor(frame, bgColor[1], bgColor[2], bgColor[3], 0.95)
                Helpers.SetFrameBackdropBorderColor(frame, borderColor[1], borderColor[2], borderColor[3], 0.3)
                frame.timer:SetStatusBarColor(accentColor[1], accentColor[2], accentColor[3], 1)
                CJKFont(frame.name, fontPath, 12, "OUTLINE")
            end
        end
    end
end

function Loot:RefreshColors()
    self:ApplyLootTheme()
    self:ApplyRollTheme()
    self:ApplyLootHistoryTheme()
end

_G.QUI_RefreshLootColors = function()
    if QUICore and QUICore.Loot then
        QUICore.Loot:RefreshColors()
    end
end

if ns.Registry then
    ns.Registry:Register("skinLoot", {
        refresh = _G.QUI_RefreshLootColors,
        priority = 80,
        group = "skinning",
        importCategories = { "skinning", "theme" },
    })
end

function Loot:ShowLootPreview()
    if GetNumLootItems() > 0 then return false end
    if not lootFrame then
        lootFrame = CreateLootWindow()
    end

    self:ApplyLootTheme()

    lootFrame:ClearAllPoints()
    lootFrame:SetPoint("CENTER", UIParent, "CENTER", 0, 100)
    if ns.QUI_Anchoring and ns.QUI_Anchoring.ApplyFrameAnchorSubtree then
        ns.QUI_Anchoring:ApplyFrameAnchorSubtree("lootFrame")
    elseif _G.QUI_ApplyAllFrameAnchors then
        _G.QUI_ApplyAllFrameAnchors()
    end

    lootFrame:SetScript("OnDragStart", function(self)
        self:StartMoving()
    end)
    lootFrame._previewMode = true

    local testItems = {
        { texture = "Interface\\Icons\\INV_Misc_Gem_Diamond_02", name = "Test Epic Item", quality = 4 },
        { texture = "Interface\\Icons\\INV_Misc_Coin_02", name = "Gold Coin", quality = 1, count = 47 },
        { texture = "Interface\\Icons\\INV_Misc_Herb_Icethorn", name = "Test Herb", quality = 2, count = 5 },
    }

    for i, item in ipairs(testItems) do
        local slot = lootFrame.slots[i]
        slot.slotIndex = nil
        slot.icon:SetTexture(item.texture)
        Helpers.ApplyIconStyle(slot, slot.icon)
        slot.name:SetText(item.name)
        local r, g, b = C_Item.GetItemQualityColor(item.quality)
        Helpers.SetFrameBackdropBorderColor(slot.iconBorder, r, g, b, 1)
        slot.name:SetTextColor(r, g, b)
        if item.count and item.count > 1 then
            slot.count:SetText(item.count)
            slot.count:Show()
        else
            slot.count:Hide()
        end
        slot.questIcon:Hide()
        slot.transmogMarker:Hide()
        slot:Show()
    end

    for i = #testItems + 1, #lootFrame.slots do
        lootFrame.slots[i]:Hide()
    end

    local height = 40 + (#testItems * (SLOT_HEIGHT + SLOT_SPACING))
    lootFrame.scrollChild:SetHeight(#testItems * (SLOT_HEIGHT + SLOT_SPACING))
    lootFrame.scrollFrame:SetVerticalScroll(0)
    ApplyLootFrameHeight(height)
    lootFrame:Show()
    return true
end

function Loot:HideLootPreview()
    if lootFrame and lootFrame._previewMode then
        HideEditModeBorder(lootFrame)
        if lootFrame.editLabel then lootFrame.editLabel:Hide() end
        lootFrame:Hide()
        lootFrame:SetScript("OnDragStart", function(self)
            if IsShiftKeyDown() then
                self:StartMoving()
            end
        end)
        lootFrame._previewMode = false
    end
end

local PREVIEW_ROLL_ITEMS = {
    { texture = "Interface\\Icons\\INV_Sword_39", name = "Blade of Eternal Night", quality = 4, timer = 0.85 },
    { texture = "Interface\\Icons\\INV_Helmet_25", name = "Crown of the Fallen King", quality = 4, timer = 0.7 },
    { texture = "Interface\\Icons\\INV_Chest_Chain_15", name = "Burnished Chestguard", quality = 3, timer = 0.55 },
    { texture = "Interface\\Icons\\INV_Boots_Plate_08", name = "Boots of Striding", quality = 3, timer = 0.4 },
    { texture = "Interface\\Icons\\INV_Gauntlets_29", name = "Gauntlets of the Ancients", quality = 4, timer = 0.3 },
    { texture = "Interface\\Icons\\INV_Belt_13", name = "Girdle of Fortitude", quality = 2, timer = 0.25 },
    { texture = "Interface\\Icons\\INV_Misc_Cape_18", name = "Cloak of Shadows", quality = 3, timer = 0.15 },
    { texture = "Interface\\Icons\\INV_Jewelry_Ring_36", name = "Band of Eternal Champions", quality = 4, timer = 0.1 },
}

function Loot:ShowRollPreview()
    -- Never hide or cover live roll choices to display a settings preview.
    if next(activeRolls) then return false end
    self:HideRollPreview()
    if not rollAnchor then
        rollAnchor = CreateRollAnchor()
    end

    local db = GetDB()
    local growDirection = (db.lootRoll and db.lootRoll.growDirection) or "DOWN"
    local spacing = (db.lootRoll and db.lootRoll.spacing) or 4
    local maxFrames = (db.lootRoll and db.lootRoll.maxFrames) or 4

    if ns.QUI_Anchoring and ns.QUI_Anchoring.ApplyFrameAnchorSubtree then
        ns.QUI_Anchoring:ApplyFrameAnchorSubtree("lootRollAnchor")
    elseif _G.QUI_ApplyAllFrameAnchors then
        _G.QUI_ApplyAllFrameAnchors()
    end

    local bgColor, borderColor, textColor, accentColor = GetThemeColors()

    self._previewMaxFrames = maxFrames

    for i = 1, maxFrames do
        local item = PREVIEW_ROLL_ITEMS[i] or PREVIEW_ROLL_ITEMS[1]
        if not rollPreviewFramePool[i] then
            rollPreviewFramePool[i] = CreateRollFrame(i, true)
        end
        local frame = rollPreviewFramePool[i]

        Helpers.SetFrameBackdropColor(frame, bgColor[1], bgColor[2], bgColor[3], 0.95)
        Helpers.SetFrameBackdropBorderColor(frame, borderColor[1], borderColor[2], borderColor[3], 0.3)

        frame.rollID = nil
        -- Reset pooled previews to the standard Need/Greed/Disenchant/Pass set.
        for _, button in ipairs({ frame.needBtn, frame.greedBtn, frame.disenchantBtn, frame.passBtn, frame.transmogBtn }) do
            button:Enable()
            button:SetAlpha(1)
            button.icon:SetDesaturated(false)
            button:Show()
        end
        frame.transmogBtn:Hide()
        frame.needBtn:ClearAllPoints()
        frame.needBtn:SetPoint("RIGHT", frame.greedBtn, "LEFT", -4, 0)
        frame.icon:SetTexture(item.texture)
        Helpers.ApplyIconStyle(frame, frame.icon)
        frame.name:SetText(item.name)
        local r, g, b = C_Item.GetItemQualityColor(item.quality)
        Helpers.SetFrameBackdropBorderColor(frame.iconBorder, r, g, b, 1)
        frame.name:SetTextColor(r, g, b)

        local tint = QUALITY_BG_TINTS[item.quality] or QUALITY_BG_TINTS[1]
        frame.qualityTint:SetColorTexture(tint[1], tint[2], tint[3], tint[4])

        frame.timer:SetValue(item.timer)
        frame.timer:SetStatusBarColor(accentColor[1], accentColor[2], accentColor[3], 1)
        rollTimerFrames[frame] = nil

        if i == 1 then
            frame:SetMovable(true)
            frame:EnableMouse(true)
            frame:RegisterForDrag("LeftButton")
            frame:SetScript("OnDragStart", function(self)
                self:StartMoving()
            end)
            frame:SetScript("OnDragStop", function(self)
                self:StopMovingOrSizing()
                local point, _, relPoint, x, y = QUICore:SnapFramePosition(self)
                if not point then return end
                if rollAnchor then
                    rollAnchor:ClearAllPoints()
                    rollAnchor:SetPoint(point, UIParent, relPoint, x, y + ROLL_FRAME_HEIGHT)
                end
                if ns.UIKit and ns.UIKit.RefreshRoundedSurfaces then
                    ns.UIKit.RefreshRoundedSurfaces(self)
                end
                local previewCount = Loot._previewMaxFrames or 4
                for j = 2, previewCount do
                    if rollPreviewFramePool[j] then
                        rollPreviewFramePool[j]:ClearAllPoints()
                        if growDirection == "UP" then
                            rollPreviewFramePool[j]:SetPoint("BOTTOM", rollAnchor, "TOP", 0, ((j-1) * (ROLL_FRAME_HEIGHT + spacing)))
                        else
                            rollPreviewFramePool[j]:SetPoint("TOP", rollAnchor, "BOTTOM", 0, -((j-1) * (ROLL_FRAME_HEIGHT + spacing)))
                        end
                        if ns.UIKit and ns.UIKit.RefreshRoundedSurfaces then
                            ns.UIKit.RefreshRoundedSurfaces(rollPreviewFramePool[j])
                        end
                    end
                end
            end)
        end

        frame:ClearAllPoints()
        if growDirection == "UP" then
            frame:SetPoint("BOTTOM", rollAnchor, "TOP", 0, ((i-1) * (ROLL_FRAME_HEIGHT + spacing)))
        else
            frame:SetPoint("TOP", rollAnchor, "BOTTOM", 0, -((i-1) * (ROLL_FRAME_HEIGHT + spacing)))
        end
        frame:Show()
    end

    rollPreviewActive = true
    return true
end

function Loot:HideRollPreview()
    for i = 1, MAX_ROLL_FRAMES do
        if rollPreviewFramePool[i] then
            rollPreviewFramePool[i]:Hide()
            if i == 1 then
                rollPreviewFramePool[i]:SetMovable(false)
                rollPreviewFramePool[i]:RegisterForDrag()
                rollPreviewFramePool[i]:SetScript("OnDragStart", nil)
                rollPreviewFramePool[i]:SetScript("OnDragStop", nil)
            end
        end
    end
    self._previewMaxFrames = nil
    rollPreviewActive = false
end

function Loot:IsRollPreviewActive()
    return rollPreviewActive
end

local editModeActive = false

local EDIT_BORDER_COLOR = { 0.2, 0.8, 0.8, 1 }

local function ShowEditModeBorder(frame)
    if not frame.editBorderOverlay then
        local overlay = CreateFrame("Frame", nil, frame, "BackdropTemplate")
        overlay:SetAllPoints(frame)
        overlay:EnableMouse(false)
        SkinBase.ApplyChromeBackdrop(overlay, { radius = 8, background = false })
        Helpers.SetFrameBackdropBorderColor(overlay,
            EDIT_BORDER_COLOR[1], EDIT_BORDER_COLOR[2], EDIT_BORDER_COLOR[3], EDIT_BORDER_COLOR[4])
        frame.editBorderOverlay = overlay
    end
    frame.editBorderOverlay:Show()
    frame.editBorder = true
end

HideEditModeBorder = function(frame)
    if frame.editBorderOverlay then frame.editBorderOverlay:Hide() end
    frame.editBorder = false
end

function Loot:EnableEditMode()
    if editModeActive then return end
    editModeActive = true

    self:ShowLootPreview()
    if lootFrame and lootFrame._previewMode then
        ShowEditModeBorder(lootFrame)

        if not lootFrame.editLabel then
            local label = lootFrame:CreateFontString(nil, "OVERLAY")
            CJKFont(label, LSM:Fetch("font", GetGeneralFont()), 10, "OUTLINE")
            label:SetPoint("BOTTOM", lootFrame, "TOP", 0, 4)
            label:SetText(ns.L["QUI Loot Window"])
            label:SetTextColor(0.2, 0.8, 0.8)
            lootFrame.editLabel = label
        end
        lootFrame.editLabel:Show()
    end

    self:ShowRollPreview()
    local rollFrame = rollPreviewActive and rollPreviewFramePool[1]
    if rollFrame then
        ShowEditModeBorder(rollFrame)

        if not rollFrame.editLabel then
            local label = rollFrame:CreateFontString(nil, "OVERLAY")
            CJKFont(label, LSM:Fetch("font", GetGeneralFont()), 10, "OUTLINE")
            label:SetPoint("BOTTOM", rollFrame, "TOP", 0, 4)
            label:SetText(ns.L["QUI Roll Frame"])
            label:SetTextColor(0.2, 0.8, 0.8)
            rollFrame.editLabel = label
        end
        rollFrame.editLabel:Show()
    end
end

function Loot:DisableEditMode()
    if not editModeActive then return end
    editModeActive = false

    if lootFrame and lootFrame._previewMode then
        HideEditModeBorder(lootFrame)
        if lootFrame.editLabel then lootFrame.editLabel:Hide() end
    end

    local rollFrame = rollPreviewFramePool[1]
    if rollFrame then
        HideEditModeBorder(rollFrame)
        if rollFrame.editLabel then rollFrame.editLabel:Hide() end
    end

    self:HideLootPreview()
    self:HideRollPreview()
end

function Loot:IsEditModeActive()
    return editModeActive
end

function Loot:HookBlizzardEditMode()
    if self._editModeHooked then return end
    self._editModeHooked = true

    local core = ns.Addon
    if core and core.RegisterEditModeExit then
        core:RegisterEditModeExit(function()
            if InCombatLockdown() then
                local f = CreateFrame("Frame")
                f:RegisterEvent("PLAYER_REGEN_ENABLED")
                f:SetScript("OnEvent", function(ef)
                    ef:UnregisterAllEvents()
                    self:DisableEditMode()
                end)
                return
            end
            self:DisableEditMode()
        end)
    end
end

if ns.WhenLoggedIn then
    ns.WhenLoggedIn(function()
        if ns.IsSkinningEnabled and not ns.IsSkinningEnabled() then return end
        local db = GetDB()
        if db.loot or db.lootRoll then
            Loot:Initialize()
            Loot:HookBlizzardEditMode()
        end
    end)
end
