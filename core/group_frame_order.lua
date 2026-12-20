local _, ns = ...

-- Both the live headers and the settings preview consume the same priorities.
-- Saved orders are optional CSV strings. Never hand a saved token directly to
-- a secure header or mutate the profile while rendering it.
local Order = {}
ns.QUI_GroupFrameOrder = Order

local function Priority(tokens)
    local ranks = {}
    for i, token in ipairs(tokens) do ranks[token] = i end
    return { tokens = tokens, ranks = ranks, csv = table.concat(tokens, ",") }
end

Order.roles = Priority({ "TANK", "HEALER", "DAMAGER", "NONE" })
Order.classes = Priority({
    "WARRIOR", "DEATHKNIGHT", "PALADIN", "MONK", "PRIEST", "SHAMAN", "DRUID",
    "ROGUE", "MAGE", "WARLOCK", "HUNTER", "DEMONHUNTER", "EVOKER",
})

-- Only assigned damage dealers use these priorities. A mixed class needs
-- a known damage spec, including when a new spec appears in a later patch.
local classDamage = {
    WARRIOR = "MELEE", DEATHKNIGHT = "MELEE", PALADIN = "MELEE", MONK = "MELEE", ROGUE = "MELEE",
    PRIEST = "RANGED", MAGE = "RANGED", WARLOCK = "RANGED", EVOKER = "RANGED",
}
local specDamage = {
    DRUID = { [102] = "RANGED", [103] = "MELEE" },
    SHAMAN = { [262] = "RANGED", [263] = "MELEE" },
    HUNTER = { [253] = "RANGED", [254] = "RANGED", [255] = "MELEE" },
    DEMONHUNTER = { [577] = "MELEE", [1480] = "RANGED" },
}
local meleeFirst = { MELEE = 1, RANGED = 2 }
local rangedFirst = { RANGED = 1, MELEE = 2 }

function Order.DamageType(classFile, specID)
    local specs = specDamage[classFile]
    if specs then return specs[specID] end
    return classDamage[classFile]
end

function Order.SplitDPS(layout, isRaid)
    if layout.splitDPS ~= true or (not isRaid and layout.hideDPS == true) then return false end
    return layout.sortByRole == true or (isRaid == true and layout.groupBy == "ROLE")
end

local function ReadOrder(raw, defaults)
    if type(raw) ~= "string" or raw == "" then return defaults end
    local tokens, seen = {}, {}
    for part in raw:gmatch("[^,]+") do
        local token = part:match("^%s*(%a+)%s*$")
        token = token and token:upper()
        if defaults.ranks[token] and not seen[token] then
            seen[token] = true
            tokens[#tokens + 1] = token
        end
    end
    if #tokens == 0 then return defaults end
    for _, token in ipairs(defaults.tokens) do
        if not seen[token] then tokens[#tokens + 1] = token end
    end
    return Priority(tokens)
end

function Order.Resolve(layout, isRaid, useNameList)
    local groupBy = isRaid and (layout.groupBy or "GROUP") or "NONE"
    local roles = ReadOrder(layout.roleOrder, Order.roles)
    local classes = ReadOrder(layout.classOrder, Order.classes)
    local byClass = layout.sortByClass == true or groupBy == "CLASS"
    local byRole = layout.sortByRole == true or groupBy == "ROLE"
    local split = Order.SplitDPS(layout, isRaid)
    local method = layout.sortMethod == "NAME" and "NAME" or "INDEX"

    -- Untouched profiles keep their original native raid sort and the party
    -- include list's original index tie-breaker. Explicit orders honor Sort Method.
    local custom = roles ~= Order.roles or classes ~= Order.classes or layout.sortByClass == true or split
    if not custom then
        if isRaid and not useNameList and groupBy ~= "ROLE" and byRole then
            byRole, method = false, "NAME"
        elseif not isRaid and useNameList and byRole then
            method = "INDEX"
        end
    end

    local classFirst = groupBy == "CLASS" or (byClass and not byRole)
    local primary, csv
    if classFirst then
        primary, csv = "CLASS", classes.csv
    elseif byRole then
        primary, csv = "ASSIGNEDROLE", roles.csv
    end
    return {
        groupBy = groupBy, roles = roles, classes = classes, method = method,
        primary = primary, csv = csv, secondary = (byRole and byClass) or split,
        damage = split and (layout.rangedFirst == true and rangedFirst or meleeFirst),
        byRole = byRole, byClass = byClass, classFirst = classFirst, custom = custom,
    }
end

function Order.Role(role)
    return Order.roles.ranks[role] and role or "NONE"
end

function Order.Class(class)
    return Order.classes.ranks[class] and class or "UNKNOWN"
end

-- Compare members within a section. Class sections always stay together.
function Order.Less(plan, a, b, playerFirst)
    if playerFirst and a.isPlayer ~= b.isPlayer then return a.isPlayer end
    local classDiffers = plan.byClass and a.classFile ~= b.classFile
    if plan.byRole and not (plan.classFirst and classDiffers) then
        if a.role ~= b.role then
            return plan.roles.ranks[a.role] < plan.roles.ranks[b.role]
        end
        if plan.damage and a.role == "DAMAGER" then
            local left, right = plan.damage[a.damageType] or 3, plan.damage[b.damageType] or 3
            if left ~= right then return left < right end
        end
    end
    if classDiffers then
        return (plan.classes.ranks[a.classFile] or 99) < (plan.classes.ranks[b.classFile] or 99)
    end
    if plan.method == "NAME" and a.sortName then
        if a.sortName ~= b.sortName then return a.sortName < b.sortName end
        if a.sortRealm ~= b.sortRealm then return a.sortRealm < b.sortRealm end
        if a.name ~= b.name then return a.name < b.name end
    end
    return a.index < b.index
end

function Order.Section(plan, role, classFile, subgroup)
    if plan.groupBy == "NONE" then return "ALL", 1 end
    if plan.groupBy == "ROLE" then return role, plan.roles.ranks[role] end
    if plan.groupBy == "CLASS" then return classFile, plan.classes.ranks[classFile] or 99 end
    return tostring(subgroup or 0), subgroup or 99
end

-- Forever talent groups need not identify a damage specialization. Leave
-- mixed preview classes unresolved there unless a known spec was supplied.
local previewSpecs = { DRUID = 103, SHAMAN = 262, HUNTER = 254, DEMONHUNTER = 577 }

function Order.SortPreview(members, layout, isRaid, db, hasHidden)
    local selfFirst = db[isRaid and "raidSelfFirst" or "partySelfFirst"]
    if selfFirst == nil then selfFirst = db.selfFirst end
    local useList = hasHidden or (isRaid and (selfFirst or ((layout.groupBy or "GROUP") ~= "GROUP"
        and (layout.limitGroupsByRaidSize or layout.hideBenchGroupsInMythic))))
    local plan = Order.Resolve(layout, isRaid, useList)
    local useSampleSpecs = not (ns.Client and ns.Client.isForever)
    local ownSection
    for _, m in ipairs(members) do
        m.index, m.isPlayer, m.sortName = m.sourceIndex, m.isSelf, m.name
        m.role, m.classFile = Order.Role(m.role), Order.Class(m.class)
        if plan.damage and m.role == "DAMAGER" then
            m.damageType = Order.DamageType(m.classFile, m.specID or (useSampleSpecs and previewSpecs[m.classFile]))
        end
        local _, section = Order.Section(plan, m.role, m.classFile, m.group)
        m.section = section
        if selfFirst and m.isPlayer then ownSection = section end
    end
    table.sort(members, function(a, b)
        if a.section ~= b.section then
            if a.section == ownSection then return true end
            if b.section == ownSection then return false end
            return a.section < b.section
        end
        return Order.Less(plan, a, b, selfFirst)
    end)
end
