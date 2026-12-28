local _, ns = ...
local Frames = ns.QUI_GroupFrames
local Names = ns.QUI_GroupFrameNicknames
local IsSecretValue = ns.Helpers.IsSecretValue
local Nicknames = {}
Frames.Nicknames = Nicknames

-- One short, versioned announcement. Only the client-supplied sender can
-- identify its owner. No requests, forwarded names or persistent peer data.
local PREFIX = "QUI_GF_NICK"
-- Leave time for one ticker interval before the three-minute display limit.
local INTERVAL, LIFETIME, THROTTLE = 90, 175, 5
-- Allow some jitter between consecutive announcements from a peer.
local RECEIVE_GAP = 3
local events = CreateFrame("Frame")
local profile, personal, overrides, listening, publishing
local channel, ticker, registered
local members = {}
local nextSend, nextAnnouncement = 0, 0

local function Active()
    return profile and profile == QUI.db.profile and Frames.initialized and Frames:IsEnabled()
end

local function GroupChannel()
    if not IsInGroup() or GetNumGroupMembers() < 2 then return nil end
    if IsInGroup(_G.LE_PARTY_CATEGORY_INSTANCE) then return "INSTANCE_CHAT" end
    return IsInRaid() and "RAID" or "PARTY"
end

local function MemberUnit(unit)
    if IsSecretValue(unit) then return false end -- @secret-policy: reject-secret-ids
    return type(unit) == "string" and (unit == "player" or unit:match("^party%d+$") or unit:match("^raid%d+$"))
end

local function UsesRegionalNames()
    return ns.Client and ns.Client.isForever and _G.RegionalUniqueNamesEnabled and _G.RegionalUniqueNamesEnabled()
end

local function Identity(unit)
    if not UnitIsPlayer(unit) then return end
    local guid = UnitGUID(unit)
    local name, realm = UnitFullName(unit)
    if IsSecretValue(guid) or IsSecretValue(name) or IsSecretValue(realm) then return end -- @secret-policy: reject-secret-ids
    if not guid or guid == "" or not name or name == "" then return end
    if UsesRegionalNames() then
        local first, surname = _G.UnitNameUnmodified(unit)
        if IsSecretValue(first) or IsSecretValue(surname) then return end -- @secret-policy: reject-secret-ids
        if not first or first == "" then return end
        name = first
        if surname and surname ~= "" then
            name = first .. Constants.CharacterNameSeparatorConsts.CHARACTERNAME_SURNAME_SEPARATOR .. surname
        end
        return name, guid, name
    end
    if not realm or realm == "" then realm = GetNormalizedRealmName() end
    if IsSecretValue(realm) or not realm or realm == "" then return end
    return name .. "-" .. realm, guid, name, realm
end

function Nicknames.ForUnit(unit)
    if not Active() or not MemberUnit(unit) then return end
    local isSelf = UnitIsUnit(unit, "player")
    if IsSecretValue(isSelf) then return end -- @secret-policy: reject-secret-ids
    if isSelf then return personal end
    if not overrides and not listening then return end
    local owner, guid, name, realm = Identity(unit)
    if not owner then return end
    if overrides then
        local label = overrides[Names.OverrideKey(name, realm)]
        if not label and realm then
            local home = GetNormalizedRealmName()
            if not IsSecretValue(home) and realm == home then label = overrides[ns.Helpers.FoldUTF8(name)] end
        end
        if label then return label end
    end
    local member = members[owner]
    if listening and member and member.guid == guid and member.expires and GetTime() < member.expires then
        return member.label
    end
end

local function ChatLocked()
    return C_ChatInfo.InChatMessagingLockdown and C_ChatInfo.InChatMessagingLockdown()
end

local function Announce(now)
    if not publishing or not channel or not next(members) or now < nextSend or now < nextAnnouncement then return end
    local settings = Names.Settings()
    if not Active() or not settings or settings.share ~= true or personal ~= settings.personal
        or channel ~= GroupChannel() or ChatLocked() then return end
    -- Send synchronously. A queued send could outlive consent or reach a
    -- different party. The shared bandwidth monitor accounts for direct sends.
    nextSend = now + THROTTLE
    local result = C_ChatInfo.SendAddonMessage(PREFIX, "1:" .. personal, channel)
    if result == true or result == Enum.SendAddonMessageResult.Success then
        nextAnnouncement = now + INTERVAL
    end
end

local function Receive(prefix, payload, distribution, sender)
    if IsSecretValue(prefix) or IsSecretValue(payload) or IsSecretValue(distribution)
        or IsSecretValue(sender) then return end -- @secret-policy: reject-secret-value
    if prefix ~= PREFIX or not listening or not channel or distribution ~= channel
        or type(payload) ~= "string" or #payload > 66 or payload:sub(1, 2) ~= "1:"
        or type(sender) ~= "string" or sender == "" or #sender > 128 then return end
    local settings = Names.Settings()
    if not Active() or not settings or settings.showShared ~= true or channel ~= GroupChannel() or ChatLocked() then return end
    -- Preserve the event's full identity. Only resolve a missing realm for
    -- an unambiguous home-realm member.
    if not members[sender] and not sender:find("-", 1, true) then
        if UsesRegionalNames() then return end
        local realm = GetNormalizedRealmName()
        if IsSecretValue(realm) or type(realm) ~= "string" or realm == "" then return end
        local fullName = sender .. "-" .. realm
        if not members[fullName] then return end
        for owner, peer in pairs(members) do
            if owner ~= fullName and peer and peer.name == sender then return end
        end
        sender = fullName
    end
    local member = members[sender]
    local now = GetTime()
    if not member or (member.nextUpdate and now < member.nextUpdate) then return end
    local label = Names.Validate(payload:sub(3))
    if not label then return end
    local owner, guid = Identity(member.unit)
    if owner ~= sender or guid ~= member.guid then return end

    local changed = member.label ~= label or now >= member.expires
    member.nextUpdate = now + RECEIVE_GAP
    member.expires = now + LIFETIME
    if changed then
        member.label = label
        Frames:RefreshNameText(member.unit)
    end
end

local function Tick()
    if not Active() then Nicknames.Disable() return end
    local now = GetTime()
    for _, member in pairs(members) do
        if member and member.expires and now >= member.expires then
            member.label, member.expires = nil, nil
            Frames:RefreshNameText(member.unit)
        end
    end
    Announce(now)
end

local function SyncRoster()
    if not Active() then Nicknames.Disable() return end
    local route = (listening or publishing) and GroupChannel() or nil
    local current, repaint = {}, false
    if route then
        local raid = IsInRaid()
        local player = UnitGUID("player")
        if IsSecretValue(player) then player = nil end
        for i = 1, GetNumGroupMembers() - (raid and 0 or 1) do
            local unit = (raid and "raid" or "party") .. i
            local owner, guid, name = Identity(unit)
            local connected = UnitIsConnected(unit)
            if owner and player and guid ~= player and not IsSecretValue(connected) and connected then
                local previous = route == channel and members[owner]
                if not previous or previous.guid ~= guid then
                    previous = { guid = guid, name = name }
                    nextAnnouncement = 0
                elseif previous.unit ~= unit and previous.label then
                    repaint = true
                end
                previous.unit = unit
                if current[owner] ~= nil then
                    current[owner] = false -- Ambiguous identities cannot publish.
                else
                    current[owner] = previous
                end
            end
        end
    end
    for owner, member in pairs(members) do
        if member and member.label and current[owner] ~= member then repaint = true end
    end
    members, channel = current, route
    if repaint then Frames:RefreshNameText() end
    if route then
        if not ticker then ticker = C_Timer.NewTicker(THROTTLE, Tick) end
        Announce(GetTime())
    elseif ticker then
        ticker:Cancel()
        ticker = nil
    end
end

events:SetScript("OnEvent", function(_, event, ...)
    if event == "CHAT_MSG_ADDON" then
        Receive(...)
    elseif event == "UNIT_NAME_UPDATE" or event == "UNIT_CONNECTION" then
        if MemberUnit(...) then SyncRoster() end
    else
        SyncRoster()
    end
end)

function Nicknames.Disable()
    if not profile then return end
    events:UnregisterAllEvents()
    if ticker then ticker:Cancel() end
    profile, personal, overrides, listening, publishing = nil, nil, nil, nil, nil
    members, channel, ticker = {}, nil, nil
    Frames:RefreshNameText()
end

function Nicknames.Configure()
    local settings = Names.Settings()
    if not Frames.initialized or not Frames:IsEnabled() or not settings then return Nicknames.Disable() end
    local label = Names.Validate(settings.personal)
    local aliases = Names.ParseOverrides(settings.overrides)
    if aliases and not next(aliases) then aliases = nil end
    if settings.showShared == true and not registered and C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
        local result = C_ChatInfo.RegisterAddonMessagePrefix(PREFIX)
        local codes = Enum.RegisterAddonMessagePrefixResult
        registered = result == true or result == codes.Success or result == codes.DuplicatePrefix
    end
    local receive = settings.showShared == true and registered
    local send = settings.share == true and label and C_ChatInfo and C_ChatInfo.SendAddonMessage ~= nil
    if not label and not aliases and not receive then return Nicknames.Disable() end

    if profile ~= QUI.db.profile then
        members = {}
    elseif listening and not receive then
        for _, member in pairs(members) do
            if member then member.label, member.expires, member.nextUpdate = nil, nil, nil end
        end
    end
    if label ~= personal or publishing ~= send then nextAnnouncement = 0 end
    profile, personal, overrides = QUI.db.profile, label, aliases
    listening, publishing = receive, send

    events:UnregisterAllEvents()
    if listening then
        events:RegisterEvent("CHAT_MSG_ADDON")
    end
    if listening or publishing then
        events:RegisterEvent("GROUP_ROSTER_UPDATE")
        events:RegisterEvent("PLAYER_ENTERING_WORLD")
        events:RegisterEvent("PLAYER_REGEN_ENABLED")
        events:RegisterEvent("UNIT_NAME_UPDATE")
        events:RegisterEvent("UNIT_CONNECTION")
    end
    SyncRoster()
    Frames:RefreshNameText()
end
