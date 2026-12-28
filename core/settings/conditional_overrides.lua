local _, ns = ...
local Overrides = {}
ns.Settings.Overrides = Overrides

-- Only opt in settings whose consumers can be refreshed live. Never resolve a
-- user-supplied path into the profile, even for imported rules.
local fields
function Overrides:GetFields()
    if fields then return fields end
    fields = {}
    local function section(prefix, title, category)
        return function(key, label, min, max)
            local path = prefix .. "." .. key
            local parts = {}
            for part in path:gmatch("[^.]+") do parts[#parts + 1] = part end
            fields[path] = {
                title = title, label = label, parts = parts, category = category,
                min = min, max = max,
            }
        end
    end

    local function dimensions(add)
        add("width", ns.L["Width"], 20, 800)
        add("height", ns.L["Height"], 8, 200)
    end
    local function textSize(add)
        add("fontSize", ns.L["Font Size"], 6, 48)
    end
    for unit, name in pairs({
        player = ns.L["Player Frame"], target = ns.L["Target Frame"], focus = ns.L["Focus Frame"],
        pet = ns.L["Pet Frame"], targettarget = ns.L["Target of Target"], boss = ns.L["Boss Frames"],
    }) do
        local prefix = "quiUnitFrames." .. unit
        local add = section(prefix, name, "unitFrames")
        dimensions(add)
        add("showName", ns.L["Show Name"])
        add("nameFontSize", ns.L["Name Font Size"], 6, 48)
        add("showHealth", ns.L["Show Health"])
        add("healthFontSize", ns.L["Health Font Size"], 6, 48)
        add("showPowerBar", ns.L["Show Power Bar"])
        add("powerBarHeight", ns.L["Power Bar Height"], 1, 24)
        if unit == "player" or unit == "target" or unit == "focus" then
            add("showPortrait", ns.L["Show Portrait"])
        end
        add = section(prefix .. ".castbar", name .. " / " .. ns.L["Castbar"], "unitFrames")
        dimensions(add)
        textSize(add)
        add("showIcon", ns.L["Show Icon"])
    end
    for unit, name in pairs({ party = ns.L["Party Frames"], raid = ns.L["Raid Frames"] }) do
        local prefix = "quiGroupFrames." .. unit
        local add = section(prefix, name, "groupFrames")
        add("layout.spacing", ns.L["Spacing"], 0, 60)
        add("health.showHealthText", ns.L["Show Health Text"])
        add("health.healthFontSize", ns.L["Health Font Size"], 6, 48)
        add("power.showPowerBar", ns.L["Show Power Bar"])
        add("power.powerBarHeight", ns.L["Power Bar Height"], 1, 24)
        if unit == "party" then
            add("dimensions.partyWidth", ns.L["Width"], 40, 500)
            add("dimensions.partyHeight", ns.L["Height"], 12, 200)
        else
            add("layout.groupSpacing", ns.L["Group Spacing"], 0, 60)
            for size, label in pairs({ small = ns.L["Small"], medium = ns.L["Medium"], large = ns.L["Large"] }) do
                add("dimensions." .. size .. "RaidWidth", label .. " / " .. ns.L["Width"], 40, 500)
                add("dimensions." .. size .. "RaidHeight", label .. " / " .. ns.L["Height"], 12, 200)
            end
        end
    end

    local add = section("crosshair", ns.L["Crosshair"], "castBars")
    add("enabled", ns.L["Enabled"])
    add("onlyInCombat", ns.L["Only in Combat"])
    add("size", ns.L["Size"], 2, 100)
    add("thickness", ns.L["Thickness"], 1, 20)
    add("changeColorOnRange", ns.L["Change Color on Range"])
    add = section("incomingCasts", ns.L["Incoming Casts"], "trackersTimers")
    add("enabled", ns.L["Enabled"])
    add("iconSize", ns.L["Icon Size"], 12, 96)
    add("maxIcons", ns.L["Max Icons"], 1, 10)
    add("spacing", ns.L["Spacing"], 0, 32)
    add("showCooldownText", ns.L["Show Cooldown Text"])
    for key, name in pairs({
        combatText = ns.L["Combat Text"], brzCounter = ns.L["Brez Counter"], lustTimer = ns.L["Lust Timer"],
    }) do
        add = section(key, name, "trackersTimers")
        add("enabled", ns.L["Enabled"])
        textSize(add)
        if key ~= "combatText" then dimensions(add) end
        if key ~= "brzCounter" then
            add("xOffset", ns.L["X Offset"], -4000, 4000)
            add("yOffset", ns.L["Y Offset"], -4000, 4000)
        end
    end

    -- Offsets stay relative to the existing anchor. Parent changes, auto
    -- sizing and frame ownership remain entirely in the layout engine.
    local anchors = {
        playerFrame = ns.L["Player Frame"], targetFrame = ns.L["Target Frame"], petFrame = ns.L["Pet Frame"],
        focusFrame = ns.L["Focus Frame"], totFrame = ns.L["Target of Target"], bossFrames = ns.L["Boss Frames"],
        partyFrames = ns.L["Party Frames"], raidFrames = ns.L["Raid Frames"],
        playerCastbar = ns.L["Player Castbar"], targetCastbar = ns.L["Target Castbar"],
        petCastbar = ns.L["Pet Castbar"], focusCastbar = ns.L["Focus Castbar"], totCastbar = ns.L["Target of Target Castbar"],
        primaryPower = ns.L["Primary Power Bar"], secondaryPower = ns.L["Secondary Power Bar"],
        petBar = ns.L["Pet Action Bar"], stanceBar = ns.L["Stance Bar"],
        cdmEssential = ns.L["CDM Essential Viewer"], cdmUtility = ns.L["CDM Utility Viewer"],
        buffIcon = ns.L["CDM Buff Icons"], buffBar = ns.L["CDM Buff Bars"],
        minimap = ns.L["Minimap"], objectiveTracker = ns.L["Objective Tracker"], crosshair = ns.L["Crosshair"],
        incomingCasts = ns.L["Incoming Casts"], brezCounter = ns.L["Brez Counter"], combatTimer = ns.L["Combat Timer"],
        mplusTimer = ns.L["M+ Timer"], actionTracker = ns.L["Action Tracker"], xpTracker = ns.L["XP Tracker"],
    }
    for i = 1, 8 do anchors["bar" .. i] = ns.L["Action Bar %d"]:format(i) end
    for key, label in pairs(anchors) do
        add = section("frameAnchoring." .. key, ns.L["Position"] .. " / " .. label, "layout")
        add("offsetX", ns.L["X Offset"], -4000, 4000)
        add("offsetY", ns.L["Y Offset"], -4000, 4000)
    end
    return fields
end

function Overrides:BaseValue(profile, path)
    local field = self:GetFields()[path]
    if not field then return end
    local value = profile
    for _, key in ipairs(field.parts) do
        if type(value) ~= "table" then return end
        value = value[key]
    end
    if type(value) == (field.min and "number" or "boolean") then return value end
end

local activities = {
    solo = ns.L["Solo"], party = ns.L["Party"], dungeon = ns.L["Dungeon"], mythic = ns.L["Mythic+"],
    raid = ns.L["Raid"], arena = ns.L["Arena"], battleground = ns.L["Battleground"],
}
Overrides.activities = activities

local function ValidName(name)
    return type(name) == "string" and #name <= 60 and name:find("%S") and not name:find("[|%c]")
end

local function ValidList(list)
    if type(list) ~= "table" or #list > 50 then return false end
    local count = 0
    for key in pairs(list) do
        if type(key) ~= "number" or key < 1 or key > #list or key % 1 ~= 0 then return false end
        count = count + 1
    end
    return count == #list
end

local function KnownKeys(record, allowed)
    if type(record) ~= "table" then return false end
    for key in pairs(record) do
        if not allowed[key] then return false end
    end
    return true
end

local STORE_KEYS = { groups = true, rules = true }
local GROUP_KEYS = { name = true, specs = true }
local RULE_KEYS = { name = true, enabled = true, group = true, activities = true, values = true }

function Overrides:Validate(store)
    if store == nil or (type(store) == "table" and not next(store)) then return true end
    if not KnownKeys(store, STORE_KEYS) or not ValidList(store.groups) or not ValidList(store.rules) then
        return false, ns.L["Invalid override list or more than 50 groups or overrides."]
    end
    local groups, names = {}, {}
    for _, group in ipairs(store.groups) do
        if not KnownKeys(group, GROUP_KEYS) or not ValidName(group.name) or groups[group.name]
            or type(group.specs) ~= "table" or not next(group.specs) then
            return false, ns.L["Choose a unique group name and at least one specialization."]
        end
        groups[group.name] = group.specs
        local count = 0
        for key, selected in pairs(group.specs) do
            count = count + 1
            if count > 100 or selected ~= true or type(key) ~= "string" or #key > 30
                or not (key:match("^%d+$") or key:match("^[A-Z]+:[12]$")) then
                return false, ns.L["Invalid specialization group."]
            end
        end
    end
    for _, rule in ipairs(store.rules) do
        if not KnownKeys(rule, RULE_KEYS) or not ValidName(rule.name) or names[rule.name] then
            return false, ns.L["Choose a unique override name of up to 60 bytes."]
        end
        names[rule.name] = true
        if type(rule.enabled) ~= "boolean" or type(rule.values) ~= "table" or type(rule.activities) ~= "table"
            or (rule.group ~= nil and not groups[rule.group]) or (not rule.group and not next(rule.activities)) then
            return false, ns.L["Select a specialization group or at least one activity."]
        end
        for key, selected in pairs(rule.activities) do
            if not activities[key] or selected ~= true then return false, ns.L["Invalid activity."] end
        end
        for path, value in pairs(rule.values) do
            local field = self:GetFields()[path]
            if not field or (not field.min and type(value) ~= "boolean")
                or (field.min and (type(value) ~= "number" or value < field.min or value > field.max or value ~= value)) then
                return false, ns.L["Unknown setting or invalid override value."]
            end
        end
    end
    return true
end

-- Never infer a solo player, a normal dungeon or a spec from a failed probe.
local function Probe(fn, ...)
    if type(fn) ~= "function" then return end
    local ok, a, b = ns.SafeCall("secret-probe", fn, ...)
    if ok and not ns.Helpers.HasSecretValue(a, b) then return a, b end
end

function Overrides:Activity()
    local inside, kind = Probe(IsInInstance)
    if inside == true then
        if kind == "arena" then return "arena" end
        if kind == "pvp" then return "battleground" end
        if kind == "raid" then return "raid" end
        if kind == "party" then
            if ns.Client and ns.Client.isForever then return "dungeon" end
            local active = Probe(C_ChallengeMode and C_ChallengeMode.IsChallengeModeActive)
            if active == true then return "mythic" end
            if active == false then return "dungeon" end
        end
    elseif inside == false and kind == "none" then
        local grouped = Probe(IsInGroup)
        if grouped == false then return "solo" end
        if grouped == true then
            local raid = Probe(IsInRaid)
            if raid == true then return "raid" end
            if raid == false then return "party" end
        end
    end
end

function Overrides:Spec(index)
    local api = C_SpecializationInfo or {}
    if ns.Client and ns.Client.isForever then
        index = index or Probe(api.GetActiveSpecGroup)
        local _, class = Probe(UnitClass, "player")
        if type(class) == "string" and (index == 1 or index == 2) then
            local label = index == 1 and (_G.TALENT_SPEC_PRIMARY or ns.L["Primary"]) or (_G.TALENT_SPEC_SECONDARY or ns.L["Secondary"])
            return class .. ":" .. index, label
        end
    else
        index = index or Probe(api.GetSpecialization or GetSpecialization)
        if type(index) == "number" and index > 0 then
            local id, name = Probe(api.GetSpecializationInfo or GetSpecializationInfo, index)
            if type(id) == "number" and id > 0 then return tostring(id), name end
        end
    end
end

function Overrides:IsPinned(path)
    local pins = ns.Settings.Pins
    local db = ns.Helpers.GetCore().db
    if pins:IsPinned(path, db) then return true end
    if path:match("^quiGroupFrames%.") or path:match("^frameAnchoring%.partyFrames%.")
        or path:match("^frameAnchoring%.raidFrames%.") then
        return pins:GetEffectiveProfileFeatureSource("groupFrames", db) ~= nil
    end
    return false
end

-- Cache facades only for branches with overrides. Base reads stay live, even
-- when an editor or feature pin replaces a nested settings table. The profile,
-- settings bindings, exports, pin snapshots and layout editor never see these.
local function View(node, base)
    if not node or type(base) ~= "table" then return base end
    if node.base ~= base then
        node.base = base
        node.view = setmetatable({}, {
            __index = function(_, key)
                local value = node.values[key]
                if value == nil then return base[key] end
                if type(value) == "table" then return View(value, base[key]) end
                return value
            end,
            __newindex = base,
        })
    end
    return node.view
end

function Overrides:Runtime(module, base)
    return View(self.tree and self.tree[module], base)
end

function Overrides:Anchor(key, base)
    local anchors = self.tree and self.tree.frameAnchoring
    local node = anchors and anchors.values[key]
    if node and base ~= node.view and self.profile == ns.Helpers.GetProfile() then return View(node, base) end
    return base
end

local function Insert(tree, parts, value)
    for i = 1, #parts - 1 do
        local key = parts[i]
        tree[key] = tree[key] or { values = {} }
        tree = tree[key].values
    end
    tree[parts[#parts]] = value
end

local function Resolve(self, profile, store, spec, activity)
    local groups, matches, winners, values = {}, {}, {}, {}
    for _, group in ipairs(store.groups or {}) do groups[group.name] = group.specs end
    for i, rule in ipairs(store.rules or {}) do
        if rule.enabled and (not rule.group or groups[rule.group][spec])
            and (not next(rule.activities) or rule.activities[activity]) then
            matches[i] = true
            for path, value in pairs(rule.values) do
                if self:BaseValue(profile, path) ~= nil and not self:IsPinned(path) then
                    winners[path], values[path] = i, value
                end
            end
        end
    end
    return matches, winners, values
end

local function RefreshChanges(before, after, profileChanged)
    local changed, categories = {}, {}
    local function Compare(a, b)
        for path, value in pairs(a) do
            if profileChanged or b[path] ~= value then
                local category = fields[path].category
                if not changed[category] then
                    changed[category] = true
                    categories[#categories + 1] = category
                end
            end
        end
    end
    Compare(before, after)
    Compare(after, before)
    if #categories > 0 and ns.Registry then
        if not changed.layout then categories[#categories + 1] = "layout" end
        ns.Registry:RefreshByCategories(categories)
    end
end

local function RequestRefresh()
    Overrides:Request()
end

function Overrides:Refresh(force)
    local core = ns.Helpers.GetCore()
    local profile = core.db and core.db.profile
    if not profile then return end
    -- Copy and reset reuse the profile table. Layout Mode must clear the old
    -- overrides before it snapshots positions, even while replay is parked.
    local inCombat = InCombatLockdown and InCombatLockdown()
    if inCombat or (core._parkedProfileChange and not self.paused) then
        self.pending = true
        if inCombat then
            ns.CombatQueue.Enqueue("ConditionalOverrides", RequestRefresh, "deferred")
        end
        return
    end
    local store = rawget(profile, "conditionalOverrides")
    local spec, specName = self:Spec()
    local activity = self:Activity()
    local profileChanged = self.profile ~= profile
    if not force and not self.pending and not profileChanged and self.store == store
        and self.spec == spec and self.activity == activity then return end
    self.pending = nil
    self.profile, self.store = profile, store
    self.spec, self.specName, self.activity = spec, specName, activity
    local valid, reason = self:Validate(store)
    self.error = reason
    local before = self.values or {}
    local active = valid and not self.paused and store and next(store)
    self.matches, self.winners, self.values = Resolve(self, profile, active and store or {}, spec, activity)
    self.tree = next(self.values) and {} or nil
    for path, value in pairs(self.values) do
        Insert(self.tree, fields[path].parts, value)
    end
    if ns.QUI_Anchoring and ns.QUI_Anchoring.InvalidateAnchorGraph then
        ns.QUI_Anchoring:InvalidateAnchorGraph()
    end
    -- While a combat switch was deferred, consumers could only see the new
    -- profile's base settings. Repaint even when both sets of rules agree.
    RefreshChanges(before, self.values, profileChanged)
    if self.onChanged then ns.SafeCall("bulkhead", self.onChanged) end
end

function Overrides:SetLayoutMode(active)
    local hadOverrides = self.tree ~= nil
    self.paused = active
    self:Refresh(true)
    -- Layout Mode snapshots geometry immediately. Size changes affect
    -- dependent anchors even when no offset was overridden.
    if active and hadOverrides and _G.QUI_ApplyAllFrameAnchors and not InCombatLockdown() then
        _G.QUI_ApplyAllFrameAnchors(true)
    end
end

function Overrides:Commit(profile, original, candidate)
    if not profile or profile ~= ns.Helpers.GetProfile() or rawget(profile, "conditionalOverrides") ~= original then
        return false, ns.L["The profile changed. Reopen Overrides to edit it."]
    end
    if self.paused or (InCombatLockdown and InCombatLockdown()) or ns.Helpers.GetCore()._parkedProfileChange then
        return false, ns.L["Finish combat, Layout Mode or the pending profile change before editing overrides."]
    end
    if type(candidate) ~= "table" then return false, ns.L["Invalid override list or more than 50 groups or overrides."] end
    local valid, reason = self:Validate(candidate)
    if not valid then return false, reason end
    -- Keep untouched and reset profiles free of storage for this feature.
    profile.conditionalOverrides = next(candidate) and candidate or nil
    self:Refresh(true)
    return true
end

-- Run after spec profile switches and coalesce roster bursts. With no rules
-- and no open editor, ignore activity changes entirely.
function Overrides:Request(force)
    local profile = ns.Helpers.GetProfile()
    local store = profile and rawget(profile, "conditionalOverrides")
    if not self.onChanged and not (self.values and next(self.values)) and
        (type(store) ~= "table" or type(store.rules) ~= "table" or not next(store.rules)) then return end
    if force then self.pending = true end
    if self.queued then return end
    self.queued = true
    C_Timer.After(0, function()
        self.queued = nil
        self:Refresh()
    end)
end

if ns.Addon and ns.Addon.RegisterPostInitialize then
    ns.Addon:RegisterPostInitialize(function()
        local frame = CreateFrame("Frame")
        frame:RegisterEvent("PLAYER_ENTERING_WORLD")
        frame:RegisterEvent("ZONE_CHANGED_NEW_AREA")
        frame:RegisterEvent("GROUP_ROSTER_UPDATE")
        if ns.Client and ns.Client.isForever then
            frame:RegisterEvent("ACTIVE_TALENT_GROUP_CHANGED")
        else
            frame:RegisterUnitEvent("PLAYER_SPECIALIZATION_CHANGED", "player")
            frame:RegisterEvent("CHALLENGE_MODE_START")
            frame:RegisterEvent("CHALLENGE_MODE_RESET")
            frame:RegisterEvent("CHALLENGE_MODE_COMPLETED")
        end
        frame:SetScript("OnEvent", function() Overrides:Request() end)
        ns.Settings.Pins:Subscribe("*", function() Overrides:Request(true) end)
        Overrides:Request(true)
    end)
end
