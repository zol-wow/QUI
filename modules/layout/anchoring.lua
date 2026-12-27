local ADDON_NAME, ns = ...
local QUICore = ns.Addon
local nsHelpers = ns.Helpers

local QUI_Anchoring = {}
ns.QUI_Anchoring = QUI_Anchoring

local _forceRawPointMode = true
C_Timer.After(0.5, function() _forceRawPointMode = false end)

local pendingAnchoredFrameUpdateAfterCombat = false

local pendingCombatConsumerOps = {}

local function latchCombatConsumerOp(originKey, slotKey, op)
    if not originKey or type(op) ~= "function" then return end
    local bySlot = pendingCombatConsumerOps[originKey]
    if not bySlot then
        bySlot = {}
        pendingCombatConsumerOps[originKey] = bySlot
    end
    bySlot[slotKey or "apply"] = op
end

local function drainPendingCombatConsumerOps()
    if next(pendingCombatConsumerOps) == nil then return end
    local snapshot = pendingCombatConsumerOps
    pendingCombatConsumerOps = {}
    local wasAfterCombat = QUI_Anchoring._isAfterCombat
    QUI_Anchoring._isAfterCombat = true
    for originKey, bySlot in pairs(snapshot) do
        for _, op in pairs(bySlot) do
            ns.SafeCall("bulkhead", op, originKey, true)
        end
    end
    QUI_Anchoring._isAfterCombat = wasAfterCombat
end

QUI_Anchoring.anchorTargets = {}

QUI_Anchoring.categories = {}

QUI_Anchoring.layoutOwnedFrames = {}
QUI_Anchoring._ownedFrameByKey = {}
QUI_Anchoring.claimedAnchorKeys = {}

local _anchorGraph = {
    db = nil,
    valid = false,
    readers = 0,
    building = 0,
    buildSeq = 0,
    resolverGen = 0,
    cachedResolverGen = -1,
    graphGen = 0,
    cachedGraphGen = -1,
    overrideTree = nil,
    count = 0,
    edgeCount = 0,
    parents = {},
    edgeParents = {},
    rawParents = {},
    flagBits = {},
    hasCustomAlias = false,
    frameResolversRef = nil,
    edgeFollowsFallback = {},
    autoHeightKeys = {},
    autoHeightSet = {},
    sorted = {},
    topoIndex = {},
    childrenOf = {},
    allKeys = {},
    inDegree = {},
    queue = {},
    childListPool = {},
    reachMark = {},
    reachQueue = {},
    sortCount = 0,
    cacheHits = 0,
    cleanChecks = 0,
    snapshot = nil,
}
_anchorGraph.snapshot = {
    sorted = _anchorGraph.sorted,
    childrenOf = _anchorGraph.childrenOf,
    parents = _anchorGraph.parents,
    topoIndex = _anchorGraph.topoIndex,
    autoHeightKeys = _anchorGraph.autoHeightKeys,
    edgeFollowsFallback = _anchorGraph.edgeFollowsFallback,
}
QUI_Anchoring._anchorGraph = _anchorGraph
local EnsureAnchorGraph
local NormalizeParentKey

local function IdentityErrHandler(err)
    return err
end

local Helpers = {}

local CDM_LOGICAL_SIZE_KEYS = {}

local CORNER_POINTS = {
    TOPLEFT     = true,
    TOPRIGHT    = true,
    BOTTOMLEFT  = true,
    BOTTOMRIGHT = true,
}

local _editModeReapplyGuard = false
local _forceAnchorClear = false

local strbyte = string.byte
local math_abs = math.abs

-- The secret-value predicate, or nil when the client has none, so hot paths can
-- skip the checks with a single nil test.
local function ActiveSecretPred()
    local fn = nsHelpers.IsSecretValue
    if fn ~= nsHelpers._noopIsSecretValue then return fn end
    return _G.issecretvalue
end

local function FrameAlreadyAtPosition(frame, pt, relativeTo, relPt, x, y)
    local isSec = ActiveSecretPred()
    if (isSec and isSec(frame)) or not frame or not frame.GetNumPoints then
        return false -- @secret-policy: reject-secret-value
    end
    local numPts = frame:GetNumPoints()
    if (isSec and isSec(numPts)) or numPts ~= 1 then
        return false -- @secret-policy: reject-secret-value
    end
    local cp, crt, crp, cx, cy = frame:GetPoint(1)
    if isSec and (isSec(cp) or isSec(crt) or isSec(crp) or isSec(cx) or isSec(cy)) then
        return false -- @secret-policy: reject-secret-value
    end
    if cp ~= pt or crt ~= relativeTo or crp ~= relPt then return false end
    return math_abs((cx or 0) - (x or 0)) < 0.1 and math_abs((cy or 0) - (y or 0)) < 0.1
end

-- What registry has an entry for right now, in a list that nobody else has until that is given back. For a loop that asks
-- resolvers or has a look at frames: any of those may run other applies, which add to the registry, and Lua 5.1 raises when
-- pairs goes on after that. So the loop asks for the entry again before it goes by one.
QUI_Anchoring._keyLists = {}
function QUI_Anchoring._TakeKeys(registry)
    local keys = table.remove(QUI_Anchoring._keyLists) or {}
    for key in pairs(registry) do keys[#keys + 1] = key end
    return keys
end

function QUI_Anchoring._GiveKeys(keys)
    for i = #keys, 1, -1 do keys[i] = nil end
    QUI_Anchoring._keyLists[#QUI_Anchoring._keyLists + 1] = keys
end

-- Returns body(keys, a, b, c), with such a list of registry. That one is given back as well when body raises, which goes on to
-- the caller.
QUI_Anchoring._keysCtx = { depth = 0, bodyStack = {}, keysStack = {}, aStack = {}, bStack = {}, cStack = {} }
function QUI_Anchoring._RunWithKeys()
    local ctx = QUI_Anchoring._keysCtx
    local depth = ctx.depth
    return ctx.bodyStack[depth](ctx.keysStack[depth], ctx.aStack[depth], ctx.bStack[depth], ctx.cStack[depth])
end

function QUI_Anchoring._WithKeys(registry, body, a, b, c)
    local ctx, keys = QUI_Anchoring._keysCtx, QUI_Anchoring._TakeKeys(registry)
    local depth = ctx.depth + 1
    ctx.depth, ctx.bodyStack[depth], ctx.keysStack[depth] = depth, body, keys
    ctx.aStack[depth], ctx.bStack[depth], ctx.cStack[depth] = a, b, c
    local ok, result = xpcall(QUI_Anchoring._RunWithKeys, IdentityErrHandler)
    ctx.depth, ctx.bodyStack[depth], ctx.keysStack[depth] = depth - 1, nil, nil
    ctx.aStack[depth], ctx.bStack[depth], ctx.cStack[depth] = nil, nil, nil
    QUI_Anchoring._GiveKeys(keys)
    if not ok then error(result, 0) end
    return result
end

-- _guardMoves[frame]: whether the guard of frame is about to undo a move of it, see NoteMove. _moveGens[frame]: how often it
-- was moved as far as somebody has asked for that, nil for not at all
QUI_Anchoring._guardMoves = setmetatable({}, { __mode = "k" })
QUI_Anchoring._moveGens = setmetatable({}, { __mode = "k" })

-- frame was moved, or has lost its place.
function QUI_Anchoring._CountMove(frame)
    local gens = QUI_Anchoring._moveGens
    gens[frame] = (gens[frame] or 0) + 1
end

-- The methods that move a frame, or take its place away. Each call of one counts once somebody has asked for that.
--   _hookedMethods[method][frame]: it does, or false while that is being seen to
--   _hooks[method][frame]:         what frame had for that method right after it got the hook. Once it has got another one
--                                  no call of that counts. Weak both ways, as a method may hold on to its frame.
--   _ownWrappers[fn]:              fn is what some frame had right after it got the hook. It counts for whatever frame it is
--                                  called for, so a frame that somebody gives it back to needs no other one on top of that.
QUI_Anchoring._MOVERS = {
    "SetPoint", "SetAllPoints", "SetPointBase", "ApplySystemAnchor", "SetPointsOffset", "AdjustPointsOffset", "ClearPointsOffset",
    "StopMovingOrSizing", "ClearAllPoints", "ClearAllPointsBase", "ClearPoint",
}
QUI_Anchoring._hookedMethods, QUI_Anchoring._hooks = {}, {}
QUI_Anchoring._ownWrappers = setmetatable({}, { __mode = "k" })
for _, method in ipairs(QUI_Anchoring._MOVERS) do
    QUI_Anchoring._hookedMethods[method] = setmetatable({}, { __mode = "k" })
    QUI_Anchoring._hooks[method] = setmetatable({}, { __mode = "kv" })
end

function QUI_Anchoring._GetMethod(frame, method) return frame[method] end

-- What frame has for that method, and whether that can be read. nil for none. get: how to have a look at that, rawget for one
-- that runs no code of others
function QUI_Anchoring._ReadMethod(frame, method, get)
    local isSec = ActiveSecretPred()
    local ok, fn = ns.SafeCall("best-effort-style", get, frame, method)
    if not ok or (isSec and isSec(fn)) then return nil, false end -- @secret-policy: reject-secret-value
    return fn, true
end

-- Whether frame still has for that method what it had after the last look at it, one with the hook or none of its own. Runs
-- no code of others.
function QUI_Anchoring._IsSameMethod(frame, method)
    local own, isReadable = QUI_Anchoring._ReadMethod(frame, method, rawget)
    if not isReadable then return false end
    if QUI_Anchoring._hookedMethods[method][frame] == nil then return own == nil end
    return own ~= nil and own == QUI_Anchoring._hooks[method][frame]
end

-- Returns whether each call of that method of frame counts from now on, or there is no such method. What has not worked is
-- tried again the next time, whatever has come of the other methods. Any look at frame may run code of others that asks for
-- the same, or that gives it another method. That one gets a hook as well, and may have moved frame before that.
function QUI_Anchoring._HookMover(frame, method)
    local hooked, hooks = QUI_Anchoring._hookedMethods[method], QUI_Anchoring._hooks[method]
    local wasHooked, before = hooked[frame], hooks[frame]
    if wasHooked == false then return false end
    if wasHooked and QUI_Anchoring._IsSameMethod(frame, method) then return true end
    hooked[frame] = false
    local fn, isReadable = QUI_Anchoring._ReadMethod(frame, method, QUI_Anchoring._GetMethod)
    local own = QUI_Anchoring._ownWrappers
    local isMissing, isHooked = isReadable and fn == nil, fn ~= nil and (own[fn] or (wasHooked and fn == before))
    if not isHooked and type(fn) == "function"
        and ns.SafeCall("best-effort-style", hooksecurefunc, frame, method, QUI_Anchoring._CountMove)
    then
        fn = QUI_Anchoring._ReadMethod(frame, method, QUI_Anchoring._GetMethod)
        isHooked = type(fn) == "function"
        if isHooked then own[fn] = true end
    end
    hooked[frame], hooks[frame] = isHooked or nil, isHooked and fn or nil
    -- Up to now nobody has counted that one, so it may have moved frame already.
    if wasHooked or isHooked then QUI_Anchoring._CountMove(frame) end
    return isHooked or isMissing
end

-- The last move of frame, for an apply that is about to have a look at it: from then on all of its moves count, those by an
-- apply as well. nil when its guard is not about to undo any, or nobody can tell which one that is. A method that was not
-- there the last time may be by now, or be another one, so each time that is seen to.
function QUI_Anchoring._GetMove(frame)
    if not QUI_Anchoring._guardMoves[frame] then return nil end
    local isWatched = true
    for _, method in ipairs(QUI_Anchoring._MOVERS) do
        isWatched = QUI_Anchoring._HookMover(frame, method) and isWatched
    end
    -- The look for one of them may have changed one that was seen to before that.
    for _, method in ipairs(QUI_Anchoring._MOVERS) do
        isWatched = isWatched and QUI_Anchoring._IsSameMethod(frame, method)
    end
    return isWatched and (QUI_Anchoring._moveGens[frame] or 0) or nil
end

-- For an apply that has found frame in its place, so there is nothing left to do for its guard. move: the last one from before
-- it had a look. That may run code of others, and what they move by then is not in its place any more.
function QUI_Anchoring._EndMove(frame, move)
    if QUI_Anchoring._GetMove(frame) == move then QUI_Anchoring._guardMoves[frame] = false end
end

-- FrameAlreadyAtPosition for an apply, which is done with frame when it is.
function QUI_Anchoring._IsInPlace(frame, pt, relativeTo, relPt, x, y)
    local move = QUI_Anchoring._guardMoves[frame] and QUI_Anchoring._GetMove(frame)
    if not FrameAlreadyAtPosition(frame, pt, relativeTo, relPt, x, y) then return false end
    if move then QUI_Anchoring._EndMove(frame, move) end
    return true
end

-- For one that has brought frame to that place. Something else may have moved it again before SetPoint was over, which is
-- what its guard is for. Nobody needs a look at frame unless that is about to come up, and none may be the end of an apply.
function QUI_Anchoring._SettleGuard(frame, pt, relativeTo, relPt, x, y)
    if not QUI_Anchoring._guardMoves[frame] then return end
    ns.SafeCall("best-effort-style", QUI_Anchoring._IsInPlace, frame, pt, relativeTo, relPt, x, y)
end

-- Whether frame may be written to right now, and if not, whether the fight is what keeps it from that rather than somebody
-- else that it is up to: isTaken(key, frame, owner). Any write and any look at a frame may run code of others. That goes
-- for isTaken as well as for the question whether frame is out of reach, and either may change the answer to the other one.
-- So both are asked right before every write, and only count when nobody has claimed anything in between. When that goes on
-- and on frame is left for after the fight, and the third result is true: nobody knows who it is up to. isToggle: for
-- showing and hiding a frame the init window is no exception.
function QUI_Anchoring._MayWrite(frame, key, isTaken, owner, isToggle)
    for _ = 1, 8 do
        if isTaken and isTaken(key, frame, owner) then return false, false end
        if not InCombatLockdown() or (ns._inInitSafeWindow and not isToggle) then return true, false end
        local claimGen = nsHelpers.claimGen
        local isBlocked = ns.Helpers.FrameMutationRestricted(frame)
        if not isTaken or nsHelpers.claimGen == claimGen then return not isBlocked, isBlocked end
    end
    return false, true, true
end

-- Returns whether frame was placed, and if not, whether the fight has kept it from that.
local function SmoothSetPoint(frame, pt, relativeTo, relPt, x, y, forceClear, key, isTaken)
    local H = ns.Helpers
    local isSec = H and H.IsSecretValue
    local isHeld = false
    if not forceClear and frame and frame.GetNumPoints then
        local numPts = frame:GetNumPoints()
        if not (isSec and isSec(numPts)) and numPts == 1 and frame.GetPoint then
            local cp = frame:GetPoint(1)
            isHeld = not (isSec and isSec(cp)) and cp == pt
        end
    end
    local mayWrite, isBlocked
    if not isHeld then
        mayWrite, isBlocked = QUI_Anchoring._MayWrite(frame, key, isTaken)
        if not mayWrite then return false, isBlocked end
        H.BaseClearAllPoints(frame)
    end
    mayWrite, isBlocked = QUI_Anchoring._MayWrite(frame, key, isTaken)
    if not mayWrite then return false, isBlocked end
    H.BaseSetPoint(frame, pt, relativeTo, relPt, x, y)
    QUI_Anchoring._SettleGuard(frame, pt, relativeTo, relPt, x, y)
    return true
end

function QUI_Anchoring:SetHelpers(helpers)
    Helpers = helpers or {}
end

local function Scale(x, frame)
    return Helpers.Scale and Helpers.Scale(x, frame) or (QUICore and QUICore.Scale and QUICore:Scale(x, frame) or x)
end

local function PixelRound(frame, value)
    if value == 0 then return 0 end
    if QUICore and QUICore.PixelRound then
        return QUICore:PixelRound(value, frame)
    end
    return value
end

local function RuntimeAnchor(key, settings)
    local overrides = ns.Settings and ns.Settings.Overrides
    if overrides and overrides.tree then
        return overrides:Anchor(key, settings)
    end
    return settings
end

local function GetSavedFrameAnchorSettings(anchoringDB, key)
    if type(anchoringDB) ~= "table" or not key then
        return nil
    end
    if rawget(anchoringDB, key) == nil then
        return nil
    end
    local settings = anchoringDB[key]
    if type(settings) == "table" then
        return RuntimeAnchor(key, settings)
    end
    return nil
end

local function GetBorderAdjustment(anchorPoint, borderSize)
    if not borderSize or borderSize == 0 then return 0, 0 end

    local adjX, adjY = 0, 0
    if anchorPoint == "TOPLEFT" then
        adjX = borderSize
        adjY = -borderSize
    elseif anchorPoint == "TOP" then
        adjY = -borderSize
    elseif anchorPoint == "TOPRIGHT" then
        adjX = -borderSize
        adjY = -borderSize
    elseif anchorPoint == "LEFT" then
        adjX = borderSize
    elseif anchorPoint == "RIGHT" then
        adjX = -borderSize
    elseif anchorPoint == "BOTTOMLEFT" then
        adjX = borderSize
        adjY = borderSize
    elseif anchorPoint == "BOTTOM" then
        adjY = borderSize
    elseif anchorPoint == "BOTTOMRIGHT" then
        adjX = -borderSize
        adjY = borderSize
    end
    return adjX, adjY
end

QUI_Anchoring._anchorRegistrationRev = 0

function QUI_Anchoring:GetAnchorRegistrationRevision()
    return self._anchorRegistrationRev or 0
end

function QUI_Anchoring:RegisterAnchorTarget(name, frame, options)
    if not name or not frame then
        return false
    end

    options = options or {}
    local prev = self.anchorTargets[name]
    self.anchorTargets[name] = {
        frame = frame,
        options = options
    }
    if not prev or prev.frame ~= frame then
        _anchorGraph.resolverGen = _anchorGraph.resolverGen + 1
        self._anchorRegistrationRev = (self._anchorRegistrationRev or 0) + 1
    end

    local category = options.category
    if category then
        if not self.categories[category] then
            self.categories[category] = {
                order = options.categoryOrder or 999
            }
        end
    end

    return true
end

function QUI_Anchoring:UnregisterAnchorTarget(name)
    if not name then return false end
    if self.anchorTargets[name] ~= nil then
        self.anchorTargets[name] = nil
        _anchorGraph.resolverGen = _anchorGraph.resolverGen + 1
    end
    return true
end

function QUI_Anchoring:GetAnchorTarget(name)
    if not name then return nil end

    local registered = self.anchorTargets[name]
    if registered then
        return registered.frame
    end

    return nil
end

function QUI_Anchoring:GetAnchorTargetList(include, exclude, excludeSelf)
    exclude = exclude or {}

    local includeLookup = {}
    local excludeLookup = {}

    if include == nil then
        includeLookup = nil
    elseif type(include) == "table" then
        for _, value in ipairs(include) do
            includeLookup[value] = true
        end
    end

    if type(exclude) == "table" then
        for _, value in ipairs(exclude) do
            excludeLookup[value] = true
        end
    end

    local function ShouldInclude(value)
        if excludeLookup[value] then
            return false
        end
        if excludeSelf and value == excludeSelf then
            return false
        end
        if includeLookup then
            return includeLookup[value] == true
        end
        return true
    end

    local list = {}

    if ShouldInclude("disabled") then
        table.insert(list, {value = "disabled", text = "Disabled"})
    end
    if ShouldInclude("screen") then
        table.insert(list, {value = "screen", text = "Screen Center"})
    end

    local categorized = {}
    local uncategorized = {}

    for name, data in pairs(self.anchorTargets) do
        if ShouldInclude(name) then
            local displayName = data.options and data.options.displayName or name
            displayName = tostring(displayName)
            displayName = displayName:gsub("^%l", string.upper)
            displayName = displayName:gsub("([a-z])([A-Z])", "%1 %2")

            local category = data.options and data.options.category
            local order = data.options and data.options.order or 999
            local item = {value = name, text = displayName, category = category, order = order}

            if category then
                if not categorized[category] then
                    categorized[category] = {}
                end
                table.insert(categorized[category], item)
            else
                table.insert(uncategorized, item)
            end
        end
    end

    local sortedCategories = {}
    for category, items in pairs(categorized) do
        local categoryInfo = self.categories[category] or {}
        local categoryOrder = categoryInfo.order or 999
        table.insert(sortedCategories, {name = category, order = categoryOrder})
        table.sort(items, function(a, b)
            if a.order ~= b.order then
                return a.order < b.order
            end
            return a.text < b.text
        end)
    end
    table.sort(sortedCategories, function(a, b)
        if a.order ~= b.order then
            return a.order < b.order
        end
        return a.name < b.name
    end)

    table.sort(uncategorized, function(a, b)
        if a.order ~= b.order then
            return a.order < b.order
        end
        return a.text < b.text
    end)

    for _, catInfo in ipairs(sortedCategories) do
        local category = catInfo.name
        table.insert(list, {value = nil, text = category, isHeader = true})
        for _, item in ipairs(categorized[category]) do
            table.insert(list, item)
        end
    end

    if #uncategorized > 0 then
        if #sortedCategories > 0 then
            table.insert(list, {value = nil, text = "Other", isHeader = true})
        end
        for _, item in ipairs(uncategorized) do
            table.insert(list, item)
        end
    end

    return list
end

local function GetBorderSize(frame)
    if not frame or not frame.GetBackdrop then
        return 0
    end

    local backdrop = frame:GetBackdrop()
    if not backdrop or not backdrop.edgeSize then
        return 0
    end

    return backdrop.edgeSize or 0
end

local VALID_ANCHOR_POINTS = {
    TOPLEFT = true, TOP = true, TOPRIGHT = true,
    LEFT = true, CENTER = true, RIGHT = true,
    BOTTOMLEFT = true, BOTTOM = true, BOTTOMRIGHT = true,
}

function QUI_Anchoring:PositionFrame(frame, anchorTarget, anchorPoint, offsetX, offsetY, parentFrame, options)
    if not frame then return false end

    if self.layoutOwnedFrames[frame] then return true end

    if InCombatLockdown() and not ns._inInitSafeWindow then
        pendingAnchoredFrameUpdateAfterCombat = true
        return false
    end

    options = options or {}
    offsetX = offsetX or 0
    offsetY = offsetY or 0

    anchorPoint = anchorPoint or "CENTER"
    if not VALID_ANCHOR_POINTS[anchorPoint] then
        anchorPoint = "CENTER"
    end

    local targetAnchorPoint = options.targetAnchorPoint or anchorPoint
    if not VALID_ANCHOR_POINTS[targetAnchorPoint] then
        targetAnchorPoint = anchorPoint
    end

    local sourceAnchorPoint2 = options.sourceAnchorPoint2
    local targetAnchorPoint2 = options.targetAnchorPoint2
    local useExplicitDualAnchors = sourceAnchorPoint2 and targetAnchorPoint2 and
                                   VALID_ANCHOR_POINTS[sourceAnchorPoint2] and
                                   VALID_ANCHOR_POINTS[targetAnchorPoint2]

    local success = ns.SafeCallMethod("best-effort-style", frame, "ClearAllPoints")
    if not success then
        C_Timer.After(0, function()
            if InCombatLockdown() then
                pendingAnchoredFrameUpdateAfterCombat = true
                return
            end
            ns.SafeCallMethodIfPresent("best-effort-style", frame, "ClearAllPoints")
        end)
        return false
    end

    if not anchorTarget or anchorTarget == "none" or anchorTarget == "disabled" or anchorTarget == "screen" then
        frame:SetPoint("CENTER", UIParent, "CENTER", offsetX, offsetY)
        return true
    end

    if anchorTarget == "unitframe" and parentFrame then
        local sourceBorderSize = GetBorderSize(frame)
        local targetBorderSize = GetBorderSize(parentFrame)

        local sourceAdjX, sourceAdjY = GetBorderAdjustment(anchorPoint, sourceBorderSize)
        local targetAdjX, targetAdjY = GetBorderAdjustment(targetAnchorPoint, targetBorderSize)
        local netAdjX = targetAdjX - sourceAdjX
        local netAdjY = targetAdjY - sourceAdjY

        local scaledOffsetX = PixelRound(frame, Scale(offsetX, frame) + netAdjX)
        local scaledOffsetY = PixelRound(frame, Scale(offsetY, frame) + netAdjY)

        if useExplicitDualAnchors then
            local sourceAdjX2, sourceAdjY2 = GetBorderAdjustment(sourceAnchorPoint2, sourceBorderSize)
            local targetAdjX2, targetAdjY2 = GetBorderAdjustment(targetAnchorPoint2, targetBorderSize)
            local netAdjX2 = targetAdjX2 - sourceAdjX2
            local netAdjY2 = targetAdjY2 - sourceAdjY2

            local scaledOffsetX2 = PixelRound(frame, Scale(offsetX, frame) + netAdjX2)
            local scaledOffsetY2 = PixelRound(frame, Scale(offsetY, frame) + netAdjY2)

            frame:SetPoint(anchorPoint, parentFrame, targetAnchorPoint, scaledOffsetX, scaledOffsetY)
            frame:SetPoint(sourceAnchorPoint2, parentFrame, targetAnchorPoint2, scaledOffsetX2, scaledOffsetY2)
            return true
        end

        frame:SetPoint(anchorPoint, parentFrame, targetAnchorPoint, scaledOffsetX, scaledOffsetY)
        return true
    end

    local anchorFrame = self:GetAnchorTarget(anchorTarget)
    if not anchorFrame then
        return false
    end

    if not anchorFrame:IsShown() then
        return false
    end

    local sourceBorderSize = GetBorderSize(frame)
    local targetBorderSize = GetBorderSize(anchorFrame)

    local sourceAdjX, sourceAdjY = GetBorderAdjustment(anchorPoint, sourceBorderSize)
    local targetAdjX, targetAdjY = GetBorderAdjustment(targetAnchorPoint, targetBorderSize)
    local netAdjX = targetAdjX - sourceAdjX
    local netAdjY = targetAdjY - sourceAdjY

    local scaledOffsetX = PixelRound(frame, Scale(offsetX, frame) + netAdjX)
    local scaledOffsetY = PixelRound(frame, Scale(offsetY, frame) + netAdjY)

    if useExplicitDualAnchors then
        local sourceAdjX2, sourceAdjY2 = GetBorderAdjustment(sourceAnchorPoint2, sourceBorderSize)
        local targetAdjX2, targetAdjY2 = GetBorderAdjustment(targetAnchorPoint2, targetBorderSize)
        local netAdjX2 = targetAdjX2 - sourceAdjX2
        local netAdjY2 = targetAdjY2 - sourceAdjY2

        local scaledOffsetX2 = PixelRound(frame, Scale(offsetX, frame) + netAdjX2)
        local scaledOffsetY2 = PixelRound(frame, Scale(offsetY, frame) + netAdjY2)

        frame:SetPoint(anchorPoint, anchorFrame, targetAnchorPoint, scaledOffsetX, scaledOffsetY)
        frame:SetPoint(sourceAnchorPoint2, anchorFrame, targetAnchorPoint2, scaledOffsetX2, scaledOffsetY2)
        return true
    end

    frame:SetPoint(anchorPoint, anchorFrame, targetAnchorPoint, scaledOffsetX, scaledOffsetY)

    return true
end

function QUI_Anchoring:SnapTo(frame, anchorTarget, anchorPoint, offsetX, offsetY, options)
    if not frame or not anchorTarget then
        return false
    end

    options = options or {}
    offsetX = offsetX or 0
    offsetY = offsetY or 0

    local targetFrame = self:GetAnchorTarget(anchorTarget)
    if not targetFrame then
        if options.onFailure then
            options.onFailure("Anchor target not found: " .. tostring(anchorTarget))
        end
        return false
    end

    if options.checkVisible ~= false then
        if not targetFrame:IsShown() then
            if options.onFailure then
                local registered = self.anchorTargets and self.anchorTargets[anchorTarget]
                local displayName = registered and registered.options and registered.options.displayName or anchorTarget
                options.onFailure(displayName .. " not visible.")
            end
            return false
        end
    end

    if not anchorPoint then
        if anchorTarget == "screen" or anchorTarget == "disabled" or anchorTarget == "none" then
            anchorPoint = "CENTER"
        else
            anchorPoint = "BOTTOMLEFT"
        end
    end

    local positionOptions = {
        targetAnchorPoint = options.targetAnchorPoint,
    }
    local success = self:PositionFrame(frame, anchorTarget, anchorPoint, offsetX, offsetY, nil, positionOptions)

    if success and frame._quiReRegisterStateDriver then
        C_Timer.After(0, function()
            if frame and frame._quiReRegisterStateDriver then
                frame._quiReRegisterStateDriver()
            end
        end)
    end

    if success and options.onSuccess then
        options.onSuccess()
    end

    return success
end

local anchoredFramesCombatFrame = CreateFrame("Frame")
anchoredFramesCombatFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
anchoredFramesCombatFrame:SetScript("OnEvent", function()
    local hasHiddenWork = QUI_Anchoring and QUI_Anchoring.HiddenFramesNeedPass
        and QUI_Anchoring:HiddenFramesNeedPass()
    local hasManagedWork = QUI_Anchoring and QUI_Anchoring.HasPendingManagedReparentWork
        and QUI_Anchoring:HasPendingManagedReparentWork()
    if not pendingAnchoredFrameUpdateAfterCombat
        and next(pendingCombatConsumerOps) == nil
        and not hasManagedWork
        and not hasHiddenWork then return end

    local runFullApply = pendingAnchoredFrameUpdateAfterCombat or hasManagedWork
    pendingAnchoredFrameUpdateAfterCombat = false
    if QUI_Anchoring then
        QUI_Anchoring._combatRegenTimerInFlight = true
    end
    C_Timer.After(0.05, function()
        if InCombatLockdown() then
            if QUI_Anchoring then
                QUI_Anchoring._combatRegenTimerInFlight = false
            end
            if runFullApply then
                pendingAnchoredFrameUpdateAfterCombat = true
            end
            return
        end
        -- By now a module that only shows its frame in combat has hidden it again, which leaves nothing to do.
        if hasHiddenWork and not runFullApply then
            runFullApply = QUI_Anchoring:HiddenFramesNeedPass()
        end
        if runFullApply and QUI_Anchoring then
            pendingAnchoredFrameUpdateAfterCombat = false
            local applyOK, status = ns.SafeCallMethod("best-effort-style", QUI_Anchoring, "ApplyAllFrameAnchors",
                false, drainPendingCombatConsumerOps)
            QUI_Anchoring._combatRegenTimerInFlight = false
            if not applyOK then
                pendingAnchoredFrameUpdateAfterCombat = true
                return
            end
            if status == "skipped" then
                drainPendingCombatConsumerOps()
            end
            return
        end
        if QUI_Anchoring then
            QUI_Anchoring._combatRegenTimerInFlight = false
        end
        drainPendingCombatConsumerOps()
    end)
end)

local layoutUpdateFrame = CreateFrame("Frame")
layoutUpdateFrame:RegisterEvent("EDIT_MODE_LAYOUTS_UPDATED")
local _layoutUpdatePending = false
layoutUpdateFrame:SetScript("OnEvent", function()
    if _layoutUpdatePending then return end
    _layoutUpdatePending = true
    C_Timer.After(0.3, function()
        _layoutUpdatePending = false
        if InCombatLockdown() then
            pendingAnchoredFrameUpdateAfterCombat = true
            return
        end
        if not nsHelpers.IsEditModeActive() then
            if QUI_Anchoring then
                QUI_Anchoring:ApplyAllFrameAnchors()
            end
            local RefreshUnitFrames = _G.QUI_RefreshUnitFrames
            if RefreshUnitFrames then ns.SafeCall("bulkhead", RefreshUnitFrames) end
        end
    end)
end)

local HasFrameResolverForKey
local ResolveApplyFrameForKey
local HasLiveCanonicalCustomTrackerFrame
local IsSupersededLegacyCustomTrackerKey
local ResolveActiveAnchorKey

local _anchorGuardedFrames = {}
local _setPointGuardedFrames = {}
local _anchorGuardKeyByFrame = {}
-- None of them keeps a frame that its module has thrown away.
for _, byFrame in ipairs({ _anchorGuardedFrames, _setPointGuardedFrames, _anchorGuardKeyByFrame }) do
    setmetatable(byFrame, { __mode = "k" })
end

local DYNAMIC_REANCHOR_KEYS = { buffFrame = true, debuffFrame = true }

local function ResolveActiveGuardKey(frame, fallbackKey, anchoringDB)
    local activeKey = (QUI_Anchoring and QUI_Anchoring.layoutOwnedFrames and QUI_Anchoring.layoutOwnedFrames[frame])
        or _anchorGuardKeyByFrame[frame]
        or fallbackKey
    if type(activeKey) == "string" and type(anchoringDB) == "table" then
        if #activeKey > 14 and activeKey:byte(1) == 99 and activeKey:sub(1, 14) == "customTracker:" then
            local migratedKey = "cdmCustom_customBar_" .. activeKey:sub(15)
            if type(anchoringDB[migratedKey]) == "table" and HasFrameResolverForKey(migratedKey) then
                if not HasLiveCanonicalCustomTrackerFrame then return migratedKey end
                -- A legacy frame next to a canonical one of its own keeps the legacy place.
                local _, canonFrame = HasLiveCanonicalCustomTrackerFrame(migratedKey)
                if canonFrame == frame then return migratedKey end
            end
        elseif #activeKey > 20 and activeKey:byte(1) == 99 and activeKey:sub(1, 20) == "cdmCustom_customBar_"
            and (type(anchoringDB[activeKey]) ~= "table"
                or (HasLiveCanonicalCustomTrackerFrame and not HasLiveCanonicalCustomTrackerFrame(activeKey)))
        then
            local legacyKey = "customTracker:" .. activeKey:sub(21)
            if type(anchoringDB[legacyKey]) == "table" then
                return legacyKey
            end
        end
    end
    return activeKey
end

-- failures[key]: how often the frame of key could not be placed outside of combat since it was moved. Both
-- combat end handlers try, so the limit is reached after 8 fights.
local legacyTrackerGuard = { failures = {}, MAX_FAILURES = 16 }

-- See hiddenByParent.IsForeign. Until that is there no module has claimed anything.
function QUI_Anchoring._IsForeign() return false end

-- Puts a legacy tracker frame with a canonical entry next to it back. No pass applies that key, so what
-- the apply could not settle is tried again after the next fight, for as long as the entry is saved.
-- Only the apply itself can tell: its resolvers may answer something else when they are asked again.
-- It says false, or raises, when the frame could not be placed. That may never work, so the tries are
-- numbered. A secret answer passes, and is waited for.
function legacyTrackerGuard.Reapply(key)
    local ok, isSettled = ns.SafeCall("bulkhead", _G.QUI_ApplyFrameAnchor, key)
    if ok and isSettled then return end
    if (not ok or isSettled == false) and not InCombatLockdown() then
        local failures = legacyTrackerGuard.failures
        failures[key] = (failures[key] or 0) + 1
        if failures[key] >= legacyTrackerGuard.MAX_FAILURES or QUI_Anchoring._HasGivenUp(key, "place") then return end
    end
    local profile = QUICore.db and QUICore.db.profile
    if GetSavedFrameAnchorSettings(profile and profile.frameAnchoring, key) then
        latchCombatConsumerOp(key, "guard", legacyTrackerGuard.Reapply)
    end
end

-- Puts a frame that something else moved back in its place.
local function ReapplyGuardedFrame(frame, key)
    local anchoringDB = QUICore.db and QUICore.db.profile
        and QUICore.db.profile.frameAnchoring
    local activeKey = ResolveActiveGuardKey(frame, key, anchoringDB)
    -- It was moved by the module that has claimed its key, or the frame by way of another one.
    if QUI_Anchoring.claimedAnchorKeys[activeKey] or QUI_Anchoring._IsForeign(activeKey, frame) then return end
    local settings = GetSavedFrameAnchorSettings(anchoringDB, activeKey)
    if not settings then return end
    local inCombat = InCombatLockdown()
    if inCombat then
        -- This runs in the frame after that. By now another frame may have taken its place, and nobody places this one.
        local ok, current = ns.SafeCall("best-effort-style", legacyTrackerGuard.FrameOf, activeKey)
        if ok and current and current ~= frame then return end
        pendingAnchoredFrameUpdateAfterCombat = true
    end
    -- The regen pass leaves out a legacy key when its canonical twin is live by then, whatever the
    -- canonical resolver answers now.
    if type(activeKey) == "string" and activeKey:sub(1, 14) == "customTracker:"
        and type(anchoringDB["cdmCustom_customBar_" .. activeKey:sub(15)]) == "table"
    then
        legacyTrackerGuard.failures[activeKey] = nil
        if inCombat then
            latchCombatConsumerOp(activeKey, "guard", legacyTrackerGuard.Reapply)
        else
            legacyTrackerGuard.Reapply(activeKey)
        end
        return
    end
    if inCombat then
        QUI_Anchoring._NoteUnplaced(activeKey, "place")
    else
        QUI_Anchoring:ApplyFrameAnchor(activeKey, settings)
    end
end

-- Something has moved frame. It is put back in the next frame, unless an apply has done so by then.
function legacyTrackerGuard.NoteMove(frame, key)
    local moves = QUI_Anchoring._guardMoves
    moves[frame] = true
    C_Timer.After(0, function()
        if not moves[frame] then return end
        moves[frame] = false
        ReapplyGuardedFrame(frame, key)
    end)
end

local function InstallAnchorGuard(frame, key)
    if (ns.Helpers and ns.Helpers.IsSecretValue and ns.Helpers.IsSecretValue(frame)) or not frame then
        return -- @secret-policy: reject-secret-value
    end
    if key == "chatFrame1" then return end
    _anchorGuardKeyByFrame[frame] = key
    if _anchorGuardedFrames[frame] then return end
    if key == "equipmentDurability" then
        _anchorGuardedFrames[frame] = true
        local function ReapplyDurabilityAnchor()
            if _editModeReapplyGuard then return end
            if _G.QUI_IsLayoutModeActive and _G.QUI_IsLayoutModeActive() then return end
            local anchoringDB = QUICore.db and QUICore.db.profile
                and QUICore.db.profile.frameAnchoring
            local activeKey = ResolveActiveGuardKey(frame, key, anchoringDB)
            local settings = GetSavedFrameAnchorSettings(anchoringDB, activeKey)
            if settings then
                ns.SafeCall("best-effort-style", QUI_Anchoring.ApplyFrameAnchor, QUI_Anchoring, activeKey, settings)
            end
        end
        hooksecurefunc(frame, "SetPoint", ReapplyDurabilityAnchor)
        if frame.ApplySystemAnchor then
            hooksecurefunc(frame, "ApplySystemAnchor", ReapplyDurabilityAnchor)
        end
        return
    end
    if not frame.ApplySystemAnchor then
        if DYNAMIC_REANCHOR_KEYS[key] then return end
        if _setPointGuardedFrames[frame] then return end
        _setPointGuardedFrames[frame] = true
        hooksecurefunc(frame, "SetPoint", function()
            if _editModeReapplyGuard then return end
            if _G.QUI_IsLayoutModeActive and _G.QUI_IsLayoutModeActive() then return end
            legacyTrackerGuard.NoteMove(frame, key)
        end)
        return
    end
    _anchorGuardedFrames[frame] = true
    hooksecurefunc(frame, "ApplySystemAnchor", function()
        if _editModeReapplyGuard then return end
        legacyTrackerGuard.NoteMove(frame, key)
    end)
end

function QUI_Anchoring._NeedsAnchorGuard(frame, key)
    if key == "chatFrame1" then return false end
    return _anchorGuardKeyByFrame[frame] ~= key
        or (not _anchorGuardedFrames[frame] and (frame.ApplySystemAnchor ~= nil or not _setPointGuardedFrames[frame]))
end

-- For a legacy tracker key that no pass applies as its canonical twin took over. A frame of its own is
-- guarded all the same, unless another key owns that one.
function legacyTrackerGuard.InstallResolved(key, resolver)
    local frame = resolver()
    local isSec = ActiveSecretPred()
    if isSec and isSec(frame) then return end -- @secret-policy: reject-secret-value
    if type(frame) == "table" and not frame.GetObjectType then
        frame = frame[1]
        if isSec and isSec(frame) then return end -- @secret-policy: reject-secret-value
    end
    if (QUI_Anchoring.layoutOwnedFrames[frame] or key) == key and not QUI_Anchoring._IsForeign(key, frame) then
        InstallAnchorGuard(frame, key)
    end
end

function legacyTrackerGuard.Install(key)
    local resolver = _anchorGraph.frameResolversRef[key]
    if resolver then
        ns.SafeCall("best-effort-style", legacyTrackerGuard.InstallResolved, key, resolver)
    end
end

-- parents: has an entry for every key with a place in the graph, which are all that have a resolver but
-- the legacy tracker keys left out. visited: the keys a subtree pass went through, nil for a full pass.
function legacyTrackerGuard.InstallKeys(keys, anchoringDB, parents, visited)
    for i = 1, #keys do
        local key = keys[i]
        if parents[key] == nil and type(anchoringDB[key]) == "table" and (not visited or visited[key] ~= nil) then
            legacyTrackerGuard.Install(key)
        end
    end
end

function legacyTrackerGuard.InstallAll(anchoringDB, parents, visited)
    QUI_Anchoring._WithKeys(anchoringDB, legacyTrackerGuard.InstallKeys, anchoringDB, parents, visited)
end

-- The frame of key that its guard goes on, nil for none. owned: that frame or its list when it is known already. Raises
-- when a resolver does.
function legacyTrackerGuard.FrameOf(key, owned)
    local frame = owned
    if not frame then
        if key == "bossFrames" then
            frame = _anchorGraph.frameResolversRef[key](true)
        else
            frame = ResolveApplyFrameForKey(key)
        end
    end
    local isSec = ActiveSecretPred()
    if isSec and isSec(frame) then return nil end -- @secret-policy: reject-secret-value
    if type(frame) == "table" and not frame.GetObjectType then
        frame = frame[1]
        if isSec and isSec(frame) then return nil end -- @secret-policy: reject-secret-value
    end
    if frame and QUI_Anchoring._IsForeign(key, frame) then return nil end
    return frame
end

-- A module that has claimed key sees to its frame itself, and its resolver may not be up to an answer right now.
function legacyTrackerGuard.InstallFor(key, owned)
    if QUI_Anchoring.claimedAnchorKeys[key] or not (owned or HasFrameResolverForKey(key)) then return end
    local ok, frame = ns.SafeCall("best-effort-style", legacyTrackerGuard.FrameOf, key, owned)
    if ok and frame and QUI_Anchoring._NeedsAnchorGuard(frame, key) then
        InstallAnchorGuard(frame, key)
    end
end

function legacyTrackerGuard.InstallSaved(keys, anchoringDB)
    for i = 1, #keys do
        local key = keys[i]
        if type(anchoringDB[key]) == "table" then
            if type(key) == "string" and #key > 14 and strbyte(key, 1) == 99
                and IsSupersededLegacyCustomTrackerKey(key, anchoringDB)
            then
                legacyTrackerGuard.Install(key)
            else
                legacyTrackerGuard.InstallFor(key)
            end
        end
    end
end

local function InstallAllAnchorGuards()
    local anchoringDB = QUICore.db and QUICore.db.profile
        and QUICore.db.profile.frameAnchoring
    if not anchoringDB then return end
    QUI_Anchoring._WithKeys(anchoringDB, legacyTrackerGuard.InstallSaved, anchoringDB)
end

-- keys: a list for the pass that is running, empty before and after that. Any look at a frame may run another pass, and that
-- one starts over with who owns what.
local function InstallOwnedAnchorGuards(keys)
    local isSec = ActiveSecretPred()
    for key in pairs(QUI_Anchoring._ownedFrameByKey) do keys[#keys + 1] = key end
    for i = 1, #keys do
        local key = keys[i]
        local frame = QUI_Anchoring._ownedFrameByKey[key]
        if isSec and isSec(frame) then
            frame = nil
        elseif type(frame) == "table" and not frame.GetObjectType then
            frame = frame[1]
            if isSec and isSec(frame) then
                frame = nil
            end
        end
        if frame and QUI_Anchoring._NeedsAnchorGuard(frame, key) then
            InstallAnchorGuard(frame, key)
        end
    end
end

if EditModeManagerFrame then
    hooksecurefunc(EditModeManagerFrame, "ExitEditMode", function()
        C_Timer.After(0, function()
            if InCombatLockdown() then
                pendingAnchoredFrameUpdateAfterCombat = true
                return
            end
            InstallAllAnchorGuards()
            if QUI_Anchoring then
                QUI_Anchoring:ApplyAllFrameAnchors()
            end
            local RefreshUnitFrames = _G.QUI_RefreshUnitFrames
            if RefreshUnitFrames then ns.SafeCall("bulkhead", RefreshUnitFrames) end
        end)
    end)
end

local anchorGuardInitFrame = CreateFrame("Frame")
anchorGuardInitFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
anchorGuardInitFrame:SetScript("OnEvent", function(f)
    f:UnregisterAllEvents()
    C_Timer.After(1, InstallAllAnchorGuards)
end)

local DebouncedReapplyOverrides
local ComputeAnchorApplyOrder
local function IsModuleDisabled(dbKey, enabledField)
    local profile = QUI and QUI.db and QUI.db.profile
    if not profile then return false end
    local db = profile[dbKey]
    if not db then return false end
    return db[enabledField or "enabled"] == false
end

local function IsBlizzardElementDisabled(elementKey)
    local profile = QUI and QUI.db and QUI.db.profile
    local elements = profile and profile.blizzardFrames and profile.blizzardFrames.elements
    local db = elements and elements[elementKey]
    return db and db.enabled == false
end

local MANAGED_REPARENT_TARGETS = {
    { key = "objectiveTracker",    frameName = "ObjectiveTrackerFrame",            holderName = "QUI_ObjectiveTrackerHolder"    },
    { key = "topCenterWidgets",    frameName = "UIWidgetTopCenterContainerFrame",  holderName = "QUI_TopCenterWidgetsHolder"    },
    { key = "belowMinimapWidgets", frameName = "UIWidgetBelowMinimapContainerFrame", holderName = "QUI_BelowMinimapWidgetsHolder" },
}

local managedReparentState = {}

local function MirrorHolderSize(key)
    local state = managedReparentState[key]
    if not state or not state.holder or not state.frame then return end
    local frame = state.frame
    local w = (frame.GetWidth  and frame:GetWidth())  or 0
    local h = (frame.GetHeight and frame:GetHeight()) or 0
    if key == "objectiveTracker" then
        local settings = QUICore and QUICore.db and QUICore.db.profile and QUICore.db.profile.general
        w = settings and settings.objectiveTrackerWidth or 260
        h = settings and settings.objectiveTrackerHeight or 600
    end
    if type(w) ~= "number" or w < 1 then w = 1 end
    if type(h) ~= "number" or h < 1 then h = 1 end
    -- Any look at the frame may have run code of others, so this comes last.
    if InCombatLockdown() and nsHelpers.FrameMutationRestricted(state.holder) then
        state.reanchorAfterCombat = true
        return
    end
    state.holder:SetSize(w, h)
end

ns.SyncManagedHolderSize = MirrorHolderSize

-- Whether the fight allows a write to the frame of state, and to its holder as well when needsHolder is set. Otherwise that
-- is done after it. Any of these writes may run code of others, so this is asked right before every one of them.
function QUI_Anchoring._CanReanchor(state, needsHolder)
    if not InCombatLockdown() then return true end
    -- Whoever is asked about the holder may change the answer about the frame.
    if not nsHelpers.FrameMutationRestricted(state.frame)
        and not (needsHolder and (nsHelpers.FrameMutationRestricted(state.holder) or nsHelpers.FrameMutationRestricted(state.frame)))
    then
        return true
    end
    state.reanchorAfterCombat = true
    return false
end

local function ReanchorFrameToHolder(key)
    local state = managedReparentState[key]
    if not state or not state.holder or not state.frame then return end
    local frame = state.frame
    local currentParent = frame.GetParent and frame:GetParent()
    local restoreParent = key == "objectiveTracker" and currentParent ~= state.holder
    -- UIPanel layout can reset an unprotected tracker when opening Spellbook
    -- in combat. Repair that point before the native SetPoint call returns.
    if not QUI_Anchoring._CanReanchor(state, restoreParent) then return end
    state.reanchorAfterCombat = nil
    state.hookingSetPoint = true
    if key == "objectiveTracker" then
        frame.ignoreFramePositionManager = true
        local managedParent = frame.GetManagedFrameContainer and frame:GetManagedFrameContainer() or currentParent
        if InCombatLockdown() then
            if managedParent and managedParent.RemoveManagedFrame then
                state.reanchorAfterCombat = true
            end
        else
            ns.SafeCallMethodIfPresent("best-effort-style", managedParent, "RemoveManagedFrame", frame)
        end
        if state.stopMoving and QUI_Anchoring._CanReanchor(state) then
            ns.SafeCallMethodIfPresent("best-effort-style", frame, "StopMovingOrSizing")
            state.stopMoving = nil
        end
        if restoreParent and QUI_Anchoring._CanReanchor(state, true) then
            state.hookingSetParent = true
            ns.SafeCallMethod("best-effort-style", frame, "SetParent", state.holder)
            state.hookingSetParent = false
        end
    end
    if QUI_Anchoring._CanReanchor(state) then
        ns.SafeCallMethod("best-effort-style", frame, "ClearAllPoints")
        if QUI_Anchoring._CanReanchor(state) then
            ns.SafeCallMethod("best-effort-style", frame, "SetPoint", "TOPLEFT", state.holder, "TOPLEFT", 0, 0)
        end
    end
    state.hookingSetPoint = false
    MirrorHolderSize(key)
end

local function QueueManagedReanchor(key)
    local state = managedReparentState[key]
    if not state or state.pendingReanchor then return end
    state.pendingReanchor = true
    C_Timer.After(0, function()
        state.pendingReanchor = false
        ReanchorFrameToHolder(key)
    end)
end

-- Gives a new holder the strata and the size of its frame, and a place, as far as the fight allows that.
function QUI_Anchoring._SeedHolder(state)
    local frame, holder = state.frame, state.holder
    if not state.needsSeed then return end
    local strata = frame.GetFrameStrata and frame:GetFrameStrata() or "MEDIUM"
    local seedW = (frame.GetWidth  and frame:GetWidth())  or 0
    local seedH = (frame.GetHeight and frame:GetHeight()) or 0
    if type(seedW) ~= "number" or seedW < 1 then seedW = 200 end
    if type(seedH) ~= "number" or seedH < 1 then seedH = 200 end
    if not QUI_Anchoring._CanReanchor(state, true) then return end
    holder:SetFrameStrata(strata)
    if not QUI_Anchoring._CanReanchor(state, true) then return end
    holder:SetSize(seedW, seedH)
    if not QUI_Anchoring._CanReanchor(state, true) then return end
    holder:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
    state.needsSeed = nil
end

-- Any of its writes may run code of others and have a fight start. What that does not allow any more is left for after it:
-- the frame does not count as installed until then.
local function InstallManagedReparent(def)
    local state = managedReparentState[def.key]
    if state and state.installed then return state.holder end
    if InCombatLockdown() then return nil end

    local frame = _G[def.frameName]
    if not frame then return nil end

    state = state or {}
    managedReparentState[def.key] = state
    state.key   = def.key
    state.frame = frame

    local holder = state.holder or _G[def.holderName]
    if not holder then
        holder = CreateFrame("Frame", def.holderName, UIParent)
        state.needsSeed = true
    end
    state.holder = holder
    QUI_Anchoring._SeedHolder(state)

    -- reparenting. Otherwise the container's showingFrames array still holds
    local currentParent = frame.GetParent and frame:GetParent() or nil
    if InCombatLockdown() then
        state.reanchorAfterCombat = true
        return nil
    end
    ns.SafeCallMethodIfPresent("best-effort-style", currentParent, "RemoveManagedFrame", frame)
    frame.ignoreFramePositionManager = true

    if not QUI_Anchoring._CanReanchor(state, true) then return nil end
    state.hookingSetParent = true
    ns.SafeCallMethod("best-effort-style", frame, "SetParent", holder)
    state.hookingSetParent = false

    ReanchorFrameToHolder(def.key)

    if def.key ~= "objectiveTracker" and frame.HookScript and not state.sizeHooked then
        state.sizeHooked = true
        frame:HookScript("OnSizeChanged", function()
            MirrorHolderSize(def.key)
        end)
    end

    if not state.setPointHooked then
        state.setPointHooked = true
        local function RestoreManagedAnchor()
            if state.hookingSetPoint then return end
            if def.key == "objectiveTracker" then
                -- Restore before the native call returns so panel layout never
                -- renders a tracker at the temporary Blizzard anchor.
                ReanchorFrameToHolder(def.key)
            else
                QueueManagedReanchor(def.key)
            end
        end
        hooksecurefunc(frame, "SetPoint", RestoreManagedAnchor)
        if def.key == "objectiveTracker" then
            for _, method in ipairs({ "SetPointBase", "SetAllPoints", "ClearAllPoints", "ClearAllPointsBase", "ApplySystemAnchor" }) do
                if frame[method] then hooksecurefunc(frame, method, RestoreManagedAnchor) end
            end
            if frame.StartMoving then
                hooksecurefunc(frame, "StartMoving", function()
                    state.stopMoving = true
                    RestoreManagedAnchor()
                end)
            end
        end
    end

    if not state.setParentHooked then
        state.setParentHooked = true
        hooksecurefunc(frame, "SetParent", function(self, newParent)
            if state.hookingSetParent then return end
            if newParent == state.holder then return end
            if def.key == "objectiveTracker" then
                ReanchorFrameToHolder(def.key)
                return
            end
            C_Timer.After(0, function()
                if InCombatLockdown() then return end
                if state.frame:GetParent() == state.holder then return end
                state.hookingSetParent = true
                ns.SafeCallMethod("best-effort-style", state.frame, "SetParent", state.holder)
                state.hookingSetParent = false
                QueueManagedReanchor(def.key)
            end)
        end)
    end

    state.installed = true
    return holder
end

local function EnsureAllManagedReparents()
    if InCombatLockdown() then return end
    local installedAny = false
    for _, def in ipairs(MANAGED_REPARENT_TARGETS) do
        local wasInstalled = managedReparentState[def.key] and managedReparentState[def.key].installed
        if InstallManagedReparent(def) and not wasInstalled then
            installedAny = true
        end
    end
    if installedAny and QUI_Anchoring and QUI_Anchoring.ApplyAllFrameAnchors then
        C_Timer.After(0, function()
            if InCombatLockdown() then
                pendingAnchoredFrameUpdateAfterCombat = true
                return
            end
            ns.SafeCallMethod("best-effort-style", QUI_Anchoring, "ApplyAllFrameAnchors")
        end)
    end
end

local managedReparentInitFrame = CreateFrame("Frame")
managedReparentInitFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
managedReparentInitFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
managedReparentInitFrame:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_REGEN_ENABLED" then
        EnsureAllManagedReparents()
        local reanchoredAny = false
        for _, def in ipairs(MANAGED_REPARENT_TARGETS) do
            local state = managedReparentState[def.key]
            if state and state.reanchorAfterCombat then
                reanchoredAny = true
                ReanchorFrameToHolder(def.key)
            end
        end
        if reanchoredAny then
            pendingAnchoredFrameUpdateAfterCombat = true
        end
        return
    end
    C_Timer.After(0.5, EnsureAllManagedReparents)
end)

local FRAME_RESOLVERS = {
    cdmEssential = function() return _G.QUI_GetCDMViewerFrame and _G.QUI_GetCDMViewerFrame("essential") end,
    cdmUtility = function() return _G.QUI_GetCDMViewerFrame and _G.QUI_GetCDMViewerFrame("utility") end,
    buffIcon = function() return _G.QUI_GetCDMViewerFrame and _G.QUI_GetCDMViewerFrame("buffIcon") end,
    buffBar = function() return _G.QUI_GetCDMViewerFrame and _G.QUI_GetCDMViewerFrame("buffBar") end,
    rotationAssistIcon = function()
        local frame = _G.QUI_RotationAssistIcon
        if frame then
            return frame
        end

        if _G.QUI and _G.QUI.RotationAssistIcon and _G.QUI.RotationAssistIcon.GetFrame then
            frame = _G.QUI.RotationAssistIcon.GetFrame()
            if frame then
                return frame
            end
        end

        if not InCombatLockdown() and _G.QUI_RefreshRotationAssistIcon then
            _G.QUI_RefreshRotationAssistIcon()
            return _G.QUI_RotationAssistIcon
        end

        return nil
    end,
    primaryPower = function()
        if QUICore and QUICore.GetSwapAwareBarFor then
            local f = QUICore:GetSwapAwareBarFor("primaryPower")
            if f then return f end
        end
        return QUICore and QUICore.powerBar
    end,
    secondaryPower = function()
        if QUICore and QUICore.GetSwapAwareBarFor then
            local f = QUICore:GetSwapAwareBarFor("secondaryPower")
            if f then return f end
        end
        return QUICore and QUICore.secondaryPowerBar
    end,
    playerFrame = function() return ns.QUI_UnitFrames and ns.QUI_UnitFrames.frames and ns.QUI_UnitFrames.frames.player end,
    targetFrame = function() return ns.QUI_UnitFrames and ns.QUI_UnitFrames.frames and ns.QUI_UnitFrames.frames.target end,
    totFrame = function() return ns.QUI_UnitFrames and ns.QUI_UnitFrames.frames and ns.QUI_UnitFrames.frames.targettarget end,
    focusFrame = function() return ns.QUI_UnitFrames and ns.QUI_UnitFrames.frames and ns.QUI_UnitFrames.frames.focus end,
    petFrame = function() return ns.QUI_UnitFrames and ns.QUI_UnitFrames.frames and ns.QUI_UnitFrames.frames.pet end,
    bossFrames = (function()
        local BOSS_KEYS = { "boss1", "boss2", "boss3", "boss4", "boss5" }
        local NONE = {}
        local known = NONE
        -- Answers with the same list for as long as the frames in it are the same. Callers hold on to a
        -- list, so other frames get a new one. isLook: for a caller that goes by the first frame, or has no use
        -- for a list with a secret. Instead of such a list it gets the first frame, and true.
        return function(isLook)
            local unitFrames = ns.QUI_UnitFrames and ns.QUI_UnitFrames.frames
            if not unitFrames then
                known = NONE
                return nil
            end
            local isSec = nsHelpers and nsHelpers.IsSecretValue
            local count, isKnown, hasSecret, first = 0, true, false, nil
            for i = 1, #BOSS_KEYS do
                local f = unitFrames[BOSS_KEYS[i]]
                if isSec and isSec(f) then
                    count, hasSecret = count + 1, true
                    if count == 1 then first = f end -- @secret-policy: reject-secret-value (validated by caller)
                elseif f then
                    count = count + 1
                    if count == 1 then first = f end
                    isKnown = isKnown and known[count] == f
                end
            end
            -- Frames that are gone are not held on to.
            if not isKnown or #known ~= count then known = NONE end
            if count == 0 then return nil end
            if known ~= NONE and not hasSecret then return known end
            if isLook and hasSecret then return first, true end
            local frames = {}
            for i = 1, #BOSS_KEYS do
                local f = unitFrames[BOSS_KEYS[i]]
                if (isSec and isSec(f)) or f then
                    frames[#frames + 1] = f -- @secret-policy: reject-secret-value (validated by caller)
                end
            end
            -- A secret must not be compared, so a list with one is not kept.
            if not hasSecret then known = frames end
            return frames
        end
    end)(),
    playerCastbar = function() return ns.QUI_Castbar and ns.QUI_Castbar.castbars and ns.QUI_Castbar.castbars["player"] end,
    targetCastbar = function() return ns.QUI_Castbar and ns.QUI_Castbar.castbars and ns.QUI_Castbar.castbars["target"] end,
    focusCastbar = function() return ns.QUI_Castbar and ns.QUI_Castbar.castbars and ns.QUI_Castbar.castbars["focus"] end,
    petCastbar = function() return ns.QUI_Castbar and ns.QUI_Castbar.castbars and ns.QUI_Castbar.castbars["pet"] end,
    totCastbar = function() return ns.QUI_Castbar and ns.QUI_Castbar.castbars and ns.QUI_Castbar.castbars["targettarget"] end,
    bar1 = function()
        local owned = ns.ActionBarsOwned and ns.ActionBarsOwned.containers and ns.ActionBarsOwned.containers["bar1"]
        if owned then return owned end
        return nil
    end,
    bar2 = function()
        local owned = ns.ActionBarsOwned and ns.ActionBarsOwned.containers and ns.ActionBarsOwned.containers["bar2"]
        if owned then return owned end
        return nil
    end,
    bar3 = function()
        local owned = ns.ActionBarsOwned and ns.ActionBarsOwned.containers and ns.ActionBarsOwned.containers["bar3"]
        if owned then return owned end
        return nil
    end,
    bar4 = function()
        local owned = ns.ActionBarsOwned and ns.ActionBarsOwned.containers and ns.ActionBarsOwned.containers["bar4"]
        if owned then return owned end
        return nil
    end,
    bar5 = function()
        local owned = ns.ActionBarsOwned and ns.ActionBarsOwned.containers and ns.ActionBarsOwned.containers["bar5"]
        if owned then return owned end
        return nil
    end,
    bar6 = function()
        local owned = ns.ActionBarsOwned and ns.ActionBarsOwned.containers and ns.ActionBarsOwned.containers["bar6"]
        if owned then return owned end
        return nil
    end,
    bar7 = function()
        local owned = ns.ActionBarsOwned and ns.ActionBarsOwned.containers and ns.ActionBarsOwned.containers["bar7"]
        if owned then return owned end
        return nil
    end,
    bar8 = function()
        local owned = ns.ActionBarsOwned and ns.ActionBarsOwned.containers and ns.ActionBarsOwned.containers["bar8"]
        if owned then return owned end
        return nil
    end,
    petBar = function()
        local owned = ns.ActionBarsOwned and ns.ActionBarsOwned.containers and ns.ActionBarsOwned.containers["pet"]
        if owned then return owned end
        return nil
    end,
    stanceBar = function()
        local owned = ns.ActionBarsOwned and ns.ActionBarsOwned.containers and ns.ActionBarsOwned.containers["stance"]
        if owned then return owned end
        return nil
    end,
    microMenu = function()
        local owned = ns.ActionBarsOwned and ns.ActionBarsOwned.containers and ns.ActionBarsOwned.containers["microbar"]
        if owned then return owned end
        return nil
    end,
    bagBar = function()
        local owned = ns.ActionBarsOwned and ns.ActionBarsOwned.containers and ns.ActionBarsOwned.containers["bags"]
        if owned then return owned end
        return nil
    end,
    extraActionButton = function()
        local owned = _G["QUI_extraActionButtonHolder"]
        if owned then return owned end
        if IsBlizzardElementDisabled("extraActionButton") then return nil end
        return _G["ExtraActionBarFrame"]
    end,
    zoneAbility = function()
        local owned = _G["QUI_zoneAbilityHolder"]
        if owned then return owned end
        if IsBlizzardElementDisabled("zoneAbility") then return nil end
        return _G["ZoneAbilityFrame"]
    end,
    leaveVehicle = function() return _G["MainMenuBarVehicleLeaveButton"] end,
    equipmentDurability = function() return _G["DurabilityFrame"] end,
    partyInterrupts = function() return _G.QUI_PartyInterrupts end,
    brezCounter = function() return _G["QUI_BrezCounter"] end,
    atonementCounter = function() return _G["QUI_AtonementCounter"] end,
    combatTimer = function() return _G["QUI_CombatTimer"] end,
    lustTimer = function() return _G["QUI_LustTimer"] end,
    rangeCheck = function() return _G["QUI_RangeCheckFrame"] end,
    actionTracker = function() return _G["QUI_ActionTracker"] end,
    xpTracker = function() return _G["QUI_XPTracker"] end,
    skyriding = function() return _G["QUI_Skyriding"] end,
    petWarning = function() return _G["QUI_PetWarningFrame"] end,
    focusCastAlert = function() return _G["QUI_FocusCastAlertFrame"] end,
    missingRaidBuffs = function() return _G["QUI_MissingRaidBuffs"] end,
    mplusTimer = function() return _G["QUI_MPlusTimerFrame"] end,
    preyTracker = function() return _G["QUI_PreyTracker"] end,
    incomingCasts = function() return _G["QUI_IncomingCasts"] end,
    crosshair = function() return _G["QUI_Crosshair"] end,
    totemBar = function()
        local owned = ns.QUI_TotemBar and ns.QUI_TotemBar.container
        if owned then return owned end
        if IsModuleDisabled("totemBar") then return nil end
        return _G["TotemFrame"]
    end,
    raidMarkersBar = function()
        return ns.QUI_RaidMarkersBar and ns.QUI_RaidMarkersBar.container
    end,
    readyCheck = function()
        if IsModuleDisabled("general", "skinReadyCheck") then return nil end
        return _G["ReadyCheckFrame"]
    end,
    bonusRollFrame = function() return _G["BonusRollFrame"] end,
    consumables = function() return _G["QUI_ConsumablesFrame"] end,
    alertAnchor = function() return _G["QUI_AlertFrameHolder"] end,
    toastAnchor = function() return _G["QUI_EventToastHolder"] end,
    bnetToastAnchor = function() return _G["QUI_BNetToastHolder"] end,
    tooltipAnchor = function() return _G["QUI_TooltipAnchor"] end,
    powerBarAlt = function() return _G["QUI_AltPowerBar"] end,
    lootFrame = function() return _G["QUI_LootFrame"] end,
    lootRollAnchor = function() return _G["QUI_LootRollAnchor"] end,
    partyKeystones = function() return _G["QUIKeyTrackerFrame"] end,
    partyFrames = function()
        local GFEM = ns.QUI_GroupFrameEditMode
        if GFEM then
            local active = GFEM:GetActiveFrame("party")
            if active then return active end
        end
        local GF = ns.QUI_GroupFrames
        if GF and GF.anchorFrames and GF.anchorFrames.party then
            return GF.anchorFrames.party
        end
        return GF and GF.headers and GF.headers.party
    end,
    raidFrames = function()
        local GFEM = ns.QUI_GroupFrameEditMode
        if GFEM then
            local active = GFEM:GetActiveFrame("raid")
            if active then return active end
        end
        local GF = ns.QUI_GroupFrames
        if GF and GF.anchorFrames and GF.anchorFrames.raid then
            return GF.anchorFrames.raid
        end
        return GF and GF.headers and GF.headers.raid
    end,
    minimap = function() return _G["QUI_MinimapAnchor"] or _G["Minimap"] end,
    datatextPanel = function() return _G["QUI_DatatextPanel"] end,
    objectiveTracker = function()
        MirrorHolderSize("objectiveTracker")
        local state = managedReparentState["objectiveTracker"]
        return state and state.holder or nil
    end,
    topCenterWidgets = function()
        local state = managedReparentState["topCenterWidgets"]
        return state and state.holder or nil
    end,
    belowMinimapWidgets = function()
        local state = managedReparentState["belowMinimapWidgets"]
        return state and state.holder or nil
    end,
    buffFrame = function()
        local owned = _G["QUI_BuffIconContainer"]
        if owned then return owned end
        if IsModuleDisabled("buffBorders", "enableBuffs") then return nil end
        return nil
    end,
    debuffFrame = function()
        local owned = _G["QUI_DebuffIconContainer"]
        if owned then return owned end
        if IsModuleDisabled("buffBorders", "enableDebuffs") then return nil end
        return nil
    end,
    chatFrame1 = function()
        if IsModuleDisabled("chat") then return nil end
        return _G["QUI_CustomChatFrame"]
    end,
    dandersParty = function()
        if ns.QUI_DandersFrames and ns.QUI_DandersFrames:IsAvailable() then
            local frames = ns.QUI_DandersFrames:GetContainerFrames("party")
            return frames and frames[1]
        end
    end,
    dandersRaid = function()
        if ns.QUI_DandersFrames and ns.QUI_DandersFrames:IsAvailable() then
            local frames = ns.QUI_DandersFrames:GetContainerFrames("raid")
            return frames and frames[1]
        end
    end,
    abilityTimelineTimeline = function()
        return _G["AbilityTimelineFrame"]
    end,
    abilityTimelineBigIcon = function()
        return _G["AbilityTimelineBigIconFrame"]
    end,
}
_anchorGraph.frameResolversRef = FRAME_RESOLVERS

-- Asks resolver, the one of key. A module that has claimed key sees to that itself, and may not be up to an answer right
-- now. Nobody else has to give up for that: the third result is true when it raises then, and that counts as a secret
-- everywhere. The resolver of any other key does raise. isLook, and the second result: see bossFrames
function QUI_Anchoring._AskResolver(key, resolver, isLook)
    if not QUI_Anchoring.claimedAnchorKeys[key] then
        local answer, hasSecret = resolver(isLook)
        return answer, hasSecret -- @secret-policy: reject-secret-value (validated by caller)
    end
    local ok, answer, hasSecret = ns.SafeCall("best-effort-style", resolver, isLook)
    if not ok then return nil, nil, true end
    return answer, hasSecret -- @secret-policy: reject-secret-value (validated by caller)
end

-- The frame that a module has registered for key, for when its resolver raises: that is the last anybody knows.
function QUI_Anchoring._LastKnownFrame(key)
    local registered = QUI_Anchoring.anchorTargets[key]
    local frame = registered and registered.frame
    local isSec = nsHelpers and nsHelpers.IsSecretValue
    if isSec and isSec(frame) then return nil end -- @secret-policy: reject-secret-value
    if type(frame) == "table" and not frame.GetObjectType then
        frame = frame[1]
        if isSec and isSec(frame) then return nil end -- @secret-policy: reject-secret-value
    end
    return frame
end

local CUSTOM_TRACKER_ANCHOR_PREFIX = "customTracker:"
local CUSTOM_TRACKER_ANCHOR_CATEGORY = "Cooldown Manager & Custom Tracker Bars"
local CUSTOM_TRACKER_ANCHOR_CATEGORY_ORDER = 90

local function GetCustomTrackerBarIDFromAnchorKey(key)
    if type(key) ~= "string" then return nil end
    if key:byte(1) ~= 99 or #key <= #CUSTOM_TRACKER_ANCHOR_PREFIX then
        return nil
    end
    if key:sub(1, #CUSTOM_TRACKER_ANCHOR_PREFIX) ~= CUSTOM_TRACKER_ANCHOR_PREFIX then
        return nil
    end
    return key:sub(#CUSTOM_TRACKER_ANCHOR_PREFIX + 1)
end

local function GetMigratedCustomTrackerKey(key)
    local barID = GetCustomTrackerBarIDFromAnchorKey(key)
    if not barID then
        return nil
    end
    return "cdmCustom_customBar_" .. tostring(barID)
end

-- The other saved key of a custom tracker, and whether `key` is the canonical one of the two.
local function GetTrackerTwinKey(key)
    if type(key) == "string" and #key > 20 and key:sub(1, 20) == "cdmCustom_customBar_" then
        return CUSTOM_TRACKER_ANCHOR_PREFIX .. key:sub(21), true
    end
    return GetMigratedCustomTrackerKey(key), false
end

local _applyAliasCtx = {
    depth = 0,
    active = 0,
    stack = {},
    frameStack = {},
    secretStack = {},
    dirty = {},
    selfStack = {},
    keyStack = {},
    settingsStack = {},
    forceStack = {},
}
_anchorGraph._applyAliasCtx = _applyAliasCtx
QUI_Anchoring._applyAliasCtx = _applyAliasCtx

-- Asks the canonical resolver of a custom tracker: whether it has a frame, that frame, and
-- whether the answer was secret. As in _AskResolver that is also what counts when it raises and a module has claimed it.
local function ProbeCanonicalFrame(migratedKey)
    local resolver = FRAME_RESOLVERS and FRAME_RESOLVERS[migratedKey]
    if not resolver then
        return false, nil, false
    end
    local ok, frame = ns.SafeCall("best-effort-style", resolver)
    if not ok then
        return false, nil, QUI_Anchoring.claimedAnchorKeys[migratedKey] == true
    end
    local isSec = ActiveSecretPred()
    if isSec and isSec(frame) then
        return false, nil, true -- @secret-policy: reject-secret-value
    end
    if type(frame) == "table" and not frame.GetObjectType then
        frame = frame[1]
        if isSec and isSec(frame) then
            return false, nil, true -- @secret-policy: reject-secret-value
        end
    end
    if not frame then
        return false, nil, false
    end
    return true, frame, false
end

-- Keeps what a tracker key resolved to for the rest of the open alias scope.
local function RememberScopeFrame(key, frame, isSecret)
    local aliasIdx = _applyAliasCtx.active
    if aliasIdx == 0 then return end
    local frames, secrets = _applyAliasCtx.frameStack[aliasIdx], _applyAliasCtx.secretStack[aliasIdx]
    if not frames then
        frames, secrets = {}, {}
        _applyAliasCtx.frameStack[aliasIdx], _applyAliasCtx.secretStack[aliasIdx] = frames, secrets
    end
    frames[key] = frame or false
    secrets[key] = isSecret == true
    _applyAliasCtx.dirty[aliasIdx] = true
end

-- ProbeCanonicalFrame for code that runs inside an apply: one scope asks each resolver once.
HasLiveCanonicalCustomTrackerFrame = function(migratedKey)
    local aliasIdx = _applyAliasCtx.active
    local frames = aliasIdx > 0 and _applyAliasCtx.frameStack[aliasIdx]
    local known
    if frames then known = frames[migratedKey] end
    if known ~= nil then
        return known ~= false, known or nil, _applyAliasCtx.secretStack[aliasIdx][migratedKey] == true
    end
    local alive, frame, isSecret = ProbeCanonicalFrame(migratedKey)
    RememberScopeFrame(migratedKey, frame, isSecret)
    return alive, frame, isSecret
end

-- Inside an alias scope the first answer of a tracker's canonical resolver is reused, so
-- one apply never sees the resolver go from live to secret halfway through.
local function OpenAliasScope()
    local d = _applyAliasCtx.depth + 1
    local prevActive = _applyAliasCtx.active
    _applyAliasCtx.depth = d
    _applyAliasCtx.active = d
    if not _applyAliasCtx.stack[d] then _applyAliasCtx.stack[d] = {} end
    return d, prevActive
end

local function ClearAliasScope(d)
    if not _applyAliasCtx.dirty[d] then return end
    wipe(_applyAliasCtx.stack[d])
    local frames, secrets = _applyAliasCtx.frameStack[d], _applyAliasCtx.secretStack[d]
    if frames then wipe(frames) end
    if secrets then wipe(secrets) end
    _applyAliasCtx.dirty[d] = false
end

local function CloseAliasScope(d, prevActive)
    ClearAliasScope(d)
    _applyAliasCtx.selfStack[d] = nil
    _applyAliasCtx.keyStack[d] = nil
    _applyAliasCtx.settingsStack[d] = nil
    _applyAliasCtx.forceStack[d] = nil
    _applyAliasCtx.active = prevActive
    _applyAliasCtx.depth = d - 1
end

IsSupersededLegacyCustomTrackerKey = function(key, anchoringDB)
    local migratedKey = GetMigratedCustomTrackerKey(key)
    if not migratedKey or type(anchoringDB) ~= "table" then
        return false
    end
    if type(anchoringDB[migratedKey]) ~= "table" then
        return false
    end
    local aliasIdx = _applyAliasCtx.active
    local activeAliases = aliasIdx > 0 and _applyAliasCtx.stack[aliasIdx] or nil
    if activeAliases and activeAliases[key] ~= nil then
        return activeAliases[key] == migratedKey
    end
    local alive = HasLiveCanonicalCustomTrackerFrame(migratedKey)
    return alive == true
end

ResolveActiveAnchorKey = function(key, anchoringDB)
    if type(key) ~= "string" or type(anchoringDB) ~= "table" then
        return key
    end
    local aliasIdx = _applyAliasCtx.active
    local activeAliases = aliasIdx > 0 and _applyAliasCtx.stack[aliasIdx] or nil
    if activeAliases and activeAliases[key] ~= nil then
        local chosen = activeAliases[key]
        local activeFrames = _applyAliasCtx.frameStack[aliasIdx]
        local cachedFrame = activeFrames and activeFrames[chosen]
        if cachedFrame ~= nil then
            local activeSecrets = _applyAliasCtx.secretStack[aliasIdx]
            return chosen, cachedFrame or nil, true, (activeSecrets and activeSecrets[chosen]) == true
        end
        return chosen
    end
    local migratedKey = GetMigratedCustomTrackerKey(key)
    if migratedKey and type(anchoringDB[migratedKey]) == "table" then
        local alive, frame, isSecret = HasLiveCanonicalCustomTrackerFrame(migratedKey)
        local chosen = alive and migratedKey or key
        if activeAliases then
            activeAliases[key] = chosen
            activeAliases[migratedKey] = chosen
            RememberScopeFrame(chosen, frame, isSecret)
        end
        if alive then
            return migratedKey, frame, true, false
        end
        return key, nil, true, isSecret
    end
    if #key > 20 and key:byte(1) == 99 and key:sub(1, 20) == "cdmCustom_customBar_" then
        local legacyKey = "customTracker:" .. key:sub(21)
        if type(anchoringDB[legacyKey]) == "table" then
            if type(anchoringDB[key]) ~= "table" then
                if activeAliases then
                    activeAliases[key] = legacyKey
                    activeAliases[legacyKey] = legacyKey
                    _applyAliasCtx.dirty[aliasIdx] = true
                end
                return legacyKey
            end
            local alive, frame, isSecret = HasLiveCanonicalCustomTrackerFrame(key)
            local chosen = alive and key or legacyKey
            if activeAliases then
                activeAliases[key] = chosen
                activeAliases[legacyKey] = chosen
                RememberScopeFrame(chosen, frame, isSecret)
            end
            if alive then
                return key, frame, true, false
            end
            return legacyKey, nil, true, isSecret
        end
    end
    return key
end

-- inApply: the caller holds an alias scope, so the canonical resolver is asked through it.
local function ResolveCustomTrackerFrameForKey(key, skipMigratedResolver, inApply)
    local barID = GetCustomTrackerBarIDFromAnchorKey(key)
    if not barID then
        return nil, false, false
    end

    local isSec = ActiveSecretPred()
    if not skipMigratedResolver then
        local probe = inApply and HasLiveCanonicalCustomTrackerFrame or ProbeCanonicalFrame
        local alive, frame, isSecret = probe("cdmCustom_customBar_" .. tostring(barID))
        if isSecret then
            return nil, false, true -- @secret-policy: reject-secret-value
        end
        if alive then
            return frame, true, false
        end
    end

    local trackerModule = QUICore and QUICore.CustomTrackers
    local activeBars = trackerModule and trackerModule.activeBars
    if activeBars then
        local activeBar = activeBars[barID]
        if isSec and isSec(activeBar) then
            return nil, false, true -- @secret-policy: reject-secret-value
        end
        if activeBar then
            return activeBar, false, false
        end
    end
    return nil, false, false
end

HasFrameResolverForKey = function(key)
    if FRAME_RESOLVERS[key] then
        return true
    end
    if type(key) == "string" and #key > 14 and strbyte(key, 1) == 99 then
        return GetCustomTrackerBarIDFromAnchorKey(key) ~= nil
    end
    return false
end

ResolveApplyFrameForKey = function(key, inApply)
    local isSec = nsHelpers and nsHelpers.IsSecretValue
    local resolver = FRAME_RESOLVERS[key]
    if resolver then
        local frame, _, hasFailed = QUI_Anchoring._AskResolver(key, resolver)
        if hasFailed or (isSec and isSec(frame)) then
            return nil, true, false -- @secret-policy: reject-secret-value
        end
        if type(frame) == "table" and not frame.GetObjectType then
            frame = frame[1]
            if isSec and isSec(frame) then
                return nil, true, false -- @secret-policy: reject-secret-value
            end
        end
        return frame, false, false
    end
    if type(key) == "string" and #key > 14 and strbyte(key, 1) == 99 then
        local customFrame, fromMigrated, customSecret = ResolveCustomTrackerFrameForKey(key, false, inApply)
        if customSecret or (isSec and isSec(customFrame)) then
            return nil, true, false -- @secret-policy: reject-secret-value
        end
        return customFrame, false, fromMigrated == true
    end
    return nil, false, false
end

local UNSAFE_BLIZZARD_MANAGED_OVERRIDES = {
}

local SELF_ANCHORED_FRAMES = {
    partyKeystones = true,
}

local FRAME_ANCHOR_INFO = {
    cdmEssential    = { displayName = "CDM Essential Viewer",  category = "Cooldown Manager & Custom Tracker Bars",  order = 1 },
    cdmUtility      = { displayName = "CDM Utility Viewer",    category = "Cooldown Manager & Custom Tracker Bars",  order = 2 },
    buffIcon        = { displayName = "CDM Buff Icons",        category = "Cooldown Manager & Custom Tracker Bars",  order = 3 },
    buffBar         = { displayName = "CDM Buff Bars",         category = "Cooldown Manager & Custom Tracker Bars",  order = 4 },
    rotationAssistIcon = { displayName = "CDM Rotation Assist Icon", category = "Cooldown Manager & Custom Tracker Bars", order = 5 },
    primaryPower    = { displayName = "Primary Power Bar",     category = "Resource Bars",     order = 1 },
    secondaryPower  = { displayName = "Secondary Power Bar",   category = "Resource Bars",     order = 2 },
    playerFrame     = { displayName = "Player Frame",          category = "Unit Frames",       order = 1 },
    targetFrame     = { displayName = "Target Frame",          category = "Unit Frames",       order = 2 },
    totFrame        = { displayName = "Target of Target",      category = "Unit Frames",       order = 3 },
    focusFrame      = { displayName = "Focus Frame",           category = "Unit Frames",       order = 4 },
    petFrame        = { displayName = "Pet Frame",             category = "Unit Frames",       order = 5 },
    bossFrames      = { displayName = "Boss Frames",           category = "Unit Frames",       order = 6 },
    playerCastbar   = { displayName = "Player Castbar",        category = "Castbars",          order = 1 },
    targetCastbar   = { displayName = "Target Castbar",        category = "Castbars",          order = 2 },
    focusCastbar    = { displayName = "Focus Castbar",         category = "Castbars",          order = 3 },
    petCastbar      = { displayName = "Pet Castbar",           category = "Castbars",          order = 4 },
    totCastbar      = { displayName = "Target of Target Castbar", category = "Castbars",       order = 5 },
    bar1            = { displayName = "Action Bar 1",          category = "Action Bars",       order = 1 },
    bar2            = { displayName = "Action Bar 2",          category = "Action Bars",       order = 2 },
    bar3            = { displayName = "Action Bar 3",          category = "Action Bars",       order = 3 },
    bar4            = { displayName = "Action Bar 4",          category = "Action Bars",       order = 4 },
    bar5            = { displayName = "Action Bar 5",          category = "Action Bars",       order = 5 },
    bar6            = { displayName = "Action Bar 6",          category = "Action Bars",       order = 6 },
    bar7            = { displayName = "Action Bar 7",          category = "Action Bars",       order = 7 },
    bar8            = { displayName = "Action Bar 8",          category = "Action Bars",       order = 8 },
    petBar          = { displayName = "Pet Action Bar",        category = "Action Bars",       order = 9 },
    stanceBar       = { displayName = "Stance Bar",            category = "Action Bars",       order = 10 },
    microMenu       = { displayName = "Micro Menu",            category = "Action Bars",       order = 11 },
    bagBar          = { displayName = "Bag Bar",               category = "Action Bars",       order = 12 },
    extraActionButton = { displayName = "Extra Action Button", category = "Action Bars",       order = 13 },
    zoneAbility     = { displayName = "Zone Ability Button",   category = "Action Bars",       order = 14 },
    leaveVehicle    = { displayName = "Leave Vehicle Button", category = "Action Bars",       order = 15 },
    equipmentDurability = { displayName = "Equipment Durability", category = "Display",        order = 10 },
    partyInterrupts = { displayName = "Party Interrupts",     category = "QoL",               order = 1.5 },
    brezCounter     = { displayName = "Brez Counter",          category = "QoL",               order = 1 },
    atonementCounter = { displayName = "Atonement Counter",    category = "QoL",               order = 2 },
    combatTimer     = { displayName = "Combat Timer",          category = "QoL",               order = 3 },
    lustTimer       = { displayName = "Lust Timer",            category = "QoL",               order = 14 },
    rangeCheck      = { displayName = "Target Distance Bracket Display", category = "QoL",      order = 4 },
    actionTracker   = { displayName = "Action Tracker",        category = "QoL",               order = 5 },
    xpTracker       = { displayName = "XP Tracker",            category = "QoL",               order = 6 },
    skyriding       = { displayName = "Skyriding",             category = "QoL",               order = 7 },
    petWarning      = { displayName = "Pet Warning",           category = "QoL",               order = 8 },
    focusCastAlert  = { displayName = "Focus Cast Alert",      category = "QoL",               order = 9 },
    missingRaidBuffs = { displayName = "Missing Raid Buffs",   category = "QoL",               order = 10 },
    mplusTimer      = { displayName = "M+ Timer",              category = "QoL",               order = 11 },
    readyCheck      = { displayName = "Ready Check",           category = "QoL",               order = 12 },
    preyTracker     = { displayName = "Prey Tracker",          category = "QoL",               order = 13 },
    incomingCasts   = { displayName = "Incoming Casts",        category = "QoL",               order = 15 },
    partyFrames     = { displayName = "Party Frames",           category = "Group Frames",      order = 1 },
    raidFrames      = { displayName = "Raid Frames",            category = "Group Frames",      order = 2 },
    minimap         = { displayName = "Minimap",               category = "Display",           order = 1 },
    objectiveTracker = { displayName = "Objective Tracker",    category = "Display",           order = 2 },
    topCenterWidgets = { displayName = "Top Center Widgets",  category = "Display",           order = 3 },
    belowMinimapWidgets = { displayName = "Below Minimap Widgets", category = "Display",      order = 4 },
    buffFrame       = { displayName = "Buff Frame",            category = "Display",           order = 5 },
    debuffFrame     = { displayName = "Debuff Frame",          category = "Display",           order = 6 },
    chatFrame1      = { displayName = "Chat Frame",            category = "Display",           order = 7 },
    datatextPanel   = { displayName = "Datatext Panel",        category = "Display",           order = 8 },
    bonusRollFrame  = { displayName = "Bonus Roll",            category = "Display",           order = 9 },
    dandersParty    = { displayName = "DandersFrames Party",   category = "External",          order = 1 },
    dandersRaid     = { displayName = "DandersFrames Raid",    category = "External",          order = 2 },
    abilityTimelineTimeline = { displayName = "AbilityTimeline Timeline", category = "External", order = 3 },
    abilityTimelineBigIcon = { displayName = "AbilityTimeline Big Icon", category = "External", order = 4 },
}
ns.FRAME_ANCHOR_INFO = FRAME_ANCHOR_INFO

_G.QUI_RegisterFrameResolver = function(key, info)
    if not key then return end
    if info.resolver then
        local prevResolver = FRAME_RESOLVERS[key]
        FRAME_RESOLVERS[key] = info.resolver
        if prevResolver == nil then
            _anchorGraph.resolverGen = _anchorGraph.resolverGen + 1
        end
        if QUI_Anchoring and prevResolver ~= info.resolver then
            QUI_Anchoring._anchorRegistrationRev = (QUI_Anchoring._anchorRegistrationRev or 0) + 1
        end
    end
    if info.displayName then
        FRAME_ANCHOR_INFO[key] = {
            displayName = info.displayName,
            category = info.category or "Cooldown Manager & Custom Tracker Bars",
            order = info.order or 100,
        }
    end
    if info.category == "Cooldown Manager & Custom Tracker Bars" and CDM_LOGICAL_SIZE_KEYS then
        CDM_LOGICAL_SIZE_KEYS[key] = true
    end
    if info.resolver and QUI_Anchoring and QUI_Anchoring.RegisterAnchorTarget then
        local okRes, frame = ns.SafeCall("best-effort-style", info.resolver)
        if okRes and not (nsHelpers and nsHelpers.IsSecretValue and nsHelpers.IsSecretValue(frame)) and frame then
            QUI_Anchoring:ReclaimHiddenFrames(key, frame)
            QUI_Anchoring:RegisterAnchorTarget(key, frame, {
                displayName = info.displayName or key,
                category = info.category or "Cooldown Manager & Custom Tracker Bars",
                categoryOrder = info.order or 100,
                order = info.order or 100,
            })
        end
    end
end

_G.QUI_UnregisterFrameResolver = function(key)
    if not key then return end
    if FRAME_RESOLVERS[key] ~= nil then
        _anchorGraph.resolverGen = _anchorGraph.resolverGen + 1
    end
    FRAME_RESOLVERS[key] = nil
    FRAME_ANCHOR_INFO[key] = nil
    if CDM_LOGICAL_SIZE_KEYS then
        CDM_LOGICAL_SIZE_KEYS[key] = nil
    end
    QUI_Anchoring:LoosenHiddenFrames(key)
end

local hideWithParentHidden = {}
local resolveUnreadableRetried = {}
local RESOLVE_RETRY_MAX_ARMS = 8
local function clearResolveRetrySlots(originKey, retryKey)
    local byKey = resolveUnreadableRetried[originKey]
    if byKey then
        byKey[retryKey or "apply"] = nil
        if next(byKey) == nil then
            resolveUnreadableRetried[originKey] = nil
        end
    end
    local bySlot = pendingCombatConsumerOps[originKey]
    if bySlot then
        bySlot[retryKey or "apply"] = nil
        if next(bySlot) == nil then
            pendingCombatConsumerOps[originKey] = nil
        end
    end
end
local hideWithParentUnreadableRetried = {}
local _visibilityHooked = setmetatable({}, { __mode = "k" })
local FRAME_ANCHOR_FALLBACKS
local HUD_MIN_WIDTH_DEFAULT = (ns.Helpers and ns.Helpers.HUD_MIN_WIDTH_DEFAULT) or 200

FRAME_ANCHOR_FALLBACKS = {
    secondaryPower = "primaryPower",
    primaryPower   = "cdmEssential",
    petFrame       = "playerFrame",
    totFrame       = "targetFrame",
}

local FALLBACK_DEPENDENTS = {}
for childKey, parentKey in pairs(FRAME_ANCHOR_FALLBACKS) do
    local list = FALLBACK_DEPENDENTS[parentKey]
    if not list then
        list = {}
        FALLBACK_DEPENDENTS[parentKey] = list
    end
    list[#list + 1] = childKey
end
for _, list in pairs(FALLBACK_DEPENDENTS) do
    table.sort(list)
end

-- The second result is true for a secret, and for a resolver that raises, see _AskResolver. For that one the third result
-- is the frame that stands in for its own.
local function ResolveFrameForKey(key, skipMigratedResolver, rejectCachedRegistration)
    local isSec = nsHelpers and nsHelpers.IsSecretValue
    if type(key) == "string" and #key > 14 and strbyte(key, 1) == 99 then
        local customTrackerFrame, _, customTrackerSecret = ResolveCustomTrackerFrameForKey(key, skipMigratedResolver)
        if customTrackerSecret or (isSec and isSec(customTrackerFrame)) then
            return nil, true -- @secret-policy: reject-secret-value
        end
        if customTrackerFrame then return customTrackerFrame, false end
    end

    local resolver = FRAME_RESOLVERS[key]
    if resolver then
        local frame, _, hasFailed = QUI_Anchoring._AskResolver(key, resolver, key == "bossFrames" or nil)
        if hasFailed then
            return nil, true, not rejectCachedRegistration and QUI_Anchoring._LastKnownFrame(key) or nil
        end
        if isSec and isSec(frame) then
            return nil, true -- @secret-policy: reject-secret-value
        end
        if type(frame) == "table" and not frame.GetObjectType then
            frame = frame[1]
            if isSec and isSec(frame) then
                return nil, true -- @secret-policy: reject-secret-value
            end
        end
        if frame then return frame, false end
    end

    if not rejectCachedRegistration then
        local registered = QUI_Anchoring.anchorTargets[key]
        if registered then
            if isSec and isSec(registered.frame) then
                return nil, true -- @secret-policy: reject-secret-value
            end
            if skipMigratedResolver then
                local barID = GetCustomTrackerBarIDFromAnchorKey(key)
                if barID then
                    if registered.options and registered.options._fromMigratedCanonical == true then
                        return nil, false
                    end
                    local canonReg = QUI_Anchoring.anchorTargets["cdmCustom_customBar_" .. barID]
                    if canonReg and not (isSec and isSec(canonReg.frame)) and canonReg.frame == registered.frame then
                        return nil, false
                    end
                end
            end
            return registered.frame, false
        end
    end

    return nil, false
end

-- The third result is true for the frame of a legacy tracker that stands in for the canonical one, as nobody can tell
-- that one right now.
local function ResolveDirectParentFrame(parentKey, anchoringDB)
    local skipMigrated
    if type(parentKey) == "string" and #parentKey > 14 and strbyte(parentKey, 1) == 99
        and type(anchoringDB) == "table" and ResolveActiveAnchorKey
    then
        local activeKey, preFrame, preChecked, preCanonSecret = ResolveActiveAnchorKey(parentKey, anchoringDB)
        if preCanonSecret then
            local liveFrame, liveSecret = ResolveFrameForKey(activeKey, true, true)
            if liveFrame and not liveSecret then
                return liveFrame, false, true
            end
            return nil, true -- @secret-policy: reject-secret-value
        end
        if preFrame then
            return preFrame, false
        end
        parentKey, skipMigrated = activeKey, preChecked
    end
    -- What is left of a resolver that raises is no legacy tracker.
    local frame, isSecret = ResolveFrameForKey(parentKey, skipMigrated)
    return frame, isSecret
end

local function ProbeVisibilityHookMembers(frame)
    return frame.HookScript ~= nil, frame.SetAlpha ~= nil
end

local function InvokeGetAlpha(frame)
    return frame:GetAlpha()
end

local function InstallVisibilityHook(frame)
    local isSec = nsHelpers and nsHelpers.IsSecretValue
    if (isSec and isSec(frame)) or frame == nil then
        return
    end
    local hooked = _visibilityHooked[frame]
    if hooked and hooked.done then
        return
    end
    local okProbe, canHook, wantAlpha = pcall(ProbeVisibilityHookMembers, frame)
    if not okProbe or not canHook then return end
    if not hooked then
        hooked = {}
        _visibilityHooked[frame] = hooked
    end
    if hooked.onShow and hooked.onHide and (hooked.alpha or not wantAlpha) then
        if hooked.alpha then hooked.done = true end
        return
    end
    local function onVisibilityChanged()
        if QUI_Anchoring then
            QUI_Anchoring:ApplyAllFrameAnchors()
        end
    end
    if not hooked.onShow then
        local ok, success = ns.SafeCallMethod("best-effort-style", frame, "HookScript", "OnShow", onVisibilityChanged)
        if ok and success then hooked.onShow = true end
    end
    if not hooked.onHide then
        local ok, success = ns.SafeCallMethod("best-effort-style", frame, "HookScript", "OnHide", onVisibilityChanged)
        if ok and success then hooked.onHide = true end
    end
    if wantAlpha and not hooked.alpha then
        local okAlpha, curAlpha = pcall(InvokeGetAlpha, frame)
        local curAlphaSecret = not okAlpha
            or (isSec and isSec(curAlpha))
        local wasAlphaHidden
        if not curAlphaSecret and type(curAlpha) == "number" then
            wasAlphaHidden = curAlpha < 0.01
        end
        local okHook = ns.SafeCall("best-effort-style", hooksecurefunc, frame, "SetAlpha", function(self, alpha)
            if type(alpha) ~= "number" then return end
            if nsHelpers and nsHelpers.IsSecretValue and nsHelpers.IsSecretValue(alpha) then
                return
            end
            local isAlphaHidden = alpha < 0.01
            if isAlphaHidden ~= wasAlphaHidden then
                wasAlphaHidden = isAlphaHidden
                onVisibilityChanged()
            end
        end)
        if okHook then hooked.alpha = true end
    end
    if hooked.onShow and hooked.onHide and hooked.alpha then
        hooked.done = true
    end
end

-- The keys that a chain has gone through. Empty before and after that, as a key may be gone for good by the next time.
local _resolveVisitedStack = {}
local _resolveVisitedDepth = 0

-- The key a saved parent name stands for on the chain above origin. The name of origin itself is
-- taken as it is and closes the loop: looked up as an alias, a legacy tracker with its own frame
-- would continue on the parents of its canonical twin.
local function ResolveChainKey(parent, origin, anchoringDB)
    local key = NormalizeParentKey(parent) or parent
    if key == origin then return key end
    return ResolveActiveAnchorKey(key, anchoringDB)
end

-- With the retryKey "look" it only answers what an apply would get: no retries, nothing queued. The fifth result is true
-- when a legacy tracker stood in for the canonical one on the way, as in ResolveDirectParentFrame.
local function ResolveParentFrameWithVisited(
    parentKey, originKey, retryOp, retryKey, visited,
    hasFirstProbe, firstKey, firstFrame, firstSecret, firstVisible
)
    local anchoringDB = QUICore and QUICore.db and QUICore.db.profile
        and QUICore.db.profile.frameAnchoring

    local normOrigin = NormalizeParentKey(originKey) or originKey
    local key, preFrame, preChecked, preCanonSecret = ResolveChainKey(parentKey, normOrigin, anchoringDB)
    if originKey then
        visited[originKey] = true
        -- The other alias of a tracker is the same frame, unless both have one of their own.
        local activeOrigin, canonFrame = ResolveActiveAnchorKey(normOrigin, anchoringDB)
        if not (canonFrame and FRAME_RESOLVERS[normOrigin]) then
            visited[activeOrigin] = true
        end
    end

    local lastChainSettings = nil
    local useFirstProbe = hasFirstProbe == true
    local hops = 0
    local isStandIn = false

    while key do
        hops = hops + 1
        if visited[key] then
            useFirstProbe = false
            preFrame, preChecked, preCanonSecret = nil, nil, nil
            local fallback = FRAME_ANCHOR_FALLBACKS[key]
            if fallback and not visited[fallback] then
                key = fallback
            else
                break
            end
        else
            visited[key] = true

            local frame, frameSecret, visible
            local wasCanonSecret = false
            if useFirstProbe and key == firstKey then
                useFirstProbe = false
                preFrame, preChecked, preCanonSecret = nil, nil, nil
                frame, frameSecret, visible = firstFrame, firstSecret, firstVisible
            elseif preFrame ~= nil then
                useFirstProbe = false
                frame = preFrame
                preFrame, preChecked, preCanonSecret = nil, nil, nil
                frameSecret = false
                visible = nsHelpers.FrameVisibleSecure(frame, 0)
            else
                useFirstProbe = false
                local skipMigrated = (preChecked == true)
                wasCanonSecret = (preCanonSecret == true)
                isStandIn = isStandIn or wasCanonSecret
                preFrame, preChecked, preCanonSecret = nil, nil, nil
                local lastFrame
                frame, frameSecret, lastFrame = ResolveFrameForKey(key, skipMigrated, wasCanonSecret)
                frame = frame or lastFrame
                if not frame and not frameSecret and wasCanonSecret then
                    frameSecret = true
                end
                visible = false
                if frameSecret then
                    visible = nil
                elseif frame then
                    visible = nsHelpers.FrameVisibleSecure(frame, 0)
                end
            end

            if visible == true then
                InstallVisibilityHook(frame)
                if originKey then clearResolveRetrySlots(originKey, retryKey) end
                return frame, lastChainSettings, false, (hops == 1), isStandIn
            end

            if visible == nil and retryKey ~= "look" then
                InstallVisibilityHook(frame)
                if InCombatLockdown() then
                    pendingAnchoredFrameUpdateAfterCombat = true
                    latchCombatConsumerOp(originKey, retryKey, retryOp)
                elseif originKey and (frame or frameSecret) then
                    local byKey = resolveUnreadableRetried[originKey]
                    if not byKey then
                        byKey = {}
                        resolveUnreadableRetried[originKey] = byKey
                    end
                    local slotKey = retryKey or "apply"
                    local state = byKey[slotKey]
                    if not state then
                        -- None of the parents that it was in vain for is kept for that.
                        state = { burned = setmetatable({}, { __mode = "k" }) }
                        byKey[slotKey] = state
                    end
                    state.op = retryOp or true
                    local burnKey = frame or key
                    if not state.pending and not state.burned[burnKey]
                        and (state.arms or 0) < RESOLVE_RETRY_MAX_ARMS then
                        state.arms = (state.arms or 0) + 1
                        state.burned[burnKey] = true
                        state.pending = true
                        C_Timer.After(0, function()
                            local liveByKey = resolveUnreadableRetried[originKey]
                            if not liveByKey or liveByKey[slotKey] ~= state then
                                return
                            end
                            state.pending = false
                            local op = state.op
                            if InCombatLockdown() then
                                if type(op) == "function" then
                                    latchCombatConsumerOp(originKey, slotKey, op)
                                elseif QUI_Anchoring._IsRetryDue(originKey) then
                                    pendingAnchoredFrameUpdateAfterCombat = true
                                end
                                return
                            end
                            local reapply
                            if type(op) == "function" then
                                reapply = op
                            else
                                reapply = _G.QUI_ApplyFrameAnchor
                            end
                            if reapply then reapply(originKey, true) end
                        end)
                    end
                end
            end
            if visible == nil then
                -- A legacy frame standing in for a secret canonical one is not the direct parent.
                return frame, lastChainSettings, true, (hops == 1 and not wasCanonSecret), isStandIn
            end

            if frame and ns.QUI_LayoutMode and ns.QUI_LayoutMode.isActive then
                InstallVisibilityHook(frame)
                if originKey then clearResolveRetrySlots(originKey, retryKey) end
                return frame, lastChainSettings, false, (hops == 1), isStandIn
            end

            if frame then
                InstallVisibilityHook(frame)
            end

            local fallback = FRAME_ANCHOR_FALLBACKS[key]
            if fallback then
                key = fallback
            else
                local chainEntry = GetSavedFrameAnchorSettings(anchoringDB, key)
                local chainParent = chainEntry and chainEntry.parent
                if chainParent and chainParent ~= "screen" and chainParent ~= "disabled" then
                    lastChainSettings = chainEntry
                    key, preFrame, preChecked, preCanonSecret = ResolveChainKey(chainParent, normOrigin, anchoringDB)
                else
                    if originKey then clearResolveRetrySlots(originKey, retryKey) end
                    return frame or UIParent, lastChainSettings, false, (frame ~= nil and hops == 1), isStandIn
                end
            end
        end
    end

    if originKey then clearResolveRetrySlots(originKey, retryKey) end
    return UIParent, lastChainSettings, false, false, isStandIn
end

local _resolveParentCtx = {
    depth = 0,
    parentKey = {},
    originKey = {},
    retryOp = {},
    retryKey = {},
    visited = {},
    hasFirstProbe = {},
    firstKey = {},
    firstFrame = {},
    firstSecret = {},
    firstVisible = {},
    outFrame = {},
    outChain = {},
    outUnreadable = {},
    outDirect = {},
    outStandIn = {},
}
_anchorGraph._resolveCtx = _resolveParentCtx
_anchorGraph._resolveVisitedStack = _resolveVisitedStack

local function RunResolveParentBody()
    local depth = _resolveParentCtx.depth
    local frame, chainSettings, unreadable, directMatch, isStandIn = ResolveParentFrameWithVisited(
        _resolveParentCtx.parentKey[depth],
        _resolveParentCtx.originKey[depth],
        _resolveParentCtx.retryOp[depth],
        _resolveParentCtx.retryKey[depth],
        _resolveParentCtx.visited[depth],
        _resolveParentCtx.hasFirstProbe[depth],
        _resolveParentCtx.firstKey[depth],
        _resolveParentCtx.firstFrame[depth],
        _resolveParentCtx.firstSecret[depth],
        _resolveParentCtx.firstVisible[depth])
    _resolveParentCtx.outFrame[depth] = frame
    _resolveParentCtx.outChain[depth] = chainSettings
    _resolveParentCtx.outUnreadable[depth] = unreadable
    _resolveParentCtx.outDirect[depth] = directMatch == true
    _resolveParentCtx.outStandIn[depth] = isStandIn == true
end

local function ResolveParentFrame(parentKey, originKey, retryOp, retryKey)
    if not parentKey or parentKey == "screen" or parentKey == "disabled" then
        if originKey and (resolveUnreadableRetried[originKey] or pendingCombatConsumerOps[originKey]) then
            clearResolveRetrySlots(originKey, retryKey)
        end
        return UIParent, nil
    end

    -- 1-hop direct visible fast path: skips xpcall and visited-table reset when
    -- the immediate target resolves to a visible non-secret frame (steady state),
    -- and forwards any unsuccessful first probe into the slow path so resolvers
    -- are never invoked twice for the same hop.
    local fastKey = parentKey
    if fastKey == "essential" then
        fastKey = "cdmEssential"
    elseif fastKey == "utility" then
        fastKey = "cdmUtility"
    end
    local normOrigin = originKey
    if normOrigin == "essential" then
        normOrigin = "cdmEssential"
    elseif normOrigin == "utility" then
        normOrigin = "cdmUtility"
    end
    local hasFirstProbe = false
    local firstFrame, firstSecret, firstVisible
    if fastKey ~= normOrigin
        and not (type(fastKey) == "string" and #fastKey > 14 and strbyte(fastKey, 1) == 99)
        and not (type(normOrigin) == "string" and #normOrigin > 14 and strbyte(normOrigin, 1) == 99)
    then
        local fastResolver = FRAME_RESOLVERS[fastKey]
        if fastResolver then
            local isSec = ActiveSecretPred()
            local f, _, hasFailed = QUI_Anchoring._AskResolver(fastKey, fastResolver, fastKey == "bossFrames" or nil)
            if hasFailed then
                firstFrame, firstSecret = QUI_Anchoring._LastKnownFrame(fastKey), true
            elseif isSec and isSec(f) then
                firstFrame, firstSecret = nil, true
            elseif type(f) == "table" and not f.GetObjectType then
                f = f[1]
                if isSec and isSec(f) then
                    firstFrame, firstSecret = nil, true
                else
                    firstFrame, firstSecret = f, false
                end
            else
                firstFrame, firstSecret = f, false
            end
            if not firstFrame and not firstSecret then
                local reg = QUI_Anchoring.anchorTargets[fastKey]
                if reg then
                    if isSec and isSec(reg.frame) then
                        firstSecret = true
                    else
                        firstFrame = reg.frame
                    end
                end
            end
        else
            firstFrame, firstSecret = ResolveFrameForKey(fastKey)
        end
        if firstSecret then
            firstVisible = nil
        elseif firstFrame then
            firstVisible = nsHelpers.FrameVisibleSecure(firstFrame, 0)
        else
            firstVisible = false
        end
        if firstVisible == true then
            local hooked = _visibilityHooked[firstFrame]
            if not (hooked and hooked.done) then
                InstallVisibilityHook(firstFrame)
            end
            if originKey and (resolveUnreadableRetried[originKey] or pendingCombatConsumerOps[originKey]) then
                clearResolveRetrySlots(originKey, retryKey)
            end
            return firstFrame, nil, false, true
        end
        hasFirstProbe = true
    end

    _resolveVisitedDepth = _resolveVisitedDepth + 1
    local depth = _resolveVisitedDepth
    local visited = _resolveVisitedStack[depth]
    if not visited then
        visited = {}
        _resolveVisitedStack[depth] = visited
    end
    _resolveParentCtx.depth = depth
    _resolveParentCtx.parentKey[depth] = parentKey
    _resolveParentCtx.originKey[depth] = originKey
    _resolveParentCtx.retryOp[depth] = retryOp
    _resolveParentCtx.retryKey[depth] = retryKey
    _resolveParentCtx.visited[depth] = visited
    _resolveParentCtx.hasFirstProbe[depth] = hasFirstProbe
    if hasFirstProbe then
        _resolveParentCtx.firstKey[depth] = fastKey
        _resolveParentCtx.firstFrame[depth] = firstFrame
        _resolveParentCtx.firstSecret[depth] = firstSecret
        _resolveParentCtx.firstVisible[depth] = firstVisible
    else
        _resolveParentCtx.firstKey[depth] = nil
        _resolveParentCtx.firstFrame[depth] = nil
        _resolveParentCtx.firstSecret[depth] = nil
        _resolveParentCtx.firstVisible[depth] = nil
    end
    _resolveParentCtx.outFrame[depth] = nil
    _resolveParentCtx.outChain[depth] = nil
    _resolveParentCtx.outUnreadable[depth] = nil
    _resolveParentCtx.outDirect[depth] = nil
    _resolveParentCtx.outStandIn[depth] = nil

    local ok, err = xpcall(RunResolveParentBody, IdentityErrHandler)
    local frame = _resolveParentCtx.outFrame[depth]
    local chainSettings = _resolveParentCtx.outChain[depth]
    local unreadable = _resolveParentCtx.outUnreadable[depth]
    local directMatch = _resolveParentCtx.outDirect[depth] == true
    local isStandIn = _resolveParentCtx.outStandIn[depth] == true
    for k in pairs(visited) do visited[k] = nil end
    _resolveParentCtx.parentKey[depth] = nil
    _resolveParentCtx.originKey[depth] = nil
    _resolveParentCtx.retryOp[depth] = nil
    _resolveParentCtx.retryKey[depth] = nil
    _resolveParentCtx.visited[depth] = nil
    _resolveParentCtx.hasFirstProbe[depth] = nil
    _resolveParentCtx.firstKey[depth] = nil
    _resolveParentCtx.firstFrame[depth] = nil
    _resolveParentCtx.firstSecret[depth] = nil
    _resolveParentCtx.firstVisible[depth] = nil
    _resolveParentCtx.outFrame[depth] = nil
    _resolveParentCtx.outChain[depth] = nil
    _resolveParentCtx.outUnreadable[depth] = nil
    _resolveParentCtx.outDirect[depth] = nil
    _resolveParentCtx.outStandIn[depth] = nil
    _resolveVisitedDepth = depth - 1
    _resolveParentCtx.depth = depth - 1
    if not ok then
        error(err, 0)
    end
    return frame, chainSettings, unreadable, directMatch, isStandIn
end

---@type fun(...)
_G.QUI_UpdateCDMAnchorProxyFrames = function() end
_G.QUI_GetCDMAnchorProxyFrame = function() return nil end

local function RegisterCustomTrackerAnchorTargets(self)
    local activeCustomKeys
    local profile = QUICore and QUICore.db and QUICore.db.profile
    local bars = profile and profile.customTrackers and profile.customTrackers.bars
    if type(bars) == "table" then
        for index, barConfig in ipairs(bars) do
            local barID = barConfig and barConfig.id
            if type(barID) == "string" and barID ~= "" then
                local anchorKey = CUSTOM_TRACKER_ANCHOR_PREFIX .. barID
                local ok, frame, fromMigrated = ns.SafeCall("best-effort-style", ResolveCustomTrackerFrameForKey, anchorKey)
                if ok and not (nsHelpers and nsHelpers.IsSecretValue and nsHelpers.IsSecretValue(frame)) and frame then
                    local displayName = barConfig.name
                    if type(displayName) ~= "string" or displayName == "" then
                        displayName = ("CDM Bar %d"):format(index)
                    end
                    activeCustomKeys = activeCustomKeys or {}
                    activeCustomKeys[anchorKey] = true
                    self:RegisterAnchorTarget(anchorKey, frame, {
                        displayName = displayName,
                        category = CUSTOM_TRACKER_ANCHOR_CATEGORY,
                        categoryOrder = CUSTOM_TRACKER_ANCHOR_CATEGORY_ORDER,
                        order = index,
                        _fromMigratedCanonical = fromMigrated == true,
                    })
                end
            end
        end
    end

    for name in pairs(QUI_Anchoring.anchorTargets) do
        if GetCustomTrackerBarIDFromAnchorKey(name) and (not activeCustomKeys or not activeCustomKeys[name]) then
            QUI_Anchoring.anchorTargets[name] = nil
            _anchorGraph.resolverGen = _anchorGraph.resolverGen + 1
        end
    end
end

function QUI_Anchoring._RegisterTargets(keys, self)
    for i = 1, #keys do
        local key = keys[i]
        local resolver = FRAME_RESOLVERS[key]
        local ok, frame
        if resolver then ok, frame = ns.SafeCall("best-effort-style", resolver) end
        if ok and not (nsHelpers and nsHelpers.IsSecretValue and nsHelpers.IsSecretValue(frame)) then
            if type(frame) == "table" and not frame.GetObjectType then
                frame = frame[1]
            end
            if not (nsHelpers and nsHelpers.IsSecretValue and nsHelpers.IsSecretValue(frame)) and frame then
                local info = FRAME_ANCHOR_INFO[key] or {}
                self:RegisterAnchorTarget(key, frame, {
                    displayName = info.displayName or key,
                    category = info.category,
                    categoryOrder = info.order,
                    order = info.order,
                })
            end
        end
    end
end

function QUI_Anchoring:RegisterAllFrameTargets()
    QUI_Anchoring._WithKeys(FRAME_RESOLVERS, QUI_Anchoring._RegisterTargets, self)
    RegisterCustomTrackerAnchorTargets(self)
end

local function SetFrameOverride(frame, active, key)
    local isSec = ActiveSecretPred()
    if (isSec and isSec(frame)) or not frame then
        return -- @secret-policy: reject-secret-value
    end
    local ownedByKey = QUI_Anchoring._ownedFrameByKey
    if not ownedByKey then
        ownedByKey = {}
        QUI_Anchoring._ownedFrameByKey = ownedByKey
    end
    local isArray = type(frame) == "table" and not frame.GetObjectType
    -- A frame that a module has claimed by way of another key is not up to key.
    if active and key and not isArray and QUI_Anchoring._IsForeign(key, frame) then active = false end
    if key then
        local prev = ownedByKey[key]
        if prev and prev ~= frame then
            if type(prev) == "table" and not prev.GetObjectType then
                for _, pf in ipairs(prev) do
                    if not (isSec and isSec(pf)) and QUI_Anchoring.layoutOwnedFrames[pf] == key then
                        QUI_Anchoring.layoutOwnedFrames[pf] = nil
                    end
                end
            elseif not (isSec and isSec(prev)) and QUI_Anchoring.layoutOwnedFrames[prev] == key then
                QUI_Anchoring.layoutOwnedFrames[prev] = nil
            end
        end
        ownedByKey[key] = active and frame or nil
    end
    if isArray then
        for _, f in ipairs(frame) do
            if not (isSec and isSec(f)) then
                if active and not (key and QUI_Anchoring._IsForeign(key, f)) then
                    QUI_Anchoring.layoutOwnedFrames[f] = key
                elseif not key or QUI_Anchoring.layoutOwnedFrames[f] == key then
                    QUI_Anchoring.layoutOwnedFrames[f] = nil
                end
            end
        end
        if BossTargetFrameContainer then
            if active then
                QUI_Anchoring.layoutOwnedFrames[BossTargetFrameContainer] = key
            elseif not key or QUI_Anchoring.layoutOwnedFrames[BossTargetFrameContainer] == key then
                QUI_Anchoring.layoutOwnedFrames[BossTargetFrameContainer] = nil
            end
        end
    else
        if active then
            QUI_Anchoring.layoutOwnedFrames[frame] = key
        elseif not key or QUI_Anchoring.layoutOwnedFrames[frame] == key then
            QUI_Anchoring.layoutOwnedFrames[frame] = nil
        end
    end
end

local function ReleaseSupersededAliasOwnership(self, key, ownedFrame)
    local otherKey, keyIsCanonical = GetTrackerTwinKey(key)
    if not otherKey then return end
    local ownedByKey = self._ownedFrameByKey
    local prevOther = ownedByKey and ownedByKey[otherKey]
    if not prevOther then return end
    if ownedFrame ~= nil and prevOther == ownedFrame then
        ownedByKey[otherKey] = nil
        return
    end
    -- The other key keeps its frame only while its resolver still returns that very frame.
    if keyIsCanonical then
        local otherFrame, otherSecret, otherFromMigrated = ResolveApplyFrameForKey(otherKey, true)
        if otherSecret then
            return -- @secret-policy: reject-secret-value
        end
        if otherFrame == prevOther and not otherFromMigrated then
            return
        end
    else
        local _, canonFrame, canonSecret = HasLiveCanonicalCustomTrackerFrame(otherKey)
        if canonSecret then
            return -- @secret-policy: reject-secret-value
        end
        if canonFrame == prevOther then
            return
        end
    end
    SetFrameOverride(prevOther, false, otherKey)
end

-- For a legacy key whose canonical twin has taken over `resolved`: the frame it owned before
-- is dropped. When that is the same frame it stays owned until the canonical key is applied.
local function ReleaseReplacedFrame(self, key, resolved)
    local prevOwned = self._ownedFrameByKey[key]
    if prevOwned and prevOwned ~= resolved then
        SetFrameOverride(prevOwned, false, key)
    end
end

local VALID_BOSS_GROW_DIRECTION = {
    UP = true,
    DOWN = true,
    LEFT = true,
    RIGHT = true,
}

local function GetBossFrameLayout()
    local profile = QUICore and QUICore.db and QUICore.db.profile
    local boss = profile and profile.quiUnitFrames and profile.quiUnitFrames.boss
    if type(boss) ~= "table" then return "DOWN", 35, 35 end

    local direction = rawget(boss, "growDirection") or boss.growDirection or "DOWN"
    if not VALID_BOSS_GROW_DIRECTION[direction] then
        direction = "DOWN"
    end

    local legacySpacing = rawget(boss, "spacing")
    if legacySpacing == nil then
        legacySpacing = boss.spacing
    end
    legacySpacing = tonumber(legacySpacing) or 35

    local xSpacing = rawget(boss, "xSpacing")
    if xSpacing == nil then
        xSpacing = legacySpacing
    end
    xSpacing = tonumber(xSpacing) or legacySpacing

    local ySpacing = rawget(boss, "ySpacing")
    if ySpacing == nil then
        ySpacing = legacySpacing
    end
    ySpacing = tonumber(ySpacing) or legacySpacing

    return direction, xSpacing, ySpacing
end

local function GetBossStackPoint(direction, xSpacing, ySpacing)
    if direction == "UP" then
        return "BOTTOM", "TOP", 0, ySpacing
    elseif direction == "LEFT" then
        return "RIGHT", "LEFT", -xSpacing, 0
    elseif direction == "RIGHT" then
        return "LEFT", "RIGHT", xSpacing, 0
    end
    return "TOP", "BOTTOM", 0, -ySpacing
end

local hookedParentFrames = setmetatable({}, { __mode = "k" })
local function SetupDebugInstrumentation()
    local mp = ns._memprobes or {}; ns._memprobes = mp
    mp[#mp + 1] = { name = "Anch_anchorGuardedFrames",   tbl = _anchorGuardedFrames }
    mp[#mp + 1] = { name = "Anch_setPointGuardedFrames", tbl = _setPointGuardedFrames }
    mp[#mp + 1] = { name = "Anch_visibilityHooked", tbl = _visibilityHooked }
    mp[#mp + 1] = { name = "Anch_hookedParentFrames", tbl = hookedParentFrames }
end
if ns.DebugRegister then
    ns.DebugRegister(SetupDebugInstrumentation)
else
    SetupDebugInstrumentation()
end

CDM_LOGICAL_SIZE_KEYS.cdmEssential = true
CDM_LOGICAL_SIZE_KEYS.cdmUtility = true
CDM_LOGICAL_SIZE_KEYS.buffIcon = true
CDM_LOGICAL_SIZE_KEYS.buffBar = true
local CASTBAR_ANCHOR_KEYS = {
    playerCastbar = true,
    targetCastbar = true,
    focusCastbar = true,
    petCastbar = true,
    totCastbar = true,
}

-- As _resolveVisitedStack.
local _hasCastbarStack = {}
local _hasCastbarDepth = 0
local _hasCastbarCtx = {
    depth = 0,
    db = {},
    key = {},
    visited = {},
    outHas = {},
    outCyclic = {},
}
_anchorGraph._hasCastbarCtx = _hasCastbarCtx
_anchorGraph._hasCastbarStack = _hasCastbarStack

local function RunHasCastbarBody()
    local depth = _hasCastbarCtx.depth
    local anchoringDB = _hasCastbarCtx.db[depth]
    local origin = _hasCastbarCtx.key[depth]
    local cur = origin
    local visited = _hasCastbarCtx.visited[depth]
    local hasCastbar = false
    while cur do
        if visited[cur] then
            break
        end
        if CASTBAR_ANCHOR_KEYS[cur] then hasCastbar = true end
        visited[cur] = true
        local settings = GetSavedFrameAnchorSettings(anchoringDB, cur)
        cur = settings and settings.parent
        if cur == "screen" or cur == "disabled" then
            cur = nil
        elseif cur then
            cur = ResolveChainKey(cur, origin, anchoringDB)
        end
    end
    _hasCastbarCtx.outHas[depth] = hasCastbar
    _hasCastbarCtx.outCyclic[depth] = (cur ~= nil)
end

-- Walks saved parents from cur without xpcall or scratch tables, always on the live
-- DB. Returns nil when the chain is cyclic, very long, or reaches a custom tracker
-- key, which needs the alias-aware walk.
local function WalkPlainCastbarChain(anchoringDB, cur)
    local hasCastbar = false
    for _ = 1, 16 do
        if cur == "essential" then
            cur = "cdmEssential"
        elseif cur == "utility" then
            cur = "cdmUtility"
        end
        if type(cur) ~= "string" or (#cur > 14 and strbyte(cur, 1) == 99) then return nil end
        if CASTBAR_ANCHOR_KEYS[cur] then hasCastbar = true end
        local settings = rawget(anchoringDB, cur)
        cur = type(settings) == "table" and settings.parent
        if not cur or cur == "screen" or cur == "disabled" then return hasCastbar end
    end
    return nil
end

-- Starts at the saved entry of key itself, also when key is one of two tracker aliases. Callers
-- that ask about the frame an alias stands for pass its active key.
local function HasCastbarAnchor(key)
    if not key then return false, false end
    local anchoringDB = QUICore and QUICore.db and QUICore.db.profile
        and QUICore.db.profile.frameAnchoring
    if type(anchoringDB) ~= "table" then
        return CASTBAR_ANCHOR_KEYS[key] == true, false
    end
    local overrides = ns.Settings and ns.Settings.Overrides
    if not (overrides and overrides.tree) then
        local hasCastbar = WalkPlainCastbarChain(anchoringDB, key)
        if hasCastbar ~= nil then return hasCastbar, false end
    end
    key = NormalizeParentKey(key) or key
    local firstSettings = GetSavedFrameAnchorSettings(anchoringDB, key)
    local firstParent = firstSettings and firstSettings.parent
    if not firstParent or firstParent == "screen" or firstParent == "disabled" then
        return CASTBAR_ANCHOR_KEYS[key] == true, false
    end
    _hasCastbarDepth = _hasCastbarDepth + 1
    local depth = _hasCastbarDepth
    local visited = _hasCastbarStack[depth]
    if not visited then
        visited = {}
        _hasCastbarStack[depth] = visited
    end
    _hasCastbarCtx.depth = depth
    _hasCastbarCtx.db[depth] = anchoringDB
    _hasCastbarCtx.key[depth] = key
    _hasCastbarCtx.visited[depth] = visited
    _hasCastbarCtx.outHas[depth] = false
    _hasCastbarCtx.outCyclic[depth] = false

    local ok, err = xpcall(RunHasCastbarBody, IdentityErrHandler)
    local hasCastbar = _hasCastbarCtx.outHas[depth]
    local cyclic = _hasCastbarCtx.outCyclic[depth]
    for k in pairs(visited) do visited[k] = nil end
    _hasCastbarCtx.db[depth] = nil
    _hasCastbarCtx.key[depth] = nil
    _hasCastbarCtx.visited[depth] = nil
    _hasCastbarCtx.outHas[depth] = nil
    _hasCastbarCtx.outCyclic[depth] = nil
    _hasCastbarDepth = depth - 1
    _hasCastbarCtx.depth = depth - 1
    if not ok then
        error(err, 0)
    end
    return hasCastbar, cyclic
end

local DYNAMIC_SIZE_ANCHOR_KEYS = {
    buffIcon = true,
    buffBar = true,
    buffFrame = true,
    debuffFrame = true,
    totemBar = true,
}

local function IsDynamicSizeAnchorKey(key)
    if not key then return false end
    if DYNAMIC_SIZE_ANCHOR_KEYS[key] then return true end
    -- find makes no new string, unlike sub
    return type(key) == "string" and #key > 10 and strbyte(key, 1) == 99 and key:find("cdmCustom_", 1, true) == 1
end

local FORBIDDEN_AURA_KEYS = { buffFrame = true, debuffFrame = true }

local function LiveAuraContainerFor(key)
    if not FORBIDDEN_AURA_KEYS[key] then return nil, nil, false end
    local resolver = FRAME_RESOLVERS[key]
    local mover, _, hasFailed
    if resolver then mover, _, hasFailed = QUI_Anchoring._AskResolver(key, resolver) end
    local isSec = nsHelpers and nsHelpers.IsSecretValue
    if hasFailed or (isSec and isSec(mover)) then
        return nil, nil, true -- @secret-policy: reject-secret-value
    end
    if not mover then return nil, nil, false end
    local live = mover._quiLiveContainer
    if isSec and isSec(live) then
        return nil, mover, true -- @secret-policy: reject-secret-value
    end
    return live, mover, false
end

do
    -- The sixth result is true when it is the live container of the parent.
    local ResolveParentFrameBase = ResolveParentFrame
    ResolveParentFrame = function(parentKey, originKey, retryOp, retryKey)
        if FORBIDDEN_AURA_KEYS[parentKey] and originKey and FORBIDDEN_AURA_KEYS[originKey] then
            local live, _, liveSecret = LiveAuraContainerFor(parentKey)
            if liveSecret then
                if InCombatLockdown() then
                    pendingAnchoredFrameUpdateAfterCombat = true
                    latchCombatConsumerOp(originKey, retryKey, retryOp)
                end
                return nil, nil, true -- @secret-policy: reject-secret-value
            end
            if live then
                clearResolveRetrySlots(originKey, retryKey)
                return live, nil, false, true, false, true
            end
        end
        return ResolveParentFrameBase(parentKey, originKey, retryOp, retryKey)
    end
end

local function GetPointOffsetForRect(point, width, height)
    local halfW = (width or 0) * 0.5
    local halfH = (height or 0) * 0.5
    if point == "TOPLEFT" then
        return -halfW, halfH
    elseif point == "TOP" then
        return 0, halfH
    elseif point == "TOPRIGHT" then
        return halfW, halfH
    elseif point == "LEFT" then
        return -halfW, 0
    elseif point == "RIGHT" then
        return halfW, 0
    elseif point == "BOTTOMLEFT" then
        return -halfW, -halfH
    elseif point == "BOTTOM" then
        return 0, -halfH
    elseif point == "BOTTOMRIGHT" then
        return halfW, -halfH
    end
    return 0, 0
end

local function ReadPositiveAnchorNumber(val)
    if nsHelpers and nsHelpers.IsSecretValue and nsHelpers.IsSecretValue(val) then
        return nil, true -- @secret-policy: reject-secret-value
    end
    if type(val) == "number" and val > 0 then
        return val, false
    end
    return nil, false
end

local LAYOUT_HANDLE_MIN = 20
local TINY_ANCHOR_THRESHOLD = 3

-- The size of frame as its parent sees it. The last two results tell whether the width and the height are there at all,
-- which is up to the size before it is scaled.
local function GetFrameAnchorRect(frame, key)
    if not frame then return 1, 1, false, true, true end

    local width, height
    local hadSecret = false
    local isSec = ActiveSecretPred()
    local isCDM = CDM_LOGICAL_SIZE_KEYS[key]

    if isCDM then
        local vs = _G.QUI_GetCDMViewerState and _G.QUI_GetCDMViewerState(frame)
        if vs then
            local rw, secRW = ReadPositiveAnchorNumber(vs.row1Width)
            if secRW then
                hadSecret = true
            else
                local iw, secIW = ReadPositiveAnchorNumber(vs.iconWidth)
                width = rw or iw
                if not width and secIW then hadSecret = true end
            end
            local th, secTH = ReadPositiveAnchorNumber(vs.totalHeight)
            if secTH then
                hadSecret = true
            else
                height = th
            end
        end
    end

    if not width and not hadSecret then
        if frame.GetWidth then
            local rawW = frame:GetWidth()
            if isSec and isSec(rawW) then
                hadSecret = true -- @secret-policy: reject-secret-value
            elseif type(rawW) == "number" and rawW > 0 then
                width = rawW
            else
                width = 1
            end
        else
            width = 1
        end
    end
    if not height and not hadSecret then
        if frame.GetHeight then
            local rawH = frame:GetHeight()
            if isSec and isSec(rawH) then
                hadSecret = true -- @secret-policy: reject-secret-value
            elseif type(rawH) == "number" and rawH > 0 then
                height = rawH
            else
                height = 1
            end
        else
            height = 1
        end
    end

    local noWidth, noHeight = (width or 0) < TINY_ANCHOR_THRESHOLD, (height or 0) < TINY_ANCHOR_THRESHOLD
    if not hadSecret and not isCDM and frame.GetScale then
        local rawS = frame:GetScale()
        if isSec and isSec(rawS) then
            hadSecret = true -- @secret-policy: reject-secret-value
        elseif type(rawS) == "number" and rawS > 0 and rawS ~= 1 then
            width = width * rawS
            height = height * rawS
        end
    end

    if not width or width < 1 then width = 1 end
    if not height or height < 1 then height = 1 end
    return width, height, hadSecret, noWidth, noHeight
end

local function GetParentAnchorRect(frame, parentKey, parentIsDirect)
    if not frame then return 1, 1, false end

    local rawParentFrame = frame
    if frame._quiHostMover then
        frame = frame._quiHostMover
    end

    local width, height
    local hadSecret = false
    local isSec = ActiveSecretPred()

    if parentKey then
        if parentKey == "essential" then parentKey = "cdmEssential"
        elseif parentKey == "utility" then parentKey = "cdmUtility" end

        if CDM_LOGICAL_SIZE_KEYS[parentKey] then
            local okRes, sourceFrame
            if parentIsDirect then
                okRes, sourceFrame = true, rawParentFrame
            else
                local usedAliasCache = false
                local aliasIdx = _applyAliasCtx and _applyAliasCtx.active or 0
                local activeAliases = aliasIdx > 0 and _applyAliasCtx.stack[aliasIdx] or nil
                if activeAliases and activeAliases[parentKey] ~= nil then
                    local chosen = activeAliases[parentKey]
                    local activeFrames = _applyAliasCtx.frameStack[aliasIdx]
                    local cachedFrame = activeFrames and activeFrames[chosen]
                    if cachedFrame ~= nil then
                        usedAliasCache = true
                        local activeSecrets = _applyAliasCtx.secretStack[aliasIdx]
                        if activeSecrets and activeSecrets[chosen] then
                            hadSecret = true
                        elseif cachedFrame then
                            okRes, sourceFrame = true, cachedFrame
                        end
                    end
                end
                if not usedAliasCache then
                    local resolver = FRAME_RESOLVERS[parentKey]
                    if resolver then
                        okRes, sourceFrame = ns.SafeCall("best-effort-style", resolver)
                    end
                end
            end
            if not hadSecret and okRes then
                if isSec and isSec(sourceFrame) then
                    hadSecret = true -- @secret-policy: reject-secret-value
                elseif sourceFrame then
                    local vs = _G.QUI_GetCDMViewerState and _G.QUI_GetCDMViewerState(sourceFrame)
                    if vs then
                        local rw, secRW = ReadPositiveAnchorNumber(vs.row1Width)
                        if secRW then
                            hadSecret = true
                        else
                            local iw, secIW = ReadPositiveAnchorNumber(vs.iconWidth)
                            width = rw or iw
                            if not width and secIW then hadSecret = true end
                        end
                        local th, secTH = ReadPositiveAnchorNumber(vs.totalHeight)
                        if secTH then
                            hadSecret = true
                        else
                            height = th
                        end
                    end
                end
            end
        end
    end

    if not width and not hadSecret then
        if frame.GetWidth then
            local rawW = frame:GetWidth()
            if isSec and isSec(rawW) then
                hadSecret = true -- @secret-policy: reject-secret-value
            elseif type(rawW) == "number" and rawW > 0 then
                width = rawW
            else
                width = 1
            end
        else
            width = 1
        end
    end
    if not height and not hadSecret then
        if frame.GetHeight then
            local rawH = frame:GetHeight()
            if isSec and isSec(rawH) then
                hadSecret = true -- @secret-policy: reject-secret-value
            elseif type(rawH) == "number" and rawH > 0 then
                height = rawH
            else
                height = 1
            end
        else
            height = 1
        end
    end

    if not width or width < 1 then width = 1 end
    if not height or height < 1 then height = 1 end
    return width, height, hadSecret
end

-- A size that is not there yet counts as LAYOUT_HANDLE_MIN. The fourth result tells which of those the place goes by:
-- the sum of 1 for the width of the parent, 2 for its height, 4 for the width of the frame and 8 for its height.
local function ComputeCenterOffsetsForAnchor(frame, key, parentFrame, sourcePoint, targetPoint, offsetX, offsetY, parentKey, parentIsDirect)
    local frameW, frameH, frameSecret, noFrameW, noFrameH = GetFrameAnchorRect(frame, key)
    local parentW, parentH, parentSecret = GetParentAnchorRect(parentFrame, parentKey, parentIsDirect)
    if frameSecret or parentSecret then
        return nil, nil, true, 0 -- @secret-policy: reject-secret-value
    end

    local noParentW, noParentH = parentW < TINY_ANCHOR_THRESHOLD, parentH < TINY_ANCHOR_THRESHOLD
    if parentFrame and parentFrame ~= UIParent then
        if noParentW then parentW = LAYOUT_HANDLE_MIN end
        if noParentH then parentH = LAYOUT_HANDLE_MIN end
    end
    if noFrameW then frameW = LAYOUT_HANDLE_MIN end
    if noFrameH then frameH = LAYOUT_HANDLE_MIN end

    local targetX, targetY = GetPointOffsetForRect(targetPoint or "CENTER", parentW, parentH)
    local sourceX, sourceY = GetPointOffsetForRect(sourcePoint or "CENTER", frameW, frameH)

    local missing = (noParentW and targetX ~= 0 and 1 or 0) + (noParentH and targetY ~= 0 and 2 or 0)
        + (noFrameW and sourceX ~= 0 and 4 or 0) + (noFrameH and sourceY ~= 0 and 8 or 0)
    return (targetX + (offsetX or 0) - sourceX), (targetY + (offsetY or 0) - sourceY), false, missing
end

local function IsSizeStableAnchoringEnabled(settings)
    if type(settings) ~= "table" then
        return true
    end
    return settings.sizeStable ~= false
end

local CASTBAR_UNIT_KEY_MAP = {
    playerCastbar = "player",
    targetCastbar = "target",
    focusCastbar  = "focus",
    petCastbar    = "pet",
    totCastbar    = "targettarget",
}

local GetUnitFramesDB = nsHelpers.CreateDBGetter("quiUnitFrames", true)

local function GetCastbarConfiguredWidth(key)
    local unitKey = CASTBAR_UNIT_KEY_MAP[key]
    if not unitKey then return nil end
    local db = GetUnitFramesDB()
    local unitSettings = db and db[unitKey]
    local castSettings = unitSettings and unitSettings.castbar
    local w = castSettings and castSettings.width
    return (type(w) == "number" and w > 0) and w or nil
end

local suppressAutoSizingKeys = {}

local MANAGED_REPARENT_KEYS = {
    objectiveTracker = true,
    topCenterWidgets = true,
    belowMinimapWidgets = true,
}

-- Side-effect-free, secret-safe frame lookup for visibility probes (graph clean checks,
-- Pass 2a/2b visibility caching, fallback-bridge traversal): avoids invoking
-- MirrorHolderSize on managed holders, avoids lazy creation/refresh of rotationAssistIcon,
-- and isolates throwing or secret-returning unrelated resolvers.
local function ResolveFrameForVisibilityProbe(key)
    if MANAGED_REPARENT_KEYS[key] then
        local state = managedReparentState[key]
        return state and state.holder or nil
    end
    if key == "rotationAssistIcon" then
        return _G.QUI_RotationAssistIcon
    end
    local ok, frame = ns.SafeCall("best-effort-style", ResolveFrameForKey, key)
    if not ok then
        return nil
    end
    if nsHelpers and nsHelpers.IsSecretValue and nsHelpers.IsSecretValue(frame) then
        return nil -- @secret-policy: reject-secret-value
    end
    return frame
end

local function RefreshPrimaryPowerBarAfterAutoWidth()
    if QUICore and QUICore.UpdatePowerBar then
        QUICore:UpdatePowerBar()
    end
end

local function RefreshSecondaryPowerBarAfterAutoWidth()
    if QUICore and QUICore.UpdateSecondaryPowerBar then
        QUICore:UpdateSecondaryPowerBar()
    end
end

local function SafeGetFrameWidth(frame)
    return frame:GetWidth()
end

-- entries[key]: what the last apply left undone for the frame of key, since something it had to read was a secret, or
-- since the frame could not be touched in a fight.
--   frame:         that was the frame itself
--   parent:        it was the frame of its parent. STAND_IN when the frame has got a place next to a legacy tracker, or
--                  went by the parent of that one, as nobody could tell the canonical one, see ResolveDirectParentFrame
--   place:         it was where the frame belongs. The frame that could not be pinned, true, or STAND_IN: it has got a
--                  place, but that depends on a size of the frame or its parent that is not there yet, secret or not
--   width, height: it was the size that the frame takes over. true, or STAND_IN once the frame has got a width that only
--                  stands in for the real one. MAYBE, or MAYBE_STAND_IN, for an apply that was over before it got to
--                  that: there may be no size to take over at all, so nobody waits for one.
-- For a STAND_IN place, all of that as of the last apply:
--   missing[key]:  the sizes that are not there, see IsSizeSecret
--   standing[key]: the frame that has got the place, or the first one of a list
--   target[key]:   the frame next to which that is, also for a STAND_IN parent
--   chain[key]:    for a STAND_IN parent, the settings of another entry that the place is taken from, nil for none
-- gens[key]: a number for the last time that something was put down for key, which no other time has got. gen: the last one
-- of them. Any look at a frame may run an apply of key, and what that one leaves undone is news to whoever has had the look:
-- it is only over and done with for one that has started after that, see DropPlace and SetSize.
-- sizeGens.width[key], .height[key]: the same for that size alone, as an apply puts down what it leaves undone of the place
-- before it gets to the size, and of the width before the height. See TakeSizes
-- due[key]: a pass is about to try again what an unreadable parent has kept an apply from.
-- position[key]: what entries[key] has for the frame, the parent or the place is owed to a call of
-- QUI_ReanchorFramePositionOnly. That is still to be done when a module has claimed key, unlike what an apply has left.
-- BOTH when there was some of that as well.
-- skipped[key]: the frames of key that the last apply has left alone, as a module has claimed them by way of another key.
-- They are nobody else's until that apply is over, even when the claim ends before that. nil for none
-- skipGens[key]: the same as gens for that.
-- spares, spareSets: entries and sets that nobody needs right now, for whichever key is the next one. MAX_SPARES of each
-- No event tells that a secret is gone, so HiddenFramesNeedPass looks for that. It asks for the frames anew, as a
-- resolver may answer with another one by then. The next apply starts over, but for the size: that may be 0 or missing
-- for a moment once it is no secret any more, so it is owed until there is one to take over.
-- rejects.place[key], .width[key], .height[key]: how often the client has rejected that outside of combat while it was
-- owed, for every frame of key on its own. It may never be accepted. Both combat end handlers try, so MAX_REJECTS is
-- reached after two fights. Then that frame is given up: nothing is owed for it any more, and what runs after a fight leaves
-- it alone, a pass as well as the calls that were put off in it: QUI_Anchoring._isAfterCombat is true for as long as that
-- lasts. An apply outside of that always tries. Only a call that is accepted ends the count, or another frame in its place,
-- but no secret that is in the way of a call.
local unplaced = {
    entries = {}, STAND_IN = "stand-in", MAYBE = "maybe", MAYBE_STAND_IN = "maybe a stand-in", missing = {}, due = {},
    standing = setmetatable({}, { __mode = "v" }), target = setmetatable({}, { __mode = "v" }), chain = setmetatable({}, { __mode = "v" }),
    position = {}, BOTH = "both", asking = nil, asked = nil, skipped = {}, gen = 0, gens = {}, skipGens = {},
    sizeGens = { width = {}, height = {} }, spares = {}, spareSets = {}, MAX_SPARES = 32, lists = QUI_Anchoring._keyLists,
    TakeKeys = QUI_Anchoring._TakeKeys, GiveKeys = QUI_Anchoring._GiveKeys,
    MAX_ASKS = 8, MAX_REJECTS = 4, rejects = { place = {}, width = {}, height = {} }, BY_FRAME = { __mode = "k" },
    BOSS_UNITS = { "boss1", "boss2", "boss3", "boss4", "boss5" }, NO_SETTINGS = {},
}

-- Whether ask(key, anchoringDB, entry) says so for any key of registry. isClaimedToo: that includes those a module has
-- claimed. inDoubt: what goes for a key when that raises
function unplaced.IsAny(registry, ask, anchoringDB, isClaimedToo, inDoubt)
    if next(registry) == nil then return false end
    local keys, isAny = unplaced.TakeKeys(registry), false
    for i = 1, #keys do
        local key = keys[i]
        local entry = registry[key]
        if entry ~= nil and (isClaimedToo or not QUI_Anchoring.claimedAnchorKeys[key]) then
            local ok, isIt = ns.SafeCall("best-effort-style", ask, key, anchoringDB, entry)
            if ok then isAny = isIt else isAny = inDoubt end
            if isAny then break end
        end
    end
    unplaced.GiveKeys(keys)
    return isAny and true or false
end

-- The entry of key, for whoever is about to put something down in there. An apply takes it away and makes it anew for as long
-- as a frame waits, so it is one of the spares when there are any. Somebody may still hold on to that from before: what such
-- a one has put in there since does not count.
function unplaced.EntryOf(key)
    local entry = unplaced.entries[key]
    if not entry then
        entry = table.remove(unplaced.spares) or {}
        for what in pairs(entry) do entry[what] = nil end
        unplaced.entries[key] = entry
    end
    unplaced.gen = unplaced.gen + 1
    unplaced.gens[key] = unplaced.gen
    return entry
end

-- For an entry or a set that is of no use for its key any more. It is empty, and nobody can tell whose it was.
function unplaced.Spare(spares, spare)
    if #spares < unplaced.MAX_SPARES then spares[#spares + 1] = spare end
end

-- Takes the entry of key away when there is nothing left in it, unless that has happened already.
function unplaced.Tidy(key, entry)
    if next(entry) ~= nil or unplaced.entries[key] ~= entry then return end
    unplaced.entries[key], unplaced.gens[key] = nil, nil
    unplaced.sizeGens.width[key], unplaced.sizeGens.height[key] = nil, nil
    unplaced.target[key], unplaced.chain[key] = nil, nil
    unplaced.Spare(unplaced.spares, entry)
end

-- Nothing is owed of the place any more. gen: gens[key] from before the first look that has told so. When that is another one
-- by now the entry stays as it is, or is not even the one of key any more. Returns whether it is over.
function unplaced.DropPlace(key, entry, gen)
    if unplaced.gens[key] ~= gen then return false end
    entry.frame, entry.parent, entry.place = nil, nil, nil
    unplaced.missing[key], unplaced.standing[key], unplaced.position[key] = nil, nil, nil
    unplaced.target[key], unplaced.chain[key] = nil, nil
    return true
end

-- The same for the "width" or the "height". owed: what is left of that, nil for nothing
function unplaced.SetSize(key, entry, gen, what, owed)
    if unplaced.gens[key] == gen then entry[what] = owed end
end

-- The "width" or the "height" of key was put down as owed, or is up to another apply from now on.
function unplaced.CountSize(key, what)
    unplaced.gen = unplaced.gen + 1
    unplaced.gens[key], unplaced.sizeGens[what][key] = unplaced.gen, unplaced.gen
end

-- For an apply of key that is about to ask for its frame. What is owed of a size is up to that one from now on, and to none
-- that has started before it: such a one may go by another frame, and this one may find no size to take over yet. Returns
-- gens[key], and the numbers of both sizes for WriteSize, nil for one that is not owed.
function unplaced.TakeSizes(key)
    local entry, sizeGens = unplaced.entries[key], unplaced.sizeGens
    for what, byKey in pairs(sizeGens) do
        if entry and entry[what] then unplaced.CountSize(key, what) else byKey[key] = nil end
    end
    return unplaced.gens[key], sizeGens.width[key], sizeGens.height[key]
end

-- For the QUI_ReanchorFramePositionOnly that is running for key.
function unplaced.NotePosition(key)
    if unplaced.asking == key then unplaced.position[key] = unplaced.asked end
end

-- A later frame of a list may only be in the way because of the first one, so that one is kept, unless it was given up.
-- For what has been given up no pass comes. With a list there may be something left to do, which IsReady finds out.
function unplaced.Note(key, what, frame)
    if InCombatLockdown() and not unplaced.HasGivenUp(key, what) then
        pendingAnchoredFrameUpdateAfterCombat = true
    end
    local entry = unplaced.EntryOf(key)
    local owed = entry[what]
    if not owed or owed == unplaced.STAND_IN or owed == unplaced.MAYBE or owed == unplaced.MAYBE_STAND_IN
        or (type(owed) == "table" and unplaced.CountRejects(key, what, owed) >= unplaced.MAX_REJECTS)
    then
        entry[what] = frame or true
    end
    if unplaced.sizeGens[what] then unplaced.CountSize(key, what) end
    unplaced.NotePosition(key)
end

QUI_Anchoring._NoteUnplaced = unplaced.Note

-- gen: the number that the running apply has for that size. Returns the one from now on: what it puts down itself is no news to
-- it, unless another one has done so before.
function unplaced.NoteMaybe(key, what, gen)
    local isNews = unplaced.sizeGens[what][key] ~= gen
    local entry = unplaced.EntryOf(key)
    local owed = entry[what]
    if owed == unplaced.STAND_IN then
        entry[what] = true
    elseif not owed or owed == unplaced.MAYBE_STAND_IN then
        entry[what] = unplaced.MAYBE
    end
    unplaced.CountSize(key, what)
    if isNews then return gen end
    return unplaced.sizeGens[what][key]
end

-- For an apply that is over before it has got to the size: what the frame takes over is owed along with what.
function unplaced.Defer(key, what, settings)
    unplaced.Note(key, what)
    unplaced.DeferSize(key, settings)
end

-- The same for a size that the apply has to leave alone. widthGen, heightGen: its numbers for both of them, see NoteMaybe.
-- Returns those from now on
function unplaced.DeferSize(key, settings, widthGen, heightGen)
    local parentKey = settings.parent
    local hasParent = parentKey and parentKey ~= "screen" and parentKey ~= "disabled"
    if (settings.autoWidth and hasParent) or GetCastbarConfiguredWidth(key) then widthGen = unplaced.NoteMaybe(key, "width", widthGen) end
    if settings.autoHeight then heightGen = unplaced.NoteMaybe(key, "height", heightGen) end
    return widthGen, heightGen
end

-- 1 for a width that is not there and 2 for a height, or their sum. Goes by both or none, as an apply that is not size
-- stable does when it has to tell whether it can place a frame by its own edge.
function unplaced.MissingSizes(width, height)
    if not width or not height then return 0 end
    return (width < TINY_ANCHOR_THRESHOLD and 1 or 0) + (height < TINY_ANCHOR_THRESHOLD and 2 or 0)
end

-- What is missing to tell for good where the corner of buffs or debuffs is next to the one of target, counted as in
-- ComputeCenterOffsetsForAnchor. They may know how big they are going to be.
function unplaced.MissingInCorner(frame, width, height, target, targetW, targetH)
    local missing = 0
    if target then
        missing = ((targetW or 0) < TINY_ANCHOR_THRESHOLD and 1 or 0) + ((targetH or 0) < TINY_ANCHOR_THRESHOLD and 2 or 0)
    end
    if (frame._naturalW or 0) >= 4 then return missing end
    return missing + ((width or 0) < 4 and 4 or 0) + ((height or 0) < 4 and 8 or 0)
end

-- For an apply that has placed frame next to target without the sizes that are missing, 0 for none, or while another
-- parent stood in for the real one. No pass is any help before one of those is there. frame: the one of key, or the first
-- one of its list. chainSettings: those of another entry that target was found by way of, nil for none
function unplaced.NoteStandIn(key, frame, target, missing, isParentStandIn, chainSettings)
    if missing == 0 and not isParentStandIn then return end
    local entry = unplaced.EntryOf(key)
    if isParentStandIn then
        entry.parent = entry.parent or unplaced.STAND_IN
        unplaced.target[key], unplaced.chain[key] = target, chainSettings
        unplaced.NotePosition(key)
    end
    if missing == 0 then return end
    entry.place = entry.place or unplaced.STAND_IN
    unplaced.missing[key], unplaced.standing[key], unplaced.target[key] = missing, frame, target
    unplaced.NotePosition(key)
end

-- Whether a legacy tracker stood in for a parent of key at the last apply, and one still does without anything else to go
-- by than then. With more than one on the way the canonical one may be back for some of them.
function unplaced.IsStillStandIn(key, entry, target, isStandIn)
    return isStandIn and entry.parent == unplaced.STAND_IN and unplaced.target[key] == target
end

-- Whether frame has got its place next to target already, and none of the sizes it had to do without is there by now.
-- missing: what is not there now
function unplaced.IsWaiting(key, frame, target, missing)
    if unplaced.standing[key] ~= frame or unplaced.target[key] ~= target then return false end
    local before = unplaced.missing[key]
    while before > 0 do
        local was, is = before % 2, missing % 2
        if was > is then return false end
        before, missing = (before - was) / 2, (missing - is) / 2
    end
    return true
end

function unplaced.IsSizingSuppressed(key)
    for i = #suppressAutoSizingKeys, 1, -1 do
        local keys = suppressAutoSizingKeys[i]
        if keys and keys[key] then return true end
    end
    return false
end

-- For an apply that has found frames, the frame of key or its list. It still owes the size. Returns what it owes of the
-- place. gen, skipGen: gens[key] and skipGens[key] from when it has started. What was put down since may be about another
-- frame, or another place.
function unplaced.Clear(key, frames, gen, skipGen)
    local isDue = unplaced.due[key] or unplaced.skipped[key] ~= nil
        or (resolveUnreadableRetried[key] ~= nil and resolveUnreadableRetried[key].apply ~= nil)
    unplaced.Unskip(key, skipGen)
    unplaced.DropReplaced(key, frames)
    local entry = unplaced.entries[key]
    if not entry then return isDue or nil end
    local owed = entry.place or entry.frame or entry.parent or isDue or nil
    unplaced.DropPlace(key, entry, gen)
    unplaced.Tidy(key, entry)
    return owed
end

-- Leaves frame, the one of key or one of its list, to the module that has claimed it. An apply takes the set away and makes
-- it anew for as long as that lasts, so there are spares as for the entries.
function unplaced.Skip(key, frame)
    local skipped = unplaced.skipped[key]
    if not skipped then
        skipped = table.remove(unplaced.spareSets) or setmetatable({}, unplaced.BY_FRAME)
        unplaced.skipped[key] = skipped
    end
    skipped[frame] = true
    unplaced.gen = unplaced.gen + 1
    unplaced.skipGens[key] = unplaced.gen
end

-- gen: skipGens[key] from before the first look that has told that nothing is left to others any more, as in DropPlace
function unplaced.Unskip(key, gen)
    local skipped = unplaced.skipped[key]
    if not skipped or unplaced.skipGens[key] ~= gen then return end
    for frame in pairs(skipped) do skipped[frame] = nil end
    unplaced.skipped[key], unplaced.skipGens[key] = nil, nil
    unplaced.Spare(unplaced.spareSets, skipped)
end

-- Whether a module has claimed frame by way of another key by now. Then key does not own it any more either. mover: the
-- frame of key, for its live container. That goes with it, so it is taken along with either of them. The answer about one
-- may have changed the one before.
function unplaced.IsForeign(key, frame, mover)
    if mover and mover ~= frame then
        for _ = 1, unplaced.MAX_ASKS do
            local claimGen = nsHelpers.claimGen
            if unplaced.IsForeign(key, mover) or unplaced.IsForeign(key, frame) then return true end
            if nsHelpers.claimGen == claimGen then return false end
        end
    elseif not QUI_Anchoring._IsForeign(key, frame) then
        return false
    end
    unplaced.Skip(key, frame)
    if QUI_Anchoring.layoutOwnedFrames[frame] == key then QUI_Anchoring.layoutOwnedFrames[frame] = nil end
    if QUI_Anchoring._ownedFrameByKey[key] == frame then QUI_Anchoring._ownedFrameByKey[key] = nil end
    return true
end

-- Whether the running apply leaves frame alone. Any write may end the claim, or start one.
function unplaced.IsSkipped(key, frame, mover)
    local skipped = unplaced.skipped[key]
    return (skipped and skipped[frame]) or unplaced.IsForeign(key, frame, mover)
end

-- For the end of an apply, when nothing is written any more. live: the container of the auras that it had found before
-- the first write, nil for none. Nobody is asked for that one again: by now it may be a secret, or the resolver may raise.
function unplaced.SkipContainer(key, live)
    if live then unplaced.IsSkipped(key, live) end
end

-- The same, or whether a module has claimed key itself since the apply has started. That one sees to all of its frames. It
-- may do so while any resolver is asked about frame, so this comes last.
function unplaced.IsTaken(key, frame, mover)
    return unplaced.IsSkipped(key, frame, mover) or QUI_Anchoring.claimedAnchorKeys[key]
end

-- The live container of the auras, given their frame, nil for none. The second result is true for a secret. Whoever places
-- them asks for that once and goes by the answer until the end: another look may find another one, or raise.
function unplaced.ContainerOf(key, frame)
    if not FORBIDDEN_AURA_KEYS[key] then return nil, false end
    local live = frame._quiLiveContainer
    local isSec = ActiveSecretPred()
    if isSec and isSec(live) then return nil, true end -- @secret-policy: reject-secret-value
    return live, false
end

-- For an apply that may be over for that reason. owedPlace: what it owed of the place and has not got done. That still is
-- when the module lets go of key again.
function unplaced.IsClaimed(key, owedPlace)
    if not QUI_Anchoring.claimedAnchorKeys[key] then return false end
    if owedPlace then unplaced.EntryOf(key).place = true end
    return true
end

-- Whether frame must not be touched right now. A write to another one may have changed that since the apply has started.
function unplaced.IsBlocked(frame)
    return InCombatLockdown() and not ns._inInitSafeWindow and ns.Helpers.FrameMutationRestricted(frame)
end

-- The client has accepted what of key, or found it done. frame: which one of its frames, nil for all of them
function unplaced.Accept(key, what, frame)
    local rejects = unplaced.rejects[what][key]
    if not rejects then return end
    if frame then rejects[frame] = nil end
    if not frame or next(rejects) == nil then unplaced.rejects[what][key] = nil end
end

-- The count of a frame that key no longer has is over.
function unplaced.DropReplaced(key, frames)
    local all = unplaced.rejects
    if not (all.place[key] or all.width[key] or all.height[key]) then return end
    -- A look at a frame may run an apply that has another one rejected, so that comes before the loop.
    local count = frames.GetObjectType and 0 or #frames
    for _, byKey in pairs(all) do
        local rejects = byKey[key]
        if rejects then
            for frame in pairs(rejects) do
                local isThere = frame == frames
                for i = 1, count do isThere = isThere or frames[i] == frame end
                if not isThere then rejects[frame] = nil end
            end
            if next(rejects) == nil then byKey[key] = nil end
        end
    end
end

-- What an apply of key makes of settings: a pass hands over those that are saved.
function unplaced.InForce(key, settings)
    local profile = QUICore and QUICore.db and QUICore.db.profile
    local anchoringDB = profile and profile.frameAnchoring
    if anchoringDB and rawget(anchoringDB, key) == settings then return RuntimeAnchor(key, settings) end
    return settings
end

-- Whether an apply of key goes by ResolveParentFrame, which tries again on its own what it cannot read. That of a castbar
-- never does, so there is no such retry for one either.
function unplaced.UsesRetry(key, settings)
    local parentKey = settings.parent
    return parentKey and parentKey ~= "screen" and parentKey ~= "disabled" and not settings.hideWithParent
        and not settings.keepInPlace or false
end

-- For the end of an apply of key, whatever has come of that. When it never got to its parent, or goes by another way to
-- it now, there may be a retry left that nobody has any use for. ForgetDeleted does the same at the end of a pass.
function unplaced.CheckRetry(key, settings)
    if not resolveUnreadableRetried[key] or unplaced.UsesRetry(key, unplaced.InForce(key, settings)) then return end
    clearResolveRetrySlots(key)
end

-- For a key without an entry in the profile.
function unplaced.Forget(key)
    local entry = unplaced.entries[key]
    if entry then
        entry.width, entry.height = nil, nil
        unplaced.DropPlace(key, entry, unplaced.gens[key])
        unplaced.Tidy(key, entry)
    end
    unplaced.Unskip(key, unplaced.skipGens[key])
    unplaced.due[key], unplaced.position[key], resolveUnreadableRetried[key] = nil, nil, nil
    for _, byKey in pairs(unplaced.rejects) do byKey[key] = nil end
end

-- The same for all of them, whether a module has claimed the key or not. For one that still has an entry it is the retry that
-- may be over.
function unplaced.ForgetDeleted(anchoringDB)
    for key in pairs(unplaced.entries) do
        if not GetSavedFrameAnchorSettings(anchoringDB, key) then unplaced.Forget(key) end
    end
    for key in pairs(unplaced.skipped) do
        if not GetSavedFrameAnchorSettings(anchoringDB, key) then unplaced.Forget(key) end
    end
    for key in pairs(resolveUnreadableRetried) do
        local settings = GetSavedFrameAnchorSettings(anchoringDB, key)
        if settings then unplaced.CheckRetry(key, settings) else unplaced.Forget(key) end
    end
    for _, byKey in pairs(unplaced.rejects) do
        for key in pairs(byKey) do
            if not GetSavedFrameAnchorSettings(anchoringDB, key) then unplaced.Forget(key) end
        end
    end
end

-- How often the client has rejected what of frame, the one of key or one of its list.
function unplaced.CountRejects(key, what, frame)
    local rejects = unplaced.rejects[what] and unplaced.rejects[what][key]
    return rejects and rejects[frame] or 0
end

-- The client has rejected what of frame, the one of key or one of its list. Returns whether that is owed from then on. In
-- combat a rejection says nothing about later, and outside of it what was not owed before is not.
function unplaced.Reject(key, what, frame, owed)
    if InCombatLockdown() then return true end
    if not owed then return false end
    local rejects = unplaced.rejects[what][key]
    if not rejects then
        rejects = setmetatable({}, unplaced.BY_FRAME)
        unplaced.rejects[what][key] = rejects
    end
    rejects[frame] = (rejects[frame] or 0) + 1
    return rejects[frame] < unplaced.MAX_REJECTS
end

-- Whether the client has rejected what of key so often that it is no longer owed. frames: the frame of key by now, or its
-- list. That goes for a list when at least one was given up, and an apply has nothing to do for the others: they are where
-- they belong, or have got size, or are up to a module. place: the one that a secret is in the way of. Then that one counts
function unplaced.IsGivenUp(key, what, frames, place, size)
    if frames.GetObjectType then return unplaced.CountRejects(key, what, frames) >= unplaced.MAX_REJECTS end
    if type(place) == "table" then return unplaced.CountRejects(key, what, place) >= unplaced.MAX_REJECTS end
    if not unplaced.HasGivenUp(key, what) then return false end
    local isSec = ActiveSecretPred()
    local direction, spacingX, spacingY = GetBossFrameLayout()
    for i = 1, #frames do
        local frame = frames[i]
        if unplaced.CountRejects(key, what, frame) < unplaced.MAX_REJECTS and not QUI_Anchoring._IsForeign(key, frame) then
            if what == "place" then
                local point, relative, x, y = GetBossStackPoint(direction, spacingX, spacingY)
                if i == 1 or not FrameAlreadyAtPosition(frame, point, frames[i - 1], relative, x, y) then return false end
            else
                local current = what == "width" and frame:GetWidth() or what == "height" and frame:GetHeight()
                if not size or (isSec and isSec(current)) or not current or math_abs(current - size) > 0.01 then return false end
            end
        end
    end
    return true
end

-- Whether that goes for any of the frames that key had when it was rejected. what: anything but a size is the place
function unplaced.HasGivenUp(key, what)
    local rejects = (unplaced.rejects[what] or unplaced.rejects.place)[key]
    if rejects then
        for _, count in pairs(rejects) do
            if count >= unplaced.MAX_REJECTS then return true end
        end
    end
    return false
end
QUI_Anchoring._HasGivenUp = unplaced.HasGivenUp

-- Whether this is a pass after a fight, and frame one that was given up.
function unplaced.IsLeftAlone(key, what, frame)
    return QUI_Anchoring._isAfterCombat and unplaced.CountRejects(key, what, frame) >= unplaced.MAX_REJECTS
end

-- For an apply that has found the place of the frame of key, but the client has rejected it, see Reject.
function unplaced.KeepPlace(key)
    local entry = unplaced.EntryOf(key)
    if not entry.place or entry.place == unplaced.STAND_IN then entry.place = true end
    unplaced.NotePosition(key)
end

-- Gives the frame of key, or every one of its list, the "width" or the "height" that it takes over. That is still owed
-- for as long as one of them rejects it, or when a module has claimed them before all of them have got it. gen: sizeGens[what][key]
-- from before the look that has told frames, see TakeSizes. The resolver, the look that has told the size and any write may run an
-- apply of key as well, and that one may owe another size since, or that size to another frame.
function unplaced.WriteSize(key, what, frames, method, size, gen, isStandIn)
    local isList = not frames.GetObjectType
    local isLeft, isBlocked, isRejected, isOwed = false, false, false, false
    for i = 1, isList and #frames or 1 do
        local frame = isList and frames[i] or frames
        if unplaced.IsLeftAlone(key, what, frame) then
            isLeft = true
        else
            local mayWrite, isOutOfReach = QUI_Anchoring._MayWrite(frame, key, unplaced.IsTaken)
            if isOutOfReach then
                isBlocked = true
            elseif not mayWrite then
                if QUI_Anchoring.claimedAnchorKeys[key] then return end
            elseif ns.SafeCallMethod("best-effort-style", frame, method, size) then
                unplaced.Accept(key, what, frame)
            else
                local entry = unplaced.entries[key]
                isRejected = true
                isOwed = unplaced.Reject(key, what, frame, entry and entry[what]) or isOwed
            end
        end
    end
    if isBlocked or (isRejected and InCombatLockdown()) then
        unplaced.Note(key, what)
        return
    end
    local entry = unplaced.entries[key]
    local owed = entry and entry[what]
    if not owed or unplaced.sizeGens[what][key] ~= gen then return end
    local left
    if isRejected then
        left = isOwed or nil
    elseif not isStandIn or isLeft then
        left = nil
    elseif owed == unplaced.MAYBE or owed == unplaced.MAYBE_STAND_IN then
        left = unplaced.MAYBE_STAND_IN
    else
        left = unplaced.STAND_IN
    end
    unplaced.EntryOf(key)[what] = left
    unplaced.Tidy(key, entry)
end

-- The width a frame takes over from its parent, nil when there is none. The second result is true for a secret.
-- A resource bar goes by the content of a cooldown viewer. The third result is true when that, or the frame it goes by,
-- has none right now, and the width is another one that stands in for it.
function unplaced.ReadWidth(settings, parentFrame, key, parentIsDirect)
    local isSec = nsHelpers and nsHelpers.IsSecretValue
    local ok, parentWidth = pcall(SafeGetFrameWidth, parentFrame)
    if ok and isSec and isSec(parentWidth) then return nil, true end -- @secret-policy: defer-until-readable
    if not ok or type(parentWidth) ~= "number" or parentWidth <= 0 then return nil, false end
    if key ~= "primaryPower" and key ~= "secondaryPower" then return parentWidth, false end

    local parentKey = settings.parent
    if parentKey == "essential" then parentKey = "cdmEssential"
    elseif parentKey == "utility" then parentKey = "cdmUtility" end
    local sourceFrame
    if parentIsDirect then
        sourceFrame = parentFrame
    else
        local usedAliasCache = false
        local aliasIdx = _applyAliasCtx and _applyAliasCtx.active or 0
        local activeAliases = aliasIdx > 0 and _applyAliasCtx.stack[aliasIdx] or nil
        if parentKey and activeAliases and activeAliases[parentKey] ~= nil then
            local chosen = activeAliases[parentKey]
            local activeFrames = _applyAliasCtx.frameStack[aliasIdx]
            local cachedFrame = activeFrames and activeFrames[chosen]
            if cachedFrame ~= nil then
                usedAliasCache = true
                local activeSecrets = _applyAliasCtx.secretStack[aliasIdx]
                if activeSecrets and activeSecrets[chosen] then return nil, true end -- @secret-policy: defer-until-readable
                sourceFrame = cachedFrame
            end
        end
        if not usedAliasCache then
            local resolver = parentKey and FRAME_RESOLVERS[parentKey]
            if resolver then
                local _, hasFailed
                sourceFrame, _, hasFailed = QUI_Anchoring._AskResolver(parentKey, resolver)
                if hasFailed then return nil, true end -- @secret-policy: defer-until-readable
            end
        end
    end
    if isSec and isSec(sourceFrame) then return nil, true end -- @secret-policy: defer-until-readable
    if not sourceFrame then return parentWidth, false, true end

    local isStandIn = CDM_LOGICAL_SIZE_KEYS[parentKey] == true
    if isStandIn then
        local vs = _G.QUI_GetCDMViewerState and _G.QUI_GetCDMViewerState(sourceFrame)
        local contentWidth, isSecret = ReadPositiveAnchorNumber(vs and vs.rawContentWidth)
        if isSecret then return nil, true end -- @secret-policy: defer-until-readable
        if contentWidth then return contentWidth, false end
    end
    if not parentIsDirect then
        local frameOk, frameWidth = pcall(SafeGetFrameWidth, sourceFrame)
        if frameOk and isSec and isSec(frameWidth) then return nil, true end -- @secret-policy: defer-until-readable
        if frameOk and type(frameWidth) == "number" and frameWidth > 0 then return frameWidth, false end
        isStandIn = true
    end
    return parentWidth, false, isStandIn
end

-- The height a frame takes over from the icons of the essential viewer, as above, and that viewer.
function unplaced.ReadHeight()
    local isSec = nsHelpers and nsHelpers.IsSecretValue
    local viewer = _G.QUI_GetCDMViewerFrame and _G.QUI_GetCDMViewerFrame("essential")
    if isSec and isSec(viewer) then return nil, true end -- @secret-policy: defer-until-readable
    if not viewer then return nil, false end
    local vs = _G.QUI_GetCDMViewerState and _G.QUI_GetCDMViewerState(viewer)
    local iconHeight, isSecret = ReadPositiveAnchorNumber(vs and vs.row1IconHeight)
    return iconHeight, isSecret, viewer
end

-- frame: the one of key, or its list. widthGen, heightGen: what the apply has got from TakeSizes before it has asked for that one
local function ApplyAutoSizing(frame, settings, parentFrame, key, parentIsDirect, widthGen, heightGen)
    if not frame or (not settings.autoWidth and not settings.autoHeight and not CASTBAR_ANCHOR_KEYS[key]) then
        return
    end
    if key and unplaced.IsSizingSuppressed(key) then return end

    if settings.autoWidth and parentFrame and parentFrame ~= UIParent
        and not parentFrame._quiHostMover
    then
        local parentWidth, isSecret, isStandIn = unplaced.ReadWidth(settings, parentFrame, key, parentIsDirect)
        if isSecret then
            unplaced.Note(key, "width")
        elseif parentWidth then
            local adjustedWidth = parentWidth + (settings.widthAdjust or 0)
            if adjustedWidth > 0 then
                unplaced.WriteSize(key, "width", frame, "SetWidth", adjustedWidth, widthGen, isStandIn)
                if key == "primaryPower" then
                    C_Timer.After(0, RefreshPrimaryPowerBarAfterAutoWidth)
                elseif key == "secondaryPower" then
                    C_Timer.After(0, RefreshSecondaryPowerBarAfterAutoWidth)
                end
            end
        end

        if not hookedParentFrames[parentFrame] then
            hookedParentFrames[parentFrame] = true
            ns.SafeCallMethod("best-effort-style", parentFrame, "HookScript", "OnSizeChanged", function()
                DebouncedReapplyOverrides()
            end)
        end
    elseif CASTBAR_ANCHOR_KEYS[key] then
        local fallbackWidth = GetCastbarConfiguredWidth(key)
        if fallbackWidth then unplaced.WriteSize(key, "width", frame, "SetWidth", fallbackWidth, widthGen) end
    end

    if settings.autoHeight then
        local iconHeight, isSecret, viewer = unplaced.ReadHeight()
        if isSecret then
            unplaced.Note(key, "height")
        elseif iconHeight then
            local adjustedHeight = iconHeight + (settings.heightAdjust or 0)
            if adjustedHeight > 0 then
                unplaced.WriteSize(key, "height", frame, "SetHeight", adjustedHeight, heightGen)
            end
        end

        if viewer and not hookedParentFrames[viewer] then
            hookedParentFrames[viewer] = true
            ns.SafeCallMethod("best-effort-style", viewer, "HookScript", "OnSizeChanged", function()
                DebouncedReapplyOverrides()
            end)
        end
    end
end

local function ParentRestricts(parentFrame)
    if parentFrame == UIParent then return false end
    return ns.Helpers.FrameIsProtected(parentFrame)
        or ns.Helpers.FrameIsAnchoringRestricted(parentFrame)
end

local function FrameSelfRestricts(frame)
    if frame == UIParent then return false end
    return ns.Helpers.FrameIsProtected(frame)
        or ns.Helpers.FrameIsAnchoringRestricted(frame)
end

-- pinnedAnchorFrames[frame]: its key and its target, which is not kept for that once its module has thrown it away
local pinnedAnchorFrames = setmetatable({}, { __mode = "k" })
local pinnedAnchorTargets = setmetatable({}, { __mode = "k" })

-- isCyclic: the second result of HasCastbarAnchor(key). Asking for that here could run a resolver, and whoever calls this
-- is about to write to frame.
local function TrackPinnedAnchor(frame, key, target, isCyclic)
    local existing = pinnedAnchorFrames[frame]
    if existing then
        existing.key = key
        existing.target = target
    else
        pinnedAnchorFrames[frame] = setmetatable({ key = key, target = target }, { __mode = "v" })
    end
    if isCyclic or target == UIParent or pinnedAnchorTargets[target] then return end
    pinnedAnchorTargets[target] = true
    local pending = false
    local function refresh()
        if pending then return end
        pending = true
        C_Timer.After(0, function()
            pending = false
            if _G.QUI_IsLayoutModeActive and _G.QUI_IsLayoutModeActive() then return end
            local refreshed = {}
            local frames = unplaced.TakeKeys(pinnedAnchorFrames)
            for i = 1, #frames do
                local entry = pinnedAnchorFrames[frames[i]]
                local followKey = entry and entry.key
                local followsCastbar, hasCycle = HasCastbarAnchor(followKey)
                if entry and entry.target == target and not refreshed[followKey] and followsCastbar and not hasCycle then
                    refreshed[followKey] = true
                    _G.QUI_ApplyFrameAnchor(followKey)
                    _G.QUI_UpdateFramesAnchoredTo(followKey)
                end
            end
            unplaced.GiveKeys(frames)
        end)
    end
    ns.SafeCallMethod("best-effort-style", target, "HookScript", "OnSizeChanged", refresh)
    ns.SafeCall("best-effort-style", hooksecurefunc, target, "SetPoint", refresh)
    if target.SetPointBase then ns.SafeCall("best-effort-style", hooksecurefunc, target, "SetPointBase", refresh) end
end

-- The frame that an apply would anchor key to by now, the settings of another entry when it is found by way of that
-- one, whether it is the parent itself, and whether it only stands in for that. nil while that is a secret.
function unplaced.LiveTarget(key, settings, anchoringDB)
    local parentKey = settings.parent
    local target, chainSettings, isDirect, isStandIn, isSecret, _
    if settings.hideWithParent or settings.keepInPlace or CASTBAR_ANCHOR_KEYS[key] then
        target, isSecret, isStandIn = ResolveDirectParentFrame(parentKey, anchoringDB)
        if isSecret then return nil end -- @secret-policy: defer-until-readable
        isDirect = target ~= nil
        target = target or UIParent
    else
        target, chainSettings, _, isDirect, isStandIn = ResolveParentFrame(parentKey, key, nil, "look")
    end
    if FORBIDDEN_AURA_KEYS[key] and FORBIDDEN_AURA_KEYS[parentKey] then
        local live
        live, _, isSecret = LiveAuraContainerFor(parentKey)
        if isSecret then return nil end -- @secret-policy: defer-until-readable
        target = live or target
    end
    return target, chainSettings, isDirect, isStandIn
end

-- Whether an apply moves the frame of key to the corner that it grows from: buffs and debuffs that are held by their center.
function unplaced.IsInCorner(key, settings, chainSettings, target)
    return FORBIDDEN_AURA_KEYS[key] and not chainSettings and CORNER_POINTS[settings.growAnchor or false] and not target._quiHostMover
        and (settings.point or "CENTER") == "CENTER" and (settings.relative or "CENTER") == "CENTER"
end

-- Where the center of frame belongs next to the one of target, see ComputeCenterOffsetsForAnchor.
function unplaced.CenterOffsets(key, settings, chainSettings, isDirect, frame, target)
    local place = chainSettings or settings
    return ComputeCenterOffsetsForAnchor(frame, key, target, place.point or settings.point or "CENTER",
        place.relative or settings.relative or "CENTER", place.offsetX or settings.offsetX or 0,
        place.offsetY or settings.offsetY or 0, not chainSettings and settings.parent or nil, isDirect)
end

-- Whether a size that an apply goes by to place frame next to target is a secret, whether that apply is a size stable
-- one, and which of the sizes are not there, see NoteStandIn. 16 and more is for one that has the frame held by its center
-- when the apply is not size stable: 16 times what is missing of the parent, and 64 times that of the frame. A frame that
-- is held by its center anyway goes without.
function unplaced.IsSizeSecret(key, settings, chainSettings, isDirect, frame, target)
    local isSec = ActiveSecretPred()
    -- The settings of another entry stand in for its place only.
    local parentKey = not chainSettings and settings.parent or nil
    local isDynamic = IsDynamicSizeAnchorKey(key) or IsDynamicSizeAnchorKey(parentKey)
    local isStable = not isDynamic and not CASTBAR_ANCHOR_KEYS[key]
        and (chainSettings ~= nil or IsSizeStableAnchoringEnabled(settings))
    local held = 0
    if not isStable then
        if key == "bossFrames" then return false, false, 0 end
        if isDynamic then
            if not unplaced.IsInCorner(key, settings, chainSettings, target) then return false, false, 0 end
            local width, height, targetW, targetH = frame:GetWidth(), frame:GetHeight(), target:GetWidth(), target:GetHeight()
            if isSec(width) or isSec(height) or isSec(targetW) or isSec(targetH) then return true, false, 0 end
            -- The size of the screen stands in for one that is not there.
            if (not targetW and isSec(UIParent:GetWidth())) or (not targetH and isSec(UIParent:GetHeight())) then return true, false, 0 end
            return false, false, unplaced.MissingInCorner(frame, width, height, target, targetW, targetH)
        end
        local frameW, frameH = frame:GetSize()
        if isSec(frameW) or isSec(frameH) then return true, false, 0 end
        held = 64 * unplaced.MissingSizes(frameW, frameH)
        if target ~= UIParent then
            local targetW, targetH = target:GetSize()
            if isSec(targetW) or isSec(targetH) then return true, false, 0 end
            held = held + 16 * unplaced.MissingSizes(targetW, targetH)
        end
        if held == 0 then return false, false, 0 end
    end
    local _, _, isSecret, missing = unplaced.CenterOffsets(key, settings, chainSettings, isDirect, frame, target)
    local place = chainSettings or settings
    if (place.point or settings.point or "CENTER") == "CENTER" and (place.relative or settings.relative or "CENTER") == "CENTER" then held = 0 end
    return isSecret or (isStable and isSec(frame:GetScale())), isStable, missing + held
end

-- Whether frame has to be pinned to target and a secret is in the way of that. Reads what PinFrameToTargetAbsolute
-- reads. isLive: frame is an aura container or the mover of one, see PositionLiveAuraContainer.
function unplaced.IsPinSecret(key, settings, frame, target, isLive)
    if HasCastbarAnchor(key) then
        if isLive and LiveAuraContainerFor(settings.parent) then return false end
    elseif isLive or not IsDynamicSizeAnchorKey(key) or not ParentRestricts(target) or FrameSelfRestricts(frame) then
        return false
    end
    local isSec = ActiveSecretPred()
    return isSec(target:GetLeft()) or isSec(target:GetRight()) or isSec(target:GetTop()) or isSec(target:GetBottom())
        or isSec(target:GetEffectiveScale()) or isSec(frame:GetEffectiveScale()) or isSec(UIParent:GetEffectiveScale())
end

-- Whether an apply would find frame where it belongs and leave it alone. Not told of auras, of a list, of a frame
-- that takes over a size, or next to a castbar: that one is pinned to the screen instead of target. isStable, missing:
-- from IsSizeSecret
function unplaced.IsInPlace(key, settings, chainSettings, isDirect, isStable, missing, frame, target)
    if FORBIDDEN_AURA_KEYS[key] or key == "bossFrames" or settings.autoWidth or settings.autoHeight or HasCastbarAnchor(key) then
        return false
    end
    -- Another frame than the one before may be there already, but nobody has taken it on yet.
    if QUI_Anchoring.layoutOwnedFrames[frame] ~= key or QUI_Anchoring._NeedsAnchorGuard(frame, key) then return false end
    local place = chainSettings or settings
    local point, relative = place.point or settings.point or "CENTER", place.relative or settings.relative or "CENTER"
    local x, y = place.offsetX or settings.offsetX or 0, place.offsetY or settings.offsetY or 0
    if isStable or missing >= 16 then
        x, y = unplaced.CenterOffsets(key, settings, chainSettings, isDirect, frame, target)
        local scale = isStable and frame:GetScale() or 1
        if scale > 0 then x, y = x / scale, y / scale end
        point, relative = "CENTER", "CENTER"
    end
    return FrameAlreadyAtPosition(frame, point, target, relative, x, y)
end

-- Whether frame has got a width that only stands in for the real one before, or is that wide anyway.
function unplaced.HasStandIn(entry, frame, width)
    if entry.width == unplaced.STAND_IN or entry.width == unplaced.MAYBE_STAND_IN then return true end
    local isSec = ActiveSecretPred()
    local current = frame:GetWidth()
    if isSec and isSec(current) then return false end -- @secret-policy: reject-secret-value
    return current == width
end

-- Whether the parent of key can be read by now, after the retry of ResolveParentFrameWithVisited was in vain. bySlot:
-- who has asked for it. An apply is over once the parent is the screen, and a module that has claimed key places the
-- frame itself. But what else was asked for, an overlay or only the position, is still to be brought there.
function unplaced.CanResolve(key, anchoringDB, bySlot)
    local isOnlyApply = bySlot.apply and next(bySlot, next(bySlot)) == nil
    local settings = GetSavedFrameAnchorSettings(anchoringDB, key)
    local parentKey = settings and settings.parent
    local isScreen = not parentKey or parentKey == "screen" or parentKey == "disabled"
    if not settings or (isScreen and isOnlyApply) then
        resolveUnreadableRetried[key] = nil
        return false
    end
    if isOnlyApply and QUI_Anchoring.claimedAnchorKeys[key] then return false end
    local _, _, isUnreadable = ResolveParentFrame(parentKey, key, nil, "look")
    return not isUnreadable
end

-- The same for any key.
function unplaced.CanResolveAny()
    local profile = QUICore and QUICore.db and QUICore.db.profile
    local anchoringDB = profile and profile.frameAnchoring
    return anchoringDB ~= nil and unplaced.IsAny(resolveUnreadableRetried, unplaced.CanResolve, anchoringDB, true)
end

-- Whether an apply would get done some of what entry has. frames: the frame of key by now, or its list. gen: gens[key] from
-- before anybody had a look at them, see DropPlace. The answer only counts when that is still the same afterwards.
function unplaced.IsReady(key, entry, gen, settings, anchoringDB, frames)
    local target, chainSettings, isDirect, isStandIn = unplaced.LiveTarget(key, settings, anchoringDB)
    local frame = frames
    if not frames.GetObjectType then frame = frames[1] end
    if not target or not frame then return false end
    local isGivenUp = unplaced.IsGivenUp(key, "place", frames, entry.place)
    local parent = entry.parent
    if parent and not isGivenUp
        and not (unplaced.IsStillStandIn(key, entry, target, isStandIn) and unplaced.chain[key] == chainSettings)
    then
        return true
    end
    -- What a secret was in the way of is not tried again either. One that has got a place waits all the same.
    if isGivenUp and entry.place ~= unplaced.STAND_IN then unplaced.DropPlace(key, entry, gen) end
    local isSizeSecret, isStable, missing = unplaced.IsSizeSecret(key, settings, chainSettings, isDirect, frame, target)
    -- What was placed without a size that it depends on waits for that one.
    local isWaiting = entry.place == unplaced.STAND_IN and not entry.frame and unplaced.IsWaiting(key, frame, target, missing)
    if (entry.place or entry.frame) and not isSizeSecret and not isWaiting then
        if isGivenUp then
            unplaced.DropPlace(key, entry, gen)
        else
            -- A frame that is no longer there gives way to the one that is pinned first.
            local live, _, isSecretLive = LiveAuraContainerFor(key)
            local pinned, pinTarget = frame, target._quiHostMover or target
            if live and entry.place ~= frame then pinned = live end
            for i = 2, frame ~= frames and #frames or 0 do
                if frames[i] == entry.place then pinned, pinTarget = frames[i], frames[i - 1] end
            end
            if not isSecretLive and not unplaced.IsPinSecret(key, settings, pinned, pinTarget, live ~= nil) then
                if not unplaced.IsInPlace(key, settings, chainSettings, isDirect, isStable, missing, frame, target) then return true end
                if unplaced.DropPlace(key, entry, gen) then
                    unplaced.Accept(key, "place")
                    unplaced.NoteStandIn(key, frame, target, missing, parent ~= nil, chainSettings)
                end
            end
        end
    end
    if entry.width and unplaced.IsGivenUp(key, "width", frames) then unplaced.SetSize(key, entry, gen, "width") end
    if entry.height and unplaced.IsGivenUp(key, "height", frames) then unplaced.SetSize(key, entry, gen, "height") end
    -- The size is only taken over from the parent itself, and before the frame is placed only by a size stable apply. One
    -- that moves the frame to a corner leaves it alone.
    if chainSettings or (isSizeSecret and not isStable) or unplaced.IsInCorner(key, settings, chainSettings, target) then return false end
    -- For as long as the parent cannot be read a pass may leave the size alone, see QUI_ReanchorFramePositionOnly.
    local bySlot = resolveUnreadableRetried[key]
    if bySlot and not unplaced.CanResolve(key, anchoringDB, bySlot) then return false end
    if entry.width and settings.autoWidth and target ~= UIParent and not target._quiHostMover then
        local width, isSecret, isStandInWidth = unplaced.ReadWidth(settings, target, key, isDirect)
        if isSecret then unplaced.SetSize(key, entry, gen, "width", true) end
        if width then
            width = width + (settings.widthAdjust or 0)
            if unplaced.IsGivenUp(key, "width", frames, nil, width) then
                unplaced.SetSize(key, entry, gen, "width")
            elseif width > 0 and not (isStandInWidth and unplaced.HasStandIn(entry, frame, width)) then
                return true
            end
        end
    elseif entry.width and GetCastbarConfiguredWidth(key) then
        return true
    end
    if not entry.height then return false end
    local height, isSecret = unplaced.ReadHeight()
    if isSecret then unplaced.SetSize(key, entry, gen, "height", true) end
    if not height then return false end
    height = height + (settings.heightAdjust or 0)
    if unplaced.IsGivenUp(key, "height", frames, nil, height) then
        unplaced.SetSize(key, entry, gen, "height")
        return false
    end
    return height > 0
end

-- The same for QUI_ReanchorFramePositionOnly, which goes by neither a link nor the settings of another entry, and leaves
-- the size alone.
function unplaced.CanReposition(key, entry, settings)
    if not entry then return false end
    local gen = unplaced.gens[key]
    local frame = legacyTrackerGuard.FrameOf(key)
    if not frame then return false end
    local target, _, _, isDirect, isStandIn = ResolveParentFrame(settings.parent, key, nil, "look")
    if not target then return false end
    local isStillStandIn = unplaced.IsStillStandIn(key, entry, target, isStandIn)
    if isStillStandIn and not entry.place and not entry.frame then return false end
    local isGivenUp = unplaced.IsGivenUp(key, "place", frame)
    if isGivenUp and entry.place ~= unplaced.STAND_IN then
        unplaced.DropPlace(key, entry, gen)
        return false
    end
    local live, _, isSecretLive = LiveAuraContainerFor(key)
    if isSecretLive or unplaced.IsPinSecret(key, settings, live or frame, target._quiHostMover or target, live ~= nil) then return false end
    if not IsSizeStableAnchoringEnabled(settings) or CASTBAR_ANCHOR_KEYS[key] or IsDynamicSizeAnchorKey(key)
        or IsDynamicSizeAnchorKey(settings.parent)
    then
        return true
    end
    local _, _, isSizeSecret, missing = unplaced.CenterOffsets(key, settings, nil, isDirect, frame, target)
    local isSec = ActiveSecretPred()
    if isSizeSecret or (isSec and key ~= "bossFrames" and isSec(frame:GetScale())) or (entry.place == unplaced.STAND_IN and not entry.frame
        and (not entry.parent or isStillStandIn) and unplaced.IsWaiting(key, frame, target, missing))
    then
        return false
    end
    if isGivenUp then unplaced.DropPlace(key, entry, gen) end
    return not isGivenUp
end

-- Whether a pass has to call it for key: a module has claimed that, so no apply is going to place the frame.
function unplaced.IsPositionOwed(key)
    return unplaced.position[key] ~= nil and QUI_Anchoring.claimedAnchorKeys[key] == true
end

-- Runs at the end of a pass. pending: the keys that such a call is due for anyway, nil for none
function unplaced.ReplayPositions(anchoringDB, pending)
    if next(unplaced.position) == nil or InCombatLockdown() then return end
    local keys = unplaced.TakeKeys(unplaced.position)
    for i = 1, #keys do
        local key = keys[i]
        local settings = GetSavedFrameAnchorSettings(anchoringDB, key)
        local ok, canReposition
        if settings and unplaced.IsPositionOwed(key) and not (pending and pending[key]) then
            ok, canReposition = ns.SafeCall("best-effort-style", unplaced.CanReposition, key, unplaced.entries[key], settings)
        end
        if not (ok and canReposition) then keys[i] = false end
    end
    for i = 1, #keys do
        if keys[i] then ns.SafeCall("bulkhead", _G.QUI_ReanchorFramePositionOnly, keys[i]) end
    end
    unplaced.GiveKeys(keys)
end

-- For a QUI_ReanchorFramePositionOnly that has found the frame of key: what one before that has left undone is over and
-- done with now. gen: gens[key] from when it has started, as in Clear
function unplaced.TakePosition(key, gen)
    if unplaced.gens[key] ~= gen then return end
    local isOwed, entry = unplaced.position[key], unplaced.entries[key]
    unplaced.position[key] = nil
    if entry and isOwed and isOwed ~= unplaced.BOTH then
        unplaced.DropPlace(key, entry, gen)
        unplaced.Tidy(key, entry)
    end
end

-- _SettleGuard for a frame that PinFrameToTargetAbsolute has pinned. px, py: where to. isThere: it was there already. What
-- is close enough for that one is close enough for this one, too. move: the last one from before that, see _EndMove
function unplaced.SettlePin(frame, pt, px, py, isThere, move)
    if not isThere then move = QUI_Anchoring._GetMove(frame) end
    if not move then return end
    if not isThere then
        local ok, isPinned = ns.SafeCall("best-effort-style", ns.Helpers.IsFramePinnedTo, frame, pt, px, py)
        isThere = ok and isPinned
    end
    if isThere then QUI_Anchoring._EndMove(frame, move) end
end

-- For a pin that has not worked out, when no secret was in the way. One that finds the frame out of reach asks for a pass,
-- whoever has claimed it. Otherwise nobody waits for a frame that is up to somebody else by now.
function unplaced.NotePin(key, frame, isTaken, owner)
    if unplaced.IsBlocked(frame) then
        unplaced.Note(key, "place")
    elseif InCombatLockdown() and not isTaken(key, frame, owner) then
        pendingAnchoredFrameUpdateAfterCombat = true
    end
end

-- Returns true when the frame was placed, nil when a secret was in the way, else false. isTaken, owner: see
-- PinFrameToTargetAbsolute. isCyclic: see TrackPinnedAnchor
local function PinCastbarAnchor(key, frame, pt, target, relPt, x, y, forceClear, isTaken, owner, isCyclic)
    TrackPinnedAnchor(frame, key, target, isCyclic)
    local rawScale, rawUIScale = frame:GetEffectiveScale(), UIParent:GetEffectiveScale()
    local scale = ns.Helpers.SafeToNumber(rawScale, 0)
    local uiScale = ns.Helpers.SafeToNumber(rawUIScale, 0)
    -- isSecret: where to, once it is pinned
    local ok, isSecret, py, isThere
    local move = QUI_Anchoring._GetMove(frame)
    if scale > 0 and uiScale > 0 then
        ok, isSecret, py, isThere = ns.Helpers.PinFrameToTargetAbsolute(
            frame, pt, target, relPt, x * scale / uiScale, y * scale / uiScale, forceClear, isTaken, key, owner, true)
    else
        local isSec = ActiveSecretPred()
        isSecret = isSec and (isSec(rawScale) or isSec(rawUIScale))
    end
    if ok then
        unplaced.SettlePin(frame, pt, isSecret, py, isThere, move)
        return true
    end
    if isSecret then
        unplaced.Note(key, "place", frame)
        return nil -- @secret-policy: defer-until-readable
    end
    unplaced.NotePin(key, frame, isTaken, owner)
    return false
end

local function ScheduleAnchorRoundedRefresh(frame)
    local isSec = nsHelpers and nsHelpers.IsSecretValue
    local uikit = ns.UIKit
    if (isSec and isSec(frame)) or not (frame and uikit and uikit.ScheduleRefreshRoundedSurfaces) then return end
    if type(frame) == "table" and not frame.GetObjectType then
        for i = 1, #frame do
            local item = frame[i]
            if not (isSec and isSec(item)) and item then
                uikit.ScheduleRefreshRoundedSurfaces(item)
            end
        end
        return
    end
    uikit.ScheduleRefreshRoundedSurfaces(frame)
end

-- visitedStack: as _resolveVisitedStack
local _roundedRefreshState = {
    depth = 0,
    visitedStack = {},
    queueStack = {},
    rootStack = {},
    childrenStack = {},
    followsFallbackStack = {},
    qTailStack = {},
}
_anchorGraph._roundedRefreshState = _roundedRefreshState

local function RunRoundedRefreshBody()
    local depth = _roundedRefreshState.depth
    local rootKey = _roundedRefreshState.rootStack[depth]
    local childrenOf = _roundedRefreshState.childrenStack[depth]
    local edgeFollowsFallback = _roundedRefreshState.followsFallbackStack[depth]
    local visited = _roundedRefreshState.visitedStack[depth]
    local queue = _roundedRefreshState.queueStack[depth]
    visited[rootKey] = true
    queue[1] = rootKey
    local qTail = 1
    _roundedRefreshState.qTailStack[depth] = 1
    local head = 1
    while head <= qTail do
        local parentKey = queue[head]
        head = head + 1
        local state = visited[parentKey]
        local fromBridge = (state == "bridge_queued")
        if fromBridge then
            visited[parentKey] = "bridge_done"
        end
        local kids = childrenOf[parentKey]
        if kids then
            for i = 1, #kids do
                local childKey = kids[i]
                if not fromBridge or (edgeFollowsFallback and edgeFollowsFallback[childKey] == true) then
                    local childState = visited[childKey]
                    if childState ~= true then
                        visited[childKey] = true
                        if childState == nil or childState == "bridge_done" then
                            qTail = qTail + 1
                            queue[qTail] = childKey
                            _roundedRefreshState.qTailStack[depth] = qTail
                        end
                        if childKey == "bossFrames" then
                            local frames, hasSecret = FRAME_RESOLVERS.bossFrames(true)
                            if hasSecret == true then
                                frames = ns.QUI_UnitFrames.frames
                                for j = 1, #unplaced.BOSS_UNITS do
                                    ScheduleAnchorRoundedRefresh(frames[unplaced.BOSS_UNITS[j]])
                                end
                            else
                                ScheduleAnchorRoundedRefresh(frames)
                            end
                        else
                            -- A child that raises says nothing about the frame that was placed.
                            local ok, childFrame = ns.SafeCall("best-effort-style", ResolveFrameForKey, childKey)
                            if ok then ScheduleAnchorRoundedRefresh(childFrame) end
                        end
                    end
                elseif visited[childKey] == nil and not FRAME_ANCHOR_FALLBACKS[childKey] then
                    local cFrame = ResolveFrameForVisibilityProbe(childKey)
                    local cVis = cFrame and nsHelpers.FrameVisibleSecure(cFrame, 0)
                    if cVis ~= true then
                        visited[childKey] = "bridge_queued"
                        qTail = qTail + 1
                        queue[qTail] = childKey
                        _roundedRefreshState.qTailStack[depth] = qTail
                    end
                end
            end
        end
        local fbKids = FALLBACK_DEPENDENTS[parentKey]
        if fbKids then
            for i = 1, #fbKids do
                local fbKey = fbKids[i]
                if visited[fbKey] == nil then
                    local fbFrame = ResolveFrameForVisibilityProbe(fbKey)
                    local fbVis = fbFrame and nsHelpers.FrameVisibleSecure(fbFrame, 0)
                    if fbVis ~= true then
                        visited[fbKey] = "bridge_queued"
                        qTail = qTail + 1
                        queue[qTail] = fbKey
                        _roundedRefreshState.qTailStack[depth] = qTail
                    end
                end
            end
        end
    end
end

local function ScheduleAnchoredDescendantsRoundedRefresh(rootKey)
    local uikit = ns.UIKit
    if not (uikit and uikit.ScheduleRefreshRoundedSurfaces) then return end
    local anchoringDB = QUICore and QUICore.db and QUICore.db.profile
        and QUICore.db.profile.frameAnchoring
    if not anchoringDB or not rootKey then return end
    rootKey = ResolveActiveAnchorKey(NormalizeParentKey(rootKey), anchoringDB)
    local childrenOf
    local edgeFollowsFallback
    if _anchorGraph.valid
        and _anchorGraph.db == anchoringDB
        and _anchorGraph.readers > 0
        and _anchorGraph.cachedGraphGen == _anchorGraph.graphGen
        and _anchorGraph.cachedResolverGen == _anchorGraph.resolverGen
    then
        childrenOf = _anchorGraph.childrenOf
        edgeFollowsFallback = _anchorGraph.edgeFollowsFallback
    else
        local graph = EnsureAnchorGraph(anchoringDB)
        childrenOf = graph.childrenOf
        edgeFollowsFallback = graph.edgeFollowsFallback
    end
    local savedReaders = _anchorGraph.readers
    _anchorGraph.readers = savedReaders + 1
    local depth = _roundedRefreshState.depth + 1
    _roundedRefreshState.depth = depth
    local visited = _roundedRefreshState.visitedStack[depth]
    local queue = _roundedRefreshState.queueStack[depth]
    if not visited then
        visited = {}
        _roundedRefreshState.visitedStack[depth] = visited
    end
    if not queue then
        queue = {}
        _roundedRefreshState.queueStack[depth] = queue
    end
    _roundedRefreshState.rootStack[depth] = rootKey
    _roundedRefreshState.childrenStack[depth] = childrenOf
    _roundedRefreshState.followsFallbackStack[depth] = edgeFollowsFallback
    _roundedRefreshState.qTailStack[depth] = 0
    local ok, err = xpcall(RunRoundedRefreshBody, IdentityErrHandler)
    for k in pairs(visited) do visited[k] = nil end
    local qTail = _roundedRefreshState.qTailStack[depth] or 0
    for i = qTail, 1, -1 do queue[i] = nil end
    _roundedRefreshState.rootStack[depth] = nil
    _roundedRefreshState.childrenStack[depth] = nil
    _roundedRefreshState.followsFallbackStack[depth] = nil
    _roundedRefreshState.qTailStack[depth] = nil
    _roundedRefreshState.depth = depth - 1
    _anchorGraph.readers = savedReaders
    if not ok then
        error(err, 0)
    end
end

-- Returns true only when both the live container and its mover were positioned. The second result is true when the
-- client has rejected that for the container. The mover is the frame of key, so both are up to whoever claims that one. A
-- module that has claimed the container alone sees to that, and the mover still gets its place. parentIsLive: parentFrame is
-- the container of other auras. hasCastbar, isCyclic: the results of HasCastbarAnchor(key)
local function PositionLiveAuraContainer(key, live, mover, pt, parentFrame, relPt, x, y, forceClear, isTaken, parentIsLive, hasCastbar, isCyclic)
    local isPinned = hasCastbar and not parentIsLive
    local positioned, isRejected = false, false
    local mayWrite, isBlocked = QUI_Anchoring._MayWrite(live, key, isTaken, mover)
    if mayWrite then
        if isPinned then
            positioned = PinCastbarAnchor(key, live, pt, parentFrame, relPt, x, y, forceClear, isTaken, mover, isCyclic)
        else
            local okC = ns.SafeCallMethod("best-effort-style", live, "ClearAllPoints")
            mayWrite, isBlocked = QUI_Anchoring._MayWrite(live, key, isTaken, mover)
            if mayWrite then
                positioned = ns.SafeCallMethod("best-effort-style", live, "SetPoint", pt, parentFrame, relPt, x, y) and okC
                isRejected = not positioned
                if isRejected and InCombatLockdown() then
                    pendingAnchoredFrameUpdateAfterCombat = true
                end
            end
        end
        ScheduleAnchorRoundedRefresh(live)
        ScheduleAnchoredDescendantsRoundedRefresh(key)
    end
    if isBlocked then unplaced.Note(key, "place") end
    mayWrite, isBlocked = QUI_Anchoring._MayWrite(mover, key, isTaken)
    if not mayWrite then
        if isBlocked then unplaced.Note(key, "place") end
        return false
    end
    if isPinned then
        if not PinCastbarAnchor(key, mover, pt, parentFrame, relPt, x, y, forceClear, isTaken, mover, isCyclic) then
            positioned = false
        end
    else
        local moverParent = parentFrame
        if moverParent and moverParent._quiHostMover then
            moverParent = moverParent._quiHostMover
        end
        mayWrite, isBlocked = SmoothSetPoint(mover, pt, moverParent, relPt, x, y, forceClear, key, isTaken)
        if not mayWrite then positioned = false end
        if isBlocked then unplaced.Note(key, "place") end
    end
    ScheduleAnchorRoundedRefresh(mover)
    return positioned, isRejected
end

-- What QUI_ReanchorFramePositionOnly has found out for the AnchorOrPin that follows.
function unplaced.HandOver(live, parentIsLive, hasCastbar, isCyclic)
    unplaced.live, unplaced.parentIsLive, unplaced.hasCastbar, unplaced.isCyclic = live, parentIsLive, hasCastbar, isCyclic
end

function unplaced.TakeHandedOver()
    local live, parentIsLive, hasCastbar, isCyclic = unplaced.live, unplaced.parentIsLive, unplaced.hasCastbar, unplaced.isCyclic
    unplaced.HandOver()
    return live, parentIsLive, hasCastbar, isCyclic
end

-- Returns true only when the frame was positioned, and nil when a secret was in the way of a pin. Raises
-- when the client rejects a write, but for the container of the auras: see above. isApply: nil for a call of
-- QUI_ReanchorFramePositionOnly, which places the frame of a claimed key as well. live, parentIsLive: the container that
-- whoever calls this has found next to frame, nil for none, and whether parentFrame is one. Nobody is asked for either of
-- them again: that could raise, or have another answer than the one that the caller goes by.
-- Any resolver may claim a frame or put it out of reach for the rest of the fight. So all of them are asked first, then who
-- the frame is up to, which may ask some more, and then whether the fight allows it, right before every write.
local function AnchorOrPin(key, frame, pt, parentFrame, relPt, x, y, forceClear, isApply, live, parentIsLive)
    local isTaken, hasCastbar, isCyclic = unplaced.IsTaken, nil, nil
    if isApply then
        hasCastbar, isCyclic = HasCastbarAnchor(key)
    else
        isTaken = unplaced.IsForeign
        live, parentIsLive, hasCastbar, isCyclic = unplaced.TakeHandedOver()
    end
    if unplaced.IsLeftAlone(key, "place", frame) then return false end
    local doClear = (forceClear == true) or _forceAnchorClear
    if live then
        return PositionLiveAuraContainer(key, live, frame, pt, parentFrame, relPt, x, y, doClear, isTaken, parentIsLive, hasCastbar, isCyclic)
    end
    local isPlaced, isBlocked = QUI_Anchoring._MayWrite(frame, key, isTaken)
    if isBlocked then unplaced.Note(key, "place") end
    if not isPlaced then return false end
    if parentFrame and parentFrame._quiHostMover then
        parentFrame = parentFrame._quiHostMover
    end
    if hasCastbar then
        local pinned = PinCastbarAnchor(key, frame, pt, parentFrame, relPt, x, y, doClear, isTaken, frame, isCyclic)
        ScheduleAnchorRoundedRefresh(frame)
        ScheduleAnchoredDescendantsRoundedRefresh(key)
        return pinned
    end
    pinnedAnchorFrames[frame] = nil
    if ParentRestricts(parentFrame)
        and (CASTBAR_ANCHOR_KEYS[key]
            or (IsDynamicSizeAnchorKey(key) and not FrameSelfRestricts(frame)))
    then
        local move = QUI_Anchoring._GetMove(frame)
        local pinned, isSecret, py, isThere = ns.Helpers.PinFrameToTargetAbsolute(frame, pt, parentFrame, relPt, x, y, doClear, isTaken, key, frame, true)
        if pinned then unplaced.SettlePin(frame, pt, isSecret, py, isThere, move) end
        ScheduleAnchorRoundedRefresh(frame)
        ScheduleAnchoredDescendantsRoundedRefresh(key)
        if not pinned and isSecret then
            unplaced.Note(key, "place", frame)
            return nil -- @secret-policy: defer-until-readable
        end
        if not pinned then unplaced.NotePin(key, frame, isTaken) end
        return pinned == true
    end
    isPlaced, isBlocked = SmoothSetPoint(frame, pt, parentFrame, relPt, x, y, doClear, key, isTaken)
    if isBlocked then unplaced.Note(key, "place") end
    ScheduleAnchorRoundedRefresh(frame)
    ScheduleAnchoredDescendantsRoundedRefresh(key)
    return isPlaced
end

-- Frames hidden through hideWithParent that are still to be shown again.
--   owner[frame]: the key that hid it
--                 false once that key has moved on from a live frame, which is shown at the end of the pass
--                 LOOSE once that key has no resolver any more: hidden until another key resolves to it
--   resting[frame]: its own module had it hidden before that, or has hidden it since. Only the return of
--                 the parent shows such a frame, not the end of the link: it may be switched off.
--   hiding:       the frame that is being hidden from here, to tell that call from one of the module
--   hooked[method][frame]: calls of that method by the module are noted
--   watched[frame]: those of all three methods are
--   orphans:      true while owner may hold a false
--   waiting[key]: the frame of key was missing when last looked for. "unlinked" when the saved entry of key is
--                 gone too, and the frame is shown once it is back.
--   parent[key]:  the frame that hid it last, or that key was last anchored to along with a link. nil when there
--                 was none. Another one in its place has no OnShow hook yet, and nothing is anchored to it.
--   former[key]:  the one before that link was gone, for a frame that is still hidden, as long as something else holds
--                 on to it
--   linkKey[key]: the key of the parent that parent[key] was found for
--   followed[key]: key was applied with a link. The frame or the parent it resolves to from then on may be
--                 another one, and the frame may have to be hidden.
--   retired[frame]: its module has thrown it away, and it was not hidden since
--   outcome[frame]: what came of the last hide from here. "hidden": nothing has touched the frame since.
--                 "back": something has shown it since. "bounced": it was shown again before the hide was
--                 over. nil once its module has hidden it itself.
--   stubborn[frame]: it bounced, or came back twice in a row, so another pass is no help. Until its module
--                 hides it: what shows it after that may be something else.
--   relapses[frame]: how often in a row its module hid a frame that had come back. A visibility driver
--                 does that all the time, so only the first MAX_RELAPSES give the frame another chance.
--   retrying[key]: key is applied again in the next frame, as nobody could tell whether its parent is visible
--   run[key]:     the number of that retry, out of runs so far. When it is another one by then, or none, that retry is
--                 over and done with.
-- hideWithParentHidden[key] is set as long as key owns one of them, and waiting[key] never without it.
-- No event tells of a frame that is back, replaced or added, so HiddenFramesNeedPass looks for those.
local hiddenByParent = {
    owner = setmetatable({}, { __mode = "k" }),
    resting = setmetatable({}, { __mode = "k" }),
    hooked = {
        Hide = setmetatable({}, { __mode = "k" }),
        Show = setmetatable({}, { __mode = "k" }),
        SetShown = setmetatable({}, { __mode = "k" }),
    },
    watched = setmetatable({}, { __mode = "k" }),
    hiding = nil,
    orphans = false,
    waiting = {},
    parent = {},
    linkKey = {},
    REPLACED = {},
    former = setmetatable({}, { __mode = "v" }),
    followed = {},
    retired = setmetatable({}, { __mode = "k" }),
    outcome = setmetatable({}, { __mode = "k" }),
    stubborn = setmetatable({}, { __mode = "k" }),
    relapses = setmetatable({}, { __mode = "k" }),
    retrying = {},
    run = {},
    runs = 0,
    MAX_RELAPSES = 3,
    LOOSE = {},
}

-- owner: a key, false or LOOSE as above, nil when the frame is no longer hidden.
function hiddenByParent.SetOwner(frame, owner)
    local owners = hiddenByParent.owner
    local previous = owners[frame]
    owners[frame] = owner
    if owner == false then
        hiddenByParent.orphans = true
    elseif owner and owner ~= hiddenByParent.LOOSE then
        hideWithParentHidden[owner] = true
        hiddenByParent.followed[owner] = true
    end
    if previous and previous ~= owner then
        for _, other in pairs(owners) do
            if other == previous then return end
        end
        hideWithParentHidden[previous] = nil
        hiddenByParent.waiting[previous], hiddenByParent.former[previous] = nil, nil
    end
end

-- parent: the frame that key goes by along with a link to parentKey now, nil for both when there is none
function hiddenByParent.SetParent(key, parent, parentKey)
    hiddenByParent.parent[key], hiddenByParent.linkKey[key] = parent, parentKey
    if parent then hiddenByParent.former[key] = nil end
end

-- Whether frame is shown, leaving its parents aside. nil when that cannot be read.
function hiddenByParent.IsFrameShown(frame)
    local isSec = ActiveSecretPred()
    local ok, shown = ns.SafeCallMethod("best-effort-style", frame, "IsShown")
    if not ok or (isSec and isSec(shown)) then return nil end -- @secret-policy: reject-secret-value
    return shown and true or false
end

-- The module of frame has hidden it itself, which ends whatever came of the last hide from here.
function hiddenByParent.NoteRelease(frame)
    local outcome = hiddenByParent.outcome[frame]
    if not outcome then return end
    local relapses
    if outcome ~= "hidden" then
        relapses = (hiddenByParent.relapses[frame] or 0) + 1
        if relapses > hiddenByParent.MAX_RELAPSES then return end
    end
    hiddenByParent.relapses[frame] = relapses
    hiddenByParent.outcome[frame] = nil
    hiddenByParent.stubborn[frame] = nil
end

-- These run after every Hide, Show and SetShown of a frame that was hidden from here once. A secret
-- argument says nothing about what the module wants.
function hiddenByParent.OnSetShown(frame, shown)
    if hiddenByParent.hiding == frame then return end
    local isSec = ActiveSecretPred()
    if isSec and isSec(shown) then return end -- @secret-policy: reject-secret-value
    if not shown then
        hiddenByParent.resting[frame] = true
        hiddenByParent.NoteRelease(frame)
    elseif hiddenByParent.IsFrameShown(frame) ~= false then
        -- An OnShow that hid the frame again has had the last word.
        hiddenByParent.resting[frame] = nil
        if hiddenByParent.outcome[frame] == "hidden" then hiddenByParent.outcome[frame] = "back" end
    end
end

function hiddenByParent.OnHide(frame)
    hiddenByParent.OnSetShown(frame, false)
end

function hiddenByParent.OnShow(frame)
    hiddenByParent.OnSetShown(frame, true)
end

function hiddenByParent.HookMethod(frame, method, hook)
    local hooked = hiddenByParent.hooked[method]
    if not hooked[frame] then
        hooked[frame] = ns.SafeCall("best-effort-style", hooksecurefunc, frame, method, hook) or nil
    end
    return hooked[frame]
end

-- A hook that failed is tried again the next time.
function hiddenByParent.Watch(frame)
    local hide = hiddenByParent.HookMethod(frame, "Hide", hiddenByParent.OnHide)
    local show = hiddenByParent.HookMethod(frame, "Show", hiddenByParent.OnShow)
    local setShown = hiddenByParent.HookMethod(frame, "SetShown", hiddenByParent.OnSetShown)
    hiddenByParent.watched[frame] = hide and show and setShown
end

-- Whether frame is up to a module right now, that has claimed key itself or that frame. The resolver of the parent, or
-- anything else since the apply has started, may have had it do so.
function hiddenByParent.IsLeft(key, frame)
    return hiddenByParent.IsTaken(key, frame) or QUI_Anchoring.claimedAnchorKeys[key] == true
end

-- Returns whether it was up to key.
function hiddenByParent.HideFrame(key, frame)
    if not hiddenByParent.watched[frame] then hiddenByParent.Watch(frame) end
    -- An answer that cannot be read does not prove that the frame was taken away from its module.
    local wasShown = hiddenByParent.IsFrameShown(frame)
    -- One that is out of reach is marked all the same, so the pass after the fight hides it.
    local mayWrite, isBlocked, isUnsure = QUI_Anchoring._MayWrite(frame, key, hiddenByParent.IsLeft, nil, true)
    if isBlocked then pendingAnchoredFrameUpdateAfterCombat = true end
    if isUnsure or not (mayWrite or isBlocked) then return false end
    if wasShown then
        hiddenByParent.resting[frame] = nil
    elseif hiddenByParent.owner[frame] == nil then
        hiddenByParent.resting[frame] = true
    end
    local isFirst = hiddenByParent.owner[frame] ~= key
    local outcome = hiddenByParent.outcome[frame]
    if isFirst then
        outcome = nil
        hiddenByParent.relapses[frame] = nil
    end
    hiddenByParent.retired[frame] = nil
    -- An OnHide that asks QUI_IsFrameHiddenByAnchor has to find the mark.
    hiddenByParent.SetOwner(frame, key)
    local outer = hiddenByParent.hiding
    hiddenByParent.hiding = frame
    if mayWrite and not ns.SafeCallMethod("best-effort-style", frame, "Hide") then
        pendingAnchoredFrameUpdateAfterCombat = true
    end
    hiddenByParent.hiding = outer
    if wasShown and hiddenByParent.IsFrameShown(frame) then
        hiddenByParent.outcome[frame] = "bounced"
        hiddenByParent.stubborn[frame] = true
    elseif wasShown or isFirst then
        -- Also "hidden" when something has shown the frame without a call that is noted.
        hiddenByParent.stubborn[frame] = outcome == "back" or outcome == "hidden" or nil
        hiddenByParent.outcome[frame] = "hidden"
    end
    return true
end

-- An OnHide may bring the parent back or end the link. The apply that follows only shows the frames that
-- were hidden by then, so the rest of a list is left alone once the parent is visible or that apply has let
-- go of the frame. One that was retired, or is left to a module that has claimed it, says nothing about the others.
-- Once a module has claimed key itself all of them are up to that one.
function hiddenByParent.Hide(key, resolved, parent)
    if resolved.GetObjectType then
        if not hiddenByParent.IsLeft(key, resolved) then hiddenByParent.HideFrame(key, resolved) end
        return
    end
    for i = 1, #resolved do
        local frame = resolved[i]
        if not hiddenByParent.IsLeft(key, frame) and hiddenByParent.HideFrame(key, frame) then
            if nsHelpers.FrameVisibleSecure(parent) == true then return end
            if hiddenByParent.owner[frame] ~= key and not hiddenByParent.retired[frame] then return end
        end
    end
end

-- Whether a module keeps frame as it is, which key has hidden, or false for a frame left behind.
function hiddenByParent.IsKept(key, frame)
    if key then return QUI_Anchoring.claimedAnchorKeys[key] == true end
    return hiddenByParent.IsOrphanClaimed(frame)
end

-- key: the owner of the frame, false for a frame left behind. The mark is gone while Show runs, so a
-- callback that hides the frame again sets a new one. A frame that is not shown keeps it, for the next apply
-- to try again. parentIsBack: the link stands and the parent is visible, nil when the link is gone. Nothing is asked for
-- any more before Show: once a module has claimed key the frame stays as it is until that is over.
function hiddenByParent.ShowFrame(key, frame, parentIsBack)
    local owners, resting = hiddenByParent.owner, hiddenByParent.resting
    if owners[frame] ~= key then return end
    -- Whoever is asked may show frame, or hide it.
    local isResting = resting[frame] and not parentIsBack
    local mayShow, isBlocked
    if isResting then
        mayShow = not hiddenByParent.IsKept(key, frame)
    else
        mayShow, isBlocked = QUI_Anchoring._MayWrite(frame, key, hiddenByParent.IsKept, nil, true)
    end
    -- By now another key may have taken it over, or its module may have hidden it itself.
    if owners[frame] ~= key then return end
    if mayShow then
        hiddenByParent.SetOwner(frame, nil)
        if isResting or (resting[frame] and not parentIsBack) then return end
        if ns.SafeCallMethod("best-effort-style", frame, "Show") then return end
        isBlocked = true
    end
    hiddenByParent.SetOwner(frame, key)
    if isBlocked then pendingAnchoredFrameUpdateAfterCombat = true end
end

-- Shows those of the frames key resolved to that it hid itself or took over. Frames nobody hid are not
-- touched, and those left behind are for ShowOrphans. parentIsBack: not true when no link hides them any more
function hiddenByParent.Show(key, resolved, parentIsBack)
    if not parentIsBack then
        hiddenByParent.SetParent(key)
        hiddenByParent.former[key], hiddenByParent.followed[key] = nil, nil
        hideWithParentUnreadableRetried[key] = nil
        hiddenByParent.EndRetry(key)
    end
    if resolved.GetObjectType then
        hiddenByParent.ShowFrame(key, resolved, parentIsBack)
        return
    end
    for i = 1, #resolved do hiddenByParent.ShowFrame(key, resolved[i], parentIsBack) end
end

-- Lets go of the frames key hid but does not resolve to any more. resolved: its frame or frame
-- list now.
function hiddenByParent.ReleaseReplaced(key, resolved)
    -- A look at a frame may run an apply that hides another one, so that comes before the loop.
    local count = resolved.GetObjectType and 0 or #resolved
    for frame, owner in pairs(hiddenByParent.owner) do
        if owner == key and frame ~= resolved then
            local kept = false
            for i = 1, count do
                if resolved[i] == frame then kept = true end
            end
            if not kept then hiddenByParent.SetOwner(frame, false) end
        end
    end
end

-- Whether frame, which key has hidden, is up to a module: that has claimed key, or the other key of the same tracker,
-- and as far as anybody can tell that one stands for the same frame.
function hiddenByParent.IsClaimed(key, frame)
    local claimed = QUI_Anchoring.claimedAnchorKeys
    if claimed[key] then return true end
    local twinKey = next(claimed) ~= nil and GetTrackerTwinKey(key)
    return twinKey and claimed[twinKey] and hiddenByParent.MayResolve(twinKey, frame) or false
end

-- Whether resolves(claimedKey, frame) says so for a key that is claimed. Any of the resolvers may have a module claim
-- another one, or let go of it, so the answers only count when that has not happened on the way. When it goes on and on
-- nobody can tell, and frame is left alone. key: the one that asks, nil for none. Once that is claimed itself its frame is
-- no longer up to any other one.
function hiddenByParent.IsClaimedBy(resolves, frame, key)
    local claimed = QUI_Anchoring.claimedAnchorKeys
    for _ = 1, unplaced.MAX_ASKS do
        local claimGen = nsHelpers.claimGen
        if key and claimed[key] then return false end
        local claimedKey = next(claimed)
        while claimedKey ~= nil do
            local isIt = resolves(claimedKey, frame)
            if nsHelpers.claimGen ~= claimGen then break end
            if isIt then return true end
            claimedKey = next(claimed, claimedKey)
        end
        if nsHelpers.claimGen == claimGen then return false end
    end
    return true
end

-- The same for a frame left behind, whose key is not known any more. A claimed key that cannot be read may stand for it.
function hiddenByParent.IsOrphanClaimed(frame, key)
    return hiddenByParent.IsClaimedBy(hiddenByParent.MayResolve, frame, key)
end

-- Whether a module has claimed frame by way of another key than key, which resolves to it as well. That one stays as it is
-- until the claim is over: key neither moves, hides nor shows it, nor takes it over. When a claimed key cannot be read
-- that only goes for a frame which is hidden for another key: any other one would never get its place.
function hiddenByParent.IsForeign(key, frame)
    local claimed = QUI_Anchoring.claimedAnchorKeys
    if next(claimed) == nil or claimed[key] then return false end
    local owner = hiddenByParent.owner[frame]
    if owner ~= nil and owner ~= key then return claimed[owner] or hiddenByParent.IsOrphanClaimed(frame, key) end
    return hiddenByParent.IsClaimedBy(hiddenByParent.DoesResolve, frame, key)
end
QUI_Anchoring._IsForeign = hiddenByParent.IsForeign

-- The same for showing and hiding. What key has hidden itself is up to key.
function hiddenByParent.IsTaken(key, frame)
    return hiddenByParent.owner[frame] ~= key and hiddenByParent.IsForeign(key, frame)
end

-- Leaves all of frames, the frame of key or its list, that a module has claimed that way to it. Returns whether there is one.
function hiddenByParent.SkipForeign(key, frames)
    if next(QUI_Anchoring.claimedAnchorKeys) == nil then return false end
    if frames.GetObjectType then return unplaced.IsSkipped(key, frames) end
    local hasForeign = false
    for i = 1, #frames do hasForeign = unplaced.IsSkipped(key, frames[i]) or hasForeign end
    return hasForeign
end

-- Whether a frame left behind was claimed at the end of the last pass and is not any more.
function hiddenByParent.HasFreeOrphan()
    if not hiddenByParent.orphans then return false end
    local frames, isFree = unplaced.TakeKeys(hiddenByParent.owner), false
    for i = 1, #frames do
        isFree = hiddenByParent.owner[frames[i]] == false and not hiddenByParent.IsOrphanClaimed(frames[i])
        if isFree then break end
    end
    unplaced.GiveKeys(frames)
    return isFree
end

-- Runs at the end of an apply or a pass: by then another key may have taken over the frame. One that a module has
-- claimed stays as it is for now. An OnShow may start another apply, which sees to the rest of the list as well.
function hiddenByParent.ShowOrphans()
    if not hiddenByParent.orphans then return end
    hiddenByParent.orphans = false
    local frames = unplaced.TakeKeys(hiddenByParent.owner)
    for i = 1, #frames do
        if hiddenByParent.owner[frames[i]] == false then hiddenByParent.ShowFrame(false, frames[i]) end
    end
    unplaced.GiveKeys(frames)
end

-- Whether a saved entry hides its frame along with a parent.
function hiddenByParent.IsLinked(settings)
    local parentKey = settings.parent
    return settings.hideWithParent and parentKey and parentKey ~= "screen" and parentKey ~= "disabled" and true or false
end

-- The same, the frame of that parent, whether the parent is secret, and whether that frame only stands in for it.
function hiddenByParent.LinkedParent(settings, anchoringDB)
    if not hiddenByParent.IsLinked(settings) then return false end
    return true, ResolveDirectParentFrame(settings.parent, anchoringDB)
end

-- For a key that is no longer hidden along with a parent, or has no entry any more, whether a module has claimed it or not.
-- One with a frame that is still hidden is followed until that is shown, and no pass is needed when the same link is back
-- by then.
function hiddenByParent.Unlink(key)
    local isHidden = hideWithParentHidden[key]
    hiddenByParent.former[key] = isHidden and (hiddenByParent.parent[key] or hiddenByParent.former[key]) or nil
    hiddenByParent.SetParent(key)
    hideWithParentUnreadableRetried[key] = nil
    hiddenByParent.EndRetry(key)
    if not isHidden then hiddenByParent.followed[key] = nil end
end

-- For a key that is linked to the parent parentKey now. Nothing holds on to the frame of the one before that any more, or
-- waits for it. REPLACED stands in for that one until an apply gets to the new one, so a pass still sees the difference.
function hiddenByParent.Relink(key, parentKey)
    if not hiddenByParent.parent[key] or hiddenByParent.linkKey[key] == parentKey then return end
    hiddenByParent.SetParent(key, hiddenByParent.REPLACED, parentKey)
    hideWithParentUnreadableRetried[key] = nil
    hiddenByParent.EndRetry(key)
end

-- One of both for key, which was applied with a link. settings: those of its entry, nil for none
function hiddenByParent.FollowLink(key, settings)
    if settings and hiddenByParent.IsLinked(settings) then
        hiddenByParent.Relink(key, settings.parent)
    else
        hiddenByParent.Unlink(key)
    end
end

-- The same for all of them.
function hiddenByParent.ForgetUnlinked(anchoringDB)
    for key in pairs(hiddenByParent.followed) do
        hiddenByParent.FollowLink(key, GetSavedFrameAnchorSettings(anchoringDB, key))
    end
end

-- The same for key when something is asked for it. What becomes of the frame is another matter: that may be missing or a
-- secret, or up to a module, or its resolver raises.
function hiddenByParent.CheckLink(key, settings)
    if not hiddenByParent.followed[key] then return end
    hiddenByParent.FollowLink(key, settings and unplaced.InForce(key, settings))
end

-- The parent that key was to be applied again for can be read by now, or it is the parent no more.
function hiddenByParent.EndRetry(key)
    hiddenByParent.run[key], hiddenByParent.retrying[key] = nil, nil
end

-- For an apply that cannot tell whether parent, the one that key is linked to, is visible. Tries again in the next frame,
-- but only once for as long as nothing else is found out about it.
function hiddenByParent.Retry(key, parent, parentKey)
    if hideWithParentUnreadableRetried[key] == parent then return end
    local run = hiddenByParent.runs + 1
    hideWithParentUnreadableRetried[key] = parent
    hiddenByParent.runs, hiddenByParent.run[key], hiddenByParent.retrying[key] = run, run, true
    C_Timer.After(0, function()
        if hiddenByParent.run[key] ~= run then return end
        hiddenByParent.EndRetry(key)
        if InCombatLockdown() then
            if hiddenByParent.IsRetryDue(key, parentKey) then unplaced.Note(key, "place") end
            return
        end
        local reapply = _G.QUI_ApplyFrameAnchor
        if reapply then reapply(key) end
    end)
end

-- For a key whose frame cannot be told right now. A pass is no help before that has changed, and CanReturn
-- finds out. A frame that no link keeps hidden is shown then, whatever its parent does.
function hiddenByParent.KeepPending(key, settings, isSecret)
    if hiddenByParent.IsLinked(settings) then hiddenByParent.followed[key] = true end
    if not hideWithParentHidden[key] then return end
    hiddenByParent.waiting[key] = not isSecret or nil
end

-- Whether frame is one of the boss frames, nil when it is none of those that can be read and another one is a secret. Their
-- resolver would have to make a list for that.
function hiddenByParent.IsBossFrame(frame)
    local isSec = ActiveSecretPred()
    local frames, hasSecret = ns.QUI_UnitFrames.frames, false
    for i = 1, #unplaced.BOSS_UNITS do
        local bossFrame = frames[unplaced.BOSS_UNITS[i]]
        if isSec and isSec(bossFrame) then
            hasSecret = true -- @secret-policy: reject-secret-value
        elseif bossFrame == frame then
            return true
        end
    end
    if hasSecret then return nil end
    return false
end

-- Whether key still resolves to a frame it hid, nil when the answer is secret. The second result is
-- true when it resolves to nothing at all.
function hiddenByParent.Resolves(key, frame)
    local isSec = ActiveSecretPred()
    local resolver = FRAME_RESOLVERS[key]
    local answer, isSecret, _
    if resolver and key == "bossFrames" then
        answer, isSecret = resolver(true)
        if isSecret == true then return hiddenByParent.IsBossFrame(frame), false end
    elseif resolver then
        answer = resolver()
    else
        answer, _, isSecret = ResolveCustomTrackerFrameForKey(key)
    end
    if isSecret or (isSec and isSec(answer)) then
        return nil -- @secret-policy: reject-secret-value
    end
    if not answer then return false, true end
    if answer.GetObjectType then return answer == frame, false end
    local hasSecret = false
    for i = 1, #answer do
        if isSec and isSec(answer[i]) then
            hasSecret = true -- @secret-policy: reject-secret-value
        elseif answer[i] == frame then
            return true
        end
    end
    if hasSecret then return nil end
    return false, false
end

-- Whether key resolves to frame, as far as that can be read.
function hiddenByParent.DoesResolve(key, frame)
    local ok, resolves = ns.SafeCall("best-effort-style", hiddenByParent.Resolves, key, frame)
    return ok and resolves == true
end

-- Whether key resolves to frame, or cannot be read, so that nobody can rule it out.
function hiddenByParent.MayResolve(key, frame)
    local ok, resolves = ns.SafeCall("best-effort-style", hiddenByParent.Resolves, key, frame)
    return not ok or resolves ~= false
end

-- A hidden frame that key resolves to becomes its own, unless a module has claimed it, or the key that hid it is still
-- saved for it and is not the other key of the same tracker.
function hiddenByParent.AdoptFrame(key, frame, anchoringDB)
    local owner = hiddenByParent.owner[frame]
    if not owner or owner == key then return end
    if owner ~= GetTrackerTwinKey(key) and GetSavedFrameAnchorSettings(anchoringDB, owner)
        and hiddenByParent.MayResolve(owner, frame)
    then
        return
    end
    if not hiddenByParent.IsLeft(key, frame) then hiddenByParent.SetOwner(frame, key) end
end

-- For the key being applied. What the other key of its tracker hid is settled along with it, as a
-- targeted apply never gets to that key.
function hiddenByParent.TakeOver(key, resolved, anchoringDB)
    if next(hiddenByParent.owner) == nil then return end
    if resolved.GetObjectType then
        hiddenByParent.AdoptFrame(key, resolved, anchoringDB)
    else
        for i = 1, #resolved do
            hiddenByParent.AdoptFrame(key, resolved[i], anchoringDB)
        end
    end
    local twinKey = GetTrackerTwinKey(key)
    if twinKey and hideWithParentHidden[twinKey] then hiddenByParent.Settle(twinKey, anchoringDB) end
end

-- For a key with hidden frames that was not applied: its entry is gone, or a canonical tracker took
-- over from it. What a module has claimed is settled once that is over.
function hiddenByParent.SettleKey(key, anchoringDB)
    if QUI_Anchoring.claimedAnchorKeys[key] then return end
    local settings = GetSavedFrameAnchorSettings(anchoringDB, key)
    if not settings then
        local frames = unplaced.TakeKeys(hiddenByParent.owner)
        for i = 1, #frames do
            local frame = frames[i]
            if hiddenByParent.owner[frame] == key and not hiddenByParent.IsClaimed(key, frame) then
                local resolves, isMissing = hiddenByParent.Resolves(key, frame)
                if resolves == nil then
                    hiddenByParent.waiting[key] = nil
                elseif isMissing then
                    hiddenByParent.waiting[key] = "unlinked"
                else
                    hiddenByParent.SetOwner(frame, false)
                end
            end
        end
        unplaced.GiveKeys(frames)
        return
    end
    local resolved, isSecret = ResolveApplyFrameForKey(key)
    if not resolved then
        hiddenByParent.KeepPending(key, settings, isSecret)
        return
    end
    hiddenByParent.ReleaseReplaced(key, resolved)
    if not hideWithParentHidden[key] then return end
    -- A frame shared with the canonical key is up to that key. When this pass did not get to it, CanReturn tells
    -- whether another one would.
    local canonKey = GetMigratedCustomTrackerKey(key)
    if canonKey then
        local _, canonFrame = HasLiveCanonicalCustomTrackerFrame(canonKey)
        if canonFrame == resolved then return end
    end
    hiddenByParent.waiting[key] = nil
    local isLinked, parent = hiddenByParent.LinkedParent(settings, anchoringDB)
    local visible
    if isLinked then
        -- For a parent that is missing or cannot be read CanReturn finds out when there is one to look at again.
        hiddenByParent.SetParent(key, parent, settings.parent)
        if not parent then return end
        InstallVisibilityHook(parent)
        visible = nsHelpers.FrameVisibleSecure(parent)
        if not visible then return end
    end
    hiddenByParent.Show(key, resolved, visible)
    -- No pass places a legacy tracker frame, and something may have moved it while it was hidden.
    if canonKey then
        legacyTrackerGuard.failures[key] = nil
        legacyTrackerGuard.Reapply(key)
    end
end

-- The same, and nothing that an apply has left undone is left of a key without an entry, whatever its resolver does.
function hiddenByParent.Settle(key, anchoringDB)
    ns.SafeCall("best-effort-style", hiddenByParent.SettleKey, key, anchoringDB)
    local settings = GetSavedFrameAnchorSettings(anchoringDB, key)
    if settings then
        hiddenByParent.CheckLink(key, settings)
        unplaced.CheckRetry(key, settings)
        return
    end
    hiddenByParent.Unlink(key)
    unplaced.Forget(key)
end

-- parents: has an entry for every key with a place in the graph. visited: the keys a subtree pass
-- went through, nil for a full pass.
function hiddenByParent.SettlePass(parents, anchoringDB, visited)
    local skipped
    for key in pairs(hideWithParentHidden) do
        if parents[key] == nil and (not visited or visited[key] ~= nil) then
            skipped = skipped or {}
            skipped[#skipped + 1] = key
        end
    end
    if skipped then
        for i = 1, #skipped do
            ns.SafeCall("best-effort-style", hiddenByParent.SettleKey, skipped[i], anchoringDB)
        end
    end
    hiddenByParent.ShowOrphans()
    hiddenByParent.ForgetUnlinked(anchoringDB)
    unplaced.ForgetDeleted(anchoringDB)
end

-- Whether the canonical key of a legacy tracker is saved next to it and its resolver answers with a secret: an
-- apply leaves the legacy key for later, too.
function hiddenByParent.IsTwinSecret(key, anchoringDB)
    local canonKey = GetMigratedCustomTrackerKey(key)
    if not canonKey or type(anchoringDB) ~= "table" or type(anchoringDB[canonKey]) ~= "table" then return false end
    local _, _, isSecret = HasLiveCanonicalCustomTrackerFrame(canonKey)
    return isSecret
end

-- The settings that a pass goes by for frame, the one of key, whose own are given. Those of the canonical tracker key
-- when it is the frame of that as well. nil when no pass shows or hides it: it anchors itself, or a module has claimed
-- the canonical key, or the frame by way of any other one.
function hiddenByParent.SettingsInCharge(key, frame, settings, anchoringDB)
    if UNSAFE_BLIZZARD_MANAGED_OVERRIDES[key] or SELF_ANCHORED_FRAMES[key] then return nil end
    local canonKey = GetMigratedCustomTrackerKey(key)
    if not canonKey or type(anchoringDB[canonKey]) ~= "table" then return settings end
    local _, canonFrame = HasLiveCanonicalCustomTrackerFrame(canonKey)
    if canonFrame ~= frame then return settings end
    if QUI_Anchoring.claimedAnchorKeys[canonKey] or hiddenByParent.IsTaken(canonKey, frame) then return nil end
    return GetSavedFrameAnchorSettings(anchoringDB, canonKey)
end

-- Whether a pass could do something for a key with hidden frames: its frame or its parent is back, the parent is
-- another one, or no link hides the frame any more. While a frame is missing or cannot be read there is nothing to
-- do. A parent that is visible has not told, as its OnShow could not be hooked, or as it was a secret.
function hiddenByParent.CanReturn(key, anchoringDB)
    local frames = hiddenByParent.ReadableFrames(key)
    if not frames or hiddenByParent.IsTwinSecret(key, anchoringDB) then return false end
    local settings = GetSavedFrameAnchorSettings(anchoringDB, key)
    if not settings then
        local owned, isLeft = unplaced.TakeKeys(hiddenByParent.owner), false
        for i = 1, #owned do
            isLeft = hiddenByParent.owner[owned[i]] == key and not hiddenByParent.IsClaimed(key, owned[i])
            if isLeft then break end
        end
        unplaced.GiveKeys(owned)
        return isLeft
    end
    settings = hiddenByParent.SettingsInCharge(key, frames, settings, anchoringDB)
    if not settings then return false end
    local isLinked, parent = hiddenByParent.LinkedParent(settings, anchoringDB)
    if not isLinked then return true end
    if not parent then return false end
    local visible = nsHelpers.FrameVisibleSecure(parent)
    if visible == nil then return false end
    return hiddenByParent.waiting[key] or visible or parent ~= (hiddenByParent.parent[key] or hiddenByParent.former[key])
end

-- Whether a pass still has to hide frame for key: nobody did, or its module has shown it since.
function hiddenByParent.IsInSight(key, frame)
    if hiddenByParent.retired[frame] or hiddenByParent.IsTaken(key, frame) then return false end
    if hiddenByParent.owner[frame] == nil then return true end
    return not hiddenByParent.stubborn[frame] and hiddenByParent.IsFrameShown(frame) == true
end

-- Whether a pass applies key, given that its entry is saved and nobody has claimed it.
function hiddenByParent.IsInPass(key, anchoringDB)
    if UNSAFE_BLIZZARD_MANAGED_OVERRIDES[key] or SELF_ANCHORED_FRAMES[key] then return false end
    local canonKey = GetMigratedCustomTrackerKey(key)
    if not canonKey or type(anchoringDB[canonKey]) ~= "table" then return true end
    local alive, _, isSecret = HasLiveCanonicalCustomTrackerFrame(canonKey)
    return not (alive or isSecret)
end

-- Whether no apply ever places the frame of key: it anchors itself, or it is up to the canonical key of its tracker.
function hiddenByParent.IsLeftToOthers(key, anchoringDB)
    if UNSAFE_BLIZZARD_MANAGED_OVERRIDES[key] or SELF_ANCHORED_FRAMES[key] then return true end
    local canonKey = GetMigratedCustomTrackerKey(key)
    if not canonKey or type(anchoringDB[canonKey]) ~= "table" then return false end
    local _, canonFrame = HasLiveCanonicalCustomTrackerFrame(canonKey)
    return canonFrame ~= nil and canonFrame == hiddenByParent.ReadableFrames(key)
end

-- Whether key is the legacy one of a tracker whose canonical key stands for another frame, given that it is not left to
-- others. No pass applies it, only legacyTrackerGuard.
function hiddenByParent.IsAside(key, anchoringDB)
    local canonKey = GetMigratedCustomTrackerKey(key)
    if not canonKey or type(anchoringDB[canonKey]) ~= "table" then return false end
    local _, canonFrame = HasLiveCanonicalCustomTrackerFrame(canonKey)
    return canonFrame ~= nil
end

-- The frame of key, or its list for the boss frames. nil when there is none, or when one of them is a secret:
-- that is enough for the apply to leave all of them for later. The second result is true for a secret.
function hiddenByParent.ReadableFrames(key)
    if key ~= "bossFrames" then
        local frame, isSecret = ResolveApplyFrameForKey(key)
        return frame, isSecret
    end
    local isSec = ActiveSecretPred()
    local resolver = FRAME_RESOLVERS[key]
    if not resolver then return nil, false end
    local frames, hasSecret, hasFailed = QUI_Anchoring._AskResolver(key, resolver, true)
    if hasFailed or hasSecret == true or (isSec and isSec(frames)) then return nil, true end -- @secret-policy: defer-until-readable
    if not frames then return nil, false end
    for i = 1, #frames do
        if isSec and isSec(frames[i]) then return nil, true end -- @secret-policy: defer-until-readable
    end
    return frames, false
end

-- For a retry that comes up in the fight, whether a pass would still get to key for that reason. linkKey: the parent that
-- key was linked to, nil when ResolveParentFrame has asked for the retry. Nobody goes by either once the entry is gone, or
-- goes by another parent, or a module sees to the frame.
function hiddenByParent.IsStillDue(key, linkKey)
    local profile = QUICore and QUICore.db and QUICore.db.profile
    local anchoringDB = profile and profile.frameAnchoring
    local settings = GetSavedFrameAnchorSettings(anchoringDB, key)
    if not settings or QUI_Anchoring.claimedAnchorKeys[key] then return false end
    if linkKey then
        if settings.parent ~= linkKey or not hiddenByParent.IsLinked(settings) then return false end
    elseif not unplaced.UsesRetry(key, settings) then
        return false
    end
    if not hiddenByParent.IsInPass(key, anchoringDB) then return false end
    local frames, isSecret = hiddenByParent.ReadableFrames(key)
    if not frames then return isSecret end
    return not (frames.GetObjectType and hiddenByParent.IsForeign(key, frames))
end

-- The same. A resolver that raises does not tell.
function hiddenByParent.IsRetryDue(key, linkKey)
    local ok, isDue = ns.SafeCall("best-effort-style", hiddenByParent.IsStillDue, key, linkKey)
    return not ok or isDue
end
QUI_Anchoring._IsRetryDue = hiddenByParent.IsRetryDue

-- Whether a pass would hide a frame of key while its parent is away: the frame is new, took the place of
-- another one or joined the list. Or move it, as another frame is the parent now and visible. False for
-- whatever a pass leaves alone, or it would run after every fight.
function hiddenByParent.CanHide(key, anchoringDB)
    local settings = GetSavedFrameAnchorSettings(anchoringDB, key)
    if not settings or not hiddenByParent.IsInPass(key, anchoringDB) then return false end
    local isLinked, parent, isSecretParent = hiddenByParent.LinkedParent(settings, anchoringDB)
    if not isLinked or isSecretParent then return false end
    local visible = nsHelpers.FrameVisibleSecure(parent)
    local known = hiddenByParent.parent[key]
    if visible == nil or (visible and (not known or parent == known)) then return false end
    local frames = hiddenByParent.ReadableFrames(key)
    if not frames then return false end
    if visible then return true end
    if frames.GetObjectType then return hiddenByParent.IsInSight(key, frames) end
    for i = 1, #frames do
        if hiddenByParent.IsInSight(key, frames[i]) then return true end
    end
    return false
end

-- For an apply that has found a frame which another key is claimed for: only what key has hidden itself follows the link.
function hiddenByParent.SettleForeign(key, frame, settings, anchoringDB)
    hiddenByParent.TakeOver(key, frame, anchoringDB)
    local isLinked, parent, isSecretParent = hiddenByParent.LinkedParent(settings, anchoringDB)
    if not isLinked then
        hiddenByParent.Show(key, frame)
        return
    end
    hiddenByParent.followed[key] = true
    if isSecretParent then return end
    if parent then InstallVisibilityHook(parent) end
    hiddenByParent.SetParent(key, parent, settings.parent)
    local visible = nsHelpers.FrameVisibleSecure(parent)
    if visible then
        hiddenByParent.Show(key, frame, true)
    elseif visible == false then
        hiddenByParent.Hide(key, frame, parent)
    end
end

-- What a pass would do about the frames of key that a module had claimed at the last apply. The first result is true when it
-- would place one of them: the claim is over, or has moved on, or that frame is no longer the one of key. For a list that is
-- also when another one is claimed: a frame that nobody has placed yet may be there for the one before. The second one is
-- true when it would let go of one that was claimed since. frames: the frame of key by now, or its list. The container of
-- the auras may be claimed on its own. While that is a secret a pass leaves everything alone. skipped: those frames
function hiddenByParent.LookAtSkipped(key, frames, skipped)
    local isList = not frames.GetObjectType
    local live, _, isSecretLive = LiveAuraContainerFor(key)
    if isSecretLive then return false, false end -- @secret-policy: defer-until-readable
    local isBack, isTaken, foreign, before = false, false, 0, 0
    for i = 1, isList and #frames or live and 2 or 1 do
        local frame = isList and frames[i] or i == 2 and live or frames
        if hiddenByParent.IsForeign(key, frame) then
            foreign = foreign + 1
            isBack = isBack or (isList and not skipped[frame])
            isTaken = isTaken or QUI_Anchoring.layoutOwnedFrames[frame] == key
        else
            isBack = isBack or skipped[frame] == true
        end
    end
    for _ in pairs(skipped) do before = before + 1 end
    return isBack or foreign == 0 or foreign < before, isTaken
end

-- Whether a pass would place a frame of key that the last apply has left to a module which had claimed it, or let go of
-- another one, and whether that is for legacyTrackerGuard. The same exceptions as in LookAtPlace. skipped, gen: skipped[key]
-- and skipGens[key]. The answer only counts when that is still the same afterwards.
function hiddenByParent.LookAtClaims(key, anchoringDB, skipped, gen)
    local settings = GetSavedFrameAnchorSettings(anchoringDB, key)
    if not settings then
        unplaced.Forget(key)
        return false
    end
    local ops = pendingCombatConsumerOps[key]
    if ops and ops.guard then return false end
    if hiddenByParent.IsLeftToOthers(key, anchoringDB) then
        unplaced.Unskip(key, gen)
        return false
    end
    local isAside = hiddenByParent.IsAside(key, anchoringDB)
    local frames = (isAside or hiddenByParent.IsInPass(key, anchoringDB)) and hiddenByParent.ReadableFrames(key)
    if not frames then return false end
    local canTakeBack, canLetGo = hiddenByParent.LookAtSkipped(key, frames, skipped)
    if canTakeBack and not canLetGo then
        local isLinked, parent = hiddenByParent.LinkedParent(settings, anchoringDB)
        canTakeBack = not isLinked or nsHelpers.FrameVisibleSecure(parent) == true
    end
    return canTakeBack or canLetGo, isAside
end

-- The same, whatever a look at the frames has run in between. An apply of key starts over with what it leaves to others, so
-- they are looked at again then. When that goes on and on nobody can tell, and all of it stays as it is until the next time.
function hiddenByParent.CanTakeBack(key, anchoringDB, skipped)
    for _ = 1, unplaced.MAX_ASKS do
        local gen = unplaced.skipGens[key]
        local canTakeBack, isAside = hiddenByParent.LookAtClaims(key, anchoringDB, skipped, gen)
        if unplaced.skipGens[key] == gen then
            if canTakeBack and isAside then latchCombatConsumerOp(key, "guard", legacyTrackerGuard.Reapply) end
            return canTakeBack
        end
        skipped = unplaced.skipped[key]
        if not skipped then return false end
    end
    return false
end

-- Whether a pass would do something for key that a secret has kept an apply from, and whether that is for legacyTrackerGuard.
-- False while a link hides the frame: the return of the parent runs a pass of its own. gen: see IsReady
function hiddenByParent.LookAtPlace(key, anchoringDB, entry, gen)
    if QUI_Anchoring.claimedAnchorKeys[key] and not unplaced.position[key] then return false end
    local settings = GetSavedFrameAnchorSettings(anchoringDB, key)
    if not settings then
        unplaced.Forget(key)
        return false
    end
    if unplaced.IsPositionOwed(key) then return unplaced.CanReposition(key, entry, settings) end
    local parentKey = settings.parent
    local isScreen = not parentKey or parentKey == "screen" or parentKey == "disabled"
    if isScreen then entry.parent = nil end
    if not (settings.autoWidth and not isScreen or GetCastbarConfiguredWidth(key)) then entry.width = nil end
    if not settings.autoHeight then entry.height = nil end
    if next(entry) == nil or hiddenByParent.IsLeftToOthers(key, anchoringDB) then
        unplaced.DropPlace(key, entry, gen)
        unplaced.SetSize(key, entry, gen, "width")
        unplaced.SetSize(key, entry, gen, "height")
        return false
    end
    -- the replay of ReapplyGuardedFrame applies key without a pass
    local ops = pendingCombatConsumerOps[key]
    if ops and ops.guard then return false end
    local isAside = hiddenByParent.IsAside(key, anchoringDB)
    local frames = (isAside or hiddenByParent.IsInPass(key, anchoringDB)) and hiddenByParent.ReadableFrames(key)
    if not frames or (frames.GetObjectType and hiddenByParent.IsForeign(key, frames)) then return false end
    local isLinked, parent = hiddenByParent.LinkedParent(settings, anchoringDB)
    if isLinked and nsHelpers.FrameVisibleSecure(parent) ~= true then return false end
    return unplaced.IsReady(key, entry, gen, settings, anchoringDB, frames), isAside
end

-- The same, whatever a look at the frame has run in between, as in CanTakeBack.
function hiddenByParent.CanPlace(key, anchoringDB, entry)
    for _ = 1, unplaced.MAX_ASKS do
        local gen = unplaced.gens[key]
        local canPlace, isAside = hiddenByParent.LookAtPlace(key, anchoringDB, entry, gen)
        if unplaced.gens[key] == gen then
            unplaced.Tidy(key, entry)
            if canPlace and isAside then latchCombatConsumerOp(key, "guard", legacyTrackerGuard.Reapply) end
            return canPlace
        end
        entry = unplaced.entries[key]
        if not entry then return false end
    end
    return false
end

-- Whether key waits for something that may be there a moment after the fight. Nobody can tell whether there is ever going
-- to be a MAYBE size. And the parent of a frame that is hidden along with it sees to the place once it is back, as does
-- the module that has claimed the frame by way of another key.
function unplaced.IsOpen(key, anchoringDB, entry)
    if entry.frame or entry.parent == true then return true end
    if not entry.place and not entry.parent and entry.width ~= true and entry.width ~= unplaced.STAND_IN and entry.height ~= true then return false end
    local settings = GetSavedFrameAnchorSettings(anchoringDB, key)
    if not settings then return false end
    local isLinked, parent, isSecretParent = hiddenByParent.LinkedParent(settings, anchoringDB)
    if isLinked and not isSecretParent and nsHelpers.FrameVisibleSecure(parent) == false and not unplaced.IsPositionOwed(key) then
        return false
    end
    local frames = hiddenByParent.ReadableFrames(key)
    return not (frames and frames.GetObjectType and hiddenByParent.IsForeign(key, frames))
end

function QUI_Anchoring:HiddenFramesNeedPass()
    local profile = QUICore and QUICore.db and QUICore.db.profile
    local anchoringDB = profile and profile.frameAnchoring
    if not anchoringDB then return false end
    unplaced.ForgetDeleted(anchoringDB)
    hiddenByParent.ForgetUnlinked(anchoringDB)
    if hiddenByParent.HasFreeOrphan() then return true end
    return unplaced.IsAny(hideWithParentHidden, hiddenByParent.CanReturn, anchoringDB)
        or unplaced.IsAny(hiddenByParent.followed, hiddenByParent.CanHide, anchoringDB)
        or unplaced.IsAny(unplaced.entries, hiddenByParent.CanPlace, anchoringDB, true)
        or unplaced.IsAny(unplaced.skipped, hiddenByParent.CanTakeBack, anchoringDB)
end

-- Whether nobody can tell if the link of key hides its frame, since that frame or the parent is a secret.
function hiddenByParent.IsUntold(key, anchoringDB)
    local settings = GetSavedFrameAnchorSettings(anchoringDB, key)
    local isLinked, parent, isSecretParent, isStandIn
    if settings then isLinked, parent, isSecretParent, isStandIn = hiddenByParent.LinkedParent(settings, anchoringDB) end
    if isLinked and (isSecretParent or isStandIn or nsHelpers.FrameVisibleSecure(parent) == nil) then return true end
    local _, isSecret = hiddenByParent.ReadableFrames(key)
    return isSecret or hiddenByParent.IsTwinSecret(key, anchoringDB)
end

-- Whether nobody can tell if a module has let go of a frame of key that the last apply has left to it, since that one is a
-- secret by now.
function hiddenByParent.IsSkipUntold(key, anchoringDB)
    local _, _, isSecret = LiveAuraContainerFor(key)
    if not isSecret then _, isSecret = hiddenByParent.ReadableFrames(key) end
    return isSecret or hiddenByParent.IsTwinSecret(key, anchoringDB)
end

-- Whether a secret has kept a frame from its place, or leaves open whether a link hides it, which parent it has or who has
-- claimed it. Unlike HiddenFramesNeedPass it does not ask whether the secret is gone, which may be the case a moment after
-- the fight.
function QUI_Anchoring:HasUnplacedFrames()
    local profile = QUICore and QUICore.db and QUICore.db.profile
    local anchoringDB = profile and profile.frameAnchoring
    if anchoringDB then
        unplaced.ForgetDeleted(anchoringDB)
        hiddenByParent.ForgetUnlinked(anchoringDB)
    end
    if next(resolveUnreadableRetried) ~= nil then return true end
    return unplaced.IsAny(unplaced.entries, unplaced.IsOpen, anchoringDB, true, true)
        or unplaced.IsAny(hiddenByParent.followed, hiddenByParent.IsUntold, anchoringDB)
        or unplaced.IsAny(unplaced.skipped, hiddenByParent.IsSkipUntold, anchoringDB, false, true)
end

-- For the OnHide of a frame: whether it is hidden along with its parent right now, and not by a module.
function QUI_Anchoring:IsHiding(frame)
    return hiddenByParent.hiding == frame
end

-- For modules that hide a frame because QUI_IsFrameHiddenByAnchor says so: whether they would show it
-- otherwise. That Hide alone reads as if they had switched the frame off. A secret says nothing, so what was
-- known before stands.
function QUI_Anchoring:NoteWanted(frame, isWanted)
    local isSec = ActiveSecretPred()
    if isSec and isSec(isWanted) then return end -- @secret-policy: reject-secret-value
    hiddenByParent.resting[frame] = not isWanted or nil
end

-- For modules that delete, pool or rebuild a frame: hideWithParent has no say in it any more. Without
-- this a frame that its key no longer resolves to counts as swapped out, and is shown again.
function QUI_Anchoring:RetireFrame(frame)
    if hiddenByParent.owner[frame] ~= nil then
        hiddenByParent.retired[frame] = true
        hiddenByParent.SetOwner(frame, nil)
    end
end

-- One that a module has claimed is left behind, and seen to once that is over.
function hiddenByParent.Reclaim(key, frame)
    local owner = hiddenByParent.owner[frame]
    if owner == hiddenByParent.LOOSE or hiddenByParent.waiting[owner] == "unlinked" then
        if hiddenByParent.IsTaken(key, frame) then
            hiddenByParent.SetOwner(frame, false)
            return
        end
        hiddenByParent.SetOwner(frame, key)
        hiddenByParent.waiting[key] = true
    end
end

-- The resolver of key is gone. Its hidden frames are deleted, or go by another key from now on.
function QUI_Anchoring:LoosenHiddenFrames(key)
    for frame, owner in pairs(hiddenByParent.owner) do
        if owner == key then hiddenByParent.SetOwner(frame, hiddenByParent.LOOSE) end
    end
end

-- key got a resolver for frames that no other key answers for any more. resolved: its frame or frame
-- list.
function QUI_Anchoring:ReclaimHiddenFrames(key, resolved)
    if resolved.GetObjectType then
        hiddenByParent.Reclaim(key, resolved)
        return
    end
    local isSec = ActiveSecretPred()
    for i = 1, #resolved do
        if not (isSec and isSec(resolved[i])) then
            hiddenByParent.Reclaim(key, resolved[i])
        end
    end
end

-- A secret answer says nothing about the frame of key: it stays owned, and the rest waits until it can be read.
local function DeferSecretFrame(self, key, settings)
    local prevOwned = self._prevOwnedByKey and self._prevOwnedByKey[key]
    if prevOwned then
        SetFrameOverride(prevOwned, true, key)
    end
    unplaced.Defer(key, "frame", settings)
    hiddenByParent.KeepPending(key, settings, true)
end

local function RunApplyFrameAnchorBody()
    local d = _applyAliasCtx.depth
    return QUI_Anchoring._ApplyFrameAnchorInner(
        _applyAliasCtx.selfStack[d],
        _applyAliasCtx.keyStack[d],
        _applyAliasCtx.settingsStack[d],
        _applyAliasCtx.forceStack[d]
    )
end

-- inPass is set only by the loop of a running pass, which holds an alias scope open and has
-- it emptied after every key. Any other call opens its own scope, also when a callback makes
-- it during a pass: ancestors may have been edited since the graph of that pass was built.
-- Outside of a pass it returns true when there is nothing to try again later, see below. The frame of
-- a claimed key is placed by its module.
function QUI_Anchoring:ApplyFrameAnchor(key, settings, forceReapply, inPass)
    if type(settings) ~= "table" then return end
    -- Unit tests load this function without the hidden frames and the alias helpers above it.
    if hiddenByParent then hiddenByParent.CheckLink(key, settings) end
    if self.claimedAnchorKeys[key] then
        unplaced.CheckRetry(key, settings)
        return true
    end
    if inPass then
        QUI_Anchoring._ApplyFrameAnchorInner(self, key, settings, forceReapply)
        ClearAliasScope(_applyAliasCtx.active)
        return
    end
    if not QUI_Anchoring._applyAliasCtx then
        return QUI_Anchoring._ApplyFrameAnchorInner(self, key, settings, forceReapply)
    end
    local d, prevActive = OpenAliasScope()
    _applyAliasCtx.selfStack[d] = self
    _applyAliasCtx.keyStack[d] = key
    _applyAliasCtx.settingsStack[d] = settings
    _applyAliasCtx.forceStack[d] = forceReapply
    local ok, isSettled = xpcall(RunApplyFrameAnchorBody, IdentityErrHandler)
    CloseAliasScope(d, prevActive)
    unplaced.CheckRetry(key, settings)
    if not ok then
        error(isSettled, 0)
    end
    hiddenByParent.ShowOrphans()
    return isSettled
end

-- HasCastbarAnchor for a caller that already holds the DB and the entry's parent.
local function KeyHasCastbarAnchor(key, anchoringDB, parentKey, hasOverrideTree)
    if not parentKey or parentKey == "screen" or parentKey == "disabled" then
        return CASTBAR_ANCHOR_KEYS[key] == true
    end
    if not hasOverrideTree and type(anchoringDB) == "table" then
        local hasCastbar = WalkPlainCastbarChain(anchoringDB, parentKey)
        if hasCastbar ~= nil then
            return hasCastbar or CASTBAR_ANCHOR_KEYS[key] == true
        end
    end
    return (HasCastbarAnchor(key))
end

-- Only reached through ApplyFrameAnchor, which has already validated settings and
-- claimed keys. Returns true when a legacy tracker frame is in its place, or has none to go to for now:
-- it is missing, hidden along with its parent, or the canonical key has taken over. For any other result
-- the caller has to try again: false when the frame could not be placed, nil when an answer is secret or
-- cannot be read yet. Other keys may return any of them, a pass sees to those.
function QUI_Anchoring._ApplyFrameAnchorInner(self, key, settings, forceReapply)
    -- Direct callers can pass a saved anchor or a computed position that
    -- already includes offsets such as the current raid size adjustment.
    local profile = QUICore and QUICore.db and QUICore.db.profile
    local anchoringDB = profile and profile.frameAnchoring
    local overrides = ns.Settings and ns.Settings.Overrides
    local hasOverrideTree = overrides and overrides.tree
    if hasOverrideTree and anchoringDB and rawget(anchoringDB, key) == settings then
        settings = overrides:Anchor(key, settings)
    end

    local isSecVal = ActiveSecretPred()
    local keyMayBeCustom = type(key) == "string" and #key > 14 and strbyte(key, 1) == 99
    local resolved, resolvedSecret, resolvedFromMigrated
    -- Unit tests load this function without the hidden frames.
    local gen, skipGen, widthGen, heightGen
    if hiddenByParent then
        skipGen = unplaced.skipGens[key]
        gen, widthGen, heightGen = unplaced.TakeSizes(key)
    end
    local directResolver = FRAME_RESOLVERS and FRAME_RESOLVERS[key]
    if directResolver and key ~= "bossFrames" then
        resolved = directResolver()
        if isSecVal and isSecVal(resolved) then
            resolved = nil
            resolvedSecret = true
        elseif type(resolved) == "table" and not resolved.GetObjectType then
            resolved = resolved[1]
            if isSecVal and isSecVal(resolved) then
                resolved = nil
                resolvedSecret = true
            end
        end
    else
        if not HasFrameResolverForKey(key) then
            local prevOwned = self._ownedFrameByKey[key]
            if prevOwned then
                SetFrameOverride(prevOwned, false, key)
            end
            return
        end
        if key == "bossFrames" then
            local hasSecret
            resolved, hasSecret = FRAME_RESOLVERS[key](true)
            if hasSecret == true or (isSecVal and isSecVal(resolved)) then
                resolved = nil
                resolvedSecret = true
            end
        else
            resolved, resolvedSecret, resolvedFromMigrated = ResolveApplyFrameForKey(key, true)
            if not resolvedSecret and isSecVal and isSecVal(resolved) then
                resolved = nil
                resolvedSecret = true
            end
        end
    end
    if keyMayBeCustom and key:sub(1, 20) == "cdmCustom_customBar_" then
        -- This answer decides which alias of the tracker is live for the rest of the apply.
        RememberScopeFrame(key, resolved, resolvedSecret)
    end
    if resolvedSecret then
        DeferSecretFrame(self, key, settings)
        return -- @secret-policy: reject-secret-value
    end
    if not resolved then
        local prevOwned = self._ownedFrameByKey[key]
        if prevOwned then
            SetFrameOverride(prevOwned, false, key)
        end
        if keyMayBeCustom then
            ReleaseSupersededAliasOwnership(self, key, nil)
        end
        hiddenByParent.KeepPending(key, settings)
        return true
    end

    if type(resolved) == "table" and not resolved.GetObjectType then
        for i = 1, #resolved do
            if isSecVal and isSecVal(resolved[i]) then
                DeferSecretFrame(self, key, settings)
                return -- @secret-policy: reject-secret-value
            end
        end
    end

    local owedPlace, wasSkipped
    if hiddenByParent then
        wasSkipped = unplaced.skipped[key] ~= nil
        owedPlace = unplaced.Clear(key, resolved, gen, skipGen)
        if hideWithParentHidden[key] then
            hiddenByParent.waiting[key] = nil
            hiddenByParent.ReleaseReplaced(key, resolved)
        end
    end

    if keyMayBeCustom and key:sub(1, 14) == "customTracker:" then
        local migratedKey = "cdmCustom_customBar_" .. key:sub(15)
        if profile and type(profile.frameAnchoring) == "table"
            and type(profile.frameAnchoring[migratedKey]) == "table"
        then
            if resolvedFromMigrated then
                ReleaseReplacedFrame(self, key, resolved)
                return true
            end
            if directResolver then
                local _, migratedFrame, migratedSecret = HasLiveCanonicalCustomTrackerFrame(migratedKey)
                if migratedSecret then
                    DeferSecretFrame(self, key, settings)
                    return -- @secret-policy: reject-secret-value
                end
                if migratedFrame == resolved then
                    ReleaseReplacedFrame(self, key, resolved)
                    return true
                end
            end
        end
    end

    if UNSAFE_BLIZZARD_MANAGED_OVERRIDES[key] then
        SetFrameOverride(resolved, true, key)
        return
    end

    if SELF_ANCHORED_FRAMES[key] then
        SetFrameOverride(resolved, true, key)
        return
    end

    SetFrameOverride(resolved, true, key)
    if hiddenByParent and hiddenByParent.SkipForeign(key, resolved) and resolved.GetObjectType then
        hiddenByParent.SettleForeign(key, resolved, settings, anchoringDB)
        return true
    end
    -- What a module had until now has not got its size either. That is owed until the client has accepted it.
    if wasSkipped then widthGen, heightGen = unplaced.DeferSize(key, settings, widthGen, heightGen) end
    if keyMayBeCustom then
        ReleaseSupersededAliasOwnership(self, key, resolved)
    end
    if hiddenByParent then
        hiddenByParent.TakeOver(key, resolved, anchoringDB)
    end

    if InCombatLockdown() and not ns._inInitSafeWindow then
        local restricted = false
        if type(resolved) == "table" and not resolved.GetObjectType then
            for i = 1, #resolved do
                if ns.Helpers.FrameMutationRestricted(resolved[i])
                    and not (hiddenByParent and unplaced.IsSkipped(key, resolved[i]))
                then
                    restricted = true
                    break
                end
            end
        elseif ns.Helpers.FrameMutationRestricted(resolved) then
            restricted = true
        end
        if not restricted and FORBIDDEN_AURA_KEYS[key] then
            local live, liveSecret = unplaced.ContainerOf(key, resolved)
            if liveSecret or (live and ns.Helpers.FrameMutationRestricted(live) and not unplaced.IsSkipped(key, live)) then
                restricted = true
            end
        end
        if restricted then
            pendingAnchoredFrameUpdateAfterCombat = true
            if hiddenByParent then unplaced.Defer(key, "place", settings) end
            return
        end
    end

    local parentKey = settings.parent
    local parentIsSentinel = not parentKey or parentKey == "screen" or parentKey == "disabled"

    local parentFrame, chainSettings
    local parentIsDirect = false
    -- whether a legacy tracker stands in for the parent
    local isStandIn = false
    local isProvisional = false
    local hidesWithParent = settings.hideWithParent and not parentIsSentinel
    if not hidesWithParent and hiddenByParent then
        hiddenByParent.Show(key, resolved)
    end
    if hidesWithParent then
        local directParent, directSecret
        if ResolveDirectParentFrame then
            directParent, directSecret, isStandIn = ResolveDirectParentFrame(parentKey, profile and profile.frameAnchoring)
        else
            directParent, directSecret = ResolveFrameForKey(parentKey)
        end
        if directParent then
            InstallVisibilityHook(directParent)
        end
        local directVisible
        if directSecret then
            directVisible = nil
        else
            directVisible = ns.Helpers.FrameVisibleSecure(directParent)
        end
        -- Also for a parent that cannot be told yet: it may turn out to be hidden.
        hiddenByParent.followed[key] = true
        if directVisible == nil then
            -- What is hidden stays that way: CanReturn and CanHide find out once the parent can be read.
            if directSecret then
                unplaced.Defer(key, "parent", settings)
                return -- @secret-policy: reject-secret-value
            end
            if InCombatLockdown() then
                unplaced.Defer(key, "place", settings)
                return
            end
            hiddenByParent.SetParent(key, directParent, parentKey)
            hiddenByParent.Retry(key, directParent, parentKey)
        else
            hideWithParentUnreadableRetried[key] = nil
            hiddenByParent.EndRetry(key)
            if not directVisible then
                hiddenByParent.SetParent(key, directParent, parentKey)
                -- The apply that follows once the parent is back owes it all the same. An OnHide may bring that about.
                if owedPlace then unplaced.EntryOf(key).place = true end
                hiddenByParent.Hide(key, resolved, directParent)
                return true
            end
            hiddenByParent.SetParent(key, directParent, parentKey)
            hiddenByParent.Show(key, resolved, true)
        end
        parentFrame = directParent
        parentIsDirect = directParent ~= nil
    elseif settings.keepInPlace and not parentIsSentinel then
        local directParent, directSecret
        if ResolveDirectParentFrame then
            directParent, directSecret, isStandIn = ResolveDirectParentFrame(parentKey, profile and profile.frameAnchoring)
        else
            directParent, directSecret = ResolveFrameForKey(parentKey)
        end
        if directSecret then
            unplaced.Defer(key, "parent", settings)
            return -- @secret-policy: reject-secret-value
        end
        if directParent then
            InstallVisibilityHook(directParent)
        end
        parentFrame = directParent or UIParent
        parentIsDirect = directParent ~= nil
    elseif CASTBAR_ANCHOR_KEYS[key] then
        local directParent, directSecret
        if ResolveDirectParentFrame then
            directParent, directSecret, isStandIn = ResolveDirectParentFrame(settings.parent, profile and profile.frameAnchoring)
        else
            directParent, directSecret = ResolveFrameForKey(settings.parent)
        end
        if directSecret then
            unplaced.Defer(key, "parent", settings)
            return -- @secret-policy: reject-secret-value
        end
        parentFrame = directParent or UIParent
        parentIsDirect = directParent ~= nil
    else
        local parentUnreadable
        parentFrame, chainSettings, parentUnreadable, parentIsDirect, isStandIn = ResolveParentFrame(settings.parent, key)

        if parentUnreadable then
            if not parentFrame or InCombatLockdown() then
                unplaced.Defer(key, parentFrame and "place" or "parent", settings)
                return -- @secret-policy: reject-secret-value
            end
            -- Another parent may take over once this one can be read.
            isProvisional = true
        end
    end

    local parentIsLive = false
    if FORBIDDEN_AURA_KEYS[key] and parentKey and FORBIDDEN_AURA_KEYS[parentKey] then
        local liveParent, _, liveParentSecret = LiveAuraContainerFor(parentKey)
        if liveParentSecret then
            unplaced.Defer(key, "place", settings)
            return -- @secret-policy: reject-secret-value
        end
        if liveParent then
            parentFrame, parentIsLive = liveParent, true
        end
    end

    local point = chainSettings and chainSettings.point or settings.point or "CENTER"
    local relative = chainSettings and chainSettings.relative or settings.relative or "CENTER"
    local offsetX = chainSettings and chainSettings.offsetX or settings.offsetX or 0
    local offsetY = chainSettings and chainSettings.offsetY or settings.offsetY or 0
    -- Next to the parent of another entry nothing else of its own counts.
    if chainSettings then settings = unplaced.NO_SETTINGS end

    local isLegacyCenter = point == "CENTER" and relative == "CENTER"

    if isLegacyCenter
        and settings.growAnchor and CORNER_POINTS and CORNER_POINTS[settings.growAnchor]
        and (key == "buffFrame" or key == "debuffFrame")
        and not (parentFrame and parentFrame._quiHostMover)
    then
        local corner = settings.growAnchor
        local fwRaw = resolved.GetWidth and resolved:GetWidth()
        local fhRaw = resolved.GetHeight and resolved:GetHeight()
        if isSecVal and (isSecVal(fwRaw) or isSecVal(fhRaw)) then
            unplaced.Note(key, "place")
            return -- @secret-policy: reject-secret-value
        end
        fwRaw = fwRaw or 0
        fhRaw = fhRaw or 0
        local fw, fh = fwRaw, fhRaw
        if fw < 4 then
            fw = resolved._naturalW or settings._minWidth or 32
        end
        if fh < 4 then
            fh = resolved._naturalH or settings._minHeight or 32
        end
        local pw = parentFrame and parentFrame.GetWidth and parentFrame:GetWidth()
        local ph = parentFrame and parentFrame.GetHeight and parentFrame:GetHeight()
        if isSecVal and (isSecVal(pw) or isSecVal(ph)) then
            unplaced.Note(key, "place")
            return -- @secret-policy: reject-secret-value
        end
        local missing = unplaced.MissingInCorner(resolved, fwRaw, fhRaw, parentFrame, pw, ph)
        if not pw then
            pw = UIParent:GetWidth()
            if isSecVal and isSecVal(pw) then
                unplaced.Note(key, "place")
                return -- @secret-policy: reject-secret-value
            end
        end
        if not ph then
            ph = UIParent:GetHeight()
            if isSecVal and isSecVal(ph) then
                unplaced.Note(key, "place")
                return -- @secret-policy: reject-secret-value
            end
        end
        local cornerX, cornerY = GetPointOffsetForRect(corner, fw - pw, fh - ph)
        cornerX, cornerY = offsetX + cornerX, offsetY + cornerY
        local live, liveSecret = unplaced.ContainerOf(key, resolved)
        if liveSecret then
            unplaced.Note(key, "place")
            return -- @secret-policy: reject-secret-value
        end
        local okCorner, positioned, isRejected = ns.SafeCall("best-effort-style", AnchorOrPin, key, resolved, corner, parentFrame, corner, cornerX, cornerY, forceReapply == true, true, live, parentIsLive)
        if not okCorner and InCombatLockdown() then
            pendingAnchoredFrameUpdateAfterCombat = true
        end
        if not okCorner or isRejected then
            if unplaced.Reject(key, "place", resolved, owedPlace) then unplaced.KeepPlace(key) end
        elseif positioned then
            unplaced.Accept(key, "place")
        end
        unplaced.SkipContainer(key, live)
        if not unplaced.IsClaimed(key, not positioned and owedPlace) and not unplaced.IsSkipped(key, resolved) then
            unplaced.NoteStandIn(key, resolved, parentFrame, missing, isStandIn)
        end

        -- The corner offsets are only right for the current size of the frame and of its parent, so they are
        -- saved only once the frame sits there, and not next to a legacy tracker that stands in. A retry recomputes them
        -- from the untouched entry.
        if okCorner and positioned and missing == 0 and not isStandIn and QUICore and QUICore.db and QUICore.db.profile then
            local faDB = QUICore.db.profile.frameAnchoring
            local dbEntry = faDB and faDB[key]
            if dbEntry
                and (dbEntry.point == nil or dbEntry.point == "CENTER")
                and (dbEntry.relative == nil or dbEntry.relative == "CENTER")
            then
                dbEntry.point = corner
                dbEntry.relative = corner
                dbEntry.offsetX = math.floor(cornerX + 0.5)
                dbEntry.offsetY = math.floor(cornerY + 0.5)
            end
        end

        return
    end

    local isDynamicAnchor = IsDynamicSizeAnchorKey(key) or IsDynamicSizeAnchorKey(settings.parent)
    local useSizeStable = IsSizeStableAnchoringEnabled(settings)
    if _forceRawPointMode or CASTBAR_ANCHOR_KEYS[key] or isDynamicAnchor then
        useSizeStable = false
    end

    if key == "bossFrames" and type(resolved) == "table" and not resolved.GetObjectType then
        local bossGrowDirection, bossSpacingX, bossSpacingY = GetBossFrameLayout()
        local bossList = resolved[1] and resolved
        -- whether the client rejects one of them that is still owed, and whether the last one has not got its place
        local isOwed, isLastLeft, missing = false, false, 0
        if useSizeStable then
            ApplyAutoSizing(bossList, settings, parentFrame, key, parentIsDirect, widthGen, heightGen)
        end
        for i, frame in ipairs(resolved) do
            if unplaced.IsClaimed(key, owedPlace) then return true end
            local targetParent = parentFrame
            local targetPt, targetRelPt, targetX, targetY
            local isForeign = unplaced.IsSkipped(key, frame)
            if i == 1 then
                if useSizeStable and not isForeign then
                    local centerX, centerY, dimSecret
                    centerX, centerY, dimSecret, missing = ComputeCenterOffsetsForAnchor(
                        frame, key, parentFrame, point, relative, offsetX, offsetY, settings.parent, parentIsDirect
                    )
                    if dimSecret then
                        unplaced.Note(key, "place")
                        return -- @secret-policy: reject-secret-value
                    end
                    targetPt, targetRelPt, targetX, targetY = "CENTER", "CENTER", centerX, centerY
                else
                    targetPt, targetRelPt, targetX, targetY = point, relative, offsetX, offsetY
                end
            else
                targetParent = resolved[i - 1]
                targetPt, targetRelPt, targetX, targetY = GetBossStackPoint(bossGrowDirection, bossSpacingX, bossSpacingY)
            end
            if targetParent and not isForeign and (forceReapply or KeyHasCastbarAnchor(key, anchoringDB, parentKey, hasOverrideTree) or not QUI_Anchoring._IsInPlace(frame, targetPt, targetParent, targetRelPt, targetX, targetY)) then
                _editModeReapplyGuard = true
                local okBoss, positioned = ns.SafeCall("best-effort-style", AnchorOrPin, key, frame, targetPt, targetParent, targetRelPt, targetX, targetY, forceReapply == true, true)
                _editModeReapplyGuard = false
                if not okBoss and InCombatLockdown() then
                    pendingAnchoredFrameUpdateAfterCombat = true
                end
                isLastLeft = okBoss and not positioned
                if not okBoss then
                    isOwed = unplaced.Reject(key, "place", frame, owedPlace) or isOwed
                elseif positioned then
                    unplaced.Accept(key, "place", frame)
                end
            elseif not isForeign then
                unplaced.Accept(key, "place", frame)
            end
        end
        if unplaced.IsClaimed(key, isOwed or (isLastLeft and owedPlace)) then return true end
        if isOwed then
            unplaced.KeepPlace(key)
        elseif not bossList and owedPlace then
            -- There is none of them right now.
            unplaced.EntryOf(key).place = true
        end
        unplaced.NoteStandIn(key, resolved[1], parentFrame, missing, isStandIn, chainSettings)
        if not useSizeStable then
            ApplyAutoSizing(bossList, settings, parentFrame, key, parentIsDirect, widthGen, heightGen)
        end
        -- The last write may have had a module claim one of them, too.
        hiddenByParent.SkipForeign(key, resolved)
        return
    end

    local isPlaced, isRejected, missing = true, false, 0
    -- the container of the auras, if there is one
    local live
    if useSizeStable then
        ApplyAutoSizing(resolved, settings, parentFrame, key, parentIsDirect, widthGen, heightGen)
        if hiddenByParent and (unplaced.IsClaimed(key, owedPlace) or unplaced.IsSkipped(key, resolved)) then return true end
        local centerX, centerY, dimSecret
        centerX, centerY, dimSecret, missing = ComputeCenterOffsetsForAnchor(
            resolved, key, parentFrame, point, relative, offsetX, offsetY, settings.parent, parentIsDirect
        )
        local scaleSecret = false
        if not dimSecret and resolved and resolved.GetScale then
            local rawScale = resolved:GetScale()
            if isSecVal and isSecVal(rawScale) then
                scaleSecret = true -- @secret-policy: reject-secret-value
            elseif type(rawScale) == "number" and rawScale > 0 and rawScale ~= 1 then
                centerX = centerX / rawScale
                centerY = centerY / rawScale
            end
        end
        if dimSecret or scaleSecret then
            unplaced.Note(key, "place")
            return -- @secret-policy: reject-secret-value
        end
        if forceReapply or KeyHasCastbarAnchor(key, anchoringDB, parentKey, hasOverrideTree) or not QUI_Anchoring._IsInPlace(resolved, "CENTER", parentFrame, "CENTER", centerX, centerY) then
            _editModeReapplyGuard = true
            local okStable, positioned = ns.SafeCall("best-effort-style", AnchorOrPin, key, resolved, "CENTER", parentFrame, "CENTER", centerX, centerY, forceReapply == true, true)
            _editModeReapplyGuard = false
            isPlaced, isRejected = okStable and positioned, not okStable
            if not okStable and InCombatLockdown() then
                pendingAnchoredFrameUpdateAfterCombat = true
            end
        end
    else
        local skipInflation = isDynamicAnchor
        -- counted as in unplaced.IsSizeSecret
        local held = 0
        local isSecInf = isSecVal
        if not skipInflation and parentFrame and parentFrame ~= UIParent and parentFrame.GetSize then
            local ok, pw, ph = pcall(parentFrame.GetSize, parentFrame)
            if ok then
                if isSecInf and (isSecInf(pw) or isSecInf(ph)) then
                    unplaced.Defer(key, "place", settings)
                    return -- @secret-policy: reject-secret-value
                elseif pw and ph then
                    held = (pw < TINY_ANCHOR_THRESHOLD and 16 or 0) + (ph < TINY_ANCHOR_THRESHOLD and 32 or 0)
                end
            end
        end
        if not skipInflation and resolved and resolved.GetSize then
            local ok, rw, rh = pcall(resolved.GetSize, resolved)
            if ok then
                if isSecInf and (isSecInf(rw) or isSecInf(rh)) then
                    unplaced.Defer(key, "place", settings)
                    return -- @secret-policy: reject-secret-value
                elseif rw and rh then
                    held = held + (rw < TINY_ANCHOR_THRESHOLD and 64 or 0) + (rh < TINY_ANCHOR_THRESHOLD and 128 or 0)
                end
            end
        end
        if held > 0 then
            local centerX, centerY, dimSecret
            centerX, centerY, dimSecret, missing = ComputeCenterOffsetsForAnchor(
                resolved, key, parentFrame, point, relative, offsetX, offsetY, settings.parent, parentIsDirect
            )
            if dimSecret then
                unplaced.Defer(key, "place", settings)
                return -- @secret-policy: reject-secret-value
            end
            if not isLegacyCenter then missing = missing + held end
            if forceReapply or KeyHasCastbarAnchor(key, anchoringDB, parentKey, hasOverrideTree) or not QUI_Anchoring._IsInPlace(resolved, "CENTER", parentFrame, "CENTER", centerX, centerY) then
                _editModeReapplyGuard = true
                local okInf, positioned = ns.SafeCall("best-effort-style", AnchorOrPin, key, resolved, "CENTER", parentFrame, "CENTER", centerX, centerY, forceReapply == true, true)
                _editModeReapplyGuard = false
                isPlaced, isRejected = okInf and positioned, not okInf
                if not okInf and InCombatLockdown() then
                    pendingAnchoredFrameUpdateAfterCombat = true
                end
            end
        else
            if FORBIDDEN_AURA_KEYS[key] then
                local liveSecret
                live, liveSecret = unplaced.ContainerOf(key, resolved)
                if liveSecret then
                    unplaced.Defer(key, "place", settings)
                    return -- @secret-policy: reject-secret-value
                end
            end
            if forceReapply or live or KeyHasCastbarAnchor(key, anchoringDB, parentKey, hasOverrideTree) or not QUI_Anchoring._IsInPlace(resolved, point, parentFrame, relative, offsetX, offsetY) then
                _editModeReapplyGuard = true
                local okRaw, positioned, rejects = ns.SafeCall("best-effort-style", AnchorOrPin, key, resolved, point, parentFrame, relative, offsetX, offsetY, forceReapply == true, true, live, parentIsLive)
                _editModeReapplyGuard = false
                isPlaced, isRejected = okRaw and positioned, not okRaw or rejects
                if not okRaw and InCombatLockdown() then
                    pendingAnchoredFrameUpdateAfterCombat = true
                end
            end
        end
        ApplyAutoSizing(resolved, settings, parentFrame, key, parentIsDirect, widthGen, heightGen)
    end
    -- Unit tests load this function without the hidden frames.
    if isRejected and hiddenByParent then
        if unplaced.Reject(key, "place", resolved, owedPlace) then unplaced.KeepPlace(key) end
    elseif isPlaced and hiddenByParent then
        unplaced.Accept(key, "place")
    end
    -- Any of these writes may have had a module claim the frame.
    if hiddenByParent then
        unplaced.SkipContainer(key, live)
        if unplaced.IsClaimed(key, not isPlaced and owedPlace) or unplaced.IsSkipped(key, resolved) then return true end
    end
    if missing > 0 or isStandIn then unplaced.NoteStandIn(key, resolved, parentFrame, missing, isStandIn, chainSettings) end
    if isPlaced and isProvisional then return end
    return isPlaced
end

ComputeAnchorApplyOrder = function(anchoringDB)
    return EnsureAnchorGraph(anchoringDB).sorted
end

local _anchorThrottleFrame = nil
local _anchorThrottlePending = false
-- true for a pass that was put off, "after combat" when only those of the combat end handlers were
local _anchorThrottleReplay = false
local _anchorThrottleAfterApply = {}
local _anchorApplyDepth = 0

local _applyAllCtx = {
    depth = 0,
    selfStack = {},
    dbStack = {},
    suppressionStack = {},
    prevOwnedStack = {},
    savedPrevOwnedStack = {},
    ownedKeysStack = {},
}

local _subtreeState = {
    depth = 0,
    selfStack = {},
    dbStack = {},
    rootsStack = {},
    excludeRootsStack = {},
    installGuardsStack = {},
    queueStack = {},
    visitedStack = {},
    prevVisitedStack = {},
    visitedPool = {},
    toApplyStack = {},
    inApplyStack = {},
    suppressionStack = {},
    sortTopoIndex = nil,
}

NormalizeParentKey = function(parent)
    if parent == "essential" then return "cdmEssential" end
    if parent == "utility" then return "cdmUtility" end
    return parent
end

-- Whether each of keys, those with an entry in the profile, has the edge that the graph was built with. For a graph with the
-- keys of trackers, or with overrides: either of them asks others about it.
function _anchorGraph.HasSameEdges(keys, anchoringDB, overrides)
    local cachedEdgeParents = _anchorGraph.edgeParents
    local cachedFollowsFallback = _anchorGraph.edgeFollowsFallback
    local cachedAutoHeightSet = _anchorGraph.autoHeightSet
    local cachedParents = _anchorGraph.parents
    local hasCustomAlias = _anchorGraph.hasCustomAlias == true
    local count = 0
    local edgeCount = 0
    for i = 1, #keys do
        local key = keys[i]
        local settings = anchoringDB[key]
        if type(settings) == "table" then
            local mayBeCustom = hasCustomAlias and type(key) == "string" and #key > 14 and strbyte(key, 1) == 99
            if not (mayBeCustom and IsSupersededLegacyCustomTrackerKey(key, anchoringDB)) then
                edgeCount = edgeCount + 1
                local cachedEdgeParent = cachedEdgeParents[key]
                if cachedEdgeParent == nil then
                    return false
                end
                local hasRes = (FRAME_RESOLVERS[key] ~= nil)
                    or (type(key) == "string" and #key > 14 and strbyte(key, 1) == 99
                        and GetCustomTrackerBarIDFromAnchorKey(key) ~= nil)
                local wasRes = cachedParents[key] ~= nil
                if hasRes ~= wasRes then
                    return false
                end
                local eff = overrides and overrides:Anchor(key, settings) or settings
                local rawParent = eff and eff.parent
                local parent
                if rawParent == "essential" then
                    parent = "cdmEssential"
                elseif rawParent == "utility" then
                    parent = "cdmUtility"
                elseif rawParent then
                    if hasCustomAlias and type(rawParent) == "string" and #rawParent > 14 and strbyte(rawParent, 1) == 99 then
                        parent = ResolveActiveAnchorKey(rawParent, anchoringDB)
                    else
                        parent = rawParent
                    end
                else
                    parent = false
                end
                if parent ~= cachedEdgeParent then
                    return false
                end
                local followsFb = (eff and eff.keepInPlace ~= true and eff.hideWithParent ~= true
                    and not CASTBAR_ANCHOR_KEYS[key]) and true or false
                if followsFb ~= (cachedFollowsFallback[key] == true) then
                    return false
                end
                local hasAutoHeight = (eff and eff.autoHeight == true) and true or false
                if hasAutoHeight ~= (cachedAutoHeightSet[key] == true) then
                    return false
                end
                if hasRes then
                    count = count + 1
                end
            end
        end
    end
    return edgeCount == _anchorGraph.edgeCount and count == _anchorGraph.count
end

local function IsAnchorGraphClean(anchoringDB)
    _anchorGraph.cleanChecks = _anchorGraph.cleanChecks + 1
    if not _anchorGraph.valid
        or _anchorGraph.db ~= anchoringDB
        or _anchorGraph.cachedResolverGen ~= _anchorGraph.resolverGen
        or _anchorGraph.cachedGraphGen ~= _anchorGraph.graphGen
    then
        return false
    end

    local startSeq = _anchorGraph.buildSeq
    local startGraphGen = _anchorGraph.graphGen
    local startResolverGen = _anchorGraph.resolverGen
    local overrides = ns.Settings and ns.Settings.Overrides
    local overrideTree = overrides and overrides.tree or nil
    if _anchorGraph.overrideTree ~= overrideTree then
        return false
    end

    local edgeCount = 0
    if not _anchorGraph.hasCustomAlias and not overrideTree then
        local cachedRawParents = _anchorGraph.rawParents
        local cachedFlagBits = _anchorGraph.flagBits
        for key, settings in pairs(anchoringDB) do
            if type(settings) == "table" then
                local rp = cachedRawParents[key]
                if rp == nil then
                    return false
                end
                edgeCount = edgeCount + 1
                local rawParent = settings.parent
                if (rawParent or false) ~= rp then
                    return false
                end
                local fb = cachedFlagBits[key]
                if fb == 0 then
                    if settings.keepInPlace == true or settings.hideWithParent == true or settings.autoHeight == true then
                        return false
                    end
                else
                    local curFb = (settings.keepInPlace == true and 1 or 0)
                        + (settings.hideWithParent == true and 2 or 0)
                        + (settings.autoHeight == true and 4 or 0)
                    if curFb ~= fb then
                        return false
                    end
                end
            end
        end
        if edgeCount ~= _anchorGraph.edgeCount then
            return false
        end
    elseif not QUI_Anchoring._WithKeys(anchoringDB, _anchorGraph.HasSameEdges, anchoringDB, overrideTree and overrides or nil) then
        return false
    end
    local fbVisSnap = _anchorGraph.fallbackVisSnapshot
    if fbVisSnap then
        for parentKey, wasVisible in pairs(fbVisSnap) do
            local pFrame = ResolveFrameForVisibilityProbe(parentKey)
            local nowVisible = (pFrame and nsHelpers.FrameVisibleSecure(pFrame, 0) == true) and true or false
            if nowVisible ~= wasVisible then
                return false
            end
        end
    end
    return _anchorGraph.valid
        and _anchorGraph.db == anchoringDB
        and _anchorGraph.buildSeq == startSeq
        and _anchorGraph.graphGen == startGraphGen
        and _anchorGraph.resolverGen == startResolverGen
        and _anchorGraph.overrideTree == overrideTree
end

local function CanReachInCombinedGraph(startKey, targetKey, childrenOf, fallbackOrderChildren)
    if startKey == targetKey then return true end
    -- Both are empty before and after this. What is marked is in the queue, and nothing in here runs code of others.
    local mark = _anchorGraph.reachMark
    local queue = _anchorGraph.reachQueue
    mark[startKey] = true
    queue[1] = startKey
    local head = 1
    local tail = 1
    local found = false
    while head <= tail do
        local cur = queue[head]
        head = head + 1
        local kids = childrenOf[cur]
        if kids then
            for j = 1, #kids do
                local nxt = kids[j]
                if nxt == targetKey then
                    found = true
                    break
                end
                if not mark[nxt] then
                    mark[nxt] = true
                    tail = tail + 1
                    queue[tail] = nxt
                end
            end
            if found then break end
        end
        local fbKids = fallbackOrderChildren and fallbackOrderChildren[cur]
        if fbKids then
            for j = 1, #fbKids do
                local nxt = fbKids[j]
                if nxt == targetKey then
                    found = true
                    break
                end
                if not mark[nxt] then
                    mark[nxt] = true
                    tail = tail + 1
                    queue[tail] = nxt
                end
            end
            if found then break end
        end
    end
    for i = tail, 1, -1 do
        mark[queue[i]] = nil
        queue[i] = nil
    end
    return found
end

local _rebuildCtx = {
    depth = 0,
    dbStack = {},
    reuseStack = {},
    seqStack = {},
    graphGenStack = {},
    resolverGenStack = {},
    resultStack = {},
}

local function RunRebuildAnchorGraphBody()
    local depth = _rebuildCtx.depth
    local anchoringDB = _rebuildCtx.dbStack[depth]
    local reuseTables = _rebuildCtx.reuseStack[depth]
    local mySeq = _rebuildCtx.seqStack[depth]
    local buildGraphGen = _rebuildCtx.graphGenStack[depth]
    local buildResolverGen = _rebuildCtx.resolverGenStack[depth]

    local pool = _anchorGraph.childListPool
    local sorted
    local childrenOf
    local parents
    local edgeParents
    local rawParents
    local flagBits
    local edgeFollowsFallback
    local autoHeightKeys
    local autoHeightSet
    local allKeys
    local inDegree
    local queue
    local topoIndex

    if reuseTables then
        _anchorGraph.valid = false
        sorted = _anchorGraph.sorted
        childrenOf = _anchorGraph.childrenOf
        parents = _anchorGraph.parents
        edgeParents = _anchorGraph.edgeParents
        rawParents = _anchorGraph.rawParents
        flagBits = _anchorGraph.flagBits
        edgeFollowsFallback = _anchorGraph.edgeFollowsFallback
        autoHeightKeys = _anchorGraph.autoHeightKeys
        autoHeightSet = _anchorGraph.autoHeightSet
        allKeys = _anchorGraph.allKeys
        inDegree = _anchorGraph.inDegree
        queue = _anchorGraph.queue
        topoIndex = _anchorGraph.topoIndex
        for parentKey, childList in pairs(childrenOf) do
            for i = #childList, 1, -1 do
                childList[i] = nil
            end
            pool[#pool + 1] = childList
            childrenOf[parentKey] = nil
        end
        for i = #sorted, 1, -1 do sorted[i] = nil end
        for k in pairs(parents) do parents[k] = nil end
        for k in pairs(edgeParents) do edgeParents[k] = nil end
        for k in pairs(rawParents) do rawParents[k] = nil end
        for k in pairs(flagBits) do flagBits[k] = nil end
        for k in pairs(edgeFollowsFallback) do edgeFollowsFallback[k] = nil end
        for i = #autoHeightKeys, 1, -1 do autoHeightKeys[i] = nil end
        for k in pairs(autoHeightSet) do autoHeightSet[k] = nil end
        for k in pairs(inDegree) do inDegree[k] = nil end
        for k in pairs(topoIndex) do topoIndex[k] = nil end
        for i = #allKeys, 1, -1 do allKeys[i] = nil end
        for i = #queue, 1, -1 do queue[i] = nil end
    else
        sorted = {}
        childrenOf = {}
        parents = {}
        edgeParents = {}
        rawParents = {}
        flagBits = {}
        edgeFollowsFallback = {}
        autoHeightKeys = {}
        autoHeightSet = {}
        allKeys = {}
        inDegree = {}
        queue = {}
        topoIndex = {}
    end

    local overrides = ns.Settings and ns.Settings.Overrides
    local overrideTree = overrides and overrides.tree or nil

    local edgeCount = 0
    local count = 0
    local autoHeightCount = 0
    local hasCustomAlias = false
    -- The settings of a tracker key are only up to its resolver, which may run other applies. So those that are saved right
    -- now are listed first, and those that get a place in the graph then take the front of that list.
    local savedCount = 0
    for key in pairs(anchoringDB) do
        savedCount = savedCount + 1
        allKeys[savedCount] = key
    end
    for i = 1, savedCount do
        local key = allKeys[i]
        local settings = anchoringDB[key]
        if type(settings) == "table" then
            local keyAlias = false
            if type(key) == "string" and #key > 14 and strbyte(key, 1) == 99 then
                local barID = GetCustomTrackerBarIDFromAnchorKey(key)
                if barID then
                    local migKey = "cdmCustom_customBar_" .. tostring(barID)
                    if type(anchoringDB[migKey]) == "table" or FRAME_RESOLVERS[migKey] ~= nil then
                        keyAlias = true
                    end
                elseif #key > 20 and key:sub(1, 20) == "cdmCustom_customBar_" then
                    if type(anchoringDB["customTracker:" .. key:sub(21)]) == "table" then
                        keyAlias = true
                    end
                end
            end
            if keyAlias then
                hasCustomAlias = true
            end
            if not (keyAlias and IsSupersededLegacyCustomTrackerKey(key, anchoringDB)) then
                edgeCount = edgeCount + 1
                allKeys[edgeCount] = key
                local eff = overrideTree and overrides:Anchor(key, settings) or settings
                local rawP = eff and eff.parent
                rawParents[key] = rawP or false
                flagBits[key] = ((eff and eff.keepInPlace == true) and 1 or 0)
                    + ((eff and eff.hideWithParent == true) and 2 or 0)
                    + ((eff and eff.autoHeight == true) and 4 or 0)
                local parent = rawP and NormalizeParentKey(rawP) or false
                if parent then
                    if type(parent) == "string" and #parent > 14 and strbyte(parent, 1) == 99 then
                        local pBarID = GetCustomTrackerBarIDFromAnchorKey(parent)
                        if pBarID then
                            local pMig = "cdmCustom_customBar_" .. tostring(pBarID)
                            if type(anchoringDB[pMig]) == "table" or FRAME_RESOLVERS[pMig] ~= nil then
                                hasCustomAlias = true
                            end
                        elseif #parent > 20 and parent:sub(1, 20) == "cdmCustom_customBar_" then
                            if type(anchoringDB["customTracker:" .. parent:sub(21)]) == "table" then
                                hasCustomAlias = true
                            end
                        end
                        if hasCustomAlias then
                            parent = ResolveActiveAnchorKey(parent, anchoringDB)
                        end
                    end
                end
                edgeParents[key] = parent
                edgeFollowsFallback[key] = (eff and eff.keepInPlace ~= true
                    and eff.hideWithParent ~= true
                    and not CASTBAR_ANCHOR_KEYS[key]) and true or false
                if eff and eff.autoHeight == true then
                    autoHeightCount = autoHeightCount + 1
                    autoHeightKeys[autoHeightCount] = key
                    autoHeightSet[key] = true
                end
                inDegree[key] = 0
                if HasFrameResolverForKey(key) then
                    count = count + 1
                    parents[key] = parent
                end
            end
        end
    end
    for i = savedCount, edgeCount + 1, -1 do allKeys[i] = nil end

    local fallbackVisSnapshot
    local initialLeftoverCount = 0

    if edgeCount > 0 then
        -- Pass 1: build saved parent -> child edges first so saved-parent
        -- ordering always has priority and cycle checks see the full saved DAG.
        for i = 1, edgeCount do
            local key = allKeys[i]
            local parent = edgeParents[key]
            if parent and parent ~= "screen" and parent ~= "disabled" then
                local childList = childrenOf[parent]
                if not childList then
                    if reuseTables and #pool > 0 then
                        local poolLen = #pool
                        childList = pool[poolLen]
                        pool[poolLen] = nil
                    else
                        childList = {}
                    end
                    childrenOf[parent] = childList
                end
                childList[#childList + 1] = key
                if edgeParents[parent] ~= nil then
                    inDegree[key] = inDegree[key] + 1
                end
            end
        end

        -- Pass 2: add hidden-fallback prerequisites ONLY for keys whose mode
        -- actually follows FRAME_ANCHOR_FALLBACKS (not keepInPlace, hideWithParent,
        -- or castbars). Pass 2a adds ONLY the truly active effective fallback
        -- (first visible fallback along the chain of a hidden saved parent).
        -- Pass 2b adds remaining inactive fallback hints if cycle-free, and
        -- snapshots all involved parent/intermediate visibilities on conflicts.
        local fallbackOrderChildren
        local parentVisCache
        local activeFallbackParents
        local activeFallbackEdgeByKey
        local maxFbSteps = edgeCount + 16
        local function isParentVisiblyShown(parentKey)
            if not parentVisCache then parentVisCache = {} end
            local cached = parentVisCache[parentKey]
            if cached ~= nil then return cached end
            local pFrame = ResolveFrameForVisibilityProbe(parentKey)
            local vis = (pFrame and nsHelpers.FrameVisibleSecure(pFrame, 0) == true) and true or false
            parentVisCache[parentKey] = vis
            return vis
        end
        -- Mirror ResolveParentFrameWithVisited's exact hop rule: FRAME_ANCHOR_FALLBACKS
        -- takes priority, otherwise follow the hidden intermediate's saved edgeParent
        -- regardless of that intermediate's own keepInPlace/hideWithParent/castbar mode.
        local function nextResolveHop(node)
            local fb = FRAME_ANCHOR_FALLBACKS[node]
            if fb then return fb, true end
            local p = edgeParents[node]
            if p and p ~= "screen" and p ~= "disabled" then
                return p, false
            end
            return nil, false
        end
        local function recordConflictSnapshot(parent, parentVis, chainTarget, stopFb)
            fallbackVisSnapshot = fallbackVisSnapshot or {}
            fallbackVisSnapshot[parent] = parentVis
            if chainTarget then
                local c = nextResolveHop(parent)
                local steps = 0
                local seenC
                while c and steps < maxFbSteps do
                    steps = steps + 1
                    if seenC and seenC[c] then break end
                    seenC = seenC or {}
                    seenC[c] = true
                    fallbackVisSnapshot[c] = isParentVisiblyShown(c)
                    if c == stopFb then break end
                    c = nextResolveHop(c)
                end
            end
            if activeFallbackParents then
                for ap, avis in pairs(activeFallbackParents) do
                    fallbackVisSnapshot[ap] = avis
                end
            end
        end

        -- Pure static reachability check (zero ResolveFrameForKey calls):
        -- only probe visibility in Pass 2a/2b when the parent chain can actually
        -- cross FRAME_ANCHOR_FALLBACKS to reach a target present in edgeParents.
        local function chainCanAddFallbackEdge(startNode, selfKey)
            local cur, hitFb = nextResolveHop(startNode)
            local steps = 0
            local seen
            while cur and steps < maxFbSteps do
                steps = steps + 1
                if cur == selfKey or (seen and seen[cur]) then
                    local alt = FRAME_ANCHOR_FALLBACKS[cur]
                    if alt and alt ~= selfKey and not (seen and seen[alt]) then
                        cur = alt
                        hitFb = true
                    else
                        break
                    end
                end
                if hitFb and cur ~= selfKey and cur ~= startNode and edgeParents[cur] ~= nil then
                    return true
                end
                seen = seen or {}
                seen[cur] = true
                local nxt, stepFb = nextResolveHop(cur)
                if stepFb then hitFb = true end
                cur = nxt
            end
            return false
        end

        -- Pass 2a: truly active effective fallback target (saved parent hidden -> first visible
        -- target reached through any chain that crosses FRAME_ANCHOR_FALLBACKS).
        for i = 1, edgeCount do
            local key = allKeys[i]
            local parent = edgeParents[key]
            if edgeFollowsFallback[key]
                and parent and parent ~= "screen" and parent ~= "disabled"
                and chainCanAddFallbackEdge(parent, key)
            then
                local parentVis = isParentVisiblyShown(parent)
                if not parentVis then
                    local fb, hitFallback = nextResolveHop(parent)
                    if fb then
                        local fbSteps = 0
                        local seenFb = { [parent] = true }
                        local effFb
                        while fb and fbSteps < maxFbSteps do
                            fbSteps = fbSteps + 1
                            if fb == key or seenFb[fb] then
                                local alt = FRAME_ANCHOR_FALLBACKS[fb]
                                if alt and alt ~= key and not seenFb[alt] then
                                    fb = alt
                                    hitFallback = true
                                else
                                    break
                                end
                            end
                            seenFb[fb] = true
                            if isParentVisiblyShown(fb) then
                                effFb = fb
                                break
                            end
                            local nxt, stepFb = nextResolveHop(fb)
                            if stepFb then hitFallback = true end
                            fb = nxt
                        end
                        if hitFallback and effFb and effFb ~= key and effFb ~= parent and edgeParents[effFb] ~= nil then
                            if not CanReachInCombinedGraph(key, effFb, childrenOf, fallbackOrderChildren) then
                                fallbackOrderChildren = fallbackOrderChildren or {}
                                local fbList = fallbackOrderChildren[effFb]
                                if not fbList then
                                    fbList = {}
                                    fallbackOrderChildren[effFb] = fbList
                                end
                                fbList[#fbList + 1] = key
                                inDegree[key] = inDegree[key] + 1
                                activeFallbackEdgeByKey = activeFallbackEdgeByKey or {}
                                activeFallbackEdgeByKey[key] = effFb
                                activeFallbackParents = activeFallbackParents or {}
                                activeFallbackParents[parent] = false
                                local c = nextResolveHop(parent)
                                local cSteps = 0
                                local cSeen = { [parent] = true }
                                while c and cSteps < maxFbSteps do
                                    cSteps = cSteps + 1
                                    if c == key or cSeen[c] then
                                        local alt = FRAME_ANCHOR_FALLBACKS[c]
                                        if alt and alt ~= key and not cSeen[alt] then
                                            c = alt
                                        else
                                            break
                                        end
                                    end
                                    cSeen[c] = true
                                    activeFallbackParents[c] = isParentVisiblyShown(c)
                                    if c == effFb then break end
                                    c = nextResolveHop(c)
                                end
                            else
                                recordConflictSnapshot(parent, false, true, effFb)
                            end
                        end
                    end
                end
            end
        end

        -- Pass 2b: inactive fallback hints (visible parents or hidden intermediates)
        for i = 1, edgeCount do
            local key = allKeys[i]
            local parent = edgeParents[key]
            if edgeFollowsFallback[key]
                and parent and parent ~= "screen" and parent ~= "disabled"
                and chainCanAddFallbackEdge(parent, key)
            then
                local fb, hitFallback = nextResolveHop(parent)
                if fb then
                    local parentVis = isParentVisiblyShown(parent)
                    local activeFb = activeFallbackEdgeByKey and activeFallbackEdgeByKey[key] or nil
                    local fbSteps = 0
                    local addedFallbackParent
                    if activeFb then
                        addedFallbackParent = { [activeFb] = true }
                    end
                    local seenFb = { [parent] = true }
                    while fb and fbSteps < maxFbSteps do
                        fbSteps = fbSteps + 1
                        if fb == key or seenFb[fb] then
                            local alt = FRAME_ANCHOR_FALLBACKS[fb]
                            if alt and alt ~= key and not seenFb[alt] then
                                fb = alt
                                hitFallback = true
                            else
                                break
                            end
                        end
                        seenFb[fb] = true
                        if hitFallback
                            and fb ~= key
                            and fb ~= parent
                            and edgeParents[fb] ~= nil
                            and (not addedFallbackParent or not addedFallbackParent[fb])
                        then
                            if not CanReachInCombinedGraph(key, fb, childrenOf, fallbackOrderChildren) then
                                addedFallbackParent = addedFallbackParent or {}
                                addedFallbackParent[fb] = true
                                fallbackOrderChildren = fallbackOrderChildren or {}
                                local fbList = fallbackOrderChildren[fb]
                                if not fbList then
                                    fbList = {}
                                    fallbackOrderChildren[fb] = fbList
                                end
                                fbList[#fbList + 1] = key
                                inDegree[key] = inDegree[key] + 1
                            else
                                recordConflictSnapshot(parent, parentVis, true, fb)
                            end
                        end
                        local nxt, stepFb = nextResolveHop(fb)
                        if stepFb then hitFallback = true end
                        fb = nxt
                    end
                end
            end
        end

        local qTail = 0
        for i = 1, edgeCount do
            local key = allKeys[i]
            if inDegree[key] == 0 then
                qTail = qTail + 1
                queue[qTail] = key
            end
        end

        local sortedLen = 0
        local orderPos = 0
        local head = 1
        while head <= qTail do
            local key = queue[head]
            head = head + 1
            orderPos = orderPos + 1
            topoIndex[key] = orderPos
            if parents[key] ~= nil then
                sortedLen = sortedLen + 1
                sorted[sortedLen] = key
            end
            local kids = childrenOf[key]
            if kids then
                for j = 1, #kids do
                    local child = kids[j]
                    inDegree[child] = inDegree[child] - 1
                    if inDegree[child] == 0 then
                        qTail = qTail + 1
                        queue[qTail] = child
                    end
                end
            end
            local fbOrderKids = fallbackOrderChildren and fallbackOrderChildren[key]
            if fbOrderKids then
                for j = 1, #fbOrderKids do
                    local child = fbOrderKids[j]
                    inDegree[child] = inDegree[child] - 1
                    if inDegree[child] == 0 then
                        qTail = qTail + 1
                        queue[qTail] = child
                    end
                end
            end
        end

        initialLeftoverCount = edgeCount - orderPos
        if orderPos < edgeCount then
            -- Saved graph itself contains a cycle: break true saved cycles first,
            -- preserving BOTH saved-parent and fallbackOrderChildren prerequisites
            -- via live inDegree counts as each non-cyclic descendant drains.
            local remQueue = {}
            local remHead = 1
            local remTail = 0
            local function emitRemNode(node)
                inDegree[node] = 0
                orderPos = orderPos + 1
                topoIndex[node] = orderPos
                if parents[node] ~= nil then
                    sortedLen = sortedLen + 1
                    sorted[sortedLen] = node
                end
                local kids = childrenOf[node]
                if kids then
                    for j = 1, #kids do
                        local child = kids[j]
                        local d = inDegree[child]
                        if d and d > 0 then
                            d = d - 1
                            inDegree[child] = d
                            if d == 0 then
                                remTail = remTail + 1
                                remQueue[remTail] = child
                            end
                        end
                    end
                end
                local fbKids = fallbackOrderChildren and fallbackOrderChildren[node]
                if fbKids then
                    for j = 1, #fbKids do
                        local child = fbKids[j]
                        local d = inDegree[child]
                        if d and d > 0 then
                            d = d - 1
                            inDegree[child] = d
                            if d == 0 then
                                remTail = remTail + 1
                                remQueue[remTail] = child
                            end
                        end
                    end
                end
            end
            local function drainRemQueue()
                while remHead <= remTail do
                    local node = remQueue[remHead]
                    remHead = remHead + 1
                    if inDegree[node] == 0 and topoIndex[node] == nil then
                        emitRemNode(node)
                    end
                end
            end
            local visitMark = {}
            local visitStamp = 0
            for i = 1, edgeCount do
                local start = allKeys[i]
                if inDegree[start] > 0 then
                    visitStamp = visitStamp + 1
                    local cur = start
                    while cur and inDegree[cur] and inDegree[cur] > 0 and visitMark[cur] ~= visitStamp do
                        visitMark[cur] = visitStamp
                        cur = edgeParents[cur]
                    end
                    if cur and inDegree[cur] and inDegree[cur] > 0 then
                        local cycNode = cur
                        repeat
                            local nextNode = edgeParents[cycNode]
                            if inDegree[cycNode] and inDegree[cycNode] > 0 then
                                emitRemNode(cycNode)
                            end
                            cycNode = nextNode
                        until cycNode == cur or not cycNode or not inDegree[cycNode] or inDegree[cycNode] == 0
                        drainRemQueue()
                    end
                end
            end
            if orderPos < edgeCount then
                for i = 1, edgeCount do
                    local start = allKeys[i]
                    if inDegree[start] > 0 then
                        emitRemNode(start)
                        drainRemQueue()
                    end
                end
            end
        end
    end

    local snapshot
    if _anchorGraph.buildSeq == mySeq
        and _anchorGraph.graphGen == buildGraphGen
        and _anchorGraph.resolverGen == buildResolverGen
    then
        if not reuseTables then
            _anchorGraph.sorted = sorted
            _anchorGraph.childrenOf = childrenOf
            _anchorGraph.parents = parents
            _anchorGraph.edgeParents = edgeParents
            _anchorGraph.rawParents = rawParents
            _anchorGraph.flagBits = flagBits
            _anchorGraph.edgeFollowsFallback = edgeFollowsFallback
            _anchorGraph.autoHeightKeys = autoHeightKeys
            _anchorGraph.autoHeightSet = autoHeightSet
            _anchorGraph.allKeys = allKeys
            _anchorGraph.inDegree = inDegree
            _anchorGraph.queue = queue
            _anchorGraph.topoIndex = topoIndex
            snapshot = {
                sorted = sorted,
                childrenOf = childrenOf,
                parents = parents,
                topoIndex = topoIndex,
                autoHeightKeys = autoHeightKeys,
                edgeFollowsFallback = edgeFollowsFallback,
            }
            _anchorGraph.snapshot = snapshot
        else
            snapshot = _anchorGraph.snapshot
            snapshot.sorted = sorted
            snapshot.childrenOf = childrenOf
            snapshot.parents = parents
            snapshot.topoIndex = topoIndex
            snapshot.autoHeightKeys = autoHeightKeys
            snapshot.edgeFollowsFallback = edgeFollowsFallback
        end
        _anchorGraph.db = anchoringDB
        _anchorGraph.cachedResolverGen = buildResolverGen
        _anchorGraph.cachedGraphGen = buildGraphGen
        _anchorGraph.overrideTree = overrideTree
        _anchorGraph.count = count
        _anchorGraph.edgeCount = edgeCount
        _anchorGraph.initialLeftoverCount = initialLeftoverCount
        _anchorGraph.fallbackVisSnapshot = fallbackVisSnapshot
        _anchorGraph.hasCustomAlias = hasCustomAlias
        _anchorGraph.valid = true
    else
        snapshot = {
            sorted = sorted,
            childrenOf = childrenOf,
            parents = parents,
            topoIndex = topoIndex,
            autoHeightKeys = autoHeightKeys,
            edgeFollowsFallback = edgeFollowsFallback,
        }
    end
    _anchorGraph.sortCount = _anchorGraph.sortCount + 1
    _rebuildCtx.resultStack[depth] = snapshot
end

local function RebuildAnchorGraph(anchoringDB)
    local reuseTables = (_anchorGraph.readers == 0 and _anchorGraph.building == 0)
    _anchorGraph.building = _anchorGraph.building + 1
    _anchorGraph.buildSeq = _anchorGraph.buildSeq + 1
    local depth = _rebuildCtx.depth + 1
    _rebuildCtx.depth = depth
    _rebuildCtx.dbStack[depth] = anchoringDB
    _rebuildCtx.reuseStack[depth] = reuseTables
    _rebuildCtx.seqStack[depth] = _anchorGraph.buildSeq
    _rebuildCtx.graphGenStack[depth] = _anchorGraph.graphGen
    _rebuildCtx.resolverGenStack[depth] = _anchorGraph.resolverGen
    _rebuildCtx.resultStack[depth] = nil

    local ok, err = xpcall(RunRebuildAnchorGraphBody, IdentityErrHandler)
    local snapshot = _rebuildCtx.resultStack[depth]
    _rebuildCtx.dbStack[depth] = nil
    _rebuildCtx.reuseStack[depth] = nil
    _rebuildCtx.seqStack[depth] = nil
    _rebuildCtx.graphGenStack[depth] = nil
    _rebuildCtx.resolverGenStack[depth] = nil
    _rebuildCtx.resultStack[depth] = nil
    _rebuildCtx.depth = depth - 1
    _anchorGraph.building = _anchorGraph.building - 1
    if not ok then
        error(err, 0)
    end
    return snapshot
end

EnsureAnchorGraph = function(anchoringDB)
    if IsAnchorGraphClean(anchoringDB) then
        _anchorGraph.cacheHits = _anchorGraph.cacheHits + 1
        return _anchorGraph.snapshot
    end
    return RebuildAnchorGraph(anchoringDB)
end

function QUI_Anchoring:InvalidateAnchorGraph()
    _anchorGraph.graphGen = _anchorGraph.graphGen + 1
end

function QUI_Anchoring:HasPendingManagedReparentWork()
    for _, state in pairs(managedReparentState) do
        if state.reanchorAfterCombat then
            return true
        end
    end
    return false
end

function QUI_Anchoring:HasPendingCombatWork()
    if pendingAnchoredFrameUpdateAfterCombat then
        return true
    end
    if self._combatRegenTimerInFlight then
        return true
    end
    if next(pendingCombatConsumerOps) ~= nil then
        return true
    end
    -- A retry that is still due. One that was in vain is no work before the parent can be read, see below.
    for _, bySlot in pairs(resolveUnreadableRetried) do
        for _, state in pairs(bySlot) do
            if state.pending then return true end
        end
    end
    if next(hiddenByParent.retrying) ~= nil then
        return true
    end
    if self:HiddenFramesNeedPass() then
        return true
    end
    -- Not up to HiddenFramesNeedPass: what a module has asked for in the fight is done over before that, on its own,
    -- and may be all there is.
    if unplaced.CanResolveAny() then
        return true
    end
    return self:HasPendingManagedReparentWork()
end

function QUI_Anchoring:RunCombatFallbackPass()
    if InCombatLockdown() then return "skipped" end
    local applyOK, status = ns.SafeCallMethod(
        "best-effort-style", self, "ApplyAllFrameAnchors", false, drainPendingCombatConsumerOps)
    if not applyOK then
        pendingAnchoredFrameUpdateAfterCombat = true
        return "error"
    end
    if status == "skipped" then
        drainPendingCombatConsumerOps()
    end
    return status
end

local function ApplyAllBody()
    local depth = _applyAllCtx.depth
    local self = _applyAllCtx.selfStack[depth]
    local anchoringDB = _applyAllCtx.dbStack[depth]

    local replayConsumerOps
    local positionOnlyPending
    for opOriginKey, bySlot in pairs(resolveUnreadableRetried) do
        for slotKey, state in pairs(bySlot) do
            if type(state.op) == "function" then
                replayConsumerOps = replayConsumerOps or {}
                replayConsumerOps[#replayConsumerOps + 1] = { op = state.op, key = opOriginKey }
            end
            if slotKey == "positionOnly" then
                positionOnlyPending = positionOnlyPending or {}
                positionOnlyPending[opOriginKey] = true
            elseif slotKey == "apply" then
                unplaced.due[opOriginKey] = true
            end
        end
    end
    for opOriginKey, bySlot in pairs(pendingCombatConsumerOps) do
        if bySlot["positionOnly"] then
            positionOnlyPending = positionOnlyPending or {}
            positionOnlyPending[opOriginKey] = true
        end
    end

    local newOwned = _applyAllCtx.prevOwnedStack[depth]
    if not newOwned then
        newOwned = {}
    else
        wipe(newOwned)
    end
    local oldOwned = self._ownedFrameByKey or {}
    _applyAllCtx.prevOwnedStack[depth] = oldOwned
    _applyAllCtx.savedPrevOwnedStack[depth] = self._prevOwnedByKey
    self._ownedFrameByKey = newOwned
    self._prevOwnedByKey = oldOwned

    wipe(self.layoutOwnedFrames)
    if next(hideWithParentUnreadableRetried) ~= nil then
        wipe(hideWithParentUnreadableRetried)
        wipe(hiddenByParent.retrying)
    end
    if next(resolveUnreadableRetried) ~= nil then
        wipe(resolveUnreadableRetried)
    end
    -- What is still missing is noted again by this pass.
    if next(hiddenByParent.waiting) ~= nil then
        wipe(hiddenByParent.waiting)
    end

    local graph = EnsureAnchorGraph(anchoringDB)
    local sorted = graph.sorted
    _anchorGraph.readers = _anchorGraph.readers + 1
    suppressAutoSizingKeys[#suppressAutoSizingKeys + 1] = positionOnlyPending or false
    _applyAllCtx.suppressionStack[depth] = true
    local scope = OpenAliasScope()
    for i = 1, #sorted do
        local key = sorted[i]
        self:ApplyFrameAnchor(key, anchoringDB[key], nil, true)
    end
    CloseAliasScope(scope, 0)
    if next(unplaced.due) ~= nil then wipe(unplaced.due) end
    hiddenByParent.SettlePass(graph.parents, anchoringDB)
    suppressAutoSizingKeys[#suppressAutoSizingKeys] = nil
    _applyAllCtx.suppressionStack[depth] = false
    _anchorGraph.readers = _anchorGraph.readers - 1

    if next(self.claimedAnchorKeys) == nil then
        local ownedKeys = _applyAllCtx.ownedKeysStack[depth]
        if not ownedKeys then
            ownedKeys = {}
            _applyAllCtx.ownedKeysStack[depth] = ownedKeys
        end
        InstallOwnedAnchorGuards(ownedKeys)
        legacyTrackerGuard.InstallAll(anchoringDB, graph.parents)
    else
        InstallAllAnchorGuards()
    end

    if replayConsumerOps then
        for i = 1, #replayConsumerOps do
            local entry = replayConsumerOps[i]
            ns.SafeCall("bulkhead", entry.op, entry.key, true)
        end
    end
    unplaced.ReplayPositions(anchoringDB, positionOnlyPending)
end

local function CompareByTopoIndex(a, b)
    local idx = _subtreeState.sortTopoIndex or _anchorGraph.topoIndex
    return (idx[a] or 0) < (idx[b] or 0)
end

-- The key a request for key and its children starts from, the other key of the same tracker, and
-- whether the canonical resolver answered with a secret.
-- Which of the two keys the children hang below is up to the answer the graph got when it was built.
-- It may differ from the one that picked the root here, so a request has to look below both.
local function ResolveSubtreeRoot(key, anchoringDB)
    local rootKey, _, _, canonSecret = ResolveActiveAnchorKey(NormalizeParentKey(key), anchoringDB)
    local twinKey, isCanonical = GetTrackerTwinKey(rootKey)
    if isCanonical and InCombatLockdown() then
        _, _, canonSecret = HasLiveCanonicalCustomTrackerFrame(rootKey)
    end
    return rootKey, twinKey, canonSecret
end

local function RunSubtreeBody()
    local depth = _subtreeState.depth
    local self = _subtreeState.selfStack[depth]
    local anchoringDB = _subtreeState.dbStack[depth]
    local rootKeyOrKeys = _subtreeState.rootsStack[depth]
    local excludeRoots = _subtreeState.excludeRootsStack[depth]
    local installGuards = _subtreeState.installGuardsStack[depth]
    local queue = _subtreeState.queueStack[depth]
    local visited = _subtreeState.visitedStack[depth]
    local toApply = _subtreeState.toApplyStack[depth]
    local inApply = _subtreeState.inApplyStack[depth]

    local rootMark = excludeRoots and "root" or true
    local qTail = 0
    local rootCanonSecret = nil
    local rootList = type(rootKeyOrKeys) == "table" and rootKeyOrKeys or nil
    for i = 1, rootList and #rootList or 1 do
        local rawKey = rootKeyOrKeys
        if rootList then rawKey = rootList[i] end
        if type(rawKey) == "string" then
            local rootKey, twinKey, canonSecret = ResolveSubtreeRoot(rawKey, anchoringDB)
            if canonSecret then
                rootCanonSecret = rootCanonSecret or {}
                rootCanonSecret[rootKey] = true
            end
            if visited[rootKey] == nil then
                qTail = qTail + 1
                queue[qTail] = rootKey
            end
            visited[rootKey] = rootMark
            if twinKey and visited[twinKey] == nil then
                visited[twinKey] = (excludeRoots or canonSecret) and "root" or "twin"
                qTail = qTail + 1
                queue[qTail] = twinKey
            end
        end
    end

    if qTail == 0 then
        return "skipped"
    end

    -- A secret canonical resolver hides which saved entry the root stands for and which children
    -- follow it, so only the regen pass is sure to reach them all.
    if rootCanonSecret and InCombatLockdown() then
        pendingAnchoredFrameUpdateAfterCombat = true
    end

    local graph = EnsureAnchorGraph(anchoringDB)

    local childrenOf = graph.childrenOf
    local edgeFollowsFallback = graph.edgeFollowsFallback
    local parents = graph.parents
    local topoIndex = graph.topoIndex
    _anchorGraph.readers = _anchorGraph.readers + 1

    local applyCount = 0
    local head = 1
    while head <= qTail do
        local key = queue[head]
        head = head + 1
        local state = visited[key]
        if state == "twin" then
            -- Without a place in the graph it is only somewhere for children to hang, nothing to apply.
            state = parents[key] ~= nil or "root"
            visited[key] = state
        end
        local fromBridge = (state == "bridge_queued")
        if state == true then
            if parents[key] ~= nil then
                if not inApply[key] then
                    inApply[key] = true
                    applyCount = applyCount + 1
                    toApply[applyCount] = key
                end
            else
                local prevOwned = self._ownedFrameByKey[key]
                if prevOwned then
                    SetFrameOverride(prevOwned, false, key)
                end
                if not (rootCanonSecret and rootCanonSecret[key]) then
                    ReleaseSupersededAliasOwnership(self, key, nil)
                end
            end
        elseif fromBridge then
            visited[key] = "bridge_done"
        end
        local kids = childrenOf[key]
        if kids then
            for j = 1, #kids do
                local child = kids[j]
                if not fromBridge or edgeFollowsFallback[child] == true then
                    local childState = visited[child]
                    if childState ~= true and childState ~= "root" then
                        visited[child] = true
                        if childState == nil or childState == "bridge_done" then
                            qTail = qTail + 1
                            queue[qTail] = child
                        end
                    end
                elseif visited[child] == nil and not FRAME_ANCHOR_FALLBACKS[child] then
                    -- Hidden non-following intermediates (keepInPlace, hideWithParent, castbars)
                    -- are not applied themselves, but normal-mode descendants resolve through
                    -- their saved parent chain to reach the fallback root.
                    local cFrame = ResolveFrameForVisibilityProbe(child)
                    local cVis = cFrame and nsHelpers.FrameVisibleSecure(cFrame, 0)
                    if cVis ~= true then
                        visited[child] = "bridge_queued"
                        qTail = qTail + 1
                        queue[qTail] = child
                    end
                end
            end
        end
        local fbKids = FALLBACK_DEPENDENTS[key]
        if fbKids then
            for j = 1, #fbKids do
                local fbKey = fbKids[j]
                if visited[fbKey] == nil then
                    local fbFrame = ResolveFrameForVisibilityProbe(fbKey)
                    local fbVis = fbFrame and nsHelpers.FrameVisibleSecure(fbFrame, 0)
                    if fbVis ~= true then
                        visited[fbKey] = "bridge_queued"
                        qTail = qTail + 1
                        queue[qTail] = fbKey
                    end
                end
            end
        end
        if not fromBridge and key == "cdmEssential" then
            local ahKeys = graph.autoHeightKeys
            if ahKeys then
                for j = 1, #ahKeys do
                    local ahKey = ahKeys[j]
                    local ahState = visited[ahKey]
                    if ahState ~= true and ahState ~= "root" then
                        visited[ahKey] = true
                        if ahState == nil or ahState == "bridge_done" then
                            qTail = qTail + 1
                            queue[qTail] = ahKey
                        end
                    end
                end
            end
        end
    end

    if applyCount > 0 then
        if applyCount > 1 then
            local prevSortIdx = _subtreeState.sortTopoIndex
            _subtreeState.sortTopoIndex = topoIndex
            table.sort(toApply, CompareByTopoIndex)
            _subtreeState.sortTopoIndex = prevSortIdx
        end

        local positionOnlyPending
        if next(resolveUnreadableRetried) ~= nil or next(pendingCombatConsumerOps) ~= nil then
            for i = 1, applyCount do
                local key = toApply[i]
                local retryBySlot = resolveUnreadableRetried[key]
                local combatBySlot = pendingCombatConsumerOps[key]
                if (retryBySlot and retryBySlot["positionOnly"])
                    or (combatBySlot and combatBySlot["positionOnly"]) then
                    positionOnlyPending = positionOnlyPending or {}
                    positionOnlyPending[key] = true
                end
            end
        end

        if positionOnlyPending then
            suppressAutoSizingKeys[#suppressAutoSizingKeys + 1] = positionOnlyPending
            _subtreeState.suppressionStack[depth] = true
        end

        local scope = OpenAliasScope()
        for i = 1, applyCount do
            local key = toApply[i]
            local settings = anchoringDB[key]
            if type(settings) == "table" and not IsSupersededLegacyCustomTrackerKey(key, anchoringDB) then
                self:ApplyFrameAnchor(key, settings, nil, true)
                if installGuards then legacyTrackerGuard.InstallFor(key, self._ownedFrameByKey[key]) end
            end
        end
        CloseAliasScope(scope, 0)
    end
    if installGuards then
        legacyTrackerGuard.InstallAll(anchoringDB, parents, visited)
    end
    hiddenByParent.SettlePass(parents, anchoringDB, visited)

    if _subtreeState.suppressionStack[depth] then
        suppressAutoSizingKeys[#suppressAutoSizingKeys] = nil
        _subtreeState.suppressionStack[depth] = false
    end

    return "applied"
end

-- Once is enough: a call that is put off again must not be made a second time right away.
local function QueueAfterAnchorApply(callback)
    if not callback then return end
    for i = 1, #_anchorThrottleAfterApply do
        if _anchorThrottleAfterApply[i] == callback then return end
    end
    _anchorThrottleAfterApply[#_anchorThrottleAfterApply + 1] = callback
end

local function RunAfterAnchorApply()
    if #_anchorThrottleAfterApply == 0 then return end
    local callbacks = _anchorThrottleAfterApply
    _anchorThrottleAfterApply = {}
    for _, callback in ipairs(callbacks) do
        callback()
    end
end

function QUI_Anchoring:ApplyAllFrameAnchors(force, afterApply)
    if not QUICore or not QUICore.db or not QUICore.db.profile then
        return "skipped"
    end
    local anchoringDB = QUICore.db.profile.frameAnchoring
    if not anchoringDB then return "skipped" end

    if not force and _G.QUI_IsLayoutModeActive and _G.QUI_IsLayoutModeActive() then
        return "skipped"
    end

    if not force and _anchorThrottlePending then
        QueueAfterAnchorApply(afterApply)
        if _anchorThrottleReplay ~= true then
            _anchorThrottleReplay = afterApply == drainPendingCombatConsumerOps and "after combat" or true
        end
        return "deferred"
    end
    QueueAfterAnchorApply(afterApply)
    _anchorThrottlePending = true
    if not _anchorThrottleFrame then
        _anchorThrottleFrame = CreateFrame("Frame")
        _anchorThrottleFrame:SetScript("OnUpdate", function(self)
            _anchorThrottlePending = false
            self:Hide()
            if _anchorThrottleReplay then
                local isAfterCombat = _anchorThrottleReplay == "after combat"
                _anchorThrottleReplay = false
                local replayOK, replayStatus = pcall(QUI_Anchoring.ApplyAllFrameAnchors, QUI_Anchoring, nil,
                    isAfterCombat and drainPendingCombatConsumerOps or nil)
                if not replayOK then
                    if #_anchorThrottleAfterApply > 0 then
                        pendingAnchoredFrameUpdateAfterCombat = true
                    else
                        error(replayStatus, 0)
                    end
                elseif replayStatus == "skipped" then
                    RunAfterAnchorApply()
                end
            end
        end)
    end
    _anchorThrottleFrame:Show()

    _anchorApplyDepth = _anchorApplyDepth + 1
    local depth = _anchorApplyDepth
    local savedResolveDepth = _resolveVisitedDepth
    local savedCastbarDepth = _hasCastbarDepth
    local savedGraphReaders = _anchorGraph.readers
    local savedRoundedDepth = _roundedRefreshState.depth
    local savedAliasActive, savedAliasDepth = _applyAliasCtx.active, _applyAliasCtx.depth
    _applyAliasCtx.active = 0
    local hadPendingCombatBefore = false
    if depth == 1 and not InCombatLockdown() then
        hadPendingCombatBefore = pendingAnchoredFrameUpdateAfterCombat
        pendingAnchoredFrameUpdateAfterCombat = false
    end
    _applyAllCtx.depth = depth
    _applyAllCtx.selfStack[depth] = self
    _applyAllCtx.dbStack[depth] = anchoringDB
    _applyAllCtx.suppressionStack[depth] = false
    _applyAllCtx.savedPrevOwnedStack[depth] = self._prevOwnedByKey
    local wasAfterCombat = self._isAfterCombat
    -- Both combat end handlers have it do that afterwards, and nobody else.
    self._isAfterCombat = afterApply == drainPendingCombatConsumerOps
    local applyOK, applyError = xpcall(ApplyAllBody, IdentityErrHandler)
    self._isAfterCombat = wasAfterCombat
    if _applyAliasCtx.depth > savedAliasDepth then CloseAliasScope(_applyAliasCtx.depth, 0) end
    _applyAliasCtx.active = savedAliasActive
    self._prevOwnedByKey = _applyAllCtx.savedPrevOwnedStack[depth]
    _applyAllCtx.savedPrevOwnedStack[depth] = nil
    local prevOwned = _applyAllCtx.prevOwnedStack[depth]
    if prevOwned then
        wipe(prevOwned)
    end
    local ownedKeys = _applyAllCtx.ownedKeysStack[depth]
    for i = ownedKeys and #ownedKeys or 0, 1, -1 do ownedKeys[i] = nil end
    if _applyAllCtx.suppressionStack[depth] then
        suppressAutoSizingKeys[#suppressAutoSizingKeys] = nil
        _applyAllCtx.suppressionStack[depth] = false
    end
    _resolveVisitedDepth = savedResolveDepth
    _hasCastbarDepth = savedCastbarDepth
    _anchorGraph.readers = savedGraphReaders
    _roundedRefreshState.depth = savedRoundedDepth
    _applyAllCtx.selfStack[depth] = nil
    _applyAllCtx.dbStack[depth] = nil
    _anchorApplyDepth = _anchorApplyDepth - 1
    _applyAllCtx.depth = _anchorApplyDepth
    if not applyOK then
        if hadPendingCombatBefore or InCombatLockdown() then
            pendingAnchoredFrameUpdateAfterCombat = true
        end
        if _anchorApplyDepth == 0 and not _anchorThrottleReplay then
            _anchorThrottlePending = false
            if _anchorThrottleFrame then
                _anchorThrottleFrame:Hide()
            end
        end
        error(applyError, 0)
    end

    if _anchorApplyDepth == 0 and not _anchorThrottleReplay then
        RunAfterAnchorApply()
    end
    return "applied"
end

-- What a subtree apply has visited belongs to that one alone while it runs, and to nobody else than _lastSubtreeVisited after
-- it. An apply puts that back when it fails, so what it has found there stays as it is until it is over. Any of them may run
-- others, one after the other or within each other. A table is only up for the next one when none of that goes for it.
local function ReleaseVisited(visited)
    if not visited then return end
    for d = 1, _subtreeState.depth do
        if _subtreeState.prevVisitedStack[d] == visited then return end
    end
    for key in pairs(visited) do visited[key] = nil end
    local pool = _subtreeState.visitedPool
    pool[#pool + 1] = visited
end

local function RecordSubtree(self, visited, isApplied)
    local replaced = self._lastSubtreeVisited
    self._lastSubtreeVisited, self._lastSubtreeApplied = visited, isApplied
    if replaced ~= visited then ReleaseVisited(replaced) end
    return replaced
end

local function RunSubtreeOrdered(self, anchoringDB, rootKeyOrKeys, excludeRoots, installGuards, recordLast)
    local prevVisited = recordLast and self._lastSubtreeVisited or nil
    local prevApplied = recordLast and self._lastSubtreeApplied or nil

    local depth = _subtreeState.depth + 1
    _subtreeState.depth = depth
    _subtreeState.prevVisitedStack[depth] = prevVisited
    local queue = _subtreeState.queueStack[depth]
    local pool = _subtreeState.visitedPool
    local visited = pool[#pool] or {}
    pool[#pool] = nil
    _subtreeState.visitedStack[depth] = visited
    local toApply = _subtreeState.toApplyStack[depth]
    local inApply = _subtreeState.inApplyStack[depth]
    if not queue then
        queue = {}
        _subtreeState.queueStack[depth] = queue
    else
        for i = #queue, 1, -1 do queue[i] = nil end
    end
    if not toApply then
        toApply = {}
        _subtreeState.toApplyStack[depth] = toApply
    else
        for i = #toApply, 1, -1 do toApply[i] = nil end
    end
    if not inApply then
        inApply = {}
        _subtreeState.inApplyStack[depth] = inApply
    else
        for k in pairs(inApply) do inApply[k] = nil end
    end

    local savedResolveDepth = _resolveVisitedDepth
    local savedCastbarDepth = _hasCastbarDepth
    local savedGraphReaders = _anchorGraph.readers
    local savedRoundedDepth = _roundedRefreshState.depth
    local savedAliasActive, savedAliasDepth = _applyAliasCtx.active, _applyAliasCtx.depth
    _applyAliasCtx.active = 0
    _subtreeState.selfStack[depth] = self
    _subtreeState.dbStack[depth] = anchoringDB
    _subtreeState.rootsStack[depth] = rootKeyOrKeys
    _subtreeState.excludeRootsStack[depth] = excludeRoots
    _subtreeState.installGuardsStack[depth] = installGuards
    _subtreeState.suppressionStack[depth] = false

    local applyOK, statusOrErr = xpcall(RunSubtreeBody, IdentityErrHandler)
    if _applyAliasCtx.depth > savedAliasDepth then CloseAliasScope(_applyAliasCtx.depth, 0) end
    _applyAliasCtx.active = savedAliasActive
    if _subtreeState.suppressionStack[depth] then
        suppressAutoSizingKeys[#suppressAutoSizingKeys] = nil
        _subtreeState.suppressionStack[depth] = false
    end
    _resolveVisitedDepth = savedResolveDepth
    _resolveParentCtx.depth = savedResolveDepth
    _hasCastbarDepth = savedCastbarDepth
    _hasCastbarCtx.depth = savedCastbarDepth
    _anchorGraph.readers = savedGraphReaders
    _roundedRefreshState.depth = savedRoundedDepth
    _subtreeState.selfStack[depth] = nil
    _subtreeState.dbStack[depth] = nil
    _subtreeState.rootsStack[depth] = nil
    _subtreeState.excludeRootsStack[depth] = nil
    _subtreeState.installGuardsStack[depth] = nil
    _subtreeState.prevVisitedStack[depth] = nil
    _subtreeState.visitedStack[depth] = nil
    for i = #queue, 1, -1 do queue[i] = nil end
    for i = #toApply, 1, -1 do toApply[i] = nil end
    for k in pairs(inApply) do inApply[k] = nil end
    _subtreeState.depth = depth - 1

    if not applyOK then
        if InCombatLockdown() then
            pendingAnchoredFrameUpdateAfterCombat = true
        end
        if recordLast then RecordSubtree(self, prevVisited, prevApplied) end
        ReleaseVisited(visited)
        error(statusOrErr, 0)
    end

    if not recordLast then
        ReleaseVisited(visited)
        return statusOrErr
    end
    local isApplied = statusOrErr ~= "skipped"
    -- One that has run in between has got another one there, and left it to this one to let go of the one before.
    if RecordSubtree(self, isApplied and visited or nil, isApplied) ~= prevVisited then ReleaseVisited(prevVisited) end
    if not isApplied then ReleaseVisited(visited) end
    return statusOrErr
end

function QUI_Anchoring:ApplyFrameAnchorSubtree(rootKeyOrKeys, force)
    local profile = QUICore and QUICore.db and QUICore.db.profile
    local anchoringDB = profile and profile.frameAnchoring
    if (type(rootKeyOrKeys) ~= "string" and type(rootKeyOrKeys) ~= "table") or not anchoringDB
        or (not force and _G.QUI_IsLayoutModeActive and _G.QUI_IsLayoutModeActive())
    then
        RecordSubtree(self, nil, false)
        return "skipped"
    end

    return RunSubtreeOrdered(self, anchoringDB, rootKeyOrKeys, false, true, true)
end

_G.QUI_HasFrameAnchor = function(key)
    if not key then return false end
    local core = QUICore
    local db = core and core.db and core.db.profile
    return GetSavedFrameAnchorSettings(db and db.frameAnchoring, key) ~= nil
end

_G.QUI_IsFrameHiddenByAnchor = function(key)
    return (hideWithParentHidden[key] and hiddenByParent.waiting[key] ~= "unlinked") or false
end

_G.QUI_SetFrameLayoutOwned = function(frame, key)
    if QUI_Anchoring and frame then
        QUI_Anchoring.layoutOwnedFrames[frame] = key or nil
    end
end

_G.QUI_ClaimAnchorKey = function(key, claimed)
    if not key then return end
    if not QUI_Anchoring then return end
    claimed = claimed and true or nil
    if QUI_Anchoring.claimedAnchorKeys[key] == claimed then return end
    QUI_Anchoring.claimedAnchorKeys[key] = claimed
    nsHelpers.claimGen = (nsHelpers.claimGen or 0) + 1
end

_G.QUI_ApplyAllFrameAnchors = function(force)
    if QUI_Anchoring then
        QUI_Anchoring:ApplyAllFrameAnchors(force)
    end
end

_G.QUI_ApplyFrameAnchor = function(key)
    if not QUI_Anchoring or not QUICore or not QUICore.db or not QUICore.db.profile then
        return
    end
    local anchoringDB = QUICore.db.profile.frameAnchoring
    local settings = GetSavedFrameAnchorSettings(anchoringDB, key)
    if settings and HasFrameResolverForKey(key) then
        return QUI_Anchoring:ApplyFrameAnchor(key, settings)
    else
        hiddenByParent.Settle(key, anchoringDB)
        hiddenByParent.ShowOrphans()
    end
end

_G.QUI_ResolveAnchorApplyFrame = function(key)
    if not key then return nil end
    local frame = ResolveApplyFrameForKey(key)
    return frame
end

-- The second result is true when that cannot be told right now.
_G.QUI_ResolveAnchorTargetFrame = function(key)
    if not key or key == "screen" or key == "disabled" then return nil end
    local frame, isUnreadable, lastFrame = ResolveFrameForKey(key)
    return frame or lastFrame, isUnreadable
end

-- Whether frame may lose the place it has got. One that was given up keeps it, and so does one that a module has claimed,
-- or that is out of reach for the rest of the fight. Any look at the parent may have brought that about, so it comes last.
function unplaced.MayClear(key, frame)
    if unplaced.IsLeftAlone(key, "place", frame) then return false end
    return (QUI_Anchoring._MayWrite(frame, key, unplaced.IsForeign))
end

local function RunReanchorPositionOnlyBody()
    local aliasCtx = _applyAliasCtx
    local d = aliasCtx.depth
    local key = aliasCtx.keyStack[d]
    local settings = aliasCtx.settingsStack[d]
    local isOwed = aliasCtx.forceStack[d]
    local gen, skipGen = unplaced.gens[key], unplaced.skipGens[key]

    local resolved, resolvedSecret = ResolveApplyFrameForKey(key, true)
    local twinKey, keyIsCanonical = GetTrackerTwinKey(key)
    if keyIsCanonical then
        RememberScopeFrame(key, resolved, resolvedSecret)
    end
    if resolvedSecret then
        unplaced.Note(key, "frame")
        return -- @secret-policy: defer-until-readable
    end
    if not resolved then
        -- What was asked for in the fight is brought there once the frame is back.
        if isOwed then unplaced.Note(key, "frame") end
        return
    end
    unplaced.TakePosition(key, gen)
    if hiddenByParent.IsForeign(key, resolved) then
        if key ~= "bossFrames" then unplaced.Unskip(key, skipGen) end
        unplaced.Skip(key, resolved)
        if QUI_Anchoring.layoutOwnedFrames[resolved] == key then QUI_Anchoring.layoutOwnedFrames[resolved] = nil end
        return
    end
    if twinKey and not keyIsCanonical and type(QUICore.db.profile.frameAnchoring[twinKey]) == "table" then
        local _, canonFrame, canonSecret = HasLiveCanonicalCustomTrackerFrame(twinKey)
        if canonSecret or canonFrame == resolved then return end
    end

    local parentFrame, chainSettings, isUnreadable, parentIsDirect, isStandIn, parentIsLive = ResolveParentFrame(
        settings.parent, key, _G.QUI_ReanchorFramePositionOnly, "positionOnly")
    if not parentFrame then
        -- The container of the auras that is the parent is nothing that is tried again on its own.
        if isUnreadable and not resolveUnreadableRetried[key] then unplaced.Note(key, "parent") end
        return -- @secret-policy: defer-until-readable
    end

    local point = settings.point or "CENTER"
    local relative = settings.relative or "CENTER"
    local offsetX = settings.offsetX or 0
    local offsetY = settings.offsetY or 0
    local useSizeStable = IsSizeStableAnchoringEnabled(settings)
    if CASTBAR_ANCHOR_KEYS[key] or IsDynamicSizeAnchorKey(key)
        or IsDynamicSizeAnchorKey(settings.parent) then
        useSizeStable = false
    end

    local H = nsHelpers or ns.Helpers
    local hasCastbar, isCyclic = HasCastbarAnchor(key)
    local live, isLiveSecret = unplaced.ContainerOf(key, resolved)
    if isLiveSecret then
        unplaced.Note(key, "place")
        return -- @secret-policy: defer-until-readable
    end
    -- AnchorOrPin takes the mover for a container by itself, unless that is for another container.
    local willPin = live ~= nil or hasCastbar
        or (ParentRestricts(parentFrame._quiHostMover or parentFrame)
            and (CASTBAR_ANCHOR_KEYS[key]
                or (IsDynamicSizeAnchorKey(key) and not FrameSelfRestricts(resolved))))
    -- By its own edge a frame needs no size, so nothing is missing for that.
    local missing = 0
    local ok, positioned, isRejected = ns.SafeCall("best-effort-style", function()
        _forceAnchorClear = willPin
        if useSizeStable then
            local centerX, centerY, dimSecret
            centerX, centerY, dimSecret, missing = ComputeCenterOffsetsForAnchor(
                resolved, key, parentFrame, point, relative, offsetX, offsetY, settings.parent, parentIsDirect
            )
            local isSec = ActiveSecretPred()
            -- as in _ApplyFrameAnchorInner, where the boss frames go without that
            local scale
            if not dimSecret and key ~= "bossFrames" and resolved.GetScale then scale = resolved:GetScale() end
            if dimSecret or (isSec and isSec(scale)) then
                unplaced.Note(key, "place")
                return -- @secret-policy: defer-until-readable
            end
            if type(scale) == "number" and scale > 0 then
                centerX, centerY = centerX / scale, centerY / scale
            end
            if not willPin and unplaced.MayClear(key, resolved) then
                H.BaseClearAllPoints(resolved)
            end
            unplaced.HandOver(live, parentIsLive, hasCastbar, isCyclic)
            return AnchorOrPin(key, resolved, "CENTER", parentFrame, "CENTER", centerX, centerY)
        end
        if not willPin and unplaced.MayClear(key, resolved) then
            H.BaseClearAllPoints(resolved)
        end
        unplaced.HandOver(live, parentIsLive, hasCastbar, isCyclic)
        return AnchorOrPin(key, resolved, point, parentFrame, relative, offsetX, offsetY)
    end)
    _forceAnchorClear = false
    if not ok or isRejected then
        if unplaced.Reject(key, "place", resolved, isOwed) then unplaced.KeepPlace(key) end
    elseif positioned then
        unplaced.Accept(key, "place")
    end
    unplaced.SkipContainer(key, live)
    if not unplaced.IsForeign(key, resolved) then
        unplaced.NoteStandIn(key, resolved, parentFrame, missing, isStandIn, chainSettings)
    end
end

_G.QUI_ForceReapplyFrameAnchor = function(key)
    if not QUI_Anchoring or not QUICore or not QUICore.db or not QUICore.db.profile then
        return
    end
    local anchoringDB = QUICore.db.profile.frameAnchoring
    local settings = GetSavedFrameAnchorSettings(anchoringDB, key)
    if settings and HasFrameResolverForKey(key) then
        QUI_Anchoring:ApplyFrameAnchor(key, settings, true)
    else
        hiddenByParent.Settle(key, anchoringDB)
        hiddenByParent.ShowOrphans()
    end
end

_G.QUI_ReassertAnchorAfterResize = function(key)
    if not key or not QUICore or not QUICore.db or not QUICore.db.profile then
        return
    end
    local layout = ns.QUI_LayoutMode
    if layout and layout.isActive then
        layout:ReassertAnchorAfterResize(key)
        return
    end
    local anchoringDB = QUICore.db.profile.frameAnchoring
    local settings = GetSavedFrameAnchorSettings(anchoringDB, key)
    if not settings then return end
    local parent = settings.parent
    if not parent or parent == "disabled" then return end
    if _G.QUI_LayoutModeClearPending then
        _G.QUI_LayoutModeClearPending(key)
    end
    _G.QUI_ForceReapplyFrameAnchor(key)
    if _G.QUI_LayoutModeSyncHandle then
        _G.QUI_LayoutModeSyncHandle(key)
    end
end

-- isOwed: the fight or an unreadable parent has put it off, so it is tried again when the client rejects it
_G.QUI_ReanchorFramePositionOnly = function(key, isOwed)
    if not key then return end
    if InCombatLockdown() then
        latchCombatConsumerOp(key, "positionOnly", _G.QUI_ReanchorFramePositionOnly)
        return
    end
    if not QUI_Anchoring or not QUICore or not QUICore.db or not QUICore.db.profile then return end
    local anchoringDB = QUICore.db.profile.frameAnchoring
    if not anchoringDB then return end
    local settings = RuntimeAnchor(key, anchoringDB[key])
    if type(settings) ~= "table" then settings = nil end
    -- It does not go by a link, but finds out just as well that there is none any more.
    hiddenByParent.CheckLink(key, settings)
    if not settings then return end

    isOwed = isOwed == true or unplaced.position[key] ~= nil
    if not HasFrameResolverForKey(key) and not isOwed then return end

    local d, prevActive = OpenAliasScope()
    _applyAliasCtx.keyStack[d] = key
    _applyAliasCtx.settingsStack[d] = settings
    _applyAliasCtx.forceStack[d] = isOwed
    local entry, position = unplaced.entries[key], unplaced.position
    local isBoth = position[key] == unplaced.BOTH
        or (position[key] == nil and entry ~= nil and (entry.frame or entry.parent or entry.place) ~= nil)
    local outerKey, outerAsked = unplaced.asking, unplaced.asked
    unplaced.asking, unplaced.asked = key, isBoth and unplaced.BOTH or true
    local ok, err = xpcall(RunReanchorPositionOnlyBody, IdentityErrHandler)
    -- A resolver may be up to an answer later.
    if not ok and isOwed then unplaced.Note(key, "frame") end
    unplaced.asking, unplaced.asked = outerKey, outerAsked
    CloseAliasScope(d, prevActive)
    if not ok then
        error(err, 0)
    end
end

-- Finds the parent of an overlay and, for a centred one, measures it. Both share one alias scope:
-- a stand-in for a secret canonical tracker is not measured, whatever its resolver returns next.
local function RunOverlayParentBody()
    local d = _applyAliasCtx.depth
    local key, settings = _applyAliasCtx.keyStack[d], _applyAliasCtx.settingsStack[d]
    local overlayFrame, retryOverlay = _applyAliasCtx.selfStack[d], _applyAliasCtx.forceStack[d]
    local parentFrame, _, parentUnreadable, parentIsDirect = ResolveParentFrame(
        settings.parent, key, retryOverlay, overlayFrame)
    if parentUnreadable and InCombatLockdown() then return nil end
    if not IsSizeStableAnchoringEnabled(settings) or CASTBAR_ANCHOR_KEYS[key]
        or IsDynamicSizeAnchorKey(key) or IsDynamicSizeAnchorKey(settings.parent)
    then
        return parentFrame, false
    end
    return parentFrame, true, GetParentAnchorRect(parentFrame, settings.parent, parentIsDirect)
end

_G.QUI_AnchorOverlayToParent = function(overlayFrame, key, overlayW, overlayH)
    local isSec = nsHelpers and nsHelpers.IsSecretValue
    if isSec and isSec(overlayFrame) then
        if InCombatLockdown() then
            pendingAnchoredFrameUpdateAfterCombat = true
        end
        return -- @secret-policy: reject-secret-value
    end
    if not overlayFrame or not key then return end
    if not QUI_Anchoring or not QUICore or not QUICore.db or not QUICore.db.profile then return end
    local anchoringDB = QUICore.db.profile.frameAnchoring
    if not anchoringDB then return end
    local settings = RuntimeAnchor(key, anchoringDB[key])
    if type(settings) ~= "table" then return end

    local wSecret = isSec and isSec(overlayW)
    local hSecret = isSec and isSec(overlayH)
    local reacquireW = wSecret == true
    local reacquireH = hSecret == true
    local savedW = (not wSecret) and overlayW or nil
    local savedH = (not hSecret) and overlayH or nil
    local function retryOverlay()
        local w = savedW
        if reacquireW and overlayFrame.GetWidth then
            w = overlayFrame:GetWidth()
        end
        local h = savedH
        if reacquireH and overlayFrame.GetHeight then
            h = overlayFrame:GetHeight()
        end
        _G.QUI_AnchorOverlayToParent(overlayFrame, key, w, h)
    end
    -- Any write to the overlay may put it out of reach for the rest of the fight. It is placed after that then.
    local function isOutOfReach()
        if not unplaced.IsBlocked(overlayFrame) then return false end
        pendingAnchoredFrameUpdateAfterCombat = true
        latchCombatConsumerOp(key, overlayFrame, retryOverlay)
        return true
    end
    local function resetOverlay()
        if isOutOfReach() then return false end
        overlayFrame:ClearAllPoints()
        if overlayW and overlayW > 0 then
            if isOutOfReach() then return false end
            overlayFrame:SetWidth(overlayW)
        end
        if overlayH and overlayH > 0 then
            if isOutOfReach() then return false end
            overlayFrame:SetHeight(overlayH)
        end
        return not isOutOfReach()
    end
    if isOutOfReach() then return end
    if wSecret or hSecret then
        if InCombatLockdown() then
            pendingAnchoredFrameUpdateAfterCombat = true
            latchCombatConsumerOp(key, overlayFrame, retryOverlay)
        end
        return -- @secret-policy: reject-secret-value
    end

    local d, prevActive = OpenAliasScope()
    _applyAliasCtx.selfStack[d] = overlayFrame
    _applyAliasCtx.keyStack[d] = key
    _applyAliasCtx.settingsStack[d] = settings
    _applyAliasCtx.forceStack[d] = retryOverlay
    local ok, parentFrame, useSizeStable, parentW, parentH, parentSecret = xpcall(RunOverlayParentBody, IdentityErrHandler)
    CloseAliasScope(d, prevActive)
    if not ok then
        error(parentFrame, 0)
    end
    if not parentFrame then return end
    if parentFrame._quiHostMover then
        parentFrame = parentFrame._quiHostMover
    end

    local point = settings.point or "CENTER"
    local relative = settings.relative or "CENTER"
    local offsetX = settings.offsetX or 0
    local offsetY = settings.offsetY or 0

    if useSizeStable then
        if parentSecret then
            if InCombatLockdown() then
                pendingAnchoredFrameUpdateAfterCombat = true
                latchCombatConsumerOp(key, overlayFrame, retryOverlay)
            end
            return -- @secret-policy: reject-secret-value
        end
        if not resetOverlay() then return end
        if parentFrame ~= UIParent then
            if parentW < TINY_ANCHOR_THRESHOLD then parentW = LAYOUT_HANDLE_MIN end
            if parentH < TINY_ANCHOR_THRESHOLD then parentH = LAYOUT_HANDLE_MIN end
        end
        local ow = (overlayW or 1) < TINY_ANCHOR_THRESHOLD and LAYOUT_HANDLE_MIN or (overlayW or 1)
        local oh = (overlayH or 1) < TINY_ANCHOR_THRESHOLD and LAYOUT_HANDLE_MIN or (overlayH or 1)
        local targetX, targetY = GetPointOffsetForRect(relative or "CENTER", parentW, parentH)
        local sourceX, sourceY = GetPointOffsetForRect(point or "CENTER", ow, oh)
        local centerX = (targetX + (offsetX or 0) - sourceX)
        local centerY = (targetY + (offsetY or 0) - sourceY)
        overlayFrame:SetPoint("CENTER", parentFrame, "CENTER", centerX, centerY)
    else
        if not resetOverlay() then return end
        overlayFrame:SetPoint(point, parentFrame, relative, offsetX, offsetY)
    end
end

local pendingOverrideReapply = nil

DebouncedReapplyOverrides = function()
    if pendingOverrideReapply then return end
    pendingOverrideReapply = true
    C_Timer.After(0.15, function()
        pendingOverrideReapply = nil
        if QUI_Anchoring then
            QUI_Anchoring:ApplyAllFrameAnchors()
        end
    end)
end

local function HookRefreshGlobal(name)
    local original = _G[name]
    if not original then return end
    _G[name] = function(...)
        original(...)
        DebouncedReapplyOverrides()
    end
end

HookRefreshGlobal("QUI_RefreshCastbar")
HookRefreshGlobal("QUI_RefreshCastbars")
HookRefreshGlobal("QUI_RefreshUnitFrames")
HookRefreshGlobal("QUI_RefreshGroupFrames")
HookRefreshGlobal("QUI_RefreshNCDM")
HookRefreshGlobal("QUI_RefreshCDMBuffLayout")
HookRefreshGlobal("QUI_RefreshRaidBuffs")

C_Timer.After(0, function()
    HookRefreshGlobal("QUI_RefreshCustomTrackers")
    if ns.PartyInterrupts then hooksecurefunc(ns.PartyInterrupts, "Refresh", DebouncedReapplyOverrides) end
    HookRefreshGlobal("QUI_RefreshBrezCounter")
    HookRefreshGlobal("QUI_RefreshAtonementCounter")
    HookRefreshGlobal("QUI_RefreshCombatTimer")
    HookRefreshGlobal("QUI_RefreshRangeCheck")
    HookRefreshGlobal("QUI_RefreshXPTracker")
    HookRefreshGlobal("QUI_RefreshActionTracker")
    HookRefreshGlobal("QUI_RefreshSkyriding")
    HookRefreshGlobal("QUI_RefreshPetWarning")
    HookRefreshGlobal("QUI_RefreshFocusCastAlert")
end)

local anchoredFramesPostHooks = {}

function QUI_Anchoring.RegisterAnchoredFramesPostHook(name, fn)
    if type(name) ~= "string" or type(fn) ~= "function" then return end
    for _, hook in ipairs(anchoredFramesPostHooks) do
        if hook.name == name then
            hook.fn = fn
            return
        end
    end
    anchoredFramesPostHooks[#anchoredFramesPostHooks + 1] = { name = name, fn = fn }
end

local function RunAnchoredFramesPostHooks(...)
    for _, hook in ipairs(anchoredFramesPostHooks) do
        ns.SafeCall("bulkhead", hook.fn, ...)
    end
end

local previousUpdateAnchoredFrames = _G.QUI_UpdateAnchoredFrames
local previousUpdateAnchoredUnitFrames = _G.QUI_UpdateAnchoredUnitFrames
local previousUpdateCDMAnchoredUnitFrames = _G.QUI_UpdateCDMAnchoredUnitFrames

_G.QUI_UpdateAnchoredFrames = function(...)
    if previousUpdateAnchoredFrames and previousUpdateAnchoredFrames ~= _G.QUI_UpdateAnchoredFrames then
        previousUpdateAnchoredFrames(...)
    end
    DebouncedReapplyOverrides()
    RunAnchoredFramesPostHooks(...)
end

_G.QUI_UpdateAnchoredUnitFrames = function(...)
    if previousUpdateAnchoredUnitFrames and previousUpdateAnchoredUnitFrames ~= _G.QUI_UpdateAnchoredUnitFrames and previousUpdateAnchoredUnitFrames ~= previousUpdateAnchoredFrames then
        previousUpdateAnchoredUnitFrames(...)
    end
    _G.QUI_UpdateAnchoredFrames(...)
end

_G.QUI_UpdateCDMAnchoredUnitFrames = function(...)
    if previousUpdateCDMAnchoredUnitFrames and previousUpdateCDMAnchoredUnitFrames ~= _G.QUI_UpdateCDMAnchoredUnitFrames and previousUpdateCDMAnchoredUnitFrames ~= previousUpdateAnchoredFrames then
        previousUpdateCDMAnchoredUnitFrames(...)
    end
    _G.QUI_UpdateAnchoredFrames(...)
end

-- targetKey, twinKey: from ResolveSubtreeRoot
local function HasAnchoredDescendants(targetKey, twinKey, anchoringDB)
    if not anchoringDB then return false end
    local graph = EnsureAnchorGraph(anchoringDB)
    -- Until CombatRequestMayRun is over: any of the frames may run code of others that has the graph built anew.
    _anchorGraph.readers = _anchorGraph.readers + 1
    local childrenOf = graph.childrenOf
    local edgeFollowsFallback = graph.edgeFollowsFallback
    local direct = childrenOf[targetKey]
    if direct and #direct > 0 then return true end
    local twinChildren = twinKey and childrenOf[twinKey]
    if twinChildren and #twinChildren > 0 then return true end
    if targetKey == "cdmEssential" and graph.autoHeightKeys and #graph.autoHeightKeys > 0 then
        return true
    end
    local fbKids = FALLBACK_DEPENDENTS[targetKey]
    if fbKids then
        local visited = { [targetKey] = true }
        local stack = {}
        local sp = 0
        for i = 1, #fbKids do
            local fbKey = fbKids[i]
            if not visited[fbKey] then
                visited[fbKey] = true
                local fbFrame = ResolveFrameForVisibilityProbe(fbKey)
                local fbVis = fbFrame and nsHelpers.FrameVisibleSecure(fbFrame, 0)
                if fbVis ~= true then
                    sp = sp + 1
                    stack[sp] = fbKey
                end
            end
        end
        while sp > 0 do
            local cur = stack[sp]
            stack[sp] = nil
            sp = sp - 1
            local kids = childrenOf[cur]
            if kids then
                for j = 1, #kids do
                    local child = kids[j]
                    if edgeFollowsFallback[child] == true then
                        return true
                    elseif not visited[child] and not FRAME_ANCHOR_FALLBACKS[child] then
                        visited[child] = true
                        local cFrame = ResolveFrameForVisibilityProbe(child)
                        local cVis = cFrame and nsHelpers.FrameVisibleSecure(cFrame, 0)
                        if cVis ~= true then
                            sp = sp + 1
                            stack[sp] = child
                        end
                    end
                end
            end
            local fbs = FALLBACK_DEPENDENTS[cur]
            if fbs then
                for i = 1, #fbs do
                    local fbKey = fbs[i]
                    if not visited[fbKey] then
                        visited[fbKey] = true
                        local fbFrame = ResolveFrameForVisibilityProbe(fbKey)
                        local fbVis = fbFrame and nsHelpers.FrameVisibleSecure(fbFrame, 0)
                        if fbVis ~= true then
                            sp = sp + 1
                            stack[sp] = fbKey
                        end
                    end
                end
            end
        end
    end
    return false
end

local function RunCombatRequestBody()
    local anchoringDB = QUICore and QUICore.db and QUICore.db.profile
        and QUICore.db.profile.frameAnchoring
    local rootKey, twinKey, canonSecret = ResolveSubtreeRoot(
        _applyAliasCtx.keyStack[_applyAliasCtx.depth], anchoringDB)
    local castbarAnchored = HasCastbarAnchor(rootKey)
    -- A secret canonical resolver hides which saved entry the root stands for and with it the
    -- children, so assume there are some.
    if canonSecret or (not castbarAnchored and HasAnchoredDescendants(rootKey, twinKey, anchoringDB)) then
        pendingAnchoredFrameUpdateAfterCombat = true
    end
    return castbarAnchored
end

-- Queues the regen pass when a combat request for targetKey needs one, and returns whether
-- the request may run right away. All lookups share one probe of the canonical resolver.
local function CombatRequestMayRun(targetKey)
    local d, prevActive = OpenAliasScope()
    _applyAliasCtx.keyStack[d] = targetKey
    local savedReaders = _anchorGraph.readers
    local ok, castbarAnchored = xpcall(RunCombatRequestBody, IdentityErrHandler)
    _anchorGraph.readers = savedReaders
    CloseAliasScope(d, prevActive)
    if not ok then
        error(castbarAnchored, 0)
    end
    return castbarAnchored
end

_G.QUI_UpdateFramesAnchoredTo = function(targetKeyOrFrame)
    if not targetKeyOrFrame then return end

    local targetKey = targetKeyOrFrame
    if type(targetKeyOrFrame) ~= "string" then
        targetKey = nil
        if QUI_Anchoring and QUI_Anchoring.anchorTargets then
            for name, entry in pairs(QUI_Anchoring.anchorTargets) do
                if entry.frame == targetKeyOrFrame then
                    targetKey = name
                    break
                end
            end
        end
        if not targetKey then return end
    end

    targetKey = NormalizeParentKey(targetKey)

    if InCombatLockdown()
        and targetKey ~= "cdmEssential" and targetKey ~= "cdmUtility"
        and targetKey ~= "buffIcon" and targetKey ~= "buffBar"
        and targetKey ~= "buffFrame" and targetKey ~= "debuffFrame"
        and not CombatRequestMayRun(targetKey)
    then
        return
    end

    local anchoringDB = QUICore and QUICore.db and QUICore.db.profile
        and QUICore.db.profile.frameAnchoring

    if anchoringDB and QUI_Anchoring then
        RunSubtreeOrdered(QUI_Anchoring, anchoringDB, targetKey, true, false, false)
    end
    ScheduleAnchoredDescendantsRoundedRefresh(targetKey)
end

if ns.Registry then
    ns.Registry:Register("anchoring", {
        refresh = _G.QUI_ApplyAllFrameAnchors,
        priority = 70,
        group = "anchoring",
        importCategories = { "layout" },
    })
end
