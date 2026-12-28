local ADDON_NAME, ns = ...
local Helpers = ns.Helpers
local GetDB = Helpers.CreateDBGetter("quiGroupFrames")

local pairs = pairs
local CreateFrame = CreateFrame
local InCombatLockdown = InCombatLockdown
local hooksecurefunc = hooksecurefunc
local C_Timer = C_Timer

local QUI_GFB = {}
ns.QUI_GroupFrameBlizzard = QUI_GFB

local hiddenFrames = {}
local hookedFrames = {}
local mouseStates = Helpers.CreateStateTable()
local owned = {}
local paused = {}
local hiddenParent
local hideRefreshPending

local function ShouldHide(scope)
    local db = GetDB()
    return db and db.enabled and (not db[scope] or db[scope].enabled ~= false)
end

local function EnsureHiddenParent()
    if not hiddenParent then
        hiddenParent = CreateFrame("Frame", "QUI_GroupFramesHiddenParent", UIParent)
        ns.SafeCallMethodIfPresent("best-effort-style", hiddenParent, "SetAllPoints", UIParent)
        hiddenParent:Hide()
    end
    return hiddenParent
end

local function CaptureMouseState(frame)
    local state = mouseStates[frame]
    if state then return state end

    state = {}
    local ok, value
    if frame.IsMouseEnabled then
        ok, value = ns.SafeCallMethod("best-effort-style", frame, "IsMouseEnabled")
        if ok then state.mouseEnabled = value and true or false end
    end
    if frame.IsMouseClickEnabled then
        ok, value = ns.SafeCallMethod("best-effort-style", frame, "IsMouseClickEnabled")
        if ok then state.mouseClickEnabled = value and true or false end
    end
    if frame.IsMouseMotionEnabled then
        ok, value = ns.SafeCallMethod("best-effort-style", frame, "IsMouseMotionEnabled")
        if ok then state.mouseMotionEnabled = value and true or false end
    end
    if frame.IsMouseWheelEnabled then
        ok, value = ns.SafeCallMethod("best-effort-style", frame, "IsMouseWheelEnabled")
        if ok then state.mouseWheelEnabled = value and true or false end
    end

    mouseStates[frame] = state
    return state
end

local function SuppressFrameMouse(frame)
    if not frame or InCombatLockdown() then return end

    CaptureMouseState(frame)

    ns.SafeCallMethodIfPresent("best-effort-style", frame, "EnableMouse", false)
    ns.SafeCallMethodIfPresent("best-effort-style", frame, "SetMouseClickEnabled", false)
    ns.SafeCallMethodIfPresent("best-effort-style", frame, "SetMouseMotionEnabled", false)
    ns.SafeCallMethodIfPresent("best-effort-style", frame, "EnableMouseWheel", false)
end

local function RestoreFrameMouse(frame)
    if not frame or InCombatLockdown() then return false end

    local state = mouseStates[frame]
    if not state then return true end

    if state.mouseEnabled ~= nil and frame.EnableMouse then
        ns.SafeCallMethod("best-effort-style", frame, "EnableMouse", state.mouseEnabled)
    end
    if state.mouseClickEnabled ~= nil and frame.SetMouseClickEnabled then
        ns.SafeCallMethod("best-effort-style", frame, "SetMouseClickEnabled", state.mouseClickEnabled)
    end
    if state.mouseMotionEnabled ~= nil and frame.SetMouseMotionEnabled then
        ns.SafeCallMethod("best-effort-style", frame, "SetMouseMotionEnabled", state.mouseMotionEnabled)
    end
    if state.mouseWheelEnabled ~= nil and frame.EnableMouseWheel then
        ns.SafeCallMethod("best-effort-style", frame, "EnableMouseWheel", state.mouseWheelEnabled)
    end

    mouseStates[frame] = nil
    return true
end

-- Hidden member frames must not run native aura/health handlers on secret
-- values. Save the actual unit filters, including the second pet/vehicle token.
-- UnregisterAllEvents would also discard unrelated setup and ready checks.
local memberEvents = {
    "UNIT_AURA", "UNIT_HEALTH", "UNIT_MAXHEALTH", "UNIT_HEAL_PREDICTION",
    "UNIT_ABSORB_AMOUNT_CHANGED", "UNIT_HEAL_ABSORB_AMOUNT_CHANGED",
    "GROUP_ROSTER_UPDATE", "PLAYER_ENTERING_WORLD", "UPDATE_ACTIVE_BATTLEFIELD",
}

local function PauseMemberEvents(frame, scope)
    if not frame or not frame.IsEventRegistered then return end
    local status = ns.QUI_GroupFrames and ns.QUI_GroupFrames.Status
    if status and status.watchPings then status.ObserveCompactFrame(frame) end
    local saved = paused[frame]
    if not saved then
        saved = { scope = scope, events = {} }
        paused[frame] = saved
    end
    for _, event in ipairs(memberEvents) do
        local ok, registered, unit, other = ns.SafeCallMethod("best-effort-style", frame, "IsEventRegistered", event)
        if ok and not Helpers.IsSecretValue(registered) and registered
            and not Helpers.IsSecretValue(unit) and not Helpers.IsSecretValue(other) then
            saved.events[event] = unit and { unit, other } or true
            ns.SafeCallMethod("best-effort-style", frame, "UnregisterEvent", event)
        end
    end
end

function QUI_GFB:ForEachSuppressedFrame(callback)
    for frame in pairs(paused) do callback(frame) end
end

if CompactUnitFrame_UpdateUnitEvents then
    hooksecurefunc("CompactUnitFrame_UpdateUnitEvents", function(frame)
        local saved = paused[frame]
        if saved and owned[saved.scope] then PauseMemberEvents(frame, saved.scope) end
    end)
end

local function RestoreMemberEvents(frame, saved)
    paused[frame] = nil
    for event, units in pairs(saved.events) do
        if units == true then
            ns.SafeCallMethod("best-effort-style", frame, "RegisterEvent", event)
        else
            ns.SafeCallMethod("best-effort-style", frame, "RegisterUnitEvent", event, unpack(units))
        end
    end
end

local function SuppressAlpha(region, state)
    if not region then return end
    if state.alpha[region] == nil then
        local ok, alpha = ns.SafeCallMethodIfPresent("best-effort-style", region, "GetAlpha")
        state.alpha[region] = ok and not Helpers.IsSecretValue(alpha) and alpha or 1
    end
    ns.SafeCallMethodIfPresent("best-effort-style", region, "SetAlpha", 0)
end

local function SuppressIndicators(frame)
    local state = hiddenFrames[frame]
    if not state or InCombatLockdown() then return end
    SuppressAlpha(frame.selectionHighlight, state)
    SuppressAlpha(frame.selectionIndicator, state)
    SuppressAlpha(frame.readyCheckIcon, state)
    SuppressAlpha(frame.readyCheckDecline, state)
end

-- Compact party members can carry raid tokens and raid previews can carry
-- player tokens. Only touch indicators on frames we actually took over.
if CompactUnitFrame_UpdateSelectionHighlight then
    hooksecurefunc("CompactUnitFrame_UpdateSelectionHighlight", SuppressIndicators)
end
if CompactUnitFrame_UpdateReadyCheck then
    hooksecurefunc("CompactUnitFrame_UpdateReadyCheck", SuppressIndicators)
end

local FinishAfterCombat
local function QueueAfterCombat()
    ns.CombatQueue.Enqueue("GroupFrames.Blizzard", FinishAfterCombat, "immediate")
end

local function BanishFrame(frame, scope)
    if not frame then return end
    local state = hiddenFrames[frame]
    if InCombatLockdown() then
        if state then SuppressAlpha(frame, state) end
        QUI_GFB.pendingHide = true
        QueueAfterCombat()
        return
    end

    local hidden = EnsureHiddenParent()
    local ok, parent = ns.SafeCallMethod("best-effort-style", frame, "GetParent")
    if state and ok and parent == hidden then return end
    if not state then
        state = { scope = scope, originalParent = ok and parent or UIParent, alpha = {} }
        hiddenFrames[frame] = state
    end
    if not ok or parent ~= hidden then
        ns.SafeCallMethodIfPresent("best-effort-style", frame, "SetParent", hidden)
        SuppressFrameMouse(frame)
    end
    SuppressAlpha(frame, state)
    SuppressIndicators(frame)
end

local function HideFrame(frame, scope)
    if not frame then return end
    BanishFrame(frame, scope)
    if not hookedFrames[frame] and frame.Show then
        hooksecurefunc(frame, "Show", function(self)
            local state = hiddenFrames[self]
            if state and owned[state.scope] then BanishFrame(self, state.scope) end
        end)
        hookedFrames[frame] = true
    end
end

local function RestoreFrame(frame)
    local state = frame and hiddenFrames[frame]
    if not state then return end
    hiddenFrames[frame] = nil

    RestoreFrameMouse(frame)
    for region, alpha in pairs(state.alpha) do
        ns.SafeCallMethodIfPresent("best-effort-style", region, "SetAlpha", alpha)
    end
    ns.SafeCallMethodIfPresent("best-effort-style", frame, "SetParent", state.originalParent)
end

local function VisitMembers(visit)
    if owned.party then
        local members = CompactPartyFrame and CompactPartyFrame.memberUnitFrames
        for i = 1, 5 do
            visit((members and members[i]) or _G["CompactPartyFrameMember" .. i], "party")
        end
        if PartyFrame and PartyFrame.PartyMemberFramePool then
            for member in PartyFrame.PartyMemberFramePool:EnumerateActive() do
                visit(member, "party")
            end
        end
        for i = 1, 4 do visit(_G["PartyMemberFrame" .. i], "party") end
    end
    if owned.raid then
        for i = 1, 40 do visit(_G["CompactRaidFrame" .. i], "raid") end
        for group = 1, 8 do
            for member = 1, 5 do
                visit(_G["CompactRaidGroup" .. group .. "Member" .. member], "raid")
            end
        end
    end
end

local function HideMember(frame, scope)
    if not frame then return end
    HideFrame(frame, scope)
    if not paused[frame] then
        PauseMemberEvents(frame, scope)
    else
        -- A pooled member can have its events paused in combat, when
        -- installing the ping hooks must wait for the next ownership pass.
        local status = ns.QUI_GroupFrames and ns.QUI_GroupFrames.Status
        if status and status.watchPings then status.ObserveCompactFrame(frame) end
    end
end

local function RefreshCompactHealth(frame)
    local unit = frame.displayedUnit
    if Helpers.IsSecretValue(unit) or not unit or not frame.healthBar or not frame.optionTable then return end
    local exists = UnitExists(unit)
    if Helpers.IsSecretValue(exists) or not exists then return end
    if _G.CompactUnitFrame_UpdateMaxHealth then
        ns.SafeCall("best-effort-style", _G.CompactUnitFrame_UpdateMaxHealth, frame)
    end
    if _G.CompactUnitFrame_UpdateHealth then
        ns.SafeCall("best-effort-style", _G.CompactUnitFrame_UpdateHealth, frame)
    end
    if frame.statusText and _G.CompactUnitFrame_UpdateStatusText then
        ns.SafeCall("best-effort-style", _G.CompactUnitFrame_UpdateStatusText, frame)
    end
end

local function ReleaseUnownedFrames()
    -- Restore subscriptions before reparenting can trigger native OnShow.
    local released = {}
    for frame, saved in pairs(paused) do
        if not owned[saved.scope] then
            RestoreMemberEvents(frame, saved)
            if saved.events.UNIT_HEALTH or saved.events.UNIT_MAXHEALTH then
                released[#released + 1] = frame
            end
        end
    end
    -- Parent OnShow handlers can immediately recycle or lay out their members.
    for frame, state in pairs(hiddenFrames) do
        if not owned[state.scope] and frame ~= PartyFrame and frame ~= CompactPartyFrame
            and frame ~= CompactRaidFrameContainer then
            RestoreFrame(frame)
        end
    end
    if not owned.party then
        RestoreFrame(CompactPartyFrame)
        RestoreFrame(PartyFrame)
    end
    if not owned.raid then RestoreFrame(CompactRaidFrameContainer) end

    -- OnShow updates event filters but misses health changes while paused.
    -- Read the final displayed unit after the containers have recycled members.
    for _, frame in ipairs(released) do RefreshCompactHealth(frame) end
end

function QUI_GFB:HideBlizzardFrames(onlyIfChanged)
    self.pendingRestore = false
    if InCombatLockdown() then
        self.pendingHide = true
        QueueAfterCombat()
        return
    end

    local party, raid = ShouldHide("party"), ShouldHide("raid")
    -- With only one replacement, leave the inactive container under native
    -- control. A combat conversion can show it before we can lay out headers.
    if party ~= raid then
        local inRaid = IsInRaid()
        -- A filtered raid can intentionally have no visible headers.
        raid = raid and inRaid
        local roots = ns.QUI_GroupFrames and ns.QUI_GroupFrames.anchorFrames
        local root = roots and roots.party
        party = party and not inRaid and (IsInGroup() or (root and root:IsShown()))
    end
    -- In an arena Blizzard can put raid units in the party container. Use
    -- its visibility rule so brawls keep the usual split between containers.
    if _G.ShouldShowArenaParty and IsInRaid() and _G.ShouldShowArenaParty() then
        party = raid
    end
    if onlyIfChanged and not self.pendingHide and owned.party == party and owned.raid == raid then return end
    self.pendingHide = false
    owned.party, owned.raid = party, raid
    ReleaseUnownedFrames()
    if owned.party then
        HideFrame(PartyFrame, "party")
        if CompactPartyFrame then
            HideFrame(CompactPartyFrame, "party")
            HideFrame(CompactPartyFrame.borderFrame, "party")
            HideFrame(CompactPartyFrame.title, "party")
        end
    end
    if owned.raid then
        HideFrame(CompactRaidFrameContainer, "raid")
        for group = 1, 8 do HideFrame(_G["CompactRaidGroup" .. group], "raid") end
    end
    VisitMembers(HideMember)
end

function QUI_GFB:RestoreBlizzardFrames()
    self.pendingHide = false
    if InCombatLockdown() then
        self.pendingRestore = true
        QueueAfterCombat()
        return
    end
    self.pendingRestore = false
    owned.party, owned.raid = false, false
    ReleaseUnownedFrames()
end

local function RefreshOwnership()
    local gf = ns.QUI_GroupFrames
    if gf and not gf.initialized then return end
    if next(hiddenFrames) or ShouldHide("party") or ShouldHide("raid") then
        QUI_GFB:HideBlizzardFrames()
    end
end

FinishAfterCombat = function()
    if QUI_GFB.pendingRestore then
        QUI_GFB:RestoreBlizzardFrames()
    elseif QUI_GFB.pendingHide then
        RefreshOwnership()
    end
end

local blizzardEventFrame = CreateFrame("Frame")
blizzardEventFrame:RegisterEvent("ADDON_LOADED")
blizzardEventFrame:RegisterEvent("GROUP_ROSTER_UPDATE")
blizzardEventFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
blizzardEventFrame:RegisterEvent("UPDATE_ACTIVE_BATTLEFIELD")
blizzardEventFrame:RegisterEvent("PARTY_MEMBER_ENABLE")
blizzardEventFrame:RegisterEvent("PARTY_MEMBER_DISABLE")
blizzardEventFrame:SetScript("OnEvent", function(_, event, addonName)
    if event == "ADDON_LOADED" then
        if addonName == ADDON_NAME or addonName == "Blizzard_CompactRaidFrames" then
            RefreshOwnership()
        end
        return
    end
    -- An inactive replacement can own neither container until the next roster.
    if hideRefreshPending or not (owned.party or owned.raid or ShouldHide("party") or ShouldHide("raid")) then return end
    hideRefreshPending = true
    -- A roster change can re-arm pooled members even during combat.
    C_Timer.After(0, function() VisitMembers(PauseMemberEvents) end)
    C_Timer.After(0.2, function()
        hideRefreshPending = false
        RefreshOwnership()
    end)
end)
