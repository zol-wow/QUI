local _, ns = ...
local M, P, Sounds = ns.SpellReminderModel, ns.SpellReminderPresentation, ns.SpellReminderSounds
local R = { states = {}, hosts = {}, parked = {}, roster = {}, previews = {}, movers = {}, revision = 0 }
ns.SpellReminders = R

function R.Store()
    local db = ns.Helpers.GetModuleDB("spellReminders")
    return db
end

function R.Get(id)
    local db = R.Store()
    return db and db.reminders[id]
end

function R.Add(id)
    id = tonumber(id)
    if not id or id < 1 or id ~= math.floor(id) or not C_Spell.GetSpellInfo(id) then return nil end
    local db = R.Store()
    if not db then return nil end
    if not db.reminders[id] then db.reminders[id] = M.New(id) end
    R.Refresh()
    return db.reminders[id]
end

function R.Remove(id)
    local db = R.Store()
    if not db then return end
    db.reminders[id] = nil
    R.previews[id] = nil
    R.Refresh()
end

function R.Restricted()
    return InCombatLockdown() or (C_Secrets and C_Secrets.ShouldAurasBeSecret and C_Secrets.ShouldAurasBeSecret())
end

local piContext = {}

local function FillContext(target, config, forceCombat)
    local _, _, classID = UnitClass("player")
    local specID = ns.Helpers.GetCurrentSpecID()
    local _, instance = IsInInstance()
    local override = C_Spell.GetOverrideSpell and M.Plain(C_Spell.GetOverrideSpell(config.spellID))
    local known = C_SpellBook.IsSpellKnown(override or config.spellID)
    target.classID = M.Plain(classID)
    target.specID = M.Plain(specID)
    target.instance = instance
    target.combat = forceCombat and true or InCombatLockdown()
    target.known = M.Plain(known) == true
    return target
end

function R.Context(config)
    return FillContext({}, config, false)
end

function R.Allowed(config)
    local db = R.Store()
    return db and db.enabled and M.Allowed(config, FillContext(piContext, config, false)) or false
end

function R.PIAllowed(forSetup)
    local config = R.Get(10060)
    local db = R.Store()
    if not config or not config.pi or not config.pi.enabled or not db or not db.enabled then return false end
    local context = FillContext(piContext, config, forSetup)
    if not M.Allowed(config, context) then return false end
    return context.classID == 5 and (not config.pi.healerOnly or context.specID == 256 or context.specID == 257)
end

function R.Roster()
    local roster = {}
    local function Add(unit)
        if M.Plain(UnitExists(unit)) ~= true then return end
        local name, realm = UnitName(unit)
        name, realm = M.Plain(name), M.Plain(realm)
        local guid = M.Plain(UnitGUID(unit))
        if type(name) ~= "string" or type(guid) ~= "string" then return end
        if not realm or realm == "" then realm = GetNormalizedRealmName() end
        roster[#roster + 1] = { unit = unit, name = name, realm = realm, guid = guid,
            role = M.Plain(UnitGroupRolesAssigned(unit)), self = M.Plain(UnitIsUnit(unit, "player")) == true }
    end
    if IsInRaid() then
        for i = 1, GetNumGroupMembers() do Add("raid" .. i) end
    else
        Add("player")
        for i = 1, GetNumSubgroupMembers() do Add("party" .. i) end
    end
    R.roster = roster
end

function R.Focus()
    if M.Plain(UnitExists("focus")) ~= true or M.Plain(UnitIsPlayer("focus")) ~= true
        or M.Plain(UnitCanAssist("player", "focus")) ~= true
        or M.Plain(UnitIsUnit("focus", "player")) == true then return nil end
    local guid = M.Plain(UnitGUID("focus"))
    for _, member in ipairs(R.roster) do
        if guid and member.guid == guid and not member.self then return member end
    end
    -- A friendly non-group focus still gets its own alert, without suppressing
    -- tracking for the rest of the group.
    local name = M.Plain(UnitName("focus"))
    if type(name) == "string" and type(guid) == "string" then
        return { unit = "focus", guid = guid, name = name, outsideGroup = true }
    end
end

local function AnchorKey(id) return "spellReminder:" .. id end

function R.SyncLayoutSettings()
    local registry = ns.Settings and ns.Settings.Registry
    if not registry or not registry:GetFeature("spellRemindersPage") then return end
    local db = R.Store()
    if not db then return end
    for id in pairs(db.reminders) do registry:RegisterLookupKey("spellRemindersPage", AnchorKey(id)) end
end

local function Position(id, config, host, initial)
    if host.dragging or (not initial and ns.QUI_LayoutMode and ns.QUI_LayoutMode.isActive) then return end
    if _G.QUI_HasFrameAnchor and _G.QUI_HasFrameAnchor(AnchorKey(id)) then
        if _G.QUI_ApplyFrameAnchor then _G.QUI_ApplyFrameAnchor(AnchorKey(id)) end
        return
    end
    host:ClearAllPoints()
    host:SetPoint("CENTER", UIParent, "CENTER", config.x, config.y)
end

local function SetPreviewBounds(frame, host)
    frame:ClearAllPoints()
    frame:SetPoint("TOPLEFT", host, "TOPLEFT", 0, 0)
    local sample = host.sample
    local bottom = sample and sample:IsShown() and sample or host
    frame:SetPoint("BOTTOMLEFT", bottom, "BOTTOMLEFT", 0, 0)
    frame:SetWidth(math.max(host:GetWidth(), bottom:GetWidth()))
end

local function CreateHost(id)
    local host = CreateFrame("Frame", nil, UIParent)
    host:SetFrameStrata("MEDIUM")
    host.icon = P.CreateIcon(host)
    host.icon:SetPoint("TOPLEFT")
    local drag = CreateFrame("Button", nil, host)
    drag:SetAllPoints(); drag:RegisterForDrag("LeftButton")
    drag:SetFrameLevel(host.icon.cooldown:GetFrameLevel() + 1)
    drag:EnableMouse(true)
    host:SetMovable(true)
    host:SetClampedToScreen(true)
    drag:SetScript("OnDragStart", function()
        if not InCombatLockdown() and R.previews[id] and not (ns.QUI_LayoutMode and ns.QUI_LayoutMode.isActive) then
            host.dragging = true
            host:StartMoving()
        end
    end)
    local function StopDrag()
        host:StopMovingOrSizing()
        host.dragging = nil
        local config = R.Get(id)
        if not config then return end
        local x, y = host:GetCenter()
        local px, py = UIParent:GetCenter()
        if not x or not y or not px or not py then return end
        local scale = host:GetEffectiveScale() / UIParent:GetEffectiveScale()
        config.x, config.y = x * scale - px, y * scale - py
        local core = ns.Helpers.GetCore()
        local anchors = core and core.db and core.db.profile.frameAnchoring
        if anchors then anchors[AnchorKey(id)] = nil end
    end
    drag:SetScript("OnDragStop", StopDrag)
    drag:SetScript("OnHide", function() if host.dragging then StopDrag() end end)
    drag:Hide()
    host.drag = drag
    return host
end

local function RegisterMover(id)
    local layout = ns.QUI_LayoutMode
    if not layout or not layout.RegisterElement then return end
    local config = R.Get(id)
    local key = AnchorKey(id)
    local enabled = R.Store().enabled and config.enabled
    local mover = R.movers[id]
    if mover and mover.layout == layout and mover.enabled == enabled then
        if layout.UpdateElementLabel then layout:UpdateElementLabel(key, P.Name(config)) end
        return
    end
    R.movers[id] = { layout = layout, enabled = enabled }
    local definition = { key = key, label = P.Name(config), group = ns.L["Spell Reminders"], order = 100, isOwned = true,
        isEnabled = function() local db = R.Store(); return db and db.enabled and R.Get(id) ~= nil and R.Get(id).enabled end,
        setEnabled = function(value) if R.Get(id) and (value or R.Store().enabled) then R.Get(id).enabled = value end; R.Refresh() end,
        getFrame = function() return R.hosts[id] end,
        setupOverlay = SetPreviewBounds,
        setGameplayHidden = function(hide)
            local host = R.hosts[id]
            if host then
                host.gameplayHidden = hide
                host:SetShown(not hide or R.previews[id] == true or host.layoutPreview == true)
            end
        end,
        onOpen = function()
            local host = R.hosts[id]
            if host then host.layoutPreview = true; host:Show(); R.Update() end
        end,
        onClose = function()
            local host = R.hosts[id]
            if host then
                host.layoutPreview = nil
                host:SetShown(not host.gameplayHidden or R.previews[id] == true)
                R.Update()
            end
        end,
    }
    if layout.isActive and not layout._combatSuspended and definition.isEnabled() then definition.onOpen() end
    layout:RegisterElement(definition)
    if _G.QUI_RegisterFrameResolver then
        _G.QUI_RegisterFrameResolver(key, { resolver = function() return R.hosts[id] end,
            displayName = P.Name(config), category = ns.L["Spell Reminders"], order = 100 })
    end
end

function R.Preview(id, enabled)
    R.previews[id] = enabled or nil
    R.Refresh()
end

local PREVIEW_OUTPUT = { show = true, ready = true }
local MIN_WAKE_DELAY = 0.05
local ACTIVE_POLL_DELAY = 0.2
local DEADLINE_EPSILON = 0.005
local MAX_LAG_POLLS = 10
local DISCOVERY_RETRY_DELAY = 0.25
local MAX_DISCOVERY_RETRIES = 8
local AUDIO_RETRY_DELAY = 0.5
local MAX_AUDIO_RETRIES = 8
local PI_CELL_SYNC_DELAY = 1.0

local updateContext = {}
local wakeTimer, wakeTarget
local discoveryRetryTimer, discoveryRetries = nil, 0
local audioRetryTimer, audioRetries, lastAudioRetrySoundGen, wasAudioLocked = nil, 0, 0, false
local piCellTimer

local function NewOneShotTimer(delay, callback)
    if C_Timer and C_Timer.NewTimer then
        return C_Timer.NewTimer(delay, callback)
    elseif C_Timer and C_Timer.NewTicker then
        local handle
        handle = C_Timer.NewTicker(delay, function()
            if handle then handle:Cancel() end
            callback()
        end, 1)
        return handle
    end
end

local function CancelWake()
    if wakeTimer then
        wakeTimer:Cancel()
        wakeTimer = nil
    end
    wakeTarget = nil
end

local function CancelDiscoveryRetry()
    if discoveryRetryTimer then
        discoveryRetryTimer:Cancel()
        discoveryRetryTimer = nil
    end
end

local function CancelAudioRetry()
    if audioRetryTimer then
        audioRetryTimer:Cancel()
        audioRetryTimer = nil
    end
end

local function CancelPICellTimer()
    if piCellTimer then
        piCellTimer:Cancel()
        piCellTimer = nil
    end
end

local function CancelAuxTimers()
    CancelDiscoveryRetry()
    CancelAudioRetry()
    CancelPICellTimer()
    discoveryRetries = 0
    audioRetries = 0
end

local function CurrentGroupContent()
    local _, kind = IsInInstance()
    if kind == "raid" or IsInRaid() then return "raid" end
    if kind == "party" or IsInGroup() then return "party" end
    return nil
end

local function ScopeWantsFrameCell(pi, scopeCfg)
    if not (scopeCfg and scopeCfg.enabled) then return false end
    if scopeCfg.glow then return true end
    if scopeCfg.duration and pi.durationHost ~= "alert" then return true end
    return false
end

local function WhisperMemberEligible(pi, member)
    local w = pi and pi.whisper
    if not (w and w.enabled and w.glow) then return false end
    if w.mode == "rotation" then
        local list = w.rotation
        if type(list) ~= "table" or #list == 0 then return false end
        if w.cycle then
            return M.Listed(list, member) == true
        end
        local tracking = ns.SpellReminderTracking
        local start = (tracking and tracking.cursor) or 1
        if start < 1 then start = 1 end
        if start > #list then return false end
        for i = start, #list do
            if M.NameMatches(list[i], member.name, member.realm) then
                return true
            end
        end
        return false
    end
    local list = w.names
    if type(list) ~= "table" or #list == 0 then return false end
    return M.Listed(list, member) == true
end
R.WhisperMemberEligible = WhisperMemberEligible

local function PICellTrackingWanted(config)
    local pi = config and config.pi
    if not pi or not pi.enabled then return false end
    local content = CurrentGroupContent()
    local focus = R.Focus and R.Focus()
    local focusGUID = focus and not focus.outsideGroup and focus.guid or nil
    for i = 1, #R.roster do
        local member = R.roster[i]
        if WhisperMemberEligible(pi, member) then
            return true
        end
        if not member.self then
            local scope = M.WatchScope(pi, member, content, focusGUID)
            if scope and ScopeWantsFrameCell(pi, pi[scope]) then
                return true
            end
        end
    end
    return false
end
R.PICellTrackingWanted = PICellTrackingWanted

local SyncAuxTimers

local function OnDiscoveryRetry()
    discoveryRetryTimer = nil
    local tracking = ns.SpellReminderTracking
    local piAllowed = R.PIAllowed(true) == true
    local inGroup = IsInGroup() == true
    if not tracking or R.Restricted() or not piAllowed
        or (not tracking.needsContainerRetry and not inGroup)
    then
        discoveryRetries = 0
        return
    end
    tracking.Discover()
    SyncAuxTimers()
end

local function OnAudioRetry()
    audioRetryTimer = nil
    if not Sounds.needsRetry or (Sounds.Locked and Sounds.Locked()) then
        audioRetries = 0
        return
    end
    Sounds.Refresh()
    SyncAuxTimers()
end

local function OnPICellSync()
    piCellTimer = nil
    local db = R.Store()
    local tracking = ns.SpellReminderTracking
    if not db or not db.enabled or not tracking or not IsInGroup() or not R.PIAllowed(true) then
        return
    end
    -- Detect newly published / replaced group frames without recurring full discovery;
    -- otherwise perform lightweight O(active cells) rebind check.
    if not R.Restricted() and tracking.HasUnseenPublishedFrame and tracking.HasUnseenPublishedFrame() then
        tracking.Discover()
    else
        tracking.Update()
    end
    SyncAuxTimers()
end

SyncAuxTimers = function()
    local db = R.Store()
    if not db or not db.enabled then
        CancelAuxTimers()
        return
    end
    local tracking = ns.SpellReminderTracking
    local inGroup = IsInGroup() == true
    local piAllowed = R.PIAllowed(true) == true
    local restricted = R.Restricted()
    local wantPI = inGroup and piAllowed and PICellTrackingWanted(R.Get(10060)) or false
    local wantDiscoveryRetry = tracking
        and ((tracking.needsContainerRetry and piAllowed)
            or (tracking.needsDiscoveryRetry and wantPI))
        or false

    -- Bounded retry when Blizzard_AuraContainer load or group-frame map publication lags.
    if wantDiscoveryRetry and not restricted then
        if not discoveryRetryTimer and discoveryRetries < MAX_DISCOVERY_RETRIES then
            discoveryRetries = discoveryRetries + 1
            discoveryRetryTimer = NewOneShotTimer(DISCOVERY_RETRY_DELAY, OnDiscoveryRetry)
        end
    else
        CancelDiscoveryRetry()
        if not wantDiscoveryRetry then
            discoveryRetries = 0
        end
    end

    -- Bounded retry when AddAuraSound transiently returns nil while unlocked.
    -- Reset the retry budget and cancel any stale pending timer when the desired
    -- registration signature changes (sound, targets, buffs, channel, or unlock)
    -- so a new/restored registration gets exactly MAX_AUDIO_RETRIES attempts
    -- without inheriting an exhausted budget or an extra in-flight timer.
    local soundGen = Sounds.soundGen or 0
    if soundGen ~= lastAudioRetrySoundGen then
        lastAudioRetrySoundGen = soundGen
        CancelAudioRetry()
        audioRetries = 0
    end
    local audioLocked = Sounds.Locked and Sounds.Locked() or false
    if wasAudioLocked and not audioLocked then
        CancelAudioRetry()
        audioRetries = 0
    end
    wasAudioLocked = audioLocked
    if Sounds.needsRetry and not audioLocked then
        if not audioRetryTimer and audioRetries < MAX_AUDIO_RETRIES then
            audioRetries = audioRetries + 1
            audioRetryTimer = NewOneShotTimer(AUDIO_RETRY_DELAY, OnAudioRetry)
        end
    else
        CancelAudioRetry()
        if not Sounds.needsRetry then
            audioRetries = 0
        end
    end

    -- Scoped 1 Hz sync ONLY while PI frame-cell tracking is actively attached in a group,
    -- so recycled secure-header cells and resized cells stay bound without permanent idle tickers.
    if wantPI and tracking and tracking.HasActiveCells and tracking.HasActiveCells() then
        if not piCellTimer then
            piCellTimer = NewOneShotTimer(PI_CELL_SYNC_DELAY, OnPICellSync)
        end
    else
        CancelPICellTimer()
    end
end
R.SyncAuxTimers = SyncAuxTimers

function R.OnRotationReset()
    discoveryRetries = 0
    local tracking = ns.SpellReminderTracking
    if not R.Restricted() and tracking and tracking.Discover then
        tracking.Discover()
    end
    if R.Update then
        R.Update()
    else
        SyncAuxTimers()
    end
end

local function OnWake()
    wakeTimer = nil
    wakeTarget = nil
    R.Update()
end

local function ScheduleWake(delay, now)
    if not delay then
        CancelWake()
        return
    end
    local target = now + delay
    -- Preserve an already-scheduled matching deadline, or an already-scheduled
    -- earlier short poll so rapid secret cooldown/charge events do not cancel
    -- and recreate the pending 0.2s poll.
    if wakeTimer and wakeTarget then
        if math.abs(wakeTarget - target) < 0.01 then
            return
        end
        if delay <= ACTIVE_POLL_DELAY and wakeTarget >= now and wakeTarget < target then
            return
        end
    end
    CancelWake()
    wakeTarget = target
    wakeTimer = NewOneShotTimer(delay, OnWake)
end

local function MinDelay(best, delay)
    if delay and delay >= 0 then
        if delay < MIN_WAKE_DELAY then delay = MIN_WAKE_DELAY end
        if not best or delay < best then return delay end
    end
    return best
end

local function NextReminderDelay(id, config, state, allowed, piTrack, now)
    if not allowed and not piTrack then
        state.lagStartAt = nil
        return nil
    end

    local best = nil
    local inCastGap = false
    if state.castAt then
        local castLeft = (state.castAt + 0.25) - now
        if castLeft > 0 then
            inCastGap = true
            best = MinDelay(best, castLeft + DEADLINE_EPSILON)
        end
    end

    if allowed and state.encounterAt then
        local encDur = config.readyDuration > 0 and config.readyDuration or 10
        local encLeft = (state.encounterAt + encDur) - now
        if encLeft > 0 then best = MinDelay(best, encLeft + DEADLINE_EPSILON) end
    end

    local cd = state.cooldown
    if cd then
        if allowed and cd.ready == true then
            state.lagStartAt = nil
            if config.showWhenReady and config.readyDuration > 0 and state.readyAt then
                local readyLeft = (state.readyAt + config.readyDuration) - now
                if readyLeft > 0 then best = MinDelay(best, readyLeft + DEADLINE_EPSILON) end
            end
        elseif cd.ready == false then
            if cd.held then
                -- Held / inactive spell (isEnabled == false): wait for SPELL_UPDATE_COOLDOWN.
                state.lagStartAt = nil
            else
                local rem = cd.remaining
                if type(rem) == "number" and rem > 0 then
                    state.lagStartAt = nil
                    best = MinDelay(best, rem + DEADLINE_EPSILON)
                    if allowed and config.showBeforeReady and config.beforeReadyTime > 0 and rem > config.beforeReadyTime then
                        best = MinDelay(best, (rem - config.beforeReadyTime) + DEADLINE_EPSILON)
                    end
                    if allowed and config.ttsCountdown and config.countdownStart > 0 then
                        if rem > config.countdownStart then
                            best = MinDelay(best, (rem - config.countdownStart) + DEADLINE_EPSILON)
                        else
                            local nextBoundary = math.ceil(rem) - 1
                            best = MinDelay(best, (rem - nextBoundary) + DEADLINE_EPSILON)
                        end
                    end
                    if id == 10060 and config.pi and config.pi.enabled
                        and (config.pi.onlyWhenReady or (config.pi.whisper and config.pi.whisper.enabled))
                        and config.pi.grace > 0 and rem > config.pi.grace then
                        best = MinDelay(best, (rem - config.pi.grace) + DEADLINE_EPSILON)
                    end
                    -- Secret timing with an estimate enabled still needs active polling
                    -- so readiness and early-alert curves evaluate on time if the real
                    -- CD finishes before the estimate (even when no duration object exists).
                    if cd.secretTiming and not inCastGap then
                        best = MinDelay(best, ACTIVE_POLL_DELAY)
                    end
                elseif not inCastGap then
                    if cd.secretTiming then
                        state.lagStartAt = nil
                        best = MinDelay(best, ACTIVE_POLL_DELAY)
                    else
                        -- Bound expired-API lag polling by elapsed wall time (10 intervals = 2.0s)
                        -- so bursts of unrelated same-timestamp events cannot exhaust the retry window.
                        if not state.lagStartAt then
                            state.lagStartAt = now
                        end
                        if (now - state.lagStartAt) < (MAX_LAG_POLLS * ACTIVE_POLL_DELAY - 0.001) then
                            best = MinDelay(best, ACTIVE_POLL_DELAY)
                        end
                    end
                end
            end
        else
            state.lagStartAt = nil
        end
    end

    return best
end

function R.Update(onCooldownEvent)
    local db = R.Store()
    if not db then
        CancelWake()
        CancelAuxTimers()
        return
    end
    local now = GetTime()
    local layout = ns.QUI_LayoutMode
    local inCombat = InCombatLockdown()
    local previewsAllowed = not inCombat and not (layout and layout._combatSuspended)
    local _, _, classID = UnitClass("player")
    local _, instance = IsInInstance()
    updateContext.classID = M.Plain(classID)
    updateContext.specID = M.Plain(ns.Helpers.GetCurrentSpecID())
    updateContext.instance = instance
    updateContext.combat = inCombat

    local nextDelay
    for id, host in pairs(R.hosts) do
        local config = db.reminders[id]
        if config then
            local state = R.states[id]
            local info = C_Spell.GetSpellCooldown(id)
            local charges = M.Plain(C_Spell.GetSpellCharges(id))
            local duration = C_Spell.GetSpellCooldownDuration(id, true)
            if charges and C_Spell.GetSpellChargeDuration then duration = C_Spell.GetSpellChargeDuration(id) end
            local remaining = duration and duration.GetRemainingDuration and M.Plain(duration:GetRemainingDuration())
            state.cooldown = M.Cooldown(info, now, onCooldownEvent, state.cooldown, state.castAt, config, charges, remaining)
            local override = C_Spell.GetOverrideSpell and M.Plain(C_Spell.GetOverrideSpell(config.spellID))
            updateContext.known = M.Plain(C_SpellBook.IsSpellKnown(override or config.spellID)) == true
            local allowed = db.enabled and M.Allowed(config, updateContext) or false
            local output = M.Step(config, state, state.cooldown, now, allowed)
            if allowed then Sounds.Notify(config, output) end
            local preview = previewsAllowed and (R.previews[id] or host.layoutPreview)
            if host.gameplayHidden then host:SetShown(preview or false) end
            if preview then
                P.Draw(host.icon, config, PREVIEW_OUTPUT, nil, P.Name(config))
            else
                -- Do not draw a native early alert for disabled/unknown spells.
                P.Draw(host.icon, config, output, allowed and state.cooldown.ready == false and duration or nil)
            end
            host.drag:SetShown(R.previews[id] == true and not inCombat
                and not (layout and layout.isActive))
            if db.enabled then
                local piTrack = id == 10060 and R.PIAllowed(true) or false
                local delay = NextReminderDelay(id, config, state, allowed, piTrack, now)
                if delay and (not nextDelay or delay < nextDelay) then
                    nextDelay = delay
                end
            end
        else
            host.icon:Hide(); host.drag:Hide()
        end
    end
    Sounds.Update()
    if ns.SpellReminderTracking then ns.SpellReminderTracking.Update() end
    ScheduleWake(nextDelay, now)
    SyncAuxTimers()
end

function R.Refresh()
    local db = R.Store()
    if not db then
        CancelWake()
        CancelAuxTimers()
        return
    end
    discoveryRetries = 0
    R.revision = R.revision + 1
    R.Roster()
    if R.Restricted() then
        R.pending = true
        -- Removing native sound registrations is permitted even when new art
        -- and sound registrations must wait for combat restrictions to lift.
        Sounds.Refresh()
        R.Update()
        return
    end
    R.pending = nil
    for id, host in pairs(R.hosts) do
        if not db.reminders[id] then
            P.StopEffects(host.icon); host:Hide()
            host.layoutPreview = nil
            R.parked[id] = host
            R.states[id], R.hosts[id] = nil, nil
            R.movers[id] = nil
            if ns.QUI_LayoutMode then ns.QUI_LayoutMode:UnregisterElement(AnchorKey(id)) end
            if ns.Settings and ns.Settings.Registry then
                ns.Settings.Registry:UnregisterLookupKey("spellRemindersPage", AnchorKey(id))
            end
            if _G.QUI_UnregisterFrameResolver then _G.QUI_UnregisterFrameResolver(AnchorKey(id)) end
        end
    end
    local initial = {}
    for id, config in pairs(db.reminders) do
        M.Normalize(config)
        initial[id] = R.hosts[id] == nil
        local host = R.hosts[id] or R.parked[id] or CreateHost(id)
        -- Layout Mode may have dropped the hide while this host sat parked.
        local tracked = R.parked[id] and ns.QUI_LayoutMode and ns.QUI_LayoutMode._gameplayHidden
        if tracked then host.gameplayHidden = tracked[AnchorKey(id)] end
        R.parked[id] = nil
        R.hosts[id] = host
        R.states[id] = R.states[id] or {}
        host:SetSize(config.size, config.size)
        P.ConfigureIcon(host.icon, config)
        if not db.enabled or not config.enabled then host.layoutPreview = nil end
        host:SetShown(not host.gameplayHidden or R.previews[id] == true or host.layoutPreview == true)
        RegisterMover(id)
    end
    -- Resolve anchors after every host is registered, including references
    -- from one spell reminder to another.
    for id, host in pairs(R.hosts) do Position(id, db.reminders[id], host, initial[id]) end
    Sounds.Refresh()
    local tracking = ns.SpellReminderTracking
    if tracking then tracking.Configure() end
    CancelWake()
    R.SyncLayoutSettings()
    R.Update()
    local layout = ns.QUI_LayoutMode
    for id, host in pairs(R.hosts) do
        SetPreviewBounds(host.drag, host)
        local handle = layout and layout._handles and layout._handles[AnchorKey(id)]
        if handle and handle._isChildOverlay and handle._parentFrame == host then SetPreviewBounds(handle, host) end
        if initial[id] and layout and layout.SyncElement then layout:SyncElement(AnchorKey(id)) end
    end
end

local events = CreateFrame("Frame")
for _, event in ipairs({ "PLAYER_ENTERING_WORLD", "SPELL_UPDATE_COOLDOWN", "SPELL_UPDATE_CHARGES",
    "SPELLS_CHANGED", "PLAYER_REGEN_ENABLED", "PLAYER_REGEN_DISABLED", "ENCOUNTER_START",
    "GROUP_ROSTER_UPDATE", "PLAYER_FOCUS_CHANGED", "ZONE_CHANGED_NEW_AREA", "CHALLENGE_MODE_COMPLETED",
    "CHAT_MSG_WHISPER", "CHAT_MSG_BN_WHISPER", "ADDON_RESTRICTION_STATE_CHANGED" }) do events:RegisterEvent(event) end
events:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
events:RegisterUnitEvent("PLAYER_SPECIALIZATION_CHANGED", "player")
events:RegisterUnitEvent("UNIT_FACTION", "focus", "player")
events:SetScript("OnEvent", function(_, event, unit, _, spellID)
    local tracking = ns.SpellReminderTracking
    if event == "ADDON_RESTRICTION_STATE_CHANGED" then
        discoveryRetries = 0
        if R.pending and not R.Restricted() then
            R.Refresh()
        else
            Sounds.Refresh()
            if not R.Restricted() and tracking then tracking.Discover() end
            R.Update()
        end
        return
    end
    if event == "CHAT_MSG_WHISPER" or event == "CHAT_MSG_BN_WHISPER" then
        -- Deliberately discard the sender and message, which may be secret.
        if tracking then tracking.Whisper(event == "CHAT_MSG_BN_WHISPER") end
        return
    end
    if event == "UNIT_SPELLCAST_SUCCEEDED" then
        spellID = M.Plain(spellID)
        if type(spellID) ~= "number" then return end
        for id, state in pairs(R.states) do
            local override = C_Spell.GetOverrideSpell and M.Plain(C_Spell.GetOverrideSpell(id))
            if id == spellID or override == spellID then
                state.castAt, state.encounterAt, state.earlySpoken, state.countdown = GetTime(), nil, nil, nil
            end
        end
        if spellID == 10060 and tracking then tracking.Cast() end
        R.Update()
    elseif event == "SPELL_UPDATE_COOLDOWN" then
        R.Update(true)
    elseif event == "SPELL_UPDATE_CHARGES" then
        R.Update()
    elseif event == "ENCOUNTER_START" then
        for id, state in pairs(R.states) do
            local config = R.Get(id)
            if config and config.encounterStart then state.encounterAt = GetTime() end
        end
        R.Update()
    elseif event == "GROUP_ROSTER_UPDATE" or event == "PLAYER_FOCUS_CHANGED" then
        discoveryRetries = 0
        R.Roster()
        Sounds.Refresh()
        if tracking then tracking.ClearRequest() end
        if not R.Restricted() and tracking then tracking.Discover() end
        R.Update()
    elseif event == "UNIT_FACTION" then
        local plainUnit = M.Plain(unit)
        if plainUnit ~= "focus" and plainUnit ~= "player" then return end
        Sounds.Refresh()
        if not R.Restricted() and tracking then tracking.Discover() end
        R.Update()
    elseif event == "PLAYER_REGEN_DISABLED" then
        for id in pairs(R.previews) do R.previews[id] = nil end
        R.Update()
    else
        if tracking then tracking.ClearRequest() end
        R.Refresh()
    end
end)

return R
