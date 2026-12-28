local _, ns = ...
local S = { registrations = {}, needsRetry = false, soundGen = 0 }
ns.SpellReminderSounds = S
local lastResolvedSound = nil
local lastDesiredKeys = {}
local lastDesiredCount = 0
local lastLocked = false

local function ResetDesiredTracking()
    lastResolvedSound = nil
    for k in pairs(lastDesiredKeys) do lastDesiredKeys[k] = nil end
    lastDesiredCount = 0
    lastLocked = false
end

function S.Resolve(name)
    if not name or name == "None" then return nil end
    if name == "QUI Reminder Bell" then return 567458 end
    return ns.LSM and ns.LSM:Fetch("sound", name, true)
end

function S.Play(name, channel)
    local sound = S.Resolve(name)
    if sound then PlaySoundFile(sound, channel or "Master") end
end

function S.Speak(text, voice)
    if not C_VoiceChat or not C_VoiceChat.SpeakText or text == "" then return end
    if not voice or voice == 0 then
        local voices = C_VoiceChat.GetTtsVoices() or {}
        voice = voices[1] and voices[1].voiceID
    end
    if voice then
        C_VoiceChat.SpeakText(voice, text, 0, 100)
    end
end

function S.Notify(config, output)
    local name = ns.SpellReminderPresentation.Name(config)
    if output.readyNotice then
        if config.readySound then S.Play(config.sound, config.soundChannel) end
        if config.ttsReady then S.Speak(config.ttsReadyText ~= "" and config.ttsReadyText or name, config.voice) end
    elseif output.earlyNotice then
        if config.earlySound then S.Play(config.sound, config.soundChannel) end
        if config.ttsEarly then S.Speak(config.ttsEarlyText ~= "" and config.ttsEarlyText or name, config.voice) end
    end
    if output.countdown then S.Speak(tostring(output.countdown), config.voice) end
end

function S.Clear()
    S.needsRetry = false
    ResetDesiredTracking()
    for key, record in pairs(S.registrations) do
        C_UnitAuras.RemoveAuraSound(record.id)
        S.registrations[key] = nil
    end
end

local function RestrictionLocked(restrictions, restrictionType)
    if restrictions.GetAddOnRestrictionState then
        local state = restrictions.GetAddOnRestrictionState(restrictionType)
        if state ~= nil then
            local states = Enum and Enum.AddOnRestrictionState
            local inactive = states and states.Inactive or 0
            return state ~= inactive
        end
    end
    return restrictions.IsAddOnRestrictionActive
        and restrictions.IsAddOnRestrictionActive(restrictionType) == true or false
end

local function Locked()
    if InCombatLockdown() then return true end
    local restrictions, types = C_RestrictedActions, Enum and Enum.AddOnRestrictionType
    if not (restrictions and types) then return false end
    return RestrictionLocked(restrictions, types.Combat)
        or RestrictionLocked(restrictions, types.Encounter)
end
S.Locked = Locked

local function Targets(pi)
    local R, M = ns.SpellReminders, ns.SpellReminderModel
    local targets = {}
    local focus = R.Focus()
    if pi.focusSound and pi.focus.enabled and focus then targets.focus = "focus" end
    local content = IsInRaid() and "raid" or "party"
    if not pi[content .. "Sound"] then return targets end
    local focusGUID = focus and not focus.outsideGroup and focus.guid
    for _, member in ipairs(R.roster) do
        if M.WatchScope(pi, member, content, focusGUID) == content then
            targets[member.unit] = content
        end
    end
    return targets
end

function S.Reconcile(pi, enabled)
    if not C_UnitAuras or not C_UnitAuras.AddAuraSound then return end
    if not enabled or not pi then
        S.Clear()
        return
    end
    if not ((pi.focusSound and pi.focus.enabled) or (pi.partySound and pi.party.enabled)
        or (pi.raidSound and pi.raid.enabled)) then
        S.Clear()
        return
    end
    local sound = S.Resolve(pi.sound)
    if not sound then S.Clear(); return end
    local desired = {}
    local desiredCount = 0
    local desiredChanged = (sound ~= lastResolvedSound)
    for unit, scope in pairs(Targets(pi)) do
        for id in pairs(ns.SpellReminderModel.BuffIDs(pi, scope)) do
            local key = unit .. ":" .. id .. ":" .. tostring(sound) .. ":" .. pi.soundChannel
            local info = { unitToken = unit, spellID = id, outputChannel = pi.soundChannel }
            if type(sound) == "number" then info.soundFileID = sound else info.soundFileName = sound end
            if not desired[key] then
                desiredCount = desiredCount + 1
                if not lastDesiredKeys[key] then
                    desiredChanged = true
                end
            end
            desired[key] = info
        end
    end
    if desiredCount ~= lastDesiredCount then
        desiredChanged = true
    end
    local locked = Locked() == true
    local lockJustLifted = (lastLocked == true and not locked)
    lastLocked = locked
    if desiredChanged or lockJustLifted then
        lastResolvedSound = sound
        for k in pairs(lastDesiredKeys) do lastDesiredKeys[k] = nil end
        for key in pairs(desired) do lastDesiredKeys[key] = true end
        lastDesiredCount = desiredCount
        S.soundGen = (S.soundGen or 0) + 1
    end
    -- Removing sounds is allowed during combat and encounters. Retire stale
    -- recipients and settings immediately, even when replacements must wait.
    for key, record in pairs(S.registrations) do
        if not desired[key] then
            C_UnitAuras.RemoveAuraSound(record.id)
            S.registrations[key] = nil
        end
    end
    -- AddAuraSound can resume between pulls while aura artwork is still secret.
    if locked then
        S.needsRetry = false
        return
    end
    local pending = {}
    for key, info in pairs(desired) do
        if not S.registrations[key] then
            local ok, registration = pcall(C_UnitAuras.AddAuraSound, Enum.UnitAuraSoundTrigger.Added, info)
            if not ok or not registration then
                for _, added in pairs(pending) do C_UnitAuras.RemoveAuraSound(added.id) end
                S.needsRetry = true
                return
            end
            pending[key] = { id = registration }
        end
    end
    for key, record in pairs(pending) do S.registrations[key] = record end
    S.needsRetry = false
end

local function PIReady()
    local state = ns.SpellReminders.states[10060]
    return state ~= nil and state.cooldown ~= nil and state.cooldown.ready == true
end

local lsmRegisteredFor = nil
local function OnSoundMediaChanged(event, mediatype, key)
    if mediatype ~= "sound" then return end
    local R = ns.SpellReminders
    if not R or not R.Get then return end
    if event == "LibSharedMedia_Registered" then
        local config = R.Get(10060)
        local pi = config and config.pi
        if not pi then return end
        local globalOverride = ns.LSM and ns.LSM.GetGlobal and ns.LSM:GetGlobal("sound") or nil
        local effectiveKey = globalOverride or pi.sound
        if not effectiveKey or key ~= effectiveKey then
            return
        end
    end
    S.Refresh()
    if R.SyncAuxTimers then
        R.SyncAuxTimers()
    end
end

local function EnsureMediaCallbacks()
    local lsm = ns.LSM
    if lsm == lsmRegisteredFor then return end
    if lsmRegisteredFor and type(lsmRegisteredFor.UnregisterCallback) == "function" then
        lsmRegisteredFor.UnregisterCallback(S, "LibSharedMedia_Registered")
        lsmRegisteredFor.UnregisterCallback(S, "LibSharedMedia_SetGlobal")
    end
    lsmRegisteredFor = nil
    if lsm and type(lsm.RegisterCallback) == "function" then
        lsm.RegisterCallback(S, "LibSharedMedia_Registered", OnSoundMediaChanged)
        lsm.RegisterCallback(S, "LibSharedMedia_SetGlobal", OnSoundMediaChanged)
        lsmRegisteredFor = lsm
    end
end

function S.Refresh()
    EnsureMediaCallbacks()
    local R = ns.SpellReminders
    local config = R.Get(10060)
    S.ready = PIReady()
    S.Reconcile(config and config.pi, R.PIAllowed(true) and S.ready)
end

EnsureMediaCallbacks()

function S.Update()
    -- Remove sounds as soon as PI is unavailable, including the cast-to-API
    -- update gap. Visual early windows and estimates never enable audio.
    -- Rearming may be combat/encounter locked; restriction events and bounded
    -- audio retries rearm it later.
    if PIReady() ~= S.ready then S.Refresh() end
end

return S
