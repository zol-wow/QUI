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

-- Different specs can share both spells and hero paths. One selected copy
-- proves presence, while absence requires every copy to be readable.
local UNKNOWN = {}
local function MergeSelection(states, id, active, entryID)
    if active == entryID then
        states[id] = true
    elseif not states[id] then
        states[id] = active == nil and UNKNOWN or false
    end
end

-- An entry ID means selected, false means known absent, nil means unreadable.
local function ActiveEntry(node, committedTrees)
    if not Readable(node.subTreeActive) or not Readable(node.isVisible) or not Readable(node.subTreeID)
        or (node.subTreeID ~= nil and not IsID(node.subTreeID))
        or not Readable(node.activeRank) or type(node.activeRank) ~= "number"
        or node.activeRank < 0 then return end

    if committedTrees and node.subTreeID then
        -- Both visibility and subTreeActive can reflect the previewed path.
        local selected = committedTrees[node.subTreeID]
        if selected == UNKNOWN then return end
        if selected ~= true then return selected end
    elseif node.isVisible == false or node.subTreeActive == false then
        return false
    end
    if committedTrees then
        local committed = node.entryIDsWithCommittedRanks
        if not IsTable(committed) then return end
        if #committed > 0 then
            if IsID(committed[1]) then return committed[1] end
            return
        end
        -- Free ranks have no committed purchase. Only the excess over
        -- purchased ranks can be counted while a new point is staged.
        if node.activeRank == 0 then return false end
        if not Readable(node.ranksPurchased) or type(node.ranksPurchased) ~= "number"
            or node.ranksPurchased < 0 then return end
        if node.activeRank <= node.ranksPurchased then return false end
    end
    -- activeRank includes granted ranks. A rank-zero node can still have an entry.
    if node.activeRank == 0 then return false end
    if IsTable(node.activeEntry) and IsID(node.activeEntry.entryID) then return node.activeEntry.entryID end
end

local function RecordSpell(tree, nodeID, node, id, entryID, active)
    MergeSelection(tree.states, id, active, entryID)
    -- Readable off-spec copies still prove absence for shared exclusions.
    -- Offer inactive hero paths only when available to this specialization.
    if active == nil then return end
    if node.subTreeID then
        if not tree.heroPaths[node.subTreeID] then return end
    elseif node.isVisible == false then
        return
    end
    if tree.visible[id] then
        tree.choices[id] = nil
    elseif #node.entryIDs > 1 then
        tree.choices[id] = nodeID
    end
    tree.visible[id] = true
end

local function ReadNode(tree, nodeID, node, committedTrees)
    local active = ActiveEntry(node, committedTrees)
    for _, entryID in ipairs(node.entryIDs) do
        local info = IsID(entryID) and C_Traits.GetEntryInfo(tree.configID, entryID)
        if IsTable(info) then
            if committedTrees and IsID(info.subTreeID) then
                -- Only SubTreeSelection entries have a subTreeID.
                MergeSelection(committedTrees, info.subTreeID, active, entryID)
            elseif IsID(info.definitionID) then
                local definition = C_Traits.GetDefinitionInfo(info.definitionID)
                if IsTable(definition) and IsID(definition.spellID) then
                    RecordSpell(tree, nodeID, node, definition.spellID, entryID, active)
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
    local tree = { configID = configID, states = {}, visible = {}, choices = {}, heroPaths = {} }
    local paths = C_ClassTalents.GetHeroTalentSpecsForClassSpec
        and C_ClassTalents.GetHeroTalentSpecsForClassSpec(configID)
    if IsTable(paths) then
        for _, id in ipairs(paths) do
            if IsID(id) then tree.heroPaths[id] = true end
        end
    end
    local committedTrees, heroNodes
    if staged then committedTrees, heroNodes = {}, {} end
    for _, treeID in ipairs(config.treeIDs) do
        if not IsID(treeID) then return end
        local nodes = C_Traits.GetTreeNodes(treeID)
        if not IsTable(nodes) then return end
        for _, nodeID in ipairs(nodes) do
            local node = IsID(nodeID) and C_Traits.GetNodeInfo(configID, nodeID)
            if IsTable(node) and IsTable(node.entryIDs) then
                if staged and IsID(node.subTreeID) then
                    heroNodes[nodeID] = node
                else
                    ReadNode(tree, nodeID, node, committedTrees)
                end
            end
        end
    end
    -- A hero node can precede its selector in GetTreeNodes.
    if heroNodes then
        for nodeID, node in pairs(heroNodes) do ReadNode(tree, nodeID, node, committedTrees) end
    end
    for id, state in pairs(tree.states) do
        if state == UNKNOWN then tree.states[id], tree.visible[id] = nil, nil end
    end
    return tree
end

local snapshot
local results = setmetatable({}, { __mode = "k" })
local pending, scheduled, unavailable
local Invalidate

local function InvalidateAfterCombat()
    ns.CombatQueue.Enqueue("CDM.TalentConditions", Invalidate, "immediate")
end

-- Called only from list construction and the editor. Even a failed query
-- is cached. An absent key is unknown and cannot satisfy an exclusion.
function Conditions.GetStates()
    if not snapshot then
        if InCombatLockdown() and not ns._inInitSafeWindow then
            pending = true
            InvalidateAfterCombat()
            return nil
        end
        local ok, tree = ns.SafeCall("park-fail-closed", ReadTree)
        snapshot = ok and tree or { states = {}, visible = {}, choices = {} }
        unavailable = not next(snapshot.states)
        if unavailable and InCombatLockdown() then
            pending = true
            InvalidateAfterCombat()
        end
    end
    return snapshot.states, snapshot.visible
end

function Conditions.Check(rules)
    if rules == nil then return true end
    if not IsTable(rules) then return false, "invalid" end
    if not next(rules) then return true end
    for id, want in pairs(rules) do
        if not IsID(id) or not Readable(want) or type(want) ~= "boolean" then return false, "invalid" end
    end
    local current = Conditions.GetStates()
    if not current then return false, "unknown" end
    local required = {}
    local matches = true
    for id, want in pairs(rules) do
        if current[id] == nil then return false, "unknown" end
        local group = snapshot.choices[id]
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
    if results[rules] ~= nil then return results[rules] end
    local matches = Conditions.Check(rules)
    -- A blocked lookup before the reload safe window is not a result.
    if snapshot then results[rules] = matches end
    return matches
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

local function EditorOpen()
    return ns.CDMComposer and ns.CDMComposer.IsTalentEditorOpen and ns.CDMComposer.IsTalentEditorOpen()
end

local function Refresh()
    scheduled = false
    if InCombatLockdown() then
        InvalidateAfterCombat()
        return
    end
    local refreshRuntime = pending
    pending = false
    if refreshRuntime and (not ns.CDMShared or ns.CDMShared.IsRuntimeEnabled())
        and _G.QUI_OnSpellDataChanged then _G.QUI_OnSpellDataChanged() end
    if ns.CDMComposer and ns.CDMComposer.RefreshTalentConditions then
        ns.CDMComposer.RefreshTalentConditions(refreshRuntime)
    end
end

local function ScheduleRefresh()
    if InCombatLockdown() then
        InvalidateAfterCombat()
        return
    end
    if scheduled then return end
    scheduled = true
    C_Timer.After(0.1, Refresh)
end

Invalidate = function()
    snapshot, unavailable = nil, nil
    if next(results) then
        wipe(results)
        pending = true
    end
    if pending or EditorOpen() then ScheduleRefresh() end
end

local events = CreateFrame("Frame")
for _, event in ipairs({
    "PLAYER_ENTERING_WORLD", "PLAYER_SPECIALIZATION_CHANGED", "PLAYER_TALENT_UPDATE",
    "TRAIT_CONFIG_UPDATED", "TRAIT_CONFIG_LIST_UPDATED", "TRAIT_SUB_TREE_CHANGED", "ACTIVE_COMBAT_CONFIG_CHANGED",
    "SELECTED_LOADOUT_CHANGED", "SPELLS_CHANGED",
}) do
    events:RegisterEvent(event)
end
events:SetScript("OnEvent", function(_, event, arg1, isReload)
    if event == "SPELLS_CHANGED" and not unavailable then return end
    if event == "PLAYER_SPECIALIZATION_CHANGED" and (not Readable(arg1) or arg1 ~= "player") then return end
    if event == "TRAIT_CONFIG_UPDATED" and snapshot and snapshot.configID
        and IsID(arg1) and arg1 ~= snapshot.configID then return end

    -- Updates to the same config can describe a draft. Only a spec/config
    -- switch or reload makes the last usable combat snapshot unsafe.
    if snapshot and not unavailable and InCombatLockdown()
        and event ~= "PLAYER_SPECIALIZATION_CHANGED" and event ~= "ACTIVE_COMBAT_CONFIG_CHANGED"
        and not (event == "PLAYER_ENTERING_WORLD" and isReload) then
        InvalidateAfterCombat()
        return
    end
    Invalidate()
end)
