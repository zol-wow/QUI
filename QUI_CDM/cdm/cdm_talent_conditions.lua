local _, ns = ...

-- Saved on the individual entry as [talent spell ID] = true (require) or
-- false (exclude). Never expand talent IDs into spell families: two choices
-- can replace the same action without being the same talent.
local Conditions = {}
ns.CDMTalentConditions = Conditions

local function Readable(value)
    return not issecretvalue or not issecretvalue(value)
end

local function IsTable(value)
    return Readable(value) and type(value) == "table"
        and (not canaccesstable or canaccesstable(value))
end

local function IsID(value)
    return Readable(value) and type(value) == "number" and value > 0
        and value < 2147483648 and value % 1 == 0
end

function Conditions.Supports(key, db, entry)
    if type(entry) ~= "table" or entry.kind == "aura" then return false end
    if key == "essential" or key == "utility" then return true end
    db = db or ns.CDMShared.GetContainerDB(key)
    return db and db.containerType == "customBar" and db.shape ~= "bar"
end

-- An item can move from Utility to Buff Icons and back. Keep the saved
-- rule but do not apply it to a surface where it cannot be edited.
function Conditions.ForEntry(key, entry, db)
    if entry.talentConditions ~= nil and Conditions.Supports(key, db, entry) then
        return entry.talentConditions
    end
end

local function ReadNode(configID, nodeID, states, choices, staged)
    if not IsID(nodeID) then return end
    local node = C_Traits.GetNodeInfo(configID, nodeID)
    if not IsTable(node) or not IsTable(node.entryIDs) or not Readable(node.subTreeActive)
        or not Readable(node.activeRank) or type(node.activeRank) ~= "number"
        or node.activeRank < 0 or not Readable(node.isVisible)
        or (node.isVisible == false and node.subTreeActive ~= false) then return end
    -- activeRank includes granted ranks. A node may still have an active
    -- entry at rank zero or belong to an inactive hero tree.
    local active
    if staged then
        -- Spending points in the talent UI must not change the live HUD.
        local committed = node.entryIDsWithCommittedRanks
        if not IsTable(committed) then return end
        if #committed > 0 then
            if not IsID(committed[1]) then return end
            active = committed[1]
        end
    elseif node.activeRank > 0 and node.subTreeActive ~= false then
        if not IsTable(node.activeEntry) or not IsID(node.activeEntry.entryID) then return end
        active = node.activeEntry.entryID
    end
    for _, entryID in ipairs(node.entryIDs) do
        if IsID(entryID) then
            local info = C_Traits.GetEntryInfo(configID, entryID)
            if IsTable(info) and IsID(info.definitionID) then
                local definition = C_Traits.GetDefinitionInfo(info.definitionID)
                if IsTable(definition) and IsID(definition.spellID) then
                    local id = definition.spellID
                    if states[id] ~= nil then
                        -- A spell granted by several nodes has no unique choice group.
                        choices[id] = nil
                    elseif #node.entryIDs > 1 then
                        choices[id] = nodeID
                    end
                    states[id] = states[id] or active == entryID
                end
            end
        end
    end
end

local function ReadTree()
    if not (C_ClassTalents and C_ClassTalents.GetActiveConfigID and C_Traits
        and C_Traits.GetConfigInfo and C_Traits.GetTreeNodes and C_Traits.GetNodeInfo
        and C_Traits.GetEntryInfo and C_Traits.GetDefinitionInfo) then return end
    local configID = C_ClassTalents.GetActiveConfigID()
    if not IsID(configID) then return end
    local config = C_Traits.GetConfigInfo(configID)
    if not IsTable(config) or not IsTable(config.treeIDs) then return end
    local staged = C_Traits.ConfigHasStagedChanges and C_Traits.ConfigHasStagedChanges(configID)
    if not Readable(staged) then return end
    local states, choices = {}, {}
    for _, treeID in ipairs(config.treeIDs) do
        if not IsID(treeID) then return end
        local nodes = C_Traits.GetTreeNodes(treeID)
        if not IsTable(nodes) then return end
        for _, nodeID in ipairs(nodes) do
            ReadNode(configID, nodeID, states, choices, staged)
        end
    end
    return states, choices
end

local states, choices
local results = setmetatable({}, { __mode = "k" })
local pending, scheduled, unavailable

-- Called only from list construction and the editor. Even a failed query
-- is cached. An absent key is unknown and cannot satisfy an exclusion.
function Conditions.GetStates()
    if not states then
        if InCombatLockdown() then
            pending = true
            return nil
        end
        local ok, snapshot, groups = ns.SafeCall("park-fail-closed", ReadTree)
        states = ok and snapshot or {}
        choices = ok and groups or {}
        unavailable = not next(states)
    end
    return states
end

function Conditions.Check(rules)
    if rules == nil then return true end
    if not IsTable(rules) then return false, "invalid" end
    if not next(rules) then return true end
    for id, want in pairs(rules) do
        if not IsID(id) or not Readable(want) or type(want) ~= "boolean" then return false, "invalid" end
    end
    local current = Conditions.GetStates()
    local required = {}
    local matches = true
    for id, want in pairs(rules) do
        if not current or current[id] == nil then return false, "unknown" end
        local group = choices[id]
        if want and group then
            if required[group] then return false, "choice" end
            required[group] = true
        end
        if current[id] ~= want then matches = false end
    end
    return matches
end

function Conditions.Matches(rules)
    if rules == nil then return true end
    if not IsTable(rules) then return false end
    if results[rules] == nil then results[rules] = Conditions.Check(rules) end
    return results[rules]
end

function Conditions.MatchesEntry(key, entry, db)
    return Conditions.Matches(Conditions.ForEntry(key, entry, db))
end

-- An alert can arrive on an old frame before the protected layout catches up.
-- Only a previously evaluated, still current rule may announce a transition.
function Conditions.AllowsAlert(entry)
    local rules = entry.talentConditions
    return rules == nil or (IsTable(rules) and results[rules] == true)
end

local function Refresh()
    scheduled = false
    if InCombatLockdown() then return end
    pending = false
    if ns.CDMShared and not ns.CDMShared.IsRuntimeEnabled() then return end
    if _G.QUI_OnSpellDataChanged then _G.QUI_OnSpellDataChanged() end
    if ns.CDMComposer and ns.CDMComposer.RefreshTalentConditions then
        ns.CDMComposer.RefreshTalentConditions()
    end
end

local function ScheduleRefresh()
    if scheduled or InCombatLockdown() then return end
    scheduled = true
    C_Timer.After(0.1, Refresh)
end

local events = CreateFrame("Frame")
for _, event in ipairs({
    "PLAYER_ENTERING_WORLD", "PLAYER_SPECIALIZATION_CHANGED", "PLAYER_TALENT_UPDATE",
    "TRAIT_CONFIG_UPDATED", "TRAIT_CONFIG_LIST_UPDATED", "TRAIT_SUB_TREE_CHANGED", "ACTIVE_COMBAT_CONFIG_CHANGED",
    "SELECTED_LOADOUT_CHANGED", "PLAYER_REGEN_ENABLED", "SPELLS_CHANGED",
}) do
    events:RegisterEvent(event)
end
events:SetScript("OnEvent", function(_, event)
    if event == "SPELLS_CHANGED" and not unavailable then return end
    if event ~= "PLAYER_REGEN_ENABLED" then
        states, choices, unavailable = nil, nil, nil
        if next(results) then
            wipe(results)
            pending = true
        end
    elseif pending then
        wipe(results)
    end
    if pending then ScheduleRefresh() end
end)
