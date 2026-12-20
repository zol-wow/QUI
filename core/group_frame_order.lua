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
    local method = layout.sortMethod == "NAME" and "NAME" or "INDEX"

    -- Untouched profiles keep their original native raid sort and the party
    -- include list's original index tie-breaker. Explicit orders honor Sort Method.
    local custom = roles ~= Order.roles or classes ~= Order.classes or layout.sortByClass == true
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
        primary = primary, csv = csv, secondary = byRole and byClass,
        byRole = byRole, byClass = byClass, classFirst = classFirst, custom = custom,
    }
end

function Order.Role(role)
    return Order.roles.ranks[role] and role or "NONE"
end

function Order.Class(class)
    return Order.classes.ranks[class] and class or "UNKNOWN"
end

-- Compare members within a section. A native header has already applied the
-- requested tie-breaker, so its slot index is sufficient for a second pass.
function Order.Less(plan, a, b, playerFirst)
    if playerFirst and a.isPlayer ~= b.isPlayer then return a.isPlayer end
    local classDiffers = plan.byClass and a.classFile ~= b.classFile
    if plan.byRole and a.role ~= b.role and not (plan.classFirst and classDiffers) then
        return plan.roles.ranks[a.role] < plan.roles.ranks[b.role]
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

function Order.SortPreview(members, layout, isRaid, db, hasHidden)
    local selfFirst = db[isRaid and "raidSelfFirst" or "partySelfFirst"]
    if selfFirst == nil then selfFirst = db.selfFirst end
    local useList = hasHidden or (isRaid and (selfFirst or ((layout.groupBy or "GROUP") ~= "GROUP"
        and (layout.limitGroupsByRaidSize or layout.hideBenchGroupsInMythic))))
    local plan = Order.Resolve(layout, isRaid, useList)
    local ownSection
    for _, m in ipairs(members) do
        m.index, m.isPlayer, m.sortName = m.sourceIndex, m.isSelf, m.name
        m.role, m.classFile = Order.Role(m.role), Order.Class(m.class)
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
