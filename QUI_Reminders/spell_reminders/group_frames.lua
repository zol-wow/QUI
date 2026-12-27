local _, ns = ...
local M = ns.SpellReminderModel
local F = {}
ns.SpellReminderFrames = F

local VALID_GROUP_TOKENS = { player = true }
local VUHDO_UNIT_TOKENS = {}
for i = 1, 4 do
    local u = "party" .. i
    VALID_GROUP_TOKENS[u] = true
    VUHDO_UNIT_TOKENS[#VUHDO_UNIT_TOKENS + 1] = u
end
for i = 1, 40 do
    local u = "raid" .. i
    VALID_GROUP_TOKENS[u] = true
    VUHDO_UNIT_TOKENS[#VUHDO_UNIT_TOKENS + 1] = u
end

local function GroupToken(unit)
    unit = M.Plain(unit)
    if type(unit) ~= "string" then return nil end
    if VALID_GROUP_TOKENS[unit] then return unit end
    if unit:find("^party%d+$") or unit:find("^raid%d+$") then return unit end
end

function F.Unit(frame)
    if not frame or not frame.GetObjectType then return nil end
    if frame.IsForbidden and frame:IsForbidden() then return nil end
    local unit = GroupToken(frame.displayedUnit) or GroupToken(frame.unit)
    if not unit and frame.GetAttribute then unit = GroupToken(frame:GetAttribute("unit")) end
    return unit
end

-- Only walk published addon frame collections and known headers. Never scan
-- the global frame list or install OnAttributeChanged handlers on secure cells.
local function VisitKids(d, visit, ctx, ...)
    local n = select("#", ...)
    for i = 1, n do
        local child = select(i, ...)
        if child then
            if visit(child, nil, ctx) then return true end
            if d > 1 and child.GetChildren and not (child.IsForbidden and child:IsForbidden()) then
                if VisitKids(d - 1, visit, ctx, child:GetChildren()) then return true end
            end
        end
    end
    return false
end

local function WalkChildren(root, depth, visit, ctx)
    if not root or not root.GetChildren or (root.IsForbidden and root:IsForbidden()) then return false end
    if visit(root, nil, ctx) then return true end
    if depth == 0 then return false end
    return VisitKids(depth, visit, ctx, root:GetChildren())
end

local function VisitCollection(list, visit, ctx)
    if type(list) ~= "table" then return false end
    for key, value in pairs(list) do
        if type(key) == "table" and key.GetObjectType then
            if visit(key, nil, ctx) then return true end
        end
        if type(value) == "table" and value.GetObjectType then
            if visit(value, nil, ctx) then return true end
        end
    end
    return false
end

local COMPACT_RAID_FRAME_NAMES = {}
for i = 1, 40 do
    COMPACT_RAID_FRAME_NAMES[#COMPACT_RAID_FRAME_NAMES + 1] = "CompactRaidFrame" .. i
end
for group = 1, 8 do
    for member = 1, 5 do
        COMPACT_RAID_FRAME_NAMES[#COMPACT_RAID_FRAME_NAMES + 1] = "CompactRaidGroup" .. group .. "Member" .. member
    end
end

local HEADER_NAMES = {
    "ElvUF_Party", "ElvUF_Raid1", "ElvUF_Raid2", "ElvUF_Raid3", "ElvUF_Raid40",
    "DandersFramesContainer", "DandersRaidFramesContainer", "DandersPartyGroupContainer",
    "ERFFlatHeader", "EllesmereRaidHeader", "EUIRaidHeader", "MRF_PartyHeader",
}

local DEPTH1_HEADER_NAMES = {}
for i = 1, 8 do
    DEPTH1_HEADER_NAMES[#DEPTH1_HEADER_NAMES + 1] = "ERFGroupHeader" .. i
    DEPTH1_HEADER_NAMES[#DEPTH1_HEADER_NAMES + 1] = "BFLayoutHeader" .. i
    DEPTH1_HEADER_NAMES[#DEPTH1_HEADER_NAMES + 1] = "MRF_RaidHeader" .. i
end
for i = 9, 24 do
    DEPTH1_HEADER_NAMES[#DEPTH1_HEADER_NAMES + 1] = "BFLayoutHeader" .. i
end

local function ForEachPublishedFrame(visit, ctx)
    local gf = ns.QUI_GroupFrames
    if gf and gf.unitFrameMap then
        for unit, frames in pairs(gf.unitFrameMap) do
            for i = 1, #frames do
                if visit(frames[i], unit, ctx) then return true end
            end
        end
    end
    if WalkChildren(_G.CompactRaidFrameContainer, 2, visit, ctx) then return true end
    if WalkChildren(_G.CompactPartyFrame, 1, visit, ctx) then return true end
    for i = 1, #COMPACT_RAID_FRAME_NAMES do
        local f = _G[COMPACT_RAID_FRAME_NAMES[i]]
        if f and visit(f, nil, ctx) then return true end
    end
    for i = 1, #HEADER_NAMES do
        if WalkChildren(_G[HEADER_NAMES[i]], 2, visit, ctx) then return true end
    end
    local df = _G.DandersFrames
    if df then
        if WalkChildren(df.partyHeader, 1, visit, ctx) then return true end
        if WalkChildren(df.raidCombinedHeader, 1, visit, ctx) then return true end
        if df.raidSeparatedHeaders then
            for _, header in pairs(df.raidSeparatedHeaders) do
                if WalkChildren(header, 1, visit, ctx) then return true end
            end
        end
        if VisitCollection(df.FlatRaidFrames, visit, ctx) then return true end
        if df.FlatRaidFrames and WalkChildren(df.FlatRaidFrames.header, 1, visit, ctx) then return true end
        if VisitCollection(df.raidFrames, visit, ctx) then return true end
        if VisitCollection(df.partyFrames, visit, ctx) then return true end
    end
    local grid = _G.Grid2Frame
    if grid then
        if VisitCollection(grid.activatedFrames, visit, ctx) then return true end
        if VisitCollection(grid.registeredFrames, visit, ctx) then return true end
    end
    local modules = _G.EllesmereUI and _G.EllesmereUI._ModuleNS
    local erf = modules and modules.EllesmereUIRaidFrames
    if erf then
        if VisitCollection(erf._euiUnitButtons, visit, ctx) then return true end
        if VisitCollection(erf._flatButtons, visit, ctx) then return true end
    end
    local bf = _G.BuzzardFrames
    if bf then
        if VisitCollection(bf.registeredFrames, visit, ctx) then return true end
        if VisitCollection(bf.activeFrames, visit, ctx) then return true end
        if VisitCollection(bf.activatedFrames, visit, ctx) then return true end
        if bf.groupsUsed then
            for i = 1, #bf.groupsUsed do
                if WalkChildren(bf.groupsUsed[i], 1, visit, ctx) then return true end
            end
        end
    end
    for i = 1, #DEPTH1_HEADER_NAMES do
        if WalkChildren(_G[DEPTH1_HEADER_NAMES[i]], 1, visit, ctx) then return true end
    end
    local getter = _G.VUHDO_getUnitButtonsSafe or _G.VUHDO_getUnitButtons
    if type(getter) == "function" then
        for i = 1, #VUHDO_UNIT_TOKENS do
            local ok, buttons = pcall(getter, VUHDO_UNIT_TOKENS[i])
            if ok and VisitCollection(buttons, visit, ctx) then return true end
        end
    end
    return false
end

local function CollectVisitor(frame, unit, ctx)
    if not frame or ctx.seen[frame] or not frame.GetObjectType then return false end
    if frame.IsForbidden and frame:IsForbidden() then return false end
    ctx.seen[frame] = true
    unit = GroupToken(unit) or F.Unit(frame)
    if unit then
        local result = ctx.result
        result[#result + 1] = { frame = frame, unit = unit }
    end
    return false
end

function F.Collect()
    local ctx = { result = {}, seen = {} }
    ForEachPublishedFrame(CollectVisitor, ctx)
    return ctx.result
end

local seenFrameStamp = setmetatable({}, { __mode = "k" })
local seenStampGen = 0
local driftCtx = { known = nil, gen = 0, seenAvailable = 0 }

local function DriftVisitor(frame, unit, ctx)
    if not frame or not frame.GetObjectType then return false end
    if frame.IsForbidden and frame:IsForbidden() then return false end
    local gen = ctx.gen
    if seenFrameStamp[frame] == gen then return false end
    seenFrameStamp[frame] = gen
    unit = GroupToken(unit) or F.Unit(frame)
    if not unit then return false end
    local rec = ctx.known[frame]
    if not (rec and rec.available) then return true end
    ctx.seenAvailable = ctx.seenAvailable + 1
    return false
end

-- Zero-allocation check for newly published, replaced, or removed group-frame cells.
function F.HasUnseenFrame(knownCells)
    if type(knownCells) ~= "table" then return false end
    seenStampGen = seenStampGen + 1
    driftCtx.known = knownCells
    driftCtx.gen = seenStampGen
    driftCtx.seenAvailable = 0
    local foundUnseen = ForEachPublishedFrame(DriftVisitor, driftCtx)
    driftCtx.known = nil
    if foundUnseen then return true end
    local expectedAvailable = 0
    for _, rec in pairs(knownCells) do
        if rec and rec.available then
            expectedAvailable = expectedAvailable + 1
        end
    end
    return driftCtx.seenAvailable ~= expectedAvailable
end

return F
