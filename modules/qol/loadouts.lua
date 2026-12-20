local _, ns = ...
local H = ns.Helpers
local Specs = C_SpecializationInfo or {}
local Gear = _G.C_EquipmentSet or {}
local Talents = C_ClassTalents or {}
local Traits = C_Traits or {}
local forever = ns.Client and ns.Client.isForever
local Manager = { forever = forever }
ns.Loadouts = Manager

-- Equipment and saved build IDs are local to the character. Keep both the
-- assignments and permission to use them out of shared/exported profiles.
function Manager.Settings()
    local db = ns.Addon and ns.Addon.db
    local settings = db and db.char and db.char.loadouts
    if type(settings) == "table" and type(settings.rules) == "table"
        and type(settings.preferredGroups) == "table" then return settings end
end

Manager.activities = {
    { value = "none", text = ns.L["Open World"] },
    { value = "party", text = ns.L["Dungeon"] },
    { value = "keystone", text = ns.L["Mythic+"] },
    { value = "raid", text = ns.L["Raid"] },
    { value = "scenario", text = ns.L["Delves & Scenarios"] },
    { value = "pvp", text = ns.L["Battleground"] },
    { value = "arena", text = ns.L["Arena"] },
}

local function Number(value)
    if not H.IsSecretValue(value) and type(value) == "number" and value >= 0 and value % 1 == 0 then
        return value
    end
end

local function Name(value)
    if not H.IsSecretValue(value) and type(value) == "string" and value ~= "" then return value end
end

local function Readable(value)
    return not H.IsSecretValue(value) and type(value) == "table" and H.CanAccessTable(value)
end

function Manager.Find(options, value)
    for _, option in ipairs(options) do
        if option.value == value then return option end
    end
end

local function GroupCount()
    local count = _G.GetNumSpecGroups and Number(_G.GetNumSpecGroups())
    return count and math.min(count, 2) or 0
end

local function SpecInfo(index)
    if forever then
        if index <= GroupCount() then
            if index == 1 then return index, Name(_G.DUAL_SPEC_PRIMARY) or ns.L["Primary"] end
            return index, Name(_G.DUAL_SPEC_SECONDARY) or ns.L["Secondary"]
        end
    elseif Specs.GetSpecializationInfo then
        local id, name = Specs.GetSpecializationInfo(index)
        if Number(id) and id > 0 then return id, Name(name) end
    end
end

function Manager.Specializations()
    local results = {}
    local count = forever and GroupCount() or (GetNumSpecializations and Number(GetNumSpecializations()))
    for index = 1, count or 0 do
        local id, name = SpecInfo(index)
        if id and name then results[#results + 1] = { value = id, text = name } end
    end
    return results
end

function Manager.Context()
    local getIndex = Specs.GetSpecialization
    if forever then getIndex = Specs.GetActiveSpecGroup end
    if not getIndex or not GetInstanceInfo then return end
    local index = Number(getIndex())
    if not index or index == 0 then return end
    local spec, name = SpecInfo(index)
    if not spec or not name then return end
    local _, kind, difficulty = GetInstanceInfo()
    if not Name(kind) then return end
    if kind == "party" and not forever and _G.C_DelvesUI and _G.C_DelvesUI.HasActiveDelve then
        local delve = H.SafeValue(_G.C_DelvesUI.HasActiveDelve())
        if delve == nil then return end
        if delve then kind = "scenario" end
    end
    if kind == "party" then
        if not Number(difficulty) or difficulty == 0 then return end
        if difficulty == 8 then kind = "keystone" end
    end
    local activity = Manager.Find(Manager.activities, kind)
    if activity then
        return { spec = spec, activity = kind, label = name .. " / " .. activity.text }
    end
end

local function RuleKey(spec, activity)
    return spec .. "/" .. activity
end

function Manager.Rule(spec, activity)
    local settings = Manager.Settings()
    local rule = settings and spec and activity and settings.rules[RuleKey(spec, activity)]
    if type(rule) == "table" then return rule end
end

function Manager.Save(spec, activity, rule)
    local settings = Manager.Settings()
    if not settings or not spec or not activity then return end
    settings.rules[RuleKey(spec, activity)] = rule
    Manager.Edited()
end

local function EquipmentInfo(id)
    if not Gear.GetEquipmentSetInfo then return end
    local ok, name, _, actual, equipped, _, _, _, lost = ns.SafeCall("compat", Gear.GetEquipmentSetInfo, id)
    if ok and Name(name) and Number(actual) == id then
        return { value = id, text = name, equipped = H.SafeValue(equipped), lost = Number(lost) }
    end
end

function Manager.Equipment()
    local options = {}
    if not Gear.CanUseEquipmentSets or H.SafeValue(Gear.CanUseEquipmentSets()) ~= true
        or not Gear.GetEquipmentSetIDs then return options end
    local ids = Gear.GetEquipmentSetIDs()
    if Readable(ids) then
        for _, id in ipairs(ids) do
            if Number(id) then options[#options + 1] = EquipmentInfo(id) end
        end
    end
    return options
end

function Manager.Builds(spec)
    local options = {}
    if forever or not spec or not Talents.GetConfigIDsBySpecID or not Traits.GetConfigInfo then return options end
    local ok, ids = ns.SafeCall("compat", Talents.GetConfigIDsBySpecID, spec)
    if ok and Readable(ids) then
        for _, id in ipairs(ids) do
            if Number(id) and id > 0 then
                local found, info = ns.SafeCall("compat", Traits.GetConfigInfo, id)
                if found and Readable(info) and Name(info.name) then
                    options[#options + 1] = { value = id, text = info.name }
                end
            end
        end
    end
    return options
end

-- Keep names alongside IDs. A deleted set can leave an ID free for reuse.
-- Never silently follow a name to a different ID or equip a replacement.
function Manager.Match(options, saved)
    if type(saved) ~= "table" then return end
    local option = Manager.Find(options, saved.id)
    if option and saved.name == option.text then return option end
end

function Manager.SelectedBuild(spec)
    if not forever and spec and Talents.GetLastSelectedSavedConfigID and Talents.GetStarterBuildActive
        and H.SafeValue(Talents.GetStarterBuildActive()) == false then
        return Number(Talents.GetLastSelectedSavedConfigID(spec))
    end
end

function Manager.CheckGear(saved)
    local option = Manager.Match(Manager.Equipment(), saved)
    if not option then return nil, ns.L["Equipment set missing or renamed. Select it again."] end
    if option.equipped == true then return true end
    if option.equipped ~= false or not option.lost or not Gear.EquipmentSetContainsLockedItems
        or not Gear.UseEquipmentSet then return nil, ns.L["Check this set in Equipment Manager."] end
    if option.lost > 0 then return nil, ns.L["Some equipment is missing. Check your bags."] end
    if H.SafeValue(Gear.EquipmentSetContainsLockedItems(option.value)) ~= false then
        return nil, ns.L["Equipment is locked. Try again when your items are available."]
    end
    return false
end

local confirm = ns.L["Review and apply the build in Talents, then try again."]
local unavailable = ns.L["Talent data unavailable. Open Talents and try again."]

local function NoEdits(id)
    if not Number(id) or not Traits.ConfigHasStagedChanges then return false end
    local ok, staged = ns.SafeCall("compat", Traits.ConfigHasStagedChanges, id)
    return ok and H.SafeValue(staged) == false
end

local function BuildString(id)
    if not Traits.GenerateImportString then return end
    local ok, value = ns.SafeCall("compat", Traits.GenerateImportString, id)
    if ok then return Name(value) end
end

function Manager.CheckTalents(task, current)
    if forever then
        if task.spec > GroupCount() then return nil, unavailable end
        if task.spec == current then return true end
        if not Specs.SetActiveSpecGroup or not Specs.GetCombatConfigIDForSpecGroup then return nil, unavailable end
        if not NoEdits(Specs.GetCombatConfigIDForSpecGroup(current))
            or not NoEdits(Specs.GetCombatConfigIDForSpecGroup(task.spec)) then return nil, confirm end
        return false
    end

    local builds = Manager.Builds(task.spec)
    local target = Manager.Match(builds, task.build)
    if not target then return nil, ns.L["Talent build missing or renamed. Select it again."] end
    if not Talents.GetActiveConfigID or not Talents.GetLastSelectedSavedConfigID
        or not Talents.GetStarterBuildActive then return nil, unavailable end
    local active = Number(Talents.GetActiveConfigID())
    if not active or not NoEdits(active) then return nil, confirm end
    local selected = Manager.SelectedBuild(task.spec)
    -- Leaving the default build needs confirmation. Never discard edits or
    -- toggle starter mode, including on an explicit Apply click.
    if not selected or not Manager.Find(builds, selected) then return nil, confirm end
    local applied = BuildString(active)
    local expected = BuildString(target.value)
    if not applied or not expected then return nil, unavailable end
    if applied ~= BuildString(selected) then return nil, confirm end
    if selected == target.value then return true end
    if not Talents.CanEditTalents or not Talents.LoadConfig or not Talents.UpdateLastSelectedSavedConfigID
        or not Enum or not Enum.LoadConfigResult then return nil, unavailable end
    local canEdit, reason = Talents.CanEditTalents()
    if H.SafeValue(canEdit) ~= true then return nil, Name(reason) or confirm end
    task.active, task.selected, task.expected = active, selected, expected
    return false
end

function Manager.StartTalents(task)
    if forever then
        local ok = ns.SafeCall("park-fail-closed", Specs.SetActiveSpecGroup, task.spec)
        if not ok then return nil, confirm end
        return "pending"
    end

    -- The name/index switch commands have execution restrictions. Load only a
    -- validated saved ID. Ready means the client still needs a manual apply.
    local ok, result, reason = ns.SafeCall("park-fail-closed", Talents.LoadConfig, task.build.id, true)
    if not ok or not Number(result) then return nil, confirm end
    if result == Enum.LoadConfigResult.NoChangesNecessary then return "check" end
    if result == Enum.LoadConfigResult.LoadInProgress then return "pending" end
    if result == Enum.LoadConfigResult.Error then return nil, Name(reason) or ns.L["Talent switch failed."] end
    return nil, confirm
end

-- The active config ID identifies the spec's working copy, not the saved
-- build. Only update the native selection after verifying the actual talents.
function Manager.VerifyTalents(task)
    local active = Number(Talents.GetActiveConfigID())
    local selected = Number(Talents.GetLastSelectedSavedConfigID(task.spec))
    if active ~= task.active or not NoEdits(active) or H.SafeValue(Talents.GetStarterBuildActive()) ~= false
        or (selected ~= task.selected and selected ~= task.build.id)
        or not Manager.Match(Manager.Builds(task.spec), task.build)
        or BuildString(active) ~= task.expected or BuildString(task.build.id) ~= task.expected then
        return nil, confirm
    end
    if selected ~= task.build.id then
        local ok = ns.SafeCall("park-fail-closed", Talents.UpdateLastSelectedSavedConfigID, task.spec, task.build.id)
        if not ok or Number(Talents.GetLastSelectedSavedConfigID(task.spec)) ~= task.build.id then return nil, confirm end
    end
    return true
end

function Manager.Equip(id)
    local ok, accepted = ns.SafeCall("park-fail-closed", Gear.UseEquipmentSet, id)
    return ok and H.SafeValue(accepted) == true
end
