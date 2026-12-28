local ADDON_NAME, ns = ...
local QUICore = ns.Addon
local LSM = ns.LSM
local Sources = ns.CDMSources

local GetCore = ns.Helpers.GetCore

local type = type
local pcall = pcall
local ipairs = ipairs
local tostring = tostring
local CreateFrame = CreateFrame
local InCombatLockdown = InCombatLockdown
local C_Timer = C_Timer
local table_insert = table.insert

local CDMBuffLayout = {}
ns.CDMBuffLayout = CDMBuffLayout

local inInitSafeWindow = false

local Helpers = ns.Helpers

local function GetBuffIconViewer() return _G.QUI_GetCDMViewerFrame("buffIcon") end
local function GetBuffBarViewer() return _G.QUI_GetCDMViewerFrame("buffBar") end
local function GetEssentialViewer() return _G.QUI_GetCDMViewerFrame("essential") end
local function GetUtilityViewer() return _G.QUI_GetCDMViewerFrame("utility") end

local floor = math.floor

local function snapPx(value, px)
    if value == 0 then return 0 end
    return floor(value / px + 0.5) * px
end

-- Snap a CENTER offset so the icon's edges land on whole pixels (see
-- QUICore:PixelSnapCenter); snapping the center alone leaves both edges
-- on half-pixels whenever the extent rounds to an odd pixel count, which
-- renders 1px borders 2px wide.
local function snapCenter(center, extent, frame)
    return (QUICore:PixelSnapCenter(center, extent, frame))
end

local viewerBuffState = Helpers.CreateStateTable()
local TRACKED_BAR_SECRET_SENTINEL = {}

local abs = math.abs

local WoW_IsSecretValue = issecretvalue
local WoW_CanAccessTable = canaccesstable

local function IsAccessibleTable(tbl)
    if WoW_IsSecretValue and WoW_IsSecretValue(tbl) then
        return false -- @secret-policy: reject-secret-value
    end
    if type(tbl) ~= "table" then return false end
    local canAccess = WoW_CanAccessTable or _G.canaccesstable
    if canAccess and not canAccess(tbl) then
        return false -- @secret-policy: reject-secret-value
    end
    return true
end

local function ReadNumber(value, fallback)
    if WoW_IsSecretValue and WoW_IsSecretValue(value) then return fallback end
    local valueType = type(value)
    if valueType == "number" then return value end
    if valueType == "string" then return tonumber(value) or fallback end
    return fallback
end

local function ReadString(value, fallback)
    if WoW_IsSecretValue and WoW_IsSecretValue(value) then return fallback end
    if type(value) == "string" then return value end
    return fallback
end

local function ReadBoolean(value, fallback)
    if WoW_IsSecretValue and WoW_IsSecretValue(value) then return fallback end
    if type(value) == "boolean" then return value end
    return fallback
end

local function RunBestEffort(fn, ...)
    if ns.SafeCall then
        return ns.SafeCall("best-effort-style", fn, ...)
    end
    return true, fn(...)
end

local function PositionMatchesTolerance(icon, expectedX, tolerance)
    if not icon then return false end
    local point, _, _, xOfs = icon:GetPoint(1)
    if not point then return false end
    return abs((xOfs or 0) - expectedX) <= (tolerance or 2)
end

local PIN_POINT_FRAC = {
    TOPLEFT     = { 0,   1   }, TOP    = { 0.5, 1   }, TOPRIGHT    = { 1, 1   },
    LEFT        = { 0,   0.5 }, CENTER = { 0.5, 0.5 }, RIGHT       = { 1, 0.5 },
    BOTTOMLEFT  = { 0,   0   }, BOTTOM = { 0.5, 0   }, BOTTOMRIGHT = { 1, 0   },
}

local function ReadFrameShownTriState(frame)
    if not (frame and frame.IsShown) then return false end
    local ok, shown = RunBestEffort(frame.IsShown, frame)
    if not ok then return nil end
    if WoW_IsSecretValue and WoW_IsSecretValue(shown) then
        return nil -- @secret-policy: reject-secret-value
    end
    return ReadBoolean(shown, false)
end

local function ReadFrameShownSafe(frame)
    return ReadFrameShownTriState(frame) == true
end

local function ReadFrameWidthSafe(frame)
    if not (frame and frame.GetWidth) then return nil end
    local ok, rawW = RunBestEffort(frame.GetWidth, frame)
    if not ok then return nil end
    return ReadNumber(rawW, nil)
end

local function IsFrameVisiblyShown(frame)
    if not ReadFrameShownSafe(frame) then
        return false
    end
    local alpha = 1
    if frame.GetAlpha then
        local okA, rawA = RunBestEffort(frame.GetAlpha, frame)
        if okA then alpha = ReadNumber(rawA, 1) end
    end
    if alpha <= 0.01 then
        return false
    end
    local width = ReadFrameWidthSafe(frame) or 0
    local height = 0
    if frame.GetHeight then
        local okH, rawH = RunBestEffort(frame.GetHeight, frame)
        if okH then height = ReadNumber(rawH, 0) end
    end
    if width <= 1 or height <= 1 then
        return false
    end
    return true
end

local function GetFrameTopEdge(frame)
    if not frame then return nil end
    if frame.GetTop then
        local okTop, rawTop = RunBestEffort(frame.GetTop, frame)
        local top = okTop and ReadNumber(rawTop, nil) or nil
        if type(top) == "number" then
            return top
        end
    end
    local rawCenterY
    if frame.GetCenter then
        local okCenter, _, cy = RunBestEffort(frame.GetCenter, frame)
        if okCenter then
            rawCenterY = cy
        end
    end
    local centerY = ReadNumber(rawCenterY, nil)
    local height
    if frame.GetHeight then
        local okHeight, rawHeight = RunBestEffort(frame.GetHeight, frame)
        if okHeight then
            height = ReadNumber(rawHeight, nil)
        end
    end
    if type(centerY) == "number" and type(height) == "number" then
        return centerY + (height / 2)
    end
    return nil
end

local function GetTopVisibleResourceBarFrame()
    if QUICore and QUICore.GetResourceBarsProxy then
        local proxy = QUICore:GetResourceBarsProxy()
        if proxy and IsFrameVisiblyShown(proxy) then
            local hasPrimary = QUICore.powerBar and IsFrameVisiblyShown(QUICore.powerBar)
            local hasSecondary = QUICore.secondaryPowerBar and IsFrameVisiblyShown(QUICore.secondaryPowerBar)
            if hasPrimary or hasSecondary then
                return proxy
            end
        end
    end

    local candidates = {}
    if QUICore then
        if QUICore.powerBar then
            table_insert(candidates, QUICore.powerBar)
        end
        if QUICore.secondaryPowerBar then
            table_insert(candidates, QUICore.secondaryPowerBar)
        end
    end

    local bestFrame, bestTop
    for _, frame in ipairs(candidates) do
        if IsFrameVisiblyShown(frame) then
            local top = GetFrameTopEdge(frame)
            if type(top) == "number" and (not bestTop or top > bestTop) then
                bestTop = top
                bestFrame = frame
            end
        end
    end

    return bestFrame
end

local function ResolveTrackedBarAnchorFrame(anchorTo)
    if not anchorTo or anchorTo == "disabled" then
        return nil
    end
    if anchorTo == "screen" then
        return UIParent
    elseif anchorTo == "essential" then
        return GetEssentialViewer()
    elseif anchorTo == "utility" then
        return GetUtilityViewer()
    elseif anchorTo == "primary" then
        if QUICore and QUICore.GetSwapAwareBarFor then
            local f = QUICore:GetSwapAwareBarFor("primary")
            if f then return f end
        end
        return QUICore and QUICore.powerBar
    elseif anchorTo == "secondary" then
        if QUICore and QUICore.GetSwapAwareBarFor then
            local f = QUICore:GetSwapAwareBarFor("secondary")
            if f then return f end
        end
        return QUICore and QUICore.secondaryPowerBar
    elseif anchorTo == "playerFrame" then
        return _G.QUI_UnitFrames and _G.QUI_UnitFrames.player
    elseif anchorTo == "targetFrame" then
        return _G.QUI_UnitFrames and _G.QUI_UnitFrames.target
    end
    return nil
end

local function GetTrackedBarAnchorWidth(anchorTo, anchorFrame)
    if not anchorFrame then return nil end

    local width
    if anchorTo == "essential" or anchorTo == "utility" then
        local afvs = _G.QUI_GetCDMViewerState and _G.QUI_GetCDMViewerState(anchorFrame)
        width = (afvs and ReadNumber(afvs.iconWidth, nil))
            or (afvs and ReadNumber(afvs.row1Width, nil))
            or ReadFrameWidthSafe(anchorFrame)
    else
        width = ReadFrameWidthSafe(anchorFrame)
    end

    if type(width) ~= "number" or width <= 1 then
        return nil
    end
    return width
end

local function anchorCacheMatches(cache, anchorTo, placement, anchorFrame, sourcePoint, targetPoint, px, py)
    if cache == nil then return false end
    if cache.anchorTo ~= anchorTo then return false end
    if cache.placement ~= placement then return false end
    if cache.anchorFrame ~= anchorFrame then return false end
    if cache.sourcePoint ~= sourcePoint then return false end
    if cache.targetPoint ~= targetPoint then return false end
    if abs((cache.px or 0) - (px or 0)) > 0.5 then return false end
    if abs((cache.py or 0) - (py or 0)) > 0.5 then return false end
    return true
end

local function ReadReadablePositiveScale(frame)
    if not (frame and frame.GetEffectiveScale) then return nil end
    local ok, s = RunBestEffort(frame.GetEffectiveScale, frame)
    if not ok or (WoW_IsSecretValue and WoW_IsSecretValue(s)) or type(s) ~= "number" or s <= 0 then
        return nil
    end
    return s
end

local function ReadReadableFrameRect(frame)
    if not frame then return nil end
    if not (frame.GetLeft and frame.GetRight and frame.GetTop and frame.GetBottom) then
        return nil
    end
    local okL, l = RunBestEffort(frame.GetLeft, frame)
    local okR, r = RunBestEffort(frame.GetRight, frame)
    local okT, t = RunBestEffort(frame.GetTop, frame)
    local okB, b = RunBestEffort(frame.GetBottom, frame)
    if not (okL and okR and okT and okB) then return nil end
    if WoW_IsSecretValue and (WoW_IsSecretValue(l) or WoW_IsSecretValue(r)
        or WoW_IsSecretValue(t) or WoW_IsSecretValue(b)) then
        return nil
    end
    if type(l) ~= "number" or type(r) ~= "number" or type(t) ~= "number" or type(b) ~= "number" then
        return nil
    end
    local s = ReadReadablePositiveScale(frame)
    if not s then return nil end
    return l, r, t, b, s
end

local function ComputeProtectedTargetPinPoint(target, targetPoint, offsetX, offsetY, uiScaleOverride)
    if not target then return nil, nil, true end
    if not (target.GetLeft and target.GetRight and target.GetTop and target.GetBottom) then
        return nil, nil, true
    end
    local tL, tR, tT, tB, tS = ReadReadableFrameRect(target)
    if not tL then
        return nil, nil, false -- @secret-policy: preserve-last-pin-when-unreadable
    end
    local uiS = uiScaleOverride
    if not uiS then
        if UIParent and UIParent.GetEffectiveScale then
            uiS = ReadReadablePositiveScale(UIParent)
            if not uiS then
                return nil, nil, false -- @secret-policy: preserve-last-pin-when-unreadable
            end
        else
            uiS = 1
        end
    end
    local frac = PIN_POINT_FRAC[targetPoint] or PIN_POINT_FRAC.CENTER
    local k = tS / uiS
    local l, r, b, t = tL * k, tR * k, tB * k, tT * k
    local px = l + (r - l) * frac[1] + (offsetX or 0)
    local py = b + (t - b) * frac[2] + (offsetY or 0)
    return px, py, true
end

local function ProtectedPinTargetMatches(cache, anchorTo, placement, anchorFrame, sourcePoint, targetPoint)
    return cache ~= nil
        and cache.isProtectedPin == true
        and cache.anchorTo == anchorTo
        and cache.placement == placement
        and cache.anchorFrame == anchorFrame
        and cache.sourcePoint == sourcePoint
        and cache.targetPoint == targetPoint
        and type(cache.px) == "number"
        and type(cache.py) == "number"
end

local function ProtectedPinCacheMatches(cache, anchorTo, placement, anchorFrame, sourcePoint, targetPoint, offsetX, offsetY)
    return ProtectedPinTargetMatches(cache, anchorTo, placement, anchorFrame, sourcePoint, targetPoint)
        and cache.offsetX == offsetX
        and cache.offsetY == offsetY
end

-- Returns readable, point count and point 1 of a viewer; no points at all is readable.
-- PinFrameToTargetAbsolute raises when the count, a point name or the relative frame is secret, and
-- writes the point again on every call when GetPoint throws or an offset is secret or not a number.
local function ReadViewerPoint(viewer)
    local n
    if viewer.GetNumPoints then
        local okN, rawN = RunBestEffort(viewer.GetNumPoints, viewer)
        if not okN or (WoW_IsSecretValue and WoW_IsSecretValue(rawN)) or type(rawN) ~= "number" then
            return false -- @secret-policy: preserve-last-pin-when-unreadable
        end
        n = rawN
    end
    if not viewer.GetPoint or (n ~= nil and n < 1) then return true, n end
    local okP, pt, relTo, relPt, xOfs, yOfs = RunBestEffort(viewer.GetPoint, viewer, 1)
    if not okP or (WoW_IsSecretValue and (WoW_IsSecretValue(pt) or WoW_IsSecretValue(relTo)
        or WoW_IsSecretValue(relPt) or WoW_IsSecretValue(xOfs) or WoW_IsSecretValue(yOfs))) then
        return false -- @secret-policy: preserve-last-pin-when-unreadable
    end
    if pt == nil or type(xOfs) ~= "number" or type(yOfs) ~= "number" then return false end
    return true, n, pt, relTo, relPt, xOfs, yOfs
end

local function ProtectedPinGeometryReadable(viewer, anchorFrame, targetPoint)
    if viewer.GetEffectiveScale and not ReadReadablePositiveScale(viewer) then return false end
    if not ReadViewerPoint(viewer) then return false end
    local _, _, targetReadable = ComputeProtectedTargetPinPoint(anchorFrame, targetPoint)
    return targetReadable
end

-- PixelRound reads its frame's scale again, and falls back to UIParent when that read is secret.
-- Handing it the scale already read here keeps such a fallback from being cached as exact.
local readScaleRef = { GetEffectiveScale = function(self) return self.scale end }

local function SafePixelRoundForViewer(viewer, scale, rawVal, vbs, rawKey, roundedKey)
    if not scale and vbs and vbs[rawKey] == rawVal and vbs[roundedKey] ~= nil then
        return vbs[roundedKey], true
    end
    if QUICore and QUICore.PixelRound then
        readScaleRef.scale = scale
        local okRound, rounded = RunBestEffort(QUICore.PixelRound, QUICore, rawVal, scale and readScaleRef or viewer)
        if okRound and not (WoW_IsSecretValue and WoW_IsSecretValue(rounded)) and type(rounded) == "number" then
            if scale and vbs then
                vbs[rawKey] = rawVal
                vbs[roundedKey] = rounded
            end
            return rounded, (scale ~= nil)
        end
    end
    if vbs and vbs[rawKey] == rawVal and vbs[roundedKey] ~= nil then
        return vbs[roundedKey], true
    end
    return rawVal, false
end

-- offsetScale is the viewer scale the returned offsets are exact for, nil when roundFailed.
local function RoundAnchorOffsets(viewer, vbs, rawX, rawY)
    local scale = ReadReadablePositiveScale(viewer)
    local offsetX, oxOK = SafePixelRoundForViewer(viewer, scale, rawX, vbs, "lastRawOffsetX", "lastRoundedOffsetX")
    local offsetY, oyOK = SafePixelRoundForViewer(viewer, scale, rawY, vbs, "lastRawOffsetY", "lastRoundedOffsetY")
    if not (oxOK and oyOK) then
        return offsetX, offsetY, true, nil
    end
    if scale then vbs.lastOffsetScale = scale end
    return offsetX, offsetY, false, vbs.lastOffsetScale
end

-- True when a relative anchor holds offsets rounded for another viewer scale. The 0.5 tolerance of
-- anchorCacheMatches would accept some of those.
local function RelativeAnchorScaleStale(cache, offsetX, offsetY, offsetScale)
    return cache ~= nil and cache.isProtectedPin ~= true
        and offsetScale ~= nil and cache.viewerScale ~= nil and offsetScale ~= cache.viewerScale
        and (cache.offsetX ~= offsetX or cache.offsetY ~= offsetY)
end

-- True unless the offsets were rounded for the viewer scale the anchor sits at. offsetScale is nil
-- when rounding failed; a protected pin's viewerScale is read back after pinning and can differ.
local function AnchorOffsetsProvisional(cache, offsetScale)
    return offsetScale == nil or cache.viewerScale == nil
        or (cache.isProtectedPin and cache.viewerScale ~= offsetScale)
end

local function writeAnchorCache(
    viewer, anchorTo, placement, anchorFrame, sourcePoint, targetPoint, px, py, isProtectedPin, offsetX, offsetY, offsetScale
)
    local vbs = viewerBuffState[viewer]
    if not vbs then
        vbs = {}
        viewerBuffState[viewer] = vbs
    end
    local cache = vbs.anchorCache
    if not cache then
        cache = {}
        vbs.anchorCache = cache
    end

    cache.anchorTo = anchorTo
    cache.placement = placement
    cache.anchorFrame = anchorFrame
    cache.sourcePoint = sourcePoint
    cache.targetPoint = targetPoint
    cache.offsetX = offsetX
    cache.offsetY = offsetY
    cache.px = px
    cache.py = py
    cache.isProtectedPin = isProtectedPin == true
    if cache.isProtectedPin then
        -- pinnedOffsetX/Y are the offsets the viewer was last confirmed to sit at. Other ones replace them
        -- only once this pin has been read back; until then nothing is confirmed.
        local offsetsConfirmed = cache.pinnedOffsetX == offsetX and cache.pinnedOffsetY == offsetY
        if not offsetsConfirmed then
            cache.pinnedOffsetX, cache.pinnedOffsetY = nil, nil
        end
        local numPts
        if viewer and viewer.GetNumPoints then
            local okN, n = RunBestEffort(viewer.GetNumPoints, viewer)
            if okN and not (WoW_IsSecretValue and WoW_IsSecretValue(n)) and type(n) == "number" then
                numPts = n
            end
        end
        cache.pinnedNumPoints = numPts
        local pPt, pRelTo, pRelPt, pX, pY
        if viewer and viewer.GetPoint then
            local okP, pt, relTo, relPt, xOfs, yOfs = RunBestEffort(viewer.GetPoint, viewer, 1)
            if okP and not (WoW_IsSecretValue and (WoW_IsSecretValue(pt) or WoW_IsSecretValue(relTo)
                or WoW_IsSecretValue(relPt) or WoW_IsSecretValue(xOfs) or WoW_IsSecretValue(yOfs))) then
                pPt, pRelTo, pRelPt, pX, pY = pt, relTo, relPt, xOfs, yOfs
            end
        end
        local vScale = ReadReadablePositiveScale(viewer)
        local uiScale = ReadReadablePositiveScale(UIParent)
        if pPt == sourcePoint and pRelTo == UIParent and pRelPt == "BOTTOMLEFT"
            and type(pX) == "number" and type(pY) == "number" and vScale and uiScale then
            local frameToUI = vScale / uiScale
            local wantX, wantY = px / frameToUI, py / frameToUI
            -- PinFrameToTargetAbsolute leaves a pin within 0.5 of the wanted point alone. That is meant
            -- for target jitter, but would also keep an offset rounded for another scale.
            local placed = true
            if not offsetsConfirmed
                and (abs(pX - wantX) > 0.01 or abs(pY - wantY) > 0.01) then
                placed = RunBestEffort(viewer.SetPoint, viewer, sourcePoint, UIParent, "BOTTOMLEFT", wantX, wantY)
                if placed then pX, pY = wantX, wantY end
            end
            cache.px = pX * frameToUI
            cache.py = pY * frameToUI
            if placed then
                cache.pinnedOffsetX, cache.pinnedOffsetY = offsetX, offsetY
            else
                vScale = nil -- an unknown scale keeps the pin provisional, so it is retried
            end
        end
        cache.pinnedPt = pPt
        cache.pinnedRelTo = pRelTo
        cache.pinnedRelPt = pRelPt
        cache.pinnedX = pX
        cache.pinnedY = pY
        cache.viewerScale = vScale
        cache.uiScale = uiScale
    else
        cache.pinnedNumPoints = nil
        cache.pinnedPt = nil
        cache.pinnedRelTo = nil
        cache.pinnedRelPt = nil
        cache.pinnedX = nil
        cache.pinnedY = nil
        cache.viewerScale = offsetScale
        cache.uiScale = nil
    end
end

local function ResolveTrackedBarAnchorParams(viewer, settings)
    local anchorTo = settings.anchorTo or "disabled"
    local sourcePoint = settings.anchorSourcePoint or "CENTER"
    local targetPoint = settings.anchorTargetPoint or sourcePoint
    local placement = settings.anchorPlacement or "center"
    local spacing = settings.anchorSpacing or 0
    local useTopResourceBars = placement == "onTopResourceBars"
    local spacingX, spacingY = 0, 0
    local offsetX = settings.anchorOffsetX or 0
    local offsetY = settings.anchorOffsetY or 0

    if useTopResourceBars or placement == "onTop" then
        targetPoint = "TOP"
        spacingY = spacing
    elseif placement == "below" then
        targetPoint = "BOTTOM"
        spacingY = -spacing
    elseif placement == "left" then
        targetPoint = "LEFT"
        spacingX = -spacing
    elseif placement == "right" then
        targetPoint = "RIGHT"
        spacingX = spacing
    end

    local orientation = settings.orientation or "horizontal"
    local growUp = settings.growUp ~= false
    if orientation == "vertical" then
        sourcePoint = growUp and "LEFT" or "RIGHT"
    else
        sourcePoint = growUp and "BOTTOM" or "TOP"
    end

    local vbs
    if viewer then
        vbs = viewerBuffState[viewer]
        if not vbs then
            vbs = {}
            viewerBuffState[viewer] = vbs
        end
    end
    local roundFailed, offsetScale
    offsetX, offsetY, roundFailed, offsetScale = RoundAnchorOffsets(viewer, vbs, offsetX + spacingX, offsetY + spacingY)

    if not PIN_POINT_FRAC[sourcePoint] then sourcePoint = "CENTER" end
    if not PIN_POINT_FRAC[targetPoint] then targetPoint = sourcePoint end

    return anchorTo, placement, useTopResourceBars, sourcePoint, targetPoint, offsetX, offsetY, roundFailed, offsetScale
end

local function ApplyTrackedBarAnchor(settings)
    local viewer = GetBuffBarViewer()
    if not viewer then return false end
    if (_G.QUI_HasFrameAnchor and _G.QUI_HasFrameAnchor("buffBar")) or Helpers.IsEditModeActive() then
        local vbs = viewerBuffState[viewer]
        if vbs then
            vbs.anchorCache = nil
            vbs.anchorPending = false
            vbs.anchorPreserved = false
            vbs.anchorApplyFailed = false
            vbs.anchorApplyFailedState = nil
            vbs.anchorProvisional = false
        end
        return true
    end

    local anchorTo, placement, useTopResourceBars, sourcePoint, targetPoint, offsetX, offsetY, roundFailed, offsetScale =
        ResolveTrackedBarAnchorParams(viewer, settings)

    if anchorTo == "disabled" and not useTopResourceBars then
        local vbs = viewerBuffState[viewer]
        if vbs then
            vbs.anchorCache = nil
            vbs.anchorPending = false
            vbs.anchorPreserved = false
            vbs.anchorApplyFailed = false
            vbs.anchorApplyFailedState = nil
            vbs.anchorProvisional = false
        end
        return true
    end

    local anchorFrame = useTopResourceBars and GetTopVisibleResourceBarFrame() or ResolveTrackedBarAnchorFrame(anchorTo)
    if not anchorFrame and useTopResourceBars then
        anchorFrame = ResolveTrackedBarAnchorFrame(anchorTo)
    end
    if not anchorFrame then
        local vbs = viewerBuffState[viewer]
        if not vbs then
            vbs = {}
            viewerBuffState[viewer] = vbs
        end
        vbs.anchorCache = nil
        vbs.anchorPending = false
        vbs.anchorPreserved = false
        vbs.anchorApplyFailed = true
        vbs.anchorApplyFailedState = false
        vbs.anchorProvisional = false
        return false
    end
    if anchorFrame ~= UIParent then
        local shownState = ReadFrameShownTriState(anchorFrame)
        if shownState == nil then
            local vbs = viewerBuffState[viewer]
            if vbs and vbs.anchorCache and vbs.anchorCache.anchorFrame == anchorFrame
                and vbs.anchorCache.anchorTo == anchorTo
                and vbs.anchorCache.placement == placement
                and vbs.anchorCache.sourcePoint == sourcePoint
                and vbs.anchorCache.targetPoint == targetPoint
            then
                vbs.anchorPending = false
                vbs.anchorPreserved = true
                vbs.anchorApplyFailed = false
                vbs.anchorApplyFailedState = nil
                return true -- @secret-policy: preserve-last-pin-when-unreadable
            end
            if not vbs then
                vbs = {}
                viewerBuffState[viewer] = vbs
            end
            vbs.anchorCache = nil
            vbs.anchorPending = false
            vbs.anchorPreserved = false
            vbs.anchorApplyFailed = true
            vbs.anchorApplyFailedState = TRACKED_BAR_SECRET_SENTINEL
            vbs.anchorProvisional = false
            return false
        elseif shownState == false then
            local vbs = viewerBuffState[viewer]
            if not vbs then
                vbs = {}
                viewerBuffState[viewer] = vbs
            end
            vbs.anchorCache = nil
            vbs.anchorPending = false
            vbs.anchorPreserved = false
            vbs.anchorApplyFailed = true
            vbs.anchorApplyFailedState = false
            vbs.anchorProvisional = false
            return false
        end
    end

    local vbs = viewerBuffState[viewer]
    if not vbs then
        vbs = {}
        viewerBuffState[viewer] = vbs
    end

    local ok, px, py
    local isProtectedPin = Helpers.FrameIsProtected(anchorFrame) or Helpers.FrameIsAnchoringRestricted(anchorFrame)
    if isProtectedPin then
        if not ProtectedPinGeometryReadable(viewer, anchorFrame, targetPoint) then
            vbs.anchorPending = false
            if ProtectedPinTargetMatches(vbs.anchorCache, anchorTo, placement, anchorFrame, sourcePoint, targetPoint) then
                vbs.anchorPreserved = true
                vbs.anchorApplyFailed = false
                vbs.anchorApplyFailedState = nil
                return true -- @secret-policy: preserve-last-pin-when-unreadable
            end
            -- Nothing to preserve, so leave the viewer alone. Failed state true means "shown, but its
            -- geometry is unreadable": SyncTrackedBarSnapshot retries once that geometry reads again.
            vbs.anchorCache = nil
            vbs.anchorPreserved = false
            vbs.anchorApplyFailed = true
            vbs.anchorApplyFailedState = true
            vbs.anchorProvisional = false
            return false
        end
        local okCall
        okCall, ok, px, py = RunBestEffort(
            Helpers.PinFrameToTargetAbsolute, viewer, sourcePoint, anchorFrame, targetPoint, offsetX, offsetY)
        ok = okCall and ok
    else
        px, py = offsetX, offsetY
        if vbs.anchorCache and vbs.anchorCache.isProtectedPin ~= true
            and anchorCacheMatches(vbs.anchorCache, anchorTo, placement, anchorFrame, sourcePoint, targetPoint, px, py)
            and (roundFailed or not vbs.anchorProvisional)
            and not RelativeAnchorScaleStale(vbs.anchorCache, px, py, offsetScale)
        then
            vbs.anchorPending = false
            vbs.anchorPreserved = false
            vbs.anchorApplyFailed = false
            vbs.anchorApplyFailedState = nil
            vbs.anchorProvisional = roundFailed and true or false
            return true
        end
        ok = ns.SafeCall("best-effort-style", function()
            viewer:ClearAllPoints()
            viewer:SetPoint(sourcePoint, anchorFrame, targetPoint, offsetX, offsetY)
        end)
    end

    if ok then
        writeAnchorCache(viewer, anchorTo, placement, anchorFrame, sourcePoint, targetPoint, px, py, isProtectedPin, offsetX, offsetY, offsetScale)
        viewerBuffState[viewer].anchorPending = false
        viewerBuffState[viewer].anchorPreserved = false
        viewerBuffState[viewer].anchorApplyFailed = false
        viewerBuffState[viewer].anchorApplyFailedState = nil
        viewerBuffState[viewer].anchorProvisional = AnchorOffsetsProvisional(vbs.anchorCache, offsetScale)
        return true
    end
    viewerBuffState[viewer] = viewerBuffState[viewer] or {}
    viewerBuffState[viewer].anchorApplyFailed = true
    viewerBuffState[viewer].anchorApplyFailedState = false
    viewerBuffState[viewer].anchorProvisional = false
    viewerBuffState[viewer].anchorCache = nil
    viewerBuffState[viewer].anchorPending = true
    viewerBuffState[viewer].anchorPreserved = false
    return false
end

local function CheckProtectedPinDrifted(
    viewer, cache, checkTargetRect, preWantPX, preWantPY, preTargetReadable, preUiScale, preViewerScale
)
    if not (viewer and cache and cache.isProtectedPin) then
        return false, true
    end

    -- Validate ALL required geometry probes unconditionally before deciding to
    -- repair so an unreadable/invalid scale, count, point, or target rect never
    -- triggers a failing pin write or clears the cache.
    local pointsReadable, n, pt, relTo, relPt, cx, cy = ReadViewerPoint(viewer)
    if not pointsReadable then
        return false, false -- @secret-policy: preserve-last-pin-when-unreadable
    end

    local vScale = preViewerScale
    if vScale == nil and viewer.GetEffectiveScale then
        vScale = ReadReadablePositiveScale(viewer)
        if not vScale then
            return false, false -- @secret-policy: preserve-last-pin-when-unreadable
        end
    end

    local uiScale = preUiScale
    if uiScale == nil and UIParent and UIParent.GetEffectiveScale then
        uiScale = ReadReadablePositiveScale(UIParent)
        if not uiScale then
            return false, false -- @secret-policy: preserve-last-pin-when-unreadable
        end
    end

    local drifted = false
    if n ~= nil then
        local expectedPts = cache.pinnedNumPoints or 1
        if n ~= expectedPts then
            drifted = true
        elseif cache.pinnedNumPoints == nil then
            cache.pinnedNumPoints = n
        end
    end

    if not drifted and viewer.GetPoint and (n == nil or n >= 1) then
        if pt ~= cache.pinnedPt or relTo ~= cache.pinnedRelTo or relPt ~= cache.pinnedRelPt then
            drifted = true
        elseif type(cache.pinnedX) ~= "number" or type(cx) ~= "number" or abs(cx - cache.pinnedX) > 0.5 then
            drifted = true
        elseif type(cache.pinnedY) ~= "number" or type(cy) ~= "number" or abs(cy - cache.pinnedY) > 0.5 then
            drifted = true
        end
    end

    if not drifted and vScale then
        if cache.viewerScale == nil or abs(vScale - cache.viewerScale) > 1e-4 then
            drifted = true
        end
    end

    if not drifted and uiScale then
        if cache.uiScale == nil or abs(uiScale - cache.uiScale) > 1e-4 then
            drifted = true
        end
    end

    local livePX, livePY
    if type(cx) == "number" and type(cy) == "number" and vScale and uiScale then
        local frameToUI = vScale / uiScale
        livePX = cx * frameToUI
        livePY = cy * frameToUI
        if not drifted then
            if abs(livePX - (cache.px or 0)) > 0.5
                or abs(livePY - (cache.py or 0)) > 0.5 then
                drifted = true
            end
        end
    end

    if checkTargetRect or drifted then
        local wantPX, wantPY, targetReadable
        if preTargetReadable ~= nil then
            wantPX, wantPY, targetReadable = preWantPX, preWantPY, preTargetReadable
        else
            wantPX, wantPY, targetReadable = ComputeProtectedTargetPinPoint(
                cache.anchorFrame, cache.targetPoint, cache.offsetX, cache.offsetY, uiScale)
        end
        if not targetReadable then
            return false, false -- @secret-policy: preserve-last-pin-when-unreadable
        end
        if checkTargetRect and not drifted then
            if wantPX == nil then
                drifted = true
            elseif type(cache.px) ~= "number" or type(cache.py) ~= "number"
                or abs(wantPX - cache.px) > 0.5 or abs(wantPY - cache.py) > 0.5
                or (livePX ~= nil and (abs(wantPX - livePX) > 0.5 or abs(wantPY - livePY) > 0.5)) then
                drifted = true
            end
        end
    end

    return drifted, true
end

local function RepairProtectedTrackedBarAnchorIfDrifted(
    settings, preWantPX, preWantPY, preTargetReadable, preUiScale, preViewerScale
)
    local viewer = GetBuffBarViewer()
    if not viewer then return end
    if (_G.QUI_HasFrameAnchor and _G.QUI_HasFrameAnchor("buffBar")) or Helpers.IsEditModeActive() then
        return
    end
    local vbs = viewerBuffState[viewer]
    local cache = vbs and vbs.anchorCache
    if not (cache and cache.isProtectedPin) then return end

    local drifted = CheckProtectedPinDrifted(
        viewer, cache, true, preWantPX, preWantPY, preTargetReadable, preUiScale, preViewerScale)
    if drifted then
        RunBestEffort(ApplyTrackedBarAnchor, settings)
    end
end

-- Returns nil when the viewer's point cannot be read in full. Any count but one is drift, even if point 1 matches.
local function ViewerMatchesAnchorCache(viewer, cache)
    if not (viewer and cache and viewer.GetPoint) then return true end
    local pointReadable, n, pt, relTo, relPt, xOfs, yOfs = ReadViewerPoint(viewer)
    if not pointReadable then return nil end -- @secret-policy: preserve-last-pin-when-unreadable
    if n ~= nil and n ~= 1 then return false end
    if relTo == nil or relPt == nil then return nil end
    return pt == cache.sourcePoint and relTo == cache.anchorFrame and relPt == cache.targetPoint
        and abs(xOfs - (cache.px or 0)) <= 0.5
        and abs(yOfs - (cache.py or 0)) <= 0.5
end

local function ApplyBuffIconAnchor(settings)
    local viewer = GetBuffIconViewer()
    if not viewer then return end
    if _G.QUI_HasFrameAnchor and _G.QUI_HasFrameAnchor("buffIcon") then
        local vbs = viewerBuffState[viewer]
        if vbs then
            vbs.anchorCache = nil
            vbs.hasAppliedAnchor = nil
            vbs.anchorPending = false
            vbs.anchorProvisional = nil
            vbs.anchorIsAbsolute = nil
        end
        return
    end
    if Helpers.IsEditModeActive() then
        local vbs = viewerBuffState[viewer]
        if vbs then
            vbs.anchorCache = nil
        end
        return
    end

    local anchorTo = settings.anchorTo or "disabled"
    if anchorTo == "disabled" then
        local vbs = viewerBuffState[viewer]
        if not vbs or (not vbs.anchorCache and not vbs.hasAppliedAnchor) then
            return
        end
        local originalPoints = vbs.originalPoints
        local restored = true
        if originalPoints and #originalPoints > 0 then
            local allValid = true
            for _, pointData in ipairs(originalPoints) do
                local relTo = pointData.relativeTo
                if (WoW_IsSecretValue and (WoW_IsSecretValue(pointData.point)
                    or WoW_IsSecretValue(relTo) or WoW_IsSecretValue(pointData.relativePoint)
                    or WoW_IsSecretValue(pointData.xOfs) or WoW_IsSecretValue(pointData.yOfs)))
                    or type(pointData.point) ~= "string"
                    or (type(relTo) == "table" and not IsAccessibleTable(relTo))
                then
                    allValid = false -- @secret-policy: reject-secret-value
                    break
                end
            end
            if not allValid then
                restored = false
            else
                local rollbackPoints
                local rollbackCaptureOK = true
                local okCurN, curN = RunBestEffort(viewer.GetNumPoints, viewer)
                if not okCurN or (WoW_IsSecretValue and WoW_IsSecretValue(curN))
                    or type(curN) ~= "number"
                then
                    rollbackCaptureOK = false -- @secret-policy: reject-secret-value
                elseif curN > 0 then
                    rollbackPoints = {}
                    for i = 1, curN do
                        local okP, p, rt, rp, x, y = RunBestEffort(viewer.GetPoint, viewer, i)
                        if okP and not (WoW_IsSecretValue and (WoW_IsSecretValue(p) or WoW_IsSecretValue(rt)
                            or WoW_IsSecretValue(rp) or WoW_IsSecretValue(x) or WoW_IsSecretValue(y)))
                            and type(p) == "string"
                            and not (type(rt) == "table" and not IsAccessibleTable(rt))
                        then
                            rollbackPoints[#rollbackPoints + 1] = { p, rt, rp, x or 0, y or 0 }
                        else
                            rollbackPoints = nil
                            rollbackCaptureOK = false -- @secret-policy: reject-secret-value
                            break
                        end
                    end
                end
                if not rollbackCaptureOK then
                    restored = false
                else
                    restored = RunBestEffort(function()
                        viewer:ClearAllPoints()
                        for _, pointData in ipairs(originalPoints) do
                            viewer:SetPoint(
                                pointData.point,
                                pointData.relativeTo,
                                pointData.relativePoint,
                                pointData.xOfs,
                                pointData.yOfs
                            )
                        end
                    end) == true
                    if not restored and rollbackPoints and #rollbackPoints > 0 then
                        RunBestEffort(function()
                            viewer:ClearAllPoints()
                            for _, rp in ipairs(rollbackPoints) do
                                viewer:SetPoint(rp[1], rp[2], rp[3], rp[4], rp[5])
                            end
                        end)
                    end
                end
            end
        end
        if restored then
            vbs.anchorCache = nil
            vbs.hasAppliedAnchor = nil
            vbs.anchorPending = nil
            vbs.anchorProvisional = nil
            vbs.anchorIsAbsolute = nil
        else
            vbs.anchorCache = nil
            vbs.anchorPending = true
        end
        return
    end

    local sourcePoint = settings.anchorSourcePoint or "CENTER"
    local targetPoint = settings.anchorTargetPoint or sourcePoint
    local placement = settings.anchorPlacement or "center"
    local spacing = settings.anchorSpacing or 0
    local spacingX, spacingY = 0, 0
    local offsetX = settings.anchorOffsetX or 0
    local offsetY = settings.anchorOffsetY or 0

    if placement == "onTop" then
        sourcePoint = "BOTTOM"
        targetPoint = "TOP"
        spacingY = spacing
    elseif placement == "below" then
        sourcePoint = "TOP"
        targetPoint = "BOTTOM"
        spacingY = -spacing
    elseif placement == "left" then
        sourcePoint = "RIGHT"
        targetPoint = "LEFT"
        spacingX = -spacing
    elseif placement == "right" then
        sourcePoint = "LEFT"
        targetPoint = "RIGHT"
        spacingX = spacing
    end

    local vbs
    if viewer then
        vbs = viewerBuffState[viewer]
        if not vbs then
            vbs = {}
            viewerBuffState[viewer] = vbs
        end
    end
    local roundFailed, offsetScale
    offsetX, offsetY, roundFailed, offsetScale = RoundAnchorOffsets(viewer, vbs, offsetX + spacingX, offsetY + spacingY)

    if not PIN_POINT_FRAC[sourcePoint] then sourcePoint = "CENTER" end
    if not PIN_POINT_FRAC[targetPoint] then targetPoint = sourcePoint end

    local anchorFrame = ResolveTrackedBarAnchorFrame(anchorTo)
    if not anchorFrame then
        vbs.anchorCache = nil
        vbs.anchorPending = true
        return
    end
    if anchorFrame ~= UIParent then
        local shownState = ReadFrameShownTriState(anchorFrame)
        if shownState == nil then
            if vbs.anchorCache and vbs.anchorCache.anchorFrame == anchorFrame
                and vbs.anchorCache.anchorTo == anchorTo
                and vbs.anchorCache.placement == placement
                and vbs.anchorCache.sourcePoint == sourcePoint
                and vbs.anchorCache.targetPoint == targetPoint
            then
                vbs.anchorPending = vbs.anchorCache.offsetX ~= offsetX or vbs.anchorCache.offsetY ~= offsetY
                -- Nothing is applied here, so an anchor holding inexact offsets stays provisional.
                vbs.anchorProvisional = AnchorOffsetsProvisional(vbs.anchorCache, offsetScale)
                return -- @secret-policy: preserve-last-pin-when-unreadable
            end
            vbs.anchorCache = nil
            vbs.anchorPending = true
            return
        elseif shownState == false then
            vbs.anchorCache = nil
            vbs.anchorPending = true
            return
        end
    end

    if not vbs.originalPoints then
        local originalPoints = {}
        local validOrig = true
        local okN, rawNumPoints = RunBestEffort(viewer.GetNumPoints, viewer)
        if not okN or (WoW_IsSecretValue and WoW_IsSecretValue(rawNumPoints))
            or type(rawNumPoints) ~= "number"
        then
            validOrig = false -- @secret-policy: reject-secret-value
        else
            local numPoints = rawNumPoints or 0
            for i = 1, numPoints do
                local okP, point, relativeTo, relativePoint, xOfs, yOfs = RunBestEffort(viewer.GetPoint, viewer, i)
                if not okP or (WoW_IsSecretValue and (WoW_IsSecretValue(point) or WoW_IsSecretValue(relativeTo)
                    or WoW_IsSecretValue(relativePoint) or WoW_IsSecretValue(xOfs) or WoW_IsSecretValue(yOfs)))
                then
                    validOrig = false -- @secret-policy: reject-secret-value
                    break
                end
                if type(point) ~= "string"
                    or (type(relativeTo) == "table" and not IsAccessibleTable(relativeTo))
                    or (relativePoint ~= nil and type(relativePoint) ~= "string")
                    or (xOfs ~= nil and type(xOfs) ~= "number")
                    or (yOfs ~= nil and type(yOfs) ~= "number")
                then
                    validOrig = false
                    break
                end
                originalPoints[#originalPoints + 1] = {
                    point = point,
                    relativeTo = relativeTo,
                    relativePoint = relativePoint,
                    xOfs = xOfs or 0,
                    yOfs = yOfs or 0,
                }
            end
        end
        if not validOrig then
            vbs.anchorCache = nil
            vbs.anchorPending = true
            return
        end
        vbs.originalPoints = originalPoints
    end

    local ok, px, py
    local isAbsolute = Helpers.FrameIsProtected(anchorFrame) or Helpers.FrameIsAnchoringRestricted(anchorFrame)
    if isAbsolute then
        if not ProtectedPinGeometryReadable(viewer, anchorFrame, targetPoint) then
            if ProtectedPinTargetMatches(vbs.anchorCache, anchorTo, placement, anchorFrame, sourcePoint, targetPoint) then
                vbs.anchorPending = not ProtectedPinCacheMatches(
                    vbs.anchorCache, anchorTo, placement, anchorFrame, sourcePoint, targetPoint, offsetX, offsetY)
                vbs.anchorProvisional = AnchorOffsetsProvisional(vbs.anchorCache, offsetScale)
                vbs.anchorIsAbsolute = true
                return -- @secret-policy: preserve-last-pin-when-unreadable
            end
            vbs.anchorCache = nil
            vbs.anchorPending = true
            return
        end
        vbs.hasAppliedAnchor = true
        local okCall
        okCall, ok, px, py = RunBestEffort(
            Helpers.PinFrameToTargetAbsolute, viewer, sourcePoint, anchorFrame, targetPoint, offsetX, offsetY)
        ok = okCall and ok
    else
        px, py = offsetX, offsetY
        if vbs.anchorCache and vbs.anchorCache.isProtectedPin ~= true
            and anchorCacheMatches(vbs.anchorCache, anchorTo, placement, anchorFrame, sourcePoint, targetPoint, px, py)
            and (roundFailed or not vbs.anchorProvisional)
            and not RelativeAnchorScaleStale(vbs.anchorCache, px, py, offsetScale)
            and ViewerMatchesAnchorCache(viewer, vbs.anchorCache) ~= false
        then
            vbs.anchorCache.viewerScale = offsetScale or vbs.anchorCache.viewerScale
            vbs.anchorPending = false
            vbs.anchorProvisional = roundFailed and true or false
            vbs.anchorIsAbsolute = false
            return
        end
        vbs.hasAppliedAnchor = true
        ok = RunBestEffort(function()
            viewer:ClearAllPoints()
            viewer:SetPoint(sourcePoint, anchorFrame, targetPoint, offsetX, offsetY)
        end)
    end

    if ok then
        writeAnchorCache(viewer, anchorTo, placement, anchorFrame, sourcePoint, targetPoint, px, py, isAbsolute, offsetX, offsetY, offsetScale)
        vbs.hasAppliedAnchor = true
        vbs.anchorPending = false
        vbs.anchorProvisional = AnchorOffsetsProvisional(vbs.anchorCache, offsetScale)
        vbs.anchorIsAbsolute = isAbsolute and true or false
    else
        vbs.anchorCache = nil
        vbs.anchorPending = true
        vbs.anchorProvisional = false
    end
end

local GetDB = Helpers.CreateDBGetter("ncdm")

local function GetBuffSettings()
    local db = GetDB()
    if db and db.buff then
        local buff = db.buff
        if buff.aspectRatioCrop == nil and buff.shape then
            if buff.shape == "rectangle" or buff.shape == "flat" then
                buff.aspectRatioCrop = 1.33
            else
                buff.aspectRatioCrop = 1.0
            end
        end
        return buff
    end
    return {
        enabled = true,
        iconSize = 42,
        borderSize = 2,
        aspectRatioCrop = 1.0,
        zoom = 0,
        padding = 0,
        opacity = 1.0,
        anchorTo = "disabled",
        anchorPlacement = "center",
        anchorSpacing = 0,
        anchorSourcePoint = "CENTER",
        anchorTargetPoint = "CENTER",
        anchorOffsetX = 0,
        anchorOffsetY = 0,
    }
end

local function GetTrackedBarSettings()
    local db = GetDB()
    if db and db.trackedBar then
        if db.trackedBar.colorOverrides == nil then
            db.trackedBar.colorOverrides = {}
        end
        return db.trackedBar
    end
    return {
        enabled = true,
        barHeight = 25,
        barWidth = 215,
        texture = "Quazii v5",
        useClassColor = true,
        barColor = {0.376, 0.647, 0.980, 1},
        barOpacity = 1.0,
        borderSize = 2,
        bgColor = {0, 0, 0, 1},
        bgOpacity = 0.5,
        textSize = 14,
        spacing = 2,
        growUp = true,
        hideText = false,
        inactiveMode = "hide",
        inactiveAlpha = 0.3,
        desaturateInactive = false,
        reserveSlotWhenInactive = false,
        autoWidth = false,
        autoWidthOffset = 0,
        anchorTo = "disabled",
        anchorPlacement = "center",
        anchorSpacing = 0,
        anchorSourcePoint = "CENTER",
        anchorTargetPoint = "CENTER",
        anchorOffsetX = 0,
        anchorOffsetY = 0,
        orientation = "horizontal",
        fillDirection = "up",
        iconPosition = "top",
        showTextOnVertical = false,
        colorOverrides = {},
    }
end

local function GetTrackedBarSourceViewer()
    return _G["BuffBarCooldownViewer"] or GetBuffBarViewer()
end

local function GetTrackedBarName(frame)
    local region = frame and frame.Name
    if not region or not region.GetText then return nil, false end
    local okText, rawText = pcall(region.GetText, region)
    if not okText then return nil, true end
    local wasSecret = false
    if WoW_IsSecretValue and WoW_IsSecretValue(rawText) then
        wasSecret = true -- @secret-policy: reject-secret-value
    end
    local text = ReadString(rawText, nil)
    if not text or text == "" then return nil, wasSecret end
    return text, false
end

local trackedBarSpellNameCache = {}
local trackedBarCatalogState = { cache = {}, cdInfoRef = {}, overrideSnap = {}, baseSnap = {}, fieldMask = {}, nilRef = {} }
local probeTrackedBarSnapshotOnly = false
local lastSpellDataSnap = {}

local function InvalidateTrackedBarCatalogCache()
    local cache = trackedBarCatalogState.cache
    local refs = trackedBarCatalogState.cdInfoRef
    local ov = trackedBarCatalogState.overrideSnap
    local bs = trackedBarCatalogState.baseSnap
    local fm = trackedBarCatalogState.fieldMask
    for k in pairs(cache) do cache[k] = nil end
    for k in pairs(refs) do refs[k] = nil end
    for k in pairs(ov) do ov[k] = nil end
    for k in pairs(bs) do bs[k] = nil end
    for k in pairs(fm) do fm[k] = nil end
    for k in pairs(trackedBarSpellNameCache) do trackedBarSpellNameCache[k] = nil end
end

local function ReadTrackedBarSnapshotField(value, isBool)
    if WoW_IsSecretValue and WoW_IsSecretValue(value) then
        return TRACKED_BAR_SECRET_SENTINEL -- @secret-policy: encode-secret-as-placeholder
    end
    if isBool then
        if type(value) == "boolean" then return value end
        return false
    end
    local vt = type(value)
    if vt == "number" then return value end
    if vt == "string" then return tonumber(value) end
    return nil
end

local function HasPlainNumericEntry(list)
    if not IsAccessibleTable(list) then return false end
    for i = 1, #list do
        if ReadNumber(list[i], nil) ~= nil then return true end
    end
    return false
end

local function SanitizeSpellIDList(rawList)
    if not IsAccessibleTable(rawList) then
        return nil -- @secret-policy: reject-secret-value
    end
    local clean
    for i = 1, #rawList do
        local id = ReadNumber(rawList[i], nil)
        if id then
            if not clean then clean = {} end
            clean[#clean + 1] = id
        end
    end
    return clean
end

local function GetTrackedBarSpellData(frame)
    local snapshotOnly = probeTrackedBarSnapshotOnly
    probeTrackedBarSnapshotOnly = false
    if not frame then return nil end

    local cid = ReadTrackedBarSnapshotField(frame.cooldownID, false)
    local plainCooldownID = type(cid) == "number" and cid or nil
    local cdInfo = frame.cooldownInfo
    local plainCdInfo = not (WoW_IsSecretValue and WoW_IsSecretValue(cdInfo)) and type(cdInfo) == "table" and IsAccessibleTable(cdInfo) and cdInfo or nil
    cdInfo = plainCdInfo

    local linkedSpellID, overrideSpellID, baseSpellID, linkedList, name, auraInst
    local snapLinked, snapOverride, snapBase, snapName
    local nameHadSecret = false
    if cdInfo then
        snapLinked = ReadTrackedBarSnapshotField(cdInfo.linkedSpellID, false)
        snapOverride = ReadTrackedBarSnapshotField(cdInfo.overrideSpellID, false)
        snapBase = ReadTrackedBarSnapshotField(cdInfo.spellID, false)
        linkedSpellID = ReadNumber(cdInfo.linkedSpellID, nil)
        overrideSpellID = ReadNumber(cdInfo.overrideSpellID, nil)
        baseSpellID = ReadNumber(cdInfo.spellID, nil)
        local rawList = cdInfo.linkedSpellIDs
        if IsAccessibleTable(rawList) then
            linkedList = rawList
        end
        local rawCdName = cdInfo.name
        if WoW_IsSecretValue and WoW_IsSecretValue(rawCdName) then
            nameHadSecret = true -- @secret-policy: reject-secret-value
        else
            local parsedName = ReadString(rawCdName, nil)
            if parsedName and parsedName ~= "" then
                name = parsedName
            end
        end
        auraInst = ReadTrackedBarSnapshotField(cdInfo.auraInstanceID, false)
    end
    if auraInst == nil then
        auraInst = ReadTrackedBarSnapshotField(frame.auraInstanceID, false)
    end

    if plainCooldownID then
        local cdInfoKey = plainCdInfo or trackedBarCatalogState.nilRef
        local frameOvKey = snapOverride ~= nil and snapOverride or trackedBarCatalogState.nilRef
        local frameBaseKey = snapBase ~= nil and snapBase or trackedBarCatalogState.nilRef
        local needLinked = not HasPlainNumericEntry(linkedList)
        local needOverride = not overrideSpellID
        local needBase = not baseSpellID
        local needName = not name
        local fieldMask = (needLinked and 1 or 0)
            + (needOverride and 2 or 0)
            + (needBase and 4 or 0)
            + (needName and 8 or 0)
        local cacheMatches = trackedBarCatalogState.cdInfoRef[plainCooldownID] == cdInfoKey
            and trackedBarCatalogState.overrideSnap[plainCooldownID] == frameOvKey
            and trackedBarCatalogState.baseSnap[plainCooldownID] == frameBaseKey
            and trackedBarCatalogState.fieldMask[plainCooldownID] == fieldMask
        if not cacheMatches and trackedBarCatalogState.cache[plainCooldownID] ~= nil then
            trackedBarCatalogState.cache[plainCooldownID] = nil
            trackedBarCatalogState.cdInfoRef[plainCooldownID] = nil
            trackedBarCatalogState.overrideSnap[plainCooldownID] = nil
            trackedBarCatalogState.baseSnap[plainCooldownID] = nil
            trackedBarCatalogState.fieldMask[plainCooldownID] = nil
        end
        if fieldMask ~= 0 then
            local preLinkedList = linkedList
            local preSnapOverride, preOverrideSpellID = snapOverride, overrideSpellID
            local preSnapBase, preBaseSpellID = snapBase, baseSpellID
            local preName, preNameHadSecret = name, nameHadSecret
            for attempt = 1, 2 do
                local apiInfo
                local fromCache = false
                if attempt == 1 and cacheMatches then
                    apiInfo = trackedBarCatalogState.cache[plainCooldownID]
                    if apiInfo ~= nil then
                        if IsAccessibleTable(apiInfo) then
                            fromCache = true
                        else
                            trackedBarCatalogState.cache[plainCooldownID] = nil
                            trackedBarCatalogState.cdInfoRef[plainCooldownID] = nil
                            trackedBarCatalogState.overrideSnap[plainCooldownID] = nil
                            trackedBarCatalogState.baseSnap[plainCooldownID] = nil
                            trackedBarCatalogState.fieldMask[plainCooldownID] = nil
                            apiInfo = nil
                        end
                    end
                end
                if not fromCache then
                    apiInfo = ns.CDMCatalog and ns.CDMCatalog.GetCooldownInfo
                        and ns.CDMCatalog.GetCooldownInfo(plainCooldownID)
                end
                local apiHadSecret = false
                if IsAccessibleTable(apiInfo) then
                    if needLinked then
                        local rawApiList = apiInfo.linkedSpellIDs
                        if WoW_IsSecretValue and WoW_IsSecretValue(rawApiList) then
                            apiHadSecret = true -- @secret-policy: reject-secret-value
                        elseif type(rawApiList) == "table" then
                            if not IsAccessibleTable(rawApiList) then
                                apiHadSecret = true -- @secret-policy: reject-secret-value
                            else
                                if HasPlainNumericEntry(rawApiList) or linkedList == nil then
                                    linkedList = rawApiList
                                end
                                for i = 1, #rawApiList do
                                    if WoW_IsSecretValue and WoW_IsSecretValue(rawApiList[i]) then
                                        apiHadSecret = true -- @secret-policy: reject-secret-value
                                        break
                                    end
                                end
                            end
                        end
                    end
                    if needOverride then
                        local apiOverrideSnap = ReadTrackedBarSnapshotField(apiInfo.overrideSpellID, false)
                        if apiOverrideSnap == TRACKED_BAR_SECRET_SENTINEL then
                            apiHadSecret = true
                        end
                        if apiOverrideSnap ~= nil then
                            snapOverride = apiOverrideSnap
                            if type(apiOverrideSnap) == "number" then
                                overrideSpellID = apiOverrideSnap
                            end
                        end
                    end
                    if needBase then
                        local apiBaseSnap = ReadTrackedBarSnapshotField(apiInfo.spellID, false)
                        if apiBaseSnap == TRACKED_BAR_SECRET_SENTINEL then
                            apiHadSecret = true
                        end
                        if apiBaseSnap ~= nil then
                            snapBase = apiBaseSnap
                            if type(apiBaseSnap) == "number" then
                                baseSpellID = apiBaseSnap
                            end
                        end
                    end
                    if needName then
                        local rawApiName = apiInfo.name
                        if WoW_IsSecretValue and WoW_IsSecretValue(rawApiName) then
                            nameHadSecret = true -- @secret-policy: reject-secret-value
                            apiHadSecret = true
                        else
                            local parsedApiName = ReadString(rawApiName, nil)
                            if parsedApiName and parsedApiName ~= "" then
                                name = parsedApiName
                            end
                        end
                    end
                end
                if fromCache and apiHadSecret then
                    trackedBarCatalogState.cache[plainCooldownID] = nil
                    trackedBarCatalogState.cdInfoRef[plainCooldownID] = nil
                    trackedBarCatalogState.overrideSnap[plainCooldownID] = nil
                    trackedBarCatalogState.baseSnap[plainCooldownID] = nil
                    trackedBarCatalogState.fieldMask[plainCooldownID] = nil
                    linkedList = preLinkedList
                    snapOverride, overrideSpellID = preSnapOverride, preOverrideSpellID
                    snapBase, baseSpellID = preSnapBase, preBaseSpellID
                    name, nameHadSecret = preName, preNameHadSecret
                else
                    if not fromCache and IsAccessibleTable(apiInfo) and not apiHadSecret then
                        trackedBarCatalogState.cache[plainCooldownID] = apiInfo
                        trackedBarCatalogState.cdInfoRef[plainCooldownID] = cdInfoKey
                        trackedBarCatalogState.overrideSnap[plainCooldownID] = frameOvKey
                        trackedBarCatalogState.baseSnap[plainCooldownID] = frameBaseKey
                        trackedBarCatalogState.fieldMask[plainCooldownID] = fieldMask
                    end
                    break
                end
            end
        end
    end

    if not name then
        local directName, directSecret = GetTrackedBarName(frame)
        if directName then
            name = directName
        else
            local barName, barSecret = GetTrackedBarName(frame.Bar)
            if barName then
                name = barName
            elseif directSecret or barSecret then
                nameHadSecret = true
            end
        end
    end

    local resolvedSpellID = linkedSpellID or overrideSpellID or baseSpellID
    if not resolvedSpellID and name then
        local spellInfo = Sources and Sources.QuerySpellInfo and Sources.QuerySpellInfo(name)
        if IsAccessibleTable(spellInfo) and not (WoW_IsSecretValue and WoW_IsSecretValue(spellInfo.spellID))
            and type(spellInfo.spellID) == "number" then
            baseSpellID = baseSpellID or spellInfo.spellID
            snapBase = baseSpellID
            resolvedSpellID = spellInfo.spellID
        end
    end

    if not name and resolvedSpellID then
        local cachedName = trackedBarSpellNameCache[resolvedSpellID]
        if cachedName then
            name = cachedName
        else
            local spellInfo = Sources and Sources.QuerySpellInfo and Sources.QuerySpellInfo(resolvedSpellID)
            if IsAccessibleTable(spellInfo) and not (WoW_IsSecretValue and WoW_IsSecretValue(spellInfo.name))
                and type(spellInfo.name) == "string" and spellInfo.name ~= "" then
                trackedBarSpellNameCache[resolvedSpellID] = spellInfo.name
                name = spellInfo.name
            end
        end
    end

    if name then
        snapName = name
    elseif nameHadSecret then
        snapName = TRACKED_BAR_SECRET_SENTINEL
    end

    lastSpellDataSnap.cid = cid
    lastSpellDataSnap.linked = snapLinked
    lastSpellDataSnap.override = snapOverride
    lastSpellDataSnap.base = snapBase
    lastSpellDataSnap.linkedList = linkedList
    lastSpellDataSnap.name = snapName
    lastSpellDataSnap.auraInst = auraInst

    if snapshotOnly then
        return nil
    end

    if not resolvedSpellID and not name and not plainCooldownID then
        return nil
    end

    local linkedSpellIDs = SanitizeSpellIDList(linkedList)

    return {
        spellID = resolvedSpellID,
        baseSpellID = baseSpellID or resolvedSpellID,
        overrideSpellID = overrideSpellID,
        linkedSpellID = linkedSpellID,
        linkedSpellIDs = linkedSpellIDs,
        name = name,
        cooldownID = plainCooldownID,
    }
end

local function GetTrackedBarIconTexture(frame, spellData)
    if not frame then return nil end
    local iconContainer = frame.Icon
    local iconTexture = iconContainer and (iconContainer.Icon or iconContainer.icon or iconContainer.texture)
    if iconTexture and iconTexture.GetTexture then
        local okTex, rawTexture = pcall(iconTexture.GetTexture, iconTexture)
        local texture
        if okTex then texture = rawTexture end
        if WoW_IsSecretValue and WoW_IsSecretValue(texture) then texture = nil end
        if texture and texture ~= 0 and texture ~= "" then
            return texture
        end
    end

    local spellID = spellData and (spellData.spellID or spellData.overrideSpellID or spellData.baseSpellID)
    if spellID then
        local info = Sources and Sources.QuerySpellInfo and Sources.QuerySpellInfo(spellID)
        if IsAccessibleTable(info) then
            local iconID = info.iconID
            if not (WoW_IsSecretValue and WoW_IsSecretValue(iconID)) and iconID then
                return iconID
            end
        end
    end

    return nil
end

local function HasTrackedBarIdentity(child)
    local rawCid = child.cooldownID
    local rawLidx = child.layoutIndex
    local hasCid = (WoW_IsSecretValue and WoW_IsSecretValue(rawCid)) or (rawCid ~= nil)
    local hasLidx = (WoW_IsSecretValue and WoW_IsSecretValue(rawLidx)) or (rawLidx ~= nil)
    return hasCid or hasLidx
end

local function ReadTrackedBarShownState(frame)
    if not frame or not frame.IsShown then return false end
    local okShown, shown = pcall(frame.IsShown, frame)
    if not okShown then return TRACKED_BAR_SECRET_SENTINEL end
    if WoW_IsSecretValue and WoW_IsSecretValue(shown) then
        return TRACKED_BAR_SECRET_SENTINEL -- @secret-policy: encode-secret-as-placeholder
    end
    return ReadBoolean(shown, false)
end

local pendingHarvestSnapshot = {
    valid = false,
    count = 0,
    linkedTotal = 0,
    frames = {},
    cooldownIDs = {},
    layoutIndices = {},
    shownStates = {},
    activeStates = {},
    linkedSpellIDs = {},
    overrideSpellIDs = {},
    spellIDs = {},
    names = {},
    auraInstanceIDs = {},
    linkedListLens = {},
    linkedListFlat = {},
}

local function GetTrackedBarRuntimeEntries()
    local viewer = GetTrackedBarSourceViewer()
    if not viewer then
        pendingHarvestSnapshot.valid = false
        return {}
    end

    local entries = {}
    local selection = viewer.Selection
    local pool = viewer.itemFramePool
    local harv = pendingHarvestSnapshot
    local count = 0
    local linkedPos = 0

    if pool and pool.EnumerateActive then
        for child in pool:EnumerateActive() do
            if not Helpers.CanAccessFrame(child) or (child.Bar and not Helpers.CanAccessFrame(child.Bar)) then
                pendingHarvestSnapshot.valid = false
                return nil
            end
            if child ~= selection and child.IsObjectType and child:IsObjectType("Frame")
                and child.Bar and child.Bar.IsObjectType and child.Bar:IsObjectType("StatusBar")
                and HasTrackedBarIdentity(child) then
                local spellData = GetTrackedBarSpellData(child)
                local shownState = ReadTrackedBarShownState(child)
                count = count + 1
                harv.frames[count] = child
                harv.cooldownIDs[count] = lastSpellDataSnap.cid
                harv.layoutIndices[count] = ReadTrackedBarSnapshotField(child.layoutIndex, false) or 9999
                harv.shownStates[count] = shownState
                harv.activeStates[count] = ReadTrackedBarSnapshotField(child.isActive, true)
                harv.linkedSpellIDs[count] = lastSpellDataSnap.linked
                harv.overrideSpellIDs[count] = lastSpellDataSnap.override
                harv.spellIDs[count] = lastSpellDataSnap.base
                harv.names[count] = lastSpellDataSnap.name
                harv.auraInstanceIDs[count] = lastSpellDataSnap.auraInst
                local linkedList = lastSpellDataSnap.linkedList
                local listLen = linkedList and #linkedList or 0
                harv.linkedListLens[count] = listLen
                for j = 1, listLen do
                    linkedPos = linkedPos + 1
                    harv.linkedListFlat[linkedPos] = ReadTrackedBarSnapshotField(linkedList[j], false)
                end
                if spellData then
                    entries[#entries + 1] = {
                        spellID = ReadNumber(spellData.spellID, nil),
                        baseSpellID = ReadNumber(spellData.baseSpellID, nil),
                        overrideSpellID = ReadNumber(spellData.overrideSpellID, nil),
                        linkedSpellID = spellData.linkedSpellID,
                        linkedSpellIDs = spellData.linkedSpellIDs,
                        name = ReadString(spellData.name, ""),
                        iconTexture = GetTrackedBarIconTexture(child, spellData),
                        cooldownID = ReadNumber(spellData.cooldownID, nil),
                        layoutIndex = ReadNumber(child.layoutIndex, 9999),
                        isActive = (shownState == true),
                        frame = child,
                    }
                end
            end
        end
    end

    for i = count + 1, harv.count do
        harv.frames[i] = nil
        harv.cooldownIDs[i] = nil
        harv.layoutIndices[i] = nil
        harv.shownStates[i] = nil
        harv.activeStates[i] = nil
        harv.linkedSpellIDs[i] = nil
        harv.overrideSpellIDs[i] = nil
        harv.spellIDs[i] = nil
        harv.names[i] = nil
        harv.auraInstanceIDs[i] = nil
        harv.linkedListLens[i] = nil
    end
    for i = linkedPos + 1, harv.linkedTotal do
        harv.linkedListFlat[i] = nil
    end
    harv.count = count
    harv.linkedTotal = linkedPos
    harv.valid = true

    table.sort(entries, function(a, b)
        local layoutA = a.layoutIndex or 9999
        local layoutB = b.layoutIndex or 9999
        if layoutA ~= layoutB then
            return layoutA < layoutB
        end
        local nameA = tostring(a.name or "")
        local nameB = tostring(b.name or "")
        if nameA ~= nameB then
            return nameA < nameB
        end
        return (a.spellID or 0) < (b.spellID or 0)
    end)

    return entries
end

local lastTrackedBarSnapshot = {
    valid = false,
    quiViewer = nil,
    externallyAnchored = false,
    barWidth = nil,
    anchorTo = nil,
    anchorPlacement = nil,
    anchorSourcePoint = nil,
    anchorTargetPoint = nil,
    anchorOffsetX = nil,
    anchorOffsetY = nil,
    anchorFrame = nil,
    anchorShown = false,
    anchorIsProtected = false,
    count = 0,
    linkedTotal = 0,
    frames = {},
    cooldownIDs = {},
    layoutIndices = {},
    shownStates = {},
    activeStates = {},
    linkedSpellIDs = {},
    overrideSpellIDs = {},
    spellIDs = {},
    names = {},
    auraInstanceIDs = {},
    linkedListLens = {},
    linkedListFlat = {},
}

local function ResolveTrackedBarWidth(viewer, settings)
    local resolvedBarWidth = settings.barWidth or 215
    local anchorTo = settings.anchorTo or "disabled"
    local placement = settings.anchorPlacement or "center"
    local canAutoWidth = settings.autoWidth and (anchorTo ~= "screen")
    if canAutoWidth then
        local anchorFrame
        local widthAnchorType = anchorTo
        if placement == "onTopResourceBars" then
            anchorFrame = GetTopVisibleResourceBarFrame()
            widthAnchorType = nil
        else
            anchorFrame = ResolveTrackedBarAnchorFrame(anchorTo)
        end
        if not anchorFrame and placement == "onTopResourceBars" then
            anchorFrame = ResolveTrackedBarAnchorFrame(anchorTo)
            widthAnchorType = anchorTo
        end
        if anchorFrame and ReadFrameShownSafe(anchorFrame) then
            local anchorWidth = GetTrackedBarAnchorWidth(widthAnchorType, anchorFrame)
            if anchorWidth then
                local adjust = settings.autoWidthOffset or 0
                local vbs
                if viewer then
                    vbs = viewerBuffState[viewer]
                    if not vbs then
                        vbs = {}
                        viewerBuffState[viewer] = vbs
                    end
                end
                local roundedW = SafePixelRoundForViewer(viewer, ReadReadablePositiveScale(viewer), anchorWidth + adjust,
                    vbs, "lastRawBarWidth", "lastRoundedBarWidth")
                resolvedBarWidth = math.max(20, roundedW)
            end
        end
    end
    return resolvedBarWidth
end

local function ResolveTrackedBarAnchorSnapshot(settings)
    if (_G.QUI_HasFrameAnchor and _G.QUI_HasFrameAnchor("buffBar")) or Helpers.IsEditModeActive() then
        return nil, false, false
    end
    local anchorTo = settings.anchorTo or "disabled"
    local placement = settings.anchorPlacement or "center"
    local useTopResourceBars = placement == "onTopResourceBars"
    if anchorTo == "disabled" and not useTopResourceBars then
        return nil, false, false
    end
    local anchorFrame = useTopResourceBars and GetTopVisibleResourceBarFrame() or ResolveTrackedBarAnchorFrame(anchorTo)
    if not anchorFrame and useTopResourceBars then
        anchorFrame = ResolveTrackedBarAnchorFrame(anchorTo)
    end
    if not anchorFrame then
        return nil, false, false
    end
    local anchorShown = (anchorFrame == UIParent) and true or ReadTrackedBarShownState(anchorFrame)
    local isProtected = (Helpers.FrameIsProtected(anchorFrame) or Helpers.FrameIsAnchoringRestricted(anchorFrame))
        and true or false
    if anchorShown == false then
        return anchorFrame, false, false
    end
    return anchorFrame, anchorShown, isProtected
end

-- Records the anchor ApplyTrackedBarAnchor left in place, not one that became resolvable since, so
-- the next aura event sees the difference and applies it.
local function CommitTrackedBarAnchorState(
    snap, vbs, anchorTo, placement, sourcePoint, targetPoint, offsetX, offsetY, anchorFrame, anchorIsProtected
)
    snap.anchorTo = anchorTo
    snap.anchorPlacement = placement
    snap.anchorSourcePoint = sourcePoint
    snap.anchorTargetPoint = targetPoint
    snap.anchorOffsetX = offsetX
    snap.anchorOffsetY = offsetY
    local cache = vbs and vbs.anchorCache
    if cache then
        snap.anchorFrame = cache.anchorFrame
        snap.anchorShown = true
        snap.anchorIsProtected = cache.isProtectedPin == true
        if vbs.anchorPreserved then
            snap.anchorOffsetX = cache.offsetX
            snap.anchorOffsetY = cache.offsetY
        end
    elseif vbs and vbs.anchorApplyFailed then
        snap.anchorFrame = anchorFrame
        snap.anchorShown = vbs.anchorApplyFailedState
        snap.anchorIsProtected = vbs.anchorApplyFailedState == true or anchorIsProtected
    else
        snap.anchorFrame = nil
        snap.anchorShown = false
        snap.anchorIsProtected = false
    end
end

local function CommitHarvestedTrackedBarSnapshot(quiViewer, settings, resolvedBarWidth)
    local snap = lastTrackedBarSnapshot
    local harv = pendingHarvestSnapshot
    local externallyAnchored = ((_G.QUI_HasFrameAnchor and _G.QUI_HasFrameAnchor("buffBar"))
        or Helpers.IsEditModeActive()) and true or false
    local anchorTo, placement, _, sourcePoint, targetPoint, offsetX, offsetY =
        ResolveTrackedBarAnchorParams(quiViewer, settings)
    local anchorFrame, _, anchorIsProtected = ResolveTrackedBarAnchorSnapshot(settings)
    local vbs = viewerBuffState[quiViewer]
    local anchorPending = (vbs and vbs.anchorPending == true) and true or false

    local count = harv.count
    local linkedPos = harv.linkedTotal
    for i = 1, count do
        snap.frames[i] = harv.frames[i]
        snap.cooldownIDs[i] = harv.cooldownIDs[i]
        snap.layoutIndices[i] = harv.layoutIndices[i]
        snap.shownStates[i] = harv.shownStates[i]
        snap.activeStates[i] = harv.activeStates[i]
        snap.linkedSpellIDs[i] = harv.linkedSpellIDs[i]
        snap.overrideSpellIDs[i] = harv.overrideSpellIDs[i]
        snap.spellIDs[i] = harv.spellIDs[i]
        snap.names[i] = harv.names[i]
        snap.auraInstanceIDs[i] = harv.auraInstanceIDs[i]
        snap.linkedListLens[i] = harv.linkedListLens[i]
    end
    for i = count + 1, snap.count do
        snap.frames[i] = nil
        snap.cooldownIDs[i] = nil
        snap.layoutIndices[i] = nil
        snap.shownStates[i] = nil
        snap.activeStates[i] = nil
        snap.linkedSpellIDs[i] = nil
        snap.overrideSpellIDs[i] = nil
        snap.spellIDs[i] = nil
        snap.names[i] = nil
        snap.auraInstanceIDs[i] = nil
        snap.linkedListLens[i] = nil
    end
    for i = 1, linkedPos do
        snap.linkedListFlat[i] = harv.linkedListFlat[i]
    end
    for i = linkedPos + 1, snap.linkedTotal do
        snap.linkedListFlat[i] = nil
    end
    snap.quiViewer = quiViewer
    snap.externallyAnchored = externallyAnchored
    snap.barWidth = resolvedBarWidth
    CommitTrackedBarAnchorState(snap, vbs, anchorTo, placement, sourcePoint, targetPoint, offsetX, offsetY,
        anchorFrame, anchorIsProtected)
    snap.count = count
    snap.linkedTotal = linkedPos
    snap.valid = not anchorPending
    harv.valid = false
end

local function SyncTrackedBarSnapshot(commitOnly, resolvedWidthOverride)
    local quiViewer = GetBuffBarViewer()
    if not quiViewer then
        if commitOnly then
            lastTrackedBarSnapshot.valid = false
        end
        return true
    end

    local settings = GetTrackedBarSettings()
    local externallyAnchored = ((_G.QUI_HasFrameAnchor and _G.QUI_HasFrameAnchor("buffBar"))
        or Helpers.IsEditModeActive()) and true or false
    local resolvedBarWidth = resolvedWidthOverride or ResolveTrackedBarWidth(quiViewer, settings)
    local anchorTo, placement, _, sourcePoint, targetPoint, offsetX, offsetY, _, offsetScale =
        ResolveTrackedBarAnchorParams(quiViewer, settings)
    local anchorFrame, anchorShown, anchorIsProtected = ResolveTrackedBarAnchorSnapshot(settings)
    local vbs = viewerBuffState[quiViewer]
    local cache = vbs and vbs.anchorCache
    local anchorPending = (vbs and vbs.anchorPending == true) and true or false
    local protectedPinDrifted = false
    local unreadableProtectedPin = false
    local preWantPX, preWantPY, preTargetReadable, preUiScale, preViewerScale
    local anchorShownUnknownWithPin = (not commitOnly)
        and (anchorShown == TRACKED_BAR_SECRET_SENTINEL)
        and (lastTrackedBarSnapshot.anchorShown == true)
        and (cache and cache.anchorFrame == anchorFrame
            and cache.anchorTo == anchorTo
            and cache.placement == placement
            and cache.sourcePoint == sourcePoint
            and cache.targetPoint == targetPoint)
    if anchorShownUnknownWithPin then
        unreadableProtectedPin = true
        preTargetReadable = false
    elseif not commitOnly and anchorIsProtected and anchorShown == true and not externallyAnchored then
        local samePinTarget = ProtectedPinTargetMatches(
            cache, anchorTo, placement, anchorFrame, sourcePoint, targetPoint)
        if not samePinTarget then
            if vbs and vbs.anchorApplyFailedState == true
                and not ProtectedPinGeometryReadable(quiViewer, anchorFrame, targetPoint)
            then
                unreadableProtectedPin = true
            else
                protectedPinDrifted = true
            end
        else
            local hasVScale = quiViewer.GetEffectiveScale ~= nil
            local vScale = hasVScale and ReadReadablePositiveScale(quiViewer) or nil
            local viewerScaleReadable = not (hasVScale and not vScale)
            local hasUIScale = (UIParent and UIParent.GetEffectiveScale) ~= nil
            local uiScale = hasUIScale and ReadReadablePositiveScale(UIParent) or nil
            local uiScaleReadable = not (hasUIScale and not uiScale)
            if not viewerScaleReadable or not uiScaleReadable then
                unreadableProtectedPin = true
            else
                preViewerScale = vScale
                preUiScale = uiScale
                local uiScaleUnchanged = not (uiScale and cache.uiScale and abs(uiScale - cache.uiScale) > 1e-4)
                local offsetsMatch = (cache.offsetX == offsetX and cache.offsetY == offsetY)
                if uiScaleUnchanged or not offsetsMatch then
                    local wantPX, wantPY, targetReadable =
                        ComputeProtectedTargetPinPoint(anchorFrame, targetPoint, offsetX, offsetY, uiScale)
                    if not targetReadable then
                        unreadableProtectedPin = true
                        preTargetReadable = false
                    else
                        if offsetsMatch then
                            preWantPX, preWantPY, preTargetReadable = wantPX, wantPY, true
                        end
                        if wantPX == nil or not offsetsMatch
                            or abs(wantPX - cache.px) > 0.5 or abs(wantPY - cache.py) > 0.5 then
                            if ReadViewerPoint(quiViewer) then
                                protectedPinDrifted = true
                            else
                                unreadableProtectedPin = true
                            end
                        end
                    end
                end
            end
        end
    end

    local viewer = GetTrackedBarSourceViewer()
    local pool = viewer and viewer.itemFramePool
    local selection = viewer and viewer.Selection
    local snap = lastTrackedBarSnapshot
    local offsetsDiffer = not unreadableProtectedPin
        and ((snap.anchorOffsetX ~= offsetX) or (snap.anchorOffsetY ~= offsetY))
    local anchorShownChanged = (snap.anchorShown ~= anchorShown) and not anchorShownUnknownWithPin
    local anchorProtectedChanged = (snap.anchorIsProtected ~= anchorIsProtected) and not anchorShownUnknownWithPin
    local provisionalReady = (not commitOnly) and (vbs and vbs.anchorProvisional == true) and anchorShown == true
        and ReadReadablePositiveScale(quiViewer) ~= nil
        and (not (UIParent and UIParent.GetEffectiveScale) or ReadReadablePositiveScale(UIParent) ~= nil)
        and (not anchorIsProtected or ProtectedPinGeometryReadable(quiViewer, anchorFrame, targetPoint))
    local offsetScaleStale = (not commitOnly) and anchorShown == true
        and RelativeAnchorScaleStale(cache, offsetX, offsetY, offsetScale)
    local changed = (not snap.valid)
        or anchorPending
        or provisionalReady
        or offsetScaleStale
        or (snap.quiViewer ~= quiViewer)
        or (snap.externallyAnchored ~= externallyAnchored)
        or (snap.barWidth ~= resolvedBarWidth)
        or (snap.anchorTo ~= anchorTo)
        or (snap.anchorPlacement ~= placement)
        or (snap.anchorSourcePoint ~= sourcePoint)
        or (snap.anchorTargetPoint ~= targetPoint)
        or offsetsDiffer
        or (snap.anchorFrame ~= anchorFrame)
        or anchorShownChanged
        or anchorProtectedChanged
        or protectedPinDrifted
    if not commitOnly and changed then
        return true
    end
    local count = 0
    local linkedPos = 0

    if pool and pool.EnumerateActive then
        for child in pool:EnumerateActive() do
            if not Helpers.CanAccessFrame(child) or (child.Bar and not Helpers.CanAccessFrame(child.Bar)) then
                snap.valid = false
                return true
            end
            if child ~= selection and child.IsObjectType and child:IsObjectType("Frame")
                and child.Bar and child.Bar.IsObjectType and child.Bar:IsObjectType("StatusBar")
                and HasTrackedBarIdentity(child) then
                count = count + 1
                local lidx = ReadTrackedBarSnapshotField(child.layoutIndex, false) or 9999
                local shown = ReadTrackedBarShownState(child)
                local active = ReadTrackedBarSnapshotField(child.isActive, true)
                probeTrackedBarSnapshotOnly = true
                GetTrackedBarSpellData(child)
                local cid = lastSpellDataSnap.cid
                local linked = lastSpellDataSnap.linked
                local override = lastSpellDataSnap.override
                local base = lastSpellDataSnap.base
                local linkedList = lastSpellDataSnap.linkedList
                local name = lastSpellDataSnap.name
                local auraInst = lastSpellDataSnap.auraInst
                local listLen = linkedList and #linkedList or 0

                if not commitOnly then
                    if not changed then
                        if snap.frames[count] ~= child
                            or snap.cooldownIDs[count] ~= cid
                            or snap.layoutIndices[count] ~= lidx
                            or snap.shownStates[count] ~= shown
                            or snap.activeStates[count] ~= active
                            or snap.linkedSpellIDs[count] ~= linked
                            or snap.overrideSpellIDs[count] ~= override
                            or snap.spellIDs[count] ~= base
                            or snap.names[count] ~= name
                            or snap.auraInstanceIDs[count] ~= auraInst
                            or snap.linkedListLens[count] ~= listLen then
                            changed = true
                        elseif listLen > 0 then
                            for j = 1, listLen do
                                local elem = ReadTrackedBarSnapshotField(linkedList[j], false)
                                if snap.linkedListFlat[linkedPos + j] ~= elem then
                                    changed = true
                                    break
                                end
                            end
                        end
                    end
                    linkedPos = linkedPos + listLen
                    if changed then break end
                else
                    snap.frames[count] = child
                    snap.cooldownIDs[count] = cid
                    snap.layoutIndices[count] = lidx
                    snap.shownStates[count] = shown
                    snap.activeStates[count] = active
                    snap.linkedSpellIDs[count] = linked
                    snap.overrideSpellIDs[count] = override
                    snap.spellIDs[count] = base
                    snap.names[count] = name
                    snap.auraInstanceIDs[count] = auraInst
                    snap.linkedListLens[count] = listLen
                    for j = 1, listLen do
                        linkedPos = linkedPos + 1
                        snap.linkedListFlat[linkedPos] = ReadTrackedBarSnapshotField(linkedList[j], false)
                    end
                end
            end
        end
    end

    if count ~= snap.count or linkedPos ~= snap.linkedTotal then
        changed = true
    end

    if commitOnly then
        for i = count + 1, snap.count do
            snap.frames[i] = nil
            snap.cooldownIDs[i] = nil
            snap.layoutIndices[i] = nil
            snap.shownStates[i] = nil
            snap.activeStates[i] = nil
            snap.linkedSpellIDs[i] = nil
            snap.overrideSpellIDs[i] = nil
            snap.spellIDs[i] = nil
            snap.names[i] = nil
            snap.auraInstanceIDs[i] = nil
            snap.linkedListLens[i] = nil
        end
        for i = linkedPos + 1, snap.linkedTotal do
            snap.linkedListFlat[i] = nil
        end
        snap.quiViewer = quiViewer
        snap.externallyAnchored = externallyAnchored
        snap.barWidth = resolvedBarWidth
        CommitTrackedBarAnchorState(snap, vbs, anchorTo, placement, sourcePoint, targetPoint, offsetX, offsetY,
            anchorFrame, anchorIsProtected)
        snap.count = count
        snap.linkedTotal = linkedPos
        snap.valid = not anchorPending
    end
    if not commitOnly and not changed then
        return false, preWantPX, preWantPY, preTargetReadable, preUiScale, preViewerScale
    end
    return changed
end

local LayoutBuffIcons
local LayoutBuffBars
local lastIconAuraSyncAt = 0

local isIconLayoutRunning = false
local isBarLayoutRunning = false

local layoutSuppressed = 0

local function IsLayoutSuppressed()
    return layoutSuppressed > 0
end

local trackedBarReadyFrame
local trackedBarReadyQueued = false

local function IsCooldownViewerReady()
    local catalog = ns.CDMCatalog
    if catalog and catalog.IsCooldownViewerReady then
        return catalog.IsCooldownViewerReady()
    end

    local api = _G.C_CooldownViewer
    if not api then return false end
    if not api.IsCooldownViewerAvailable then return true end
    local ok, ready = pcall(api.IsCooldownViewerAvailable)
    return ok and ready == true
end

local function QueueTrackedBarLayoutWhenReady()
    if trackedBarReadyQueued then return end
    trackedBarReadyQueued = true

    if not CreateFrame then return end
    if not trackedBarReadyFrame then
        trackedBarReadyFrame = CreateFrame("Frame")
    end

    trackedBarReadyFrame:RegisterEvent("COOLDOWN_VIEWER_DATA_LOADED")
    trackedBarReadyFrame:SetScript("OnEvent", function(self)
        self:UnregisterEvent("COOLDOWN_VIEWER_DATA_LOADED")
        self:SetScript("OnEvent", nil)
        trackedBarReadyQueued = false
        local ready = IsCooldownViewerReady()
        if not ready then return end
        if LayoutBuffBars then LayoutBuffBars() end
    end)
end

local function GetBuffIconFrames()
    local pool = ns.CDMIconFactory and ns.CDMIconFactory:GetIconPool("buff")
    if not pool or #pool == 0 then return {} end

    local inCombat = InCombatLockdown()
    local visible = {}
    for _, icon in ipairs(pool) do
        local shown, alpha
        if inCombat then
            shown = ReadBoolean(icon:IsShown(), false)
            alpha = ReadNumber(icon:GetAlpha(), 1)
        else
            shown = icon:IsShown()
            alpha = icon:GetAlpha()
        end
        if shown and alpha > 0 then
            visible[#visible + 1] = icon
        end
    end

    table.sort(visible, function(a, b)
        local aIdx = (a._spellEntry and a._spellEntry.layoutIndex) or 0
        local bIdx = (b._spellEntry and b._spellEntry.layoutIndex) or 0
        return aIdx < bIdx
    end)

    return visible
end

local function ApplyIconStyle(icon, settings)
    if not icon then return end

    local rowConfig = {
        size = settings.iconSize or 42,
        borderSize = settings.borderSize or 2,
        borderColorSource = settings.borderColorSource,
        borderColor = settings.borderColor or settings.borderColorTable or {0, 0, 0, 1},
        aspectRatioCrop = settings.aspectRatioCrop or 1.0,
        zoom = settings.zoom or 0,
        durationSize = settings.durationSize or 14,
        durationOffsetX = settings.durationOffsetX or 0,
        durationOffsetY = settings.durationOffsetY or 8,
        durationTextColor = settings.durationTextColor or {1, 1, 1, 1},
        durationAnchor = settings.durationAnchor or "TOP",
        stackSize = settings.stackSize or 14,
        stackOffsetX = settings.stackOffsetX or 0,
        stackOffsetY = settings.stackOffsetY or -8,
        stackTextColor = settings.stackTextColor or {1, 1, 1, 1},
        stackAnchor = settings.stackAnchor or "BOTTOM",
        opacity = settings.opacity or 1.0,
        showAbsorbAmount = settings.showAbsorbAmount or false,
    }
    if ns.CDMIcons and ns.CDMIcons.OnIconRowConfigApplied then
        ns.CDMIcons.OnIconRowConfigApplied(icon, rowConfig)
    end
    local swipeMod = QUI and QUI.CooldownSwipe
    if swipeMod and swipeMod.ApplyToIcon then
        swipeMod.ApplyToIcon(icon)
    end
    if icon.GetScale and icon:GetScale() ~= 1 then
        icon:SetScale(1)
    end
end

local LayoutBuffIconsBody
local SyncIconState
local InvalidateIconState

LayoutBuffIcons = function()
    local viewer = GetBuffIconViewer()
    if not viewer then return end
    if isIconLayoutRunning then return end
    if IsLayoutSuppressed() then return end

    isIconLayoutRunning = true
    if GetTime then lastIconAuraSyncAt = GetTime() end
    local ok = RunBestEffort(LayoutBuffIconsBody, viewer)
    isIconLayoutRunning = false
    if not ok then
        InvalidateIconState()
    end
end

LayoutBuffIconsBody = function(viewer)
    local settings = GetBuffSettings()
    if not settings.enabled then
        if (settings.anchorTo or "disabled") == "disabled" then
            ApplyBuffIconAnchor(settings)
        end
        InvalidateIconState()
        return
    end

    ApplyBuffIconAnchor(settings)

    if (not InCombatLockdown()) or inInitSafeWindow then
        local core = GetCore()
        local hudLayering = core and core.db and core.db.profile and core.db.profile.hudLayering
        local layerPriority = hudLayering and hudLayering.buffIcon or 5
        if core and core.GetHUDFrameLevel then
            local frameLevel = core:GetHUDFrameLevel(layerPriority)
            viewer:SetFrameLevel(frameLevel)
        end
    end

    if ns._cdmBoot then
        SyncIconState(0, settings)
        return
    end

    local iconSize = settings.iconSize or 42
    local padding = settings.padding or 0
    local aspectRatio = settings.aspectRatioCrop or 1.0
    local growthDirection = settings.growthDirection or "CENTERED_HORIZONTAL"

    local iconWidth, iconHeight = iconSize, iconSize
    if aspectRatio > 1.0 then
        iconHeight = iconSize / aspectRatio
    elseif aspectRatio < 1.0 then
        iconWidth = iconSize * aspectRatio
    end

    local icons = GetBuffIconFrames()
    local currentCount = #icons

    if currentCount == 0 then
        viewer:SetSize(iconWidth, iconHeight)
        if _G.QUI_SetCDMViewerBounds then
            _G.QUI_SetCDMViewerBounds(viewer, iconWidth, iconHeight)
        end
        SyncIconState(0, settings)
        return
    end

    local targetCount = currentCount

    local isVertical = (growthDirection == "UP" or growthDirection == "DOWN")
    local growLeft = (growthDirection == "LEFT")

    local px = QUICore:GetPixelSize()

    local totalWidth, totalHeight
    if isVertical then
        totalWidth = iconWidth
        totalHeight = (targetCount * iconHeight) + ((targetCount - 1) * padding)
        totalHeight = snapPx(totalHeight, px)
    else
        totalWidth = (targetCount * iconWidth) + ((targetCount - 1) * padding)
        totalWidth = snapPx(totalWidth, px)
        totalHeight = iconHeight
    end

    local startX, startY
    if isVertical then
        startX = 0
        if growthDirection == "UP" then
            startY = -(totalHeight / 2) + iconHeight / 2
        else
            startY = (totalHeight / 2) - iconHeight / 2
        end
        startY = snapPx(startY, px)
    else
        if growLeft then
            startX = totalWidth / 2 - iconWidth / 2
        else
            startX = -totalWidth / 2 + iconWidth / 2
        end
        startX = snapPx(startX, px)
        startY = 0
    end
    local stepX = growLeft and -(iconWidth + padding) or (iconWidth + padding)

    local needsReposition = false
    for i, icon in ipairs(icons) do
        if isVertical then
            local expectedY
            if growthDirection == "UP" then
                expectedY = snapCenter(startY + (i - 1) * (iconHeight + padding), iconHeight, viewer)
            else
                expectedY = snapCenter(startY - (i - 1) * (iconHeight + padding), iconHeight, viewer)
            end
            local point, _, _, xOfs, yOfs = icon:GetPoint(1)
            if not point or point ~= "CENTER" or abs((yOfs or 0) - expectedY) > 2 then
                needsReposition = true
                break
            end
        else
            local expectedX = snapCenter(startX + (i - 1) * stepX, iconWidth, viewer)
            if not PositionMatchesTolerance(icon, expectedX, 2) then
                needsReposition = true
                break
            end
        end
    end

    if needsReposition then
        for _, icon in ipairs(icons) do
            icon:ClearAllPoints()
        end

        for i, icon in ipairs(icons) do
            ApplyIconStyle(icon, settings)
            if isVertical then
                local y
                if growthDirection == "UP" then
                    y = startY + (i - 1) * (iconHeight + padding)
                else
                    y = startY - (i - 1) * (iconHeight + padding)
                end
                icon:SetPoint("CENTER", viewer, "CENTER",
                    snapCenter(0, iconWidth, viewer), snapCenter(y, iconHeight, viewer))
            else
                local x = startX + (i - 1) * stepX
                icon:SetPoint("CENTER", viewer, "CENTER",
                    snapCenter(x, iconWidth, viewer), snapCenter(startY, iconHeight, viewer))
            end
        end
    else
        for _, icon in ipairs(icons) do
            ApplyIconStyle(icon, settings)
        end
    end

    viewer:SetSize(totalWidth, totalHeight)

    if _G.QUI_SetCDMViewerBounds then
        _G.QUI_SetCDMViewerBounds(viewer, totalWidth, totalHeight)
    end
    SyncIconState(currentCount, settings)
end

local LayoutBuffBarsBody

LayoutBuffBars = function()
    local viewer = GetBuffBarViewer()
    if not viewer then
        lastTrackedBarSnapshot.valid = false
        return
    end
    if isBarLayoutRunning then return end

    isBarLayoutRunning = true
    local ok = RunBestEffort(LayoutBuffBarsBody, viewer)
    isBarLayoutRunning = false
    if not ok then
        lastTrackedBarSnapshot.valid = false
    end
end

LayoutBuffBarsBody = function(viewer)
    local settings = GetTrackedBarSettings()
    if ns.CDMBlizzardBuffBarSuppressor then
        ns.CDMBlizzardBuffBarSuppressor:Apply(settings)
    end
    if not IsCooldownViewerReady() then
        lastTrackedBarSnapshot.valid = false
        QueueTrackedBarLayoutWhenReady()
        return
    end
    if not settings.enabled then
        return
    end

    ApplyTrackedBarAnchor(settings)

    local resolvedBarWidth = ResolveTrackedBarWidth(viewer, settings)

    pendingHarvestSnapshot.valid = false
    local CDMBars = ns.CDMBars
    if CDMBars then
        local runtimeEntries = GetTrackedBarRuntimeEntries()
        if runtimeEntries then
            CDMBars:Refresh(viewer, settings, resolvedBarWidth, "trackedBar", runtimeEntries)
        end
    end

    local vbs = viewerBuffState[viewer]
    if not (vbs and vbs.anchorPending == true) then
        if pendingHarvestSnapshot.valid then
            CommitHarvestedTrackedBarSnapshot(viewer, settings, resolvedBarWidth)
        else
            SyncTrackedBarSnapshot(true, resolvedBarWidth)
        end
    else
        pendingHarvestSnapshot.valid = false
        lastTrackedBarSnapshot.valid = false
    end
end

---@type table<string, any> -- count is numeric; the ICON_STATE_FIELDS keys are not
local lastIconState = { count = -1 }

local ICON_STATE_FIELDS = {
    { "iconSize", 42 },
    { "padding", 0 },
    { "aspectRatioCrop", 1.0 },
    { "borderSize", 2 },
    { "growthDirection", "CENTERED_HORIZONTAL" },
    { "anchorTo", "disabled" },
    { "anchorPlacement", "center" },
    { "anchorSpacing", 0 },
    { "anchorSourcePoint", "CENTER" },
    { "anchorTargetPoint", "CENTER" },
    { "anchorOffsetX", 0 },
    { "anchorOffsetY", 0 },
}

InvalidateIconState = function()
    lastIconState.count = -1
    lastIconState.engineOwned = nil
end

SyncIconState = function(count, settings)
    lastIconState.count = count
    lastIconState.engineOwned = (ns._cdmBoot ~= nil)
    for i = 1, #ICON_STATE_FIELDS do
        local field = ICON_STATE_FIELDS[i]
        local key = field[1]
        local value = settings[key]
        if value == nil then value = field[2] end
        lastIconState[key] = value
    end
end

local function UpdateIconState(count, settings)
    local engineOwned = (ns._cdmBoot ~= nil)
    local changed = (lastIconState.count ~= count) or (lastIconState.engineOwned ~= engineOwned)
    lastIconState.count = count
    lastIconState.engineOwned = engineOwned
    for i = 1, #ICON_STATE_FIELDS do
        local field = ICON_STATE_FIELDS[i]
        local key = field[1]
        local value = settings[key]
        if value == nil then value = field[2] end
        if lastIconState[key] ~= value then
            lastIconState[key] = value
            changed = true
        end
    end
    return changed
end

local function NeedsBuffIconAnchorRetry(viewer, settings)
    local anchorTo = settings.anchorTo or "disabled"
    local vbs = viewerBuffState[viewer]
    if anchorTo == "disabled" then
        return (vbs and (vbs.anchorCache ~= nil or vbs.hasAppliedAnchor == true)) and true or false
    end
    if not vbs then
        return true
    end
    -- A protected pin waits until it can be redone: re-running the anchor code before that only rounds
    -- the offsets again. With nothing cached for the current settings, their live target decides.
    if not vbs.anchorCache then
        if not vbs.anchorPending then return true end
        local pendingTarget = ResolveTrackedBarAnchorFrame(anchorTo)
        return not (Helpers.FrameIsProtected(pendingTarget) or Helpers.FrameIsAnchoringRestricted(pendingTarget))
            or ProtectedPinGeometryReadable(viewer, pendingTarget)
    end
    local blocked = vbs.anchorIsAbsolute and (vbs.anchorPending or vbs.anchorProvisional)
        and not ProtectedPinGeometryReadable(viewer, vbs.anchorCache.anchorFrame, vbs.anchorCache.targetPoint)
    if vbs.anchorPending and not blocked then
        return true
    end
    if vbs.anchorProvisional and not blocked
        and ReadReadablePositiveScale(viewer) ~= nil
        and (not (UIParent and UIParent.GetEffectiveScale) or ReadReadablePositiveScale(UIParent) ~= nil)
    then
        return true
    end
    if vbs.anchorCache.anchorTo ~= anchorTo then
        return true
    end
    local currentTarget = ResolveTrackedBarAnchorFrame(anchorTo)
    if currentTarget ~= vbs.anchorCache.anchorFrame then
        return true
    end
    local wantAbsolute = (currentTarget ~= nil)
        and (Helpers.FrameIsProtected(currentTarget) or Helpers.FrameIsAnchoringRestricted(currentTarget))
    if (wantAbsolute == true) ~= (vbs.anchorIsAbsolute == true) then
        vbs.anchorCache = nil
        return true
    end
    if wantAbsolute then
        local drifted = CheckProtectedPinDrifted(viewer, vbs.anchorCache, true)
        return drifted
    end
    local offsetScale = vbs.anchorCache.viewerScale
    local viewerScale = offsetScale and ReadReadablePositiveScale(viewer)
    if viewerScale and viewerScale ~= offsetScale then
        return true
    end
    -- Detect physical drift / external anchor handoff without polling QUI_HasFrameAnchor
    -- on steady-state ticks, and invalidate the stale cache so ApplyBuffIconAnchor repairs it.
    -- Treat unreadable/secret GetPoint (nil) as preserved rather than physical drift.
    if ViewerMatchesAnchorCache(viewer, vbs.anchorCache) == false then
        vbs.anchorCache = nil
        return true
    end
    return false
end

local function CheckIconChanges()
    local viewer = GetBuffIconViewer()
    if not viewer then return end
    if isIconLayoutRunning then return end
    if IsLayoutSuppressed() then return end
    if Helpers.IsEditModeActive() then return end

    local visibleCount = 0
    local inCombat = InCombatLockdown()
    local pool = (not ns._cdmBoot) and ns.CDMIconFactory and ns.CDMIconFactory:GetIconPool("buff")
    if pool then
        for _, icon in ipairs(pool) do
            if inCombat then
                if ReadBoolean(icon:IsShown(), false) and ReadNumber(icon:GetAlpha(), 1) > 0 then
                    visibleCount = visibleCount + 1
                end
            else
                if icon:IsShown() and icon:GetAlpha() > 0 then visibleCount = visibleCount + 1 end
            end
        end
    end

    local settings = GetBuffSettings()
    if not settings.enabled then
        if (settings.anchorTo or "disabled") == "disabled" and NeedsBuffIconAnchorRetry(viewer, settings) then
            RunBestEffort(ApplyBuffIconAnchor, settings)
        end
        InvalidateIconState()
        return
    end
    if not UpdateIconState(visibleCount, settings) then
        if NeedsBuffIconAnchorRetry(viewer, settings) then
            local okAnchor = RunBestEffort(ApplyBuffIconAnchor, settings)
            if not okAnchor then
                viewerBuffState[viewer] = viewerBuffState[viewer] or {}
                viewerBuffState[viewer].anchorCache = nil
                viewerBuffState[viewer].anchorPending = true
            end
        end
        return
    end

    LayoutBuffIcons()
end

local BUFF_ICON_FALLBACK_INTERVAL = 1.0
local BUFF_ICON_LEGACY_INTERVAL = 0.25
local buffIconScanElapsed = 0

local function BuffIconViewer_OnUpdate(self, elapsed)
    local interval = ns.AuraEvents and BUFF_ICON_FALLBACK_INTERVAL or BUFF_ICON_LEGACY_INTERVAL
    buffIconScanElapsed = buffIconScanElapsed + elapsed
    if buffIconScanElapsed < interval then return end
    buffIconScanElapsed = 0
    if not ReadFrameShownSafe(self) then return end
    local settings = GetBuffSettings()
    local needsAnchor = NeedsBuffIconAnchorRetry(self, settings)
    if ns._cdmBoot then
        local vbs = viewerBuffState[self]
        if (settings.anchorTo or "disabled") == "disabled"
            and not (vbs and (vbs.anchorCache or vbs.hasAppliedAnchor))
        then
            return
        end
    end
    if not needsAnchor and ns.AuraEvents and GetTime and lastIconAuraSyncAt > 0
        and (GetTime() - lastIconAuraSyncAt) < BUFF_ICON_FALLBACK_INTERVAL then
        return
    end
    CheckIconChanges()
end

local initialized = false

local function Initialize()
    if initialized then return end
    initialized = true

    local previousInitSafeWindow = ns._inInitSafeWindow
    inInitSafeWindow = true
    ns._inInitSafeWindow = true

    local barViewer = GetBuffBarViewer()
    if barViewer then
        local settings = GetTrackedBarSettings()
        local isVertical = (settings.orientation == "vertical")
        local growFromBottom = (settings.growUp ~= false)

        viewerBuffState[barViewer] = viewerBuffState[barViewer] or {}
        local vbs = viewerBuffState[barViewer]
        vbs.isHorizontal = not isVertical
        if isVertical then
            vbs.goingRight = growFromBottom
            vbs.goingUp = false
        else
            vbs.goingRight = true
            vbs.goingUp = growFromBottom
        end
    end

    local iconViewer = GetBuffIconViewer()
    local iconVbs = iconViewer and (viewerBuffState[iconViewer] or {})
    if iconViewer then viewerBuffState[iconViewer] = iconVbs end
    if iconViewer and not iconVbs.onUpdateHooked then
        iconVbs.onUpdateHooked = true
        iconViewer:HookScript("OnUpdate", BuffIconViewer_OnUpdate)
    end

    local lastAuraIconCount = 0
    do
        local iconAuraCoalesce = CreateFrame("Frame")
        iconAuraCoalesce:Hide()
        iconAuraCoalesce:SetScript("OnUpdate", function(self)
            self:Hide()
            local iv2 = GetBuffIconViewer()
            if not iv2 or not ReadFrameShownSafe(iv2) then return end
            if isIconLayoutRunning then return end
            if IsLayoutSuppressed() then return end

            if ns._cdmBoot and ns._cdmReanchorHooks then
                ns._cdmReanchorHooks:MarkDirty("buff")
                return
            end

            if InCombatLockdown() then
                local currentCount = 0
                local pool = ns.CDMIconFactory and ns.CDMIconFactory:GetIconPool("buff")
                if pool then
                    for _, icon in ipairs(pool) do
                        if ReadBoolean(icon:IsShown(), false) and ReadNumber(icon:GetAlpha(), 1) > 0 then
                            currentCount = currentCount + 1
                        end
                    end
                end
                if currentCount == lastAuraIconCount then
                    return
                end
                lastAuraIconCount = currentCount
            end

            if GetTime then lastIconAuraSyncAt = GetTime() end
            InvalidateIconState()
            CheckIconChanges()
        end)

        if ns.AuraEvents then
            ns.AuraEvents:Subscribe("player", function(unit, updateInfo)
                local iv = GetBuffIconViewer()
                if iv and ReadFrameShownSafe(iv) then
                    iconAuraCoalesce:Show()
                end
            end)
        end
    end

    local barAuraCoalesce = CreateFrame("Frame")
    barAuraCoalesce:Hide()
    barAuraCoalesce:SetScript("OnUpdate", function(self)
        self:Hide()
        if isBarLayoutRunning then return end
        local settings = GetTrackedBarSettings()
        if not IsCooldownViewerReady() or not settings.enabled then
            LayoutBuffBars()
            return
        end
        local snapChanged, preWantPX, preWantPY, preTargetReadable, preUiScale, preViewerScale =
            SyncTrackedBarSnapshot(false)
        if not snapChanged then
            RepairProtectedTrackedBarAnchorIfDrifted(
                settings, preWantPX, preWantPY, preTargetReadable, preUiScale, preViewerScale)
            return
        end
        LayoutBuffBars()
    end)
    if ns.AuraEvents then
        ns.AuraEvents:Subscribe("player", function(unit, updateInfo)
            local bv = _G["BuffBarCooldownViewer"]
            if bv and ReadFrameShownSafe(bv) then
                barAuraCoalesce:Show()
            end
        end)
    end

    LayoutBuffIcons()
    LayoutBuffBars()

    inInitSafeWindow = false
    ns._inInitSafeWindow = previousInitSafeWindow
end

local eventFrame = CreateFrame("Frame")
eventFrame:RegisterEvent("ADDON_LOADED")
eventFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
eventFrame:RegisterEvent("COOLDOWN_VIEWER_DATA_LOADED")
eventFrame:RegisterEvent("COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED")
eventFrame:RegisterEvent("COOLDOWN_VIEWER_TABLE_HOTFIXED")
eventFrame:RegisterEvent("SPELLS_CHANGED")
eventFrame:RegisterEvent("TRAIT_CONFIG_UPDATED")
if eventFrame.RegisterUnitEvent then
    eventFrame:RegisterUnitEvent("PLAYER_SPECIALIZATION_CHANGED", "player")
else
    eventFrame:RegisterEvent("PLAYER_SPECIALIZATION_CHANGED")
end
eventFrame:SetScript("OnEvent", function(self, event, ...)
    if event == "ADDON_LOADED" then
        local addonName = ...
        if addonName ~= ADDON_NAME then return end
        self:UnregisterEvent("ADDON_LOADED")
        Initialize()
    elseif event == "COOLDOWN_VIEWER_DATA_LOADED"
        or event == "COOLDOWN_VIEWER_SPELL_OVERRIDE_UPDATED"
        or event == "COOLDOWN_VIEWER_TABLE_HOTFIXED"
        or event == "SPELLS_CHANGED"
        or event == "PLAYER_SPECIALIZATION_CHANGED"
        or event == "TRAIT_CONFIG_UPDATED" then
        InvalidateTrackedBarCatalogCache()
    elseif event == "PLAYER_ENTERING_WORLD" then
        InvalidateTrackedBarCatalogCache()
        local isInitialLogin, isReloadingUi = ...
        if isInitialLogin or isReloadingUi then
            local previousInitSafeWindow = ns._inInitSafeWindow
            inInitSafeWindow = true
            ns._inInitSafeWindow = true
            do
                local viewer = GetBuffIconViewer()
                if viewer and viewerBuffState[viewer] then
                    viewerBuffState[viewer].anchorCache = nil
                end
            end
            LayoutBuffIcons()
            LayoutBuffBars()
            inInitSafeWindow = false
            ns._inInitSafeWindow = previousInitSafeWindow

            C_Timer.After(1.5, function()
                local viewer = GetBuffIconViewer()
                if viewer and viewerBuffState[viewer] then
                    viewerBuffState[viewer].anchorCache = nil
                end
                LayoutBuffIcons()
                LayoutBuffBars()
            end)
            C_Timer.After(3.5, function()
                if InCombatLockdown() then return end
                local viewer = GetBuffIconViewer()
                if viewer and viewerBuffState[viewer] then
                    viewerBuffState[viewer].anchorCache = nil
                end
                LayoutBuffIcons()
            end)
        end
    end
end)

local function SetupDebugInstrumentation()
    ns.QUI_PerfRegistry = ns.QUI_PerfRegistry or {}
    ns.QUI_PerfRegistry[#ns.QUI_PerfRegistry + 1] = { name = "CDMBuffLayout", frame = eventFrame }
end
if ns.DebugRegister then
    ns.DebugRegister(SetupDebugInstrumentation)
else
    SetupDebugInstrumentation()
end

function CDMBuffLayout.OnContainerReady()
    if not initialized then
        Initialize()
    else
        local iconViewer = GetBuffIconViewer()
        if iconViewer then
            local iconVbs = viewerBuffState[iconViewer] or {}
            viewerBuffState[iconViewer] = iconVbs
            if not iconVbs.onUpdateHooked then
                iconVbs.onUpdateHooked = true
                iconViewer:HookScript("OnUpdate", BuffIconViewer_OnUpdate)
            end
            if not iconVbs.onShowHooked then
                iconVbs.onShowHooked = true
                iconViewer:HookScript("OnShow", function(self)
                    C_Timer.After(0, function()
                        if InCombatLockdown() then return end
                        if IsLayoutSuppressed() then return end
                        if isIconLayoutRunning then return end
                        LayoutBuffIcons()
                    end)
                end)
            end
            iconVbs.anchorCache = nil

            C_Timer.After(0.3, LayoutBuffIcons)
        end
    end
end

function CDMBuffLayout.OnLayoutReady()
    InvalidateIconState()
    LayoutBuffIcons()
end

C_Timer.After(0, function()
    if GetBuffIconViewer() or GetBuffBarViewer() then
        Initialize()
    end
end)

do
    local core = GetCore()
    if core and core.RegisterEditModeExit then
        core:RegisterEditModeExit(function()
            InvalidateIconState()
            lastTrackedBarSnapshot.valid = false

            local viewer = GetBuffIconViewer()
            if viewer and viewerBuffState[viewer] then
                viewerBuffState[viewer].anchorCache = nil
            end

            C_Timer.After(0.1, function()
                if InCombatLockdown() then return end
                LayoutBuffIcons()
                LayoutBuffBars()
            end)
        end)
    end
end

CDMBuffLayout.LayoutIcons = LayoutBuffIcons
CDMBuffLayout.LayoutBars = LayoutBuffBars
CDMBuffLayout.Initialize = Initialize
CDMBuffLayout.GetTrackedBarRuntimeEntries = GetTrackedBarRuntimeEntries

function CDMBuffLayout.Refresh()
    InvalidateIconState()
    lastTrackedBarSnapshot.valid = false

    local barViewer = GetBuffBarViewer()
    if barViewer then
        local settings = GetTrackedBarSettings()
        local isVertical = (settings.orientation == "vertical")
        local growFromBottom = (settings.growUp ~= false)

        viewerBuffState[barViewer] = viewerBuffState[barViewer] or {}
        local vbs = viewerBuffState[barViewer]
        vbs.isHorizontal = not isVertical
        if isVertical then
            vbs.goingRight = growFromBottom
            vbs.goingUp = false
        else
            vbs.goingRight = true
            vbs.goingUp = growFromBottom
        end
    end

    LayoutBuffIcons()
    LayoutBuffBars()
end

_G.QUI_RefreshCDMBuffLayout = CDMBuffLayout.Refresh

if ns.Registry then
    ns.Registry:Register("cdmBuffLayout", {
        refresh = _G.QUI_RefreshCDMBuffLayout,
        priority = 20,
        group = "cooldowns",
        importCategories = { "cdm" },
    })
end
