local _, ns = ...

local History = { auraRevision = 0 }
ns.QUI_GroupFramesHistory = History

local LIMIT = 100
local Helpers = ns.Helpers
local IsSecret = Helpers.IsSecretValue
local undo, redo = {}, {}
local owner = setmetatable({}, { __mode = "v" })
local generation = 0

local function Changed()
    if History.onChanged then History.onChanged() end
end

function History.Reset()
    generation = generation + 1
    History.auraRevision = History.auraRevision + 1
    undo, redo = {}, {}
    Changed()
end

-- Keep only weak identity checks. An entry must never hold a profile, a
-- database binding or a widget callback across a profile switch.
local function CurrentDB()
    local core = Helpers.GetCore()
    local db = core and core.db
    local profile = db and db.profile
    local root = profile and profile.quiGroupFrames
    if IsSecret(root) or type(root) ~= "table" then root = nil end
    local party, raid = root and root.party, root and root.raid
    if db and db ~= owner.db and db.RegisterCallback then
        db.RegisterCallback(History, "OnProfileChanged", History.Reset)
        db.RegisterCallback(History, "OnProfileCopied", History.Reset)
        db.RegisterCallback(History, "OnProfileReset", History.Reset)
    end
    if owner.db ~= db or owner.profile ~= profile or owner.root ~= root
        or owner.party ~= party or owner.raid ~= raid then
        owner.db, owner.profile, owner.root = db, profile, root
        owner.party, owner.raid = party, raid
        History.Reset()
    end
    return root
end

local function IsData(value, seen)
    if IsSecret(value) then return end
    if type(value) ~= "table" then
        return value == nil or type(value) == "boolean" or type(value) == "number" or type(value) == "string"
    end
    if seen[value] then return false end
    seen[value] = true
    for k, v in pairs(value) do
        if IsSecret(k) or (type(k) ~= "string" and type(k) ~= "number") or not IsData(v, seen) then
            return false
        end
    end
    seen[value] = nil
    return true
end

local function At(root, path, length)
    for i = 1, length or #path do
        if IsSecret(root) or type(root) ~= "table" then return nil end
        root = rawget(root, path[i])
    end
    return root
end

-- Record only changed fields. A section copy or a control that changes
-- several dependent fields still occupies one step.
local function Diff(changes, path, before, after)
    if before == after then return end
    if type(before) == "table" and type(after) == "table" then
        for key, old in pairs(before) do
            path[#path + 1] = key
            Diff(changes, path, old, after[key])
            path[#path] = nil
        end
        for key, new in pairs(after) do
            if before[key] == nil then
                path[#path + 1] = key
                Diff(changes, path, nil, new)
                path[#path] = nil
            end
        end
    else
        changes[#changes + 1] = { path = { unpack(path) }, before = before, after = after }
    end
end

local function Snapshot(root, path, keys, omitMissing)
    local value = At(root, path)
    if keys then
        if IsSecret(value) or type(value) ~= "table" then return end
        -- A render may initialize a missing section. Diff its contents so
        -- creating an empty options table doesn't invalidate a later redo.
        local selected = {}
        for key in pairs(keys) do
            local section = rawget(value, key)
            if IsSecret(section) then return end
            if section == nil and not omitMissing then section = {} end
            selected[key] = section
        end
        value = selected
    end
    if IsData(value, {}) then return Helpers.DeepCopy(value), true end
end

-- A setting can be pinned after the edit. Color channels and other
-- nested changes inherit the pin on their parent control.
local function IsPinned(field)
    local pins = ns.Settings.Pins
    local store = pins and pins:GetStore()
    if not store or not next(store.entries) then return false end
    local key = "quiGroupFrames"
    for _, part in ipairs(field.path) do
        key = key .. "." .. part
        if store.entries[key] then return true end
    end
    -- Replacing an entire table must not orphan a pin on a nested control.
    if type(field.before) == "table" or type(field.after) == "table" then
        local prefix = key .. "."
        for pinned in pairs(store.entries) do
            if type(pinned) == "string" and pinned:sub(1, #prefix) == prefix then return true end
        end
    end
    return false
end

-- A single control can also change dependent fields, such as the two
-- growth directions. Only independent sections of a copy can be split.
local function Exclude(changes, isCopy, blocked)
    local excluded
    for _, field in ipairs(changes) do
        if blocked(field) then
            if not isCopy then return {}, changes end
            excluded = excluded or {}
            excluded[field.path[2]] = true
        end
    end
    if not excluded then return changes end
    local kept, dropped = {}, {}
    for _, field in ipairs(changes) do
        local list = excluded[field.path[2]] and dropped or kept
        list[#list + 1] = field
    end
    return kept, dropped
end

local function Begin(mode, path, keys, prepare)
    local root = CurrentDB()
    if not root then return end
    local before, valid = Snapshot(root, path, keys)
    if not valid then return end
    if prepare then prepare(before) end
    local started = generation
    return function()
        local current = CurrentDB()
        if started ~= generation then return end
        local after, ok = Snapshot(current, path, keys)
        if not ok then return end
        local changes = {}
        Diff(changes, path, before, after)
        local isCopy = keys ~= nil
        changes = Exclude(changes, isCopy, IsPinned)
        if #changes == 0 then return end
        undo[#undo + 1] = { mode = mode, changes = changes, isCopy = isCopy }
        if #undo > LIMIT then table.remove(undo, 1) end
        redo = {}
        Changed()
    end
end

local SHARED = {
    externalSkinning = true, iconSkin = true, hiddenPlayers = true,
    partySelfFirst = true, raidSelfFirst = true, raidPerSizePositions = true,
}

local function FindBinding(parent, target, path)
    if IsSecret(parent) or type(parent) ~= "table" then return end
    if parent == target then return path end
    if #path >= 5 then return end
    for key, child in pairs(parent) do
        if not IsSecret(key) and type(key) == "string" and key ~= "elements"
            and not IsSecret(child) and type(child) == "table" then
            path[#path + 1] = key
            if FindBinding(child, target, path) then return path end
            path[#path] = nil
        end
    end
end

local SPOTLIGHT_ACTIONS = {
    enabled = true, filterTank = true, filterHealer = true, filterMode = true, orientation = true,
}

local LAYOUT_ACTIONS = {
    orientation = true, sortMethod = true, sortByRole = true, sortByClass = true,
}

function History.BeginLayout(mode)
    return Begin(mode, { mode, "layout" })
end

function History.Bind(host, mode)
    CurrentDB()
    local bound = generation
    host._quiBeginFormEdit = function(widget)
        local root = CurrentDB()
        local target, key = widget._syncDBTable, widget._syncDBKey
        if bound ~= generation or not root or not target or not key then return end
        -- Account-wide pins and the module enable switch have additional
        -- owners outside this profile.
        local pins = ns.Settings.Pins
        local binding = widget._quiPinBinding
        if pins and binding and pins:IsPinned(binding.path or pins:GetResolvedWidgetPath(binding)) then return end
        if target == root then
            if SHARED[key] then return Begin(mode, { key }) end
            return
        end
        -- Both switches appear on each General page.
        if key == "enabled" and (target == root.party or target == root.raid) then
            return Begin(mode, { target == root.party and "party" or "raid", key })
        end
        local path = FindBinding(root[mode], target, { mode })
        if not path and root.friendlyBosses then
            path = FindBinding(root.friendlyBosses, target, { "friendlyBosses" })
        end
        if not path and mode == "raid" and root.raidSizeOffsets then
            path = FindBinding(root.raidSizeOffsets, target, { "raidSizeOffsets" })
        end
        if not path then return end
        local compound = (path[2] == "spotlight" and SPOTLIGHT_ACTIONS[key])
            or (path[2] == "layout" and LAYOUT_ACTIONS[key])
        if not compound then
            path[#path + 1] = key
        end
        return Begin(mode, path)
    end
end

function History.BeginCopy(mode, keys, source, prepare)
    -- Stage only sections present on the source. Both sides must have the
    -- defaults the destination's tabs would render, without editing the source.
    if not source then return Begin(mode, { mode }, keys) end
    local incoming = Snapshot(source, {}, keys, true)
    if not incoming then return end
    local function PrepareCopy(before)
        for key, value in pairs(incoming) do
            prepare(key, before[key], mode)
            prepare(key, value, mode)
        end
    end
    return Begin(mode, { mode }, keys, PrepareCopy), incoming
end

function History.BucketEditor(mode, bucket)
    CurrentDB()
    local bound = generation
    return function()
        if CurrentDB() and bound == generation then
            return Begin(mode, { mode, "auras", "elements", bucket })
        end
    end
end

function History.Available()
    if not CurrentDB() or (InCombatLockdown and InCombatLockdown()) then return false, false end
    return #undo > 0, #redo > 0
end

local function Matches(value, stored)
    if value == stored then return true end
    if type(value) ~= "table" or type(stored) ~= "table" then return false end
    for key, child in pairs(value) do
        if not Matches(child, stored[key]) then return false end
    end
    for key in pairs(stored) do
        if rawget(value, key) == nil then return false end
    end
    return true
end

-- Once a step is superseded, an older value can coincidentally match the
-- external edit. Invalidate overlapping paths through the rest of this
-- stack, including table replacements and their descendants.
local function DiscardConflicts(stack, dropped)
    local paths = {}
    local function Block(fields)
        for _, field in ipairs(fields) do
            local node = paths
            for i, key in ipairs(field.path) do
                if node[key] == true then break end
                if i == #field.path then
                    node[key] = true
                    break
                end
                node[key] = node[key] or {}
                node = node[key]
            end
        end
    end
    local function Overlaps(field)
        local node = paths
        for _, key in ipairs(field.path) do
            node = node[key]
            if not node then return false end
            if node == true then return true end
        end
        return true
    end
    Block(dropped)
    for i = #stack, 1, -1 do
        local entry = stack[i]
        local kept, removed = Exclude(entry.changes, entry.isCopy, Overlaps)
        if removed then
            Block(removed)
            entry.changes = kept
            if #kept == 0 then table.remove(stack, i) end
        end
    end
end

function History.Replay(forward)
    local canUndo, canRedo = History.Available()
    if (forward and not canRedo) or (not forward and not canUndo) then return end
    local from, to = undo, redo
    local expected, desired = "after", "before"
    if forward then
        from, to = redo, undo
        expected, desired = "before", "after"
    end
    local root = owner.root
    local function Superseded(field)
        if IsPinned(field) then return true end
        local path = field.path
        local parent = At(root, path, #path - 1)
        if IsSecret(parent) or type(parent) ~= "table" then return true end
        local current = rawget(parent, path[#path])
        return not IsData(current, {}) or not Matches(current, field[expected])
    end

    -- Validate every field before writing. Skip obsolete steps on this
    -- click, retaining independent sections of a copy and unrelated edits.
    local entry, pending, dropped
    repeat
        entry = table.remove(from)
        if not entry then
            Changed()
            return
        end
        pending, dropped = Exclude(entry.changes, entry.isCopy, Superseded)
        if dropped then DiscardConflicts(from, dropped) end
    until #pending > 0

    local sections = {}
    for _, field in ipairs(pending) do
        local path = field.path
        if path[1] == entry.mode then sections[path[2]] = true end
        if (path[1] == "party" or path[1] == "raid") and path[2] == "enabled" then
            sections.enabled = true
        end
        local parent = At(root, path, #path - 1)
        parent[path[#path]] = Helpers.DeepCopy(field[desired])
    end
    if sections.auras or sections.healer or sections.targetedSpells then
        History.auraRevision = History.auraRevision + 1
    end
    entry.changes = pending
    to[#to + 1] = entry
    Changed()
    return entry.mode, sections
end
