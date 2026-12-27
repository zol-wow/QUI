local _, ns = ...
local Finder, Helpers = ns.GroupFinder, ns.Helpers
local api = _G.C_LFGList
local forever = ns.Client.isForever
local secret = Helpers.IsSecretValue

local function Readable(value)
    if not secret(value) and type(value) == "table" and Helpers.CanAccessTable(value) then return value end
end

local function Number(value)
    if not secret(value) and type(value) == "number" and value >= 0 and value < math.huge then return value end
end

-- Listing names may be native KStrings. Pass them intact to display widgets,
-- never decode them, filter on them or use them as a listing identity.
local function Text(value)
    if not secret(value) and type(value) == "string" and value ~= "" then return value end
end

local function Flag(value)
    if not secret(value) and type(value) == "boolean" then return value end
end

function Finder.InCombat()
    return Finder.combatStarted or InCombatLockdown()
end

function Finder.Available()
    if not api or Finder.InCombat() or Finder.chatPending then return false end
    if C_ChatInfo and C_ChatInfo.InChatMessagingLockdown then
        local ok, locked = pcall(C_ChatInfo.InChatMessagingLockdown)
        return ok and Flag(locked) == false
    end
    return false
end

local function Fetch(func, ...)
    if func then
        local ok, value = pcall(func, ...)
        if ok then return Readable(value) end
    end
end

local function Providers(data, classes)
    local missing = false
    for _, class in ipairs(classes) do
        if data[class] == nil then missing = true
        elseif data[class] > 0 then return 1 end
    end
    if not missing then return 0 end
end

local lust = { "shaman", "mage", "hunter" }
local resurrection = { "druid", "warlock", "paladin" }
if not forever then
    lust[#lust + 1] = "evoker"
    resurrection[#resurrection + 1] = "deathknight"
end
local soloRoles = { tank = "LEADER_ROLE_TANK", healer = "LEADER_ROLE_HEALER", dps = "LEADER_ROLE_DAMAGER" }
local function Composition(data)
    local counts = Fetch(api.GetSearchResultMemberCounts, data.id)
    if not counts then return end
    data.tank = Number(counts.TANK)
    data.healer = Number(counts.HEALER)
    data.dps = Number(counts.DAMAGER)
    data.opentank = Number(counts.TANK_REMAINING)
    data.openhealer = Number(counts.HEALER_REMAINING)
    data.opendps = Number(counts.DAMAGER_REMAINING)
    for _, token in ipairs(Finder.classes) do data[token:lower()] = Number(counts[token]) end
    if forever and data.members == 1 then
        -- Solo Browse entries advertise available roles instead of assigned roles.
        for key, role in pairs(soloRoles) do
            local available = Flag(counts[role])
            data[key] = available ~= nil and (available and 1 or 0) or nil
        end
    end
    data.hasbl = Providers(data, lust)
    data.hasbr = Providers(data, resurrection)
end

local function Application(data)
    if forever or not api.GetApplicationInfo then return end
    local ok, id, status, pending, seconds = pcall(api.GetApplicationInfo, data.id)
    if not ok or Number(id) ~= data.id or secret(status) or secret(pending) then return end
    data.available = status == "none" and pending == nil
    data.invited = status == "invited"
    data.applied = status == "applied" or pending == "applied" or data.invited
    if status == "applied" and pending == nil then data.remaining = Number(seconds) end
end

local function Result(id, cfg, filter)
    local info = Fetch(api.GetSearchResultInfo, id)
    if not info or Number(info.searchResultID) ~= id or Flag(info.isDelisted) ~= false then return end
    local ids = Readable(info.activityIDs)
    local data = {
        id = id, guid = Text(info.partyGUID), activity = ids and Number(ids[1]),
        members = Number(info.numMembers), rating = Number(info.leaderOverallDungeonScore),
        required = Number(info.requiredDungeonScore), pvp = Number(info.requiredPvpRating),
        ilvl = Number(info.requiredItemLevel), age = Number(info.age),
        censored = Flag(info.censored) ~= false, own = Flag(info.hasSelf) ~= false,
    }
    Application(data)
    Composition(data)
    local match = filter(data)
    if not data.applied and match ~= true then return end
    if data.remaining and cfg.review == true and not data.invited then
        data.stale = data.remaining <= Finder.Limit(cfg.staleSeconds, 300)
        data.mismatch = match == false
    end
    if cfg.privacy ~= true and not data.censored then
        data.title = Text(info.name)
        if forever then data.title = Text(info.leaderName) or data.title end
    end
    return data
end

-- Read the native, sorted snapshots. Applications can be outside the current
-- search. Preserve their order and never mutate the ScrollBox data provider.
function Finder.Results(panel, cfg, filter)
    local rows, rest, seen = {}, {}, {}
    local function Add(list)
        if not Readable(list) then return end
        for i = 1, #list do
            local id = Number(list[i])
            if id and not seen[id] then
                seen[id] = true
                local data = Result(id, cfg, filter)
                if data then
                    local target = data.applied and cfg.prioritize ~= false and rows or rest
                    target[#target + 1] = data
                end
            end
        end
    end
    Add(panel.results)
    if not forever then Add(panel.applications) end
    for _, data in ipairs(rest) do rows[#rows + 1] = data end
    return rows
end

function Finder.Activity(data)
    if not data.activity then return end
    local activity = Fetch(api.GetActivityInfoTable, data.activity)
    if activity then return Text(activity.fullName) end
end

local function Member(id, index, privacy)
    local ok, name, class, localized, _, ilvl, _, _, _, _, role, _, rating, _, _, _, spec =
        pcall(api.GetApplicantMemberInfo, id, index)
    if not ok then return end
    local data = {
        applicant = true, id = id, index = index, class = Text(localized) or Text(class),
        role = Text(role), rating = Number(rating), ilvl = Number(ilvl),
    }
    if not privacy then data.name = Text(name) end
    if Number(spec) and spec > 0 and PlayerUtil and PlayerUtil.GetSpecNameBySpecID then
        local known, label = pcall(PlayerUtil.GetSpecNameBySpecID, spec)
        if known then data.spec = Text(label) end
    end
    return data
end

function Finder.Empowered()
    if not _G.LFGListUtil_IsEntryEmpowered then return false end
    local ok, enabled = pcall(_G.LFGListUtil_IsEntryEmpowered)
    return ok and Flag(enabled) == true
end

function Finder.Applicants(panel, cfg)
    local rows = {}
    if not Finder.Empowered() or not api.GetApplicantMemberInfo then return rows end
    local list = Readable(panel.applicants)
    if not list then return rows end
    for i = 1, #list do
        local id = Number(list[i])
        local info = id and Fetch(api.GetApplicantInfo, id)
        if info and Number(info.applicantID) == id and Text(info.applicationStatus) == "applied" then
            local size = Number(info.numMembers)
            if size and size <= 5 then
                for index = 1, size do
                    local data = Member(id, index, cfg.privacy == true)
                    if data then
                        data.group, data.size = i, size
                        rows[#rows + 1] = data
                    end
                end
            end
        end
    end
    return rows
end

function Finder.Region()
    if _G.GetCurrentRegionName then
        local ok, region = pcall(_G.GetCurrentRegionName)
        if ok then return Text(region) end
    end
end

-- Resolve the row again on the click. A reused search ID, stale page,
-- pending application or hidden identity must not open the sign-up dialog.
function Finder.Activate(panel, cfg, row)
    if not Finder.Available() or not panel:IsVisible() or cfg.enabled ~= true then return end
    local box = panel.ScrollBox
    if not box or not box.ScrollToElementDataByPredicate or not box.GetDataProvider
        or not Readable(box:GetDataProvider()) then return end
    local function Matches(element)
        if not Readable(element) then return false end
        if row.applicant then return Number(element.id) == row.id end
        if forever then element = Readable(element.data) end
        return element and Number(element.resultID) == row.id
    end
    if row.applicant then
        if cfg.applicants == true and Finder.Empowered() then box:ScrollToElementDataByPredicate(Matches) end
        return
    end
    if secret(panel.searching) or panel.searching then return end
    local filter = Finder.Filter(cfg)
    local fresh = filter and Result(row.id, cfg, filter)
    if not fresh or not row.guid or row.guid ~= fresh.guid or row.activity ~= fresh.activity then return end
    box:ScrollToElementDataByPredicate(Matches)
    if row.own or fresh.own then return end
    if not box.FindElementDataByPredicate or not Readable(box:FindElementDataByPredicate(Matches)) then return end
    if forever then
        local selection = panel.selectionBehavior
        if selection and selection.SelectElementDataByPredicate then
            selection:SelectElementDataByPredicate(Matches)
        end
        return
    end
    -- Applied rows just center the native cancel control. Only Blizzard
    -- handles withdrawal, invitations, the protected note and final signup.
    if row.applied or not fresh.available or fresh.censored or not fresh.activity then return end
    if not _G.LFGListSearchPanelUtil_CanSelectResult or not _G.LFGListSearchPanel_SelectResult then return end
    local ok, selectable = pcall(_G.LFGListSearchPanelUtil_CanSelectResult, row.id)
    if not ok or Flag(selectable) ~= true then return end
    local dialog = _G.LFGListApplicationDialog
    if dialog and dialog:IsShown() then return end
    _G.LFGListSearchPanel_SelectResult(panel, row.id)
    if cfg.quickSignup == true and dialog and _G.LFGListSearchPanel_SignUp
        and Number(panel.selectedResult) == row.id and panel.SignUpButton
        and Flag(panel.SignUpButton:IsEnabled()) == true then
        _G.LFGListSearchPanel_SignUp(panel)
    end
end
