local _, ns = ...

local SetGroupCandidateFilters = ns.AuraSkin and ns.AuraSkin.SetGroupCandidateFilters
    or function(container, key, filters) container:SetAuraGroupCandidateFilters(key, filters) end
local Helpers = ns.Helpers
local QUICore = ns.Addon
local LSM = ns.MediaCache or ns.LSM

local function CJKFont(fs, p, s, f)
    if ns.Helpers and ns.Helpers.ApplyFontWithFallback then
        ns.Helpers.ApplyFontWithFallback(fs, p, s, f)
    else
        fs:SetFont(p, s, f)
    end
end

local CDMBars = {}
ns.CDMBars = CDMBars
local Sources = ns.CDMSources
local Renderers = ns.CDMRenderers

local GetGeneralFont = Helpers.GetGeneralFont
local GetGeneralFontOutline = Helpers.GetGeneralFontOutline
local GetTime = GetTime
local InCombatLockdown = InCombatLockdown

local type = type
local ipairs = ipairs
local CreateFrame = CreateFrame
local issecretvalue = issecretvalue
local _securecall = securecallfunction or function(fn, ...) return fn(...) end

local function IsSecretValue(value)
    return issecretvalue and issecretvalue(value)
end

local function IsAccessibleTable(tbl)
    if IsSecretValue(tbl) then
        return false -- @secret-policy: reject-secret-value
    end
    if type(tbl) ~= "table" then return false end
    local ca = _G.canaccesstable
    if ca and not ca(tbl) then
        return false -- @secret-policy: reject-secret-value
    end
    return true
end

local CACHE_UNSET = {}
local pairedBars = {}
local pairedBarIndex = {}
local pairedBarsByCid = {}
local pairedBarsByBlzChild = setmetatable({}, { __mode = "k" })
local hookedBlzChildren = setmetatable({}, { __mode = "k" })
local dirtyLayoutPools = {}
local SyncPairedWakeEvents
local ParkPairedMirrorIfIdle

local function ClearPairedBarMirrorCache(bar)
    bar._lastMin = CACHE_UNSET
    bar._lastMax = CACHE_UNSET
    bar._lastNameText = CACHE_UNSET
    bar._lastIconTex = CACHE_UNSET
    bar._lastDurText = CACHE_UNSET
    bar._mirrorStaticSynced = nil
    bar._lastMirroredBlz = nil
end

local function UnindexPairedBarBlzChild(bar)
    local prevBlz = bar._indexedBlzChild
    if not prevBlz then return end
    local bucket = pairedBarsByBlzChild[prevBlz]
    if bucket then
        for i = #bucket, 1, -1 do
            if bucket[i] == bar then
                bucket[i] = bucket[#bucket]
                bucket[#bucket] = nil
                break
            end
        end
        if #bucket == 0 then
            pairedBarsByBlzChild[prevBlz] = nil
        end
    end
    bar._indexedBlzChild = nil
end

local function SetBarBlzChild(bar, blz)
    if bar._indexedBlzChild == blz then
        bar._blzChild = blz
        return
    end
    UnindexPairedBarBlzChild(bar)
    bar._blzChild = blz
    if blz ~= nil then
        local bucket = pairedBarsByBlzChild[blz]
        if not bucket then
            bucket = {}
            pairedBarsByBlzChild[blz] = bucket
        end
        bucket[#bucket + 1] = bar
        bar._indexedBlzChild = blz
    end
end

local function UnindexPairedBarCid(bar)
    local prevCid = bar._indexedBlzCid
    if not prevCid then return end
    local bucket = pairedBarsByCid[prevCid]
    if bucket then
        for i = #bucket, 1, -1 do
            if bucket[i] == bar then
                bucket[i] = bucket[#bucket]
                bucket[#bucket] = nil
                break
            end
        end
        if #bucket == 0 then
            pairedBarsByCid[prevCid] = nil
        end
    end
    bar._indexedBlzCid = nil
end

local pairedActiveCount = 0
local pairedWatchCount = 0
local SyncBarMirrorCounts

local function IndexPairedBarCid(bar)
    local cid = bar._blzCooldownID
    if bar._indexedBlzCid == cid then return end
    UnindexPairedBarCid(bar)
    if not IsSecretValue(cid) and cid ~= nil then
        local bucket = pairedBarsByCid[cid]
        if not bucket then
            bucket = {}
            pairedBarsByCid[cid] = bucket
        end
        bucket[#bucket + 1] = bar
        bar._indexedBlzCid = cid
    end
end

local function RegisterPairedBar(bar)
    if not (bar and bar._isOwnedBar and bar._blzCooldownID) then return end
    if not pairedBarIndex[bar] then
        local idx = #pairedBars + 1
        pairedBars[idx] = bar
        pairedBarIndex[bar] = idx
        bar._blzResolveRetries = 0
    end
    IndexPairedBarCid(bar)
    if SyncBarMirrorCounts then SyncBarMirrorCounts(bar) end
    if SyncPairedWakeEvents then SyncPairedWakeEvents() end
end

local function UnregisterPairedBar(bar)
    if not bar then return end
    UnindexPairedBarCid(bar)
    SetBarBlzChild(bar, nil)
    local idx = pairedBarIndex[bar]
    if not idx then
        if SyncBarMirrorCounts then SyncBarMirrorCounts(bar) end
        return
    end
    local last = #pairedBars
    if idx ~= last then
        local moved = pairedBars[last]
        pairedBars[idx] = moved
        pairedBarIndex[moved] = idx
    end
    pairedBars[last] = nil
    pairedBarIndex[bar] = nil
    if SyncBarMirrorCounts then SyncBarMirrorCounts(bar) end
    if SyncPairedWakeEvents then SyncPairedWakeEvents() end
end

local MAX_RECYCLE_POOL_SIZE = 20
local STATUS_BAR_INTERPOLATION_IMMEDIATE = 0
local STATUS_BAR_TIMER_REMAINING = 1

local function setResolveCallerTag(tag)
    local R = ns.CDMResolvers
    if R and R.SetResolveCallerTag then R.SetResolveCallerTag(tag) end
end

local function SetStatusBarValue(statusBar, value)
    if Renderers and Renderers.SetStatusBarValue then
        return Renderers.SetStatusBarValue(statusBar, value, 0, 1)
    end
    if not statusBar then return false end
    statusBar:SetMinMaxValues(0, 1)
    statusBar:SetValue(value)
    return true
end

local function SetStatusBarFull(statusBar)
    if Renderers and Renderers.SetStatusBarFull then
        return Renderers.SetStatusBarFull(statusBar)
    end
    return SetStatusBarValue(statusBar, 1)
end

local function ClearStatusBar(statusBar)
    if Renderers and Renderers.ClearStatusBar then
        return Renderers.ClearStatusBar(statusBar)
    end
    return SetStatusBarValue(statusBar, 0)
end

local function GetBorderSizePx(frame, settings)
    local borderSize = settings and settings.borderSize
    if type(borderSize) ~= "number" then
        borderSize = 2
    end
    if borderSize <= 0 then return 0 end
    if QUICore and QUICore.Pixels then
        return QUICore:Pixels(borderSize, frame)
    end
    if QUICore and QUICore.GetPixelSize then
        return borderSize * QUICore:GetPixelSize(frame)
    end
    return borderSize
end

local function SetStatusBarTimerDuration(statusBar, durObj)
    if Renderers and Renderers.SetStatusBarTimerDuration then
        return Renderers.SetStatusBarTimerDuration(statusBar, durObj, STATUS_BAR_TIMER_REMAINING)
    end
    if not statusBar or not durObj or not statusBar.SetTimerDuration then
        return false
    end
    statusBar:SetTimerDuration(durObj, STATUS_BAR_INTERPOLATION_IMMEDIATE, STATUS_BAR_TIMER_REMAINING)
    return true
end

local function RearmVisibleDurationBarTimer(bar, deferOneFrame)
    if not (bar and bar._active and not bar._hideDurationText) then
        return false
    end

    local durObj = bar._durObj
    if not durObj or type(durObj) == "number" then
        return false
    end

    local statusBar = bar.StatusBar
    if not (statusBar and statusBar.SetTimerDuration) then
        return false
    end

    local ok = SetStatusBarTimerDuration(statusBar, durObj)
    if ok then
        bar._cSideFill = true
        bar._preferDurObjFill = true
    end

    if deferOneFrame and C_Timer and C_Timer.After and not bar._timerShowRearmPending then
        bar._timerShowRearmPending = true
        C_Timer.After(0, function()
            bar._timerShowRearmPending = nil
            RearmVisibleDurationBarTimer(bar, false)
        end)
    end

    return ok
end

local poolsByKey = { trackedBar = { bars = {}, runs = {}, key = "trackedBar" } }
local statesByContainer = {}

local function GetBarState(container, containerKey)
    local state = statesByContainer[container]
    if not state then
        containerKey = containerKey or "trackedBar"
        state = poolsByKey[containerKey]
        if not state then
            state = { bars = {}, runs = {}, key = containerKey }
            poolsByKey[containerKey] = state
        end
        state.container = container
        statesByContainer[container] = state
    end
    return state
end

local function NextBar(pools, previous)
    local state = previous and previous._barState
    local key = state and state.key
    local index = previous and previous._barIndex or 0
    if not state then key, state = next(pools) end
    while state do
        index = index + 1
        if state.bars[index] then return state.bars[index] end
        key, state = next(pools, key)
        index = 0
    end
end

local function EnumerateBars()
    return NextBar, poolsByKey
end

local recyclePool = {}
local barTimerFrame = CreateFrame("Frame")
local barTimerGroup = barTimerFrame:CreateAnimationGroup()
local barTimerAnim = barTimerGroup:CreateAnimation()
barTimerAnim:SetDuration(0.1)
barTimerGroup:SetLooping("REPEAT")

local function SetupDebugInstrumentation()
    local mp = ns._memprobes or {}; ns._memprobes = mp
    mp[#mp + 1] = { name = "CDM_barPool",      tbl = poolsByKey }
    mp[#mp + 1] = { name = "CDM_barRecycle",   tbl = recyclePool }
end
if ns.DebugRegister then
    ns.DebugRegister(SetupDebugInstrumentation)
else
    SetupDebugInstrumentation()
end

local _pendingResize = nil

local function _flushPendingResizes()
    local q = _pendingResize
    _pendingResize = nil
    if not q then return end
    for container, dims in pairs(q) do
        if container.SetSize then
            container:SetSize(dims.w, dims.h)
        end
        if _G.QUI_SetCDMViewerBounds then
            _G.QUI_SetCDMViewerBounds(container, dims.w, dims.h)
        end
    end
end

local function ResizeContainer(container, w, h)
    if not container then return end
    if container._lastBarLayoutW == w and container._lastBarLayoutH == h then
        return
    end
    container._lastBarLayoutW = w
    container._lastBarLayoutH = h

    if (not InCombatLockdown()) or ns._inInitSafeWindow then
        container:SetSize(w, h)
        if _G.QUI_SetCDMViewerBounds then
            _G.QUI_SetCDMViewerBounds(container, w, h)
        end
        return
    end

    if not _pendingResize then
        _pendingResize = {}
        C_Timer.After(0, _flushPendingResizes)
    end
    local entry = _pendingResize[container]
    if entry then
        entry.w = w
        entry.h = h
    else
        _pendingResize[container] = { w = w, h = h }
    end
end

-- C_CurveUtil.EvaluateColorValueFromBoolean is a C-side helper that

local function CreateBar(parent, nativeButton)
    local template = "DisableUntrustedLayoutScriptsTemplate"
    local bar = nativeButton or CreateFrame("Frame", nil, parent, template)
    bar:SetSize(200, 25)

    local statusBar = CreateFrame("StatusBar", nil, bar, template)
    ClearStatusBar(statusBar)
    bar.StatusBar = statusBar

    local permanentFill = statusBar:CreateTexture(nil, "OVERLAY", nil, 1)
    permanentFill:SetAllPoints(statusBar)
    permanentFill:SetAlpha(0)
    bar.PermanentFill = permanentFill

    local bg = bar:CreateTexture(nil, "BACKGROUND", nil, -8)
    bg:SetColorTexture(0, 0, 0, 1)
    bar.Background = bg

    local iconContainer = CreateFrame("Frame", nil, bar, template)
    iconContainer:SetSize(25, 25)
    bar.IconContainer = iconContainer

    local iconTex = iconContainer:CreateTexture(nil, "ARTWORK")
    iconTex:SetAllPoints(iconContainer)
    iconTex:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    bar.IconTexture = iconTex

    local borderFrame = CreateFrame("Frame", nil, bar, template)
    borderFrame:SetFrameLevel((bar.GetFrameLevel and bar:GetFrameLevel() or 1) + 5)
    borderFrame._top = borderFrame:CreateTexture(nil, "OVERLAY", nil, 7)
    borderFrame._top:SetColorTexture(0, 0, 0, 1)
    borderFrame._bottom = borderFrame:CreateTexture(nil, "OVERLAY", nil, 7)
    borderFrame._bottom:SetColorTexture(0, 0, 0, 1)
    borderFrame._left = borderFrame:CreateTexture(nil, "OVERLAY", nil, 7)
    borderFrame._left:SetColorTexture(0, 0, 0, 1)
    borderFrame._right = borderFrame:CreateTexture(nil, "OVERLAY", nil, 7)
    borderFrame._right:SetColorTexture(0, 0, 0, 1)
    bar.BorderContainer = borderFrame

    local textOverlay = CreateFrame("Frame", nil, statusBar, template)
    textOverlay:SetAllPoints(statusBar)
    textOverlay:SetFrameLevel((statusBar.GetFrameLevel and statusBar:GetFrameLevel() or 1) + 2)
    bar.TextOverlay = textOverlay

    local nameText = textOverlay:CreateFontString(nil, "OVERLAY", nil, 7)
    CJKFont(nameText, GetGeneralFont(), 14, GetGeneralFontOutline())
    nameText:SetPoint("LEFT", statusBar, "LEFT", 4, 0)
    nameText:SetJustifyH("LEFT")
    nameText:SetTextColor(1, 1, 1, 1)
    nameText:SetShadowColor(0, 0, 0, 1)
    nameText:SetShadowOffset(1, -1)
    bar.NameText = nameText

    local durationText = textOverlay:CreateFontString(nil, "OVERLAY", nil, 7)
    CJKFont(durationText, GetGeneralFont(), 14, GetGeneralFontOutline())
    durationText:SetPoint("RIGHT", statusBar, "RIGHT", -4, 0)
    durationText:SetJustifyH("RIGHT")
    durationText:SetTextColor(1, 1, 1, 1)
    durationText:SetShadowColor(0, 0, 0, 1)
    durationText:SetShadowOffset(1, -1)
    bar.DurationText = durationText

    bar._spellEntry = nil
    bar._spellID = nil
    bar._active = false
    bar._cSideFill = nil
    bar._preferDurObjFill = nil

    if not nativeButton then bar:Hide() end
    return bar
end

local function GetBarSpellData(bar)
    local entry = bar and bar._spellEntry
    if not entry then return nil end
    local baseSpellID = entry.spellID or entry.id
    local overrideSpellID = entry.overrideSpellID
    local resolvedSpellID = overrideSpellID or baseSpellID
    if not resolvedSpellID and not entry.name then return nil end
    return {
        id = entry.id,
        spellID = resolvedSpellID,
        baseSpellID = baseSpellID or resolvedSpellID,
        overrideSpellID = overrideSpellID,
        linkedSpellID = entry.linkedSpellID,
        linkedSpellIDs = entry.linkedSpellIDs,
        name = entry.name,
        cooldownID = entry.cooldownID,
    }
end

local function GetBarSpellOverride(bar)
    local entry = bar and bar._spellEntry
    if not entry then return nil end
    local CDMSpellData = ns.CDMSpellData
    if not CDMSpellData or not entry.viewerType then return nil end
    local spellID = entry.spellID or entry.id
    if not spellID then return nil end
    return CDMSpellData:GetSpellOverride(entry.viewerType, spellID)
end

local function GetBarSpellHideDurationOverride(bar)
    local ov = GetBarSpellOverride(bar)
    return ov and ov.hideDurationText == true or nil
end

local function IsBarHidden(bar)
    local ov = GetBarSpellOverride(bar)
    return ov and ov.hidden == true or false
end

---@type fun(...)
local DebugBarLabel = function() end

local function ReadBoolean(value)
    if issecretvalue and issecretvalue(value) then return nil end -- @secret-policy: reject-secret-value
    if type(value) == "boolean" then return value end
    return nil
end

local function WrapStackSuffix(stackValue)
    if C_StringUtil and C_StringUtil.WrapString then
        return C_StringUtil.WrapString(stackValue, " (", ")")
    end
    return stackValue
end

local function IsMissingOrKnownEmptyText(value)
    if issecretvalue and issecretvalue(value) then return false end -- @secret-policy: route-to-text-sink
    if value == nil then return true end
    return type(value) == "string" and value == ""
end

local function ValueIsPresent(value)
    if issecretvalue and issecretvalue(value) then return true end -- @secret-policy: opaque-value-present
    return value ~= nil
end

local function ApplyNameTextWithCount(fontString, name, count)
    if not fontString or not fontString.SetFormattedText or name == nil then
        return false, "missing-name"
    end

    if not count or ReadBoolean(count.shown) ~= true then
        fontString.SetFormattedText(fontString, "%s", name)
        return true, "name-only", nil, false
    end

    local countText = count.sinkText
    if not ValueIsPresent(countText) then
        countText = count.value
    end

    if IsMissingOrKnownEmptyText(countText) then
        fontString.SetFormattedText(fontString, "%s", name)
        return true, "name-only", nil, false
    end

    local wrappedStack = WrapStackSuffix(countText)
    if IsMissingOrKnownEmptyText(wrappedStack) then
        fontString.SetFormattedText(fontString, "%s", name)
        return true, "name-only", wrappedStack, false
    end

    fontString.SetFormattedText(fontString, "%s%s", name, wrappedStack)
    return true, "wrapped-count", wrappedStack, false
end

CDMBars.ApplyNameTextWithCount = ApplyNameTextWithCount

local function NormalizeTrackedBarRuntimeEntries(runtimeEntries)
    if type(runtimeEntries) ~= "table" or #runtimeEntries == 0 then
        return nil
    end

    local spellList = {}
    for i, entry in ipairs(runtimeEntries) do
        if type(entry) == "table" then
            local runtimeSpellID = entry.linkedSpellID or entry.overrideSpellID or entry.spellID or entry.baseSpellID
            local baseSpellID = entry.baseSpellID or entry.spellID or runtimeSpellID
            local id = runtimeSpellID or entry.cooldownID
            if id then
                local instanceID = entry.cooldownID or runtimeSpellID or entry.layoutIndex or i
                spellList[#spellList + 1] = {
                    id = id,
                    spellID = baseSpellID,
                    baseSpellID = baseSpellID,
                    overrideSpellID = entry.overrideSpellID,
                    linkedSpellID = entry.linkedSpellID,
                    linkedSpellIDs = entry.linkedSpellIDs,
                    name = entry.name or "",
                    type = "spell",
                    kind = "aura",
                    isAura = true,
                    viewerType = "trackedBar",
                    source = "blizzardCDM",
                    cooldownID = entry.cooldownID,
                    layoutIndex = entry.layoutIndex or i,
                    iconTexture = entry.iconTexture,
                    _instanceKey = "trackedBar:" .. tostring(instanceID),
                    _trackedBarRuntime = true,
                    _trackedBarActive = entry.isActive == true,
                    _blzFrame = entry.frame,
                }
            end
        end
    end

    if #spellList == 0 then
        return nil
    end
    return spellList
end

CDMBars._NormalizeTrackedBarRuntimeEntries = NormalizeTrackedBarRuntimeEntries

local function CopyTrackedEntry(entry)
    local out = {}
    if type(entry) ~= "table" then return out end
    for k, v in pairs(entry) do
        out[k] = v
    end
    return out
end

local function AddTrackedSpellIdentity(out, value)
    if IsSecretValue(value) or value == nil then return end
    out[tostring(value)] = true
end

local function BuildTrackedSpellIdentitySet(entry, includeLinkedSpellIDs)
    local out = {}
    if type(entry) ~= "table" then return out end
    AddTrackedSpellIdentity(out, entry.id)
    AddTrackedSpellIdentity(out, entry.spellID)
    AddTrackedSpellIdentity(out, entry.baseSpellID)
    AddTrackedSpellIdentity(out, entry.overrideSpellID)
    AddTrackedSpellIdentity(out, entry.itemID)
    if includeLinkedSpellIDs and type(entry.linkedSpellIDs) == "table" then
        for _, linkedSpellID in ipairs(entry.linkedSpellIDs) do
            AddTrackedSpellIdentity(out, linkedSpellID)
        end
    end
    return out
end

local function TrackedEntriesMatch(configured, runtime)
    if type(configured) ~= "table" or type(runtime) ~= "table" then
        return false
    end

    local configuredIDs = BuildTrackedSpellIdentitySet(configured)
    if runtime.linkedSpellID ~= nil and not configuredIDs[tostring(runtime.linkedSpellID)] then
        local cfgPrimary = configured.overrideSpellID or configured.spellID or configured.id
        if cfgPrimary ~= nil and tostring(cfgPrimary) ~= tostring(runtime.spellID) then
            return false
        end
    end
    local runtimeIDs = BuildTrackedSpellIdentitySet(runtime, runtime.linkedSpellID == nil)
    for id in pairs(configuredIDs) do
        if runtimeIDs[id] then
            return true
        end
    end

    if configured.cooldownID ~= nil and runtime.cooldownID ~= nil then
        return tostring(configured.cooldownID) == tostring(runtime.cooldownID)
    end
    return false
end

local function FindTrackedRuntimeMatch(configured, runtimeSpellList, usedRuntime)
    if type(runtimeSpellList) ~= "table" then return nil end
    for i = 1, #runtimeSpellList do
        local runtime = runtimeSpellList[i]
        if not usedRuntime[i] and TrackedEntriesMatch(configured, runtime) then
            usedRuntime[i] = true
            return runtime
        end
    end
    return nil
end

local function FindTrackedRuntimeExactVariant(configured, runtimeSpellList, usedRuntime)
    if type(runtimeSpellList) ~= "table" or type(configured) ~= "table" then return nil end
    local configuredIDs = BuildTrackedSpellIdentitySet(configured)
    for i = 1, #runtimeSpellList do
        local runtime = runtimeSpellList[i]
        if not usedRuntime[i] and type(runtime) == "table"
            and runtime.linkedSpellID ~= nil
            and configuredIDs[tostring(runtime.linkedSpellID)] then
            usedRuntime[i] = true
            return runtime
        end
    end
    return nil
end

local function MergeTrackedRuntimeFields(configured, runtime)
    local out = CopyTrackedEntry(configured)
    if type(runtime) ~= "table" then
        return out
    end

    if out.spellID == nil then out.spellID = runtime.spellID end
    if out.baseSpellID == nil then out.baseSpellID = runtime.baseSpellID end
    if out.overrideSpellID == nil then out.overrideSpellID = runtime.overrideSpellID end
    out.linkedSpellID = runtime.linkedSpellID
    out.linkedSpellIDs = runtime.linkedSpellIDs or out.linkedSpellIDs
    if (out.name == nil or out.name == "") and runtime.name then out.name = runtime.name end
    if out.iconTexture == nil then out.iconTexture = runtime.iconTexture end
    out.cooldownID = runtime.cooldownID
    out.layoutIndex = runtime.layoutIndex
    out._instanceKey = runtime._instanceKey
    out._trackedBarRuntime = runtime._trackedBarRuntime == true
    out._trackedBarActive = runtime._trackedBarActive == true
    out._blzFrame = runtime._blzFrame
    return out
end

local function BuildTrackedBarSpellList(runtimeEntries, configuredSpellList, configuredOwnedInitialized)
    local runtimeSpellList = NormalizeTrackedBarRuntimeEntries(runtimeEntries)
    if not configuredOwnedInitialized then
        return runtimeSpellList
    end

    local out = {}
    local usedRuntime = {}
    if type(configuredSpellList) ~= "table" then
        return out
    end

    local exactMatches = {}
    for i = 1, #configuredSpellList do
        local configured = configuredSpellList[i]
        if type(configured) == "table" then
            exactMatches[i] = FindTrackedRuntimeExactVariant(configured, runtimeSpellList, usedRuntime)
        end
    end

    for i = 1, #configuredSpellList do
        local configured = configuredSpellList[i]
        if type(configured) == "table" then
            local runtime = exactMatches[i]
                or FindTrackedRuntimeMatch(configured, runtimeSpellList, usedRuntime)
            out[#out + 1] = MergeTrackedRuntimeFields(configured, runtime)
        end
    end
    return out
end

CDMBars._BuildTrackedBarSpellList = BuildTrackedBarSpellList

local function ContainerOwnedListInitialized(containerKey)
    local shared = ns.CDMShared
    local getDB = shared and shared.GetContainerDB
    local db = getDB and getDB(containerKey)
    return db and db.ownedSpells ~= nil or false
end

local function ShouldHideAuraDurationText(r)
    if not r or not r.isActive then return false end
    if r.isTotemInstance then return false end
    if r.hideDurationText or r.hasExpirationTime == false then return true end
    return false
end

local function EnsureBarTimerRunning()
    if barTimerGroup and barTimerGroup.IsPlaying and barTimerGroup.Play
       and not barTimerGroup:IsPlaying() then
        barTimerGroup:Play()
    end
end

local CreateDurationTextBinding = C_DurationUtil and C_DurationUtil.CreateDurationTextBinding
local CreateSecondsFormatter = C_StringUtil and C_StringUtil.CreateSecondsFormatter

local barDurationFormatter
local function GetBarDurationFormatter()
    if barDurationFormatter ~= nil then
        return barDurationFormatter or nil
    end
    if not CreateSecondsFormatter then
        barDurationFormatter = false
        return nil
    end
    local ok, fmt = ns.SafeCall("best-effort-style", CreateSecondsFormatter)
    if not ok or not fmt then
        barDurationFormatter = false
        return nil
    end
    ns.SafeCallMethodIfPresent("best-effort-style", fmt, "SetMillisecondsThreshold", 10)
    if fmt.SetDefaultAbbreviation and Enum and Enum.SecondsFormatterAbbreviation then
        ns.SafeCallMethod("best-effort-style", fmt, "SetDefaultAbbreviation", Enum.SecondsFormatterAbbreviation.OneLetter)
    end
    if fmt.SetStripIntervalWhitespace and Enum and Enum.SecondsFormatterIntervalWhitespace then
        ns.SafeCallMethod("best-effort-style", fmt, "SetStripIntervalWhitespace", Enum.SecondsFormatterIntervalWhitespace.Strip)
    end
    barDurationFormatter = fmt
    return fmt
end

local function EnsureBarDurationBinding(bar)
    if not CreateDurationTextBinding then return nil end
    if bar._durTextBinding ~= nil then
        return bar._durTextBinding or nil
    end
    if not bar.DurationText then
        bar._durTextBinding = false
        return nil
    end
    local fmt = GetBarDurationFormatter()
    if not fmt then
        bar._durTextBinding = false
        return nil
    end
    local ok, binding = ns.SafeCall("best-effort-style", CreateDurationTextBinding)
    if not ok or not binding or not binding.SetFontString or not binding.SetFormatter then
        bar._durTextBinding = false
        return nil
    end
    local okBind = ns.SafeCallMethod("best-effort-style", binding, "SetFontString", bar.DurationText)
    if not okBind then
        bar._durTextBinding = false
        return nil
    end
    ns.SafeCallMethod("best-effort-style", binding, "SetFormatter", fmt)
    ns.SafeCallMethodIfPresent("best-effort-style", binding, "SetZeroDurationText", "")
    ns.SafeCallMethodIfPresent("best-effort-style", binding, "SetExpiredText", "")
    bar._durTextBinding = binding
    return binding
end

local function DisableBarDurationBinding(bar, clearText)
    local binding = bar and bar._durTextBinding
    ns.SafeCallMethodIfPresent("best-effort-style", binding, "SetEnabled", false)
    if bar then bar._boundDurObj = nil end
    if clearText and bar and bar.DurationText then
        bar.DurationText.SetText(bar.DurationText, "")
    end
end

local function WriteDurationTextFromDurationObject(bar, durObj)
    if not (bar and durObj and bar.DurationText and not bar._hideDurationText) then
        return false
    end

    local binding = EnsureBarDurationBinding(bar)
    if binding then
        if bar._boundDurObj ~= durObj then
            ns.SafeCallMethod("sink-forward", binding, "SetDuration", durObj)
            ns.SafeCallMethodIfPresent("best-effort-style", binding, "SetEnabled", true)
            bar._boundDurObj = durObj
        end
        return true
    end

    if not durObj.GetRemainingDuration then
        return false
    end
    local remaining = durObj.GetRemainingDuration(durObj)
    bar.DurationText.SetFormattedText(bar.DurationText, "%.1f", remaining)
    return true
end

local function GetTrackedBarOverrideColorFromEntry(settings, entry)
    local overrides = settings and settings.colorOverrides
    if type(overrides) ~= "table" or type(entry) ~= "table" then
        return nil
    end

    local function lookup(id)
        if type(id) ~= "number" or (issecretvalue and issecretvalue(id)) then
            return nil
        end
        local color = overrides[id]
        return type(color) == "table" and color or nil
    end

    local color = lookup(entry.id) or lookup(entry.spellID)
        or lookup(entry.overrideSpellID) or lookup(entry.baseSpellID)
        or lookup(entry.linkedSpellID) or lookup(entry.cooldownID)
    if color then return color end

    local linked = entry.linkedSpellIDs
    if type(linked) == "table" and not (issecretvalue and issecretvalue(linked)) then
        for i = 1, #linked do
            color = lookup(linked[i])
            if color then return color end
        end
    end

    return nil
end

local function GetTrackedBarOverrideColor(settings, spellData)
    return GetTrackedBarOverrideColorFromEntry(settings, spellData)
end

local function GetTrackedBarOverrideColorForEntry(settings, entry)
    return GetTrackedBarOverrideColorFromEntry(settings, entry)
end

local function ColorStateChanged(state, color)
    local r, g, b, a = 0, 0, 0, 0
    if type(color) == "table" then
        r = tonumber(color[1]) or 0
        g = tonumber(color[2]) or 0
        b = tonumber(color[3]) or 0
        a = tonumber(color[4]) or 0
    end
    local changed = state[1] ~= r or state[2] ~= g
        or state[3] ~= b or state[4] ~= a
    state[1], state[2], state[3], state[4] = r, g, b, a
    return changed
end

local function NormalizeInactiveSettings(settings)
    local inactiveMode = settings.inactiveMode or "hide"
    if inactiveMode ~= "always" and inactiveMode ~= "fade" and inactiveMode ~= "hide" then
        inactiveMode = "hide"
    end
    local inactiveAlpha = settings.inactiveAlpha
    if inactiveAlpha == nil then inactiveAlpha = 0.3 end
    if inactiveAlpha < 0 then inactiveAlpha = 0 end
    if inactiveAlpha > 1 then inactiveAlpha = 1 end
    return inactiveMode, inactiveAlpha
end

function CDMBars.ConfigureBar(bar, settings, overrideWidth, activeOverride)
    if not bar then return end

    bar._borderSettings = settings

    local barHeight = settings.barHeight or 25
    local barWidth = overrideWidth or settings.barWidth or 215
    local texture = settings.texture or "Quazii v5"
    local useClassColor = settings.useClassColor
    local barColor = settings.barColor or {0.376, 0.647, 0.980, 1}
    local barOpacity = settings.barOpacity or 1.0
    local borderSizePx = GetBorderSizePx(bar, settings)
    local bgColor = settings.bgColor or {0, 0, 0, 1}
    local bgOpacity = settings.bgOpacity or 0.5
    local textSize = settings.textSize or 14
    local hideIcon = settings.hideIcon
    local hideText = settings.hideText

    local inactiveMode, inactiveAlpha = NormalizeInactiveSettings(settings)
    local desaturateInactive = (settings.desaturateInactive == true)

    local orientation = settings.orientation or "horizontal"
    local isVertical = (orientation == "vertical")
    local fillDirection = settings.fillDirection or "up"
    local iconPosition = settings.iconPosition or "top"
    local showTextOnVertical = settings.showTextOnVertical or false

    local isActive = activeOverride
    if isActive == nil then isActive = bar._active end
    local spellData = GetBarSpellData(bar)
    local overrideColor = GetTrackedBarOverrideColor(settings, spellData)

    local frameWidth, frameHeight
    if isVertical then
        frameWidth = barHeight
        frameHeight = barWidth
    else
        frameWidth = barWidth
        frameHeight = barHeight
    end

    bar:SetSize(frameWidth, frameHeight)

    local statusBar = bar.StatusBar
    if statusBar then
        statusBar:SetSize(frameWidth, frameHeight)
        if statusBar.SetOrientation then
            statusBar:SetOrientation(isVertical and "VERTICAL" or "HORIZONTAL")
        end
        if isVertical and statusBar.SetReverseFill then
            statusBar:SetReverseFill(fillDirection == "down")
        end
    end

    local iconContainer = bar.IconContainer
    if iconContainer then
        if hideIcon then
            iconContainer:Hide()
            iconContainer:SetAlpha(0)
        else
            iconContainer:Show()
            iconContainer:SetAlpha(1)
            local iconSize = isVertical and frameWidth or frameHeight
            iconContainer:SetSize(iconSize, iconSize)

            if bar.IconTexture and bar.IconTexture.SetDesaturated then
                bar.IconTexture:SetDesaturated((not isActive) and desaturateInactive and inactiveMode ~= "always")
            end
        end
    end

    if statusBar then
        statusBar:ClearAllPoints()
        if isVertical then
            if hideIcon or not iconContainer then
                statusBar:SetAllPoints(bar)
            else
                iconContainer:ClearAllPoints()
                if iconPosition == "bottom" then
                    iconContainer:SetPoint("BOTTOM", bar, "BOTTOM", 0, 0)
                    statusBar:SetPoint("TOP", bar, "TOP", 0, 0)
                    statusBar:SetPoint("LEFT", bar, "LEFT", 0, 0)
                    statusBar:SetPoint("RIGHT", bar, "RIGHT", 0, 0)
                    statusBar:SetPoint("BOTTOM", iconContainer, "TOP", 0, 0)
                else
                    iconContainer:SetPoint("TOP", bar, "TOP", 0, 0)
                    statusBar:SetPoint("BOTTOM", bar, "BOTTOM", 0, 0)
                    statusBar:SetPoint("LEFT", bar, "LEFT", 0, 0)
                    statusBar:SetPoint("RIGHT", bar, "RIGHT", 0, 0)
                    statusBar:SetPoint("TOP", iconContainer, "BOTTOM", 0, 0)
                end
            end
        else
            if hideIcon or not iconContainer then
                statusBar:SetPoint("LEFT", bar, "LEFT", 0, 0)
            else
                iconContainer:ClearAllPoints()
                iconContainer:SetPoint("LEFT", bar, "LEFT", 0, 0)
                statusBar:SetPoint("LEFT", iconContainer, "RIGHT", 0, 0)
            end
            statusBar:SetPoint("TOP", bar, "TOP", 0, 0)
            statusBar:SetPoint("BOTTOM", bar, "BOTTOM", 0, 0)
            statusBar:SetPoint("RIGHT", bar, "RIGHT", 0, 0)
        end
    end

    local resolvedTexturePath
    if statusBar and statusBar.SetStatusBarTexture then
        resolvedTexturePath = LSM:Fetch("statusbar", texture) or LSM:Fetch("statusbar", "Quazii v5")
        if resolvedTexturePath then
            Helpers.ApplyBarStyle(statusBar, resolvedTexturePath)
        end
    end
    if bar.PermanentFill and resolvedTexturePath then
        Helpers.ApplyTextureStyle(bar, bar.PermanentFill, resolvedTexturePath)
    end

    local resolvedR, resolvedG, resolvedB, resolvedA
    if statusBar and statusBar.SetStatusBarColor then
        local c = barColor
        if overrideColor then
            resolvedR, resolvedG, resolvedB, resolvedA =
                overrideColor[1] or 0.2, overrideColor[2] or 0.8, overrideColor[3] or 0.6, barOpacity
        elseif useClassColor then
            local _, class = UnitClass("player")
            -- @secret-policy: collapse-only — UnitClass can return SECRET on 12.1 PTR7
            if issecretvalue and issecretvalue(class) then class = nil end
            local color = class and RAID_CLASS_COLORS[class]
            if color then
                resolvedR, resolvedG, resolvedB, resolvedA = color.r, color.g, color.b, barOpacity
            else
                resolvedR, resolvedG, resolvedB, resolvedA =
                    c[1] or 0.2, c[2] or 0.8, c[3] or 0.6, barOpacity
            end
        else
            resolvedR, resolvedG, resolvedB, resolvedA =
                c[1] or 0.2, c[2] or 0.8, c[3] or 0.6, barOpacity
        end
        statusBar:SetStatusBarColor(resolvedR, resolvedG, resolvedB, resolvedA)
    end
    if bar.PermanentFill and resolvedR then
        bar.PermanentFill:SetVertexColor(resolvedR, resolvedG, resolvedB, resolvedA or 1)
    end

    local bg = bar.Background
    if bg then
        local bgR, bgG, bgB = bgColor[1] or 0, bgColor[2] or 0, bgColor[3] or 0
        bg:SetColorTexture(bgR, bgG, bgB, 1)
        if statusBar then
            bg:ClearAllPoints()
            bg:SetAllPoints(statusBar)
        end
        bg:SetAlpha(bgOpacity)
        bg:Show()
    end

    local borderFrame = bar.BorderContainer
    if borderFrame then
        if borderSizePx > 0 then
            borderFrame:ClearAllPoints()
            borderFrame:SetPoint("TOPLEFT", bar, "TOPLEFT", -borderSizePx, borderSizePx)
            borderFrame:SetPoint("BOTTOMRIGHT", bar, "BOTTOMRIGHT", borderSizePx, -borderSizePx)

            borderFrame._top:ClearAllPoints()
            borderFrame._top:SetPoint("TOPLEFT", borderFrame, "TOPLEFT", 0, 0)
            borderFrame._top:SetPoint("TOPRIGHT", borderFrame, "TOPRIGHT", 0, 0)
            borderFrame._top:SetHeight(borderSizePx)

            borderFrame._bottom:ClearAllPoints()
            borderFrame._bottom:SetPoint("BOTTOMLEFT", borderFrame, "BOTTOMLEFT", 0, 0)
            borderFrame._bottom:SetPoint("BOTTOMRIGHT", borderFrame, "BOTTOMRIGHT", 0, 0)
            borderFrame._bottom:SetHeight(borderSizePx)

            borderFrame._left:ClearAllPoints()
            borderFrame._left:SetPoint("TOPLEFT", borderFrame, "TOPLEFT", 0, 0)
            borderFrame._left:SetPoint("BOTTOMLEFT", borderFrame, "BOTTOMLEFT", 0, 0)
            borderFrame._left:SetWidth(borderSizePx)

            borderFrame._right:ClearAllPoints()
            borderFrame._right:SetPoint("TOPRIGHT", borderFrame, "TOPRIGHT", 0, 0)
            borderFrame._right:SetPoint("BOTTOMRIGHT", borderFrame, "BOTTOMRIGHT", 0, 0)
            borderFrame._right:SetWidth(borderSizePx)

            local sbR, sbG, sbB, sbA = Helpers.GetSkinBorderColor(settings, "")
            borderFrame._top:SetColorTexture(sbR, sbG, sbB, sbA)
            borderFrame._bottom:SetColorTexture(sbR, sbG, sbB, sbA)
            borderFrame._left:SetColorTexture(sbR, sbG, sbB, sbA)
            borderFrame._right:SetColorTexture(sbR, sbG, sbB, sbA)

            borderFrame:Show()
        else
            borderFrame:Hide()
        end
    end

    local generalFont = GetGeneralFont()
    local generalOutline = GetGeneralFontOutline()
    local showText = not hideText and (not isVertical or showTextOnVertical)

    if bar.NameText then
        CJKFont(bar.NameText, generalFont, textSize, generalOutline)
        bar.NameText:SetAlpha(showText and 1 or 0)
    end
    if bar.DurationText then
        CJKFont(bar.DurationText, generalFont, textSize, generalOutline)
        local durationBaseAlpha = showText and 1 or 0
        bar.DurationText:SetAlpha(durationBaseAlpha)
        bar._durationTextBaseAlpha = durationBaseAlpha
    end

    local targetAlpha = 1
    if not isActive then
        if inactiveMode == "fade" then
            targetAlpha = inactiveAlpha
        elseif inactiveMode == "hide" then
            targetAlpha = 0
        end
    end
    bar:SetAlpha(targetAlpha)
end

function CDMBars.CreateForPreview(parent)
    return CreateBar(parent)
end

local function IsNativeAuraEntry(entry)
    if not entry or entry._isTotemInstance or entry._blzFrame then return false end
    if entry.kind == "aura" or entry.isAura == true then return true end
    if entry.displayMode ~= "auraOnly" or (entry.type ~= "item" and entry.type ~= "trinket"
        and entry.type ~= "slot" and entry.type ~= "consumable") then return false end
    local shared = ns.CDMShared
    local db = shared and shared.GetContainerDB and shared.GetContainerDB(entry.viewerType)
    return shared and shared.IsCustomBarContainer and shared.IsCustomBarContainer(db) or false
end

local function NativeAuraConfig(entry)
    local runs = ns.CDMCustomAuraRuns
    if runs and runs.ResolveAuraConfig then
        return runs.ResolveAuraConfig(entry)
    end
    return nil
end

local function StyleNativeBar(button, entry, settings)
    if not button.StatusBar then
        CreateBar(button:GetParent(), button)
        local count = button.TextOverlay:CreateFontString(nil, "OVERLAY", nil, 7)
        count:SetPoint("LEFT", button.NameText, "RIGHT", 3, 0)
        button.CountText = count
    end
    button:EnableMouse(false)
    button._spellEntry = entry
    button._spellID = entry.overrideSpellID or entry.spellID or entry.id
    CDMBars.ConfigureBar(button, settings, settings.barWidth, true)
    CJKFont(button.CountText, GetGeneralFont(), settings.textSize or 14, GetGeneralFontOutline())
    button.CountText:SetAlpha(button._durationTextBaseAlpha or 0)
    button:SetIcon(button.IconTexture)
    button:SetSpellName(button.NameText)
    button:SetApplicationCount(button.CountText, {})
    button:SetDurationBar(button.StatusBar, {
        direction = STATUS_BAR_TIMER_REMAINING,
        interpolation = STATUS_BAR_INTERPOLATION_IMMEDIATE,
    })
    if GetBarSpellHideDurationOverride(button) then
        button:ClearDurationText()
        button.DurationText:SetText("")
    else
        local formatter = GetBarDurationFormatter()
        button:SetDurationText(button.DurationText, formatter and { textFormatter = formatter } or {})
    end
end

local function NativeAuraConfigurationBlocked()
    return InCombatLockdown() or (C_Secrets and C_Secrets.ShouldAurasBeSecret
        and C_Secrets.ShouldAurasBeSecret())
end

local hasScalarRestrictions = Enum and (Enum.SecretCapability or Enum.SecretTag)

local function ResolveNativeBarConfig(bar)
    local entry = bar._spellEntry
    if not bar._blzCooldownID then
        if IsNativeAuraEntry(entry) then return NativeAuraConfig(entry) end
        return
    end
    if not hasScalarRestrictions or bar._isTotemInstance then return end
    local child = bar._blzChild
    if not Helpers.CanAccessFrame(child) or type(child.totemData) ~= "nil" then return end
    local info = child.cooldownInfo
    local catalog = ns.CDMCatalog
    if not info and catalog and catalog.GetCooldownInfo then
        info = catalog.GetCooldownInfo(bar._blzCooldownID)
    end
    if not info then return end
    local selfAura = ReadBoolean(info.selfAura)
    if selfAura == nil or not ReadBoolean(info.hasAura) then return end
    local aura = CopyTrackedEntry(entry)
    aura.kind = "aura"
    aura._selfAura = selfAura
    local config = NativeAuraConfig(aura)
    local tooltipID = info.overrideTooltipSpellID
    if config and type(tooltipID) == "number" and not Helpers.IsSecretValue(tooltipID) and tooltipID > 0 then
        config.includeSpellIDs[tooltipID] = true
    end
    return config
end

local function ConfigureNativeRuns(state, settings)
    if NativeAuraConfigurationBlocked() then return end
    local vertical = settings.orientation == "vertical"
    local grow = settings.growUp ~= false
    local spacing = settings.spacing or 2
    local width = vertical and (settings.barHeight or 25) or (settings.barWidth or 215)
    local height = vertical and (settings.barWidth or 215) or (settings.barHeight or 25)
    local count = 0
    for _, bar in ipairs(state.bars) do
        bar._nativeAuraRun = nil
        if not IsBarHidden(bar) then
            local config = ResolveNativeBarConfig(bar)
            if config then
                count = count + 1
                local run = state.runs[count]
                if not run then
                    run = { container = CreateFrame("AuraContainer", nil, state.container, "CustomAuraContainerTemplate"), frames = { bar1 = {} } }
                    state.runs[count] = run
                end
                run.entry = bar._spellEntry
                run.container:SetUnit(config.unit)
                local filters = { includeSpellIDs = config.includeSpellIDs }
                if not next(config.includeSpellIDs or {}) then filters = { maxDuration = 0 } end
                if not run.allocated then
                    run.allocated = true
                    run.container:AddAuraGroup("bar1", config.filter, {
                        maxFrameCount = 1,
                        candidateFilters = filters,
                        initializeFrame = function(button)
                            run.frames.bar1[#run.frames.bar1 + 1] = button
                            StyleNativeBar(button, run.entry, state.settings)
                        end,
                    })
                else
                    run.container:SetAuraGroupFilterString("bar1", config.filter)
                    SetGroupCandidateFilters(run.container, "bar1", filters)
                    for _, button in ipairs(run.frames.bar1) do StyleNativeBar(button, run.entry, settings) end
                end
                run.container:SetFlowLayoutAxis(vertical
                    and AnchorUtil.FlowLayoutAxis.Horizontal or AnchorUtil.FlowLayoutAxis.Vertical)
                run.container:SetFlowLayoutAnchorPoint(vertical
                    and (grow and "LEFT" or "RIGHT") or (grow and "BOTTOM" or "TOP"))
                run.container:SetFlowLayoutGrowthDirection(
                    grow and AnchorUtil.FlowDirection.Right or AnchorUtil.FlowDirection.Left,
                    grow and AnchorUtil.FlowDirection.Up or AnchorUtil.FlowDirection.Down)
                run.container:SetFlowLayoutMaximumLineSize(math.huge)
                run.container:SetAuraGroupLayout("bar1", {
                    elementWidth = width + (vertical and spacing + 1 or 0),
                    elementHeight = height + (vertical and 0 or spacing + 1),
                    elementSpacing = -1,
                })
                run.container:SetEnabled(true)
                run.container:Show()
                bar._nativeAuraRun = run
            end
        end
    end
    for i = count + 1, #state.runs do
        state.runs[i].container:SetEnabled(false)
        state.runs[i].container:Hide()
    end
end

local function ConfigureItemAuraOverlays(state, settings)
    if NativeAuraConfigurationBlocked() then return end
    state.overlays = state.overlays or {}
    local count = 0
    for _, bar in ipairs(state.bars) do
        bar._nativeAuraOverlay = nil
        local entry = bar._spellEntry
        local item = entry and (entry.type == "item" or entry.type == "trinket"
            or entry.type == "slot" or entry.type == "consumable")
        local config = item and not IsBarHidden(bar) and not IsNativeAuraEntry(entry) and NativeAuraConfig(entry)
        if config then
            count = count + 1
            local overlay = state.overlays[count]
            if not overlay then
                overlay = {
                    container = CreateFrame("AuraContainer", nil, state.container, "CustomAuraContainerTemplate"),
                    entry = entry,
                    frames = {},
                }
                state.overlays[count] = overlay
                overlay.container:SetUnit(config.unit)
                overlay.container:AddAuraGroup("aura", config.filter, {
                    maxFrameCount = 1,
                    candidateFilters = { includeSpellIDs = config.includeSpellIDs },
                    initializeFrame = function(button)
                        overlay.frames[#overlay.frames + 1] = button
                        StyleNativeBar(button, overlay.entry, state.settings)
                    end,
                })
            else
                overlay.entry = entry
                overlay.container:SetUnit(config.unit)
                overlay.container:SetAuraGroupFilterString("aura", config.filter)
                SetGroupCandidateFilters(overlay.container, "aura", { includeSpellIDs = config.includeSpellIDs })
                for _, button in ipairs(overlay.frames) do StyleNativeBar(button, entry, settings) end
            end
            local vertical = settings.orientation == "vertical"
            local grow = settings.growUp ~= false
            local spacing = settings.spacing or 2
            overlay.container:SetFlowLayoutAxis(vertical
                and AnchorUtil.FlowLayoutAxis.Horizontal or AnchorUtil.FlowLayoutAxis.Vertical)
            overlay.container:SetFlowLayoutAnchorPoint(vertical
                and (grow and "LEFT" or "RIGHT") or (grow and "BOTTOM" or "TOP"))
            overlay.container:SetFlowLayoutGrowthDirection(
                grow and AnchorUtil.FlowDirection.Right or AnchorUtil.FlowDirection.Left,
                grow and AnchorUtil.FlowDirection.Up or AnchorUtil.FlowDirection.Down)
            overlay.container:SetFlowLayoutMaximumLineSize(math.huge)
            overlay.container:SetAuraGroupLayout("aura", {
                elementWidth = vertical and ((settings.barHeight or 25) + spacing + 1) or (settings.barWidth or 215),
                elementHeight = vertical and (settings.barWidth or 215) or ((settings.barHeight or 25) + spacing + 1),
                elementSpacing = -1,
                groupSpacing = -1,
            })
            overlay.container:SetEnabled(true)
            overlay.container:Show()
            bar._nativeAuraOverlay = overlay
        end
    end
    for i = count + 1, #state.overlays do
        state.overlays[i].container:SetEnabled(false)
        state.overlays[i].container:Hide()
    end
end

local function LayoutNativeRuns(state, settings, editMode)
    local previous, previousRun
    local vertical = settings.orientation == "vertical"
    local grow = settings.growUp ~= false
    local anchor = vertical and (grow and "LEFT" or "RIGHT") or (grow and "BOTTOM" or "TOP")
    local opposite = vertical and (grow and "RIGHT" or "LEFT") or (grow and "TOP" or "BOTTOM")
    for _, bar in ipairs(state.bars) do
        local run = bar._nativeAuraRun
        local frame
        if run and not editMode then
            frame = run.reserved and bar or run.container
            if run.reserved then
                run.container:ClearAllPoints()
                run.container:SetPoint(anchor, bar, anchor, 0, 0)
            else
                bar:Hide()
            end
        elseif bar._nativeAuraOverlay and not editMode then
            run = bar._nativeAuraOverlay
            if bar._nativeAuraOverlayUseBase then
                frame = bar
                run.container:ClearAllPoints()
                run.container:SetPoint(anchor, bar, anchor, 0, 0)
                run = nil
            else
                frame = run.container
            end
        elseif bar:IsShown() then
            frame = bar
        end
        if run then run.container:SetAlpha(editMode and 0 or 1) end
        if frame and frame ~= previous then
            local gap = previousRun and not previousRun.reserved and -1 or (settings.spacing or 2)
            local offset = grow and gap or -gap
            frame:ClearAllPoints()
            if previous then
                frame:SetPoint(anchor, previous, opposite, vertical and offset or 0, vertical and 0 or offset)
            else
                frame:SetPoint(anchor, state.container, anchor, 0, 0)
            end
            previous = frame
            previousRun = run
        end
    end
end

local function AcquireBar(parent)
    local bar
    if #recyclePool > 0 then
        bar = table.remove(recyclePool)
        bar:SetParent(parent)
    else
        bar = CreateBar(parent)
    end
    bar:Show()
    local state = GetBarState(parent)
    state.bars[#state.bars + 1] = bar
    bar._barState = state
    bar._barIndex = #state.bars
    return bar
end

local blzChildIndexByCid = {}
local blzChildIndexAt = nil
local blzChildIndexPool = nil
local blzChildIndexDenied = false

local function ReleaseBar(bar)
    if ns.CDMRuntimeStore and ns.CDMRuntimeStore.ClearFrame then
        ns.CDMRuntimeStore.ClearFrame(bar)
    end
    bar:Hide()
    bar:ClearAllPoints()
    bar._spellEntry = nil
    bar._spellID = nil
    bar._nativeAuraRun = nil
    bar._nativeAuraOverlay = nil
    bar._nativeAuraOverlayUseBase = nil
    bar._barState = nil
    bar._barIndex = nil
    bar._instanceKey = nil
    bar._active = false
    bar._auraUnit = nil
    SetBarBlzChild(bar, nil)
    bar._blzCooldownID = nil
    bar._blzChildMissAt = nil
    bar._blzChildAccessDenied = nil
    bar._blzResolveRetries = nil
    bar._blzHookRetries = nil
    bar._blzHookRetryAt = nil
    bar._mirrorWasShown = nil
    bar._editModePreviewed = nil
    bar._layoutShown = nil
    bar._layoutIdentityVisible = nil
    ClearPairedBarMirrorCache(bar)
    UnregisterPairedBar(bar)
    if ParkPairedMirrorIfIdle then ParkPairedMirrorIfIdle() end
    bar._cSideFill = nil
    bar._preferDurObjFill = nil
    bar._timerShowRearmPending = nil
    bar._lastPosKey = nil
    bar._lastAnchor = nil
    bar._cfgFingerprint = nil
    bar._cfgActive = nil
    bar._lastFrameLevel = nil
    bar._desiredTexture = nil
    bar._isTotemInstance = nil
    bar._totemSlot = nil
    bar._totemIconCache = nil
    bar._totemNameCache = nil
    bar._hideDurationText = nil
    bar._hasAuraExpirationTime = nil
    DisableBarDurationBinding(bar)
    bar.NameText:SetText("")
    bar.DurationText:SetText("")
    bar.IconTexture:SetTexture(nil)
    ClearStatusBar(bar.StatusBar)
    if bar.PermanentFill then
        bar.PermanentFill:SetAlpha(0)
    end
    bar.DurationText:SetAlpha(bar._durationTextBaseAlpha or 1)

    if #recyclePool < MAX_RECYCLE_POOL_SIZE then
        recyclePool[#recyclePool + 1] = bar
    end
end

function CDMBars:ClearPool(containerKey)
    local state = poolsByKey[containerKey or "trackedBar"]
    if not state then return end
    for i = #state.bars, 1, -1 do
        ReleaseBar(state.bars[i])
        state.bars[i] = nil
    end
    dirtyLayoutPools[state] = nil
    blzChildIndexAt = nil
    if ParkPairedMirrorIfIdle then ParkPairedMirrorIfIdle() end
    if not InCombatLockdown() then
        for _, run in ipairs(state.runs) do
            run.container:SetEnabled(false)
            run.container:Hide()
        end
        for _, overlay in ipairs(state.overlays or {}) do
            overlay.container:SetEnabled(false)
            overlay.container:Hide()
        end
    end
end

function CDMBars:DeleteContainer(containerKey)
    local state = poolsByKey[containerKey]
    if not state then return end
    self:ClearPool(containerKey)
    if state.container then statesByContainer[state.container] = nil end
    poolsByKey[containerKey] = nil
end

function CDMBars:GetActiveBars(containerKey)
    local state = poolsByKey[containerKey or "trackedBar"]
    return state and state.bars or {}
end

function CDMBars:ClearPerBarCaches()
    for bar in EnumerateBars() do
        if bar then
            bar._totemIconCache = nil
            bar._totemNameCache = nil
            ClearPairedBarMirrorCache(bar)
        end
    end
end

function CDMBars:GetCacheStats()
    local count = 0
    for _ in EnumerateBars() do count = count + 1 end
    return { activeBars = count }
end

function CDMBars:BuildBarsFromOwned(container, spellList)
    if not container then return end
    blzChildIndexAt = nil
    local state = GetBarState(container)
    local barPool = state.bars
    if not spellList or #spellList == 0 then
        self:ClearPool(state.key)
        return
    end

    local needsRebuild = (#spellList ~= #barPool)
    if not needsRebuild then
        for i, bar in ipairs(barPool) do
            local entry = spellList[i]
            local entrySpellID = entry.overrideSpellID or entry.spellID or entry.id
            if bar._spellID ~= entrySpellID or bar._instanceKey ~= entry._instanceKey then
                needsRebuild = true
                break
            end
        end
    end

    if not needsRebuild and #barPool > 0 then
        local firstParent = barPool[1]:GetParent()
        if firstParent ~= container then
            needsRebuild = true
        end
    end

    if not needsRebuild then
        for i, bar in ipairs(barPool) do
            local entry = spellList[i]
            if bar._isOwnedBar and bar._spellID then
                if entry then
                    bar._spellEntry = entry
                    bar._instanceKey = entry._instanceKey
                    bar._isTotemInstance = entry._isTotemInstance and true or false
                    bar._totemSlot = entry._totemSlot
                    bar._spellID = entry.overrideSpellID or entry.spellID or entry.id
                    SetBarBlzChild(bar, entry._blzFrame or bar._blzChild)
                    bar._blzCooldownID = entry._blzFrame and entry.cooldownID or bar._blzCooldownID
                    if entry._blzFrame then
                        bar._blzChildMissAt = nil
                        bar._blzResolveRetries = 0
                    end
                    if bar._blzCooldownID then
                        RegisterPairedBar(bar)
                    else
                        UnregisterPairedBar(bar)
                    end
                end
                self:UpdateOwnedBarAura(bar)
            end
        end
        return
    end

    self:ClearPool(state.key)

    for _, entry in ipairs(spellList) do
        local bar = AcquireBar(container)
        bar._spellEntry = entry
        bar._isOwnedBar = true
        bar._instanceKey = entry._instanceKey
        bar._isTotemInstance = entry._isTotemInstance and true or false
        bar._totemSlot = entry._totemSlot

        local spellID = entry.overrideSpellID or entry.spellID or entry.id
        bar._spellID = spellID

        SetBarBlzChild(bar, entry._blzFrame)
        bar._blzCooldownID = entry._blzFrame and entry.cooldownID or nil
        bar._blzChildMissAt = nil
        bar._blzResolveRetries = 0
        if bar._blzCooldownID then
            RegisterPairedBar(bar)
        end

        if bar.IconTexture and spellID and not bar._isTotemInstance then
            local texID = entry.iconTexture
            if not texID and (entry.type == "item" or entry.type == "slot") then
                if entry.type == "slot" then
                    texID = Sources and Sources.QueryInventoryItemTexture
                        and Sources.QueryInventoryItemTexture("player", entry.id)
                else
                    local _, _, _, _, icon
                    if Sources and Sources.QueryItemInfoInstant then
                        _, _, _, _, icon = Sources.QueryItemInfoInstant(spellID)
                    end
                    texID = icon
                end
            elseif not texID and entry.type == "spell" then
                local iconSid
                if entry.isAura then
                    iconSid = entry.overrideSpellID or entry.spellID or entry.id or spellID
                else
                    iconSid = entry.overrideSpellID or entry.id or spellID
                end
                local info
                if Sources and Sources.QuerySpellInfo then
                    info = Sources.QuerySpellInfo(iconSid)
                end
                if IsAccessibleTable(info) then
                    local iconID = info.iconID
                    if not IsSecretValue(iconID) and iconID then
                        texID = iconID
                    end
                end
            end
            if not IsSecretValue(texID) and texID then
                bar.IconTexture.SetTexture(bar.IconTexture, texID)
                bar._desiredTexture = texID
            end
        end

        if bar.NameText and not bar._isTotemInstance then
            local displayName = entry and entry.name
                or (ns.CDMSpellData and ns.CDMSpellData:ResolveDisplayName(entry))
            if displayName then
                bar.NameText:SetText(displayName)
            end
        end

        self:UpdateOwnedBarAura(bar)
    end
end

local BuildBarCooldownStateContext

local function StoreBarRuntimeState(bar, mode, active, extra)
    if not (ns.CDMRuntimeStore and ns.CDMRuntimeStore.SetBarState) then return end
    local state = {
        mode = mode,
        active = active and true or false,
        spellID = bar and bar._spellID,
    }
    if type(extra) == "table" then
        for k, v in pairs(extra) do
            state[k] = v
        end
    end
    ns.CDMRuntimeStore.SetBarState(bar, state)
end

local function ApplyResolvedItemBarDurationObject(bar, itemID, r)
    local durObj = r and r.durObj
    if not durObj or type(durObj) == "number" then
        return false
    end
    if not (bar and bar.StatusBar and bar.StatusBar.SetTimerDuration) then
        return false
    end

    local ok = SetStatusBarTimerDuration(bar.StatusBar, durObj)
    if not ok then
        return false
    end

    bar._active = true
    bar._hideDurationText = nil
    bar._hasAuraExpirationTime = r.hasExpirationTime
    bar._durObj = durObj
    bar._cSideFill = true
    bar._preferDurObjFill = true

    local startTime
    local duration
    if r.numericCooldownActive == true
       and type(r.start) == "number"
       and type(r.duration) == "number" then
        startTime = r.start
        duration = r.duration
        bar._totalDuration = duration
        bar._expirationTime = startTime + duration
    else
        bar._totalDuration = nil
        bar._expirationTime = nil
    end

    WriteDurationTextFromDurationObject(bar, durObj)
    EnsureBarTimerRunning()
    StoreBarRuntimeState(bar, r.mode or "item-cooldown", true, {
        itemID = itemID,
        spellID = r.spellID,
        durObj = durObj,
        start = startTime,
        duration = duration,
        isOnCooldown = r.isOnCooldown == true,
        rechargeActive = r.rechargeActive == true,
        hasCharges = r.hasCharges == true,
        hasChargesRemaining = r.hasChargesRemaining == true,
        hasExpirationTime = r.hasExpirationTime,
    })
    return true
end

local function ClearItemBarInactive(bar, itemID)
    bar._active = false
    bar._hideDurationText = nil
    bar._hasAuraExpirationTime = nil
    bar._durObj = nil
    bar._cSideFill = nil
    bar._preferDurObjFill = nil
    bar._totalDuration = nil
    bar._expirationTime = nil
    ClearStatusBar(bar.StatusBar)
    DisableBarDurationBinding(bar, true)
    StoreBarRuntimeState(bar, "inactive", false, { itemID = itemID })
end

local function UpdateItemBarCooldown(bar, entry)
    local itemID
    if entry.type == "slot" or entry.type == "trinket" then
        itemID = Sources and Sources.QueryInventoryItemID
            and Sources.QueryInventoryItemID("player", entry.id)
    else
        itemID = (Sources and Sources.QueryBestOwnedItemVariant
            and Sources.QueryBestOwnedItemVariant(entry.id)) or entry.id
    end

    if bar.IconTexture and itemID then
        local tex = Sources and Sources.QueryItemIconByID
            and Sources.QueryItemIconByID(itemID)
        if tex then
            bar.IconTexture.SetTexture(bar.IconTexture, tex)
            bar._desiredTexture = tex
        end
    end

    if bar.NameText and itemID then
        local n = Sources and Sources.QueryItemNameByID
            and Sources.QueryItemNameByID(itemID)
        if n then bar.NameText.SetText(bar.NameText, n) end
    end

    local isAuraKind = entry and entry.kind == "aura"
    local containerDB
    if ns.CDMShared and ns.CDMShared.GetContainerDB then
        containerDB = ns.CDMShared.GetContainerDB(entry and entry.viewerType)
    end
    local isCustom = ns.CDMShared and ns.CDMShared.IsCustomBarContainer
        and ns.CDMShared.IsCustomBarContainer(containerDB) or false
    local isAuraOnlyOverride = isCustom
        and entry and entry.displayMode == "auraOnly"
        and (entry.type == "item" or entry.type == "trinket" or entry.type == "slot")

    if isAuraKind or isAuraOnlyOverride then
        ClearItemBarInactive(bar, itemID)
        return
    end

    local resolver = ns.CDMResolvers and ns.CDMResolvers.ResolveCooldownState
    local context = resolver and BuildBarCooldownStateContext(bar, entry, bar._spellID)
    setResolveCallerTag("ownedBar")
    local r = context and resolver(context)
    setResolveCallerTag(nil)
    local startTime = r and r.start
    local duration = r and r.duration

    if r and (r.isActive == true or r.isOnCooldown == true)
       and ApplyResolvedItemBarDurationObject(bar, itemID, r) then
        return
    end

    if r and r.mode == "item-cooldown"
       and r.isOnCooldown == true
       and r.numericCooldownActive == true
       and type(startTime) == "number"
       and type(duration) == "number"
       and not (issecretvalue and issecretvalue(startTime))
       and not (issecretvalue and issecretvalue(duration)) then
        local remaining = (startTime + duration) - GetTime()
        if remaining > 0 then
            bar._active = true
            bar._hideDurationText = GetBarSpellHideDurationOverride(bar)
            bar._hasAuraExpirationTime = nil
            bar._durObj = nil
            bar._cSideFill = nil
            bar._preferDurObjFill = nil
            bar._totalDuration = duration
            bar._expirationTime = startTime + duration
            SetStatusBarValue(bar.StatusBar, remaining / duration)
            StoreBarRuntimeState(bar, "item-cooldown", true, {
                itemID = itemID,
                spellID = r.spellID,
                start = startTime,
                duration = duration,
                remaining = remaining,
                isOnCooldown = r.isOnCooldown == true,
                rechargeActive = r.rechargeActive == true,
                hasCharges = r.hasCharges == true,
                hasChargesRemaining = r.hasChargesRemaining == true,
            })
            return
        end
    end

    ClearItemBarInactive(bar, itemID)
end

local IsSpellCooldownEntry

local _barCooldownStateContextOptions = {
    fallbackContainerKey = "trackedBar",
}

function BuildBarCooldownStateContext(bar, entry, spellID)
    local resolvers = ns.CDMResolvers
    local builder = resolvers and resolvers.BuildCooldownStateContext
    if not builder then return nil end

    local options = _barCooldownStateContextOptions
    options.containerKey = entry and entry.viewerType
    options.totemSlot = bar and bar._totemSlot
    options.useBuffSwipe = not IsSpellCooldownEntry(entry)
    options.skipAuraPhase = nil
    return builder(bar, entry, spellID, options)
end

function IsSpellCooldownEntry(entry)
    if not entry then return false end
    local entryType = entry.type
    if entryType
        and entryType ~= "spell"
        and entryType ~= "cooldown" then
        return false
    end
    return entry.kind == "cooldown" or entryType == "cooldown"
end

local function FindBlzChildByCooldownID(cooldownID)
    local viewer = _G.BuffBarCooldownViewer
    local pool = viewer and viewer.itemFramePool
    if not (pool and pool.EnumerateActive) then return nil end
    local now = GetTime()
    if blzChildIndexAt ~= now or blzChildIndexPool ~= pool then
        blzChildIndexDenied = false
        for k in pairs(blzChildIndexByCid) do blzChildIndexByCid[k] = nil end
        for child in pool:EnumerateActive() do
            if not Helpers.CanAccessFrame(child) then
                blzChildIndexDenied = true
            elseif child.Bar then
                local cid = child.cooldownID
                if not (issecretvalue and issecretvalue(cid)) and cid ~= nil then
                    blzChildIndexByCid[cid] = child
                end
            end
        end
        blzChildIndexAt = now
        blzChildIndexPool = pool
    end
    local found = blzChildIndexByCid[cooldownID]
    if found and not Helpers.CanAccessFrame(found) then return nil, true end
    if found and found.Bar then
        local cid = found.cooldownID
        if not (issecretvalue and issecretvalue(cid)) and cid == cooldownID then
            return found
        end
        blzChildIndexByCid[cooldownID] = nil
    end
    return nil, blzChildIndexDenied
end

local BLZ_CHILD_MISS_RETRY = 0.25
local MAX_BLZ_RESOLVE_RETRIES = 8

local function ResolvePairedBlzChild(bar, bypassMissCache)
    local wantCid = bar._blzCooldownID
    if not wantCid then return nil, false end
    local blz = bar._blzChild
    local cachedDenied = blz and not Helpers.CanAccessFrame(blz)
    if blz and not cachedDenied then
        local cid = blz.cooldownID
        if not (issecretvalue and issecretvalue(cid)) and cid == wantCid then
            bar._blzResolveRetries = 0
            bar._blzChildMissAt = nil
            bar._blzChildAccessDenied = nil
            return blz, false
        end
        SetBarBlzChild(bar, nil)
    end
    if (bar._blzResolveRetries or 0) >= MAX_BLZ_RESOLVE_RETRIES then
        return nil, false
    end
    local now = GetTime()
    local missAt = bar._blzChildMissAt
    if not bypassMissCache and missAt and (now - missAt) < BLZ_CHILD_MISS_RETRY then
        return nil, cachedDenied or bar._blzChildAccessDenied
    end
    local found, scanDenied = FindBlzChildByCooldownID(wantCid)
    bar._blzChildAccessDenied = not found and (cachedDenied or scanDenied) or nil
    SetBarBlzChild(bar, found)
    if found then
        bar._blzChildMissAt = nil
        bar._blzResolveRetries = 0
    else
        bar._blzChildMissAt = now
        if not bar._blzChildAccessDenied then
            bar._blzResolveRetries = (bar._blzResolveRetries or 0) + 1
        end
    end
    return found, bar._blzChildAccessDenied
end

local function GetPairedBlzChild(bar)
    return ResolvePairedBlzChild(bar, false)
end

local function ReadPairedBarActive(blz)
    if blz.IsActive then
        local ok, active = pcall(blz.IsActive, blz)
        if ok then
            if issecretvalue and issecretvalue(active) then return true end -- @secret-policy: keep-visible-when-unknown
            return active and true or false
        end
        return true
    end
    if blz.IsShown then
        local ok, shown = pcall(blz.IsShown, blz)
        if ok then
            if issecretvalue and issecretvalue(shown) then return true end -- @secret-policy: keep-visible-when-unknown
            return shown and true or false
        end
        return false
    end
    return false
end

local barFillInterpolation = Enum and Enum.StatusBarInterpolation
    and Enum.StatusBarInterpolation.ExponentialEaseOut
local PAIRED_MIRROR_INTERVAL = barFillInterpolation and 0.033 or 0.016
local PAIRED_RETRY_INTERVAL = 0.25

local function ResetInactivePairedBarVisuals(bar)
    bar._mirrorWasShown = nil
    ClearPairedBarMirrorCache(bar)
    ClearStatusBar(bar.StatusBar)
    if bar.DurationText then
        bar.DurationText.SetText(bar.DurationText, "")
        bar.DurationText.SetAlpha(bar.DurationText, bar._durationTextBaseAlpha or 1)
    end
end

local function MirrorPairedBarIdentity(bar, blz, forceSecretSync, fieldOnly)
    if bar._nativeAuraRun or not blz then return end
    local nativeBar = blz.Bar
    if nativeBar and not Helpers.CanAccessFrame(nativeBar) then return end
    if bar._lastMirroredBlz ~= blz then
        bar._lastMirroredBlz = blz
        bar._mirrorStaticSynced = nil
        bar._mirrorNameDirty = nil
        bar._mirrorIconDirty = nil
        bar._lastNameText = CACHE_UNSET
        bar._lastIconTex = CACHE_UNSET
    end
    local baseSync = forceSecretSync or (not bar._mirrorStaticSynced) or (not hookedBlzChildren[blz])
    if fieldOnly ~= "icon" and bar.NameText and nativeBar then
        local nameFS = nativeBar.Name
        if nameFS and nameFS.GetText then
            local nameText = nameFS:GetText()
            if IsSecretValue(nameText) then -- @secret-policy: passthrough-invalidate-cache
                if baseSync or bar._mirrorNameDirty then
                    bar.NameText.SetText(bar.NameText, nameText)
                    bar._lastNameText = CACHE_UNSET
                end
            elseif nameText ~= bar._lastNameText then
                bar.NameText.SetText(bar.NameText, nameText)
                bar._lastNameText = nameText
            end
        end
        if not fieldOnly or forceSecretSync then
            bar._mirrorNameDirty = nil
        end
    end
    if fieldOnly ~= "name" and bar.IconTexture then
        local iconRegion = blz.Icon
        local iconTex = iconRegion and (iconRegion.Icon or iconRegion.icon or iconRegion.texture)
        if iconTex and iconTex.GetTexture then
            local tex = iconTex:GetTexture()
            if IsSecretValue(tex) then -- @secret-policy: passthrough-invalidate-cache
                if baseSync or bar._mirrorIconDirty then
                    bar.IconTexture.SetTexture(bar.IconTexture, tex)
                    bar._lastIconTex = CACHE_UNSET
                end
            elseif tex ~= bar._lastIconTex then
                bar.IconTexture.SetTexture(bar.IconTexture, tex)
                bar._lastIconTex = tex
            end
        end
        if not fieldOnly or forceSecretSync then
            bar._mirrorIconDirty = nil
        end
    end
    if not fieldOnly then
        bar._mirrorStaticSynced = true
        bar._mirrorNameDirty = nil
        bar._mirrorIconDirty = nil
    end
end

local function MirrorPairedBarVisuals(bar, blz, forceActive)
    if bar._nativeAuraRun or not (forceActive or bar._active) then return end
    local nativeBar = blz.Bar
    if not Helpers.CanAccessFrame(nativeBar) or not nativeBar.GetValue then return end
    if bar._lastMirroredBlz ~= blz then
        bar._lastMirroredBlz = blz
        bar._mirrorStaticSynced = nil
        bar._lastNameText = CACHE_UNSET
        bar._lastIconTex = CACHE_UNSET
    end
    local sb = bar.StatusBar
    if sb then
        local minVal, maxVal = nativeBar:GetMinMaxValues()
        local rangeOK = true
        if IsSecretValue(minVal) or IsSecretValue(maxVal) then -- @secret-policy: passthrough-invalidate-cache
            bar._lastMin = CACHE_UNSET
            bar._lastMax = CACHE_UNSET
            rangeOK = Helpers.TrySetScalar(sb, sb.SetMinMaxValues, minVal, maxVal)
        elseif minVal ~= bar._lastMin or maxVal ~= bar._lastMax then
            sb.SetMinMaxValues(sb, minVal, maxVal)
            bar._lastMin = minVal
            bar._lastMax = maxVal
        end
        local smooth = bar._mirrorWasShown and barFillInterpolation
        if rangeOK and Helpers.TrySetScalar(sb, sb.SetValue, nativeBar:GetValue(), smooth or STATUS_BAR_INTERPOLATION_IMMEDIATE) then
            bar._mirrorWasShown = true
        else
            bar._mirrorWasShown = nil
            bar._lastMin, bar._lastMax = CACHE_UNSET, CACHE_UNSET
            if bar._active then SetStatusBarFull(sb) else ClearStatusBar(sb) end
        end
    end
    if bar.DurationText then
        if bar._hideDurationText then
            if bar._lastDurText ~= "" then
                bar.DurationText.SetText(bar.DurationText, "")
                bar._lastDurText = ""
            end
        else
            local durationFS = nativeBar.Duration
            if durationFS and durationFS.GetText then
                local durText = durationFS:GetText()
                if IsSecretValue(durText) then -- @secret-policy: passthrough-invalidate-cache
                    bar._lastDurText = CACHE_UNSET
                    bar.DurationText.SetText(bar.DurationText, durText)
                elseif durText ~= bar._lastDurText then
                    bar.DurationText.SetText(bar.DurationText, durText)
                    bar._lastDurText = durText
                end
            end
        end
    end
    MirrorPairedBarIdentity(bar, blz, false)
end

local UpdatePairedBarState
local SyncPairedBarsState
local pairedMirrorFrame = CreateFrame("Frame")
if pairedMirrorFrame.Hide then pairedMirrorFrame:Hide() end
local pairedMirrorAccum = 0
local pairedMirrorHasActive = false

local pairedLayoutCoalesceFrame = CreateFrame("Frame")
if pairedLayoutCoalesceFrame.Hide then pairedLayoutCoalesceFrame:Hide() end

local function FlushDirtyPairedLayouts()
    local any = false
    while true do
        local state = next(dirtyLayoutPools)
        if not state then break end
        if state and state.settings and state.container then
            any = true
            CDMBars:LayoutBars(state.container, state.settings)
        end
        dirtyLayoutPools[state] = nil
    end
    if pairedLayoutCoalesceFrame.Hide then pairedLayoutCoalesceFrame:Hide() end
    return any
end

pairedLayoutCoalesceFrame:SetScript("OnUpdate", FlushDirtyPairedLayouts)

local function MarkPoolDirtyForLayout(state)
    if not state then return end
    dirtyLayoutPools[state] = true
    if pairedLayoutCoalesceFrame.Show then
        pairedLayoutCoalesceFrame:Show()
    end
end

local function MarkBarPoolDirtyForLayout(bar)
    local state = bar and bar._barState
    if state then
        MarkPoolDirtyForLayout(state)
    else
        for _, poolState in pairs(poolsByKey) do
            if poolState.settings then
                MarkPoolDirtyForLayout(poolState)
            end
        end
    end
end

local function ScheduleCoalescedPairedLayouts()
    if next(dirtyLayoutPools) == nil then return end
    if pairedLayoutCoalesceFrame.Show then
        pairedLayoutCoalesceFrame:Show()
    else
        FlushDirtyPairedLayouts()
    end
end

local pairedNonPlayerWakeFrame = CreateFrame("Frame")
local pairedPetWakeFrame = CreateFrame("Frame")
local pairedWakeEventsActive = false

local function OnNonPlayerAuraWake()
    if #pairedBars == 0 then return end
    if pairedMirrorHasActive and pairedMirrorFrame.IsShown and pairedMirrorFrame:IsShown() then
        return
    end
    SyncPairedBarsState(nil)
end

pairedNonPlayerWakeFrame:SetScript("OnEvent", OnNonPlayerAuraWake)
pairedPetWakeFrame:SetScript("OnEvent", OnNonPlayerAuraWake)

SyncPairedWakeEvents = function()
    local want = #pairedBars > 0
    if want == pairedWakeEventsActive then return end
    pairedWakeEventsActive = want
    if want then
        if pairedNonPlayerWakeFrame.RegisterUnitEvent then
            pairedNonPlayerWakeFrame:RegisterUnitEvent("UNIT_AURA", "target", "focus")
        end
        if pairedNonPlayerWakeFrame.RegisterEvent then
            pairedNonPlayerWakeFrame:RegisterEvent("PLAYER_TARGET_CHANGED")
            pairedNonPlayerWakeFrame:RegisterEvent("PLAYER_FOCUS_CHANGED")
        end
        if pairedPetWakeFrame.RegisterUnitEvent then
            pairedPetWakeFrame:RegisterUnitEvent("UNIT_AURA", "pet")
        end
    else
        if pairedNonPlayerWakeFrame.UnregisterAllEvents then
            pairedNonPlayerWakeFrame:UnregisterAllEvents()
        end
        if pairedPetWakeFrame.UnregisterAllEvents then
            pairedPetWakeFrame:UnregisterAllEvents()
        end
    end
end

SyncBarMirrorCounts = function(bar)
    if not bar then return end
    local isPaired = (pairedBarIndex[bar] ~= nil) and bar._isOwnedBar and (bar._blzCooldownID ~= nil)
    local blz = isPaired and bar._blzChild or nil
    local wantActive = (isPaired and bar._active and blz ~= nil) and true or false
    local wantWatch = false
    if isPaired and not wantActive then
        if blz then
            wantWatch = (not hookedBlzChildren[blz]) and ((bar._blzHookRetries or 0) < MAX_BLZ_RESOLVE_RETRIES)
        else
            wantWatch = bar._active or ((bar._blzResolveRetries or 0) < MAX_BLZ_RESOLVE_RETRIES)
        end
    end
    if (bar._pmCountedActive == true) ~= wantActive then
        pairedActiveCount = pairedActiveCount + (wantActive and 1 or -1)
        bar._pmCountedActive = wantActive or nil
    end
    if (bar._pmCountedWatch == true) ~= wantWatch then
        pairedWatchCount = pairedWatchCount + (wantWatch and 1 or -1)
        bar._pmCountedWatch = wantWatch or nil
    end
end

local function RefreshPairedMirrorRunState()
    local anyActive = pairedActiveCount > 0
    local needWatch = pairedWatchCount > 0
    pairedMirrorHasActive = anyActive
    if anyActive or needWatch then
        if pairedMirrorFrame.Show then pairedMirrorFrame:Show() end
    else
        pairedMirrorAccum = 0
        if pairedMirrorFrame.Hide then pairedMirrorFrame:Hide() end
    end
end

ParkPairedMirrorIfIdle = RefreshPairedMirrorRunState

local function HandleLostPairedBarMiss(bar)
    if (bar._blzResolveRetries or 0) >= MAX_BLZ_RESOLVE_RETRIES and bar._active then
        if not bar._editModePreviewed then
            ResetInactivePairedBarVisuals(bar)
        end
        StoreBarRuntimeState(bar, "inactive", false, nil)
        MarkBarPoolDirtyForLayout(bar)
        bar._active = false
        SyncBarMirrorCounts(bar)
        return true
    end
    SyncBarMirrorCounts(bar)
    return false
end

local function OnBlzChildStateSignal(blz)
    if #pairedBars == 0 then return end
    SyncPairedBarsState(blz, false)
end

local function SecureBlzChildSignal(blz)
    _securecall(OnBlzChildStateSignal, blz)
end

local function OnBlzChildRefreshDataSignal(blz)
    if #pairedBars == 0 then return end
    SyncPairedBarsState(blz, true)
end

local function SecureBlzChildRefreshDataSignal(blz)
    _securecall(OnBlzChildRefreshDataSignal, blz)
end

local function MirrorPairedBarPlainIdentityNow(bar, blz, fieldOnly)
    if bar._nativeAuraRun or not blz then return end
    local nativeBar = blz.Bar
    if nativeBar and not Helpers.CanAccessFrame(nativeBar) then return end
    if fieldOnly ~= "icon" and bar.NameText and nativeBar then
        local nameFS = nativeBar.Name
        if nameFS and nameFS.GetText then
            local nameText = nameFS:GetText()
            if IsSecretValue(nameText) then -- @secret-policy: passthrough-invalidate-cache
                if not bar._active and bar._lastNameText ~= CACHE_UNSET then
                    bar.NameText.SetText(bar.NameText, nameText)
                    bar._lastNameText = CACHE_UNSET
                    bar._mirrorNameDirty = nil
                else
                    bar._mirrorNameDirty = true
                end
            else
                if nameText ~= bar._lastNameText then
                    bar.NameText.SetText(bar.NameText, nameText)
                    bar._lastNameText = nameText
                end
                bar._mirrorNameDirty = nil
            end
        end
    end
    if fieldOnly ~= "name" and bar.IconTexture then
        local iconRegion = blz.Icon
        local iconTex = iconRegion and (iconRegion.Icon or iconRegion.icon or iconRegion.texture)
        if iconTex and iconTex.GetTexture then
            local tex = iconTex:GetTexture()
            if IsSecretValue(tex) then -- @secret-policy: passthrough-invalidate-cache
                if not bar._active and bar._lastIconTex ~= CACHE_UNSET then
                    bar.IconTexture.SetTexture(bar.IconTexture, tex)
                    bar._lastIconTex = CACHE_UNSET
                    bar._mirrorIconDirty = nil
                else
                    bar._mirrorIconDirty = true
                end
            else
                if tex ~= bar._lastIconTex then
                    bar.IconTexture.SetTexture(bar.IconTexture, tex)
                    bar._lastIconTex = tex
                end
                bar._mirrorIconDirty = nil
            end
        end
    end
end

local function OnBlzChildIdentitySignal(blz, field)
    if #pairedBars == 0 or not Helpers.CanAccessFrame(blz) then return end
    local bucket = pairedBarsByBlzChild[blz]
    if not bucket or #bucket == 0 then
        SyncPairedBarsState(blz)
        return
    end
    -- Blizzard's SetCooldownID updates cooldownID and calls RefreshData ->
    -- RefreshSpellTexture/RefreshName before SetCooldownID's post-hook runs.
    -- Never forward a recycled child's identity onto a bar paired to another cooldownID.
    local rawCid = blz.cooldownID
    if IsSecretValue(rawCid) or rawCid == nil then
        SyncPairedBarsState(blz, true)
        return -- @secret-policy: reject-secret-value
    end
    for i = #bucket, 1, -1 do
        local bar = bucket[i]
        if bar and bar._blzCooldownID ~= rawCid then
            SyncPairedBarsState(blz, true)
            return
        end
    end
    local blzActive = ReadPairedBarActive(blz)
    for i = #bucket, 1, -1 do
        local bar = bucket[i]
        if bar then
            if blzActive ~= bar._active then
                SyncPairedBarsState(blz)
                return
            elseif bar._active then
                if bar._blzChild ~= blz or bar._lastMirroredBlz ~= blz then
                    bar._mirrorStaticSynced = nil
                    MirrorPairedBarVisuals(bar, blz)
                else
                    -- Keep active-bar fill writes strictly on the mirror cadence;
                    -- apply plain identity changes immediately and coalesce secret
                    -- identity refreshes onto the next cadence tick.
                    MirrorPairedBarPlainIdentityNow(bar, blz, field)
                end
            else
                if bar._layoutIdentityVisible ~= false then
                    if bar._blzChild == blz and bar._lastMirroredBlz == blz and bar._mirrorStaticSynced == true then
                        MirrorPairedBarPlainIdentityNow(bar, blz, field)
                    else
                        MirrorPairedBarIdentity(bar, blz, true, field)
                    end
                else
                    bar._mirrorStaticSynced = nil
                end
            end
        end
    end
end

local function SecureBlzChildNameSignal(blz)
    _securecall(OnBlzChildIdentitySignal, blz, "name")
end

local function SecureBlzChildIconSignal(blz)
    _securecall(OnBlzChildIdentitySignal, blz, "icon")
end

local BLZ_CHILD_STATE_HOOKS = {
    "OnActiveStateChanged",
    "SetCooldownID",
}

local function EnsureBlzChildWakeHooks(blz)
    if not blz or hookedBlzChildren[blz] then return end
    local hooked = false
    if hooksecurefunc then
        for i = 1, #BLZ_CHILD_STATE_HOOKS do
            local method = BLZ_CHILD_STATE_HOOKS[i]
            if blz[method] then
                hooksecurefunc(blz, method, SecureBlzChildSignal)
                hooked = true
            end
        end
        if blz.RefreshData then
            hooksecurefunc(blz, "RefreshData", SecureBlzChildRefreshDataSignal)
            hooked = true
        end
        if blz.RefreshName then
            hooksecurefunc(blz, "RefreshName", SecureBlzChildNameSignal)
            hooked = true
        end
        if blz.RefreshSpellTexture then
            hooksecurefunc(blz, "RefreshSpellTexture", SecureBlzChildIconSignal)
            hooked = true
        end
    end
    if blz.HookScript then
        blz:HookScript("OnShow", SecureBlzChildSignal)
        blz:HookScript("OnHide", SecureBlzChildSignal)
        hooked = true
    end
    if hooked then
        hookedBlzChildren[blz] = true
    end
end

local function SyncSinglePairedBar(bar, triggerBlz, bypassMissCache, deferSecretIdentity)
    if not (bar._isOwnedBar and bar._blzCooldownID) then
        UnregisterPairedBar(bar)
        return false
    end
    local prevBlz = bar._blzChild
    if triggerBlz then
        local tCid = triggerBlz.cooldownID
        if not IsSecretValue(tCid) and tCid == bar._blzCooldownID then
            SetBarBlzChild(bar, triggerBlz)
            bar._blzChildMissAt = nil
            bar._blzResolveRetries = 0
            bar._blzHookRetries = nil
            bar._blzHookRetryAt = nil
        end
    end
    local canBypass = bypassMissCache and ((bar._blzResolveRetries or 0) < MAX_BLZ_RESOLVE_RETRIES)
    local blz = ResolvePairedBlzChild(bar, canBypass)
    if not blz then
        return HandleLostPairedBarMiss(bar)
    end
    EnsureBlzChildWakeHooks(blz)
    if hookedBlzChildren[blz] then
        bar._blzHookRetries = nil
        bar._blzHookRetryAt = nil
    end
    local blzChanged = (blz ~= prevBlz) or (bar._lastMirroredBlz ~= blz)
    if ReadPairedBarActive(blz) ~= bar._active then
        UpdatePairedBarState(bar, blz)
        MarkBarPoolDirtyForLayout(bar)
        return true
    elseif bar._active then
        if blzChanged then
            bar._mirrorStaticSynced = nil
            MirrorPairedBarVisuals(bar, blz)
        elseif triggerBlz == nil or blz == triggerBlz then
            -- Active bar on unchanged blz: keep fill writes strictly on the mirror
            -- cadence; coalesce secret identity on RefreshData while applying state-change
            -- identity signals immediately.
            if deferSecretIdentity then
                MirrorPairedBarPlainIdentityNow(bar, blz, nil)
            else
                bar._mirrorStaticSynced = nil
                MirrorPairedBarIdentity(bar, blz, true)
            end
        end
    elseif blz == triggerBlz or blzChanged or not bar._mirrorStaticSynced then
        if bar._layoutIdentityVisible ~= false then
            if not blzChanged and bar._mirrorStaticSynced == true and deferSecretIdentity then
                MirrorPairedBarPlainIdentityNow(bar, blz, nil)
            else
                bar._mirrorStaticSynced = nil
                MirrorPairedBarIdentity(bar, blz, true)
            end
        else
            bar._mirrorStaticSynced = nil
        end
    end
    SyncBarMirrorCounts(bar)
    return false
end

SyncPairedBarsState = function(triggerBlz, deferSecretIdentity)
    if triggerBlz and not Helpers.CanAccessFrame(triggerBlz) then return end
    local activeChanged = false
    if triggerBlz then
        local tCid = triggerBlz.cooldownID
        local plainCid = (not IsSecretValue(tCid) and tCid ~= nil) and tCid or nil
        if blzChildIndexAt ~= nil and plainCid ~= nil and triggerBlz.Bar then
            blzChildIndexByCid[plainCid] = triggerBlz
        end
        local prevBucket = pairedBarsByBlzChild[triggerBlz]
        if prevBucket and #prevBucket > 0 then
            for i = #prevBucket, 1, -1 do
                local bar = prevBucket[i]
                if bar and bar._blzCooldownID ~= plainCid then
                    if blzChildIndexByCid[bar._blzCooldownID] == triggerBlz then
                        blzChildIndexByCid[bar._blzCooldownID] = nil
                    end
                    if SyncSinglePairedBar(bar, triggerBlz, true, deferSecretIdentity) then
                        activeChanged = true
                    end
                end
            end
        end
        local cidBucket = plainCid and pairedBarsByCid[plainCid] or nil
        if cidBucket and #cidBucket > 0 then
            for i = #cidBucket, 1, -1 do
                local bar = cidBucket[i]
                if bar and SyncSinglePairedBar(bar, triggerBlz, true, deferSecretIdentity) then
                    activeChanged = true
                end
            end
        end
    else
        for i = #pairedBars, 1, -1 do
            local bar = pairedBars[i]
            if SyncSinglePairedBar(bar, nil, true, false) then
                activeChanged = true
            end
        end
    end
    RefreshPairedMirrorRunState()
    if activeChanged then
        ScheduleCoalescedPairedLayouts()
    end
end

if ns.AuraEvents and ns.AuraEvents.Subscribe then
    ns.AuraEvents:Subscribe("player", function()
        if #pairedBars == 0 then return end
        if pairedMirrorHasActive and pairedMirrorFrame.IsShown and pairedMirrorFrame:IsShown() then
            return
        end
        SyncPairedBarsState(nil)
    end)
end

pairedMirrorFrame:SetScript("OnUpdate", function(self, elapsed)
    local interval = pairedMirrorHasActive and PAIRED_MIRROR_INTERVAL or PAIRED_RETRY_INTERVAL
    pairedMirrorAccum = pairedMirrorAccum + elapsed
    if pairedMirrorAccum < interval then return end
    pairedMirrorAccum = 0
    local now = GetTime()
    local activeChanged = false
    for i = #pairedBars, 1, -1 do
        local bar = pairedBars[i]
        if bar._isOwnedBar and bar._blzCooldownID then
            local prevBlz = bar._blzChild
            local blz = ResolvePairedBlzChild(bar, false)
            if blz then
                EnsureBlzChildWakeHooks(blz)
                if hookedBlzChildren[blz] then
                    bar._blzHookRetries = nil
                    bar._blzHookRetryAt = nil
                end
                if ReadPairedBarActive(blz) ~= bar._active then
                    UpdatePairedBarState(bar, blz)
                    MarkBarPoolDirtyForLayout(bar)
                    activeChanged = true
                elseif bar._active then
                    MirrorPairedBarVisuals(bar, blz)
                elseif blz ~= prevBlz or bar._lastMirroredBlz ~= blz or not bar._mirrorStaticSynced then
                    if bar._layoutIdentityVisible ~= false then
                        MirrorPairedBarIdentity(bar, blz, false)
                    else
                        bar._mirrorStaticSynced = nil
                    end
                end
                if not bar._active and not hookedBlzChildren[blz] then
                    local hookAt = bar._blzHookRetryAt
                    if not hookAt or (now - hookAt) >= PAIRED_RETRY_INTERVAL then
                        bar._blzHookRetryAt = now
                        bar._blzHookRetries = (bar._blzHookRetries or 0) + 1
                    end
                end
                SyncBarMirrorCounts(bar)
            else
                if HandleLostPairedBarMiss(bar) then
                    activeChanged = true
                end
            end
        else
            UnregisterPairedBar(bar)
        end
    end
    RefreshPairedMirrorRunState()
    if activeChanged or next(dirtyLayoutPools) ~= nil then
        ScheduleCoalescedPairedLayouts()
        FlushDirtyPairedLayouts()
    end
end)

UpdatePairedBarState = function(bar, blz)
    local prevBlz = bar._blzChild
    SetBarBlzChild(bar, blz)
    bar._blzResolveRetries = 0
    bar._blzChildMissAt = nil
    RegisterPairedBar(bar)
    EnsureBlzChildWakeHooks(blz)
    if hookedBlzChildren[blz] then
        bar._blzHookRetries = nil
        bar._blzHookRetryAt = nil
    end
    local wasActive = bar._active
    local active = ReadPairedBarActive(blz)
    local prevHideDuration = bar._hideDurationText
    bar._hideDurationText = GetBarSpellHideDurationOverride(bar)
    if bar._boundDurObj then DisableBarDurationBinding(bar) end
    bar._durObj = nil
    bar._cSideFill = nil
    bar._preferDurObjFill = nil
    if bar.PermanentFill then
        bar.PermanentFill.SetAlpha(bar.PermanentFill, 0)
    end
    local sameActiveBlz = active and wasActive
        and blz == prevBlz and bar._lastMirroredBlz == blz
        and bar._mirrorStaticSynced == true
        and bar._hideDurationText == prevHideDuration
    local sameInactiveBlz = (not active) and (not wasActive)
        and blz == prevBlz and bar._lastMirroredBlz == blz
        and bar._mirrorStaticSynced == true
        and bar._hideDurationText == prevHideDuration
    if sameActiveBlz then
        -- Already active on the same Blizzard child: keep fill and secret-identity
        -- writes strictly on the 30 Hz mirror cadence; apply plain identity immediately.
        MirrorPairedBarPlainIdentityNow(bar, blz, nil)
    elseif sameInactiveBlz then
        -- Already inactive on the same Blizzard child: keep secret identity synced once
        -- without rewriting every aura update; still apply plain identity changes immediately.
        if bar._layoutIdentityVisible ~= false then
            MirrorPairedBarPlainIdentityNow(bar, blz, nil)
        end
    else
        bar._mirrorStaticSynced = nil
        bar._mirrorNameDirty = nil
        bar._mirrorIconDirty = nil
        if active then
            MirrorPairedBarVisuals(bar, blz, true)
        else
            if wasActive and not bar._editModePreviewed then
                ResetInactivePairedBarVisuals(bar)
            end
            if bar._layoutIdentityVisible ~= false then
                MirrorPairedBarIdentity(bar, blz, true)
            end
        end
    end
    StoreBarRuntimeState(bar, active and "aura" or "inactive", active, nil)
    if active ~= wasActive then
        MarkBarPoolDirtyForLayout(bar)
    end
    bar._active = active
    SyncBarMirrorCounts(bar)
    RefreshPairedMirrorRunState()
end

function CDMBars:UpdateOwnedBarAura(bar)
    if not bar or not bar._spellID then return end
    local spellID = bar._spellID
    local entry = bar._spellEntry
    if not ns.CDMSpellData then return end

    local blz = GetPairedBlzChild(bar)
    if blz then
        UpdatePairedBarState(bar, blz)
        return
    end
    if bar._blzCooldownID then
        RegisterPairedBar(bar)
        HandleLostPairedBarMiss(bar)
        RefreshPairedMirrorRunState()
        return
    end

    if not bar._isTotemInstance and IsNativeAuraEntry(entry) then return end
    if entry and (entry.type == "item" or entry.type == "trinket" or entry.type == "slot") then
        UpdateItemBarCooldown(bar, entry)
        return
    end
    if entry and entry.viewerType == "trackedBar" and entry.kind == "aura"
       and not bar._isTotemInstance then return end

    local resolver = ns.CDMResolvers and ns.CDMResolvers.ResolveCooldownState
    if not resolver then return end
    local context = BuildBarCooldownStateContext(bar, entry, spellID)
    if not context then return end
    setResolveCallerTag("ownedBar")
    local r = resolver(context)
    setResolveCallerTag(nil)
    if not r then return end
    local count = r.count
    StoreBarRuntimeState(bar, r.mode or (r.isActive and "aura" or "inactive"), r.isActive, {
        durObj = r.durObj,
        auraUnit = r.auraUnit,
        isOnCooldown = r.isOnCooldown == true,
        rechargeActive = r.rechargeActive == true,
        hasCharges = r.hasCharges == true,
        hasChargesRemaining = r.hasChargesRemaining == true,
        countShown = count and count.shown == true,
        countValue = count and count.value or nil,
        countSource = count and count.source or nil,
        hasExpirationTime = r.hasExpirationTime,
    })

    local _bname = entry and entry.name

    if r.isActive then
        bar._active = true
        bar._auraDataUnit = r.auraUnit
        bar._auraUnit = r.auraUnit
        bar._hasAuraExpirationTime = r.hasExpirationTime
        bar._hideDurationText = ShouldHideAuraDurationText(r)
            or GetBarSpellHideDurationOverride(bar)

        if bar._hideDurationText then
            bar._durObj = nil
            bar._cSideFill = nil
            bar._preferDurObjFill = nil
            bar._totalDuration = nil
            bar._expirationTime = nil
            SetStatusBarFull(bar.StatusBar)
            if bar.PermanentFill then
                bar.PermanentFill.SetAlpha(bar.PermanentFill, 0)
            end
            DisableBarDurationBinding(bar)
            if bar.DurationText then
                bar.DurationText.SetText(bar.DurationText, "")
                bar.DurationText.SetAlpha(bar.DurationText, bar._durationTextBaseAlpha or 1)
            end
        end

        local durObj = r.durObj
        if durObj and not bar._hideDurationText then
            local prevDurObj = bar._durObj
            bar._durObj = durObj
            local canUseTimerDuration = bar.StatusBar and bar.StatusBar.SetTimerDuration
            bar._preferDurObjFill = canUseTimerDuration and true or nil
            if bar._cSideFill then
                if durObj ~= prevDurObj then
                    if canUseTimerDuration then
                        local ok = SetStatusBarTimerDuration(bar.StatusBar, durObj)
                        if not ok then
                            bar._preferDurObjFill = nil
                            bar._cSideFill = nil
                        end
                    end
                end
            elseif bar.StatusBar then
                if canUseTimerDuration then
                    local ok = SetStatusBarTimerDuration(bar.StatusBar, durObj)
                    if ok then
                        bar._cSideFill = true
                    else
                        bar._preferDurObjFill = nil
                        bar._cSideFill = nil
                    end
                end
            end

            if durObj.IsZero
               and C_CurveUtil and C_CurveUtil.EvaluateColorValueFromBoolean then
                local isZero = durObj.IsZero(durObj)
                if bar.PermanentFill then
                    local alpha = C_CurveUtil.EvaluateColorValueFromBoolean(isZero, 1, 0)
                    bar.PermanentFill.SetAlpha(bar.PermanentFill, alpha)
                end
                if bar.DurationText and (bar._durationTextBaseAlpha or 1) ~= 0 then
                    local textAlpha = C_CurveUtil.EvaluateColorValueFromBoolean(isZero, 0, 1)
                    bar.DurationText.SetAlpha(bar.DurationText, textAlpha)
                end
            end
            WriteDurationTextFromDurationObject(bar, durObj)
            EnsureBarTimerRunning()
        end

        if bar.IconTexture then
            if bar._isTotemInstance then
                if r.totemIcon ~= nil then
                    bar._totemIconCache = r.totemIcon
                end
                if bar._totemIconCache ~= nil then
                    bar.IconTexture.SetTexture(bar.IconTexture, bar._totemIconCache)
                end
            else
                local runtimeTex
                if entry and entry.isAura then
                    local sid = entry.overrideSpellID or entry.spellID or entry.id
                    if sid then
                        local tex = Sources and Sources.QuerySpellTexture
                            and Sources.QuerySpellTexture(sid)
                        if tex then runtimeTex = tex end
                    end
                end
                if runtimeTex then
                    bar.IconTexture.SetTexture(bar.IconTexture, runtimeTex)
                elseif bar._desiredTexture ~= nil then
                    bar.IconTexture.SetTexture(bar.IconTexture, bar._desiredTexture)
                end
            end
        end

        if bar.NameText then
            local name
            if bar._isTotemInstance then
                if r.totemName ~= nil then
                    bar._totemNameCache = r.totemName
                end
                name = bar._totemNameCache
            elseif entry and entry.isAura then
                name = entry.name or ns.CDMSpellData:ResolveDisplayName(entry)
            else
                name = ns.CDMSpellData:ResolveDisplayName(entry)
            end
            if name ~= nil then
                local setOk, countMethod, countText, countSecret =
                    ApplyNameTextWithCount(bar.NameText, name, r.count)
                if _G.QUI_CDM_BAR_DEBUG then
                    local resolvedCount = r.count
                    local countShown = resolvedCount and resolvedCount.shown == true
                    DebugBarLabel(
                        entry, spellID,
                        "label",
                        "name=", tostring(name),
                        "countShown=", tostring(countShown),
                        "countSecret=", tostring(countSecret == true),
                        "countSource=", tostring(resolvedCount and resolvedCount.source or nil),
                        "countMethod=", countMethod,
                        "countOk=", tostring(setOk),
                        "countText=", countSecret and "<secret>" or tostring(countText),
                        "setOk=", tostring(setOk),
                        "setErr=", "nil")
                end
            end
        end
    else
        bar._active = false
        bar._auraUnit = nil
        bar._durObj = nil
        bar._cSideFill = nil
        bar._preferDurObjFill = nil
        bar._totalDuration = nil
        bar._expirationTime = nil
        bar._hideDurationText = nil
        bar._hasAuraExpirationTime = nil
        ClearStatusBar(bar.StatusBar)
        if bar.PermanentFill then
            bar.PermanentFill.SetAlpha(bar.PermanentFill, 0)
        end
        DisableBarDurationBinding(bar)
        if bar.DurationText then
            bar.DurationText:SetText("")
            bar.DurationText.SetAlpha(bar.DurationText, bar._durationTextBaseAlpha or 1)
        end

        if bar.NameText and entry and entry.name and entry.name ~= ""
            and not bar._isTotemInstance then
            bar.NameText.SetText(bar.NameText, entry.name)
        end
    end

end

function CDMBars:LayoutBars(container, settings)
    if not container then return end
    if not settings then return end
    local state = GetBarState(container)
    state.settings = settings
    state.inCombat = InCombatLockdown()
    local barPool = state.bars

    local barHeight = settings.barHeight or 25
    local barWidth = settings.barWidth or 215

    local count = #barPool

    if count == 0 then
        local orientation = settings.orientation or "horizontal"
        local w, h
        if orientation == "vertical" then
            w, h = barHeight, barWidth
        else
            w, h = barWidth, barHeight
        end
        ResizeContainer(container, w, h)
        return
    end

    local stylingEnabled = settings.enabled
    local spacing = settings.spacing or 2
    local growFromBottom = (settings.growUp ~= false)
    local orientation = settings.orientation or "horizontal"
    local isVertical = (orientation == "vertical")
    local inactiveMode, inactiveAlpha = NormalizeInactiveSettings(settings)
    local reserveSlotWhenInactive = (settings.reserveSlotWhenInactive == true)

    local effectiveBarWidth, effectiveBarHeight
    if isVertical then
        effectiveBarWidth = barHeight
        effectiveBarHeight = barWidth
    else
        effectiveBarWidth = barWidth
        effectiveBarHeight = barHeight
    end

    local layoutActive = Helpers.IsLayoutModeActive()
    local hudLayering = QUICore and QUICore.db and QUICore.db.profile and QUICore.db.profile.hudLayering
    local layerKey = state.key == "trackedBar" and "buffBar" or "customBars"
    local layerPriority = hudLayering and hudLayering[layerKey] or 5
    local frameLevel = 200
    if QUICore and QUICore.GetHUDFrameLevel then
        frameLevel = QUICore:GetHUDFrameLevel(layerPriority)
    end
    if not layoutActive then
        container:SetFrameStrata("MEDIUM")
        container:SetFrameLevel(frameLevel)
    end

    local editModeActive = Helpers.IsEditModeActive()
        or Helpers.IsLayoutModeActive()
        or (_G.QUI_IsCDMEditModeActive and _G.QUI_IsCDMEditModeActive())
    local visibleIndex = 0
    local boundsCount = 0
    for _, bar in ipairs(barPool) do
        local fingerprint = bar._cfgFingerprint
        if not fingerprint then
            fingerprint = { border = {}, bar = {}, override = {} }
            bar._cfgFingerprint = fingerprint
        end
        if editModeActive then
            bar._editModePreviewed = true
            bar._mirrorWasShown = nil
            ClearPairedBarMirrorCache(bar)
            SetStatusBarValue(bar.StatusBar, 0.65)
            DisableBarDurationBinding(bar)
            if bar.DurationText then
                bar.DurationText:SetText("0:32")
            end
        elseif bar._editModePreviewed then
            bar._editModePreviewed = nil
            if bar._blzCooldownID and not bar._active then
                ResetInactivePairedBarVisuals(bar)
            end
        end

        local configChanged = fingerprint.barHeight ~= (settings.barHeight or 0)
            or fingerprint.barWidth ~= (barWidth or 0)
            or fingerprint.borderSize ~= (settings.borderSize or 0)
            or fingerprint.textSize ~= (settings.textSize or 0)
            or fingerprint.barOpacity ~= (settings.barOpacity or 1)
            or fingerprint.useClassColor ~= (settings.useClassColor and 1 or 0)
            or fingerprint.borderSource ~= settings.borderColorSource
            or fingerprint.inactiveMode ~= inactiveMode
            or fingerprint.inactiveAlpha ~= inactiveAlpha
        local displayActive = editModeActive or (not bar._nativeAuraRun and bar._active)
        configChanged = ColorStateChanged(fingerprint.border, settings.borderColor) or configChanged
        configChanged = ColorStateChanged(fingerprint.bar, settings.barColor) or configChanged
        configChanged = ColorStateChanged(fingerprint.override,
            GetTrackedBarOverrideColorForEntry(settings, bar._spellEntry)) or configChanged
        if configChanged or bar._cfgActive ~= displayActive then
            -- Invalidate cached config state before ConfigureBar so a mid-call
            -- error cannot leave a bar stranded as configured/invisible.
            fingerprint.barHeight = nil
            bar._cfgActive = nil
            CDMBars.ConfigureBar(bar, settings, barWidth, displayActive)
            fingerprint.barHeight = settings.barHeight or 0
            fingerprint.barWidth = barWidth or 0
            fingerprint.borderSize = settings.borderSize or 0
            fingerprint.textSize = settings.textSize or 0
            fingerprint.barOpacity = settings.barOpacity or 1
            fingerprint.useClassColor = settings.useClassColor and 1 or 0
            fingerprint.borderSource = settings.borderColorSource
            fingerprint.inactiveMode = inactiveMode
            fingerprint.inactiveAlpha = inactiveAlpha
            bar._cfgActive = displayActive
            if configChanged and bar._blzCooldownID then
                ClearPairedBarMirrorCache(bar)
                if bar._active and not editModeActive then
                    local blz = GetPairedBlzChild(bar)
                    if blz then
                        MirrorPairedBarVisuals(bar, blz)
                    end
                end
            end
        end

        if bar._lastFrameLevel ~= frameLevel then
            bar._lastFrameLevel = frameLevel
            bar:SetFrameStrata("MEDIUM")
            bar:SetFrameLevel(frameLevel)
            if bar.StatusBar then
                bar.StatusBar:SetFrameStrata("MEDIUM")
                bar.StatusBar:SetFrameLevel(frameLevel + 1)
            end
            if bar.TextOverlay then
                bar.TextOverlay:SetFrameStrata("MEDIUM")
                bar.TextOverlay:SetFrameLevel(frameLevel + 3)
            end
            if bar.IconContainer then
                bar.IconContainer:SetFrameStrata("MEDIUM")
                bar.IconContainer:SetFrameLevel(frameLevel + 1)
            end
        end

        local shouldShow = true

        if not editModeActive then
            local displayMode = settings.iconDisplayMode or "always"
            local effectiveDisplayMode = displayMode
            if effectiveDisplayMode == "combat" then
                effectiveDisplayMode = InCombatLockdown() and "always" or "active"
            end

            if effectiveDisplayMode == "active" then
                if not displayActive then
                    shouldShow = false
                end
            else
                if not displayActive then
                    if inactiveMode == "hide" and not reserveSlotWhenInactive then
                        shouldShow = false
                    end
                end
            end
        end

        if not editModeActive and IsBarHidden(bar) then shouldShow = false end
        if shouldShow or bar._nativeAuraRun or bar._nativeAuraOverlay then
            boundsCount = boundsCount + 1
        end
        if bar._nativeAuraRun then
            bar._nativeAuraRun.reserved = shouldShow
            bar._nativeAuraRun.container:SetFrameLevel(frameLevel + 5)
            if shouldShow and not editModeActive then
                ClearStatusBar(bar.StatusBar)
                bar.DurationText:SetText("")
            end
        end
        bar._nativeAuraOverlayUseBase = shouldShow
        if bar._nativeAuraOverlay then
            bar._nativeAuraOverlay.container:SetAlpha(editModeActive and 0 or 1)
            bar._nativeAuraOverlay.container:SetFrameLevel(frameLevel + 5)
        end

        local isInactiveInvisible = (not editModeActive) and (not bar._active)
            and ((inactiveMode == "hide" and reserveSlotWhenInactive)
                or (inactiveMode == "fade" and inactiveAlpha <= 0))
        local identityVisible = shouldShow and not isInactiveInvisible
        local wasIdentityVisible = bar._layoutIdentityVisible
        if shouldShow then
            local wasShown = bar:IsShown()
            if identityVisible and not bar._active and not editModeActive and bar._blzCooldownID
                and (not bar._mirrorStaticSynced or wasIdentityVisible == false)
            then
                local blz = GetPairedBlzChild(bar)
                if blz then
                    MirrorPairedBarIdentity(bar, blz, true)
                end
            elseif not identityVisible and not bar._active then
                bar._mirrorStaticSynced = nil
            end
            local offsetIndex = visibleIndex

            local anchor, relAnchor, offsetX, offsetY
            if isVertical then
                if growFromBottom then
                    anchor, relAnchor = "LEFT", "LEFT"
                    offsetX = QUICore:PixelRound(offsetIndex * (effectiveBarWidth + spacing))
                    offsetY = 0
                else
                    anchor, relAnchor = "RIGHT", "RIGHT"
                    offsetX = QUICore:PixelRound(-offsetIndex * (effectiveBarWidth + spacing))
                    offsetY = 0
                end
            else
                if growFromBottom then
                    anchor, relAnchor = "BOTTOM", "BOTTOM"
                    offsetX = 0
                    offsetY = QUICore:PixelRound(offsetIndex * (effectiveBarHeight + spacing))
                else
                    anchor, relAnchor = "TOP", "TOP"
                    offsetX = 0
                    offsetY = QUICore:PixelRound(-offsetIndex * (effectiveBarHeight + spacing))
                end
            end

            local posKey = offsetIndex
            if bar._lastPosKey ~= posKey or bar._lastAnchor ~= anchor
                or not bar:IsShown() then
                bar._lastPosKey = nil
                bar._lastAnchor = nil
                bar:ClearAllPoints()
                bar:SetPoint(anchor, container, relAnchor, offsetX, offsetY)
                bar._lastPosKey = posKey
                bar._lastAnchor = anchor
            end

            bar:Show()
            bar._layoutShown = true
            bar._layoutIdentityVisible = identityVisible
            if not wasShown then
                RearmVisibleDurationBarTimer(bar, true)
            end
            visibleIndex = visibleIndex + 1
        else
            if bar:IsShown() then
                bar._lastPosKey = nil
                bar._lastAnchor = nil
                bar:Hide()
            end
            bar._layoutShown = false
            bar._layoutIdentityVisible = false
        end
    end

    local totalW, totalH
    if boundsCount == 0 then
        totalW = effectiveBarWidth
        totalH = effectiveBarHeight
    elseif isVertical then
        totalW = (boundsCount * effectiveBarWidth) + ((boundsCount - 1) * spacing)
        totalH = effectiveBarHeight
    else
        totalW = effectiveBarWidth
        totalH = (boundsCount * effectiveBarHeight) + ((boundsCount - 1) * spacing)
    end
    totalW = QUICore:PixelRound(totalW)
    totalH = QUICore:PixelRound(totalH)

    ResizeContainer(container, totalW, totalH)
    if state.runs[1] or (state.overlays and state.overlays[1]) then
        LayoutNativeRuns(state, settings, editModeActive)
    end
    dirtyLayoutPools[state] = nil
    if next(dirtyLayoutPools) == nil and pairedLayoutCoalesceFrame.Hide then
        pairedLayoutCoalesceFrame:Hide()
    end
end

function CDMBars:Refresh(container, settings, overrideWidth, containerKey, runtimeEntries, configuredEntries)
    if not container then return end
    if not settings then return end

    if overrideWidth then
        settings = setmetatable({ barWidth = overrideWidth }, { __index = settings })
    end

    local state = GetBarState(container, containerKey)
    state.settings = settings

    local spellList = configuredEntries
    if containerKey == "trackedBar" then
        local configuredOwnedInitialized = ContainerOwnedListInitialized(containerKey)
        local configuredSpellList
        if configuredOwnedInitialized and ns.CDMSpellData then
            configuredSpellList = ns.CDMSpellData:GetSpellList(containerKey)
        end
        spellList = BuildTrackedBarSpellList(runtimeEntries, configuredSpellList, configuredOwnedInitialized)
    end
    if not spellList and ns.CDMSpellData then
        spellList = ns.CDMSpellData:GetSpellList(containerKey or "trackedBar")
    end
    if spellList then
        self:BuildBarsFromOwned(container, spellList)
    else
        self:ClearPool(state.key)
    end
    ConfigureNativeRuns(state, settings)
    ConfigureItemAuraOverlays(state, settings)
    MarkPoolDirtyForLayout(state)
    self:LayoutBars(container, settings)
end

function CDMBars:RefreshAuraUnit(unit)
    for bar in EnumerateBars() do
        local run = bar._nativeAuraRun
        if run and run.container:GetUnit() == unit then
            run.container:UpdateAllAuras()
        end
    end
end

function CDMBars:UpdateOwnedBars()
    local anyChanged = false
    local anyActive = false
    for bar in EnumerateBars() do
        if bar._isOwnedBar and bar._spellID then
            local wasPreviouslyActive = bar._active
            self:UpdateOwnedBarAura(bar)
            if bar._active ~= wasPreviouslyActive then
                anyChanged = true
            end
            if bar._active and not bar._blzCooldownID then anyActive = true end
        end
    end
    RefreshPairedMirrorRunState()
    if anyActive and not barTimerGroup:IsPlaying() then
        barTimerGroup:Play()
    end
    for _, state in pairs(poolsByKey) do
        if state.settings and (anyChanged or (state.settings.iconDisplayMode == "combat"
            and state.inCombat ~= InCombatLockdown())) then
            MarkPoolDirtyForLayout(state)
            self:LayoutBars(state.container, state.settings)
        end
    end
end

barTimerGroup:SetScript("OnLoop", function()
    local Helpers = ns.Helpers
    local anyActive = false
    for bar in EnumerateBars() do
        if bar._isOwnedBar and not bar._nativeAuraRun and bar._active and bar:IsShown() then
            local blz, accessDenied = GetPairedBlzChild(bar)
            if blz or accessDenied then
                anyActive = true
            elseif bar._hideDurationText then
                anyActive = true
                if bar._boundDurObj then DisableBarDurationBinding(bar) end
                if bar.DurationText then
                    bar.DurationText.SetText(bar.DurationText, "")
                end
                SetStatusBarFull(bar.StatusBar)
            else
                local durObj = bar._durObj
                if durObj and type(durObj) == "number" then
                    bar._durObj = nil
                    durObj = nil
                end
                if durObj and durObj.GetRemainingDuration then
                    anyActive = true
                    WriteDurationTextFromDurationObject(bar, durObj)
                    if not bar._cSideFill and bar.StatusBar then
                        SetStatusBarFull(bar.StatusBar)
                    end
                end
            end
        end
    end
    if not anyActive then
        barTimerGroup:Stop()
    end
end)

ns.CDMBars = ns.CDMBars or CDMBars
function ns.CDMBars._BindDebugImports()
    local d = ns.CDMDebug
    if d then
        DebugBarLabel = d.Bar or DebugBarLabel
    end
end

function CDMBars:RefreshSkinColors()
    local H = ns.Helpers
    if not (H and H.GetSkinBorderColor) then return end
    local function RefreshBorder(bar)
        local bc = bar and bar.BorderContainer
        if bc and bc._top and bc._top.SetColorTexture then
            local r, g, b, a = H.GetSkinBorderColor(bar._borderSettings, "")
            bc._top:SetColorTexture(r, g, b, a)
            bc._bottom:SetColorTexture(r, g, b, a)
            bc._left:SetColorTexture(r, g, b, a)
            bc._right:SetColorTexture(r, g, b, a)
        end
    end
    for bar in EnumerateBars() do RefreshBorder(bar) end
    if NativeAuraConfigurationBlocked() then return end
    for _, state in pairs(poolsByKey) do
        for _, run in ipairs(state.runs) do
            for _, frames in pairs(run.frames) do
                for _, button in ipairs(frames) do RefreshBorder(button) end
            end
        end
        for _, overlay in ipairs(state.overlays or {}) do
            for _, button in ipairs(overlay.frames) do RefreshBorder(button) end
        end
    end
end

if ns.Registry then
    ns.Registry:Register("cdmBarsSkin", {
        refresh = function()
            if ns.CDMBars and ns.CDMBars.RefreshSkinColors then
                ns.CDMBars:RefreshSkinColors()
            end
        end,
        priority = 50,
        group = "skinning",
        importCategories = { "skinning", "theme" },
    })
end
