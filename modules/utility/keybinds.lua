local _, QUI = ...
local LSM = QUI.LSM

local function CJKFont(fs, p, s, f)
    if QUI.Helpers and QUI.Helpers.ApplyFontWithFallback then
        QUI.Helpers.ApplyFontWithFallback(fs, p, s, f)
    else
        fs:SetFont(p, s, f)
    end
end

local GetCore = QUI.Helpers.GetCore

local VIEWER_DB_KEY = {
    essential = "EssentialCooldownViewer",
    utility   = "UtilityCooldownViewer",
}
local VIEWER_RESOLVER_KEY = {
    EssentialCooldownViewer = "essential",
    UtilityCooldownViewer   = "utility",
    QUI_EssentialContainer  = "essential",
    QUI_UtilityContainer    = "utility",
}

local spellToKeybind = {}
local spellNameToKeybind = {}
local itemToKeybind = {}
local itemNameToKeybind = {}
local lastCacheUpdate = 0
local CACHE_UPDATE_INTERVAL = 1.0

local cachedActionButtons = {}
local actionButtonsCached = false
local pressedSpellCandidates = setmetatable({}, { __mode = "k" })
local pressedButtonsHooked = setmetatable({}, { __mode = "k" })
local pressedCandidatesByAction = {}
local pressedCandidateSetsBySpellID = {}

local function CompatGlobalName(...)
    return string.char(...)
end

local COMPAT_ACTION_PREFIX_A = CompatGlobalName(66, 84, 52, 66, 117, 116, 116, 111, 110)
local COMPAT_PET_PREFIX_A = CompatGlobalName(66, 84, 52, 80, 101, 116, 66, 117, 116, 116, 111, 110)
local COMPAT_STANCE_PREFIX_A = CompatGlobalName(66, 84, 52, 83, 116, 97, 110, 99, 101, 66, 117, 116, 116, 111, 110)
local COMPAT_ACTION_PREFIX_B = CompatGlobalName(68, 111, 109, 105, 110, 111, 115, 65, 99, 116, 105, 111, 110, 66, 117, 116, 116, 111, 110)
local COMPAT_BAR_PREFIX_C = CompatGlobalName(69, 108, 118, 85, 73, 95, 66, 97, 114)
local COMPAT_BAR_BUTTON_SUFFIX_C = "Button"

local macroNameToIndex = {}

local pendingRebuild = false
local QueueRebuildAfterCombat

local rotationHelperEnabled = false
local currentRotationSpellID = nil
local currentRotationBaseSpellID = nil

local iconKeybindCache = {}

local function SetupDebugInstrumentation()
    local mp = QUI._memprobes or {}; QUI._memprobes = mp
    mp[#mp + 1] = { name = "KB_spellToKeybind",     tbl = spellToKeybind }
    mp[#mp + 1] = { name = "KB_spellNameToKeybind", tbl = spellNameToKeybind }
    mp[#mp + 1] = { name = "KB_itemToKeybind",      tbl = itemToKeybind }
    mp[#mp + 1] = { name = "KB_macroNameToIndex",   tbl = macroNameToIndex }
    mp[#mp + 1] = { name = "KB_iconKeybindCache",   tbl = iconKeybindCache }
end
if QUI.DebugRegister then
    QUI.DebugRegister(SetupDebugInstrumentation)
else
    SetupDebugInstrumentation()
end

local iconKeybindState = QUI.Helpers.CreateStateTable()
local hookedKeybindViewers = QUI.Helpers.CreateStateTable()

local function IsAnyKeybindFeatureEnabled()
    local core = GetCore()
    if not core or not core.db or not core.db.profile then return false end

    local viewers = core.db.profile.viewers
    if viewers then
        for _, settings in pairs(viewers) do
            if settings.showKeybinds or settings.showMacroNames or settings.showStackCounts then
                return true
            end
        end
    end

    local ncdm = core.db.profile.ncdm
    if ncdm and ncdm.enabled ~= false then
        local function Enabled(settings)
            return type(settings) == "table"
                and settings.enabled ~= false
                and settings.pressedEffect ~= "off"
        end
        if Enabled(ncdm.essential) or Enabled(ncdm.utility) then
            return true
        end
        local shared = QUI.CDMShared
        for key, settings in pairs(ncdm.containers or {}) do
            local isBuiltin = shared and shared.IsBuiltinContainerKey
                and shared.IsBuiltinContainerKey(key)
            local shape = shared and shared.GetContainerShape
                and shared.GetContainerShape(key, settings) or settings.shape or "icon"
            if not isBuiltin and shape == "icon" and Enabled(settings) then
                return true
            end
        end
    end
    local ct = ncdm and ncdm.containers
    if ct then
        for _, settings in pairs(ct) do
            if type(settings) == "table" and settings.showKeybinds then
                return true
            end
        end
    end
    local trackerKeybinds = core.db.profile.customTrackers and core.db.profile.customTrackers.keybinds
    if trackerKeybinds and trackerKeybinds.showKeybinds then
        return true
    end
    return false
end

local Helpers = QUI.Helpers
local GetGeneralFont = Helpers.GetGeneralFont
local GetGeneralFontOutline = Helpers.GetGeneralFontOutline

local function DispatchPressedButtonState(button, down)
    local highlighter = QUI._OwnedHighlighter
    if highlighter and highlighter.OnActionButtonState then
        highlighter.OnActionButtonState(button, pressedSpellCandidates[button], down)
    end
end

local function HookPressedButton(button)
    if pressedButtonsHooked[button] then return end
    pressedButtonsHooked[button] = true
    if button.HookScript then
        button:HookScript("OnClick", function(self, _, down)
            if type(issecretvalue) == "function" and issecretvalue(down) then
                return -- @secret-policy: reject-secret-input-state
            end
            DispatchPressedButtonState(self, down == true)
        end)
    end
    if hooksecurefunc and type(button.SetButtonState) == "function" then
        hooksecurefunc(button, "SetButtonState", function(self, state)
            if type(issecretvalue) == "function" and issecretvalue(state) then
                return -- @secret-policy: reject-secret-input-state
            end
            DispatchPressedButtonState(self, state == "PUSHED")
        end)
    end
end

local function GetPressedCandidateSet(spellID)
    if type(issecretvalue) == "function" and issecretvalue(spellID) then
        return nil -- @secret-policy: reject-secret-ids
    end
    if type(spellID) == "number" and spellID > 0 then
        local candidates = pressedCandidateSetsBySpellID[spellID]
        if not candidates then
            candidates = { [spellID] = true }
            pressedCandidateSetsBySpellID[spellID] = candidates
        end
        return candidates
    end
end

local function GetPressedSpellIDForAction(action)
    if type(issecretvalue) == "function" and issecretvalue(action) then
        return nil -- @secret-policy: reject-secret-ids
    end
    if type(action) ~= "number" or action < 1 then return nil end
    local actionType, id, subType = GetActionInfo(action)
    if type(issecretvalue) == "function"
        and (issecretvalue(actionType) or issecretvalue(id) or issecretvalue(subType)) then
        return nil -- @secret-policy: reject-secret-ids
    end
    if actionType == "spell" then return id end
    if actionType ~= "macro" then return nil end
    if subType == "spell" then return id end
    if GetMacroSpell then return GetMacroSpell(id) end
end

local function GetPressedButtonAction(button)
    local action = button.action or button._state_action
    if not action and type(button.GetAttribute) == "function" then
        local ok, value = QUI.SafeCall("best-effort-style", button.GetAttribute, button, "action")
        if ok then action = value end
    end
    if not action and type(button.GetAction) == "function" then
        local ok, first, second = QUI.SafeCall("best-effort-style", button.GetAction, button)
        if ok then action = first == "action" and second or first end
    end
    if type(issecretvalue) == "function" and issecretvalue(action) then
        return nil -- @secret-policy: reject-secret-ids
    end
    if type(action) ~= "number" or action < 1 then return nil end
    return action
end

local function RebuildPressedCandidatesByAction()
    wipe(pressedCandidatesByAction)
    for action = 1, 180 do
        local candidates = GetPressedCandidateSet(GetPressedSpellIDForAction(action))
        if candidates then pressedCandidatesByAction[action] = candidates end
    end
end

local function ClearPressedSpellCandidates()
    for button in pairs(pressedSpellCandidates) do
        DispatchPressedButtonState(button, false)
    end
    wipe(pressedSpellCandidates)
end

local function GetViewerSettings(viewerName)
    local QUICore = _G.QUI and _G.QUI.QUICore
    if not QUICore or not QUICore.db or not QUICore.db.profile then return nil end
    local dbKey = VIEWER_DB_KEY[viewerName]
    if dbKey then
        local viewers = QUICore.db.profile.viewers
        return viewers and viewers[dbKey]
    end
    local ncdm = QUICore.db.profile.ncdm
    local container = ncdm and ncdm.containers and ncdm.containers[viewerName]
    if type(container) == "table"
       and (container.keybindContext == "customTrackers" or container.containerType == "customBar")
    then
        local ct = QUICore.db.profile.customTrackers
        return ct and ct.keybinds or container
    end
    return container
end

local function GetViewerKeybindContext(viewerName)
    local QUICore = _G.QUI and _G.QUI.QUICore
    local profile = QUICore and QUICore.db and QUICore.db.profile
    local ncdm = profile and profile.ncdm
    local container = ncdm and ncdm.containers and ncdm.containers[viewerName]
    if type(container) == "table"
       and (container.keybindContext == "customTrackers" or container.containerType == "customBar")
    then
        return "customTrackers"
    end
    return "cdm"
end

local function GetCurrentSpecID()
    return QUI.Helpers.GetCurrentSpecID() or 0
end

local function GetSharedOverrides()
    local QUICore = _G.QUI and _G.QUI.QUICore
    if not QUICore or not QUICore.db or not QUICore.db.char then return nil end

    local specID = GetCurrentSpecID()

    if not QUICore.db.char.keybindOverrides[specID] then
        QUICore.db.char.keybindOverrides[specID] = {}
    end

    return QUICore.db.char.keybindOverrides[specID]
end

local function GetOverrideKeybind(spellID, baseSpellID)
    local overrides = GetSharedOverrides()
    if not overrides then return nil end

    local isSecret = type(issecretvalue) == "function" and issecretvalue or nil

    if baseSpellID and not (isSecret and isSecret(baseSpellID)) and overrides[baseSpellID] ~= nil then
        return overrides[baseSpellID]
    end

    if spellID and not (isSecret and isSecret(spellID)) and overrides[spellID] ~= nil then
        return overrides[spellID]
    end

    return nil
end

local function GetOverrideKeybindForItem(itemID)
    if not itemID then return nil end
    if type(issecretvalue) == "function" and issecretvalue(itemID) then return nil end
    local overrides = GetSharedOverrides()
    if not overrides then return nil end

    local key = -tonumber(itemID)
    if overrides[key] ~= nil then
        return overrides[key]
    end

    return nil
end

local FormatKeybind = QUI.FormatKeybind

local BT4_BINDING_MAPPINGS = {
    [1] = "ACTIONBUTTON%d",
    [3] = "MULTIACTIONBAR3BUTTON%d",
    [4] = "MULTIACTIONBAR4BUTTON%d",
    [5] = "MULTIACTIONBAR2BUTTON%d",
    [6] = "MULTIACTIONBAR1BUTTON%d",
    [13] = "MULTIACTIONBAR5BUTTON%d",
    [14] = "MULTIACTIONBAR6BUTTON%d",
    [15] = "MULTIACTIONBAR7BUTTON%d",
}

local function GetBT4BindingName(buttonNum)
    local bar = math.ceil(buttonNum / 12)
    local buttonInBar = ((buttonNum - 1) % 12) + 1
    local template = BT4_BINDING_MAPPINGS[bar]
    if template then
        return string.format(template, buttonInBar)
    end
    return nil
end

local function GetBindingNameFromActionSlot(slot)
    if not slot or slot < 1 then return nil end
    if slot <= 12 then
        return "ACTIONBUTTON" .. slot
    elseif slot <= 24 then
        return "ACTIONBUTTON" .. (slot - 12)
    elseif slot <= 36 then
        return "MULTIACTIONBAR3BUTTON" .. (slot - 24)
    elseif slot <= 48 then
        return "MULTIACTIONBAR4BUTTON" .. (slot - 36)
    elseif slot <= 60 then
        return "MULTIACTIONBAR1BUTTON" .. (slot - 48)
    elseif slot <= 72 then
        return "MULTIACTIONBAR2BUTTON" .. (slot - 60)
    end
    return nil
end

local BAR_BUTTON_BINDINGS = {
    { "^QUI_Bar1Button(%d+)$", "ACTIONBUTTON" },
    { "^QUI_Bar2Button(%d+)$", "MULTIACTIONBAR1BUTTON" },
    { "^QUI_Bar3Button(%d+)$", "MULTIACTIONBAR2BUTTON" },
    { "^QUI_Bar4Button(%d+)$", "MULTIACTIONBAR3BUTTON" },
    { "^QUI_Bar5Button(%d+)$", "MULTIACTIONBAR4BUTTON" },
    { "^QUI_Bar6Button(%d+)$", "MULTIACTIONBAR5BUTTON" },
    { "^QUI_Bar7Button(%d+)$", "MULTIACTIONBAR6BUTTON" },
    { "^QUI_Bar8Button(%d+)$", "MULTIACTIONBAR7BUTTON" },
    { "ActionButton(%d+)$", "ACTIONBUTTON" },
    { "MultiBarBottomLeftButton(%d+)$", "MULTIACTIONBAR1BUTTON" },
    { "MultiBarBottomRightButton(%d+)$", "MULTIACTIONBAR2BUTTON" },
    { "MultiBarRightButton(%d+)$", "MULTIACTIONBAR3BUTTON" },
    { "MultiBarLeftButton(%d+)$", "MULTIACTIONBAR4BUTTON" },
}

local function QueryBindingKey(bindingName)
    if type(GetBindingKey) ~= "function" then return nil end
    return GetBindingKey(bindingName)
end

local function GetKeybindFromActionButton(button, actionSlot)
    if not button then return nil end

    local buttonName = button:GetName()
    if buttonName then
        local key1 = QueryBindingKey("CLICK " .. buttonName .. ":LeftButton")
        if key1 then
            return FormatKeybind(key1)
        end

        for i = 1, #BAR_BUTTON_BINDINGS do
            local entry = BAR_BUTTON_BINDINGS[i]
            local num = buttonName:match(entry[1])
            if num then
                key1 = QueryBindingKey(entry[2] .. num)
                if key1 then return FormatKeybind(key1) end
            end
        end

        if buttonName:match("^BT4Button(%d+)$") then
            local num = tonumber(buttonName:match("^BT4Button(%d+)$"))
            if num then
                key1 = QueryBindingKey("CLICK " .. buttonName .. ":Keybind")
                if not key1 then
                    key1 = QueryBindingKey("CLICK " .. buttonName .. ":LeftButton")
                end
                if not key1 then
                    local bindingName = GetBT4BindingName(num)
                    if bindingName then
                        key1 = QueryBindingKey(bindingName)
                    end
                end
                if not key1 and actionSlot then
                    local bindingName = GetBindingNameFromActionSlot(actionSlot)
                    if bindingName then
                        key1 = QueryBindingKey(bindingName)
                    end
                end
                if key1 then return FormatKeybind(key1) end
            end
        elseif buttonName:match("^BT4PetButton(%d+)$") then
            local num = buttonName:match("^BT4PetButton(%d+)$")
            if num then
                key1 = QueryBindingKey("CLICK " .. buttonName .. ":LeftButton")
                if not key1 then
                    key1 = QueryBindingKey("BONUSACTIONBUTTON" .. num)
                end
                if key1 then return FormatKeybind(key1) end
            end
        elseif buttonName:match("^BT4StanceButton(%d+)$") then
            local num = buttonName:match("^BT4StanceButton(%d+)$")
            if num then
                key1 = QueryBindingKey("CLICK " .. buttonName .. ":LeftButton")
                if not key1 then
                    key1 = QueryBindingKey("SHAPESHIFTBUTTON" .. num)
                end
                if key1 then return FormatKeybind(key1) end
            end
        end
    end

    if button.HotKey then
        local ok, hotkeyText = pcall(function() return button.HotKey:GetText() end)
        if ok and hotkeyText and hotkeyText ~= "" and hotkeyText ~= RANGE_INDICATOR then
            return FormatKeybind(hotkeyText)
        end
    end

    if button.hotKey then
        local ok, hotkeyText = pcall(function() return button.hotKey:GetText() end)
        if ok and hotkeyText and hotkeyText ~= "" and hotkeyText ~= RANGE_INDICATOR then
            return FormatKeybind(hotkeyText)
        end
    end

    if button.GetHotkey then
        local ok, hotkey = pcall(function() return button:GetHotkey() end)
        if ok and hotkey and hotkey ~= "" then
            return FormatKeybind(hotkey)
        end
    end

    return nil
end

local function TrimMacroToken(value)
    if not value then return nil end
    return value:match("^%s*(.-)%s*$")
end

local function CleanMacroCommandPayload(value)
    value = TrimMacroToken(value)
    if not value or value == "" then return nil end
    value = value:gsub("%[.-%]", "")
    value = value:match("^([^;/]+)") or value
    return TrimMacroToken(value)
end

local function StoreLowerName(tbl, value)
    if not value or value == "" or value == "?" then return end
    local ok, lower = pcall(function() return value:lower() end)
    if ok and lower and lower ~= "" then
        tbl[lower] = true
    end
end

local function StoreMacroItemID(itemIDs, itemNames, itemID)
    if not itemID then return end
    if type(issecretvalue) == "function" and issecretvalue(itemID) then return end
    itemIDs[itemID] = true
    if C_Item and C_Item.GetItemInfo then
        local ok, itemName = pcall(C_Item.GetItemInfo, itemID)
        if ok then
            StoreLowerName(itemNames, itemName)
        end
    end
end

local function StoreMacroItemToken(itemIDs, itemNames, value)
    value = CleanMacroCommandPayload(value)
    if not value or value == "" or value == "?" then return end

    local itemID = value:match("item:(%d+)")
    if itemID then
        StoreMacroItemID(itemIDs, itemNames, tonumber(itemID))
    end

    local linkedName = value:match("%[(.-)%]")
    if linkedName then
        StoreLowerName(itemNames, linkedName)
    end

    local numeric = tonumber(value)
    if numeric then
        StoreMacroItemID(itemIDs, itemNames, numeric)
        if numeric >= 1 and numeric <= 19 and GetInventoryItemID then
            local ok, equippedItemID = pcall(GetInventoryItemID, "player", numeric)
            if ok then
                StoreMacroItemID(itemIDs, itemNames, equippedItemID)
            end
        end
        return
    end

    if not itemID and not linkedName then
        StoreLowerName(itemNames, value)
        if C_Item and C_Item.GetItemInfo then
            local ok, itemName = pcall(C_Item.GetItemInfo, value)
            if ok then
                StoreLowerName(itemNames, itemName)
            end
        end
    end
end

local function ParseMacroForSpells(macroIndex)
    local spellIDs = {}
    local spellNames = {}
    local itemIDs = {}
    local itemNames = {}

    local _, _, body = GetMacroInfo(macroIndex)
    if not body then return spellIDs, spellNames, itemIDs, itemNames end

    local simpleSpell = GetMacroSpell(macroIndex)
    if simpleSpell then
        spellIDs[simpleSpell] = true
        local spellInfo = C_Spell.GetSpellInfo(simpleSpell)
        if spellInfo and spellInfo.name then
            spellNames[spellInfo.name:lower()] = true
        end
    end

    for line in body:gmatch("[^\r\n]+") do
        local lineLower = line:lower()

        if not lineLower:match("^%s*%-%-") then
            local spellName = nil
            local itemName = nil

            if lineLower:match("/cast") then
                local afterCast = line:match("/[cC][aA][sS][tT]%s*(.*)")
                if afterCast then
                    spellName = CleanMacroCommandPayload(afterCast)
                end
            end

            if not spellName or spellName == "" then
                if lineLower:match("/use") then
                    local afterUse = line:match("/[uU][sS][eE]%s*(.*)")
                    if afterUse then
                        spellName = CleanMacroCommandPayload(afterUse)
                        itemName = spellName
                    end
                end
            end

            if not spellName or spellName == "" then
                if lineLower:match("#showtooltip") then
                    spellName = line:match("#[sS][hH][oO][wW][tT][oO][oO][lL][tT][iI][pP]%s+(.+)")
                    if spellName then
                        spellName = CleanMacroCommandPayload(spellName)
                        itemName = spellName
                    end
                end
            end

            if spellName and spellName ~= "" and spellName ~= "?" then
                spellName = spellName:match("^([^;/]+)")
                if spellName then
                    spellName = spellName:match("^%s*(.-)%s*$")
                end

                if spellName and spellName ~= "" then
                    spellNames[spellName:lower()] = true

                    local spellInfo = C_Spell.GetSpellInfo(spellName)
                    if spellInfo and spellInfo.spellID then
                        spellIDs[spellInfo.spellID] = true
                    end
                end
            end

            if itemName and itemName ~= "" then
                StoreMacroItemToken(itemIDs, itemNames, itemName)
            end
        end
    end

    return spellIDs, spellNames, itemIDs, itemNames
end

local function ProcessActionButton(button)
    if not button then return end

    pressedSpellCandidates[button] = nil
    local action = GetPressedButtonAction(button)
    if not action then return end

    local actionType, id, subType = GetActionInfo(action)
    if type(issecretvalue) == "function"
        and (issecretvalue(actionType) or issecretvalue(id) or issecretvalue(subType)) then
        return -- @secret-policy: reject-secret-ids
    end
    pressedSpellCandidates[button] = pressedCandidatesByAction[action]
    local keybind = nil

    if actionType == "spell" and id then
        keybind = GetKeybindFromActionButton(button, action)
        if keybind then
            if not spellToKeybind[id] then
                spellToKeybind[id] = keybind
            end
            local spellInfo = C_Spell.GetSpellInfo(id)
            if spellInfo and spellInfo.name then
                local nameLower = spellInfo.name:lower()
                if not spellNameToKeybind[nameLower] then
                    spellNameToKeybind[nameLower] = keybind
                end
            end
        end
    elseif actionType == "item" and id then
        keybind = GetKeybindFromActionButton(button, action)
        if keybind then
            if not itemToKeybind[id] then
                itemToKeybind[id] = keybind
            end
            local itemName = C_Item.GetItemInfo(id)
            if itemName then
                local nameLower = itemName:lower()
                if not itemNameToKeybind[nameLower] then
                    itemNameToKeybind[nameLower] = keybind
                end
            end
        end
    elseif actionType == "macro" then
        keybind = GetKeybindFromActionButton(button, action)
        if not keybind then return end

        local macroName = id and GetMacroInfo(id)

        if macroName then
            local macroSpells, macroSpellNames, macroItems, macroItemNames = ParseMacroForSpells(id)

            for spellID in pairs(macroSpells) do
                if not spellToKeybind[spellID] then
                    spellToKeybind[spellID] = keybind
                end
            end
            for spellName in pairs(macroSpellNames) do
                if not spellNameToKeybind[spellName] then
                    spellNameToKeybind[spellName] = keybind
                end
            end
            for itemID in pairs(macroItems) do
                if not itemToKeybind[itemID] then
                    itemToKeybind[itemID] = keybind
                end
            end
            for itemName in pairs(macroItemNames) do
                if not itemNameToKeybind[itemName] then
                    itemNameToKeybind[itemName] = keybind
                end
            end
        else
            local actionText = GetActionText(action)

            if id and id > 0 then
                if not spellToKeybind[id] then
                    spellToKeybind[id] = keybind
                end
                local spellInfo = C_Spell.GetSpellInfo(id)
                if spellInfo and spellInfo.name then
                    local nameLower = spellInfo.name:lower()
                    if not spellNameToKeybind[nameLower] then
                        spellNameToKeybind[nameLower] = keybind
                    end
                end
            end

            if actionText and actionText ~= "" then
                local macroIndex = macroNameToIndex[actionText:lower()]
                if macroIndex then
                    local macroSpells, macroSpellNames, macroItems, macroItemNames = ParseMacroForSpells(macroIndex)
                    for spellID in pairs(macroSpells) do
                        if not spellToKeybind[spellID] then
                            spellToKeybind[spellID] = keybind
                        end
                    end
                    for spellName in pairs(macroSpellNames) do
                        if not spellNameToKeybind[spellName] then
                            spellNameToKeybind[spellName] = keybind
                        end
                    end
                    for itemID in pairs(macroItems) do
                        if not itemToKeybind[itemID] then
                            itemToKeybind[itemID] = keybind
                        end
                    end
                    for itemName in pairs(macroItemNames) do
                        if not itemNameToKeybind[itemName] then
                            itemNameToKeybind[itemName] = keybind
                        end
                    end
                end
            end
        end
    end
end

local function ProcessCachedActionButton(button)
    HookPressedButton(button)
    ProcessActionButton(button)
    local highlighter = QUI._OwnedHighlighter
    if highlighter and highlighter.PrepareActionButton then
        highlighter.PrepareActionButton(button)
    end
end

local function LooksLikeActionButton(frame)
    local objectType = frame:GetObjectType()
    if objectType ~= "Button" and objectType ~= "CheckButton" then return false end
    if frame.action then return true end
    return type(frame.GetAction) == "function"
end

local globalSweepButtons = {}
local globalSweepDone = false

local function RunGlobalActionButtonSweep()
    if globalSweepDone then return end
    globalSweepDone = true

    for globalName, frame in pairs(_G) do
        if type(globalName) == "string" and type(frame) == "table"
            and Helpers.CanAccessTable(frame) and Helpers.CanAccessValue(frame)
            and C_Widget.IsFrameWidget(frame) then
            local ok, isActionButton = QUI.SafeCall("best-effort-style", LooksLikeActionButton, frame)

            if ok and isActionButton then
                table.insert(globalSweepButtons, frame)
            end
        end
    end
end

local function BuildActionButtonCache()
    if actionButtonsCached then return end

    wipe(cachedActionButtons)

    RunGlobalActionButtonSweep()
    for _, btn in ipairs(globalSweepButtons) do
        table.insert(cachedActionButtons, btn)
    end

    local addedButtons = {}
    for _, btn in ipairs(cachedActionButtons) do
        addedButtons[btn] = true
    end

    local buttonPrefixes = {
        "QUI_Bar1Button",
        "QUI_Bar2Button",
        "QUI_Bar3Button",
        "QUI_Bar4Button",
        "QUI_Bar5Button",
        "QUI_Bar6Button",
        "QUI_Bar7Button",
        "QUI_Bar8Button",
        "ActionButton",
        "MultiBarBottomLeftButton",
        "MultiBarBottomRightButton",
        "MultiBarRightButton",
        "MultiBarLeftButton",
        "MultiBar5Button",
        "MultiBar6Button",
        "MultiBar7Button",
        "MultiBarBottomLeftActionButton",
        "MultiBarBottomRightActionButton",
        "MultiBarRightActionButton",
        "MultiBarLeftActionButton",
        "MultiBar5ActionButton",
        "MultiBar6ActionButton",
        "MultiBar7ActionButton",
        "OverrideActionBarButton",
        COMPAT_ACTION_PREFIX_A,
        COMPAT_ACTION_PREFIX_B,
        COMPAT_BAR_PREFIX_C .. "1" .. COMPAT_BAR_BUTTON_SUFFIX_C,
        COMPAT_BAR_PREFIX_C .. "2" .. COMPAT_BAR_BUTTON_SUFFIX_C,
        COMPAT_BAR_PREFIX_C .. "3" .. COMPAT_BAR_BUTTON_SUFFIX_C,
        COMPAT_BAR_PREFIX_C .. "4" .. COMPAT_BAR_BUTTON_SUFFIX_C,
        COMPAT_BAR_PREFIX_C .. "5" .. COMPAT_BAR_BUTTON_SUFFIX_C,
        COMPAT_BAR_PREFIX_C .. "6" .. COMPAT_BAR_BUTTON_SUFFIX_C,
    }

    for _, prefix in ipairs(buttonPrefixes) do
        for i = 1, 12 do
            local button = _G[prefix .. i]
            if button and not addedButtons[button] then
                table.insert(cachedActionButtons, button)
                addedButtons[button] = true
            end
        end
    end

    for i = 1, 180 do
        local button = _G[COMPAT_ACTION_PREFIX_B .. i]
        if button and not addedButtons[button] then
            table.insert(cachedActionButtons, button)
            addedButtons[button] = true
        end
    end

    for i = 1, 120 do
        local button = _G[COMPAT_ACTION_PREFIX_A .. i]
        if button and not addedButtons[button] then
            table.insert(cachedActionButtons, button)
            addedButtons[button] = true
        end
    end

    for i = 1, 10 do
        local button = _G[COMPAT_PET_PREFIX_A .. i]
        if button and not addedButtons[button] then
            table.insert(cachedActionButtons, button)
            addedButtons[button] = true
        end
    end

    for i = 1, 10 do
        local button = _G[COMPAT_STANCE_PREFIX_A .. i]
        if button and not addedButtons[button] then
            table.insert(cachedActionButtons, button)
            addedButtons[button] = true
        end
    end

    table.sort(cachedActionButtons, function(a, b)
        local nameA = (type(a.GetName) == "function") and a:GetName() or ""
        local nameB = (type(b.GetName) == "function") and b:GetName() or ""

        local numA = nameA:match("^" .. COMPAT_ACTION_PREFIX_A .. "(%d+)$")
        local numB = nameB:match("^" .. COMPAT_ACTION_PREFIX_A .. "(%d+)$")
        if numA and numB then
            return tonumber(numA) < tonumber(numB)
        end

        numA = nameA:match("^" .. COMPAT_ACTION_PREFIX_B .. "(%d+)$")
        numB = nameB:match("^" .. COMPAT_ACTION_PREFIX_B .. "(%d+)$")
        if numA and numB then
            return tonumber(numA) < tonumber(numB)
        end

        local barA, slotA = nameA:match("^" .. COMPAT_BAR_PREFIX_C .. "(%d+)" .. COMPAT_BAR_BUTTON_SUFFIX_C .. "(%d+)$")
        local barB, slotB = nameB:match("^" .. COMPAT_BAR_PREFIX_C .. "(%d+)" .. COMPAT_BAR_BUTTON_SUFFIX_C .. "(%d+)$")
        if barA and barB then
            if barA ~= barB then return tonumber(barA) < tonumber(barB) end
            return tonumber(slotA) < tonumber(slotB)
        end

        local priorityA = nameA:match("^" .. COMPAT_ACTION_PREFIX_A) and 1
            or nameA:match("^" .. COMPAT_ACTION_PREFIX_B) and 2
            or nameA:match("^" .. COMPAT_BAR_PREFIX_C) and 3
            or 4
        local priorityB = nameB:match("^" .. COMPAT_ACTION_PREFIX_A) and 1
            or nameB:match("^" .. COMPAT_ACTION_PREFIX_B) and 2
            or nameB:match("^" .. COMPAT_BAR_PREFIX_C) and 3
            or 4
        if priorityA ~= priorityB then
            return priorityA < priorityB
        end

        return false
    end)

    actionButtonsCached = true
end

local function RebuildCache()
    if not IsAnyKeybindFeatureEnabled() then
        lastCacheUpdate = GetTime()
        return
    end

    if InCombatLockdown() then
        QueueRebuildAfterCombat()
        return
    end

    if not actionButtonsCached then
        BuildActionButtonCache()
    end

    wipe(spellToKeybind)
    wipe(spellNameToKeybind)
    wipe(itemToKeybind)
    wipe(itemNameToKeybind)

    wipe(macroNameToIndex)
    for i = 1, 138 do
        local name = GetMacroInfo(i)
        if name then
            macroNameToIndex[name:lower()] = i
        end
    end

    RebuildPressedCandidatesByAction()
    for _, button in ipairs(cachedActionButtons) do
        QUI.SafeCall("best-effort-style", ProcessCachedActionButton, button)
    end

    lastCacheUpdate = GetTime()
    pendingRebuild = false
end

local function GetKeybindForSpell(spellID)
    if not spellID then return nil end

    local now = GetTime()
    if now - lastCacheUpdate > CACHE_UPDATE_INTERVAL then
        RebuildCache()
    end

    local ok, result = pcall(function()
        return spellToKeybind[spellID]
    end)

    if ok then
        return result
    end
    return nil
end

local function GetKeybindForSpellName(spellName)
    if not spellName then return nil end

    local now = GetTime()
    if now - lastCacheUpdate > CACHE_UPDATE_INTERVAL then
        RebuildCache()
    end

    local ok, nameLower = pcall(function() return spellName:lower() end)
    if not ok or not nameLower then return nil end

    return spellNameToKeybind[nameLower]
end

local function GetKeybindForItem(itemID)
    if not itemID then return nil end

    local now = GetTime()
    if now - lastCacheUpdate > CACHE_UPDATE_INTERVAL then
        RebuildCache()
    end

    return itemToKeybind[itemID]
end

local function GetKeybindForItemName(itemName)
    if not itemName then return nil end

    local now = GetTime()
    if now - lastCacheUpdate > CACHE_UPDATE_INTERVAL then
        RebuildCache()
    end

    local ok, nameLower = pcall(function() return itemName:lower() end)
    if not ok or not nameLower then return nil end

    return itemNameToKeybind[nameLower]
end

local function ApplyKeybindToIcon(icon, viewerName)
    local QUICore = _G.QUI and _G.QUI.QUICore
    if not QUICore or not QUICore.db or not QUICore.db.profile then return end

    local settings = GetViewerSettings(viewerName)
    if not settings then return end

    if not settings.showKeybinds then
        local iks = iconKeybindState[icon]
        if iks and iks.text then
            iks.text:Hide()
        end
        return
    end

    local spellID
    local spellName
    local itemID
    local itemName

    local spellEntry = icon._spellEntry
    if not spellEntry and _G.QUI_ResolveCDMFrameEntry then
        spellEntry = _G.QUI_ResolveCDMFrameEntry(icon)
    end
    local customEntry = icon._customCDMEntry
        or (spellEntry and (spellEntry._isCustomEntry or spellEntry._isOwnedEntry) and spellEntry)
    local isItemEntry = customEntry and (customEntry.type == "item" or customEntry.type == "trinket" or customEntry.type == "slot")

    if spellEntry then
        spellID = spellEntry.overrideSpellID or spellEntry.spellID
        if spellEntry.name and type(spellEntry.name) == "string" and spellEntry.name ~= "" then
            spellName = spellEntry.name
        end
    end

    if not spellID then
        local ok, result = pcall(function()
            local id = icon.spellID
            if not id and icon.GetSpellID then
                id = icon:GetSpellID()
            end
            return id
        end)

        if ok and result then
            if type(issecretvalue) == "function" and issecretvalue(result) then
                result = nil
            end
            spellID = result
        end
    end

    if isItemEntry and customEntry and customEntry.id then
        if customEntry.type == "item" then
            itemID = tonumber(customEntry.id)
        elseif customEntry.type == "trinket" or customEntry.type == "slot" then
            itemID = customEntry.itemID or GetInventoryItemID("player", customEntry.id)
        end
        if itemID then
            itemName = C_Item.GetItemInfo(itemID)
        end
    end

    if not spellID and icon.action then
        local actionOk, actionType, id = pcall(GetActionInfo, icon.action)
        if actionOk and actionType == "spell" then
            if type(issecretvalue) == "function" and issecretvalue(id) then
                id = nil
            end
            spellID = id
        end
    end

    if not spellName then
        pcall(function()
            if icon.cooldownInfo and icon.cooldownInfo.name then
                local testOk, _ = pcall(function() return icon.cooldownInfo.name:len() end)
                if testOk then
                    spellName = icon.cooldownInfo.name
                end
            end
            if not spellName and spellID then
                local info = C_Spell.GetSpellInfo(spellID)
                if info and info.name then
                    local testOk, _ = pcall(function() return info.name:len() end)
                    if testOk then
                        spellName = info.name
                    end
                end
            end
        end)
    end

    local keybind = nil
    local baseSpellID = nil

    local overrideKeybind = nil
    local cdmOverridesEnabled = true
    local QUICore_ref = _G.QUI and _G.QUI.QUICore
    if QUICore_ref and QUICore_ref.db and QUICore_ref.db.profile then
        if GetViewerKeybindContext(viewerName) == "customTrackers" then
            cdmOverridesEnabled = QUICore_ref.db.profile.keybindOverridesEnabledTrackers ~= false
        else
            cdmOverridesEnabled = QUICore_ref.db.profile.keybindOverridesEnabledCDM ~= false
        end
    end
    if cdmOverridesEnabled then
        if isItemEntry and itemID then
            overrideKeybind = GetOverrideKeybindForItem(itemID)
        else
            overrideKeybind = GetOverrideKeybind(spellID, nil)
        end
    end
    if overrideKeybind then
        if overrideKeybind == "" then
            local iks = iconKeybindState[icon]
            if iks and iks.text then
                if iks.shownText then
                    iks.text:SetText("")
                    iks.shownText = nil
                end
                if iks.text:IsShown() then iks.text:Hide() end
            end
            return
        end
        keybind = overrideKeybind
    end

    if not keybind and isItemEntry and itemID then
        keybind = GetKeybindForItem(itemID)
    end
    if not keybind and isItemEntry and itemName then
        keybind = GetKeybindForItemName(itemName)
    end

    if not keybind and spellID then
        keybind = GetKeybindForSpell(spellID)
    end

    if not keybind and spellID and not isItemEntry then
        local baseFromInfo = (spellEntry and spellEntry.spellID) or (icon.cooldownInfo and icon.cooldownInfo.spellID)
        if baseFromInfo then
            local compareOk, isDifferent = pcall(function() return baseFromInfo ~= spellID end)
            if compareOk and isDifferent then
                if type(issecretvalue) == "function" and issecretvalue(baseFromInfo) then
                    baseFromInfo = nil
                end
                baseSpellID = baseFromInfo
                if cdmOverridesEnabled then
                    overrideKeybind = GetOverrideKeybind(spellID, baseSpellID)
                end
                if overrideKeybind then
                    if overrideKeybind == "" then
                        local iks = iconKeybindState[icon]
                        if iks and iks.text then
                            if iks.shownText then
                                iks.text:SetText("")
                                iks.shownText = nil
                            end
                            if iks.text:IsShown() then iks.text:Hide() end
                        end
                        return
                    end
                    keybind = overrideKeybind
                else
                    keybind = GetKeybindForSpell(baseSpellID)
                end
            end
        end
    end

    if not keybind and spellID and C_Spell.GetBaseSpell and not isItemEntry then
        local okBase, resultBase = pcall(C_Spell.GetBaseSpell, spellID)
        if okBase and resultBase then
            local compareOk, isDifferent = pcall(function() return resultBase ~= spellID end)
            if compareOk and isDifferent then
                if type(issecretvalue) == "function" and issecretvalue(resultBase) then
                    resultBase = nil
                end
                baseSpellID = resultBase
                if cdmOverridesEnabled then
                    overrideKeybind = GetOverrideKeybind(spellID, baseSpellID)
                end
                if overrideKeybind then
                    if overrideKeybind == "" then
                        local iks = iconKeybindState[icon]
                        if iks and iks.text then
                            if iks.shownText then
                                iks.text:SetText("")
                                iks.shownText = nil
                            end
                            if iks.text:IsShown() then iks.text:Hide() end
                        end
                        return
                    end
                    keybind = overrideKeybind
                else
                    keybind = GetKeybindForSpell(baseSpellID)
                end
            end
        end
    end

    if not keybind and spellName then
        keybind = GetKeybindForSpellName(spellName)
    end

    if not keybind then
        local iks = iconKeybindState[icon]
        if iks and iks.text then
            if not spellID and not itemID and not spellName then
                return
            end
            if iks.shownText then
                iks.text:SetText("")
                iks.shownText = nil
            end
            if iks.text:IsShown() then iks.text:Hide() end
        end
        return
    end

    local fontSize = settings.keybindTextSize or 10
    local anchor = settings.keybindAnchor or "TOPLEFT"
    local offsetX = settings.keybindOffsetX or 2
    local offsetY = settings.keybindOffsetY or -2
    local textColor = settings.keybindTextColor or { 1, 1, 1, 1 }

    local iks = iconKeybindState[icon]
    if not iks then
        iks = {}
        iconKeybindState[icon] = iks
    end

    local textLayerParent = (icon.TextOverlay and icon.TextOverlay.CreateFontString and icon.TextOverlay) or icon

    if iks.textLayer and iks.textLayer.GetParent and iks.textLayer:GetParent() ~= textLayerParent then
        if iks.text then
            iks.text:Hide()
        end
        if iks.textLayer.Hide then
            iks.textLayer:Hide()
        end
        iks.textLayer = nil
        iks.text = nil
        iks.shownText = nil
        iks.anchor, iks.offsetX, iks.offsetY = nil, nil, nil
        iks.font, iks.fontSize, iks.fontOutline = nil, nil, nil
        iks.r, iks.g, iks.b, iks.a = nil, nil, nil, nil
    end
    if not iks.textLayer then
        local template = icon._quiLayoutRestricted and "DisableUntrustedLayoutScriptsTemplate" or nil
        local layer = CreateFrame("Frame", nil, textLayerParent, template)
        layer:SetAllPoints(textLayerParent)
        iks.textLayer = layer
    end
    if iks.textLayer then
        local cooldownLevel = (icon.Cooldown and icon.Cooldown.GetFrameLevel and icon.Cooldown:GetFrameLevel()) or icon:GetFrameLevel()
        local desiredLevel = cooldownLevel + 20
        if iks.textLayer:GetFrameLevel() ~= desiredLevel then
            iks.textLayer:SetFrameLevel(desiredLevel)
        end
        local strataSource = (textLayerParent.GetFrameStrata and textLayerParent) or icon
        if strataSource.GetFrameStrata and iks.textLayer.GetFrameStrata and iks.textLayer:GetFrameStrata() ~= strataSource:GetFrameStrata() then
            iks.textLayer:SetFrameStrata(strataSource:GetFrameStrata())
        end
    end

    if not iks.text then
        local textParent = iks.textLayer or icon
        iks.text = textParent:CreateFontString(nil, "OVERLAY", nil, 7)
        iks.text:SetShadowOffset(1, -1)
        iks.text:SetShadowColor(0, 0, 0, 1)
    elseif iks.textLayer and iks.text:GetParent() ~= iks.textLayer then
        local existingText = iks.text:GetText()
        local shown = iks.text:IsShown()
        iks.text:Hide()
        iks.text = iks.textLayer:CreateFontString(nil, "OVERLAY", nil, 7)
        iks.text:SetShadowOffset(1, -1)
        iks.text:SetShadowColor(0, 0, 0, 1)
        iks.text:SetText(existingText or "")
        if shown then iks.text:Show() end
        iks.anchor, iks.offsetX, iks.offsetY = nil, nil, nil
        iks.font, iks.fontSize, iks.fontOutline = nil, nil, nil
        iks.r, iks.g, iks.b, iks.a = nil, nil, nil, nil
    end

    local curFont = GetGeneralFont()
    local curOutline = GetGeneralFontOutline()
    local r, g, b, a = textColor[1], textColor[2], textColor[3], textColor[4] or 1

    if iks.anchor ~= anchor or iks.offsetX ~= offsetX or iks.offsetY ~= offsetY then
        iks.text:ClearAllPoints()
        local anchorParent = iks.textLayer or icon
        iks.text:SetPoint(anchor, anchorParent, anchor, offsetX, offsetY)
        iks.anchor, iks.offsetX, iks.offsetY = anchor, offsetX, offsetY
    end

    if iks.font ~= curFont or iks.fontSize ~= fontSize or iks.fontOutline ~= curOutline then
        CJKFont(iks.text, curFont, fontSize, curOutline)
        iks.font, iks.fontSize, iks.fontOutline = curFont, fontSize, curOutline
    end

    if iks.r ~= r or iks.g ~= g or iks.b ~= b or iks.a ~= a then
        iks.text:SetTextColor(r, g, b, a)
        iks.r, iks.g, iks.b, iks.a = r, g, b, a
    end

    if keybind then
        if iks.shownText ~= keybind then
            iks.text:SetText(keybind)
            iks.shownText = keybind
        end
        iks.keybind = keybind
        iks.spellID = spellID or itemID or spellName
        if not iks.text:IsShown() then iks.text:Show() end
    else
        if iks.shownText then
            iks.text:SetText("")
            iks.shownText = nil
        end
        if iks.text:IsShown() then iks.text:Hide() end
    end
end

local function ClearKeybindIconState(icon)
    if not icon then return end
    local iks = iconKeybindState[icon]
    if not iks then return end

    if iks.text then
        if iks.shownText then
            iks.text:SetText("")
        end
        if iks.text:IsShown() then iks.text:Hide() end
    end
    iks.shownText = nil
    iks.keybind = nil
    iks.spellID = nil

    if iks.overlay and iks.overlay:IsShown() then
        iks.overlay:Hide()
    end
end

local function SetKeybindOverride(spellID, keybindText)
    if not spellID then return end

    spellID = tonumber(spellID)
    if not spellID or spellID <= 0 then return end

    local overrides = GetSharedOverrides()
    if not overrides then return end

    if keybindText == nil then
        overrides[spellID] = nil
    else
        overrides[spellID] = keybindText
    end

    if _G.QUI_RefreshKeybinds then
        _G.QUI_RefreshKeybinds()
    end

    if _G.QUI_RefreshCustomTrackerKeybinds then
        _G.QUI_RefreshCustomTrackerKeybinds()
    end
end

local function ClearAllKeybindOverrides()
    local overrides = GetSharedOverrides()
    if not overrides then return end

    wipe(overrides)

    if _G.QUI_RefreshKeybinds then
        _G.QUI_RefreshKeybinds()
    end

    if _G.QUI_RefreshCustomTrackerKeybinds then
        _G.QUI_RefreshCustomTrackerKeybinds()
    end
end

local function SetKeybindOverrideForItem(itemID, keybindText)
    if not itemID then return end

    itemID = tonumber(itemID)
    if not itemID or itemID <= 0 then return end

    local overrides = GetSharedOverrides()
    if not overrides then return end
    local key = -itemID

    if keybindText == nil then
        overrides[key] = nil
    else
        overrides[key] = keybindText
    end

    if _G.QUI_RefreshCustomTrackerKeybinds then
        _G.QUI_RefreshCustomTrackerKeybinds()
    end

    if _G.QUI_RefreshKeybinds then
        _G.QUI_RefreshKeybinds()
    end
end

local function GetCustomContainerKeys()
    local core = GetCore()
    if not core or not core.db or not core.db.profile then return end
    local ncdm = core.db.profile.ncdm
    local ct = ncdm and ncdm.containers
    if not ct then return end
    local keys = {}
    for key, settings in pairs(ct) do
        if type(settings) == "table" and not settings.builtIn
            and (settings.containerType == "cooldown" or settings.containerType == "customBar") then
            keys[#keys + 1] = key
        end
    end
    return keys
end

-- <<< QUI_TEST_EXTRACT viewer_children_sweep
local function GetViewerChildren(viewerName)
    local viewer = _G.QUI_GetCDMViewerFrame and _G.QUI_GetCDMViewerFrame(viewerName)
    local out
    if viewer then
        local container = viewer.viewerFrame or viewer
        out = {}
        local children = { container:GetChildren() }
        for i = 1, #children do
            if not children[i]._quiCdmClickSlot then
                out[#out + 1] = children[i]
            end
        end
    end
    if _G.QUI_GetReanchoredCDMFrames then
        local extra = _G.QUI_GetReanchoredCDMFrames(viewerName)
        if extra and #extra > 0 then
            out = out or {}
            for i = 1, #extra do
                out[#out + 1] = extra[i]
            end
        end
    end
    return out
end
-- <<< QUI_TEST_EXTRACT viewer_children_sweep

local function UpdateViewerKeybinds(viewerName)
    local children = GetViewerChildren(viewerName)
    if not children then return end

    for _, child in ipairs(children) do
        if child:IsShown() then
            ApplyKeybindToIcon(child, viewerName)
        end
    end
end

local function ClearStoredKeybinds(viewerName)
    local children = GetViewerChildren(viewerName)
    if not children then return end

    for _, child in ipairs(children) do
        local cks = iconKeybindState[child]
        if cks then
            cks.keybind = nil
            cks.spellID = nil
            cks.shownText = nil
            if cks.text then
                cks.text:SetText("")
                cks.text:Hide()
            end
        end
    end
end

local function ClearAllStoredKeybinds()
    ClearStoredKeybinds("essential")
    ClearStoredKeybinds("utility")
    local customKeys = GetCustomContainerKeys()
    if customKeys then
        for _, key in ipairs(customKeys) do
            ClearStoredKeybinds(key)
        end
    end
end

local function UpdateAllKeybinds()
    lastCacheUpdate = 0
    RebuildCache()

    UpdateViewerKeybinds("essential")
    UpdateViewerKeybinds("utility")
    local customKeys = GetCustomContainerKeys()
    if customKeys then
        for _, key in ipairs(customKeys) do
            UpdateViewerKeybinds(key)
        end
    end
end

local updateTimer
local lastUpdateRequest = 0
local UPDATE_THROTTLE = 0.5

local function ResumePendingRebuild()
    if pendingRebuild and IsAnyKeybindFeatureEnabled() then
        C_Timer.After(0.2, UpdateAllKeybinds)
    end
end

QueueRebuildAfterCombat = function()
    pendingRebuild = true
    QUI.CombatQueue.Enqueue("Keybinds.Rebuild", ResumePendingRebuild, "immediate")
end

local function RunThrottledUpdate()
    local remaining = UPDATE_THROTTLE - (GetTime() - lastUpdateRequest)
    if remaining > 0 then
        updateTimer = C_Timer.NewTimer(remaining, RunThrottledUpdate)
        return
    end

    updateTimer = nil
    if InCombatLockdown() then
        QueueRebuildAfterCombat()
        return
    end
    UpdateAllKeybinds()
end

local function ThrottledUpdate()
    lastUpdateRequest = GetTime()
    if updateTimer then return end
    updateTimer = C_Timer.NewTimer(UPDATE_THROTTLE, RunThrottledUpdate)
end

local eventFrame = CreateFrame("Frame")
local pressedRemapEvents = {
    ACTIONBAR_PAGE_CHANGED = true,
    UPDATE_BONUS_ACTIONBAR = true,
    UPDATE_SHAPESHIFT_FORM = true,
    UPDATE_SHAPESHIFT_FORMS = true,
    UPDATE_STEALTH = true,
    UPDATE_VEHICLE_ACTIONBAR = true,
    UPDATE_OVERRIDE_ACTIONBAR = true,
    UPDATE_POSSESS_BAR = true,
    UPDATE_MULTI_CAST_ACTIONBAR = true,
}

local function RemapPressedSpellCandidates()
    for _, button in ipairs(cachedActionButtons) do
        local action = GetPressedButtonAction(button)
        local candidates = action and pressedCandidatesByAction[action] or nil
        if pressedSpellCandidates[button] ~= candidates then
            DispatchPressedButtonState(button, false)
            pressedSpellCandidates[button] = candidates
        end
    end
end

eventFrame:RegisterEvent("ACTIONBAR_SLOT_CHANGED")
eventFrame:RegisterEvent("UPDATE_BINDINGS")
eventFrame:RegisterEvent("UPDATE_MACROS")
eventFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
eventFrame:RegisterEvent("SPELLS_CHANGED")
eventFrame:RegisterEvent("ACTIONBAR_PAGE_CHANGED")
eventFrame:RegisterEvent("UPDATE_BONUS_ACTIONBAR")
eventFrame:RegisterEvent("UPDATE_SHAPESHIFT_FORM")
eventFrame:RegisterEvent("UPDATE_SHAPESHIFT_FORMS")
eventFrame:RegisterEvent("UPDATE_STEALTH")
eventFrame:RegisterEvent("UPDATE_VEHICLE_ACTIONBAR")
eventFrame:RegisterEvent("UPDATE_OVERRIDE_ACTIONBAR")
eventFrame:RegisterEvent("UPDATE_POSSESS_BAR")
eventFrame:RegisterEvent("UPDATE_MULTI_CAST_ACTIONBAR")

eventFrame:SetScript("OnEvent", function(self, event)
    if event ~= "PLAYER_ENTERING_WORLD" and not IsAnyKeybindFeatureEnabled() then return end

    if event == "PLAYER_ENTERING_WORLD" then
        ClearPressedSpellCandidates()
        C_Timer.After(0.5, function()
            if not IsAnyKeybindFeatureEnabled() then return end
            actionButtonsCached = false
            wipe(iconKeybindCache)
            UpdateAllKeybinds()
        end)
        return
    end

    if event == "UPDATE_BINDINGS" then
        wipe(iconKeybindCache)
        ClearAllStoredKeybinds()
    end

    if InCombatLockdown() and pressedRemapEvents[event] then
        RemapPressedSpellCandidates()
    end
    ThrottledUpdate()
end)

if QUI.WhenLoggedIn then
    QUI.WhenLoggedIn(function()
        C_Timer.After(0.5, function()
            if not IsAnyKeybindFeatureEnabled() then return end
            actionButtonsCached = false
            wipe(iconKeybindCache)
            UpdateAllKeybinds()
        end)
    end)
end

local function HookViewerLayout(viewerName)
    local viewer = _G.QUI_GetCDMViewerFrame and _G.QUI_GetCDMViewerFrame(viewerName)
    if not viewer then return end

    hookedKeybindViewers[viewer] = true
end

local initFrame = CreateFrame("Frame")
initFrame:RegisterEvent("ADDON_LOADED")
initFrame:RegisterEvent("PLAYER_ENTERING_WORLD")

local function HookAllViewerLayouts()
    HookViewerLayout("essential")
    HookViewerLayout("utility")
    local customKeys = GetCustomContainerKeys()
    if customKeys then
        for _, key in ipairs(customKeys) do
            HookViewerLayout(key)
        end
    end
end

initFrame:SetScript("OnEvent", function(self, event, arg)
    if event == "ADDON_LOADED" and arg == "Blizzard_CooldownManager" then
        C_Timer.After(0.5, function()
            HookAllViewerLayouts()
            if IsAnyKeybindFeatureEnabled() then
                UpdateAllKeybinds()
            end
        end)
    elseif event == "PLAYER_ENTERING_WORLD" then
        C_Timer.After(1.0, function()
            HookAllViewerLayouts()
            if IsAnyKeybindFeatureEnabled() then
                UpdateAllKeybinds()
            end
        end)
    end
end)

if QUI.WhenLoggedIn then
    QUI.WhenLoggedIn(function()
        C_Timer.After(1.0, function()
            HookAllViewerLayouts()
            if IsAnyKeybindFeatureEnabled() then
                UpdateAllKeybinds()
            end
        end)
    end)
end

_G.QUI_UpdateViewerKeybinds = function(viewerName)
    if not IsAnyKeybindFeatureEnabled() then return end
    UpdateViewerKeybinds(VIEWER_RESOLVER_KEY[viewerName] or viewerName)
end

local function GetRotationHelperOverlay(icon)
    local iks = iconKeybindState[icon]
    if iks and iks.overlay then
        return iks.overlay
    end

    local template = icon._quiLayoutRestricted and "DisableUntrustedLayoutScriptsTemplate" or nil
    local overlay = CreateFrame("Frame", nil, icon, template)
    overlay:SetAllPoints(icon)
    overlay:SetFrameLevel(icon:GetFrameLevel() + 15)

    local borderSize = 2
    local borders = {}

    borders.top = overlay:CreateTexture(nil, "OVERLAY")
    borders.top:SetColorTexture(0, 1, 0, 0.8)
    borders.top:SetPoint("TOPLEFT", overlay, "TOPLEFT", 0, 0)
    borders.top:SetPoint("TOPRIGHT", overlay, "TOPRIGHT", 0, 0)
    borders.top:SetHeight(borderSize)

    borders.bottom = overlay:CreateTexture(nil, "OVERLAY")
    borders.bottom:SetColorTexture(0, 1, 0, 0.8)
    borders.bottom:SetPoint("BOTTOMLEFT", overlay, "BOTTOMLEFT", 0, 0)
    borders.bottom:SetPoint("BOTTOMRIGHT", overlay, "BOTTOMRIGHT", 0, 0)
    borders.bottom:SetHeight(borderSize)

    borders.left = overlay:CreateTexture(nil, "OVERLAY")
    borders.left:SetColorTexture(0, 1, 0, 0.8)
    borders.left:SetPoint("TOPLEFT", overlay, "TOPLEFT", 0, 0)
    borders.left:SetPoint("BOTTOMLEFT", overlay, "BOTTOMLEFT", 0, 0)
    borders.left:SetWidth(borderSize)

    borders.right = overlay:CreateTexture(nil, "OVERLAY")
    borders.right:SetColorTexture(0, 1, 0, 0.8)
    borders.right:SetPoint("TOPRIGHT", overlay, "TOPRIGHT", 0, 0)
    borders.right:SetPoint("BOTTOMRIGHT", overlay, "BOTTOMRIGHT", 0, 0)
    borders.right:SetWidth(borderSize)

    overlay.borders = borders

    overlay.SetBorderColor = function(self, r, g, b, a)
        for _, tex in pairs(self.borders) do
            tex:SetColorTexture(r, g, b, a or 0.8)
        end
    end

    overlay.SetBorderSize = function(self, size)
        self.borders.top:SetHeight(size)
        self.borders.bottom:SetHeight(size)
        self.borders.left:SetWidth(size)
        self.borders.right:SetWidth(size)
    end

    overlay:Hide()
    if not iks then
        iks = {}
        iconKeybindState[icon] = iks
    end
    iks.overlay = overlay

    return overlay
end

local function ApplyRotationHelperToIcon(icon, settings, nextSpellID, nextBaseSpellID)
    if not settings or not settings.showRotationHelper then
        local iks = iconKeybindState[icon]
        if iks and iks.overlay then
            iks.overlay:Hide()
        end
        return
    end

    local iconSpellID
    local resolvedEntry = icon._spellEntry
    if not resolvedEntry and _G.QUI_ResolveCDMFrameEntry then
        resolvedEntry = _G.QUI_ResolveCDMFrameEntry(icon)
    end
    local ok, result = pcall(function()
        if resolvedEntry then
            return resolvedEntry.overrideSpellID or resolvedEntry.spellID or resolvedEntry.id
        end
        if icon.cooldownID then
            return icon.cooldownID
        end
        if icon.cooldownInfo and icon.cooldownInfo.spellID then
            return icon.cooldownInfo.spellID
        end
        if icon.spellID then
            return icon.spellID
        end
        return nil
    end)

    if ok and result then
        iconSpellID = result
    end

    if not iconSpellID then
        local iks = iconKeybindState[icon]
        if iks and iks.overlay then
            iks.overlay:Hide()
        end
        return
    end

    local isNextSpell = false
    if nextSpellID then
        if iconSpellID == nextSpellID then
            isNextSpell = true
        end
        if not isNextSpell and nextBaseSpellID and iconSpellID == nextBaseSpellID then
            isNextSpell = true
        end
        if not isNextSpell and resolvedEntry then
            local entryBase = resolvedEntry.spellID
            local entryOvr = resolvedEntry.overrideSpellID
            if entryBase and (entryBase == nextSpellID or (nextBaseSpellID and entryBase == nextBaseSpellID)) then
                isNextSpell = true
            elseif entryOvr and (entryOvr == nextSpellID or (nextBaseSpellID and entryOvr == nextBaseSpellID)) then
                isNextSpell = true
            end
        end
        if not isNextSpell and iconSpellID and C_SpellBook and C_SpellBook.FindBaseSpellByID then
            local okBase, resolvedBase = pcall(C_SpellBook.FindBaseSpellByID, iconSpellID)
            if okBase and resolvedBase and resolvedBase ~= iconSpellID then
                if resolvedBase == nextSpellID or (nextBaseSpellID and resolvedBase == nextBaseSpellID) then
                    isNextSpell = true
                end
            end
        end
    end

    local overlay = GetRotationHelperOverlay(icon)

    if isNextSpell then
        local color = settings.rotationHelperColor or { 0, 1, 0, 0.8 }
        local thickness = settings.rotationHelperThickness or 2
        overlay:SetBorderColor(color[1], color[2], color[3], color[4] or 0.8)
        overlay:SetBorderSize(thickness)
        overlay:Show()
    else
        overlay:Hide()
    end
end

local function UpdateViewerRotationHelper(viewerName, nextSpellID, nextBaseSpellID)
    local settings
    local core = GetCore()
    if core and core.db and core.db.profile then
        local viewers = core.db.profile.viewers
        if viewers then
            settings = viewers[VIEWER_DB_KEY[viewerName] or viewerName]
        end
    end

    local function ProcessReanchored()
        if not _G.QUI_GetReanchoredCDMFrames then return end
        local extra = _G.QUI_GetReanchoredCDMFrames(viewerName)
        if not extra then return end
        for i = 1, #extra do
            ApplyRotationHelperToIcon(extra[i], settings, nextSpellID, nextBaseSpellID)
        end
    end

    local CDMIconFactory = QUI.CDMIconFactory
    if CDMIconFactory then
        local pool = CDMIconFactory:GetIconPool(viewerName)
        if pool then
            for _, icon in ipairs(pool) do
                ApplyRotationHelperToIcon(icon, settings, nextSpellID, nextBaseSpellID)
            end
            ProcessReanchored()
            return
        end
    end

    local children = GetViewerChildren(viewerName)
    if not children then return end
    for i = 1, #children do
        ApplyRotationHelperToIcon(children[i], settings, nextSpellID, nextBaseSpellID)
    end
end

local function UpdateAllRotationHelpers(overrideSpellID, baseSpellID)
    local nextSpellID = overrideSpellID
    local nextBaseSpellID = baseSpellID
    if not nextSpellID then
        if not C_AssistedCombat or not C_AssistedCombat.GetNextCastSpell then
            return
        end
        local ok, sid = pcall(C_AssistedCombat.GetNextCastSpell, false)
        if ok then nextSpellID = sid end
        if nextSpellID and C_Spell and C_Spell.GetOverrideSpell then
            nextBaseSpellID = nextSpellID
            local okOvr, ovrID = pcall(C_Spell.GetOverrideSpell, nextSpellID)
            if okOvr and ovrID and ovrID ~= nextSpellID then
                nextSpellID = ovrID
            end
        end
    end

    currentRotationSpellID = nextSpellID
    currentRotationBaseSpellID = nextBaseSpellID

    UpdateViewerRotationHelper("essential", nextSpellID, nextBaseSpellID)
    UpdateViewerRotationHelper("utility", nextSpellID, nextBaseSpellID)
end

-- Explicit "no suggestion": drop the cached spell and hide every overlay
-- without asking GetNextCastSpell again (it may still answer with a stale
-- spell after Assisted Combat went away).
local function ClearAllRotationHelpers()
    currentRotationSpellID = nil
    currentRotationBaseSpellID = nil
    UpdateViewerRotationHelper("essential", nil)
    UpdateViewerRotationHelper("utility", nil)
end

local function ShouldRunRotationHelper()
    local core = GetCore()
    if not core or not core.db or not core.db.profile then return false end

    local viewers = core.db.profile.viewers
    if not viewers then return false end

    local essential = viewers.EssentialCooldownViewer
    local utility = viewers.UtilityCooldownViewer

    return (essential and essential.showRotationHelper) or (utility and utility.showRotationHelper)
end

local SyncRotationHelperPoll

local function RefreshRotationHelper()
    rotationHelperEnabled = ShouldRunRotationHelper()

    if not rotationHelperEnabled then
        UpdateViewerRotationHelper("essential", nil)
        UpdateViewerRotationHelper("utility", nil)
    else
        UpdateAllRotationHelpers()
    end
    if SyncRotationHelperPoll then SyncRotationHelperPoll() end
end

local rotationHelperInitFrame = CreateFrame("Frame")
rotationHelperInitFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
rotationHelperInitFrame:SetScript("OnEvent", function()
    C_Timer.After(1.0, RefreshRotationHelper)
end)

if QUI.WhenLoggedIn then
    QUI.WhenLoggedIn(function()
        C_Timer.After(1.0, RefreshRotationHelper)
    end)
end

QUI._onIconAssigned = function(icon)
    if not rotationHelperEnabled or not currentRotationSpellID then return end
    local entry = icon._spellEntry
    if not entry then return end
    local vType = entry.viewerType
    if vType ~= "essential" and vType ~= "utility" then return end
    local core = GetCore()
    if not core or not core.db or not core.db.profile or not core.db.profile.viewers then return end
    local settings = core.db.profile.viewers[VIEWER_DB_KEY[vType] or vType]
    if settings then
        ApplyRotationHelperToIcon(icon, settings, currentRotationSpellID, currentRotationBaseSpellID)
    end
end

-- Shared next-cast poller.
-- Blizzard only calls UpdateAllAssistedHighlightFramesForSpell from its own
-- OnUpdate poll, and that poll only runs while the "assistedCombatHighlight"
-- CVar is on. OnSetActionSpell fires on spec/loadout changes, not per
-- suggestion. So consumers that hang off those hooks freeze when the CVar is
-- off. This ticker gives them a heartbeat of their own, at Blizzard's own
-- update rate, and only notifies when the suggested spell changes.
local AssistedCombatNext = {}
do
    local subscribers = {}
    local subscriberCount = 0
    local ticker = nil
    local tickerRate = nil
    local lastRaw = nil
    local lastWasSecret = false
    -- nil is a valid "no suggestion" answer, so "nothing delivered yet" needs
    -- its own flag; otherwise the first tick after Reset() could be swallowed.
    local delivered = false
    local lastDispatchWasClear = false
    local available = nil

    local function PollRate()
        local manager = _G.AssistedCombatManager
        local rate = manager and manager.GetUpdateRate and manager:GetUpdateRate()
        if type(rate) ~= "number" or rate <= 0 then rate = 0.2 end
        if rate < 0.1 then rate = 0.1 end
        return rate
    end

    local function RefreshAvailability()
        if not (C_AssistedCombat and C_AssistedCombat.GetNextCastSpell) then
            available = false
            return
        end
        if not C_AssistedCombat.IsAvailable then
            available = true
            return
        end
        local ok, isAvailable = QUI.SafeCall("best-effort-style", C_AssistedCombat.IsAvailable)
        available = ok and (isAvailable == true)
    end

    local function Dispatch(spellID)
        for _, fn in pairs(subscribers) do
            -- keep polling even if one consumer misbehaves
            QUI.SafeCall("bulkhead", fn, spellID)
        end
    end

    local function Tick()
        if subscriberCount == 0 then return end
        local ok, sid = QUI.SafeCall("best-effort-style", C_AssistedCombat.GetNextCastSpell, false)
        if not ok then return end
        if Helpers.IsSecretValue(sid) then
            -- can't compare secrets; notify once on the transition into secrecy
            if not lastWasSecret or not delivered then
                lastWasSecret = true
                lastRaw = nil
                delivered = true
                lastDispatchWasClear = false
                Dispatch(sid)
            end
            return
        end
        lastWasSecret = false
        if delivered and sid == lastRaw then return end
        lastRaw = sid
        delivered = true
        lastDispatchWasClear = false
        Dispatch(sid)
    end

    -- Assisted Combat went away (spec without it, API missing): tell consumers
    -- to drop whatever they last showed, once.
    local function ClearConsumers()
        if subscriberCount == 0 then return end
        if lastDispatchWasClear then return end
        lastRaw = nil
        lastWasSecret = false
        delivered = true
        lastDispatchWasClear = true
        Dispatch(nil)
    end

    local function Stop()
        if ticker then
            ticker:Cancel()
            ticker = nil
            tickerRate = nil
        end
    end

    local function Start()
        if subscriberCount == 0 then Stop() return end
        if available == nil then RefreshAvailability() end
        if not available then
            Stop()
            ClearConsumers()
            return
        end
        if not (C_Timer and C_Timer.NewTicker) then return end
        local rate = PollRate()
        if ticker and tickerRate == rate then return end
        Stop()
        tickerRate = rate
        ticker = C_Timer.NewTicker(rate, Tick)
    end

    function AssistedCombatNext.Subscribe(key, fn)
        if not key or type(fn) ~= "function" then return end
        if not subscribers[key] then subscriberCount = subscriberCount + 1 end
        subscribers[key] = fn
        local clearedBefore = lastDispatchWasClear
        Start()
        -- Consumers typically query the API themselves right before
        -- subscribing and may have painted a stale suggestion. If Assisted
        -- Combat is unavailable, tell this consumer directly: the shared
        -- latch only covers subscribers that were present at the last clear.
        if not available and clearedBefore then
            QUI.SafeCall("bulkhead", fn, nil)
        end
    end

    function AssistedCombatNext.Unsubscribe(key)
        if not key or not subscribers[key] then return end
        subscribers[key] = nil
        subscriberCount = subscriberCount - 1
        if subscriberCount == 0 then Stop() end
    end

    -- Re-evaluate availability/rate and force the next tick to notify.
    function AssistedCombatNext.Reset()
        lastRaw = nil
        lastWasSecret = false
        delivered = false
        RefreshAvailability()
        Start()
    end

    function AssistedCombatNext.IsPolling()
        return ticker ~= nil
    end

    function AssistedCombatNext.GetLast()
        return lastRaw
    end

    -- Test seam: drive a tick without a timer.
    AssistedCombatNext._Tick = Tick

    local resetFrame = CreateFrame("Frame")
    resetFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
    resetFrame:RegisterEvent("PLAYER_SPECIALIZATION_CHANGED")
    resetFrame:RegisterEvent("TRAIT_CONFIG_UPDATED")
    resetFrame:RegisterEvent("CVAR_UPDATE")
    resetFrame:SetScript("OnEvent", function(_, event, cvarName)
        if event == "CVAR_UPDATE" then
            if cvarName ~= "assistedCombatIconUpdateRate" then return end
            Stop()
            Start()
            return
        end
        AssistedCombatNext.Reset()
    end)
end
QUI.AssistedCombatNext = AssistedCombatNext

local ROTATION_HELPER_POLL_KEY = "QUI_CDMRotationHelper"

SyncRotationHelperPoll = function()
    if rotationHelperEnabled then
        AssistedCombatNext.Subscribe(ROTATION_HELPER_POLL_KEY, function(spellID)
            if not rotationHelperEnabled then return end
            if spellID == nil then
                ClearAllRotationHelpers()
                return
            end
            UpdateAllRotationHelpers()
        end)
    else
        AssistedCombatNext.Unsubscribe(ROTATION_HELPER_POLL_KEY)
    end
end

QUI.Keybinds = {
    UpdateAll = UpdateAllKeybinds,
    UpdateViewer = UpdateViewerKeybinds,
    GetKeybindForSpell = GetKeybindForSpell,
    GetKeybindForSpellName = GetKeybindForSpellName,
    GetKeybindForItem = GetKeybindForItem,
    GetKeybindForItemName = GetKeybindForItemName,
    GetOverrides = GetSharedOverrides,
    RebuildCache = RebuildCache,
    SetOverride = SetKeybindOverride,
    SetOverrideForItem = SetKeybindOverrideForItem,
    GetOverrideForItem = GetOverrideKeybindForItem,
    ClearAllOverrides = ClearAllKeybindOverrides,
    ClearIconState = ClearKeybindIconState,
    RefreshRotationHelper = RefreshRotationHelper,
    UpdateAllRotationHelpers = UpdateAllRotationHelpers,
}

_G.QUI_RefreshKeybinds = UpdateAllKeybinds
_G.QUI_RefreshRotationHelper = RefreshRotationHelper
_G.QUI_ClearKeybindIconState = ClearKeybindIconState

if QUI.Registry then
    QUI.Registry:Register("keybinds", {
        refresh = _G.QUI_RefreshKeybinds,
        priority = 50,
        group = "utility",
        importCategories = { "cdm", "customTrackers" },
    })
end
