local _, ns = ...
local Helpers = ns.Helpers
local SkinBase = ns.SkinBase
local Shared = ns.CDMShared

ns.CDMComposer = ns.CDMComposer or {}

local type = type
local pairs = pairs
local ipairs = ipairs
local tostring = tostring
local tonumber = tonumber
local math_floor = math.floor
local math_abs = math.abs
local math_max = math.max
local math_huge = math.huge
local table_insert = table.insert
local table_remove = table.remove
local string_find = string.find
local CreateFrame = CreateFrame
local InCombatLockdown = InCombatLockdown
local C_Timer = C_Timer
local Sources = ns.CDMSources

local RefreshAll_Composer

local ACCENT_R, ACCENT_G, ACCENT_B = 0.376, 0.647, 0.980

local function RefreshAccentColor()
    local GUI = QUI and QUI.GUI
    if GUI and GUI.Colors and GUI.Colors.accent then
        local a = GUI.Colors.accent
        ACCENT_R, ACCENT_G, ACCENT_B = a[1], a[2], a[3]
    end
end

local function GetChromeBgPanel()
    local r, g, b = 0.08, 0.08, 0.1
    if SkinBase and SkinBase.GetDepthColor then r, g, b = SkinBase.GetDepthColor("PANEL") end
    return r, g, b
end
local function GetChromeBgSubpanel()
    local r, g, b = 0.04, 0.04, 0.06
    if SkinBase and SkinBase.GetDepthColor then r, g, b = SkinBase.GetDepthColor("SUBPANEL") end
    return r, g, b
end
local function GetChromeBorder()
    local r, g, b = 0.2, 0.2, 0.2
    local colors = QUI and QUI.GUI and QUI.GUI.Colors
    if colors and colors.border then return colors.border[1], colors.border[2], colors.border[3] end
    if Helpers and Helpers.GetSkinBorderColor then r, g, b = Helpers.GetSkinBorderColor() end
    return r, g, b
end
local function GetChromeBgMain()
    local r, g, b = 0.08, 0.08, 0.1
    if Helpers and Helpers.GetSkinBgColor then r, g, b = Helpers.GetSkinBgColor() end
    return r, g, b
end
local function GetChromeFont()
    local gui = QUI and QUI.GUI
    if gui and gui.GetFontPath then return gui:GetFontPath() end
    if Helpers and Helpers.GetGeneralFont then return Helpers.GetGeneralFont() end
    return STANDARD_TEXT_FONT
end
local function GetChromeFontOutline()
    if Helpers and Helpers.GetGeneralFontOutline then return Helpers.GetGeneralFontOutline() end
    return ""
end
local function CJKFont(obj, path, size, flags)
    if Helpers and Helpers.ApplyFontWithFallback then
        Helpers.ApplyFontWithFallback(obj, path, size, flags)
    else
        obj:SetFont(path, size, flags)
    end
end

local FRAME_WIDTH = 640
local FRAME_HEIGHT = 700
local NAV_WIDTH = 120
local GRID_CELL_SIZE = 36
local GRID_ICON_SIZE = 28
local GRID_GAP = 2
local GRID_CELL_STRIDE = GRID_CELL_SIZE + GRID_GAP
local SECTION_HEADER_HEIGHT = 20
local FORM_ROW = 36
local TAB_HEIGHT = 26
local BLIZZARD_CDM_ENTRY_SOURCE = "blizzardCDM"

local CONTAINER_LABELS = {
    essential   = ns.L["Essential Cooldowns"],
    utility     = ns.L["Utility Cooldowns"],
    buff        = ns.L["Buff Icons"],
    trackedBar  = ns.L["Buff Bars"],
}

local CONTAINER_ORDER = Shared and Shared.BUILTIN_CONTAINER_KEYS
    or { "essential", "utility", "buff", "trackedBar" }

local CONTAINER_TYPES = Shared and Shared.BUILTIN_CONTAINER_TYPES
    or {
        essential   = "cooldown",
        utility     = "cooldown",
        buff        = "aura",
        trackedBar  = "auraBar",
    }

local function ResolveContainerType(containerKey)
    if Shared and Shared.GetContainerType then
        local containerType = Shared.GetContainerType(containerKey)
        if containerType then
            return containerType
        end
    end
    if CONTAINER_TYPES[containerKey] then
        return CONTAINER_TYPES[containerKey]
    end
    return "cooldown"
end

local function GetContainerImpliedKind(containerKey)
    local ctype = ResolveContainerType(containerKey)
    if Shared and Shared.GetEntryKindForContainerType then
        return Shared.GetEntryKindForContainerType(ctype)
    end
    if ctype == "cooldown" then return "cooldown" end
    if ctype == "aura" or ctype == "auraBar" then return "aura" end
    return nil
end

local GetContainerDB

function ns.CDMComposer.SeedFromBlizzard(containerKind)
    local catalog = ns.CDMCatalog
    if catalog and catalog.SeedFromBlizzard then
        return catalog.SeedFromBlizzard(containerKind)
    end
    return {}, false
end

function ns.CDMComposer.AssignCooldownRowsByCapacity(entries, containerKey)
    local catalog = ns.CDMCatalog
    if catalog and catalog.AssignCooldownRowsByCapacity then
        return catalog.AssignCooldownRowsByCapacity(entries, containerKey)
    end
    return entries
end

function ns.CDMComposer.RebuildBlizzardCatalogMaps(spellToCDID, inCooldowns, inAuras, abilityToAura, auraIDsForSpell)
    local catalog = ns.CDMCatalog
    if catalog and catalog.RebuildBlizzardCatalogMaps then
        return catalog.RebuildBlizzardCatalogMaps(
            spellToCDID, inCooldowns, inAuras, abilityToAura, auraIDsForSpell)
    end
    return false
end

function ns.CDMComposer.RebuildCooldownLearnedPreferredIDs(outSet)
    local catalog = ns.CDMCatalog
    if catalog and catalog.RebuildCooldownLearnedPreferredIDs then
        return catalog.RebuildCooldownLearnedPreferredIDs(outSet)
    end
    return false
end

function ns.CDMComposer.RebuildAuraLearnedFamilyIDs(outSet)
    local catalog = ns.CDMCatalog
    if catalog and catalog.RebuildAuraLearnedFamilyIDs then
        return catalog.RebuildAuraLearnedFamilyIDs(outSet)
    end
    return false
end

function ns.CDMComposer.RebuildClassApplicableSpellIDs(outSet)
    local catalog = ns.CDMCatalog
    if catalog and catalog.RebuildClassApplicableSpellIDs then
        return catalog.RebuildClassApplicableSpellIDs(outSet)
    end
    return false
end

function ns.CDMComposer.GetAvailableSpellsForContainer(containerKey, containerType, ownedSet, correctionMap)
    local catalog = ns.CDMCatalog
    if catalog and catalog.GetAvailableSpellsForContainer then
        return catalog.GetAvailableSpellsForContainer(
            containerKey, containerType, ownedSet, correctionMap)
    end
    return {}
end

function ns.CDMComposer.CollectKnownCDMSpellIDs(out)
    local catalog = ns.CDMCatalog
    if catalog and catalog.CollectKnownCDMSpellIDs then
        return catalog.CollectKnownCDMSpellIDs(out)
    end
    return out or {}
end

local composerFrame = nil
local activeContainer = nil
local entryCells = {}
local addCells = {}
local sectionHeaders = {}
local expandedOverride = nil
local searchBox = nil
local addSearchBox = nil
local activeAddTab = nil
local containerTabs = {}
local BuildContainerTabs

local function GetNcdmDB()
    if Shared and Shared.GetNcdmDB then
        local ncdm = Shared.GetNcdmDB()
        if ncdm then return ncdm end
    end

    local core = Helpers.GetCore()
    return core and core.db and core.db.profile and core.db.profile.ncdm
end

GetContainerDB = function(containerKey)
    if Shared and Shared.GetContainerDB then
        local containerDB = Shared.GetContainerDB(containerKey)
        if containerDB then return containerDB end
    end

    local ncdm = GetNcdmDB()
    if not ncdm then return nil end
    if Shared and ((Shared.IsBuiltinContainerKey and Shared.IsBuiltinContainerKey(containerKey))
        or (Shared.GetBuiltinContainerEntryKind and Shared.GetBuiltinContainerEntryKind(containerKey))) then
        return ncdm[containerKey]
    end
    return ncdm.containers and ncdm.containers[containerKey] or nil
end

local function GetCDMSpellData()
    return ns.CDMSpellData
end

local function CountDormantSpells(db)
    local count = 0
    local dormant = db and db.dormantSpells
    if type(dormant) ~= "table" then
        return 0
    end
    for _ in pairs(dormant) do
        count = count + 1
    end
    return count
end

local function RefreshActiveContainerDormancy()
    if not activeContainer or InCombatLockdown() then return end

    local db = GetContainerDB(activeContainer)
    if not db then
        return
    end
    local activeEntries = db.containerType == "customBar" and db.entries or db.ownedSpells
    if type(activeEntries) ~= "table" then return end

    local spellData = GetCDMSpellData()
    if not spellData or type(spellData.CheckDormantSpells) ~= "function" then
        return
    end

    local ownedBefore = #activeEntries
    local dormantBefore = CountDormantSpells(db)

    spellData:CheckDormantSpells(activeContainer)

    activeEntries = db.containerType == "customBar" and db.entries or db.ownedSpells
    local ownedAfter = type(activeEntries) == "table" and #activeEntries or 0
    local dormantAfter = CountDormantSpells(db)
    if (ownedBefore ~= ownedAfter or dormantBefore ~= dormantAfter)
        and ns.CDMContainers and ns.CDMContainers.SaveActiveSpecProfile then
        ns.CDMContainers.SaveActiveSpecProfile()
    end
end

local function RefreshCDM()
    if ns.CDMAlerts and ns.CDMAlerts.RequestNativeSoundRefresh then
        ns.CDMAlerts.RequestNativeSoundRefresh()
    end
    if activeContainer and _G.QUI_ForceLayoutContainer then
        _G.QUI_ForceLayoutContainer(activeContainer)
    end
    if _G.QUI_RefreshCDMBuffLayout then _G.QUI_RefreshCDMBuffLayout() end
end

local function NotifyComposerEntriesChanged(rebuildCatalog)
    if rebuildCatalog and ns.CDMResolvers and ns.CDMResolvers._RebuildCatalog then
        ns.CDMResolvers._RebuildCatalog()
    end
    if _G.QUI_OnSpellDataChanged then
        _G.QUI_OnSpellDataChanged()
    else
        RefreshCDM()
    end
    if ns.CDMContainers and ns.CDMContainers.SaveActiveSpecProfile then
        ns.CDMContainers.SaveActiveSpecProfile()
    end
end

local function ResolveEntryType(entry)
    if not entry then return nil end
    if entry.type then return entry.type end
    if type(entry.id) ~= "number" then return nil end
    local itemID = Sources and Sources.QueryItemInfoInstant and Sources.QueryItemInfoInstant(entry.id)
    if itemID then
        entry.type = "item"
        return "item"
    end
    local info = Sources and Sources.QuerySpellInfo and Sources.QuerySpellInfo(entry.id)
    if info and info.name then
        entry.type = "spell"
        return "spell"
    end
    return nil
end

local function FindCooldownRowWithRoom(activeRowNums, rowCounts, rowMax, preferredRow)
    if type(activeRowNums) ~= "table" then return nil end

    local startIndex = 1
    if preferredRow and rowMax and rowMax[preferredRow] then
        for i, rowNum in ipairs(activeRowNums) do
            if rowNum == preferredRow then
                local maxCount = rowMax[rowNum] or 0
                local count = rowCounts and rowCounts[rowNum] or 0
                if maxCount > 0 and count < maxCount then
                    return rowNum
                end
                startIndex = i + 1
                break
            end
        end
    end

    for i = startIndex, #activeRowNums do
        local rowNum = activeRowNums[i]
        local maxCount = rowMax and rowMax[rowNum] or 0
        local count = rowCounts and rowCounts[rowNum] or 0
        if maxCount > 0 and count < maxCount then
            return rowNum
        end
    end
    return nil
end

local function GetEntryIcon(entry)
    if not entry then return "Interface\\Icons\\INV_Misc_QuestionMark" end
    local etype = entry.type or ResolveEntryType(entry)
    if etype == "spell" then
        local info = Sources and Sources.QuerySpellInfo and Sources.QuerySpellInfo(entry.id)
        if info and info.iconID then return info.iconID end
    elseif etype == "item" then
        local icon = Sources and Sources.QueryItemIconByID and Sources.QueryItemIconByID(entry.id)
        if icon then return icon end
    elseif etype == "slot" then
        local itemID = Sources and Sources.QueryInventoryItemID
            and Sources.QueryInventoryItemID("player", entry.id)
        if itemID and Sources and Sources.QueryItemIconByID then
            local icon = Sources.QueryItemIconByID(itemID)
            if icon then return icon end
        end
        local icon = Sources and Sources.QueryEquipSlotTexture and Sources.QueryEquipSlotTexture(entry.id)
        if icon then return icon end
    elseif etype == "macro" then
        if entry.macroName then
            local macroIndex = GetMacroIndexByName(entry.macroName)
            if macroIndex and macroIndex > 0 then
                local _, texID = GetMacroInfo(macroIndex)
                if texID then return texID end
            end
        end
    elseif etype == "consumable" then
        local Catalog = ns.CDMCatalog
        local meta = Catalog and Catalog.GetConsumableCategoryMeta
            and Catalog.GetConsumableCategoryMeta(entry.id)
        if meta and meta.icon then return meta.icon end
    end
    return "Interface\\Icons\\INV_Misc_QuestionMark"
end

local function GetEntryName(entry)
    if not entry then return ns.L["Unknown"] end
    local etype = entry.type or ResolveEntryType(entry)
    if etype == "spell" then
        local displayID = entry.id
        local oid = Sources and Sources.QueryOverrideSpell and Sources.QueryOverrideSpell(entry.id)
        if oid and oid ~= entry.id then displayID = oid end
        local info = Sources and Sources.QuerySpellInfo and Sources.QuerySpellInfo(displayID)
        if info and info.name then return info.name end
        if displayID ~= entry.id then
            info = Sources and Sources.QuerySpellInfo and Sources.QuerySpellInfo(entry.id)
            if info and info.name then return info.name end
        end
        return string.format(ns.L["Spell #%s"], tostring(entry.id or "?"))
    elseif etype == "item" then
        local name = Sources and Sources.QueryItemNameByID and Sources.QueryItemNameByID(entry.id)
        if name then return name end
        return string.format(ns.L["Item #%s"], tostring(entry.id or "?"))
    elseif etype == "slot" then
        local itemID = Sources and Sources.QueryInventoryItemID
            and Sources.QueryInventoryItemID("player", entry.id)
        if itemID and Sources and Sources.QueryItemNameByID then
            local name = Sources.QueryItemNameByID(itemID)
            if name then return name end
        end
        return string.format(ns.L["Trinket Slot %s"], tostring(entry.id or "?"))
    elseif etype == "macro" then
        return entry.macroName or ns.L["Macro"]
    elseif etype == "consumable" then
        local Catalog = ns.CDMCatalog
        local meta = Catalog and Catalog.GetConsumableCategoryMeta
            and Catalog.GetConsumableCategoryMeta(entry.id)
        local L = ns.L
        return (meta and ((L and L[meta.name]) or meta.name))
            or ("Category " .. tostring(entry.id or "?"))
    end
    return ns.L["Unknown"]
end

local function IsEntryDormantOnCurrentPlayer(entry, containerKey)
    if type(entry) ~= "table" then return false end
    if entry.type ~= "spell" then return false end
    if type(entry.id) ~= "number" then return false end
    local spellData = ns.CDMSpellData
    if spellData and type(spellData.IsEntryDormantForContainer) == "function" then
        return spellData:IsEntryDormantForContainer(containerKey or activeContainer, entry) == true
    end
    if not spellData or type(spellData.IsSpellKnown) ~= "function" then return false end
    if entry.kind == "aura" then return false end
    if (containerKey or activeContainer) == "buff" or (containerKey or activeContainer) == "trackedBar" then
        return false
    end
    return spellData:IsSpellKnown(entry.id) ~= true
end

local function IsEntryApplicableOnCurrentPlayer(entry, containerKey)
    if type(entry) ~= "table" then return true end
    if entry.type ~= "spell" then return true end
    if type(entry.id) ~= "number" then return true end
    local spellData = ns.CDMSpellData
    if spellData and type(spellData.IsEntryApplicableForContainer) == "function" then
        return spellData:IsEntryApplicableForContainer(
            containerKey or activeContainer, entry) == true
    end
    return true
end

local function IsEntryUsableOnCurrentPlayer(entry, containerKey)
    if type(entry) ~= "table" then return true end
    if entry.type ~= "spell" then return true end
    if type(entry.id) ~= "number" then return true end
    return IsEntryApplicableOnCurrentPlayer(entry, containerKey)
        and not IsEntryDormantOnCurrentPlayer(entry, containerKey)
end

local function MeetsTalentConditions(entry, key)
    return type(entry) ~= "table" or entry.talentConditions == nil
        or (ns.CDMTalentConditions and ns.CDMTalentConditions.MatchesEntry(key or activeContainer, entry)) == true
end

local function EntryCountsForCooldownRowCapacity(entry)
    return IsEntryUsableOnCurrentPlayer(entry) and MeetsTalentConditions(entry)
end

local function CountCooldownRowUsage(db)
    local activeRowNums, rowCounts, rowMax = {}, {}, {}
    for r = 1, 3 do
        local rd = db["row" .. r]
        if rd and rd.iconCount and rd.iconCount > 0 then
            activeRowNums[#activeRowNums + 1] = r
            rowMax[r] = rd.iconCount
            rowCounts[r] = 0
        end
    end
    for _, e in ipairs(db.ownedSpells or {}) do
        if e and EntryCountsForCooldownRowCapacity(e) then
            local r = e.row or (activeRowNums[1] or 1)
            if rowCounts[r] then
                rowCounts[r] = rowCounts[r] + 1
            end
        end
    end
    return activeRowNums, rowCounts, rowMax
end

local function GetPreviewEntries(containerKey, db)
    local containerDB = db or (GetContainerDB and GetContainerDB(containerKey))
    if type(containerDB) ~= "table" then return nil end

    local isCustomBar = (containerDB.containerType == "customBar")
    local entries = isCustomBar and containerDB.entries or containerDB.ownedSpells
    if type(entries) ~= "table" then return nil end

    local activeEntries = {}
    for _, entry in ipairs(entries) do
        if IsEntryUsableOnCurrentPlayer(entry, containerKey) and MeetsTalentConditions(entry, containerKey) then
            activeEntries[#activeEntries + 1] = entry
        end
    end
    return activeEntries
end

local function CreateBackdropFrame(parent, level)
    local f = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    if level then f:SetFrameLevel(level) end
    return f
end

local function SetSimpleBackdrop(frame, bgR, bgG, bgB, bgA, borderR, borderG, borderB, borderA)
    if ns.UIKit and ns.UIKit.CreateRoundedSurface and not frame._quiSquareChrome then
        local surface = ns.UIKit.CreateRoundedSurface(frame, {
            radius = (frame:IsObjectType("Button") or frame:IsObjectType("EditBox")) and 5 or 8,
            bgColor = {bgR or 0.08, bgG or 0.08, bgB or 0.1, bgA or 1},
            borderColor = {borderR or 0.2, borderG or 0.2, borderB or 0.2, math.min(borderA or 1, 0.45)},
        })
        frame._bg = surface.background
        local border = {}
        function border:SetColorTexture(r, g, b, a)
            if surface.SetBorderColor then
                surface:SetBorderColor(r, g, b, a)
            else
                surface:SetColors({r, g, b, a}, {surface.background:GetVertexColor()})
            end
        end
        frame._border = {border}
        frame.SetBackdropColor = function(self, r, g, b, a)
            self._bg:SetColorTexture(r, g, b, a)
        end
        frame.SetBackdropBorderColor = function(_, r, g, b, a)
            border:SetColorTexture(r, g, b, a)
        end
        return
    end
    local bg = frame._bg
    if not bg then
        bg = frame:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints(frame)
        frame._bg = bg
    end
    bg:SetColorTexture(bgR or 0.08, bgG or 0.08, bgB or 0.1, bgA or 1)

    local border = frame._border
    if not border then
        border = {}
        for i = 1, 4 do
            border[i] = frame:CreateTexture(nil, "BORDER")
        end
        border[1]:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
        border[1]:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
        border[1]:SetHeight(1)
        border[2]:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
        border[2]:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
        border[2]:SetHeight(1)
        border[3]:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
        border[3]:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
        border[3]:SetWidth(1)
        border[4]:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
        border[4]:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
        border[4]:SetWidth(1)
        frame._border = border
    end
    local er, eg, eb, ea = borderR or 0.2, borderG or 0.2, borderB or 0.2, borderA or 1
    for i = 1, 4 do
        border[i]:SetColorTexture(er, eg, eb, ea)
    end

    if not frame._setBackdropShimmed then
        frame.SetBackdropColor = function(self, r, g, b, a)
            if self._bg then self._bg:SetColorTexture(r, g, b, a or 1) end
        end
        frame.SetBackdropBorderColor = function(self, r, g, b, a)
            if not self._border then return end
            for i = 1, #self._border do
                self._border[i]:SetColorTexture(r, g, b, a or 1)
            end
        end
        frame._setBackdropShimmed = true
    end
end

local function CreateSmallButton(parent, text, width, height)
    local btn = CreateFrame("Button", nil, parent, "BackdropTemplate")
    btn:SetSize(width or 22, height or 20)
    local _sbR, _sbG, _sbB = GetChromeBgPanel()
    local _sbBR, _sbBG, _sbBB = GetChromeBorder()
    SetSimpleBackdrop(btn, _sbR, _sbG, _sbB, 0.9, _sbBR, _sbBG, _sbBB, 1)
    local label = btn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    if SkinBase and SkinBase.SkinFontString then SkinBase.SkinFontString(label, { fontOnly = true, font = GetChromeFont(), outline = "" }) end
    label:SetPoint("CENTER")
    label:SetText(text or "")
    label:SetTextColor(1, 1, 1, 0.9)
    btn._label = label
    btn:SetScript("OnEnter", function(self)
        self:SetBackdropBorderColor(ACCENT_R, ACCENT_G, ACCENT_B, 1)
    end)
    btn:SetScript("OnLeave", function(self)
        local _r, _g, _b = GetChromeBorder()
        self:SetBackdropBorderColor(_r, _g, _b, 1)
    end)
    return btn
end

local function CreateAccentButton(parent, text, width, height)
    local btn = CreateFrame("Button", nil, parent, "BackdropTemplate")
    btn:SetSize(width or 140, height or 26)
    SetSimpleBackdrop(btn, ACCENT_R * 0.2, ACCENT_G * 0.2, ACCENT_B * 0.2, 0.9,
        ACCENT_R, ACCENT_G, ACCENT_B, 0.8)
    local label = btn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    if SkinBase and SkinBase.SkinFontString then SkinBase.SkinFontString(label, { fontOnly = true, font = GetChromeFont(), outline = "" }) end
    label:SetPoint("CENTER")
    label:SetText(text or "")
    label:SetTextColor(ACCENT_R, ACCENT_G, ACCENT_B, 1)
    btn._label = label
    btn:SetScript("OnEnter", function(self)
        self:SetBackdropBorderColor(ACCENT_R, ACCENT_G, ACCENT_B, 1)
        self:SetBackdropColor(ACCENT_R * 0.3, ACCENT_G * 0.3, ACCENT_B * 0.3, 0.9)
    end)
    btn:SetScript("OnLeave", function(self)
        self:SetBackdropBorderColor(ACCENT_R, ACCENT_G, ACCENT_B, 0.8)
        self:SetBackdropColor(ACCENT_R * 0.2, ACCENT_G * 0.2, ACCENT_B * 0.2, 0.9)
    end)
    return btn
end

local function CreateSearchBox(parent, width, placeholder)
    local box = CreateFrame("EditBox", nil, parent, "BackdropTemplate")
    box:SetSize(width or 200, 22)
    local _csBR, _csBG, _csBB = GetChromeBgPanel()
    local _csBdR, _csBdG, _csBdB = GetChromeBorder()
    SetSimpleBackdrop(box, _csBR, _csBG, _csBB, 1, _csBdR, _csBdG, _csBdB, 1)
    CJKFont(box, GetChromeFont(), 11, GetChromeFontOutline())
    box:SetTextInsets(6, 6, 0, 0)
    box:SetAutoFocus(false)
    box:SetMaxLetters(50)

    local ph = box:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    if SkinBase and SkinBase.SkinFontString then SkinBase.SkinFontString(ph, { fontOnly = true, font = GetChromeFont(), outline = "" }) end
    ph:SetPoint("LEFT", 6, 0)
    ph:SetTextColor(1, 1, 1, 0.45)
    ph:SetText(placeholder or ns.L["Search..."])
    box._placeholder = ph

    box:SetScript("OnTextChanged", function(self)
        local text = self:GetText()
        if text and text ~= "" then
            ph:Hide()
        else
            ph:Show()
        end
        if self._onSearch then self._onSearch(text) end
    end)
    box:SetScript("OnEscapePressed", function(self)
        self:ClearFocus()
    end)
    box:SetScript("OnEnterPressed", function(self)
        self:ClearFocus()
    end)
    box:SetScript("OnEditFocusGained", function(self)
        self:SetBackdropBorderColor(ACCENT_R, ACCENT_G, ACCENT_B, 1)
    end)
    box:SetScript("OnEditFocusLost", function(self)
        local _r, _g, _b = GetChromeBorder()
        self:SetBackdropBorderColor(_r, _g, _b, 1)
    end)
    return box
end

local LIST_SCROLL_STEP = 45

local function CreateScrollArea(parent, width, height)
    local scrollFrame = CreateFrame("ScrollFrame", nil, parent)
    scrollFrame:SetSize(width, height)

    local content = CreateFrame("Frame", nil, scrollFrame)
    content:SetWidth(width - 12)
    content:SetHeight(1)
    scrollFrame:SetScrollChild(content)

    scrollFrame:SetScript("OnSizeChanged", function(self, w)
        if w and w > 16 then
            content:SetWidth(w - 12)
        end
    end)

    -- Rows are laid out synchronously into `content`; measure overflow from it
    -- rather than the native range, which lags a layout pass behind.
    local function ListRange()
        return math_max(0, (content:GetHeight() or 0) - (scrollFrame:GetHeight() or 0))
    end

    local UIKit = ns.UIKit
    local scrollBar = UIKit.CreateScrollBar(scrollFrame, {
        parent = parent,
        anchor = scrollFrame,
        getRange = ListRange,
    })
    local scrollCtl = UIKit.AttachSmoothScroll(scrollFrame, {
        step = LIST_SCROLL_STEP,
        getRange = ListRange,
    })

    -- Called after every list rebuild: re-clamp (content may have shrunk) and
    -- re-fit the thumb.
    local function UpdateScroll()
        scrollCtl:Refresh()
        scrollBar:Update()
    end

    content._updateScroll = UpdateScroll
    scrollFrame._content = content
    scrollFrame._scrollBar = scrollBar
    scrollFrame._resetScroll = function()
        scrollCtl:ScrollTo(0, true)
        scrollBar:Update()
    end
    return scrollFrame, content
end

local previewFrame = nil
local PREVIEW_SCALE = 1.5
local PREVIEW_INITIAL_HEIGHT = 180
local PREVIEW_INNER_CHROME_HEIGHT = 32
local PREVIEW_MIN_CONTENT_HEIGHT = 60
local PREVIEW_CONTENT_VERTICAL_PADDING = 2

local function IncludePreviewBounds(object, bounds, onlyWhenShown)
    if not object then return end
    if onlyWhenShown and object.IsShown and not object:IsShown() then return end

    local top = object.GetTop and object:GetTop()
    local bottom = object.GetBottom and object:GetBottom()
    if top and bottom then
        bounds.top = bounds.top and math_max(bounds.top, top) or top
        bounds.bottom = bounds.bottom and math.min(bounds.bottom, bottom) or bottom
    end
end

local function MeasurePreviewContentHeight()
    local driver = ns.CDMComposerPreview
    local frames = driver and driver.GetContentFrames and driver.GetContentFrames()
    if type(frames) ~= "table" then return 0 end

    local bounds = {}
    for _, frame in ipairs(frames) do
        if frame then
            IncludePreviewBounds(frame, bounds, false)
            IncludePreviewBounds(frame.Border, bounds, true)
            IncludePreviewBounds(frame.BorderContainer, bounds, true)
        end
    end

    if not bounds.top or not bounds.bottom then return 0 end
    return math_max(0, bounds.top - bounds.bottom)
        + PREVIEW_CONTENT_VERTICAL_PADDING * 2
end

local function UpdatePreviewEmptyState(container)
    if not container or not container._emptyPreviewText then return end
    local driver = ns.CDMComposerPreview
    local frames = driver and driver.GetContentFrames and driver.GetContentFrames()
    container._emptyPreviewText:SetShown(type(frames) ~= "table" or #frames == 0)
end

local function ResizePreviewToContent(container)
    UpdatePreviewEmptyState(container)
    if not container or not container._previewAutoHeight then return end

    local outer = container._previewOuter or container
    if not outer or not outer.SetHeight then return end

    local contentHeight = MeasurePreviewContentHeight()
    local chromeHeight = container._previewChromeHeight or PREVIEW_INNER_CHROME_HEIGHT
    if outer ~= container and outer._quiPreviewChromeHeight then
        chromeHeight = PREVIEW_INNER_CHROME_HEIGHT + outer._quiPreviewChromeHeight
    end
    local minimum = container._previewMinHeight or 0
    if not container._previewMinHeightFixed then minimum = chromeHeight + PREVIEW_MIN_CONTENT_HEIGHT end
    local desiredHeight = math_floor(contentHeight + chromeHeight + 0.5)
    desiredHeight = math_max(minimum, desiredHeight)
    if container._previewMaxHeight then
        desiredHeight = math.min(container._previewMaxHeight, desiredHeight)
    end

    local currentHeight = outer.GetHeight and outer:GetHeight() or 0
    if math_abs(currentHeight - desiredHeight) <= 0.5 then return end

    outer._previewAutoHeightApplying = true
    outer:SetHeight(desiredHeight)
    outer._previewAutoHeightApplying = nil

    local driver = ns.CDMComposerPreview
    if driver and driver.Relayout then
        driver.Relayout()
    end
end

local function RequestPreviewAutoHeight(container)
    if not container or not container._previewAutoHeight
        or container._previewAutoHeightPending then
        return
    end

    container._previewAutoHeightPending = true
    local function Apply()
        container._previewAutoHeightPending = nil
        ResizePreviewToContent(container)
    end

    if C_Timer and C_Timer.After then
        C_Timer.After(0, Apply)
    else
        Apply()
    end
end

local function BuildPreviewSection(parent, autoHeightOptions)
    autoHeightOptions = autoHeightOptions or {}
    local container = CreateBackdropFrame(parent)
    container:SetHeight(PREVIEW_INITIAL_HEIGHT)
    container._previewAutoHeight = autoHeightOptions.autoHeight ~= false
    container._previewOuter = autoHeightOptions.outer or container
    container._previewChromeHeight = PREVIEW_INNER_CHROME_HEIGHT
        + (autoHeightOptions.outerChromeHeight or 0)
    container._previewMinHeight = autoHeightOptions.minHeight
        or (container._previewChromeHeight + PREVIEW_MIN_CONTENT_HEIGHT)
    container._previewMinHeightFixed = autoHeightOptions.minHeight ~= nil
    container._previewMaxHeight = autoHeightOptions.maxHeight
    local _bpsBR, _bpsBG, _bpsBB = GetChromeBgSubpanel()
    local _bpsBdR, _bpsBdG, _bpsBdB = GetChromeBorder()
    if not autoHeightOptions.outer then
        SetSimpleBackdrop(container, _bpsBR, _bpsBG, _bpsBB, 1, _bpsBdR, _bpsBdG, _bpsBdB, 1)
    end

    local title = container:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    if SkinBase and SkinBase.SkinFontString then SkinBase.SkinFontString(title, { fontOnly = true, font = GetChromeFont(), outline = "" }) end
    title:SetPoint("TOPLEFT", 8, -6)
    title:SetText(ns.L["Live Preview"])
    title:SetTextColor(1, 1, 1, 0.6)

    local gridArea = CreateFrame("Frame", nil, container)
    gridArea:SetPoint("TOPLEFT", 8, -24)
    gridArea:SetPoint("BOTTOMRIGHT", container, "BOTTOMRIGHT", -8, 8)
    gridArea:SetClipsChildren(true)
    local emptyText = gridArea:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    if SkinBase and SkinBase.SkinFontString then SkinBase.SkinFontString(emptyText, { fontOnly = true, font = GetChromeFont(), outline = "" }) end
    emptyText:SetPoint("LEFT", 12, 0)
    emptyText:SetPoint("RIGHT", -12, 0)
    emptyText:SetText(ns.L["No entries to preview. Add entries to this container to see its appearance."])
    emptyText:SetTextColor(1, 1, 1, 0.6)
    emptyText:Hide()
    container._emptyPreviewText = emptyText
    container._gridArea = gridArea
    previewFrame = container

    if ns.CDMComposerPreview and ns.CDMComposerPreview.Build then
        ns.CDMComposerPreview.Build(container._gridArea)
    end
    if ns.CDMComposerPreview and ns.CDMComposerPreview.SetScale then
        ns.CDMComposerPreview.SetScale(PREVIEW_SCALE)
    end

    container:SetScript("OnHide", function()
        if ns.CDMComposerPreview and ns.CDMComposerPreview.Teardown then
            ns.CDMComposerPreview.Teardown()
        end
    end)

    container:SetScript("OnShow", function()
        if _G.QUI_RefreshCDMPreview then
            _G.QUI_RefreshCDMPreview()
        end
    end)

    return container
end

local RefreshPreview
local RefreshEntryList
local RefreshAddList
local IsEntryRegisteredInBlizzCDM

local function ReadPreviewConfigValue(primary, secondary, key, fallback)
    if type(primary) == "table" and primary[key] ~= nil then
        return primary[key]
    end
    if type(secondary) == "table" and secondary[key] ~= nil then
        return secondary[key]
    end
    return fallback
end

local function ApplyPreviewIconTextConfig(rowInfo, primary, secondary, defaults)
    defaults = defaults or {}

    local borderSrcTable = (type(primary) == "table" and primary) or secondary
    local pbr, pbg, pbb, pba
    if Helpers and type(Helpers.GetSkinBorderColor) == "function" then
        pbr, pbg, pbb, pba = Helpers.GetSkinBorderColor(borderSrcTable, "")
    else
        local fallback = ReadPreviewConfigValue(primary, secondary, "borderColor",
            ReadPreviewConfigValue(primary, secondary, "borderColorTable", defaults.borderColor or defaults.borderColorTable or {0, 0, 0, 1}))
        pbr, pbg, pbb, pba = fallback[1], fallback[2], fallback[3], fallback[4]
    end
    rowInfo.borderColor = { pbr, pbg, pbb, pba }
    rowInfo.borderColorTable = rowInfo.borderColor
    rowInfo.aspectRatioCrop = rowInfo.aspectRatioCrop or ReadPreviewConfigValue(primary, secondary, "aspectRatioCrop", defaults.aspectRatioCrop or 1.0)
    rowInfo.zoom = ReadPreviewConfigValue(primary, secondary, "zoom", defaults.zoom or 0)
    rowInfo.durationFont = ReadPreviewConfigValue(primary, secondary, "durationFont", nil)
    rowInfo.durationSize = ReadPreviewConfigValue(primary, secondary, "durationSize", defaults.durationSize or 14)
    rowInfo.durationOffsetX = ReadPreviewConfigValue(primary, secondary, "durationOffsetX", defaults.durationOffsetX or 0)
    rowInfo.durationOffsetY = ReadPreviewConfigValue(primary, secondary, "durationOffsetY", defaults.durationOffsetY or 0)
    rowInfo.durationTextColor = ReadPreviewConfigValue(primary, secondary, "durationTextColor", defaults.durationTextColor or {1, 1, 1, 1})
    rowInfo.durationAnchor = ReadPreviewConfigValue(primary, secondary, "durationAnchor", defaults.durationAnchor or "CENTER")
    rowInfo.hideDurationText = ReadPreviewConfigValue(primary, secondary, "hideDurationText", defaults.hideDurationText)
    rowInfo.stackFont = ReadPreviewConfigValue(primary, secondary, "stackFont", nil)
    rowInfo.stackSize = ReadPreviewConfigValue(primary, secondary, "stackSize", defaults.stackSize or 14)
    rowInfo.stackOffsetX = ReadPreviewConfigValue(primary, secondary, "stackOffsetX", defaults.stackOffsetX or 0)
    rowInfo.stackOffsetY = ReadPreviewConfigValue(primary, secondary, "stackOffsetY", defaults.stackOffsetY or 0)
    rowInfo.stackTextColor = ReadPreviewConfigValue(primary, secondary, "stackTextColor", defaults.stackTextColor or {1, 1, 1, 1})
    rowInfo.stackAnchor = ReadPreviewConfigValue(primary, secondary, "stackAnchor", defaults.stackAnchor or "BOTTOMRIGHT")
    rowInfo.hideStackText = ReadPreviewConfigValue(primary, secondary, "hideStackText", defaults.hideStackText)
    rowInfo.opacity = ReadPreviewConfigValue(primary, secondary, "opacity", defaults.opacity or 1.0)
end

local function BuildPreviewRows(db, containerType, isCustomBar, entries, scale)
    local rows = {}
    if containerType == "cooldown" then
        for r = 1, 3 do
            local rowData = db["row" .. r]
            if rowData and rowData.iconCount and rowData.iconCount > 0 then
                local aspectRatio = rowData.aspectRatioCrop or 1.0
                local rowInfo = {
                    rowNum = r,
                    count = rowData.iconCount,
                    size = (rowData.iconSize or 40) * scale * 0.5,
                    height = ((rowData.iconSize or 40) / aspectRatio) * scale * 0.5,
                    padding = (rowData.padding or 2) * scale * 0.5,
                    borderSize = math_max(1, (rowData.borderSize or 1) * scale * 0.5),
                    aspectRatioCrop = aspectRatio,
                    yOffset = (rowData.yOffset or 0) * scale * 0.5,
                }
                ApplyPreviewIconTextConfig(rowInfo, rowData, nil, {
                    durationSize = 14,
                    stackSize = 14,
                    durationAnchor = "CENTER",
                    stackAnchor = "BOTTOMRIGHT",
                })
                rows[#rows + 1] = rowInfo
            end
        end
    elseif isCustomBar then
        local rowData = db.row1 or db
        local iconSize = (ReadPreviewConfigValue(rowData, db, "iconSize", 28)) * scale * 0.5
        local aspectRatio = ReadPreviewConfigValue(rowData, db, "aspectRatioCrop", 1.0)
        local iconHeight = (iconSize / aspectRatio)
        local spacing = (ReadPreviewConfigValue(rowData, db, "padding", db.spacing or 4)) * scale * 0.5
        local borderSize = math_max(1, (ReadPreviewConfigValue(rowData, db, "borderSize", 2)) * scale * 0.5)
        local rowInfo = {
            count = #entries, size = iconSize, height = iconHeight,
            padding = spacing, borderSize = borderSize,
            aspectRatioCrop = aspectRatio,
            yOffset = 0,
        }
        ApplyPreviewIconTextConfig(rowInfo, rowData, db, {
            durationSize = 13,
            durationAnchor = "CENTER",
            stackSize = 9,
            stackOffsetX = 3,
            stackOffsetY = -1,
            stackAnchor = "BOTTOMRIGHT",
        })
        rows[1] = rowInfo
    else
        local iconSize = (db.iconSize or 40) * scale * 0.5
        local aspectRatio = db.aspectRatioCrop or 1.0
        local padding = (db.padding or 2) * scale * 0.5
        local rowInfo = {
            count = #entries, size = iconSize, height = iconSize / aspectRatio,
            padding = padding, borderSize = 1,
            aspectRatioCrop = aspectRatio,
            yOffset = 0,
        }
        ApplyPreviewIconTextConfig(rowInfo, db, nil, {
            durationSize = 14,
            durationOffsetY = 8,
            durationAnchor = "TOP",
            stackSize = 14,
            stackOffsetY = -8,
            stackAnchor = "BOTTOM",
        })
        rows[1] = rowInfo
    end
    return rows
end

local function SortPreviewEntries(entries, rows, isCooldown, isCustomBar, db)
    if isCooldown and #rows > 1 then
        local buckets = {}
        local noRow = {}
        for _, e in ipairs(entries) do
            local ar = e and e.row
            if ar then
                if not buckets[ar] then buckets[ar] = {} end
                buckets[ar][#buckets[ar] + 1] = e
            else
                noRow[#noRow + 1] = e
            end
        end
        local sorted = {}
        local noRowIdx = 1
        for _, rowInfo in ipairs(rows) do
            local actualRowNum = rowInfo.rowNum
            local rowStart = #sorted + 1
            if buckets[actualRowNum] then
                for _, e in ipairs(buckets[actualRowNum]) do
                    sorted[#sorted + 1] = e
                end
            end
            local assigned = buckets[actualRowNum] and #buckets[actualRowNum] or 0
            local remaining = rowInfo.count - assigned
            for _ = 1, remaining do
                if noRowIdx <= #noRow then
                    sorted[#sorted + 1] = noRow[noRowIdx]
                    noRowIdx = noRowIdx + 1
                end
            end
            rowInfo._actualCount = #sorted - rowStart + 1
        end
        while noRowIdx <= #noRow do
            sorted[#sorted + 1] = noRow[noRowIdx]
            noRowIdx = noRowIdx + 1
        end
        entries = sorted
    end

    if isCustomBar and (db.growDirection == "LEFT" or db.growDirection == "UP") then
        local reversed = {}
        for i = #entries, 1, -1 do reversed[#reversed + 1] = entries[i] end
        entries = reversed
    end
    return entries
end

-- Aura containers are a single run of icons whose growth direction picks
-- the axis and the end the first icon sits at, mirroring
-- CDMLayout.BuildBuffGridLayout.
local function LayoutAuraPreviewIcons(icons, entries, rowInfo, growthDirection, gridArea, centerX, centerY)
    growthDirection = growthDirection or "CENTERED_HORIZONTAL"
    local n = math.min(rowInfo._actualCount or rowInfo.count, #entries)
    if n <= 0 then return end
    local size, height, padding = rowInfo.size, rowInfo.height, rowInfo.padding
    local isVertical = (growthDirection == "UP" or growthDirection == "DOWN")
    local stepX, stepY, startX, startY = 0, 0, centerX, centerY
    if isVertical then
        local total = (n * height) + ((n - 1) * padding)
        if growthDirection == "UP" then
            startY = centerY - total / 2 + height / 2
            stepY = height + padding
        else
            startY = centerY + total / 2 - height / 2
            stepY = -(height + padding)
        end
    else
        local total = (n * size) + ((n - 1) * padding)
        if growthDirection == "LEFT" then
            startX = centerX + total / 2 - size / 2
            stepX = -(size + padding)
        else
            startX = centerX - total / 2 + size / 2
            stepX = size + padding
        end
    end
    for i = 1, n do
        local icon = icons[i]
        if not icon then break end
        icon:ClearAllPoints()
        icon:SetSize(size, height)
        icon:SetPoint("CENTER", gridArea, "TOPLEFT",
            startX + (i - 1) * stepX, startY + (i - 1) * stepY)
        if icon.Icon and icon.Icon.SetTexCoord then
            icon.Icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        end
    end
end

local function LayoutPreviewIconsImpl(icons, containerKey, scale)
    if type(icons) ~= "table" then return end
    if not containerKey then return end
    local db = GetContainerDB and GetContainerDB(containerKey)
    if not db then return end

    local isCustomBar = (db.containerType == "customBar")
    local entries = GetPreviewEntries(containerKey, db)
    if type(entries) ~= "table" then return end

    local containerType = ResolveContainerType(containerKey) or "cooldown"
    if containerType == "auraBar" or db.shape == "bar" then return end

    scale = scale or PREVIEW_SCALE
    local ROW_GAP_PREVIEW = 5 * scale * 0.5

    local isCooldown = (containerType == "cooldown")
    local rows = BuildPreviewRows(db, containerType, isCustomBar, entries, scale)
    entries = SortPreviewEntries(entries, rows, isCooldown, isCustomBar, db)

    local totalHeight = 0
    local numRows = 0
    local entryCheck = 1
    for _, rowInfo in ipairs(rows) do
        local rowCount = rowInfo._actualCount or rowInfo.count
        local iconsInRow = math.min(rowCount, #entries - entryCheck + 1)
        if iconsInRow > 0 then
            totalHeight = totalHeight + rowInfo.height
            numRows = numRows + 1
            if numRows > 1 then totalHeight = totalHeight + ROW_GAP_PREVIEW end
            entryCheck = entryCheck + iconsInRow
        end
    end

    local growUp = (db.growthDirection == "UP")
    local gridArea = previewFrame and previewFrame._gridArea
    if not gridArea then return end
    local gridW = gridArea:GetWidth()
    local gridH = gridArea:GetHeight()
    local centerX = gridW / 2
    local centerY = -gridH / 2

    if containerType == "aura" and rows[1] then
        LayoutAuraPreviewIcons(icons, entries, rows[1], db.growthDirection, gridArea, centerX, centerY)
        return
    end

    local currentY = centerY + (totalHeight / 2)
    if growUp then
        currentY = centerY - (totalHeight / 2)
    end

    local entryIdx = 1
    local iconIdx = 0
    for _, rowInfo in ipairs(rows) do
        local rowCount = rowInfo._actualCount or rowInfo.count
        local iconsInRow = math.min(rowCount, #entries - entryIdx + 1)
        if iconsInRow > 0 then
            local rowWidth = (iconsInRow * rowInfo.size) + ((iconsInRow - 1) * rowInfo.padding)
            local rowStartX = centerX - rowWidth / 2 + rowInfo.size / 2

            local rowCenterY
            if growUp then
                rowCenterY = currentY + rowInfo.height / 2 + rowInfo.yOffset
            else
                rowCenterY = currentY - rowInfo.height / 2 + rowInfo.yOffset
            end

            for col = 1, iconsInRow do
                if entryIdx > #entries then break end
                entryIdx = entryIdx + 1
                iconIdx = iconIdx + 1
                local icon = icons[iconIdx]
                if icon then
                    local x = rowStartX + ((col - 1) * (rowInfo.size + rowInfo.padding))
                    icon:ClearAllPoints()
                    icon:SetSize(rowInfo.size, rowInfo.height)
                    icon:SetPoint("CENTER", gridArea, "TOPLEFT", x, rowCenterY)
                    if icon.Icon and icon.Icon.SetTexCoord then
                        icon.Icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
                    end
                end
            end

            if growUp then
                currentY = currentY + rowInfo.height + ROW_GAP_PREVIEW
            else
                currentY = currentY - rowInfo.height - ROW_GAP_PREVIEW
            end
        end
    end
end

local function StylePreviewIconsImpl(icons, containerKey, scale)
    if type(icons) ~= "table" then return end
    if not containerKey then return end
    local db = GetContainerDB and GetContainerDB(containerKey)
    if not db then return end

    local isCustomBar = (db.containerType == "customBar")
    local entries = GetPreviewEntries(containerKey, db)
    if type(entries) ~= "table" then return end

    local containerType = ResolveContainerType(containerKey) or "cooldown"
    if containerType == "auraBar" or db.shape == "bar" then return end

    scale = scale or PREVIEW_SCALE
    local isCooldown = (containerType == "cooldown")
    local rows = BuildPreviewRows(db, containerType, isCustomBar, entries, scale)
    entries = SortPreviewEntries(entries, rows, isCooldown, isCustomBar, db)

    local entryIdx = 1
    local iconIdx = 0
    for _, rowInfo in ipairs(rows) do
        local rowCount = rowInfo._actualCount or rowInfo.count
        local iconsInRow = math.min(rowCount, #entries - entryIdx + 1)
        if iconsInRow > 0 then
            local bSize = rowInfo.borderSize
            local bc = rowInfo.borderColor
            for _ = 1, iconsInRow do
                if entryIdx > #entries then break end
                local entry = entries[entryIdx]
                entryIdx = entryIdx + 1
                iconIdx = iconIdx + 1
                local icon = icons[iconIdx]
                if icon then
                    if ns.CDMIcons and ns.CDMIcons.OnIconRowConfigApplied then
                        ns.CDMIcons.OnIconRowConfigApplied(icon, rowInfo)
                    end
                    if icon.Border then
                        icon.Border:ClearAllPoints()
                        icon.Border:SetPoint("TOPLEFT", icon, "TOPLEFT", -bSize, bSize)
                        icon.Border:SetPoint("BOTTOMRIGHT", icon, "BOTTOMRIGHT", bSize, -bSize)
                        icon.Border:SetColorTexture(bc[1] or 0, bc[2] or 0, bc[3] or 0, bc[4] or 1)
                        icon.Border:Show()
                    end
                    if icon.Icon then
                        if IsEntryRegisteredInBlizzCDM and IsEntryRegisteredInBlizzCDM(entry) then
                            icon.Icon:SetVertexColor(1, 1, 1)
                        else
                            icon.Icon:SetVertexColor(1, 0.25, 0.25)
                        end
                    end
                end
            end
        end
    end
end

local function LayoutPreviewBarsImpl(bars, containerDB, scale, containerKey)
    if type(bars) ~= "table" or type(containerDB) ~= "table" then return end
    local entries = GetPreviewEntries(containerKey or activeContainer, containerDB)
    if type(entries) ~= "table" then return end

    scale = scale or PREVIEW_SCALE

    local barHeight = (containerDB.barHeight or 25) * scale * 0.5
    local barWidth  = (containerDB.barWidth or 215) * scale * 0.5
    local spacing   = (containerDB.spacing or 2) * scale * 0.5

    local gridArea = previewFrame and previewFrame._gridArea
    if not gridArea then return end
    local gridW = gridArea:GetWidth()
    local gridH = gridArea:GetHeight()

    local count = #entries
    local totalH = count * barHeight + math_max(0, count - 1) * spacing
    local centerY = -gridH / 2
    local growUp = containerDB.growUp
    local startY
    if growUp then
        startY = centerY - totalH / 2
    else
        startY = centerY + totalH / 2
    end
    local centerX = gridW / 2

    for i = 1, count do
        local bar = bars[i]
        if bar then
            bar:ClearAllPoints()
            bar:SetSize(barWidth, barHeight)
            local barY
            if growUp then
                barY = startY + (i - 1) * (barHeight + spacing) + barHeight / 2
            else
                barY = startY - (i - 1) * (barHeight + spacing) - barHeight / 2
            end
            bar:SetPoint("CENTER", gridArea, "TOPLEFT", centerX, barY)
        end
    end
end

_G.QUI_LayoutCDMPreviewIcons = LayoutPreviewIconsImpl
_G.QUI_LayoutCDMPreviewBars = LayoutPreviewBarsImpl
_G.QUI_StyleCDMPreviewIcons = StylePreviewIconsImpl
_G.QUI_GetCDMContainerDB = GetContainerDB
_G.QUI_GetCDMPreviewEntries = GetPreviewEntries
_G.QUI_GetCDMEntryName = GetEntryName

RefreshPreview = function()
    if not previewFrame or not activeContainer then return end

    local gridArea = previewFrame._gridArea
    if not gridArea then return end

    RefreshActiveContainerDormancy()

    local db = GetContainerDB(activeContainer)
    if not db then return end

    if ns.CDMComposerPreview and ns.CDMComposerPreview.Refresh then
        ns.CDMComposerPreview.Refresh(activeContainer)
    end

    RequestPreviewAutoHeight(previewFrame)
end

local overridePanel = nil
local HideOverridePanel
local ShowOverridePanel

local BUILTIN_ALERT_SOUND = "Sound\\Interface\\RaidWarning.ogg"
local ALERT_MODE_OPTIONS = {
    { value = "sound", text = ns.L["Sound"] },
    { value = "tts", text = ns.L["Text to Speech"] },
}
local COOLDOWN_ALERT_EVENT_OPTIONS = {
    { value = "available", text = ns.L["Available"] },
    { value = "onCooldown", text = ns.L["On Cooldown"] },
    { value = "auraApplied", text = ns.L["Aura Applied"] },
    { value = "auraRemoved", text = ns.L["Aura Removed"] },
}
local AURA_ALERT_EVENT_OPTIONS = {
    { value = "auraApplied", text = ns.L["Aura Applied"] },
    { value = "auraRemoved", text = ns.L["Aura Removed"] },
}

local function GetAlertSoundOptions()
    local options = ns.QUI_Options and ns.QUI_Options.GetSoundList
        and ns.QUI_Options.GetSoundList() or { { value = "None", text = ns.L["None"] } }
    local hasBuiltin = false
    for i = 1, #options do
        if options[i].value == BUILTIN_ALERT_SOUND then hasBuiltin = true break end
    end
    if not hasBuiltin then
        options[#options + 1] = { value = BUILTIN_ALERT_SOUND, text = ns.L["Raid Warning"] }
    end
    local kits = ns.CDMAlerts and ns.CDMAlerts.GetSoundKitOptions
        and ns.CDMAlerts.GetSoundKitOptions() or {}
    if #kits > 0 then
        options[#options + 1] = { isHeader = true, text = ns.L["Blizzard Sounds"] }
        for i = 1, #kits do options[#options + 1] = kits[i] end
    end
    return options
end

local function BuildOverridePanel(parent)
    if overridePanel then return overridePanel end
    local panel = CreateFrame("Frame", "QUI_CDMOverridePanel", UIParent, "BackdropTemplate")
    panel:SetHeight(180)
    panel:SetFrameStrata("TOOLTIP")
    panel:SetFrameLevel(500)
    local _opBR, _opBG, _opBB = GetChromeBgPanel()
    SetSimpleBackdrop(panel, _opBR, _opBG, _opBB, 0.98, ACCENT_R * 0.5, ACCENT_G * 0.5, ACCENT_B * 0.5, 0.8)
    panel:EnableMouse(true)
    panel:SetMovable(true)
    panel:RegisterForDrag("LeftButton")
    panel:SetScript("OnDragStart", function(self) self:StartMoving() end)
    panel:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        if ns.UIKit and ns.UIKit.RefreshRoundedSurfaces then
            ns.UIKit.RefreshRoundedSurfaces(self)
        end
    end)

    local closeBtn = SkinBase.CreateCloseButton(panel, {
        size = 20,
        point = "TOPRIGHT", x = -2, y = -2,
        onClick = function() HideOverridePanel(true) end,
    })
    closeBtn:SetFrameLevel(panel:GetFrameLevel() + 10)
    closeBtn:RegisterForClicks("AnyUp")
    panel._closeBtn = closeBtn

    if not tContains(UISpecialFrames, "QUI_CDMOverridePanel") then
        tinsert(UISpecialFrames, "QUI_CDMOverridePanel")
    end

    panel:SetScript("OnHide", function()
        expandedOverride = nil
    end)

    panel:Hide()

    overridePanel = panel
    return panel
end

local ovUI

local function EnsureOverrideState()
    if ovUI then return ovUI end
    local ui = {
        widgets = {},
        state = {},
        glowColorDB = {},
        barColorDB = {},
        barColorToggleDB = {},
        sizeDB = {},
        auraOnlyDB = {},
        alertDB = { event = "available" },
    }
    local defaultTrueOverrides = {
        glowEnabled = true,
    }
    ui.proxyDB = setmetatable({}, {
        __index = function(_, key)
            local spellData = GetCDMSpellData()
            local ov = spellData and spellData:GetSpellOverride(ui.state.containerKey, ui.state.spellID)
            if ov and ov[key] ~= nil then
                return ov[key]
            end
            if defaultTrueOverrides[key] then
                return true
            end
            return nil
        end,
        __newindex = function(_, key, value)
            local spellData = GetCDMSpellData()
            if not spellData then return end
            local isDefaultValue
            if defaultTrueOverrides[key] then
                isDefaultValue = value == true
            else
                isDefaultValue = value == nil or value == false
            end

            if isDefaultValue then
                spellData:ClearSpellOverride(ui.state.containerKey, ui.state.spellID, key)
            else
                spellData:SetSpellOverride(ui.state.containerKey, ui.state.spellID, key, value)
            end
        end,
    })
    ui.onChange = function()
        RefreshCDM()
        C_Timer.After(0.05, RefreshPreview)
    end
    ovUI = ui
    return ui
end

local function LoadAlertEditor(ui, eventKey)
    local entry = ui.state.entry
    local config = entry and entry.quiAlerts and entry.quiAlerts[eventKey]
    ui.alertDB.event = eventKey
    ui.alertDB.enabled = type(config) == "table" and config.enabled == true or false
    ui.alertDB.mode = type(config) == "table" and config.mode or "sound"
    ui.alertDB.sound = type(config) == "table" and config.sound or BUILTIN_ALERT_SOUND
    ui.alertDB.text = type(config) == "table" and config.text or ""
end

local function SaveAlertEditor(ui)
    local entry = ui.state.entry
    local eventKey = ui.alertDB.event
    if not (entry and eventKey) then return end
    entry.quiAlerts = entry.quiAlerts or {}
    entry.quiAlerts[eventKey] = {
        enabled = ui.alertDB.enabled == true,
        mode = ui.alertDB.mode == "tts" and "tts" or "sound",
        sound = ui.alertDB.sound or BUILTIN_ALERT_SOUND,
        text = ui.alertDB.text or "",
    }
    NotifyComposerEntriesChanged(false)
    if ns.CDMAlerts and ns.CDMAlerts.ReconcileNativeSounds then
        ns.CDMAlerts.ReconcileNativeSounds()
    end
    ShowOverridePanel(ui.state.parentRow, ui.state.containerKey, entry, ui.state.entryIndex)
end

local function GetOverrideWidget(GUI, key)
    local ui = ovUI
    local widget = ui.widgets[key]
    if widget then return widget end

    if key == "hidden" then
        widget = GUI:CreateFormCheckbox(overridePanel, ns.L["Hidden"], "hidden", ui.proxyDB, ui.onChange,
            { description = ns.L["Hide this spell entirely from the CDM viewer. Useful for spells tracked automatically by the spec ruleset that you don't personally care about."] })
    elseif key == "glow" then
        widget = GUI:CreateFormCheckbox(overridePanel, ns.L["Glow Enabled"], "glowEnabled", ui.proxyDB, ui.onChange,
            { description = ns.L["Allow this spell to show the spell activation overlay glow. Turn off if the glow for this specific spell becomes distracting."] })
    elseif key == "proc" then
        widget = GUI:CreateFormCheckbox(overridePanel, ns.L["Proc on Usable"], "procOnUsable", ui.proxyDB, ui.onChange,
            { description = ns.L["Glow this spell whenever it becomes castable, not only on real spell activation overlays."] })
    elseif key == "glowColor" then
        widget = GUI:CreateFormColorPicker(overridePanel, ns.L["Glow Color"], "glowColor", ui.glowColorDB, function()
            local spellData = GetCDMSpellData()
            if spellData then
                spellData:SetSpellOverride(ui.state.containerKey, ui.state.spellID, "glowColor", ui.glowColorDB.glowColor)
            end
            ui.onChange()
        end, nil,
            { description = ns.L["Per-spell override for the spell activation overlay glow color. Falls back to the container's glow color when unchanged."] })
    elseif key == "barColorToggle" then
        widget = GUI:CreateFormCheckbox(overridePanel, ns.L["Bar Color Override"], "barColorOverride", ui.barColorToggleDB, function()
            local containerDB = ui.state.containerDB
            if containerDB then
                if ui.barColorToggleDB.barColorOverride then
                    containerDB.colorOverrides[ui.state.spellID] = ui.barColorDB.barColor
                else
                    containerDB.colorOverrides[ui.state.spellID] = nil
                end
            end
            ui.onChange()
        end, { description = ns.L["Use a per-spell bar color for this aura-bar spell instead of the container's default bar color."] })
    elseif key == "barColor" then
        widget = GUI:CreateFormColorPicker(overridePanel, ns.L["Bar Color"], "barColor", ui.barColorDB, function()
            local containerDB = ui.state.containerDB
            if containerDB and ui.barColorToggleDB.barColorOverride then
                containerDB.colorOverrides[ui.state.spellID] = ui.barColorDB.barColor
                ui.onChange()
            end
        end, nil,
            { description = ns.L["Per-spell bar color applied when Bar Color Override is on."] })
    elseif key == "duration" then
        widget = GUI:CreateFormCheckbox(overridePanel, ns.L["Hide Duration Text"], "hideDurationText", ui.proxyDB, ui.onChange,
            { description = ns.L["Hide the numeric countdown on this spell's icon/bar only, while leaving other spells in the container unchanged."] })
    elseif key == "desat" then
        widget = GUI:CreateFormCheckbox(overridePanel, ns.L["Desaturate Ignore Aura"], "desaturateIgnoreAura", ui.proxyDB, ui.onChange,
            { description = ns.L["Skip the desaturation-while-buff-active behavior for this spell. Turn on if a linked buff causes the icon to appear dimmed when you want it bright."] })
    elseif key == "size" then
        widget = GUI:CreateFormSlider(overridePanel, ns.L["Size Override"], 0, 80, 1, "sizeOverride", ui.sizeDB, function()
            local spellData = GetCDMSpellData()
            if not spellData then return end
            local val = ui.sizeDB.sizeOverride or 0
            if val <= 0 then
                spellData:ClearSpellOverride(ui.state.containerKey, ui.state.spellID, "sizeOverride")
            else
                spellData:SetSpellOverride(ui.state.containerKey, ui.state.spellID, "sizeOverride", val)
            end
            ui.onChange()
        end, { deferOnDrag = true }, { description = ns.L["Per-spell icon size in pixels (0 uses the container default; 1-80 overrides it for this spell only)."] })
    elseif key == "auraOnly" then
        widget = GUI:CreateFormCheckbox(overridePanel, ns.L["Aura-only display"], "auraOnly", ui.auraOnlyDB, function()
            local entry = ui.state.entry
            if entry then
                if ui.auraOnlyDB.auraOnly then
                    entry.displayMode = "auraOnly"
                else
                    entry.displayMode = nil
                end
            end
            ui.onChange()
        end, { description = ns.L["Show only while the buff is active. Hides the cooldown phase entirely."] })
    elseif key == "talents" then
        widget = GUI:CreateButton(overridePanel, ns.L["Talent Conditions"], 180, 22, function()
            ns.CDMComposer.ShowTalentConditions(ui.state.containerKey, ui.state.entry, ui.state.entryIndex)
        end)
    elseif key == "alertEvent" then
        widget = GUI:CreateFormDropdown(overridePanel, ns.L["Event"],
            COOLDOWN_ALERT_EVENT_OPTIONS, "event", ui.alertDB, function()
                LoadAlertEditor(ui, ui.alertDB.event)
                ShowOverridePanel(ui.state.parentRow, ui.state.containerKey,
                    ui.state.entry, ui.state.entryIndex)
            end, { description = ns.L["Choose the state change that triggers this alert."] })
    elseif key == "alertEnabled" then
        widget = GUI:CreateFormCheckbox(overridePanel, ns.L["Enabled"], "enabled",
            ui.alertDB, function() SaveAlertEditor(ui) end,
            { description = ns.L["Enable the selected alert event for this entry."] })
    elseif key == "alertMode" then
        widget = GUI:CreateFormDropdown(overridePanel, ns.L["Alert Type"], ALERT_MODE_OPTIONS,
            "mode", ui.alertDB, function() SaveAlertEditor(ui) end, { description = ns.L["Play a sound or speak custom text with the game text-to-speech voice."] })
    elseif key == "alertSound" then
        widget = GUI:CreateFormDropdown(overridePanel, ns.L["Sound"], GetAlertSoundOptions(),
            "sound", ui.alertDB, function() SaveAlertEditor(ui) end,
            { description = ns.L["Sound played for this event. Blizzard sounds use the native Cooldown Manager catalog; shared-media sounds use their audio file."] },
            { searchable = true, collapsible = true })
    elseif key == "alertText" then
        widget = GUI:CreateFormEditBox(overridePanel, ns.L["Spoken Text"], "text",
            ui.alertDB, function() SaveAlertEditor(ui) end,
            { maxLetters = 160, live = false },
            { description = ns.L["Text spoken for this event. Leave blank to announce the ability name and event."] })
    elseif key == "alertPreview" then
        widget = GUI:CreateButton(overridePanel, ns.L["Test Alert"], 110, 22, function()
            if ns.CDMAlerts and ns.CDMAlerts.Preview then
                ns.CDMAlerts.Preview(ui.alertDB, ui.state.entry, ui.alertDB.event)
            end
        end)
    end

    ui.widgets[key] = widget
    return widget
end

-- The floating editor reuses its widgets across spells. Bind each opening
-- to the actual container and immutable spell identity. Apply through the
-- spell API so clearing the last override and saving the active spec work.
local function BindOverrideHistory(ui)
    local history = QUI.GUI.SettingsHistory
    if not history or not ui.state.containerDB then return end
    local containerKey, spellID = ui.state.containerKey, ui.state.spellID
    local spec = Helpers.GetCurrentSpecID()
    local binding = {
        resolve = function(container, key)
            if GetContainerDB(containerKey) == container and Helpers.GetCurrentSpecID() == spec
                and GetCDMSpellData() then return container, key end
        end,
        read = function(key)
            local overrides = GetCDMSpellData():GetSpellOverride(containerKey, spellID)
            if overrides then return overrides[key] end
        end,
        write = function(key, value)
            local data = GetCDMSpellData()
            if value == nil then
                if not data:ClearSpellOverride(containerKey, spellID, key) then return false end
            elseif not data:SetSpellOverride(containerKey, spellID, key, value) then
                return false
            end
            if ovUI and ovUI.state.containerKey == containerKey and ovUI.state.spellID == spellID then
                if key == "sizeOverride" then ovUI.sizeDB.sizeOverride = value or 0 end
                if key == "glowColor" then ovUI.glowColorDB.glowColor = value or { ACCENT_R, ACCENT_G, ACCENT_B, 1 } end
                for _, widget in pairs(ovUI.widgets) do
                    if widget._syncDBKey == key and widget.Refresh then widget.Refresh() end
                end
            end
            RefreshCDM()
            C_Timer.After(0.05, RefreshPreview)
            return true
        end,
    }
    for _, proxy in ipairs({ ui.proxyDB, ui.sizeDB, ui.glowColorDB }) do
        history.RegisterProxy(proxy, ui.state.containerDB, binding, nil, ui.state.parentRow)
    end
end

ShowOverridePanel = function(parentRow, containerKey, entry, entryIndex)
    if not overridePanel or not entry then return end

    local GUI = QUI and QUI.GUI
    if not GUI then return end

    local spellData = GetCDMSpellData()
    if not spellData then return end

    local spellID = entry.id
    if not spellID then
        overridePanel:Hide()
        return
    end

    local ui = EnsureOverrideState()
    ui.state.containerKey = containerKey
    ui.state.spellID = spellID
    ui.state.entry = entry
    ui.state.containerDB = GetContainerDB(containerKey)
    ui.state.parentRow = parentRow
    ui.state.entryIndex = entryIndex
    BindOverrideHistory(ui)

    local overrides = spellData:GetSpellOverride(containerKey, spellID) or {}
    ui.glowColorDB.glowColor = overrides.glowColor or { ACCENT_R, ACCENT_G, ACCENT_B, 1 }
    ui.sizeDB.sizeOverride = overrides.sizeOverride or 0
    ui.auraOnlyDB.auraOnly = entry.displayMode == "auraOnly"

    for _, widget in pairs(ui.widgets) do
        widget:Hide()
    end
    if ui.hint then ui.hint:Hide() end
    if ui.alertStatus then ui.alertStatus:Hide() end

    local titleLabel = ui.title
    if not titleLabel then
        titleLabel = overridePanel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        if SkinBase and SkinBase.SkinFontString then SkinBase.SkinFontString(titleLabel, { fontOnly = true, font = GetChromeFont(), outline = "" }) end
        titleLabel:SetPoint("TOPLEFT", overridePanel, "TOPLEFT", 8, -6)
        titleLabel:SetPoint("RIGHT", overridePanel, "RIGHT", -24, 0)
        titleLabel:SetJustifyH("LEFT")
        ui.title = titleLabel
    end
    titleLabel:SetText(GetEntryName(entry))
    titleLabel:SetTextColor(ACCENT_R, ACCENT_G, ACCENT_B, 1)
    titleLabel:Show()

    local sy = -24
    local function PlaceWidget(widget)
        widget:ClearAllPoints()
        widget:SetPoint("TOPLEFT", overridePanel, "TOPLEFT", 8, sy)
        widget:SetPoint("RIGHT", overridePanel, "RIGHT", -8, 0)
        if widget.Refresh then
            widget.Refresh()
        elseif widget.GetValue and widget.UpdateVisual then
            widget.UpdateVisual(widget.GetValue())
        elseif widget.UpdateVisual then
            widget.UpdateVisual()
        end
        widget:Show()
        sy = sy - FORM_ROW
    end

    PlaceWidget(GetOverrideWidget(GUI, "hidden"))
    PlaceWidget(GetOverrideWidget(GUI, "glow"))
    PlaceWidget(GetOverrideWidget(GUI, "proc"))
    PlaceWidget(GetOverrideWidget(GUI, "glowColor"))

    local cType = ResolveContainerType(containerKey)
    if cType == "auraBar" then
        local containerDB = ui.state.containerDB
        if containerDB then
            if type(containerDB.colorOverrides) ~= "table" then
                containerDB.colorOverrides = {}
            end
            local existingColor = containerDB.colorOverrides[spellID]
            ui.barColorDB.barColor = existingColor or (containerDB.barColor and {unpack(containerDB.barColor)}) or { ACCENT_R, ACCENT_G, ACCENT_B, 1 }
            ui.barColorToggleDB.barColorOverride = existingColor ~= nil
            PlaceWidget(GetOverrideWidget(GUI, "barColorToggle"))
            PlaceWidget(GetOverrideWidget(GUI, "barColor"))
        end
    end

    PlaceWidget(GetOverrideWidget(GUI, "duration"))

    if cType == "cooldown" then
        PlaceWidget(GetOverrideWidget(GUI, "desat"))
    end

    PlaceWidget(GetOverrideWidget(GUI, "size"))

    local containerDB = ui.state.containerDB
    if ns.CDMTalentConditions and ns.CDMTalentConditions.Supports(containerKey, containerDB, entry) then
        PlaceWidget(GetOverrideWidget(GUI, "talents"))
    end
    if ns.CDMShared
        and ns.CDMShared.ShouldShowItemDisplayModeRow
        and ns.CDMShared.ShouldShowItemDisplayModeRow(entry, containerKey, containerDB) then

        PlaceWidget(GetOverrideWidget(GUI, "auraOnly"))

        local itemID = entry.id
        if spellData.HasResolvableAuraForItem
            and not spellData:HasResolvableAuraForItem(itemID) then
            local hint = ui.hint
            if not hint then
                hint = overridePanel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
                hint:SetJustifyH("LEFT")
                hint:SetText(ns.L["Aura will be detected the first time you use this item."])
                hint:SetTextColor(1, 1, 1, 0.55)
                ui.hint = hint
            end
            hint:ClearAllPoints()
            hint:SetPoint("TOPLEFT", overridePanel, "TOPLEFT", 8, sy + 4)
            hint:SetPoint("RIGHT", overridePanel, "RIGHT", -8, 0)
            hint:Show()
            sy = sy - 14
        end
    end

    local alertHeader = ui.alertHeader
    if not alertHeader then
        alertHeader = overridePanel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        if SkinBase and SkinBase.SkinFontString then SkinBase.SkinFontString(alertHeader, { fontOnly = true, font = GetChromeFont(), outline = "" }) end
        alertHeader:SetTextColor(ACCENT_R, ACCENT_G, ACCENT_B, 1)
        ui.alertHeader = alertHeader
    end
    alertHeader:ClearAllPoints()
    alertHeader:SetPoint("TOPLEFT", overridePanel, "TOPLEFT", 8, sy + 2)
    alertHeader:SetPoint("RIGHT", overridePanel, "RIGHT", -8, 0)
    alertHeader:SetText(ns.L["Alerts"])
    alertHeader:Show()
    sy = sy - 22

    local alertOptions = (entry.kind == "aura" or GetContainerImpliedKind(containerKey) == "aura"
        or (entry.displayMode == "auraOnly" and Shared and Shared.ShouldShowItemDisplayModeRow
            and Shared.ShouldShowItemDisplayModeRow(entry, containerKey, containerDB)))
        and AURA_ALERT_EVENT_OPTIONS or COOLDOWN_ALERT_EVENT_OPTIONS
    local selectedEvent = ui.alertDB.event
    local eventValid = false
    for i = 1, #alertOptions do
        if alertOptions[i].value == selectedEvent then eventValid = true break end
    end
    if not eventValid then selectedEvent = alertOptions[1].value end
    LoadAlertEditor(ui, selectedEvent)
    local eventWidget = GetOverrideWidget(GUI, "alertEvent")
    if eventWidget.SetOptions then eventWidget:SetOptions(alertOptions) end
    PlaceWidget(eventWidget)
    PlaceWidget(GetOverrideWidget(GUI, "alertEnabled"))
    PlaceWidget(GetOverrideWidget(GUI, "alertMode"))
    if ui.alertDB.mode == "tts" then
        PlaceWidget(GetOverrideWidget(GUI, "alertText"))
    else
        local soundWidget = GetOverrideWidget(GUI, "alertSound")
        if soundWidget.SetOptions then soundWidget:SetOptions(GetAlertSoundOptions()) end
        PlaceWidget(soundWidget)
    end
    PlaceWidget(GetOverrideWidget(GUI, "alertPreview"))

    local status = ns.CDMAlerts and ns.CDMAlerts.GetNativeSoundStatus
        and ns.CDMAlerts.GetNativeSoundStatus(containerKey, entry, selectedEvent)
    if status then
        if not ui.alertStatus then
            ui.alertStatus = overridePanel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            ui.alertStatus:SetJustifyH("LEFT")
            ui.alertStatus:SetTextColor(1, 0.8, 0.35)
        end
        ui.alertStatus:ClearAllPoints()
        ui.alertStatus:SetPoint("TOPLEFT", overridePanel, "TOPLEFT", 8, sy)
        ui.alertStatus:SetPoint("RIGHT", overridePanel, "RIGHT", -8, 0)
        ui.alertStatus:SetText(status)
        ui.alertStatus:Show()
        sy = sy - ui.alertStatus:GetStringHeight() - 8
    end

    local totalHeight = math_abs(sy) + 32
    overridePanel:SetHeight(totalHeight)

    overridePanel:ClearAllPoints()
    overridePanel:SetWidth(360)
    overridePanel:SetClampedToScreen(true)

    local uiScale = UIParent:GetEffectiveScale()
    local cursorX, cursorY = GetCursorPosition()
    overridePanel:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT",
        cursorX / uiScale, cursorY / uiScale)
    overridePanel:Show()

    return totalHeight + 4
end

HideOverridePanel = function(clearState)
    if overridePanel then
        overridePanel:Hide()
    end
    if clearState then
        expandedOverride = nil
    end
end

local function GetAllTabKeys()
    if ns.CDMContainers and ns.CDMContainers.GetContainers then
        local all = ns.CDMContainers.GetContainers()
        local keys = {}
        for _, entry in ipairs(all) do
            keys[#keys + 1] = entry.key
        end
        return keys
    end
    return CONTAINER_ORDER
end

local function GetContainerLabel(containerKey)
    if CONTAINER_LABELS[containerKey] then return CONTAINER_LABELS[containerKey] end

    if Shared and Shared.GetBuiltinContainerLabel then
        local label = Shared.GetBuiltinContainerLabel(containerKey)
        if label then return label end
    end

    local db = GetContainerDB(containerKey)
    if db and db.name then
        return db.name
    end
    return containerKey
end

local function IsBuiltInContainer(containerKey)
    if Shared and Shared.IsBuiltinContainerKey then
        return Shared.IsBuiltinContainerKey(containerKey)
    end
    return CONTAINER_LABELS[containerKey] ~= nil
end

local entryListScroll = nil
local entryListContent = nil

local dragState = {
    active = false,
    fromIndex = nil,
    fromCell = nil,
    fromRowNum = nil,
    fromSpecKey = nil,
}

local StopDrag

local function BuildEntryListSection(parent)
    local container = CreateBackdropFrame(parent)
    local _elsBR, _elsBG, _elsBB = GetChromeBgSubpanel()
    local _elsBdR, _elsBdG, _elsBdB = GetChromeBorder()
    SetSimpleBackdrop(container, _elsBR, _elsBG, _elsBB, 1, _elsBdR, _elsBdG, _elsBdB, 1)

    local title = container:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    if SkinBase and SkinBase.SkinFontString then SkinBase.SkinFontString(title, { fontOnly = true, font = GetChromeFont(), outline = "" }) end
    title:SetPoint("TOPLEFT", 8, -6)
    title:SetText(ns.L["Spell List"])
    title:SetTextColor(1, 1, 1, 0.6)

    searchBox = CreateSearchBox(container, 200, ns.L["Filter spells..."])
    searchBox:SetPoint("TOPRIGHT", container, "TOPRIGHT", -8, -4)

    local scrollF, content = CreateScrollArea(container, 10, 10)
    scrollF:SetPoint("TOPLEFT", 4, -28)
    scrollF:SetPoint("BOTTOMRIGHT", container, "BOTTOMRIGHT", -4, 4)

    entryListScroll = scrollF
    entryListContent = content

    scrollF:EnableMouse(true)
    scrollF:SetScript("OnMouseUp", function(_, button)
        if button == "LeftButton" and dragState.active then
            StopDrag()
        end
    end)
    container._scrollFrame = scrollF
    container._content = content

    return container
end

local _trackedSpellSets = {}
local function InvalidateTrackedSpellSets()
    _trackedSpellSets = {}
end

local function GetTrackedSpellSet(family)
    if family ~= "cooldown" and family ~= "aura" and family ~= "auraBar" then
        return nil
    end
    local cacheKey = (family == "auraBar") and "aura" or family
    local cached = _trackedSpellSets[cacheKey]
    if cached then return cached end

    local catalog = ns.CDMCatalog
    if not (catalog and catalog.GetTrackedCategorySet and catalog.GetCooldownInfo) then
        return nil
    end

    local categories
    if cacheKey == "cooldown" then
        categories = { 0, 1 }
    else
        categories = { 2, 3 }
    end

    local set = {}
    local hasData = false
    for _, cat in ipairs(categories) do
        local ids = catalog.GetTrackedCategorySet(cat, true)
        if type(ids) == "table" then
            for _, cdID in ipairs(ids) do
                local info = catalog.GetCooldownInfo(cdID)
                if info then
                    hasData = true
                    if info.spellID then set[info.spellID] = true end
                    if info.overrideSpellID then set[info.overrideSpellID] = true end
                    if info.overrideTooltipSpellID then set[info.overrideTooltipSpellID] = true end
                    if type(info.linkedSpellIDs) == "table" then
                        for _, lid in ipairs(info.linkedSpellIDs) do
                            if lid then set[lid] = true end
                        end
                    end
                end
            end
        end
    end

    if not hasData then return nil end
    _trackedSpellSets[cacheKey] = set
    return set
end

IsEntryRegisteredInBlizzCDM = function(entry)
    if not entry then return true end
    local etype = entry.type or ResolveEntryType(entry)
    if etype ~= "spell" then return true end
    if entry.source ~= BLIZZARD_CDM_ENTRY_SOURCE then return true end
    local id = tonumber(entry.id) or tonumber(entry.spellID)
    if not id then return true end
    local spellData = GetCDMSpellData()
    if not spellData then return true end
    local family = activeContainer and ResolveContainerType(activeContainer) or nil
    if family ~= "cooldown" and family ~= "aura" and family ~= "auraBar" then
        return true
    end
    if type(spellData.IsSpellInCDMCategory) == "function"
       and not spellData:IsSpellInCDMCategory(id, family) then
        return true
    end
    local trackedSet = GetTrackedSpellSet(family)
    if not trackedSet then return true end
    return trackedSet[id] == true
end

local function CreateGridCellBase(parent)
    local cell = CreateFrame("Button", nil, parent, "BackdropTemplate")
    cell:SetSize(GRID_CELL_SIZE, GRID_CELL_SIZE)

    local _gcBdR, _gcBdG, _gcBdB = GetChromeBorder()
    cell._quiSquareChrome = true
    SetSimpleBackdrop(cell, 0, 0, 0, 0, _gcBdR, _gcBdG, _gcBdB, 0.5)

    cell._icon = cell:CreateTexture(nil, "ARTWORK")
    cell._icon:SetSize(GRID_ICON_SIZE, GRID_ICON_SIZE)
    cell._icon:SetPoint("CENTER")
    cell._icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

    cell._warnBadge = cell:CreateTexture(nil, "OVERLAY")
    cell._warnBadge:SetSize(12, 12)
    cell._warnBadge:SetPoint("TOPRIGHT", cell, "TOPRIGHT", -1, -1)
    cell._warnBadge:SetColorTexture(0.95, 0.15, 0.15, 1)
    cell._warnBadge:Hide()
    cell._warnBadgeText = cell:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    if SkinBase and SkinBase.SkinFontString then SkinBase.SkinFontString(cell._warnBadgeText, { fontOnly = true, font = GetChromeFont(), outline = "" }) end
    cell._warnBadgeText:SetPoint("CENTER", cell._warnBadge, "CENTER", 0, 0)
    cell._warnBadgeText:SetText("!")
    cell._warnBadgeText:SetTextColor(1, 1, 1, 1)
    cell._warnBadgeText:Hide()

    cell._highlight = cell:CreateTexture(nil, "HIGHLIGHT")
    cell._highlight:SetAllPoints()
    cell._highlight:SetColorTexture(ACCENT_R, ACCENT_G, ACCENT_B, 0.15)

    return cell
end

local function GetOrCreateEntryCell(index)
    if entryCells[index] then return entryCells[index] end

    local cell = CreateGridCellBase(entryListContent)
    cell:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    cell:RegisterForDrag("LeftButton")

    cell:SetScript("OnEnter", function(self)
        if not self._entry then return end
        if dragState.active then return end
        if self._isMissingFromCDM then
            self:SetBackdropBorderColor(1, 0.35, 0.35, 1)
        else
            self:SetBackdropBorderColor(ACCENT_R, ACCENT_G, ACCENT_B, 0.8)
        end
        QUI.GUI.Tooltip:Show(self, function(tip)
            local name = GetEntryName(self._entry)
            tip:AddLine(name, 1, 1, 1)
            local entryID = type(self._entry) == "table"
                and (tonumber(self._entry.id) or tonumber(self._entry.spellID))
                or nil
            if entryID then
                tip:AddLine(ns.L["ID: "] .. tostring(entryID), 0.5, 0.5, 0.5)
            end
            if type(self._entry) == "table" and self._entry._legacySpellbookSlot ~= nil then
                tip:AddLine(ns.L["Legacy data — may need review"], 0.95, 0.6, 0.2)
            end
            if self._isUnknownToPlayer then
                tip:AddLine(ns.L["Dormant — not learned on this character"], 0.9, 0.6, 0.2)
                tip:AddLine(ns.L["Hidden on the bar; kept in your list"], 0.5, 0.5, 0.5)
            elseif not IsEntryRegisteredInBlizzCDM(self._entry) then
                tip:AddLine(ns.L["Not added to /cdm"], 0.95, 0.6, 0.2)
            end
            local entry = self._entry
            if entry.talentConditions ~= nil and ns.CDMTalentConditions
                and ns.CDMTalentConditions.ForEntry(activeContainer, entry) ~= nil then
                if MeetsTalentConditions(entry) then
                    tip:AddLine(ns.L["Talent conditions met."], 0.5, 1, 0.65)
                else
                    tip:AddLine(ns.L["Hidden by talent conditions."], 1, 0.7, 0.35)
                end
            end
            local srcSpec = type(entry) == "table"
                and (entry._sourceSpecID or tonumber(entry._renderSpecKey))
                or nil
            if type(srcSpec) == "number" and GetSpecializationInfoByID then
                local _, specName, _, _, _, classToken = GetSpecializationInfoByID(srcSpec)
                if specName then
                    local label = classToken and ("%s %s"):format(specName, classToken) or specName
                    tip:AddLine((ns.L["Source: %s"]):format(label), 0.6, 0.85, 1)
                end
            end
            if self._dragTooltipText then
                tip:AddLine(self._dragTooltipText, 0.5, 0.5, 0.5)
            end
            tip:AddLine(ns.L["Right-click for options"], 0.5, 0.5, 0.5)
        end, { anchor = "RIGHT" })
    end)
    cell:SetScript("OnLeave", function(self)
        if dragState.active then return end
        if self._isMissingFromCDM then
            self:SetBackdropBorderColor(1, 0.2, 0.2, 1)
        else
            local _r, _g, _b = GetChromeBorder()
            self:SetBackdropBorderColor(_r, _g, _b, 0.5)
        end
        QUI.GUI.Tooltip:Hide(false, self)
    end)

    entryCells[index] = cell
    return cell
end

local function GetOrCreateSectionHeader(index)
    if sectionHeaders[index] then return sectionHeaders[index] end

    local f = CreateFrame("Frame", nil, entryListContent)
    f:SetHeight(SECTION_HEADER_HEIGHT)
    local fBg = f:CreateTexture(nil, "BACKGROUND")
    fBg:SetAllPoints(f)
    fBg:SetColorTexture(0, 0, 0, 0)
    f._bg = fBg
    f.SetBackdropColor = function(self, r, g, b, a)
        if self._bg then self._bg:SetColorTexture(r, g, b, a or 1) end
    end

    f._label = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    if SkinBase and SkinBase.SkinFontString then SkinBase.SkinFontString(f._label, { fontOnly = true, font = GetChromeFont(), outline = "" }) end
    f._label:SetPoint("LEFT", 6, 0)
    f._label:SetJustifyH("LEFT")

    sectionHeaders[index] = f
    return f
end

local dropIndicator = nil

local function GetOrCreateDropIndicator()
    if dropIndicator then return dropIndicator end
    if not entryListContent then return nil end
    local line = entryListContent:CreateTexture(nil, "OVERLAY")
    line:SetWidth(2)
    line:SetHeight(GRID_CELL_SIZE)
    line:SetColorTexture(ACCENT_R, ACCENT_G, ACCENT_B, 0.9)
    line:Hide()
    dropIndicator = line
    return line
end

local function GetDropTarget()
    if not entryListContent then return nil, nil end
    local scale = entryListContent:GetEffectiveScale()
    local cursorX, cursorY = GetCursorPosition()
    cursorX = cursorX / scale
    cursorY = cursorY / scale

    for _, hdr in ipairs(sectionHeaders) do
        if hdr:IsShown() and hdr._rowNum and hdr:IsMouseOver() then
            return nil, hdr._rowNum, hdr, nil, true
        end
    end

    local bestIdx = nil
    local bestRow = nil
    local bestDist = math.huge
    local bestCell = nil
    local bestSide = nil
    for i, cell in ipairs(entryCells) do
        if cell:IsShown() and cell._entryIndex then
            local cl = cell:GetLeft()
            local ct = cell:GetTop()
            if cl and ct then
                local cx = cl + GRID_CELL_SIZE / 2
                local cy = ct - GRID_CELL_SIZE / 2
                local dist = (cursorX - cx) * (cursorX - cx) + (cursorY - cy) * (cursorY - cy)
                if dist < bestDist then
                    bestDist = dist
                    bestCell = cell
                    bestRow = cell._rowNum
                    if cursorX < cx then
                        bestIdx = cell._entryIndex
                        bestSide = "left"
                    else
                        bestIdx = cell._entryIndex + 1
                        bestSide = "right"
                    end
                end
            end
        end
    end
    return bestIdx, bestRow, bestCell, bestSide, false
end

local function UpdateDropIndicator()
    local indicator = GetOrCreateDropIndicator()
    if not indicator or not dragState.active then
        if indicator then indicator:Hide() end
        return
    end

    local targetIdx, targetRow, bestCell, bestSide, isHeaderDrop = GetDropTarget()

    if dragState._highlightedHeader and dragState._highlightedHeader ~= bestCell then
        local hdr = dragState._highlightedHeader
        if hdr:GetHeight() <= 18 then
            local _r, _g, _b = GetChromeBgPanel()
            hdr:SetBackdropColor(_r, _g, _b, 0.3)
        else
            hdr:SetBackdropColor(ACCENT_R * 0.1, ACCENT_G * 0.1, ACCENT_B * 0.1, 0.8)
        end
        dragState._highlightedHeader = nil
    end

    if isHeaderDrop and bestCell then
        indicator:ClearAllPoints()
        indicator:SetHeight(2)
        indicator:SetPoint("TOPLEFT", bestCell, "BOTTOMLEFT", 0, -1)
        indicator:SetPoint("TOPRIGHT", bestCell, "BOTTOMRIGHT", 0, -1)
        indicator:Show()
        bestCell:SetBackdropColor(ACCENT_R * 0.2, ACCENT_G * 0.2, ACCENT_B * 0.2, 0.9)
        dragState._highlightedHeader = bestCell
        return
    end

    if dragState._highlightedHeader then
        local hdr = dragState._highlightedHeader
        if hdr:GetHeight() <= 18 then
            local _r, _g, _b = GetChromeBgPanel()
            hdr:SetBackdropColor(_r, _g, _b, 0.3)
        else
            hdr:SetBackdropColor(ACCENT_R * 0.1, ACCENT_G * 0.1, ACCENT_B * 0.1, 0.8)
        end
        dragState._highlightedHeader = nil
    end

    if not targetIdx or not bestCell then
        indicator:Hide()
        return
    end

    if bestCell and dragState.fromSpecKey ~= bestCell._entrySpecKey then
        indicator:Hide()
        return
    end

    indicator:ClearAllPoints()
    indicator:SetWidth(2)
    indicator:SetHeight(GRID_CELL_SIZE)
    if bestSide == "right" then
        indicator:SetPoint("CENTER", bestCell, "RIGHT", 0, 0)
    else
        indicator:SetPoint("CENTER", bestCell, "LEFT", 0, 0)
    end
    indicator:Show()
end

local function StartDrag(cell, entryIndex, rowNum)
    if InCombatLockdown() then return end
    dragState.active = true
    dragState.fromIndex = entryIndex
    dragState.fromCell = cell
    dragState.fromRowNum = rowNum or nil
    dragState.fromSpecKey = cell and cell._entrySpecKey or nil
    cell:SetBackdropBorderColor(ACCENT_R, ACCENT_G, ACCENT_B, 1)
    for _, c in ipairs(entryCells) do
        if c ~= cell and c._highlight then
            c._highlight:Hide()
        end
    end

    if entryListContent then
        entryListContent:SetScript("OnUpdate", function()
            if not dragState.active then return end
            if not IsMouseButtonDown("LeftButton") then
                StopDrag()
                return
            end
            UpdateDropIndicator()
        end)
    end
end

StopDrag = function()
    if not dragState.active then return end
    local fromIdx = dragState.fromIndex
    local cell = dragState.fromCell
    local fromRowNum = dragState.fromRowNum

    if cell then
        local _r, _g, _b = GetChromeBorder()
        cell:SetBackdropBorderColor(_r, _g, _b, 0.5)
    end

    for _, c in ipairs(entryCells) do
        if c._highlight then
            c._highlight:Show()
        end
    end

    QUI.GUI.Tooltip:Hide(true)

    if dropIndicator then dropIndicator:Hide() end

    if entryListContent then
        entryListContent:SetScript("OnUpdate", nil)
    end

    local targetIdx, targetRow, targetCell = GetDropTarget()
    local fromSpecKey = dragState.fromSpecKey
    local targetSpecKey = targetCell and targetCell._entrySpecKey or nil

    local _stopHdrR, _stopHdrG, _stopHdrB = GetChromeBgPanel()
    for _, hdr in ipairs(sectionHeaders) do
        if hdr:IsShown() then
            if hdr:GetHeight() <= 18 then
                hdr:SetBackdropColor(_stopHdrR, _stopHdrG, _stopHdrB, 0.3)
            else
                hdr:SetBackdropColor(ACCENT_R * 0.1, ACCENT_G * 0.1, ACCENT_B * 0.1, 0.8)
            end
        end
    end
    dragState._highlightedHeader = nil

    dragState.active = false
    dragState.fromIndex = nil
    dragState.fromCell = nil
    dragState.fromRowNum = nil
    dragState.fromSpecKey = nil

    if not fromIdx then return end
    if not targetIdx and not targetRow then return end

    local spellData = GetCDMSpellData()
    if not spellData or not activeContainer then return end

    if fromSpecKey ~= targetSpecKey then
        if UIErrorsFrame then UIErrorsFrame:AddMessage(ns.L["Can only reorder within the same source spec"], 1.0, 0.3, 0.3, 1.0, 3); UIErrorsFrame:SetFrameStrata("TOOLTIP") end
        return
    end

    local isCooldown = (ResolveContainerType(activeContainer) == "cooldown")
    local crossRow = isCooldown and targetRow and fromRowNum and targetRow ~= fromRowNum

    if crossRow then
        local db = GetContainerDB(activeContainer)
        if not db then return end

        local rd = db["row" .. targetRow]
        if rd and rd.iconCount then
            local _, rowCounts = CountCooldownRowUsage(db)
            local count = rowCounts[targetRow] or 0
            if count >= rd.iconCount then
                if UIErrorsFrame then UIErrorsFrame:AddMessage(string.format(ns.L["Row %1$d is full (%2$d/%3$d)"], targetRow, rd.iconCount, rd.iconCount), 1.0, 0.3, 0.3, 1.0, 3); UIErrorsFrame:SetFrameStrata("TOOLTIP") end
                return
            end
        end

        spellData:SetEntryRow(activeContainer, fromIdx, targetRow)
        if targetIdx then
            local adjustedTarget = targetIdx
            if targetIdx > fromIdx then
                adjustedTarget = targetIdx - 1
            end
            if adjustedTarget ~= fromIdx then
                spellData:ReorderEntry(activeContainer, fromIdx, adjustedTarget, fromSpecKey)
            end
        end
        C_Timer.After(0.02, function()
            RefreshCDM()
            RefreshEntryList()
            RefreshPreview()
        end)
    else
        if not targetIdx or targetIdx == fromIdx or targetIdx == fromIdx + 1 then
            return
        end

        local adjustedTarget = targetIdx
        if targetIdx > fromIdx then
            adjustedTarget = targetIdx - 1
        end

        spellData:ReorderEntry(activeContainer, fromIdx, adjustedTarget, fromSpecKey)
        C_Timer.After(0.02, function()
            RefreshCDM()
            RefreshEntryList()
            RefreshPreview()
        end)
    end
end

local function ClearSpecTrackerEntries(containerKey)
    local globalDB = ns.Addon and ns.Addon.db and ns.Addon.db.global
    local specTrackerSpells = globalDB and globalDB.ncdm and globalDB.ncdm.specTrackerSpells
    local byContainer = specTrackerSpells and specTrackerSpells[containerKey]
    if type(byContainer) ~= "table" then return end

    for specKey in pairs(byContainer) do
        byContainer[specKey] = {}
    end
end

local function ClearActiveContainerEntries()
    if InCombatLockdown() or not activeContainer then return false end

    local db = GetContainerDB(activeContainer)
    if not db then return false end

    expandedOverride = nil
    db.ownedSpells = {}
    if db.entries ~= nil then
        db.entries = {}
    end
    db.dormantSpells = {}
    db.removedSpells = {}
    ClearSpecTrackerEntries(activeContainer)
    NotifyComposerEntriesChanged(true)
    return true
end

local talentEditor

local function CurrentTalentEditor()
    local panel = talentEditor
    if not panel or not panel.entry then return end
    if (activeContainer and panel.key ~= activeContainer)
        or not GetCDMSpellData():IsTalentConditionTarget(panel.key, panel.index, panel.entry) then
        panel:Hide()
        return
    end
    return panel
end

local function TalentLabel(id)
    local name = Sources and Sources.QuerySpellName and Sources.QuerySpellName(id)
    if issecretvalue and issecretvalue(name) then name = nil end
    return name and (name .. " (" .. id .. ")") or string.format(ns.L["Spell #%s"], id)
end

local function BuildTalentEditor()
    local GUI = QUI.GUI
    local panel = CreateFrame("Frame", "QUI_CDMTalentEditor", UIParent, "BackdropTemplate")
    panel:SetSize(428, 366)
    panel:SetPoint("CENTER")
    panel:SetClampedToScreen(true)
    panel:SetFrameStrata("FULLSCREEN_DIALOG")
    panel:SetFrameLevel(500)
    panel:EnableMouse(true)
    local r, g, b = GetChromeBgPanel()
    SetSimpleBackdrop(panel, r, g, b, 0.99, ACCENT_R, ACCENT_G, ACCENT_B, 0.8)
    tinsert(UISpecialFrames, "QUI_CDMTalentEditor")

    local function Label(parent, y, right)
        local fs = parent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        if SkinBase and SkinBase.SkinFontString then
            SkinBase.SkinFontString(fs, { fontOnly = true, font = GetChromeFont(), outline = "" })
        end
        fs:SetPoint("TOPLEFT", parent, "TOPLEFT", 12, y)
        fs:SetPoint("RIGHT", parent, "RIGHT", -right, 0)
        fs:SetJustifyH("LEFT")
        fs:SetTextColor(1, 1, 1)
        return fs
    end

    panel.title = Label(panel, -12, 12)
    panel.title:SetWordWrap(false)
    panel.title:SetTextColor(ACCENT_R, ACCENT_G, ACCENT_B)
    Label(panel, -36, 12):SetText(ns.L["Show this icon and play its alerts only when all required talents are selected and all excluded talents are absent."])
    local picker = GUI:CreateFormDropdown(panel, nil, {}, "talent", { _quiTransientOptionsProxy = true }, nil, nil, {
        searchable = true, placeholder = ns.L["Search talents by name or spell ID"],
    })
    picker:SetPoint("TOPLEFT", 12, -70)
    picker:SetWidth(404)
    panel.picker = picker
    local scroll, content = CreateScrollArea(panel, 404, 136)
    scroll:SetPoint("TOPLEFT", 12, -144)
    panel.status = Label(panel, -290, 12)
    local rows = {}

    local function UpdatePicker()
        local states, visible = ns.CDMTalentConditions.GetStates()
        if states == panel.states then return end
        panel.states = states or {}
        local options = {}
        for id in pairs(visible or {}) do
            local selected = panel.states[id]
            options[#options + 1] = { value = id, text = TalentLabel(id) .. (selected and ("  • " .. ns.L["Selected"]) or "") }
        end
        table.sort(options, function(a, b) return a.text < b.text end)
        -- SetOptions updates the button, but an expanded search menu owns
        -- its own rows. Close that menu when replacing its backing list.
        picker:Hide()
        if not (visible and visible[picker.GetValue()]) then picker:SetValue(nil, true) end
        picker:SetOptions(options)
        picker:Show()
    end

    local function Redraw()
        UpdatePicker()
        for _, row in ipairs(rows) do row:Hide() end
        local draft = panel.draft
        local matches, problem = ns.CDMTalentConditions.Check(draft)
        if panel.malformed then problem = "invalid" end
        local ids = {}
        if problem ~= "invalid" then
            for id in pairs(draft) do ids[#ids + 1] = id end
            table.sort(ids)
        end
        for i, id in ipairs(ids) do
            local row = rows[i]
            if not row then
                row = CreateFrame("Frame", nil, content)
                row:SetPoint("TOPLEFT", 0, -(i - 1) * 27)
                row:SetSize(390, 27)
                row.label = Label(row, -6, 90)
                row.label:SetWordWrap(false)
                local remove = GUI:CreateButton(row, ns.L["Remove"], 80, 22, function()
                    panel.draft[row.id] = nil
                    Redraw()
                end)
                remove:SetPoint("TOPRIGHT")
                rows[i] = row
            end
            row.id = id
            local prefix = draft[id] and ns.L["Require"] or ns.L["Exclude"]
            row.label:SetText(prefix .. "  " .. TalentLabel(id))
            if panel.states[id] == draft[id] then
                row.label:SetTextColor(0.5, 1, 0.65)
            else
                row.label:SetTextColor(1, 0.7, 0.35)
            end
            row:Show()
        end
        content:SetHeight(math_max(1, #ids * 27))
        content._updateScroll()
        local message
        if problem == "invalid" then
            message = ns.L["Invalid talent conditions. Clear them to start again."]
        elseif problem == "choice" then
            message = ns.L["Only one talent from a choice node can be required."]
        elseif problem == "unknown" or not next(panel.states) then
            message = ns.L["Talent data unavailable. Affected icons stay hidden until their talents can be checked."]
        elseif #ids == 0 then
            message = ns.L["No talent conditions."]
        else
            message = matches and ns.L["Talent conditions met."] or ns.L["Hidden by talent conditions."]
        end
        panel.status:SetText(message)
        panel.save:SetEnabled(not problem)
    end

    local function Add(required)
        UpdatePicker()
        local id = picker.GetValue()
        if not id or panel.states[id] == nil then
            panel.status:SetText(ns.L["Select a talent first."])
        elseif panel.draft[id] ~= nil then
            panel.status:SetText(ns.L["This talent already has a condition. Remove it first."])
        else
            panel.draft[id] = required
            Redraw()
        end
    end

    GUI:CreateButton(panel, ns.L["Require"], 198, 24, function() Add(true) end):SetPoint("TOPLEFT", 12, -108)
    GUI:CreateButton(panel, ns.L["Exclude"], 198, 24, function() Add(false) end):SetPoint("TOPRIGHT", -12, -108)
    GUI:CreateButton(panel, ns.L["Clear All"], 108, 24, function()
        panel.malformed = false
        panel.draft = {}
        Redraw()
    end):SetPoint("BOTTOMLEFT", 12, 12)
    GUI:CreateButton(panel, ns.L["Cancel"], 100, 24, function() panel:Hide() end):SetPoint("BOTTOMRIGHT", -120, 12)
    panel.save = GUI:CreateButton(panel, ns.L["Save"], 100, 24, function()
        if not InCombatLockdown() and GetCDMSpellData():SetTalentConditions(
            panel.key, panel.index, panel.entry, panel.draft) then
            panel:Hide()
            RefreshEntryList()
            RefreshPreview()
        else
            panel.status:SetText(ns.L["Could not save. Reopen this icon outside combat."])
        end
    end, "primary")
    panel.save:SetPoint("BOTTOMRIGHT", -12, 12)
    panel.Redraw = Redraw
    panel.scroll = scroll
    panel:SetScript("OnHide", function()
        panel.entry, panel.draft, panel.states = nil, nil, nil
    end)
    return panel
end

function ns.CDMComposer.ShowTalentConditions(key, entry, index)
    if InCombatLockdown() or not ns.CDMTalentConditions.Supports(key, GetContainerDB(key), entry) then return end
    HideOverridePanel(true)
    talentEditor = talentEditor or BuildTalentEditor()
    local panel = talentEditor
    panel.key, panel.entry, panel.index = key, entry, index
    panel.title:SetText(ns.L["Talent Conditions"] .. "  —  " .. GetEntryName(entry))
    panel.picker:SetValue(nil, true)
    panel.malformed = entry.talentConditions ~= nil and type(entry.talentConditions) ~= "table"
    panel.draft = type(entry.talentConditions) == "table" and CopyTable(entry.talentConditions) or {}
    panel.Redraw()
    panel.scroll._resetScroll()
    panel:Show()
end

local function ShowEntryContextMenu(anchorCell, entry, entryIndex)
    if _G.QUI_EntryContextMenu then
        _G.QUI_EntryContextMenu:Hide()
    end

    local spellData = GetCDMSpellData()
    if not spellData then return end

    local isCooldown = (ResolveContainerType(activeContainer) == "cooldown")
    local db = GetContainerDB(activeContainer)
    if not db then return end

    local items = {}
    items[#items + 1] = { label = ns.L["Settings"], color = { ACCENT_R, ACCENT_G, ACCENT_B }, action = function()
        if expandedOverride == entry.id then
            HideOverridePanel(true)
        else
            expandedOverride = entry.id
            if not overridePanel then
                BuildOverridePanel(entryListContent)
            end
            ShowOverridePanel(anchorCell, activeContainer, entry, entryIndex)
        end
    end }

    if ns.CDMTalentConditions and ns.CDMTalentConditions.Supports(activeContainer, db, entry) then
        items[#items + 1] = { label = ns.L["Talent Conditions"], action = function()
            ns.CDMComposer.ShowTalentConditions(activeContainer, entry, entryIndex)
        end }
    end

    if isCooldown then
        local activeRowNums, rowCounts, rowMax = CountCooldownRowUsage(db)
        if #activeRowNums > 1 then
            local curRow = entry.row or activeRowNums[1]
            for _, rn in ipairs(activeRowNums) do
                if rn ~= curRow then
                    local isFull = rowMax[rn] and rowCounts[rn] and rowCounts[rn] >= rowMax[rn]
                    local lbl = string.format(ns.L["Move to Row %d"], rn)
                    if isFull then
                        lbl = lbl .. "  " .. ns.L["(Full)"]
                    end
                    items[#items + 1] = {
                        label = lbl,
                        color = isFull and { 0.4, 0.4, 0.4 } or { ACCENT_R, ACCENT_G, ACCENT_B },
                        action = isFull and function() if UIErrorsFrame then UIErrorsFrame:AddMessage(string.format(ns.L["Row %1$d is full (%2$d/%3$d)"], rn, rowMax[rn], rowMax[rn]), 1.0, 0.3, 0.3, 1.0, 3); UIErrorsFrame:SetFrameStrata("TOOLTIP") end end or function()
                            if InCombatLockdown() then return end
                            spellData:SetEntryRow(activeContainer, entryIndex, rn)
                            C_Timer.After(0.02, function()
                                RefreshCDM()
                                RefreshEntryList()
                                RefreshPreview()
                            end)
                        end,
                    }
                end
            end
        end
    end

    local containerType = ResolveContainerType(activeContainer)
    local SPELL_SIBLING_TYPES = {
        cooldown = { cooldown = true },
        aura     = { aura = true, auraBar = true },
        auraBar  = { aura = true, auraBar = true },
    }
    local ITEM_SIBLING_TYPES = {
        cooldown = { cooldown = true, aura = true, auraBar = true, customBar = true },
        aura     = { cooldown = true, aura = true, auraBar = true, customBar = true },
        auraBar  = { cooldown = true, aura = true, auraBar = true, customBar = true },
        customBar = { cooldown = true, aura = true, auraBar = true, customBar = true },
    }
    local entryIsItem = entry and (entry.type == "item"
        or entry.type == "trinket" or entry.type == "slot")
    local siblings = entryIsItem
        and (ITEM_SIBLING_TYPES[containerType] or {})
        or (SPELL_SIBLING_TYPES[containerType] or {})
    local allTabKeys = GetAllTabKeys()
    for _, key in ipairs(allTabKeys) do
        if key ~= activeContainer and siblings[ResolveContainerType(key)] then
            items[#items + 1] = { label = string.format(ns.L["Move to %s"], GetContainerLabel(key)), color = { ACCENT_R, ACCENT_G, ACCENT_B }, action = function()
                if InCombatLockdown() then return end
                spellData:MoveEntryBetweenContainers(activeContainer, key, entryIndex)
                C_Timer.After(0.02, function()
                    RefreshCDM()
                    RefreshEntryList()
                    RefreshAddList()
                    RefreshPreview()
                end)
            end }
        end
    end

    items[#items + 1] = { label = ns.L["Remove"], color = { 0.9, 0.3, 0.3 }, action = function()
        if InCombatLockdown() then return end
        local removeIndex = entryIndex
        local removeSpecKey = nil
        if db.containerType == "customBar" and db.specSpecific and type(entry) == "table" then
            removeIndex = entry._renderSpecIndex or entryIndex
            removeSpecKey = entry._renderSpecKey
        end
        spellData:RemoveEntry(activeContainer, removeIndex, removeSpecKey)
        C_Timer.After(0.02, function()
            RefreshCDM()
            RefreshEntryList()
            RefreshAddList()
            RefreshPreview()
        end)
    end }

    items[#items + 1] = { label = ns.L["Remove All Entries"], color = { 1.0, 0.2, 0.2 }, action = function()
        if ClearActiveContainerEntries() then
            C_Timer.After(0.02, function()
                RefreshEntryList()
                RefreshAddList()
                RefreshPreview()
            end)
        end
    end }

    local itemHeight = 24
    local menuWidth = 180
    local menuHeight = #items * itemHeight + 4

    local menu = _G.QUI_EntryContextMenu
    if not menu then
        menu = CreateFrame("Frame", "QUI_EntryContextMenu", UIParent, "BackdropTemplate")
        menu:SetFrameStrata("TOOLTIP")
        menu:SetFrameLevel(300)
        menu:EnableMouse(true)
        menu:SetClampedToScreen(true)
        menu._itemButtons = {}
        menu:SetScript("OnUpdate", function(self)
            if not self:IsMouseOver() and (IsMouseButtonDown("LeftButton") or IsMouseButtonDown("RightButton")) then
                self:Hide()
            end
        end)
    end
    menu:SetSize(menuWidth, menuHeight)
    local _ecmBR, _ecmBG, _ecmBB = GetChromeBgMain()
    local _ecmBdR, _ecmBdG, _ecmBdB = GetChromeBorder()
    SkinBase.ApplyPixelBackdrop(menu, 1, true, false, { _ecmBdR, _ecmBdG, _ecmBdB, 1 }, { _ecmBR, _ecmBG, _ecmBB, 0.98 })
    menu:ClearAllPoints()
    menu:SetPoint("TOPLEFT", anchorCell, "BOTTOMLEFT", 0, -2)

    for i, item in ipairs(items) do
        local btn = menu._itemButtons[i]
        if not btn then
            btn = CreateFrame("Button", nil, menu)
            local fs = btn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            if SkinBase and SkinBase.SkinFontString then SkinBase.SkinFontString(fs, { fontOnly = true, font = GetChromeFont(), outline = "" }) end
            fs:SetPoint("LEFT", 8, 0)
            btn._label = fs
            menu._itemButtons[i] = btn
        end
        btn:SetSize(menuWidth - 4, itemHeight)
        btn:ClearAllPoints()
        btn:SetPoint("TOPLEFT", 2, -(2 + (i - 1) * itemHeight))
        local label = btn._label
        label:SetText(item.label)
        local c = item.color or { 0.8, 0.8, 0.8 }
        label:SetTextColor(c[1], c[2], c[3], 1)
        btn:SetScript("OnClick", function()
            menu:Hide()
            if item.action then item.action() end
        end)
        btn:SetScript("OnEnter", function()
            label:SetTextColor(1, 1, 1, 1)
        end)
        btn:SetScript("OnLeave", function()
            label:SetTextColor(c[1], c[2], c[3], 1)
        end)
        btn:Show()
    end
    for i = #items + 1, #menu._itemButtons do
        menu._itemButtons[i]:Hide()
    end

    menu:Show()
end

RefreshEntryList = function()
    if not entryListContent or not activeContainer then return end

    if entryListContent:GetWidth() < GRID_CELL_STRIDE then
        if not entryListContent._quiWidthRetryPending
            and entryListContent:IsVisible() then
            entryListContent._quiWidthRetryPending = true
            C_Timer.After(0.05, function()
                entryListContent._quiWidthRetryPending = nil
                RefreshEntryList()
            end)
        end
        return
    end

    HideOverridePanel()
    CurrentTalentEditor()
    if _G.QUI_EntryContextMenu then _G.QUI_EntryContextMenu:Hide() end

    local db = GetContainerDB(activeContainer)
    if not db then return end

    RefreshActiveContainerDormancy()

    local isCustomBar = (db.containerType == "customBar")

    local entries
    if isCustomBar and db.specSpecific then
        entries = {}
        local globalDB = ns.Addon and ns.Addon.db and ns.Addon.db.global
        local byContainer = globalDB and globalDB.ncdm
            and globalDB.ncdm.specTrackerSpells
            and globalDB.ncdm.specTrackerSpells[activeContainer]
        if type(byContainer) == "table" then
            local specKeys = {}
            for k in pairs(byContainer) do specKeys[#specKeys + 1] = k end
            table.sort(specKeys)
            for _, specKey in ipairs(specKeys) do
                local list = byContainer[specKey]
                if type(list) == "table" then
                    for entryIndex, entry in ipairs(list) do
                        if type(entry) == "table" then
                            entry._renderSpecKey = specKey
                            entry._renderSpecIndex = entryIndex
                            entries[#entries + 1] = entry
                        end
                    end
                end
            end
        end
        if type(db.entries) == "table" then
            for entryIndex, entry in ipairs(db.entries) do
                if type(entry) == "table" then
                    entry._renderSpecKey = false
                    entry._renderSpecIndex = entryIndex
                    entries[#entries + 1] = entry
                end
            end
        end
    elseif isCustomBar then
        entries = db.entries
    else
        entries = db.ownedSpells
    end
    if type(entries) ~= "table" then entries = {} end

    local filterText = searchBox and searchBox:GetText() or ""
    local lowerFilter = Helpers.FoldSearchUTF8(filterText)
    local hasFilter = (filterText ~= "")

    local spellData = GetCDMSpellData()

    for _, cell in ipairs(entryCells) do
        cell:Hide()
        cell:ClearAllPoints()
    end
    for _, hdr in ipairs(sectionHeaders) do
        hdr:Hide()
        hdr:ClearAllPoints()
        hdr._rowNum = nil
    end

    local contentWidth = entryListContent:GetWidth()
    local cols = math_floor(contentWidth / GRID_CELL_STRIDE)
    if cols < 1 then cols = 1 end

    local sy = 0
    local cellIndex = 0
    local headerIndex = 0
    local colPos = 0

    local isCooldown = (ResolveContainerType(activeContainer) == "cooldown")

    local function FinishRow()
        if colPos > 0 then
            colPos = 0
            sy = sy - GRID_CELL_STRIDE
        end
    end

    local function PlaceCell(cell)
        cell:ClearAllPoints()
        cell:SetSize(GRID_CELL_SIZE, GRID_CELL_SIZE)
        cell:SetPoint("TOPLEFT", entryListContent, "TOPLEFT",
            colPos * GRID_CELL_STRIDE, sy)
        cell:Show()
        colPos = colPos + 1
        if colPos >= cols then
            colPos = 0
            sy = sy - GRID_CELL_STRIDE
        end
    end

    local function RenderSectionHeader(label, isEmpty, rowNum)
        FinishRow()
        headerIndex = headerIndex + 1
        local hdr = GetOrCreateSectionHeader(headerIndex)
        hdr:SetParent(entryListContent)
        hdr:ClearAllPoints()
        hdr:SetPoint("TOPLEFT", entryListContent, "TOPLEFT", 0, sy)
        hdr:SetPoint("RIGHT", entryListContent, "RIGHT", 0, 0)
        hdr:SetBackdropColor(ACCENT_R * 0.1, ACCENT_G * 0.1, ACCENT_B * 0.1, 0.8)
        hdr._label:SetText(label)
        hdr._rowNum = rowNum or nil
        if isEmpty then
            hdr._label:SetTextColor(1, 1, 1, 0.55)
        else
            hdr._label:SetTextColor(ACCENT_R, ACCENT_G, ACCENT_B, 1)
        end
        hdr:Show()
        sy = sy - SECTION_HEADER_HEIGHT
        colPos = 0
    end

    local function RenderEntryCell(entry, idx, rowNum)
        local entryName = GetEntryName(entry)
        if hasFilter and not string_find(Helpers.FoldSearchUTF8(entryName), lowerFilter, 1, true) then
            return
        end

        cellIndex = cellIndex + 1
        local cell = GetOrCreateEntryCell(cellIndex)
        cell:SetParent(entryListContent)
        cell._entry = entry
        cell._entryIndex = (isCustomBar and db.specSpecific and type(entry) == "table" and entry._renderSpecIndex) or idx
        cell._entrySpecKey = (isCustomBar and db.specSpecific and type(entry) == "table") and entry._renderSpecKey or nil
        cell._rowNum = rowNum or nil
        cell._isUnknownToPlayer = not IsEntryUsableOnCurrentPlayer(entry)
        if isCooldown then
            cell._dragTooltipText = ns.L["Drag to reorder or move between rows"]
        elseif isCustomBar and db.specSpecific and cell._entrySpecKey then
            cell._dragTooltipText = ns.L["Drag to reorder within this source spec"]
        else
            cell._dragTooltipText = ns.L["Drag to reorder"]
        end
        cell._isMissingFromCDM = (not cell._isUnknownToPlayer)
            and not IsEntryRegisteredInBlizzCDM(entry)

        cell._icon:SetTexture(GetEntryIcon(entry))
        local filtered = not MeetsTalentConditions(entry)
        cell._icon:SetDesaturated(cell._isUnknownToPlayer or filtered)
        if cell._isMissingFromCDM then
            cell._icon:SetVertexColor(1, 0.25, 0.25)
            cell:SetBackdropBorderColor(1, 0.2, 0.2, 1)
            if cell._warnBadge then cell._warnBadge:Show() end
            if cell._warnBadgeText then cell._warnBadgeText:Show() end
        else
            cell._icon:SetVertexColor(1, 1, 1)
            local _rEcBd, _gEcBd, _bEcBd = GetChromeBorder()
            cell:SetBackdropBorderColor(_rEcBd, _gEcBd, _bEcBd, 0.5)
            if cell._warnBadge then cell._warnBadge:Hide() end
            if cell._warnBadgeText then cell._warnBadgeText:Hide() end
        end
        cell._icon:Show()
        cell:SetAlpha((cell._isUnknownToPlayer or filtered) and 0.6 or 1)

        cell:SetScript("OnDragStart", function()
            StartDrag(cell, cell._entryIndex, rowNum)
        end)
        cell:SetScript("OnDragStop", function()
            StopDrag()
        end)

        cell:SetScript("OnClick", function(self, button)
            if button == "LeftButton" and dragState.active then
                StopDrag()
            elseif button == "RightButton" and self._entry then
                ShowEntryContextMenu(self, self._entry, self._entryIndex)
            end
        end)

        PlaceCell(cell)
    end

    local activeRowNums = {}
    local rowMax = {}
    local rowCounts = {}
    if isCooldown then
        for r = 1, 3 do
            local rd = db["row" .. r]
            if rd and rd.iconCount and rd.iconCount > 0 then
                activeRowNums[#activeRowNums + 1] = r
                rowMax[r] = rd.iconCount
                rowCounts[r] = 0
            end
        end
    end

    local rowEntries = {}
    local overflowEntries = {}
    local cooldownDormantEntries = {}
    local filteredEntries = {}
    if isCooldown and #activeRowNums > 0 then
        for i, entry in ipairs(entries) do
            if entry and IsEntryApplicableOnCurrentPlayer(entry) then
                if EntryCountsForCooldownRowCapacity(entry) then
                    local r = entry.row
                    r = FindCooldownRowWithRoom(activeRowNums, rowCounts, rowMax, r)

                    if r and rowCounts[r] and rowCounts[r] < rowMax[r] then
                        if not rowEntries[r] then rowEntries[r] = {} end
                        rowEntries[r][#rowEntries[r] + 1] = { entry = entry, idx = i }
                        rowCounts[r] = rowCounts[r] + 1
                    else
                        overflowEntries[#overflowEntries + 1] = { entry = entry, idx = i }
                    end
                elseif IsEntryUsableOnCurrentPlayer(entry) then
                    filteredEntries[#filteredEntries + 1] = { entry = entry, idx = i }
                else
                    cooldownDormantEntries[#cooldownDormantEntries + 1] = { entry = entry, idx = i }
                end
            end
        end
    end

    if isCooldown and #activeRowNums > 0 then
        for _, rowNum in ipairs(activeRowNums) do
            local rowItems = rowEntries[rowNum]
            local count = rowItems and #rowItems or 0
            local rd = db["row" .. rowNum]
            local maxCount = rd and rd.iconCount or 0
            local isFull = count >= maxCount
            local headerLabel = string.format(ns.L["Row %1$d  (%2$d/%3$d)"], rowNum, count, maxCount)
            if isFull and count > 0 then
                headerLabel = headerLabel .. "  |cffff4d4d" .. ns.L["Full"] .. "|r"
            end
            RenderSectionHeader(headerLabel, count == 0, rowNum)
            if count == 0 then
                headerIndex = headerIndex + 1
                local hdr = GetOrCreateSectionHeader(headerIndex)
                hdr:SetParent(entryListContent)
                hdr:ClearAllPoints()
                hdr:SetPoint("TOPLEFT", entryListContent, "TOPLEFT", 0, sy)
                hdr:SetPoint("RIGHT", entryListContent, "RIGHT", 0, 0)
                hdr:SetHeight(18)
                local _eHdrR, _eHdrG, _eHdrB = GetChromeBgPanel()
                hdr:SetBackdropColor(_eHdrR, _eHdrG, _eHdrB, 0.3)
                hdr._label:SetText("  " .. ns.L["(empty — drag or right-click icons to move between rows)"])
                hdr._label:SetTextColor(1, 1, 1, 0.45)
                hdr._rowNum = rowNum
                hdr:Show()
                sy = sy - 18
            else
                for _, item in ipairs(rowItems) do
                    RenderEntryCell(item.entry, item.idx, rowNum)
                end
                FinishRow()
            end
        end
        if #overflowEntries > 0 then
            RenderSectionHeader(string.format(ns.L["Overflow  (%d over row limits)"], #overflowEntries), false)
            for _, item in ipairs(overflowEntries) do
                RenderEntryCell(item.entry, item.idx)
            end
            FinishRow()
        end
        if #filteredEntries > 0 then
            RenderSectionHeader(string.format(ns.L["Hidden by Talent Conditions (%d)"], #filteredEntries), false)
            for _, item in ipairs(filteredEntries) do
                RenderEntryCell(item.entry, item.idx)
            end
            FinishRow()
        end
        if #cooldownDormantEntries > 0 then
            RenderSectionHeader(
                string.format(ns.L["Dormant — Not Learned on This Character  (%d)"], #cooldownDormantEntries),
                false)
            for _, item in ipairs(cooldownDormantEntries) do
                RenderEntryCell(item.entry, item.idx)
            end
            FinishRow()
        end
    else
        local reverse = isCustomBar and (db.growDirection == "LEFT" or db.growDirection == "UP")

        local splitDormant = not (isCustomBar and db.specSpecific)
        local usableEntries, dormantEntries
        if splitDormant then
            usableEntries = {}
            dormantEntries = {}
            for i, entry in ipairs(entries) do
                if entry and IsEntryApplicableOnCurrentPlayer(entry) then
                    if IsEntryUsableOnCurrentPlayer(entry) then
                        usableEntries[#usableEntries + 1] = { entry = entry, idx = i }
                    else
                        dormantEntries[#dormantEntries + 1] = { entry = entry, idx = i }
                    end
                end
            end
        end

        if splitDormant then
            if reverse then
                for i = #usableEntries, 1, -1 do
                    local it = usableEntries[i]
                    RenderEntryCell(it.entry, it.idx)
                end
            else
                for _, it in ipairs(usableEntries) do
                    RenderEntryCell(it.entry, it.idx)
                end
            end
            FinishRow()

            if #dormantEntries > 0 then
                RenderSectionHeader(
                    string.format(ns.L["Dormant — Not Learned on This Character  (%d)"], #dormantEntries),
                    false)
                if reverse then
                    for i = #dormantEntries, 1, -1 do
                        local it = dormantEntries[i]
                        RenderEntryCell(it.entry, it.idx)
                    end
                else
                    for _, it in ipairs(dormantEntries) do
                        RenderEntryCell(it.entry, it.idx)
                    end
                end
                FinishRow()
            end
        else
            if reverse then
                for i = #entries, 1, -1 do
                    local entry = entries[i]
                    if entry and IsEntryApplicableOnCurrentPlayer(entry) then
                        RenderEntryCell(entry, i)
                    end
                end
            else
                for i, entry in ipairs(entries) do
                    if entry and IsEntryApplicableOnCurrentPlayer(entry) then
                        RenderEntryCell(entry, i)
                    end
                end
            end
            FinishRow()
        end
    end

    entryListContent:SetHeight(math_max(8, math_abs(sy) + 8))
    if entryListContent._updateScroll then
        entryListContent._updateScroll()
    end
end

local composerCDMRefreshPending = false
local function ScheduleComposerCDMRefresh(delay)
    if type(delay) ~= "number" or delay ~= delay or delay < 0
        or delay == math_huge or delay == -math_huge then
        delay = 0
    end
    if composerCDMRefreshPending then return end
    composerCDMRefreshPending = true
    C_Timer.After(delay, function()
        composerCDMRefreshPending = false
        InvalidateTrackedSpellSets()
        local composerVisible = composerFrame and composerFrame:IsShown()
        local previewVisible = previewFrame and previewFrame:IsShown()
        if composerVisible then
            RefreshEntryList()
            if RefreshAddList then
                RefreshAddList()
            end
        end
        if (composerVisible or previewVisible) and RefreshPreview then
            RefreshPreview()
        end
    end)
end

function ns.CDMComposer.IsTalentEditorOpen()
    return talentEditor and talentEditor.entry ~= nil
end

function ns.CDMComposer.RefreshTalentConditions(refreshRuntime)
    local panel = CurrentTalentEditor()
    if panel then panel.Redraw() end
    if refreshRuntime then ScheduleComposerCDMRefresh() end
end

local _CDM_SETTINGS_EVENT = "Cooldown" .. "ViewerSettings.OnDataChanged"
if EventRegistry and EventRegistry.RegisterCallback then
    EventRegistry:RegisterCallback(
        _CDM_SETTINGS_EVENT,
        ScheduleComposerCDMRefresh,
        "QUI_Composer")
end

local composerCDMEventFrame = CreateFrame("Frame")
composerCDMEventFrame:RegisterEvent("COOLDOWN_VIEWER_TABLE_HOTFIXED")
composerCDMEventFrame:RegisterEvent("PLAYER_SPECIALIZATION_CHANGED")
composerCDMEventFrame:RegisterEvent("SPELLS_CHANGED")
composerCDMEventFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
composerCDMEventFrame:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_SPECIALIZATION_CHANGED" or event == "SPELLS_CHANGED" then
        ScheduleComposerCDMRefresh(0.35)
    else
        ScheduleComposerCDMRefresh()
    end
end)

local addPanel = nil
local addListScroll = nil
local addListContent = nil
local addTabButtons = {}

local function BuildAddSection(parent)
    local container = CreateBackdropFrame(parent)
    local _asBR, _asBG, _asBB = GetChromeBgSubpanel()
    local _asBdR, _asBdG, _asBdB = GetChromeBorder()
    SetSimpleBackdrop(container, _asBR, _asBG, _asBB, 1, _asBdR, _asBdG, _asBdB, 1)

    local title = container:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    if SkinBase and SkinBase.SkinFontString then SkinBase.SkinFontString(title, { fontOnly = true, font = GetChromeFont(), outline = "" }) end
    title:SetPoint("TOPLEFT", 8, -6)
    title:SetText(ns.L["Add Entries"])
    title:SetTextColor(1, 1, 1, 0.6)

    local tabBar = CreateFrame("Frame", nil, container)
    tabBar:SetHeight(TAB_HEIGHT)
    tabBar:SetPoint("TOPLEFT", 8, -22)
    tabBar:SetPoint("RIGHT", container, "RIGHT", -8, 0)
    container._tabBar = tabBar

    addSearchBox = CreateSearchBox(container, 180, ns.L["Search to add..."])
    addSearchBox:SetPoint("TOPRIGHT", container, "TOPRIGHT", -8, -22)

    local scrollF, content = CreateScrollArea(container, 10, 10)
    scrollF:SetPoint("TOPLEFT", 4, -52)
    scrollF:SetPoint("BOTTOMRIGHT", container, "BOTTOMRIGHT", -4, 4)

    addListScroll = scrollF
    addListContent = content
    container._scrollFrame = scrollF
    container._content = content

    addPanel = container

    local auraRefreshPending = false
    container:RegisterUnitEvent("UNIT_AURA", "player")
    container:SetScript("OnEvent", function(self, event)
        if event == "UNIT_AURA"
           and (activeAddTab == "active_buffs" or activeAddTab == "active_debuffs")
           and self:IsVisible()
           and not auraRefreshPending then
            auraRefreshPending = true
            C_Timer.After(0.2, function()
                auraRefreshPending = false
                if (activeAddTab == "active_buffs" or activeAddTab == "active_debuffs")
                    and self:IsVisible() then
                    RefreshAddList()
                end
            end)
        end
    end)

    return container
end

local function GetOrCreateAddCell(index)
    if addCells[index] then return addCells[index] end

    local cell = CreateGridCellBase(addListContent)
    cell:RegisterForClicks("RightButtonUp")

    cell:SetScript("OnEnter", function(self)
        if not self._sourceEntry then return end
        local primaryRed = self._isMissingFromCDM
            and not self._isOwned
            and not self._isUnlearned
        if primaryRed then
            self:SetBackdropBorderColor(1, 0.35, 0.35, 1)
        else
            self:SetBackdropBorderColor(ACCENT_R, ACCENT_G, ACCENT_B, 0.8)
        end
        QUI.GUI.Tooltip:Show(self, function(tip)
            local name = self._sourceEntry.name or ""
            tip:AddLine(name, 1, 1, 1)
            local sid = self._sourceEntry.spellID or self._sourceEntry._entryID or ""
            if sid ~= "" then
                tip:AddLine(ns.L["ID: "] .. tostring(sid), 0.5, 0.5, 0.5)
            end
            if self._isUnlearned then
                tip:AddLine(ns.L["Not Learned"], 0.9, 0.6, 0.2)
            end
            if self._isMissingFromCDM then
                tip:AddLine(ns.L["Not added to /cdm"], 0.95, 0.6, 0.2)
            end
            if self._isOwned then
                tip:AddLine(ns.L["Already added"], 0.6, 0.6, 0.6)
            else
                tip:AddLine(ns.L["Right-click to add"], 0.5, 0.5, 0.5)
            end
            local itemIDForHint
            if self._sourceEntry
                and self._sourceEntry._entryType == "item"
                and type(self._sourceEntry._entryID) == "number" then
                itemIDForHint = self._sourceEntry._entryID
            end
            if itemIDForHint then
                local spellData = GetCDMSpellData()
                if spellData and spellData.HasResolvableAuraForItem
                    and not spellData:HasResolvableAuraForItem(itemIDForHint) then
                    tip:AddLine(
                        ns.L["No known aura yet — will appear on first use."],
                        0.55, 0.55, 0.55, true)
                end
            end
        end, { anchor = "RIGHT" })
    end)
    cell:SetScript("OnLeave", function(self)
        local primaryRed = self._isMissingFromCDM
            and not self._isOwned
            and not self._isUnlearned
        if primaryRed then
            self:SetBackdropBorderColor(1, 0.2, 0.2, 1)
        else
            local _r, _g, _b = GetChromeBorder()
            self:SetBackdropBorderColor(_r, _g, _b, 0.5)
        end
        QUI.GUI.Tooltip:Hide(false, self)
    end)

    addCells[index] = cell
    return cell
end

local function AppendSpellIDSearchCandidate(sourceEntries, filterText)
    local asNum = tonumber(filterText)
    if not asNum then return false end

    for _, e in ipairs(sourceEntries) do
        if e.spellID == asNum then
            return false
        end
    end

    if not (Sources and Sources.QuerySpellInfo) then return false end
    local info = Sources.QuerySpellInfo(asNum)
    local name = info and info.name or ""
    local icon = info and info.iconID or 0
    sourceEntries[#sourceEntries + 1] = {
        spellID = asNum,
        name = name ~= "" and name or string.format(ns.L["Spell #%s"], tostring(asNum)),
        icon = icon,
    }
    return true
end

RefreshAddList = function()
    if not addListContent or not activeContainer then return end

    if addListContent:GetWidth() < GRID_CELL_STRIDE then
        if not addListContent._quiWidthRetryPending
            and addListContent:IsVisible() then
            addListContent._quiWidthRetryPending = true
            C_Timer.After(0.05, function()
                addListContent._quiWidthRetryPending = nil
                RefreshAddList()
            end)
        end
        return
    end

    local spellData = GetCDMSpellData()
    if not spellData then return end

    for _, cell in ipairs(addCells) do
        cell:Hide()
        cell:ClearAllPoints()
    end

    local filterText = addSearchBox and addSearchBox:GetText() or ""
    local lowerFilter = Helpers.FoldSearchUTF8(filterText)
    local hasFilter = (filterText ~= "")

    local sourceEntries = {}
    local containerType = ResolveContainerType(activeContainer) or "cooldown"

    local activeDB = GetContainerDB(activeContainer)
    local isCustomBar = (activeDB and activeDB.containerType == "customBar")
    local ownedSet = (spellData and type(spellData.BuildOwnedSet) == "function")
        and spellData.BuildOwnedSet(activeDB)
        or {}

    if activeAddTab == "cdm_spells" or not activeAddTab then
        sourceEntries = spellData:GetAvailableSpells(activeContainer) or {}

    elseif activeAddTab == "cooldowns" then
        local seen = {}
        local cdm = ns.CDMComposer.GetAvailableSpellsForContainer(
            activeContainer, "cooldown", ownedSet, nil) or {}
        for _, e in ipairs(cdm) do
            if e.spellID and not seen[e.spellID] then
                seen[e.spellID] = true
                sourceEntries[#sourceEntries + 1] = e
            end
        end
        local learned = spellData:GetAllLearnedCooldowns() or {}
        for _, e in ipairs(learned) do
            if e.spellID and not seen[e.spellID] then
                seen[e.spellID] = true
                sourceEntries[#sourceEntries + 1] = e
            end
        end

    elseif activeAddTab == "auras" then
        local seen = {}
        local cdm = ns.CDMComposer.GetAvailableSpellsForContainer(
            activeContainer, "aura", ownedSet, nil) or {}
        for _, e in ipairs(cdm) do
            if e.spellID and not seen[e.spellID] then
                seen[e.spellID] = true
                sourceEntries[#sourceEntries + 1] = e
            end
        end
        local passives = spellData:GetPassiveAuras() or {}
        for _, e in ipairs(passives) do
            if e.spellID and not seen[e.spellID] then
                seen[e.spellID] = true
                sourceEntries[#sourceEntries + 1] = e
            end
        end
    elseif activeAddTab == "all_cooldowns" then
        sourceEntries = spellData:GetAllLearnedCooldowns() or {}

    elseif activeAddTab == "other_auras" then
        sourceEntries = spellData:GetPassiveAuras() or {}
        if hasFilter then
            AppendSpellIDSearchCandidate(sourceEntries, filterText)
        end

    elseif activeAddTab == "items" then
        local items = spellData:GetUsableItems() or {}
        for _, item in ipairs(items) do
            sourceEntries[#sourceEntries + 1] = {
                spellID = item.id or item.itemID,
                name = item.name or "",
                icon = item.icon or 0,
                _entryType = item.type or "item",
                _entryID = item.id or item.itemID,
                _slotID = item.slotID,
            }
        end

        local function hasSlotEntry(slotID)
            for _, e in ipairs(sourceEntries) do
                if e._entryType == "slot" and (e._slotID == slotID or e._entryID == slotID) then
                    return true
                end
            end
            return false
        end
        for _, slotID in ipairs({13, 14}) do
            if not hasSlotEntry(slotID) then
                local itemID = Sources and Sources.QueryInventoryItemID
                    and Sources.QueryInventoryItemID("player", slotID)
                local name = slotID == 13 and ns.L["Top Trinket (Slot 13)"] or ns.L["Bottom Trinket (Slot 14)"]
                local icon = 0
                if itemID then
                    local n = Sources and Sources.QueryItemNameByID and Sources.QueryItemNameByID(itemID)
                    if n then name = n .. "  (" .. (slotID == 13 and ns.L["Top Slot"] or ns.L["Bottom Slot"]) .. ")" end
                    local i = Sources and Sources.QueryItemIconByID and Sources.QueryItemIconByID(itemID)
                    if i then icon = i end
                end
                sourceEntries[#sourceEntries + 1] = {
                    spellID = slotID,
                    name = name,
                    icon = icon,
                    _entryType = "slot",
                    _entryID = slotID,
                    _slotID = slotID,
                }
            end
        end

        if hasFilter then
            local asNum = tonumber(filterText)
            if asNum then
                local alreadyPresent = false
                for _, e in ipairs(sourceEntries) do
                    if e._entryID == asNum then alreadyPresent = true break end
                end
                if not alreadyPresent and Sources and Sources.QueryItemNameByID then
                    local resolvedName = Sources.QueryItemNameByID(asNum)
                    if resolvedName then
                        local icon = 0
                        local i = Sources.QueryItemIconByID and Sources.QueryItemIconByID(asNum)
                        if i then icon = i end
                        sourceEntries[#sourceEntries + 1] = {
                            spellID = asNum,
                            name = resolvedName,
                            icon = icon,
                            _entryType = "item",
                            _entryID = asNum,
                        }
                    end
                end
            end
        end

    elseif activeAddTab == "by_spell_id" then
        if hasFilter then
            local asNum = tonumber(filterText)
            if asNum then
                local name, icon = "", 0
                local info = Sources and Sources.QuerySpellInfo and Sources.QuerySpellInfo(asNum)
                if info then
                    name = info.name or ""
                    icon = info.iconID or 0
                end
                sourceEntries[1] = {
                    spellID = asNum,
                    name = name ~= "" and name or string.format(ns.L["Spell #%s"], tostring(asNum)),
                    icon = icon,
                }
            end
        end

    end

    if hasFilter and (activeAddTab == "cooldowns" or activeAddTab == "auras") then
        AppendSpellIDSearchCandidate(sourceEntries, filterText)
    end

    local contentWidth = addListContent:GetWidth()
    local cols = math_floor(contentWidth / GRID_CELL_STRIDE)
    if cols < 1 then cols = 1 end

    local sy = 0
    local colPos = 0
    local cellIndex = 0

    for _, entry in ipairs(sourceEntries) do
        local entryName = entry.name or ""
        local show = true
        if hasFilter and not string_find(Helpers.FoldSearchUTF8(entryName), lowerFilter, 1, true) then
            local sidStr = tostring(entry.spellID or "")
            if not string_find(sidStr, filterText, 1, true) then
                show = false
            end
        end

        if show then
            local entryKey = (entry._entryType or "spell") .. ":" .. (entry._entryID or entry.spellID or 0)
            local isOwned = ownedSet[entryKey]
            if not isOwned and entry.spellID then
                isOwned = ownedSet["spell:" .. entry.spellID]
            end

            cellIndex = cellIndex + 1
            local cell = GetOrCreateAddCell(cellIndex)
            cell:SetParent(addListContent)
            cell._sourceEntry = entry
            cell._isOwned = isOwned
            cell._isUnlearned = entry.isKnown == false

            local effType = entry._entryType or "spell"
            local effID = tonumber(entry._entryID) or tonumber(entry.spellID)
            cell._isMissingFromCDM = (effType == "spell")
                and (not cell._isUnlearned)
                and effID
                and not IsEntryRegisteredInBlizzCDM({ type = "spell", id = effID, source = entry.source })
                or false

            local icon = entry.icon
            if effType == "slot" and Sources and Sources.QueryEquipSlotTexture then
                icon = Sources.QueryEquipSlotTexture(effID) or icon
            end
            cell._icon:SetTexture(icon and icon ~= 0 and icon or "Interface\\Icons\\INV_Misc_QuestionMark")
            cell:SetAlpha(isOwned and 0.4 or (cell._isUnlearned and 0.6 or 1))
            cell._icon:SetDesaturated(isOwned or cell._isUnlearned)
            if cell._isMissingFromCDM then
                if cell._warnBadge then cell._warnBadge:Show() end
                if cell._warnBadgeText then cell._warnBadgeText:Show() end
            else
                if cell._warnBadge then cell._warnBadge:Hide() end
                if cell._warnBadgeText then cell._warnBadgeText:Hide() end
            end
            if cell._isMissingFromCDM and not isOwned and not cell._isUnlearned then
                cell._icon:SetVertexColor(1, 0.25, 0.25)
                cell:SetBackdropBorderColor(1, 0.2, 0.2, 1)
            else
                cell._icon:SetVertexColor(1, 1, 1)
                local _ralBdR, _ralBdG, _ralBdB = GetChromeBorder()
                cell:SetBackdropBorderColor(_ralBdR, _ralBdG, _ralBdB, 0.5)
            end

            if isOwned then
                cell:SetScript("OnClick", nil)
            else
                local entryRef = entry
                cell:SetScript("OnClick", function(self, button)
                    if button == "RightButton" then
                        if InCombatLockdown() then return end

                        local containerDB = GetContainerDB(activeContainer)
                        if not containerDB then return end

                        local addType = entryRef._entryType or "spell"
                        local addID = entryRef._entryID or entryRef.spellID

                        local targetRow = nil
                        if IsBuiltInContainer(activeContainer)
                            and ResolveContainerType(activeContainer) == "cooldown" then
                            local activeRowNums, rowCounts, rowMax = CountCooldownRowUsage(containerDB)
                            for _, r in ipairs(activeRowNums) do
                                if rowCounts[r] < rowMax[r] and not targetRow then
                                    targetRow = r
                                end
                            end
                            if not targetRow then
                                if UIErrorsFrame then UIErrorsFrame:AddMessage(ns.L["All rows are full — remove a spell or increase row size"], 1.0, 0.3, 0.3, 1.0, 3); UIErrorsFrame:SetFrameStrata("TOOLTIP") end
                                return
                            end
                        end

                        if containerDB.removedSpells and addID then
                            ns.CDMSpellData:ClearRemoved(containerDB, addID)
                        end

                        local isCustomBarAdd = not IsBuiltInContainer(activeContainer)
                        local function kindForActiveTab()
                            if activeAddTab == "auras"
                               or activeAddTab == "other_auras" then
                                return "aura"
                            end
                            if activeAddTab == "cooldowns"
                               or activeAddTab == "all_cooldowns"
                               or activeAddTab == "items" then
                                return "cooldown"
                            end
                            return nil
                        end

                        local kindFromTab
                        if isCustomBarAdd then
                            kindFromTab = kindForActiveTab()
                        else
                            kindFromTab = GetContainerImpliedKind(activeContainer)
                            if not kindFromTab then
                                kindFromTab = kindForActiveTab()
                            end
                        end

                        local itemKind = ns.CDMShared
                            and ns.CDMShared.ResolveKindForItemsTab
                            and ns.CDMShared.ResolveKindForItemsTab(activeContainer)
                            or "cooldown"
                        local entrySource = entryRef.source
                        local addResult
                        if addType == "slot" and entryRef._slotID then
                            if containerDB.removedSpells then
                                ns.CDMSpellData:ClearRemoved(containerDB, entryRef._slotID)
                            end
                            addResult = spellData:AddTrinketSlot(activeContainer, entryRef._slotID, targetRow, itemKind, entrySource)
                        elseif addType == "consumable" then
                            if containerDB.removedSpells then
                                ns.CDMSpellData:ClearRemoved(containerDB, addID)
                            end
                            addResult = spellData:AddConsumable(activeContainer, addID, targetRow, itemKind, entrySource)
                        elseif addType == "item" then
                            addResult = spellData:AddItem(activeContainer, addID, targetRow, itemKind)
                        else
                            addResult = spellData:AddSpell(activeContainer, addID, kindFromTab, targetRow, entrySource)
                        end

                        C_Timer.After(0.02, function()
                            RefreshCDM()
                            RefreshEntryList()
                            RefreshPreview()
                            RefreshAddList()
                        end)
                    end
                end)
            end

            cell:ClearAllPoints()
            cell:SetPoint("TOPLEFT", addListContent, "TOPLEFT",
                colPos * GRID_CELL_STRIDE, sy)
            cell:Show()
            colPos = colPos + 1
            if colPos >= cols then
                colPos = 0
                sy = sy - GRID_CELL_STRIDE
            end
        end
    end

    if colPos > 0 then
        sy = sy - GRID_CELL_STRIDE
    end

    local hintText
    if cellIndex == 0 then
        if activeAddTab == "cooldowns" then
            hintText = ns.L["Type a spell name or numeric Spell ID in the search box above. Numeric IDs are resolved as cooldowns for this bar."]
        elseif activeAddTab == "auras" then
            hintText = ns.L["Type a buff/debuff name or numeric Spell ID in the search box above. Numeric IDs are resolved as auras for this bar."]
        elseif activeAddTab == "by_spell_id" then
            hintText = ns.L["Type a numeric spell ID into the search box above to resolve it."]
        elseif activeAddTab == "active_buffs" then
            hintText = ns.L["No buffs active on you right now. Pop a trinket, potion, or cast a spell, then click this tab again."]
        elseif activeAddTab == "active_debuffs" then
            hintText = ns.L["No harmful debuffs on you right now."]
        end
    end
    if hintText then
        local hint = addListContent._emptyHint
        if not hint then
            hint = addListContent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            if SkinBase and SkinBase.SkinFontString then SkinBase.SkinFontString(hint, { fontOnly = true, font = GetChromeFont(), outline = "" }) end
            hint:SetJustifyH("LEFT")
            hint:SetJustifyV("TOP")
            hint:SetTextColor(1, 1, 1, 0.55)
            addListContent._emptyHint = hint
        end
        hint:ClearAllPoints()
        hint:SetPoint("TOPLEFT", addListContent, "TOPLEFT", 6, -6)
        hint:SetPoint("RIGHT", addListContent, "RIGHT", -6, 0)
        hint:SetText(hintText)
        hint:Show()
        local minSy = -(hint:GetStringHeight() + 20)
        if sy > minSy then sy = minSy end
    elseif addListContent._emptyHint then
        addListContent._emptyHint:Hide()
    end

    addListContent:SetHeight(math_max(8, math_abs(sy) + 8))
    if addListContent._updateScroll then
        addListContent._updateScroll()
    end
end

local function BuildAddTabs()
    if not addPanel or not activeContainer then return end

    for _, btn in ipairs(addTabButtons) do
        btn:Hide()
    end

    local tabBar = addPanel._tabBar
    if not tabBar then return end

    local containerType = ResolveContainerType(activeContainer) or "cooldown"
    local tabs = {}

    local activeContainerDB = GetContainerDB(activeContainer)
    local isBuiltIn = activeContainerDB and activeContainerDB.builtIn ~= false
        and (activeContainer == "essential" or activeContainer == "utility"
             or activeContainer == "buff" or activeContainer == "trackedBar")

    if isBuiltIn then
        if containerType == "cooldown" then
            tabs = {
                { key = "cdm_spells",    label = ns.L["Blizzard CDM"] },
                { key = "all_cooldowns", label = ns.L["All Cooldowns"] },
                { key = "items",         label = ns.L["Items & Trinkets"] },
            }
        elseif containerType == "aura" then
            tabs = {
                { key = "cdm_spells",     label = ns.L["Blizzard CDM"] },
                { key = "other_auras",    label = ns.L["Other Auras"] },
                { key = "items",          label = ns.L["Items & Trinkets"] },
            }
        elseif containerType == "auraBar" then
            tabs = {
                { key = "cdm_spells",     label = ns.L["Blizzard CDM"] },
                { key = "other_auras",    label = ns.L["Other Auras"] },
                { key = "items",          label = ns.L["Items & Trinkets"] },
            }
        end
    else
        tabs = {
            { key = "cooldowns", label = ns.L["Cooldowns"] },
            { key = "auras",     label = ns.L["Auras"] },
            { key = "items",     label = ns.L["Items"] },
        }
    end

    if not activeAddTab then
        activeAddTab = tabs[1] and tabs[1].key or "cdm_spells"
    end

    local found = false
    for _, t in ipairs(tabs) do
        if t.key == activeAddTab then found = true break end
    end
    if not found then activeAddTab = tabs[1] and tabs[1].key or "cdm_spells" end

    local xOff = 0
    for i, tabInfo in ipairs(tabs) do
        local btn = addTabButtons[i]
        if not btn then
            btn = ns.UIKit.CreateTabButton(tabBar, { minWidth = 80 })
            btn:SetParent(tabBar)
            btn:SetHeight(TAB_HEIGHT - 2)
            addTabButtons[i] = btn
            if SkinBase and SkinBase.SkinFontString then SkinBase.SkinFontString(btn._label, { fontOnly = true, font = GetChromeFont(), outline = "" }) end
        end

        btn:SetParent(tabBar)
        btn._label:SetText(tabInfo.label)
        local tabWidth = math_max(80, btn._label:GetStringWidth() + 24)
        btn:SetSize(tabWidth, TAB_HEIGHT - 2)
        btn:ClearAllPoints()
        btn:SetPoint("LEFT", tabBar, "LEFT", xOff, 0)

        btn:SetActive(tabInfo.key == activeAddTab)

        local tabKey = tabInfo.key
        btn:SetScript("OnClick", function()
            activeAddTab = tabKey
            BuildAddTabs()
            RefreshAddList()
        end)

        btn:Show()
        xOff = xOff + tabWidth + 3
    end
end

local newContainerPopup = nil
local newContainerCallback = nil

local function ShowNewContainerPopup(onCreated)
    newContainerCallback = onCreated
    if newContainerPopup then
        newContainerPopup:Show()
        newContainerPopup:Raise()
        return
    end

    local popup = CreateFrame("Frame", "QUI_CDMNewContainerPopup", UIParent, "BackdropTemplate")
    popup:SetSize(300, 180)
    popup:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
    popup:SetFrameStrata("TOOLTIP")
    popup:SetFrameLevel(250)
    local _ncpBR, _ncpBG, _ncpBB = GetChromeBgMain()
    SkinBase.ApplyPixelBackdrop(popup, 1, true, false, { ACCENT_R, ACCENT_G, ACCENT_B, 0.8 }, { _ncpBR, _ncpBG, _ncpBB, 0.98 })
    popup:EnableMouse(true)
    popup:SetMovable(true)
    popup:RegisterForDrag("LeftButton")
    popup:SetScript("OnDragStart", function(self) self:StartMoving() end)
    popup:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        if ns.UIKit and ns.UIKit.RefreshRoundedSurfaces then
            ns.UIKit.RefreshRoundedSurfaces(self)
        end
    end)

    local title = popup:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    if SkinBase and SkinBase.SkinFontString then SkinBase.SkinFontString(title, { fontOnly = true, font = GetChromeFont(), outline = "" }) end
    title:SetPoint("TOP", 0, -10)
    title:SetText(ns.L["New Container"])
    title:SetTextColor(ACCENT_R, ACCENT_G, ACCENT_B, 1)

    local nameLabel = popup:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    if SkinBase and SkinBase.SkinFontString then SkinBase.SkinFontString(nameLabel, { fontOnly = true, font = GetChromeFont(), outline = "" }) end
    nameLabel:SetPoint("TOPLEFT", 12, -36)
    nameLabel:SetText(ns.L["Name:"])
    nameLabel:SetTextColor(1, 1, 1, 0.7)

    local nameBox = CreateFrame("EditBox", nil, popup, "BackdropTemplate")
    nameBox:SetSize(260, 22)
    nameBox:SetPoint("TOPLEFT", 12, -52)
    local _nbBR, _nbBG, _nbBB = GetChromeBgPanel()
    local _nbBdR, _nbBdG, _nbBdB = GetChromeBorder()
    SkinBase.ApplyPixelBackdrop(nameBox, 1, true, false, { _nbBdR, _nbBdG, _nbBdB, 1 }, { _nbBR, _nbBG, _nbBB, 1 })
    CJKFont(nameBox, GetChromeFont(), 11, GetChromeFontOutline())
    nameBox:SetTextInsets(6, 6, 0, 0)
    nameBox:SetAutoFocus(false)
    nameBox:SetMaxLetters(30)
    nameBox:SetText(ns.L["My Container"])
    nameBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    nameBox:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)

    local typeLabel = popup:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    if SkinBase and SkinBase.SkinFontString then SkinBase.SkinFontString(typeLabel, { fontOnly = true, font = GetChromeFont(), outline = "" }) end
    typeLabel:SetPoint("TOPLEFT", 12, -82)
    typeLabel:SetText(ns.L["Type:"])
    typeLabel:SetTextColor(1, 1, 1, 0.7)

    local TYPE_OPTIONS = {
        { value = "cooldown", text = ns.L["Custom Icons"] },
        { value = "auraBar",  text = ns.L["Custom Bars"] },
    }

    local selectedType = "cooldown"
    local typeButtons = {}

    local function UpdateTypeButtons()
        for _, btn in ipairs(typeButtons) do
            if btn._value == selectedType then
                btn:SetBackdropBorderColor(ACCENT_R, ACCENT_G, ACCENT_B, 1)
                btn._label:SetTextColor(ACCENT_R, ACCENT_G, ACCENT_B, 1)
            else
                local _r, _g, _b = GetChromeBorder()
                btn:SetBackdropBorderColor(_r, _g, _b, 1)
                btn._label:SetTextColor(1, 1, 1, 0.6)
            end
        end
    end

    local btnX = 12
    for _, opt in ipairs(TYPE_OPTIONS) do
        local btn = CreateFrame("Button", nil, popup, "BackdropTemplate")
        btn:SetSize(88, 22)
        btn:SetPoint("TOPLEFT", btnX, -98)
        local _tbBR, _tbBG, _tbBB = GetChromeBgPanel()
        SkinBase.ApplyPixelBackdrop(btn, 1, true, false, nil, { _tbBR, _tbBG, _tbBB, 1 })
        local label = btn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        if SkinBase and SkinBase.SkinFontString then SkinBase.SkinFontString(label, { fontOnly = true, font = GetChromeFont(), outline = "" }) end
        label:SetPoint("CENTER")
        label:SetText(opt.text)
        btn._label = label
        btn._value = opt.value
        btn:SetScript("OnClick", function()
            selectedType = opt.value
            UpdateTypeButtons()
        end)
        typeButtons[#typeButtons + 1] = btn
        btnX = btnX + 92
    end
    UpdateTypeButtons()

    local createBtn = CreateAccentButton(popup, ns.L["Create"], 120, 26)
    createBtn:SetPoint("BOTTOMLEFT", 12, 12)
    createBtn:SetScript("OnClick", function()
        local name = nameBox:GetText()
        if not name or name == "" then name = "Custom" end
        if ns.CDMContainers and ns.CDMContainers.CreateContainer then
            local newKey = ns.CDMContainers.CreateContainer(name, selectedType)
            if newKey then
                local elementKey = "cdmCustom_" .. newKey
                local um = ns.QUI_LayoutMode
                if um then
                    um:ActivateElement(elementKey)
                    local uiSelf = ns.QUI_LayoutMode_UI
                    if uiSelf and uiSelf._RebuildDrawer then
                        uiSelf:_RebuildDrawer()
                    end
                    um:SelectMover(elementKey)
                end

                C_Timer.After(0.1, function()
                    if _G.QUI_LayoutModeSyncHandle then
                        _G.QUI_LayoutModeSyncHandle(elementKey)
                    end
                end)

                if newContainerCallback then
                    local cb = newContainerCallback
                    newContainerCallback = nil
                    cb(newKey)
                elseif _G.QUI_OpenCDMComposer then
                    _G.QUI_OpenCDMComposer(newKey)
                end
            end
        end
        popup:Hide()
    end)

    local cancelBtn = CreateSmallButton(popup, ns.L["Cancel"], 80, 26)
    cancelBtn:SetPoint("BOTTOMRIGHT", -12, 12)
    cancelBtn:SetScript("OnClick", function()
        popup:Hide()
    end)

    SkinBase.CreateCloseButton(popup, {
        size = 16, lineLen = 8,
        point = "TOPRIGHT", x = -4, y = -4,
        onClick = function() popup:Hide() end,
    })

    newContainerPopup = popup
    if ns.UIKit and ns.UIKit.ScheduleRefreshRoundedSurfaces then
        ns.UIKit.ScheduleRefreshRoundedSurfaces(popup)
    end
    popup:Show()
end

local function ShowContainerContextMenu(containerKey, anchorFrame)
    if _G.QUI_ContainerContextMenu then
        _G.QUI_ContainerContextMenu:Hide()
    end

    local menu = _G.QUI_ContainerContextMenu
    if menu then
        menu._containerKey = containerKey
        local _ccmBR, _ccmBG, _ccmBB = GetChromeBgMain()
        local _ccmBdR, _ccmBdG, _ccmBdB = GetChromeBorder()
        SkinBase.ApplyPixelBackdrop(menu, 1, true, false, { _ccmBdR, _ccmBdG, _ccmBdB, 1 }, { _ccmBR, _ccmBG, _ccmBB, 0.98 })
        menu:ClearAllPoints()
        menu:SetPoint("TOPLEFT", anchorFrame, "BOTTOMLEFT", 0, -2)
        menu:Show()
        return
    end

    menu = CreateFrame("Frame", "QUI_ContainerContextMenu", UIParent, "BackdropTemplate")
    menu._containerKey = containerKey
    menu:SetSize(140, 60)
    menu:SetFrameStrata("TOOLTIP")
    menu:SetFrameLevel(300)
    local _ccmBR, _ccmBG, _ccmBB = GetChromeBgMain()
    local _ccmBdR, _ccmBdG, _ccmBdB = GetChromeBorder()
    SkinBase.ApplyPixelBackdrop(menu, 1, true, false, { _ccmBdR, _ccmBdG, _ccmBdB, 1 }, { _ccmBR, _ccmBG, _ccmBB, 0.98 })
    menu:EnableMouse(true)
    menu:SetPoint("TOPLEFT", anchorFrame, "BOTTOMLEFT", 0, -2)

    local renameBtn = CreateFrame("Button", nil, menu)
    renameBtn:SetSize(136, 24)
    renameBtn:SetPoint("TOPLEFT", 2, -2)
    local renameText = renameBtn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    if SkinBase and SkinBase.SkinFontString then SkinBase.SkinFontString(renameText, { fontOnly = true, font = GetChromeFont(), outline = "" }) end
    renameText:SetPoint("LEFT", 8, 0)
    renameText:SetText(ns.L["Rename"])
    renameText:SetTextColor(1, 1, 1, 0.8)
    renameBtn:SetScript("OnClick", function()
        menu:Hide()
        local key = menu._containerKey
        StaticPopupDialogs["QUI_RENAME_CONTAINER"] = {
            text = ns.L["Enter new name:"],
            button1 = ns.L["OK"],
            button2 = ns.L["Cancel"],
            hasEditBox = true,
            maxLetters = 30,
            OnAccept = function(self)
                local box = self.editBox or self.EditBox
                local newName = box and box:GetText()
                if newName and newName ~= "" and ns.CDMContainers then
                    ns.CDMContainers.RenameContainer(key, newName)
                    BuildContainerTabs()
                    RefreshAll_Composer()
                end
            end,
            OnShow = function(self)
                local box = self.editBox or self.EditBox
                if box then
                    local db = GetContainerDB(key)
                    box:SetText(db and db.name or key)
                    box:HighlightText()
                end
            end,
            timeout = 0,
            whileDead = true,
            hideOnEscape = true,
            preferredIndex = 3,
        }
        StaticPopup_Show("QUI_RENAME_CONTAINER")
    end)
    renameBtn:SetScript("OnEnter", function(self)
        renameText:SetTextColor(ACCENT_R, ACCENT_G, ACCENT_B, 1)
    end)
    renameBtn:SetScript("OnLeave", function(self)
        renameText:SetTextColor(1, 1, 1, 0.8)
    end)

    local deleteBtn = CreateFrame("Button", nil, menu)
    deleteBtn:SetSize(136, 24)
    deleteBtn:SetPoint("TOPLEFT", renameBtn, "BOTTOMLEFT", 0, 0)
    local deleteText = deleteBtn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    if SkinBase and SkinBase.SkinFontString then SkinBase.SkinFontString(deleteText, { fontOnly = true, font = GetChromeFont(), outline = "" }) end
    deleteText:SetPoint("LEFT", 8, 0)
    deleteText:SetText(ns.L["Delete"])
    deleteText:SetTextColor(0.9, 0.3, 0.3, 1)
    deleteBtn:SetScript("OnClick", function()
        menu:Hide()
        local key = menu._containerKey
        StaticPopupDialogs["QUI_DELETE_CONTAINER"] = {
            text = ns.L["Delete this container? This cannot be undone."],
            button1 = ns.L["Delete"],
            button2 = ns.L["Cancel"],
            OnAccept = function()
                if ns.CDMContainers and ns.CDMContainers.DeleteContainer then
                    ns.CDMContainers.DeleteContainer(key)
                    activeContainer = "essential"
                    BuildContainerTabs()
                    RefreshAll_Composer()
                end
            end,
            timeout = 0,
            whileDead = true,
            hideOnEscape = true,
            preferredIndex = 3,
        }
        StaticPopup_Show("QUI_DELETE_CONTAINER")
    end)
    deleteBtn:SetScript("OnEnter", function(self)
        deleteText:SetTextColor(1, 0.4, 0.4, 1)
    end)
    deleteBtn:SetScript("OnLeave", function(self)
        deleteText:SetTextColor(0.9, 0.3, 0.3, 1)
    end)

    menu:SetScript("OnUpdate", function(self)
        if not self:IsMouseOver() and IsMouseButtonDown("LeftButton") then
            self:Hide()
        end
    end)

    menu:Show()
end

BuildContainerTabs = function()
    if not composerFrame then return end

    local tabBar = composerFrame._tabBar
    if not tabBar then return end

    local allKeys = GetAllTabKeys()

    for i, btn in ipairs(containerTabs) do
        if btn then btn:Hide() end
    end

    local yOff = -4
    for i, containerKey in ipairs(allKeys) do
        local btn = containerTabs[i]
        if not btn then
            btn = CreateFrame("Button", nil, tabBar, "BackdropTemplate")
            containerTabs[i] = btn
            btn._label = btn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            if SkinBase and SkinBase.SkinFontString then SkinBase.SkinFontString(btn._label, { fontOnly = true, font = GetChromeFont(), outline = "" }) end
            btn._label:SetPoint("LEFT", 8, 0)
            btn._label:SetPoint("RIGHT", -4, 0)
            btn._label:SetJustifyH("LEFT")
        end

        btn._label:SetText(GetContainerLabel(containerKey))
        btn:SetHeight(TAB_HEIGHT)
        btn:ClearAllPoints()
        btn:SetPoint("TOPLEFT", tabBar, "TOPLEFT", 2, yOff)
        btn:SetPoint("RIGHT", tabBar, "RIGHT", -2, 0)

        local isActive = (containerKey == activeContainer)
        if isActive then
            SetSimpleBackdrop(btn, ACCENT_R * 0.15, ACCENT_G * 0.15, ACCENT_B * 0.15, 1,
                ACCENT_R, ACCENT_G, ACCENT_B, 1)
            btn._label:SetTextColor(ACCENT_R, ACCENT_G, ACCENT_B, 1)
        else
            local _ctBR, _ctBG, _ctBB = GetChromeBgSubpanel()
            local _ctBdR, _ctBdG, _ctBdB = GetChromeBorder()
            SetSimpleBackdrop(btn, _ctBR, _ctBG, _ctBB, 1, _ctBdR, _ctBdG, _ctBdB, 1)
            btn._label:SetTextColor(1, 1, 1, 0.6)
        end

        local key = containerKey
        local isBuiltIn = IsBuiltInContainer(key)
        btn:SetScript("OnClick", function()
            if key ~= activeContainer
               and ns.CDMComposerPreview and ns.CDMComposerPreview.Teardown then
                ns.CDMComposerPreview.Teardown()
            end
            activeContainer = key
            expandedOverride = nil
            activeAddTab = nil
            BuildContainerTabs()
            RefreshAll_Composer()
        end)
        btn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        btn:SetScript("OnMouseUp", function(self, button)
            if button == "RightButton" and not isBuiltIn then
                ShowContainerContextMenu(key, self)
            end
        end)
        btn:SetScript("OnEnter", function(self)
            if key ~= activeContainer then
                self:SetBackdropBorderColor(ACCENT_R * 0.7, ACCENT_G * 0.7, ACCENT_B * 0.7, 1)
            end
        end)
        btn:SetScript("OnLeave", function(self)
            if key ~= activeContainer then
                local _r, _g, _b = GetChromeBorder()
                self:SetBackdropBorderColor(_r, _g, _b, 1)
            end
        end)

        btn:Show()
        yOff = yOff - TAB_HEIGHT - 2
    end

    local newIdx = #allKeys + 1
    local newBtn = containerTabs[newIdx]
    if not newBtn then
        newBtn = CreateFrame("Button", nil, tabBar, "BackdropTemplate")
        newBtn:SetHeight(TAB_HEIGHT)
        containerTabs[newIdx] = newBtn
        newBtn._label = newBtn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        if SkinBase and SkinBase.SkinFontString then SkinBase.SkinFontString(newBtn._label, { fontOnly = true, font = GetChromeFont(), outline = "" }) end
        newBtn._label:SetPoint("LEFT", 8, 0)
        newBtn._label:SetJustifyH("LEFT")
    end
    newBtn._label:SetText(ns.L["+ New"])
    newBtn:ClearAllPoints()
    newBtn:SetPoint("TOPLEFT", tabBar, "TOPLEFT", 2, yOff)
    newBtn:SetPoint("RIGHT", tabBar, "RIGHT", -2, 0)
    local _nbtnBR, _nbtnBG, _nbtnBB = GetChromeBgSubpanel()
    SetSimpleBackdrop(newBtn, _nbtnBR, _nbtnBG, _nbtnBB, 1, ACCENT_R * 0.4, ACCENT_G * 0.4, ACCENT_B * 0.4, 0.6)
    newBtn._label:SetTextColor(ACCENT_R * 0.6, ACCENT_G * 0.6, ACCENT_B * 0.6, 1)
    newBtn:SetScript("OnClick", function()
        ShowNewContainerPopup()
    end)
    newBtn:SetScript("OnEnter", function(self)
        self:SetBackdropBorderColor(ACCENT_R, ACCENT_G, ACCENT_B, 0.8)
        newBtn._label:SetTextColor(ACCENT_R, ACCENT_G, ACCENT_B, 1)
    end)
    newBtn:SetScript("OnLeave", function(self)
        self:SetBackdropBorderColor(ACCENT_R * 0.4, ACCENT_G * 0.4, ACCENT_B * 0.4, 0.6)
        newBtn._label:SetTextColor(ACCENT_R * 0.6, ACCENT_G * 0.6, ACCENT_B * 0.6, 1)
    end)
    newBtn:Show()
end

local function BuildFooter(parent)
    local footer = CreateFrame("Frame", nil, parent)
    footer:SetHeight(32)

    local resetBtn = CreateSmallButton(footer, ns.L["Reset to Blizzard Defaults"], 180, 24)
    resetBtn._label:SetTextColor(1, 1, 1, 0.9)
    resetBtn:SetPoint("LEFT", footer, "LEFT", 8, 0)
    resetBtn:SetSize(180, 24)
    resetBtn:SetScript("OnClick", function()
        if InCombatLockdown() then return end
        local spellData = GetCDMSpellData()
        if spellData and activeContainer then
            if resetBtn._confirmPending then
                local seeded, seedReady = ns.CDMComposer.SeedFromBlizzard(activeContainer)
                if seeded and seedReady then
                    local db = GetContainerDB(activeContainer)
                    if db then
                        db.ownedSpells = seeded
                        db.removedSpells = {}
                        NotifyComposerEntriesChanged(true)
                    end
                else
                    spellData:ResnapshotFromBlizzard(activeContainer)
                end
                resetBtn._confirmPending = false
                resetBtn._label:SetText(ns.L["Reset to Blizzard Defaults"])
                resetBtn._label:SetTextColor(1, 1, 1, 0.9)
                C_Timer.After(0.05, RefreshAll_Composer)
            else
                resetBtn._confirmPending = true
                resetBtn._label:SetText(ns.L["Click Again to Confirm"])
                resetBtn._label:SetTextColor(0.9, 0.3, 0.3, 1)
                C_Timer.After(3, function()
                    if resetBtn._confirmPending then
                        resetBtn._confirmPending = false
                        resetBtn._label:SetText(ns.L["Reset to Blizzard Defaults"])
                        resetBtn._label:SetTextColor(1, 1, 1, 0.9)
                    end
                end)
            end
        end
    end)
    resetBtn:SetScript("OnEnter", function(self)
        self:SetBackdropBorderColor(ACCENT_R, ACCENT_G, ACCENT_B, 1)
        QUI.GUI.Tooltip:Show(self, function(tip)
            tip:SetText(ns.L["Reset Spell List"], 1, 1, 1)
            tip:AddLine(ns.L["Clears all customizations and re-snapshots spells from Blizzard's CDM data."], 0.7, 0.7, 0.7, true)
        end, { anchor = "TOP" })
    end)
    resetBtn:SetScript("OnLeave", function(self)
        local _r, _g, _b = GetChromeBorder()
        self:SetBackdropBorderColor(_r, _g, _b, 1)
        QUI.GUI.Tooltip:Hide(false, self)
    end)

    parent._footer = footer
    return footer
end

function RefreshAll_Composer() -- luacheck: ignore (assigns forward-declared upvalue)
    if not composerFrame or not activeContainer then return end

    if composerFrame._title then
        composerFrame._title:SetText(string.format(ns.L["Spell Manager - %s"], GetContainerLabel(activeContainer)))
    end

    RefreshPreview()
    RefreshEntryList()
    BuildAddTabs()
    RefreshAddList()
end

local function BuildComposerLayout(host)
    if not host then return end
    if host._composerLayout then
        local cached = host._composerLayout
        if cached.GetParent and cached:GetParent() == host then
            composerFrame = cached
            return
        end
        host._composerLayout = nil
    end

    local embedded = host._hideComposerNav
    local MIN_W = embedded and 400 or FRAME_WIDTH
    local MIN_H = embedded and 260 or (FRAME_HEIGHT - 30)
    local scroll = CreateFrame("ScrollFrame", nil, host, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", host, "TOPLEFT", 0, 0)
    scroll:SetPoint("BOTTOMRIGHT", host, "BOTTOMRIGHT", -18, 0)
    host._composerScroll = scroll

    local scrollBar = scroll.ScrollBar
    if scrollBar then
        scrollBar:SetPoint("TOPLEFT", scroll, "TOPRIGHT", 2, -2)
        scrollBar:SetPoint("BOTTOMLEFT", scroll, "BOTTOMRIGHT", 2, 2)
        local thumb = scrollBar:GetThumbTexture()
        if thumb then
            local colors = QUI and QUI.GUI and QUI.GUI.Colors
            local tc = (colors and colors.scrollThumb) or { 1, 1, 1, 0.27 }
            thumb:SetColorTexture(tc[1], tc[2], tc[3], tc[4] or 0.6)
        end
        local up = scrollBar.ScrollUpButton or scrollBar.Back
        local down = scrollBar.ScrollDownButton or scrollBar.Forward
        if up then up:Hide(); up:SetAlpha(0) end
        if down then down:Hide(); down:SetAlpha(0) end
    end

    local frame = CreateFrame("Frame", nil, scroll)
    frame:SetSize(MIN_W, MIN_H)
    scroll:SetScrollChild(frame)
    if not embedded then
        local bg = frame:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints(frame)
        local _bclR, _bclG, _bclB = GetChromeBgPanel()
        bg:SetColorTexture(_bclR, _bclG, _bclB, 0.97)
        frame._bg = bg
        local borders = {}
        for i = 1, 4 do borders[i] = frame:CreateTexture(nil, "BORDER") end
        borders[1]:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
        borders[1]:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
        borders[1]:SetHeight(1)
        borders[2]:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
        borders[2]:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
        borders[2]:SetHeight(1)
        borders[3]:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
        borders[3]:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
        borders[3]:SetWidth(1)
        borders[4]:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
        borders[4]:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
        borders[4]:SetWidth(1)
        for i = 1, 4 do
            borders[i]:SetColorTexture(ACCENT_R * 0.6, ACCENT_G * 0.6, ACCENT_B * 0.6, 0.8)
        end
        frame._border = borders
    end
    host._composerLayout = frame
    composerFrame = frame
    frame:HookScript("OnHide", function()
        if talentEditor then talentEditor:Hide() end
    end)

    local function FitToHost()
        local sw = scroll:GetWidth() or 0
        local sh = scroll:GetHeight() or 0
        local w, h
        if embedded then
            w = math.max(MIN_W, sw)
            h = math.max(MIN_H, sh)
            if sh > 0 and sh < MIN_H then h = sh end
            if sh >= MIN_H then h = sh end
        else
            w = math.max(MIN_W, sw)
            h = math.max(MIN_H, sh, frame._composerNaturalHeight or 0)
        end
        local currentW = frame:GetWidth() or 0
        local currentH = frame:GetHeight() or 0
        if math_abs(currentW - w) > 0.5 or math_abs(currentH - h) > 0.5 then
            frame:SetSize(w, h)
            return true
        end
        return false
    end
    scroll:HookScript("OnSizeChanged", FitToHost)
    FitToHost()

    local hostOwnsNav = host and host._hideComposerNav
    local contentLeft, footerLeft
    if hostOwnsNav then
        contentLeft = 0
        footerLeft = 0
    else
        local navPanel = CreateFrame("Frame", nil, frame)
        navPanel:SetWidth(NAV_WIDTH)
        navPanel:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
        navPanel:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 36)
        local navBg = navPanel:CreateTexture(nil, "BACKGROUND")
        navBg:SetAllPoints(navPanel)
        local _navBR, _navBG, _navBB = GetChromeBgSubpanel()
        navBg:SetColorTexture(_navBR, _navBG, _navBB, 1)
        navPanel._bg = navBg
        frame._navPanel = navPanel
        frame._tabBar = navPanel

        local navBorder = navPanel:CreateTexture(nil, "ARTWORK")
        navBorder:SetWidth(1)
        navBorder:SetPoint("TOPRIGHT", navPanel, "TOPRIGHT", 0, 0)
        navBorder:SetPoint("BOTTOMRIGHT", navPanel, "BOTTOMRIGHT", 0, 0)
        local _navBdR, _navBdG, _navBdB = GetChromeBorder()
        navBorder:SetColorTexture(_navBdR, _navBdG, _navBdB, 1)
        navPanel._navBorder = navBorder

        contentLeft = NAV_WIDTH + 4
        footerLeft = NAV_WIDTH
    end

    local preview
    if not hostOwnsNav then
        preview = BuildPreviewSection(frame)
        preview:SetPoint("TOPLEFT", frame, "TOPLEFT", contentLeft, 0)
        preview:SetPoint("RIGHT", frame, "RIGHT", -8, 0)
        frame._previewSection = preview
    end

    local entrySection = BuildEntryListSection(frame)
    if preview then
        entrySection:SetPoint("TOPLEFT", preview, "BOTTOMLEFT", 0, -8)
    else
        entrySection:SetPoint("TOPLEFT", frame, "TOPLEFT", contentLeft, 0)
    end
    entrySection:SetPoint("RIGHT", frame, "RIGHT", -8, 0)
    frame._entrySection = entrySection

    local addSection = BuildAddSection(frame)
    addSection:SetPoint("TOPLEFT", entrySection, "BOTTOMLEFT", 0, -4)
    addSection:SetPoint("RIGHT", frame, "RIGHT", -8, 0)
    frame._addSection = addSection

    local footer = BuildFooter(frame)
    footer:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", footerLeft, 4)
    footer:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 4)
    frame._footer = footer

    local FOOTER_H  = 36
    local GAP       = 4
    local MIN_SECT  = 80
    local function Relayout()
        local previewHeight = preview and ((preview:GetHeight() or PREVIEW_INITIAL_HEIGHT) + 8) or 0
        if not embedded then
            frame._composerNaturalHeight = previewHeight + FOOTER_H + GAP * 2 + MIN_SECT * 2
            if FitToHost() then return end
        end
        local h = frame:GetHeight() or FRAME_HEIGHT
        local content = h - previewHeight - FOOTER_H - GAP * 2
        local each = math.max(MIN_SECT, math.floor(content / 2))
        entrySection:SetHeight(each)
        addSection:SetHeight(each)
    end
    frame:HookScript("OnSizeChanged", Relayout)
    if preview then
        preview:HookScript("OnSizeChanged", Relayout)
    end
    Relayout()

    BuildOverridePanel(entryListContent)

    if searchBox then
        searchBox._onSearch = function()
            C_Timer.After(0.05, RefreshEntryList)
        end
    end
    if addSearchBox then
        addSearchBox._onSearch = function()
            C_Timer.After(0.05, RefreshAddList)
        end
    end

    frame._refreshPreview = RefreshPreview
end

local function ReThemeComposer(frame)
    if not frame then return end
    if frame._border then
        local r, g, b = GetChromeBorder()
        for i = 1, #frame._border do
            frame._border[i]:SetColorTexture(r, g, b, 0.45)
        end
    end
    if frame._titleBg then
        frame._titleBg:SetColorTexture(ACCENT_R * 0.08, ACCENT_G * 0.08, ACCENT_B * 0.08, 1)
    end
    if frame._title then
        frame._title:SetTextColor(ACCENT_R, ACCENT_G, ACCENT_B, 1)
    end
    if frame._bg then
        local _r, _g, _b = GetChromeBgPanel()
        frame._bg:SetColorTexture(_r, _g, _b, 0.97)
    end
    if frame._navPanel then
        local navBg = frame._navPanel._bg
        if navBg then
            local _r, _g, _b = GetChromeBgSubpanel()
            navBg:SetColorTexture(_r, _g, _b, 1)
        end
        local navBd = frame._navPanel._navBorder
        if navBd then
            local _r, _g, _b = GetChromeBorder()
            navBd:SetColorTexture(_r, _g, _b, 1)
        end
    end
end

local function ActivateContainer(containerKey)
    if not containerKey then containerKey = activeContainer or "essential" end
    local db = GetContainerDB(containerKey)
    if not db then containerKey = "essential" end

    if activeContainer == containerKey then
        BuildContainerTabs()
        RefreshAll_Composer()
        return
    end

    if ns.CDMComposerPreview and ns.CDMComposerPreview.Teardown then
        ns.CDMComposerPreview.Teardown()
    end

    activeContainer = containerKey
    expandedOverride = nil
    activeAddTab = nil

    if searchBox then searchBox:SetText("") end
    if addSearchBox then addSearchBox:SetText("") end
    if entryListScroll and entryListScroll._resetScroll then entryListScroll._resetScroll() end
    if addListScroll and addListScroll._resetScroll then addListScroll._resetScroll() end

    BuildContainerTabs()
    RefreshAll_Composer()
end

_G.QUI_EmbedCDMComposer = function(host, containerKey)
    if not host then return end
    RefreshAccentColor()
    BuildComposerLayout(host)
    ReThemeComposer(composerFrame)
    ActivateContainer(containerKey)
end

_G.QUI_ShowCDMNewContainerPopup = function(onCreated)
    ShowNewContainerPopup(onCreated)
end

_G.QUI_BuildCDMPreview = function(host, initialContainerKey, autoHeightOptions)
    if not host then return end
    RefreshAccentColor()
    local frame = BuildPreviewSection(host, autoHeightOptions)
    frame:SetAllPoints(host)
    if initialContainerKey then
        local db = GetContainerDB(initialContainerKey)
        if db then activeContainer = initialContainerKey end
    end
    if RefreshPreview then RefreshPreview() end
end

_G.QUI_RefreshCDMPreview = function(containerKey)
    if containerKey then
        local db = GetContainerDB(containerKey)
        if db then activeContainer = containerKey end
    end
    if RefreshPreview then RefreshPreview() end
end

_G.QUI_OpenCDMComposer = function(containerKey)
    if containerKey then
        local db = GetContainerDB(containerKey)
        if db then activeContainer = containerKey end
    end

    local gui = _G.QUI and _G.QUI.GUI
    if not gui then return end
    if gui.Show and not (gui.MainFrame and gui.MainFrame:IsShown()) then
        gui:Show()
    end
    if gui.NavigateTo then
        gui:NavigateTo(4, 8)
    end

    if composerFrame then
        ActivateContainer(containerKey)
    end
end

_G.QUI_ShowNewCDMContainerPopup = function()
    RefreshAccentColor()
    ShowNewContainerPopup()
end
